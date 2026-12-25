import Foundation

/// How a search compares words: case, accents and full or half width make no difference, and every
/// other character stands for itself, `%` and `_` included (AD-395).
///
/// The system's comparison decides what counts as the same letter. It keeps か and が, Hangul
/// syllables and Hindi vowel signs apart, but on a long History it is several times slower than
/// SQLite's `LIKE`. Text in which every scalar is one letter is therefore compared here, through a
/// table made with that comparison; any other text goes to the system.
public struct TextSearch: Sendable {
    private let query: String
    /// The query's letters, or nil when only the system can compare it.
    private let letters: [UInt32]?

    /// Nil when there is nothing to search for.
    public init?(_ query: String) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        self.query = query
        var letters: [UInt32] = []
        for scalar in query.precomposedStringWithCanonicalMapping.unicodeScalars {
            let letter = Self.letter(scalar.value)
            guard letter != Self.unclear else { self.letters = nil; return }
            letters.append(letter)
        }
        self.letters = letters
    }

    /// Whether the text contains the query.
    public func matches(_ text: String) -> Bool {
        var text = text
        let found: Bool? = text.withUTF8 { bytes in letters.flatMap { Self.find($0, in: bytes) } }
        // The system finds nothing that ends inside a character, such as a Hindi consonant without its
        // vowel sign; the same letters as typed are always a match.
        return found ?? (NSString(string: text).range(of: query, options: Self.options).location != NSNotFound
            || text.range(of: query, options: .literal) != nil)
    }

    /// Whether the text is the query, apart from case, accents and width.
    public func isAll(of text: String) -> Bool {
        Self.fold(text) == Self.fold(query)
    }

    private static func fold(_ text: String) -> String { text.folding(options: options, locale: nil) }

    // MARK: - Letters

    private static let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    /// Not a scalar: what this one matches depends on the text around it, or it stands for several letters.
    private static let unclear = UInt32.max

    /// The letter for each scalar below U+3000.
    private static let table: [UInt32] = (0..<UInt32(0x3000)).map { value in
        guard let scalar = Unicode.Scalar(value) else { return unclear }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .format, .control, .unassigned:
            // Line breaks and tabs are plain; the others can disappear or join.
            return [0x09, 0x0A, 0x0D].contains(value) ? value : unclear
        default: break
        }
        // Hangul letters that combine into syllables.
        if (0x1100...0x11FF).contains(value) { return unclear }
        let folded = fold(String(scalar))
        // ß is two letters, and ² also answers to 2.
        guard folded.unicodeScalars.count == 1, folded.precomposedStringWithCompatibilityMapping == folded else { return unclear }
        return folded.unicodeScalars.first!.value
    }

    private static func letter(_ value: UInt32) -> UInt32 {
        switch value {
        case ..<0x3000: table[Int(value)]
        // Marks that turn か into が when written on their own.
        case 0x302A...0x302F, 0x3099...0x309C: unclear
        case 0x3000...0x312F, 0x31F0...0x31FF, 0x3400...0x9FFF, 0xAC00...0xD7A3, 0x1F300...0x1F3FA, 0x1F400...0x1FAFF, 0x20000...0x2EBE0: value
        case 0xFF01...0xFF5E: table[Int(value - 0xFEE0)]
        default: unclear
        }
    }

    /// Nil when the text holds something only the system can compare.
    private static func find(_ letters: [UInt32], in bytes: UnsafeBufferPointer<UInt8>) -> Bool? {
        table.withUnsafeBufferPointer { table in
            letters.withUnsafeBufferPointer { letters in
                /// The letter at `index`, which moves behind it. The text is valid UTF-8.
                func next(_ index: inout Int) -> UInt32 {
                    let first = UInt32(bytes[index])
                    if first < 0x80 { index += 1; return table[Int(first)] }
                    func rest(_ offset: Int) -> UInt32 { UInt32(bytes[index + offset]) & 0x3F }
                    let value: UInt32
                    if first < 0xE0 { value = (first & 0x1F) << 6 | rest(1); index += 2; return table[Int(value)] }
                    if first < 0xF0 { value = (first & 0x0F) << 12 | rest(1) << 6 | rest(2); index += 3 } else {
                        value = (first & 0x07) << 18 | rest(1) << 12 | rest(2) << 6 | rest(3); index += 4
                    }
                    return value >= 0x4E00 && value <= 0x9FFF ? value : letter(value)
                }
                var index = 0
                while index < bytes.count {
                    let found = next(&index)
                    if found == unclear { return nil }
                    guard found == letters[0] else { continue }
                    var ahead = index, matched = 1
                    while matched < letters.count, ahead < bytes.count, next(&ahead) == letters[matched] { matched += 1 }
                    guard matched == letters.count else { continue }
                    // A mark behind the last letter can make it another one.
                    return ahead < bytes.count && next(&ahead) == unclear ? nil : true
                }
                return false
            }
        }
    }
}
