import Foundation
import XCTest
@testable import Glyvox

/// The app and the keyboard meet in settings that macOS or iOS keeps. On CI a state written there once stayed at an
/// older value for 20 seconds (AD-382), and nobody knows why yet. These tests use the real thing and say, when it
/// happens again, whether the value never arrived or was only read wrongly.
final class SharedSettingsTests: XCTestCase {
    /// The app's order of writes for a dictation, read once everything is quiet: through a path, as the tests
    /// do, and in the App Group, as the keyboard does.
    @MainActor func testTheLastStateWrittenIsTheOneRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-shared-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let byPath = SharedSettings(name: "path", file: folder.appendingPathComponent("preferences.plist")) {
            UserDefaults(suiteName: folder.appendingPathComponent("preferences").path)
        }
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)?
            .appendingPathComponent("Library/Preferences/\(AppGroup.identifier).plist")
        // Names of its own: the app these tests run in uses the same group.
        let states = "test.state", texts = "test.delivery"
        for settings in [byPath, SharedSettings(name: "App Group", file: group, open: { AppGroup.defaults })] {
            let defaults = try XCTUnwrap(settings.open())
            defer { for key in [states, texts] { defaults.removeObject(forKey: key) } }
            for round in 0..<60 {
                func write(_ message: String) throws -> KeyboardBridge.State {
                    let state = KeyboardBridge.State(phase: .off, endsAt: nil, recordingStartedAt: nil,
                                                     message: "\(message) \(round)", updatedAt: Date())
                    defaults.set(try JSONEncoder().encode(state), forKey: states)
                    return state
                }
                _ = try write("recording")
                try await Task.sleep(for: .milliseconds(round % 4))
                _ = try write("processing")
                try await Task.sleep(for: .milliseconds(round % 3))
                _ = defaults.data(forKey: texts)
                defaults.set(Data("text".utf8), forKey: texts)
                _ = try write("delivered")
                try await Task.sleep(for: .milliseconds(round % 5))
                defaults.removeObject(forKey: texts)
                let last = try write("copied")
                try await Task.sleep(for: .milliseconds(round % 7))
                guard settings.state(in: defaults, key: states)?.message != last.message else { continue }
                // One is enough, and its evidence takes a moment.
                XCTFail(await settings.evidence(defaults, key: states, expected: last.message))
                break
            }
        }
    }
}

/// Settings that are really shared, and what they hold in each place when a read is wrong.
@MainActor
struct SharedSettings {
    let name: String
    /// The file behind them, where it is known.
    let file: URL?
    let open: () -> UserDefaults?

    func state(in defaults: UserDefaults?, key: String) -> KeyboardBridge.State? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(KeyboardBridge.State.self, from: $0) }
    }

    /// Only states, which hold Glyvox's own sentences, never what someone said.
    func evidence(_ defaults: UserDefaults, key: String, expected: String?) async -> String {
        func line(_ state: KeyboardBridge.State?) -> String {
            guard let state else { return "nothing" }
            let age = Int(Date().timeIntervalSince(state.updatedAt) * 1000)
            return "\(state.message == expected ? "the expected state" : "ANOTHER state") phase=\(state.phase.rawValue) written \(age) ms ago message=\(state.message ?? "none")"
        }
        func onDisk() -> KeyboardBridge.State? {
            guard let file, let data = try? Data(contentsOf: file),
                  let all = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
            return (all[key] as? Data).flatMap { try? JSONDecoder().decode(KeyboardBridge.State.self, from: $0) }
        }
        let began = ContinuousClock.now
        var lines = ["Settings by \(name) hold another state than the one expected: \(expected ?? "none")"]
        func look(_ when: String) {
            lines.append("\(when), after \(ContinuousClock.now - began):")
            lines.append("  same object: " + line(state(in: defaults, key: key)))
            lines.append("  new object: " + line(state(in: open(), key: key)))
            lines.append("  file: " + line(onDisk()))
        }
        look("At once")
        try? await Task.sleep(for: .seconds(2))
        look("Left alone")
        // Any write makes the settings speak to their service again; then an explicit request does.
        defaults.set(true, forKey: "test.nudge")
        look("After another key was written")
        defaults.removeObject(forKey: "test.nudge")
        defaults.synchronize()
        look("After synchronize")
        return lines.joined(separator: "\n")
    }
}
