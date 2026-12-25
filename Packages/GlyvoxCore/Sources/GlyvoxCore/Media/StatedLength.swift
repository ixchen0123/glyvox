import Foundation

/// What an audio file states about its own size (AD-397). AVFoundation ends a cut-off MP3, WAV or
/// FLAC file like a whole one, and an MP3 made of several after the first. Only sizes the file states
/// count: a whole variable-bitrate file can look twice as long when its length is estimated. Every
/// number here comes from the file, so none may overflow or be trusted as an offset.
struct StatedLength: Equatable {
    /// The whole length, when the file is shorter than it says. nil when it is whole or states nothing.
    var secondsWhenCut: Double?
    /// The MP3 files in one made of several. Empty for every other file.
    var parts: [Part] = []

    struct Part: Equatable {
        var range: Range<UInt64>
        /// nil when it states no length.
        var seconds: Double?
    }

    /// Encoders pad and trim, and some count their own header. A real cut loses more.
    static let toleranceSeconds = 1.0
    /// Recorders that cannot go back to fill in a size leave a number near 2 or 4 GB.
    private static let placeholder: UInt64 = 0x7FFF_0000

    static func read(_ url: URL) -> Self {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .init() }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return .init() }
        let file = Bytes(handle: handle, size: size)
        if file.text(at: 0, 4) == "RIFF", file.text(at: 8, 4) == "WAVE" { return wav(file) }
        if let flac = flac(file) { return flac }
        return mp3(file)
    }

    /// How many seconds `decoded` falls short of a stated length, or nil when that means nothing.
    static func shortfall(of stated: Double?, after decoded: Double) -> Double? {
        guard let stated, stated.isFinite, stated - decoded >= toleranceSeconds else { return nil }
        return stated - decoded
    }

    // MARK: - WAV

    private static func wav(_ file: Bytes) -> Self {
        var offset: UInt64 = 12, bytesPerSecond: UInt64?
        for _ in 0..<256 {
            guard let name = file.text(at: offset, 4), let stated = file.little(at: offset + 4, 4) else { break }
            let start = offset + 8
            if name == "fmt " {
                guard let channels = file.little(at: start + 2, 2), let rate = file.little(at: start + 4, 4),
                      let perSecond = file.little(at: start + 8, 4), let block = file.little(at: start + 12, 2),
                      let bits = file.little(at: start + 14, 2),
                      // Compressed sound has no fixed number of bytes in a second.
                      perSecond > 0, block * rate == perSecond, channels * bits == block * 8 else { return .init() }
                bytesPerSecond = perSecond
            } else if name == "data" {
                guard let bytesPerSecond, stated > 0, stated < placeholder, stated > file.size - min(start, file.size) else { return .init() }
                return .init(secondsWhenCut: Double(stated) / Double(bytesPerSecond))
            }
            // Both are at most 32 bits, and each step has to stay inside the file.
            offset = start + stated + stated % 2
            guard offset < file.size else { break }
        }
        return .init()
    }

    // MARK: - FLAC

    private static func flac(_ file: Bytes) -> Self? {
        guard let start = file.afterTags(from: 0), file.text(at: start, 4) == "fLaC" else { return nil }
        // STREAMINFO always comes first: 20 bits of rate, 3 of channels, 5 of sample size, 36 of samples.
        guard let type = file.big(at: start + 4, 1), type & 0x7F == 0, let packed = file.big(at: start + 18, 8) else { return .init() }
        let rate = packed >> 44, channels = (packed >> 41 & 7) + 1, bits = (packed >> 36 & 31) + 1, samples = packed & 0xF_FFFF_FFFF
        // Zero samples mean unknown. An encoder fed by a pipe can pass on the pipe's placeholder.
        guard rate > 0, samples > 0, samples * channels * bits / 8 < placeholder else { return .init() }
        // FLAC states no number of bytes, so `shortfall` compares the sound alone.
        return .init(secondsWhenCut: Double(samples) / Double(rate))
    }

    // MARK: - MP3

    private static func mp3(_ file: Bytes) -> Self {
        var parts: [Part] = [], secondsWhenCut: Double?, next = file.firstFrame(from: 0)
        while let first = next {
            var end = file.size
            next = nil
            // Without a header of its own, a part lasts to the end of the file.
            let stated = parts.count < 1000 ? stated(by: first.header, at: first.offset, in: file) : nil
            if let stated {
                if stated.bytes > file.size - first.offset { secondsWhenCut = stated.seconds }
                else {
                    end = first.offset + stated.bytes
                    // Titles, lyrics and pictures between or after the parts are no audio. A damaged part
                    // can hide where the one after it begins, and only a header is proof enough there.
                    next = file.firstFrame(from: end) ?? firstStated(from: end, in: file)
                }
            }
            parts.append(.init(range: first.offset..<end, seconds: stated?.seconds))
        }
        guard parts.count > 1 else { return .init(secondsWhenCut: secondsWhenCut) }
        return .init(parts: parts)
    }

    private static func firstStated(from start: UInt64, in file: Bytes) -> (offset: UInt64, header: FrameHeader)? {
        var start = start
        while start < file.size, let window = file.block(at: start, Int(min(1 << 20, file.size - start))) {
            for index in window.indices.dropLast(3) where window[index] == 0xFF {
                guard let header = FrameHeader(window[index..<index + 4]), stated(by: header, at: start + UInt64(index), in: file) != nil else { continue }
                return (start + UInt64(index), header)
            }
            // The last three bytes can begin a frame that goes on in the next piece.
            guard window.count > 3 else { return nil }
            start += UInt64(window.count - 3)
            guard file.size - start > 3 else { return nil }
        }
        return nil
    }

    /// The size in the Xing or Info header that encoders put in place of the first frame.
    fileprivate static func stated(by header: FrameHeader, at offset: UInt64, in file: Bytes) -> (bytes: UInt64, seconds: Double)? {
        guard let tag = file.block(at: offset + header.infoOffset, 16),
              ["Xing", "Info"].contains(String(decoding: tag.prefix(4), as: UTF8.self)) else { return nil }
        func number(_ index: Int) -> UInt64 { tag[index..<index + 4].reduce(0) { $0 << 8 | UInt64($1) } }
        // The number of frames comes first, then the number of bytes from this frame on.
        guard number(4) & 3 == 3 else { return nil }
        let bytes = number(12), seconds = Double(number(8)) * Double(header.samples) / Double(header.rate)
        // Two numbers that no MP3 bitrate connects say nothing.
        guard bytes > UInt64(header.length), bytes < placeholder, seconds > 0, (500...45_000).contains(Double(bytes) / seconds) else { return nil }
        return (bytes, seconds)
    }

    /// The first four bytes of a Layer III frame.
    struct FrameHeader {
        let rate: Int, samples: Int, length: Int, infoOffset: UInt64
        private let kind: UInt32

        init?(_ bytes: some Collection<UInt8>) {
            guard bytes.count == 4 else { return nil }
            let value = bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let version = Int(value >> 19 & 3), bitrate = Int(value >> 12 & 15), rateIndex = Int(value >> 10 & 3)
            // 11 set bits, Layer III, and none of the reserved values.
            guard value >> 21 == 0x7FF, value >> 17 & 3 == 1, version != 1, (1...14).contains(bitrate), rateIndex < 3 else { return nil }
            let newest = version == 3, mono = value >> 6 & 3 == 3
            rate = [44_100, 48_000, 32_000][rateIndex] >> (newest ? 0 : version == 2 ? 1 : 2)
            let kilobits = newest ? [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
                : [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
            samples = newest ? 1152 : 576
            length = samples / 8 * kilobits[bitrate - 1] * 1000 / rate + Int(value >> 9 & 1)
            infoOffset = newest ? (mono ? 21 : 36) : (mono ? 13 : 21)
            kind = value & 0xFFFE_0C00
        }
        /// Frames of one stream share their version, layer and rate.
        func continues(_ other: Self) -> Bool { kind == other.kind }
    }
}

/// Reads small pieces of a file anywhere in it. Anything outside the file is nil.
private struct Bytes {
    let handle: FileHandle
    let size: UInt64

    func block(at offset: UInt64, _ count: Int) -> [UInt8]? {
        guard offset <= size, UInt64(count) <= size - offset, (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: count), data.count == count else { return nil }
        return Array(data)
    }
    func text(at offset: UInt64, _ count: Int) -> String? { block(at: offset, count).map { String(decoding: $0, as: UTF8.self) } }
    func big(at offset: UInt64, _ count: Int) -> UInt64? { block(at: offset, count)?.reduce(0) { $0 << 8 | UInt64($1) } }
    func little(at offset: UInt64, _ count: Int) -> UInt64? { block(at: offset, count)?.reversed().reduce(0) { $0 << 8 | UInt64($1) } }

    /// Skips titles, lyrics and pictures stored around the audio. nil when they reach the end of the file.
    func afterTags(from start: UInt64) -> UInt64? {
        var offset = start
        for _ in 0..<16 {
            guard offset < size else { return nil }
            guard let head = block(at: offset, 10) else { return offset }
            let length: UInt64
            if head.starts(with: Array("ID3".utf8)) {
                guard head[6...].allSatisfy({ $0 < 0x80 }) else { return offset }
                length = 10 + head[6...].reduce(0) { $0 << 7 | UInt64($1) } + (head[5] & 0x10 == 0 ? 0 : 10)
            } else if head.starts(with: Array("APETAGEX".utf8)) {
                // The stated size leaves out the header, which only the newer kind begins with.
                guard let stated = little(at: offset + 12, 4), let flags = little(at: offset + 20, 4) else { return offset }
                length = flags & 0x2000_0000 == 0 ? 32 : 32 + stated
            } else if head.starts(with: Array("TAG".utf8)) {
                length = 128
            } else { return offset }
            offset += length
        }
        return offset < size ? offset : nil
    }

    /// The first frame from here on. Padding or an unknown tag may come before it, so two frames in a
    /// row have to agree, or one has to state a length; a tag full of other data does not pass as audio.
    func firstFrame(from start: UInt64) -> (offset: UInt64, header: StatedLength.FrameHeader)? {
        guard let start = afterTags(from: start), let window = block(at: start, Int(min(65_536, size - start))) else { return nil }
        for index in window.indices.dropLast(3) where window[index] == 0xFF {
            guard let header = StatedLength.FrameHeader(window[index..<index + 4]) else { continue }
            let offset = start + UInt64(index)
            let next = block(at: offset + UInt64(header.length), 4).flatMap(StatedLength.FrameHeader.init)
            guard next?.continues(header) == true || StatedLength.stated(by: header, at: offset, in: self) != nil else { continue }
            return (offset, header)
        }
        return nil
    }
}
