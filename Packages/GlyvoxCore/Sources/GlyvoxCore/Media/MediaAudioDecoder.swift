import AVFoundation
import Foundation

public enum MediaAudioDecoder {
    public struct Decoded: Sendable, Equatable {
        /// Seconds of sound in the managed copy.
        public var duration: Double
        /// What the file states to hold and lacks, in seconds of that copy (AD-397).
        public var missing: [TranscriptGap] = []
    }
    /// Decode one selected audio track through AVFoundation. Bounded PCM buffers; no audio output device.
    public static func normalize(_ source: URL, to destination: URL) async throws -> Decoded {
        // `copyNextSampleBuffer` blocks until AVFoundation has decoded more, and AVFoundation decodes on
        // the threads Swift tasks share. Waiting on those can leave it none, for good (AD-332).
        try await withTaskExecutorPreference(BlockingWorkQueue(label: "com.ixchen.glyvox.media-decode")) {
            try await decode(source, to: destination)
        }
    }
    private static func decode(_ source: URL, to destination: URL) async throws -> Decoded {
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        let stated = StatedLength.read(source)
        if !stated.parts.isEmpty {
            // When no part can be read, the file is read like any other.
            do { return try joined(source, stated, to: destination) } catch MediaError.invalidAudio {}
        }
        // Without this key a file that does not state its length gets one guessed from its first moments:
        // an ordinary 80-minute MP3 was refused as over two hours (AD-397). It reads the file once.
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration: Double
        do {
            // Cancelling the task alone would wait for the end of the file.
            duration = try await withTaskCancellationHandler { try await asset.load(.duration).seconds } onCancel: { asset.cancelLoading() }
        } catch {
            try Task.checkCancellation()
            // AVFoundation only says that it cannot open the file.
            throw MediaError.invalidAudio
        }
        try Task.checkCancellation()
        guard duration.isFinite, duration > 0 else { throw MediaError.invalidAudio }
        guard duration <= MediaConfiguration.maximumDuration else { throw MediaError.tooLong }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw MediaError.invalidAudio }
        // A multi-track video needs an explicit track choice, not a silent arbitrary mix.
        guard tracks.count == 1 else { throw MediaError.multipleTracks }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaError.invalidAudio }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.invalidAudio }
        do {
            let duration = try write(to: destination) {
                guard let sample = output.copyNextSampleBuffer() else {
                    guard reader.status == .completed else { throw reader.error ?? MediaError.invalidAudio }
                    return nil
                }
                guard let block = CMSampleBufferGetDataBuffer(sample) else { throw MediaError.invalidAudio }
                let count = CMSampleBufferGetNumSamples(sample)
                guard count > 0, count <= 1_048_576 else { throw MediaError.invalidAudio }
                var samples = [Float](repeating: 0, count: count)
                guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: &samples) == noErr else { throw MediaError.invalidAudio }
                return samples
            }
            let lost = StatedLength.shortfall(of: stated.secondsWhenCut, after: duration)
            return .init(duration: duration, missing: lost.map { [.init(start: duration, end: duration + $0)] } ?? [])
        } catch {
            reader.cancelReading()
            // An MP4 cut off by an unfinished download still lists the missing part. AVFoundation says "Invalid sample cursor".
            if (error as? AVError)?.code == .invalidSampleCursor { throw MediaError.incomplete }
            throw error
        }
    }

    /// Several MP3 files joined into one. The system stops after the length that the first one states,
    /// so each is decoded as the file it was, whatever its rate and channels (AD-397). Where one cannot be
    /// read, silence as long as it states keeps the times of the rest, and the place is reported.
    private static func joined(_ source: URL, _ stated: StatedLength, to destination: URL) throws -> Decoded {
        var waiting = stated.parts[...], part: MP3Part?, length: Double?
        var written = 0, decoded = 0, silence = 0, held: [Float]?, missing: [TranscriptGap] = []
        func note() {
            if silence > 0 { missing.append(.init(start: Double(written) / 16_000, end: Double(written + silence) / 16_000)) }
        }
        let duration = try write(to: destination) {
            while true {
                try Task.checkCancellation()
                if let samples = held {
                    let count = min(silence, 16_384)
                    guard count > 0 else {
                        held = nil
                        written += samples.count; decoded += samples.count
                        return samples
                    }
                    silence -= count; written += count
                    return Array(repeating: 0, count: count)
                }
                do { held = try part?.next() } catch MediaError.invalidAudio { held = nil }
                if held != nil { note(); continue }
                // The part is over, or nothing more of it can be read.
                if let lost = StatedLength.shortfall(of: length, after: Double(decoded) / 16_000) { silence += Int(lost * 16_000) }
                guard let next = waiting.popFirst() else { note(); return nil }
                length = next.seconds; decoded = 0
                do { part = try MP3Part(source, next.range) } catch MediaError.invalidAudio { part = nil }
            }
        }
        return .init(duration: duration, missing: missing)
    }

    /// Writes 16 kHz mono samples until `next` has no more, and returns their seconds.
    private static func write(to destination: URL, next: () throws -> [Float]?) throws -> Double {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let file = try AVAudioFile(forWriting: destination, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        var frames: Int64 = 0
        while let samples = try next() {
            try Task.checkCancellation()
            guard samples.allSatisfy(\.isFinite),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let pointer = buffer.floatChannelData?[0] else { throw MediaError.invalidAudio }
            pointer.update(from: samples, count: samples.count)
            buffer.frameLength = AVAudioFrameCount(samples.count)
            frames += Int64(samples.count)
            guard Double(frames) / 16_000 <= MediaConfiguration.maximumDuration else { throw MediaError.tooLong }
            try file.write(from: buffer)
        }
        try Task.checkCancellation()
        guard frames > 0 else { throw MediaError.invalidAudio }
        return Double(frames) / 16_000
    }
}

/// One MP3 file inside another, read in place.
private final class MP3Part {
    private let handle: FileHandle
    private let range: Range<UInt64>
    private var source: AudioFileID?
    private var file: ExtAudioFileRef?
    private var channels = 1
    private var samples: [Float] = []

    init(_ url: URL, _ range: Range<UInt64>) throws {
        handle = try FileHandle(forReadingFrom: url)
        self.range = range
        // Both callbacks run inside the calls below, while this object is alive.
        let this = Unmanaged.passUnretained(self).toOpaque()
        guard AudioFileOpenWithCallbacks(this, { this, position, count, buffer, actual in
            Unmanaged<MP3Part>.fromOpaque(this).takeUnretainedValue().read(at: position, count, into: buffer, actual)
        }, nil, { this in
            Int64(clamping: Unmanaged<MP3Part>.fromOpaque(this).takeUnretainedValue().range.count)
        }, nil, kAudioFileMP3Type, &source) == noErr, let source,
              ExtAudioFileWrapAudioFileID(source, false, &file) == noErr, let file else { throw MediaError.invalidAudio }
        var format = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &format) == noErr,
              (1...2).contains(format.mChannelsPerFrame) else { throw MediaError.invalidAudio }
        let bytes = format.mChannelsPerFrame * 4
        var client = AudioStreamBasicDescription(mSampleRate: 16_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: bytes, mFramesPerPacket: 1,
            mBytesPerFrame: bytes, mChannelsPerFrame: format.mChannelsPerFrame, mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size, &client) == noErr else { throw MediaError.invalidAudio }
        channels = Int(format.mChannelsPerFrame)
        samples = Array(repeating: 0, count: 16_384 * channels)
    }
    deinit {
        if let file { ExtAudioFileDispose(file) }
        if let source { AudioFileClose(source) }
        try? handle.close()
    }

    private func read(at position: Int64, _ count: UInt32, into buffer: UnsafeMutableRawPointer, _ actual: UnsafeMutablePointer<UInt32>) -> OSStatus {
        actual.pointee = 0
        guard let position = UInt64(exactly: position) else { return kAudioFilePositionError }
        let length = range.upperBound - range.lowerBound
        guard position < length else { return noErr }
        do {
            try handle.seek(toOffset: range.lowerBound + position)
            let data = try handle.read(upToCount: Int(min(UInt64(count), length - position))) ?? Data()
            data.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer, count: Int(count)))
            actual.pointee = UInt32(data.count)
            return noErr
        } catch { return kAudioFileUnspecifiedError }
    }

    /// The next piece as one channel, or nil at the end.
    func next() throws -> [Float]? {
        guard let file else { return nil }
        var frames = UInt32(samples.count / channels)
        let status = samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: UInt32(channels),
                mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            return ExtAudioFileRead(file, &frames, &list)
        }
        guard status == noErr else { throw MediaError.invalidAudio }
        guard frames > 0 else { return nil }
        guard samples[..<(Int(frames) * channels)].allSatisfy(\.isFinite) else { throw MediaError.invalidAudio }
        guard channels == 2 else { return Array(samples[..<Int(frames)]) }
        // As AVFoundation mixes every other file, so a joined one is not quieter.
        let gain = Float(0.5).squareRoot()
        return (0..<Int(frames)).map { index -> Float in (samples[index * 2] + samples[index * 2 + 1]) * gain }
    }
}

/// Runs one task on a thread of its own, outside the few that Swift tasks share, so it may wait for
/// other threads. It stays the same task: its cancellation and errors work as before.
final class BlockingWorkQueue: TaskExecutor {
    private let queue: DispatchQueue
    init(label: String) { queue = DispatchQueue(label: label) }
    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { [self] in job.runSynchronously(on: asUnownedTaskExecutor()) }
    }
}

/// A bounded read that preserves absolute positions across app restarts.
public enum MediaAudioWindow {
    public static func read(_ url: URL, from seconds: Double, maximumSeconds: Double = 25) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate == 16_000, (1...2).contains(file.processingFormat.channelCount),
              seconds.isFinite, seconds >= 0, maximumSeconds > 0 else { throw MediaError.invalidAudio }
        file.framePosition = min(file.length, AVAudioFramePosition((seconds * 16_000).rounded()))
        let count = min(Int64((maximumSeconds * 16_000).rounded()), file.length - file.framePosition)
        guard count > 0 else { return [] }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { throw MediaError.invalidAudio }
        try file.read(into: buffer)
        guard let pointer = buffer.floatChannelData?[0] else { throw MediaError.invalidAudio }
        let frameCount = Int(buffer.frameLength)
        if file.processingFormat.channelCount == 2, let other = buffer.floatChannelData?[1] {
            return (0..<frameCount).map { (pointer[$0] + other[$0]) * 0.5 }
        }
        return Array(UnsafeBufferPointer(start: pointer, count: frameCount))
    }
}
