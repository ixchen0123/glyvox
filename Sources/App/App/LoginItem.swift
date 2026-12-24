import AppKit
import GlyvoxControl
import Observation
import ServiceManagement
import os

/// Open at login (AD-241). macOS owns the answer: nothing is saved here, and the person
/// can change it in System Settings at any time, so the state is read again whenever it shows.
@MainActor @Observable
final class LoginItem {
    enum State { case off, on, needsApproval }
    enum Issue { case needsApproval, notInstalled, failed }

    /// macOS, or a stand-in. Isolated containers (renders, fixtures, tests) use `memory()`
    /// and never register or remove anything on this Mac.
    struct Service {
        var isSystem: Bool
        var state: @MainActor () -> State
        var register: @MainActor () throws -> Void
        var unregister: @MainActor () throws -> Void
        var openSettings: @MainActor () -> Void
    }

    private(set) var state = State.off
    private var failed = false
    /// Whether this copy is where the person installed it.
    let canRegister: Bool

    @ObservationIgnored private let service: Service
    @ObservationIgnored private static let log = Logger(subsystem: "com.ixchen.glyvox", category: "login-item")

    init(service: Service, canRegister: Bool) {
        self.service = service
        self.canRegister = canRegister
    }

    var usesSystem: Bool { service.isSystem }
    var isOn: Bool { state == .on }

    var issue: Issue? {
        if failed { return .failed }
        switch state {
        case .on: return nil
        case _ where !canRegister: return .notInstalled
        case .needsApproval: return .needsApproval
        case .off: return nil
        }
    }

    func refresh() {
        let current = service.state()
        guard current != state else { return }
        (state, failed) = (current, false)
    }

    /// Returns whether macOS now reports what was asked. The result decides, not the thrown
    /// error: registering twice or removing nothing throws and still ends as asked.
    @discardableResult
    func set(_ on: Bool) -> Bool {
        refresh()
        failed = false
        guard on != isOn else { return true }
        guard !on || canRegister else { return false }
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            let error = error as NSError
            Self.log.error("login item: \(on ? "register" : "unregister", privacy: .public) \(error.domain, privacy: .public) \(error.code)")
        }
        refresh()
        failed = on != isOn && state != .needsApproval
        return on == isOn
    }

    /// Reset: also removes an entry the person turned off in System Settings.
    func remove() throws {
        refresh()
        guard state != .off else { return }
        do { try service.unregister() } catch {
            refresh()
            if isOn { throw error }
        }
        refresh()
        // macOS may report no error and still open Glyvox at login (AD-346).
        if isOn { throw StillOpens() }
    }

    struct StillOpens: LocalizedError {
        var errorDescription: String? { String(localized: "macOS still opens Glyvox at login. Choose Retry, or remove Glyvox under Login Items in System Settings.") }
    }

    func openSettings() { service.openSettings() }

    /// Whether a new installation's last setup step starts with the switch on.
    /// The one place to change it (AD-241).
    static let startsOnInFirstSetup = false

    /// What the last step of setup shows before the person touches the switch.
    func suggestion(firstSetup: Bool, startsOn: Bool = LoginItem.startsOnInFirstSetup) -> Bool {
        isOn || (startsOn && firstSetup && state == .off && canRegister)
    }

    /// Only a copy in an Applications folder of this Mac: one opened from a disk image, another
    /// disk, a temporary location or a build folder would register a place that goes away.
    static func canRegister(_ bundle: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let app = bundle.standardizedFileURL.resolvingSymlinksInPath()
        guard app.pathExtension == "app", !app.path.hasPrefix("/Volumes/") else { return false }
        return ["/Applications/", home.standardizedFileURL.resolvingSymlinksInPath().path + "/Applications/"]
            .contains { app.path.hasPrefix($0) }
    }
}

extension LoginItem.Service {
    static let system = Self(isSystem: true, state: {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        case .notRegistered, .notFound: .off
        @unknown default: .off
        }
    }, register: {
        // Checked here as well, so no caller can register a copy that is not installed.
        guard LoginItem.canRegister(Bundle.main.bundleURL) else { throw CocoaError(.featureUnsupported) }
        try SMAppService.mainApp.register()
    }, unregister: { try SMAppService.mainApp.unregister() },
       openSettings: { SMAppService.openSystemSettingsLoginItems() })

    @MainActor static func memory() -> Self {
        @MainActor final class Box { var state = LoginItem.State.off }
        let box = Box()
        return Self(isSystem: false, state: { box.state }, register: { box.state = .on },
                    unregister: { box.state = .off }, openSettings: {})
    }
}

/// How this copy was opened. Only a person's launch opens a window.
enum LaunchOrigin {
    case person
    /// The `glyvox` command started this copy to answer it.
    case command
    /// macOS opened it at login.
    case login

    var opensWindow: Bool { self == .person }
    /// At login a speech model would take memory before anyone dictates.
    var preloadsModels: Bool { self != .login }

    /// Read while the app delegate handles launch: macOS marks its open event at login.
    static func detect(arguments: [String] = CommandLine.arguments,
                       event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent) -> Self {
        if arguments.contains(ControlTarget.backgroundArgument) { return .command }
        guard let event, event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEOpenApplication),
              event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        else { return .person }
        return .login
    }
}
