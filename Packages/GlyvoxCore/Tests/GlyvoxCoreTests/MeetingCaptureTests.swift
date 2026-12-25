import XCTest
import AVFoundation
@testable import GlyvoxCore

final class MeetingCaptureTests: XCTestCase {
    private func directory() throws -> URL {
        let root = TestScratch.directory.appendingPathComponent("Glyvox-MeetingTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func testWriterMixesCenteredChannelsOnACommonClockAndStaysBoundedForHours() throws {
        // Centered channels, common clock, gaps, tail and cleanup.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let writer = try MeetingAudioWriter(directory: root, microphone: true)
            try writer.append(Array(repeating: 0.8, count: 16_000), track: .microphone, at: 0)
            try writer.append(Array(repeating: 0.2, count: 8_000), track: .system, at: 0.5)
            try writer.append(Array(repeating: -0.4, count: 16_000), track: .system, at: 2)
            try writer.append(Array(repeating: 0.7, count: 4_000), track: .microphone, at: 2.75)
            // Duplicate/late buffers may not overwrite already accepted audio.
            try writer.append(Array(repeating: -1, count: 8_000), track: .system, at: 2)
            let draft = try writer.finish()
            XCTAssertEqual(writer.duration, 3, accuracy: 0.0001)
            let asset = try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: false)
            let url = try XCTUnwrap(history.audioURL(for: asset))
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.processingFormat.channelCount, 2)
            let stereo = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: stereo)
            let channels = try XCTUnwrap(stereo.floatChannelData)
            for frame in 0..<Int(stereo.frameLength) {
                XCTAssertEqual(channels[0][frame], channels[1][frame], "Both ears must receive the same mix at frame \(frame)")
            }
            XCTAssertEqual(asset.source, .meeting); XCTAssertEqual(asset.duration, 3, accuracy: 0.0001)
            XCTAssertTrue(asset.captureIssue?.contains("gap") == true)
            let samples = try MediaAudioWindow.read(url, from: 0)
            XCTAssertEqual(samples.count, 48_000)
            XCTAssertEqual(samples[100], 0.4, accuracy: 0.001)
            XCTAssertEqual(samples[10_000], 0.5, accuracy: 0.001)
            XCTAssertEqual(samples[20_000], 0, accuracy: 0.001)
            XCTAssertEqual(samples[33_000], -0.2, accuracy: 0.001)
            XCTAssertEqual(samples[47_900], 0.15, accuracy: 0.001) // Last quarter-second survived finalization.
            let exported = try directory().appendingPathComponent("export.wav")
            try history.openForExport(id: asset.id, to: exported).copy()
            XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: exported))
            XCTAssertEqual(try MeetingAudioStore.drafts(in: root).count, 0)
            _ = try history.createDocument(asset: asset, title: "Meeting", configuration: .init())
            try history.deleteHistoryKeepingAudio()
            XCTAssertNotNil(history.audioURL(for: asset))
            try history.pruneAudio(olderThan: Date().addingTimeInterval(10_000))
            XCTAssertNotNil(history.audioURL(for: asset))
            try history.deleteAllAudio()
            XCTAssertNil(history.audioURL(for: asset))
        }

        // A single source and interrupted recovery fill both channels without halving volume.
        do {
            for track in MeetingTrack.allCases {
                let root = try directory(); let history = try HistoryStore(directory: root)
                let writer = try MeetingAudioWriter(directory: root, microphone: track == .microphone)
                try writer.append([0.6, -0.6, 0, 1, -1], track: track, at: 0)
                let draft = try writer.finish()
                let asset = try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: true)
                let file = try AVAudioFile(forReading: XCTUnwrap(history.audioURL(for: asset)))
                XCTAssertEqual(file.processingFormat.channelCount, 2)
                let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 5))
                try file.read(into: pcm)
                let channels = try XCTUnwrap(pcm.floatChannelData)
                let expected: [Float] = [0.6, -0.6, 0, 1, -1]
                for (index, value) in expected.enumerated() {
                    XCTAssertEqual(channels[0][index], value, accuracy: 0.001)
                    XCTAssertEqual(channels[1][index], value, accuracy: 0.001)
                }
            }
        }

        // A two-hour capture and export stay bounded.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let writer = try MeetingAudioWriter(directory: root, microphone: true)
            let buffer = Array(repeating: Float(0.1), count: 16_000)
            // Two hours in releases, ten minutes otherwise; the writer's bounds do not depend on length.
            let duration = LongTests.enabled ? 7200 : 600
            for seconds in 0..<duration {
                try writer.append(buffer, track: .system, at: Double(seconds))
                try writer.append(buffer, track: .microphone, at: Double(seconds))
            }
            let draft = try writer.finish()
            let asset = try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: false)
            XCTAssertEqual(asset.duration, Double(duration), accuracy: 0.001)
            let tail = try MediaAudioWindow.read(try XCTUnwrap(history.audioURL(for: asset)), from: Double(duration - 1))
            XCTAssertEqual(tail.count, 16000); XCTAssertEqual(tail.last ?? 0, 0.1, accuracy: 0.001)
        }
    }

    /// AD-379: what FaceTime and Phone did not deliver is the other person. Any sample that is not zero is audio.
    func testSilentCallAppSaysThatTheOtherPersonMayBeMissing() throws {
        let silence = [Float](repeating: 0, count: 32_000), speech = [Float](repeating: 0.2, count: 32_000)
        var faint = silence; faint[31_999] = 2 / 32_767
        func issue(app: [Float]?, microphone: [Float]?, isCallApp: Bool = true, finishes: Bool = true) throws -> String? {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let writer = try MeetingAudioWriter(directory: root, microphone: microphone != nil)
            try writer.noteChosenApplication(isCallApp: isCallApp)
            if let app { try writer.append(app, track: .system, at: 0) }
            if let microphone { try writer.append(microphone, track: .microphone, at: 0) }
            if finishes { _ = try writer.finish() }
            let draft = try XCTUnwrap(MeetingAudioStore.drafts(in: root).first)
            return try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: !finishes).captureIssue
        }
        let missing = "No call audio was received, so the other person may be missing from this recording."
        XCTAssertEqual(try issue(app: silence, microphone: speech), missing)
        XCTAssertEqual(try issue(app: nil, microphone: speech), missing, "The writer's own note is replaced")
        XCTAssertEqual(try issue(app: silence, microphone: nil), missing)
        let recovered = try XCTUnwrap(issue(app: silence, microphone: speech, finishes: false))
        XCTAssertTrue(recovered.contains(missing), "A recovered recording keeps what was chosen")
        XCTAssertNil(try issue(app: faint, microphone: speech))
        XCTAssertEqual(try issue(app: silence, microphone: silence), "No app or microphone audio was received.")
        XCTAssertEqual(try issue(app: silence, microphone: speech, isCallApp: false), "No app audio was received.")
    }

    /// A draft from before AD-379 has no word about call apps and is still recovered.
    func testDraftWithoutTheCallAppFieldIsRecovered() throws {
        let root = try directory(); let history = try HistoryStore(directory: root)
        let writer = try MeetingAudioWriter(directory: root, microphone: true)
        try writer.noteChosenApplication()
        try writer.append([Float](repeating: 0, count: 16_000), track: .system, at: 0)
        try writer.append([Float](repeating: 0.2, count: 16_000), track: .microphone, at: 0)
        _ = try writer.finish()
        let session = root.appendingPathComponent("MeetingStaging/\(writer.id)/session.json")
        XCTAssertFalse(try String(contentsOf: session, encoding: .utf8).contains("choseCallApp"))
        let draft = try XCTUnwrap(MeetingAudioStore.drafts(in: root).first)
        XCTAssertNil(draft.choseCallApp)
        XCTAssertEqual(try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: false).captureIssue, "No app audio was received.")
    }

    func testCallAppsAreKnownByIdentifier() {
        XCTAssertTrue(CallApp.matches("com.apple.FaceTime"))
        XCTAssertTrue(CallApp.matches("com.apple.mobilephone"))
        XCTAssertFalse(CallApp.matches("us.zoom.xos"))
        XCTAssertFalse(CallApp.matches(nil))
    }

    /// AD-300: a stream of nothing but zeros is said in the recording's details, like one that never arrived.
    /// AD-308: the same holds for the microphone, and one sentence covers both.
    func testAudioThatIsOnlyZerosIsNoted() throws {
        let silence = [Float](repeating: 0, count: 32_000)
        let speech = [Float](repeating: 0.2, count: 32_000)
        var faint = silence; faint[31_999] = 2 / 32_767
        func issue(app: [Float]?, microphone: [Float]?, chosen: Bool, finishes: Bool = true) throws -> String? {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let writer = try MeetingAudioWriter(directory: root, microphone: microphone != nil)
            if chosen { try writer.noteChosenApplication() }
            if let app { try writer.append(app, track: .system, at: 0) }
            if let microphone { try writer.append(microphone, track: .microphone, at: 0) }
            if finishes { _ = try writer.finish() }
            let draft = try XCTUnwrap(MeetingAudioStore.drafts(in: root).first)
            return try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: !finishes).captureIssue
        }
        let missing = "No app audio was received."
        XCTAssertEqual(try issue(app: silence, microphone: speech, chosen: true), missing)
        XCTAssertEqual(try issue(app: silence, microphone: nil, chosen: false), missing)
        XCTAssertEqual(try issue(app: silence, microphone: speech, chosen: true, finishes: false)?.contains(missing), true,
                       "A recovered recording keeps what was chosen")
        XCTAssertNil(try issue(app: faint, microphone: speech, chosen: true), "One faint sample is audio")
        XCTAssertNil(try issue(app: speech, microphone: speech, chosen: true))
        XCTAssertNil(try issue(app: silence, microphone: speech, chosen: false), "All Apps can be a conversation in the room")

        let noMicrophone = "No microphone audio was received.", neither = "No app or microphone audio was received."
        for chosen in [false, true] {
            XCTAssertEqual(try issue(app: speech, microphone: silence, chosen: chosen), noMicrophone)
            XCTAssertNil(try issue(app: speech, microphone: faint, chosen: chosen), "One faint sample is audio")
            XCTAssertNil(try issue(app: speech, microphone: nil, chosen: chosen), "The microphone was left out on purpose")
            XCTAssertEqual(try issue(app: silence, microphone: silence, chosen: chosen), neither)
            XCTAssertEqual(try issue(app: nil, microphone: silence, chosen: chosen), neither, "The writer's own note is replaced")
        }
        let recovered = try XCTUnwrap(issue(app: silence, microphone: silence, chosen: true, finishes: false))
        XCTAssertTrue(recovered.contains(neither) && !recovered.contains(missing) && !recovered.contains(noMicrophone), recovered)
    }

    /// AD-377: a source that stopped delivering is told with the time from which it is missing. Only
    /// buffers count: silence is audio.
    func testSourceThatStopsDeliveringIsALossFromThatTime() throws {
        typealias Span = ClosedRange<Double>
        /// The losses, and what a saved and a cut-off recording say in their details.
        func outcome(microphone: [Span]?, app: [Span], level: Float = 0.2, stoppedAt: Double? = nil) throws -> (losses: [MeetingLoss], saved: String, recovered: String) {
            var details: [String] = [], losses: [MeetingLoss] = []
            for finishes in [true, false] {
                let root = try directory(); let history = try HistoryStore(directory: root)
                let writer = try MeetingAudioWriter(directory: root, microphone: microphone != nil)
                for (track, spans) in [(MeetingTrack.microphone, microphone ?? []), (.system, app)] {
                    for span in spans {
                        for start in stride(from: span.lowerBound, to: span.upperBound, by: 1) {
                            let seconds = min(1, span.upperBound - start)
                            try writer.append([Float](repeating: level, count: Int(seconds * 16_000)), track: track, at: start)
                        }
                    }
                }
                if finishes { losses = try XCTUnwrap(writer.finish(stoppedAt: stoppedAt).losses) }
                let draft = try XCTUnwrap(MeetingAudioStore.drafts(in: root).first)
                details.append(try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: !finishes).captureIssue ?? "")
            }
            return (losses, details[0], details[1])
        }
        let gone = "No microphone audio was received after 0:05 in the recording."
        var result = try outcome(microphone: [0...5], app: [0...20])
        XCTAssertEqual(result.losses, [MeetingLoss(track: .microphone, start: 5, seconds: 15, isUntilEnd: true)])
        XCTAssertEqual(result.losses.map(\.message), [gone])
        XCTAssertEqual(result.saved, gone)
        XCTAssertTrue(result.recovered.contains(gone), "A recording that was cut off says it too: \(result.recovered)")

        result = try outcome(microphone: [0...20], app: [0...5])
        XCTAssertEqual(result.losses.map(\.message), ["No app audio was received after 0:05 in the recording."])

        // It came back and left again. The first sentence covers what came back, the second the rest.
        result = try outcome(microphone: [0...4, 6...8, 10...12], app: [0...20])
        XCTAssertEqual(result.losses.map(\.message), [
            "The microphone cut out for about 4 seconds in total, starting 0:04 into the recording.",
            "No microphone audio was received after 0:12 in the recording."])
        result = try outcome(microphone: [0...20], app: [0...4, 9...20])
        XCTAssertEqual(result.losses, [], "Breaks in app audio are only details")
        XCTAssertEqual(result.saved, "App audio gap at 4.0 seconds (5.0 seconds).")

        // The last two seconds are only a detail, and so is one short break.
        result = try outcome(microphone: [0...18], app: [0...20])
        XCTAssertEqual(result.losses, [])
        XCTAssertEqual(result.saved, "Microphone ended 2.0 seconds before the recording stopped.")
        result = try outcome(microphone: [0...4, 6...20], app: [0...20])
        XCTAssertEqual(result.losses, [])
        XCTAssertEqual(result.saved, "Microphone gap at 4.0 seconds (2.0 seconds).")

        // Opening a microphone takes time; one that opens much later missed something.
        XCTAssertEqual(try outcome(microphone: [4...20], app: [0...20]).losses, [])
        XCTAssertEqual(try outcome(microphone: [8...20], app: [0...20]).losses,
                       [MeetingLoss(track: .microphone, start: 0, seconds: 8, isUntilEnd: false)])

        // Apps may have had nothing to play before their first buffer, or at all.
        XCTAssertEqual(try outcome(microphone: [0...20], app: [8...20]).losses, [])
        result = try outcome(microphone: [0...20], app: [])
        XCTAssertEqual(result.losses, [])
        XCTAssertEqual(result.saved, "No app audio was received.")

        // Nothing at all, and a microphone that was left out on purpose.
        result = try outcome(microphone: [], app: [0...20])
        XCTAssertEqual(result.losses.map(\.message), ["No microphone audio was received."])
        XCTAssertEqual(result.saved, "No microphone audio was received.")
        XCTAssertEqual(try outcome(microphone: nil, app: [0...20]).losses, [])

        // A muted microphone delivers zeros.
        XCTAssertEqual(try outcome(microphone: [0...20], app: [0...20], level: 0).losses, [])
        XCTAssertEqual(try outcome(microphone: [0...5], app: [0...20], level: 0).saved, "No app or microphone audio was received.")

        // Both fell silent together, which only the time of the stop shows. Buffers still on their way do not count.
        XCTAssertEqual(try outcome(microphone: [0...5], app: [0...5], stoppedAt: 14).losses.map(\.track), [.microphone, .system])
        XCTAssertEqual(try outcome(microphone: [0...5], app: [0...5], stoppedAt: 5.6).losses, [])
        XCTAssertEqual(try outcome(microphone: [0...5], app: [0...5], stoppedAt: 5.6).saved, "")
        XCTAssertEqual(MeetingLoss(track: .microphone, start: 3_725.9, seconds: 9, isUntilEnd: true).message,
                       "No microphone audio was received after 1:02:05 in the recording.")
    }

    func testDraftRecoveryIsIdempotentSkipsUnreadableDraftsAndRejectsUnsafeFiles() throws {
        // An interrupted writer recovers without a header or transcript, with idempotent adoption.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            do {
                let writer = try MeetingAudioWriter(directory: root, microphone: true)
                try writer.append(Array(repeating: 0.3, count: 32_000), track: .system, at: 0)
                // Intentionally omit finish, like a process interruption.
            }
            let draft = try XCTUnwrap(MeetingAudioStore.drafts(in: root).first)
            // An earlier save stopped halfway through its copy, before the database named it (AD-319).
            let recordings = root.appendingPathComponent("Recordings")
            try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
            for suffix in ["wav", "pending"] { try Data([1]).write(to: recordings.appendingPathComponent("\(draft.id).\(suffix)")) }
            try history.dbQueue.write {
                try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON recordingAsset BEGIN SELECT RAISE(ABORT, 'full'); END")
            }
            XCTAssertThrowsError(try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: true))
            XCTAssertEqual(try MeetingAudioStore.drafts(in: root).map(\.id), [draft.id])
            try history.dbQueue.write { try $0.execute(sql: "DROP TRIGGER full") }
            let asset = try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: true)
            XCTAssertEqual(asset.id, draft.id)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recordings.path), ["\(draft.id).wav"])
            let saved = try XCTUnwrap(history.audioURL(for: asset))
            XCTAssertGreaterThan(try Data(contentsOf: saved).count, 32_000)
            XCTAssertLessThan(getxattr(saved.path, HistoryStore.unsavedMark, nil, 0, 0, 0), 0, "A saved recording carries no mark")
            XCTAssertTrue(asset.captureIssue?.contains("Recovered") == true)
            XCTAssertTrue(asset.captureIssue?.contains("No microphone") == true)
            let repeated = try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: true)
            XCTAssertEqual(repeated.id, asset.id)
            XCTAssertEqual(try history.recordings().entries.count, 1)
            XCTAssertEqual(try history.documents().count, 0)
        }

        // An unreadable draft does not hide other recoverable meetings.
        do {
            let root = try directory()
            let valid = try MeetingAudioWriter(directory: root, microphone: false)
            let broken = try MeetingAudioWriter(directory: root, microphone: false)
            let json = root.appendingPathComponent("MeetingStaging/\(broken.id)/session.json")
            try Data("broken".utf8).write(to: json)
            let scan = try MeetingAudioStore.scanDrafts(in: root)
            XCTAssertEqual(scan.unreadable, 1)
            XCTAssertEqual(scan.drafts.map(\.id), [valid.id])
            XCTAssertTrue(FileManager.default.fileExists(atPath: json.path))
        }

        // Limits, empty and unsafe files fail without removing external data.
        do {
            let root = try directory(); let history = try HistoryStore(directory: root)
            let writer = try MeetingAudioWriter(directory: root, microphone: true)
            XCTAssertThrowsError(try writer.append([1], track: .system, at: .nan))
            XCTAssertThrowsError(try writer.append([1], track: .system, at: 7201))
            XCTAssertThrowsError(try writer.append([.infinity], track: .system, at: 0))
            XCTAssertThrowsError(try writer.finish())
            XCTAssertTrue(try MeetingAudioStore.discardEmpty(id: writer.id, directory: root))
            XCTAssertTrue(try MeetingAudioStore.drafts(in: root).isEmpty)
            // Asking again must not leave a folder that counts as an unreadable recording (AD-313).
            XCTAssertThrowsError(try MeetingAudioStore.discardEmpty(id: writer.id, directory: root))
            XCTAssertEqual(try MeetingAudioStore.scanDrafts(in: root).unreadable, 0)
            let heard = try MeetingAudioWriter(directory: root, microphone: true)
            try heard.append([0], track: .microphone, at: 0)
            XCTAssertFalse(try MeetingAudioStore.discardEmpty(id: heard.id, directory: root))
            XCTAssertEqual(try MeetingAudioStore.drafts(in: root).map(\.id), [heard.id])
            try MeetingAudioStore.removeDrafts(in: root)
            let target = root.appendingPathComponent("external"); try Data("keep".utf8).write(to: target)
            let second = try MeetingAudioWriter(directory: root, microphone: false)
            let draft = try XCTUnwrap(MeetingAudioStore.drafts(in: root).first)
            let pcm = root.appendingPathComponent("MeetingStaging/\(second.id)/system.pcm")
            try FileManager.default.removeItem(at: pcm)
            try FileManager.default.createSymbolicLink(at: pcm, withDestinationURL: target)
            XCTAssertThrowsError(try MeetingAudioStore.recover(draft, directory: root, history: history, interrupted: true))
            try MeetingAudioStore.removeDrafts(in: root)
            XCTAssertEqual(try String(contentsOf: target), "keep")
        }
    }

    func testCaptureSessionResamplesNativeBuffersAndPreviewReadsKeepAFlatStack() throws {
        // Native stereo 48 kHz buffers resample without an output device.
        do {
            let root = try directory()
            let capture = try MeetingCaptureSession(directory: root, microphone: true, onStatus: { _ in }, onFailure: { _ in })
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
            pcm.frameLength = 4800
            pcm.floatChannelData![0].initialize(repeating: 0.2, count: 4800)
            pcm.floatChannelData![1].initialize(repeating: 0.6, count: 4800)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            XCTAssertEqual(CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                refcon: nil, formatDescription: format.formatDescription, sampleCount: 4800, sampleTimingEntryCount: 1,
                sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
            let buffer = try XCTUnwrap(sample)
            XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList), noErr)
            var all: [Float] = []
            for _ in 0..<10 { all += try capture.normalize(buffer, track: .microphone) }
            all += try capture.finishConversion(.microphone)
            print("MEETING_CONVERTED_WITH_TAIL frames=\(all.count)")
            XCTAssertEqual(all.count, 16_000, accuracy: 2)
            XCTAssertEqual(all[1000], 0.4, accuracy: 0.01)
        }

        // AD-112: reading the preview handler once per audio buffer must not wrap
        // it in more thunks, or calling it overflows the capture queue's stack.
        do {
            let root = try directory()
            var capture: any MeetingCapturing = try MeetingCaptureSession(directory: root, microphone: false, onStatus: { _ in }, onFailure: { _ in })
            let depth = Locked(0)
            capture.previewAudioHandler = { _, _, _ in depth.withLock { $0 = Thread.callStackSymbols.count } }
            capture.previewAudioHandler?(.system, [], 0)
            let first = depth.withLock { $0 }
            for _ in 0..<1_000 { _ = capture.previewAudioHandler }
            capture.previewAudioHandler?(.system, [], 0)
            XCTAssertEqual(depth.withLock { $0 }, first)
        }
    }

}
