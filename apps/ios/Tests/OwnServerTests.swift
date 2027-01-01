import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// The address of a refinement server, and finding a speech language (AD-352).
@MainActor
final class OwnServerTests: XCTestCase {
    /// An iPhone runs no server, so the first address is the person's to enter; a saved one stays.
    func testAnOwnServerStartsWithoutAnAddressAndKeepsASavedOne() {
        var fresh = LLMConfig()
        fresh.selectOnPhone(.openAICompatible)
        XCTAssertEqual(fresh.baseURL, "")
        fresh.baseURL = "http://192.168.1.20:1234/v1"
        fresh.selectOnPhone(.openAI)
        fresh.selectOnPhone(.openAICompatible)
        XCTAssertEqual(fresh.baseURL, "http://192.168.1.20:1234/v1")

        // Emptied by its owner, it does not turn into this iPhone's address on the way back.
        fresh.baseURL = ""
        fresh.selectOnPhone(.openAI)
        fresh.selectOnPhone(.openAICompatible)
        XCTAssertEqual(fresh.baseURL, "")

        var saved = LLMConfig(kind: .openAICompatible)
        let address = saved.baseURL
        XCTAssertTrue(saved.pointsAtThisPhone)
        saved.selectOnPhone(.openAICompatible)
        saved.selectOnPhone(.none)
        saved.selectOnPhone(.openAICompatible)
        XCTAssertEqual(saved.baseURL, address)
    }

    /// The field saves every letter, and a server gets its own key only (AD-469).
    func testAnotherServerStartsWithoutTheKeyAndTheWayBackFindsIt() {
        let first = "http://192.168.1.20:1234/v1", second = "http://192.168.1.21:1234/v1"
        var config = LLMConfig(kind: .openAICompatible, baseURL: first)
        let account = config.keyRef
        func type(_ address: String) {
            for length in (0...config.baseURL.count).reversed() { config.changeServer(to: String(config.baseURL.prefix(length))) }
            for length in 0...address.count { config.changeServer(to: String(address.prefix(length))) }
        }
        type(second)
        XCTAssertEqual(config.keyRef, "llm.custom:http:192.168.1.21:1234")
        type(first)
        XCTAssertEqual(config.keyRef, account)
    }

    func testOnlyThisIPhonesAddressesAreCalledThat() {
        for (address, isPhone) in [("http://localhost:1234/v1", true), ("http://127.0.0.1:11434/v1", true), ("http://[::1]:8000/v1", true),
                                   ("http://LOCALHOST:1", true), ("http://192.168.1.20:1234/v1", false), ("https://example.com/v1", false), ("", false)] {
            XCTAssertEqual(LLMConfig(kind: .openAICompatible, baseURL: address).pointsAtThisPhone, isPhone, address)
            XCTAssertFalse(LLMConfig(kind: .openAI, baseURL: address).pointsAtThisPhone)
        }
    }

    /// AD-367: the exception iOS needs for the person's own network, and its question in every language. It also
    /// lets public numeric addresses through, which Glyvox refuses itself (`ServiceConsentsTests`).
    func testTheLocalNetworkExceptionAndItsQuestion() throws {
        let transport = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Bool])
        XCTAssertEqual(transport, ["NSAllowsLocalNetworking": true])
        let english = try XCTUnwrap(Bundle.main.infoDictionary?["NSLocalNetworkUsageDescription"] as? String)
        for language in ["es", "ja", "zh-Hans", "zh-Hant"] {
            let folder = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let said = Bundle(path: folder)?.localizedString(forKey: "NSLocalNetworkUsageDescription", value: "", table: "InfoPlist") ?? ""
            XCTAssertTrue(said.contains("LM Studio") && said != english, language)
        }
    }

    func testLanguagesAreFoundByEitherName() {
        let codes = ["", "ja", "es", "de"]
        XCTAssertEqual(SpeechLanguageView.matching(" ", in: codes), codes)
        XCTAssertEqual(SpeechLanguageView.matching("日本", in: codes), ["ja"])
        XCTAssertEqual(SpeechLanguageView.matching("ESPANOL", in: codes), ["es"])
        XCTAssertEqual(SpeechLanguageView.matching(SpeechLanguageView.label(for: "de"), in: codes), ["de"])
        XCTAssertEqual(SpeechLanguageView.matching("zzz", in: codes), [])
    }
}
