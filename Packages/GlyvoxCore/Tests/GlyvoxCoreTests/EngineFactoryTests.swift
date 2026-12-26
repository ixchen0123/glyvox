import XCTest
@testable import GlyvoxCore

final class EngineFactoryTests: XCTestCase {
    /// The UI looks up load state by `ASRConfig.engineID`; it must match the id
    /// of the transcriber the factory actually builds.
    @MainActor
    func testEngineIDMatchesTranscriberID() async {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
        for kind in ASRProviderKind.allCases {
            let config = ASRConfig(kind: kind)
            let engine = await factory.transcriber(for: config)
            XCTAssertEqual(engine.id, config.engineID, "\(kind)")
        }
    }

    /// AD-423: an engine that is ready is never loaded or retired, so two requests to one online
    /// service cannot stop each other.
    @MainActor
    func testOnlineEnginesAreAlwaysReady() async {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
        for kind in ASRProviderKind.allCases where !kind.isLocal {
            let engine = await factory.transcriber(for: ASRConfig(kind: kind, model: "fixture-model"))
            XCTAssertFalse(engine is CredentialFailureEngine, "\(kind)")
            let isReady = await engine.isReady()
            XCTAssertTrue(isReady, "\(kind)")
        }
    }

    @MainActor
    func testLocalEnginesAreCachedPerModel() async {
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
        let a = await factory.transcriber(for: ASRConfig(kind: .qwen3, qwen3Model: "org/a"))
        let a2 = await factory.transcriber(for: ASRConfig(kind: .qwen3, qwen3Model: "org/a"))
        let b = await factory.transcriber(for: ASRConfig(kind: .qwen3, qwen3Model: "org/b"))
        XCTAssertTrue((a as AnyObject) === (a2 as AnyObject))
        XCTAssertFalse((a as AnyObject) === (b as AnyObject))
    }
}
