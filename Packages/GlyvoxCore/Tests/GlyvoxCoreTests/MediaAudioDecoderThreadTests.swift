import AVFoundation
import XCTest
@testable import GlyvoxCore

final class MediaAudioDecoderThreadTests: XCTestCase {
    private func directory() throws -> URL {
        let url = TestScratch.directory.appendingPathComponent("glyvox-decode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// AVFoundation decodes on the threads Swift tasks share. Waiting for it on one of them left it none:
    /// as many imports as the Mac has cores stopped for good, and every later one with them (AD-332).
    @MainActor
    func testDecodingWaitsOnNoSharedThread() async throws {
        let folder = try directory()
        let source = folder.appendingPathComponent("source.wav")
        try WAVEncoder.encode(samples: Array(repeating: 0.25, count: 3 * 16_000)).write(to: source)
        // One file is enough to stop, and few enough to go on once the limit gives the threads back:
        // more files than a small Mac has cores would never end.
        let duration = try await FewThreads.leave(1, atMost: 20) {
            try await MediaAudioDecoder.normalize(source, to: folder.appendingPathComponent("target.wav")).duration
        }
        XCTAssertEqual(duration, 3, accuracy: 0.01)
    }

    /// Leaving the shared threads keeps the caller's cancellation and errors.
    func testDecodingStillEndsWithItsCallersCancellationAndErrors() async throws {
        let folder = try directory()
        let source = folder.appendingPathComponent("source.wav"), damaged = folder.appendingPathComponent("damaged.wav")
        let target = folder.appendingPathComponent("target.wav")
        try WAVEncoder.encode(samples: Array(repeating: 0.25, count: 16_000)).write(to: source)
        try Data("not audio".utf8).write(to: damaged)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MediaAudioDecoder.normalize(source, to: target)
        }
        do { _ = try await cancelled.value; XCTFail("A cancelled import went on") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        do { _ = try await MediaAudioDecoder.normalize(damaged, to: target); XCTFail("A damaged file was imported") } catch {
            guard case MediaError.invalidAudio = error else { return XCTFail("\(error)") }
        }
    }

    /// Silent MPEG-2 Layer III frames at 24 kHz, without a header that states the length.
    private func mp3(kilobits: Int, seconds: Double) -> Data {
        let rates = [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        let frame = Data([0xFF, 0xF3, UInt8((rates.firstIndex(of: kilobits)! + 1) << 4 | 4), 0xC4]) + Data(count: 3 * kilobits - 4)
        return Data(repeatElement(frame, count: Int(seconds * 24_000 / 576)).joined())
    }

    /// AD-397: a file that starts quietly was taken for many times its length and refused as over two hours.
    func testTheTwoHourLimitReadsTheRealLength() async throws {
        let folder = try directory()
        let source = folder.appendingPathComponent("source.mp3"), target = folder.appendingPathComponent("target.wav")
        try (mp3(kilobits: 8, seconds: 120) + mp3(kilobits: 160, seconds: 380)).write(to: source)
        let guess = try await AVURLAsset(url: source).load(.duration).seconds
        XCTAssertGreaterThan(guess, MediaConfiguration.maximumDuration, "The system no longer guesses, so this shows nothing")
        let duration = try await MediaAudioDecoder.normalize(source, to: target).duration
        XCTAssertEqual(duration, 500, accuracy: 0.2)

        try mp3(kilobits: 8, seconds: MediaConfiguration.maximumDuration + 60).write(to: source)
        do { _ = try await MediaAudioDecoder.normalize(source, to: target); XCTFail("Over two hours") } catch {
            guard case MediaError.tooLong = error else { return XCTFail("\(error)") }
        }
    }

    /// An unfinished download said "Invalid sample cursor".
    func testACutOffMP4SaysThatPartOfItIsMissing() async throws {
        let folder = try directory()
        let sound = folder.appendingPathComponent("sound.wav"), whole = folder.appendingPathComponent("whole.m4a")
        let part = folder.appendingPathComponent("part.m4a"), target = folder.appendingPathComponent("target.wav")
        try WAVEncoder.encode(samples: (0..<20 * 16_000).map { 0.2 * sin(Float($0) * 0.17) }).write(to: sound)
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: sound), presetName: AVAssetExportPresetAppleM4A))
        // Puts the index first, as files made for the web have it.
        export.shouldOptimizeForNetworkUse = true
        try await export.export(to: whole, as: .m4a)
        let duration = try await MediaAudioDecoder.normalize(whole, to: target).duration
        XCTAssertEqual(duration, 20, accuracy: 0.2)
        let data = try Data(contentsOf: whole)
        for kept in [0.9, 0.5] {
            try data.prefix(Int(Double(data.count) * kept)).write(to: part)
            do { _ = try await MediaAudioDecoder.normalize(part, to: target); XCTFail("Imported \(kept) of a file") } catch {
                guard case MediaError.incomplete = error else { return XCTFail("\(error)") }
            }
        }
    }

    /// Work that stops for good must fail its test and leave the threads to the next one.
    @MainActor
    func testStoppedWorkEndsAtItsLimit() async {
        XCTExpectFailure("Nothing runs until the limit")
        await FewThreads.leave(0, atMost: 0.5) { await Task.detached(priority: .userInitiated) {}.value }
    }
}
