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
            let payload = ChatActivityPayload.open(context.state, attributes: context.attributes)
            Group {
                if let payload {
                    // The margin Apple uses for Live Activities, which lines up with notifications.
                    ChatActivityTile(payload: payload).padding(14)
                } else {
                    Label("Open DSH Remote to see this chat.", systemImage: "circle.dotted")
                        .font(.subheadline)
                        .padding()
                        .contentColors()
                }
            }
            .widgetURL(payload?.deepLink ?? context.attributes.deepLink)
        } dynamicIsland: { context in
            let payload = ChatActivityPayload.open(context.state, attributes: context.attributes)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    if let payload {
                        ChatActivityTile(payload: payload, reasonLines: 1)
                    } else {
                        Text("Open DSH Remote to see this chat.").font(.caption)
                    }
                }
            } compactLeading: {
                ChatActivityMinimalView(payload: payload, showsSymbol: false)
            } compactTrailing: {
                if let payload { ChatActivityCompactTrailingView(payload: payload) }
            } minimal: {
                ChatActivityMinimalView(payload: payload)
            }
            .keylineTint(payload?.color ?? Theme.label)
            .widgetURL(payload?.deepLink ?? context.attributes.deepLink)
        }
    }
}
