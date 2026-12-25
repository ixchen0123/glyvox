import XCTest
@testable import Glyvox

/// Remembers what iOS would show, so no test creates an activity.
@MainActor
final class FixtureActivities: LiveActivitySystem {
    typealias Content = DictationActivityAttributes.ContentState
    private(set) var open: [String: (content: Content, staleDate: Date)] = [:]
    private(set) var requests = 0
    private(set) var updates = 0
    var isAllowed = true
    /// The one activity on the Lock Screen, if there is exactly one.
    var shown: Content? { open.count == 1 ? open.first?.value.content : nil }
    var staleDate: Date? { open.count == 1 ? open.first?.value.staleDate : nil }

    func request(_ content: Content, staleDate: Date) -> String? {
        guard isAllowed else { return nil }
        requests += 1
        open["\(requests)"] = (content, staleDate)
        return "\(requests)"
    }

    func update(_ id: String, _ content: Content, staleDate: Date) {
        updates += 1
        // iOS ignores an update to an activity that ended.
        if open[id] != nil { open[id] = (content, staleDate) }
    }

    func end(_ id: String) { open[id] = nil }
}

/// The Live Activity says what the microphone is open for, and never outlives it (AD-352).
@MainActor
final class LiveActivityTests: XCTestCase {
    private typealias Content = DictationActivityAttributes.ContentState
    private let start = Date(timeIntervalSince1970: 10_000)

    private func state(_ phase: KeyboardBridge.State.Phase, endsIn seconds: TimeInterval? = nil) -> KeyboardBridge.State {
        KeyboardBridge.State(phase: phase, endsAt: seconds.map(start.addingTimeInterval), recordingStartedAt: phase == .recording ? start : nil,
                             message: nil, updatedAt: start)
    }

    func testALongRecordingShowsItsTimeAndEndsWithIt() {
        let system = FixtureActivities(), start = start
        let activity = LiveActivityController(system: system, now: { start })
        activity.showRecording(since: start)
        XCTAssertEqual(system.shown?.situation(isStale: false), .recording)
        XCTAssertEqual(system.shown?.recordingStartedAt, start)
        activity.showRecording(since: start)
        XCTAssertEqual(system.requests, 1)
        XCTAssertEqual(system.updates, 0, "nothing changed")
        activity.showRecording(since: nil)
        XCTAssertTrue(system.open.isEmpty)
        activity.renew()
        XCTAssertTrue(system.open.isEmpty, "an ended recording is never renewed")
        // The next one gets an activity of its own.
        activity.showRecording(since: start.addingTimeInterval(60))
        XCTAssertEqual(system.requests, 2)
        activity.showRecording(since: nil)

        system.isAllowed = false
        activity.showRecording(since: start)
        activity.renew()
        activity.showRecording(since: nil)
        XCTAssertTrue(system.open.isEmpty)
    }

    /// Glyvox cannot say that it was closed; not hearing from it has to be enough.
    func testAnActivityGoesOutOfDateUnlessGlyvoxRenewsIt() {
        let system = FixtureActivities()
        var now = start
        let activity = LiveActivityController(system: system, now: { now })
        activity.showRecording(since: start)
        XCTAssertEqual(system.staleDate, start.addingTimeInterval(LiveActivityController.lifetime))
        now = start.addingTimeInterval(3_600)
        activity.renew()
        XCTAssertEqual(system.staleDate, now.addingTimeInterval(LiveActivityController.lifetime))
        XCTAssertEqual(system.shown?.recordingStartedAt, start, "renewing changes nothing on screen")
        activity.showRecording(since: nil)

        // A waiting session ends at its own time at the latest; a recording is not cut off by it.
        now = start
        activity.show(state(.ready, endsIn: 20), inApp: false)
        XCTAssertEqual(system.staleDate, start.addingTimeInterval(20))
        activity.show(state(.recording, endsIn: 20), inApp: false)
        XCTAssertEqual(system.staleDate, start.addingTimeInterval(LiveActivityController.lifetime))
        activity.show(state(.off), inApp: false)
        XCTAssertTrue(system.open.isEmpty)
    }

    /// Only one is ever shown: a long recording first, then what it had covered.
    func testALongRecordingTakesTheOneActivityAndGivesItBack() {
        let system = FixtureActivities(), start = start
        let activity = LiveActivityController(system: system, now: { start })
        activity.show(state(.ready, endsIn: 300), inApp: false)
        activity.showRecording(since: start)
        XCTAssertEqual(system.shown?.situation(isStale: false), .recording)
        activity.show(state(.processing, endsIn: 300), inApp: true)
        XCTAssertEqual(system.shown?.situation(isStale: false), .recording, "a dictation tried again meanwhile stays behind it")
        activity.showRecording(since: nil)
        XCTAssertEqual(system.shown?.situation(isStale: false), .writingInApp)
        XCTAssertEqual(system.requests, 1, "never a second activity")

        activity.showRecording(since: start)
        activity.show(state(.off), inApp: true)
        XCTAssertEqual(system.shown?.situation(isStale: false), .recording)
        activity.showRecording(since: nil)
        XCTAssertTrue(system.open.isEmpty)
    }

    func testWhatItSaysFitsWhereTheDictationStarted() {
        func situation(_ phase: KeyboardBridge.State.Phase, inApp: Bool, isStale: Bool = false) -> Content.Situation? {
            LiveActivityController.content(for: state(phase), inApp: inApp, at: start)?.situation(isStale: isStale)
        }
        XCTAssertEqual(situation(.recording, inApp: false), .listening)
        XCTAssertEqual(situation(.recording, inApp: true), .listeningInApp)
        XCTAssertEqual(situation(.processing, inApp: false), .writing)
        XCTAssertEqual(situation(.processing, inApp: true), .writingInApp)
        XCTAssertEqual(situation(.ready, inApp: true), .ready, "a waiting session is the keyboard's")
        XCTAssertNil(situation(.off, inApp: true))
        XCTAssertEqual(Content(phase: .recording, stopsAt: start, source: .app).situation(isStale: false), .listeningUntilLimit)
        XCTAssertEqual(Content(phase: .ready, keepsRecording: true).situation(isStale: false), .keptRecording)
    }

    func testNothingLooksOpenOnceGlyvoxWasClosed() {
        for phase in [Content.Phase.ready, .recording, .processing] {
            for source in [nil, Content.Source.app] {
                let closed = Content(phase: phase, recordingStartedAt: start, keepsRecording: true, stopsAt: start, source: source)
                    .situation(isStale: true)
                XCTAssertEqual(closed, .closed)
                XCTAssertFalse(closed.showsTime || closed.isListening)
            }
        }
        let interrupted = Content(phase: .recording, recordingStartedAt: start, source: .transcribe).situation(isStale: true)
        XCTAssertEqual(interrupted, .interrupted, "the next launch saves what was recorded")
        XCTAssertFalse(interrupted.showsTime || interrupted.isListening)
    }

    func testAnActivityFromAnEarlierVersionStillReads() throws {
        let old = try JSONDecoder().decode(Content.self, from: Data(#"{"phase":"recording","recordingStartedAt":100}"#.utf8))
        XCTAssertNil(old.source)
        XCTAssertEqual(old.situation(isStale: false), .listening)
        let new = Content(phase: .recording, recordingStartedAt: start, source: .transcribe)
        XCTAssertEqual(try JSONDecoder().decode(Content.self, from: JSONEncoder().encode(new)), new)
    }
}
