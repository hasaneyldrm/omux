import SwiftUI

/// Home's first tile: every session, a column for each workspace, what is up above what is off.
struct HomeSessionsCard: View {
    @EnvironmentObject var store: Store
    /// How many columns fit side by side.
    let columns: Int
    /// In a workspace's Home: a column for each of its projects.
    var company: String? = nil

    private struct Column: Identifiable {
        let name: String
        /// nil for the projects that are in no workspace.
        let workspace: String?
        let entries: [Entry]
        /// In a workspace's Home, the project the column is.
        var project: TabGroup? = nil
        var id: String { project.map { "p:" + $0.id.uuidString } ?? workspace.map { "w:" + $0 } ?? "loose" }
    }

    struct Entry: Identifiable {
        let tab: TabItem
        let group: TabGroup
        let presence: SessionPresence
        let used: Date?
        var id: UUID { tab.id }
    }

    private func entries(_ groups: [TabGroup]) -> [Entry] {
        groups.flatMap { group in
            group.tabs.map { tab in
                Entry(tab: tab, group: group, presence: store.presence(tab),
                      used: LastUsed.date(tab, store.runtime[tab.id] ?? TabRuntime()))
            }
        }
        .sorted { a, b in
            if a.presence != b.presence { return a.presence.rawValue < b.presence.rawValue }
            return (a.used ?? .distantPast) > (b.used ?? .distantPast)
        }
    }

    private var all: [Column] {
        if let company {
            return store.projects(inWorkspace: company)
                .map { Column(name: $0.name, workspace: nil, entries: entries([$0]), project: $0) }
                .filter { !$0.entries.isEmpty }
        }
        let named = store.workspaceNames.map { Column(name: $0, workspace: $0, entries: entries(store.projects(inWorkspace: $0))) }
        let loose = Column(name: named.isEmpty ? "Projects" : "Other projects", workspace: nil, entries: entries(store.groups.filter { $0.workspace == nil }))
        return (named + [loose]).filter { !$0.entries.isEmpty }
    }

    var body: some View {
        let all = all
        let counts = SessionCounts(all.flatMap { $0.entries.map(\.presence) })
        if Persistence.workspaceEnabled {
            section(all, counts: counts)
        } else {
            HomeCard(title: "Sessions", icon: "rectangle.stack", count: 0, tint: .secondary) {
                if all.isEmpty { HomeEmpty(text: "No sessions yet.") } else { board(all) }
            }
            .overlay(alignment: .topTrailing) {
                controls(all, counts: counts).padding(.horizontal, 16).padding(.top, 14)
            }
        }
    }

    /// On the workspace dashboard: a heading like the sections under it, then the board on a panel.
    private func section(_ all: [Column], counts: SessionCounts) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("Sessions").font(.system(size: 18, weight: .semibold)).tracking(-0.5).foregroundStyle(WorkspaceStyle.ink)
                Text("\(counts.on)").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(WorkspaceStyle.muted)
                    .frame(minWidth: 18, minHeight: 18).background(WorkspaceStyle.muted.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                    .help("\(counts.on) open of \(counts.total)")
                Spacer(minLength: 8)
                // The card's own menu is in the corner.
                controls(all, counts: counts).padding(.trailing, 34)
            }.lineLimit(1).frame(height: 29)
            Group {
                if all.isEmpty {
                    Label("No sessions yet", systemImage: "rectangle.stack").font(.system(size: 13))
                        .foregroundStyle(WorkspaceStyle.muted).frame(maxWidth: .infinity, alignment: .leading)
                } else { board(all) }
            }.padding(12).workspacePanel()
        }
    }

    private func controls(_ all: [Column], counts: SessionCounts) -> some View {
        HStack(spacing: 14) {
            HomeSessionLegend(counts: counts)
            StopIdleButton(tabs: all.flatMap { $0.entries.map(\.tab) })
        }.frame(height: 18)
    }

    private func board(_ all: [Column]) -> some View {
        let across = max(1, min(columns, all.count))
        return VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(stride(from: 0, to: all.count, by: across)), id: \.self) { start in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(0..<across, id: \.self) { offset in
                        if start + offset < all.count {
                            let column = all[start + offset]
                            HomeSessionColumn(name: column.name, workspace: column.workspace, project: column.project, entries: column.entries).id(column.id)
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                        }
                    }
                }
            }
        }
    }
}

/// The marks with their words and counts, so the board explains itself.
private struct HomeSessionLegend: View {
    let counts: SessionCounts

    var body: some View {
        HStack(spacing: 14) {
            if counts.waiting > 0 { item(.needsYou, "\(counts.waiting) waiting") }
            item(.working, "\(counts.working) working")
            item(.open, "\(counts.open) open")
            item(.off, "\(counts.off) off")
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func item(_ presence: SessionPresence, _ text: String) -> some View {
        HStack(spacing: 5) {
            // Still: a legend is not at work.
            if presence == .off { PresenceDot(presence: .off, size: 7) } else { Circle().fill(presence.color).frame(width: 7, height: 7) }
            Text(text)
        }
    }
}

private struct HomeSessionColumn: View {
    @EnvironmentObject var store: Store
    let name: String
    let workspace: String?
    var project: TabGroup? = nil
    let entries: [HomeSessionsCard.Entry]
    @State private var showsOff = false

    var body: some View {
        let on = entries.filter(\.presence.isOn)
        let off = entries.filter { !$0.presence.isOn }
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                if let project {
                    WorkspaceProjectIcon(group: project, size: 18)
                } else if let workspace, Persistence.workspaceEnabled {
                    CompanyIcon(name: workspace, projects: 1, size: 18)
                }
                Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                // When all are off the button under it says how many.
                Text(on.isEmpty ? "" : "\(on.count) of \(entries.count) open")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1).layoutPriority(1)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
            .onTapGesture {
                if let project { store.switchProject(project) }
                else if let workspace { store.browseCompany(workspace) }
            }
            Hairline().padding(.horizontal, 8).padding(.bottom, 3)
            ForEach(on) { HomeSessionTile(entry: $0, inProject: project != nil) }
            // A project's column lists its last few at once; a workspace's folds what is off.
            let shownOff = showsOff ? off : project != nil ? Array(off.prefix(3)) : []
            ForEach(shownOff) { HomeSessionTile(entry: $0, inProject: project != nil) }
            if off.count > shownOff.count || (showsOff && project == nil) || (showsOff && off.count > 3) {
                Button { withAnimation(.easeOut(duration: 0.15)) { showsOff.toggle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold)).rotationEffect(.degrees(showsOff ? 90 : 0)).frame(width: 8)
                        Text(showsOff ? "Hide" : shownOff.isEmpty ? "Show \(off.count) off" : "\(off.count - shownOff.count) more off")
                            .font(.system(size: 11).monospacedDigit())
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showsOff ? "Hide the sessions that are off" : "Show the sessions that are off")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// One session on the board: its mark, its name, and its state in words with its project. A
/// click goes to it.
private struct HomeSessionTile: View {
    @EnvironmentObject var store: Store
    let entry: HomeSessionsCard.Entry
    /// Under its project's heading: the project need not be said again.
    var inProject = false
    @State private var hovering = false

    var body: some View {
        WithRuntime(entry.tab.id) { rt in
            let presence = entry.presence
            HStack(alignment: .top, spacing: 8) {
                PresenceDot(presence: presence, own: entry.tab.color.color).frame(width: 8, height: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.tab.name).font(.system(size: 12, weight: presence.isOn ? .medium : .regular)).lineLimit(1)
                        .foregroundStyle(presence.isOn ? .primary : .secondary)
                    HStack(spacing: 5) {
                        StateLabel(presence: presence, text: presence.label(rt))
                        Text(detail(rt)).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                SessionPowerButton(tab: entry.tab, presence: presence, rowHovered: hovering).frame(height: 30)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background((presence == .working ? presence.color.opacity(hovering ? 0.16 : 0.1) : .primary.opacity(hovering ? 0.06 : 0)),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { store.selectedTabID = entry.tab.id }
            .accessibilityAddTraits(.isButton)
            .onHover { hovering = $0 }
            .help("\(entry.tab.name)\n\(entry.group.name)" + (entry.used.map { "\nLast used " + LastUsed.text($0) } ?? ""))
        }
    }

    /// The project, then what it does now or when it was last used.
    private func detail(_ rt: TabRuntime) -> String {
        let more: String?
        switch entry.presence {
        case .needsYou, .failed, .working: more = rt.statusDetail
        default: more = entry.used.map(LastUsed.text)
        }
        return [inProject ? nil : entry.group.name, more].compactMap { $0 }.joined(separator: " · ")
    }
}
