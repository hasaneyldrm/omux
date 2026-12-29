import SwiftUI
import UniformTypeIdentifiers

/// A box for a message, with files and pictures dropped on it or pasted.
struct TaskComposer: View {
    let placeholder: String
    @Binding var text: String
    @Binding var files: [URL]
    var busy = false
    var takesFocus = false
    let send: () -> Void
    @FocusState private var focused: Bool
    @State private var dropping = false
    @State private var monitor: Any?

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !files.isEmpty {
                HStack(spacing: 8) {
                    ForEach(files, id: \.self) { file in
                        HStack(spacing: 8) {
                            Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).frame(maxWidth: 160)
                            Button("Çıkar") { files.removeAll { $0 == file } }.buttonStyle(.plain).foregroundStyle(WorkspaceStyle.muted)
                                .accessibilityLabel("\(file.lastPathComponent) ekini çıkar")
                        }
                        .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 24)
                        .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(placeholder, text: $text, axis: .vertical).lineLimit(1...6).textFieldStyle(.plain).font(.system(size: 13.5))
                    .focused($focused).onSubmit(submit).padding(.vertical, 8)
                Button("Gönder", action: submit).buttonStyle(WorkspaceButton(primary: true)).fixedSize().disabled(empty || busy)
            }
        }
        .padding(.leading, 12).padding([.trailing, .vertical], 4).padding(.top, files.isEmpty ? 0 : 4)
        .background(WorkspaceStyle.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(dropping || focused ? WorkspaceStyle.accent.opacity(0.56) : WorkspaceStyle.stroke))
        .onDrop(of: [UTType.fileURL, .png, .tiff, .image], isTargeted: $dropping) { providers in take(providers); return true }
        .onAppear {
            if takesFocus { DispatchQueue.main.async { focused = true } }
            // The field itself only takes text.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard focused, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "v" else { return event }
                let pasted = TaskAttachment.pasted()
                add(pasted)
                return pasted.isEmpty ? event : nil
            }
        }
        .onDisappear { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    }

    private func submit() { if !empty, !busy { send() } }

    private func add(_ urls: [URL]) { files += urls.filter { $0.isFileURL && !files.contains($0) } }

    private func take(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                    guard let url = (item as? URL) ?? (item as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }) else { return }
                    Task { @MainActor in add([url]) }
                }
            } else {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let url = data.flatMap(TaskAttachment.save) else { return }
                    Task { @MainActor in add([url]) }
                }
            }
        }
    }
}

/// Questions about the whole list, answered under the message box. Left out where there is no room.
struct TaskListQuestions: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var inbox = TaskInbox.shared

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(["Bugün önce ne yapayım?", "Kimden cevap bekliyorum?"], id: \.self) { question in
                    Button(question) { inbox.text = question; inbox.submit(store) }.buttonStyle(WorkspaceButton()).fixedSize()
                }
            }
            Color.clear.frame(width: 0, height: 0)
        }.disabled(!inbox.text.isEmpty || !inbox.files.isEmpty || inbox.phase == .reading)
    }
}

/// The board's message box, and what became of the message under it.
struct TaskInboxBox: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var inbox = TaskInbox.shared
    let file: TaskBoardFile
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TaskComposer(placeholder: "Gelen cevabı yapıştır, bir şey sor ya da ne yaptığını yaz; işi ben bulurum", text: $inbox.text, files: $inbox.files,
                         busy: inbox.phase == .reading) { inbox.submit(store) }
            result
        }
    }

    @ViewBuilder private var result: some View {
        switch inbox.phase {
        case .idle: EmptyView()
        case .reading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Hangi iş olduğuna bakılıyor").foregroundStyle(WorkspaceStyle.muted)
            }.font(.system(size: 12.5)).frame(height: 32)
        case .sending(let target, let reading, _):
            row {
                words(name(target), "\(Self.plan(reading, target)) · \(TaskInbox.grace) saniye içinde gönderiliyor")
                Spacer(minLength: 0)
                Button("Başka iş") { inbox.change() }.buttonStyle(WorkspaceButton())
                Button("Vazgeç") { inbox.cancel() }.buttonStyle(WorkspaceButton())
                Button("Hemen gönder") { inbox.send(store) }.buttonStyle(WorkspaceButton(primary: true))
            }
        case .choosing(let reading, let message):
            VStack(alignment: .leading, spacing: 8) {
                Text("Hangi iş?").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
                ForEach(reading.cards, id: \.self) { id in
                    Button { inbox.choose(.card(id), store) } label: {
                        Text(name(.card(id))).font(.system(size: 13)).foregroundStyle(WorkspaceStyle.ink).lineLimit(1)
                            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .background(WorkspaceStyle.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(WorkspaceStyle.hairline))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                HStack(spacing: 8) {
                    Menu(reading.cards.isEmpty ? "Kart seç" : "Başka kart") {
                        ForEach(file.cards.filter { $0.lane != .done && !reading.cards.contains($0.id) }) { card in
                            Button(name(.card(card.id))) { inbox.choose(.card(card.id), store) }
                        }
                    }.fixedSize()
                    Button("Yeni iş aç") { inbox.choose(.new(reading.title.isEmpty ? TaskInbox.title(message.text) : reading.title), store) }.buttonStyle(WorkspaceButton())
                    Button("Vazgeç") { inbox.cancel() }.buttonStyle(WorkspaceButton())
                }
            }.padding(12).background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .answered(let answer):
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    Text(answer).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(WorkspaceStyle.text).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 200).fixedSize(horizontal: false, vertical: true)
                Button("Kapat") { inbox.cancel() }.buttonStyle(WorkspaceButton())
            }.padding(12).background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .sent(let id, let what):
            row {
                words(name(.card(id)), what)
                Spacer(minLength: 0)
                Button("Kartı aç") { open(id) }.buttonStyle(WorkspaceButton())
                Button("Kapat") { inbox.cancel() }.buttonStyle(WorkspaceButton())
            }
        }
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8, content: content).padding(.leading, 12).padding([.trailing, .vertical], 8)
            .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
            Text(detail).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
        }.lineLimit(1)
    }

    private func name(_ target: TaskInbox.Target) -> String {
        switch target {
        case .new(let title): "Yeni iş · \(title)"
        case .card(let id): [id, file.cards.first { $0.id == id }?.title].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// What will happen, said before it does.
    static func plan(_ reading: TaskReading, _ target: TaskInbox.Target) -> String {
        if case .new = target { return "Sıra sende’ye eklenecek" }
        return switch reading.intent {
        case .ask, .board: "Ajan cevaplayacak, işe başlamayacak"
        case .work, .new: "Ajan buradan devam edecek"
        case .sent: "Bekliyor’a geçecek: \(reading.person.isEmpty ? TaskBoardFile.someone : reading.person) bekleniyor"
        case .done: "Yapıldı’ya geçecek"
        case .later: "Backlog’a geçecek"
        case .note: "Karta yazılacak"
        }
    }
}

/// The conversation on a card: you on the right, agents and those who answered on the left.
struct TaskConversation: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var runs = TaskRuns.shared
    @ObservedObject private var inbox = TaskInbox.shared
    let card: TaskBoardFile.Card

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(card.comments.enumerated()), id: \.offset) { _, comment in
                bubble(comment.text, by: comment.author, at: comment.date, mine: comment.author == WorkspaceStyle.name && !comment.isReply)
            }
            if let message = inbox.reading[card.id] { bubble(message.written, by: WorkspaceStyle.name, at: "gönderiliyor", mine: true) }
            let state = runs.state(card.id, in: store)
            if state == .starting || state == .working {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(runs.asked.contains(card.id) ? "Ajan cevap yazıyor" : "Ajan çalışıyor")
                }.font(.system(size: 12.5)).foregroundStyle(WorkspaceStyle.muted)
            }
        }
    }

    private func bubble(_ text: String, by author: String, at date: String, mine: Bool) -> some View {
        HStack(spacing: 0) {
            if mine { Spacer(minLength: 64) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(mine ? "Sen" : author).font(.system(size: 12, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink)
                    Text(date).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(WorkspaceStyle.muted)
                    if !mine {
                        Button("Kopyala") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }.buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
                    }
                }
                Text(TaskSheet.linked(text)).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(WorkspaceStyle.text)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(mine ? WorkspaceStyle.accent.opacity(0.12) : WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if !mine { Spacer(minLength: 64) }
        }
    }
}

/// Where you write on a card, with the questions asked most often one click away.
struct TaskChatBox: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var inbox = TaskInbox.shared
    @ObservedObject private var runs = TaskRuns.shared
    let card: TaskBoardFile.Card
    @State private var text = ""
    @State private var files: [URL] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // What the agent offers is an order, the rest only ask.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(card.suggestions, id: \.self) { words in
                        Button(words) { inbox.say(.init(text: words), on: card.id, direct: .work, store: store) }.buttonStyle(WorkspaceButton(primary: words == card.suggestions.first))
                    }
                    ForEach(Self.questions(for: card), id: \.self) { question in
                        Button(question) { inbox.say(.init(text: question), on: card.id, direct: .ask, store: store) }.buttonStyle(WorkspaceButton())
                    }
                }.disabled(inbox.reading[card.id] != nil || runs.asked.contains(card.id))
            }
            TaskComposer(placeholder: "Soru sor, ne istediğini yaz ya da gelen cevabı yapıştır", text: $text, files: $files, busy: inbox.reading[card.id] != nil, takesFocus: true) {
                inbox.say(.init(text: text.trimmingCharacters(in: .whitespacesAndNewlines), files: files), on: card.id, store: store)
                text = ""
                files = []
            }
            Text(inbox.outcome[card.id] ?? "Soru sormak işi başlatmaz. “Yap” dersen başlar, “gönderdim” dersen cevap bekler, “bitti” dersen kapanır.")
                .font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 24).padding(.vertical, 12)
            .onAppear { if let draft = inbox.drafts[card.id] { text = draft.text; files = draft.files } }
            .onChange(of: text) { keep() }.onChange(of: files) { keep() }
    }

    private func keep() { inbox.drafts[card.id] = text.isEmpty && files.isEmpty ? nil : .init(text: text, files: files) }

    static func questions(for card: TaskBoardFile.Card) -> [String] {
        switch card.lane {
        case .waiting: ["Hatırlatma mesajı taslağı yaz", "Neyi bekliyoruz?"]
        case .done: ["Ne yapıldı?"]
        default: ["Ne kaldı?", "Bu nasıl yapılacak?"]
        }
    }
}
