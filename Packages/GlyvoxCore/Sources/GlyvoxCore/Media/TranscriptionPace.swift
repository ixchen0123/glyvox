import Foundation

/// Recent speed of one transcription, for the time left. Both values count
/// seconds: of audio decoded, and of time spent on it.
struct TranscriptionPace {
    /// Longer than for a download: one window of a slow model takes several seconds.
    static let windowSeconds = 60.0
    /// Less than this says too little about the speed: a model's first window can take
    /// several times as long as the next ones, and after three seconds it said 5 minutes for 3.
    static let minimumSeconds = 6.0

    private var samples: [(time: Double, decoded: Double)] = []

    /// Decoding starts. Before the first result this moves the start, so loading the
    /// model is not counted; afterwards it is only the next section, or a second decode.
    mutating func begin(at decoded: Double, now: Double) {
        if samples.count < 2, decoded >= samples.last?.decoded ?? 0 { samples = [(now, decoded)] }
    }

    /// Audio that took no decoding, such as a silent section, is not speed.
    mutating func skip(to decoded: Double, now: Double) {
        if let last = samples.last, decoded - last.decoded < 0.5 { return }
        samples = [(now, decoded)]
    }

    /// Without a `begin`, the first result is the start.
    mutating func add(_ decoded: Double, at now: Double) {
        if let last = samples.last, decoded <= last.decoded { return }
        samples.append((now, decoded))
        // One sample from before the window keeps the average over the whole window.
        while samples.count > 2, now - samples[1].time >= Self.windowSeconds { samples.removeFirst() }
    }

    /// Nil until the speed has been measured.
    func secondsRemaining(of total: Double) -> Double? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= Self.minimumSeconds,
              last.decoded > first.decoded, total >= last.decoded else { return nil }
        return (total - last.decoded) * (last.time - first.time) / (last.decoded - first.decoded)
    }
}
