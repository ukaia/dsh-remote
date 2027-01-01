import SwiftUI
import WidgetKit

@main
struct DSHRemoteLiveActivities: WidgetBundle {
    var body: some Widget {
        ChatActivityWidget()
    }
}

struct ChatActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ChatActivityAttributes.self) { context in
            Group {
                if let payload = ChatActivityPayload.open(context.state, attributes: context.attributes) {
                    // The margin Apple uses for Live Activities, which lines up with notifications.
                    ChatActivityTile(payload: payload).padding(14)
                } else {
                    Label("Open DSH Remote to see this chat.", systemImage: "circle.dotted")
                        .font(.subheadline)
                        .padding()
                        .contentColors()
                }
            }
            .widgetURL(context.attributes.deepLink)
        } dynamicIsland: { context in
            let payload = ChatActivityPayload.open(context.state, attributes: context.attributes)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    if let payload {
                        ChatActivityTile(payload: payload)
                    } else {
                        Text("Open DSH Remote to see this chat.").font(.caption)
                    }
                }
            } compactLeading: {
                ChatActivityMinimalView(status: payload?.status ?? .working, showsSymbol: false)
            } compactTrailing: {
                if let payload { ChatActivityCompactTrailingView(payload: payload) }
            } minimal: {
                ChatActivityMinimalView(status: payload?.status ?? .working)
            }
            .keylineTint((payload?.status ?? .working).color)
            .widgetURL(context.attributes.deepLink)
        }
    }
}
