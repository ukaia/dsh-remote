import SwiftUI

enum ManagePage: String, Hashable, CaseIterable, Identifiable {
    case plugins, servers, schedules, models, settings, mac
    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .plugins: "Plug-ins"
        case .servers: "MCP Servers"
        case .schedules: "Schedules"
        case .models: "Models and Keys"
        case .settings: "DSH Settings"
        case .mac: "This Mac"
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
        }
    }
}

struct ManageTab: View {
    @Environment(MacSession.self) private var session
    @State private var page: ManagePage?

    var body: some View {
        TwoColumns(selection: page) {
            List(selection: $page) {
                if !session.isOnline { Section { ConnectionNotice() } }
                Section {
                    ForEach(ManagePage.allCases.filter { $0 != .mac }) { page in
                        NavigationLink(value: page) { Label { Text(page.title) } icon: { Image(systemName: page.symbol) } }
                    }
                }
                Section {
                    NavigationLink(value: ManagePage.mac) {
                        Label { Text(session.name) } icon: { Image(systemName: ManagePage.mac.symbol) }
                    }
                } footer: { if !session.version.isEmpty { Text("Bridge plug-in \(session.version)") } }
            }
            .listCanvas()
            .navigationTitle("Manage")
            .toolbar { ToolbarItem(placement: .topBarLeading) { MacMenu() } }
        } detail: {
            if let page {
                NavigationStack { ManageDetail(page: page) }.id(page)
            } else {
                ContentUnavailableView("Choose something to manage", systemImage: "slider.horizontal.3").emptyCanvas()
            }
        }
    }
}

private struct ManageDetail: View {
    let page: ManagePage

    var body: some View {
        Group {
            switch page {
            case .plugins: PluginsView()
            case .servers: ServersView()
            case .schedules: SchedulesView()
            case .models: ModelsView()
            case .settings: SettingsListView()
            case .mac: MacDetailsView()
            }
        }
        .navigationTitle(Text(page.title))
    }
}

struct MacDetailsView: View {
    @Environment(MacSession.self) private var session
    @Environment(AppModel.self) private var app
    @State private var runner = ActionRunner()
    @State private var revision = 0
    @State private var isForgetting = false
    @State private var name = ""
    @State private var address = ""

    var body: some View {
        List {
            Section("Connection") {
                LabeledContent("Status") { HStack { StatusDot(status: session.status); Text(session.status.label) } }
                if let connection = session.connection { LabeledContent("Address", value: connection.address) }
                LabeledContent("Port") { Text(session.mac.port, format: .number.grouping(.never)) }
                LabeledContent("Encryption", value: "TLS 1.3, pinned certificate")
                TextField("Name", text: $name).onSubmit(save)
                TextField("Extra address, such as a VPN name", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).onSubmit(save)
            }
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
            Section { Button("Forget This Mac", role: .destructive) { isForgetting = true } }
        }
        .listCanvas()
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
