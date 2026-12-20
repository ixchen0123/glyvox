#if os(macOS)
import XCTest
@testable import GlyvoxCore

/// AD-211: how long a dictation waits when a batch is decoding with a real model.
/// Opt-in, with an isolated model root and a speech file of a minute or more:
/// `GLYVOX_E2E_MODEL_ROOT`, `GLYVOX_QUEUE_LATENCY_WAV` and
/// `GLYVOX_QUEUE_LATENCY_PAIRS` ("<batch>><dictation>,…" of `kind[:model]`).
/// The recorder and desktop are fakes: no microphone, paste or sound.
@MainActor
final class QueueYieldLatencyTests: XCTestCase {
    func testDictationDuringABatch() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["GLYVOX_QUEUE_LATENCY_WAV"], let pairs = env["GLYVOX_QUEUE_LATENCY_PAIRS"],
              env["GLYVOX_E2E_MODEL_ROOT"]?.hasPrefix("/") == true else {
            throw XCTSkip("Requires an isolated model root and a speech fixture")
        }
        for pair in pairs.split(separator: ",") {
            let names = pair.split(separator: ">").map(String.init)
            let batch = try Self.config(names[0]), dictation = try Self.config(names[1])
            try await measure(file: URL(fileURLWithPath: file), batch: batch, dictation: dictation, label: String(pair))
        }
    }

    private static func config(_ name: String) throws -> ASRConfig {
        let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
        let kind = try XCTUnwrap(ASRProviderKind(rawValue: parts[0]), name)
        return parts.count == 2 ? ASRConfig(kind: kind, model: parts[1]) : ASRConfig(kind: kind)
    }

    private func measure(file: URL, batch: ASRConfig, dictation: ASRConfig, label: String) async throws {
        let status = EngineStatus()
        let factory = EngineFactory(status: status, credentialReader: { _ in XCTFail("Read a credential"); return nil })
        let f = try LatencyFixture(destination: .script, factory: factory, asr: dictation)
        defer { f.close() }
        let bytes = [UInt8](try Data(contentsOf: file).dropFirst(44).prefix(3 * 32_000))
        f.recorder.recorded = stride(from: 0, to: bytes.count - 1, by: 2).map {
            Float(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)) / 32_768
        }

        // Without a batch: a loaded model, then one that has to load.
        try await factory.prepare(dictation)
        _ = try await press(f)
        let loaded = try await press(f)
        await factory.unloadAll()
        let cold = try await press(f)
        print("QUEUE_LATENCY \(label) idle-loaded \(loaded) idle-cold \(cold)")

        let history = try HistoryStore(directory: f.directory)
        defer { try? history.close() }
        let pipeline = f.pipeline
        let runner = MediaJobRunner(history: history, directory: f.directory, factory: factory)
        let queue = TranscriptionQueue(history: history, directory: f.directory, runner: runner,
            resolve: { _ in
                MediaRequest(configuration: MediaConfiguration(identifySpeakers: false),
                             dictation: pipeline.mediaDictation(refine: false, speechModel: ProfileSpeechModel(config: batch)))
            }, allowed: { pipeline.allowsQueuedMedia }, resumeDelay: .milliseconds(50))
        queue.start()
        try queue.prepareInputsDirectory()
        // Moments within a window's decode, from just started to well under way.
        for delay in [100, 300, 600, 1000, 1500, 2500] {
            if queue.remainingCount == 0 {
                let staged = UUID().uuidString + ".wav"
                try FileManager.default.copyItem(at: file, to: queue.inputsDirectory.appendingPathComponent(staged))
                _ = try queue.submit([.staged(staged, name: "Long.wav")], options: .init(profileID: RefinementProfile.cleanID))
            }
            let deadline = Date().addingTimeInterval(60)
            // Plain text reports no progress, so wait for the file's own stage and a loaded model.
            while !(queue.activity != nil && runner.document?.stage == .transcribing && status.state(for: batch.engineID) == .ready), Date() < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            try await Task.sleep(for: .milliseconds(delay))
            let wasDecoding = queue.activity != nil && runner.document?.stage == .transcribing
            let result = try await press(f) { queue.activity == nil }
            print("QUEUE_LATENCY \(label) press-after-\(delay)ms decoding=\(wasDecoding) \(result)")
        }
        await queue.suspendWork()
        await factory.unloadAll()
    }

    /// One dictation of three seconds of speech, released as soon as it records.
    private func press(_ f: LatencyFixture, yielded: @escaping @MainActor () -> Bool = { true }) async throws -> String {
        let pressed = ContinuousClock.now
        let yield = Task { @MainActor in
            while !yielded() { try await Task.sleep(for: .milliseconds(1)) }
            return Self.ms(pressed.duration(to: .now))
        }
        let start = try await f.measureStart(timeoutSeconds: 120)
        let stopped = ContinuousClock.now
        f.pipeline.stopAndProcess()
        while f.pipeline.isBusy || f.pipeline.isFinishingDelivery { try await Task.sleep(for: .milliseconds(1)) }
        let done = Self.ms(stopped.duration(to: .now))
        let words = f.pipeline.lastOutcome?.final.count ?? 0
        return "capture=\(start.pressToCaptureMs) recording=\(start.pressToRecordingMs) batchStopped=\(try await yield.value) releaseToText=\(done) characters=\(words)"
    }

    private static func ms(_ d: Duration) -> Int { Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }
}
#endif
