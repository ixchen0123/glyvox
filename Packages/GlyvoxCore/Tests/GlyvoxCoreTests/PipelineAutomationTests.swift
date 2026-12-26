import Foundation
import AppKit
import XCTest
@testable import GlyvoxCore

@MainActor
final class PipelineAutomationTests: XCTestCase {
    /// Japanese kanji survive the Traditional script setting, the script receives only the
    /// final text after conversion and dictionary, and a real script runs once with literal
    /// stdin while audio and text are stored.
    func testScriptReceivesOnlyFinalConvertedTextOnceAsLiteralInput() async throws {
        // Kanji-only Japanese has no kana for the converter's guard; with Japanese
        // selected, the Traditional script setting must not rewrite it (review #1).
        do { // JapaneseSpeechKeepsKanjiUnderTraditionalScript
            let fixture = try Fixture(speech: AutomationSpeech([.text("会議室検索")]))
            defer { fixture.cleanUp() }
            fixture.settings.asr = ASRConfig(kind: .whisperKit, language: "ja", chineseScript: .traditional)

            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["会議室検索"])
            fixture.settings.asr = ASRConfig(kind: .whisperKit, language: "ja", chineseScript: .traditional)
            XCTAssertEqual(fixture.settings.asr.effectiveChineseScript, .auto)
        }

        do { // TraditionalSpeechIsNotConvertedAgain (AD-404)
            let fixture = try Fixture(speech: AutomationSpeech([.text("林志杰說范老師家后面有相片。后小姐后天来")]))
            defer { fixture.cleanUp() }
            fixture.settings.asr.chineseScript = .traditional
            fixture.dictionary.add(DictionaryEntry(term: "后小姐"))
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["林志杰說范老師家後面有相片。后小姐後天來"])
        }

        do { // ScriptReceivesOnlyFinalTextAfterChineseConversionAndDictionary
            let fixture = try Fixture(speech: AutomationSpeech([.text("汉语 floze")]))
            defer { fixture.cleanUp() }
            fixture.settings.asr.chineseScript = .traditional
            fixture.dictionary.add(DictionaryEntry(term: "Glyvox", aliases: ["floze"]))
            var delivered = 0
            fixture.pipeline.onOutputDelivered = {
                delivered += 1
                XCTAssertEqual(fixture.pipeline.state, .inserting)
                XCTAssertEqual(try? fixture.history.count(), 0, "Delivery feedback must not wait for history")
                XCTAssertNil(fixture.pipeline.lastOutcome)
            }

            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.scripts, [.init(text: "漢語 Glyvox", path: fixture.firstScript.path)])
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.rawTranscript, "汉语 floze")
            XCTAssertEqual(record.refinedText, "汉语 floze")
            XCTAssertEqual(record.finalText, "漢語 Glyvox")
            XCTAssertEqual(record.outputDestination, TextOutputDestination.script.rawValue)
            XCTAssertEqual(record.outputSucceeded, true)
            XCTAssertFalse(record.inserted, "Script delivery is not insertion into the focused field")
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "漢語 Glyvox")
            XCTAssertEqual(delivered, 1)
        }

        do { // PipelineExecutesScriptOnceAndStoresMatchingAudioAndText
            let text = "繁體中文🙂\n'quoted' \"double\" $HOME; $(touch injected) `touch injected`\nlast line"
            let fixture = try Fixture(speech: AutomationSpeech([.text(text)]), executeScript: true)
            defer { fixture.cleanUp() }
            fixture.settings.audioRetention = .week
            try Data("#!/bin/sh\n/bin/cat > received.txt\nprintf 'attempt\\n' >> attempts.txt\n".utf8).write(to: fixture.firstScript)
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertEqual(try Data(contentsOf: fixture.directory.appendingPathComponent("received.txt")), Data(text.utf8))
            XCTAssertEqual(try String(contentsOf: fixture.directory.appendingPathComponent("attempts.txt"), encoding: .utf8), "attempt\n")
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("injected").path))
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.finalText, text)
            XCTAssertEqual(record.outputSucceeded, true)
            XCTAssertFalse(record.inserted)
            XCTAssertEqual(try fixture.history.audioSamples(for: record).count, Fixture.samples.count)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
        }
    }

    /// Script and cursor destinations are snapshotted while recording, and speech or
    /// microphone-interruption recovery keeps the original output.
    func testOutputDestinationIsSnapshottedThroughRecordingAndRecovery() async throws {
        do { // ScriptDestinationAndPathAreSnapshottedWhileRecording
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            try await fixture.pipeline.startFromAutomation()

            fixture.settings.outputDestination = .cursor
            fixture.settings.outputScriptPath = fixture.secondScript.path
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.scripts, [.init(text: "Final words", path: fixture.firstScript.path)])
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertEqual(try fixture.history.recent().first?.outputDestination, TextOutputDestination.script.rawValue)
        }

        do { // CursorDestinationDoesNotTurnIntoScriptDeliveryMidRecording
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.settings.outputDestination = .cursor
            var delivered = 0
            fixture.pipeline.onOutputDelivered = {
                delivered += 1
                XCTAssertEqual(fixture.pipeline.state, .inserting)
                XCTAssertEqual(try? fixture.history.count(), 0)
                XCTAssertNil(fixture.pipeline.lastOutcome)
            }
            try await fixture.pipeline.startFromAutomation()

            fixture.settings.outputDestination = .script
            fixture.settings.outputScriptPath = fixture.secondScript.path
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(fixture.probe.insertedTexts, ["Final words"])
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.outputDestination, TextOutputDestination.cursor.rawValue)
            XCTAssertEqual(record.outputSucceeded, true)
            XCTAssertTrue(record.inserted)
            XCTAssertEqual(delivered, 1)
        }

        do { // SpeechRecoveryKeepsOriginalScriptDestinationAndPath
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("Recovered words")]))
            defer { fixture.cleanUp() }
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await waitUntil("Speech failure retains audio") { fixture.pipeline.hasRecoverableRecording && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)

            fixture.settings.outputDestination = .cursor
            fixture.settings.outputScriptPath = fixture.secondScript.path
            fixture.pipeline.retryRecording()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.scripts, [.init(text: "Recovered words", path: fixture.firstScript.path)])
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertEqual(try fixture.history.recent().first?.outputSucceeded, true)
        }

        do { // MicrophoneInterruptionRecoveryKeepsOriginalOutput
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            try await fixture.pipeline.startFromAutomation()
            fixture.settings.outputDestination = .cursor
            fixture.settings.outputScriptPath = fixture.secondScript.path
            fixture.recorder.interruptionHandler?(.inputChanged)
            try await waitUntil("Interrupted audio is recoverable") {
                fixture.pipeline.hasRecoverableRecording && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery
            }

            XCTAssertEqual(fixture.probe.blockedRecordings, 1)
            XCTAssertEqual(try fixture.history.count(), 0)
            fixture.pipeline.retryRecording()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.scripts, [.init(text: "Final words", path: fixture.firstScript.path)])
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertEqual(try fixture.history.count(), 1)
        }
    }

    /// A failed script keeps the final text without paste or retry, review-only
    /// retranscription and recovery never run it, and disabled insertion suppresses it.
    func testFailedReviewOnlyOrDisabledOutputNeverRepeatsOrRunsScripts() async throws {
        do { // ScriptFailurePreservesFinalTextWithoutPasteOrDeliveryRetry
            let fixture = try Fixture(scriptFails: true)
            defer { fixture.cleanUp() }
            fixture.pipeline.onOutputDelivered = { XCTFail("Failed delivery must keep recovery feedback visible") }
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.scripts.count, 1)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.scriptMayHaveRun, true)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertTrue(fixture.pipeline.lastIssue?.contains("script fixture failed") == true)
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.finalText, "Final words")
            XCTAssertEqual(record.outputDestination, TextOutputDestination.script.rawValue)
            XCTAssertEqual(record.outputSucceeded, false)
            XCTAssertFalse(record.inserted)
            XCTAssertNotNil(record.error)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Final words")

            fixture.pipeline.retryRecording()
            await fixture.pipeline.retryHistorySave()
            for _ in 0..<10 { await Task.yield() }
            XCTAssertEqual(fixture.probe.scripts.count, 1, "Saving history or retrying absent audio must never repeat a script")
            XCTAssertEqual(try fixture.history.count(), 1)
        }

        do { // ReviewOnlyRetranscriptionAndRecoveryNeverExecuteScript
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("Reviewed words")]))
            defer { fixture.cleanUp() }
            fixture.pipeline.onOutputDelivered = { XCTFail("Review-only text is not delivered") }
            let original = try fixture.saveOriginal()
            fixture.pipeline.retranscribe(original)
            try await waitUntil("Review speech failure retains audio") { fixture.pipeline.hasRecoverableRecording && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            fixture.pipeline.retryRecording()
            try await waitUntil("Review retry completes") { fixture.pipeline.reviewOutcome != nil && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }

            XCTAssertEqual(fixture.pipeline.reviewOutcome?.final, "Reviewed words")
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertNil(fixture.pipeline.lastOutcome)
            XCTAssertEqual(try fixture.history.recent(), [original])
        }

        do { // InsertionDisabledAlsoSuppressesScripts
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.pipeline.insertionEnabled = false
            fixture.pipeline.onOutputDelivered = { XCTFail("Disabled output is not delivered") }
            fixture.pipeline.processSamples(Fixture.samples)
            try await finished(fixture)

            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Final words")
            XCTAssertFalse(try XCTUnwrap(fixture.history.recent().first).inserted)
        }
    }

    /// Cancel cannot interrupt a script already delivering, a cancelled startup cannot revive
    /// or cancel a newer recording, and cancelling a start returns before an uncooperative
    /// preflight finishes.
    func testAutomationCancelRacesNeverInterruptDeliveryReviveOrCancelNewerRecordings() async throws {
        do { // AutomationCancelCannotInterruptScriptAfterDeliveryStarts
            let gate = AutomationStartupGate()
            let fixture = try Fixture(deliveryGate: gate)
            defer { gate.release(); fixture.cleanUp() }
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await waitUntil("Script delivery starts") { gate.callCount == 1 }
            XCTAssertEqual(fixture.pipeline.state, .inserting)
            do {
                try fixture.pipeline.cancelFromAutomation()
                XCTFail("An external side effect already in flight cannot be cancelled safely")
            } catch {}
            XCTAssertTrue(fixture.pipeline.isBusy)
            gate.release()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.scripts.count, 1)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertEqual(try fixture.history.recent().first?.outputSucceeded, true)
            XCTAssertEqual(try fixture.history.count(), 1)
        }

        do { // CancelledStartupCannotReviveOrCancelNewAutomationRecording
            let gate = AutomationStartupGate()
            let fixture = try Fixture(startupGate: gate)
            let firstStart = Task { () -> Bool in
                do { try await fixture.pipeline.startFromAutomation(); return true }
                catch { return false }
            }
            defer { gate.release(); firstStart.cancel(); fixture.cleanUp() }
            try await waitUntil("First startup reaches suspended preflight") { gate.callCount == 1 }
            do {
                try await fixture.pipeline.startFromAutomation()
                XCTFail("Concurrent automation start must fail instead of starting another microphone")
            } catch {}
            XCTAssertEqual(gate.callCount, 1)
            XCTAssertEqual(fixture.recorder.startCount, 0)

            XCTAssertEqual(try fixture.pipeline.stopFromAutomation(), .cancelledBeforeRecording)
            try await fixture.pipeline.startFromAutomation()
            XCTAssertTrue(fixture.pipeline.isRecording)
            XCTAssertEqual(fixture.recorder.startCount, 1)
            gate.release()
            let firstSucceeded = await firstStart.value
            XCTAssertFalse(firstSucceeded, "The superseded start must not report the newer recording as its success")
            XCTAssertTrue(fixture.pipeline.isRecording, "A stale startup must not cancel the replacement recording")
            XCTAssertTrue(fixture.recorder.isRecording)
            XCTAssertEqual(fixture.recorder.startCount, 1)
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)
        }

        do { // CancellingAutomationStartReturnsBeforeUncooperativePreflightFinishes
            let gate = AutomationStartupGate()
            let fixture = try Fixture(startupGate: gate)
            let returned = expectation(description: "Cancelled automation start returns without waiting for preflight")
            let start = Task {
                do {
                    try await fixture.pipeline.startFromAutomation()
                    XCTFail("A cancelled startup must not report success")
                } catch {}
                returned.fulfill()
            }
            defer { gate.release(); start.cancel(); fixture.cleanUp() }
            try await waitUntil("Startup reaches uncooperative preflight") { gate.callCount == 1 }

            start.cancel()
            // The gate remains suspended throughout this deadline. Awaiting the child
            // startup directly would hang here despite cancellation of its caller. Stay below
            // the 15 seconds after which a start gives up by itself, or that would pass too.
            await fulfillment(of: [returned], timeout: 10)
            XCTAssertFalse(fixture.pipeline.isBusy)
            XCTAssertFalse(fixture.pipeline.isRecording)
            XCTAssertEqual(fixture.recorder.startCount, 0)

            gate.release()
            await start.value
            for _ in 0..<20 { await Task.yield() }
            XCTAssertFalse(fixture.pipeline.isRecording, "A late preflight response must not revive the cancelled recording")
            XCTAssertFalse(fixture.pipeline.isBusy)
            XCTAssertEqual(fixture.recorder.startCount, 0)
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)
        }
    }

    /// A missing script, setup changed during the permission wait, a microphone start failure
    /// with a hidden HUD and revoked permission all block capture and open recovery.
    func testBlockedStartupNeverCapturesAndOpensRecovery() async throws {
        do { // MissingScriptBlocksAutomationBeforeMicrophoneStarts
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.settings.outputScriptPath = fixture.directory.appendingPathComponent("missing-script").path
            do {
                try await fixture.pipeline.startFromAutomation()
                XCTFail("Missing script must block recording")
            } catch {}
            XCTAssertEqual(fixture.recorder.startCount, 0)
            XCTAssertFalse(fixture.pipeline.isRecording)
            XCTAssertFalse(fixture.pipeline.isBusy)
            XCTAssertNotNil(fixture.pipeline.lastIssue)
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
        }

        do { // SetupChangesDuringPermissionWaitBlockCapture
            for change in ["speech", "refinement", "microphone", "profile"] {
                let gate = AutomationStartupGate()
                let fixture = try Fixture(permissionGate: gate, verbatim: change == "profile")
                let start = Task { () -> Bool in
                    do { try await fixture.pipeline.startFromAutomation(); return true }
                    catch { return false }
                }
                defer { gate.release(); start.cancel(); fixture.cleanUp() }
                try await waitUntil("Permission request suspends") { gate.callCount == 1 }
                switch change {
                case "speech": fixture.settings.asr.language = "zh"
                case "refinement": fixture.settings.llm.minWordsForLLM += 1
                case "profile": fixture.profiles.setActive(RefinementProfile.cleanID)
                default: fixture.settings.microphone.channelIndex = 1
                }
                gate.release()

                let succeeded = await start.value
                XCTAssertFalse(succeeded, "A changed \(change) setup must be checked again before capture")
                XCTAssertEqual(fixture.recorder.startCount, 0)
                XCTAssertFalse(fixture.pipeline.isRecording)
                XCTAssertNotNil(fixture.pipeline.lastIssue)
                XCTAssertEqual(fixture.probe.blockedRecordings, 1)
                XCTAssertTrue(fixture.probe.scripts.isEmpty)
            }
        }

        do { // MicrophoneStartFailureOpensRecoveryEvenWithHiddenHUD
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.settings.hudStyle = .none
            fixture.recorder.failOnStart = true

            do {
                try await fixture.pipeline.startFromAutomation()
                XCTFail("Recording must fail when the selected microphone disappears")
            } catch {}

            XCTAssertEqual(fixture.probe.blockedRecordings, 1)
            XCTAssertNotNil(fixture.pipeline.lastIssue)
            XCTAssertFalse(fixture.pipeline.isRecording)
            XCTAssertFalse(fixture.pipeline.isBusy)
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)
        }

        do { // PermissionRevokedDuringStartupOpensRecovery
            let fixture = try Fixture(microphoneGranted: false)
            defer { fixture.cleanUp() }
            fixture.settings.hudStyle = .none

            do {
                try await fixture.pipeline.startFromAutomation()
                XCTFail("Revoked microphone permission must block recording")
            } catch {}

            XCTAssertEqual(fixture.recorder.startCount, 0)
            XCTAssertEqual(fixture.probe.blockedRecordings, 1)
            XCTAssertNotNil(fixture.pipeline.lastIssue)
            XCTAssertFalse(fixture.pipeline.isBusy)
        }
    }

    func testRefinementSkipsVerbatimFallsBackOnCLIFailureAndUsesCapturedSettings() async throws {
        do { // VerbatimRecordingDoesNotStartConfiguredCLI
            let fixture = try Fixture(verbatim: true)
            defer { fixture.cleanUp() }
            let fakeCLI = fixture.directory.appendingPathComponent("fake-codex")
            let marker = URL(fileURLWithPath: fakeCLI.path + ".started")
            try Data("#!/bin/sh\n/usr/bin/touch \"$0.started\"\nexit 1\n".utf8).write(to: fakeCLI)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCLI.path)
            fixture.settings.llm = LLMConfig(kind: .codex, cliPaths: ["codex": fakeCLI.path])

            try await fixture.pipeline.startFromAutomation()
            // Discovery normally starts as soon as recording begins. The local fake
            // exits immediately; no installed CLI or account is used by this test.
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Final words")
            XCTAssertEqual(fixture.pipeline.lastOutcome?.llmSkippedReason, "Verbatim: no LLM")
        }

        do { // CLIFailureDeliversRawTranscriptAndRecordsTheFailure
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            let fakeCLI = fixture.directory.appendingPathComponent("failing-codex")
            try Data("#!/bin/sh\nexit 17\n".utf8).write(to: fakeCLI)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCLI.path)
            fixture.settings.llm = LLMConfig(kind: .codex, model: "fixture-model", cliPaths: ["codex": fakeCLI.path], minWordsForLLM: 0)

            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)

            XCTAssertEqual(fixture.probe.scripts, [.init(text: "Final words", path: fixture.firstScript.path)])
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.llmSkippedReason, "LLM failed, using raw transcript")
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.rawTranscript, "Final words")
            XCTAssertEqual(record.finalText, "Final words")
            XCTAssertEqual(record.outputSucceeded, true)
            XCTAssertNotNil(record.error)
            XCTAssertNotNil(fixture.pipeline.lastIssue)
        }

        do { // AMissingModelDeliversRawTranscriptAndNamesTheModel
            let fixture = try Fixture(refiner: MissingModelRefiner())
            defer { fixture.cleanUp() }
            fixture.settings.llm = LLMConfig(kind: .openAI, model: "retired-model", minWordsForLLM: 0)
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            XCTAssertEqual(fixture.probe.scripts, [.init(text: "Final words", path: fixture.firstScript.path)])
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.finalText, "Final words")
            XCTAssertEqual(record.error?.contains("retired-model"), true, record.error ?? "No error")
            XCTAssertEqual(fixture.settings.llm.model, "retired-model", "The user's choice is never replaced")
        }

        do { // RefinementPreparationKeepsCapturedSettingsWhenSelectionChanges
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            let fakeCLI = fixture.directory.appendingPathComponent("failing-codex")
            try Data("#!/bin/sh\nexit 17\n".utf8).write(to: fakeCLI)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCLI.path)
            let captured = LLMConfig(kind: .codex, model: "captured-model",
                                     cliPaths: ["codex": fakeCLI.path], minWordsForLLM: 0)
            fixture.settings.llm = captured
            var inspected: [LLMConfig] = []
            var loaded: [LLMConfig] = []
            fixture.pipeline.prepareRefinement = { config in
                inspected.append(config)
                fixture.settings.llm = LLMConfig(kind: .none)
                loaded.append(config)
                return .unmanaged
            }

            fixture.pipeline.processSamples(Fixture.samples)
            try await finished(fixture)

            XCTAssertEqual(inspected, [captured])
            XCTAssertEqual(loaded, [captured], "Preparation and refinement must use the same settings snapshot")
            XCTAssertEqual(fixture.settings.llm.kind, .none)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Final words")
            XCTAssertEqual(fixture.probe.scripts.count, 1)
        }
    }

    /// Loading a large model the first time can outlast a start's deadline. The load goes on, the
    /// start says so and never opens the microphone, and the next one finds the model ready (AD-360).
    func testAStartThatRunsOutOfTimeLetsItsModelLoad() async throws {
        func start(_ fixture: Fixture) -> Task<String, Never> {
            Task { do { try await fixture.pipeline.startFromAutomation(); return "started" } catch { return error.localizedDescription } }
        }
        do {
            let engine = SlowLoadingSpeech(), deadline = AutomationStartupGate()
            let fixture = try Fixture(engine: engine)
            defer { engine.gate.release(); deadline.release(); fixture.cleanUp() }
            fixture.pipeline.automationStartSleep = { _ in await deadline.enter() }
            let first = start(fixture)
            try await waitUntil("The model is loading") { engine.gate.callCount == 1 && deadline.callCount == 1 }
            deadline.release()
            let message = await first.value
            XCTAssertEqual(message, "The speech model is still loading. Try again in a moment.")
            XCTAssertFalse(fixture.pipeline.isBusy)
            XCTAssertEqual(fixture.pipeline.continuedModelLoads.count, 1)

            engine.gate.release()
            try await waitUntil("The load goes on by itself") { fixture.pipeline.continuedModelLoads.isEmpty }
            XCTAssertEqual(fixture.recorder.startCount, 0, "Nobody waits for that start any more")
            XCTAssertFalse(fixture.pipeline.isBusy)

            fixture.pipeline.automationStartSleep = { try await Task.sleep(for: .seconds($0)) }
            try await fixture.pipeline.startFromAutomation()
            XCTAssertTrue(fixture.pipeline.isRecording)
            let loads = await engine.loads
            XCTAssertEqual(loads, 1)
        }
        do { // Quitting never waits for such a load
            let engine = SlowLoadingSpeech(), deadline = AutomationStartupGate()
            let fixture = try Fixture(engine: engine)
            defer { engine.gate.release(); deadline.release(); fixture.cleanUp() }
            fixture.pipeline.automationStartSleep = { _ in await deadline.enter() }
            let first = start(fixture)
            try await waitUntil("The model is loading") { engine.gate.callCount == 1 && deadline.callCount == 1 }
            deadline.release()
            _ = await first.value
            let load = try XCTUnwrap(fixture.pipeline.continuedModelLoads.values.first)
            fixture.pipeline.beginQuitting()
            XCTAssertTrue(load.isCancelled)
        }
        do { // The model is ready, and something else takes too long
            let permission = AutomationStartupGate(), deadline = AutomationStartupGate()
            let fixture = try Fixture(engine: PinnedSpeech(), permissionGate: permission)
            defer { permission.release(); deadline.release(); fixture.cleanUp() }
            fixture.pipeline.automationStartSleep = { _ in await deadline.enter() }
            let first = start(fixture)
            try await waitUntil("The start waits after loading") { permission.callCount == 1 && deadline.callCount == 1 }
            deadline.release()
            let message = await first.value
            XCTAssertEqual(message, "Recording startup timed out. Open Glyvox to check the selected model and permissions.")
            XCTAssertTrue(fixture.pipeline.continuedModelLoads.isEmpty)
        }
    }

    /// A script that is gone never ran, so a command may offer it again (AD-360).
    func testAScriptThatIsGoneNeverRan() async throws {
        let fixture = try Fixture(executeScript: true)
        defer { fixture.cleanUp() }
        try await fixture.pipeline.startFromAutomation()
        try FileManager.default.removeItem(at: fixture.firstScript)
        let finished = try await fixture.pipeline.finishFromAutomation()
        XCTAssertEqual(finished.record?.outputSucceeded, false)
        XCTAssertFalse(finished.outcome.scriptMayHaveRun)
    }

    func testRepeatedStopsAndMaximumTimerDeliverOnceAndNeverStopAReplacement() async throws {
        do { // RepeatedAutomationStopDeliversOnlyOnce
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            try await fixture.pipeline.startFromAutomation()
            try await fixture.pipeline.startFromAutomation()
            XCTAssertEqual(fixture.recorder.startCount, 1)
            for _ in 0..<5 { XCTAssertEqual(try fixture.pipeline.stopFromAutomation(), .stopped) }
            // The release grace still records, but that recording is ending (AD-360).
            do {
                try await fixture.pipeline.startFromAutomation()
                XCTFail("A recording that is ending must not pass for a new one")
            } catch { XCTAssertEqual(error.localizedDescription, "Glyvox is already starting or processing a recording.") }
            try await finished(fixture)
            XCTAssertEqual(try fixture.pipeline.stopFromAutomation(), .notRecording, "A shortcut may always stop first")
            XCTAssertEqual(try fixture.pipeline.cancelFromAutomation(), .nothingToCancel)

            XCTAssertEqual(fixture.probe.scripts.count, 1)
            XCTAssertEqual(try fixture.history.count(), 1)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.final, "Final words")

            try await fixture.pipeline.startFromAutomation()
            XCTAssertEqual(fixture.recorder.startCount, 2, "Afterwards it starts as usual")
            XCTAssertEqual(try fixture.pipeline.cancelFromAutomation(), .cancelled)
        }

        do { // MaximumRecordingTimerStopsAndDeliversOnlyOnce
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            // The injected limit stands in for the 10-second setting minimum.
            fixture.pipeline.recordingLimitSeconds = { _, _ in 1 }
            let started = Date()
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("Maximum recording time delivers the transcript") {
                fixture.pipeline.lastOutcome != nil && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery
            }
            XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.9)
            XCTAssertFalse(fixture.recorder.isRecording)
            XCTAssertNil(fixture.pipeline.recordingStartedAt)
            try fixture.pipeline.stopFromAutomation()
            try await Task.sleep(for: .milliseconds(450))

            XCTAssertEqual(fixture.recorder.stopCount, 1)
            XCTAssertEqual(fixture.probe.scripts.count, 1)
            XCTAssertEqual(try fixture.history.count(), 1)
        }

        do { // CancelledMaximumTimerCannotStopReplacementRecording
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.pipeline.recordingLimitSeconds = { _, _ in 1 }
            try await fixture.pipeline.startFromAutomation()
            try await Task.sleep(for: .milliseconds(50))
            try fixture.pipeline.cancelFromAutomation()
            fixture.pipeline.recordingLimitSeconds = { _, _ in 30 }
            try await fixture.pipeline.startFromAutomation()
            // Pass the cancelled session's original deadline with a new session active.
            try await Task.sleep(for: .milliseconds(1_250))

            XCTAssertTrue(fixture.pipeline.isRecording)
            XCTAssertTrue(fixture.recorder.isRecording)
            XCTAssertEqual(fixture.recorder.stopCount, 0)
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            XCTAssertEqual(fixture.recorder.stopCount, 1)
            XCTAssertEqual(fixture.probe.scripts.count, 1)
        }
    }

    // MARK: - Pending recordings (AD-063)

    private func recordOnce(_ fixture: Fixture) async throws {
        try await fixture.pipeline.startFromAutomation()
        try fixture.pipeline.stopFromAutomation()
        try await waitUntil("Recording processed") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
    }

    func testKeptRecordingsAllowNewDictationAndRetryToTheirOwnTargets() async throws {
        do { // FailedRecordingNoLongerBlocksNewDictation
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("New words"), .text("Recovered words")]))
            defer { fixture.cleanUp() }
            try await recordOnce(fixture)
            let kept = try XCTUnwrap(fixture.pipeline.latestPendingDictation)
            XCTAssertTrue(kept.issue.contains("Captured audio is kept for retry"))
            XCTAssertEqual(fixture.probe.blockedRecordings, 1, "A kept recording still opens its recovery")

            // A new dictation records and delivers with the current destination.
            fixture.settings.outputScriptPath = fixture.secondScript.path
            try await recordOnce(fixture)
            XCTAssertEqual(fixture.recorder.startCount, 2)
            XCTAssertEqual(fixture.probe.scripts, [.init(text: "New words", path: fixture.secondScript.path)])
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [kept.id], "The earlier recording stays available")
            XCTAssertEqual(fixture.pipeline.latestPendingDictation?.issue, kept.issue, "Its own failure text survives the success")
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertTrue(fixture.pipeline.hasRecoverableRecording, "Quit still warns about the kept recording")

            // Explicit retry keeps the original destination.
            fixture.pipeline.retryRecording(kept.id)
            try await waitUntil("Retry delivers") { fixture.probe.scripts.count == 2 && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(fixture.probe.scripts.last, .init(text: "Recovered words", path: fixture.firstScript.path))
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertEqual(try fixture.history.count(), 2)
        }

        do { // SecondFailureKeepsBothAndOlderItemRetriesToItsOwnTarget
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .failure, .text("Older words"), .failure, .text("Newer words")]))
            defer { fixture.cleanUp() }
            try await recordOnce(fixture)
            fixture.settings.outputScriptPath = fixture.secondScript.path
            try await recordOnce(fixture)
            let pending = fixture.pipeline.pendingRecordings
            XCTAssertEqual(pending.count, 2)
            XCTAssertEqual(fixture.pipeline.latestPendingDictation?.id, pending[1].id)
            XCTAssertEqual(fixture.probe.blockedRecordings, 2)

            fixture.pipeline.retryRecording(pending[0].id)
            try await waitUntil("Older retry delivers") { fixture.probe.scripts.count == 1 && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(fixture.probe.scripts, [.init(text: "Older words", path: fixture.firstScript.path)])
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [pending[1].id])

            // A failed retry keeps the same audio entry and its target.
            fixture.pipeline.retryRecording(pending[1].id)
            try await waitUntil("Failed retry keeps audio") { !fixture.pipeline.isBusy && fixture.pipeline.lastIssue != nil }
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [pending[1].id])
            fixture.settings.outputScriptPath = fixture.firstScript.path
            fixture.pipeline.retryRecording()
            try await waitUntil("Newer retry delivers") { fixture.probe.scripts.count == 2 && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(fixture.probe.scripts.last, .init(text: "Newer words", path: fixture.secondScript.path))
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
        }
    }

    /// AD-266: sound without words may be speech the model missed. From three seconds the
    /// recording waits for a retry; a shorter one ends quietly like an accidental press.
    func testARecordingWithoutWordsIsKeptAndEveryRetryKeepsItUntilItHasWords() async throws {
        do { // Kept with its reason, through an empty retry, until a retry finds the words
            let fixture = try Fixture(speech: AutomationSpeech([.text(""), .text(" \n"), .text("Found words")]))
            defer { fixture.cleanUp() }
            fixture.recorder.sampleCount = 48_000
            try await recordOnce(fixture)
            let kept = try XCTUnwrap(fixture.pipeline.latestPendingDictation)
            XCTAssertEqual(kept.issue, "No speech was recognized. Captured audio is kept for retry.")
            XCTAssertEqual(kept.seconds, 3, accuracy: 0.001)
            XCTAssertEqual(fixture.pipeline.lastIssue, kept.issue)
            XCTAssertEqual(fixture.pipeline.state, .failed(kept.issue))
            XCTAssertEqual(fixture.probe.blockedRecordings, 1, "Home opens with the kept recording")
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)

            fixture.pipeline.retryRecording(kept.id)
            try await waitUntil("Empty retry ends") { !fixture.pipeline.isBusy }
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [kept.id], "The same entry stays")
            XCTAssertEqual(fixture.pipeline.lastIssue, kept.issue)

            fixture.pipeline.retryRecording(kept.id)
            try await waitUntil("Retry delivers") { fixture.probe.scripts.count == 1 && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["Found words"])
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
        }

        do { // Just under three seconds: as before, no message and nothing kept
            let fixture = try Fixture(speech: AutomationSpeech([.text("")]))
            defer { fixture.cleanUp() }
            fixture.recorder.sampleCount = 47_840
            try await recordOnce(fixture)
            XCTAssertEqual(fixture.pipeline.state, .idle)
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
        }

        // A kept recording of any length, with words missing or no sound at all, survives its retry.
        for (amplitude, reason) in [(0.125, "No speech was recognized."), (0, "No sound was heard in this recording.")] as [(Float, String)] {
            let fixture = try Fixture(speech: AutomationSpeech([.text("")]))
            defer { fixture.cleanUp() }
            fixture.pipeline.retain([Float](repeating: amplitude, count: 8_000), context: .empty, target: nil, issue: "Interrupted")
            let kept = try XCTUnwrap(fixture.pipeline.latestPendingDictation)
            fixture.pipeline.retryRecording(kept.id)
            try await waitUntil("Retry ends") { !fixture.pipeline.isBusy }
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [kept.id], reason)
            XCTAssertEqual(fixture.pipeline.latestPendingDictation?.issue, reason + " Captured audio is kept for retry.")
            XCTAssertEqual(fixture.pipeline.lastIssue, fixture.pipeline.latestPendingDictation?.issue)
            fixture.pipeline.discardRecording(kept.id)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording, "Only a discard removes it")
        }
    }

    /// AD-266: a noisy room can fill the three places. The next press says what to do, and
    /// no kept recording makes room by itself.
    func testRecordingsWithoutWordsFillTheQueueWithoutDroppingAny() async throws {
        let fixture = try Fixture(speech: AutomationSpeech([.text(""), .text(""), .text(""), .text("After discard")]))
        defer { fixture.cleanUp() }
        fixture.recorder.sampleCount = 48_000
        for _ in 0..<DictationPipeline.maximumPendingRecordings { try await recordOnce(fixture) }
        let kept = fixture.pipeline.pendingRecordings
        XCTAssertEqual(kept.count, DictationPipeline.maximumPendingRecordings)
        let blocked = fixture.probe.blockedRecordings

        fixture.pipeline.startRecording()
        XCTAssertEqual(fixture.recorder.startCount, DictationPipeline.maximumPendingRecordings, "No capture starts")
        XCTAssertEqual(fixture.pipeline.lastIssue,
                       "Several recordings are waiting for retry. Open Glyvox to retry or discard one before recording again.")
        XCTAssertEqual(fixture.probe.blockedRecordings, blocked + 1, "Home opens with the kept recordings")
        XCTAssertEqual(fixture.pipeline.pendingRecordings, kept)

        fixture.pipeline.discardRecording(kept[0].id)
        try await recordOnce(fixture)
        XCTAssertEqual(fixture.probe.scripts.map(\.text), ["After discard"])
        XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), kept.dropFirst().map(\.id))
    }

    /// AD-266: History's review says why it has no text, at any length. The recording stays in
    /// History, and a review kept for retry stays until its sheet closes.
    func testAReviewWithoutWordsSaysWhy() async throws {
        for (amplitude, reason) in [(0.125, "No speech was recognized."), (0, "No sound was heard in this recording.")] as [(Float, String)] {
            let fixture = try Fixture(speech: AutomationSpeech([.text("")]))
            defer { fixture.cleanUp() }
            let original = try fixture.saveOriginal()
            fixture.pipeline.retranscribe { [Float](repeating: amplitude, count: 16_000) }
            try await waitUntil("Review ends") { !fixture.pipeline.isBusy }
            XCTAssertEqual(fixture.pipeline.lastIssue, reason)
            XCTAssertNil(fixture.pipeline.reviewOutcome)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
            XCTAssertEqual(try fixture.history.recent(), [original])
        }

        let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("")]))
        defer { fixture.cleanUp() }
        fixture.pipeline.retranscribe(try fixture.saveOriginal())
        try await waitUntil("Failed review ends") { fixture.pipeline.hasRecoverableRecording && !fixture.pipeline.isBusy }
        let kept = fixture.pipeline.pendingRecordings.map(\.id)
        fixture.pipeline.retryRecording()
        try await waitUntil("Empty review retry ends") { !fixture.pipeline.isBusy }
        XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), kept)
        XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.isReview), [true])
        XCTAssertEqual(fixture.pipeline.lastIssue, "No speech was recognized. Captured audio is kept for retry.")
        fixture.pipeline.dismissReview()
        XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
    }

    func testFullQueueAndCancellationNeverDropKeptAudio() async throws {
        do { // FullRecoveryQueueBlocksNewRecordingInsteadOfDroppingAudio
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .failure, .failure, .text("After discard")]))
            defer { fixture.cleanUp() }
            for _ in 0..<DictationPipeline.maximumPendingRecordings { try await recordOnce(fixture) }
            let kept = fixture.pipeline.pendingRecordings
            XCTAssertEqual(kept.count, DictationPipeline.maximumPendingRecordings)
            XCTAssertFalse(fixture.pipeline.canKeepAnotherRecording)
            let blocked = fixture.probe.blockedRecordings

            fixture.pipeline.startRecording()
            XCTAssertEqual(fixture.recorder.startCount, DictationPipeline.maximumPendingRecordings, "No capture starts")
            XCTAssertEqual(fixture.probe.blockedRecordings, blocked + 1, "Home opens with the kept recordings")
            XCTAssertNotNil(fixture.pipeline.lastIssue)
            do { try await fixture.pipeline.startFromAutomation(); XCTFail("Automation must not exceed the bound") } catch {}
            XCTAssertEqual(fixture.pipeline.pendingRecordings, kept, "No kept audio is dropped")

            fixture.pipeline.discardRecording(kept[0].id)
            XCTAssertTrue(fixture.pipeline.canKeepAnotherRecording)
            try await recordOnce(fixture)
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["After discard"])
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), Array(kept.dropFirst()).map(\.id))
        }

        do { // CancellingANewRecordingOrRetryKeepsEarlierAudio
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("Recovered words")]))
            defer { fixture.cleanUp() }
            try await recordOnce(fixture)
            let kept = try XCTUnwrap(fixture.pipeline.latestPendingDictation)
            try await fixture.pipeline.startFromAutomation()
            try fixture.pipeline.cancelFromAutomation()
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [kept.id])
            fixture.pipeline.retryRecording(kept.id)
            fixture.pipeline.cancel()
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [kept.id], "Only an explicit discard removes audio")
            fixture.pipeline.discardRecording(kept.id)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
        }
    }

    func testDataCleanupCoversEveryKeptRecordingAndReviewRecoveryStaysSeparate() async throws {
        do { // DataCleanupAppliesToEveryKeptRecording
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .failure, .failure, .failure] + ["First", "Second", "Second again"].map { .text($0 + " words") }))
            defer { fixture.cleanUp() }
            for _ in 0..<3 { try await recordOnce(fixture) }
            try fixture.pipeline.beginDataMaintenance()
            try await fixture.pipeline.prepareDataRemoval(.history)
            fixture.pipeline.endDataMaintenance()
            let kept = fixture.pipeline.pendingRecordings.map(\.id)
            XCTAssertEqual(kept.count, 3, "History cleanup keeps the audio")

            // AD-296: the words of a retry were shown nowhere, and its audio was gone.
            // Now they are in History and the command returns them. A failed retry
            // stays a recording whose text only goes to History.
            do { _ = try await fixture.pipeline.retryFromAutomation(kept[0]); XCTFail("The first retry fails") } catch {}
            XCTAssertEqual(Set(fixture.pipeline.pendingRecordings.map(\.id)), Set(kept))
            var notices: [(text: String, reopens: Bool)] = []
            fixture.pipeline.onStateChange = { [weak pipeline = fixture.pipeline] in
                if case .notice(let text, _) = $0 { notices.append((text, pipeline?.reopensRecordingWindow ?? false)) }
            }
            let finished = try await fixture.pipeline.retryFromAutomation(kept[0])
            XCTAssertEqual(finished.outcome.final, "First words")
            let record = try XCTUnwrap(finished.record)
            XCTAssertEqual(record.finalText, "First words")
            XCTAssertEqual(record.deliveryStatus, .notDelivered)
            XCTAssertNil(record.appBundleId)
            let reason = "Nothing was pasted because you removed History after this recording."
            XCTAssertEqual(record.error, reason)
            XCTAssertEqual(notices.map(\.text), [reason + " Your text is kept in History."])
            XCTAssertEqual(notices.map(\.reopens), [true], "Home's and the menu's retry show it too")
            XCTAssertFalse(fixture.pipeline.reopensRecordingWindow)
            XCTAssertNil(fixture.pipeline.reviewOutcome)
            XCTAssertEqual(Set(fixture.pipeline.pendingRecordings.map(\.id)), Set(kept.dropFirst()))

            // Until the text is saved, its audio stays. Retrying again replaces the text.
            try fixture.history.refuseDictations(true)
            for words in ["Second words", "Second again words"] {
                let unsaved = try await fixture.pipeline.retryFromAutomation(kept[1])
                XCTAssertEqual(unsaved.outcome.final, words)
                XCTAssertNil(unsaved.record, "Never the row of an earlier dictation")
                XCTAssertEqual(Set(fixture.pipeline.pendingRecordings.map(\.id)), Set(kept.dropFirst()))
                XCTAssertEqual(notices.last?.text, reason + " History could not be saved. Unsaved dictations are kept only until you quit Glyvox.")
            }
            try fixture.history.refuseDictations(false)
            await fixture.pipeline.retryHistorySave()
            XCTAssertEqual(try fixture.history.recent().map(\.finalText).sorted(), ["First words", "Second again words"])
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [kept[2]])
            XCTAssertTrue(fixture.probe.scripts.isEmpty, "Cleaned recordings never deliver to their old destination")
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)

            try fixture.pipeline.beginDataMaintenance()
            try await fixture.pipeline.prepareDataRemoval(.audio)
            fixture.pipeline.endDataMaintenance()
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
        }

        do { // ReviewRecoveryIsSeparateFromDictationRecoveries
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .failure]))
            defer { fixture.cleanUp() }
            try await recordOnce(fixture)
            let original = try fixture.saveOriginal()
            fixture.pipeline.retranscribe(original)
            try await waitUntil("Review failure kept") { fixture.pipeline.pendingRecordings.count == 2 && !fixture.pipeline.isBusy }
            XCTAssertEqual(fixture.pipeline.pendingRecordings.filter(\.isReview).count, 1)
            XCTAssertFalse(fixture.pipeline.latestPendingDictation?.isReview ?? true)
            fixture.pipeline.dismissReview()
            XCTAssertEqual(fixture.pipeline.pendingRecordings.count, 1)
            XCTAssertFalse(fixture.pipeline.pendingRecordings[0].isReview)
        }
    }

    func testKeptAudioBoundShortensNextRecordingAndRefusesWithoutRoom() async throws {
        // AD-063 review, revised: the kept-audio bound stays hard, but a long
        // recording limit no longer blocks dictation. A new recording may capture
        // the budget that remains (900 s minus kept audio), so its own failure can
        // still be kept; recording is refused only when less than 10 s remain.
        do { // KeptAudioBoundShortensTheNextRecordingInsteadOfBlockingIt
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("Fits")]))
            defer { fixture.cleanUp() }
            fixture.recorder.sampleCount = 400 * 16_000
            try await recordOnce(fixture)
            XCTAssertEqual(fixture.pipeline.pendingRecordings.first?.seconds, 400)
            fixture.recorder.sampleCount = 16_000
            fixture.settings.maxRecordingSeconds = 600
            XCTAssertTrue(fixture.pipeline.canKeepAnotherRecording, "One long kept recording no longer blocks dictation")
            XCTAssertEqual(fixture.pipeline.availableRecordingSeconds, 500, "400 s kept leaves 500 s of a 600 s limit")
            XCTAssertTrue(fixture.pipeline.keptAudioShortensNextRecording)
            fixture.settings.maxRecordingSeconds = 300
            XCTAssertEqual(fixture.pipeline.availableRecordingSeconds, 300)
            XCTAssertFalse(fixture.pipeline.keptAudioShortensNextRecording)
            try await recordOnce(fixture)
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["Fits"])
            XCTAssertEqual(fixture.pipeline.pendingRecordings.count, 1, "No kept audio is dropped")
        }

        // Recording is refused, visibly and before capture, once less than the
        // shortest recording limit (10 s) remains within the bound.
        do { // KeptAudioBoundRefusesRecordingWithoutRoomLeft
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .failure]))
            defer { fixture.cleanUp() }
            fixture.recorder.sampleCount = 600 * 16_000
            try await recordOnce(fixture)
            fixture.recorder.sampleCount = 295 * 16_000
            try await recordOnce(fixture)
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.seconds), [600, 295])
            XCTAssertEqual(fixture.pipeline.availableRecordingSeconds, 5)
            XCTAssertFalse(fixture.pipeline.canKeepAnotherRecording)
            let starts = fixture.recorder.startCount
            fixture.pipeline.startRecording()
            XCTAssertEqual(fixture.recorder.startCount, starts, "No capture starts past the bound")
            guard case .failed = fixture.pipeline.state else { return XCTFail("The refusal must be visible") }
            do { try await fixture.pipeline.startFromAutomation(); XCTFail("Automation must not exceed the bound") } catch {}
            XCTAssertEqual(fixture.pipeline.pendingRecordings.count, 2, "No kept audio is dropped")
            fixture.pipeline.discardRecording(fixture.pipeline.pendingRecordings[1].id)
            XCTAssertTrue(fixture.pipeline.canKeepAnotherRecording)
        }
    }

    func testBudgetStopExplainsItselfOnSuccessAndSpeechFailure() async throws {
        // A recording shortened by kept audio stops at the remaining budget, is
        // processed normally and says why it stopped.
        do { // RecordingStopsAtRemainingBudgetWithANotice
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("Budget words")]))
            defer { fixture.cleanUp() }
            fixture.recorder.sampleCount = 400 * 16_000
            try await recordOnce(fixture)
            fixture.recorder.sampleCount = 16_000
            // Leave half a second of budget so the auto-stop fires quickly.
            fixture.pipeline.keptAudioBudgetSeconds = 400.5
            fixture.pipeline.minimumRecordingWithinBudget = 0.1
            XCTAssertEqual(fixture.pipeline.availableRecordingSeconds, 0.5, accuracy: 0.001)
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("The budget stops capture") { !fixture.pipeline.isRecording }
            try await waitUntil("Recording processed") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["Budget words"])
            if case .notice(let message, let attention) = fixture.pipeline.state {
                XCTAssertTrue(message.hasPrefix("Recording stopped after 0:01"), message)
                XCTAssertTrue(attention)
            } else {
                XCTFail("The early stop must be explained")
            }
            XCTAssertEqual(fixture.pipeline.pendingRecordings.count, 1)
        }

        // AD-077: a budget-shortened recording whose speech recognition fails keeps
        // the reason it stopped early in the failure and in its recovery issue.
        do { // BudgetStopReasonSurvivesASpeechFailure
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .failure, .text("Recovered words")]))
            defer { fixture.cleanUp() }
            fixture.recorder.sampleCount = 400 * 16_000
            try await recordOnce(fixture)
            fixture.recorder.sampleCount = 16_000
            fixture.pipeline.keptAudioBudgetSeconds = 400.5
            fixture.pipeline.minimumRecordingWithinBudget = 0.1
            try await fixture.pipeline.startFromAutomation()
            try await waitUntil("The budget stops capture") { !fixture.pipeline.isRecording }
            try await waitUntil("Recording processed") { !fixture.pipeline.isBusy }
            guard case .failed(let message) = fixture.pipeline.state else {
                return XCTFail("The speech failure must be visible")
            }
            XCTAssertTrue(message.hasPrefix("Transcription failed. Captured audio is kept for retry."), message)
            XCTAssertTrue(message.contains("Recording stopped after 0:01"), "The early stop must be explained: \(message)")
            XCTAssertEqual(fixture.pipeline.pendingRecordings.count, 2)
            XCTAssertTrue(try XCTUnwrap(fixture.pipeline.pendingRecordings.last).issue.contains("Recording stopped after 0:01"))
            XCTAssertNil(fixture.pipeline.limitStop, "The reason is reported once")
            XCTAssertTrue(fixture.probe.scripts.isEmpty)

            // AD-265: retrying that recording later never says it has just reached the limit.
            var retryNotices: [String?] = []
            fixture.pipeline.onStateChange = { [weak pipeline = fixture.pipeline] state in
                if state == .transcribing { retryNotices.append(pipeline?.limitStopNotice) }
            }
            fixture.pipeline.retryRecording()
            try await finished(fixture)
            XCTAssertEqual(retryNotices, [nil])
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["Recovered words"])
        }
    }

    func testRetryKeepsRecordingWhenCancelledInRefinementAndOnlyCopiesDuringPractice() async throws {
        // AD-063 review: a retry resolves its kept recording only once the result
        // is delivered and held for History. Cancelling during refinement keeps it.
        do { // CancellingRetryDuringRefinementKeepsTheRecording
            let refiner = GatedRefiner()
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("Recovered three words"), .text("Recovered three words")]),
                                      refiner: refiner)
            defer { fixture.cleanUp() }
            fixture.settings.llm = LLMConfig(kind: .openAICompatible, model: "fixture-model")
            try await recordOnce(fixture)
            let kept = try XCTUnwrap(fixture.pipeline.latestPendingDictation)
            fixture.pipeline.retryRecording(kept.id)
            try await waitUntil("Retry reaches refinement") { fixture.pipeline.state == .refining && refiner.started }
            fixture.pipeline.cancel()
            try await waitUntil("Cancelled retry settles") { !fixture.pipeline.isBusy }
            XCTAssertEqual(fixture.pipeline.pendingRecordings.map(\.id), [kept.id], "Audio survives a cancelled retry after ASR")
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)

            refiner.release = true
            fixture.pipeline.retryRecording(kept.id)
            try await waitUntil("Second retry delivers") { fixture.probe.scripts.count == 1 && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording, "A delivered retry resolves the recording")
            XCTAssertEqual(try fixture.history.count(), 1)
        }

        // Practice never runs a saved script: a retry while it runs copies only,
        // even when the kept recording's own destination was a script.
        do { // RetryDuringPracticeNeverRunsTheSavedScript
            let fixture = try Fixture(speech: AutomationSpeech([.failure, .text("Recovered words")]))
            defer { fixture.cleanUp() }
            try await recordOnce(fixture)
            let kept = try XCTUnwrap(fixture.pipeline.latestPendingDictation)
            fixture.settings.beginOnboardingPractice()
            defer { fixture.settings.endOnboardingPractice() }
            fixture.pipeline.retryRecording(kept.id)
            try await waitUntil("Practice retry finishes") { !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery && (try? fixture.history.count()) == 1 }
            XCTAssertTrue(fixture.probe.scripts.isEmpty, "The kept recording's script never runs during practice")
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty, "Nothing is pasted")
            XCTAssertEqual(fixture.clipboard.string(forType: .string), "Recovered words")
            XCTAssertEqual(fixture.pipeline.state, .notice(TextInserter.copiedNotice, requiresAttention: false))
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.outputSucceeded, false)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
        }
    }

    // MARK: - Session pins (AD-063)

    func testSessionPinKeepsSpeechModelUntilRecordingEndsOrIsCancelled() async throws {
        do { // LongRecordingKeepsItsSpeechModelPastTheIdleTimeout
            let clock = TestClock()
            let engine = PinnedSpeech()
            let fixture = try Fixture(engine: engine, clock: clock)
            defer { fixture.cleanUp() }
            await fixture.factory.setIdleUnloadMinutes(5)
            defer { Task { await fixture.factory.setIdleUnloadMinutes(0) } }

            try await fixture.pipeline.startFromAutomation()
            clock.advance(9 * 60)  // longer than the 5-minute idle setting
            await fixture.factory.unloadIdle()
            var counts = await engine.counts
            XCTAssertEqual(counts.unloads, 0, "The recording's model stays resident")
            try fixture.pipeline.stopFromAutomation()
            try await finished(fixture)
            counts = await engine.counts
            XCTAssertEqual(counts.prepares, 1, "Stop must not reload the model")
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["Pinned words"])

            // The pin ends with the session; the idle countdown then applies again.
            try await Task.sleep(for: .milliseconds(50))
            clock.advance(6 * 60)
            await fixture.factory.unloadIdle()
            counts = await engine.counts
            XCTAssertEqual(counts.unloads, 1)
        }

        do { // CancelledRecordingReleasesItsSpeechModelPin
            let clock = TestClock()
            let engine = PinnedSpeech()
            let fixture = try Fixture(engine: engine, clock: clock)
            defer { fixture.cleanUp() }
            await fixture.factory.setIdleUnloadMinutes(5)
            defer { Task { await fixture.factory.setIdleUnloadMinutes(0) } }
            try await fixture.pipeline.startFromAutomation()
            fixture.pipeline.cancel()
            try await Task.sleep(for: .milliseconds(50))
            clock.advance(6 * 60)
            await fixture.factory.unloadIdle()
            let counts = await engine.counts
            XCTAssertEqual(counts.unloads, 1)
        }
    }

    /// AD-342: OpenRouter is asked about its date only after it refined a text that was delivered,
    /// and a question that never ends holds back neither that dictation, the next nor quitting.
    func testOpenRouterIsAskedOnlyAfterADeliveryAndNothingWaitsForTheAnswer() async throws {
        let refiner = GatedRefiner()
        refiner.release = true
        let fixture = try Fixture(speech: AutomationSpeech([.text("First words"), .text("Second words"), .text("Third words")]), refiner: refiner)
        defer { fixture.cleanUp() }
        let asked = Locked<[String]>([]), holds = Locked(true)
        let dates = fixture.settings.openRouterDates, lastDay = Date.distantFuture
        dates.fetch = { model in
            asked.withLock { $0.append(model) }
            while holds.value { try? await Task.sleep(for: .milliseconds(5)) }
            return lastDay
        }
        defer { holds.value = false }
        func use(_ kind: LLMProviderKind) {
            var llm = LLMConfig()
            llm.select(kind)
            (llm.model, llm.minWordsForLLM) = ("openai/gpt-4.1-mini", 0)
            fixture.settings.llm = llm
        }
        use(.openAICompatible)
        try await recordOnce(fixture)
        XCTAssertNil(dates.request, "Another service refined it")

        use(.openRouter)
        try await recordOnce(fixture)
        let request = try XCTUnwrap(dates.request)
        try await waitUntil("The question is out") { asked.value == ["openai/gpt-4.1-mini"] }
        try await recordOnce(fixture)
        XCTAssertEqual(fixture.probe.scripts.map(\.text), ["First words", "Second words", "Third words"])
        XCTAssertEqual(try fixture.history.count(), 3)
        XCTAssertFalse(fixture.pipeline.hasPendingDelivery, "Quitting does not wait for it either")

        fixture.pipeline.beginQuitting()
        holds.value = false
        await request.value
        XCTAssertEqual(asked.value.count, 1)
        XCTAssertTrue(dates.answers.isEmpty, "An answer during quitting is dropped")
    }

    /// Raw text was delivered, or nothing was: OpenRouter has refined nothing to ask about.
    func testOpenRouterIsNotAskedAfterAFailedRefinementOrDelivery() async throws {
        for (scriptFails, refines) in [(false, false), (true, true)] {
            let refiner = GatedRefiner()
            refiner.release = true
            let fixture = try Fixture(refiner: refines ? refiner as any Refiner : RefusingRefiner(), scriptFails: scriptFails)
            defer { fixture.cleanUp() }
            fixture.settings.openRouterDates.fetch = { _ in XCTFail("Nothing to ask about"); return nil }
            var llm = LLMConfig()
            llm.select(.openRouter)
            (llm.model, llm.minWordsForLLM) = ("openai/gpt-4.1-mini", 0)
            fixture.settings.llm = llm
            try await recordOnce(fixture)
            XCTAssertEqual(try fixture.history.count(), 1)
            XCTAssertNil(fixture.settings.openRouterDates.request)
        }
    }

    /// AD-391: OpenRouter is asked about a speech model after a delivery, refined or not, and a
    /// model that is gone after its day is named with the recording kept.
    func testOpenRouterIsAskedAboutASpeechModelAfterADeliveryAndAMissingOneIsNamed() async throws {
        let model = "fish-audio/transcribe-1"
        for scriptFails in [false, true] {
            let fixture = try Fixture(scriptFails: scriptFails)
            defer { fixture.cleanUp() }
            fixture.settings.asr = ASRConfig(kind: .openRouter, model: model)
            let asked = Locked<[String]>([])
            fixture.settings.openRouterDates.fetch = { model in asked.withLock { $0.append(model) }; return nil }
            try await recordOnce(fixture)
            await fixture.settings.openRouterDates.request?.value
            XCTAssertEqual(asked.value, scriptFails ? [] : [model])
        }

        let fixture = try Fixture(engine: MissingModelSpeech())
        defer { fixture.cleanUp() }
        fixture.settings.asr = ASRConfig(kind: .openRouter, model: model)
        let dates = fixture.settings.openRouterDates, lastDay = Date.now.addingTimeInterval(-2 * 86_400)
        dates.fetch = { _ in lastDay }
        dates.delivered(transcribedBy: fixture.settings.asr) { true }
        await dates.request?.value
        try await recordOnce(fixture)
        let kept = try XCTUnwrap(fixture.pipeline.latestPendingDictation)
        XCTAssertTrue(kept.issue.contains("Captured audio is kept for retry"), kept.issue)
        XCTAssertTrue(kept.issue.contains("\(model) may have been retired. Choose another model."), kept.issue)
    }

    /// AD-264: cancelling a slow refinement threw away words that were already recognized.
    func testCancellingRefinementKeepsTheWordsInHistoryAsNotDelivered() async throws {
        let refiner = GatedRefiner()
        let fixture = try Fixture(speech: AutomationSpeech([.text("Final words"), .text("Next words")]), refiner: refiner)
        defer { refiner.release = true; fixture.cleanUp() }
        fixture.settings.llm = LLMConfig(kind: .openAICompatible, model: "test-model", minWordsForLLM: 0)
        fixture.settings.audioRetention = .forever
        fixture.dictionary.add(DictionaryEntry(term: "Glyvox", aliases: ["words"]))
        try await fixture.pipeline.startFromAutomation()
        try fixture.pipeline.stopFromAutomation()
        try await waitUntil("Refinement starts") { fixture.pipeline.state == .refining && refiner.started }

        fixture.pipeline.cancel()
        XCTAssertEqual(fixture.pipeline.state, .idle)
        XCTAssertTrue(fixture.pipeline.hasPendingDelivery, "Quit and cleanup see the save from the moment of the cancel")
        XCTAssertThrowsError(try fixture.pipeline.beginDataMaintenance())
        await fixture.pipeline.finishPendingDelivery()

        XCTAssertEqual(try fixture.history.count(), 1)
        let record = try XCTUnwrap(fixture.history.recent().first)
        XCTAssertEqual(record.rawTranscript, "Final words")
        XCTAssertEqual(record.finalText, "Final Glyvox", "The dictionary still applies")
        XCTAssertNil(record.llmEngine)
        XCTAssertEqual(record.deliveryStatus, .notDelivered)
        XCTAssertEqual(record.error, "Cancelled before delivery. The text was not pasted.")
        XCTAssertFalse(try fixture.history.audioSamples(for: record).isEmpty, "Its audio follows the retention setting")
        XCTAssertTrue(fixture.probe.scripts.isEmpty)
        XCTAssertEqual(fixture.pipeline.state, .idle, "No notice follows a cancel")
        XCTAssertNil(fixture.pipeline.lastIssue)
        XCTAssertNil(fixture.pipeline.copyableDictationID)
        XCTAssertFalse(fixture.pipeline.hasRecoverableRecording, "A saved dictation is not also kept for retry")

        // A second cancel has nothing left to save, and the next dictation is its own.
        fixture.pipeline.cancel()
        refiner.release = true
        try await recordOnce(fixture)
        XCTAssertEqual(fixture.probe.scripts.map(\.text), ["Next Glyvox"])
        XCTAssertEqual(try fixture.history.count(), 2)
    }

    func testCommandStopReturnsTheDictationOfItsProfile() async throws {
        do { // The delivered text and its saved row, with the requested profile
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            let profile = fixture.profiles.add(RefinementProfile(name: "Command", instructions: "Keep the words."))
            let chosen = fixture.profiles.activeProfile.id
            try await fixture.pipeline.startFromAutomation(RecordingRequest(profileID: profile.id, showsWindow: true))
            XCTAssertTrue(fixture.pipeline.requiresRecordingWindow)
            let finished = try await fixture.pipeline.finishFromAutomation()
            XCTAssertEqual(finished.outcome.final, "Final words")
            let record = try XCTUnwrap(finished.record)
            XCTAssertEqual(record.finalText, "Final words")
            XCTAssertEqual(record.mode, "Command")
            XCTAssertEqual(fixture.profiles.activeProfile.id, chosen)
            XCTAssertFalse(fixture.pipeline.requiresRecordingWindow)
            do {
                _ = try await fixture.pipeline.finishFromAutomation()
                XCTFail("Nothing is recording")
            } catch { XCTAssertEqual(error as? DictationCommandError, .notRecording) }
        }
        do { // A shortcut's recording keeps the user's choice of window
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            try await fixture.pipeline.startFromAutomation()
            XCTAssertFalse(fixture.pipeline.requiresRecordingWindow)
            _ = try await fixture.pipeline.finishFromAutomation()
        }
        do { // Failed speech reports the pipeline's reason and keeps the audio
            let fixture = try Fixture(speech: AutomationSpeech([.failure]))
            defer { fixture.cleanUp() }
            try await fixture.pipeline.startFromAutomation()
            do {
                _ = try await fixture.pipeline.finishFromAutomation()
                XCTFail("Speech failed")
            } catch { XCTAssertEqual(error.localizedDescription, fixture.pipeline.lastIssue) }
            XCTAssertNotNil(fixture.pipeline.lastIssue)
        }
        // Without words the command keeps its own answer, and says whether the audio was kept (AD-266).
        for (amplitude, kept) in [(0.125, true), (0, false)] as [(Float, Bool)] {
            let fixture = try Fixture(speech: AutomationSpeech([.text("")]))
            defer { fixture.cleanUp() }
            fixture.recorder.sampleCount = 48_000
            fixture.recorder.amplitude = amplitude
            try await fixture.pipeline.startFromAutomation()
            do {
                _ = try await fixture.pipeline.finishFromAutomation()
                XCTFail("No words")
            } catch { XCTAssertEqual(error as? DictationCommandError, .noSpeech(kept: kept)) }
            XCTAssertEqual(fixture.pipeline.hasRecoverableRecording, kept)
        }
        do { // A cancel while the command waits is not a result
            let refiner = GatedRefiner()
            let fixture = try Fixture(refiner: refiner)
            defer { refiner.release = true; fixture.cleanUp() }
            fixture.settings.llm = LLMConfig(kind: .openAICompatible, model: "fixture-model", minWordsForLLM: 0)
            try await fixture.pipeline.startFromAutomation()
            let waiting = Task { try await fixture.pipeline.finishFromAutomation() }
            try await waitUntil("Refinement starts") { refiner.started }
            fixture.pipeline.cancel()
            do { _ = try await waiting.value; XCTFail("Cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        }
    }

    /// `dictate stop` while the microphone still starts, with and without waiting for the text:
    /// nothing was said, so nothing is recorded, now or once the start is ready (AD-359).
    func testCommandStopDuringStartupNeverOpensTheMicrophone() async throws {
        for waits in [true, false] {
            let gate = AutomationStartupGate()
            let fixture = try Fixture(startupGate: gate)
            let start = Task { () -> Bool in
                do { try await fixture.pipeline.startFromAutomation(); return true } catch { return false }
            }
            defer { gate.release(); start.cancel(); fixture.cleanUp() }
            try await waitUntil("Startup reaches suspended preflight") { gate.callCount == 1 }
            XCTAssertTrue(fixture.pipeline.isStartingDictation)
            XCTAssertEqual(fixture.recorder.startCount, 0)
            if waits {
                do { _ = try await fixture.pipeline.finishFromAutomation(); XCTFail("There is no text to return") }
                catch { XCTAssertTrue(error is CancellationError) }
            } else {
                XCTAssertEqual(try fixture.pipeline.stopFromAutomation(), .cancelledBeforeRecording)
            }
            XCTAssertFalse(fixture.pipeline.isStartingDictation)

            gate.release()
            let started = await start.value
            for _ in 0..<20 { await Task.yield() }
            XCTAssertFalse(started, "The start must not report success")
            XCTAssertEqual(fixture.recorder.startCount, 0, "The late preflight must not open the microphone")
            XCTAssertFalse(fixture.recorder.isRecording)
            XCTAssertFalse(fixture.pipeline.isBusy)
            XCTAssertTrue(fixture.probe.scripts.isEmpty)
            XCTAssertEqual(try fixture.history.count(), 0)
        }
    }

    /// The text is delivered once the pipeline says so. An error after that makes a caller
    /// dictate and paste it again (AD-359).
    func testCommandStopNeverFailsAfterDelivery() async throws {
        do { // The saved row cannot be read back
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            try await fixture.history.dbQueue.write {
                try $0.execute(sql: "CREATE TRIGGER damaged AFTER INSERT ON dictation BEGIN UPDATE dictation SET createdAt = 'no date' WHERE id = NEW.id; END")
            }
            try await fixture.pipeline.startFromAutomation()
            let finished = try await fixture.pipeline.finishFromAutomation()
            XCTAssertEqual(finished.outcome.final, "Final words")
            XCTAssertNil(finished.record)
            XCTAssertThrowsError(try fixture.history.dictation(id: 1), "The row is there and cannot be read")
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["Final words"])
        }
        do { // The recording ended by itself first, as at its limit: the command waits for the same text
            let refiner = GatedRefiner()
            let fixture = try Fixture(refiner: refiner)
            defer { refiner.release = true; fixture.cleanUp() }
            fixture.settings.llm = LLMConfig(kind: .openAICompatible, model: "fixture-model", minWordsForLLM: 0)
            XCTAssertFalse(fixture.pipeline.isProcessingDictation)
            try await fixture.pipeline.startFromAutomation()
            XCTAssertFalse(fixture.pipeline.isProcessingDictation, "It still records")
            try fixture.pipeline.stopFromAutomation()
            try await waitUntil("Refinement starts") { refiner.started }
            XCTAssertTrue(fixture.pipeline.isProcessingDictation)
            let waiting = Task { try await fixture.pipeline.finishFromAutomation() }
            await Task.yield()
            refiner.release = true
            let finished = try await waiting.value
            XCTAssertEqual(finished.outcome.final, "Final words")
            XCTAssertEqual(fixture.probe.scripts.map(\.text), ["Final words"], "Delivered once")
            XCTAssertFalse(fixture.pipeline.isProcessingDictation)
        }
        do { // Another kind of work is not a dictation to wait for
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            fixture.pipeline.isCapturingMeeting = true
            defer { fixture.pipeline.isCapturingMeeting = false }
            XCTAssertTrue(fixture.pipeline.isBusy)
            do { _ = try await fixture.pipeline.finishFromAutomation(); XCTFail("Nothing is recording") }
            catch { XCTAssertEqual(error as? DictationCommandError, .notRecording) }
        }
    }

    /// Words already recognized stay in History, so a cancel says whether there were any (AD-359).
    func testCommandCancelSaysWhetherWordsStay() async throws {
        let refiner = GatedRefiner()
        let fixture = try Fixture(refiner: refiner)
        defer { refiner.release = true; fixture.cleanUp() }
        fixture.settings.llm = LLMConfig(kind: .openAICompatible, model: "fixture-model", minWordsForLLM: 0)
        try await fixture.pipeline.startFromAutomation()
        var cancelled = try fixture.pipeline.cancelFromCommand()
        XCTAssertEqual(cancelled.result, .cancelled)
        XCTAssertFalse(cancelled.keepsText, "Only audio, which is discarded")
        await fixture.pipeline.finishPendingDelivery()
        XCTAssertEqual(try fixture.history.count(), 0)

        try await fixture.pipeline.startFromAutomation()
        try fixture.pipeline.stopFromAutomation()
        try await waitUntil("Refinement starts") { fixture.pipeline.state == .refining && refiner.started }
        cancelled = try fixture.pipeline.cancelFromCommand()
        XCTAssertEqual(cancelled.result, .cancelled)
        XCTAssertTrue(cancelled.keepsText)
        await fixture.pipeline.finishPendingDelivery()
        XCTAssertEqual(try fixture.history.recent().first?.finalText, "Final words")
        XCTAssertTrue(fixture.probe.scripts.isEmpty)
    }

    func testSavedAudioReturnsTextOnlyAndGoesOnAfterADictation() async throws {
        let engine = InterruptibleSpeech()
        let fixture = try Fixture(engine: engine)
        defer { fixture.cleanUp() }
        fixture.pipeline.mediaPreflight = { _, _, _ in }
        let profile = fixture.profiles.add(RefinementProfile(name: "Command", instructions: "Keep the words."))
        let record = try fixture.saveOriginal()
        let history = fixture.history
        let options = TranscriptionJobOptions(profileID: profile.id, refine: false)

        let waits = Locked(0)
        let saved = Task {
            try await fixture.pipeline.transcribeSaved(options: options, onWaiting: { waits.withLock { $0 += 1 } }) {
                try history.audioSamples(for: record)
            }
        }
        try await waitUntil("Saved audio reaches the engine") { await engine.calls == 1 }
        try await fixture.pipeline.startFromAutomation()
        try await waitUntil("A dictation comes first") { waits.value == 1 }
        do {
            _ = try await fixture.pipeline.transcribeSaved(options: options) { XCTFail("No audio is read"); return [] }
            XCTFail("Busy")
        } catch { XCTAssertEqual(error as? DictationCommandError, .busy) }
        _ = try await fixture.pipeline.finishFromAutomation()
        XCTAssertEqual(try history.count(), 2)

        let result = try await saved.value
        let calls = await engine.calls
        XCTAssertEqual(calls, 3, "The dictation, then the saved audio again")
        XCTAssertFalse(result.isUnrefined)
        XCTAssertEqual(result.text, "Engine words")
        XCTAssertEqual(result.rawText, "Engine words")
        XCTAssertEqual(result.profileID, profile.id)
        XCTAssertNil(result.refinement)
        XCTAssertEqual(try history.count(), 2, "Nothing is added to History")
        XCTAssertEqual(fixture.probe.scripts.count, 1, "Only the dictation was delivered")
        XCTAssertNil(fixture.pipeline.reviewOutcome)
    }

    private static let onlineOptions = { (profile: UUID) in
        TranscriptionJobOptions(profileID: profile, speechModel: ProfileSpeechModel(config: ASRConfig(kind: .groq)), refine: true)
    }

    /// AD-423: what an online service already has is not sent again because a dictation began.
    func testSavedAudioAtAServiceIsSentOnceAndRefinedAfterTheDictation() async throws {
        for staysBusy in [false, true] {
            let engine = OnlineAutomationSpeech()
            let fixture = try Fixture(engine: engine, refiner: MarkingRefiner())
            defer { fixture.cleanUp() }
            fixture.pipeline.mediaPreflight = { _, _, _ in }
            fixture.settings.llm = LLMConfig(kind: .openAICompatible, model: "fixture-model", minWordsForLLM: 0)
            if staysBusy { fixture.pipeline.savedTranscriptionSleep = { _ in } }
            let waits = Locked(0), options = Self.onlineOptions(RefinementProfile.cleanID)
            let saved = Task {
                try await fixture.pipeline.transcribeSaved(options: options, onWaiting: { waits.withLock { $0 += 1 } }) { Fixture.samples }
            }
            try await waitUntil("upload") { engine.uploads.value == 1 }
            try await fixture.pipeline.startFromAutomation()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(engine.stopped.value, 0)
            engine.answer.value = .success("Saved words")
            try await waitUntil("refinement waits") { waits.value == 1 }
            if staysBusy {
                let result = try await saved.value
                XCTAssertEqual(result.text, "Saved words", "Better than sending the audio again")
                XCTAssertTrue(result.isUnrefined)
                XCTAssertNil(result.refinement)
            }
            _ = try await fixture.pipeline.finishFromAutomation()
            if !staysBusy {
                let result = try await saved.value
                XCTAssertEqual(result.text, "Saved words [refined]")
                XCTAssertEqual(result.rawText, "Saved words")
                XCTAssertFalse(result.isUnrefined)
            }
            XCTAssertEqual(engine.uploads.value, 1)
        }
    }

    func testSavedAudioThatIsNotAllSentStopsForTheDictation() async throws {
        let engine = OnlineAutomationSpeech()
        engine.sendsAll.value = false
        let fixture = try Fixture(engine: engine)
        defer { fixture.cleanUp() }
        fixture.pipeline.mediaPreflight = { _, _, _ in }
        fixture.pipeline.savedTranscriptionSleep = { _ in }
        let options = Self.onlineOptions(RefinementProfile.cleanID)
        let saved = Task { try await fixture.pipeline.transcribeSaved(options: options) { Fixture.samples } }
        try await waitUntil("upload") { engine.uploads.value == 1 }
        try await fixture.pipeline.startFromAutomation()
        do { _ = try await saved.value; XCTFail("The dictation goes on") }
        catch { XCTAssertEqual(error as? DictationCommandError, .stopped) }
        XCTAssertEqual(engine.stopped.value, 1)
        XCTAssertEqual(engine.uploads.value, 1)
        _ = try await fixture.pipeline.finishFromAutomation()
    }

    /// Nobody asked to pay twice: a service that has a part of the audio, or a server that may have
    /// it, gets it again only from a person. One on this Mac costs nothing.
    func testSavedAudioThatMayBeChargedIsNotSentAgain() async throws {
        let engine = OnlineAutomationSpeech()
        (engine.sendsAll.value, engine.hasSentPart.value) = (false, true)
        let partly = try Fixture(engine: engine)
        defer { partly.cleanUp() }
        partly.pipeline.mediaPreflight = { _, _, _ in }
        let options = Self.onlineOptions(RefinementProfile.cleanID)
        let saved = Task { try await partly.pipeline.transcribeSaved(options: options) { Fixture.samples } }
        try await waitUntil("upload") { engine.uploads.value == 1 }
        partly.pipeline.isCapturingMeeting = true
        do { _ = try await saved.value; XCTFail("A part was sent") }
        catch { XCTAssertEqual(error as? DictationCommandError, .stoppedAfterSending) }
        partly.pipeline.isCapturingMeeting = false
        XCTAssertEqual(engine.uploads.value, 1)

        for (address, goesOn) in [("https://speech.example.com/v1", false), ("http://localhost:8000/v1", true)] {
            let server = InterruptibleSpeech(), fixture = try Fixture(engine: server)
            defer { fixture.cleanUp() }
            fixture.pipeline.mediaPreflight = { _, _, _ in }
            let config = ASRConfig(kind: .openAICompatible, baseURL: address, model: "fixture")
            let options = TranscriptionJobOptions(profileID: RefinementProfile.cleanID, speechModel: ProfileSpeechModel(config: config),
                                                  refine: false)
            let saved = Task { try await fixture.pipeline.transcribeSaved(options: options) { Fixture.samples } }
            try await waitUntil("request") { await server.calls == 1 }
            fixture.pipeline.isCapturingMeeting = true
            if goesOn {
                try await Task.sleep(for: .milliseconds(50))
                fixture.pipeline.isCapturingMeeting = false
                let text = try await saved.value.text
                XCTAssertEqual(text, "Engine words", address)
            } else {
                do { _ = try await saved.value; XCTFail(address) }
                catch { XCTAssertEqual(error as? DictationCommandError, .stoppedAfterSending, address) }
                fixture.pipeline.isCapturingMeeting = false
            }
            let calls = await server.calls
            XCTAssertEqual(calls, goesOn ? 2 : 1, address)
        }
    }

    /// One short dictation after another kept the command, and its caller, forever.
    func testSavedAudioThatIsInterruptedAgainAndAgainEnds() async throws {
        for interruptsRefinement in [false, true] {
            let engine = OnlineAutomationSpeech(), refiner = StuckRefiner()
            engine.sendsAll.value = interruptsRefinement
            if interruptsRefinement { engine.answer.value = .success("Saved words") }
            let fixture = try Fixture(engine: engine, refiner: refiner)
            defer { fixture.cleanUp() }
            let pipeline = fixture.pipeline, options = Self.onlineOptions(RefinementProfile.cleanID)
            pipeline.mediaPreflight = { _, _, _ in }
            fixture.settings.llm = LLMConfig(kind: .openAICompatible, model: "fixture-model", minWordsForLLM: 0)
            let begun = interruptsRefinement ? refiner.calls : engine.uploads
            let stopped = interruptsRefinement ? refiner.stopped : engine.stopped
            let saved = Task { try await pipeline.transcribeSaved(options: options) { Fixture.samples } }
            let attempts = DictationPipeline.savedTranscriptionRestarts + 1
            for attempt in 1...attempts {
                try await waitUntil("attempt \(attempt)") { begun.value == attempt }
                pipeline.isCapturingMeeting = true
                try await waitUntil("stop \(attempt)") { stopped.value == attempt }
                pipeline.isCapturingMeeting = false
            }
            if interruptsRefinement {
                let result = try await saved.value
                XCTAssertEqual(result.text, "Saved words")
                XCTAssertTrue(result.isUnrefined)
                XCTAssertEqual(engine.uploads.value, 1)
            } else {
                do { _ = try await saved.value; XCTFail("It never ends") }
                catch { XCTAssertEqual(error as? DictationCommandError, .stopped) }
            }
            XCTAssertEqual(begun.value, attempts)
        }
    }

    func testTheWaitForSavedAudioEndsAtOnce() async throws {
        enum End: CaseIterable { case cleanup, quit, windowJob, caller, failure }
        for end in End.allCases {
            let engine = OnlineAutomationSpeech()
            let fixture = try Fixture(engine: engine)
            defer { fixture.cleanUp() }
            let pipeline = fixture.pipeline, options = Self.onlineOptions(RefinementProfile.cleanID)
            pipeline.mediaPreflight = { _, _, _ in }
            let saved = Task { try await pipeline.transcribeSaved(options: options) { Fixture.samples } }
            try await waitUntil("upload") { engine.uploads.value == 1 }
            pipeline.isCapturingMeeting = true
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(engine.stopped.value, 0, "\(end)")
            // The test's own limit: without an end, this would wait for the service.
            let watchdog = Task { try await Task.sleep(for: .seconds(20)); engine.answer.value = .success("Too late") }
            defer { watchdog.cancel() }
            switch end {
            case .cleanup: pipeline.isMaintainingData = true
            case .quit: pipeline.isQuitting = true
            case .windowJob: pipeline.isProcessingMedia = true
            case .caller: saved.cancel()
            case .failure: engine.answer.value = .failure(.http(status: 500, body: ""))
            }
            do { _ = try await saved.value; XCTFail("\(end)") } catch {
                switch end {
                case .cleanup, .quit, .windowJob: XCTAssertEqual(error as? DictationCommandError, .stoppedAfterSending, "\(end)")
                case .caller: XCTAssertTrue(error is CancellationError)
                case .failure: XCTAssertNil(error as? DictationCommandError)
                }
            }
            XCTAssertEqual(engine.stopped.value, end == .failure ? 0 : 1, "\(end)")
            XCTAssertEqual(engine.uploads.value, 1, "\(end)")
            (pipeline.isCapturingMeeting, pipeline.isMaintainingData, pipeline.isProcessingMedia) = (false, false, false)
        }
    }

    /// A saved or queued file without words is a finished, empty transcript, not a failure (AD-266).
    func testAFileWithoutWordsIsAnEmptyTranscript() async throws {
        for amplitude in [0.125, 0] as [Float] {
            let fixture = try Fixture(speech: AutomationSpeech([.text("")]))
            defer { fixture.cleanUp() }
            fixture.pipeline.mediaPreflight = { _, _, _ in }
            let options = TranscriptionJobOptions(profileID: fixture.profiles.activeProfile.id, refine: false)
            let result = try await fixture.pipeline.transcribeSaved(options: options) { [Float](repeating: amplitude, count: 64_000) }
            XCTAssertEqual(result.text, "")
            XCTAssertEqual(result.rawText, "")
            XCTAssertNil(result.notice)
            XCTAssertNil(fixture.pipeline.lastIssue)
            XCTAssertFalse(fixture.pipeline.hasRecoverableRecording)
        }
    }

    private func finished(_ fixture: Fixture) async throws {
        try await waitUntil("Dictation delivery and history finish") { fixture.pipeline.lastOutcome != nil && !fixture.pipeline.isBusy && !fixture.pipeline.isFinishingDelivery }
    }

    @MainActor
    private struct Fixture {
        nonisolated static let samples = [Float](repeating: 0.125, count: 16_000)
        let suite: String
        let directory: URL
        let firstScript: URL
        let secondScript: URL
        let settings: AppSettings
        let history: HistoryStore
        let dictionary: DictionaryStore
        let profiles: ProfileStore
        let recorder: AutomationTestRecorder
        let pipeline: DictationPipeline
        let probe: AutomationDeliveryProbe
        let factory: EngineFactory
        /// Disposable: copy-only delivery never touches the user's clipboard.
        let clipboard = NSPasteboard.withUniqueName()

        init(speech: AutomationSpeech = AutomationSpeech([.text("Final words")]), engine: (any Transcriber)? = nil,
             refiner: (any Refiner)? = nil,
             clock: TestClock? = nil, scriptFails: Bool = false,
             startupGate: AutomationStartupGate? = nil, deliveryGate: AutomationStartupGate? = nil,
             permissionGate: AutomationStartupGate? = nil, microphoneGranted: Bool = true, executeScript: Bool = false,
             verbatim: Bool = false) throws {
            suite = "glyvox.pipeline-automation.\(UUID().uuidString)"
            directory = TestScratch.directory.appendingPathComponent(suite)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            firstScript = directory.appendingPathComponent("first.sh")
            secondScript = directory.appendingPathComponent("second.sh")
            for url in [firstScript, secondScript] {
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
            settings = AppSettings(defaults: TestScratch.defaults(suite))
            settings.asr = ASRConfig(kind: .parakeet)
            settings.llm = LLMConfig(kind: .none)
            settings.useAppContext = false
            settings.livePreviewEnabled = false
            settings.outputDestination = .script
            settings.outputScriptPath = firstScript.path
            history = try HistoryStore(directory: directory)
            dictionary = DictionaryStore(directory: directory)
            recorder = AutomationTestRecorder()
            let probe = AutomationDeliveryProbe(failing: scriptFails)
            self.probe = probe
            let transcriber: any Transcriber = engine ?? speech
            var refinerBuilder: (@Sendable (LLMConfig) -> (any Refiner)?)?
            if let refiner { refinerBuilder = { _ in refiner } }
            let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in
                XCTFail("Automation tests must not read credentials")
                return nil
            }, transcriberBuilder: { _ in transcriber }, refinerBuilder: refinerBuilder,
               now: { clock?.now ?? Date() })
            self.factory = factory
            let profiles = ProfileStore(directory: directory)
            if verbatim { profiles.setActive(RefinementProfile.verbatimID) }
            self.profiles = profiles
            pipeline = DictationPipeline(settings: settings, dictionary: dictionary,
                profiles: profiles, history: history, factory: factory, recorder: recorder,
                inserter: TextInserter(pasteboard: clipboard),
                insertText: { text, _, _ in
                    probe.insert(text)
                    return InsertionResult(method: .accessibility, notice: nil)
                }, sendScript: { text, path in
                    if executeScript { try await ScriptDelivery.send(text: text, to: path) }
                    else { try probe.send(text, path: path) }
                    await deliveryGate?.enter()
                },
                recordingPreflight: { _, _, _, _, _ in await startupGate?.enter() },
                requestMicrophoneAccess: { await permissionGate?.enter(); return microphoneGranted })
            pipeline.onRecordingBlocked = { probe.blockedRecordings += 1 }
        }

        func saveOriginal() throws -> DictationRecord {
            try history.save(DictationRecord(mode: "clean", family: "document", rawTranscript: "Original words",
                refinedText: "Original words", finalText: "Original words", asrEngine: "original",
                audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true), samples: Self.samples)
            return try XCTUnwrap(history.recent().first)
        }

        func cleanUp() {
            pipeline.cancel()
            pipeline.onOutputDelivered = nil
            clipboard.releaseGlobally()
            do {
                try history.close()
                try FileManager.default.removeItem(at: directory)
            } catch { XCTFail("Fixture cleanup failed: \(error)") }
            TestScratch.removeDefaults(suite)
        }
    }
}

private struct MissingModelRefiner: Refiner {
    let id = "missing-model"
    func refine(_ request: RefineRequest) async throws -> RefineResult { throw RefinerError.modelUnavailable("retired-model") }
}

private enum AutomationTestError: Error, LocalizedError {
    case timedOut, scriptFailed
    var errorDescription: String? {
        switch self {
        case .timedOut: return "Automation test timed out"
        case .scriptFailed: return "script fixture failed"
        }
    }
}

private final class AutomationDeliveryProbe: Sendable {
    struct ScriptCall: Equatable, Sendable { let text: String; let path: String }
    private let failing: Bool
    private let blocked = Locked(0)
    private let calls = Locked<[ScriptCall]>([])
    private let insertions = Locked<[String]>([])
    var blockedRecordings: Int {
        get { blocked.value }
        set { blocked.value = newValue }
    }
    var scripts: [ScriptCall] { calls.value }
    var insertedTexts: [String] { insertions.value }
    init(failing: Bool) { self.failing = failing }
    func insert(_ text: String) { insertions.withLock { $0.append(text) } }
    func send(_ text: String, path: String) throws {
        calls.withLock { $0.append(ScriptCall(text: text, path: path)) }
        if failing { throw AutomationTestError.scriptFailed }
    }
}

/// Unchecked: test double driven only by the MainActor pipeline under test;
/// it never touches its fields or handlers from another thread.
private final class AutomationTestRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var startCount = 0
    var stopCount = 0
    var failOnStart = false
    var sampleCount = 16_000
    var amplitude: Float = 0.125
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws {
        startCount += 1
        if failOnStart { throw AudioRecorderError.microphoneUnavailable("Disconnected test input") }
        isRecording = true
    }
    func stop() -> [Float] { stopCount += 1; isRecording = false; return [Float](repeating: amplitude, count: sampleCount) }
    func cancel() { isRecording = false }
}

private struct MissingModelSpeech: Transcriber {
    let id = "automation-missing-model"
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        throw TranscriberError.http(status: 404, body: "Model not found")
    }
}

private struct RefusingRefiner: Refiner {
    let id = "automation-refusing-refiner"
    func refine(_ request: RefineRequest) async throws -> RefineResult { throw RefinerError.timeout }
}

/// Holds refinement until released; cancellation ends the wait.
private final class GatedRefiner: Refiner, Sendable {
    let id = "automation-gated-refiner"
    private let _started = Locked(false)
    private let _release = Locked(false)
    var started: Bool { _started.value }
    var release: Bool {
        get { _release.value }
        set { _release.value = newValue }
    }
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        _started.value = true
        while !release {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(5))
        }
        return RefineResult(text: request.transcript, engine: id, latencyMs: 0, promptVersion: "fixture")
    }
}

private actor PinnedSpeech: Transcriber {
    nonisolated let id = "automation-pinned-speech"
    private var ready = false
    private var prepares = 0
    private var unloads = 0
    var counts: (prepares: Int, unloads: Int) { (prepares, unloads) }
    func isReady() -> Bool { ready }
    func prepare() async throws { ready = true; prepares += 1 }
    func unload() async { ready = false; unloads += 1 }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: "Pinned words", engine: id, latencyMs: 1)
    }
}

/// Loads until its gate opens, whatever is cancelled meanwhile, as native loaders do.
private actor SlowLoadingSpeech: Transcriber {
    nonisolated let id = "automation-slow-loading-speech"
    nonisolated let gate = AutomationStartupGate()
    private(set) var loads = 0
    private var ready = false
    func isReady() -> Bool { ready }
    func prepare() async throws { loads += 1; await gate.enter(); ready = true }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        Transcript(text: "Loaded words", engine: id, latencyMs: 1)
    }
}

/// Its first transcription runs until cancelled.
private actor InterruptibleSpeech: Transcriber {
    nonisolated let id = "automation-interruptible-speech"
    private(set) var calls = 0
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        calls += 1
        if calls == 1 { while true { try await Task.sleep(for: .milliseconds(5)) } }
        return Transcript(text: "Engine words", engine: id, latencyMs: 1)
    }
}

/// An online service that reports its upload as `TranscriptionHTTP` does. A dictation, which reports
/// none, is answered at once.
private struct OnlineAutomationSpeech: Transcriber {
    let id = "automation-online-speech"
    let sendsAll = Locked(true)
    /// Another request of the same audio, sent before this one.
    let hasSentPart = Locked(false)
    let uploads = Locked(0), stopped = Locked(0)
    let answer = Locked<Result<String, TranscriberError>?>(nil)
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard let current = SpeechUploads.current else { return Transcript(text: "Dictated words", engine: id, latencyMs: 1) }
        if hasSentPart.value {
            let part = try current.begin()
            current.sent(part)
            current.ended(part)
        }
        let request = try current.begin()
        defer { current.ended(request) }
        if sendsAll.value { current.sent(request) }
        uploads.withLock { $0 += 1 }
        do {
            while answer.value == nil { try await Task.sleep(for: .milliseconds(5)) }
        } catch {
            stopped.withLock { $0 += 1 }
            throw error
        }
        return Transcript(text: try answer.value?.get() ?? "", engine: id, latencyMs: 1)
    }
}

private struct MarkingRefiner: Refiner {
    let id = "automation-marking-refiner"
    func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        RefineResult(text: request.transcript + " [refined]", engine: id, latencyMs: 1, promptVersion: "test")
    }
}

/// Never answers, so that each request ends only when it is stopped.
private struct StuckRefiner: Refiner {
    let id = "automation-stuck-refiner"
    let calls = Locked(0), stopped = Locked(0)
    func prewarmPrompt(_ request: RefineRequest, backend: RefinementPreparationBackend) async throws {}
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        calls.withLock { $0 += 1 }
        defer { stopped.withLock { $0 += 1 } }
        while true { try await Task.sleep(for: .milliseconds(5)) }
    }
}

private actor AutomationSpeech: Transcriber {
    enum Response: Sendable { case text(String), failure }
    nonisolated let id = "automation-test-speech"
    private let responses: [Response]
    private var index = 0
    init(_ responses: [Response]) { self.responses = responses }
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard index < responses.count else { throw AutomationTestError.timedOut }
        let response = responses[index]
        index += 1
        switch response {
        case .failure: throw TranscriberError.timedOut
        case let .text(text): return Transcript(text: text, engine: id, latencyMs: 1)
        }
    }
}

/// Deliberately ignores task cancellation to model a late permission/preflight response.
private final class AutomationStartupGate: Sendable {
    private struct State: Sendable {
        var calls = 0
        var released = false
        var continuation: CheckedContinuation<Void, Never>?
    }
    private let state = Locked(State())
    var callCount: Int { state.value.calls }

    func enter() async {
        await withCheckedContinuation { pending in
            let shouldWait = state.withLock { state in
                state.calls += 1
                guard state.calls == 1, !state.released else { return false }
                state.continuation = pending
                return true
            }
            if !shouldWait { pending.resume() }
        }
    }

    func release() {
        let pending = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            let pending = state.continuation
            state.continuation = nil
            return pending
        }
        pending?.resume()
    }
}
