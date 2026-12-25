import GlyvoxCore
import SwiftUI

/// Settings > Online services: who may receive speech or text, and who is chosen but still waits for an answer.
struct OnlineServicesView: View {
    @Environment(ServiceConsents.self) private var consents
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileStore.self) private var profiles
    @Environment(TranscribeController.self) private var transcribe

    var body: some View {
        let waiting = waiting, agreed = consents.services
        SoftPage {
            Text("Glyvox sends speech and text only to online services you agreed to.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            if waiting.isEmpty, agreed.isEmpty {
                SoftCard {
                    Text("No online service is in use.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !waiting.isEmpty {
                SoftSection(title: "Waiting for your answer") {
                    ForEach(waiting) { service in
                        if service != waiting.first { RowDivider() }
                        ConsentNote(service: service, isProblem: false)
                    }
                }
            }
            section("Receives your speech", agreed.filter { $0.use == .speech })
            section("Receives your text", agreed.filter { $0.use == .refinement })
            if !agreed.isEmpty {
                Text("After you withdraw, nothing more is sent. What a service has already received follows its own terms.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .navigationTitle("Online services")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ services: [OnlineService]) -> some View {
        if !services.isEmpty {
            SoftSection(title: title) {
                ForEach(services) { service in
                    if service != services.first { RowDivider() }
                    AdaptiveRow {
                        Text(verbatim: service.name)
                    } trailing: {
                        Button("Withdraw") { consents.withdraw(service) }
                            .buttonStyle(.softCompact)
                            .spokenName("Withdraw", of: service.name)
                    }
                    .frame(minHeight: MobileTheme.touchTarget)
                }
            }
        }
    }

    /// What dictation and Transcribe would use now.
    private var waiting: [OnlineService] {
        let speech = profiles.activeProfile.speechConfig(default: settings.asr)
        var found: [OnlineService] = []
        for service in [OnlineService(speech), OnlineService(settings.llm), OnlineService(transcribe.configuration.asr)] {
            guard let service, service.canReceive, !consents.isAgreed(service), !found.contains(service) else { continue }
            found.append(service)
        }
        return found
    }
}

/// Under a chosen service the person has not agreed to; nothing once they have.
struct ConsentNote: View {
    let service: OnlineService
    /// Not on the Online services page: there it only says how things are.
    var isProblem = true
    @Environment(ServiceConsents.self) private var consents
    @State private var request: ConsentRequest?

    var body: some View {
        if service.canReceive, !consents.isAgreed(service) {
            VStack(alignment: .leading, spacing: 8) {
                IssueNote(text: text, isProblem: isProblem)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Review…") { request = ConsentRequest(service: service) {} }
                    .buttonStyle(.softCompact)
                    .spokenName("Review…", of: service.name)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .asksConsent($request)
            #if DEBUG
            .onAppear { if DebugFailure.asksConsent { request = ConsentRequest(service: service) {} } }
            #endif
        }
    }

    private var text: Text {
        switch service.use {
        case .speech: Text("No speech is sent to \(service.name) until you agree.")
        case .refinement: Text("No text is sent to \(service.name) until you agree.")
        }
    }
}

extension View {
    /// Asks before a service receives anything for the first time.
    func asksConsent(_ request: Binding<ConsentRequest?>) -> some View { modifier(ConsentQuestion(request: request)) }
}

private struct ConsentQuestion: ViewModifier {
    @Binding var request: ConsentRequest?
    @Environment(ServiceConsents.self) private var consents

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }), presenting: request) { request in
            Button("Agree") { consents.agree(to: request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            switch request.service.use {
            case .speech:
                Text("Each recording is sent there to be turned into text. Words from your vocabulary may be sent with it, to recognize names correctly. You can withdraw this in Settings → Online services.")
            case .refinement:
                Text("The text of each dictation is sent there to be corrected and formatted, with your profile’s instructions and your vocabulary. You can withdraw this in Settings → Online services.")
            }
        }
    }

    private var title: Text {
        guard let service = request?.service else { return Text(verbatim: "") }
        return switch service.use {
        case .speech: Text("Send your speech to \(service.name)?")
        case .refinement: Text("Send your text to \(service.name)?")
        }
    }
}
