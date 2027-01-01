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
            if let payload = ChatActivityPayload.open(context.state, attributes: context.attributes) {
                ChatActivityLockScreenView(payload: payload)
                    .widgetURL(context.attributes.deepLink)
            } else {
                ContentUnavailableView(
                    "DSH Remote",
                    systemImage: "circle.dotted",
                    description: Text("Open the app to restore this activity.")
                )
                .widgetURL(context.attributes.deepLink)
            }
        } dynamicIsland: { context in
            let payload = ChatActivityPayload.open(context.state, attributes: context.attributes)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    if let payload {
                        ChatActivityExpandedView(payload: payload)
                    } else {
                        Text("Open DSH Remote to restore this activity.").font(.caption)
                    }
                }
            } compactLeading: {
                ChatActivitySymbol(status: payload?.status)
            } compactTrailing: {
                if let payload {
                    ChatActivityCompactTrailingView(payload: payload)
                }
            } minimal: {
                ChatActivitySymbol(status: payload?.status)
            }
            .widgetURL(context.attributes.deepLink)
        }
    }
}
