import SwiftUI

/// The paired Macs: which one is on screen, how each is connected, and the way back when one is not.
struct MacsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            List {
                Section { ForEach(app.sessions) { MacRow(session: $0) } }
                BackedUpSection()
                Section { Button { isAdding = true } label: { Label("Add a Computer", systemImage: "plus").foregroundStyle(Theme.label) } }
                Section {
                    Toggle("Back Up to iCloud", isOn: Binding { app.isBackupOn } set: { app.setBackup($0) })
                } footer: {
                    Text("iCloud Keychain keeps each computer's name, addresses and identity, never a key. A new device still has to be approved. Turning this off deletes the backup on all your devices, which stay paired.")
                }
            }
            .listCanvas()
            .navigationTitle("Computers").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .navigationDestination(for: MacSession.ID.self) { id in
                if let session = app.sessions.first(where: { $0.id == id }) { MacDetailsView().environment(session).navigationTitle(session.name).navigationBarTitleDisplayMode(.inline) }
            }
            .sheet(isPresented: $isAdding) { AddMacView() }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct MacRow: View {
    let session: MacSession
    @Environment(AppModel.self) private var app
    @State private var isPairing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button { app.selectedID = session.id } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "desktopcomputer").font(.title3).foregroundStyle(Theme.label).frame(width: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(session.name).foregroundStyle(Theme.label)
                            HStack(spacing: 6) {
                                StatusDot(status: session.status)
                                Text(session.requests.isEmpty ? session.status.label : "\(session.requests.count) waiting for you").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if app.sessions.count > 1, session.id == app.selected?.id { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.label).accessibilityLabel("On screen") }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Menu("Options", systemImage: "ellipsis") {
                    NavigationLink(value: session.id) { Label("Details", systemImage: "info.circle") }
                    if !session.isOnline { Button("Try Again", systemImage: "arrow.clockwise") { session.reconnect() } }
                    Button("Pair Again", systemImage: "qrcode.viewfinder") { isPairing = true }
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 36, height: 36).contentShape(.rect)
            }
            switch session.status {
            case .offline(let message):
                Text("\(message) Your pairing is fine.").font(.footnote).foregroundStyle(.secondary)
                Button("Try Again") { session.reconnect() }.buttonStyle(.dsh).controlSize(.small)
            case .unpaired:
                Text("This computer no longer accepts this device. Scan a new code to connect again. Your name for it and your settings stay.").font(.footnote).foregroundStyle(.secondary)
                Button("Pair Again") { isPairing = true }.buttonStyle(.dshProminent).controlSize(.small)
            default: EmptyView()
            }
        }
        .padding(.vertical, 6)
        .sheet(isPresented: $isPairing) { AddMacView(again: session) }
    }
}
