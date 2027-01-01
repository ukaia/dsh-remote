import SwiftUI
import UIKit

/// DSH's own colors and shapes, adapted to iOS. The values come from the
/// interface code of DeepSeek Harness, MIT License, Copyright (c) 2026 DeepSeek.
enum Theme {
    static let base = color(0xFFFFFF, 0x151517)
    static let canvas = color(0xF5F6F7, 0x151517)
    /// Half a step from the page, so the two columns read as separate without a hard edge.
    static let sidebar = color(0xF7F8F9, 0x1C1C1F)
    static let selection = color(0xE9EBEE, 0x2E2E32)
    static let raised = color(0xFFFFFF, 0x2C2C2E)
    static let inset = color(0xF5F6F7, 0x353638)
    static let bubble = color(0xEDF3FE, 0x2C2C2E)
    static let code = color(0xF9FAFB, 0x1B1B1C)
    static let inlineCode = color(0xF1F3F5, 0x292929)
    static let outline = color(0x000000, 0xFFFFFF, opacity: (0.10, 0.12))

    static let label = color(0x0F1115, 0xF9FAFB)
    static let secondaryLabel = color(0x61666B, 0xCFD3D6)
    static let tertiaryLabel = color(0x81858C, 0xADB2B8)
    /// Text and symbols on top of `label` or the accent color.
    static let onFill = color(0xFFFFFF, 0x0F1115)

    /// Blue is kept for what is new and for links.
    static let link = color(0x4D6BFE, 0x7AAAFF)
    static let success = color(0x22C55E, 0x22C55E)
    static let warning = color(0xF59E0B, 0xF59E0B)
    static let danger = color(0xEC1313, 0xF25A5A)
    static let added = color(0x01A241, 0x41C977)
    static let addedFill = color(0xE6F4E7, 0x1F3124)
    static let deleted = color(0xBA2723, 0xFA423E)
    static let deletedFill = color(0xFCE6E2, 0x3C1F1B)

    enum Radius {
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let extraLarge: CGFloat = 20
    }

    private static func color(_ light: UInt32, _ dark: UInt32, opacity: (CGFloat, CGFloat) = (1, 1)) -> Color {
        let light = UIColor(hex: light, opacity: opacity.0), dark = UIColor(hex: dark, opacity: opacity.1)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

private extension UIColor {
    convenience init(hex: UInt32, opacity: CGFloat) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: opacity)
    }
}

/// DSH's buttons: solid near-black for the main action, outlined for the rest.
struct DSHButtonStyle: ButtonStyle {
    var isProminent = false
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.medium)
        configuration.label
            .font(size == .small ? .subheadline.weight(.medium) : .body.weight(.medium))
            .padding(.horizontal, size == .small ? 14 : 18).padding(.vertical, 6)
            .frame(minHeight: size == .small ? 34 : size == .large ? 50 : 44)
            .foregroundStyle(isProminent ? Theme.onFill : configuration.role == .destructive ? Theme.danger : Theme.label)
            .background(isProminent ? Theme.label : Theme.raised, in: shape)
            .overlay { if !isProminent { shape.strokeBorder(Theme.outline) } }
            .contentShape(shape)
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

extension ButtonStyle where Self == DSHButtonStyle {
    static var dsh: DSHButtonStyle { DSHButtonStyle() }
    static var dshProminent: DSHButtonStyle { DSHButtonStyle(isProminent: true) }
}

extension View {
    /// A card that floats over the chat, like DSH's composer.
    func floatingCard(cornerRadius: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius).fill(Theme.raised)
                .shadow(color: .black.opacity(0.08), radius: 16, y: 6)
        }
        .overlay { RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.outline).allowsHitTesting(false) }
    }

    /// A flat card inside the chat.
    func flatCard(cornerRadius: CGFloat = Theme.Radius.medium) -> some View {
        background(Theme.code, in: .rect(cornerRadius: cornerRadius))
            .overlay { RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.outline).allowsHitTesting(false) }
    }

    /// DSH's text colors. Only for content: toolbars and tab bars pick their own.
    func contentColors() -> some View {
        foregroundStyle(Theme.label, Theme.secondaryLabel, Theme.tertiaryLabel)
    }

    /// For a menu inside `contentColors`. iOS draws a menu's icons once, and always in the light
    /// version of a color like those in `Theme`, so they came out dark on dark. Its own color adapts.
    func menuIconColors() -> some View { foregroundStyle(Color.primary) }

    func listCanvas() -> some View {
        scrollContentBackground(.hidden).background(Theme.canvas)
            .listItemTint(Theme.secondaryLabel)
    }

    /// The side of a two-column screen where nothing is chosen yet.
    func emptyCanvas() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.base, ignoresSafeAreaEdges: .all)
    }
}
