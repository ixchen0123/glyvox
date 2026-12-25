import Foundation

/// An error made of words for the person. Its type alone would tell the log nothing, so it says itself
/// what failed: a case or the code of its cause, never those words.
protocol LogExplained: Error {
    var logCode: String { get }
}

/// What the log may say in the open. The bug report form asks people for their log, so nothing public in
/// it names a person, a device, a file or a server of theirs (AD-361).
public enum LogText {
    /// What failed and its code, without the error's own text, which can hold a path, an address or the
    /// name of a device: `NSCocoaErrorDomain 640 (NSPOSIXErrorDomain 28)`, `RefinerError.http 429`.
    public static func code(_ error: any Error) -> String { code(error, depth: 0) }

    /// The name of an enum's case without its values. For enums that do not write their own description.
    static func caseName(_ value: Any) -> String {
        Mirror(reflecting: value).children.first?.label ?? String(describing: value)
    }

    private static func code(_ error: any Error, depth: Int) -> String {
        if let error = error as? any LogExplained { return error.logCode }
        let mirror = Mirror(reflecting: error)
        var text: String, inner: (any Error)?
        if mirror.displayStyle == .enum {
            // As Any: the compiler takes every Error for an NSError, which has a description.
            let value: Any = error
            // A case with values is its label. One without is the description, unless the type wrote its own.
            let name = mirror.children.first?.label ?? (value is any CustomStringConvertible ? nil : String(describing: error))
            text = String(describing: type(of: error)) + (name.map { ".\($0)" } ?? "")
            // Only numbers and nested errors: any other value is text about somebody's Mac.
            for value in mirror.children.flatMap({ values(of: $0.value) }) {
                if let number = value as? any BinaryInteger { text += " \(number)" }
                if inner == nil { inner = value as? any Error }
            }
        } else {
            let system = error as NSError
            text = "\(system.domain) \(system.code)"
            inner = system.userInfo[NSUnderlyingErrorKey] as? any Error
        }
        guard depth < 2, let inner else { return text }
        return "\(text) (\(code(inner, depth: depth + 1)))"
    }

    private static func values(of payload: Any) -> [Any] {
        let mirror = Mirror(reflecting: payload)
        return mirror.displayStyle == .tuple ? mirror.children.map(\.value) : [payload]
    }
}
