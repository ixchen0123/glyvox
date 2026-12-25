#if os(macOS)
import AVFoundation
import CoreMedia
import XCTest
@testable import GlyvoxCore

/// AD-334: random orders of what microphones and apps do to one of Transcribe's recordings. The buffers
/// go through the production session, writer and recovery; there is no stream, no microphone and no
/// permission. What ScreenCaptureKit itself does when a device leaves is not covered here.
@MainActor
final class MeetingMicrophoneSequenceTests: XCTestCase {
    enum Step: Equatable, CustomStringConvertible {
        /// The device's rate, inputs and frames per buffer.
        case format(MeetingTrack, rate: Double, channels: Int, frames: Int)
        /// Delivers nothing, or goes on.
        case stops(MeetingTrack), resumes(MeetingTrack)
        /// The next buffer carries a time this much later, or a little earlier.
        case jump(MeetingTrack, Double)
        /// From now on every buffer comes later, or earlier, by this share of its length.
        case drift(MeetingTrack, Double)
        /// Buffers arrive this long after their time.
        case late(Double)
        /// macOS ends the stream.
        case fails
        case wait(Double)

        var description: String {
            switch self {
            case .format(let track, let rate, let channels, let frames): ".format(.\(track), rate: \(rate), channels: \(channels), frames: \(frames))"
            case .stops(let track): ".stops(.\(track))"
            case .resumes(let track): ".resumes(.\(track))"
            case .jump(let track, let seconds): ".jump(.\(track), \(seconds))"
            case .drift(let track, let seconds): ".drift(.\(track), \(seconds))"
            case .late(let seconds): ".late(\(seconds))"
            case .fails: ".fails"
            case .wait(let seconds): ".wait(\(seconds))"
            }
        }
        var name: String { String(description.dropFirst().prefix { $0 != "(" }) }
        static let names = ["format", "stops", "resumes", "jump", "drift", "late", "fails", "wait"]
    }

    func testRandomSequencesKeepEverySecond() async throws {
        let seeds: ClosedRange<UInt64> = 1...(LongTests.enabled ? 600 : 60)
        var acted: Set<String> = []
        var broken: [(seed: UInt64, steps: [Step], reason: String)] = []
        for seed in seeds {
            let steps = Self.steps(seed: seed)
            acted.formUnion(steps.map(\.name))
            if let reason = await Self.problem(after: steps) { broken.append((seed, steps, reason)) }
        }
        XCTAssertEqual(acted, Set(Step.names))
        guard let shortest = broken.min(by: { $0.steps.count < $1.steps.count }) else { return }
        let steps = await shortened(shortest.steps) { await Self.problem(after: $0) != nil }
        let reason = await Self.problem(after: steps) ?? shortest.reason
        XCTFail("\(broken.count) of \(seeds.count) seeds, such as \(broken.prefix(8).map { String($0.seed) }.joined(separator: ", "))\n[\(steps.map(\.description).joined(separator: ", "))]\n  \(reason)")
    }

    /// Every buffer came a millisecond late or early, too little to be a break, and after a minute the
    /// microphone was seconds away from the apps it was recorded with.
    func testSmallDifferencesDoNotAddUp() async {
        for drift in [0.05, -0.05] {
            let problem = await Self.problem(after: [.drift(.microphone, drift), .wait(60)])
            XCTAssertNil(problem)
        }
    }

    /// AD-377: only the apps went on. Stopping, the lock and sleep end it the same way: the clock goes no further.
    func testMicrophoneThatStaysAwayIsALoss() async {
        for steps: [Step] in [[.wait(2), .stops(.microphone), .wait(10)],
                              [.wait(2), .stops(.microphone), .stops(.system), .wait(10)],
                              [.wait(2), .stops(.microphone), .wait(4), .resumes(.microphone), .wait(2), .stops(.microphone), .wait(4)],
                              [.wait(2), .stops(.microphone), .wait(10), .fails]] {
            let problem = await Self.problem(after: steps)
            XCTAssertNil(problem)
        }
    }

    // MARK: - One recording

    /// How far a sound may sit from when it was heard: the two tracks must stay together.
    private static let tolerance = 0.06
    private struct Source {
        var rate = 48_000.0, channels = 1, frames = 960
        var flows = true
        /// The time of its next buffer.
        var next = 0.0
        var level: Float
        var drift = 0.0
        /// The system's resampler makes audio about 2 dB quieter above ten times 16 kHz.
        var savedLevel: Float { rate > 160_000 ? level * 0.765 : level }
    }

    private static func problem(after steps: [Step]) async -> String? {
        let directory = TestScratch.directory.appendingPathComponent("glyvox.meeting.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do { return try await run(steps, in: directory) } catch { return "It ended with an error: \(error.localizedDescription)" }
    }

    private static func run(_ steps: [Step], in directory: URL) async throws -> String? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let clock = Locked(1_000.0)
        let failures = Locked<[String]>([])
        let session = try MeetingCaptureSession(directory: directory, microphone: true, now: { clock.value }, onStatus: { _ in },
                                                onFailure: { text in failures.withLock { $0.append(text) } })
        session.beginAccepting(microphoneChannel: nil)
        var sources: [MeetingTrack: Source] = [.microphone: Source(level: 0.2), .system: Source(level: 0.5)]
        var delivered: [MeetingTrack: [(start: Double, end: Double, level: Float, format: String)]] = [:]
        var now = 0.0, delay = 0.0, fellBehind = false
        func deliver(until end: Double) throws {
            while let (track, source) = sources.filter({ $0.value.flows && $0.value.next + Double($0.value.frames) / $0.value.rate <= end })
                .min(by: { $0.value.next < $1.value.next }) {
                let seconds = Double(source.frames) / source.rate
                clock.value = 1_000 + source.next + seconds + delay
                if failures.value.isEmpty {
                    session.receive(try buffer(source), track: track)
                    if failures.value.isEmpty { delivered[track, default: []].append((source.next, source.next + seconds, source.savedLevel, "\(source.rate) × \(source.channels)")) }
                }
                sources[track]!.next += seconds * (1 + source.drift)
            }
            clock.value = 1_000 + end
        }
        for step in steps {
            switch step {
            case .format(let track, let rate, let channels, let frames):
                sources[track]!.rate = rate; sources[track]!.channels = channels; sources[track]!.frames = frames
                sources[track]!.level = sources[track]!.level == 0.2 ? 0.3 : sources[track]!.level == 0.3 ? 0.2 : sources[track]!.level == 0.5 ? 0.6 : 0.5
            case .stops(let track): sources[track]!.flows = false
            case .resumes(let track):
                if !sources[track]!.flows { sources[track]!.flows = true; sources[track]!.next = now }
            case .jump(let track, let seconds): sources[track]!.next += seconds
            case .drift(let track, let seconds): sources[track]!.drift = seconds
            case .late(let seconds): delay = seconds
            case .fails: session.ended(CocoaError(.featureUnsupported))
            case .wait(let seconds): now += seconds; fellBehind = fellBehind || delay >= 5; try deliver(until: now)
            }
            // A failure is reported on the session's queue.
            if step == .fails { while failures.value.isEmpty { try await Task.sleep(for: .milliseconds(1)) } }
        }
        if failures.value.count > 1 { return "Told \(failures.value.count) times: \(failures.value)" }
        if let failure = failures.value.first, !steps.contains(.fails), !fellBehind { return "Ended by itself: \(failure)" }
        let heard = delivered.values.contains { !$0.isEmpty }
        let draft: MeetingDraft
        do { draft = try await session.stop(reason: failures.value.first) } catch MeetingError.noAudio where !heard { return nil }
        // Nothing arrives after the end.
        let folder = directory.appendingPathComponent("MeetingStaging/\(draft.id)")
        func samples(_ track: MeetingTrack) throws -> [Int16] {
            try Data(contentsOf: folder.appendingPathComponent(track.rawValue + ".pcm")).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        }
        let tracks = try Dictionary(uniqueKeysWithValues: MeetingTrack.allCases.map { ($0, try samples($0)) })
        session.receive(try buffer(sources[.microphone]!), track: .microphone)
        if try samples(.microphone) != tracks[.microphone] { return "Audio was added after the end" }

        // Where the recording stopped. After a failure only the other source shows it.
        let lastEnd = MeetingTrack.allCases.map { delivered[$0]?.map(\.end).max() ?? 0 }.max()!
        let quiet = failures.value.isEmpty ? now - lastEnd : 0
        let earliestStop = quiet >= 1.1 ? now : lastEnd, latestStop = quiet >= 0.9 ? now : lastEnd
        var longest = 0.0
        for track in MeetingTrack.allCases {
            let saved = tracks[track]!
            var end = 0.0
            // Buffers of one level that follow each other, as one piece.
            var pieces: [(start: Double, end: Double, level: Float, format: String, absent: Double)] = []
            for piece in delivered[track] ?? [] {
                if let last = pieces.last, last.level == piece.level, abs(piece.start - last.end) < 0.02 {
                    pieces[pieces.count - 1].end = piece.end
                    // The resampler ends in one format and begins in another.
                    pieces[pieces.count - 1].absent += max(0, piece.start - last.end) + (piece.format == last.format ? 0 : 0.003)
                    pieces[pieces.count - 1].format = piece.format
                } else { pieces.append((piece.start, piece.end, piece.level, piece.format, 0)) }
            }
            for piece in pieces {
                if piece.start - end > 0.3, !draft.interruptions.contains(where: { $0.contains("gap") && $0.contains(track.displayName) }) {
                    return "\(track) misses \(piece.start - end) s and nothing says so: \(draft.interruptions)"
                }
                // Audio may sit a little beside its time, and an overlap belongs to what came first.
                let from = Int((max(piece.start, end) + Self.tolerance) * 16_000), to = Int((piece.end - Self.tolerance) * 16_000)
                if to > from {
                    guard to <= saved.count else { return "\(track) ends at \(Double(saved.count) / 16_000) s of \(piece.end) s" }
                    let wrong = saved[from..<to].filter { abs(Float($0) / 32_767 - piece.level) > 0.05 }.count
                    // Time without audio stays empty, and the resampler blurs both sides of it a little.
                    if Double(wrong) > piece.absent * 16_000 * 1.25 { return "\(track) lost \(wrong) samples between \(piece.start) and \(piece.end) s" }
                }
                end = max(end, piece.end)
            }
            if abs(Double(saved.count) / 16_000 - end) > Self.tolerance { return "\(track) is \(Double(saved.count) / 16_000) s long, not \(end) s" }
            longest = max(longest, end)
            // What is missing is told, and nothing else (AD-377). Close calls may go either way.
            var least = 0.0, most = 0.0, last = 0.0
            for piece in pieces {
                let missing = piece.start - last, shortest = last == 0 ? 5.0 : 1
                if track == .system, last == 0 { last = piece.end; continue } // It may have had nothing to play.
                if missing >= shortest + 0.1 { least += missing - 0.1 }
                if missing >= shortest - 0.1 { most += missing + 0.1 }
                last = max(last, piece.end)
            }
            let isGone = track == .microphone || end > 0
            for (isUntilEnd, least, most) in [(false, least, most), (true, isGone ? earliestStop - end - 0.1 : 0, isGone ? latestStop - end + 0.1 : 0)] {
                let loss = (draft.losses ?? []).first { $0.track == track && $0.isUntilEnd == isUntilEnd }
                if least >= 3, loss == nil { return "\(track) misses \(least) s and nobody is told (\(isUntilEnd))" }
                if most < 3, let loss { return "\(track) misses \(most) s, but \(loss) is told" }
                if isUntilEnd, let loss, abs(loss.start - end) > 0.1 { return "\(track) is gone from \(end) s, not \(loss.start) s" }
            }
        }
        let history = try HistoryStore(directory: directory.appendingPathComponent("History", isDirectory: true))
        let asset = try MeetingAudioStore.recover(draft, directory: directory, history: history, interrupted: false)
        if abs(asset.duration - longest) > Self.tolerance { return "Saved \(asset.duration) of \(longest) s" }
        if !draft.interruptions.isEmpty, asset.captureIssue == nil { return "The saved recording says nothing about \(draft.interruptions)" }
        return nil
    }

    private static func buffer(_ source: Source) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AudioRecorder.captureFormat(sampleRate: source.rate, channelCount: AVAudioChannelCount(source.channels)))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(source.frames)))
        pcm.frameLength = AVAudioFrameCount(source.frames)
        for channel in 0..<source.channels { pcm.floatChannelData![channel].initialize(repeating: source.level, count: source.frames) }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(source.rate)),
                                        presentationTimeStamp: CMTime(seconds: 1_000 + source.next, preferredTimescale: 1_000_000_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
            refcon: nil, formatDescription: format.formatDescription, sampleCount: source.frames, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
        let buffer = try XCTUnwrap(sample)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList), noErr)
        return buffer
    }

    // MARK: - Random recordings

    private static func steps(seed: UInt64) -> [Step] {
        var random = SequenceGenerator(seed: seed)
        func pick<T>(_ choices: [T]) -> T { choices[Int(random.next() % UInt64(choices.count))] }
        var steps: [Step] = []
        for _ in 0..<(3 + random.next() % 9) {
            let track = pick([MeetingTrack.microphone, .microphone, .system])
            switch random.next() % 20 {
            case 0..<7:
                steps.append(.format(track, rate: pick([8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 192_000]),
                                     channels: pick([1, 1, 2, 4]), frames: pick([128, 160, 441, 480, 512, 960, 1_024, 4_096])))
            case 7..<10: steps.append(.stops(track))
            case 10..<14: steps.append(.resumes(track))
            case 14..<17: steps.append(.jump(track, pick([-0.01, 0.01, 0.03, 0.2, 0.5, 2])))
            case 17: steps.append(.drift(track, pick([0, 0.05, -0.05])))
            case 18: steps.append(.late(pick([0, 0.5, 4, 6])))
            default: steps.append(pick([.fails, .wait(1)]))
            }
            if random.next() % 3 > 0 { steps.append(.wait(pick([0.02, 0.3, 1, 2]))) }
        }
        return steps + [.wait(0.5)]
    }
}
#endif
