import Foundation

/// XCTest's principal class, created once before any test runs.
///
/// The app finds GlyvoxCore's resource bundle through `Bundle.main`. This test
/// bundle runs inside `xctest` and links GlyvoxCore as an embedded framework,
/// so neither `Bundle.main` nor the framework holds that bundle; Xcode copies it
/// into this bundle's Resources. SwiftPM's Debug resource accessor also searches
/// an explicit directory, set here before anything reads `Bundle.module`.
///
/// It also gives every test a model folder with nothing in it. `glyvox status` and the
/// other commands measure what is installed, so a test passed on a Mac that has the
/// recommended model and failed on one without it (AD-350).
final class TestBundleSetup: NSObject {
    override init() {
        super.init()
        setenv("GLYVOX_E2E_MODEL_ROOT", TestScratch.directory.appendingPathComponent("glyvox-no-models-\(getpid())").path, 0)
        guard let resources = Bundle(for: TestBundleSetup.self).resourceURL,
              FileManager.default.fileExists(atPath: resources.appendingPathComponent("GlyvoxCore_GlyvoxCore.bundle").path)
        else { return }
        setenv("PACKAGE_RESOURCE_BUNDLE_PATH", resources.path, 1)
    }
}
