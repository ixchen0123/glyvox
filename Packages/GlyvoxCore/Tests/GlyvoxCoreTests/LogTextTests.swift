#if os(macOS)
import CoreAudio
#endif
import XCTest
@testable import GlyvoxCore

/// AD-361: people paste their log into public reports. What it says in the open names no person, device,
/// file or server of theirs.
final class LogTextTests: XCTestCase {
    private enum Fixture: Error { case plain, named(String), numbered(String, Int), wrapped(any Error) }
    private enum Described: Error, CustomStringConvertible {
        case plain
        var description: String { "Alex's file" }
    }

    func testAnErrorIsNamedByItsTypeAndCodeWithoutItsText() {
        let path = "/Users/runner/Library/Application Support/Glyvox/history.sqlite"
        let disk = NSError(domain: NSPOSIXErrorDomain, code: 28)
        let system = NSError(domain: NSCocoaErrorDomain, code: 640, userInfo: [
            NSFilePathErrorKey: path, NSLocalizedDescriptionKey: "You can’t save the file “\(path)”.", NSUnderlyingErrorKey: disk])
        let cases: [(any Error, String)] = [
            (system, "NSCocoaErrorDomain 640 (NSPOSIXErrorDomain 28)"),
            (URLError(.notConnectedToInternet), "NSURLErrorDomain -1009"),
            (RefinerError.http(status: 429, body: "account alex@example.test"), "RefinerError.http 429"),
            (RefinerError.timeout, "RefinerError.timeout"),
            (AudioRecorderError.deviceSetupFailed("Alex’s AirPods", 35), "AudioRecorderError.deviceSetupFailed 35"),
            (AudioRecorderError.microphoneUnavailable("Alex’s AirPods"), "AudioRecorderError.microphoneUnavailable"),
            (AudioRecorderError.inputChanged, "AudioRecorderError.inputChanged"),
            (ModelDownloader.DownloadError.unsafePath(path), "DownloadError.unsafePath"),
            (ModelDownloader.DownloadError.download(file: path, status: 503), "DownloadError.download 503"),
            (Fixture.plain, "Fixture.plain"), (Fixture.named(path), "Fixture.named"), (Fixture.numbered(path, 7), "Fixture.numbered 7"),
            (Fixture.wrapped(system), "Fixture.wrapped (NSCocoaErrorDomain 640 (NSPOSIXErrorDomain 28))"),
            (Described.plain, "Described"),
            // Errors made of words for the person say which check refused.
            (RecordingPrerequisiteError("Alex’s AirPods are unavailable.", kind: .microphone), "RecordingPrerequisiteError.microphone"),
            (EngineSetupIssue.speechKeyLocked.error, "RecordingPrerequisiteError.speechKeyLocked"),
            (EngineSetupIssue.speechLanguage("Alex’s model cannot write Thai.").error, "RecordingPrerequisiteError.speechLanguage"),
            (Fixture.wrapped(EngineSetupIssue.speechModelMissing.error), "Fixture.wrapped (RecordingPrerequisiteError.speechModelMissing)"),
        ]
        for (error, expected) in cases { XCTAssertEqual(LogText.code(error), expected) }
    }

    func testACustomServerAndAModelFileStayUnnamed() {
        let cases = [
            ("openai-compatible:alexs-mac.local/qwen3-4b", "openai-compatible:custom/qwen3-4b"),
            ("openai-compatible:192.0.2.7//Users/runner/qwen.gguf", "openai-compatible:custom/file"),
            ("openai-compatible:localhost/~/models/qwen.gguf", "openai-compatible:localhost/file"),
            ("openai-compatible:localhost/qwen/qwen3-4b", "openai-compatible:localhost/qwen/qwen3-4b"),
            ("openai-compatible:api.groq.com/openai/gpt-oss-20b", "openai-compatible:api.groq.com/openai/gpt-oss-20b"),
            ("soniox:stt-async-v6", "soniox:stt-async-v6"),
            ("openAI:ft:gpt-4.1-mini-2025-04-14:alexs-company:notes:AbC123", "openAI:ft:gpt-4.1-mini-2025-04-14"),
            ("openai-compatible:api.openai.com/ft:gpt-4.1-mini:alexs-company::AbC123:ckpt-step-90",
             "openai-compatible:api.openai.com/ft:gpt-4.1-mini"),
        ]
        for (id, expected) in cases { XCTAssertEqual(LogText.engine(id), expected) }
        XCTAssertEqual(LogText.engine(LLMConfig(kind: .openAICompatible, baseURL: "http://alexs-mac.local:1234/v1", model: "qwen3-4b")),
                       "openai-compatible:custom/qwen3-4b")
        XCTAssertEqual(LogText.engine(LLMConfig(kind: .claudeCode, model: "")), "claudeCode:default")
        XCTAssertEqual(LogText.engine(LLMConfig(kind: .openAI, model: "ft:gpt-4.1-mini:alexs-company::AbC123")), "openAI:ft:gpt-4.1-mini")
    }

    #if os(macOS)
    /// The same microphone is recognizable from one line to the next, and only by its kind and number.
    func testAMicrophoneIsKnownByItsKindAndNumber() {
        let microphone = Microphone(id: 57, uid: "AA-BB-CC-DD-EE-FF:input", name: "Alex’s AirPods",
                                    transportType: kAudioDeviceTransportTypeBluetooth)
        XCTAssertEqual(microphone.logText, "bluetooth id=57")
    }

    func testAWarmSessionIsNamedWithoutThePathOfItsTool() {
        let executable = "/Users/runner/.local/bin/claude"
        let refiner = CLIRefiner(tool: .claudeCode, executable: executable, model: "sonnet")
        XCTAssertEqual(refiner.warmLabel, "claudeCode sonnet standard")
        XCTAssertEqual(CLIRefiner(tool: .claudeCode, executable: executable, model: "", fastMode: true).warmLabel, "claudeCode default fast")
        XCTAssertTrue(refiner.warmKey(systemPrompt: "S").contains(executable), "Another copy of the tool is another session")
    }
    #endif
}
