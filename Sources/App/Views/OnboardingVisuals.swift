import GlyvoxCore
import AppKit
import SwiftUI

/// A key cap at practice size. Raised at rest; held, it sinks into a well like a pressed
/// soft button, so the user sees the real key go down on screen.
struct OnboardingKeyCap: View {
    let text: String
    var pressed = false
    var size: CGFloat = 56
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        let word = size >= 38 ? OnboardingKeyNames.capWord(text) : nil
        // Like the printing on a Mac keyboard: the symbol, with the key's name beneath it.
        VStack(spacing: size * 0.04) {
            Text(word == nil ? text : OnboardingKeyNames.symbol(text))
                .font(.system(size: text.count > 2 && word == nil ? size * 0.26 : size * (word == nil ? 0.4 : 0.32),
                              weight: .medium, design: .rounded))
            if let word {
                Text(word).font(.system(size: max(9, size * 0.17), weight: .medium, design: .rounded))
                    .foregroundStyle(pressed ? Color.accentColor : .secondary)
            }
        }
        .lineLimit(1)
        // A cap is as wide as its printed name, never truncated to fit a narrow
        // column: "control" must read in full beside its symbol.
        .fixedSize()
        .foregroundStyle(pressed ? Color.accentColor : .primary)
        .padding(.horizontal, size * 0.2)
        .frame(minWidth: size, minHeight: size)
        .background { NeumorphicSurface(shape: shape, inset: pressed, depth: pressed ? size * 0.05 : size * 0.06) }
        .scaleEffect(pressed ? 0.96 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
    }
}

/// Plain names for shortcut keys, so nobody has to know what ⌃ or ⌥ means.
enum OnboardingKeyNames {
    private static let words = ["⌃": "control", "⌥": "option", "⇧": "shift", "⌘": "command", "fn": "fn"]

    /// The small word printed on a modifier cap, or nil for ordinary keys.
    static func capWord(_ cap: String) -> String? {
        let parts = cap.split(separator: " ").map(String.init)
        guard let symbol = parts.last, let word = words[symbol] else { return nil }
        // The side word is localized ("右 option"); the key's own name stays as printed.
        return parts.count > 1 ? Hotkey.displayCap("\(parts[0]) \(word)").lowercased(with: .current) : word
    }

    static func symbol(_ cap: String) -> String {
        let symbol = cap.split(separator: " ").last.map(String.init) ?? cap
        return symbol == "fn" ? "🌐︎" : symbol
    }

    /// "Control and Option", "Option and Space", "Right Option". Key names stay as printed
    /// on Mac keyboards; only the joining words are localized.
    static func spoken(_ hotkey: Hotkey) -> String {
        let names = hotkey.keyCaps.map { cap in capWord(cap).map { $0.capitalized(with: .current) } ?? cap }
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        let head = names.dropLast().joined(separator: String(localized: "KeyNameSeparator", defaultValue: ", ",
                                                              comment: "Between key names in a list of three or more"))
        return String(localized: "\(head) and \(last)", comment: "Key names, e.g. Control and Option")
    }
}

/// The shortcut as practice key caps. Lit caps follow the keys actually held.
struct OnboardingKeyCaps: View {
    let hotkey: Hotkey
    var lit: Set<Int> = []
    var size: CGFloat = 56
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        // Modifiers precede the key as printed on the keyboard, in every language.
        HStack(spacing: size * 0.22) {
            ForEach(Array(hotkey.keyCaps.enumerated()), id: \.offset) { index, cap in
                OnboardingKeyCap(text: cap, pressed: lit.contains(index), size: size)
                    .environment(\.layoutDirection, layoutDirection)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Shortcut \(OnboardingKeyNames.spoken(hotkey))")
        .accessibilityValue(lit.isEmpty ? Text("Not pressed") : lit.count == hotkey.keyCaps.count ? Text("Pressed") : Text("Partly pressed"))
        .accessibilityAddTraits(.isImage)
    }
}

/// One simulated dictation, with the same key caps as rehearsal. Keep the final
/// sentence visible after the demonstration and when motion is reduced.
struct OnboardingWelcomeDemo: View {
    let hotkey: Hotkey
    let behavior: HotkeyBehavior
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()
    @State private var finished = false
    private let sentence = String(localized: "Running late. See you at ten!")

    var body: some View {
        let still = reduceMotion || RenderMode.isActive || finished
        Group {
            if still {
                demo(at: 5)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    demo(at: max(0, context.date.timeIntervalSince(started)))
                }
            }
        }
        .task(id: reduceMotion) {
            guard !still else { return }
            started = Date()
            do { try await Task.sleep(for: .seconds(4.6)) } catch { return }
            finished = true
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ShortcutCopy.welcomeDescription(behavior, keyNames: OnboardingKeyNames.spoken(hotkey)))
        .accessibilityAddTraits(.isImage)
    }

    private func demo(at t: TimeInterval) -> some View {
        let held = behavior == .hold ? (0.4..<3.2).contains(t)
            : (0.4..<0.7).contains(t) || (3.0..<3.3).contains(t)
        let count = Int(min(1, max(0, (t - 3.3) / 1.2)) * Double(sentence.count))
        return VStack(spacing: 26) {
            OnboardingKeyCaps(hotkey: hotkey, lit: held ? Set(hotkey.keyCaps.indices) : [], size: 48)
            HStack(spacing: 5) {
                ForEach(0..<33, id: \.self) { index in
                    OnboardingBar(height: barHeight(index, time: t))
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .frame(width: 350, height: 92)
            .background { NeumorphicSurface(shape: Capsule(), inset: true, depth: 3) }
            HStack(spacing: 3) {
                Text(verbatim: String(sentence.prefix(count))).appFont(.emphasis, weight: .medium)
                Capsule().fill(Color.accentColor).frame(width: 2, height: 20)
            }
            .frame(minHeight: 26)
        }
    }

    private func barHeight(_ index: Int, time: Double) -> CGFloat {
        let x = Double(index) - 16
        let envelope = pow(cos(x * .pi / 34), 1.5)
        let phase = min(3.2, max(0.7, time)) * 6
        let wave = abs(sin(x * 0.51 + phase) * cos(x * 0.13 - phase * 0.4))
        return 6 + envelope * (12 + 42 * wave)
    }
}

private struct OnboardingBar: View {
    @Environment(\.usesFlatSurfaces) private var flat
    let height: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        Capsule()
            .fill(flat ? FlatPalette(scheme).ink : Color(white: dark ? 0.54 : 0.53))
            .frame(width: 4, height: height)
            .background {
                SurfaceShadows(shape: Capsule(), shadows: [
                    .init(color: .black.opacity(dark ? 0.5 : 0.22), radius: 1, x: 0.6, y: 0.8),
                    .init(color: .white.opacity(dark ? 0.08 : 0.9), radius: 1, x: -0.5, y: -0.6),
                ])
            }
    }
}

/// Live input level as recent history in Home's well: you see your own voice move it.
struct OnboardingVoiceWell: View {
    let level: Float
    private static let count = 40
    // Renders show a representative phrase; live use starts silent.
    @State private var samples: [Float] = RenderMode.isActive
        ? (0..<count).map { Float(0.15 + 0.6 * abs(sin(Double($0) * 0.55) * cos(Double($0) * 0.17))) }
        : Array(repeating: 0, count: count)

    var body: some View {
        HStack(spacing: 0) {
            ForEach(samples.indices, id: \.self) { index in
                OnboardingBar(height: 5 + 30 * CGFloat(min(1, max(0, samples[index]))))
                    .frame(maxWidth: .infinity)
            }
        }
        // The newest level enters at the right in every language, like the recording window.
        .environment(\.layoutDirection, .leftToRight)
        .padding(.horizontal, 14)
        .frame(height: 48)
        .frame(maxWidth: .infinity)
        .background { NeumorphicSurface(shape: RoundedRectangle(cornerRadius: 14, style: .continuous), inset: true, depth: 2.2) }
        .onChange(of: level) { _, value in
            samples.removeFirst()
            samples.append(value.isFinite ? value : 0)
        }
        .levelMeterAccessibility(String(localized: "Microphone level"), level: level)
    }
}
