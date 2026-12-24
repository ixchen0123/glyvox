import Foundation
import Synchronization

/// A long recording of the microphone alone, as on iPhone, written to a draft while it runs (AD-317).
/// The first write that fails ends it: `onFailure` is called once with this recording's ID, later
/// audio is dropped, and what reached the disk before it can still be saved.
///
/// Unchecked: `writer`, `written` and `ended` are touched only on `queue`.
public final class MicrophoneRecording: @unchecked Sendable {
    /// Room for about 40 minutes beside the reserve. A longer recording stops when the space runs out.
    static let spaceToStart: Int64 = 500_000_000

    public let id: String
    private let directory: URL
    private let disk: RecordingDisk
    private let limit: Double
    private let writer: MeetingAudioWriter
    private let onFailure: @Sendable (String, any Error) -> Void
    private let now: @Sendable () -> TimeInterval
    private let queue = DispatchQueue(label: "glyvox.microphone-recording")
    private let state: Mutex<State>
    private var written = 0
    private var ended = false

    private struct State: Sendable {
        var lastAudio: TimeInterval
        var failure: (any Error)?
    }

    public convenience init(directory: URL, onFailure: @escaping @Sendable (String, any Error) -> Void) throws {
        try self.init(directory: directory, disk: RecordingDisk(), onFailure: onFailure)
    }

    init(directory: URL, disk: RecordingDisk, limit: Double = MediaConfiguration.maximumDuration,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         onFailure: @escaping @Sendable (String, any Error) -> Void) throws {
        if let free = try disk.available(directory), free < Self.spaceToStart {
            throw MeetingError.diskSpaceToStart(Self.spaceToStart)
        }
        writer = try MeetingAudioWriter(directory: directory, microphone: true, appAudio: false, disk: disk)
        id = writer.id
        self.directory = directory
        self.disk = disk
        self.limit = limit
        self.now = now
        self.onFailure = onFailure
        state = Mutex(State(lastAudio: now()))
    }

    /// How long the open microphone has delivered nothing.
    public var secondsWithoutAudio: TimeInterval { now() - state.withLock { $0.lastAudio } }
    /// Why writing ended early. The last sound can still fail after the person pressed Stop.
    public var failure: (any Error)? { state.withLock { $0.failure } }

    /// Called on the audio thread; the disk is touched only on `queue`.
    public func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let time = now()
        state.withLock { $0.lastAudio = time }
        queue.async { [self] in
            guard !ended else { return }
            do {
                try writer.append(samples, track: .microphone, at: Double(written) / Double(MeetingAudioWriter.sampleRate))
                written += samples.count
                if writer.end(of: .microphone) >= limit { throw MediaError.tooLong }
            } catch {
                ended = true
                let failure = MeetingAudioStore.explained(error, at: directory, disk: disk)
                state.withLock { $0.failure = failure }
                onFailure(id, failure)
            }
        }
    }

    /// Saves everything that reached the disk as a normal recording. `MeetingError.noAudio` means nothing
    /// did, and nothing is left behind. After any other error the draft stays for `MeetingAudioStore.recover`.
    /// `reason` is kept with the recording. It receives `failure`, which is final only once writing ended.
    public func save(to history: HistoryStore, reason: @escaping @Sendable ((any Error)?) -> String? = { _ in nil }) async throws -> RecordingAsset {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                ended = true
                continuation.resume(with: Result { try finish(in: history, reason: reason(failure)) })
            }
        }
    }

    /// Drops a recording whose microphone never opened. Audio that arrived anyway stays recoverable.
    public func discard() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                ended = true
                _ = try? writer.finish()
                _ = try? MeetingAudioStore.discardEmpty(id: id, directory: directory)
                continuation.resume()
            }
        }
    }

    private func finish(in history: HistoryStore, reason: String?) throws -> RecordingAsset {
        // A full disk can refuse the last note or flush, but the audio is already in the track file,
        // whose length alone decides what is saved.
        _ = try? writer.finish(reason: reason)
        do {
            return try MeetingAudioStore.recover(writer.draft, directory: directory, history: history, interrupted: false, disk: disk)
        } catch MeetingError.noAudio {
            _ = try? MeetingAudioStore.discardEmpty(id: id, directory: directory)
            throw MeetingError.noAudio
        } catch {
            throw MeetingAudioStore.explained(error, at: directory, disk: disk)
        }
    }
}
