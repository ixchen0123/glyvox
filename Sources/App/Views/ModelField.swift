import GlyvoxCore
import SwiftUI

/// Asks a server for its models. Tests put a server of their own in its place.
struct ServerModelLists: Sendable {
    var speech: @Sendable (_ baseURL: URL, _ account: String) async throws -> [String] = { url, account in
        try await ModelCatalog.fetch(baseURL: url, apiKey: Keychain.read(account))
    }
    var refinement: @Sendable (LLMConfig) async throws -> [String] = { try await ModelCatalog.refinementModels(for: $0) }
}

private struct ServerModelListsKey: EnvironmentKey {
    static let defaultValue = ServerModelLists()
}

extension EnvironmentValues {
    var serverModelLists: ServerModelLists {
        get { self[ServerModelListsKey.self] }
        set { self[ServerModelListsKey.self] = newValue }
    }
}

/// The address of one's own server, which says so while it is not used yet.
struct ServerAddressRow: View {
    @Environment(AppContainer.self) private var container
    let field: EditingDrafts.ServerField

    var body: some View {
        SettingRow(title: "Base URL", detail: container.navigation.drafts.isTyping(field, in: container.settings)
                   ? String(localized: "Press Return to use this address") : nil) {
            ServerTextField(String(localized: "Base URL"), field: field)
                .labelsHidden().frame(width: Theme.fieldWidth)
                .accessibilityLabel("Base URL")
        }
    }
}

/// The address of a server or the ID of a model. It is used once typing ends, never letter by letter
/// (AD-467).
struct ServerTextField: View {
    @Environment(AppContainer.self) private var container
    @FocusState private var isEditing: Bool
    let placeholder: String
    let field: EditingDrafts.ServerField

    init(_ placeholder: String, field: EditingDrafts.ServerField) {
        self.placeholder = placeholder
        self.field = field
    }

    var body: some View {
        let drafts = container.navigation.drafts, settings = container.settings
        TextField(placeholder, text: Binding(get: { drafts.text(field, in: settings) },
                                             set: { drafts.type($0, for: field, in: settings) }))
            .focused($isEditing)
            .softField(focused: isEditing)
            .onSubmit { drafts.finish(field, in: settings) }
            .onChange(of: isEditing) { _, editing in if !editing { drafts.leave(field, in: settings) } }
            // Leaving the page removes the field before it loses focus.
            .onDisappear { drafts.leave(field, in: settings) }
            // Before the window gives up the focus.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                drafts.switchApp(field, in: settings)
            }
    }
}

/// Lists the models an OpenAI-compatible endpoint reports so nobody has to type
/// an id. Used by the remote speech provider rows.
struct ModelField: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.serverModelLists) private var lists
    let title: LocalizedStringResource
    @Binding var model: String
    let baseURL: String
    let apiKeyRef: String
    var speechOnly = false

    @State private var models: [String] = []
    @State private var status = ""
    @State private var loading = false
    @State private var requestID = UUID()
    @State private var refreshID = UUID()

    var body: some View {
        let drafts = container.navigation.drafts, settings = container.settings
        // The list is the saved server's, not that of the address being typed.
        let isNewServer = drafts.isTyping(.speechAddress, in: settings)
        SettingRow(title: title, detail: status.isEmpty || isNewServer ? nil : status) {
            HStack(spacing: 6) {
                if models.isEmpty || isNewServer || drafts.isTyping(.speechModel, in: settings) {
                    ServerTextField(String(localized: "Model ID"), field: .speechModel).fieldWidth()
                        .accessibilityLabel(Text(title))
                } else {
                    SoftPicker(title, selection: $model, width: Theme.fieldWidth) {
                        if model.isEmpty { Text("Choose a Model").tag("") }
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                        if !model.isEmpty, !models.contains(model) { Text("\(model) (not listed)").tag(model) }
                    }
                }
                RefreshButton(loading: loading, help: "Reload the model list from the endpoint") {
                    drafts.finish(.speechAddress, in: settings)
                    refreshID = UUID()
                }
            }
        }
        .task(id: "\(baseURL)|\(apiKeyRef)|\(refreshID)") { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didChange).receive(on: DispatchQueue.main)) { note in
            if note.object as? String == apiKeyRef { refreshID = UUID() }
        }
    }

    private func refresh() async {
        guard !RenderMode.isActive, !RenderMode.excludesCredentials else { return }
        let token = UUID()
        requestID = token
        models = []
        guard let url = URL(string: baseURL), url.host != nil else {
            models = []
            status = String(localized: "Enter a valid base URL.")
            return
        }
        loading = true
        defer { if requestID == token { loading = false } }
        do {
            var ids = try await lists.speech(url, apiKeyRef)
            guard requestID == token, !Task.isCancelled else { return }
            if speechOnly { ids = ModelCatalog.speechModels(in: ids) }
            models = ids
            status = ids.isEmpty ? String(localized: "Endpoint lists no models.") : String(localized: "\(ids.count) models available")
        } catch {
            guard requestID == token, !Task.isCancelled else { return }
            models = []
            status = RefinementModelRow.shortMessage(for: error)
        }
    }
}
