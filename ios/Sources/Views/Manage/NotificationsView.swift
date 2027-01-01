import SwiftUI

struct NotificationsView: View {
    @State private var notifications = Notifications.shared

    var body: some View {
        @Bindable var notifications = notifications
        List {
            Section {
                Toggle("Notifications", isOn: Binding { notifications.isOn } set: { on in Task { await notifications.turn(on: on) } })
            } footer: {
                if let problem = notifications.problem {
                    Text(problem)
                } else {
                    Text("Your computer encrypts each alert so that only this device can read it. It passes through a small relay and Apple on the way.")
                }
            }
            if notifications.isOn {
                Section("Tell me when") {
                    Toggle("A chat needs me", isOn: $notifications.wantsInput)
                    Toggle("A scheduled task finishes", isOn: $notifications.wantsSchedules)
                    Toggle("A longer reply finishes", isOn: $notifications.wantsFinished)
                }
                .onChange(of: [notifications.wantsInput, notifications.wantsSchedules, notifications.wantsFinished]) { notifications.changed() }
            }
        }
        .listCanvas()
    }
}
