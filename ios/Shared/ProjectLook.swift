import SwiftUI

/// The picture and color that stand for a project. DSH has none, so each project gets one
/// from its id, always the same, until the person picks another on this device.
struct ProjectLook: Codable, Hashable {
    var symbol: String
    var tint: Int

    static let symbols = [
        "folder", "hammer", "cube", "leaf", "bolt", "book.closed", "globe", "terminal", "flask", "puzzlepiece", "paintbrush", "chart.xyaxis.line",
        "gamecontroller", "cart", "heart", "music.note", "camera", "map", "phone", "envelope", "briefcase", "graduationcap", "wrench.adjustable", "sparkles",
    ]
    static let tints: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo, .red]

    var color: Color { Self.tints[tint % Self.tints.count] }

    static func standard(for id: String) -> ProjectLook {
        // Swift's own hash changes with every launch.
        let hash = id.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return ProjectLook(symbol: "folder", tint: Int(hash % UInt64(tints.count)))
    }

    static func key(_ id: String) -> String { "projectLook." + id }

    static func load(_ id: String) -> ProjectLook {
        UserDefaults.standard.data(forKey: key(id)).flatMap { try? JSONDecoder().decode(ProjectLook.self, from: $0) } ?? .standard(for: id)
    }
}
