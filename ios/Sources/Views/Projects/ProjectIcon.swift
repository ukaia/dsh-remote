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
}

struct ProjectIcon: View {
    let projectID: String
    var isCircled = false
    @AppStorage private var saved: Data?
    @ScaledMetric(relativeTo: .body) private var size = 28

    init(projectID: String, isCircled: Bool = false) {
        self.projectID = projectID
        self.isCircled = isCircled
        _saved = AppStorage(ProjectLook.key(projectID))
    }

    var body: some View {
        let look = saved.flatMap { try? JSONDecoder().decode(ProjectLook.self, from: $0) } ?? .standard(for: projectID)
        Group {
            if isCircled {
                Image(systemName: look.symbol).font(.footnote.weight(.semibold)).frame(width: size, height: size).background(look.color.opacity(0.18), in: .circle)
            } else {
                Image(systemName: look.symbol)
            }
        }
        .foregroundStyle(look.color).accessibilityHidden(true)
    }
}

struct ProjectIconPicker: View {
    let project: Project
    @AppStorage private var saved: Data?
    @Environment(\.dismiss) private var dismiss

    init(project: Project) {
        self.project = project
        _saved = AppStorage(ProjectLook.key(project.id))
    }

    private var look: ProjectLook { saved.flatMap { try? JSONDecoder().decode(ProjectLook.self, from: $0) } ?? .standard(for: project.id) }
    private func save(_ change: (inout ProjectLook) -> Void) { var next = look; change(&next); saved = try? JSONEncoder().encode(next) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    HStack(spacing: 12) {
                        ForEach(ProjectLook.tints.indices, id: \.self) { tint in
                            Button { save { $0.tint = tint } } label: {
                                Circle().fill(ProjectLook.tints[tint]).padding(4).overlay { if look.tint == tint { Circle().strokeBorder(Theme.label, lineWidth: 2) } }
                                    .frame(maxWidth: 40).aspectRatio(1, contentMode: .fit)
                            }
                            .accessibilityLabel("Color \(tint + 1)").accessibilityAddTraits(look.tint == tint ? .isSelected : [])
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 12)], spacing: 12) {
                        ForEach(ProjectLook.symbols, id: \.self) { symbol in
                            Button { save { $0.symbol = symbol } } label: {
                                Image(systemName: symbol).font(.title3).foregroundStyle(look.symbol == symbol ? look.color : Theme.secondaryLabel)
                                    .frame(width: 52, height: 52).background(look.symbol == symbol ? look.color.opacity(0.18) : Theme.inset, in: .circle)
                            }
                            .accessibilityAddTraits(look.symbol == symbol ? .isSelected : [])
                        }
                    }
                }
                .buttonStyle(.plain).padding(20)
            }
            .navigationTitle(project.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
