import Darwin
import Foundation

/// The app copy that contains this tool, found from the tool's own path.
public struct AppLocation: Sendable, Equatable {
    public var bundle: URL
    public var tool: URL
    public var executable: URL
    public var bundleID: String
    public var version: String
    public var build: String

    /// Follows links, so `/usr/local/bin/glyvox` leads to the app it points into.
    public init(tool: URL) throws(ControlError) {
        let tool = tool.resolvingSymlinksInPath()
        let contents = tool.deletingLastPathComponent().deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard bundle.pathExtension == "app",
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              let bundleID = info["CFBundleIdentifier"] as? String,
              let executable = info["CFBundleExecutable"] as? String else {
            throw ControlError(.appUnavailable, "This tool works only inside Glyvox.app, at Contents/Helpers/glyvox.")
        }
        self.bundle = bundle
        self.tool = tool
        self.executable = contents.appendingPathComponent("MacOS/\(executable)")
        self.bundleID = bundleID
        version = info["CFBundleShortVersionString"] as? String ?? "0"
        build = info["CFBundleVersion"] as? String ?? "0"
    }

    public static func current() throws(ControlError) -> AppLocation {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { throw ControlError(.internal, "The tool's own path is unknown.") }
        return try AppLocation(tool: URL(fileURLWithPath: String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)))
    }

    public var skill: URL { bundle.appendingPathComponent("Contents/Resources/skills/glyvox", isDirectory: true) }
}

/// Which data and preferences the app copy uses, and how to start it.
public struct ControlTarget: Sendable {
    /// Only suppresses the initial window. It enables nothing else.
    public static let backgroundArgument = "--background"
    public static let enabledKey = "settings.commandLineEnabled"
    public static let settingsPage = "Settings > Command line and AI agents"

    public var app: AppLocation
    public var dataDirectory: URL
    public var preferences: String
    /// Extra launch arguments of an isolated Debug copy.
    public var launchArguments: [String] = []

    public var paths: ControlPaths { ControlPaths(dataDirectory: dataDirectory) }

    public init(app: AppLocation, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.app = app
        dataDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glyvox", isDirectory: true)
        preferences = app.bundleID
        #if DEBUG
        // verify-cli.py only: the same isolated data an `--e2e-local` app uses.
        if let path = environment["GLYVOX_CONTROL_DATA_DIRECTORY"], path.hasPrefix("/") {
            dataDirectory = URL(fileURLWithPath: path, isDirectory: true)
            preferences = Self.isolatedPreferences(path)
            launchArguments = ["--e2e-local", path]
        }
        #endif
    }

    #if DEBUG
    /// The preference domain `LocalE2E` gives the same directory: a file inside it, so it goes
    /// with the directory instead of staying in ~/Library/Preferences.
    public static func isolatedPreferences(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.appendingPathComponent("preferences").path
    }
    #endif

    /// Read from the app's preferences, where the switch is stored as JSON. Anything else is off.
    public var isEnabled: Bool {
        CFPreferencesAppSynchronize(preferences as CFString)
        guard let data = CFPreferencesCopyAppValue(Self.enabledKey as CFString, preferences as CFString) as? Data else { return false }
        return (try? JSONDecoder().decode(Bool.self, from: data)) ?? false
    }

    /// Connects, starting the app in the background first when it is not running.
    /// With the switch off nothing is started.
    public func connect(timeout: Double = ControlProtocol.launchTimeoutSeconds,
                        launch: (ControlTarget) throws(ControlError) -> Void = { target throws(ControlError) in try target.launch() },
                        isRunning: (ControlTarget) -> Bool = \.isAppRunning) throws(ControlError) -> ControlConnection {
        if let connection = try attempt() { return connection }
        guard isEnabled else {
            throw ControlError(.cliDisabled, "Command-line control is off. Turn it on in Glyvox: \(Self.settingsPage) > Allow command-line control.",
                               next: Self.settingsPage)
        }
        if !isRunning(self) { try launch(self) }
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if let connection = try attempt() { return connection }
            usleep(100_000)
        }
        throw ControlError(.appUnavailable, "Glyvox did not answer within \(Int(timeout)) seconds. Another copy of Glyvox may be using the same data.",
                           next: "open \"\(app.bundle.path)\"")
    }

    private func attempt() throws(ControlError) -> ControlConnection? {
        do {
            return try ControlConnection.connect(to: paths.socket.path)
        } catch SocketError.pathTooLong {
            throw ControlError(.internal, "Glyvox's data folder has a path too long for a socket.")
        } catch SocketError.foreignPeer {
            throw ControlError(.appUnavailable, "Another user's program answered in place of Glyvox.")
        } catch SocketError.system("connect", let code) where code == EPERM || code == EACCES {
            // A sandboxed shell: the app may well be running, so starting it cannot help.
            throw ControlError(.appUnavailable, "This shell is not allowed to connect to Glyvox. If it runs in a sandbox, run the command outside it.",
                               next: "Run the command outside the sandbox")
        } catch {
            return nil
        }
    }

    /// This same copy, by executable path. `open` on a running app would bring its window up.
    public var isAppRunning: Bool {
        let path = app.executable.resolvingSymlinksInPath().path
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(max(0, count)).contains { pid in
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            return length > 0 && String(decoding: buffer.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self) == path
        }
    }

    #if DEBUG
    static func isOnStartupDisk(_ url: URL) -> Bool {
        var item = stat(), startup = stat()
        return stat(url.path, &item) == 0 && stat(NSTemporaryDirectory(), &startup) == 0 && item.st_dev == startup.st_dev
    }
    #endif

    private static let notStarted = ControlError(.appUnavailable, "Glyvox could not be started. Open it, then try again. If this shell runs in a sandbox, run the command outside it.",
                                                 next: "Open Glyvox")

    /// Launch Services starts the app, so macOS attributes its permissions to Glyvox and not
    /// to the terminal or agent that ran this tool.
    public func launch() throws(ControlError) {
        #if DEBUG
        // Launch Services makes the app answer for its own file access, so macOS would ask the
        // person at the Mac to let a build on another disk read that disk.
        guard Self.isOnStartupDisk(app.bundle) else {
            throw ControlError(.appUnavailable, "This Debug build is not on the startup disk, so it is not started for you. Run its executable, then try again.",
                               next: app.executable.path)
        }
        #endif
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", "-a", app.bundle.path, "--args", Self.backgroundArgument] + launchArguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            throw Self.notStarted
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Self.notStarted }
    }
}
