import Foundation

/// What the QR code in DSH carries: where the Mac is, the certificate it will
/// present, and a code that works once.
struct PairingLink: Hashable, Sendable, Identifiable {
    var hostID: String
    var name: String
    var port: UInt16
    var hosts: [String]
    var fingerprint: String
    var ticket: String

    var id: String { ticket }

    init?(_ text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }

    init?(url: URL) {
        guard url.scheme == "dshremote", url.host() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let fields = Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
        guard fields["v"] == "1",
              let hostID = fields["id"], !hostID.isEmpty, hostID.count <= 128,
              let port = fields["port"].flatMap(UInt16.init), port > 0,
              let fingerprint = fields["fp"]?.lowercased(), fingerprint.count == 64, fingerprint.allSatisfy(\.isHexDigit),
              let ticket = fields["ticket"], !ticket.isEmpty, ticket.count <= 256 else { return nil }
        let hosts = (fields["hosts"] ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty }
        guard !hosts.isEmpty else { return nil }
        self.hostID = hostID
        self.port = port
        self.fingerprint = fingerprint
        self.ticket = ticket
        self.hosts = Array(hosts.prefix(12))
        let name = String((fields["name"] ?? "").prefix(80))
        self.name = name.isEmpty ? "Computer" : name
    }
}
