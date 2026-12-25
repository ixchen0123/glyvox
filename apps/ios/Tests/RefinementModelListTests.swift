import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// AD-351: a provider that was slow to answer kept Load Models waiting for the next one, and another
/// server's address kept the old list. Nothing connects here.
@MainActor
final class RefinementModelListTests: XCTestCase {
    func testAListThatArrivesAfterAnotherProviderWasChosenIsDropped() async {
        let (answers, answer) = AsyncStream.makeStream(of: [String].self)
        let list = RefinementModelList { config in
            guard config.kind == .openAI else { return ["second-model"] }
            for await models in answers { return models }
            return []
        }
        var first = LLMConfig(), second = LLMConfig()
        first.select(.openAI)
        second.select(.anthropic)
        let late = Task { await list.load(for: first) }
        for _ in 0..<10_000 where !list.isLoading { await Task.yield() }
        XCTAssertTrue(list.isLoading)

        list.clear()
        XCTAssertFalse(list.isLoading, "The next provider can load at once")
        await list.load(for: second)
        answer.yield(["first-model"])
        await late.value
        XCTAssertEqual(list.models, ["second-model"])
        XCTAssertNil(list.issue)
        XCTAssertFalse(list.isLoading)

        list.clear()
        XCTAssertEqual(list.models, [], "Another address starts without the old list")
    }

    /// AD-367: the connection to a server on the network is also where iOS asks about it.
    func testAServerIOSWontReachSaysWhereToAllowIt() async {
        let list = RefinementModelList { _ in throw URLError(.notConnectedToInternet) }
        let failed = "The models could not be loaded. You can type a model name instead."
        await list.load(for: LLMConfig(kind: .openAICompatible, baseURL: RefinementSettingsView.exampleServer))
        XCTAssertEqual(list.issue, failed + " Can’t reach your server. In iPhone Settings → Privacy & Security → Local Network, turn on Glyvox. Then check that the iPhone is on the server’s network.")
        await list.load(for: LLMConfig(kind: .openAI))
        XCTAssertEqual(list.issue, failed + " Could not reach the provider. Check your internet connection and try again.")
    }

    /// AD-367: the request would carry the key across the internet unencrypted.
    func testAPublicAddressOverPlainHTTPIsNeverAsked() async {
        let list = RefinementModelList { _ in XCTFail("asked"); return [] }
        await list.load(for: LLMConfig(kind: .openAICompatible, baseURL: "http://8.8.8.8:1234/v1"))
        XCTAssertEqual(list.issue, OwnServerConnection.httpsNeeded)
        XCTAssertFalse(list.isLoading)
    }

    func testWithoutAListItSaysWhy() async {
        var answers: [Result<[String], any Error>] = [.success([]), .failure(RefinerError.http(status: 401, body: "")), .success(["model"])]
        let list = RefinementModelList { _ in try answers.removeFirst().get() }
        await list.load(for: LLMConfig())
        XCTAssertEqual(list.issue, "The provider listed no models.")
        await list.load(for: LLMConfig())
        XCTAssertEqual(list.issue, "The provider rejected this API key. Check it, then load the models again.")
        await list.load(for: LLMConfig())
        XCTAssertNil(list.issue)
        XCTAssertEqual(list.models, ["model"])
    }
}
