import Observation
import SwiftUI

enum AppTab: String, Hashable { case chats, projects, manage }

enum ChatRoute: Hashable {
    case chat(String)
    case new(projectID: String?, token: UUID)

    static func new(in projectID: String?) -> ChatRoute { .new(projectID: projectID, token: UUID()) }
}

/// Where one window is. Each window keeps its own.
@MainActor @Observable
final class Router {
    var tab = AppTab.chats
    var chat: ChatRoute?
    var projectID: String?

    func open(_ route: ChatRoute) {
        tab = .chats
        chat = route
    }
}
