import SwiftUI
import XCTest
@testable import omux

/// Stopping a session puts its conversation over the terminal, which hides the terminal. Done in
/// the middle of a SwiftUI update while the terminal had the keyboard, AppKit looked for the next
/// view to focus, asked SwiftUI, and SwiftUI went round in a cycle: omux hung for minutes.
final class TerminalHideTests: XCTestCase {
    private final class Model: ObservableObject { @Published var transcript = false }

    private struct Screen: View {
        @ObservedObject var model: Model
        let term: TermView
        @State private var text = ""
        var body: some View {
            HStack {
                VStack { ForEach(0..<3, id: \.self) { _ in TextField("Search", text: $text) } }
                ZStack {
                    TerminalHost(termView: term, theme: .black)
                        .environment(\.terminalVisible, !model.transcript)
                        .opacity(model.transcript ? 0 : 1)
                    if model.transcript { TextField("Message", text: $text) }
                }
            }
        }
    }

    /// Runs the main loop for a moment, so SwiftUI updates and what it deferred both happen.
    @MainActor private func settle(_ seconds: TimeInterval = 0.4) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// What was written to stderr meanwhile, where AttributeGraph reports its cycles.
    @MainActor private func stderrOutput(_ body: () -> Void) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("omux-stderr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let saved = dup(STDERR_FILENO)
        let file = open(url.path, O_CREAT | O_RDWR, 0o600)
        dup2(file, STDERR_FILENO)
        body()
        fflush(stderr)
        dup2(saved, STDERR_FILENO)
        close(saved); close(file)
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    @MainActor func testHidingTheFocusedTerminalDoesNotCycle() throws {
        let model = Model(), term = TermView(tabID: UUID())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Screen(model: model, term: term))
        window.orderFrontRegardless()
        defer { window.close() }
        settle()
        XCTAssertTrue(window.makeFirstResponder(term))

        let output = try stderrOutput { model.transcript = true; settle() }
        XCTAssertFalse(output.contains("cycle"), String(output.prefix(400)))
        XCTAssertTrue(term.isHidden)
        XCTAssertFalse(window.firstResponder === term, "a hidden terminal must not keep the keyboard")

        model.transcript = false
        settle()
        XCTAssertFalse(term.isHidden)
    }

    /// Hidden and shown again before the first change was applied: the last one wins.
    @MainActor func testTheLastChangeWins() {
        let model = Model(), term = TermView(tabID: UUID())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Screen(model: model, term: term))
        window.orderFrontRegardless()
        defer { window.close() }
        settle()
        for _ in 0..<5 {
            model.transcript.toggle()
            window.contentView?.layoutSubtreeIfNeeded()
        }
        settle()
        XCTAssertTrue(term.isHidden)
        model.transcript = false
        settle()
        XCTAssertFalse(term.isHidden)
    }
}
