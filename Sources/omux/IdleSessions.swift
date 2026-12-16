import SwiftUI

/// Agents that are up with nothing to do hold memory and crowd the lists. They are put away after
/// a while, or all at once from a button; their conversations stay, and opening one resumes it.
@MainActor
final class IdleSessions {
    static let shared = IdleSessions()
    /// Since when each session has been seen resting.
    private var since: [UUID: Date] = [:]
    private var timer: Timer?

    /// Minutes; 0 leaves idle sessions open. An hour by default, as long as an agent can set
    /// itself to wait before it goes on.
    static var limit: TimeInterval {
        TimeInterval(UserDefaults.standard.object(forKey: Prefs.stopIdleAfter) as? Int ?? 60) * 60
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in IdleSessions.shared.check(Store.shared) }
        }
    }

    func check(_ store: Store, now: Date = Date()) {
        // What is on screen may be about to be used: its hour starts when you leave it.
        let shown = Set(store.shownIDs)
        let resting = Set(store.allTabs.map(\.tab).filter { store.isResting($0) && !shown.contains($0.id) }.map(\.id))
        since = Self.updated(since, resting: resting, now: now)
        let limit = Self.limit
        guard limit > 0 else { return }
        for (id, start) in since where now.timeIntervalSince(start) >= limit && !store.worksInBackground(id) {
            since[id] = nil
            store.turnOff(id)
        }
    }

    /// Keeps the times of the sessions still resting, starts the new ones' and forgets the rest.
    nonisolated static func updated(_ since: [UUID: Date], resting: Set<UUID>, now: Date) -> [UUID: Date] {
        Dictionary(uniqueKeysWithValues: resting.map { ($0, since[$0] ?? now) })
    }
}

extension Store {
    /// An agent on this Mac, at its prompt with nothing to do. Not a shell, and not a session on
    /// another machine, which isn't a process here.
    func isResting(_ tab: TabItem) -> Bool {
        presence(tab) == .open && provider(of: tab) != .shell && group(containing: tab.id)?.isRemote != true && !isStarting(tab.id)
    }

    /// Whether the resting agent left something running: a command in the background runs in a
    /// shell under it, which its own helpers and MCP servers don't.
    func worksInBackground(_ id: UUID) -> Bool {
        runtime[id]?.statusChildren.contains { $0.state == .working || $0.state == .blocked } == true
            || AgentMonitor.shared.slice(id).agents.contains { !$0.finished }
            || processNames(under: id).contains(where: Self.isShellProcess)
    }

    nonisolated static func isShellProcess(_ name: String) -> Bool {
        ["zsh", "bash", "sh", "fish", "dash"].contains(name.hasPrefix("-") ? String(name.dropFirst()) : name)
    }

    /// Stops every resting agent among `tabs`; the ones with work in the background stay.
    func stopIdle(_ tabs: [TabItem]) {
        let resting = tabs.filter(isResting)
        let busy = resting.filter { worksInBackground($0.id) }
        for tab in resting where !busy.contains(tab) { turnOff(tab.id) }
        if !busy.isEmpty {
            Notices.shared.post(busy.count == 1 ? "One session was left open" : "\(busy.count) sessions were left open",
                                detail: "Something still runs in the background there: " + busy.map(\.name).joined(separator: ", "), isError: false)
        }
    }
}

/// "Stop 6 idle", where there is more than one to stop.
struct StopIdleButton: View {
    @EnvironmentObject var store: Store
    let tabs: [TabItem]
    @State private var hovering = false

    var body: some View {
        let count = tabs.filter(store.isResting).count
        if count > 1 {
            Button { store.stopIdle(tabs) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "stop.fill").font(.system(size: 7))
                    Text("Stop \(count) idle").font(.system(size: 10.5, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(hovering ? Palette.error : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(hovering ? Palette.error.opacity(0.14) : .primary.opacity(0.07), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .onHover { hovering = $0 }
            .help("Stop the agents that are open with nothing to do. Their conversations are kept.")
        }
    }
}
