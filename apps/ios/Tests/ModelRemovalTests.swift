import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// Deleting a downloaded speech model on iPhone (AD-352). The tests replace the deletion itself, so
/// no model file is touched.
@MainActor
final class ModelRemovalTests: XCTestCase {
    private var container: MobileContainer!
    private let small = MediaConfiguration.selecting("gguf:whisper-small")
    private let base = MediaConfiguration.selecting("gguf:whisper-base")
    private let sense = MediaConfiguration.selecting("gguf:sensevoice-small")

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glyvox-Removal-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        container = MobileContainer(defaults: defaults, directory: folder)
        container.settings.asr = small.asr
        container.transcribe.configuration = base
    }

    private func delete(_ configuration: MediaConfiguration) async -> (removed: [String], error: (any Error)?) {
        var removed: [String] = []
        do {
            try await container.deleteModel(configuration.asr) { removed.append($0.engineID) }
            return (removed, nil)
        } catch { return (removed, error) }
    }

    func testAModelInUseStaysAndSaysWhoUsesIt() async throws {
        for (model, reason) in [(small, ModelDeletionBlock.dictation), (base, .transcribe)] {
            let result = await delete(model)
            XCTAssertEqual(result.removed, [])
            XCTAssertEqual(result.error as? ModelDeletionBlock, reason)
        }
        let unused = await delete(sense)
        XCTAssertEqual(unused.removed, [sense.asr.engineID])
        XCTAssertNil(unused.error)
        // Once dictation uses another one, the first can go.
        container.settings.asr = sense.asr
        let former = await delete(small)
        XCTAssertEqual(former.removed, [small.asr.engineID])
    }

    func testAModelThatIsLoadingOrStillInMemoryStays() async throws {
        for state in [EngineLoadState.loading, .ready] {
            container.engineStatus.setPreviewState(sense.asr.engineID, state)
            let result = await delete(sense)
            XCTAssertEqual(result.removed, [], "\(state)")
            XCTAssertEqual(result.error as? ModelDeletionBlock, .busy)
        }
    }

    func testAFailedDeletionIsReported() async throws {
        do {
            try await container.deleteModel(sense.asr) { _ in throw CocoaError(.fileWriteNoPermission) }
            XCTFail("The failure has to reach the page")
        } catch { XCTAssertTrue(error is CocoaError) }
    }
}

private extension MediaConfiguration {
    static func selecting(_ id: String) -> MediaConfiguration {
        var configuration = MediaConfiguration()
        configuration.engine = .local
        configuration.selectModelChoice(id)
        return configuration
    }
}
