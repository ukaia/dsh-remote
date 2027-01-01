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
                    ChatActivityLockScreenView(payload: payload)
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
                DynamicIslandExpandedRegion(.leading) {
                    if let payload { ChatActivityMark(status: payload.status) }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let payload {
                        ChatActivityTime(payload: payload)
                            .font(.title3.weight(.medium))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: 72, minHeight: 44, alignment: .trailing)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let payload {
                        VStack(spacing: 10) {
                            ChatActivityHeadline(payload: payload, showsTime: false).accessibilityElement(children: .combine)
                            if let approval = payload.answerable { ChatActivityButtons(host: payload.host, approval: approval) }
                        }
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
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
