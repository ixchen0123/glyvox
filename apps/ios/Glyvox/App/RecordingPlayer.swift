import AVFAudio
import CoreTransferable
import Foundation
import GlyvoxCore
import Observation
import UniformTypeIdentifiers

/// Plays the recording behind a transcript (AD-320). The microphone comes first: nothing plays
/// while it is open, and whatever opens it calls `stop()` before.
@MainActor
@Observable
final class RecordingPlayer {
    let playback: RecordingPlayback
    /// Why the last tap on Play did nothing.
    private(set) var issue: String?
    /// Set by the container.
    @ObservationIgnored var microphoneInUse: () -> Bool = { false }

    @ObservationIgnored private var file: URL?
    @ObservationIgnored private let notifications: NotificationCenter
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    /// Tests and screenshots pass a silent transport; nothing makes a sound then.
    init(notifications: NotificationCenter = .default,
         makeTransport: @escaping (URL) throws -> any RecordingPlaybackTransport = { try RecordingTransport(url: $0) }) {
        self.notifications = notifications
        playback = RecordingPlayback(makePlayer: makeTransport)
        observers = [
            notifications.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                // A call, Siri or an alarm. Playing goes on only when the person asks.
                guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
                MainActor.assumeIsolated { self?.pause() }
            },
            notifications.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                // Headphones came off: the recording must not go on over the speaker.
                guard note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                        == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                MainActor.assumeIsolated { self?.pause() }
            },
        ]
    }

    isolated deinit {
        observers.forEach(notifications.removeObserver)
    }

    func toggle(id: String, url: URL) {
        issue = nil
        let isPlaying = playback.recordingID == id && playback.isPlaying
        guard isPlaying || !microphoneInUse() else {
            issue = PhoneFailure.playbackWaits
            return
        }
        file = url
        do { try playback.toggle(id: id, url: url) } catch { issue = PhoneFailure.playback(error) }
    }

    /// Keeps the position, so Play goes on from there.
    func pause() {
        guard playback.isPlaying, let id = playback.recordingID, let file else { return }
        try? playback.toggle(id: id, url: file)
    }

    /// With an ID, only while that recording plays or is paused; another one goes on.
    func stop(_ recordingID: String? = nil) {
        guard recordingID == nil || recordingID == playback.recordingID else { return }
        issue = nil
        file = nil
        playback.stop()
    }
}

/// The real player. iOS pauses it by itself for a call; `isPlaying` stays true until the end of the
/// recording or until `RecordingPlayer` pauses it, so a call never counts as the end.
@MainActor
private final class RecordingTransport: NSObject, RecordingPlaybackTransport, AVAudioPlayerDelegate {
    private let player: AVAudioPlayer
    private(set) var isPlaying = false

    init(url: URL) throws {
        player = try AVAudioPlayer(contentsOf: url)
        super.init()
        player.delegate = self
    }

    var duration: TimeInterval { player.duration }
    var currentTime: TimeInterval {
        get { player.currentTime }
        set { player.currentTime = newValue }
    }

    func play() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        } catch { return false }
        isPlaying = player.play()
        return isPlaying
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func stop() {
        player.stop()
        isPlaying = false
        // Music that stopped for the recording can go on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in isPlaying = false }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        Task { @MainActor in isPlaying = false }
    }
}

/// The stored WAV under its transcript's name. Whoever receives it gets a copy, never Glyvox's own file.
struct RecordingFile: Transferable {
    let url: URL
    let title: String

    var name: String {
        let name = title.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.newlines)).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? "Glyvox" : name) + ".wav"
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .wav) { SentTransferredFile($0.url) }
            .suggestedFileName { $0.name }
    }
}
