import XCTest
import os
@testable import GlyvoxCore

@MainActor
final class EngineFactoryLeaseTests: XCTestCase {
    func testTranscriptionUsesOnePreparedInstanceAndWarmModelsSkipPreparation() async throws {
        // UncachedTranscriptionUsesThePreparedInstanceOnce
        do {
            // A server on this Mac takes turns with the models; `testOnlineSpeech…` covers online services.
            let config = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:8000/v1", model: "fixture")
            let builds = OSAllocatedUnfairLock(initialState: 0)
            let preparing = OSAllocatedUnfairLock(initialState: 0)
            let factory = factory(status: EngineStatus()) { config in
                builds.withLock { $0 += 1 }
                return TimedSpeech(id: config.engineID)
            }
            let result = try await factory.transcribe([0.1], hints: .init(), config: config) {
                preparing.withLock { $0 += 1 }
            }
            XCTAssertEqual(result.text, "Complete words")
            XCTAssertEqual(builds.withLock { $0 }, 1, "Prepare and decode must use one request-scoped engine")
            XCTAssertEqual(preparing.withLock { $0 }, 1)
            XCTAssertGreaterThanOrEqual(result.latencyMs, 75, "ASR time must include model preparation")
            _ = try await factory.transcribe([0.1], hints: .init(), config: config)
            XCTAssertEqual(builds.withLock { $0 }, 2, "Remote engines must still resolve fresh settings per call")
            await factory.unloadAll()
        }
        // WarmTranscriptionSkipsPreparation
        do {
            let config = ASRConfig(kind: .parakeet)
            let engine = TimedSpeech(id: config.engineID)
            let factory = factory(status: EngineStatus()) { _ in engine }
            try await factory.prepare(config)
            let warm = try await factory.transcribe([0.1], hints: .init(), config: config) {
                XCTFail("A warm model must not show Loading")
            }
            XCTAssertEqual(warm.text, "Complete words")
            let preparations = await engine.preparations
            XCTAssertEqual(preparations, 1)
            await factory.unloadAll()
        }
    }

    /// AD-407: a system that never answers gives the engines back at its limit, so the same recording
    /// can be tried again and other models work.
    func testAppleSpeechThatNeverAnswersReleasesTheLease() async throws {
        let apple = ASRConfig(kind: .apple, appleLocale: "en-US")
        let otherConfig = ASRConfig(kind: .parakeet)
        let other = TimedSpeech(id: otherConfig.engineID)
        let (system, timer) = (StalledSystem(), ManualTimer())
        defer { system.release("Late words") }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let engine = AppleSpeechTranscriber(locale: apple.effectiveAppleLocale, sleep: timer.sleep, isInstalled: { true }, recognizer: { _ in
            if calls.withLock({ $0 += 1; return $0 }) == 1 { return await system.answer() }
            return Transcript(text: "Complete words", engine: apple.engineID, latencyMs: 0)
        })
        let factory = factory(status: EngineStatus()) { config in
            if config.kind == .apple { return engine }
            return other
        }
        let samples = [Float](repeating: 0.1, count: 16_000)
        let stalled = Task { try await factory.transcribe(samples, hints: .init(), config: apple) }
        try await waitUntil("The analysis and its limit started") { system.isWaiting && timer.requested.contains(61) }
        timer.fire()
        do {
            _ = try await stalled.value
            XCTFail("Expected the limit to end the transcription")
        } catch TranscriberError.appleSpeechTimedOut {}
        XCTAssertTrue(system.isWaiting, "The system still has not answered")
        timer.reset()
        let again = try await factory.transcribe(samples, hints: .init(), config: apple)
        XCTAssertEqual(again.text, "Complete words")
        let switched = try await factory.transcribe(samples, hints: .init(), config: otherConfig)
        XCTAssertEqual(switched.engine, otherConfig.engineID)
        await factory.unloadAll()
    }

    /// AD-407: the system keeps the model of Apple Speech, so another model never waits for its answer.
    func testOtherModelsNeverAskAppleSpeech() async throws {
        let apple = ASRConfig(kind: .apple, appleLocale: "en-US")
        let otherConfig = ASRConfig(kind: .parakeet)
        let other = TimedSpeech(id: otherConfig.engineID)
        let (system, timer) = (StalledSystem(), ManualTimer())
        defer { system.release("") }
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let engine = AppleSpeechTranscriber(locale: apple.effectiveAppleLocale, sleep: timer.sleep, isInstalled: {
            if checks.withLock({ $0 += 1; return $0 }) > 1 { _ = await system.answer() }
            return true
        })
        let status = EngineStatus()
        let factory = factory(status: status) { config in
            if config.kind == .apple { return engine }
            return other
        }
        try await factory.prepare(apple)
        XCTAssertEqual(status.state(for: apple.engineID), .ready)
        // The system is silent from now on. A question would end at once and be counted.
        timer.fire()
        let switched = try await factory.transcribe([0.1], hints: .init(), config: otherConfig)
        XCTAssertEqual(switched.engine, otherConfig.engineID)
        XCTAssertEqual(status.state(for: apple.engineID), .notLoaded)
        let freed = await factory.unloadForMemoryPressure(minimumIdleSeconds: 0)
        XCTAssertEqual(freed.unloaded, [otherConfig.engineID])
        await factory.unloadAll()
        XCTAssertEqual(checks.withLock { $0 }, 1, "Only Apple Speech itself needs the answer")
    }

    /// Cancelled loads publish no late readiness, timeouts allow switching but no duplicate native load, and unloadAll waits for retired loaders.
    func testCancelledOrTimedOutLoadsRetireWithoutBlockingOtherModels() async throws {
        // CancelledLoadDoesNotBlockAnotherModelOrPublishLateReadiness
        do {
            let firstConfig = ASRConfig(kind: .parakeet)
            let secondConfig = ASRConfig(kind: .qwen3, qwen3Model: "fixture/replacement")
            let first = SuspendedLoadSpeech(id: firstConfig.engineID)
            let second = LeaseSpeech(id: secondConfig.engineID)
            let status = EngineStatus()
            let factory = factory(status: status) { config in
                if config.kind == .parakeet { return first }
                return second
            }
            var loadFinished = false
            let loading = Task {
                defer { loadFinished = true }
                try await factory.prepare(firstConfig)
            }
            defer { loading.cancel(); Task { await first.release() } }
            try await waitUntil("First load started") { await first.isLoading }
            loading.cancel()
            let switching = Task { try await factory.prepare(secondConfig) }
            defer { switching.cancel() }
            try await waitUntil("Cancelled load releases selection without waiting for the SDK") {
                loadFinished && status.state(for: secondConfig.engineID) == .ready
            }
            try await switching.value
            guard case .failure(let error) = await loading.result, error is CancellationError else {
                return XCTFail("Cancelled preparation must report cancellation")
            }
            XCTAssertEqual(status.state(for: firstConfig.engineID), .notLoaded)
            XCTAssertTrue(status.hasPendingLoad(for: firstConfig.engineID), "Files stay protected until native work ends")
            let unloadedWhileLoading = await first.unloadedWhileLoading
            XCTAssertFalse(unloadedWhileLoading, "Do not unload a model while its SDK is still loading")

            await first.release()
            try await waitUntil("Abandoned model is unloaded after its SDK returns") {
                await first.unloaded && !status.hasPendingLoad(for: firstConfig.engineID)
            }
            XCTAssertEqual(status.state(for: firstConfig.engineID), .notLoaded)
            XCTAssertEqual(status.state(for: secondConfig.engineID), .ready)
            await factory.unloadAll()
        }
        // LoadTimeoutAllowsSwitchingButPreventsDuplicateNativeLoads
        do {
            let config = ASRConfig(kind: .parakeet)
            let otherConfig = ASRConfig(kind: .qwen3, qwen3Model: "fixture/replacement")
            let stalled = SuspendedLoadSpeech(id: config.engineID)
            let retry = LeaseSpeech(id: config.engineID)
            let other = LeaseSpeech(id: otherConfig.engineID)
            let builds = OSAllocatedUnfairLock(initialState: 0)
            let status = EngineStatus()
            let limit = ManualTimer()
            let factory = factory(status: status, sleep: limit.sleep) { config in
                if config.kind != .parakeet { return other }
                let count = builds.withLock { count in count += 1; return count }
                if count == 1 { return stalled }
                return retry
            }
            defer { Task { await stalled.release() } }
            let loading = Task { try await factory.prepare(config) }
            try await waitUntil("The load begins") { await stalled.isLoading }
            limit.fire()
            do {
                try await loading.value
                XCTFail("A stalled load must time out")
            } catch TranscriberError.modelLoadTimedOut {}
            XCTAssertEqual(status.state(for: config.engineID), .failed(TranscriberError.modelLoadTimedOut.localizedDescription))
            XCTAssertTrue(status.hasPendingLoad(for: config.engineID))
            do {
                try await factory.prepare(config)
                XCTFail("Do not start a second copy of the same native load")
            } catch TranscriberError.modelLoadStillStopping {}
            XCTAssertEqual(builds.withLock { $0 }, 1)
            limit.reset()
            try await factory.prepare(otherConfig)
            XCTAssertEqual(status.state(for: otherConfig.engineID), .ready)

            await stalled.release()
            try await waitUntil("Native cleanup finishes") { !status.hasPendingLoad(for: config.engineID) }
            XCTAssertEqual(status.state(for: otherConfig.engineID), .ready)
            try await factory.prepare(config)
            XCTAssertEqual(builds.withLock { $0 }, 2, "Retry must use a fresh engine")
            XCTAssertEqual(status.state(for: config.engineID), .ready)
            XCTAssertEqual(status.state(for: otherConfig.engineID), .notLoaded)
            await factory.unloadAll()
        }
        // UnloadAllWaitsForRetiredLoadWithoutBlockingAnotherSelection
        do {
            let config = ASRConfig(kind: .parakeet)
            let otherConfig = ASRConfig(kind: .qwen3, qwen3Model: "fixture/replacement")
            let stalled = SuspendedLoadSpeech(id: config.engineID)
            let other = LeaseSpeech(id: otherConfig.engineID)
            let status = EngineStatus()
            let limit = ManualTimer()
            let factory = factory(status: status, sleep: limit.sleep) { config in
                if config.kind == .parakeet { return stalled }
                return other
            }
            defer { Task { await stalled.release() } }
            let loading = Task { try await factory.prepare(config) }
            try await waitUntil("The load begins") { await stalled.isLoading }
            limit.fire()
            do { try await loading.value; XCTFail("Expected load timeout") }
            catch TranscriberError.modelLoadTimedOut {}
            limit.reset()
            var cleanupFinished = false
            let cleanup = Task { await factory.unloadAll(); cleanupFinished = true }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(cleanupFinished, "Reset must not delete files still used by a retired loader")
            try await factory.prepare(otherConfig)
            XCTAssertEqual(status.state(for: otherConfig.engineID), .ready)
            XCTAssertFalse(cleanupFinished)
            await stalled.release()
            await cleanup.value
            let unloadedWhileLoading = await stalled.unloadedWhileLoading
            XCTAssertFalse(unloadedWhileLoading)
            XCTAssertFalse(status.hasPendingLoad(for: config.engineID))
            XCTAssertEqual(status.state(for: otherConfig.engineID), .ready)
            await factory.unloadAll()
        }
    }

    /// AD-480: what waited for a stopped load went on after Reset had unloaded everything, and loaded
    /// its model while the files were deleted.
    func testNothingLoadsAfterStop() async throws {
        let config = ASRConfig(kind: .parakeet), other = ASRConfig(kind: .qwen3, qwen3Model: "fixture/replacement")
        let stalled = SuspendedLoadSpeech(id: config.engineID)
        let builds = OSAllocatedUnfairLock(initialState: 0)
        let status = EngineStatus()
        let factory = factory(status: status) { config in
            let isFirst = builds.withLock { count in count += 1; return count == 1 }
            return isFirst ? stalled as any Transcriber : LeaseSpeech(id: config.engineID)
        }
        defer { Task { await stalled.release() } }
        let loading = Task { try await factory.prepare(config) }
        try await waitUntil("The load begins") { await stalled.isLoading }
        loading.cancel()
        _ = await loading.result

        let ended = EndedRequests()
        ended.add { try await factory.prepare(config) }
        ended.add { _ = try await factory.transcribe([0.1], hints: TranscriptionHints(), config: config) }
        ended.add { _ = try await factory.transcribeMediaWindow([0.1], offset: 0, config: config) }
        try await waitUntil("All wait for the stopped load") { await factory.pendingRequests.waiting == 3 }
        let cancelled = Task { try await factory.prepare(config) }
        try await waitUntil("One more waits") { await factory.pendingRequests.waiting == 4 }
        cancelled.cancel()
        try await waitUntil("Only the cancelled one ends") { await factory.pendingRequests.waiting == 3 }
        XCTAssertEqual(ended.areCancelled, [])
        let hasStopped = OSAllocatedUnfairLock(initialState: false)
        let stop = Task { await factory.stop(); hasStopped.withLock { $0 = true } }
        try await waitUntil("They end at once") { ended.areCancelled.count == 3 }
        ended.add { try await factory.prepare(config) }
        try await waitUntil("So does one that comes later") { ended.areCancelled.count == 4 }
        XCTAssertEqual(ended.areCancelled, [true, true, true, true])
        XCTAssertEqual(status.state(for: config.engineID), .notLoaded)
        XCTAssertTrue(status.hasPendingLoad(for: config.engineID))
        XCTAssertFalse(hasStopped.withLock { $0 }, "The stopped load still reads its files")

        await stalled.release()
        await stop.value
        XCTAssertFalse(status.hasPendingLoad(for: config.engineID))
        for config in [config, other] {
            do { try await factory.prepare(config); XCTFail("Nothing loads any more") } catch is CancellationError {}
        }
        XCTAssertEqual(builds.withLock { $0 }, 1)
    }

    /// Quitting leaves a running transcription the time to finish its words (AD-327), but ends what
    /// is queued behind it.
    func testStopLetsARunningTranscriptionFinish() async throws {
        let config = ASRConfig(kind: .parakeet), other = ASRConfig(kind: .qwen3, qwen3Model: "fixture/replacement")
        let engine = LeaseSpeech(id: config.engineID)
        let status = EngineStatus()
        let factory = factory(status: status) { config in
            if config.kind != .parakeet { XCTFail("Nothing may open another model") }
            return engine
        }
        let speech = Task { try await factory.transcribe([0.1], hints: TranscriptionHints(), config: config) }
        try await waitUntil("The transcription runs") { await engine.isTranscribing }
        let ended = EndedRequests()
        ended.add { try await factory.prepare(other) }
        ended.add { _ = try await factory.transcribe([0.1], hints: TranscriptionHints(), config: other) }
        try await waitUntil("Both are queued") { await factory.pendingRequests.inLease == 3 }
        let stop = Task { await factory.stop() }
        try await waitUntil("The stop is queued") { await factory.pendingRequests.inLease == 4 }
        await engine.release()
        let text = try await speech.value.text
        XCTAssertEqual(text, "Local fixture")
        try await waitUntil("The others end") { ended.areCancelled.count == 2 }
        XCTAssertEqual(ended.areCancelled, [true, true])
        await stop.value
        XCTAssertEqual(status.state(for: config.engineID), .notLoaded)
    }

    /// The end of a stopped load can reach the interface after the next load began, and once showed
    /// a model that was loading as not loaded, with its files free to delete.
    @MainActor
    func testTheLateEndOfAStoppedLoadLeavesTheNextOneAlone() {
        let status = EngineStatus(), id = "model", first = UUID(), second = UUID()
        status.startRetiring(id, first)
        status.startLoading(id)
        status.endRetiring(id, first)
        XCTAssertEqual(status.state(for: id), .loading)
        XCTAssertTrue(status.hasPendingLoad(for: id))
        // The next load is stopped as well before the first end arrives.
        status.startRetiring(id, second)
        status.set(id, .notLoaded)
        status.endRetiring(id, first)
        XCTAssertTrue(status.hasPendingLoad(for: id), "The second load still reads the files")
        // A request that waits for it shows Loading until it ends.
        status.set(id, .loading)
        status.endRetiring(id, second)
        XCTAssertEqual(status.state(for: id), .notLoaded)
        XCTAssertFalse(status.hasPendingLoad(for: id))
    }

    func testUnloadAndModelSwitchWaitForActiveTranscription() async throws {
        // UnloadWaitsForActiveTranscription
        do {
            let config = ASRConfig(kind: .parakeet)
            let speech = LeaseSpeech(id: config.engineID)
            let status = EngineStatus()
            let factory = factory(status: status) { _ in speech }
            let transcription = Task { try await factory.transcribe([0.1], hints: .init(), config: config) }
            defer { transcription.cancel(); Task { await speech.release() } }
            try await waitUntil("Transcription started") { await speech.isTranscribing }
            var unloaded = false
            let cleanup = Task { await factory.unloadAll(); unloaded = true }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(unloaded)
            let beforeRelease = await speech.snapshot()
            XCTAssertEqual(beforeRelease, [.prepare, .transcribeStarted])

            await speech.release()
            _ = try await transcription.value
            await cleanup.value
            let afterRelease = await speech.snapshot()
            XCTAssertEqual(afterRelease, [.prepare, .transcribeStarted, .transcribeFinished, .unload])
            XCTAssertEqual(status.state(for: config.engineID), .notLoaded)
        }
        // ModelSwitchWaitsForActiveTranscription
        do {
            let firstConfig = ASRConfig(kind: .parakeet)
            let secondConfig = ASRConfig(kind: .qwen3, qwen3Model: "fixture/replacement")
            let first = LeaseSpeech(id: firstConfig.engineID)
            let second = LeaseSpeech(id: secondConfig.engineID)
            let status = EngineStatus()
            let factory = factory(status: status) { $0.kind == .parakeet ? first : second }
            let transcription = Task { try await factory.transcribe([0.1], hints: .init(), config: firstConfig) }
            defer { transcription.cancel(); Task { await first.release() } }
            try await waitUntil("Transcription started") { await first.isTranscribing }
            let switching = Task { try await factory.prepare(secondConfig) }
            try await Task.sleep(for: .milliseconds(50))
            let secondBeforeRelease = await second.snapshot()
            let firstBeforeRelease = await first.snapshot()
            XCTAssertTrue(secondBeforeRelease.isEmpty)
            XCTAssertEqual(firstBeforeRelease, [.prepare, .transcribeStarted])

            await first.release()
            _ = try await transcription.value
            try await switching.value
            let firstAfterRelease = await first.snapshot()
            let secondAfterRelease = await second.snapshot()
            XCTAssertEqual(firstAfterRelease, [.prepare, .transcribeStarted, .transcribeFinished, .unload])
            XCTAssertEqual(secondAfterRelease, [.prepare])
            XCTAssertEqual(status.state(for: firstConfig.engineID), .notLoaded)
            XCTAssertEqual(status.state(for: secondConfig.engineID), .ready)
            await factory.unloadAll()
        }
    }

    /// Idle timer unloads expired engines but not active inference; session pins keep a recording's engine and expire after their bounds.
    func testIdleUnloadRespectsActiveInferenceAndBoundedSessionPins() async throws {
        // IdleTimerUnloadsExpiredEngineButCannotInterruptActiveInference
        // Uses the real one-minute setting and 30-second timer; normally takes 60 seconds.
        do {
            let config = ASRConfig(kind: .parakeet)
            // One injected clock replaces the minute this test once waited in real time.
            let clock = TestClock()
            let idleSpeech = LeaseSpeech(id: config.engineID, ready: true)
            let idleStatus = EngineStatus()
            let idleFactory = EngineFactory(status: idleStatus, credentialReader: { _ in nil },
                                            transcriberBuilder: { _ in idleSpeech }, now: { clock.now })
            _ = await idleFactory.transcriber(for: config)
            idleStatus.set(config.engineID, .ready, at: clock.now)
            await idleFactory.setIdleUnloadMinutes(1)

            let busySpeech = LeaseSpeech(id: config.engineID)
            let busyStatus = EngineStatus()
            let busyFactory = EngineFactory(status: busyStatus, credentialReader: { _ in nil },
                                            transcriberBuilder: { _ in busySpeech }, now: { clock.now })
            await busyFactory.setIdleUnloadMinutes(1)
            let transcription = Task { try await busyFactory.transcribe([0.1], hints: .init(), config: config) }
            defer {
                transcription.cancel()
                Task {
                    await busySpeech.release()
                    await idleFactory.setIdleUnloadMinutes(0)
                    await busyFactory.setIdleUnloadMinutes(0)
                }
            }
            try await waitUntil("Busy transcription started") { await busySpeech.isTranscribing }
            clock.advance(61)

            await idleFactory.unloadIdle()
            let idleEvents = await idleSpeech.snapshot()
            XCTAssertTrue(idleEvents.contains(.unload))
            XCTAssertEqual(idleStatus.state(for: config.engineID), .notLoaded)

            // An idle pass during inference does nothing: queueing would cancel live text.
            let busyCheck = Task { await busyFactory.unloadIdle() }
            try await Task.sleep(for: .milliseconds(50))
            let beforeRelease = await busySpeech.snapshot()
            XCTAssertEqual(beforeRelease, [.prepare, .transcribeStarted])
            XCTAssertEqual(busyStatus.state(for: config.engineID), .ready)

            // Completed inference refreshes the use timestamp, so the engine stays resident.
            await busySpeech.release()
            _ = try await transcription.value
            await busyCheck.value
            let afterRelease = await busySpeech.snapshot()
            XCTAssertEqual(afterRelease, [.prepare, .transcribeStarted, .transcribeFinished])
            XCTAssertEqual(busyStatus.state(for: config.engineID), .ready)
            await busyFactory.setIdleUnloadMinutes(0)
            await busyFactory.unloadAll()
        }
        // SessionPinKeepsRecordingEngineResidentPastIdleTimeout
        // Recordings longer than the idle setting must keep their speech model.
        do {
            let config = ASRConfig(kind: .parakeet)
            let speech = LeaseSpeech(id: config.engineID)
            let status = EngineStatus()
            let clock = TestClock()
            let factory = EngineFactory(status: status, credentialReader: { _ in nil },
                                        transcriberBuilder: { _ in speech }, now: { clock.now })
            try await factory.prepare(config)
            await factory.setIdleUnloadMinutes(5)
            defer { Task { await factory.setIdleUnloadMinutes(0) } }

            let pin = await factory.pinForSession(config.engineID, recordingSeconds: 600)
            clock.advance(9 * 60)
            await factory.unloadIdle()
            var events = await speech.snapshot()
            XCTAssertFalse(events.contains(.unload), "A pinned engine survives the idle timeout")
            XCTAssertEqual(status.state(for: config.engineID), .ready)

            // The idle countdown restarts when the session ends.
            await factory.releaseSessionPin(pin)
            clock.advance(4 * 60)
            await factory.unloadIdle()
            events = await speech.snapshot()
            XCTAssertFalse(events.contains(.unload), "Release refreshes the use timestamp")
            clock.advance(2 * 60)
            await factory.unloadIdle()
            events = await speech.snapshot()
            XCTAssertEqual(events.filter { $0 == .unload }.count, 1)
            XCTAssertEqual(status.state(for: config.engineID), .notLoaded)
        }
        // LeakedSessionPinExpiresAfterLoadRecordingAndProcessingBounds
        do {
            let config = ASRConfig(kind: .parakeet)
            let speech = LeaseSpeech(id: config.engineID)
            let status = EngineStatus()
            let clock = TestClock()
            let factory = EngineFactory(status: status, modelLoadTimeout: 120, credentialReader: { _ in nil },
                                        transcriberBuilder: { _ in speech }, now: { clock.now })
            try await factory.prepare(config)
            await factory.setIdleUnloadMinutes(5)
            defer { Task { await factory.setIdleUnloadMinutes(0) } }

            _ = await factory.pinForSession(config.engineID, recordingSeconds: 600)
            clock.advance(120 + 600 + EngineFactory.sessionPinProcessingSeconds - 1)
            await factory.unloadIdle()
            XCTAssertEqual(status.state(for: config.engineID), .ready)
            clock.advance(2)
            await factory.unloadIdle()
            XCTAssertEqual(status.state(for: config.engineID), .notLoaded, "A pin never holds a model indefinitely")
            // Explicit unloads (model switch, reset, quit) are never blocked by pins.
            let second = await factory.pinForSession(config.engineID, recordingSeconds: 600)
            try await factory.prepare(config)
            await factory.unloadAll()
            XCTAssertEqual(status.state(for: config.engineID), .notLoaded)
            await factory.releaseSessionPin(second)
        }
    }

    /// AD-423: an online service takes nothing from the models on this Mac, so neither waits for the other.
    func testOnlineSpeechNeitherWaitsForModelsNorUnloadsThem() async throws {
        let localConfig = ASRConfig(kind: .parakeet), online = ASRConfig(kind: .groq)
        // OnlineRequestLeavesTheModelLoadedAndUsable
        do {
            let speech = LeaseSpeech(id: localConfig.engineID), service = LeaseSpeech(id: online.engineID, ready: true)
            let status = EngineStatus(), clock = TestClock()
            let factory = EngineFactory(status: status, credentialReader: { _ in nil },
                                        transcriberBuilder: { $0.kind.isLocal ? speech : service }, now: { clock.now })
            await factory.setIdleUnloadMinutes(5)
            defer { Task { await factory.setIdleUnloadMinutes(0) } }
            try await factory.prepare(localConfig)
            let request = Task { try await factory.transcribe([0.1], hints: .init(), config: online) }
            defer { request.cancel(); Task { await service.release(); await speech.release() } }
            try await waitUntil("The online request started") { await service.isTranscribing }
            XCTAssertEqual(status.state(for: localConfig.engineID), .ready)

            // A dictation with the model on this Mac runs while the service still works.
            let dictation = Task { try await factory.transcribe([0.1], hints: .init(), config: localConfig) }
            defer { dictation.cancel() }
            try await waitUntil("The local model transcribes meanwhile") { await speech.isTranscribing }
            await speech.release()
            _ = try await dictation.value
            var isWaiting = await service.isTranscribing
            XCTAssertTrue(isWaiting, "The service has not answered yet")

            // Using the service does not count as using the model, which goes when it is idle.
            clock.advance(6 * 60)
            await factory.unloadIdle()
            XCTAssertEqual(status.state(for: localConfig.engineID), .notLoaded)
            try await factory.prepare(localConfig)
            let freed = await factory.unloadForMemoryPressure(minimumIdleSeconds: 0)
            XCTAssertEqual(freed.unloaded, [localConfig.engineID], "Memory pressure does not wait for the service")

            // Changing the model, a reset and quitting do not wait either.
            try await factory.prepare(localConfig)
            await factory.unloadAll()
            XCTAssertEqual(status.state(for: localConfig.engineID), .notLoaded)
            isWaiting = await service.isTranscribing
            XCTAssertTrue(isWaiting)
            await service.release()
            let answer = try await request.value
            XCTAssertEqual(answer.engine, online.engineID)
            let events = await speech.snapshot()
            XCTAssertEqual(events, [.prepare, .transcribeStarted, .transcribeFinished, .unload, .prepare, .unload, .prepare, .unload])
        }
        // OnlineRequestDoesNotWaitForTheModel
        do {
            let speech = LeaseSpeech(id: localConfig.engineID)
            let factory = factory(status: EngineStatus()) { config in
                if config.kind.isLocal { return speech }
                return TimedSpeech(id: config.engineID, ready: true)
            }
            let dictation = Task { try await factory.transcribe([0.1], hints: .init(), config: localConfig) }
            defer { dictation.cancel(); Task { await speech.release() } }
            try await waitUntil("The local model transcribes") { await speech.isTranscribing }
            let answer = Task { try await factory.transcribe([0.1], hints: .init(), config: online) }
            defer { answer.cancel() }
            let ended = Locked(false)
            Task { _ = try? await answer.value; ended.withLock { $0 = true } }
            try await waitUntil("The service answers first") { ended.withLock { $0 } }
            let isTranscribing = await speech.isTranscribing
            XCTAssertTrue(isTranscribing)
            await speech.release()
            _ = try await dictation.value
            _ = try await answer.value
            await factory.unloadAll()
        }
        // OneCancelledRequestLeavesAnotherToTheSameServiceAlone: neither loads anything, so nothing is retired.
        do {
            let services = Locked([LeaseSpeech]()), status = EngineStatus()
            let factory = factory(status: status) { config in
                let service = LeaseSpeech(id: config.engineID)
                services.withLock { $0.append(service) }
                return service
            }
            let segment = Task { try await factory.transcribe([0.1], hints: .init(), config: online) }
            let dictation = Task { try await factory.transcribe([0.1], hints: .init(), config: online) }
            defer { segment.cancel(); dictation.cancel() }
            try await waitUntil("Both requests run at once") {
                let running = services.withLock { $0 }
                guard running.count == 2 else { return false }
                for service in running where !(await service.isTranscribing) { return false }
                return true
            }
            segment.cancel()
            XCTAssertFalse(status.hasPendingLoad(for: online.engineID))
            for service in services.withLock({ $0 }) { await service.release() }
            do { _ = try await segment.value; XCTFail("The cancelled request has no result") } catch is CancellationError {}
            let answer = try await dictation.value
            XCTAssertEqual(answer.engine, online.engineID)
            for service in services.withLock({ $0 }) {
                let events = await service.snapshot()
                XCTAssertEqual(events, [.transcribeStarted, .transcribeFinished], "A service is never prepared")
            }
            XCTAssertFalse(status.hasPendingLoad(for: online.engineID))
            XCTAssertFalse(status.isRetiring(online.engineID))
        }
        // ServerOnThisMacStillTakesTurns: it needs the same memory.
        do {
            let speech = LeaseSpeech(id: localConfig.engineID)
            let server = ASRConfig(kind: .openAICompatible, baseURL: "http://localhost:8000/v1", model: "fixture")
            let status = EngineStatus()
            let factory = factory(status: status) { config in
                if config.kind.isLocal { return speech }
                return TimedSpeech(id: config.engineID)
            }
            try await factory.prepare(localConfig)
            _ = try await factory.transcribe([0.1], hints: .init(), config: server)
            XCTAssertEqual(status.state(for: localConfig.engineID), .notLoaded)
        }
        // LiveTextRunsBesideTheService
        do {
            let speech = LeaseSpeech(id: localConfig.engineID), service = LeaseSpeech(id: online.engineID, ready: true)
            let factory = factory(status: EngineStatus()) { config in config.kind.isLocal ? speech : service }
            try await factory.prepare(localConfig)
            let preview = Task { try await factory.transcribePreview([0.1], hints: .init(), config: localConfig) }
            defer { preview.cancel(); Task { await speech.release(); await service.release() } }
            try await waitUntil("Live text is being decoded") { await speech.isTranscribing }
            let request = Task { try await factory.transcribe([0.1], hints: .init(), config: online) }
            defer { request.cancel() }
            try await waitUntil("The online request started") { await service.isTranscribing }
            await speech.release()
            let first = try await preview.value
            XCTAssertNotNil(first, "The online request must not cancel live text")
            let next = Task { try await factory.transcribePreview([0.1], hints: .init(), config: localConfig) }
            defer { next.cancel() }
            try await waitUntil("Live text goes on") { await speech.isTranscribing }
            await speech.release()
            let second = try await next.value
            XCTAssertNotNil(second)
            await service.release()
            _ = try await request.value
        }
        // ACancelledRequestIsWaitedForUntilItHasEnded: reset and quitting need its copy to be deleted.
        do {
            let service = LeaseSpeech(id: online.engineID, ready: true)
            let factory = factory(status: EngineStatus()) { _ in service }
            let request = Task { try await factory.transcribe([0.1], hints: .init(), config: online) }
            defer { request.cancel(); Task { await service.release() } }
            try await waitUntil("The online request started") { await service.isTranscribing }
            request.cancel()
            let ended = Locked(false)
            let wait = Task { await factory.endOnlineRequests(); ended.withLock { $0 = true } }
            await factory.unloadAll()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(ended.withLock { $0 }, "The request is still letting go")
            await service.release()
            await wait.value
            do { _ = try await request.value; XCTFail("A cancelled request has no result") } catch is CancellationError {}
            await factory.endOnlineRequests()
        }
        // TheKeyIsReadOncePerRequest
        do {
            let reads = Locked(0), online = ASRConfig(kind: .openAI, model: "gpt-transcribe")
            let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in reads.withLock { $0 += 1 }; return nil })
            for expected in 1...2 {
                do {
                    _ = try await factory.transcribe([0.1], hints: .init(), config: online)
                    XCTFail("Without a key nothing is sent")
                } catch {}
                XCTAssertEqual(reads.withLock { $0 }, expected)
            }
        }
    }

    private func factory(status: EngineStatus, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = OperationDeadline.sleep,
                         builder: @escaping @Sendable (ASRConfig) -> any Transcriber) -> EngineFactory {
        EngineFactory(status: status, credentialReader: { _ in
            XCTFail("Local lifecycle tests must not read credentials")
            return nil
        }, transcriberBuilder: builder, sleep: sleep)
    }
}

private enum LeaseFailure: Error { case timedOut }

private actor TimedSpeech: Transcriber {
    nonisolated let id: String
    private var ready: Bool
    private(set) var preparations = 0
    init(id: String, ready: Bool = false) { self.id = id; self.ready = ready }
    func isReady() -> Bool { ready }
    func prepare() async throws {
        preparations += 1
        try await Task.sleep(for: .milliseconds(80))
        ready = true
    }
    func unload() { ready = false }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard ready else { throw TranscriberError.modelNotDownloaded }
        return .init(text: "Complete words", engine: id, latencyMs: 1)
    }
}

/// Deliberately ignores cancellation, like a synchronous native model compiler.
private actor SuspendedLoadSpeech: Transcriber {
    nonisolated let id: String
    private var continuation: CheckedContinuation<Void, Never>?
    private var ready = false
    var isLoading: Bool { continuation != nil }
    private(set) var unloaded = false
    private(set) var unloadedWhileLoading = false
    init(id: String) { self.id = id }
    func isReady() -> Bool { ready }
    func prepare() async throws {
        await withCheckedContinuation { continuation = $0 }
        ready = true
    }
    func release() { continuation?.resume(); continuation = nil }
    func unload() {
        unloadedWhileLoading = isLoading
        ready = false
        unloaded = true
    }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        XCTFail("The abandoned model must never transcribe")
        throw LeaseFailure.timedOut
    }
}

/// Requests that should end by themselves, so a test never waits for one that does not.
private final class EndedRequests: Sendable {
    private let results = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    var areCancelled: [Bool] { results.withLock { $0 } }

    func add(_ request: @escaping @Sendable () async throws -> Void) {
        Task { [results] in
            do { try await request(); results.withLock { $0.append(false) } } catch {
                results.withLock { $0.append(error is CancellationError) }
            }
        }
    }
}

private actor LeaseSpeech: Transcriber {
    enum Event: Equatable { case prepare, transcribeStarted, transcribeFinished, unload }
    nonisolated let id: String
    private var ready: Bool
    private var events: [Event] = []
    private var continuation: CheckedContinuation<Void, Never>?
    var isTranscribing: Bool { continuation != nil }

    init(id: String, ready: Bool = false) { self.id = id; self.ready = ready }
    func snapshot() -> [Event] { events }
    func isReady() -> Bool { ready }
    func prepare() async throws { ready = true; events.append(.prepare) }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        events.append(.transcribeStarted)
        await withCheckedContinuation { continuation = $0 }
        events.append(.transcribeFinished)
        return Transcript(text: "Local fixture", engine: id, latencyMs: 0)
    }
    func release() { continuation?.resume(); continuation = nil }
    func unload() async { ready = false; events.append(.unload) }
}
