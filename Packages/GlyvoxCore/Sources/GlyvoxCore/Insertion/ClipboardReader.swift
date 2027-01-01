#if os(macOS)
import AppKit
import Synchronization
import UniformTypeIdentifiers

/// Reads what other apps copied without holding up Glyvox (AD-447).
///
/// An app may produce what it copied only when somebody reads it, and macOS waits for that app without
/// any limit. On the main thread an app that hangs therefore stopped Glyvox too: Esc did nothing, and
/// whoever forced Glyvox to quit lost the words. Here the main thread only looks at which items and
/// types there are, which never waits, and other threads ask for the contents.
///
/// Such a thread ends only when its app answers or quits, not when the clipboard changes or the reading
/// is over. So every reading starts its own, and none can hold up the next one.
@MainActor
struct ClipboardReader {
    typealias Item = [(type: NSPasteboard.PasteboardType, data: Data)]

    struct Contents {
        /// Each item's types in the order its app listed them, without those that did not arrive.
        var items: [Item] = []
        /// Nothing at all arrived in time for at least one item, so it cannot be put back.
        var isIncomplete = false
    }

    /// For what a paste replaces. A trade-off, not a measurement: an app that is only slow can still hand
    /// over a large picture, and nobody waits any longer for their words.
    static let pasteLimit: TimeInterval = 5
    /// How often an unanswered reading looks whether something newer was copied.
    static let step: TimeInterval = 0.1
    /// How many threads may wait for one app.
    nonisolated static let maximumReaders = 8

    let pasteboard: NSPasteboard
    let pause: @MainActor (TimeInterval) async -> Void

    /// Nil once its task is cancelled. `wanted` reads only that type.
    ///
    /// Something copied meanwhile replaces what was being read, and the limit covers both; what is copied
    /// in the last moment still gets one step. Without `followsChanges` that ends the reading, with nothing.
    func read(_ wanted: NSPasteboard.PasteboardType? = nil, within seconds: TimeInterval,
              followsChanges: Bool = true) async -> Contents? {
        var steps = max(1, Int((seconds / Self.step).rounded()))
        // Bounded, in case a program copies something again and again.
        for _ in 0..<steps {
            let change = pasteboard.changeCount
            let attempt = Attempt(pasteboard.pasteboardItems ?? [], wanted: wanted)
            defer { attempt.stop() }
            attempt.addReader()
            var answered = 0
            while !attempt.isComplete, pasteboard.changeCount == change, steps > 0 {
                await attempt.wait { await pause(Self.step) }
                if Task.isCancelled || attempt.isComplete { break }
                steps -= 1
                // One type that does not arrive must not hold back the others, which may be there already.
                if attempt.answered == answered { attempt.addReader() }
                answered = attempt.answered
            }
            guard !Task.isCancelled else { return nil }
            if pasteboard.changeCount == change { return attempt.contents }
            guard followsChanges else { return Contents() }
            steps = max(1, steps)
        }
        return Contents(isIncomplete: true)
    }

    /// Apps mark a copy, for example as one that clipboard managers should not keep, with a type
    /// of their own that may have no content (AD-416). It comes back with empty content: a type
    /// that is only declared makes every reader wait for the app that declared it. A format macOS
    /// knows, such as HTML or an image, whose content did not arrive is left out, since an app
    /// could choose the empty one over the text beside it.
    nonisolated static func isMarker(_ type: NSPasteboard.PasteboardType) -> Bool {
        UTType(type.rawValue)?.isDynamic ?? true
    }

    /// One state of the clipboard, read by one thread, or by more while an app does not answer.
    private final class Attempt: Sendable {
        /// Unchecked: taken on the main thread and never changed. Other threads only ask the items for
        /// their data, which AppKit allows without promising it; `ClipboardReaderTests` does it a thousand
        /// times while the clipboard is emptied and written. What Glyvox itself copied arrives the same
        /// way, and nothing here may write to a clipboard until it has: AppKit can crash then.
        private struct Source: @unchecked Sendable { let items: [NSPasteboardItem] }
        private struct Request: Sendable {
            let item: Int
            let position: Int
            let type: NSPasteboard.PasteboardType
        }
        private struct State {
            var next = 0
            var readers = 0
            /// By request; a missing one has not been answered, and nil means that nothing came.
            var answers: [Int: Data?] = [:]
        }
        private let source: Source
        /// Text first, then what each app lists first for every item: apps list what they have at hand
        /// before what they would have to produce.
        private let requests: [Request]
        private let state = Mutex(State())
        private let changes: AsyncStream<Void>
        private let change: AsyncStream<Void>.Continuation

        init(_ items: [NSPasteboardItem], wanted: NSPasteboard.PasteboardType?) {
            source = Source(items: items)
            var requests: [Request] = []
            for (index, item) in items.enumerated() {
                for (position, type) in item.types.enumerated() where wanted == nil || type == wanted {
                    requests.append(Request(item: index, position: position, type: type))
                }
            }
            func order(_ request: Request) -> (Int, Int, Int) { (request.type == .string ? 0 : 1, request.position, request.item) }
            self.requests = requests.sorted { order($0) < order($1) }
            (changes, change) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        var answered: Int { state.withLock { $0.answers.count } }
        var isComplete: Bool { answered == requests.count }

        func addReader() {
            let isNeeded = state.withLock { state in
                guard state.next < requests.count, state.readers < ClipboardReader.maximumReaders else { return false }
                state.readers += 1
                return true
            }
            guard isNeeded else { return }
            Task(executorPreference: BlockingWorkQueue(label: "com.ixchen.glyvox.clipboard")) { self.answer() }
        }

        /// Asks for nothing more. A thread that is waiting for an app stays until that app answers.
        func stop() { state.withLock { $0.next = requests.count } }

        private func answer() {
            while let index = next() {
                let request = requests[index]
                let data = autoreleasepool { source.items[request.item].data(forType: request.type) }
                let isLast = state.withLock { state in
                    state.answers.updateValue(data, forKey: index)
                    return state.answers.count == requests.count
                }
                if isLast { change.finish() }
            }
        }

        private func next() -> Int? {
            state.withLock { state in
                guard state.next < requests.count else { return nil }
                defer { state.next += 1 }
                return state.next
            }
        }

        /// Until everything is answered, `pause` is over or the task is cancelled.
        @MainActor func wait(_ pause: @escaping @MainActor () async -> Void) async {
            let timer = Task { @MainActor in
                await pause()
                if !Task.isCancelled { change.yield() }
            }
            var next = changes.makeAsyncIterator()
            _ = await next.next(isolation: MainActor.shared)
            timer.cancel()
        }

        var contents: Contents {
            let answers = state.withLock(\.answers)
            var items = [Item](repeating: [], count: source.items.count)
            var unanswered: Set<Int> = []
            for (index, request) in requests.enumerated().sorted(by: { $0.element.position < $1.element.position }) {
                if let data = answers[index] ?? nil { items[request.item].append((request.type, data)) }
                else if ClipboardReader.isMarker(request.type) { items[request.item].append((request.type, Data())) }
                else if answers.index(forKey: index) == nil { unanswered.insert(request.item) }
            }
            // A mark says something about the contents and is none.
            let isIncomplete = unanswered.contains { item in items[item].allSatisfy(\.data.isEmpty) }
            return Contents(items: items.filter { !$0.isEmpty }, isIncomplete: isIncomplete)
        }
    }
}

#endif
