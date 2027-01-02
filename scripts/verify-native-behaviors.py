#!/usr/bin/env python3
"""Compile and exercise native app behaviors without opening real app data.

Uses the production hotkey backends, microphone selection and HUD controller/views.
Core value types are compiled directly; permissions and the pipeline are fixtures.
No models, credentials, preferences, recordings or history are read. Copy uses a
disposable pasteboard, never the user's clipboard.
The HUD check exercises its nonactivating panel off-screen by default. Use
--show-hud for a deliberate on-screen visual check, or --skip-hud to omit it.
"""

from __future__ import annotations

import argparse
from pathlib import Path
import subprocess
import tempfile

from standalone_sources import compile_fixture

REPO = Path(__file__).resolve().parents[1]


def source(relative: str) -> str:
    # The required GlyvoxCore types are compiled from their real source below.
    return (REPO / relative).read_text().replace("import GlyvoxCore\n", "")


HOTKEY_FIXTURE = r'''
import AppKit
import AVFoundation

@MainActor final class SystemPermissions {
    var didRefresh: (() -> Void)?
    var accessibility: AccessibilityAccess
    init(_ accessibility: AccessibilityAccess = .none) { self.accessibility = accessibility }
    var accessibilityGranted: Bool { accessibility == .full }
}

enum AppIdentity { static let logSubsystem = "com.ixchen.glyvox.test.hotkeys" }

@main struct HotkeySuspensionCheck {
    @MainActor static func main() {
        _ = NSApplication.shared
        let service = HotkeyService(permissions: SystemPermissions())
        let modifiers = Hotkey.maskCommand | Hotkey.maskAlternate | Hotkey.maskControl | Hotkey.maskShift
        // No events are sent. Registration contention proves Carbon releases
        // the recorder's input without invoking microphone capture or dictation.
        let original = Hotkey(keyCode: 80, modifiers: modifiers)
        let replacement = Hotkey(keyCode: 79, modifiers: modifiers)
        let probe = CarbonHotkey()
        service.apply(original)
        precondition(service.backend == .carbon && service.isActive,
                     "Fixture shortcut unavailable: Control+Option+Shift+Command+F19")
        precondition(!probe.register(original), "Probe must not steal a registered shortcut")
        service.suspended = true
        precondition(probe.register(original), "Paused shortcut must be released to the recorder")
        probe.unregister()
        precondition(!service.isActive, "Recorder must pause the shortcut service")
        service.apply(replacement)
        precondition(!service.isActive, "Applying a shortcut must not resume an active recorder")
        precondition(probe.register(replacement), "Replacement must stay free during recording")
        probe.unregister()
        service.suspended = false
        precondition(service.backend == .carbon && service.isActive,
                     "Replacement must register when the recorder closes")
        precondition(!probe.register(replacement), "Replacement must now belong to the service")
        precondition(probe.register(original), "Original shortcut must remain available")
        probe.unregister()
        service.suspended = true
        service.suspended = true
        precondition(probe.register(replacement), "Repeated suspension must remain safe")
        probe.unregister()
        service.suspended = false
        // Onboarding's shortcut practice pauses independently: closing the recorder
        // during practice must not hand the shortcut back to dictation.
        service.rehearsing = true
        precondition(!service.isActive && probe.register(replacement), "Practice must release the shortcut")
        probe.unregister()
        service.suspended = true
        service.suspended = false
        precondition(!service.isActive && probe.register(replacement), "Recorder must not end practice early")
        probe.unregister()
        service.rehearsing = false
        precondition(service.backend == .carbon && service.isActive, "Leaving practice must restore dictation")
        precondition(!probe.register(replacement), "The shortcut must belong to dictation again")
        // With access to only some apps, a key combination works. The event tap is still tried,
        // as before macOS 27.3, but the status says what macOS allows.
        service.suspended = true
        let permissions = SystemPermissions(.someApps)
        let partial = HotkeyService(permissions: permissions, createsEventTaps: false)
        partial.apply(replacement)
        precondition(partial.backend == .carbon && partial.isActive && !partial.needsAccessibility && !partial.isMonitoring,
                     "A key combination needs no access")
        let fn = Hotkey(keyCode: 63, modifiers: Hotkey.maskSecondaryFn, isModifierOnly: true)
        for (hotkey, delay) in [(Hotkey.controlOption, 0), (fn, 0), (replacement, 200)] {
            permissions.accessibility = .someApps
            partial.apply(hotkey, triggerDelayMilliseconds: delay)
            precondition(partial.backend == .eventTap && partial.isMonitoring, "A wrong answer must not cost a working shortcut")
            precondition(!partial.isActive && partial.needsAccessibility && !partial.needsReopen,
                         "A shortcut without a working event tap must say so")
            precondition(partial.statusText == "Some apps only. This shortcut doesn’t respond.", partial.statusText)
            permissions.accessibility = .none
            partial.refreshPermissionState()
            precondition(!partial.isMonitoring && partial.needsAccessibility, "Without access nothing is tried")
            permissions.accessibility = .full
            partial.refreshPermissionState()
            precondition(partial.isMonitoring && !partial.needsAccessibility && partial.needsReopen,
                         "Full access without a tap offers to reopen")
        }
        partial.suspended = true
        service.suspended = false
        print("PASS: partial access keeps key combinations and names the shortcuts that cannot respond")
        print("PASS: Carbon suspension, delayed replacement, resume, practice pause and original shortcut release")
    }
}
'''


MICROPHONE_FIXTURE = r'''
import Foundation

@main struct MicrophoneSelectionCheck {
    @MainActor static func main() {
        let primary = Microphone(id: 10, uid: "fixture-main", name: "Two-input interface", inputChannelCount: 2)
        let other = Microphone(id: 20, uid: "fixture-other", name: "Built-in microphone")
        let devices = [primary, other]
        func select(_ next: MicrophonePreference, from current: MicrophonePreference,
                    defaultID: UInt32? = 10) -> MicrophonePreference {
            MicrophoneStore.selection(next, preservingChannelFrom: current,
                                      devices: devices, systemDefaultID: defaultID)
        }
        var automatic = MicrophonePreference.systemDefault
        automatic.channelIndex = 1
        let named = MicrophonePreference(uid: primary.uid, name: primary.name)
        let chosen = select(named, from: automatic)
        precondition(chosen.uid == primary.uid && chosen.channelIndex == 1,
                     "System Default to the same named input must preserve Input 2")
        let back = select(.systemDefault, from: chosen)
        precondition(back.uid == nil && back.channelIndex == 1,
                     "Named input to the same System Default must preserve Input 2")
        precondition(select(named, from: chosen).channelIndex == 1,
                     "Repeated device selection must preserve its channel")
        let distinct = MicrophonePreference(uid: other.uid, name: other.name)
        precondition(select(distinct, from: chosen).channelIndex == nil,
                     "A different physical input starts with its own default channel")
        precondition(select(.systemDefault, from: chosen, defaultID: 20).channelIndex == nil,
                     "A changed system route must not inherit an unrelated channel")
        let missing = MicrophonePreference(uid: "fixture-missing", name: "Missing input", channelIndex: 5)
        precondition(select(named, from: missing).channelIndex == nil,
                     "A missing old device cannot donate a channel")
        precondition(select(.systemDefault, from: chosen, defaultID: nil).channelIndex == nil,
                     "An unavailable default route cannot inherit a channel")
        print("PASS: same-route channel preservation, distinct/default-changed/unavailable route reset")
    }
}
'''


HUD_FIXTURE = r'''
import AppKit
import Foundation
import Observation
import SwiftUI

enum AppIdentity { static let logSubsystem = "com.ixchen.glyvox.test.hud" }
enum HUDStyle: String, CaseIterable {
    case classic, cube, sonic, orbit, silk, none
    static var visibleStyles: [Self] { allCases.filter { $0 != .none } }
}

@MainActor @Observable final class DictationPipeline {
    static let levelHistoryLength = 22
    var state: PipelineState = .idle
    var isRecording: Bool { state == .recording }
    var recordingStartedAt: Date?
    var previewEnabledForRecording = false
    var levelHistory: [Float] = [0.1, 0.2]
    var lastRecordingDuration: TimeInterval = 7.4
    var previewIssue: String?
    var previewText = ""
    var sendLocked = false
    var recordingBadge: String?
    var isSendPending = false
    var accessReminder: String?
    var recordingLimit: TimeInterval?
    var limitStopNotice: String?
    let messageSubject = UUID()
    var quietResult: String?
    var reopensRecordingWindow: Bool { limitStopNotice != nil }
    var requiresRecordingWindow = false
    enum IgnoredPressEvent { case notRecording, reviewWaits(String), explained(String) }
    var hasIgnoredPress = false
    var isStartingDictation = false
    var showsIgnoredPress: Bool { hasIgnoredPress && state.isBusy && !isRecording }
    var showsCancelHint = false
    var isDiscardingRecording = false
    func takeCancelHintToSpeak() -> Bool { false }
}

// The capsule, live-text card and its notice are compiled in full from
// IndicatorPanel.swift, without substituting their views.

/// Notices when this process could not run on time, whatever kept it.
@MainActor final class Pulse {
    private var last = ContinuousClock.now
    private var pauses: [(start: ContinuousClock.Instant, end: ContinuousClock.Instant)] = []
    func start() {
        Task {
            while true {
                try await Task.sleep(for: .milliseconds(10))
                beat()
            }
        }
    }
    private func beat() {
        let now = ContinuousClock.now
        if last.duration(to: now) >= .milliseconds(50) { pauses.append((last, now)) }
        last = now
    }
    /// The part of a pause before `start` delayed nothing that began there.
    func longestPause(since start: ContinuousClock.Instant) -> Duration {
        beat()
        return pauses.filter { $0.end > start }.map { max($0.start, start).duration(to: $0.end) }.max() ?? .zero
    }
}

@main struct HUDVisibilityCheck {
    @MainActor static func main() {
        _ = NSApplication.shared
        Task { @MainActor in
            do { try await verify(); exit(0) }
            catch { fatalError("HUD verification failed: \(error)") }
        }
        NSApp.run()
    }

    @MainActor static func verify() async throws {
        var style: HUDStyle = .classic
        var flat = false
        var disco = false
        var timer = HUDTimerOptions()
        var reduceMotion = false
        let pipeline = DictationPipeline()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let showHUD = CommandLine.arguments.contains("--show-hud")
        let desktop = NSScreen.screens.reduce(NSRect.zero) { $0.union($1.frame) }
        let fixtureScreen = NSRect(x: desktop.maxX + 1000, y: desktop.minY, width: 800, height: 600)
        var spoken: [String] = []
        let controller = IndicatorPanelController(pipeline: pipeline, style: { style }, flatSurfaces: { flat },
            disco: { disco },
            timer: { timer },
            messagePasteboard: pasteboard, reduceMotion: { reduceMotion },
            screenFrame: showHUD ? nil : { fixtureScreen }, announce: { text, _ in spoken.append(text) })
        func assertOffscreen() {
            guard !showHUD else { return }
            for panel in NSApp.windows where panel is NSPanel && panel.isVisible {
                precondition(NSScreen.screens.allSatisfy { !$0.frame.intersects(panel.frame) },
                             "Routine verification must never display simulated errors on the user's desktop")
            }
        }
        func update(_ state: PipelineState) {
            pipeline.state = state
            controller.update(for: state)
            assertOffscreen()
        }
        func visible() -> Bool {
            assertOffscreen()
            return NSApp.windows.contains { $0 is NSPanel && $0.isVisible }
        }
        // The app's timers and these checks share one Mac, and a build beside them can hold up either.
        // A limit holds as it is unless this process was seen to pause; what must not have happened yet
        // is judged only while its time has not come.
        let pulse = Pulse()
        pulse.start()
        func eventually(within limit: Duration = .seconds(15), _ condition: () -> Bool) async throws -> Bool {
            let start = ContinuousClock.now
            while !condition() {
                guard start.duration(to: .now) < limit else { return false }
                try await Task.sleep(for: .milliseconds(10))
            }
            return true
        }
        func isInTime(_ start: ContinuousClock.Instant, before limit: Duration, _ check: String) -> Bool {
            let elapsed = start.duration(to: .now)
            if elapsed < limit { return true }
            print("SKIP: \(check): looked only after \(elapsed)")
            return false
        }
        /// `limit` and `busyLimit` count from `start`. Only a pause after `pausesFrom` can delay what is waited for.
        func expect(_ failure: String, since start: ContinuousClock.Instant, within limit: Duration, busyLimit: Duration,
                    pausesFrom: Duration = .zero, _ condition: () -> Bool) async throws {
            while !condition() && start.duration(to: .now) < busyLimit { try await Task.sleep(for: .milliseconds(10)) }
            let elapsed = start.duration(to: .now), pause = pulse.longestPause(since: start.advanced(by: pausesFrom))
            precondition(condition(), "\(failure): not after \(elapsed), longest pause \(pause)")
            guard elapsed >= limit else { return }
            precondition(pause >= .milliseconds(100), "\(failure): only after \(elapsed), longest pause \(pause)")
            print("SKIP: the limit of \(limit) (\(failure)): took \(elapsed) with a pause of \(pause)")
        }
        /// A message goes by itself after its five seconds and the fade, and never before they are over.
        func expectToLeave(shownAt start: ContinuousClock.Instant, _ failure: String) async throws {
            try await expect(failure, since: start, within: .seconds(6), busyLimit: .seconds(15), pausesFrom: .milliseconds(4500)) { !visible() }
            precondition(start.duration(to: .now) >= .seconds(5), "\(failure), but not already after \(start.duration(to: .now))")
        }
        func verifyMessageLayout(_ panel: NSWindow, allowsCopy: Bool) {
            let view = panel.contentView!
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
            func ink(from leading: CGFloat, to trailing: CGFloat) -> CGRect {
                var bounds = CGRect.null
                for y in Int(10 * scale)..<(bitmap.pixelsHigh - Int(10 * scale)) {
                    for x in Int(leading * scale)..<Int(trailing * scale) {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                              min(color.redComponent, color.greenComponent, color.blueComponent) > 0.65 else { continue }
                        bounds = bounds.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale,
                                                    width: 1 / scale, height: 1 / scale))
                    }
                }
                return bounds
            }
            let text = ink(from: 14, to: view.bounds.width - (allowsCopy ? 54 : 14))
            precondition(!text.isNull && abs(text.midY - view.bounds.midY) <= 2,
                         "Rendered message must be vertically centered: \(text), \(view.bounds)")
            if allowsCopy {
                let button = ink(from: view.bounds.width - 42, to: view.bounds.width - 14)
                precondition(!button.isNull && abs(button.midY - text.midY) <= 2,
                             "Rendered error text and copy icon must share a vertical center")
            } else if let message = (view as? NSHostingView<RecordingHUDView>)?.rootView.snapshot?.state.hudMessage {
                let natural = ceil((message as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width)
                if natural + 28 < 560 {
                    precondition(abs(view.bounds.width - natural - 28) <= 1,
                                 "Notices must fit their text without a copy icon or reserved action space")
                }
            }
        }
        update(.recording)
        precondition(visible(), "Classic HUD must be visible")
        func verifyMaterial(_ panel: NSWindow) {
            let host = panel.contentView as! NSHostingView<RecordingHUDView>
            precondition(host.rootView.flatSurfaces == flat && panel.hasShadow == !flat,
                         "Expected flat=\(flat), got hosted=\(String(describing: host.rootView.flatSurfaces)) shadow=\(panel.hasShadow), state=\(pipeline.state)")
        }
        let initial = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
        let initialFrame = initial.frame
        for next in [false, true, false, true] {
            flat = next
            controller.update(for: .recording, isStateChange: false)
            verifyMaterial(initial)
            precondition(initial.frame == initialFrame && initial.ignoresMouseEvents && !initial.canBecomeKey)
        }
        print("PASS: live interface changes preserve recording geometry and focus")
        style = .none
        update(.recording)
        precondition(!visible(), "None must hide the active recording HUD immediately")
        style = .cube
        update(.recording)
        precondition(visible(), "Cube must show after None")
        style = .none
        update(.notice("Dictation copied", requiresAttention: false))
        precondition(!visible(), "None must also hide an ordinary result")
        // AD-297: None still says why nothing was recorded, for the usual five seconds.
        for message in [PipelineState.failed("No audio arrived"), .notice("Stopped at the limit")] {
            update(.recording)
            precondition(!visible(), "None must hide the recording again")
            update(message)
            let panel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }
            precondition((panel?.contentView as? NSHostingView<RecordingHUDView>)?.rootView.style == .classic,
                         "None must show a problem in Classic")
            update(.idle)
            controller.update(for: .idle, isStateChange: false)
            precondition(visible(), "The pipeline's idle reset must not hide the reason")
        }
        update(.recording)
        precondition(!visible() && spoken == ["No audio arrived", "Stopped at the limit"], "None reads each problem once: \(spoken)")
        spoken = []
        pipeline.requiresRecordingWindow = true
        update(.recording)
        precondition(visible(), "A command that must show its recording overrides None")
        pipeline.requiresRecordingWindow = false
        update(.idle)
        // AD-295: a recording in Transcribe that ended by itself, while dictation is idle.
        controller.present("Recording stopped. Saved in Transcribe.")
        let told = ContinuousClock.now
        precondition(visible() && spoken == ["Recording stopped. Saved in Transcribe."], "Shown and spoken once: \(spoken)")
        controller.update(for: .idle, isStateChange: false)
        try await Task.sleep(until: told.advanced(by: .milliseconds(4500)), clock: .continuous)
        if isInTime(told, before: .seconds(5), "a message stays readable for five seconds") {
            precondition(visible(), "The message stays readable for five seconds")
        }
        try await expectToLeave(shownAt: told, "The message must leave by itself")
        precondition(spoken.count == 1, "Spoken once: \(spoken)")
        print("PASS: None shows problems and stopped recordings in Classic, and nothing else")
        print("PASS: real NSPanel Classic to None to Cube to None visibility")

        for activeStyle in HUDStyle.visibleStyles {
            disco = true
            style = activeStyle
            timer.isEnabled = false
            pipeline.recordingStartedAt = Date().addingTimeInterval(-7)
            update(.recording)
            let panel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
            try await Task.sleep(for: .milliseconds(60))
            let compactWidth = panel.frame.width
            pipeline.recordingStartedAt = Date().addingTimeInterval(-600)
            try await Task.sleep(for: .milliseconds(160))
            precondition(panel.frame.width == compactWidth, "Hidden time must never reserve or grow space")
            var enabledWidth: CGFloat?
            for position in HUDTimerOptions.Position.allCases {
                timer = HUDTimerOptions(isEnabled: true, position: position)
                controller.update(for: .recording, isStateChange: false)
                try await Task.sleep(for: .milliseconds(80))
                let isExpanded = try await eventually { panel.frame.width > compactWidth }
                precondition(isExpanded, "Enabling the timer must expand the capsule")
                if let enabledWidth { precondition(abs(panel.frame.width - enabledWidth) < 0.5) }
                enabledWidth = panel.frame.width
            }
            timer.isEnabled = false
            controller.update(for: .recording, isStateChange: false)
            precondition(abs(panel.frame.width - compactWidth) < 0.5, "Disabling must reclaim the timer's space")
        }
        // AD-265: a 40-second limit counts down its last ten seconds. The capsule grows
        // once for the countdown, inside its panel, and keeps that width while digits change.
        update(.idle)
        style = .classic
        pipeline.recordingLimit = 40
        pipeline.recordingStartedAt = Date().addingTimeInterval(-27.5)
        update(.recording)
        let counting = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
        try await Task.sleep(for: .milliseconds(100))
        let quietWidth = counting.frame.width
        try await Task.sleep(for: .milliseconds(3200))
        let isCounting = try await eventually { counting.frame.width > quietWidth }
        let countdownWidth = counting.frame.width
        precondition(isCounting, "The countdown must widen the capsule by itself")
        try await Task.sleep(for: .milliseconds(2000))
        precondition(counting.frame.width == countdownWidth, "Changing digits must not move the capsule")
        pipeline.recordingLimit = nil
        update(.idle)
        print("PASS: the recording-limit countdown opens once and keeps its width")

        print("PASS: all five Disco presets retain timerless geometry and resize correctly with either timer position")

        for activeStyle in HUDStyle.visibleStyles {
            style = activeStyle
            update(.recording)
            let active = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
            let timerWidth = active.frame.width
            update(.transcribing)
            let transcribingWidth = active.frame.width
            precondition(transcribingWidth > timerWidth, "The panel must grow for the longer current label")
            update(.refining)
            precondition(active.frame.width < transcribingWidth, "The panel must shrink again for Refining")
            update(.inserting)
            let panel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
            let start = ContinuousClock.now
            let live = panel.contentView as! NSHostingView<RecordingHUDView>
            let phase = live.rootView.spatialAnimation.motion.phase
            let energy = live.rootView.spatialAnimation.motion.energy
            let color = live.rootView.spatialAnimation.disco.frame
            controller.deliveryCompleted()
            let frozen = panel.contentView as! NSHostingView<RecordingHUDView>
            verifyMaterial(panel)
            precondition(frozen.rootView.snapshot?.visualizerTime == phase &&
                         frozen.rootView.snapshot?.visualizerEnergy == energy,
                         "Delivery must freeze the exact visualizer phase and energy")
            precondition(frozen.rootView.discoEnabled && frozen.rootView.snapshot?.visualizerDisco == color,
                         "Delivery must freeze Disco's exact palette and speech envelope")
            precondition(frozen.rootView.snapshot?.state == .inserting,
                         "Completion must preserve Inserting instead of the old timer")
            try await Task.sleep(for: .milliseconds(150))
            if isInTime(start, before: .milliseconds(450), "delivery fades at once") {
                precondition(panel.isVisible && panel.alphaValue > 0 && panel.alphaValue < 1,
                             "Completion must fade immediately, not wait then disappear")
            }
            update(.idle)
            controller.deliveryCompleted()
            precondition(frozen.rootView.snapshot?.state == .inserting,
                         "Idle must not replace the frozen final display")
            try await expect("HUD must disappear within the 0.5-second fade plus scheduling tolerance", since: start,
                             within: .milliseconds(650), busyLimit: .seconds(3)) { !panel.isVisible }
            print("PASS: \(activeStyle) fades from Inserting and is hidden at \(start.duration(to: .now))")
            update(.notice("Refinement fallback remains on Home"))
            precondition(!panel.isVisible, "Late success notices must not reopen the HUD")
        }

        style = .classic
        reduceMotion = true
        update(.recording)
        update(.inserting)
        controller.deliveryCompleted()
        let reducedPanel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
        let reducedView = reducedPanel.contentView as! NSHostingView<RecordingHUDView>
        precondition(reducedView.rootView.snapshot?.visualizerDisco == .still(energy: 0),
                     "Reduce Motion delivery must freeze the displayed static palette")
        try await Task.sleep(for: .milliseconds(550))
        reduceMotion = false
        print("PASS: Reduce Motion freezes the static Disco palette during delivery")
        timer.isEnabled = true
        pipeline.recordingStartedAt = Date().addingTimeInterval(-7)
        update(.recording)
        update(.inserting)
        controller.deliveryCompleted()
        try await Task.sleep(for: .milliseconds(100))
        update(.recording)
        let restarted = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
        precondition((restarted.contentView as! NSHostingView<RecordingHUDView>).rootView.snapshot == nil,
                     "New recording must restore the live view")
        try await Task.sleep(for: .milliseconds(550))
        precondition(restarted.isVisible && restarted.alphaValue == 1,
                     "An interrupted fade must not hide or dim the new recording")
        let shortTimerWidth = restarted.frame.width
        let center = restarted.frame.midX
        pipeline.recordingStartedAt = Date().addingTimeInterval(-600)
        try await Task.sleep(for: .milliseconds(250))
        let hasGrown = try await eventually { restarted.frame.width > shortTimerWidth }
        precondition(hasGrown && abs(restarted.frame.midX - center) < 0.5,
                     "A new minute digit must resize the live panel without clipping or shifting its center")
        print("PASS: live status widths and timer digit growth use intrinsic layout")
        timer.isEnabled = false
        let cancelledAt = ContinuousClock.now
        update(.idle)
        try await expect("Cancel or empty speech must also dismiss the capsule", since: cancelledAt,
                         within: .milliseconds(650), busyLimit: .seconds(3)) { !visible() }

        for activeStyle in HUDStyle.visibleStyles {
            style = activeStyle
            update(.recording)
            update(.inserting)
            let confirmation = PipelineState.notice("Dictation copied", requiresAttention: false)
            update(confirmation)
            let panel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
            let shown = ContinuousClock.now
            try await Task.sleep(for: .seconds(3))
            verifyMessageLayout(panel, allowsCopy: false)
            let transcript = "Fixture transcript already copied 完整口述文字"
            pasteboard.clearContents()
            pasteboard.setString(transcript, forType: .string)
            let clipboardVersion = pasteboard.changeCount
            clickCopy(panel.contentView!, in: panel)
            try await Task.sleep(for: .milliseconds(30))
            precondition(pasteboard.changeCount == clipboardVersion && pasteboard.string(forType: .string) == transcript,
                         "Clicking a copied notice must never replace the delivered transcript")
            update(.idle)
            // Changing the interface during a pending notice must not reset its deadline.
            flat.toggle()
            if isInTime(shown, before: .milliseconds(4900), "idle keeps a message") {
                precondition(panel.isVisible && panel.alphaValue == 1,
                             "Pipeline idle must not shorten the five-second message lifetime")
                controller.update(for: .idle, isStateChange: false)
                verifyMaterial(panel)
            }
            // Include rendering and click handling in the elapsed time.
            try await Task.sleep(until: shown.advanced(by: .milliseconds(4700)), clock: .continuous)
            if isInTime(shown, before: .milliseconds(4900), "a message stays fully visible before five seconds") {
                precondition(panel.isVisible && panel.alphaValue == 1,
                             "Messages must stay fully visible before five seconds")
            }
            try await expect("Clipboard confirmation must start fading at five seconds", since: shown, within: .milliseconds(5150),
                             busyLimit: .seconds(15), pausesFrom: .milliseconds(4700)) { !panel.isVisible || panel.alphaValue < 1 }
            precondition(shown.duration(to: .now) >= .milliseconds(4900), "A message must not start fading early")
            // The fade lasts half a second, so only a pause about as long may hide it.
            let pause = pulse.longestPause(since: shown.advanced(by: .milliseconds(4700)))
            if pause < .milliseconds(400) {
                let frozen = panel.contentView as! NSHostingView<RecordingHUDView>
                precondition(frozen.rootView.snapshot?.state == confirmation,
                             "Dismissal must preserve the confirmation instead of restoring the timer")
                precondition(frozen.rootView.messagePasteboard === pasteboard,
                             "The fade must retain the injected pasteboard")
                precondition(panel.isVisible && panel.alphaValue > 0 && panel.alphaValue < 1,
                             "Clipboard confirmation must fade after five seconds")
                verifyMessageLayout(panel, allowsCopy: false)
            } else {
                print("SKIP: a message fades: paused for \(pause)")
            }
            try await expect("Dictation copied must disappear after the notice timeout", since: shown, within: .seconds(6),
                             busyLimit: .seconds(15), pausesFrom: .milliseconds(4700)) { !panel.isVisible }
            update(.idle)
            precondition(!panel.isVisible, "Later idle updates must not reopen the confirmation")
            print("PASS: \(activeStyle) clipboard confirmation fades and stays hidden")
        }

        let message = "Transcription failed: the server returned HTTP 429.\n" +
            "The selected speech model has reached its request limit. Please retry after 30 seconds.\n" +
            "Request ID: fixture-request-完整錯誤訊息-END"
        func clickCopy(_ host: NSView, in panel: NSWindow) {
            let point = NSPoint(x: host.bounds.maxX - 28, y: host.bounds.midY)
            let location = host.convert(point, to: nil)
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
            // Events stay inside this fixture application's queue and window.
            // No Accessibility grant or global synthetic input is involved.
            NSApp.postEvent(up, atStart: false)
            panel.sendEvent(down)
        }
        func saveRender(_ view: NSView, name: String) {
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let path = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent(name + ".png")
            try! bitmap.representation(using: .png, properties: [:])!.write(to: path)
        }
        // The last failure's start: its five-second deadline and fade count from here,
        // not from the end of the checks below, whose duration varies by machine.
        var failedAt = ContinuousClock.now
        for activeStyle in HUDStyle.visibleStyles {
            style = activeStyle
            update(.recording)
            let panel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
            precondition(panel.ignoresMouseEvents, "Recording must stay click-through")
            let compact = panel.frame
            let asked = ContinuousClock.now
            update(.failed(message))
            failedAt = .now
            let host = panel.contentView as! NSHostingView<RecordingHUDView>
            let expanded = NSHostingView(rootView: host.rootView).fittingSize
            let isExpanding = try await eventually { panel.frame.width > compact.width }
            precondition(isExpanding, "An error must expand the native panel")
            // The curve starts fast: after about 210 of its 280 milliseconds less than half a point is left.
            if isInTime(asked, before: .milliseconds(150), "an error expands through intermediate frames") {
                precondition(panel.frame.width < expanded.width - 0.5,
                             "An error must visibly expand through intermediate native panel frames: " +
                                "\(activeStyle) was \(panel.frame.width) of \(expanded.width) wide after \(asked.duration(to: .now))")
            }
            try await expect("The error must finish expanding to fit all diagnostic lines", since: failedAt,
                             within: .milliseconds(450), busyLimit: .seconds(3)) {
                abs(panel.frame.width - expanded.width) < 0.5 && panel.frame.height > 80
            }
            // Let the animation end. The checks below hold up the main thread; AppKit would then end it only
            // after the next style began, and open that style's message at its full size.
            try await Task.sleep(for: .milliseconds(100))
            precondition(abs(panel.frame.midX - compact.midX) <= 0.5 && abs(panel.frame.minY - compact.minY) < 0.5,
                         "Expansion must keep the capsule centered and anchored above the screen edge: \(compact) to \(panel.frame)")
            precondition(!panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain,
                         "Messages must accept Copy without stealing destination focus")
            verifyMessageLayout(panel, allowsCopy: true)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                host.appearance = NSAppearance(named: appearance)
                saveRender(host, name: "error-\(activeStyle.rawValue)-\(appearance.rawValue)")
            }
            clickCopy(host, in: panel)
            let isCopied = try await eventually(within: .seconds(3)) { pasteboard.string(forType: .string) == message }
            precondition(isCopied,
                         "Copy must preserve the entire message, newlines and Unicode")
            update(.idle)
            precondition(host.rootView.snapshot?.state == .failed(message) && panel.isVisible,
                         "The pipeline's idle reset must not erase the visible diagnostic")
            print("PASS: \(activeStyle) animated expansion, full multiline message and real Copy button")
        }
        try await Task.sleep(until: failedAt.advanced(by: .milliseconds(4500)), clock: .continuous)
        if isInTime(failedAt, before: .seconds(5), "a diagnostic stays readable") {
            precondition(visible(), "A diagnostic must remain readable beyond the old three-second timeout")
        }
        try await expectToLeave(shownAt: failedAt, "Failures must disappear after five seconds plus the fade")
        update(.idle)
        precondition(!visible(), "Idle must not reopen an expired failure")

        style = .classic
        update(.recording)
        update(.notice(message))
        let noticedAt = ContinuousClock.now
        let noticePanel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
        let noticeSize = NSHostingView(rootView: (noticePanel.contentView as! NSHostingView<RecordingHUDView>).rootView).fittingSize
        try await expect("A recovery notice must finish expanding", since: noticedAt, within: .milliseconds(450),
                         busyLimit: .seconds(3)) { abs(noticePanel.frame.width - noticeSize.width) < 0.5 }
        verifyMessageLayout(noticePanel, allowsCopy: false)
        update(.idle)
        try await Task.sleep(for: .milliseconds(600))
        if isInTime(noticedAt, before: .seconds(5), "a recovery notice stays readable") {
            precondition(visible(), "Recovery notices must remain readable after idle")
        }
        try await expectToLeave(shownAt: noticedAt, "Recovery notices must also expire after five seconds plus the fade")
        update(.recording)
        update(.notice("Dictation copied", requiresAttention: false))
        update(.idle)
        try await Task.sleep(for: .milliseconds(60))
        update(.recording)
        let resumed = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
        let resumedFrame = resumed.frame
        try await Task.sleep(for: .milliseconds(350))
        precondition(resumed.ignoresMouseEvents && resumed.frame == resumedFrame &&
                     (resumed.contentView as! NSHostingView<RecordingHUDView>).rootView.snapshot == nil,
                     "New recording must interrupt expansion and restore a compact click-through HUD")
        reduceMotion = true
        update(.failed(message))
        let reducedHost = resumed.contentView as! NSHostingView<RecordingHUDView>
        let reducedSize = NSHostingView(rootView: reducedHost.rootView).fittingSize
        precondition(abs(resumed.frame.width - reducedSize.width) < 0.5,
                     "Reduce Motion must present the complete diagnostic without spatial animation")
        print("PASS: five-second diagnostics, notice interruption and Reduce Motion")

        try await Task.sleep(for: .seconds(4))
        controller.update(for: pipeline.state, isStateChange: false)
        update(.failed(message))
        try await Task.sleep(for: .milliseconds(1700))
        precondition(visible(), "A repeated failure must receive its own full message lifetime")
        update(.recording)
        try await Task.sleep(for: .seconds(4))
        precondition(visible(), "A cancelled message timeout must not hide a new recording")
        for activeStyle in HUDStyle.visibleStyles {
            style = activeStyle
            update(.recording)
            let panel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
            let recordingWidth = panel.frame.width
            update(.preparingModel)
            precondition(panel.ignoresMouseEvents && (activeStyle != .classic || panel.frame.width > recordingWidth),
                         "All HUD styles must show the loading label without taking focus")
            saveRender(panel.contentView!, name: "loading-\(activeStyle.rawValue)")
        }
        print("PASS: replacement deadlines, new recording cancellation and loading in all visible HUD styles")

        for (name, diagnostic, width, height) in [
            ("cjk", "聽寫失敗：無法連線至伺服器。請檢查網路後重試。\n完整原因：連線逾時，沒有收到辨識結果。", 560.0, 420.0),
            ("unbroken", String(repeating: "request_id_", count: 30) + "END", 320.0, 420.0),
            ("scrollable", String(repeating: message + "\n", count: 12), 320.0, 180.0)
        ] {
            let host = NSHostingView(rootView: IndicatorView(snapshot:
                HUDSnapshot(state: .failed(diagnostic), levels: [], elapsed: 0),
                messageMaxWidth: width, messageMaxHeight: height, messagePasteboard: pasteboard))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            precondition(host.frame.width <= width && host.frame.height <= height + 1,
                         "Even long unbroken or multiline diagnostics must fit the available screen")
            saveRender(host, name: name)
            precondition(HUDMessageView.copy(diagnostic, to: pasteboard) && pasteboard.string(forType: .string) == diagnostic,
                         "Scrollable diagnostics must copy all text, including offscreen lines")
        }
        print("PASS: CJK, unbroken diagnostics and bounded scrollable text with complete copying")
        for (name, state) in [
            ("short-error", PipelineState.failed("Microphone access denied")),
            ("copied-notice", .notice("Dictation text copied", requiresAttention: false)),
            ("destination-notice", .notice("Dictation copied. Press ⌘V to paste."))
        ] {
            update(state)
            let panel = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
            try await Task.sleep(for: .milliseconds(30))
            verifyMessageLayout(panel, allowsCopy: state.hudAllowsCopy)
            saveRender(panel.contentView!, name: name)
        }
        print("PASS: single/multiline vertical centering, error-only Copy and notice clipboard preservation")
        update(.failed("Fixture failure"))
        precondition(visible(), "A new recording failure must remain visible")
        update(.idle)
        style = .none
        update(.idle)
        precondition(visible(), "Choosing None must not take away an error still being read (AD-297)")
        style = .classic
        update(.recording)
        update(.notice("Dictation copied", requiresAttention: false))
        update(.idle)
        style = .none
        update(.idle)
        precondition(!visible(), "Choosing None must hide an ordinary result even after the pipeline resets to idle")
        print("PASS: repeated completion, late notices, interrupted fade, cancellation and failure visibility")
    }
}
'''


def run_suite(directory: Path, name: str, sources: dict[str, str], fixture: str,
              arguments: tuple[str, ...] = (), timeout: int = 60) -> None:
    suite = directory / name
    suite.mkdir(parents=True, exist_ok=True)
    paths = []
    for filename, content in {**sources, "Fixture.swift": fixture}.items():
        path = suite / filename
        path.write_text(content)
        paths.append(str(path))
    binary = suite / name
    if not compile_fixture(*paths, binary=binary, cwd=REPO, timeout=60):
        return
    result = subprocess.run([str(binary), *arguments], capture_output=True, text=True, timeout=timeout)
    (suite / "result.txt").write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f"{name} failed with exit {result.returncode}:\n{result.stdout}{result.stderr}")
    print(result.stdout.strip(), flush=True)


# Core files localize through SwiftPM's Bundle.module; compiled alone they read
# the harness's main bundle, which yields the English source.
MODULE_BUNDLE = "import Foundation\nextension Bundle { static let module = Bundle.main }\n"


def disco_intensity(source=source) -> str:
    """AppSettings' Disco intensity default and clamp, as the HUD files use them."""
    settings = source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/AppSettings.swift")
    start = settings.index("    public nonisolated static let defaultDiscoIntensity")
    end = settings.index("    public var hudTimer:", start)
    return "import Foundation\nenum AppSettings {\n" + settings[start:end] + "}\n"


def hud_sources(source=source) -> dict[str, str]:
    """The recording window's production files, compiled without the app."""
    return {
        "IndicatorPanel.swift": source("Sources/App/HUD/IndicatorPanel.swift"),
        "SpatialHUDVisualizer.swift": source("Sources/App/HUD/SpatialHUDVisualizer.swift"),
        "HUDDisco.swift": source("Sources/App/HUD/HUDDisco.swift"),
        "RecordingLimitCountdown.swift": source("Sources/App/HUD/RecordingLimitCountdown.swift"),
        "RecordingCountdownLabel.swift": source("Sources/App/HUD/RecordingCountdownLabel.swift"),
        # The HUD keeps its light physical and aligns messages by their own
        # writing direction (right-to-left readiness).
        "SurfaceShadows.swift": source("Sources/App/Views/SurfaceShadows.swift"),
        "WritingDirection.swift": source("Sources/App/Views/WritingDirection.swift"),
        "HUDTimerOptions.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/HUDTimerOptions.swift"),
        "LiveTextOptions.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/LiveTextOptions.swift"),
        "LiveTextRevealTimeline.swift": source(
            "Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/LiveTextRevealTimeline.swift"),
        "NumberText.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/NumberText.swift"),
        "ModuleBundle.swift": MODULE_BUNDLE,
        # The HUD reads only AppSettings' Disco intensity bounds; take them verbatim.
        "DiscoIntensity.swift": disco_intensity(source),
        "PipelineState.swift": "import Foundation\npublic enum PipelineState" + source(
            "Packages/GlyvoxCore/Sources/GlyvoxCore/Pipeline/DictationPipeline.swift"
        ).split("public enum PipelineState", 1)[1].split("public struct DictationOutcome", 1)[0],
    }


def verify(directory: Path, skip_hud: bool, show_hud: bool = False) -> None:
    run_suite(directory, "hotkey-suspension", {
        "HotkeyService.swift": source("Sources/App/Hotkeys/HotkeyService.swift"),
        "CarbonHotkey.swift": source("Sources/App/Hotkeys/CarbonHotkey.swift"),
        "EventTapHotkey.swift": source("Sources/App/Hotkeys/EventTapHotkey.swift"),
        "AccessibilityPage.swift": source("Sources/App/App/AccessibilityPage.swift"),
        "AccessibilityAccess.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/AccessibilityAccess.swift"),
        "Hotkey.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/Hotkey.swift"),
        "HotkeyPressState.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/HotkeyPressState.swift"),
        "HotkeyTriggerState.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/HotkeyTriggerState.swift"),
        "HotkeyTriggerDelay.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/HotkeyTriggerDelay.swift"),
        "ModuleBundle.swift": MODULE_BUNDLE,
    }, HOTKEY_FIXTURE)
    run_suite(directory, "microphone-selection", {
        "MicrophoneStore.swift": source("Sources/App/App/MicrophoneStore.swift"),
        "Microphone.swift": source("Packages/GlyvoxCore/Sources/GlyvoxCore/Audio/Microphone.swift"),
        "ModuleBundle.swift": MODULE_BUNDLE,
    }, MICROPHONE_FIXTURE)
    if skip_hud:
        print("SKIP: HUD visibility, --skip-hud selected", flush=True)
    else:
        run_suite(directory, "hud-visibility", hud_sources(),
            # Five presets each exercise real five-second deadlines and fades, longer on a busy Mac.
            HUD_FIXTURE, ("--show-hud",) if show_hud else (), timeout=300)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    hud = parser.add_mutually_exclusive_group()
    hud.add_argument("--skip-hud", action="store_true", help="Skip the isolated HUD checks")
    hud.add_argument("--show-hud", action="store_true", help="Show HUD fixtures on-screen for visual verification")
    parser.add_argument("--output", type=Path, help="Keep compiled harnesses and results in this directory")
    args = parser.parse_args()
    if args.output:
        verify(args.output.resolve(), args.skip_hud, args.show_hud)
    else:
        with tempfile.TemporaryDirectory(prefix="glyvox-native-behaviors-") as temporary:
            verify(Path(temporary), args.skip_hud, args.show_hud)


if __name__ == "__main__":
    main()
