import Observation
import SwiftUI

enum ChatRoute: Hashable {
    case chat(String)
    case new(projectID: String?, token: UUID)

    static func new(in projectID: String?) -> ChatRoute { .new(projectID: projectID, token: UUID()) }
}

/// What the sidebar opens.
enum Place: Hashable {
    case chat(ChatRoute)
    case projects

    static func chat(id: String) -> Place { .chat(.chat(id)) }
}

/// Where one window is. Each window keeps its own.
@MainActor @Observable
final class Router {
    var place: Place? { didSet { if place != oldValue { startedChatID = nil } } }
    /// The chat a new chat became with its first message.
    var startedChatID: String?
    /// What the sidebar marks as open.
    var openPlace: Place? { startedChatID.map(Place.chat(id:)) ?? place }
    /// The project open under Projects, if any.
    var projectPath: [String] = []
    var isShowingSettings = false
    var isShowingActivity = false

    func open(_ route: ChatRoute) {
        isShowingSettings = false
        place = .chat(route)
    }
}
