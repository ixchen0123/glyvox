import GlyvoxCore
import Foundation
import XCTest

/// An `AppContainer` built like `PreviewData.container` and the native-ui
/// fixture: disposable settings and data directory, injected
/// permissions and a dictation boundary that refuses to record or transcribe.
/// It is never started, so no hotkey, menu, HUD, updater or model work begins,
/// and nothing reads the user's preferences, history or Keychain.
@MainActor
final class IsolatedContainer {
    let container: AppContainer
    /// Holds the data directory; removed on tear-down.
    let root: URL
    let defaults: UserDefaults

    /// `seed` fills the data directory and `preferences` the settings before the
    /// container opens them. Only a fake `recorder` lets it record.
    init(microphoneAllowed: Bool = true, accessibility: AccessibilityAccess = .full,
         seed: (URL) throws -> Void = { _ in }, preferences: (UserDefaults) -> Void = { _ in },
         remoteCleanup: MediaJobRunner.RemoteCleanup? = nil,
         transcriber: @escaping @Sendable (ASRConfig) -> any Transcriber = { _ in preconditionFailure("App tests never transcribe") },
         recorder: (any AudioRecording)? = nil,
         downloads: ModelDownloadStore? = nil, modelDownloader: ModelDownloader? = nil,
         makeFactory: (@MainActor (EngineStatus) -> EngineFactory)? = nil, resetActions: ResetActions? = nil,
         hotkeys: HotkeySystem = .inert, outputs: OutputSystem = .inert, offline: (@Sendable () -> AsyncStream<Bool>)? = nil) {
        root = TestScratch.directory
            .appendingPathComponent("glyvox-app-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = root.appendingPathComponent("data", isDirectory: true)
        XCTAssertNoThrow(try seed(data))
        defaults = TestScratch.defaults(root.lastPathComponent)
        preferences(defaults)
        let settings = AppSettings(defaults: defaults)
        container = AppContainer(
            settings: settings,
            dataDirectory: data,
            mediaRemoteCleanup: remoteCleanup,
            permissions: SystemPermissions(checkAccessibility: { accessibility },
                                           checkMicrophone: { microphoneAllowed ? .authorized : .denied },
                                           promptAccessibility: { XCTFail("App tests never prompt for Accessibility") }),
            resetActions: resetActions,
            dictationBoundary: .init(recorder: recorder ?? AudioRecorder(),
                                     transcriberBuilder: transcriber,
                                     recordingPreflight: { [canRecord = recorder != nil] _, _, _, _, _ in if !canRecord { throw CancellationError() } },
                                     requestMicrophoneAccess: { [canRecord = recorder != nil] in canRecord }, makeFactory: makeFactory, downloads: downloads,
                                     modelDownloader: modelDownloader, hotkeys: hotkeys, outputs: outputs, offline: offline))
        container.microphones.useRenderDevices([
            Microphone(id: 100, uid: "fixture-main", name: "Fixture Main", inputChannelCount: 2),
        ], systemDefaultID: 100)
    }

    func tearDown() {
        TestScratch.removeDefaults(root.lastPathComponent)
        try? FileManager.default.removeItem(at: root)
    }
}
