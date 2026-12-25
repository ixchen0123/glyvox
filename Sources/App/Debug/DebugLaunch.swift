#if DEBUG
import Foundation
import GlyvoxCore

/// Decides, before anything opens the person's History and settings, whether a Debug tool may run
/// (AD-401). `GlyvoxApp` creates `AppContainer.shared` with the app itself, so a render that used
/// sample data still opened the real database first. A tool says where its data goes, or it stops.
enum DebugLaunch {
    /// Arguments that start a tool instead of the app.
    static let tools: Set<String> = ["--render-window", "--render-hud", "--render-profile-states", "--preview-profiles"]

    /// The only tools that open the person's own data, each with what it needs there. They never run
    /// `AppContainer.start()`, so no cleanup, shortcut or model load follows.
    static let selfTestsOnOwnData = [
        "connections": "it checks the API keys saved in the Keychain",
        "llm": "it sends one sample to the refinement provider chosen in Settings, with its saved key",
    ]

    /// Xcode starts the app itself to show a `#Preview`.
    static func isPreviewHost(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    /// Whether a tool owns this launch, rather than the app on the data of `--e2e-local`.
    static func startsTool(arguments: [String], environment: [String: String]) -> Bool {
        !tools.isDisjoint(with: arguments) || environment["GLYVOX_SELFTEST"] != nil
    }

    /// Why this launch must not open any data, or nil.
    static func refusal(arguments: [String], environment: [String: String], bundleID: String?,
                        ownData: URL = AppSettings.supportDirectory) -> String? {
        let selfTest = environment["GLYVOX_SELFTEST"]
        let needsOwnData = selfTest.flatMap { selfTestsOnOwnData[$0] }
        if arguments.contains("--e2e-local") {
            guard let folder = LocalE2E.argument("--e2e-local", in: arguments), !folder.isEmpty, !folder.hasPrefix("--") else {
                return "--e2e-local needs the path of a disposable folder."
            }
            guard !isInside(URL(fileURLWithPath: folder, isDirectory: true), ownData) else {
                return "--e2e-local needs a disposable folder, not the one with your own data."
            }
            if let selfTest, let needsOwnData {
                return "GLYVOX_SELFTEST=\(selfTest) does not run with --e2e-local: \(needsOwnData)."
            }
            return nil
        }
        // UI automation may start a crashed copy again without its arguments.
        if bundleID?.hasSuffix(".e2e") == true { return needsFolder("This .e2e copy") }
        if let tool = arguments.first(where: { tools.contains($0) || $0.hasPrefix("--e2e-") }) { return needsFolder(tool) }
        if let selfTest, needsOwnData == nil { return needsFolder("GLYVOX_SELFTEST=\(selfTest)") }
        return nil
    }

    /// `make` opens the data. It is never called for a launch that is refused.
    static func open<Container>(arguments: [String] = CommandLine.arguments,
                                environment: [String: String] = ProcessInfo.processInfo.environment,
                                bundleID: String? = Bundle.main.bundleIdentifier,
                                ownData: URL = AppSettings.supportDirectory,
                                refuse: (String) -> Container, make: () -> Container) -> Container {
        if let reason = refusal(arguments: arguments, environment: environment, bundleID: bundleID, ownData: ownData) {
            return refuse(reason)
        }
        return make()
    }

    /// Standard error, since scripts drop what a render prints.
    static func say(_ message: String) { FileHandle.standardError.write(Data("glyvox: \(message)\n".utf8)) }

    static func stop(_ reason: String) -> Never {
        say(reason)
        exit(64)
    }

    private static func needsFolder(_ tool: String) -> String {
        "\(tool) needs --e2e-local <disposable folder>. Without it, Glyvox would open your own History and settings."
    }

    /// Compares the folders themselves, since a path can name one in several ways.
    private static func isInside(_ folder: URL, _ parent: URL) -> Bool {
        func identity(_ url: URL) -> [UInt64]? {
            var info = stat()
            return stat(url.path, &info) == 0 ? [UInt64(bitPattern: Int64(info.st_dev)), UInt64(info.st_ino)] : nil
        }
        guard let own = identity(parent) else { return false }
        var url = folder.standardizedFileURL.resolvingSymlinksInPath()
        while identity(url) != own {
            guard url.pathComponents.count > 1 else { return false }
            url.deleteLastPathComponent()
        }
        return true
    }
}
#endif
