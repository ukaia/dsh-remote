import AppIntents
import SwiftUI

extension ChatActivityStatus {
    /// Beside the text, so the color is never the only sign. Working has the running timer instead.
    var symbol: String? {
        switch self {
        case .working: nil
        case .waiting: "exclamationmark.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .working: Theme.link
        case .waiting: Theme.warning
        case .finished: Theme.success
        case .failed: Theme.danger
        }
    }
}

extension ChatActivityPayload {
    /// The color of the chat's project, as in the chat list. Outside projects, that of text, as the narwhal has elsewhere.
    var color: Color {
        guard let tint, ProjectLook.tints.indices.contains(tint) else { return Theme.label }
        return ProjectLook.tints[tint]
    }

    var summary: Text {
        switch status {
        case .working: Text("Working")
        case .finished: Text("Finished")
        case .failed: Text("Stopped with an error")
        case .waiting:
            switch answer {
            case .sending: Text("Sending your answer…")
            case .failed: Text("Not sent. Open the chat to answer.")
            case nil: if let tool { Text("\(ToolNames.title(tool)) needs your OK") } else { Text("Waiting for you") }
            }
        }
    }
}

/// The narwhal in the color of the chat's project. What state the chat is in is shown beside the text.
struct ChatActivityMark: View {
    let color: Color
    var size: CGFloat = 44

    var body: some View {
        Image(decorative: "Narwhal").resizable().scaledToFit()
            .frame(width: size * 0.64)
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.18), in: .circle)
    }
}

/// Counts while the turn runs or waits. Afterwards it says how long the turn took, when that is known.
struct ChatActivityTime: View {
    let payload: ChatActivityPayload

    var body: some View {
        switch payload.status {
        case .working, .waiting:
            // A timer asks for all the width it can get, so its container has to limit it.
            Text(payload.startDate, style: .timer).monospacedDigit().multilineTextAlignment(.trailing)
        case .finished, .failed:
            if let seconds = payload.seconds {
                Text(Duration.seconds(seconds), format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
            }
        }
    }
}

/// What an approval is about, in place of saying that there is one, which the buttons do.
struct ChatActivityAsk: View {
    let payload: ChatActivityPayload
    let what: String

    private var isCommand: Bool { ToolNames.symbol(payload.tool ?? "") == "terminal" }

    var body: some View {
        Group {
            if isCommand {
                Text(what).monospaced()
            } else {
                Text("\(ToolNames.title(payload.tool ?? "")): \(what)").truncationMode(.middle)
            }
        }
        .lineLimit(1)
        .accessibilityLabel(Text("\(payload.summary): \(what)"))
    }
}

/// The time sits beside the title, so what is being asked has the whole width below.
struct ChatActivityHeadline: View {
    let payload: ChatActivityPayload

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(payload.title).font(.headline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                ChatActivityTime(payload: payload)
                    .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: 64, alignment: .trailing)
            }
            .foregroundStyle(Theme.label)
            HStack(spacing: 4) {
                if let symbol = payload.status.symbol {
                    Image(systemName: symbol).foregroundStyle(payload.status.color).accessibilityHidden(true)
                }
                // Amber and green are too faint for words on a light tile.
                Group {
                    if payload.answer == nil, payload.status == .waiting, let what = payload.what {
                        ChatActivityAsk(payload: payload, what: what)
                    } else {
                        payload.summary.lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .foregroundStyle(payload.status == .waiting || payload.status == .failed ? Theme.label : Theme.secondaryLabel)
            }
            .font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Deny comes first and Allow is the filled one, as on the card in the chat.
struct ChatActivityButtons: View {
    let host: String
    let approval: String

    var body: some View {
        HStack(spacing: 10) {
            Button(intent: AnswerApprovalIntent(host: host, approval: approval, allows: false)) {
                Text("Deny").frame(maxWidth: .infinity)
            }
            .buttonStyle(.dsh)
            Button(intent: AnswerApprovalIntent(host: host, approval: approval, allows: true)) {
                Text("Allow Once").frame(maxWidth: .infinity)
            }
            .buttonStyle(.dshProminent)
        }
        .controlSize(.small).lineLimit(1).minimumScaleFactor(0.7)
        // Shows that a tap was taken. Starting the app for it can take a few seconds.
        .invalidatableContent()
    }
}

/// The Lock Screen tile and the expanded island. Neither can be taller than 160 points, and the island
/// also has to go around the camera, so there is room for little more than one row above the buttons.
struct ChatActivityTile: View {
    let payload: ChatActivityPayload
    /// The island has the camera above all this, which leaves it less.
    var reasonLines = 2
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                ChatActivityMark(color: payload.color)
                ChatActivityHeadline(payload: payload)
            }
            .accessibilityElement(children: .combine)
            if payload.answerable != nil, let why = payload.why {
                Text(why).font(.footnote).foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(textSize > .large ? 1 : reasonLines).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let approval = payload.answerable { ChatActivityButtons(host: payload.host, approval: approval) }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

/// The right end of the island: the timer, or what happened once it needs a look.
struct ChatActivityCompactTrailingView: View {
    let payload: ChatActivityPayload

    var body: some View {
        if let symbol = payload.status.symbol {
            Image(systemName: symbol).foregroundStyle(payload.status.color).accessibilityLabel(payload.summary)
        } else {
            ChatActivityTime(payload: payload)
                .font(.caption)
                // The closed iPhone Duo stands the island on its side, about 37 points wide.
                .lineLimit(1).minimumScaleFactor(0.5)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 64)
        }
    }
}

/// The narwhal alone, or the symbol when there is no room for both.
struct ChatActivityMinimalView: View {
    /// Nil when the tile cannot be read.
    let payload: ChatActivityPayload?
    var showsSymbol = true

    var body: some View {
        if showsSymbol, let status = payload?.status, let symbol = status.symbol {
            Image(systemName: symbol).foregroundStyle(status.color)
        } else {
            Image(decorative: "Narwhal").resizable().scaledToFit().frame(width: 22).foregroundStyle(payload?.color ?? Theme.label)
        }
    }
}
