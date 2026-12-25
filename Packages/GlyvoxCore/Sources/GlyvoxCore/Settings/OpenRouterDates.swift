import Foundation
import Observation

/// The day after which OpenRouter may remove a refinement model, as its public list states it
/// (`expiration_date`). These are OpenRouter's own dates: another host often goes on serving a
/// model after its maker stops, so they stay apart from `RefinementModelRetirement.all`.
///
/// OpenRouter is asked only after a dictation it refined has been delivered, when Glyvox has just
/// been in touch with it: one small request without a key that names the model, at most once a day.
/// Opening Glyvox asks nothing, and nothing waits for the answer or hears that there was none.
@MainActor @Observable
public final class OpenRouterDates {
    /// Asks for the day a model may be removed after; nil when OpenRouter states none.
    public typealias Fetch = @Sendable (String) async throws -> Date?

    /// One answer. Kept for a model without a date too, so it is not asked about again that day.
    struct Answer: Codable, Equatable {
        var lastDay: Date?
        var askedAt: Date
    }

    /// Outside the `settings.` keys, so an answer never counts as an existing setup. Reset All
    /// removes it with the preference domain.
    nonisolated static let key = "openRouter.modelDates"
    static let secondsBetweenAnswers: TimeInterval = 86_400
    static let secondsAfterFailure: TimeInterval = 3_600
    nonisolated static let timeout: TimeInterval = 15
    static let maximumAnswers = 20

    private(set) var answers: [String: Answer]
    /// Nil asks nothing: isolated data, tests and the iPhone app never reach OpenRouter for this.
    @ObservationIgnored public var fetch: Fetch?
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored private(set) var request: Task<Void, Never>?
    @ObservationIgnored private var failures: [String: Date] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        answers = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Answer].self, from: $0) } ?? [:]
    }

    /// A dictation this configuration refined has reached its destination. Returns at once.
    /// `isWelcome` is asked now and again when the answer arrives: one that comes while Glyvox
    /// quits or clears its data is dropped.
    func delivered(refinedBy config: LLMConfig, isWelcome: @escaping @MainActor () -> Bool) {
        let model = config.model, asked = now()
        guard let fetch, request == nil, config.kind == .openRouter, Self.url(for: model) != nil, isWelcome(),
              !Self.isWithin(Self.secondsBetweenAnswers, of: answers[model]?.askedAt, at: asked),
              !Self.isWithin(Self.secondsAfterFailure, of: failures[model], at: asked) else { return }
        request = Task(priority: .utility) { [weak self] in
            let result: Result<Date?, any Error>
            do { result = .success(try await OperationDeadline.run(seconds: Self.timeout) { try await fetch(model) }) }
            catch { result = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            self.request = nil
            guard isWelcome() else { return }
            switch result {
            case .success(let lastDay): self.save(Answer(lastDay: lastDay, askedAt: asked), for: model)
            case .failure: self.failures[model] = asked
            }
        }
    }

    /// Glyvox quits: what is still on its way is dropped.
    public func cancel() {
        request?.cancel()
        request = nil
    }

    private func save(_ answer: Answer, for model: String) {
        failures[model] = nil
        answers[model] = answer
        while answers.count > Self.maximumAnswers, let oldest = answers.min(by: { $0.value.askedAt < $1.value.askedAt }) {
            answers[oldest.key] = nil
        }
        if let data = try? JSONEncoder().encode(answers) { defaults.set(data, forKey: Self.key) }
    }

    #if DEBUG
    /// Isolated UI render data; asks nothing and saves nothing.
    public func setPreview(lastDay: Date, for model: String) { answers[model] = Answer(lastDay: lastDay, askedAt: now()) }
    #endif

    /// A clock set back must not stop the questions until it catches up.
    private static func isWithin(_ seconds: TimeInterval, of earlier: Date?, at now: Date) -> Bool {
        earlier.map { (0..<seconds).contains(now.timeIntervalSince($0)) } ?? false
    }

    // MARK: What to announce

    /// OpenRouter's date for one model.
    public struct Notice: Sendable, Equatable {
        public let title: String
        /// Midnight UTC of the last day OpenRouter promises the model for.
        public let lastDay: Date

        public func dateText(locale: Locale = .current) -> String {
            lastDay.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale, timeZone: .gmt))
        }
    }

    /// Only until the day is over. Afterwards nothing is said: OpenRouter may have found another
    /// host, and refinement itself reports a model that is gone.
    public func notice(for config: LLMConfig, at now: Date) -> Notice? {
        guard config.kind == .openRouter, let lastDay = answers[config.model]?.lastDay,
              now < lastDay.addingTimeInterval(86_400) else { return nil }
        return Notice(title: LLMConfig.readableModelName(config.model), lastDay: lastDay)
    }

    // MARK: The request

    /// Only the plain form of an OpenRouter ID, `author/model` with an optional `:variant`, ever
    /// becomes part of an address: the model field takes any text.
    nonisolated static func url(for model: String) -> URL? {
        guard model.count <= 200, !model.contains(".."),
              model.wholeMatch(of: /~?[A-Za-z0-9][A-Za-z0-9._\-]*\/[A-Za-z0-9][A-Za-z0-9._\-]*(:[A-Za-z0-9\-]+)?/) != nil else { return nil }
        return URL(string: "https://openrouter.ai/api/v1/model/\(model)")
    }

    /// OpenRouter's public details of one model. They need no key, and none is read.
    public nonisolated static let publicList: Fetch = { try await OpenRouterDates.lastDay(of: $0) }

    nonisolated static func lastDay(of model: String, session: URLSession? = nil) async throws -> Date? {
        guard let url = url(for: model) else { throw RefinerError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await (session ?? ProviderTransport.shared).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RefinerError.invalidResponse }
        return try decode(data)
    }

    /// Throws for anything but a day or a plain "none", so an unreadable date is never announced
    /// and never replaces an earlier answer.
    nonisolated static func decode(_ data: Data) throws -> Date? {
        struct Reply: Decodable {
            struct Model: Decodable {
                let lastDay: String?
                enum CodingKeys: String, CodingKey { case lastDay = "expiration_date" }
            }
            let data: Model
        }
        guard let text = try JSONDecoder().decode(Reply.self, from: data).data.lastDay else { return nil }
        // Written back, February 30 or a time of day would not read the same.
        let style = Date.ISO8601FormatStyle.iso8601.year().month().day()
        guard let date = try? style.parse(text), date.formatted(style) == text else { throw RefinerError.invalidResponse }
        return date
    }
}

extension AppSettings {
    /// OpenRouter's date for the model dictation refines with. None while nothing would refine.
    public func openRouterNotice(profiles: ProfileStore, at now: Date) -> OpenRouterDates.Notice? {
        guard effectiveProfile(profiles.activeProfile).usesLLM
                || AppRuleReadiness.setups(profiles: profiles, settings: self).contains(where: \.checksRefinement) else { return nil }
        return openRouterDates.notice(for: llm, at: now)
    }
}
