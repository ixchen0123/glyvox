import Foundation
import os

/// A recording or its result at a speech provider (AD-324). It holds an ID only. The kind
/// decides the address, the key and how long the provider keeps it, so an edited list can
/// send a key nowhere else.
struct CloudCopy: Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case sonioxJob, sonioxFile, assemblyAIJob, speechmaticsJob, geminiFile
    }
    let kind: Kind
    let id: String

    init(_ kind: Kind, _ id: String) { self.kind = kind; self.id = id }

    /// Nil for anything that is not an ID of this kind.
    var url: URL? {
        switch kind {
        case .sonioxJob: uuid.flatMap { URL(string: "https://api.soniox.com/v1/transcriptions/\($0)") }
        case .sonioxFile: uuid.flatMap { URL(string: "https://api.soniox.com/v1/files/\($0)") }
        case .assemblyAIJob: uuid.flatMap { URL(string: "https://api.assemblyai.com/v2/transcript/\($0)") }
        // Without `force` a job that still runs is refused.
        case .speechmaticsJob:
            CloudSpeechResources.isResourceID(id) ? URL(string: "https://eu1.asr.api.speechmatics.com/v2/jobs/\(id)?force=true") : nil
        case .geminiFile:
            Self.isGeminiFile(id) ? URL(string: "https://generativelanguage.googleapis.com/v1beta/\(id)") : nil
        }
    }
    private var uuid: String? { UUID(uuidString: id) == nil ? nil : id }

    static func isGeminiFile(_ name: String) -> Bool {
        name.hasPrefix("files/") && CloudSpeechResources.isResourceID(String(name.dropFirst(6)))
    }

    var provider: ASRProviderKind {
        switch kind {
        case .sonioxJob, .sonioxFile: .soniox
        case .assemblyAIJob: .assemblyAI
        case .speechmaticsJob: .speechmatics
        case .geminiFile: .gemini
        }
    }

    /// The provider deletes it by itself after this many days (checked 2026-12-24; sources in
    /// docs/transcription-apis.md), so later tries have nothing left to delete.
    var daysKept: Int {
        switch provider {
        case .gemini: 2
        case .speechmatics: 7
        default: 30
        }
    }

    func deletion(key: String, deadline: Date) throws -> URLRequest {
        guard let url else { throw TranscriberError.invalidResponse }
        return switch provider {
        case .assemblyAI: try CloudSpeechResources.request(url, method: "DELETE", key: key, prefix: "", deadline: deadline)
        case .gemini: try CloudSpeechResources.request(url, method: "DELETE", key: key, header: "x-goog-api-key", prefix: "", deadline: deadline)
        default: try CloudSpeechResources.request(url, method: "DELETE", key: key, deadline: deadline)
        }
    }
}

/// The copies at speech providers that Glyvox still has to delete (AD-324). One is listed as
/// soon as its ID is known and leaves the list once the provider says it is gone, so a crash, a
/// lost connection or a job still running only delays the deletion. No text, audio or key is saved.
public actor CloudCopies {
    enum Outcome: Equatable, Sendable {
        case gone
        /// The provider answered and kept it, as Soniox does while a job runs.
        case refused
        /// No answer, so nothing is known.
        case unanswered
    }

    private struct Entry: Codable {
        var copy: CloudCopy
        var since: Date
        /// Refusals. Tries without an answer do not count: being offline is no reason to give up.
        var refusals = 0
        var next: Date
    }
    private struct Saved: Codable {
        var version = 1
        var copies: [RawJSON]
    }

    static let maximumRefusals = 12
    /// After a try without an answer, or without a key that can be read silently.
    static let unansweredDelay: TimeInterval = 15 * 60
    /// A cancelled job is often still running; it ends within a minute or two.
    static func delay(afterRefusals count: Int) -> TimeInterval {
        [60, 5 * 60, 30 * 60, 2 * 60 * 60, 6 * 60 * 60][safe: count - 1] ?? maximumDelay
    }
    private static let maximumDelay: TimeInterval = 24 * 60 * 60
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "cloud-speech")

    private let file: URL?
    private let credentialReader: @Sendable (String) throws -> String?
    private let http: TranscriptionHTTP
    private let clock: CloudSpeechClock
    private var entries: [Entry] = []
    /// Kinds a newer version added. They stay in the file for it.
    private var unknown: [RawJSON] = []
    /// A transcription or a try is using these.
    private var inUse: Set<CloudCopy> = []
    /// Whether the file holds the list as it is now.
    private var isSaved = false
    /// False while a file that is there could not be read. It may name copies that are not in
    /// `entries`, so nothing replaces it, and every use of the list tries to read it again (AD-358).
    private var isLoaded = false
    private var isClosed = false
    private var timer: Task<Void, Never>?
    /// The one task that deletes what is due, however many dictations end meanwhile (AD-325).
    private(set) var worker: Task<Void, Never>?

    /// `file` is nil for a copy of the app that does not own the data folder.
    /// `credentialReader` must never ask the person for access.
    public init(file: URL?, credentialReader: @escaping @Sendable (String) throws -> String? = { try Keychain.read($0) }) {
        self.init(file: file, credentialReader: credentialReader, session: nil, clock: .live)
    }
    init(file: URL?, credentialReader: @escaping @Sendable (String) throws -> String?, session: URLSession?, clock: CloudSpeechClock) {
        self.file = file; self.credentialReader = credentialReader
        http = TranscriptionHTTP(session: session); self.clock = clock
    }

    /// Goes on with what an earlier run left. Call once the data folder may be used.
    public func start() { load(); schedule() }

    /// Lists a copy a transcription has just made. That transcription says when it is done with it.
    func add(_ copy: CloudCopy) {
        guard !isClosed, copy.url != nil else { return }
        load()
        inUse.insert(copy)
        guard !entries.contains(where: { $0.copy == copy }) else { return }
        entries.append(Entry(copy: copy, since: clock.now(), next: clock.now()))
        save()
    }

    /// Takes over the copies of a transcription that is done with them, so its text does not wait
    /// for their deletion (AD-325). False when they are not all in the file: after a crash nobody
    /// would know their IDs, so the transcription must delete them before it ends.
    func release(_ copies: [CloudCopy]) -> Bool {
        guard !isClosed, isSaved, copies.allSatisfy({ copy in entries.contains { $0.copy == copy } }) else { return false }
        for index in entries.indices where copies.contains(entries[index].copy) {
            inUse.remove(entries[index].copy)
            entries[index].next = clock.now()
        }
        deleteDue()
        return true
    }

    /// Lists and releases the copies of a finished transcript, which named them until now (AD-353).
    /// False when they are not all in the file: then none is listed and the transcript keeps their IDs.
    func takeOver(_ copies: [CloudCopy]) -> Bool {
        guard !isClosed, copies.allSatisfy({ $0.url != nil }) else { return false }
        load()
        let new = copies.filter { copy in !entries.contains { $0.copy == copy } }
        entries += new.map { Entry(copy: $0, since: clock.now(), next: clock.now()) }
        save()
        if release(copies) { return true }
        entries.removeAll { new.contains($0.copy) }
        return false
    }

    func tried(_ copy: CloudCopy, _ outcome: Outcome) {
        inUse.remove(copy)
        guard !isClosed, let index = entries.firstIndex(where: { $0.copy == copy }) else { return }
        switch outcome {
        case .gone: entries.remove(at: index)
        case .unanswered: entries[index].next = clock.now().addingTimeInterval(Self.unansweredDelay)
        case .refused:
            entries[index].refusals += 1
            if entries[index].refusals >= Self.maximumRefusals {
                Self.log.warning("\(copy.provider.rawValue, privacy: .public) keeps refusing to delete a copy; it is left to the provider")
                entries.remove(at: index)
            } else { entries[index].next = clock.now().addingTimeInterval(Self.delay(afterRefusals: entries[index].refusals)) }
        }
        save()
        schedule()
    }

    /// Tries everything listed now, as when the person removes their data.
    public func deleteNow() async {
        load()
        await run(entries.map(\.copy))
    }

    /// Reset removes the keys this needs: tries once more, forgets the list and writes nothing
    /// again. Returns what to tell the person about each provider that may still hold a copy.
    public func finishForReset() async -> [String] {
        load()
        // Everything at once: each try ends within two seconds. That includes a copy another try or
        // a cancelled dictation still holds. Deleting it twice does no harm, and skipping it would
        // leave its deletion to a key that is about to go.
        await withTaskGroup(of: Void.self) { group in
            for kinds in Dictionary(grouping: entries.map(\.copy), by: \.provider).values {
                group.addTask { await self.run(kinds, until: Date().addingTimeInterval(10), takesOver: true) }
            }
        }
        isClosed = true
        timer?.cancel(); timer = nil
        let left = Set(entries.map(\.copy.provider)).sorted { $0.rawValue < $1.rawValue }
        let days = Dictionary(entries.map { ($0.copy.provider, $0.copy.daysKept) }, uniquingKeysWith: max)
        entries = []; unknown = []
        return left.map { provider in
            let name = provider.preset?.name ?? provider.rawValue
            return String(localized: "Glyvox could not delete a copy of a recording at \(name). \(name) deletes it by itself within \(days[provider] ?? 30) days.", bundle: .module)
        }
    }

    // MARK: - Trying again

    private func schedule() {
        timer?.cancel(); timer = nil
        // The worker comes back here when it is done.
        // A list that could not be read may name copies that are due.
        let unread = isLoaded ? nil : clock.now().addingTimeInterval(Self.unansweredDelay)
        guard !isClosed, worker == nil, let next = (entries.filter { !inUse.contains($0.copy) }.map(\.next) + [unread].compactMap(\.self)).min() else { return }
        // A clock that was set back must not put a try off for longer than any delay.
        let wait = min(max(0, next.timeIntervalSince(clock.now())), Self.maximumDelay)
        let sleep = clock.sleep
        timer = Task { [weak self] in
            do { try await sleep(wait) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.timerFired()
        }
    }

    private func timerFired() {
        timer = nil
        load()
        deleteDue()
        schedule()
    }

    private func deleteDue() {
        guard worker == nil, !isClosed else { return }
        // Its own task: neither the timer nor a cancelled dictation may cancel it.
        worker = Task {
            // Every try moves its copy to a later time or off the list, so this ends.
            while !isClosed, !due.isEmpty { await runDue() }
            worker = nil
            schedule()
        }
    }

    private var due: [CloudCopy] {
        let limit = clock.now()
        return entries.filter {
            !inUse.contains($0.copy) && ($0.next <= limit || $0.next.timeIntervalSince(limit) > Self.maximumDelay)
        }.map(\.copy)
    }

    func runDue() async { await run(due) }

    private func run(_ copies: [CloudCopy], until end: Date = .distantFuture, takesOver: Bool = false) async {
        // A job goes before the file it reads.
        for copy in copies.sorted(by: { $0.kind == .sonioxJob && $1.kind != .sonioxJob }) {
            guard !isClosed, Date() < end, takesOver || !inUse.contains(copy),
                  let index = entries.firstIndex(where: { $0.copy == copy }) else { continue }
            guard clock.now() < entries[index].since.addingTimeInterval(Double(copy.daysKept) * 86400) else {
                entries.remove(at: index); save(); continue
            }
            inUse.insert(copy)
            // The key in use now. It may have been replaced since, by one of the same account or not.
            guard let reference = copy.provider.preset?.keyRef, let key = try? credentialReader(reference), !key.isEmpty else {
                tried(copy, .unanswered); continue
            }
            await CloudSpeechResources.delete([copy], key: key, http: http, copies: self)
        }
        schedule()
    }

    // MARK: - File

    private func load() {
        guard !isLoaded, !isClosed else { return }
        guard let file, !UnreadableFile.isMissing(file) else { isLoaded = true; return }
        guard let data = try? Data(contentsOf: file) else {
            Self.log.error("The list of copies at speech providers could not be opened")
            return
        }
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            Self.log.error("The list of copies at speech providers could not be read")
            isLoaded = UnreadableFile.setAside(file) != nil
            return
        }
        isLoaded = true
        for raw in saved.copies {
            guard let data = try? JSONEncoder().encode(raw), let entry = try? JSONDecoder().decode(Entry.self, from: data) else {
                unknown.append(raw); continue
            }
            // One made while the file could not be read may be in it already.
            if entry.copy.url != nil, !entries.contains(where: { $0.copy == entry.copy }) { entries.append(entry) }
        }
    }

    private func save() {
        guard let file, !isClosed else { return }
        isSaved = false
        load()
        guard isLoaded else { return }
        do {
            if entries.isEmpty, unknown.isEmpty {
                if !UnreadableFile.isMissing(file) { try FileManager.default.removeItem(at: file) }
                return
            }
            let known = try JSONDecoder().decode([RawJSON].self, from: JSONEncoder().encode(entries))
            try JSONEncoder().encode(Saved(copies: known + unknown)).write(to: file, options: .atomic)
            isSaved = true
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            // Still in memory, and written with the next change.
            Self.log.error("The list of copies at speech providers was not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
