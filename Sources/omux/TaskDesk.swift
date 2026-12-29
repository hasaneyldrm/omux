import SwiftUI

/// A session's side of things without leaving the board: what it asks, answered here, and its
/// screen when that is what it takes.
struct SessionDesk: View {
    @EnvironmentObject private var store: Store
    let tab: TabItem
    @State private var showsScreen = false

    var body: some View {
        WithRuntime(tab.id) { rt in
            VStack(alignment: .leading, spacing: 8) {
                if rt.awaitsPermission || rt.awaitsQuestion { InboxRequest(tab: tab) }
                // A dialog none of the cards know, or a start that went wrong.
                let stuck = rt.statusState == .blocked && !rt.awaitsPermission && !rt.awaitsQuestion || rt.statusState == .error
                if !rt.exited, store.outputGeneration(tab.id) != nil {
                    if !stuck {
                        Button(showsScreen ? "Ajanın ekranını gizle" : "Ajanın ekranını göster") { showsScreen.toggle() }
                            .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
                    }
                    if stuck || showsScreen { SessionScreen(tabID: tab.id) }
                }
            }
        }
    }
}

/// The last lines of a session's terminal, and the keys that answer a dialog in it.
private struct SessionScreen: View {
    @EnvironmentObject private var store: Store
    let tabID: UUID
    @State private var lines = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView([.horizontal, .vertical]) {
                Text(lines.isEmpty ? "Ekranda bir şey yok" : lines).font(.system(size: 11, design: .monospaced)).foregroundStyle(WorkspaceStyle.text)
                    .textSelection(.enabled).fixedSize().padding(12)
            }
            .defaultScrollAnchor(.bottomLeading).frame(maxWidth: .infinity).frame(height: 220)
            .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack(spacing: 8) {
                key("Yukarı", "\u{1b}[A")
                key("Aşağı", "\u{1b}[B")
                key("Onayla", "\r")
                key("Vazgeç", "\u{1b}")
            }
        }
        .task(id: tabID) {
            var seen: UInt64?
            while !Task.isCancelled {
                let now = store.outputGeneration(tabID)
                if now != seen {
                    seen = now
                    let shown = store.screenLines(tabID, count: 40)
                    lines = shown.map { String($0.reversed().drop(while: \.isWhitespace).reversed()) }.joined(separator: "\n").trimmingCharacters(in: .newlines)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func key(_ title: String, _ keys: String) -> some View {
        Button(title) { store.sendKeys(keys, to: tabID) }.buttonStyle(WorkspaceButton())
    }
}

/// Sessions that wait for you and aren't on a card, each answered where it stands.
struct SessionsWaiting: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var hub = FlowHub.shared
    @ObservedObject private var runs = TaskRuns.shared
    @State private var shown: UUID?

    var body: some View {
        let sessions = store.inboxTabs.filter { store.runtime[$0.tab.id]?.needsDecision == true && runs.task(of: $0.tab.id) == nil }
        let steps = hub.flows.flatMap { flow in flow.steps.filter(\.phase.needsDecision).map { (flow, $0) } }
        if !sessions.isEmpty || !steps.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sessions, id: \.tab.id) { entry in session(entry.tab, entry.group) }
                    ForEach(steps, id: \.1.id) { flow, step in
                        row(step.name, flow.name, step.phase == .failed ? "Hata verdi" : "Kontrolünü bekliyor") {
                            Button("Aç") { store.openInboxTarget(.task(flow: flow.id, step: step.id)) }.buttonStyle(WorkspaceButton())
                        }
                    }
                }
            }.frame(maxHeight: shown == nil ? 112 : 360).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func session(_ tab: TabItem, _ group: TabGroup) -> some View {
        WithRuntime(tab.id) { rt in
            VStack(alignment: .leading, spacing: 8) {
                row(tab.name, group.name, rt.statusState == .blocked ? "Senden cevap bekliyor" : rt.statusState == .error ? "Hata verdi" : "Bitti") {
                    if rt.statusState != .blocked { Button("Tamam") { store.clearAttention(tab.id) }.buttonStyle(WorkspaceButton()) }
                    Button(shown == tab.id ? "Gizle" : rt.statusState == .blocked ? "Cevapla" : "Göster") { shown = shown == tab.id ? nil : tab.id }.buttonStyle(WorkspaceButton())
                }
                if shown == tab.id { SessionDesk(tab: tab) }
            }
        }
    }

    private func row<Buttons: View>(_ title: String, _ place: String, _ state: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
            Text("\(place) · \(state)").font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.muted)
            Spacer(minLength: 0)
            buttons()
        }.lineLimit(1).padding(.leading, 12).padding([.trailing, .vertical], 8)
            .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// What to do now, worked out from the list alone: who waits for you comes first, then what can start.
struct TaskAdvice: Identifiable, Equatable {
    enum Action: Equatable {
        case open, carryOn, remind, start
        var title: String {
            switch self {
            case .open: "Bak"
            case .carryOn: "Devam et"
            case .remind: "Hatırlatma yazdır"
            case .start: "Başlat"
            }
        }
    }
    let id: String
    let title: String
    let reason: String
    let action: Action

    static let limit = 3
    /// Someone silent this long is worth a word.
    static let quiet = 3

    static func list(_ file: TaskBoardFile, at now: Date, state: (String) -> TaskRuns.State) -> [TaskAdvice] {
        let open = file.cards.filter { $0.lane != .done && $0.lane != .backlog }
        let people = Set(open.compactMap { $0.request?.name.split(separator: " ").first.map(String.init) })
        func advice(_ card: TaskBoardFile.Card, _ reason: String, _ action: Action) -> TaskAdvice { TaskAdvice(id: card.id, title: card.heading.task, reason: reason, action: action) }
        var found: [TaskAdvice] = []
        for card in open {
            switch state(card.id) {
            case .needsYou: found.append(advice(card, "Ajan senden cevap bekliyor", .open))
            case .failed: found.append(advice(card, "Ajan takıldı", .open))
            default: break
            }
        }
        let free = open.filter { card in !found.contains { $0.id == card.id } && [.none, .idle, .off].contains(state(card.id)) }
        found += free.compactMap { card in card.answeredBy.map { advice(card, "\($0) cevap verdi", .carryOn) } }
        // In "Yapılıyor" with nobody on it.
        found += free.filter { $0.lane == .doing && $0.answeredBy == nil }.map { advice($0, "Yapılıyor’da ama ajan çalışmıyor", .start) }
        found += free.compactMap { card -> (Int, TaskAdvice)? in
            guard card.answeredBy == nil, let who = card.waitsFor, people.contains(who), let days = card.quietDays(at: now), days >= quiet else { return nil }
            return (days, advice(card, "\(who) \(days) gündür sessiz", .remind))
        }.sorted { $0.0 > $1.0 }.map(\.1)
        found += free.filter { $0.lane == .mine && $0.answeredBy == nil && $0.checks.contains { !$0.done } }.map { advice($0, $0.step ?? "Sırada", .start) }
        return Array(found.prefix(limit))
    }
}

struct TaskAdviceStrip: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var runs = TaskRuns.shared
    @ObservedObject private var inbox = TaskInbox.shared
    let file: TaskBoardFile

    var body: some View {
        let list = TaskAdvice.list(file, at: Date()) { runs.state($0, in: store) }
        if !list.isEmpty {
            HStack(spacing: 12) {
                ForEach(list) { advice in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(advice.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
                            Text("\(advice.id) · \(advice.reason)").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                        }.lineLimit(1)
                        Spacer(minLength: 0)
                        Button(advice.action.title) { act(advice) }.buttonStyle(WorkspaceButton()).fixedSize().disabled(inbox.reading[advice.id] != nil)
                    }
                    .padding(.leading, 12).padding([.trailing, .vertical], 8).frame(maxWidth: .infinity)
                    .background(WorkspaceStyle.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WorkspaceStyle.hairline))
                    .contentShape(Rectangle()).onTapGesture { runs.opened = advice.id }
                }
            }
        }
    }

    private func act(_ advice: TaskAdvice) {
        switch advice.action {
        case .open: runs.opened = advice.id
        case .start: runs.move(advice.id, to: .doing, store: store)
        case .carryOn: inbox.say(.init(text: "Karttaki son cevaba göre devam et"), on: advice.id, direct: .work, store: store)
        case .remind:
            inbox.say(.init(text: "Hatırlatma mesajı taslağı yaz"), on: advice.id, direct: .ask, store: store)
            runs.opened = advice.id
        }
    }
}

/// Esc, before a text field takes it for itself. `act` gives false when there is nothing to go back from.
struct EscapeKey: NSViewRepresentable {
    let act: () -> Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.act = act }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stop() }

    final class Catcher: NSView {
        var act: () -> Bool = { false }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // A sheet or another window has its own; a word being composed keeps it too.
                guard let self, event.keyCode == 53, event.window === self.window, self.window?.attachedSheet == nil,
                      (self.window?.firstResponder as? NSTextView)?.hasMarkedText() != true,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return event }
                return self.act() ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
