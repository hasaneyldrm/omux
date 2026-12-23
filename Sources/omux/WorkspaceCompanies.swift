import SwiftUI

/// The fork's workspaces on the workspace rail: each a mark of its own above the projects that
/// are in none. A click lists its projects beside the rail; a project dropped on it joins it.
struct WorkspaceCompanies: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var rail = RailState.shared
    @ObservedObject private var home = HomeState.shared
    let named: Bool
    @State private var target: String?

    var body: some View {
        ForEach(store.workspaceNames, id: \.self) { name in
            let projects = store.projects(inWorkspace: name)
            let counts = store.counts(projects.flatMap(\.tabs))
            let active = rail.shownWorkspace == name && !home.shown && !store.showStats
            Button { rail.showWorkspace(name, in: store) } label: {
                HStack(spacing: 6) {
                    CompanyIcon(name: name, projects: projects.count)
                        .overlay(alignment: .bottomTrailing) {
                            if counts.waiting + counts.working > 0 {
                                Circle().fill(counts.waiting > 0 ? WorkspaceStyle.amber : WorkspaceStyle.mint)
                                    .frame(width: 9, height: 9)
                                    .overlay(Circle().stroke(WorkspaceStyle.navigation, lineWidth: 2))
                                    .offset(x: 2, y: 2)
                            }
                        }
                        .frame(width: 41, height: 38)
                        .background(WorkspaceStyle.accent.opacity(active ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 10))
                    if named {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(WorkspaceStyle.ink)
                            Text(counts.on > 0 ? counts.brief : projects.count == 1 ? "1 project" : "\(projects.count) projects")
                                .font(.system(size: 10.5)).foregroundStyle(WorkspaceStyle.muted)
                        }.lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                .overlay(alignment: .leading) {
                    if active { Capsule().fill(WorkspaceStyle.mint).frame(width: 3, height: 25).offset(x: -8) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceLinkStyle(selected: false))
            .help(name + " · " + (counts.total > 0 ? counts.text : "\(projects.count) projects"))
            .accessibilityLabel(name).accessibilityAddTraits(active ? .isSelected : [])
            .overlay { if target == name { RoundedRectangle(cornerRadius: 9).stroke(Color.mint, lineWidth: 2) } }
            .contextMenu { WorkspaceMenu(name: name) }
            .dropDestination(for: String.self) { items, _ in
                guard let value = items.first, value.hasPrefix(ProjectDrag.prefix),
                      let id = UUID(uuidString: String(value.dropFirst(ProjectDrag.prefix.count))) else { return false }
                store.setWorkspace(id, name)
                target = nil
                return true
            } isTargeted: { over in
                if over { target = name } else if target == name { target = nil }
            }
        }
        if !store.workspaceNames.isEmpty { WorkspaceStyle.hairline.frame(height: 1).padding(.vertical, 3) }
    }
}

/// A workspace's mark: its initials on a stack of cards, one behind it per project up to two.
private struct CompanyIcon: View {
    let name: String
    let projects: Int

    var body: some View {
        let hue = ProjectMark.hue(name)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack {
            ForEach((0..<min(projects, 2)).reversed(), id: \.self) { depth in
                let step = CGFloat(depth + 1)
                shape.fill(WorkspaceStyle.navigation)
                    .overlay(shape.fill(hue.opacity(0.10 + 0.05 * (2 - step))))
                    .overlay(shape.strokeBorder(hue.opacity(0.28 + 0.12 * (2 - step)), lineWidth: 1))
                    .offset(x: step * 2.5, y: -step * 2.5)
            }
            shape.fill(WorkspaceStyle.navigation)
                .overlay(shape.fill(hue.opacity(0.2)))
                .overlay(shape.strokeBorder(hue.opacity(0.55), lineWidth: 1))
            Text(ProjectIcons.initials(name))
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(hue)
        }
        .frame(width: 27, height: 27)
        .offset(x: -2, y: 2)
    }
}
