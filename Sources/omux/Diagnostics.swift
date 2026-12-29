import AppKit
import Darwin
import os

/// What went wrong in omux itself, in one file to read afterwards: ~/Library/Logs/omux/omux.log.
/// Freezes (with where the main thread was), crashes, error notices, and runs that ended without
/// quitting. It stays on this Mac. Prompts and session output are not written to it.
enum DiagnosticLog {
    enum Level: String { case info = "INFO", error = "ERROR", stall = "STALL", hang = "HANG", crash = "CRASH" }

    static let directory: URL = {
        if let path = ProcessInfo.processInfo.environment["OMUX_LOG_DIRECTORY"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent(Persistence.profileDirectoryName, isDirectory: true)
    }()
    static var file: URL { directory.appendingPathComponent("omux.log") }
    /// There while omux runs and gone after a normal quit; one left behind means it didn't get to quit.
    private static var marker: URL { directory.appendingPathComponent("running") }

    private static let queue = DispatchQueue(label: "omux.diagnostics", qos: .utility)
    private static let maxSize: off_t = 5 << 20

    /// Nothing is written before this, so tests don't write to the log of the installed app.
    @MainActor static func start() {
        guard crashLogDescriptor < 0 else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        crashLogDescriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard crashLogDescriptor >= 0 else { return }
        let info = Bundle.main.infoDictionary
        write(.info, "omux \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?")) started, pid \(getpid()), macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: ""))")
        reportPreviousRun()
        try? Data("\(getpid())".utf8).write(to: marker, options: .atomic)
        installCrashHandlers()
        HangWatchdog.shared.start()
    }

    /// A normal quit.
    static func finish() {
        guard crashLogDescriptor >= 0 else { return }
        write(.info, "omux quit")
        queue.sync {}
        try? FileManager.default.removeItem(at: marker)
    }

    static func write(_ level: Level, _ message: String) {
        guard crashLogDescriptor >= 0 else { return }
        let line = entry(level, message, at: Date())
        queue.async {
            rotateIfNeeded()
            let bytes = Array(line.utf8)
            _ = Darwin.write(crashLogDescriptor, bytes, bytes.count)
        }
    }

    /// One line per entry; what follows the first line is indented under it.
    static func entry(_ level: Level, _ message: String, at date: Date) -> String {
        let stamp = date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)
            .dateTimeSeparator(.space).time(includingFractionalSeconds: true))
        return "\(stamp) \(level.rawValue) " + message.replacingOccurrences(of: "\n", with: "\n    ") + "\n"
    }

    /// Keeps one older file. The new file takes over the same descriptor, which the crash handler holds.
    private static func rotateIfNeeded() {
        var info = stat()
        guard fstat(crashLogDescriptor, &info) == 0, info.st_size > maxSize else { return }
        rename(file.path, directory.appendingPathComponent("omux.1.log").path)
        let fresh = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fresh >= 0 else { return }
        dup2(fresh, crashLogDescriptor)
        _ = fcntl(crashLogDescriptor, F_SETFD, FD_CLOEXEC)
        close(fresh)
    }

    // MARK: The run before this one

    private static func reportPreviousRun() {
        guard let text = try? String(contentsOf: marker, encoding: .utf8), let pid = Int32(text), pid != getpid() else { return }
        let started = (try? marker.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        // Another copy of omux that is still up hasn't ended at all.
        guard kill(pid, 0) != 0 else { return }
        Task.detached(priority: .utility) {
            if let (url, summary) = crashReport(pid: pid, since: started) {
                write(.crash, "The previous run (pid \(pid)) crashed: \(summary)\nReport: \(url.path)")
            } else {
                write(.error, "The previous run (pid \(pid)) ended without quitting: force quit, killed or a power loss. A HANG entry above says if it was frozen.")
            }
        }
    }

    /// macOS's own report of that crash.
    private static func crashReport(pid: Int32, since: Date) -> (URL, String)? {
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files where url.lastPathComponent.hasPrefix("omux") && url.pathExtension == "ips" {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date >= since,
                  let text = try? String(contentsOf: url, encoding: .utf8), let summary = crashSummary(text, pid: pid) else { continue }
            return (url, summary)
        }
        return nil
    }

    /// The exception and the top of the crashed thread in an .ips report, whose first line is a
    /// header and the rest one JSON object. nil when it is about another process.
    static func crashSummary(_ report: String, pid: Int32) -> String? {
        guard let split = report.firstIndex(of: "\n"),
              let body = try? JSONSerialization.jsonObject(with: Data(report[split...].utf8)) as? [String: Any],
              (body["pid"] as? Int).map(Int32.init) == pid else { return nil }
        let exception = body["exception"] as? [String: Any]
        let kind = [exception?["type"], exception?["signal"]].compactMap { $0 as? String }.joined(separator: " ")
        let threads = body["threads"] as? [[String: Any]] ?? []
        let frames = threads.first { $0["triggered"] as? Bool == true }?["frames"] as? [[String: Any]] ?? []
        let symbols = frames.compactMap { $0["symbol"] as? String }.prefix(10)
        return ([kind.isEmpty ? "unknown exception" : kind] + symbols).joined(separator: "\n")
    }

    // MARK: Crashes

    private static func installCrashHandlers() {
        // Swift sets a global up on first use, which must not be inside the handler.
        _ = crashFrames
        // A stack overflow leaves no stack to run the handler on.
        var stack = stack_t(ss_sp: UnsafeMutableRawPointer.allocate(byteCount: 1 << 17, alignment: 16), ss_size: 1 << 17, ss_flags: 0)
        sigaltstack(&stack, nil)
        // The first backtrace loads what it needs; that can't be left to the handler either.
        _ = backtrace(crashFrames, 1)
        for number in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = logCrash
            // Reset on entry: returning runs into the crash again, and macOS writes its own report.
            action.sa_flags = Int32(bitPattern: UInt32(SA_RESETHAND)) | SA_ONSTACK
            sigaction(number, &action, nil)
        }
        NSSetUncaughtExceptionHandler { exception in
            let text = DiagnosticLog.entry(.crash, "Uncaught \(exception.name.rawValue): \(exception.reason ?? "")\n"
                + exception.callStackSymbols.prefix(30).joined(separator: "\n"), at: Date())
            let bytes = Array(text.utf8)
            _ = Darwin.write(crashLogDescriptor, bytes, bytes.count)
        }
    }
}

nonisolated(unsafe) private var crashLogDescriptor: Int32 = -1
nonisolated(unsafe) private let crashFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 128)

/// Runs in the crashed process: only calls that are safe in a signal handler, and no allocation.
private func logCrash(_ number: Int32) {
    func put(_ text: StaticString) { _ = write(crashLogDescriptor, text.utf8Start, text.utf8CodeUnitCount) }
    switch number {
    case SIGSEGV: put("CRASH SIGSEGV")
    case SIGBUS: put("CRASH SIGBUS")
    case SIGILL: put("CRASH SIGILL")
    case SIGTRAP: put("CRASH SIGTRAP")
    case SIGABRT: put("CRASH SIGABRT")
    default: put("CRASH SIGFPE")
    }
    put(" (the entry above has the last time; the next launch adds macOS's report)\n")
    backtrace_symbols_fd(crashFrames, backtrace(crashFrames, 128), crashLogDescriptor)
}

/// Notices when the main thread stops answering, which is what a freeze is, and writes down where
/// it was. It asks once a second; the question runs in nested run loops too, so an open alert or
/// menu isn't taken for a freeze.
final class HangWatchdog: @unchecked Sendable {
    static let shared = HangWatchdog()

    struct Limits {
        var interval: TimeInterval = 1
        var stall: TimeInterval = 0.7
        var hang: TimeInterval = 2
    }

    private let limits: Limits
    private let report: @Sendable (DiagnosticLog.Level, String) -> Void
    private let capture: @Sendable () -> String?
    private let answered = OSAllocatedUnfairLock<(asked: UInt64, after: TimeInterval)>(initialState: (0, 0))
    private var running = false

    init(limits: Limits = Limits(), report: @escaping @Sendable (DiagnosticLog.Level, String) -> Void = { DiagnosticLog.write($0, $1) },
         capture: @escaping @Sendable () -> String? = { MainThreadSample.take() }) {
        self.limits = limits
        self.report = report
        self.capture = capture
    }

    @MainActor func start() {
        guard !running else { return }
        running = true
        let thread = Thread { [weak self] in
            var question: UInt64 = 0
            while let self, !Thread.current.isCancelled {
                question += 1
                self.ask(question)
            }
        }
        thread.name = "omux.watchdog"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Uptime leaves out the time the Mac slept.
    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func ask(_ question: UInt64) {
        let asked = Self.now()
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [answered] in
            let after = Self.now() - asked
            answered.withLock { $0 = (question, after) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        Thread.sleep(forTimeInterval: limits.interval)

        // Counted in steps, not by the clock: when the whole app was held up, so was this thread.
        var waited = limits.interval, hung = false, nextNote: TimeInterval = 30
        let step = min(0.25, limits.interval)
        while answered.withLock({ $0.asked }) != question {
            if !hung, waited >= limits.hang {
                hung = true
                report(.hang, "Main thread not answering for \(Self.seconds(waited)). Taking a sample…")
                let capture = capture, report = report
                Thread.detachNewThread { report(.hang, capture() ?? "No sample could be taken.") }
            }
            if waited >= nextNote {
                report(.hang, "Still not answering after \(Self.seconds(waited)).")
                nextNote *= 2
            }
            Thread.sleep(forTimeInterval: step)
            waited += step
        }
        let after = answered.withLock { $0.after }
        if hung { report(.hang, "Main thread is back after \(Self.seconds(after)).") }
        else if after >= limits.stall { report(.stall, "Main thread was busy for \(Self.seconds(after)).") }
    }

    private static func seconds(_ value: TimeInterval) -> String { String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), value) }
}

/// Where the main thread is, from macOS's own sampler. It runs outside omux, so it works while
/// omux is stuck, and its file has every thread by name.
enum MainThreadSample {
    static func take() -> String? {
        let folder = DiagnosticLog.directory.appendingPathComponent("hangs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                               locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let url = folder.appendingPathComponent("hang-\(stamp).txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        process.arguments = ["\(getpid())", "1", "-mayDie", "-file", url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        process.waitUntilExit()
        prune(folder, keep: 20)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return summary(of: text) + "\nFull sample: \(url.path)"
    }

    private static func prune(_ folder: URL, keep: Int) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("hang-") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in files.dropLast(keep) { try? FileManager.default.removeItem(at: url) }
    }

    /// The main thread's heaviest path: omux's own functions on it, and where it ends.
    static func summary(of sample: String) -> String {
        var total = 0, heavy: [String] = []
        for line in sample.split(separator: "\n") {
            let row = line.drop { " +!:|".contains($0) }
            guard let space = row.firstIndex(of: " "), let count = Int(row[..<space]) else {
                if total > 0 { break }
                continue
            }
            let name = row[space...].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("Thread_") {
                if total > 0 { break }
                if name.contains("com.apple.main-thread") { total = count }
            } else if total > 0, count * 2 > total {
                // "name  (in image) + offset  [address]  file:line": the address says nothing here.
                heavy.append(name.replacingOccurrences(of: #" \+ [\d,.]+\s+\[0x[0-9a-f,.x]+\]"#, with: "", options: .regularExpression))
            }
        }
        guard let last = heavy.last else { return "The main thread isn't in the sample." }
        let own = heavy.filter { $0.contains("(in omux)") && !$0.hasPrefix("main ") }.suffix(12)
        return (["Main thread:"] + (own.isEmpty ? Array(heavy.suffix(12)) : own + (own.last == last ? [] : ["… " + last]))).joined(separator: "\n")
    }
}
