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
        var shown: String { value.replacing(#/\s*Mesaj: [\d, ]+$/#, with: "") }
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
        var history: [Event] {
            fields.reversed().compactMap { field in
                guard Self.comment(field) == nil, let match = field.key.wholeMatch(of: #/(.*?) ?\((.*\d.*)\)/#) else { return nil }
                return Event(kind: String(match.1), date: String(match.2), text: field.shown)
            }
        }
        /// What you, the agents and those you asked wrote on it, in the order it was written.
        var comments: [Comment] { fields.compactMap(Self.comment) }
        private static func comment(_ field: Field) -> Comment? {
            field.key.wholeMatch(of: #/(Yorum|Not|Cevap) \(([^,()]+), ([^()]*\d[^()]*)\)/#).map {
                Comment(author: String($0.2), date: String($0.3), text: field.shown, isReply: $0.1 == "Cevap")
            }
        }
        /// Who answered, until you or the agent write after it.
        var answeredBy: String? {
            guard lane != .done, let last = comments.last, last.isReply else { return nil }
            return last.author
        }
        /// Whole days since the last dated line, the request's included. Lines name no year: it is the latest that isn't ahead.
        func quietDays(at now: Date, calendar: Calendar = .current) -> Int? {
            let today = calendar.startOfDay(for: now)
            return fields.compactMap { field -> Int? in
                guard let match = (field.key == "Kim" ? field.value : field.key).firstMatch(of: #/\b(\d{1,2})\.(\d{1,2})\b/#),
                      let day = Int(match.1), let month = Int(match.2) else { return nil }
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
        /// "- Etiket: Project · Part of it".
        var label: (project: String, area: String?)? {
            guard let parts = value("Etiket")?.split(separator: " · ", maxSplits: 1).map(String.init), let project = parts.first else { return nil }
            return (project, parts.count > 1 ? parts[1] : nil)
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
        /// "Project: task" and "Project · task" titles in two parts, so the task reads first.
        var heading: (project: String?, task: String) {
            if let match = title.wholeMatch(of: #/(.{2,32}?)(?:: | · )(.+)/#) {
                let task = String(match.2)
                return (String(match.1), task.prefix(1).uppercased(with: Locale(identifier: "tr")) + task.dropFirst())
            }
            let project = value("Proje")?.prefix { !"(,;".contains($0) }.trimmingCharacters(in: .whitespaces)
            return (project.flatMap { $0.isEmpty || $0.count > 32 || ["belli değil", "yazılmamış"].contains($0) ? nil : $0 }, title)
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
    /// "- Klasör: ~/projects/shop": where the task is worked on.
    static let folderKey = "Klasör"
    static let mine = "Sende"
    static let someone = "Cevap"
    static let unclear = "Belirsiz"

    let text: String
    let cards: [Card]
    /// "son_okuma" at the top of the file: how far the messages were read.
    let lastRead: String?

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
    }

    private static func column(_ line: String) -> Column? {
        Column(rawValue: line.dropFirst(3).trimmingCharacters(in: .whitespaces))
    }

    private static func heading(_ line: String) -> (id: String, title: String)? {
        guard let match = line.wholeMatch(of: #/### (T-\d+)(?:\s*·\s*|\s+)(.*)/#) else { return nil }
        return (String(match.1), match.2.trimmingCharacters(in: .whitespaces))
    }

    private static func check(_ line: String) -> Check? {
        line.wholeMatch(of: #/- \[([ xX])\] (.+)/#).map { Check(text: String($0.2), done: $0.1 != " ") }
    }

    /// The project a card is filed under. A card without a label goes by its title, under a labelled
    /// project that name starts with: "Shop web" is the Shop's.
    func project(of card: Card) -> String? {
        if let label = card.label { return label.project }
        guard let name = card.heading.project else { return nil }
        func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "ı", with: "i").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
                .filter { $0.isLetter || $0.isNumber }
        }
        return cards.lazy.compactMap(\.label?.project).first { plain(name).hasPrefix(plain($0)) } ?? name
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
        guard let match = line.wholeMatch(of: #/- ([^:(]{1,40}(?:\([^)]{1,80}\))?): ?(.*)/#)
            ?? line.wholeMatch(of: #/- ([^:(]{1,40}\([^)]*\d[^)]*\)) (.*)/#) else {
            let plain = (line.hasPrefix("- ") ? String(line.dropFirst(2)) : line).trimmingCharacters(in: .whitespaces)
            return plain.isEmpty ? nil : Field(key: "", value: plain)
        }
        return Field(key: String(match.1), value: String(match.2))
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
