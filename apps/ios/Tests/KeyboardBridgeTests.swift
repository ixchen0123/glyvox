import Foundation
import XCTest
@testable import Glyvox

/// The keyboard and the app agree on shared state through `KeyboardBridge`;
/// these cover what each side relies on, with a disposable defaults suite.
final class KeyboardBridgeTests: XCTestCase {
    func testStoreRoundTripsStateRequestDeliveryAndReceipt() throws {
        // An absolute name keeps the file here. Removing a named suite only empties its file.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        let store = try XCTUnwrap(KeyboardBridge.Store(defaults: defaults))

        do { // EmptyStoreReadsAsOff
            XCTAssertEqual(store.state, .off)
            XCTAssertNil(store.request)
            XCTAssertNil(store.delivery)
            XCTAssertNil(store.receipt)
        }

        do { // ValuesRoundTrip
            let now = Date(timeIntervalSince1970: 1_000)
            let state = KeyboardBridge.State(phase: .ready, endsAt: now.addingTimeInterval(300),
                                             recordingStartedAt: nil, message: nil, updatedAt: now)
            store.state = state
            XCTAssertEqual(store.state, state)
            let request = KeyboardBridge.Request(id: UUID(), createdAt: now)
            store.request = request
            XCTAssertEqual(store.request, request)
            let delivery = KeyboardBridge.Delivery(id: UUID(), requestID: request.id, text: "Hello", createdAt: now)
            store.delivery = delivery
            XCTAssertEqual(store.delivery, delivery)
            store.receipt = KeyboardBridge.Receipt(id: delivery.id, confirmed: true)
            XCTAssertEqual(store.receipt?.confirmed, true)
        }

        do { // ClearingRemovesTheText
            store.delivery = nil
            XCTAssertNil(store.delivery)
            XCTAssertNil(defaults.data(forKey: "bridge.delivery"))
        }
    }

    func testSessionLivenessAndDeliveryLifetime() {
        let now = Date(timeIntervalSince1970: 10_000)
        let ready = KeyboardBridge.State(phase: .ready, endsAt: now.addingTimeInterval(60),
                                         recordingStartedAt: nil, message: nil, updatedAt: now)
        XCTAssertTrue(ready.isLive(at: now))
        XCTAssertFalse(ready.isLive(at: now.addingTimeInterval(61)), "an ended session is not live")
        var missingEnd = ready
        missingEnd.endsAt = nil
        XCTAssertFalse(missingEnd.isLive(at: now), "a state without a session end is from a closed app")
        XCTAssertFalse(KeyboardBridge.State.off.isLive(at: now))

        let delivery = KeyboardBridge.Delivery(id: UUID(), requestID: UUID(), text: "x", createdAt: now)
        XCTAssertTrue(delivery.isFresh(at: now.addingTimeInterval(59)))
        XCTAssertFalse(delivery.isFresh(at: now.addingTimeInterval(60)), "text never lingers in shared storage")
    }

    /// AD-265: iOS runs the Live Activity's countdown, which the app starts with one update.
    @MainActor func testActivityCountsDownOnlyBeforeTheLimit() {
        let started = Date(timeIntervalSince1970: 10_000)
        func stopsAt(after elapsed: TimeInterval, limit: TimeInterval?, phase: KeyboardBridge.State.Phase = .recording) -> Date? {
            let state = KeyboardBridge.State(phase: phase, endsAt: nil, recordingStartedAt: started, message: nil,
                                             updatedAt: started, recordingLimit: limit)
            return LiveActivityController.content(for: state, at: started.addingTimeInterval(elapsed))?.stopsAt
        }
        XCTAssertNil(stopsAt(after: 0, limit: 600))
        XCTAssertNil(stopsAt(after: 569, limit: 600))
        XCTAssertEqual(stopsAt(after: 570, limit: 600), started.addingTimeInterval(600))
        XCTAssertEqual(stopsAt(after: 45, limit: 60), started.addingTimeInterval(60), "a short limit counts down for a quarter of it")
        XCTAssertNil(stopsAt(after: 599, limit: nil), "a state from an earlier version has no limit")
        XCTAssertNil(stopsAt(after: 599, limit: 600, phase: .processing))
    }

    /// AD-262 added `keepsRecording` and AD-265 the limit: values written before it, or by a version without it, still read.
    func testValuesFromBeforeKeptRecordingsStillRead() throws {
        let state = try JSONDecoder().decode(KeyboardBridge.State.self, from: Data(#"{"phase":"ready","endsAt":100,"updatedAt":40}"#.utf8))
        XCTAssertEqual(state.phase, .ready)
        XCTAssertNil(state.keepsRecording)
        XCTAssertNil(state.recordingLimit)
        typealias Activity = DictationActivityAttributes.ContentState
        let activity = try JSONDecoder().decode(Activity.self, from: Data(#"{"phase":"ready","endsAt":100}"#.utf8))
        XCTAssertNil(activity.keepsRecording)
        XCTAssertNil(activity.stopsAt)
        XCTAssertFalse(activity.showsKeptRecording)

        let kept = Activity(phase: .ready, endsAt: nil, recordingStartedAt: nil, keepsRecording: true)
        XCTAssertTrue(try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(kept)).showsKeptRecording)
        for phase in [Activity.Phase.recording, .processing] {
            XCTAssertFalse(Activity(phase: phase, keepsRecording: true).showsKeptRecording, "the dictation in progress comes first")
        }
    }

    func testInsertionIsConfirmedByTheFieldBeforeTheCursor() {
        XCTAssertTrue(KeyboardBridge.confirms("Hello there.", contextBeforeInput: "Note: Hello there."))
        XCTAssertFalse(KeyboardBridge.confirms("Hello there.", contextBeforeInput: "Note: "))
        XCTAssertFalse(KeyboardBridge.confirms("Hello", contextBeforeInput: nil))
        XCTAssertFalse(KeyboardBridge.confirms("", contextBeforeInput: "anything"))
        let long = String(repeating: "word ", count: 40) + "end."
        XCTAssertTrue(KeyboardBridge.confirms(long, contextBeforeInput: String(long.suffix(60))),
                      "a long insertion is confirmed by its visible tail")
    }
}
