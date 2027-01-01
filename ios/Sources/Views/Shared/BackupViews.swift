import SwiftUI

/// Macs known from iCloud, offered on the welcome screen of a new device.
struct BackedUpMacs: View {
    @Environment(AppModel.self) private var app
    @State private var joining: BackedUpMac?

    var body: some View {
        VStack(spacing: 10) {
            if !app.backedUp.isEmpty {
                Text("From iCloud").font(.footnote).foregroundStyle(.secondary)
                ForEach(app.backedUp) { mac in
                    Button { joining = mac } label: {
                        Label(mac.name, systemImage: "desktopcomputer").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.dsh).controlSize(.large)
                }
            }
        }
        .sheet(item: $joining) { JoinView(mac: $0) }
        .onAppear { app.refreshBackup() }
    }
}

/// The same list as a section of the Macs sheet.
struct BackedUpSection: View {
    @Environment(AppModel.self) private var app
    @State private var joining: BackedUpMac?

    var body: some View {
        Group {
            if !app.backedUp.isEmpty {
                Section("From iCloud") {
                    ForEach(app.backedUp) { mac in
                        Button { joining = mac } label: {
                            Label(mac.name, systemImage: "icloud").foregroundStyle(Theme.label)
                        }
                    }
                }
            }
        }
        .sheet(item: $joining) { JoinView(mac: $0) }
    }
}

/// Waits for the owner to let this device in, showing the code they should see.
private struct JoinView: View {
    let mac: BackedUpMac
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var key: DeviceKey?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let key {
                        Text(approvalCode(for: key.publicKey))
                            .font(.largeTitle.monospacedDigit().bold()).kerning(4)
                    }
                    Text("Approve this device on \(mac.name): in DSH under Settings, iPhone Remote, or in DSH Remote on a device that is already paired. Check that the code matches.")
                        .multilineTextAlignment(.center)
                    if let failure {
                        Text(failure).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Try Again") { attempt += 1 }.buttonStyle(.dshProminent)
                    } else {
                        ProgressView("Waiting for approval")
                    }
                }
                .padding(24).frame(maxWidth: 480).frame(maxWidth: .infinity)
            }
            .navigationTitle("Connect").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .task(id: attempt) {
            failure = nil
            do {
                let key = try key ?? DeviceKey.generate()
                self.key = key
                try await app.join(mac, key: key)
                dismiss()
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

extension View {
    /// Asked once, after the first Mac is paired.
    func backupOffer() -> some View { modifier(BackupOffer()) }
    /// Lets the owner answer a device that is asking to be let in.
    func joinerAlert() -> some View { modifier(JoinerAlert()) }
}

private struct BackupOffer: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        @Bindable var app = app
        content.alert("Back up your computers to iCloud?", isPresented: $app.isOfferingBackup) {
            Button("Back Up") { app.setBackup(true) }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Your other devices will see them and can ask to connect. No key is stored in iCloud, so each one still needs your approval.")
        }
    }
}

private struct JoinerAlert: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var runner = ActionRunner()
    /// Put off with Later, so it does not come back at once.
    @State private var postponed: Set<String> = []

    private var next: (MacSession, Joiner)? {
        for session in app.sessions {
            if let joiner = session.joiners.first(where: { !postponed.contains($0.id) }) { return (session, joiner) }
        }
        return nil
    }

    func body(content: Content) -> some View {
        content
            .alert("Let a new device in?", isPresented: Binding { next != nil } set: { _ in }, presenting: next.map { Asking(session: $0.0, joiner: $0.1) }) { asking in
                Button("Approve") { runner.run { try await asking.session.answer(asking.joiner, approve: true) } }
                Button("Deny", role: .destructive) { runner.run { try await asking.session.answer(asking.joiner, approve: false) } }
                Button("Later", role: .cancel) { postponed.insert(asking.joiner.id) }
            } message: { asking in
                Text("\(asking.joiner.name) wants full control of DSH on \(asking.session.name). Approve only if it shows the code \(asking.joiner.code).")
            }
            .errorAlert(runner)
    }

    private struct Asking {
        let session: MacSession
        let joiner: Joiner
    }
}
