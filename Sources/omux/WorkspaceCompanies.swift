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
            let active = rail.shownWorkspace == name && (!home.shown || home.company == name) && !store.showStats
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

/// A workspace's mark: its initials on a tile, with the edges of up to two more cards above it,
/// one per project, so it reads as a stack and not as a project.
struct CompanyIcon: View {
    let name: String
    let projects: Int
    var size: CGFloat = 27

    var body: some View {
        let hue = ProjectMark.hue(name)
        let radius = size * 0.28
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let layers = min(projects - 1, 2)
        let step = max(2, size * 0.1)
        ZStack(alignment: .bottom) {
            ForEach(Array((0..<max(0, layers)).reversed()), id: \.self) { depth in
                let inset = CGFloat(depth + 1) * size * 0.12
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hue.opacity(depth == 0 ? 0.34 : 0.18))
                    .frame(width: size - inset * 2, height: size)
                    .offset(y: -CGFloat(depth + 1) * step)
            }
            shape.fill(WorkspaceStyle.navigation)
                .overlay(shape.fill(hue.opacity(0.18)))
                .overlay(shape.strokeBorder(hue.opacity(0.5), lineWidth: 1))
                .overlay {
                    Text(ProjectIcons.initials(name))
                        .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 2)
                        .foregroundStyle(hue)
                }
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size + (layers > 0 ? step * CGFloat(layers) : 0), alignment: .bottom)
        .offset(y: layers > 0 ? step * CGFloat(layers) / 2 : 0)
    }
}

/// Above a workspace's projects in the new UI: its name with a menu to switch workspaces, its
/// counts, and a link to its Home, as a project has above its sessions.
struct CompanyNavigation: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    let name: String

    var body: some View {
        let projects = store.projects(inWorkspace: name)
        let counts = store.counts(projects.flatMap(\.tabs))
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if store.renamingWorkspace == name {
                    WorkspaceNameField(name: name)
                } else {
                    Button { store.browseCompany(name) } label: {
                        Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            .foregroundStyle(WorkspaceStyle.ink).frame(height: 26).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Open \(name)'s Home")
                        .simultaneousGesture(TapGesture(count: 2).onEnded { store.renamingWorkspace = name })
                    Menu {
                        ForEach(store.workspaceNames, id: \.self) { other in
                            Button(other) { RailState.shared.showWorkspace(other, in: store) }
                        }
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary).frame(width: 22, height: 24).contentShape(Rectangle())
                    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .help("Switch workspace")
                }
                Spacer(minLength: 0)
                StopIdleButton(tabs: projects.flatMap(\.tabs))
                Menu { WorkspaceMenu(name: name) } label: {
                    Image(systemName: "ellipsis").frame(width: ProjectSidebarLayout.action, height: 24)
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(.secondary).help("Workspace actions")
            }
            .padding(.horizontal, ProjectSidebarLayout.padding).frame(height: 32)
            .contextMenu { WorkspaceMenu(name: name) }
            Text(counts.total > 0 ? counts.text : projects.count == 1 ? "1 project" : "\(projects.count) projects")
                .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
                .padding(.horizontal, ProjectSidebarLayout.padding).padding(.bottom, 8)
            let selected = home.shown && home.company == name && !store.showStats
            Button { store.browseCompany(name) } label: {
                HStack(spacing: ProjectSidebarLayout.gap) {
                    Image(systemName: WorkspacePage.overview.icon)
                        .font(.system(size: 13, weight: .medium)).frame(width: ProjectSidebarLayout.icon)
                        .foregroundStyle(selected ? WorkspaceStyle.accent : WorkspaceStyle.muted)
                    Text("Home").font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.text)
                    Spacer(minLength: 0)
                }.padding(.horizontal, ProjectSidebarLayout.padding).frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(WorkspaceLinkStyle(selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : []).help("Home · " + name)
            Text("Projects").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, ProjectSidebarLayout.padding).padding(.top, 10)
        }
        .padding(.horizontal, 4).padding(.top, 9)
        .overlay(alignment: .bottom) { WorkspaceStyle.hairline.frame(height: 1).padding(.horizontal, 8).offset(y: 4) }
    }
}

/// A project's pages as small tabs: Home and the tools it shows.
struct ProjectPageLinks: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var rail = RailState.shared
    @ObservedObject private var settings = WorkspaceSettings.shared
    let group: TabGroup

    var body: some View {
        HStack(spacing: 2) {
            ForEach([WorkspacePage.overview] + settings.layout.visibleTools(in: group.id)) { page in
                let selected = home.shown && !store.showStats && home.company == nil && !home.page.global
                    && home.page.destination == page.destination && rail.shownGroupID == group.id
                Button { store.browse(page, in: group) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: page.icon).font(.system(size: 10, weight: .medium))
                        // Narrow column: the page on show says its name, the others their icon.
                        if selected { Text(page == .overview ? "Home" : page.title).font(.system(size: 11, weight: .semibold)).fixedSize() }
                    }
                    .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.muted)
                    .padding(.horizontal, 7).frame(minWidth: 26).frame(height: 22)
                    .background(selected ? WorkspaceStyle.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help((page == .overview ? "Home" : page.title) + " · " + group.name)
                    .accessibilityLabel(page == .overview ? "Home" : page.title)
            }
            Spacer(minLength: 0)
        }.lineLimit(1)
    }
}
