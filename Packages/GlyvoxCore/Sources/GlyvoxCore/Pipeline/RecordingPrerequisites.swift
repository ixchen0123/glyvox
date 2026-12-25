import AVFoundation
import Foundation

public struct RecordingPrerequisiteError: LocalizedError, LogExplained, Sendable {
    /// Which prerequisite failed. Used only for anonymous failure categories.
    public enum Kind: Sendable { case permission, microphone, modelMissing, credential, setup, setupChanged, away, loading }
    public let message: String
    public let kind: Kind
    /// What refused, when it was the speech or refinement setup.
    public internal(set) var issue: EngineSetupIssue?
    public var errorDescription: String? { message }
    public init(_ message: String, kind: Kind = .setup) {
        self.message = message
        self.kind = kind
    }
    /// Which check refused, without the message: that can name a language, a model or a device.
    var logCode: String { "RecordingPrerequisiteError.\(issue.map(LogText.caseName) ?? LogText.caseName(kind))" }
}

/// Cheap, noninteractive checks run before opening the microphone. A saved key
/// cannot prove future service availability, but a missing or inaccessible key
/// must never cost the user a recording.
public enum RecordingPrerequisites {
    public static var microphoneNotAllowed: String { String(localized: "Allow microphone access in Settings.", bundle: .module) }
    public struct Environment {
        public var microphoneAuthorized: Bool
        public var accessibility: AccessibilityAccess
        /// Access to some apps is enough to record: the destination is checked before pasting.
        public var accessibilityAuthorized: Bool {
            get { accessibility != .none }
            set { accessibility = newValue ? .full : .none }
        }
        public var devices: [Microphone]
        public var defaultDeviceID: UInt32?
        public var readCredential: (String) throws -> String?
        public var appleIntelligenceUnavailable: () -> String?
        public var installed: (ASRConfig) -> Bool
        public var agreed: (OnlineService) -> Bool = { _ in true }
        public var checksServerAddress = false
        public init(microphoneAuthorized: Bool, accessibilityAuthorized: Bool,
                    devices: [Microphone], defaultDeviceID: UInt32?,
                    readCredential: @escaping (String) throws -> String?,
                    installed: @escaping (ASRConfig) -> Bool,
                    appleIntelligenceUnavailable: @escaping () -> String? = { AppleIntelligenceRefiner.unavailableReason }) {
            self.appleIntelligenceUnavailable = appleIntelligenceUnavailable
            self.microphoneAuthorized = microphoneAuthorized
            accessibility = accessibilityAuthorized ? .full : .none
            self.devices = devices
            self.defaultDeviceID = defaultDeviceID
            self.readCredential = readCredential
            self.installed = installed
        }
        /// For `checkEngines`: nothing about inputs or permissions is read.
        public static var engines: Environment {
            .init(microphoneAuthorized: false, accessibilityAuthorized: false, devices: [], defaultDeviceID: nil,
                  readCredential: { try Keychain.read($0) }, installed: LocalModels.isInstalled)
        }
        #if os(macOS)
        public static var live: Environment {
            var environment = Environment(
                microphoneAuthorized: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                accessibilityAuthorized: false, devices: MicrophoneDevices.available(),
                defaultDeviceID: MicrophoneDevices.systemDefaultID,
                readCredential: { try Keychain.read($0) }, installed: LocalModels.isInstalled)
            environment.accessibility = .current
            return environment
        }
        #else
        /// iOS records from the session's current route and never inserts through
        /// Accessibility, so the one input is the system default.
        public static var live: Environment {
            .init(microphoneAuthorized: AVAudioApplication.shared.recordPermission == .granted,
                  accessibilityAuthorized: true, devices: [Microphone.iOSRoute],
                  defaultDeviceID: Microphone.iOSRoute.id,
                  readCredential: { try Keychain.read($0) }, installed: LocalModels.isInstalled)
        }
        #endif
    }

    public static func check(asr: ASRConfig, llm: LLMConfig, refinementEnabled: Bool,
                             microphone: MicrophonePreference, insertionEnabled: Bool,
                             environment: Environment = .live) throws {
        _ = try SpeechLanguagePolicy.resolve(asr)
        func reject(_ message: String, _ kind: RecordingPrerequisiteError.Kind = .setup) throws {
            throw RecordingPrerequisiteError(message, kind: kind)
        }
        guard environment.microphoneAuthorized else {
            try reject(microphoneNotAllowed, .permission); return
        }
        guard !insertionEnabled || environment.accessibilityAuthorized else {
            try reject(String(localized: "In System Settings, allow Glyvox to insert text.", bundle: .module), .permission); return
        }
        guard let device = microphone.resolve(in: environment.devices, systemDefaultID: environment.defaultDeviceID) else {
            try reject(String(localized: "Microphone unavailable. Choose an input in Settings.", bundle: .module), .microphone); return
        }
        let channel = microphone.channelIndex ?? 0
        guard channel >= 0, channel < device.inputChannelCount else {
            try reject(String(localized: "Input channel unavailable. Choose one in Settings.", bundle: .module), .microphone); return
        }
        try checkEngines(asr: asr, llm: llm, refinementEnabled: refinementEnabled, environment: environment)
    }

    /// The speech and refinement part alone, for audio that is already recorded.
    /// It never looks at the microphone or Accessibility.
    public static func checkEngines(asr: ASRConfig, llm: LLMConfig, refinementEnabled: Bool,
                                    environment: Environment = .engines) throws {
        _ = try SpeechLanguagePolicy.resolve(asr)
        var facts = EngineSetupFacts(
            installed: environment.installed,
            key: { account in
                do {
                    let key = try environment.readCredential(account)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return key?.isEmpty == false ? .saved : .missing
                } catch { return .locked }
            },
            appleIntelligence: { environment.appleIntelligenceUnavailable().map { .unavailable($0) } ?? .available },
            cliInstalled: { $0.cliExecutable != nil })
        facts.agreed = environment.agreed
        facts.checksServerAddress = environment.checksServerAddress
        if let issue = facts.speech(asr).issue { throw issue.error }
        if refinementEnabled, let issue = facts.refinement(llm).issue { throw issue.error }
    }

    public static var missingSpeechModel: String {
        String(localized: "Choose a speech model in Models.", bundle: .module)
    }

    public static var missingRefinementModel: String {
        String(localized: "Choose a refinement model in Models, or turn refinement Off.", bundle: .module)
    }

    /// An HTTP(S) URL with a host; readiness uses the same test.
    public static func isValidEndpoint(_ value: String) -> Bool {
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else { return false }
        return true
    }
}
