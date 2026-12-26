import XCTest
@testable import GlyvoxCore

// The iPhone app's tests compile this file too: how text compares is up to the system.

/// AD-420: looking up the names of numbers by how they begin saves time and changes no answer.
final class NumberNamesTests: XCTestCase {
    func testNumbersAreFoundByHowTheyBegin() {
        let spoken: [(transcript: String, output: String, left: String)] = [
            ("стоит сто двадцати рублей", "120", "стоит рублей"), ("к тридцатому часто", "30", "к часто"),
            ("طلبنا الخمسة والعشرون كرسيا", "25", "طلبنا كرسيا"), ("हमने पच्चीस कुर्सियाँ मंगवाई", "25", "हमने कुर्सियाँ मंगवाई"),
            // No name begins with ॲ, which the system takes for अ, and it takes पैँ for पैं.
            ("हम ॲक्टोबर में मिले", "10", "हम में मिले"), ("हमने पैँताली कुर्सियाँ मंगवाई", "45", "हमने कुर्सियाँ मंगवाई"),
            ("πήραμε τριάντα πέντε καρέκλες", "35", "πήραμε καρέκλες"),
        ]
        for (transcript, output, left) in spoken {
            XCTAssertEqual(RefinementFidelity.withoutSpokenForms(transcript, for: output), left, transcript)
        }
    }

    /// A form keeps three characters of its name, and all but two of a longer one. A name itself always counts.
    func testAFormIsNotMuchShorterThanItsName() {
        let known = RefinementFidelity.NumberNames(["сто", "пять", "тысяча", "सौ", "पैंतालीस"])
        for word in ["сто", "सौ", "пять", "пят", "пяти", "тысяча", "тысяч", "тыся", "тысячей", "पैंताली", "पैँताली"] {
            XCTAssertTrue(known.includes(word), word)
        }
        for word in ["ст", "стоит", "स", "пя", "тыс", "ты", "पैंता", ""] { XCTAssertFalse(known.includes(word), word) }
    }

    /// Whatever the comparison with every name found is still among the candidates.
    func testEveryNameTheOldRuleMetIsACandidate() {
        /// The rule as it was, which asked every name.
        func wasForm(_ word: String, of name: String) -> Bool {
            let shared = word.commonPrefix(with: name).count
            return name.count > 3 && shared >= max(3, name.count - 2)
        }
        var random = SplitMix64(state: 420)
        var tried: [String: Int] = [:], found = 0
        for script in WritingScript.allCases where ![.latin, .han, .kana, .hangul, .thai, .lao, .khmer, .myanmar].contains(script) {
            let names = (script.languages ?? []).reduce(into: Set<String>()) { $0.formUnion(RefinementFidelity.numberWords($1)) }
            let known = RefinementFidelity.NumberNames(names), sorted = names.sorted()
            // Vowel signs and other marks change a character without ending it.
            let marks = Set(sorted.flatMap(\.unicodeScalars).filter { [.spacingMark, .nonspacingMark].contains($0.properties.generalCategory) })
                .sorted { $0.value < $1.value }
            for index in 0..<24 where !sorted.isEmpty {
                var scalars = Array(sorted[Int.random(in: 0..<sorted.count, using: &random)].unicodeScalars)
                let change = ["cut", "ending", "mark", "composed"][index % 4]
                switch change {
                case "cut": scalars.removeLast(Int.random(in: 0..<min(4, scalars.count), using: &random))
                case "ending": scalars += Array(["а", "ов", "ами", "ों", "ون", "ة"].randomElement(using: &random)!.unicodeScalars)
                case "mark":
                    guard let mark = marks.randomElement(using: &random) else { continue }
                    let places = scalars.indices.filter { marks.contains(scalars[$0]) }
                    if let place = places.randomElement(using: &random) { scalars[place] = mark }
                    else { scalars.insert(mark, at: Int.random(in: 1...scalars.count, using: &random)) }
                default: break
                }
                var word = String(String.UnicodeScalarView(scalars))
                if change == "composed" { word = Bool.random(using: &random) ? word.decomposedStringWithCanonicalMapping : word.precomposedStringWithCanonicalMapping }
                tried[change, default: 0] += 1
                let candidates = Set(known.candidates(for: word).map(\.text))
                for name in sorted where wasForm(word, of: name) {
                    found += 1
                    XCTAssertTrue(candidates.contains(name), "\(script): \(word) no longer meets \(name)")
                }
            }
        }
        XCTAssertEqual(tried.count, 4, "\(tried)")
        XCTAssertGreaterThan(tried.values.min() ?? 0, 20, "\(tried)")
        XCTAssertGreaterThan(found, 100)
    }

    /// A word is compared only with the names that share its first scalar, which misses nothing as long as
    /// the system never takes the starts of two names for the same. A letter it does take for another
    /// begins no name, so such a word is compared with all of them. Both are asked of the system here.
    func testNoTwoNamesBeginAlikeWithDifferentLetters() {
        var letters = 0
        for script in WritingScript.allCases where ![.latin, .han, .kana, .hangul, .thai, .lao, .khmer, .myanmar].contains(script) {
            let names = (script.languages ?? []).reduce(into: Set<String>()) { $0.formUnion(RefinementFidelity.numberWords($1)) }.filter { $0.count > 3 }
            let known = RefinementFidelity.NumberNames(names)
            // One name for each first character: a vowel sign may change how its letter compares.
            let samples = Dictionary(names.sorted().map { ($0.first!, $0) }) { first, _ in first }.values.sorted()
            for name in samples {
                for other in samples where RefinementFidelity.NumberNames.start(name) != RefinementFidelity.NumberNames.start(other) {
                    XCTAssertEqual(name.commonPrefix(with: other), "", "\(script): \(name) and \(other)")
                }
                let rest = name.decomposedStringWithCanonicalMapping.unicodeScalars.dropFirst()
                for letter in "\u{90D}\u{972}\u{978}\u{97C}\u{97F}\u{AF9}".unicodeScalars {
                    let word = String(String.UnicodeScalarView([letter] + rest))
                    guard !word.commonPrefix(with: name).isEmpty else { continue }
                    letters += 1
                    XCTAssertEqual(known.candidates(for: word).count, names.count, "\(script): \(word) and \(name)")
                }
            }
        }
        XCTAssertGreaterThan(letters, 0)
    }

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ value >> 30) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ value >> 27) &* 0x94D0_49BB_1331_11EB
            return value ^ value >> 31
        }
    }
}
