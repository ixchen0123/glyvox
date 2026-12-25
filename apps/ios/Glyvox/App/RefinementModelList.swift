import GlyvoxCore
import Foundation
import Observation

/// The models the chosen provider lists. A list asked for before the provider or its address changed
/// is dropped, and never keeps the next one waiting (AD-351).
@MainActor
@Observable
final class RefinementModelList {
    typealias Fetch = (LLMConfig) async throws -> [String]

    private(set) var models: [String] = []
    /// Why there is no list.
    private(set) var issue: String?
    private(set) var isLoading = false
    @ObservationIgnored private var request = 0
    @ObservationIgnored private let fetch: Fetch

    /// Tests pass a provider that answers when told to.
    init(fetch: @escaping Fetch = { try await ModelCatalog.refinementModels(for: $0, timeout: 10) }) { self.fetch = fetch }

    /// Forgets the list, and the answer that is still on its way.
    func clear() {
        request += 1
        models = []
        issue = nil
        isLoading = false
    }

    func load(for config: LLMConfig) async {
        clear()
        // The request would carry the key over the internet unencrypted, or reach only the iPhone.
        if let problem = OnlineService(config)?.addressProblem {
            issue = problem
            return
        }
        let current = request
        isLoading = true
        var listed: [String] = [], failure: String?
        do {
            listed = try await fetch(config)
            if listed.isEmpty { failure = String(localized: "The provider listed no models.") }
        } catch {
            failure = PhoneFailure.modelList(error, from: config)
        }
        guard current == request else { return }
        models = listed
        issue = failure
        isLoading = false
    }

    #if DEBUG
    /// A failure or a list for simulator screenshots (`DebugFailure`).
    func debugShow(issue: String) { self.issue = issue }
    func debugShow(models: [String]) { self.models = models }
    #endif
}
