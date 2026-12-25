import AppKit
@testable import GlyvoxCore
import XCTest

/// Open at login (AD-241). Nothing here may reach macOS: every service is a double, and
/// `testIsolatedContainersNeverReachTheSystem` keeps isolated containers that way.
@MainActor
final class LoginItemTests: XCTestCase {
    /// Stands in for macOS: what it reports, what it was asked, and how it answers.
    @MainActor private final class FakeSystem {
        var state: LoginItem.State = .off
        var afterRegister: LoginItem.State? = .on
        var afterUnregister: LoginItem.State? = .off
        var error: Error?
        var calls: [String] = []

        var service: LoginItem.Service {
            LoginItem.Service(isSystem: false, state: { self.state }, register: {
                self.calls.append("register")
                if let state = self.afterRegister { self.state = state }
                if let error = self.error { throw error }
            }, unregister: {
                self.calls.append("unregister")
                if let state = self.afterUnregister { self.state = state }
                if let error = self.error { throw error }
            }, openSettings: { self.calls.append("settings") })
        }
    }

    /// AD-369: the row said only what turning it on does, so a new user met a shortcut that did
    /// nothing after a restart. Setup and Settings share this line.
    func testTheRowSaysWhatHappensWhenItIsOff() {
        XCTAssertEqual(LoginItemRow.detail(for: nil), "When off, open Glyvox after each restart to use your shortcut")
        let issues: [LoginItem.Issue] = [.needsApproval, .notInstalled, .failed]
        XCTAssertEqual(Set(issues.map { LoginItemRow.detail(for: $0) }).count, 3, "A problem still comes first")
    }

    private let refused = NSError(domain: "SMAppServiceErrorDomain", code: 1)

    func testIsolatedContainersNeverReachTheSystem() throws {
        XCTAssertTrue(LoginItem.Service.system.isSystem)
        let first = IsolatedContainer(), second = IsolatedContainer()
        defer { first.tearDown(); second.tearDown() }
        XCTAssertTrue(first.container.isolatedData)
        XCTAssertFalse(first.container.loginItem.usesSystem)
        XCTAssertTrue(first.container.loginItem.set(true))
        XCTAssertTrue(first.container.loginItem.isOn)
        second.container.loginItem.refresh()
        XCTAssertFalse(second.container.loginItem.isOn, "Each isolated container keeps its own answer")
        // Even the real service refuses from here: the test runner is not an installed app.
        XCTAssertFalse(LoginItem.canRegister(Bundle.main.bundleURL))
    }

    func testTheSystemsAnswerDecidesTheSwitch() {
        let system = FakeSystem()
        let item = LoginItem(service: system.service, canRegister: true)
        XCTAssertTrue(system.calls.isEmpty)
        XCTAssertTrue(item.set(true))
        XCTAssertTrue(item.isOn)

        // Turned off in System Settings: the switch follows, says where to allow it,
        // and asking again changes nothing while macOS refuses.
        system.state = .needsApproval
        item.refresh()
        XCTAssertFalse(item.isOn)
        XCTAssertEqual(item.issue, .needsApproval)
        (system.afterRegister, system.error) = (nil, refused)
        XCTAssertFalse(item.set(true))
        XCTAssertEqual(item.issue, .needsApproval)

        // Turned on again there.
        system.state = .on
        item.refresh()
        XCTAssertTrue(item.isOn)
        XCTAssertNil(item.issue)

        // "Already registered" is an error whose result is what was asked for.
        system.state = .off
        (system.afterRegister, system.error) = (.on, refused)
        XCTAssertTrue(item.set(true))
        XCTAssertNil(item.issue)

        // A change that did not happen is never shown as done.
        (system.afterUnregister, system.error) = (nil, refused)
        XCTAssertFalse(item.set(false))
        XCTAssertTrue(item.isOn)
        XCTAssertEqual(item.issue, .failed)
        item.refresh()
        XCTAssertEqual(item.issue, .failed, "Reading the same state again keeps the reason")
        (system.afterUnregister, system.error) = (.off, nil)
        XCTAssertTrue(item.set(false))
        XCTAssertNil(item.issue)

        system.afterRegister = nil
        XCTAssertFalse(item.set(true))
        XCTAssertEqual(item.issue, .failed)

        system.calls = []
        XCTAssertTrue(item.set(false), "Already off")
        XCTAssertEqual(system.calls, [], "An unchanged choice asks macOS for nothing")
    }

    func testOnlyAnInstalledCopyRegisters() {
        let home = URL(fileURLWithPath: "/Homes/someone", isDirectory: true)
        for path in ["/Applications/Glyvox.app", "/Applications/Tools/Glyvox.app", "/Homes/someone/Applications/Glyvox.app"] {
            XCTAssertTrue(LoginItem.canRegister(URL(fileURLWithPath: path), home: home), path)
        }
        for path in ["/Volumes/Glyvox/Glyvox.app", "/Volumes/External/Applications/Glyvox.app",
                     "/private/var/folders/x/AppTranslocation/1/d/Glyvox.app",
                     "/Homes/someone/Library/Developer/Xcode/DerivedData/glyvox/Build/Products/Debug/Glyvox.app",
                     "/Homes/someone/Downloads/Glyvox.app", "/Homes/other/Applications/Glyvox.app",
                     "/ApplicationsOld/Glyvox.app", "/Applications/../Volumes/Glyvox/Glyvox.app",
                     "/Applications/Xcode.app/Contents/Developer/usr/bin"] {
            XCTAssertFalse(LoginItem.canRegister(URL(fileURLWithPath: path), home: home), path)
        }
        XCTAssertFalse(LoginItem.canRegister(URL(fileURLWithPath: "/Volumes/Disk/me/Applications/Glyvox.app"),
                                             home: URL(fileURLWithPath: "/Volumes/Disk/me")), "A home folder on another disk")

        let system = FakeSystem()
        let item = LoginItem(service: system.service, canRegister: false)
        XCTAssertFalse(item.set(true))
        XCTAssertEqual(item.issue, .notInstalled)
        XCTAssertEqual(system.calls, [])
        // An entry from an earlier place can still be turned off.
        system.state = .on
        item.refresh()
        XCTAssertNil(item.issue)
        XCTAssertTrue(item.set(false))
        XCTAssertEqual(system.calls, ["unregister"])
    }

    func testAnApplicationsFolderLinkedToAnotherDiskIsRefused() throws {
        let root = TestScratch.directory.appendingPathComponent("login-item-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let elsewhere = root.appendingPathComponent("elsewhere/Glyvox.app"), home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Applications"),
                                                   withDestinationURL: elsewhere.deletingLastPathComponent())
        XCTAssertFalse(LoginItem.canRegister(home.appendingPathComponent("Applications/Glyvox.app"), home: home))
    }

    /// Setup leaves it off until the person turns it on. Were it to start on, that would
    /// reach only a new installation macOS has no answer for.
    func testSetupLeavesItOffAndShowsWhatIsAlreadySet() {
        let system = FakeSystem()
        let item = LoginItem(service: system.service, canRegister: true)
        XCTAssertFalse(item.suggestion(firstSetup: true), "The person turns it on")
        XCTAssertFalse(item.suggestion(firstSetup: false))
        XCTAssertTrue(item.suggestion(firstSetup: true, startsOn: true))
        XCTAssertFalse(item.suggestion(firstSetup: false, startsOn: true), "Someone who already uses Glyvox")
        system.state = .needsApproval
        item.refresh()
        XCTAssertFalse(item.suggestion(firstSetup: true, startsOn: true), "Turned off in System Settings before")
        system.state = .on
        item.refresh()
        XCTAssertTrue(item.suggestion(firstSetup: false), "Shows what is already set")
        XCTAssertFalse(LoginItem(service: FakeSystem().service, canRegister: false).suggestion(firstSetup: true, startsOn: true))
        XCTAssertEqual(system.calls, [], "Suggesting registers nothing")
    }

    func testResetRemovesIt() throws {
        let system = FakeSystem()
        let item = LoginItem(service: system.service, canRegister: true)
        try item.remove()
        XCTAssertEqual(system.calls, [], "Nothing to remove")
        for state in [LoginItem.State.on, .needsApproval] {
            system.calls = []
            system.state = state
            try item.remove()
            XCTAssertEqual(system.calls, ["unregister"])
            XCTAssertEqual(item.state, .off)
        }
        // Still opening at login fails the step, so Reset offers to try again. An entry
        // that only waits for approval never opens Glyvox and does not hold Reset up.
        (system.state, system.afterUnregister, system.error) = (.on, nil, refused)
        XCTAssertThrowsError(try item.remove())
        // Also when macOS reports no error (AD-346).
        system.error = nil
        XCTAssertThrowsError(try item.remove()) { XCTAssertTrue($0 is LoginItem.StillOpens) }
        system.state = .needsApproval
        XCTAssertNoThrow(try item.remove())
    }

    func testResettingTheAppIncludesTheLoginItem() async {
        let fixture = IsolatedContainer()
        defer { fixture.tearDown() }
        fixture.container.settings.asr = ASRConfig(kind: .openAI, language: "en")
        fixture.container.settings.llm = LLMConfig(kind: .none)
        XCTAssertTrue(fixture.container.loginItem.set(true))
        await fixture.container.performCleanup(.reset)
        XCTAssertNil(fixture.container.cleanup.error)
        XCTAssertEqual(fixture.container.cleanup.finishedScope, .reset)
        XCTAssertFalse(fixture.container.loginItem.isOn)
    }

    func testLaunchOrigin() {
        func open(_ property: OSType?, id: AEEventID = AEEventID(kAEOpenApplication)) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let property {
                event.setParam(NSAppleEventDescriptor(enumCode: property), forKeyword: AEKeyword(keyAEPropData))
            }
            return event
        }
        let login = OSType(keyAELaunchedAsLogInItem)
        XCTAssertEqual(LaunchOrigin.detect(arguments: ["glyvox"], event: open(login)), .login)
        XCTAssertEqual(LaunchOrigin.detect(arguments: ["glyvox"], event: open(nil)), .person)
        XCTAssertEqual(LaunchOrigin.detect(arguments: ["glyvox"], event: nil), .person)
        XCTAssertEqual(LaunchOrigin.detect(arguments: ["glyvox"], event: open(OSType(keyAELaunchedAsServiceItem))), .person)
        XCTAssertEqual(LaunchOrigin.detect(arguments: ["glyvox"], event: open(login, id: AEEventID(kAEReopenApplication))), .person)
        XCTAssertEqual(LaunchOrigin.detect(arguments: ["glyvox", "--background"], event: open(nil)), .command)

        XCTAssertEqual([LaunchOrigin.person, .command, .login].map(\.opensWindow), [true, false, false])
        XCTAssertEqual([LaunchOrigin.person, .command, .login].map(\.preloadsModels), [true, true, false])
    }

    private actor Loads {
        private(set) var count = 0
        func add() { count += 1 }
    }
    private struct Speech: Transcriber {
        let id: String
        let loads: Loads
        func isReady() async -> Bool { false }
        func prepare() async throws { await loads.add() }
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { throw CancellationError() }
    }

    /// Opening at login loads no model; the first dictation loads it, as after an idle unload.
    func testStartingWithoutPreloadingLoadsNoModel() async throws {
        for preloads in [false, true] {
            let loads = Loads()
            let fixture = IsolatedContainer(transcriber: { Speech(id: $0.engineID, loads: loads) })
            defer { fixture.tearDown() }
            fixture.container.settings.asr = ASRConfig(kind: .senseVoice)
            fixture.container.settings.llm = LLMConfig(kind: .none)
            fixture.container.models.start(preloadsSpeech: preloads)
            await fixture.container.models.speechLoadTask?.value
            let count = await loads.count
            XCTAssertEqual(count, preloads ? 1 : 0)
        }
    }
}
