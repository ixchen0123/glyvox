import Foundation

/// Text as other apps save it: UTF-8, or UTF-16 when the file begins with its mark, as
/// spreadsheets on Windows write it. Anything else could only be guessed, and a wrong guess
/// turns names into other characters.
public enum TextFile {
    public static func text(in data: Data) -> String? {
        let start = Array(data.prefix(3))
        let text: String? = if start.starts(with: [0xFF, 0xFE]) || start.starts(with: [0xFE, 0xFF]) {
            // Half a character at the end means that part of the file is missing.
            data.count.isMultiple(of: 2) ? String(data: data, encoding: .utf16) : nil
        } else {
            String(data: start == [0xEF, 0xBB, 0xBF] ? data.dropFirst(3) : data, encoding: .utf8)
        }
        // UTF-16 without its mark passes for UTF-8 with a zero after every letter.
        return text?.unicodeScalars.contains("\0") == true ? nil : text
    }
}
