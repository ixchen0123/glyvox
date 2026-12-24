import Foundation
import GlyvoxCore
import XCTest

/// XCTest's principal class, created once before any test runs.
///
/// The app finds GlyvoxCore's resource bundle through `Bundle.main`. This test
/// bundle runs inside `xctest` and links GlyvoxCore as an embedded framework,
/// so neither `Bundle.main` nor the framework holds that bundle; Xcode copies it
/// into this bundle's Resources. SwiftPM's Debug resource accessor also searches
/// an explicit directory, set here before anything reads `Bundle.module`.
///
/// It also gives every test a model folder with nothing in it, and checks after each one
/// that this Mac's own is still out of reach (AD-350). `glyvox status` and the other
/// commands measure what is installed, so a test passed on a Mac that has the recommended
/// model and failed on one without it; tests that download and delete would change it.
final class TestBundleSetup: NSObject, XCTestObservation {
    override init() {
        super.init()
        TestModels.useEmptyFolder()
        XCTestObservationCenter.shared.addTestObserver(self)
        guard let resources = Bundle(for: TestBundleSetup.self).resourceURL,
              FileManager.default.fileExists(atPath: resources.appendingPathComponent("GlyvoxCore_GlyvoxCore.bundle").path)
        else { return }
        setenv("PACKAGE_RESOURCE_BUNDLE_PATH", resources.path, 1)
    }

    func testCaseWillStart(_ testCase: XCTestCase) {
        testCase.addTeardownBlock {
            guard TestModels.isThisMacs(LocalModels.root) else { return }
            TestModels.useEmptyFolder()
            XCTFail(Self.message)
        }
    }

    /// `tearDown` runs after the block above, and a finished test can no longer record a failure.
    func testCaseDidFinish(_ testCase: XCTestCase) {
        precondition(!TestModels.isThisMacs(LocalModels.root), "\(testCase.name): \(Self.message)")
    }

    private static let message = "The tests now reach this Mac's own speech models. Restore GLYVOX_E2E_MODEL_ROOT to what it was."
}

enum TestModels {
    /// Never created here. A test that needs files sets a folder of its own and restores this one.
    static let emptyFolder = TestScratch.directory.appendingPathComponent("glyvox-no-models-\(getpid())", isDirectory: true)

    static func useEmptyFolder() { setenv("GLYVOX_E2E_MODEL_ROOT", emptyFolder.path, 1) }

    /// Whether `folder` is in, or is, the installed app's data folder.
    static func isThisMacs(_ folder: URL) -> Bool {
        func path(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/" }
        return path(folder).hasPrefix(path(AppSettings.supportDirectory))
    }
}

final class TestModelsTests: XCTestCase {
    func testNoTestReachesThisMacsModels() {
        XCTAssertEqual(LocalModels.root.standardizedFileURL.path, TestModels.emptyFolder.standardizedFileURL.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: LocalModels.root.path), "A test wrote into the folder that stays empty")
        XCTAssertFalse(TestModels.isThisMacs(LocalModels.root))
        XCTAssertTrue(TestModels.isThisMacs(AppSettings.supportDirectory.appendingPathComponent("Models", isDirectory: true)))
        XCTAssertTrue(TestModels.isThisMacs(AppSettings.supportDirectory))
    }
}
