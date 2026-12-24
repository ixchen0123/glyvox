import GlyvoxCore
import SwiftUI

/// The dictations History has read so far: a page at a time, so every one can be reached
/// without reading them all at once (AD-352).
@MainActor
@Observable
final class HistoryList {
    typealias Read = @Sendable (_ limit: Int, _ query: String, _ offset: Int) throws -> [DictationRecord]
    static let pageSize = 100

    private(set) var records: [DictationRecord] = []
    /// The search `records` answer, which can be older than the one being typed.
    private(set) var query = ""
    /// False until the first answer. Before it, nobody knows whether History is empty.
    private(set) var hasLoaded = false
    private(set) var hasMore = false
    /// Why History could not be read at all, and why older dictations are missing below the others.
    private(set) var error: String?
    private(set) var olderError: String?
    /// Changes with every answer, so the end of the list asks again when it is still in view.
    private(set) var revision = 0

    /// Answers to anything asked before the last reload no longer fit the list.
    @ObservationIgnored private var generation = 0
    /// Deleted while a reload was on its way, whose answer may still hold them.
    @ObservationIgnored private var removed: Set<Int64> = []
    @ObservationIgnored private var isReloading = false
    @ObservationIgnored private var isReadingOlder = false

    var isEmpty: Bool { records.isEmpty && !hasMore }

    /// Reads the list again. The same search keeps its length, so nobody loses their place;
    /// another one starts at its newest dictation.
    func reload(query: String, read: @escaping Read) async {
        let limit = query == self.query ? max(Self.pageSize, records.count) : Self.pageSize
        generation += 1
        isReloading = true
        removed = []
        let current = generation
        let answer = await Self.page(limit: limit, query: query, offset: 0, read: read)
        guard current == generation else { return }
        isReloading = false
        isReadingOlder = false
        hasLoaded = true
        olderError = nil
        revision += 1
        switch answer {
        case .success(let page):
            self.query = query
            records = page.records.filter { record in record.id.map { !removed.contains($0) } ?? true }
            hasMore = page.hasMore
            error = nil
        case .failure(let failure):
            error = PhoneFailure.historyRead(failure)
        }
    }

    /// Adds the next page. What is already shown stays, also when it cannot be read.
    func readOlder(read: @escaping Read) async {
        guard hasMore, !isReloading, !isReadingOlder, olderError == nil else { return }
        isReadingOlder = true
        let current = generation, offset = records.count
        let answer = await Self.page(limit: Self.pageSize, query: query, offset: offset, read: read)
        guard current == generation else { return }
        isReadingOlder = false
        revision += 1
        // A deletion moved the older dictations up meanwhile, so this page may miss one: ask again.
        guard offset == records.count else { return }
        switch answer {
        case .success(let page):
            // The keyboard may have saved a dictation since, which moves the older ones down.
            let known = Set(records.compactMap(\.id))
            records += page.records.filter { record in record.id.map { !known.contains($0) } ?? true }
            hasMore = page.hasMore
        case .failure(let failure):
            olderError = PhoneFailure.historyRead(failure)
        }
    }

    /// The dictations after a deleted one move up by one, here and in the database.
    func remove(id: Int64) {
        if isReloading { removed.insert(id) }
        records.removeAll { $0.id == id }
        revision += 1
    }

    /// Without a database there is nothing to wait for.
    func finishWithoutHistory() { hasLoaded = true }

    #if DEBUG
    func debugShow(error: String) {
        hasLoaded = true
        self.error = error
    }
    #endif

    /// One dictation more than the page tells whether others follow.
    private static func page(limit: Int, query: String, offset: Int,
                             read: @escaping Read) async -> Result<(records: [DictationRecord], hasMore: Bool), any Error> {
        await Task.detached(priority: .userInitiated) {
            Result { try read(limit + 1, query, offset) }.map { (Array($0.prefix(limit)), $0.count > limit) }
        }.value
    }
}

/// Dictations by day, newest first, in one column. History reads happen off
/// the main actor and only when the page appears, the search changes, a
/// dictation finishes or the end of the list comes into view.
struct HistoryView: View {
    @Environment(MobileContainer.self) private var container
    @Environment(DictationController.self) private var controller
    @State private var list = HistoryList()
    @State private var query = ""
    @State private var deletionIssue: String?
    /// A dictation with saved audio, which a swipe alone does not delete.
    @State private var doomed: DictationRecord?

    var body: some View {
        NavigationStack {
            Group {
                if let error = list.error ?? container.historyError {
                    ContentUnavailableView {
                        Label("History Unavailable", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        // A History that never opened has nothing to reload until the next launch.
                        if container.history != nil {
                            Button("Reload History") { Task { await reload() } }
                                .buttonStyle(.soft)
                                .fixedSize()
                        }
                    }
                } else if !list.hasLoaded {
                    // Blank for the moment it takes: neither empty nor full is known yet.
                    Color.clear
                } else if list.isEmpty {
                    ContentUnavailableView {
                        Label(list.query.isEmpty ? "No Dictations Yet" : "No Matches", systemImage: "waveform")
                    } description: {
                        Text(list.query.isEmpty ? "Dictations you make appear here." : "Try another search.")
                    }
                } else {
                    dictations
                }
            }
            .background(MobileTheme.background.ignoresSafeArea())
            .navigationTitle("History")
            .searchable(text: $query, prompt: Text("Search dictations"))
            .task(id: ReloadKey(query: query, result: controller.lastResult?.id)) { await reload() }
        }
    }

    private var dictations: some View {
        List {
            ForEach(days, id: \.day) { group in
                Section {
                    ForEach(group.records) { record in
                        NavigationLink(value: record) {
                            HistoryRow(record: record)
                        }
                        .listRowBackground(Color.clear)
                        .swipeActions {
                            // Without the role, the row stays in place while the question is open.
                            Button("Delete", role: record.recordingID == nil ? .destructive : nil) {
                                if record.recordingID == nil { deletionIssue = delete([record]) } else { doomed = record }
                            }
                            .tint(.red)
                        }
                    }
                } header: {
                    Text(group.day, format: .dateTime.weekday(.abbreviated).month().day())
                }
            }
            if list.hasMore { older }
        }
        // Another search starts at its newest dictation, not where the last one was scrolled to.
        .id(list.query)
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .failureAlert("The dictation could not be deleted.", reason: $deletionIssue)
        .confirmationDialog("Delete this dictation?", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } }),
                            titleVisibility: .visible, presenting: doomed) { record in
            Button("Delete", role: .destructive) { deletionIssue = delete([record]) }
        } message: { _ in
            DeletionMessage(deletesRecording: true)
        }
        .navigationDestination(for: DictationRecord.self) { record in
            HistoryDetailView(record: record) {
                delete([record])
            }
        }
    }

    /// The end of what is read so far. Scrolling to it reads the next page.
    private var older: some View {
        Section {
            if let issue = list.olderError {
                VStack(alignment: .leading, spacing: 8) {
                    IssueNote(text: Text(issue))
                    Button("Reload History") { Task { await reload() } }
                        .buttonStyle(.soft)
                        .fixedSize()
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityLabel(Text("Loading…"))
                    .task(id: list.revision) {
                        guard let read else { return }
                        await list.readOlder(read: read)
                    }
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var days: [(day: Date, records: [DictationRecord])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: list.records) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0] ?? []) }
    }

    private struct ReloadKey: Equatable {
        let query: String
        let result: UUID?
    }

    private var read: HistoryList.Read? {
        guard let store = container.history else { return nil }
        return { limit, query, offset in try store.recent(limit: limit, query: query, offset: offset) }
    }

    private func reload() async {
        guard let read else {
            list.finishWithoutHistory()
            return
        }
        #if DEBUG
        if DebugFailure.current == .historyRead {
            list.debugShow(error: PhoneFailure.historyRead(DebugFailure.missingFile))
            return
        }
        #endif
        await list.reload(query: query, read: read)
    }

    /// Returns why a dictation could not be deleted; it then stays in the list.
    private func delete(_ doomed: [DictationRecord]) -> String? {
        guard let store = container.history else { return nil }
        do {
            for id in doomed.compactMap(\.id) {
                try store.delete(id: id)
                list.remove(id: id)
            }
            return nil
        } catch {
            return FailureText.reason(MeetingAudioStore.explained(error, at: FileManager.default.temporaryDirectory))
        }
    }
}

/// How the text reached the user, and which models made it, as the pages name them.
extension DictationRecord {
    /// The keyboard typed it, but the field did not show it.
    var isUnconfirmed: Bool { outputDestination != nil && outputDestination != Self.copyDestination && !inserted }

    var deliveryLabel: String {
        switch outputDestination {
        case Self.copyDestination: String(localized: "Copied")
        case nil: String(localized: "Shown in Glyvox")
        default: isUnconfirmed ? String(localized: "Sent to the keyboard, unconfirmed") : String(localized: "Inserted by the keyboard")
        }
    }

    var speechName: String { Self.speechName(of: asrEngine) }
    var refinementName: String? { llmEngine.map(Self.refinementName) }

    /// History keeps the engine's identifier. The settings that build the same one know its
    /// name; an identifier no setting explains is shown as it is.
    static func speechName(of engine: String) -> String {
        guard let (service, model) = parts(of: engine) else { return engine }
        var speech = ASRConfig()
        switch service {
        case "apple-speech":
            // The language is part of the identifier, never of the name.
            speech.kind = .apple
            return speech.displayName
        case "sherpa-onnx":
            guard let kind = ASRProviderKind(rawValue: model) else { return engine }
            speech.kind = kind
        case "fluidaudio": speech.kind = .fluidAudio
        case "transcribe-cpp": speech.kind = .transcribeCpp
        case "whisperkit":
            speech.kind = .whisperKit
            speech.whisperModel = model
        case "qwen3-asr":
            speech.kind = .qwen3
            speech.qwen3Model = model
        case "cohere-transcribe":
            speech.kind = .cohere
            speech.cohereModel = model
        case "elevenlabs": speech.kind = .elevenLabs
        case "openai-compatible":
            guard let server = parts(of: model, at: "/") else { return engine }
            speech.kind = .openAICompatible
            speech.baseURL = "https://\(server.0)"
            speech.model = server.1
            return speech.engineID == engine ? speech.displayName : engine
        default:
            guard let kind = ASRProviderKind(rawValue: service) else { return engine }
            speech.kind = kind
        }
        speech.model = model
        return speech.engineID == engine ? speech.displayName : engine
    }

    static func refinementName(of engine: String) -> String {
        guard let (service, model) = parts(of: engine) else { return engine }
        switch service {
        case "apple-intelligence": return LLMConfig(kind: .appleIntelligence).displayName
        case "anthropic": return LLMConfig(kind: .anthropic, model: model).displayName
        case "gemini": return LLMConfig(kind: .gemini, model: model).displayName
        case "openai-compatible":
            // Several services speak OpenAI's protocol; the address tells which one it was.
            guard let (host, name) = parts(of: model, at: "/") else { return engine }
            let kind = LLMProviderKind.allCases.first { $0.isCloud && URL(string: $0.defaultBaseURL)?.host() == host }
            return LLMConfig(kind: kind ?? .openAICompatible, baseURL: "https://\(host)", model: name).displayName
        default: return engine
        }
    }

    private static func parts(of text: String, at separator: Character = ":") -> (String, String)? {
        let parts = text.split(separator: separator, maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
}

private struct HistoryRow: View {
    let record: DictationRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.finalText)
                .font(.body)
                .lineLimit(3)
            HStack(spacing: 6) {
                Text(ClockTime.time(record.createdAt))
                Text(verbatim: "·")
                Text(Duration.seconds(record.audioSeconds), format: .units(allowed: [.minutes, .seconds], width: .narrow))
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            if record.isUnconfirmed {
                IssueNote(text: Text(record.deliveryLabel), isProblem: false)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct HistoryDetailView: View {
    let record: DictationRecord
    /// Returns why the dictation could not be deleted.
    let onDelete: () -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var confirmsDelete = false
    @State private var deletionIssue: String?

    var body: some View {
        SoftPage {
            SoftCard {
                Text(record.finalText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SoftButtonPair {
                    Button {
                        UIPasteboard.general.string = record.finalText
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.soft)
                    ShareLink(item: record.finalText) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.soft)
                }
            }
            if record.rawTranscript != record.finalText {
                SoftSection(title: "Original transcript") {
                    Text(record.rawTranscript)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            SoftSection(title: "Details") {
                DetailRow(title: "Date", value: ClockTime.dateTime(record.createdAt))
                RowDivider()
                DetailRow(title: "Speech", value: record.speechName)
                if let llm = record.refinementName {
                    RowDivider()
                    DetailRow(title: "Refinement", value: llm)
                }
                RowDivider()
                DetailRow(title: "Profile", value: RefinementProfile.displayName(forSavedName: record.mode))
                RowDivider()
                DetailRow(title: "Delivery", value: record.deliveryLabel)
                if let error = record.error {
                    RowDivider()
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Button("Delete Dictation", role: .destructive) { confirmsDelete = true }
                .buttonStyle(.soft)
        }
        .navigationTitle(Text(record.createdAt, style: .date))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete this dictation?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                deletionIssue = onDelete()
                if deletionIssue == nil { dismiss() }
            }
        } message: {
            DeletionMessage(deletesRecording: record.recordingID != nil)
        }
        .failureAlert("The dictation could not be deleted.", reason: $deletionIssue)
    }
}

/// What else a deletion takes with it.
struct DeletionMessage: View {
    let deletesRecording: Bool
    var keepsRecording = false

    var body: some View {
        if deletesRecording {
            Text("The recording is deleted too. You can’t undo this.")
        } else if keepsRecording {
            Text("The recording stays because something else in Glyvox uses it. You can’t undo this.")
        } else {
            Text("This can’t be undone.")
        }
    }
}

private struct DetailRow: View {
    let title: LocalizedStringKey
    let value: String
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        AdaptiveRow(alignment: .firstTextBaseline) {
            Text(title)
        } trailing: {
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
