import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// What the commands change and refuse, checked against the app's own stores.
@MainActor
final class ControlCommandTests: ControlTestCase {
    // MARK: Rules and prompts

    func testRulesFromAddingToRemoval() async throws {
        let added = try await data("rules add", ["family": "email", "profile": "Concise"])
        let id = try XCTUnwrap(added["rule"]?["id"]?.stringValue)
        XCTAssertEqual(added["rule"]?["family"], "email")
        XCTAssertFalse(container.profiles.choosesProfileByApp)

        let enabled = try await data("rules enable")
        XCTAssertEqual(enabled["enabled"], true)
        XCTAssertTrue(container.profiles.choosesProfileByApp)

        _ = try await data("rules set", ["rule": "email", "profile": "Verbatim"])
        XCTAssertEqual(container.profiles.appRules.first?.profileID, RefinementProfile.verbatimID)

        let refusal = await error("rules remove", ["rule": .string(id)])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        XCTAssertEqual(container.profiles.appRules.count, 1)
        _ = try await data("rules remove", ["rule": .string(id), "yes": true])
        XCTAssertEqual(container.profiles.appRules, [])

        let neither = await error("rules add", ["profile": "Clean"])
        XCTAssertEqual(neither?.code, .invalidArgument)
        let unknown = await error("rules add", ["app": "no.such.app", "profile": "Clean"])
        XCTAssertEqual(unknown?.code, .notFound)
    }

    func testPromptsAreSharedEditableAndResettable() async throws {
        let store = container.profiles
        _ = try await data("prompts set", ["prompt": "base", "text": "Fix spelling only."])
        XCTAssertEqual(store.baseRules, "Fix spelling only.")
        _ = try await data("prompts set", ["prompt": "ja", "text": ""])
        XCTAssertEqual(store.languageNote("ja"), "")
        let empty = await error("prompts set", ["prompt": "base", "text": " "])
        XCTAssertEqual(empty?.code, .invalidArgument)

        let shown = try await data("prompts show", ["prompt": "base"])
        XCTAssertEqual(shown["prompts"]?.arrayValue?.first?["customized"], true)
        let sent = try await data("prompts show", ["profile": "Clean"])
        XCTAssertTrue(sent["text"]?.stringValue?.contains("Fix spelling only.") == true)
        let verbatim = await error("prompts show", ["profile": "Verbatim"])
        XCTAssertEqual(verbatim?.code, .invalidArgument)

        let reset = try await data("prompts reset", ["prompt": "all", "yes": true])
        let changed = (reset["prompts"]?.arrayValue ?? []).filter { $0["changed"] == true }.compactMap { $0["id"]?.stringValue }
        XCTAssertEqual(changed, ["base", "ja"])
        XCTAssertTrue(store.baseRulesAreDefault)
        XCTAssertEqual(store.languageNote("ja"), PromptBuilder.defaultLanguageNote("ja"))
    }

    func testResettingEveryProfileNeedsConfirmation() async throws {
        _ = try await data("profiles edit", ["profile": "Clean", "instructions": "Mine."])
        container.profiles.add(RefinementProfile(name: "Scratch", instructions: "x"))
        let refusal = await error("profiles reset", ["all": true])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        XCTAssertTrue(container.profiles.profiles.contains { $0.name == "Scratch" })
        _ = try await data("profiles reset", ["all": true, "yes": true])
        XCTAssertEqual(container.profiles.profiles.map(\.id), RefinementProfile.defaults.map(\.id))
        XCTAssertTrue(container.profiles.profiles.allSatisfy(container.profiles.isDefault))
    }

    func testRefiningNeedsAProviderAndAProfileThatRefines() async throws {
        container.settings.llm.select(.none)
        let off = await error("refine", ["text": "hello there"])
        XCTAssertEqual(off?.code, .setupRequired)
        XCTAssertNotNil(off?.next)
        let verbatim = await error("refine", ["text": "hello there", "profile": "Verbatim"])
        XCTAssertEqual(verbatim?.code, .invalidArgument)
        container.settings.llm.select(.anthropic)
        let modelless = await error("refine", ["text": "hello there"])
        XCTAssertEqual(modelless?.code, .setupRequired)
        XCTAssertNotNil(modelless?.next)
        container.settings.llm.model = "fixture-model"
        let keyless = await error("refine", ["text": "hello there"])
        XCTAssertEqual(keyless?.next, "glyvox keys set llm.anthropic")
    }

    // MARK: This Mac

    func testMicrophonesByNameAndChannel() async throws {
        _ = try await data("microphones use", ["microphone": "fixture main", "channel": 2])
        XCTAssertEqual(container.settings.microphone.uid, "fixture-main")
        XCTAssertEqual(container.settings.microphone.channelIndex, 1)
        let tooHigh = await error("microphones use", ["microphone": "fixture-main", "channel": 3])
        XCTAssertEqual(tooHigh?.code, .invalidArgument)
        let unknown = await error("microphones use", ["microphone": "nothing"])
        XCTAssertEqual(unknown?.code, .notFound)
        _ = try await data("microphones use", ["microphone": "default"])
        XCTAssertNil(container.settings.microphone.uid)
    }

    func testPermissionsExperimentsStatsAndUpdates() async throws {
        let permissions = try await data("permissions")
        XCTAssertEqual(permissions["permissions"]?.arrayValue?.compactMap { $0["state"] }, ["granted", "granted"])

        let feature = ExperimentalFeature.speakerIdentification
        _ = try await data("experiments set", ["experiment": .string(feature.rawValue), "state": "on"])
        XCTAssertTrue(container.experiments[feature])
        _ = try await data("experiments set", ["experiment": .string(feature.rawValue), "state": "off"])
        XCTAssertFalse(container.experiments[feature])

        for period in ["today", "week", "all"] {
            let stats = try await data("stats", ["period": .string(period)])
            XCTAssertEqual(stats["dictations"], 0)
            XCTAssertEqual(stats["minutesSaved"], .number(0))
        }
        // The same estimate as Home (AD-293): 600 Chinese characters take ten minutes.
        let text = String(repeating: "字", count: 600)
        try container.history?.save(DictationRecord(mode: "clean", family: "document", rawTranscript: text, refinedText: text,
            finalText: text, asrEngine: "test", audioSeconds: 60, asrMs: 1, llmMs: 0, inserted: true))
        let saved = try await data("stats", ["period": "today"])
        XCTAssertEqual(saved["minutesSaved"], .number(9))
        XCTAssertEqual(try container.history?.overview().stats.minutesSaved, 9)
        let updates = try await data("updates status")
        XCTAssertNotNil(updates["available"])
    }

    // MARK: Models

    func testModelListsFilterAndShowWhatIsChosen() async throws {
        let all = try await data("models list", ["all": true])
        let models = try XCTUnwrap(all["models"]?.arrayValue)
        XCTAssertEqual(models.count, SpeechModelResolver(container).choices.count)
        let ids = Set(models.compactMap { $0["id"]?.stringValue })
        XCTAssertTrue(ids.contains(try XCTUnwrap(all["recommended"]?.stringValue)))
        XCTAssertTrue(ids.contains(try XCTUnwrap(all["default"]?.stringValue)))

        let cloud = try await data("models list", ["location": "cloud"])
        XCTAssertTrue(cloud["models"]?.arrayValue?.allSatisfy { $0["location"] == "cloud" && $0["installed"] == .null } == true)
        let japanese = try await data("models list", ["search": "japanese", "all": true])
        XCTAssertTrue((1..<models.count).contains(japanese["models"]?.arrayValue?.count ?? 0))
        let unknown = await error("models list", ["provider": "nobody"])
        XCTAssertEqual(unknown?.code, .notFound)
    }

    func testPinningChoosingAndLanguageRules() async throws {
        let cloud = try XCTUnwrap(SpeechModelResolver(container).choices.first { $0.config.kind == .deepgram })
        _ = try await data("models pin", ["model": .string(cloud.id)])
        XCTAssertEqual(container.settings.pinnedSpeechModels, [cloud.id])
        _ = try await data("models unpin", ["model": .string(cloud.id)])
        XCTAssertTrue(container.settings.pinnedSpeechModels.isEmpty)

        let used = try await data("models use", ["model": .string(cloud.id), "language": "ja", "chinese-script": "simplified"])
        XCTAssertEqual(container.settings.asr.kind, .deepgram)
        XCTAssertEqual(container.settings.asr.language, "ja")
        XCTAssertEqual(container.settings.asr.chineseScript, .simplified)
        XCTAssertEqual(used["language"], "ja")
        XCTAssertEqual(used["overriddenByProfile"], .null)
        XCTAssertEqual(used["model"]?["inUse"], true)

        let before = container.settings.asr
        let nonsense = await error("models use", ["model": .string(cloud.id), "language": "not a language"])
        XCTAssertEqual(nonsense?.code, .invalidArgument)
        let address = await error("models use", ["model": .string(cloud.id), "base-url": "https://example.com"])
        XCTAssertEqual(address?.code, .invalidArgument)
        XCTAssertEqual(container.settings.asr, before)
    }

    func testModelsThatCannotBeDownloadedLoadedOrDeleted() async throws {
        let cloud = try XCTUnwrap(SpeechModelResolver(container).choices.first { $0.config.kind == .deepgram }).id
        for command in ["models download", "models load", "models delete"] {
            let refusal = await error(command, ["model": .string(cloud)])
            XCTAssertEqual(refusal?.code, .invalidArgument, command)
        }
        let speakers = await error("models download", ["model": "speakers"])
        XCTAssertEqual(speakers?.code, .setupRequired)
        let idle = await error("models cancel", ["model": .string(ModelCatalogue.recommendation.model.catalogueID)])
        XCTAssertEqual(idle?.code, .invalidArgument)
        let unloaded = try await data("models unload")
        XCTAssertEqual(unloaded["unloaded"], [])
        // Isolated data never sends a key anywhere.
        let test = await error("models test", ["model": .string(cloud)])
        XCTAssertEqual(test?.code, .setupRequired)
        XCTAssertEqual(test?.next, "glyvox keys set asr.deepgram")
    }

    // MARK: Refinement

    func testRefinementSettingsFollowTheProvider() async throws {
        let off = container.settings.llm
        for provider in ["anthropic", "lm-studio", "ollama"] {
            let refusal = await error("refinement set", ["provider": .string(provider)])
            XCTAssertEqual(refusal?.code, .setupRequired, provider)
            XCTAssertTrue(refusal?.next?.hasPrefix("glyvox refinement models") == true, provider)
            XCTAssertEqual(container.settings.llm, off, "A refused command changes nothing")
        }
        let shown = try await data("refinement set", ["provider": "anthropic", "model": "claude-fixture", "timeout": 45, "minimum-words": 5])
        XCTAssertEqual(shown["needsModel"], false)
        XCTAssertEqual(container.settings.llm.kind, .anthropic)
        XCTAssertEqual(container.settings.llm.timeoutSeconds, 45)
        XCTAssertEqual(container.settings.llm.minWordsForLLM, 5)
        XCTAssertEqual(shown["temperature"], .null)
        XCTAssertEqual(shown["keySaved"], false)
        XCTAssertEqual(shown["ready"], false)

        let before = container.settings.llm
        for (option, value) in [("temperature", 0.5), ("base-url", "http://localhost:1"), ("routing", "auto")] as [(String, JSONValue)] {
            let refusal = await error("refinement set", [option: value])
            XCTAssertEqual(refusal?.code, .invalidArgument, option)
        }
        let nothing = await error("refinement set")
        XCTAssertEqual(nothing?.code, .invalidArgument)
        XCTAssertEqual(container.settings.llm, before)

        _ = try await data("refinement set", ["provider": "openRouter", "model": "maker/fixture", "routing": "groq", "allow-fallbacks": false])
        XCTAssertEqual(container.settings.llm.openRouterRouting.providerID, "groq")
        XCTAssertFalse(container.settings.llm.openRouterRouting.allowFallbacks)

        let remembered = try await data("refinement set", ["provider": "anthropic"])
        XCTAssertEqual(remembered["model"], "claude-fixture", "A model used before needs no --model")

        _ = try await data("refinement off")
        XCTAssertEqual(container.settings.llm.kind, .none)
        let load = await error("refinement load")
        XCTAssertEqual(load?.code, .unsupported)
    }

    func testEffortAndFastModeFollowTheModel() async throws {
        _ = try await data("refinement set", ["provider": "anthropic", "model": "claude-opus-5-5", "fast-mode": true])
        XCTAssertTrue(container.settings.llm.fastMode)
        let shown = try await data("refinement show")
        let efforts = try XCTUnwrap(shown["efforts"]?.arrayValue)
        XCTAssertEqual(efforts, ReasoningSupport.efforts(for: .anthropic, model: "claude-opus-5-5").map { .string($0.rawValue) })
        let refused = await error("refinement set", ["model": "claude-haiku-5-5", "fast-mode": true])
        XCTAssertEqual(refused?.code, .invalidArgument)
        XCTAssertEqual(container.settings.llm.model, "claude-opus-5-5")
    }

    func testEveryProviderSaysWhetherItCanBeUsed() async throws {
        let rows = try await data("refinement providers")["providers"]?.arrayValue ?? []
        XCTAssertEqual(rows.count, LLMProviderKind.allCases.count - 1)
        for row in rows where row["needsKey"] == true {
            XCTAssertEqual(row["available"], false)
            XCTAssertNotNil(row["reason"]?.stringValue)
        }
    }

    // MARK: Keys

    func testKeysAreSavedButNeverShown() async throws {
        let secret = "sk-test-do-not-print"
        // OpenAI keeps one key for speech and one for refinement.
        let both = await error("keys set", ["provider": "openai", "secret": .string(secret)])
        XCTAssertEqual(both?.code, .ambiguous)
        XCTAssertFalse(String(describing: both).contains(secret))

        let saved = await run("keys set", ["provider": "openai", "for": "refinement", "secret": .string(secret)])
        guard case .result(let result) = saved else { return XCTFail("\(saved)") }
        XCTAssertEqual(result.data["id"], "llm.openai")
        XCTAssertEqual(result.data["state"], "saved")
        XCTAssertFalse(String(describing: saved).contains(secret))
        XCTAssertEqual(try container.controlKeychain.read("llm.openai"), secret)

        let list = await run("keys list")
        XCTAssertFalse(String(describing: list).contains(secret))
        guard case .result(let keys) = list else { return XCTFail("\(list)") }
        let states = (keys.data["keys"]?.arrayValue ?? []).filter { $0["state"] == "saved" }.compactMap { $0["id"]?.stringValue }
        XCTAssertEqual(states, ["llm.openai"])

        let refusal = await error("keys remove", ["provider": "llm.openai"])
        XCTAssertEqual(refusal?.code, .confirmationRequired)
        XCTAssertEqual(container.controlKeychain.state("llm.openai"), .saved)
        _ = try await data("keys remove", ["provider": "llm.openai", "yes": true])
        XCTAssertEqual(container.controlKeychain.state("llm.openai"), .missing)
    }

    func testALockedKeyIsNeverReplaced() async {
        container.controlKeychain = ControlKeychain(state: { _ in .locked }, read: { _ in nil }, write: { _, _ in
            XCTFail("A locked key was written over")
            return true
        })
        let refusal = await error("keys set", ["provider": "anthropic", "secret": "new"])
        XCTAssertEqual(refusal?.code, .setupRequired)
    }

    /// Settings' three rows over the same installers the command uses, in a disposable home.
    func testSettingsInstallsTheCommandAndTheSkill() async throws {
        let files = FileManager.default
        // The system folder, not TestScratch: the installer refuses an app below /Volumes.
        let root = files.temporaryDirectory.appendingPathComponent("glyvox-installers-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), bin = home.appendingPathComponent("bin")
        let source = root.appendingPathComponent("skill"), tool = root.appendingPathComponent("Glyvox.app/Contents/Helpers/glyvox")
        for folder in [bin, source, tool.deletingLastPathComponent(), home.appendingPathComponent(".codex/skills/glyvox")] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("skill".utf8).write(to: source.appendingPathComponent("SKILL.md"))
        try Data().write(to: tool)
        var command = CommandInstaller(tool: tool, home: home, searchPath: [])
        command.folders = [bin]
        let skill = SkillInstaller(source: source, version: "1", home: home, environment: [:])
        let setup = CommandLineSetup(installer: .init(command: command, skill: skill))
        let codex = home.appendingPathComponent(".codex/skills/glyvox").path
        await setup.refresh()
        XCTAssertEqual(setup.statuses, [.command: .notInstalled, .claudeCode: .notInstalled, .codex: .blocked(path: codex)])
        for target in CommandLineSetup.Target.allCases { await setup.install(target) }
        XCTAssertEqual(setup.statuses, [.command: .installed(path: bin.appendingPathComponent("glyvox").path),
                                        .claudeCode: .installed(path: home.appendingPathComponent(".claude/skills/glyvox").path),
                                        .codex: .blocked(path: codex)])
        XCTAssertEqual(setup.failures, [:])

        command.tool = URL(fileURLWithPath: "/Volumes/Glyvox/Glyvox.app/Contents/Helpers/glyvox")
        let mounted = CommandLineSetup(installer: .init(command: command, skill: skill))
        await mounted.install(.command)
        XCTAssertEqual(mounted.failures[.command], CommandLineSetup.Installer.Failure.temporaryCopy.localizedDescription)
    }
}
