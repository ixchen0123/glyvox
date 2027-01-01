#if os(macOS)
import AppKit
import Synchronization
import XCTest

/// What an app copied and hands over only when somebody reads it. It answers once the test lets it,
/// so until then it is an app that hangs (AD-447).
final class UnansweredCopy: NSObject, NSPasteboardItemDataProvider, Sendable {
    private struct State {
        var waiting = 0
        var isAnswered = false
    }
    let text: String
    private let state = Mutex(State())
    private let gate = DispatchSemaphore(value: 0)
    /// Of the clipboard once it holds this.
    @MainActor private(set) var changeCount = 0

    init(_ text: String = "Produced at last") { self.text = text }

    /// Each item's types in their order, with the text of those that need no answer.
    @MainActor func copy(to clipboard: NSPasteboard, _ items: [[(type: NSPasteboard.PasteboardType, ready: String?)]] = [[(.string, nil)]]) {
        let written = items.map { types in
            let item = NSPasteboardItem()
            for (type, ready) in types {
                if let ready { XCTAssertTrue(item.setString(ready, forType: type)) }
                else { XCTAssertTrue(item.setDataProvider(self, forTypes: [type])) }
            }
            return item
        }
        clipboard.clearContents()
        XCTAssertTrue(clipboard.writeObjects(written))
        changeCount = clipboard.changeCount
    }

    /// Threads that asked and wait for an answer.
    var waiting: Int { state.withLock(\.waiting) }

    /// Answers everyone who waits, and from now on at once.
    func answer() {
        let waiting = state.withLock { state in
            state.isAnswered = true
            defer { state.waiting = 0 }
            return state.waiting
        }
        for _ in 0..<waiting { gate.signal() }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        let mustWait = state.withLock { state in
            guard !state.isAnswered else { return false }
            state.waiting += 1
            return true
        }
        // A test that forgot to answer must not keep a thread for good.
        if mustWait { _ = gate.wait(timeout: .now() + 120) }
        item.supply(text, as: type)
    }
}

/// Time for a reading of the clipboard: it passes only while the reading cannot go on.
@MainActor
final class ClipboardSteps {
    private(set) var count = 0
    private let isStuck: @MainActor (Int) -> Bool
    private let onStep: @MainActor (Int) -> Void

    /// `isStuck` gets the steps that have passed, `onStep` the one that ends now.
    init(onStep: @escaping @MainActor (Int) -> Void = { _ in }, whileStuck isStuck: @escaping @MainActor (Int) -> Bool) {
        (self.onStep, self.isStuck) = (onStep, isStuck)
    }

    func pause(_ seconds: TimeInterval) async {
        XCTAssertEqual(seconds, 0.1)
        let end = ContinuousClock.now + .seconds(20)
        while !isStuck(count) {
            if Task.isCancelled { return }
            guard ContinuousClock.now < end else { return XCTFail("The reading neither ended nor got stuck") }
            try? await Task.sleep(for: .milliseconds(1))
        }
        guard !Task.isCancelled else { return }
        count += 1
        onStep(count)
    }
}

extension NSPasteboardItem {
    /// How an app of these tests hands over what it copied. Glyvox asks on a thread of its own, and here
    /// the app is the same process: AppKit crashes when one thread supplies contents while the main one
    /// empties the clipboard. Another app does that in its own process.
    func supply(_ text: String, as type: NSPasteboard.PasteboardType, then work: @escaping @MainActor @Sendable () -> Void = {}) {
        // The main thread has it while this one waits.
        nonisolated(unsafe) let item = self
        let supply = { @MainActor @Sendable in
            item.setData(Data(text.utf8), forType: type)
            work()
        }
        if Thread.isMainThread { MainActor.assumeIsolated(supply) } else { DispatchQueue.main.sync(execute: supply) }
    }
}
#endif
