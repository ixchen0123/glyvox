#!/usr/bin/env python3
"""Measure what the recording window costs while it moves, without showing it.

Compiles the production recording window alone, optimized like a release, and drives its
real controller with a fake pipeline and a fixed voice at the recorder's own rate. Nothing
is recorded, no app data is read, and the window stays transparent, click-through and
unfocused. What macOS spends putting the window on the screen is not included.

  measure-hud.py                    the sources of this checkout
  measure-hud.py --ref main         the sources of a commit
  measure-hud.py --compare main     draw the same moments with both sources and compare every pixel
"""

from __future__ import annotations

import argparse
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile

from standalone_sources import compile_fixture

REPO = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("behaviors", REPO / "scripts/verify-native-behaviors.py")
behaviors = importlib.util.module_from_spec(spec)
spec.loader.exec_module(behaviors)

FIXTURE = r'''
import AppKit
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
    var levelHistory: [Float] = []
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

enum RenderMode { static let isActive = false }

/// Phrases and syllables, like the previews in Settings.
func voice(at time: Double) -> Float {
    let phrase = pow(0.5 + 0.5 * sin(time * 2.8), 2)
    return Float(0.04 + 0.62 * phrase * (0.25 + 0.75 * pow(0.5 + 0.5 * sin(time * 17.3), 2)))
}

@main struct HUDCost {
    /// The recorder delivers 4,096 frames at a time.
    static let levelInterval = 4096.0 / 48_000

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        if CommandLine.arguments[1] == "frames" {
            drawFrames(to: URL(fileURLWithPath: CommandLine.arguments[2]))
            exit(0)
        }
        Task { @MainActor in
            await measure(seconds: Double(CommandLine.arguments[2])!, only: CommandLine.arguments.dropFirst(3).first)
            exit(0)
        }
        app.run()
    }

    /// Every window stays transparent, whatever alpha the controller asks for.
    @MainActor static func hideWindows() {
        let setter = #selector(setter: NSWindow.alphaValue)
        let method = class_getInstanceMethod(NSWindow.self, setter)!
        typealias SetAlpha = @convention(c) (NSWindow, Selector, CGFloat) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: SetAlpha.self)
        let hidden: @convention(block) (NSWindow, CGFloat) -> Void = { window, _ in original(window, setter, 0) }
        method_setImplementation(method, imp_implementationWithBlock(hidden))
    }

    @MainActor static func measure(seconds: Double, only: String?) async {
        hideWindows()
        var style = HUDStyle.classic
        var flat = true
        var disco = false
        var timer = HUDTimerOptions()
        var liveText = LiveTextOptions()
        let pipeline = DictationPipeline()
        let controller = IndicatorPanelController(pipeline: pipeline, style: { style }, flatSurfaces: { flat },
            disco: { disco }, timer: { timer }, liveText: { liveText },
            messagePasteboard: .withUniqueName(), reduceMotion: { false }, announce: { _, _ in })
        let words = "The recording window shows the newest words while someone is still speaking into the microphone".split(separator: " ")
        let voiceTimer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        let started = Date()
        voiceTimer.schedule(deadline: .now(), repeating: levelInterval, leeway: .milliseconds(2))
        voiceTimer.setEventHandler {
            let level = voice(at: Date().timeIntervalSince(started))
            Task { @MainActor in
                guard pipeline.isRecording else { return }
                pipeline.levelHistory.append(level)
                if pipeline.levelHistory.count > DictationPipeline.levelHistoryLength { pipeline.levelHistory.removeFirst() }
            }
        }
        voiceTimer.resume()

        var ticks = mach_timebase_info()
        mach_timebase_info(&ticks)
        /// Processor time moves with the core and its clock; instructions and energy compare
        /// two versions even while other work runs.
        func used() -> (cpu: Double, instructions: Double, energy: Double) {
            var usage = rusage_info_v6()
            withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
            }
            return (Double(usage.ri_user_time + usage.ri_system_time) * Double(ticks.numer) / Double(ticks.denom) / 1e9,
                    Double(usage.ri_instructions) / 1e6, Double(usage.ri_energy_nj) / 1e6)
        }
        func report(_ name: String) async {
            let before = used(), start = Date()
            try? await Task.sleep(for: .seconds(seconds))
            let after = used(), spent = Date().timeIntervalSince(start)
            func rate(_ value: Double) -> String { String(format: "%.2f", value / spent) }
            let visible = NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
            print("{\"state\": \"\(name)\", \"cpuPercent\": \(rate(100 * (after.cpu - before.cpu))), "
                + "\"millionInstructionsPerSecond\": \(rate(after.instructions - before.instructions)), "
                + "\"milliwatts\": \(rate(after.energy - before.energy)), \"drawn\": \(visible)}")
            fflush(stdout)
        }
        func run(_ name: String, _ state: PipelineState = .recording, text: Bool = false) async {
            if let only, !name.contains(only) { return }
            pipeline.previewEnabledForRecording = text
            pipeline.previewText = ""
            pipeline.recordingStartedAt = Date()
            pipeline.state = .recording
            controller.update(for: .recording)
            for panel in NSApp.windows { panel.ignoresMouseEvents = true }
            if state != .recording {
                pipeline.state = state
                controller.update(for: state)
            }
            let speaking = Task { @MainActor in
                guard text else { return }
                for count in 0... {
                    if Task.isCancelled { return }
                    pipeline.previewText = (0...count).map { String(words[$0 % words.count]) }.joined(separator: " ")
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }
            try? await Task.sleep(for: .seconds(1))
            await report(name)
            speaking.cancel()
            pipeline.state = .idle
            controller.update(for: .idle)
            try? await Task.sleep(for: .seconds(0.7))
        }

        for next in HUDStyle.allCases {
            style = next
            for colors in next == .none ? [false] : [false, true] {
                disco = colors
                await run("recording, \(next.rawValue)\(colors ? ", Disco" : "")")
            }
        }
        disco = false
        for next in HUDStyle.visibleStyles {
            style = next
            await run("processing, \(next.rawValue)", .transcribing)
        }
        style = .classic
        flat = false
        await run("recording, classic, Neumorphism")
        flat = true
        timer.isEnabled = true
        await run("recording, classic, timer")
        timer.isEnabled = false
        for reveal in LiveTextOptions.Reveal.allCases {
            liveText.reveal = reveal
            await run("recording, classic, live text \(reveal.rawValue)", text: true)
        }
        // Settings > Appearance shows all five at once after Show All.
        for colors in [false, true] {
            let name = "Settings previews\(colors ? ", Disco" : "")"
            if let only, !name.contains(only) { continue }
            let tiles = HStack {
                ForEach(HUDStyle.visibleStyles, id: \.self) { style in
                    HUDPreview(style: style, discoEnabled: colors).frame(width: HUDPreview.size.width, height: HUDPreview.size.height)
                }
            }
            .environment(\.appearsActive, true).environment(\.scenePhase, .active).environment(\.usesFlatSurfaces, true)
            let window = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 620, height: 80),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.ignoresMouseEvents = true
            window.contentView = NSHostingView(rootView: tiles)
            window.alphaValue = 0
            window.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(1))
            await report(name)
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    /// The same moments drawn off screen, so two versions can be compared byte by byte.
    @MainActor static func drawFrames(to folder: URL) {
        for style in HUDStyle.visibleStyles {
            for flat in [true, false] {
                for disco in [false, true] {
                    for (state, levelTimes) in [(PipelineState.recording, [0.0, 0.4, 0.9, 1.3, 2.05]), (.transcribing, [0.6, 1.7])] {
                        for time in levelTimes {
                            for (size, scale) in [("window", 1.0), ("window", 2.0), ("preview", 1.0), ("preview", 2.0)] {
                                let levels = (0..<22).map { voice(at: time - Double(21 - $0) * 0.055) }
                                let energy = SpatialHUDMotion.energy(levels: levels, recording: state == .recording)
                                var color = HUDDiscoMotion()
                                for step in 0..<40 { color.advance(to: Double(step) / 60, target: energy) }
                                let snapshot = HUDSnapshot(state: state, levels: levels, elapsed: 4.2, visualizerTime: time * 3 + 0.65,
                                                           visualizerDisco: color.frame)
                                for contrast in size == "window" && scale == 2 ? [ColorSchemeContrast.standard, .increased] : [.standard] {
                                    let view = Group {
                                        if size == "preview" { HUDPreview(style: style, discoEnabled: disco, frozenTime: time)
                                            .frame(width: HUDPreview.size.width, height: HUDPreview.size.height) }
                                        else { IndicatorView(snapshot: snapshot, style: style, discoEnabled: disco) }
                                    }
                                        .environment(\.usesFlatSurfaces, flat).environment(\.displayScale, scale)
                                        .environment(\._colorSchemeContrast, contrast)
                                    let renderer = ImageRenderer(content: view)
                                    renderer.scale = scale
                                    let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
                                    let name = "\(style.rawValue)-\(flat ? "flat" : "neumorphism")-\(disco ? "disco" : "plain")-\(state)-\(time)-\(size)-\(scale)-\(contrast == .increased ? "contrast" : "standard")"
                                    try! image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
                                    try! Data(bytes: image.bitmapData!, count: image.bytesPerRow * image.pixelsHigh)
                                        .write(to: folder.appendingPathComponent(name + ".raw"))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
'''


def build(folder: Path, ref: str | None, optimized: bool) -> Path:
    def read(relative: str) -> str:
        if ref is None:
            return behaviors.source(relative)
        text = subprocess.run(["git", "show", f"{ref}:{relative}"], cwd=REPO, check=True, capture_output=True, text=True).stdout
        return text.replace("import GlyvoxCore\n", "")

    folder.mkdir()
    paths = []
    page = read("Sources/App/Views/ConfigurationPage.swift")
    preview = "import SwiftUI\n" + "".join(page[page.index(start):page.index(end)] for start, end in (
        ("struct PreviewVisibility", "/// Observe each tile"), ("struct HUDPreview", "private struct ExperimentalSettings")))
    for name, text in {**behaviors.hud_sources(read), "HUDPreview.swift": preview, "Fixture.swift": FIXTURE}.items():
        (folder / name).write_text(text)
        paths.append(folder / name)
    flags = ["-O", "-whole-module-optimization"] if optimized else ["-Onone"]
    compile_fixture("-suppress-warnings", *flags, *paths, binary=folder / "hud", cwd=REPO)
    return folder / "hud"


def compare(folder: Path, ref: str) -> None:
    for name, source in (("before", ref), ("after", None)):
        (folder / f"{name}-frames").mkdir()
        subprocess.run([build(folder / name, source, True), "frames", folder / f"{name}-frames"], check=True)
    frames = sorted((folder / "before-frames").glob("*.raw"))
    changed, largest = [], 0
    for frame in frames:
        before, after = frame.read_bytes(), (folder / "after-frames" / frame.name).read_bytes()
        if before != after:
            difference = max((abs(a - b) for a, b in zip(before, after)), default=255) if len(before) == len(after) else 255
            changed.append((difference, sum(a != b for a, b in zip(before, after)), frame.stem))
            largest = max(largest, difference)
    print(f"{len(frames)} frames, {len(changed)} differ, largest difference {largest} of 255")
    for difference, count, name in sorted(changed, reverse=True)[:12]:
        print(f"  {difference:>3} in {count} values: {name}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ref", help="Measure the sources of this commit instead of the checkout")
    parser.add_argument("--compare", metavar="REF", help="Compare drawn pixels with this commit instead of measuring")
    parser.add_argument("--only", help="Measure only the states whose name contains this")
    parser.add_argument("--unoptimized", action="store_true", help="Compile like a Debug build")
    parser.add_argument("--seconds", type=float, default=4)
    parser.add_argument("--folder", type=Path, help="Keep the build and frames in this new folder")
    parser.add_argument("--output", type=Path, help="Save the measurements as JSON")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="glyvox-hud-") as temporary:
        folder = options.folder or Path(temporary) / "work"
        folder.mkdir()
        if options.compare:
            return compare(folder, options.compare)
        binary = build(folder / "build", options.ref, not options.unoptimized)
        if not binary.exists():  # GLYVOX_TYPECHECK_ONLY
            return
        run = subprocess.Popen([binary, "measure", str(options.seconds), *([options.only] if options.only else [])],
                               stdout=subprocess.PIPE, text=True)
        results = []
        try:
            for line in run.stdout:
                results.append(json.loads(line))
                print(f"{results[-1]['state']:<44}{results[-1]['cpuPercent']:>7.2f}%"
                      f"{results[-1]['millionInstructionsPerSecond']:>9.1f} M/s{results[-1]['milliwatts']:>8.1f} mW"
                      + ("" if results[-1]["drawn"] or results[-1]["state"].endswith("none") else "  not drawn"), flush=True)
        finally:
            run.terminate()
            run.wait()
        if options.output:
            options.output.write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
