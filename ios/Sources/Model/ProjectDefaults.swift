import Foundation

/// What this device remembers about a project. DSH keeps no settings of its own for one.
struct ProjectDefaults: Codable, Equatable {
    /// What new chats started here begin with. Nil follows DSH's own default.
    var model: ModelChoice?
    var permission: String?
    var isQuiet = false

    private static func key(_ id: String) -> String { "projectDefaults." + id }

    static func load(_ id: String) -> ProjectDefaults {
        UserDefaults.standard.data(forKey: key(id)).flatMap { try? JSONDecoder().decode(ProjectDefaults.self, from: $0) } ?? ProjectDefaults()
    }

    func save(_ id: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(id))
    }
}
