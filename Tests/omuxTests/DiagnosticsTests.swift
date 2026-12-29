import XCTest
@testable import omux

final class DiagnosticsTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(DiagnosticLog.Level, String)] = []
        func add(_ level: DiagnosticLog.Level, _ text: String) { lock.withLock { entries.append((level, text)) } }
        func texts(_ level: DiagnosticLog.Level) -> [String] { lock.withLock { entries.filter { $0.0 == level }.map(\.1) } }
    }

    @MainActor func testWatchdogReportsAFrozenMainThreadOnceAndItsReturn() {
        let log = Log()
        let watchdog = HangWatchdog(limits: .init(interval: 0.05, stall: 0.15, hang: 0.4), report: { log.add($0, $1) }, capture: { "where it was" })
        watchdog.start()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(log.texts(.hang), [], "a main thread that answers isn't frozen")
        Thread.sleep(forTimeInterval: 1.2)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let hangs = log.texts(.hang)
        XCTAssertEqual(hangs.count, 3, "\(hangs)")
        XCTAssertTrue(hangs.contains("where it was"))
        XCTAssertTrue(hangs.last?.contains("back after") == true, "\(hangs)")
    }

    func testSampleSummaryNamesOurFramesAndWhereTheThreadIs() {
        let sample = """
        Call graph:
            100 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
            + 100 start  (in dyld) + 6992  [0x182d23e00]
            + ! 100 main  (in omux) + 64  [0x100be7060]  OmuxApp.swift:0
            + !   100 TerminalHost.updateNSView(_:context:)  (in omux) + 1240  [0x1033f0744]  TermView.swift:549
            + !     98 -[NSView nextValidKeyView]  (in AppKit) + 280  [0x1877481b4]
            + !     2 Other.thing()  (in omux) + 4  [0x1033f0001]
            100 Thread_2: worker
            + 100 Worker.run()  (in omux) + 8  [0x1033f0002]
        """
        XCTAssertEqual(MainThreadSample.summary(of: sample), """
        Main thread:
        TerminalHost.updateNSView(_:context:)  (in omux)  TermView.swift:549
        … -[NSView nextValidKeyView]  (in AppKit)
        """)
    }

    func testCrashSummaryReadsTheReportOfThatProcessOnly() {
        let report = #"{"app_name":"omux"}"# + "\n" + #"{"pid":42,"exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},"threads":[{"frames":[{"symbol":"idle"}]},{"triggered":true,"frames":[{"symbol":"boom()"},{"imageOffset":1}]}]}"#
        XCTAssertEqual(DiagnosticLog.crashSummary(report, pid: 42), "EXC_BREAKPOINT SIGTRAP\nboom()")
        XCTAssertNil(DiagnosticLog.crashSummary(report, pid: 7))
    }

    func testEntriesKeepTheirExtraLinesUnderThem() {
        let entry = DiagnosticLog.entry(.error, "Title\nDetail", at: Date(timeIntervalSince1970: 0))
        XCTAssertNotNil(entry.range(of: #"^19(69|70)-\d\d-\d\d \d\d:\d\d:\d\d\.000 "#, options: .regularExpression), entry)
        XCTAssertTrue(entry.hasSuffix(" ERROR Title\n    Detail\n"), entry)
    }
}
