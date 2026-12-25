import AppKit
import GlyvoxCore

/// What Glyvox says about calls in FaceTime and Phone, whose other side may be missing from a recording
/// (AD-379). It says "may": only some macOS versions are known to leave it out.
enum CallRecordingNotice {
    /// Call Recording, the button in both apps, came with macOS 26.
    static var hasCallRecording: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }
    static var limit: String { String(localized: "The other person may not be recorded in FaceTime and Phone calls.") }
    static func text(hasCallRecording: Bool = CallRecordingNotice.hasCallRecording) -> String {
        guard hasCallRecording else { return limit }
        return FailureText.sentences(limit, String(localized: "To get both sides, use Call Recording in the call (not available in every region)."))
    }
    /// For commands, whose words are English in every interface language.
    static func command(hasCallRecording: Bool = CallRecordingNotice.hasCallRecording) -> String {
        "The other person may not be recorded in FaceTime and Phone calls."
            + (hasCallRecording ? " To get both sides, use Call Recording in the call (not available in every region)." : "")
    }

    /// All Apps matters only while one of the two runs. An app chosen by itself matters when it is one of them.
    static func isNeeded(applicationID: Int32?, bundleID: String?, running: Set<String>) -> Bool {
        applicationID == nil ? !running.isEmpty : CallApp.matches(bundleID)
    }

    /// Needs no permission, unlike the list of apps that can be recorded.
    @MainActor static func runningApps() -> Set<String> {
        CallApp.bundleIDs.filter { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
        }
    }
}
