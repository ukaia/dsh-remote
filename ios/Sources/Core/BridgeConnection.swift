import CryptoKit
import Foundation
import Network
import Security

enum BridgeError: LocalizedError, Sendable, Equatable {
    case unreachable
    case wrongCertificate
    case denied(code: String, message: String)
    case closed
    case timedOut
    case remote(code: String, message: String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: "Your computer can't be reached. Check that DSH is running and that this device is on the same network or VPN."
        case .wrongCertificate: "The computer that answered is not the one you paired with, so nothing was sent."
        case .denied(_, let message): message
        case .closed: "The connection to your computer was lost."
        case .timedOut: "Your computer took too long to answer."
        // Plug-in 1.0.0 cannot change settings when it was installed while DSH was running.
        case .remote(_, let message), .failed(let message):
            message.contains("HMR transactions cannot be nested")
                ? "DSH can't change settings until it restarts. Quit and reopen DSH on your computer, then try again."
                : message
        }
    }

    var code: String? {
        switch self {
        case .denied(let code, _), .remote(let code, _): code
        default: nil
        }
    }
}

/// Where a Mac can be reached and which certificate it must present.
struct BridgeTarget: Sendable {
    var hostID: String
    var hosts: [String]
    var port: UInt16
    var fingerprint: String
}

enum BridgeCredential: Sendable {
    case ticket(String, deviceName: String, model: String)
    case device(String, deviceName: String)
    /// No code: the owner approves this device on the Mac or on a paired one.
    case approval(deviceName: String, model: String)
}

struct BridgeWelcome: Sendable {
    var deviceID: String
    var info: JSON
}

/// A stream that DSH keeps open. Dropping `items` ends it on the Mac too.
struct BridgeStream: Sendable {
    let id: Int
    let items: AsyncThrowingStream<JSON, any Error>
}

/// One authenticated connection to one Mac. Requests and streams share a
/// single TLS 1.3 socket; parsing happens on the connection's own queue so the
/// main thread only sees finished values.
actor BridgeConnection {
    private enum Sink {
        case call(CheckedContinuation<JSON, any Error>)
        case stream(AsyncThrowingStream<JSON, any Error>.Continuation)
    }

    private let queue: DispatchSerialQueue
    private let socket: NWConnection
    private let target: BridgeTarget
    nonisolated let address: String
    /// Devices waiting to be let in to this Mac, each time the list changes.
    nonisolated let joiners: AsyncStream<JSON>
    private let joinersChanged: AsyncStream<JSON>.Continuation

    private var sinks: [Int: Sink] = [:]
    private var nextID = 1
    private var greeting: CheckedContinuation<String, any Error>?
    private var hello: Result<String, any Error>?
    private var admission: CheckedContinuation<BridgeWelcome, any Error>?
    private var ending: BridgeError?
    private var closeWaiters: [CheckedContinuation<BridgeError, Never>] = []
    private var lastHeard = ContinuousClock.now
    private let certificate = CertificateVerdict()

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    // MARK: Connecting

    /// Tries every known address at once and keeps the first that proves to be
    /// the paired Mac, so moving between home Wi-Fi and a VPN just works.
    static func dial(_ target: BridgeTarget, credential: BridgeCredential, key: DeviceKey) async throws -> (BridgeConnection, BridgeWelcome) {
        let (connection, nonce) = try await withThrowingTaskGroup(of: (BridgeConnection, String).self) { group in
            for host in target.hosts {
                group.addTask {
                    let connection = BridgeConnection(host: host, target: target)
                    do { return (connection, try await connection.greet()) } catch {
                        await connection.close()
                        throw error
                    }
                }
            }
            var failure = BridgeError.unreachable
            while let result = await group.nextResult() {
                switch result {
                case .success(let winner):
                    group.cancelAll()
                    return winner
                case .failure(let error):
                    if error as? BridgeError == .wrongCertificate { failure = .wrongCertificate }
                }
            }
            try Task.checkCancellation()
            throw failure
        }
        do {
            let welcome = try await connection.authenticate(nonce: nonce, credential: credential, key: key)
            return (connection, welcome)
        } catch {
            await connection.close()
            throw error
        }
    }

    private init(host: String, target: BridgeTarget) {
        let queue = DispatchSerialQueue(label: "dsh-remote.bridge", qos: .userInitiated)
        self.queue = queue
        self.target = target
        address = host
        (joiners, joinersChanged) = AsyncStream<JSON>.makeStream(bufferingPolicy: .bufferingNewest(1))

        let tls = NWProtocolTLS.Options()
        let security = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv13)
        let expected = target.fingerprint
        let verdict = certificate
        sec_protocol_options_set_verify_block(security, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            let presented = chain?.first.map { SHA256.hash(data: SecCertificateCopyData($0) as Data).map { String(format: "%02x", $0) }.joined() }
            let matches = presented == expected
            if !matches { verdict.markWrong() }
            complete(matches)
        }, queue)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        let parameters = NWParameters(tls: tls, tcp: tcp)
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 48 * 1024 * 1024
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)

        var url = URLComponents()
        url.scheme = "wss"
        url.host = host.contains(":") ? "[\(host)]" : host
        url.port = Int(target.port)
        url.path = "/v1"
        socket = NWConnection(to: url.url.map { .url($0) } ?? .hostPort(host: "invalid", port: 1), using: parameters)
    }

    private func greet() async throws -> String {
        try await withTaskCancellationHandler {
            socket.stateUpdateHandler = { [weak self] state in
                self?.assumeIsolated { $0.stateChanged(state) }
            }
            socket.start(queue: queue)
            let deadline = Task {
                try await Task.sleep(for: .seconds(9))
                self.finish(.unreachable)
            }
            defer { deadline.cancel() }
            return try await withCheckedThrowingContinuation { continuation in
                if let hello { continuation.resume(with: hello) } else { greeting = continuation }
            }
        } onCancel: {
            Task { await self.close() }
        }
    }

    private func authenticate(nonce: String, credential: BridgeCredential, key: DeviceKey) async throws -> BridgeWelcome {
        let subject = switch credential {
        case .ticket(let subject, _, _), .device(let subject, _): subject
        case .approval: key.publicKey.base64EncodedString()
        }
        let statement = ["dsh-remote-bridge/1", target.hostID, target.fingerprint, nonce, subject].joined(separator: "\n")
        let signature = JSON(try key.signature(for: statement).base64EncodedString())
        let message: JSON
        switch credential {
        case .ticket(let ticket, let name, let model):
            let publicKey = JSON(key.publicKey.base64EncodedString())
            message = ["t": "pair", "ticket": JSON(ticket), "key": publicKey, "name": JSON(name), "model": JSON(model), "sig": signature]
        case .device(let device, let name):
            message = ["t": "auth", "device": JSON(device), "name": JSON(name), "sig": signature]
        case .approval(let name, let model):
            message = ["t": "ask", "key": JSON(subject), "name": JSON(name), "model": JSON(model), "sig": signature]
        }
        // Someone has to walk over and approve, so that one waits longer.
        let patience: Duration = if case .approval = credential { .seconds(190) } else { .seconds(10) }
        let deadline = Task {
            try await Task.sleep(for: patience)
            self.finish(.timedOut)
        }
        defer { deadline.cancel() }
        let welcome = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<BridgeWelcome, any Error>) in
                if let ending { return continuation.resume(throwing: ending) }
                admission = continuation
                transmit(message)
            }
        } onCancel: {
            Task { await self.close() }
        }
        startHeartbeat()
        return welcome
    }

    // MARK: Requests

    func call(_ endpoint: String, _ arguments: JSON = [:], timeout: Duration = .seconds(60)) async throws -> JSON {
        if let ending { throw ending }
        let id = nextID
        nextID += 1
        let deadline = Task {
            try await Task.sleep(for: timeout)
            self.abandon(id, with: BridgeError.timedOut)
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { return continuation.resume(throwing: CancellationError()) }
                sinks[id] = .call(continuation)
                transmit(["t": "call", "id": JSON(id), "ep": JSON(endpoint), "args": arguments])
            }
        } onCancel: {
            Task { await self.abandon(id, with: CancellationError()) }
        }
    }

    func open(_ endpoint: String, _ arguments: JSON = [:]) throws -> BridgeStream {
        if let ending { throw ending }
        let id = nextID
        nextID += 1
        let (items, continuation) = AsyncThrowingStream<JSON, any Error>.makeStream()
        continuation.onTermination = { [weak self] reason in
            guard case .cancelled = reason, let self else { return }
            Task { await self.abandon(id, with: CancellationError()) }
        }
        sinks[id] = .stream(continuation)
        transmit(["t": "open", "id": JSON(id), "ep": JSON(endpoint), "args": arguments])
        return BridgeStream(id: id, items: items)
    }

    func send(_ value: JSON, to stream: BridgeStream) {
        guard sinks[stream.id] != nil else { return }
        transmit(["t": "up", "id": JSON(stream.id), "v": value])
    }

    private func abandon(_ id: Int, with error: any Error) {
        guard let sink = sinks.removeValue(forKey: id) else { return }
        transmit(["t": "cancel", "id": JSON(id)])
        settle(sink, with: error)
    }

    private func settle(_ sink: Sink, with error: any Error) {
        switch sink {
        case .call(let continuation): continuation.resume(throwing: error)
        case .stream(let continuation): continuation.finish(throwing: error)
        }
    }

    // MARK: Lifetime

    func close() { finish(.closed) }

    /// Suspends until the connection ends and returns why.
    func waitUntilClosed() async -> BridgeError {
        await withCheckedContinuation { continuation in
            if let ending { continuation.resume(returning: ending) } else { closeWaiters.append(continuation) }
        }
    }

    /// Asks the Mac for a sign of life. Used after the app returns from the
    /// background, when a dead socket can still look open.
    func isAlive(within limit: Duration) async -> Bool {
        guard ending == nil else { return false }
        let asked = ContinuousClock.now
        ping()
        while ContinuousClock.now - asked < limit {
            if ending != nil { return false }
            if lastHeard >= asked { return true }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return lastHeard >= asked
    }

    private func startHeartbeat() {
        Task { [weak self] in
            while let self, await self.beat() { try? await Task.sleep(for: .seconds(15)) }
        }
    }

    private func beat() -> Bool {
        guard ending == nil else { return false }
        if ContinuousClock.now - lastHeard > .seconds(40) {
            finish(.closed)
            return false
        }
        ping()
        return true
    }

    private func ping() {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .ping)
        metadata.setPongHandler(queue) { [weak self] error in
            guard error == nil else { return }
            self?.assumeIsolated { $0.lastHeard = .now }
        }
        socket.send(content: Data([1]), contentContext: .init(identifier: "ping", metadata: [metadata]), completion: .idempotent)
    }

    private func finish(_ error: BridgeError) {
        guard ending == nil else { return }
        ending = error
        socket.stateUpdateHandler = nil
        socket.cancel()
        if hello == nil { hello = .failure(error) }
        greeting?.resume(throwing: error)
        greeting = nil
        admission?.resume(throwing: error)
        admission = nil
        let open = sinks.values
        sinks.removeAll()
        joinersChanged.finish()
        for sink in open { settle(sink, with: error) }
        for waiter in closeWaiters { waiter.resume(returning: error) }
        closeWaiters.removeAll()
    }

    // MARK: Socket

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready: receiveNext()
        case .failed: finish(certificate.isWrong ? .wrongCertificate : hello == nil ? .unreachable : .closed)
        case .waiting where certificate.isWrong: finish(.wrongCertificate)
        // `waiting` means Network.framework will retry on its own; for one of
        // several addresses it is a failure, and the caller has its own retry.
        case .waiting: finish(.unreachable)
        case .cancelled: finish(.closed)
        default: break
        }
    }

    private func receiveNext() {
        socket.receiveMessage { [weak self] data, context, _, error in
            self?.assumeIsolated { $0.received(data, context: context, failed: error != nil) }
        }
    }

    private func received(_ data: Data?, context: NWConnection.ContentContext?, failed: Bool) {
        guard ending == nil else { return }
        let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
        guard !failed, let metadata, metadata.opcode != .close else { return finish(.closed) }
        lastHeard = .now
        if let data, metadata.opcode == .text || metadata.opcode == .binary {
            let text = metadata.opcode == .binary ? try? (data as NSData).decompressed(using: .zlib) as Data : data
            guard let text, let message = try? JSON(data: text) else { return finish(.failed("DSH sent something this app can't read.")) }
            handle(message)
        }
        if ending == nil { receiveNext() }
    }

    private func handle(_ message: JSON) {
        switch message.t.string {
        case "item":
            if let id = message.id.int, case .stream(let continuation)? = sinks[id] { continuation.yield(message.v) }
        case "ok":
            if let id = message.id.int, case .call(let continuation)? = sinks.removeValue(forKey: id) { continuation.resume(returning: message.v) }
        case "end":
            if let id = message.id.int, case .stream(let continuation)? = sinks.removeValue(forKey: id) { continuation.finish() }
        case "err":
            guard let id = message.id.int, let sink = sinks.removeValue(forKey: id) else { return }
            settle(sink, with: BridgeError.remote(code: message.e.code.string ?? "", message: message.e.message.string ?? "DSH could not do that."))
        case "hello":
            guard hello == nil else { return }
            guard message.v.int == 1 else { return finish(.failed("Update DSH Remote or its plug-in on your computer: they speak different versions.")) }
            guard message.host.string == target.hostID, let nonce = message.nonce.string else { return finish(.wrongCertificate) }
            hello = .success(nonce)
            greeting?.resume(returning: nonce)
            greeting = nil
        case "ready":
            guard let device = message.device.string else { return finish(.closed) }
            admission?.resume(returning: BridgeWelcome(deviceID: device, info: message.info))
            admission = nil
        case "requests": joinersChanged.yield(message.v)
        case "denied":
            finish(.denied(code: message.code.string ?? "", message: message.message.string ?? "Your computer refused the connection."))
        default: break
        }
    }

    private func transmit(_ message: JSON) {
        guard ending == nil else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        socket.send(
            content: message.encoded(),
            contentContext: .init(identifier: "text", metadata: [metadata]),
            completion: .contentProcessed { [weak self] error in
                guard error != nil else { return }
                self?.assumeIsolated { $0.finish(.closed) }
            }
        )
    }
}

/// Written on the TLS queue and read on the same queue once the handshake fails.
private final class CertificateVerdict: @unchecked Sendable {
    private let lock = NSLock()
    private var wrong = false
    func markWrong() { lock.withLock { wrong = true } }
    var isWrong: Bool { lock.withLock { wrong } }
}
