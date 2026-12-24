import SwiftUI

/// One large microphone key over a row of space, delete and return. The keys
/// use the app's raised material; the globe key appears when iOS asks for it.
struct KeyboardView: View {
    let model: KeyboardModel
    let showsGlobe: Bool

    var body: some View {
        VStack(spacing: 10) {
            status
                .frame(maxWidth: .infinity, minHeight: 20)
            HStack(spacing: 8) {
                Button {
                    let before = model.mode
                    model.microphoneTapped()
                    // Pressed while dimmed, and nothing changed: say again what to do.
                    if model.mode == before { announce(model.nextStep) }
                } label: {
                    HStack(spacing: 10) {
                        microphoneSymbol
                            .font(.system(size: 22, weight: .semibold))
                        Text(microphoneLabel)
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                }
                .buttonStyle(KeyStyle(sunk: isRecording, dimmed: model.nextStep != nil, radius: 16))
                .disabled(model.mode == .processing)
                .accessibilityLabel(Text(microphoneLabel))
                .accessibilityHint(Text(verbatim: model.nextStep ?? ""))
                if model.canRetry {
                    Button { model.retryTapped() } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 20, weight: .semibold))
                            Text("Retry")
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 6)
                        }
                        .frame(minWidth: 92, minHeight: 64)
                    }
                    .buttonStyle(KeyStyle(radius: 16))
                    .accessibilityLabel(Text("Retry"))
                }
            }
            HStack(spacing: 8) {
                if showsGlobe {
                    Button { model.nextKeyboard() } label: {
                        Image(systemName: "globe").frame(width: 44, height: 44)
                    }
                    .buttonStyle(KeyStyle())
                    .accessibilityLabel(Text("Next Keyboard"))
                }
                Button { model.insertSpace() } label: {
                    Text("space").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(KeyStyle())
                .accessibilityLabel(Text("Space"))
                RepeatingKey(action: model.deleteBackward) {
                    Image(systemName: "delete.backward").frame(width: 56, height: 44)
                }
                .accessibilityLabel(Text("Delete"))
                Button { model.insertReturn() } label: {
                    Image(systemName: "return").frame(width: 56, height: 44)
                }
                .buttonStyle(KeyStyle())
                .accessibilityLabel(Text("Return"))
            }
        }
        // Like the system's own keyboard, it cannot grow without covering the text being written.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .foregroundStyle(.primary)
        .onChange(of: model.mode) { _, mode in
            switch mode {
            // Only a recording that stopped by itself has something to say while it is processed.
            case .processing: announce(model.message)
            // The microphone key was just dimmed.
            case .needsSession, .needsFullAccess: announce(mode == .needsSession ? model.message : nil, model.nextStep)
            case .ready, .recording: break
            }
        }
    }

    private func announce(_ sentences: String?...) {
        let present = sentences.compactMap(\.self)
        if !present.isEmpty { AccessibilityNotification.Announcement(present.joined(separator: " ")).post() }
    }

    private var isRecording: Bool {
        if case .recording = model.mode { return true }
        return false
    }

    @ViewBuilder private var microphoneSymbol: some View {
        switch model.mode {
        case .recording: Image(systemName: "stop.fill").foregroundStyle(Color.accentColor)
        case .processing: ProgressView()
        default: Image(systemName: "mic.fill")
        }
    }

    private var microphoneLabel: LocalizedStringKey {
        switch model.mode {
        case .recording: "Tap to Finish"
        case .processing: "Writing…"
        case .ready: "Tap to Dictate"
        case .needsSession, .needsFullAccess: "Dictate"
        }
    }

    @ViewBuilder private var status: some View {
        Group {
            switch model.mode {
            case .needsFullAccess, .needsSession:
                VStack(spacing: 2) {
                    if model.mode == .needsSession, let message = model.message { Text(message) }
                    // The only way on while the microphone key is dimmed.
                    if let step = model.nextStep { Text(step).foregroundStyle(.primary) }
                }
                .accessibilityElement(children: .combine)
            case .recording(let since, let limit):
                if let since {
                    HStack(spacing: 6) {
                        Text("Listening")
                        RecordingTimeLabel(started: since, limit: limit)
                    }
                } else {
                    Text("Listening")
                }
            case .processing:
                if let message = model.message {
                    Text(message)
                } else {
                    Text("Turning your voice into text…")
                }
            case .ready:
                // A message about the latest dictation comes before the one still waiting.
                if let message = model.message {
                    Text(message)
                } else if model.canRetry {
                    VStack(spacing: 2) {
                        Text("Not transcribed. Tap Retry, or see why in Glyvox.")
                            .foregroundStyle(.primary)
                        Text("If the next one fails too, it replaces this one.")
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Text("Ready")
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        // Why a recording stopped takes up to three lines while its text is made. Afterwards one
        // short sentence says it, below what became of the text, so only that can be cut off.
        .lineLimit(4)
    }
}

/// A raised key that sinks while pressed, or stays sunk while it is active. A dimmed key lies
/// flat until the step above it is done; pressing it only looks again.
private struct KeyStyle: ButtonStyle {
    var sunk = false
    var dimmed = false
    var radius: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        KeyFace(pressed: sunk || configuration.isPressed, dimmed: dimmed && !configuration.isPressed, radius: radius) { configuration.label }
    }
}

private struct KeyFace<Label: View>: View {
    let pressed: Bool
    var dimmed = false
    let radius: CGFloat
    @ViewBuilder var label: Label
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        label
            .opacity(dimmed ? 0.4 : 1)
            .background {
                if dimmed {
                    shape.fill(Color(white: dark ? 0.2 : 0.9))
                } else if pressed {
                    shape.fill(Color(white: dark ? 0.15 : 0.84)
                        .shadow(.inner(color: .black.opacity(dark ? 0.6 : 0.25), radius: 3, x: 1.5, y: 2))
                        .shadow(.inner(color: .white.opacity(dark ? 0.08 : 0.9), radius: 3, x: -1.5, y: -2)))
                } else {
                    shape.fill(Color(white: dark ? 0.27 : 0.97))
                        .background {
                            SurfaceShadows(shape: shape, shadows: [
                                .init(color: .black.opacity(dark ? 0.55 : 0.22), radius: 2.5, x: 1.5, y: 2),
                                .init(color: .white.opacity(dark ? 0.06 : 0.9), radius: 2.5, x: -1, y: -1.5),
                            ])
                        }
                }
            }
            .contentShape(shape)
    }
}

/// Delete repeats while held, like the system keyboard.
private struct RepeatingKey<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: Label
    @State private var pressing = false
    @State private var repeater: Task<Void, Never>?

    var body: some View {
        KeyFace(pressed: pressing, radius: 10) { label }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressing else { return }
                    pressing = true
                    action()
                    repeater = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        while !Task.isCancelled {
                            action()
                            try? await Task.sleep(for: .milliseconds(90))
                        }
                    }
                }
                .onEnded { _ in
                    pressing = false
                    repeater?.cancel()
                })
    }
}
