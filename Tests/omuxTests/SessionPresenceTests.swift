import XCTest
@testable import omux
@testable import OmuxCore

final class SessionPresenceTests: XCTestCase {
    func testAnOpenAgentIsNotAWorkingOne() {
        XCTAssertEqual(SessionPresence(TabRuntime(busy: true, statusState: .idle), live: true), .open)
        XCTAssertEqual(SessionPresence(TabRuntime(busy: true, statusState: .done), live: true), .open)
        XCTAssertEqual(SessionPresence(TabRuntime(busy: true, statusState: .working), live: true), .working)
    }

    func testWhatWaitsComesBeforeWhatItDoes() {
        XCTAssertEqual(SessionPresence(TabRuntime(busy: true, statusState: .blocked), live: true), .needsYou)
        XCTAssertEqual(SessionPresence(TabRuntime(busy: true, statusState: .error), live: true), .failed)
        XCTAssertEqual(SessionPresence(TabRuntime(needsAttention: true, busy: true, statusState: .done), live: true), .finished)
        XCTAssertEqual(SessionPresence(TabRuntime(needsAttention: true, busy: true, statusState: .working), live: true), .working)
    }

    func testOffSaysWhy() {
        var paused = TabRuntime(exited: true)
        paused.dormant = true
        XCTAssertEqual(SessionPresence(paused, live: false).label(paused), "Off")
        XCTAssertEqual(SessionPresence.off.label(TabRuntime(exited: true)), "Off")
        XCTAssertEqual(SessionPresence.off.label(TabRuntime()), "Shell")
    }

    func testCounts() {
        let counts = SessionCounts([.working, .open, .open, .finished, .off])
        XCTAssertEqual(counts.text, "1 waiting · 1 working · 2 open · 1 off")
        XCTAssertEqual(counts.brief, "1 waiting · 1 working · 2 open")
        XCTAssertEqual(SessionCounts([.off, .off]).brief, "2 off")
        XCTAssertEqual(SessionCounts([]).text, "No sessions")
    }

    func testComingUpAfterALaunchEndsWithATurn() {
        XCTAssertFalse(Store.endsComingUp(.idle, after: 3600))
        XCTAssertTrue(Store.endsComingUp(.working, after: 1))
        XCTAssertFalse(Store.endsComingUp(nil, after: 5))
        XCTAssertTrue(Store.endsComingUp(nil, after: 61))
    }

    func testLastMessageIgnoresWhatResumingWrites() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try """
        {"type":"user","timestamp":"2026-11-25T17:18:00.000Z"}
        {"type":"assistant","text":"{\\"timestamp\\":\\"2030-01-01T00:00:00.000Z\\"}","timestamp":"2026-11-25T17:19:06.680Z"}
        {"type":"session-owner","via":"login"}
        """.write(to: url, atomically: true, encoding: .utf8)
        let date = try XCTUnwrap(TranscriptDates.lastMessage(in: url))
        XCTAssertEqual(date.timeIntervalSince1970, 1_795_627_146.68, accuracy: 0.01)
        try "{}".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(TranscriptDates.lastMessage(in: url))
    }

    func testTheIdleClockStartsOverAfterUse() {
        let a = UUID(), b = UUID(), start = Date(timeIntervalSince1970: 0), later = start + 600
        let first = IdleSessions.updated([:], resting: [a, b], now: start)
        let used = IdleSessions.updated(first, resting: [a], now: later)
        XCTAssertEqual(used, [a: start])
        XCTAssertEqual(IdleSessions.updated(used, resting: [a, b], now: later), [a: start, b: later])
    }

    func testACommandInTheBackgroundIsAShellAndAnMCPServerIsNot() {
        XCTAssertTrue(["zsh", "-zsh", "bash", "sh"].allSatisfy(Store.isShellProcess))
        XCTAssertFalse(["claude", "uv", "python", "node", "caffeinate"].contains(where: Store.isShellProcess))
    }

    func testStoppingAsksOnlyWhenWorkWouldBeLost() {
        XCTAssertEqual(SessionPresence.allCases.filter(Store.asksBeforeTurningOff), [.needsYou, .working])
    }
}
