import SwiftUI

extension ChatActivityStatus {
    var label: LocalizedStringResource {
        switch self {
        case .working: "Working"
        case .waiting: "Waiting for you"
        case .finished: "Finished"
        case .failed: "Failed"
        }
    }

    var symbol: String {
        switch self {
        case .working: "circle.dotted"
        case .waiting: "questionmark.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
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

    var isLive: Bool { self == .working || self == .waiting }
}

struct ChatActivitySymbol: View {
    let status: ChatActivityStatus?

    var body: some View {
        Image(systemName: status?.symbol ?? "circle.dotted")
            .font(.title2)
            .foregroundStyle(status?.color ?? Theme.link)
            .accessibilityLabel(status.map { Text($0.label) } ?? Text("DSH Remote"))
    }
}

struct ChatActivityLockScreenView: View {
    let payload: ChatActivityPayload

    var body: some View {
        HStack(spacing: 12) {
            ChatActivitySymbol(status: payload.status)
            VStack(alignment: .leading, spacing: 3) {
                Text(payload.title).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    Text(payload.status.label)
                    if payload.status.isLive {
                        Text(payload.startDate, style: .timer).monospacedDigit()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryLabel)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .contentColors()
        .accessibilityElement(children: .combine)
    }
}

struct ChatActivityExpandedView: View {
    let payload: ChatActivityPayload

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ChatActivitySymbol(status: payload.status)
                Text(payload.title).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                if payload.status.isLive {
                    // A timer asks for all the width it can get, which would cut the title short.
                    Text(payload.startDate, style: .timer)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 64, alignment: .trailing)
                }
            }
            Text(payload.status.label).font(.subheadline).foregroundStyle(Theme.secondaryLabel)
        }
        .contentColors()
        .accessibilityElement(children: .combine)
    }
}

struct ChatActivityCompactTrailingView: View {
    let payload: ChatActivityPayload

    var body: some View {
        if payload.status.isLive {
            Text(payload.startDate, style: .timer)
                .font(.caption)
                .monospacedDigit()
                // The closed iPhone Duo stands the island on its side, about 37 points wide.
                .lineLimit(1).minimumScaleFactor(0.5)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 64)
        } else {
            ChatActivitySymbol(status: payload.status)
        }
    }
}
