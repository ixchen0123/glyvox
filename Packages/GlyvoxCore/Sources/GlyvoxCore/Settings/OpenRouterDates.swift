import Foundation
import Observation

/// The day after which OpenRouter may remove a speech or refinement model, as its public list states
/// it (`expiration_date`). These are OpenRouter's own dates: another host often goes on serving a
/// model after its maker stops, so they stay apart from `RefinementModelRetirement.all` and
/// `SpeechModelRetirement.all`.
///
/// OpenRouter is asked only after a dictation it transcribed or refined has been delivered, when
/// Glyvox has just been in touch with it: one small request without a key that names the model, at
/// most once a day for each. Opening Glyvox asks nothing, and nothing waits for the answer or hears
/// that there was none. The speech catalogue Models reads anyway states the same dates (AD-391).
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
    /// From the speech catalogue, until Glyvox quits.
    private(set) var listed: [String: Answer] = [:]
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

    /// A dictation these configurations transcribed or refined has reached its destination. Returns
    /// at once. `isWelcome` is asked now and again when an answer arrives: one that comes while
    /// Glyvox quits or clears its data is dropped.
    func delivered(transcribedBy asr: ASRConfig? = nil, refinedBy llm: LLMConfig? = nil, isWelcome: @escaping @MainActor () -> Bool) {
        let asked = now()
        let used = [asr?.kind == .openRouter ? asr?.speechModelID : nil, llm?.kind == .openRouter ? llm?.model : nil]
        let due = used.compactMap { $0 }.filter { model in
            Self.url(for: model) != nil && !Self.isWithin(Self.secondsBetweenAnswers, of: known(model)?.askedAt, at: asked)
                && !Self.isWithin(Self.secondsAfterFailure, of: failures[model], at: asked)
        }
        guard let fetch, request == nil, !due.isEmpty, isWelcome() else { return }
        request = Task(priority: .utility) { [weak self] in
            for model in due {
                let result: Result<Date?, any Error>
                do { result = .success(try await OperationDeadline.run(seconds: Self.timeout) { try await fetch(model) }) }
                catch { result = .failure(error) }
                guard let self, !Task.isCancelled else { return }
                guard isWelcome() else { break }
                switch result {
                case .success(let lastDay): self.save(Answer(lastDay: lastDay, askedAt: asked), for: model)
                case .failure: self.failures[model] = asked
                }
            }
            self?.request = nil
        }
    }

    /// Models has read OpenRouter's speech catalogue, dates included, so those models need no
    /// question of their own that day. Kept in memory only: most of them are never used.
    public func learned(from models: [SpeechModelInfo]) {
        let read = now()
        for model in models {
            if let lastDay = model.openRouterLastDay { listed[model.id] = Answer(lastDay: lastDay, askedAt: read) }
        }
    }

    /// The newest answer about a model.
    private func known(_ model: String) -> Answer? {
        [answers[model], listed[model]].compactMap { $0 }.max { $0.askedAt < $1.askedAt }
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
        /// When OpenRouter last said so.
        public let askedAt: Date

        public func dateText(_ style: Date.FormatStyle.DateStyle = .long, locale: Locale = .current) -> String {
            lastDay.formatted(Date.FormatStyle(date: style, time: .omitted, locale: locale, timeZone: .gmt))
        }
    }

    /// The date of a speech model in use, and where to choose another.
    public struct SpeechNotice: Sendable, Equatable, Identifiable {
        public let model: String
        public let notice: Notice
        public let use: SpeechModelRetirementNotice.Use
        public var id: String { "\(use == .appDefault ? "default" : "profiles")/\(model)" }
    }

    /// Only until the day is over. Afterwards nothing is said: OpenRouter may have found another
    /// host, and dictation itself reports a model that is gone.
    public func notice(for config: LLMConfig, at now: Date) -> Notice? {
        config.kind == .openRouter ? notice(config.model, title: LLMConfig.readableModelName(config.model), at: now) : nil
    }

    public func notice(for config: ASRConfig, at now: Date) -> Notice? {
        config.kind == .openRouter ? notice(config.speechModelID, title: config.modelDisplayName, at: now) : nil
    }

    private func notice(_ model: String, title: String, at now: Date) -> Notice? {
        guard let answer = known(model), let lastDay = answer.lastDay, !Self.isOver(lastDay, at: now) else { return nil }
        return Notice(title: title, lastDay: lastDay, askedAt: answer.askedAt)
    }

    private static func isOver(_ lastDay: Date, at now: Date) -> Bool { now >= lastDay.addingTimeInterval(86_400) }

    /// Whether OpenRouter states a day of its own, which replaces the one its model's maker announced.
    public func statesDay(for kind: ASRProviderKind, model: String) -> Bool {
        kind == .openRouter && known(model)?.lastDay != nil
    }

    /// Names a model that OpenRouter no longer finds once its day is over. Before that, a missing
    /// model usually means that the account may not use it.
    func explained(_ error: any Error, by config: ASRConfig) -> any Error {
        let model = config.speechModelID
        guard config.kind == .openRouter, let lastDay = known(model)?.lastDay, Self.isOver(lastDay, at: now()),
              case TranscriberError.http(let status, let body) = error,
              SpeechModelRetirement.isMissing(model, status: status, body: body) else { return error }
        return TranscriberError.modelRetired(config.modelDisplayName)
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
        return try day(JSONDecoder().decode(Reply.self, from: data).data.lastDay)
    }

    nonisolated static func day(_ text: String?) throws -> Date? {
        guard let text else { return nil }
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

    /// OpenRouter's dates for the speech models in use: the app default when a profile uses it, then
    /// every bound model. All profiles count, as in `SpeechModelRetirementNotice.current`.
    public func openRouterSpeechNotices(profiles: ProfileStore, at now: Date) -> [OpenRouterDates.SpeechNotice] {
        var notices: [OpenRouterDates.SpeechNotice] = []
        if profiles.profiles.contains(where: { $0.speechModel == nil }), let notice = openRouterDates.notice(for: asr, at: now) {
            notices.append(.init(model: asr.speechModelID, notice: notice, use: .appDefault))
        }
        let bound = SpeechModelRetirementNotice.bound(profiles: profiles, settings: self)
        var seen = Set<String>()
        for (_, config) in bound {
            guard let notice = openRouterDates.notice(for: config, at: now), seen.insert(config.speechModelID).inserted else { continue }
            let names = bound.filter { $0.config.kind == .openRouter && $0.config.speechModelID == config.speechModelID }.map(\.name)
            notices.append(.init(model: config.speechModelID, notice: notice, use: .profiles(names)))
        }
        return notices
    }
}
