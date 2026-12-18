import GlyvoxCore
import XCTest

@MainActor
final class RetiredTelemetryDataTests: XCTestCase {
    func testRemovesOnlyTheRetiredSDKFoldersInsideTheGivenRoots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-retired-telemetry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("Application Support"), caches = root.appendingPathComponent("Caches")
        let bundle = "com.ixchen.glyvox"
        let queue = support.appendingPathComponent(bundle).appendingPathComponent("phc_TestOnly0123456789")
        let other = support.appendingPathComponent(bundle).appendingPathComponent("keep.json")
        let lookalike = support.appendingPathComponent(bundle).appendingPathComponent("phc_not-a-token")
        let crash = caches.appendingPathComponent("com.plausiblelabs.crashreporter.data").appendingPathComponent(bundle)
        let otherCrash = caches.appendingPathComponent("com.plausiblelabs.crashreporter.data").appendingPathComponent("com.example.other")
        for directory in [queue, lookalike, crash, otherCrash] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: other)

        RetiredTelemetryData.remove(bundleID: "../x", support: support, caches: caches)
        XCTAssertTrue(FileManager.default.fileExists(atPath: queue.path), "An unsafe bundle ID removes nothing")

        RetiredTelemetryData.remove(bundleID: bundle, support: support, caches: caches)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: crash.path))
        for kept in [other, lookalike, otherCrash] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), kept.lastPathComponent)
        }
    }

    func testSettingsDropTheRetiredConsentAnswer() throws {
        let suite = "glyvox-retired-consent-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("granted", forKey: "telemetry.consent")
        _ = AppSettings(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "telemetry.consent"))
    }
}
