import Foundation

/// A list of work kept in one Markdown file, which an hourly ChatGPT task, agents and you all
/// write to: `## ` sections as columns, `### T-12 · Title` entries as cards. The file stays the
/// only copy. Every edit here moves or changes whole lines of one card and leaves the rest as is.
struct TaskBoardFile: Equatable {
    enum Column: String, CaseIterable, Identifiable {
        case todo = "Yapılacak", doing = "Yapılıyor", unsure = "Emin değilim", backlog = "Backlog", done = "Biten"
        var id: Self { self }
    }

    /// What the board shows. "Yapılacak" is split by whose turn it is, from the card's "Sıra" line,
    /// so what others hold up doesn't stand among what you can do now.
    enum Lane: String, CaseIterable, Identifiable {
        case backlog = "Backlog", mine = "Sıra sende", doing = "Yapılıyor", waiting = "Bekliyor", done = "Yapıldı"
        var id: Self { self }
    }

    struct Field: Equatable {
        let key: String
        let value: String
        /// Without the message numbers at its end, which are there for the hourly check only.
        var shown: String {
            guard let mark = value.range(of: "Mesaj: ", options: .backwards), mark.upperBound < value.endIndex,
                  value[mark.upperBound...].allSatisfy({ $0.isASCII && $0.isNumber || $0 == "," || $0 == " " }) else { return value }
            return String(value[..<mark.lowerBound].reversed().drop(while: \.isWhitespace).reversed())
        }
    }

    /// "- [ ] Something to do", "- [x] Something done" on a card.
    struct Check: Equatable {
        let text: String
        let done: Bool
    }

    /// One dated line of a card: "- Durum (02.02 12:00): …".
    struct Event: Equatable {
        let kind: String
        let date: String
        let text: String
    }

    /// "- Yorum (Ada, 02.02 12:00): …", or "- Cevap (Ada, …): …" for what someone answered elsewhere.
    struct Comment: Equatable {
        let author: String
        let date: String
        let text: String
        var isReply = false
    }

    /// What a card shows is worked out once, when the file is read: the board draws it many times.
    struct Card: Identifiable, Equatable {
        /// "T-12"; never changes and is never used again.
        let id: String
        let title: String
        let column: Column
        /// The card's own lines, heading included, without the blank ones after it.
        let source: String
        let fields: [Field]
        let checks: [Check]
        /// What happened to it, the latest first.
        let history: [Event]
        /// What you, the agents and those you asked wrote on it, in the order it was written.
        let comments: [Comment]
        /// "Project: task" and "Project · task" titles in two parts, so the task reads first.
        let heading: (project: String?, task: String)
        /// "- Etiket: Project · Part of it".
        let label: (project: String, area: String?)?
        /// The day and month of each dated line, the request's included.
        private let days: [(Int, Int)]

        static func == (a: Card, b: Card) -> Bool { a.id == b.id && a.column == b.column && a.source == b.source }

        init(id: String, title: String, column: Column, source: String, fields: [Field], checks: [Check]) {
            self.id = id
            self.title = title
            self.column = column
            self.source = source
            self.fields = fields
            self.checks = checks
            let said = fields.map(Self.comment)
            comments = said.compactMap { $0 }
            history = zip(fields, said).reversed().compactMap { field, comment in comment == nil ? Self.event(field) : nil }
            heading = Self.heading(title, project: fields.first { $0.key == "Proje" }?.value)
            let parts = fields.first { $0.key == "Etiket" }?.value.split(separator: " · ", maxSplits: 1).map(String.init) ?? []
            label = parts.first.map { ($0, parts.count > 1 ? parts[1] : nil) }
            days = fields.compactMap { Self.day(in: $0.key == "Kim" ? $0.value : $0.key) }
        }

        /// "Kind (date)" keys.
        private static func event(_ field: Field) -> Event? {
            guard field.key.hasSuffix(")"), let open = field.key.firstIndex(of: "(") else { return nil }
            let date = field.key[field.key.index(after: open)...].dropLast()
            guard date.contains(where: \.isNumber) else { return nil }
            let kind = field.key[..<open]
            return Event(kind: String(kind.hasSuffix(" ") ? kind.dropLast() : kind), date: String(date), text: field.shown)
        }
        private static func comment(_ field: Field) -> Comment? {
            guard let kind = ["Yorum", "Not", "Cevap"].first(where: { field.key.hasPrefix($0 + " (") }), field.key.hasSuffix(")") else { return nil }
            let parts = field.key.dropFirst(kind.count + 2).dropLast().split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, parts[1].hasPrefix(" "), parts[1].contains(where: \.isNumber),
                  !field.key.dropFirst(kind.count + 2).dropLast().contains(where: { "()".contains($0) }) else { return nil }
            return Comment(author: String(parts[0]), date: String(parts[1].dropFirst()), text: field.shown, isReply: kind == "Cevap")
        }
        private static func heading(_ title: String, project: String?) -> (project: String?, task: String) {
            for mark in [": ", " · "].compactMap({ title.range(of: $0) }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                let name = title[..<mark.lowerBound], task = title[mark.upperBound...]
                if (2...32).contains(name.count), let first = task.first {
                    return (String(name), String(first).uppercased(with: Locale(identifier: "tr")) + task.dropFirst())
                }
            }
            let name = project?.prefix { !"(,;".contains($0) }.trimmingCharacters(in: .whitespaces)
            return (name.flatMap { $0.isEmpty || $0.count > 32 || ["belli değil", "yazılmamış"].contains($0) ? nil : $0 }, title)
        }
        /// The first "02.01" in the text.
        private static func day(in text: String) -> (Int, Int)? {
            let runs = text.split(omittingEmptySubsequences: false) { !($0.isASCII && $0.isNumber) && $0 != "." }
            for run in runs where run.contains(".") {
                let parts = run.split(separator: ".", omittingEmptySubsequences: false)
                if parts.count > 1, (1...2).contains(parts[0].count), (1...2).contains(parts[1].count), let day = Int(parts[0]), let month = Int(parts[1]) { return (day, month) }
            }
            return nil
        }

        /// "- Öneri: Do this | Do that": what an agent offers you to say next. Gone once you have said something.
        var suggestions: [String] {
            guard lane != .done, comments.last.map({ $0.isReply || $0.author != WorkspaceStyle.name }) != false, let line = value(TaskBoardFile.suggestionKey) else { return [] }
            return line.split(separator: "|").map { String($0.trimmingCharacters(in: .whitespaces).prefix(60)) }.filter { !$0.isEmpty }.prefix(3).map { $0 }
        }
        /// Who answered, until you or the agent write after it.
        var answeredBy: String? {
            guard lane != .done, let last = comments.last, last.isReply else { return nil }
            return last.author
        }
        /// Whole days since the last dated line, the request's included. Lines name no year: it is the latest that isn't ahead.
        func quietDays(at now: Date, calendar: Calendar = .current) -> Int? {
            let today = calendar.startOfDay(for: now)
            return days.compactMap { day, month -> Int? in
                let year = calendar.component(.year, from: now)
                return [year, year - 1].lazy.compactMap { year -> Int? in
                    let parts = DateComponents(year: year, month: month, day: day)
                    guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts), date <= today else { return nil }
                    return calendar.dateComponents([.day], from: date, to: today).day
                }.first
            }.min()
        }
        /// "Ada Bel (birebir) · 01.02 09:00" in its three parts.
        var request: (name: String, place: String?, time: String?)? {
            guard let line = value("Kim") else { return nil }
            let parts = line.split(separator: " · ", maxSplits: 1).map(String.init)
            guard let who = parts.first else { return nil }
            let name = who.prefix { !"(,".contains($0) }.trimmingCharacters(in: .whitespaces)
            let place = who.firstMatch(of: #/\(([^)]*)\)/#).map { String($0.1) }
            return (name, place, parts.count > 1 ? parts[1] : nil)
        }

        func value(_ key: String) -> String? { fields.first { $0.key == key }?.value }
        /// The last thing written about how it stands; later lines win over earlier ones.
        var status: Field? { fields.last { $0.key.hasPrefix("Durum") || $0.key.hasPrefix("Sonuç") } }
        /// "- Sıra: Sende · Next step", or who or what it waits for instead of "Sende".
        private var turn: (who: String, step: String)? {
            guard let line = value(TaskBoardFile.turnKey) else { return nil }
            let parts = line.split(separator: "·", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return parts.first.map { ($0, parts.count > 1 ? parts[1] : "") }
        }
        var step: String? { turn.flatMap { $0.step.isEmpty ? nil : $0.step } }
        /// Who or what holds it up; nil when nothing does.
        var waitsFor: String? {
            if column == .unsure { return TaskBoardFile.unclear }
            guard column == .todo, let who = turn?.who, who != TaskBoardFile.mine else { return nil }
            return who
        }
        var lane: Lane {
            switch column {
            case .done: .done
            case .doing: .doing
            case .backlog: .backlog
            case .todo, .unsure: waitsFor == nil ? .mine : .waiting
            }
        }
        /// How it was finished, from the last "- Sonuç (date): …" line; only the proof when it gives one.
        var outcome: String? {
            guard let text = fields.last(where: { $0.key.hasPrefix("Sonuç") })?.shown else { return nil }
            guard let proof = text.range(of: "Kanıt:") else { return text }
            return text[proof.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        /// Done by the user before anyone was asked to, as the hourly check or the board noted.
        var alreadyDone: Bool {
            column == .done && fields.contains { $0.key.hasPrefix("Sonuç") && $0.value.contains(TaskBoardFile.alreadyDoneMark) }
        }
    }

    enum Failure: LocalizedError, Equatable {
        case missing(String), changed(String), invalid
        var errorDescription: String? {
            switch self {
            case .missing(let id): "\(id) dosyada bulunamadı ya da iki kez geçiyor. Liste yenilendi."
            case .changed(let id): "\(id) bu sırada başka yerden değişti. Üzerine yazılmadı; güncel hâlini açıp yeniden dene."
            case .invalid: "İlk satır “### T-numara · Başlık” olarak kalmalı ve metinde başka “##” başlığı olmamalı."
            }
        }
    }

    static let alreadyDoneMark = "yaptı zaten"
    static let turnKey = "Sıra"
    static let suggestionKey = "Öneri"
    /// "- Klasör: ~/projects/shop": where the task is worked on.
    static let folderKey = "Klasör"
    static let mine = "Sende"
    static let someone = "Cevap"
    static let unclear = "Belirsiz"

    let text: String
    let cards: [Card]
    /// "son_okuma" at the top of the file: how far the messages were read.
    let lastRead: String?
    /// The project each card is filed under.
    private let projects: [String: String]

    static func == (a: TaskBoardFile, b: TaskBoardFile) -> Bool { a.text == b.text }

    private var lines: [String] { text.components(separatedBy: "\n") }

    init(_ text: String) {
        self.text = text
        let lines = text.components(separatedBy: "\n")
        lastRead = lines.prefix { !$0.hasPrefix("## ") }.first { $0.hasPrefix("son_okuma:") }
            .map { $0.dropFirst("son_okuma:".count).trimmingCharacters(in: .whitespaces) }
        var cards: [Card] = [], column: Column?
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("## ") { column = Self.column(line) }
            guard let column, let heading = Self.heading(line) else { continue }
            let source = lines[Self.block(at: index, in: lines)]
            cards.append(Card(id: heading.id, title: heading.title, column: column, source: source.joined(separator: "\n"),
                              fields: source.dropFirst().filter { Self.check($0) == nil }.compactMap(Self.field),
                              checks: source.compactMap(Self.check)))
        }
        self.cards = cards
        projects = Self.projects(cards)
    }

    private static func column(_ line: String) -> Column? {
        Column(rawValue: line.dropFirst(3).trimmingCharacters(in: .whitespaces))
    }

    private static func heading(_ line: String) -> (id: String, title: String)? {
        guard line.hasPrefix("### T-"), let match = line.wholeMatch(of: #/### (T-\d+)(?:\s*·\s*|\s+)(.*)/#) else { return nil }
        return (String(match.1), match.2.trimmingCharacters(in: .whitespaces))
    }

    private static func check(_ line: String) -> Check? {
        guard line.hasPrefix("- ["), let mark = line.dropFirst(3).first, " xX".contains(mark), line.dropFirst(4).hasPrefix("] "), line.count > 6 else { return nil }
        return Check(text: String(line.dropFirst(6)), done: mark != " ")
    }

    /// The project a card is filed under. A card without a label goes by its title, under a labelled
    /// project that name starts with: "Shop web" is the Shop's.
    func project(of card: Card) -> String? { projects[card.id] }

    private static func projects(_ cards: [Card]) -> [String: String] {
        func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "ı", with: "i").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
                .filter { $0.isLetter || $0.isNumber }
        }
        let labelled = cards.compactMap(\.label?.project).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.map { ($0, plain($0)) }
        return cards.reduce(into: [:]) { found, card in
            if let label = card.label { found[card.id] = label.project; return }
            guard let name = card.heading.project else { return }
            let own = plain(name)
            found[card.id] = labelled.first { own.hasPrefix($0.1) }?.0 ?? name
        }
    }

    /// Where the task is worked on: its own folder, else that of a card with the very same label.
    /// Nothing looser: an agent started in the wrong folder does the wrong work.
    func folder(of card: Card) -> String? {
        card.value(Self.folderKey) ?? card.value("Etiket").flatMap { label in
            cards.first { $0.value("Etiket") == label && $0.value(Self.folderKey) != nil }?.value(Self.folderKey)
        }
    }

    /// "- Key: value", with a date and time in the key allowed: "- Durum (02.02 18:09): …".
    private static func field(_ line: String) -> Field? {
        if line.hasPrefix("- ") {
            let text = line.dropFirst(2)
            if let end = text.firstIndex(where: { $0 == ":" || $0 == "(" }), end > text.startIndex, text[..<end].count <= 40 {
                if text[end] == ":" { return field(text[..<end], text[text.index(after: end)...]) }
                if let close = text[end...].firstIndex(of: ")") {
                    let inside = text[text.index(after: end)..<close], rest = text[text.index(after: close)...]
                    if rest.first == ":", (1...80).contains(inside.count) { return field(text[...close], rest.dropFirst()) }
                    if rest.first == " ", inside.contains(where: \.isNumber) { return field(text[...close], rest) }
                }
            }
        }
        let plain = (line.hasPrefix("- ") ? String(line.dropFirst(2)) : line).trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? nil : Field(key: "", value: plain)
    }

    private static func field(_ key: Substring, _ value: Substring) -> Field {
        Field(key: String(key), value: String(value.first == " " ? value.dropFirst() : value))
    }

    /// The lines of the card that starts at `start`, without the blank ones after it.
    private static func block(at start: Int, in lines: [String]) -> Range<Int> {
        var end = lines[(start + 1)...].firstIndex { $0.hasPrefix("### ") || $0.hasPrefix("## ") } ?? lines.count
        while end > start + 1, lines[end - 1].allSatisfy(\.isWhitespace) { end -= 1 }
        return start..<end
    }

    private func range(of id: String) throws -> Range<Int> {
        let lines = lines
        let found = lines.indices.filter { Self.heading(lines[$0])?.id == id }
        guard found.count == 1, cards.contains(where: { $0.id == id }) else { throw Failure.missing(id) }
        return Self.block(at: found[0], in: lines)
    }

    // MARK: Edits, each giving the file's new text

    static func day(_ date: Date) -> String { stamp(date, "dd.MM.yyyy") }
    private static func stamp(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    /// Puts the card on top of another column, with a line on it when that settles or reopens it.
    func moving(_ id: String, to column: Column, by name: String, worked: Bool = false, on date: Date = Date()) throws -> String {
        let range = try range(of: id)
        guard let card = cards.first(where: { $0.id == id }), card.column != column else { return text }
        var lines = lines
        var block = Array(lines[range])
        if column == .done { block.append("- Sonuç (\(Self.day(date))): \(name) " + (worked ? "kontrol etti, bitti." : "\(Self.alreadyDoneMark), panodan işaretlendi.")) }
        else if card.column == .done { block.append("- Durum (\(Self.day(date))): Panodan yeniden açıldı.") }
        var end = range.upperBound
        while end < lines.count, lines[end].allSatisfy(\.isWhitespace), end < lines.count - 1 { end += 1 }
        lines.removeSubrange(range.lowerBound..<end)
        return Self.inserting(block, on: column, into: lines)
    }

    /// Puts the card in a lane; `worked` says an agent did it, so it wasn't done already. A turn set by hand has no next step: the old one was for the old turn.
    func placing(_ id: String, in lane: Lane, by name: String, worked: Bool = false, on date: Date = Date()) throws -> String {
        guard let card = cards.first(where: { $0.id == id }) else { throw Failure.missing(id) }
        guard card.lane != lane else { return text }
        switch lane {
        case .doing: return try moving(id, to: .doing, by: name, on: date)
        case .backlog: return try moving(id, to: .backlog, by: name, on: date)
        case .done: return try moving(id, to: .done, by: name, worked: worked, on: date)
        case .mine, .waiting:
            let moved = TaskBoardFile(try moving(id, to: .todo, by: name, on: date))
            if moved.cards.first(where: { $0.id == id })?.lane == lane { return moved.text }
            return try moved.settingTurn(id, who: lane == .mine ? Self.mine : Self.someone, step: "")
        }
    }

    func settingTurn(_ id: String, who: String, step: String) throws -> String {
        let step = Self.oneLine(step)
        return try setting(Self.turnKey, to: who + (step.isEmpty ? "" : " · " + step), on: id)
    }

    /// Waits for `who` from now on, wherever the card was.
    func waiting(_ id: String, for who: String, step: String, by name: String, on date: Date = Date()) throws -> String {
        let who = Self.oneLine(who).replacingOccurrences(of: "·", with: "")
        return try TaskBoardFile(try moving(id, to: .todo, by: name, on: date)).settingTurn(id, who: who.isEmpty || who == Self.mine ? Self.someone : who, step: step)
    }

    /// Changes the card's "- Key: …" line, or puts one under its title.
    func setting(_ key: String, to value: String, on id: String) throws -> String {
        let range = try range(of: id), line = "- \(key): " + Self.oneLine(value)
        var lines = lines
        if let old = lines[range].firstIndex(where: { $0.hasPrefix("- \(key):") }) { lines[old] = line }
        else { lines.insert(line, at: range.lowerBound + 1) }
        return lines.joined(separator: "\n")
    }

    /// Ticks or unticks the item with these words, wherever it now stands on the card.
    func ticking(_ id: String, _ check: Check) throws -> String {
        let range = try range(of: id)
        var lines = lines
        guard let index = lines[range].firstIndex(where: { Self.check($0) == check }) else { throw Failure.changed(id) }
        lines[index] = "- [\(check.done ? " " : "x")] " + check.text
        return lines.joined(separator: "\n")
    }

    func addingCheck(_ id: String, _ text: String) throws -> String {
        let range = try range(of: id)
        var lines = lines
        let last = lines[range].lastIndex { Self.check($0) != nil } ?? lines[range].lastIndex {
            $0.hasPrefix("- Nasıl:") || $0.hasPrefix("- Ne isteniyor:") } ?? range.lowerBound
        lines.insert("- [ ] " + Self.oneLine(text), at: last + 1)
        return lines.joined(separator: "\n")
    }

    private static func inserting(_ block: [String], on column: Column, into original: [String]) -> String {
        var lines = original
        func section(_ column: Column) -> Int? { lines.firstIndex { $0.hasPrefix("## ") && Self.column($0) == column } }
        if section(column) == nil {
            // In the columns' order: before the next one that is there, else at the end.
            let later = Column.allCases.drop { $0 != column }.dropFirst().compactMap(section).first
            if let later { lines.insert(contentsOf: ["## " + column.rawValue, ""], at: later) }
            else {
                while lines.last?.allSatisfy(\.isWhitespace) == true { lines.removeLast() }
                lines += ["", "## " + column.rawValue, ""]
            }
        }
        guard let start = section(column) else { return original.joined(separator: "\n") }
        var next = start + 1
        while next < lines.count, lines[next].allSatisfy(\.isWhitespace) { next += 1 }
        lines.replaceSubrange((start + 1)..<next, with: [""] + block + [""])
        return lines.joined(separator: "\n")
    }

    /// A new card on top of "Yapılacak", numbered one past the highest in any section.
    func adding(_ title: String, detail: String, by name: String, on date: Date = Date()) -> (text: String, id: String) {
        let highest = lines.compactMap { Self.heading($0).flatMap { Int($0.id.dropFirst(2)) } }.max() ?? 0
        let id = "T-\(highest + 1)"
        var block = ["### \(id) · \(Self.oneLine(title))", "- Kim: \(name) (panodan) · \(Self.stamp(date, "dd.MM HH:mm"))"]
        if !Self.oneLine(detail).isEmpty { block.append("- Ne isteniyor: " + Self.oneLine(detail)) }
        return (Self.inserting(block, on: .todo, into: lines), id)
    }

    func commenting(_ id: String, _ comment: String, by name: String, on date: Date = Date()) throws -> String {
        let range = try range(of: id)
        var lines = lines
        lines.insert("- Yorum (\(name), \(Self.stamp(date, "dd.MM HH:mm"))): " + Self.oneLine(comment), at: range.upperBound)
        return lines.joined(separator: "\n")
    }

    /// Replaces a card's own lines, only if they are still what the edit started from.
    func replacing(_ card: Card, with source: String) throws -> String {
        let range = try range(of: card.id)
        var lines = lines
        guard lines[range].joined(separator: "\n") == card.source else { throw Failure.changed(card.id) }
        let block = source.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        guard let first = block.first, let heading = Self.heading(first), heading.id == card.id, !heading.title.isEmpty,
              !block.dropFirst().contains(where: { $0.hasPrefix("## ") || $0.hasPrefix("### ") }) else { throw Failure.invalid }
        lines.replaceSubrange(range, with: block)
        return lines.joined(separator: "\n")
    }

    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: On disk

    /// Reads the file again, applies `edit` to what is there now and swaps the new text in whole.
    /// Someone else writing meanwhile makes it start over from their version.
    static func update(_ url: URL, backups: URL, edit: (TaskBoardFile) throws -> String) throws {
        let url = url.resolvingSymlinksInPath(), manager = FileManager.default
        for _ in 0..<5 {
            let before = try Data(contentsOf: url)
            guard let text = String(data: before, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            let result = try edit(TaskBoardFile(text))
            guard result != text else { return }
            let mode = try manager.attributesOfItem(atPath: url.path)[.posixPermissions] ?? 0o600
            let fresh = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
            defer { try? manager.removeItem(at: fresh) }
            guard manager.createFile(atPath: fresh.path, contents: Data(result.utf8), attributes: [.posixPermissions: mode]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try backup(before, of: url, in: backups)
            guard try Data(contentsOf: url) == before else { continue }
            guard rename(fresh.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            return
        }
        throw CocoaError(.fileWriteUnknown)
    }

    private static func backup(_ data: Data, of url: URL, in folder: URL, keep: Int = 50) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = stamp(Date(), "yyyy-MM-dd_HHmmss.SSS") + "_" + url.lastPathComponent
        guard manager.createFile(atPath: folder.appendingPathComponent(name).path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let all = try manager.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix("_" + url.lastPathComponent) }.sorted()
        for old in all.dropLast(keep) { try? manager.removeItem(at: folder.appendingPathComponent(old)) }
    }
}

/// A task ChatGPT runs on a schedule, read from its file. omux only shows it.
struct ScheduledTask: Identifiable, Equatable {
    let id: String
    let name: String
    let active: Bool
    let rule: [String: String]
    let prompt: String

    init?(id: String, toml: String) {
        var values: [String: String] = [:]
        for line in toml.components(separatedBy: "\n") {
            guard let match = line.wholeMatch(of: #/(\w+) = (".*")\s*/#) else { continue }
            // A basic TOML string on one line escapes the way JSON does.
            values[String(match.1)] = try? JSONDecoder().decode(String.self, from: Data(match.2.utf8))
        }
        guard let name = values["name"], let rrule = values["rrule"] else { return nil }
        self.id = id
        self.name = name
        active = values["status"] == "ACTIVE"
        prompt = values["prompt"] ?? ""
        let parts = rrule.replacingOccurrences(of: "RRULE:", with: "").split(separator: ";").map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
        rule = Dictionary(parts.filter { $0.count == 2 }.map { ($0[0], $0[1]) }, uniquingKeysWith: { first, _ in first })
    }

    var frequency: String {
        let every = Int(rule["INTERVAL"] ?? "1") ?? 1
        return switch rule["FREQ"] {
        case "HOURLY": every == 1 ? "Saatlik" : "\(every) saatte bir"
        case "DAILY": every == 1 ? "Günlük" : "\(every) günde bir"
        case "WEEKLY": "Haftalık"
        case "MONTHLY": "Aylık"
        default: "Zamanlanmış"
        }
    }

    /// Only for a plain hourly task; other rules depend on what ChatGPT counts from.
    func next(after date: Date, calendar: Calendar = .current) -> Date? {
        guard active, rule["FREQ"] == "HOURLY", rule["INTERVAL"] ?? "1" == "1", rule["BYHOUR"] == nil, rule["BYDAY"] == nil,
              let minute = Int(rule["BYMINUTE"] ?? "0") else { return nil }
        return calendar.nextDate(after: date, matching: DateComponents(minute: minute, second: 0), matchingPolicy: .nextTime)
    }

    static func all(in folder: URL) -> [ScheduledTask] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { entry in
            (try? String(contentsOf: entry.appendingPathComponent("automation.toml"), encoding: .utf8))
                .flatMap { ScheduledTask(id: entry.lastPathComponent, toml: $0) }
        }.sorted { $0.name < $1.name }
    }
}
