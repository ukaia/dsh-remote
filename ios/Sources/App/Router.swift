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
    /// A project's folder, opened from its page in the list.
    case files(String)
    case schedules

    static func chat(id: String) -> Place { .chat(.chat(id)) }
}

/// What the list is showing below its first page. A project holds chats, so it is one level further in.
enum SidePage: Hashable {
    case projects
    case project(String)
}

/// Where one window is. Each window keeps its own.
@MainActor @Observable
final class Router {
    var place: Place? { didSet { if place != oldValue { startedChatID = nil; placePath = NavigationPath() } } }
    /// How far into the open page one is: a folder in Files, or a schedule's runs.
    var placePath = NavigationPath()
    /// The new chat the app opens on. It waits without the keyboard.
    private var homeToken = UUID()
    /// The chat a new chat became with its first message.
    var startedChatID: String?
    /// What the sidebar marks as open.
    var openPlace: Place? { startedChatID.map(Place.chat(id:)) ?? place }
    var openChatID: String? { if case .chat(.chat(let id)) = openPlace { id } else { nil } }
    /// How far into Projects the list is.
    var sidePath: [SidePage] = []
    /// The project whose settings are open.
    var settingsProject: String?
    var isShowingSettings = false
    var isShowingActivity = false

    init() { place = .chat(.new(projectID: nil, token: homeToken)) }

    /// The home screen, until its first message is sent.
    var isHome: Bool { startedChatID == nil && place == home }
    private var home: Place { .chat(.new(projectID: nil, token: homeToken)) }

    func goHome() {
        guard !isHome else { return }
        homeToken = UUID()
        place = home
    }

    func open(_ route: ChatRoute) {
        isShowingSettings = false
        place = .chat(route)
    }
}
