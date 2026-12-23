import Foundation
import GlyvoxCore

/// The page in System Settings that lists Glyvox. macOS 27 renamed it, 27.3 again, and
/// since then "Accessibility" is a different page.
enum AccessibilityPage: CaseIterable {
    case accessibility, deviceControl, protectionOverride

    init(_ system: OperatingSystemVersion) {
        let version = (system.majorVersion, system.minorVersion)
        self = version >= (27, 3) ? .protectionOverride : version >= (27, 0) ? .deviceControl : .accessibility
    }

    static let current = Self(ProcessInfo.processInfo.operatingSystemVersion)

    /// As macOS itself names the page in each language.
    var title: LocalizedStringResource {
        switch self {
        case .accessibility: "Accessibility"
        case .deviceControl: "Device Control and Data Access"
        case .protectionOverride: "System & App Protection Override"
        }
    }

    /// The path in English, for the command line.
    var path: String { "System Settings > Privacy & Security > " + title.key }
}

/// Shared by onboarding, permission help, and the panel beside System Settings.
enum AccessibilityInstructions {
    static let purpose: LocalizedStringResource = "Glyvox uses it to notice your shortcut, paste at your cursor and check, on this Mac, that the text arrived."
    static let reading: LocalizedStringResource = "If you turn on Read app context or use the Edit shortcut, Glyvox also reads text in that app and sends it to the refinement provider you chose."
    /// Before System Settings opens, so its warning is no surprise.
    static let warning: LocalizedStringResource = "macOS will show a strong warning, ask you to confirm five items, then ask for your Mac login password. This is normal."
    static let reassurance: LocalizedStringResource = "The warning lists everything the permission makes possible, for any app. Only macOS asks for your password; Glyvox never does."

    static let add: LocalizedStringResource = "Turn on Glyvox. If it’s missing, click + and choose an app. Drag the Glyvox icon into the file picker and click Open."
    static let addFromMenu: LocalizedStringResource = "If Glyvox isn’t in the list, click +, then “Choose App…”. Drag the Glyvox icon into the file picker and click Open."
    static let allApps: LocalizedStringResource = "In the warning, click “Override System Protections”, not “Choose Apps”. With only some apps, the default shortcut doesn’t respond and pasting works only in those apps."
    static let confirm: LocalizedStringResource = "Click OK on all five items, then “Allow System & App Protection Override”. Enter your Mac login password."

    static let partial: LocalizedStringResource = "With only some apps allowed, the default shortcut doesn’t respond and Glyvox can paste only in those apps."
    static let switchToAll: LocalizedStringResource = "Click ⓘ next to Glyvox and turn on “Control Your Entire Mac and All Apps”."
    static let addAgain: LocalizedStringResource = "Can’t find that switch? Select Glyvox, click − to remove it, then add it again and click “Override System Protections”."
    static let partialSummary: LocalizedStringResource = "Some apps only. The shortcut or pasting may not work."

    /// What to know before going to System Settings.
    static func introduction(_ access: AccessibilityAccess, page: AccessibilityPage = .current) -> [LocalizedStringResource] {
        switch access {
        case .full: []
        case .someApps: [partial]
        case .none: page == .protectionOverride ? [warning] : []
        }
    }

    /// What to do there, in order.
    static func steps(_ access: AccessibilityAccess, page: AccessibilityPage = .current) -> [LocalizedStringResource] {
        switch access {
        case .full: []
        case .someApps: [switchToAll, addAgain, confirm]
        case .none: page == .protectionOverride ? [addFromMenu, allApps, confirm] : [add]
        }
    }
}

/// Notices a shortcut that this window hears but the system-wide monitor does not: macOS
/// can grant access to a running app without its event tap receiving anything.
struct ShortcutDeliveryCheck {
    private var delivered = 0
    private(set) var needsReopen = false

    /// Call after a full press in Glyvox's own window, with all presses the monitor delivered.
    mutating func pressed(delivered total: Int) {
        needsReopen = total == delivered
        delivered = total
    }

    mutating func start(delivered total: Int) { self = Self(delivered: total) }

    init(delivered: Int = 0) { self.delivered = delivered }
}
