import SwiftUI

/// The task list on screen. The file is read again whenever it changes, whoever wrote it.
@MainActor
final class TaskBoard: ObservableObject {
    static let shared = TaskBoard()
    static let pathKey = "taskBoardFile"

    @Published private(set) var file: TaskBoardFile?
    @Published private(set) var schedules: [ScheduledTask] = []
    @Published var problem: String?
    private var seen: (Date?, UInt64)?

    static var url: URL {
        let path = UserDefaults.standard.string(forKey: pathKey).flatMap { $0.isEmpty ? nil : $0 } ?? "~/Documents/teams-isler.md"
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    static var shortPath: String { (url.path as NSString).abbreviatingWithTildeInPath }
    private static let backups = Persistence.directory.appendingPathComponent("task-board-backups", isDirectory: true)
    private static let automations = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/automations", isDirectory: true)

    /// Follows the file while the board is on screen.
    func follow() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    func refresh() async {
        let url = Self.url, automations = Self.automations
        let last = seen
        // Off the main thread: a slow disk must not hold the window up.
        let (stamp, read, tasks) = await Task.detached(priority: .userInitiated) { () -> ((Date?, UInt64)?, TaskBoardFile?, [ScheduledTask]) in
            let info = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
            let stamp = info.map { ($0[.modificationDate] as? Date, $0[.size] as? UInt64 ?? 0) }
            let changed = stamp?.0 != last?.0 || stamp?.1 != last?.1
            return (stamp, changed ? (try? String(contentsOf: url, encoding: .utf8)).map(TaskBoardFile.init) : nil, ScheduledTask.all(in: automations))
        }.value
        if tasks != schedules { schedules = tasks }
        if stamp == nil {
            seen = nil
            if file != nil { file = nil }
        } else if let read {
            seen = stamp
            if file != read { file = read }
        }
    }

    /// Applies one edit to the file as it is now. false when it wasn't written; `problem` says why.
    @discardableResult
    func edit(_ change: (TaskBoardFile) throws -> String) -> Bool {
        defer { if let text = try? String(contentsOf: Self.url, encoding: .utf8), file?.text != text { file = TaskBoardFile(text) } }
        do {
            try TaskBoardFile.update(Self.url, backups: Self.backups, edit: change)
            problem = nil
            return true
        } catch {
            problem = error.localizedDescription
            DiagnosticLog.write(.error, "Task board wasn't saved: \(error.localizedDescription)")
            return false
        }
    }

    /// Only the card. `TaskRuns.move` also sees to its session.
    func move(_ id: String, to lane: TaskBoardFile.Lane, worked: Bool = false) -> Bool {
        edit { try $0.placing(id, in: lane, by: WorkspaceStyle.name, worked: worked) }
    }
}

/// The Inbox page: the task list as a board, with everything about a task done on its card.
struct TaskBoardPage: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var board = TaskBoard.shared
    @ObservedObject private var runs = TaskRuns.shared
    @State private var search = ""
    @State private var adding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The project on show; nil for all of them.
    @State private var project: String?

    var body: some View {
        ZStack {
            page.disabled(runs.opened != nil)
            if let id = runs.opened {
                Color.black.opacity(0.28).contentShape(Rectangle()).onTapGesture { runs.opened = nil }.accessibilityHidden(true)
                TaskSheet(id: id) { runs.opened = nil }.id(id)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(WorkspaceStyle.hairline))
                    .shadow(color: .black.opacity(0.16), radius: 24, y: 8).padding(20)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: runs.opened)
        .background(EscapeKey(act: back))
        .task { await board.follow() }
        .onDisappear { runs.opened = nil }
        .sheet(isPresented: $adding) { NewTaskSheet() }
        .sheet(item: Binding(get: { runs.asking.map(OpenedTask.init) }, set: { if $0 == nil { runs.asking = nil } })) {
            ChooseFolderSheet(id: $0.id).environmentObject(store)
        }
    }

    /// One step back: out of the card, then of what was typed or picked here.
    private func back() -> Bool {
        if runs.opened != nil {
            if runs.leaveEditing?() != true { runs.opened = nil }
            return true
        }
        let inbox = TaskInbox.shared
        if inbox.phase != .idle, inbox.phase != .reading { inbox.cancel(); return true }
        if !search.isEmpty { search = ""; return true }
        if project != nil { project = nil; return true }
        return false
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let file = board.file {
                header(file)
                if let problem = board.problem {
                    HStack(spacing: 8) {
                        Text(problem).font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.red)
                        Button("Kapat") { board.problem = nil }.buttonStyle(.plain).font(.system(size: 12.5, weight: .medium))
                    }
                }
                TaskInboxBox(file: file) { runs.opened = $0 }
                SessionsWaiting()
                TaskAdviceStrip(file: file)
                projects(file)
                GeometryReader { space in
                    let columns = TaskBoardFile.Lane.allCases
                    let width = max(232, (space.size.width - CGFloat(columns.count - 1) * 12) / CGFloat(columns.count))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(columns) { column in
                                TaskColumn(lane: column, file: file, cards: cards(file, in: column), searching: !search.isEmpty || project != nil) { runs.opened = $0.id }
                                    .frame(width: width, height: space.size.height)
                            }
                        }
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(WorkspacePage.inbox.title).font(.system(size: 25, weight: .semibold))
                        WorkspaceActivity(section: .inbox, full: true)
                        Text("İş listesi bulunamadı: \(TaskBoard.shortPath)").font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.muted)
                    }.frame(maxWidth: 1060)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func cards(_ file: TaskBoardFile, in lane: TaskBoardFile.Lane) -> [TaskBoardFile.Card] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let cards = file.cards.filter { $0.lane == lane && (project == nil || file.project(of: $0) == project) && (query.isEmpty || $0.source.localizedStandardContains(query)) }
        // Someone answered: that is what to look at first.
        return lane == .mine ? cards.filter { $0.answeredBy != nil } + cards.filter { $0.answeredBy == nil } : cards
    }

    /// Every project with open work, the busiest first.
    private func projects(_ file: TaskBoardFile) -> some View {
        let open = file.cards.filter { $0.lane != .done }
        let now = open.filter { $0.lane != .backlog }
        let counts = Dictionary(grouping: now.compactMap { file.project(of: $0) }) { $0 }.mapValues(\.count)
        let names = Set(open.compactMap { file.project(of: $0) }).sorted { (counts[$0] ?? 0, $1) > (counts[$1] ?? 0, $0) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("Tüm projeler", count: now.count, name: nil)
                ForEach(names, id: \.self) { chip($0, count: counts[$0] ?? 0, name: $0) }
            }
        }.onChange(of: names) { if let project, !names.contains(project) { self.project = nil } }
    }

    private func chip(_ title: String, count: Int, name: String?) -> some View {
        let selected = project == name
        return Button { project = selected ? nil : name } label: {
            HStack(spacing: 8) {
                if let name { WorkspaceProjectIcon(name: name, image: nil, pinned: false, size: 18) }
                Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.text)
                Text("\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(WorkspaceStyle.muted)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(selected ? WorkspaceStyle.raised : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(selected ? WorkspaceStyle.faint : WorkspaceStyle.hairline))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func header(_ file: TaskBoardFile) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(WorkspacePage.inbox.title).font(.system(size: 25, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 60)) { Text(schedule(file, at: $0.date)) }
                    .font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
                    .help(board.schedules.map(\.name).joined(separator: "\n"))
            }
            Spacer(minLength: 0)
            TaskListQuestions()
            TextField("İşlerde ara", text: $search)
                .textFieldStyle(.plain).font(.system(size: 12.5)).padding(.horizontal, 12).frame(width: 180, height: 32)
                .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WorkspaceStyle.hairline))
            Button("İş ekle") { adding = true }.buttonStyle(WorkspaceButton(primary: true)).fixedSize()
        }
    }

    /// "Saatlik kontrol açık · sonraki 11:00 · son okuma …", for the ChatGPT tasks that write this list.
    private func schedule(_ file: TaskBoardFile, at now: Date) -> String {
        let name = TaskBoard.url.lastPathComponent
        var parts = board.schedules.filter { $0.prompt.contains(name) }.map { task in
            guard task.active else { return "\(task.frequency) kontrol duraklatılmış" }
            let next = task.next(after: now).map { " · sonraki " + $0.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "tr"))) }
            return "\(task.frequency) kontrol açık" + (next ?? "")
        }
        if parts.isEmpty { parts = ["Bu listeye yazan zamanlanmış görev yok"] }
        if let read = file.lastRead { parts.append("son okuma " + read) }
        return parts.joined(separator: " · ")
    }
}

private struct OpenedTask: Identifiable { let id: String }

private struct TaskColumn: View {
    @EnvironmentObject private var store: Store
    let lane: TaskBoardFile.Lane
    let file: TaskBoardFile
    let cards: [TaskBoardFile.Card]
    let searching: Bool
    let open: (TaskBoardFile.Card) -> Void
    @State private var targeted = false
    @State private var showsAll = false
    @State private var showsUnclear = false

    /// Finished work is there to look back at: the latest few, unless asked for.
    private static let doneShown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(lane.rawValue).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
                Text("\(cards.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(WorkspaceStyle.muted)
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).frame(height: 40)
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if lane == .waiting { waiting } else {
                        let limit = lane == .done && !showsAll && !searching ? Self.doneShown : cards.count
                        rows(Array(cards.prefix(limit)))
                        if cards.count > limit { more("Tümünü göster") { showsAll = true } }
                        else if showsAll, !searching { more("Daha az göster") { showsAll = false } }
                    }
                }.padding([.horizontal, .bottom], 8)
                if cards.isEmpty {
                    Text(searching ? "Kart yok" : empty).font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.muted)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16).padding(.top, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(targeted ? WorkspaceStyle.hover : WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, TaskBoard.shared.file?.cards.contains(where: { $0.id == id }) == true else { return false }
            // After the drop has ended, so the card isn't taken from under it.
            DispatchQueue.main.async { withAnimation(.snappy(duration: 0.25)) { TaskRuns.shared.move(id, to: lane, store: store) } }
            return true
        } isTargeted: { targeted = $0 }
    }

    private var empty: String {
        switch lane {
        case .backlog: "Şimdilik yapmayacağın işleri buraya sürükle."
        case .doing: "Buraya sürüklediğin işe ajan hemen başlar."
        default: "Kart yok"
        }
    }

    /// Under whoever or whatever each one waits for. What isn't clear yet stays folded.
    @ViewBuilder private var waiting: some View {
        let groups = Dictionary(grouping: cards) { $0.waitsFor ?? "" }
        let names = cards.compactMap(\.waitsFor).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        ForEach(names.filter { $0 != TaskBoardFile.unclear }, id: \.self) { name in
            Text("\(name) bekleniyor").font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
                .padding(.horizontal, 4).padding(.top, name == names.first ? 0 : 8)
            rows(groups[name] ?? [])
        }
        if let unclear = groups[TaskBoardFile.unclear] {
            let shown = showsUnclear || searching
            more("\(TaskBoardFile.unclear) \(unclear.count) · \(shown ? "gizle" : "göster")") { showsUnclear.toggle() }.padding(.top, 8)
            if shown { rows(unclear) }
        }
    }

    private func rows(_ cards: [TaskBoardFile.Card]) -> some View {
        ForEach(cards) { card in TaskCard(card: card, project: file.project(of: card)) { open(card) } }
    }

    private func more(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
            .padding(.horizontal, 4).frame(height: 28)
    }
}

private struct TaskCard: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var runs = TaskRuns.shared
    let card: TaskBoardFile.Card
    let project: String?
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let project { WorkspaceProjectIcon(name: project, image: nil, pinned: false, size: 16) }
                Text([project ?? "Projesi belirsiz", card.label?.area].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
            }.lineLimit(1)
            Text(card.heading.task).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if card.lane == .done, let outcome = card.outcome, !card.alreadyDone {
                Text(outcome).font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } else if card.alreadyDone {
                Text("\(WorkspaceStyle.name) \(TaskBoardFile.alreadyDoneMark)").font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.mint)
                    .help(card.outcome ?? "")
            } else if card.lane != .done, let step = card.step {
                Text(step).font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.text).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let name = card.answeredBy {
                Text("\(name) cevap verdi").font(.system(size: 12, weight: .semibold)).foregroundStyle(WorkspaceStyle.mint).lineLimit(1)
            } else if card.lane == .waiting, let days = card.quietDays(at: Date()), days > 1 {
                Text("\(days) gündür ses yok").font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.amber)
            }
            let state = runs.state(card.id, in: store)
            if card.lane == .doing || (card.lane != .done && (state.busy || state == .failed)) { RunLabel(state: state, tab: runs.session(card.id, in: store)?.id) }
            HStack(spacing: 6) {
                Text([card.id, card.request?.name.split(separator: " ").first.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                Spacer(minLength: 0)
                if hovering, card.lane != .done, !state.busy, !runs.queue.contains(card.id) {
                    Button { runs.move(card.id, to: .doing, store: store) } label: {
                        Text(runs.session(card.id, in: store) == nil ? "Başlat" : "Devam ettir").font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.mint).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Ajan arkada çalışır, bu sayfadan çıkmazsın")
                }
                if !card.comments.isEmpty { Text("\(card.comments.count) mesaj") }
                if card.lane != .done, !card.checks.isEmpty {
                    Text("\(card.checks.count(where: \.done))/\(card.checks.count)").monospacedDigit()
                        .help("Biten madde sayısı").accessibilityLabel("\(card.checks.count) maddenin \(card.checks.count(where: \.done)) tanesi bitti")
                }
            }.font(.system(size: 11)).foregroundStyle(WorkspaceStyle.faint).lineLimit(1)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering ? WorkspaceStyle.hover : WorkspaceStyle.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WorkspaceStyle.hairline))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: open)
        .draggable(card.id)
        .contextMenu {
            Button("Aç", action: open)
            if card.lane != .doing || !runs.state(card.id, in: store).busy {
                Button(runs.session(card.id, in: store) == nil ? "Başlat" : "Devam ettir") { runs.move(card.id, to: .doing, store: store) }
            }
            Divider()
            Menu("Taşı") { MoveTaskMenu(card: card) }
            if let tab = runs.session(card.id, in: store) { Button("Oturuma git") { store.selectedTabID = tab.id } }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .accessibilityAction(named: "Başlat") { if card.lane != .done { runs.move(card.id, to: .doing, store: store) } }
    }
}

private struct MoveTaskMenu: View {
    @EnvironmentObject private var store: Store
    let card: TaskBoardFile.Card
    var body: some View {
        ForEach(TaskBoardFile.Lane.allCases.filter { $0 != card.lane && $0 != .doing }) { lane in
            Button(lane.rawValue) { TaskRuns.shared.move(card.id, to: lane, store: store) }
        }
    }
}

/// Projects on this Mac and any other folder, to say where a task is worked on.
private struct FolderMenu: View {
    @EnvironmentObject private var store: Store
    let pick: (String) -> Void
    var body: some View {
        ForEach(store.groups.filter { !$0.isRemote && !($0.directory ?? "").isEmpty }) { group in
            Button(group.name) { pick(group.directory ?? "") }
        }
        Divider()
        Button("Başka klasör…") { if let folder = Store.chooseFolder(prompt: "Bu iş hangi klasörde yapılacak?") { pick(folder) } }
    }
}

/// Asked only when a card names a folder away from your projects, or there are no projects yet.
private struct ChooseFolderSheet: View {
    @EnvironmentObject private var store: Store
    let id: String
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(id) hangi klasörde yapılacak?").font(.system(size: 18, weight: .semibold))
            Text("Seçimin karta yazılır, aynı etiketli işlerde bir daha sorulmaz.").font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.muted)
            if let folder = TaskRuns.shared.suggestion(for: id) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Kartta yazan: \((folder as NSString).abbreviatingWithTildeInPath)").font(.system(size: 13)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Bu klasörde başlat") { TaskRuns.shared.choose(folder, for: id, start: true, store: store) }.buttonStyle(WorkspaceButton(primary: true)).fixedSize()
                }
            }
            HStack {
                Menu("Klasör seç ve başlat") { FolderMenu { TaskRuns.shared.choose($0, for: id, start: true, store: store) } }.fixedSize()
                Spacer()
                Button("Vazgeç") { TaskRuns.shared.asking = nil }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 440)
    }
}

/// What the task's session is doing, in a word and a colour.
struct RunLabel: View {
    let state: TaskRuns.State
    var tab: UUID?
    var body: some View {
        // Its own view of the session: the board isn't drawn again for every step an agent takes.
        WithRuntime(tab) { rt in row(state == .working ? rt.statusDetail.map { "Çalışıyor · \($0.prefix(80))" } : nil) }
    }

    private func row(_ detail: String?) -> some View {
        HStack(spacing: 6) {
            Circle().fill(state.color).frame(width: 6, height: 6)
            Text(detail ?? state.text).lineLimit(2).font(.system(size: 12, weight: .medium)).foregroundStyle(state.color).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One task in full: what is wanted and how on the left with what happened since, and where it
/// stands on the right, where it can be changed.
struct TaskSheet: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var board = TaskBoard.shared
    @ObservedObject private var runs = TaskRuns.shared
    @ObservedObject private var inbox = TaskInbox.shared
    private static let end = "end"
    let id: String
    let close: () -> Void
    @State private var showsPast = false
    @State private var newCheck = ""
    @State private var step = ""
    /// The card as it was when editing began, and its text since.
    @State private var editing: TaskBoardFile.Card?
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            if let file = board.file, let card = file.cards.first(where: { $0.id == id }) {
                top(card, project: file.project(of: card))
                WorkspaceStyle.hairline.frame(height: 1)
                if editing != nil { editor(card) } else {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            ScrollViewReader { scroll in
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 24) {
                                        content(card)
                                        section("Sohbet") { TaskConversation(card: card) }
                                        if let tab = runs.session(id, in: store) { SessionDesk(tab: tab) }
                                        Color.clear.frame(height: 1).id(Self.end)
                                    }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .onAppear { if !card.comments.isEmpty { DispatchQueue.main.async { scroll.scrollTo(Self.end, anchor: .bottom) } } }
                                .onChange(of: runs.state(id, in: store) == .needsYou) { _, asks in if asks { scroll.scrollTo(Self.end, anchor: .bottom) } }
                                .onChange(of: card.comments.count + (inbox.reading[id] == nil ? 0 : 1)) { withAnimation(.snappy(duration: 0.25)) { scroll.scrollTo(Self.end, anchor: .bottom) } }
                            }
                            WorkspaceStyle.hairline.frame(height: 1)
                            TaskChatBox(card: card)
                        }
                        WorkspaceStyle.hairline.frame(width: 1)
                        ScrollView { side(card, file: file).padding(20) }.frame(width: 264).background(WorkspaceStyle.well)
                    }
                }
            } else {
                Text("\(id) artık listede yok.").padding(24)
                Button("Kapat", action: close).padding(.bottom, 24)
            }
        }
        .frame(maxWidth: 1040, maxHeight: 820)
        .background(WorkspaceStyle.background)
        .onAppear { board.problem = nil }
        .onDisappear { runs.leaveEditing = nil }
        .onChange(of: editing == nil) { _, done in
            // Esc leaves the editor first, and the card on the next press.
            runs.leaveEditing = done ? nil : { editing = nil; board.problem = nil; runs.leaveEditing = nil; return true }
        }
        .onChange(of: board.file?.cards.first { $0.id == id }?.step, initial: true) { _, now in step = now ?? "" }
    }

    private func top(_ card: TaskBoardFile.Card, project: String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if let project { WorkspaceProjectIcon(name: project, image: nil, pinned: false, size: 40) }
            VStack(alignment: .leading, spacing: 4) {
                Text([project ?? "Projesi belirsiz", card.label?.area, card.id].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
                Text(card.heading.task).font(.system(size: 20, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if editing == nil {
                Button("Düzenle") { draft = card.source; board.problem = nil; editing = card }
                Button("Kapat", action: close).help("Esc")
            }
        }.padding(.horizontal, 24).padding(.vertical, 20)
    }

    private func editor(_ card: TaskBoardFile.Card) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TextEditor(text: $draft).font(.system(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden)
                .padding(8).background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) {
                problem
                Spacer()
                Button("Vazgeç") { editing = nil; board.problem = nil }
                Button("Kaydet") {
                    if let original = editing, board.edit({ try $0.replacing(original, with: draft) }) { editing = nil }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24)
    }

    @ViewBuilder private var problem: some View {
        if let problem = board.problem { Text(problem).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.red) }
    }

    // MARK: What is wanted

    private func content(_ card: TaskBoardFile.Card) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            problem
            if let text = card.value("Ne isteniyor") { section("Ne isteniyor") { paragraph(text) } }
            if let text = card.value("Nasıl") { section("Nasıl olmalı") { paragraph(text) } }
            section("Yapılacaklar", count: card.checks.isEmpty ? nil : "\(card.checks.count(where: \.done))/\(card.checks.count)") {
                ForEach(Array(card.checks.enumerated()), id: \.offset) { _, check in
                    Button { board.edit { try $0.ticking(id, check) } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: check.done ? "checkmark.square.fill" : "square")
                                .foregroundStyle(check.done ? WorkspaceStyle.mint : WorkspaceStyle.muted)
                            Text(check.text).foregroundStyle(check.done ? WorkspaceStyle.muted : WorkspaceStyle.text)
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }.font(.system(size: 13.5)).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(check.done ? .isSelected : [])
                }
                TextField("Madde ekle", text: $newCheck).textFieldStyle(.plain).font(.system(size: 13)).onSubmit(addCheck)
            }
            past(card)
        }
    }

    /// What happened and what was noted, folded: the conversation comes right under what is wanted.
    @ViewBuilder private func past(_ card: TaskBoardFile.Card) -> some View {
        let images = card.fields.filter { ["Görsel", "Görseller"].contains($0.key) }
        // Written when the task came in and not dated: what happened since may have settled it.
        let notes = card.fields.filter { $0.key == "Not" || $0.key.isEmpty }
        if !images.isEmpty || !notes.isEmpty || !card.history.isEmpty {
            Button(showsPast ? "Geçmişi ve notları gizle" : "Geçmişi ve notları göster") { showsPast.toggle() }
                .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
        }
        if showsPast {
            if !images.isEmpty { section("Görsellerde ne var") { ForEach(Array(images.enumerated()), id: \.offset) { _, field in paragraph(field.shown) } } }
            if !card.history.isEmpty {
                section("Ne oldu") {
                    ForEach(Array(card.history.enumerated()), id: \.offset) { _, event in
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.date).font(.system(size: 12).monospacedDigit()).foregroundStyle(WorkspaceStyle.muted)
                                Text(event.kind).font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.faint)
                            }.frame(width: 104, alignment: .leading)
                            paragraph(event.text)
                        }.padding(.bottom, 8)
                    }
                }
            }
            if !notes.isEmpty { section("İlk notlar") { ForEach(Array(notes.enumerated()), id: \.offset) { _, field in paragraph(field.shown) } } }
        }
    }

    private func section<Content: View>(_ title: String, count: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
                if let count { Text(count).font(.system(size: 12).monospacedDigit()).foregroundStyle(WorkspaceStyle.muted) }
            }
            content()
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(Self.linked(text)).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(WorkspaceStyle.text)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    /// Web addresses open on a click; the text comes from messages, so nothing else in it does.
    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for match in text.matches(of: #/https?:\/\/[^\s"“”<>)]+/#) {
            guard let url = TermView.webURL(from: String(match.output)),
                  let start = AttributedString.Index(match.range.lowerBound, within: result),
                  let end = AttributedString.Index(match.range.upperBound, within: result) else { continue }
            result[start..<end].link = url
        }
        return result
    }

    // MARK: Where it stands

    private func side(_ card: TaskBoardFile.Card, file: TaskBoardFile) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if card.lane != .done { run(card) }
            fact("Durum") {
                Picker("Durum", selection: Binding(get: { card.lane }, set: { runs.move(id, to: $0, store: store) })) {
                    ForEach(TaskBoardFile.Lane.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden()
            }
            if card.column == .todo {
                if card.lane == .waiting {
                    let current = card.waitsFor ?? TaskBoardFile.someone
                    let names = file.cards.filter { $0.column == .todo }.compactMap(\.waitsFor)
                    fact("Kimi, neyi bekliyor") {
                        Picker("Kimi, neyi bekliyor", selection: Binding(get: { current }, set: { who in
                            board.edit { try $0.settingTurn(id, who: who, step: card.step ?? "") }
                        })) {
                            ForEach(Set(names + [current, TaskBoardFile.someone]).sorted(), id: \.self) { Text($0).tag($0) }
                        }.labelsHidden()
                    }
                }
                fact("Sıradaki adım") {
                    TextField("Yaz ve Return'e bas", text: $step, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
                        .onSubmit { board.edit { try $0.settingTurn(id, who: card.waitsFor ?? TaskBoardFile.mine, step: step) } }
                }
            }
            if let request = card.request {
                fact("İsteyen") {
                    Text(request.name)
                    if let place = request.place { Text(place).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted) }
                }
                if let time = request.time { fact("Ne zaman istendi") { Text(time) } }
            }
            if let project = card.value("Proje") { fact("Proje") { Text(project).fixedSize(horizontal: false, vertical: true) } }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The agent's side of it: what it is doing, where, and the way into its session.
    private func run(_ card: TaskBoardFile.Card) -> some View {
        let state = runs.state(id, in: store), tab = runs.session(id, in: store), folder = tab == nil ? runs.suggestion(for: id) : runs.folder(of: id, in: store)
        return VStack(alignment: .leading, spacing: 12) {
            if tab != nil || card.lane == .doing { RunLabel(state: state, tab: tab?.id) }
            HStack(spacing: 8) {
                if !state.busy || runs.onlyAsked(id), !runs.queue.contains(id) {
                    Button(tab == nil || runs.onlyAsked(id) ? "Başlat" : "Devam ettir") { runs.move(id, to: .doing, store: store) }.buttonStyle(WorkspaceButton(primary: true)).fixedSize()
                }
            }
            fact("Çalışacağı klasör") {
                if tab == nil {
                    Menu(folder.map { ($0 as NSString).lastPathComponent } ?? "Ajan bulacak") { FolderMenu { runs.choose($0, for: id, start: false, store: store) } }
                } else {
                    Text(folder.map { ($0 as NSString).lastPathComponent } ?? "")
                }
                if let folder {
                    Text((folder as NSString).abbreviatingWithTildeInPath).font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.muted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func fact<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
            content()
        }.font(.system(size: 13)).foregroundStyle(WorkspaceStyle.text)
    }

    private func addCheck() {
        let text = newCheck.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if board.edit({ try $0.addingCheck(id, text) }) { newCheck = "" }
    }
}

private struct NewTaskSheet: View {
    @ObservedObject private var board = TaskBoard.shared
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var detail = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Yeni iş").font(.system(size: 18, weight: .semibold))
            TextField("Kısa iş adı", text: $title).textFieldStyle(.roundedBorder)
            TextField("Ne yapılacak", text: $detail, axis: .vertical).lineLimit(4...8).textFieldStyle(.roundedBorder)
            if let problem = board.problem { Text(problem).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.red) }
            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ekle") {
                    if board.edit({ $0.adding(title, detail: detail, by: WorkspaceStyle.name).text }) { dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 440).onAppear { board.problem = nil }
    }
}
