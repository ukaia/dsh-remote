import SwiftUI

struct Schedule: Identifiable, Hashable {
    var id: String
    var title: String
    var prompt: String
    var timing: String
    var next: Date?
    var status: String

    init?(_ item: JSON) {
        guard let id = item.id.string else { return nil }
        self.id = id
        title = item.title.string ?? "Schedule"
        prompt = item.prompt.string ?? ""
        next = item.scheduledAt.date
        status = item.status.string ?? "active"
        let time = item.time.string.map(Self.clock) ?? ""
        timing = switch item.kind.string {
        case "daily": String(localized: "Every day at \(time)")
        case "weekly": item.weekdays.array.compactMap(\.int).map(Self.weekday).formatted(.list(type: .and, width: .narrow)) + " · " + time
        case "every": Duration.seconds(item.every_seconds.int ?? item.everySeconds.int ?? 0).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide))
        case "cron": item.expression.string ?? "Cron"
        case "rrule": item.rrule.string ?? "Custom"
        default: String(localized: "Once")
        }
    }

    /// "14:30:00" as this phone writes times.
    static func clock(_ time: String) -> String {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2, let date = Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: parts[0], minute: parts[1])) else { return time }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// DSH counts Monday as 1 and Sunday as 7.
    static func weekday(_ day: Int) -> String { Calendar.current.shortWeekdaySymbols[day % 7] }
}

struct SchedulesView: View {
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var revision = 0
    @State private var isAdding = false
    @State private var rail: CGFloat = 0

    private struct Key: Equatable { var revision: Int; var connection: ObjectIdentifier? }

    var body: some View {
        LoadingView(id: Key(revision: revision, connection: session.connection.map(ObjectIdentifier.init))) {
            try await session.call("schedule/list", ["request": [:]]).items.array.compactMap(Schedule.init)
        } content: { schedules in
            List(schedules) { schedule in
                HStack {
                    NavigationLink { ScheduleHistoryView(schedule: schedule) } label: { VStack(alignment: .leading, spacing: 3) {
                        Text(schedule.title)
                        Text(schedule.timing).font(.subheadline).foregroundStyle(.secondary)
                        if schedule.status == "active", let next = schedule.next { Text("Next: \(next, format: .dateTime.weekday().month().day().hour().minute())").font(.footnote).foregroundStyle(.secondary) }
                        Text(schedule.prompt).font(.footnote).foregroundStyle(.tertiary).lineLimit(2)
                    } }
                    if schedule.status == "ended" { Text("Ended").font(.footnote).foregroundStyle(.secondary) } else {
                        Toggle("Active", isOn: Binding { schedule.status == "active" } set: { active in
                            change(["id": JSON(schedule.id), "action": "update", "patch": ["active": JSON(booleanLiteral: active)]])
                        }).labelsHidden()
                    }
                }
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) { change(["id": JSON(schedule.id), "action": "delete"]) }
                    Button("Run Now", systemImage: "play") { runner.run { try await session.call("schedule/run", ["request": ["id": JSON(schedule.id)]]) } }.tint(.green)
                }
            }
            .listCanvas()
            .overlay { if schedules.isEmpty { ContentUnavailableView("No schedules", systemImage: SettingsPage.schedules.symbol, description: Text("Have DSH do something at a set time.")) } }
            .refreshable { revision += 1 }
        }
        // In the side strip the round button is part of this page, so it is there from the
        // start. A toolbar item is only added after the page appears there and looked like
        // it jumped in.
        .railAction("New Schedule", systemImage: "plus", isDisabled: !session.isOnline, rail: $rail) { isAdding = true }
        .toolbar {
            if rail == 0 {
                ToolbarItem(placement: .topBarTrailing) { Button("New Schedule", systemImage: "plus") { isAdding = true }.disabled(!session.isOnline) }
            }
        }
        .sheet(isPresented: $isAdding) { NewScheduleView { revision += 1 } }
        .errorAlert(runner)
    }

    private func change(_ request: JSON) {
        runner.run {
            defer { revision += 1 }
            try await session.call("schedule/edit", ["request": request])
        }
    }
}

private struct ScheduleHistoryView: View {
    let schedule: Schedule
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router

    private struct Run: Identifiable { var id: String; var date: Date; var chatID: String }

    var body: some View {
        LoadingView(id: schedule.id) { try await load() } content: { runs in
            List {
                Section { Text(schedule.prompt) } header: { Text(schedule.timing) }
                Section("Past runs") {
                    ForEach(runs) { run in
                        Button { router.open(.chat(run.chatID)) } label: {
                            HStack {
                                Text(run.date, format: .dateTime.weekday(.wide).month(.wide).day().hour().minute()).foregroundStyle(Color.primary)
                                Spacer()
                                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                            }
                        }
                    }
                    if runs.isEmpty { Text("No runs yet").foregroundStyle(.secondary) }
                }
            }
            .listCanvas()
        }
        .navigationTitle(schedule.title).navigationBarTitleDisplayMode(.inline)
    }

    private func load() async throws -> [Run] {
        let page = try await session.call("schedule/history", ["request": ["id": JSON(schedule.id), "limit": 50]])
        return page.records.array.compactMap { item in
            guard let id = item.messageId.string, let date = item.deliveredAt.date, let chat = item.targetSessionId.string else { return nil }
            return Run(id: id, date: date, chatID: chat)
        }
    }
}

private struct NewScheduleView: View {
    let created: () -> Void
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var runner = ActionRunner()
    @State private var title = ""
    @State private var prompt = ""
    @State private var repeats = Repeat.daily
    @State private var date = Date.now.addingTimeInterval(3600)
    @State private var weekdays: Set<Int> = [1, 2, 3, 4, 5]
    @State private var projectID: String?

    private enum Repeat: Hashable { case once, daily, weekly }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title)
                    TextField("What should DSH do?", text: $prompt, axis: .vertical).lineLimit(3...8)
                }
                Section {
                    Picker("Repeat", selection: $repeats) { Text("Once").tag(Repeat.once); Text("Every day").tag(Repeat.daily); Text("Chosen days").tag(Repeat.weekly) }
                    if repeats == .weekly {
                        HStack {
                            ForEach(1...7, id: \.self) { day in
                                Toggle(Schedule.weekday(day), isOn: Binding { weekdays.contains(day) } set: { if $0 { weekdays.insert(day) } else { weekdays.remove(day) } })
                                    .toggleStyle(.button).buttonBorderShape(.capsule).font(.caption).lineLimit(1).minimumScaleFactor(0.6)
                            }
                        }
                    }
                    DatePicker("Time", selection: $date, displayedComponents: repeats == .once ? [.date, .hourAndMinute] : .hourAndMinute)
                }
                Section {
                    Picker("Project", selection: $projectID) {
                        Text("None").tag(String?.none)
                        ForEach(session.projects) { Text($0.title).tag(Optional($0.id)) }
                    }
                } footer: { Text("Each run starts a new chat. DSH has to be running on your Mac at that time.") }
            }
            .listCanvas()
            .navigationTitle("New Schedule").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Create", systemImage: "checkmark", action: create).disabled(title.isEmpty || prompt.isEmpty || repeats == .weekly && weekdays.isEmpty || runner.isBusy) }
            }
            .errorAlert(runner)
        }
        .onAppear { projectID = session.projects.first?.id }
    }

    private func create() {
        let zone = JSON(TimeZone.current.identifier)
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        let time = JSON(String(format: "%02d:%02d:00", parts.hour ?? 0, parts.minute ?? 0))
        let timing: JSON = switch repeats {
        case .once: ["kind": "at", "at": JSON(date.formatted(.iso8601))]
        case .daily: ["kind": "daily", "daily": ["time": time, "time_zone": zone]]
        case .weekly: ["kind": "weekly", "weekly": ["time": time, "time_zone": zone, "weekdays": .array(weekdays.sorted().map { JSON($0) })]]
        }
        let place: JSON = projectID.map { ["workspaceId": JSON($0)] } ?? ["cwd": JSON(session.home)]
        runner.run {
            try await session.call("schedule/create", ["request": [
                "title": JSON(title), "prompt": JSON(prompt), "timing": timing,
                "target": ["kind": repeats == .once ? "new_once" : "new", "create": place],
            ]])
            created()
            dismiss()
        }
    }
}
