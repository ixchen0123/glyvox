import Foundation
@testable import GlyvoxCore
import XCTest

/// The model folder of the Core tests: one that does not exist and cannot be created, so no
/// test measures, downloads into or deletes this Mac's own models (AD-350). A run that names a
/// folder in GLYVOX_E2E_MODEL_ROOT keeps it; only that makes the tests with real models run.
///
/// The App tests do the same in `TestBundleSetup`. A package's test bundle cannot name a
/// principal class, so dyld calls `useTestModelFolder` when it loads this bundle.
enum TestModelFolder {
    private static let variable = "GLYVOX_E2E_MODEL_ROOT"
    private static let empty = "/var/empty/glyvox-no-models"

    /// The folder this run was told to use, or nil. Tests with real models ask here: the variable is always set.
    static let chosen = ProcessInfo.processInfo.environment[variable].flatMap { $0.hasPrefix("/") ? $0 : nil }

    fileprivate static func install() {
        if chosen == nil { setenv(variable, empty, 1) }
        XCTestObservationCenter.shared.addTestObserver(Watch(path: LocalModels.root.path))
    }

    private final class Watch: NSObject, XCTestObservation {
        private let path: String
        init(path: String) { self.path = path }

        func testCaseWillStart(_ testCase: XCTestCase) {
            let path = path
            testCase.addTeardownBlock {
                guard LocalModels.root.path != path else { return }
                setenv(TestModelFolder.variable, path, 1)
                XCTFail(TestModelFolder.message)
            }
        }

        /// `tearDown` runs after the block above, and a finished test can no longer record a failure.
        func testCaseDidFinish(_ testCase: XCTestCase) {
            precondition(LocalModels.root.path == path, "\(testCase.name): \(TestModelFolder.message)")
        }
    }

    private static let message = "The test left another model folder behind. Restore GLYVOX_E2E_MODEL_ROOT to what it was."
}

@section("__DATA,__mod_init_func") @used
private let useTestModelFolder: @convention(c) () -> Void = { TestModelFolder.install() }

final class TestModelFolderTests: XCTestCase {
    func testNoTestReachesThisMacsModels() {
        XCTAssertEqual(LocalModels.root.path, TestModelFolder.chosen ?? "/var/empty/glyvox-no-models")
        guard TestModelFolder.chosen == nil else { return }
        XCTAssertFalse(FileManager.default.fileExists(atPath: LocalModels.root.path))
        XCTAssertThrowsError(try FileManager.default.createDirectory(at: LocalModels.root, withIntermediateDirectories: true))
    }
}
