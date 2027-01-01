import XCTest

/// AD-401: a Debug tool started without a folder of its own opened the person's real History.
/// Everything here is injected; no test starts the app.
final class DebugLaunchTests: XCTestCase {
    private let ownData = TestScratch.directory.appendingPathComponent("own-data-\(UUID().uuidString)", isDirectory: true)
    private let folder = TestScratch.directory.appendingPathComponent("disposable", isDirectory: true).path

    /// Nil when the data was opened, else the reason it was not.
    private func reasonNotOpened(_ arguments: [String], _ environment: [String: String] = [:],
                                 bundleID: String = "com.ixchen.glyvox.debug") -> String? {
        var opened = 0
        let reason: String? = DebugLaunch.open(arguments: ["glyvox"] + arguments, environment: environment,
                                               bundleID: bundleID, ownData: ownData,
                                               refuse: { $0 }, make: { opened += 1; return nil })
        XCTAssertEqual(opened, reason == nil ? 1 : 0, "\(arguments) \(environment)")
        return reason
    }

    func testToolsWithoutAFolderOpenNoData() throws {
        let launches: [([String], [String: String])] = [
            (["--render-window", "home", "/tmp/out"], [:]),
            // Sample data does not help: the app opens its own container first.
            (["--render-window", "models", "/tmp/out"], ["GLYVOX_RENDER_SAMPLE_DATA": "1", "GLYVOX_RENDER_ASR": "openRouter"]),
            (["--render-window", "history-vocabulary", "/tmp/out"], ["GLYVOX_RENDER_SAMPLE_DATA": "1"]),
            (["--render-hud", "/tmp/hud.png"], [:]),
            (["--render-profile-states", "/tmp/out"], [:]),
            (["--preview-profiles", "/tmp/data"], [:]),
            (["--e2e-action", "quit-with-transcript"], [:]),
            (["--e2e-menu"], [:]),
            ([], ["GLYVOX_SELFTEST": "/tmp/speech.wav"]),
            ([], ["GLYVOX_SELFTEST": "/tmp/speech.wav", "GLYVOX_SELFTEST_ISOLATED": "1"]),
            ([], ["GLYVOX_SELFTEST": "mic"]),
            ([], ["GLYVOX_SELFTEST": "microphones"]),
            ([], ["GLYVOX_SELFTEST": "lifecycle"]),
            ([], ["GLYVOX_SELFTEST": "window"]),
        ]
        for (arguments, environment) in launches {
            let reason = try XCTUnwrap(reasonNotOpened(arguments, environment), "\(arguments) \(environment)")
            XCTAssertTrue(reason.contains("--e2e-local <disposable folder>"), reason)
            XCTAssertNil(reasonNotOpened(["--e2e-local", folder] + arguments, environment))
        }
    }

    func testACopyForAutomationNeverStartsOnOwnData() {
        XCTAssertNotNil(reasonNotOpened([], bundleID: "com.ixchen.glyvox.debug.e2e"))
        XCTAssertNil(reasonNotOpened(["--e2e-local", folder], bundleID: "com.ixchen.glyvox.debug.e2e"))
    }

    func testTheFolderIsNamedAndIsNotTheOneWithOwnData() throws {
        let files = FileManager.default
        let link = TestScratch.directory.appendingPathComponent("link-\(UUID().uuidString)")
        try files.createDirectory(at: ownData, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: ownData)
        defer { for url in [link, ownData] { try? files.removeItem(at: url) } }
        for arguments in [["--e2e-local"], ["--e2e-local", ""], ["--e2e-local", "--render-window", "home", "/tmp/out"],
                          ["--e2e-local", ownData.path], ["--e2e-local", link.path + "/"],
                          ["--e2e-local", ownData.path + "/Models/../render"]] {
            XCTAssertNotNil(reasonNotOpened(arguments), "\(arguments)")
        }
        XCTAssertNil(reasonNotOpened(["--e2e-local", ownData.path + "-copy"]))
    }

    /// The list is the whole exception: a self-test added to it needs its reason here as well.
    func testOnlyTheListedSelfTestsUseOwnData() {
        XCTAssertEqual(Set(DebugLaunch.selfTestsOnOwnData.keys), ["connections", "llm"])
        for name in DebugLaunch.selfTestsOnOwnData.keys {
            XCTAssertNil(reasonNotOpened([], ["GLYVOX_SELFTEST": name]))
            // An isolated run never reads a saved key.
            XCTAssertNotNil(reasonNotOpened(["--e2e-local", folder], ["GLYVOX_SELFTEST": name]))
            // Another tool beside it still needs a folder.
            XCTAssertNotNil(reasonNotOpened(["--render-window", "home", "/tmp/out"], ["GLYVOX_SELFTEST": name]))
        }
    }

    func testTheAppItselfStartsAsUsual() {
        XCTAssertNil(reasonNotOpened([]))
        XCTAssertNil(reasonNotOpened(["-AppleLanguages", "(ja)"], bundleID: "com.ixchen.glyvox"))
        XCTAssertFalse(DebugLaunch.startsTool(arguments: ["glyvox", "--e2e-local", folder], environment: [:]))
        XCTAssertTrue(DebugLaunch.startsTool(arguments: ["glyvox", "--e2e-local", folder, "--render-hud", "x"], environment: [:]))
        XCTAssertTrue(DebugLaunch.startsTool(arguments: ["glyvox"], environment: ["GLYVOX_SELFTEST": "mic"]))
        XCTAssertFalse(DebugLaunch.isPreviewHost([:]))
        XCTAssertTrue(DebugLaunch.isPreviewHost(["XCODE_RUNNING_FOR_PREVIEWS": "1"]))
    }
}
