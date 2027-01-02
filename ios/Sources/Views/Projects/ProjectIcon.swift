import SwiftUI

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
                Image(systemName: look.symbol).font(.footnote.weight(.semibold)).frame(width: size, height: size)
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
    init(project: Project) {
        self.project = project
        _saved = AppStorage(ProjectLook.key(project.id))
    }

    private var look: ProjectLook { saved.flatMap { try? JSONDecoder().decode(ProjectLook.self, from: $0) } ?? .standard(for: project.id) }
    private func save(_ change: (inout ProjectLook) -> Void) { var next = look; change(&next); saved = try? JSONEncoder().encode(next) }

    var body: some View {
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
        .background(Theme.base, ignoresSafeAreaEdges: .all)
        .navigationTitle("Icon").navigationBarTitleDisplayMode(.inline)
    }
}
