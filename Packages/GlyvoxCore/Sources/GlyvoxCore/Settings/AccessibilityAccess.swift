import Foundation
#if os(macOS)
import ApplicationServices
#endif

/// What macOS lets this process do through Accessibility. The one place that asks:
/// recording, shortcuts, insertion, context reading and every status use this answer.
///
/// From macOS 27.3 a person can allow only some apps. `AXIsProcessTrusted()` may still
/// say yes then, while the shortcut's event tap hears nothing and pasted keys reach only
/// the chosen apps, so only access to all apps counts as `full`.
public enum AccessibilityAccess: String, Sendable {
    case full, someApps, none

    /// `allApplications` is nil on systems that grant all apps or none.
    static func resolve(allApplications: (() -> Bool)?, trusted: () -> Bool) -> Self {
        guard let allApplications else { return trusted() ? .full : .none }
        return allApplications() ? .full : trusted() ? .someApps : .none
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
