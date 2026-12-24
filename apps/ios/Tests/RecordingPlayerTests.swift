import AVFAudio
import UniformTypeIdentifiers
import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// Listening to a transcript's recording (AD-320). Every transport here is silent.
@MainActor
final class RecordingPlayerTests: XCTestCase {
    private final class SilentTransport: RecordingPlaybackTransport {
        let duration: TimeInterval = 120
        var currentTime: TimeInterval = 0
        var isPlaying = false
        var canStart = true
        func play() -> Bool { isPlaying = canStart; return canStart }
        func pause() { isPlaying = false }
        func stop() { isPlaying = false }
    }

    private let url = URL(fileURLWithPath: "/unused-silent-fixture.wav")

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Player-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testACallOrUnpluggedHeadphonesPauseAndKeepThePlace() {
        let transport = SilentTransport(), notifications = NotificationCenter()
        let player = RecordingPlayer(notifications: notifications) { _ in transport }
        let call: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        let unplugged: [AnyHashable: Any] = [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
        for (name, info) in [(AVAudioSession.interruptionNotification, call), (AVAudioSession.routeChangeNotification, unplugged)] {
            player.toggle(id: "one", url: url)
            XCTAssertTrue(player.playback.isPlaying)
            transport.currentTime = 40
            notifications.post(name: name, object: nil, userInfo: info)
            XCTAssertFalse(transport.isPlaying)
            XCTAssertFalse(player.playback.isPlaying)
            XCTAssertEqual(player.playback.recordingID, "one")
            XCTAssertEqual(player.playback.currentTime, 40)
        }
        // The end of the call starts nothing, and neither does connecting headphones.
        notifications.post(name: AVAudioSession.interruptionNotification, object: nil,
                           userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        XCTAssertFalse(transport.isPlaying)
        player.toggle(id: "one", url: url)
        notifications.post(name: AVAudioSession.routeChangeNotification, object: nil,
                           userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        XCTAssertTrue(transport.isPlaying)
        // Deleting another transcript changes nothing here.
        player.stop("two")
        XCTAssertTrue(transport.isPlaying)
        player.stop("one")
        XCTAssertNil(player.playback.recordingID)
        XCTAssertFalse(transport.isPlaying)
    }

    func testTheMicrophoneComesFirstAndFailuresSaySo() {
        let transport = SilentTransport()
        var opensFile = true, microphoneInUse = true
        let player = RecordingPlayer(notifications: NotificationCenter()) { _ in
            if opensFile { return transport }
            throw CocoaError(.fileReadNoSuchFile)
        }
        player.microphoneInUse = { microphoneInUse }
        player.toggle(id: "one", url: url)
        XCTAssertFalse(transport.isPlaying)
        XCTAssertEqual(player.issue, "The microphone is in use. End the recording, dictation or keyboard session, then play this.")
        microphoneInUse = false
        player.toggle(id: "one", url: url)
        XCTAssertTrue(transport.isPlaying)
        XCTAssertNil(player.issue)
        player.stop()
        transport.canStart = false
        player.toggle(id: "one", url: url)
        XCTAssertEqual(player.issue, "The recording can’t play now. End any call, then try again.")
        opensFile = false
        player.toggle(id: "one", url: url)
        XCTAssertEqual(player.issue?.hasPrefix("The recording could not be played. ("), true, player.issue ?? "")
        player.stop()
        XCTAssertNil(player.issue)
    }

    /// Settings without a speech model, so dictation is refused before any microphone could open.
    func testDictationStopsPlaybackAndKeepRecordingsIsApplied() async throws {
        let folder = try folder()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        let container = MobileContainer(defaults: defaults, directory: folder)
        let history = try XCTUnwrap(container.history)
        container.settings.asr.select(.openAI)
        try XCTSkipIf(container.dictation.readinessIssue() == nil, "Never open a microphone in a test")
        var stops = 0
        container.controller.stopPlayback = { stops += 1 }
        container.controller.start(origin: .app)
        XCTAssertEqual(container.dictation.phase, .idle)
        XCTAssertEqual(stops, 1)

        func dictate(daysAgo: Double) throws -> Int64 {
            let record = DictationRecord(createdAt: Date(timeIntervalSinceNow: -daysAgo * 86_400), mode: "clean", family: "document",
                                         rawTranscript: "words", refinedText: "words", finalText: "words", asrEngine: "test",
                                         audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true)
            return try XCTUnwrap(history.save(record, samples: Array(repeating: 0.5, count: 16_000)).id)
        }
        let old = try dictate(daysAgo: 10), new = try dictate(daysAgo: 1)
        let long = try history.saveRecording(samples: Array(repeating: 0.5, count: 16_000), source: .meeting,
                                             createdAt: Date(timeIntervalSinceNow: -100 * 86_400))
        func withAudio() throws -> Set<Int64> { Set(try history.recent().filter { $0.recordingID != nil }.compactMap(\.id)) }
        container.settings.audioRetention = .month
        await container.applyAudioRetention()
        XCTAssertEqual(try withAudio(), [old, new])
        container.settings.audioRetention = .week
        await container.applyAudioRetention()
        XCTAssertEqual(try withAudio(), [new])
        container.settings.audioRetention = .off
        await container.applyAudioRetention()
        XCTAssertEqual(try withAudio(), [])
        XCTAssertEqual(try history.recent().count, 2, "The text stays")
        XCTAssertNotNil(history.audioURL(for: long), "Transcribe's recordings are not dictation audio")
        XCTAssertNil(container.audioCleanupIssue)
    }

    func testASharedRecordingIsACopyUnderItsTranscriptsName() async throws {
        let folder = try folder(), stored = folder.appendingPathComponent("\(UUID()).wav")
        let bytes = Data((0..<4_096).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: stored)
        for (title, name) in [("Design review", "Design review.wav"), ("5/6 會議: 錄音", "5-6 會議- 錄音.wav"), ("  ", "Glyvox.wav")] {
            XCTAssertEqual(RecordingFile(url: stored, title: title).name, name)
        }
        let file = RecordingFile(url: stored, title: "Design review")
        XCTAssertEqual(file.suggestedFilename, "Design review.wav")
        XCTAssertEqual(file.exportedContentTypes(), [.wav])
        let shared = try await file.withExportedFile(contentType: .wav) { @Sendable url in (url, try Data(contentsOf: url)) }
        XCTAssertEqual(shared.1, bytes)
        XCTAssertNotEqual(shared.0.standardizedFileURL, stored.standardizedFileURL, "Never Glyvox's own file")
    }
}
