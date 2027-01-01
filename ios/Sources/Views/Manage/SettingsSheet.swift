import SwiftUI

enum SettingsPage: String, Hashable, CaseIterable, Identifiable {
    case plugins, servers, schedules, models, settings, mac, notifications
    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .plugins: "Plug-ins"
        case .servers: "MCP Servers"
        case .schedules: "Schedules"
        case .models: "Models and Keys"
        case .settings: "DSH Settings"
        case .mac: "This Computer"
        case .notifications: "Notifications"
        }
    }

    var symbol: String {
        switch self {
        case .plugins: "puzzlepiece.extension"
        case .servers: "point.3.connected.trianglepath.dotted"
        case .schedules: "calendar.badge.clock"
        case .models: "cpu"
        case .settings: "gearshape"
        case .mac: "desktopcomputer"
        case .notifications: "bell"
        }
    }
}

struct SettingsSheet: View {
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 10) {
                        Narwhal(width: 40, relativeTo: .title2).foregroundStyle(Theme.label).frame(width: 76, height: 76).background(Theme.inset, in: .circle)
                        Text(session.name).font(.headline)
                        HStack(spacing: 6) { StatusDot(status: session.status); Text(session.status.label).font(.footnote).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                if !session.isOnline { Section { ConnectionNotice() } }
                Section("DSH") { rows([.models, .settings]) }
                Section("Tools") { rows([.plugins, .servers, .schedules]) }
                if Notifications.shared.isAvailable { Section("This device") { rows([.notifications]) } }
                Section { rows([.mac]) } header: { Text("Connection") } footer: { if !session.version.isEmpty { Text("Plug-in \(session.version)") } }
            }
            .listCanvas()
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .navigationDestination(for: SettingsPage.self) { SettingsDetail(page: $0) }
        }
        .presentationDetents([.large])
    }

    private func rows(_ pages: [SettingsPage]) -> some View {
        ForEach(pages) { page in
            NavigationLink(value: page) { Label { Text(page.title) } icon: { Image(systemName: page.symbol).foregroundStyle(Theme.label) } }
        }
    }
}

private struct SettingsDetail: View {
    let page: SettingsPage

    var body: some View {
        Group {
            switch page {
            case .plugins: PluginsView()
            case .servers: ServersView()
            case .schedules: SchedulesView()
            case .models: ModelsView()
            case .settings: SettingsListView()
            case .mac: MacDetailsView()
            case .notifications: NotificationsView()
            }
        }
        .navigationTitle(Text(page.title)).navigationBarTitleDisplayMode(.inline)
    }
}

struct MacDetailsView: View {
    @Environment(MacSession.self) private var session
    @Environment(AppModel.self) private var app
    @State private var runner = ActionRunner()
    @State private var revision = 0
    @State private var isForgetting = false
    @State private var isPairing = false
    @State private var name = ""
    @State private var address = ""

    var body: some View {
        List {
            Section {
                LabeledContent("Name") { TextField("Name", text: $name).multilineTextAlignment(.trailing).onSubmit(save) }
                LabeledContent("Status") { HStack { StatusDot(status: session.status); Text(session.status.label) } }
            }
            Section {
                if let connection = session.connection { LabeledContent("Address", value: connection.address) }
                LabeledContent("Port") { Text(session.mac.port, format: .number.grouping(.never)) }
                LabeledContent("Encryption", value: "TLS 1.3, pinned certificate")
                TextField("Another address", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).onSubmit(save)
            } header: { Text("Connection") } footer: { Text("Add a VPN name or address to connect away from home.") }
            if session.isOnline {
                LoadingView(id: revision, isInList: true) { try await session.call("bridge/status") } content: { status in
                    Section("Paired devices") {
                        ForEach(devices(in: status)) { device in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                    if device.isThis { Text("This device").font(.footnote).foregroundStyle(.tint) } else if device.isOnline { Text("Connected").font(.footnote).foregroundStyle(.green) } else if let date = device.lastSeen {
                                        Text("Last seen \(date, format: .relative(presentation: .named))").font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .swipeActions {
                                if !device.isThis {
                                    Button("Remove", systemImage: "trash", role: .destructive) {
                                        runner.run { try await session.call("bridge/revoke", ["id": JSON(device.id)]); revision += 1 }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if session.isOnline { DSHVersionSection() }
            Section { Button { isPairing = true } label: { Text("Pair Again").foregroundStyle(Theme.label) } } footer: { Text("Scan a new code if this computer stops accepting this device. It replaces the old pairing.") }
            Section { Button("Forget This Computer", role: .destructive) { isForgetting = true } }
        }
        .listCanvas()
        .sheet(isPresented: $isPairing) { AddMacView(again: session) }
        .onAppear { name = session.mac.name; address = session.mac.extraHost ?? "" }
        .onDisappear(perform: save)
        .confirmationDialog("Forget \(session.name)?", isPresented: $isForgetting, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await app.forget(session) } }
        } message: { Text("You will need a new pairing code to connect again. Nothing in DSH is deleted.") }
        .errorAlert(runner)
    }

    private struct Device: Identifiable { var id: String; var name: String; var isOnline: Bool; var isThis: Bool; var lastSeen: Date? }

    private func devices(in status: JSON) -> [Device] {
        status.devices.array.compactMap { item in
            item.id.string.map { Device(id: $0, name: item.name.string ?? "iPhone", isOnline: item.online.bool ?? false, isThis: $0 == session.mac.deviceID, lastSeen: item.lastSeenAt.date) }
        }
    }

    private func save() {
        var mac = session.mac
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let host = address.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { mac.name = trimmed }
        mac.extraHost = host.isEmpty ? nil : host
        if mac != session.mac, app.sessions.contains(where: { $0 === session }) { session.update(mac) }
    }
}

/// Which DSH the Mac runs, and whether DeepSeek has a newer one. Plug-ins before 1.0.4 cannot say, so nothing shows.
private struct DSHVersionSection: View {
    @Environment(MacSession.self) private var session
    @State private var version: JSON?

    var body: some View {
        Group {
            if let version, let installed = version.installed.string {
                Section {
                    LabeledContent("Version", value: installed)
                    if let latest = version.latest.string {
                        if version.newer.bool == true {
                            LabeledContent("Newest", value: latest)
                        } else {
                            LabeledContent("Updates", value: "Up to date")
                        }
                    } else {
                        LabeledContent("Updates", value: "Couldn't check")
                    }
                } header: { Text("DeepSeek Harness") } footer: {
                    if version.newer.bool == true {
                        Text(version.latestTested.bool == true
                             ? "A newer DSH is available. Update it on your computer."
                             : "A newer DSH is available. DSH Remote hasn't been tested with it yet, so some things may stop working after you update.")
                    } else if version.installedTested.bool == false {
                        Text("DSH Remote hasn't been tested with this version of DSH.")
                    }
                }
            }
        }
        .task(id: session.isOnline) { version = try? await session.call("bridge/dshVersion", timeout: .seconds(15)) }
    }
}
