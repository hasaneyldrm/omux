import XCTest
@testable import omux

final class TaskBoardTests: XCTestCase {
    private let sample = """
    # İşler

    son_okuma: 01.02.2030 10:23 mesajına kadar

    ## Yapılacak

    ### T-4 · Second: with colon
    - Kim: Ada (birebir) · 01.02 09:00
    - Ne isteniyor: A thing. Another: thing
    - Durum (01.02): Half done
    - Durum (02.02 18:09): Nearly done. Mesaj: 17, 18
    - Mesaj: 1, 2

    ### T-2 · First
    - Kim: Bo

    ## Emin değilim

    ### T-3 · Maybe

    ## Biten

    ### T-1 · Old
    - Sonuç (01.02.2030): Ada yaptı zaten. Kanıt: commit abc

    ## Notlar
    ### T-9 · Not on the board
    free text

    """
    private let date = Date(timeIntervalSince1970: 1_900_000_000)
    private var day: String { TaskBoardFile.day(date) }

    func testReadsColumnsFieldsAndTheLatestStatus() throws {
        let board = TaskBoardFile(sample)
        XCTAssertEqual(board.cards.map(\.id), ["T-4", "T-2", "T-3", "T-1"])
        XCTAssertEqual(board.cards.map(\.column), [.todo, .todo, .unsure, .done])
        XCTAssertEqual(board.lastRead, "01.02.2030 10:23 mesajına kadar")
        let card = try XCTUnwrap(board.cards.first)
        XCTAssertEqual(card.title, "Second: with colon")
        XCTAssertEqual(card.value("Ne isteniyor"), "A thing. Another: thing")
        XCTAssertEqual(card.status?.key, "Durum (02.02 18:09)")
        XCTAssertEqual(card.status?.shown, "Nearly done.")
        XCTAssertEqual(board.cards.filter(\.alreadyDone).map(\.id), ["T-1"])
    }

    func testMovingToDoneKeepsEveryOtherLine() throws {
        let text = try TaskBoardFile(sample).moving("T-4", to: .done, by: "Ada", on: date)
        let board = TaskBoardFile(text)
        XCTAssertEqual(board.cards.map(\.id), ["T-2", "T-3", "T-4", "T-1"])
        let moved = try XCTUnwrap(board.cards.first { $0.id == "T-4" })
        XCTAssertEqual(moved.column, .done)
        XCTAssertTrue(moved.alreadyDone)
        XCTAssertTrue(moved.source.hasSuffix("- Sonuç (\(day)): Ada yaptı zaten, panodan işaretlendi."))
        let added = "- Sonuç (\(day)): Ada yaptı zaten, panodan işaretlendi."
        func content(_ text: String) -> [String] { text.components(separatedBy: "\n").filter { !$0.isEmpty && $0 != added }.sorted() }
        XCTAssertEqual(content(text), content(sample))
    }

    func testLanesFollowWhoseTurnItIs() throws {
        let board = TaskBoardFile("""
        ## Yapılacak
        ### T-1 · Site: fix it
        - Sıra: Sende · Look at the code
        ### T-2 · Ask
        - Sıra: Ada · Approve · then ship
        - Proje: Shop (web)
        ### T-3 · New
        ## Emin değilim
        ### T-4 · Unclear
        """)
        XCTAssertEqual(board.cards.map(\.lane), [.mine, .waiting, .mine, .waiting])
        XCTAssertEqual(board.cards.map(\.waitsFor), [nil, "Ada", nil, "Belirsiz"])
        XCTAssertEqual(board.cards.map(\.step), ["Look at the code", "Approve · then ship", nil, nil])
        XCTAssertEqual(board.cards[0].heading.project, "Site")
        XCTAssertEqual(board.cards[0].heading.task, "Fix it")
        XCTAssertEqual(board.cards[1].heading.project, "Shop")

        func card(_ id: String, _ text: String) throws -> TaskBoardFile.Card { try XCTUnwrap(TaskBoardFile(text).cards.first { $0.id == id }) }
        let mine = try card("T-2", board.placing("T-2", in: .mine, by: "Ada"))
        XCTAssertEqual(mine.lane, .mine)
        XCTAssertNil(mine.step, "the step was Ada's")
        XCTAssertEqual(try card("T-3", board.placing("T-3", in: .waiting, by: "Ada")).source, "### T-3 · New\n- Sıra: Cevap")
        XCTAssertEqual(try card("T-4", board.placing("T-4", in: .mine, by: "Ada")).lane, .mine)
        XCTAssertEqual(try card("T-4", board.placing("T-4", in: .doing, by: "Ada")).lane, .doing)
        XCTAssertEqual(try board.placing("T-4", in: .waiting, by: "Ada"), board.text)
    }

    func testChecklistLabelsAndHistory() throws {
        let board = TaskBoardFile("""
        ## Yapılacak
        ### T-1 · Fix it
        - Sıra: Sende · Look
        - Etiket: Shop · Web
        - Kim: Ada Bel (birebir) · 01.02 09:00
        - Ne isteniyor: A fix
        - [x] First: part
        - [ ] Second
        - Durum (01.02 12:00): Older
        - Güncelleme (02.02 12:00) No colon here
        ## Biten
        ### T-2 · SHOP app: done
        ### T-3 · Other: done
        """)
        let card = board.cards[0]
        XCTAssertEqual(card.checks, [.init(text: "First: part", done: true), .init(text: "Second", done: false)])
        XCTAssertEqual(card.fields.map(\.key), ["Sıra", "Etiket", "Kim", "Ne isteniyor", "Durum (01.02 12:00)", "Güncelleme (02.02 12:00)"])
        XCTAssertEqual(card.history, [.init(kind: "Güncelleme", date: "02.02 12:00", text: "No colon here"),
                                      .init(kind: "Durum", date: "01.02 12:00", text: "Older")])
        XCTAssertEqual(card.request?.name, "Ada Bel")
        XCTAssertEqual(card.request?.place, "birebir")
        XCTAssertEqual(card.request?.time, "01.02 09:00")
        XCTAssertEqual(board.cards.map { board.project(of: $0) }, ["Shop", "Shop", "Other"])

        let ticked = TaskBoardFile(try board.ticking("T-1", card.checks[1]))
        XCTAssertEqual(ticked.cards[0].checks.map(\.done), [true, true])
        XCTAssertThrowsError(try ticked.ticking("T-1", card.checks[1]), "it was ticked already")
        XCTAssertEqual(TaskBoardFile(try board.addingCheck("T-1", "Third")).cards[0].checks.map(\.text), ["First: part", "Second", "Third"])
        let turned = TaskBoardFile(try board.settingTurn("T-1", who: "Bo", step: "Approve\nit")).cards[0]
        XCTAssertEqual(turned.waitsFor, "Bo")
        XCTAssertEqual(turned.step, "Approve it")
    }

    func testBacklogCommentsAndFolders() throws {
        let board = TaskBoardFile("""
        ## Yapılacak
        ### T-1 · Fix it
        - Sıra: Sende · Look
        - Etiket: Shop · Web
        - Not (Ada, 01.02.2030): Older
        - Not (01.02 12:00): From the check
        ### T-2 · More
        - Etiket: Shop · Web
        - Klasör: ~/web
        ### T-3 · App
        - Etiket: Shop · App
        ## Biten
        ### T-4 · Old
        """)
        let put = try board.placing("T-1", in: .backlog, by: "Ada", on: date)
        XCTAssertEqual(put.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }, ["## Yapılacak", "## Backlog", "## Biten"])
        let shelved = try XCTUnwrap(TaskBoardFile(put).cards.first { $0.id == "T-1" })
        XCTAssertEqual(shelved.lane, .backlog)
        XCTAssertEqual(shelved.source, board.cards[0].source)
        XCTAssertEqual(TaskBoardFile(try TaskBoardFile(put).placing("T-1", in: .mine, by: "Ada", on: date)).cards[0].step, "Look")

        let card = TaskBoardFile(try board.commenting("T-1", "Do\nthis", by: "Ada", on: date)).cards[0]
        XCTAssertEqual(card.comments.map(\.author), ["Ada", "Ada"])
        XCTAssertEqual(card.comments.map(\.text), ["Older", "Do this"])
        XCTAssertEqual(card.history.map(\.text), ["From the check"])

        XCTAssertEqual(board.folder(of: board.cards[0]), "~/web")
        XCTAssertNil(board.folder(of: board.cards[2]), "another part of the project has to be asked about")
        XCTAssertNil(board.folder(of: board.cards[3]))

        let done = try board.placing("T-1", in: .done, by: "Ada", worked: true, on: date)
        XCTAssertFalse(try XCTUnwrap(TaskBoardFile(done).cards.first { $0.id == "T-1" }).alreadyDone)
        XCTAssertTrue(done.contains("Ada kontrol etti, bitti."))
    }

    func testTheDoingColumnIsAddedInItsPlace() throws {
        let text = try TaskBoardFile(sample).moving("T-2", to: .doing, by: "Ada", on: date)
        let headings = text.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }
        XCTAssertEqual(headings, ["## Yapılacak", "## Yapılıyor", "## Emin değilim", "## Biten", "## Notlar"])
        // And back again leaves no trace but the empty section.
        let back = try TaskBoardFile(text).moving("T-2", to: .todo, by: "Ada", on: date)
        XCTAssertEqual(TaskBoardFile(back).cards.first { $0.id == "T-2" }?.source, "### T-2 · First\n- Kim: Bo")
        let reopened = TaskBoardFile(try TaskBoardFile(sample).moving("T-1", to: .todo, by: "Ada", on: date))
        XCTAssertFalse(try XCTUnwrap(reopened.cards.first { $0.id == "T-1" }).alreadyDone)
    }

    func testMovingTheLastCardOfAFileWithoutAFinalNewline() throws {
        let text = try TaskBoardFile("## Yapılacak\n\n### T-1 · A\n\n### T-2 · B").moving("T-2", to: .unsure, by: "Ada", on: date)
        XCTAssertEqual(TaskBoardFile(text).cards.map(\.id), ["T-1", "T-2"])
        XCTAssertEqual(TaskBoardFile(text).cards.map(\.column), [.todo, .unsure])
    }

    func testNewCardsNeverReuseANumber() {
        let (text, id) = TaskBoardFile(sample).adding("New\n### T-1 · trick", detail: "a\nb", by: "Ada", on: date)
        XCTAssertEqual(id, "T-10", "T-9 is outside the columns and still taken")
        let card = TaskBoardFile(text).cards[0]
        XCTAssertEqual(card.id, "T-10")
        XCTAssertEqual(card.title, "New ### T-1 · trick")
        XCTAssertEqual(card.value("Ne isteniyor"), "a b")
    }

    func testAnEditNeverOverwritesSomeoneElses() throws {
        let board = TaskBoardFile(sample), card = board.cards[1]
        let edited = try board.replacing(card, with: "### T-2 · First, renamed\n- Kim: Bo\n")
        XCTAssertEqual(TaskBoardFile(edited).cards[1].title, "First, renamed")
        let theirs = TaskBoardFile(try board.commenting("T-2", "hello", by: "Bo", on: date))
        XCTAssertThrowsError(try theirs.replacing(card, with: "### T-2 · Mine")) { XCTAssertEqual($0 as? TaskBoardFile.Failure, .changed("T-2")) }
        XCTAssertThrowsError(try board.replacing(card, with: "### T-7 · Other number")) { XCTAssertEqual($0 as? TaskBoardFile.Failure, .invalid) }
        XCTAssertThrowsError(try board.replacing(card, with: "### T-2 · A\n## Biten")) { XCTAssertEqual($0 as? TaskBoardFile.Failure, .invalid) }
        XCTAssertThrowsError(try board.moving("T-9", to: .done, by: "Ada"))
    }

    func testUpdateStartsOverWhenTheFileChangesMeanwhileAndKeepsItsPermissions() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-board-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("list.md"), backups = folder.appendingPathComponent("backups")
        FileManager.default.createFile(atPath: url.path, contents: Data(sample.utf8), attributes: [.posixPermissions: 0o600])
        var tries = 0
        try TaskBoardFile.update(url, backups: backups) { board in
            tries += 1
            if tries == 1 { try Data(board.commenting("T-3", "theirs", by: "Bo").utf8).write(to: url) }
            return try board.moving("T-2", to: .done, by: "Ada")
        }
        XCTAssertEqual(tries, 2)
        let board = TaskBoardFile(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(board.cards.first { $0.id == "T-2" }?.column, .done)
        XCTAssertTrue(try XCTUnwrap(board.cards.first { $0.id == "T-3" }).source.contains("theirs"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["backups", "list.md"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: backups.path).isEmpty)
    }

    func testScheduledTaskReadsItsRule() throws {
        let task = try XCTUnwrap(ScheduledTask(id: "a", toml: #"""
        version = 1
        name = "Saatlik \"tur\""
        prompt = "line\nlist.md"
        status = "ACTIVE"
        rrule = "FREQ=HOURLY;INTERVAL=1;BYMINUTE=0;BYSECOND=0"
        cwds = ["/tmp"]
        """#))
        XCTAssertEqual(task.name, #"Saatlik "tur""#)
        XCTAssertEqual(task.frequency, "Saatlik")
        XCTAssertTrue(task.active)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        XCTAssertEqual(task.next(after: Date(timeIntervalSince1970: 3700), calendar: utc), Date(timeIntervalSince1970: 7200))
        XCTAssertNil(ScheduledTask(id: "b", toml: "version = 1"))
    }
}
