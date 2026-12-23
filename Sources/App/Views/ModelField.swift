import GlyvoxCore
import SwiftUI

/// Lists the models an OpenAI-compatible endpoint reports so nobody has to type
/// an id. Used by the remote speech provider rows.
struct ModelField: View {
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
        SettingRow(title: title, detail: status.isEmpty ? nil : status) {
            HStack(spacing: 6) {
                if models.isEmpty {
                    TextField("Model ID", text: $model).softField().frame(width: Theme.fieldWidth)
                        .accessibilityLabel(Text(title))
                } else {
                    SoftPicker(title, selection: $model, width: Theme.fieldWidth) {
                        if model.isEmpty { Text("Choose a Model").tag("") }
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                        if !model.isEmpty, !models.contains(model) { Text("\(model) (not listed)").tag(model) }
                    }
                }
                RefreshButton(loading: loading, help: "Reload the model list from the endpoint") { refreshID = UUID() }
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
            let account = apiKeyRef
            let key = try await Task.detached { try Keychain.read(account) }.value
            guard requestID == token, !Task.isCancelled else { return }
            var ids = try await ModelCatalog.fetch(baseURL: url, apiKey: key)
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
