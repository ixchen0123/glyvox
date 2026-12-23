import Foundation
#if os(macOS)
import ApplicationServices
#endif

/// What macOS lets this process do through Accessibility. The one place that asks:
/// recording, shortcuts, insertion, context reading and every status use this answer.
///
/// From macOS 27.3 a person can allow only some apps. `AXIsProcessTrusted()` may still
/// say yes then, while an event tap hears nothing and pasted keys reach only the chosen
/// apps. Setup asks for `full`; with `someApps` dictation still runs, shortcuts that need
/// the event tap do not, and `mayControl` decides each destination.
public enum AccessibilityAccess: String, Sendable {
    case full, someApps, none

    /// `allApplications` is nil on systems that grant all apps or none.
    static func resolve(allApplications: (() -> Bool)?, trusted: () -> Bool) -> Self {
        guard let allApplications else { return trusted() ? .full : .none }
        return allApplications() ? .full : trusted() ? .someApps : .none
    }

    /// `allowed` is asked only when macOS allows some apps. Nil means nobody can tell, such as
    /// for an app without a bundle ID.
    func covers(_ bundleID: String?, allowed: (String) -> Bool?) -> Bool? {
        switch self {
        case .full: true
        case .someApps: bundleID.flatMap(allowed)
        case .none: false
        }
    }
}

#if os(macOS)
extension AccessibilityAccess {
    /// Read live, never saved: it can change at any time. The first call in a process costs
    /// about 13 ms whichever function makes it, later ones under 0.1 ms (macOS 27.3).
    public static var current: Self {
        resolve(allApplications: everyApplication.map { target in { AXIsProcessTrustedWithOptions([target.option: target.value] as CFDictionary) } },
                trusted: { AXIsProcessTrusted() })
    }

    /// Whether Glyvox may control one app, or nil when macOS gives no answer. macOS drops keys
    /// posted to an app that is not allowed without telling anyone, so ask before posting.
    public static func mayControl(_ bundleID: String?) -> Bool? {
        current.covers(bundleID) { bundleID in
            guard let everyApplication else { return nil }
            return AXIsProcessTrustedWithOptions([everyApplication.option: bundleID] as CFDictionary)
        }
    }

    /// Shows macOS's own request, for all apps where macOS tells them apart.
    public static func request() {
        // kAXTrustedCheckOptionPrompt is a mutable C global; its value is this literal.
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
        if let everyApplication { options[everyApplication.option] = everyApplication.value }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// The option and value that ask about all apps, or nil before macOS 27.3. Apple says to
    /// use the constants, never their values; looking them up also builds with an older SDK.
    static let everyApplication: (option: String, value: String)? = {
        guard #available(macOS 27.3, *),
              let option = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let value = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return (option, value)
    }()

    private static func constant(_ name: String) -> String? {
        let anyLoadedImage = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        return dlsym(anyLoadedImage, name)?.assumingMemoryBound(to: CFString.self).pointee as String?
    }
}
#endif
