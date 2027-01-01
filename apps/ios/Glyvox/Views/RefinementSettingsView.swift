import GlyvoxCore
import SwiftUI

/// Refinement providers that work on an iPhone: Apple Intelligence on device,
/// or a cloud provider with the user's own key. Refinement is best effort:
/// any failure keeps the original transcript.
struct RefinementSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ServiceConsents.self) private var consents
    @State private var list = RefinementModelList()
    @State private var request: ConsentRequest?
    @FocusState private var editsAddress: Bool

    static let providers: [LLMProviderKind] = [.none, .appleIntelligence, .openAI, .anthropic, .gemini,
                                              .openRouter, .groq, .cerebras, .openAICompatible]

    var body: some View {
        @Bindable var settings = settings
        SoftPage {
            SoftSection(title: "Provider") {
                ForEach(Array(Self.providers.enumerated()), id: \.element) { index, kind in
                    if index > 0 { RowDivider() }
                    Button {
                        var chosen = settings.llm
                        chosen.selectOnPhone(kind)
                        // A server without an address yet is asked about once it has one.
                        request = consents.asking(OnlineService(chosen)) { settings.llm = chosen }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind == .none ? String(localized: "Off") : kind.title)
                                    .foregroundStyle(.primary)
                                if let detail = detail(for: kind) {
                                    Text(detail)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            Spacer()
                            if settings.llm.kind == kind {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: MobileTheme.touchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(settings.llm.kind == kind ? .isSelected : [])
                }
            }
            if settings.llm.kind.isCloud || isOwnServer {
                SoftSection(title: "Connection") {
                    if isOwnServer {
                        TitledField(title: "Server URL") {
                            TextField("Server URL", text: Binding(get: { settings.llm.baseURL }, set: { settings.llm.changeServer(to: $0) }),
                                      prompt: Text("e.g. \(Self.exampleServer)"))
                                .keyboardType(.URL)
                                .focused($editsAddress)
                                .onSubmit { if !settings.llm.pointsAtThisPhone { request = consents.asking(OnlineService(settings.llm)) {} } }
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        if settings.llm.pointsAtThisPhone {
                            IssueNote(text: Text("This address is the iPhone itself. Enter your server’s address on the network."))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        RowDivider()
                    }
                    // Not for an address that is still being typed.
                    if !editsAddress, !settings.llm.pointsAtThisPhone, let service = OnlineService(settings.llm) {
                        if let problem = service.addressProblem {
                            IssueNote(text: Text(verbatim: problem))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ConsentNote(service: service)
                    }
                    // A server's key belongs to its address, so it waits for one.
                    if !isOwnServer || RecordingPrerequisites.isValidEndpoint(settings.llm.baseURL) {
                        APIKeyField(account: settings.llm.keyRef, provider: settings.llm.kind.title,
                                    consoleURL: settings.llm.kind.keyConsoleURL, isOptional: isOwnServer)
                        RowDivider()
                    }
                    TitledField(title: "Model") {
                        TextField("Model", text: $settings.llm.model, prompt: Text("Model ID"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    SoftButtonPair {
                        Button(list.isLoading ? "Loading…" : "Load Models") {
                            editsAddress = false
                            Task { await list.load(for: settings.llm) }
                        }
                        .buttonStyle(.soft)
                        .disabled(list.isLoading || (isOwnServer && (!RecordingPrerequisites.isValidEndpoint(settings.llm.baseURL) || settings.llm.pointsAtThisPhone)))
                        if !list.models.isEmpty {
                            Menu {
                                ForEach(list.models, id: \.self) { model in
                                    Button(model) { settings.llm.model = model }
                                }
                            } label: {
                                Label("Choose", systemImage: "chevron.up.chevron.down")
                            }
                            .menuStyle(.button)
                            .buttonStyle(.soft)
                        }
                    }
                    if settings.llm.needsModel || isUnlisted {
                        Text(settings.llm.needsModel ? String(localized: "Choose a model to use refinement.")
                             : String(localized: "Not in the provider’s list. If refinement fails, choose another model."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let retirement = RefinementModelRetirement.of(settings.llm.kind, model: settings.llm.model) {
                        Text(retirement.detail(at: .now))
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let issue = list.issue {
                        Text(issue).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !isOwnServer {
                    Text("The provider receives each transcript it refines and bills your account.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
        }
        .asksConsent($request)
        .navigationTitle("Refinement")
        .navigationBarTitleDisplayMode(.inline)
        // What one provider or server lists says nothing about the next.
        .onChange(of: settings.llm.kind) { list.clear() }
        .onChange(of: settings.llm.baseURL) { list.clear() }
        #if DEBUG
        .onAppear {
            if let error = DebugFailure.modelListError { list.debugShow(issue: PhoneFailure.modelList(error, from: settings.llm)) }
            if let models = DebugFailure.modelList { list.debugShow(models: models) }
        }
        #endif
    }

    static let exampleServer = "http://192.168.1.20:1234/v1"

    private var isOwnServer: Bool { settings.llm.kind == .openAICompatible }
    private var isUnlisted: Bool { !list.models.isEmpty && !settings.llm.model.isEmpty && !list.models.contains(settings.llm.model) }

    private func detail(for kind: LLMProviderKind) -> String? {
        switch kind {
        case .none: return String(localized: "Insert exactly what speech recognition heard.")
        case .appleIntelligence:
            return AppleIntelligenceRefiner.unavailableReason ?? String(localized: "On this iPhone. Nothing leaves the device.")
        case .openAICompatible: return String(localized: "A server you run, such as LM Studio on your network.")
        default: return nil
        }
    }
}
