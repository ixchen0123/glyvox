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
    func testDecodingWaitsOnNoSharedThread() async throws {
        let folder = try directory()
        let source = folder.appendingPathComponent("source.wav")
        try WAVEncoder.encode(samples: Array(repeating: 0.25, count: 3 * 16_000)).write(to: source)
        let durations = try await FewThreads.leave(1, atMost: 20) {
            try await withThrowingTaskGroup(of: Double.self) { group in
                for index in 0..<8 {
                    group.addTask { try await MediaAudioDecoder.normalize(source, to: folder.appendingPathComponent("\(index).wav")) }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }
        }
        XCTAssertEqual(durations.count, 8)
        for duration in durations { XCTAssertEqual(duration, 3, accuracy: 0.01) }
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

    /// Work that stops for good must fail its test and leave the threads to the next one.
    func testStoppedWorkEndsAtItsLimit() async {
        XCTExpectFailure("Nothing runs until the limit")
        await FewThreads.leave(0, atMost: 0.5) { await Task.detached(priority: .userInitiated) {}.value }
    }
}
