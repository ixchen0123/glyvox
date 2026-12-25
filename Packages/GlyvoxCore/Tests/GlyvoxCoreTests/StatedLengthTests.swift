import AVFoundation
import XCTest
@testable import GlyvoxCore

/// AD-397: a file that was cut off says what is missing, and a whole one never does. Every file is made
/// here: tones for WAV and FLAC, silent frames for MP3, which macOS cannot encode.
@MainActor
final class StatedLengthTests: XCTestCase {
    private func directory() throws -> URL {
        let url = TestScratch.directory.appendingPathComponent("stated-length-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func decode(_ data: Data, _ type: String, in folder: URL) async throws -> MediaAudioDecoder.Decoded {
        let source = folder.appendingPathComponent("source.\(type)")
        try data.write(to: source)
        return try await MediaAudioDecoder.normalize(source, to: folder.appendingPathComponent("target.wav"))
    }

    private func tone(_ seconds: Int) -> [Float] { (0..<seconds * 16_000).map { 0.2 * sin(Float($0) * 0.17) } }

    private func setting(_ data: Data, _ value: UInt32, at offset: Int, big: Bool = false) -> Data {
        var data = data
        withUnsafeBytes(of: big ? value.bigEndian : value.littleEndian) { data.replaceSubrange(offset..<offset + 4, with: $0) }
        return data
    }

    // MARK: - MP3

    /// Silent MPEG-1 Layer III mono frames at 44.1 kHz and 64 kbit/s, 208 bytes each.
    private static let frame = Data([0xFF, 0xFB, 0x50, 0xC4]) + Data(count: 204)
    private static func seconds(_ frames: Int) -> Double { Double(frames * 1152) / 44_100 }

    /// The header frame counts itself in its bytes and not in its frames, as LAME writes it.
    private func mp3(_ frames: Int, tag: String? = "Info") -> Data {
        let sound = Data(repeatElement(Self.frame, count: frames).joined())
        guard let tag else { return sound }
        var head = Self.frame
        head.replaceSubrange(21..<25, with: Data(tag.utf8))
        head = setting(head, 3, at: 25, big: true)
        head = setting(head, UInt32(frames), at: 29, big: true)
        return setting(head, UInt32(208 * (frames + 1)), at: 33, big: true) + sound
    }
    private let id3v2 = Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 2, 0]) + Data(count: 256)
    private let id3v1 = Data("TAG".utf8) + Data(count: 125)
    private var ape: Data {
        let size = Data([64, 0, 0, 0]), count = Data([1, 0, 0, 0])
        func end(_ flags: UInt8) -> Data { Data("APETAGEX".utf8) + Data([0xD0, 7, 0, 0]) + size + count + Data([0, 0, 0, flags]) + Data(count: 8) }
        return end(0xA0) + Data(count: 32) + end(0x80)
    }

    func testAWholeMP3IsNeverCalledCutOrJoined() async throws {
        let folder = try directory()
        let files: [(String, Data)] = [
            ("Info", mp3(400)), ("Xing", mp3(400, tag: "Xing")), ("no header", mp3(400, tag: nil)),
            ("title first", id3v2 + mp3(400)), ("two titles", id3v2 + id3v2 + mp3(400)),
            ("ID3v1", mp3(400) + id3v1), ("APE", mp3(400) + ape), ("APE and ID3v1", mp3(400) + ape + id3v1),
            ("ID3v2 last", mp3(400) + id3v2), ("zeros last", mp3(400) + Data(count: 5000)),
            ("other data last", mp3(400) + Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 7) })),
            // One frame after the stated end is an encoder's own count, not another file.
            ("one more frame", mp3(400) + Self.frame),
        ]
        for (name, data) in files {
            let decoded = try await decode(data, "mp3", in: folder)
            XCTAssertEqual(decoded.missing, [], name)
            XCTAssertEqual(decoded.duration, Self.seconds(400), accuracy: 0.15, name)
            XCTAssertEqual(StatedLength.read(folder.appendingPathComponent("source.mp3")).parts, [], name)
        }
    }

    func testACutOffMP3SaysHowLongItWas() async throws {
        let folder = try directory()
        let whole = mp3(400)
        for kept in [0.1, 0.5, 0.9] {
            let decoded = try await decode(whole.prefix(Int(Double(whole.count) * kept)), "mp3", in: folder)
            XCTAssertEqual(decoded.duration, Self.seconds(400) * kept, accuracy: 0.2)
            XCTAssertEqual(try XCTUnwrap(decoded.missing.last?.end), Self.seconds(400), accuracy: 0.001)
        }
        // Without a header nothing says so, and Glyvox does not guess.
        let bare = try await decode(mp3(400, tag: nil).prefix(40_000), "mp3", in: folder)
        XCTAssertEqual(bare.missing, [])
    }

    /// Only the first file was transcribed.
    func testJoinedMP3FilesAreReadToTheirEnd() async throws {
        let folder = try directory()
        let joins: [(String, Data, Int)] = [
            ("two", mp3(200) + mp3(300), 500), ("three", mp3(200) + mp3(300) + mp3(100), 600),
            ("tags between", mp3(200) + ape + id3v1 + id3v2 + mp3(300) + id3v1, 500),
            ("no header in the second", mp3(200) + mp3(300, tag: nil), 500),
        ]
        for (name, data, frames) in joins {
            let decoded = try await decode(data, "mp3", in: folder)
            XCTAssertEqual(decoded.duration, Self.seconds(frames), accuracy: 0.3, name)
            XCTAssertEqual(decoded.missing, [], name)
        }
        // Two frame headers in a row that begin nothing: the first file is still imported.
        let noise = try await decode(mp3(200) + Self.frame + Self.frame.prefix(4) + Data(repeating: 0x55, count: 9000), "mp3", in: folder)
        XCTAssertEqual(noise.duration, Self.seconds(200), accuracy: 0.3)
        let cut = try await decode((mp3(200) + mp3(300)).dropLast(30_000), "mp3", in: folder)
        XCTAssertEqual(try XCTUnwrap(cut.missing.last?.end), Self.seconds(500), accuracy: 0.2)
        XCTAssertLessThan(cut.duration, Self.seconds(500) - 3)
    }

    /// A part that cannot be read costs its own sound and nothing else. Silence keeps the times of the rest.
    func testADamagedPartOfAJoinedMP3IsSkippedAndSaid() async throws {
        let folder = try directory(), first = Self.seconds(200), lost = Self.seconds(300), last = Self.seconds(100)
        /// The header stays and the sound does not.
        func damaged(_ frames: Int) -> Data { mp3(frames).prefix(208) + Data(repeating: 0x55, count: 208 * frames) }
        let cases: [(String, Data, Double, [(Double, Double)])] = [
            ("middle", mp3(200) + damaged(300) + mp3(100), first + lost + last, [(first, first + lost)]),
            ("last", mp3(200) + mp3(100) + damaged(300), first + last, [(first + last, first + last + lost)]),
            ("first", damaged(300) + mp3(200), lost + first, [(0, lost)]),
            ("two in a row", mp3(200) + damaged(300) + damaged(300) + mp3(100), first + 2 * lost + last, [(first, first + 2 * lost)]),
            ("middle and last", mp3(200) + damaged(300) + mp3(100) + damaged(300), first + lost + last,
             [(first, first + lost), (first + lost + last, first + 2 * lost + last)]),
            // Nothing says how long this one was, or that it was sound, but the one after it is still found.
            ("without its header", mp3(200) + Data(repeating: 0x55, count: 90_000) + mp3(100), first + last, []),
        ]
        for (name, data, duration, missing) in cases {
            let decoded = try await decode(data, "mp3", in: folder)
            XCTAssertEqual(decoded.duration, duration, accuracy: 0.5, name)
            XCTAssertEqual(decoded.missing.count, missing.count, name)
            for (gap, expected) in zip(decoded.missing, missing) {
                XCTAssertEqual(gap.start, expected.0, accuracy: 0.5, name)
                XCTAssertEqual(gap.end, expected.1, accuracy: 0.5, name)
            }
        }
    }

    // MARK: - WAV and FLAC

    func testACutOffWAVSaysHowLongItWasAndUnfilledSizesSayNothing() async throws {
        let folder = try directory()
        let whole = WAVEncoder.encode(samples: tone(10))
        let complete = try await decode(whole, "wav", in: folder)
        XCTAssertEqual(complete.missing, [])
        let cut = try await decode(whole.prefix(whole.count / 2), "wav", in: folder)
        XCTAssertEqual(cut.duration, 5, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(cut.missing.last?.end), 10, accuracy: 0.001)
        // A size a little too large is a careless recorder's, not a loss.
        let careless = try await decode(setting(whole, UInt32(whole.count), at: 40), "wav", in: folder)
        XCTAssertEqual(careless.missing, [])
        // The size stays unknown when a recorder writes into a pipe.
        for size in [0, 0x7FFF_F000, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF] as [UInt32] {
            let file = folder.appendingPathComponent("unfilled.wav")
            try setting(whole, size, at: 40).write(to: file)
            XCTAssertEqual(StatedLength.read(file), StatedLength(), "\(size)")
        }
    }

    func testACutOffFLACSaysHowLongItWas() async throws {
        let folder = try directory()
        let file = folder.appendingPathComponent("whole.flac")
        let samples = tone(10)
        do {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
            let output = try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 16_000,
                                                                     AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = buffer.frameCapacity
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            try output.write(from: buffer)
        }
        let whole = try Data(contentsOf: file)
        let complete = try await decode(whole, "flac", in: folder)
        XCTAssertEqual(complete.missing, [])
        XCTAssertEqual(complete.duration, 10, accuracy: 0.05)
        let cut = try await decode(whole.prefix(whole.count / 2), "flac", in: folder)
        XCTAssertLessThan(cut.duration, 9)
        XCTAssertEqual(try XCTUnwrap(cut.missing.last?.end), 10, accuracy: 0.001)
    }

    /// A header is somebody else's data. Whatever it says, reading it ends and never overflows.
    func testNoHeaderCanStopTheApp() throws {
        let file = try directory().appendingPathComponent("odd")
        var generator = SplitMix64(state: 397)
        let seeds = [mp3(20), id3v2 + mp3(20) + ape, mp3(12) + ape + mp3(12), WAVEncoder.encode(samples: tone(1)).prefix(4000) + Data(),
                     Data("fLaC".utf8) + Data([0, 0, 0, 34]) + Data(count: 100)]
        for round in 0..<3000 {
            var data = seeds[round % seeds.count]
            for _ in 0..<Int.random(in: 1...8, using: &generator) {
                let at = Int.random(in: 0..<min(data.count, 90), using: &generator)
                data[at] = [0, 1, 0x7F, 0x80, 0xFF, UInt8.random(in: 0...255, using: &generator)].randomElement(using: &generator)!
                if round % 3 == 0 { for index in at..<min(data.count, at + 4) { data[index] = 0xFF } }
            }
            if round % 5 == 0 { data = data.prefix(Int.random(in: 0...data.count, using: &generator)) + Data() }
            try data.write(to: file)
            let stated = StatedLength.read(file)
            XCTAssertTrue(stated.secondsWhenCut?.isFinite ?? true)
            XCTAssertTrue(stated.parts.allSatisfy { $0.range.upperBound <= UInt64(data.count) })
        }
    }

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ value >> 30) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ value >> 27) &* 0x94D0_49BB_1331_11EB
            return value ^ value >> 31
        }
    }

    // MARK: - Transcripts

    private func fixture() throws -> (URL, HistoryStore) {
        let root = TestScratch.directory.appendingPathComponent("stated-length-\(UUID())")
        let history = try HistoryStore(directory: root)
        addTeardownBlock {
            try history.close()
            try FileManager.default.removeItem(at: root)
        }
        return (root, history)
    }

    private func runner(_ history: HistoryStore, _ root: URL, decode: @escaping MediaJobRunner.WindowDecoder) -> MediaJobRunner {
        MediaJobRunner(history: history, directory: root,
                       factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in XCTFail("Read a credential"); return nil }),
                       credentialReader: { _ in XCTFail("Read a credential"); return nil }, windowDecoder: decode)
    }

    func testATranscriptMarksTheEndThatItsFileLacks() async throws {
        let (root, history) = try fixture()
        let source = root.appendingPathComponent("call.wav")
        let whole = WAVEncoder.encode(samples: tone(60))
        try whole.prefix(44 + 40 * 32_000).write(to: source)
        let stuck = Locked(false)
        let runner = runner(history, root) { samples, offset, _ in
            let end = offset + Double(samples.count) / 16_000
            // A passage right before the end stays apart from the end, which nothing can bring back.
            guard stuck.value, end > 39 else { return [.init(start: offset, end: end, text: "words ")] }
            return MediaWindow(words: [.init(start: offset, end: end - 2, text: "words ")], gaps: [.init(start: end - 2, end: end)])
        }
        runner.importFile(source, configuration: .init(identifySpeakers: false))
        await runner.finished()
        let first = try XCTUnwrap(runner.document)
        let missing = TranscriptGap(start: 40, end: 60)
        XCTAssertEqual(first.stage, .completed, runner.issue ?? "")
        XCTAssertEqual(first.completedSeconds, 40)
        XCTAssertEqual(first.gaps, [missing])
        XCTAssertTrue(first.isMissingFromFile(missing))
        XCTAssertTrue(try XCTUnwrap(first.gapNotice).hasPrefix("This file ends earlier than it says."))
        XCTAssertTrue(first.readableText(original: false).hasSuffix(missing.mark))

        // Another transcript of the same audio, with a passage of its own that failed.
        stuck.value = true
        let asset = try XCTUnwrap(history.recording(id: XCTUnwrap(first.recordingID)))
        runner.transcribeRecording(asset, configuration: .init(identifySpeakers: false))
        await runner.finished()
        let second = try XCTUnwrap(runner.document)
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertEqual(second.gaps, [.init(start: 38, end: 40), missing])
        XCTAssertFalse(second.isMissingFromFile(.init(start: 38, end: 40)))
        XCTAssertTrue(try XCTUnwrap(second.gapNotice).hasPrefix("Some parts couldn’t be transcribed."))
        XCTAssertTrue(try XCTUnwrap(second.gapNotice).contains("This file ends earlier than it says."))
    }

    /// The missing end is no failed passage, so a quiet file does not fail and start over for good.
    func testAFileWithoutWordsStillFinishesAndAFailedOneKeepsItsMissingEnd() async throws {
        let (root, history) = try fixture()
        let source = root.appendingPathComponent("quiet.wav")
        try WAVEncoder.encode(samples: tone(20)).prefix(44 + 10 * 32_000).write(to: source)
        let fails = Locked(false)
        let runner = runner(history, root) { samples, offset, _ in
            fails.value ? MediaWindow(gaps: [.init(start: offset, end: offset + Double(samples.count) / 16_000)]) : []
        }
        runner.importFile(source, configuration: .init(identifySpeakers: false))
        await runner.finished()
        XCTAssertEqual(runner.document?.stage, .completed, runner.issue ?? "")
        XCTAssertEqual(runner.document?.gaps, [.init(start: 10, end: 20)])

        fails.value = true
        runner.importFile(source, configuration: .init(identifySpeakers: false))
        await runner.finished()
        let failed = try XCTUnwrap(runner.document)
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertEqual(failed.gaps, [.init(start: 10, end: 20)])
        XCTAssertNil(failed.gapNotice)
        fails.value = false
        runner.resume(id: failed.id)
        await runner.finished()
        XCTAssertEqual(runner.document?.stage, .completed)
        XCTAssertEqual(runner.document?.gaps, [.init(start: 10, end: 20)])
    }

    /// Every way of transcribing ends at the end of the audio and marks what the file lacks behind it.
    func testEveryEngineReachesTheEndOfACutOffFile() async throws {
        let missing = TranscriptGap(start: 40, end: 60)
        let configurations: [(String, MediaConfiguration)] = [
            ("words with times", .init(identifySpeakers: false)),
            ("words with times and speakers", .init(identifySpeakers: true)),
            ("passages with times", .init(language: "en", identifySpeakers: false, localModel: .qwenLarge)),
            ("passages with times and speakers", .init(language: "en", identifySpeakers: true, localModel: .qwenLarge)),
            ("Soniox", .init(engine: .soniox)),
        ]
        for (name, configuration) in configurations {
            let (root, history) = try fixture()
            let source = root.appendingPathComponent("call.wav")
            try WAVEncoder.encode(samples: tone(60)).prefix(44 + 40 * 32_000).write(to: source)
            let runner = MediaJobRunner(history: history, directory: root,
                factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }), credentialReader: { _ in XCTFail("Read a credential"); return nil },
                windowDecoder: { samples, offset, _ in [.init(start: offset, end: offset + Double(samples.count) / 16_000, text: "words ")] },
                speakerDecoder: { _, _ in [.init(start: 0, end: 40, speaker: "0")] })
            runner.cloudTranscriber = { _, _, _ in [.init(start: 0, end: 39, text: "words")] }
            runner.importFile(source, configuration: configuration)
            await runner.finished()
            let saved = try XCTUnwrap(history.documents().first, name)
            XCTAssertEqual(saved.stage, .completed, "\(name) \(runner.issue ?? "")")
            XCTAssertEqual(saved.completedSeconds, 40, name)
            XCTAssertEqual(try history.recording(id: XCTUnwrap(saved.recordingID))?.duration, 40, name)
            XCTAssertEqual(saved.gaps, [missing], name)
            XCTAssertTrue(saved.isMissingFromFile(missing), name)
            XCTAssertEqual(saved.passages.last, .gap(missing), name)
            XCTAssertNil(saved.issue, name)
            XCTAssertTrue(try XCTUnwrap(saved.gapNotice, name).hasPrefix("This file ends earlier than it says."), name)
            let json = String(decoding: try TranscriptExport.data(saved, format: .json), as: UTF8.self)
            XCTAssertTrue(json.contains("\"gaps\""), name)
            XCTAssertFalse(json.contains("missingFromFile"), "Only the app needs the difference")
        }
    }

    func testAMissingMiddleStaysApartFromFailedPassages() throws {
        var document = TranscriptDocument(recordingID: "r", title: "Joined", configuration: .init(identifySpeakers: false))
        let middle = TranscriptGap(start: 10, end: 20)
        document.gaps = [middle]; document.missingFromFile = [middle]
        document.addGaps([.init(start: 8, end: 25)])
        document.addGaps([.init(start: 25, end: 26), .init(start: 30, end: 31)])
        XCTAssertEqual(document.gaps, [.init(start: 8, end: 10), middle, .init(start: 20, end: 26), .init(start: 30, end: 31)])
        document.stage = .completed; document.completedSeconds = 40
        XCTAssertEqual(document.gapNotice, "Some parts couldn’t be transcribed. The transcript shows where.")
        XCTAssertTrue(document.isMissingFromFile(middle))
        XCTAssertFalse(document.isMissingFromFile(.init(start: 8, end: 10)))
    }
}
