import GlyvoxCore
import XCTest

final class ExperimentalFeatureTests: XCTestCase {
    @MainActor func testLocalOptIn() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = directory.appendingPathComponent("preferences").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let features = ExperimentalFeatures(defaults: defaults)
        for feature in ExperimentalFeature.allCases {
            XCTAssertFalse(features[feature])
            features[feature] = true
            let restored = ExperimentalFeatures(defaults: UserDefaults(suiteName: suite))
            for other in ExperimentalFeature.allCases { XCTAssertEqual(restored[other], feature == other) }
            XCTAssertFalse(ExperimentalFeatures(defaults: nil)[feature])
            features[feature] = false
            XCTAssertFalse(ExperimentalFeatures(defaults: defaults)[feature])
            XCTAssertNil(defaults.object(forKey: ExperimentalFeatures.storageKey))
        }
        for invalid in ["retired", ["retired"], [1], true] as [Any] {
            defaults.set(invalid, forKey: ExperimentalFeatures.storageKey)
            let restored = ExperimentalFeatures(defaults: defaults)
            for feature in ExperimentalFeature.allCases { XCTAssertFalse(restored[feature]) }
        }
    }

    func testSpeakerImport() {
        for engine in [MediaConfiguration.Engine.local, .soniox] {
            for allowed in [false, true] {
                for selected in [false, true] {
                    for plain in [false, true] {
                        var config = MediaConfiguration(engine: engine, identifySpeakers: selected)
                        config.expectedSpeakerCount = 3
                        let job = config.forImport(textOnly: plain, allowSpeakers: allowed)
                        let identify = allowed && selected && !plain
                        XCTAssertEqual(job.identifySpeakers, identify)
                        XCTAssertEqual(job.expectedSpeakerCount, identify && engine == .local ? 3 : nil)
                        XCTAssertEqual(config.identifySpeakers, selected)
                        XCTAssertEqual(config.expectedSpeakerCount, 3)
                    }
                }
            }
        }
    }

    func testSpeakerResume() {
        var doc = TranscriptDocument(recordingID: "fixture", title: "Meeting",
                                     configuration: MediaConfiguration(identifySpeakers: true))
        doc.speakerNames = ["1": "A"]
        let original = doc
        XCTAssertTrue(doc.resumeWithoutSpeakers(allowSpeakers: false))
        XCTAssertFalse(doc.resumeWithoutSpeakers(allowSpeakers: true))
        XCTAssertEqual(doc, original)
        doc.configuration.engine = .soniox
        doc.remoteFileID = "file"
        XCTAssertTrue(doc.resumeWithoutSpeakers(allowSpeakers: false))
        doc.remoteJobID = "submitted"
        XCTAssertFalse(doc.resumeWithoutSpeakers(allowSpeakers: false))
        doc.remoteJobID = nil
        doc.configuration.identifySpeakers = false
        XCTAssertFalse(doc.resumeWithoutSpeakers(allowSpeakers: false))
    }
}
