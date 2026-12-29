import SwiftUI

/// What a session is doing, in the one set of words and marks every list uses. An agent that is
/// up but has nothing to do is open, not working: the two used to look the same.
enum SessionPresence: Int, CaseIterable {
    /// Waiting for an answer: a permission, a question.
    case needsYou
    case failed
    /// Its turn ended, or it rang, while you were elsewhere.
    case finished
    case working
    /// Up, with nothing to do: it takes your next prompt.
    case open
    /// Nothing runs in it: not started since launch, ended, or a shell at its prompt.
    case off

    init(_ rt: TabRuntime, live: Bool) {
        guard live else { self = .off; return }
        switch rt.statusState {
        case .blocked: self = .needsYou
        case .error: self = .failed
        case .working: self = .working
        default: self = rt.needsAttention ? .finished : .open
        }
    }

    var isOn: Bool { self != .off }

    var color: Color {
        switch self {
        case .needsYou, .finished: return Palette.needs
        case .failed: return Palette.error
        case .working: return Palette.working
        case .open: return .primary.opacity(0.85)
        case .off: return .secondary
        }
    }

    func label(_ rt: TabRuntime) -> String {
        switch self {
        case .needsYou: return "Needs you"
        case .failed: return "Error"
        case .finished: return "Finished"
        case .working: return "Working"
        case .open: return "Open"
        case .off: return rt.exited ? "Off" : "Shell"
        }
    }
}

/// The state in words. What is on wears it as a filled label, what is off as plain grey text, so
/// the two are told apart at a glance.
struct StateLabel: View {
    let presence: SessionPresence
    let text: String
    var size: CGFloat = 9.5

    var body: some View {
        if presence.isOn {
            Text(text)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(presence.color)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(presence.color.opacity(0.17), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .fixedSize()
        } else {
            Text(text).font(.system(size: size + 1)).foregroundStyle(.secondary).fixedSize()
        }
    }
}

/// A session's mark: filled while something is up in it, breathing while it works, an empty
/// ring while nothing is. Read by shape first, so it doesn't rest on colour alone.
struct PresenceDot: View {
    let presence: SessionPresence
    /// The colour the session was given, worn while it is open.
    var own: Color? = nil
    var size: CGFloat = 8

    var body: some View {
        if presence == .off {
            Circle().strokeBorder((own ?? .secondary).opacity(0.6), lineWidth: 1.3).frame(width: size, height: size)
        } else {
            StatusDot(color: presence == .open ? own ?? presence.color : presence.color, pulsing: presence == .working, size: size)
        }
    }
}

/// The one button at the end of a session's row: stop while it is on, start while it is off.
/// Stop is always there, faint until the pointer is on the row; start only shows under it.
struct SessionPowerButton: View {
    @EnvironmentObject var store: Store
    let tab: TabItem
    let presence: SessionPresence
    let rowHovered: Bool
    @State private var hovering = false

    var body: some View {
        let on = presence.isOn
        Button { if on { store.turnOff(tab.id) } else { store.start(tab.id) } } label: {
            Image(systemName: on ? "stop.fill" : "play.fill")
                .font(.system(size: 8))
                .foregroundStyle(hovering ? (on ? Palette.error : .primary) : .secondary)
                .frame(width: 22, height: 22)
                .background(hovering ? (on ? Palette.error : .primary).opacity(0.16) : .primary.opacity(rowHovered ? 0.08 : 0.04), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(rowHovered || hovering ? 1 : on ? 0.6 : 0)
        .onHover { hovering = $0 }
        .help(!on ? "Start or continue this session"
              : store.provider(of: tab) == .shell ? "Interrupt (Ctrl-C)" : "Stop this session. The conversation is kept.")
        .accessibilityLabel(on ? "Stop \(tab.name)" : "Start \(tab.name)")
    }
}

/// How many sessions are in each state.
struct SessionCounts: Equatable {
    /// Waiting for an answer, failed, or finished and not looked at.
    var waiting = 0
    var working = 0
    var open = 0
    var off = 0
    var on: Int { waiting + working + open }
    var total: Int { on + off }

    init(_ presences: [SessionPresence]) {
        for presence in presences {
            switch presence {
            case .needsYou, .failed, .finished: waiting += 1
            case .working: working += 1
            case .open: open += 1
            case .off: off += 1
            }
        }
    }

    private var onParts: [String] {
        [waiting > 0 ? "\(waiting) waiting" : nil, working > 0 ? "\(working) working" : nil, open > 0 ? "\(open) open" : nil].compactMap { $0 }
    }

    /// "1 working · 3 open · 2 off".
    var text: String {
        total == 0 ? "No sessions" : (onParts + (off > 0 ? ["\(off) off"] : [])).joined(separator: " · ")
    }

    /// The same without what is off, unless that is all there is: for a narrow line.
    var brief: String { on > 0 ? onParts.joined(separator: " · ") : text }
}

/// The counts under a tile on the rail: the rows' own marks, each with its number. What is off
/// shows only when nothing is on.
struct CountChips: View {
    let counts: SessionCounts

    var body: some View {
        HStack(spacing: 4) {
            if counts.waiting > 0 { chip(.needsYou, counts.waiting) }
            if counts.working > 0 { chip(.working, counts.working) }
            if counts.open > 0 { chip(.open, counts.open) }
            if counts.on == 0, counts.off > 0 { chip(.off, counts.off) }
        }
        .fixedSize()
        .help(counts.text)
    }

    private func chip(_ presence: SessionPresence, _ count: Int) -> some View {
        HStack(spacing: 2) {
            if presence == .off {
                Circle().strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1).frame(width: 5, height: 5)
            } else {
                Circle().fill(presence.color).frame(width: 5, height: 5)
            }
            Text("\(count)").font(.system(size: 9, weight: .bold).monospacedDigit()).foregroundStyle(presence.color)
        }
    }
}

extension Store {
    func presence(_ tab: TabItem) -> SessionPresence { SessionPresence(runtime[tab.id] ?? TabRuntime(), live: isLive(tab)) }
    /// Something to interrupt: a turn, or a program in a shell. An open agent at its prompt has
    /// nothing, and Ctrl-C there would start to quit it.
    func canInterrupt(_ tab: TabItem) -> Bool {
        guard let rt = runtime[tab.id], !rt.exited else { return false }
        return rt.statusState == .working || rt.statusState == .blocked || (rt.busy && rt.statusState == nil)
    }
    /// Takes a session down from a list, one click: its agent quits and the conversation stays, to
    /// be picked up with ▶. Work under way is lost with it, so that is asked about first. A plain
    /// shell stays, and only what runs in it is interrupted.
    func turnOff(_ id: UUID) {
        guard let tab = tab(id), presence(tab).isOn else { return }
        if provider(of: tab) == .shell { stop(id); return }
        if Self.asksBeforeTurningOff(presence(tab)) {
            let alert = NSAlert()
            alert.messageText = "Stop “\(tab.name)”?"
            alert.informativeText = "It is in the middle of something, which ends here. The conversation is kept and can be continued."
            alert.addButton(withTitle: "Stop Session")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        DiagnosticLog.write(.info, "Stopping session \(id.uuidString.prefix(8))")
        kill(id)
        clearAttention(id)
        putAway(id)
    }
    nonisolated static func asksBeforeTurningOff(_ presence: SessionPresence) -> Bool { presence == .working || presence == .needsYou }
    func counts(_ tabs: [TabItem]) -> SessionCounts { SessionCounts(tabs.map(presence)) }
}
