import SwiftUI

/// One large microphone key over a row of punctuation, space, delete and return; `123` puts digits
/// and more punctuation in its place, at the same height. During a recording Cancel takes the place
/// of `123`, the comma and the period. The keys use the app's raised material;
/// the globe key appears when iOS asks for it.
struct KeyboardView: View {
    let model: KeyboardModel
    let showsGlobe: Bool
    @AccessibilityFocusState private var microphoneFocused: Bool

    private var showsNumbers: Bool { model.page == .numbers }

    var body: some View {
        VStack(spacing: 0) {
            // Always laid out, so the keyboard keeps its height on both pages.
            microphonePage
                .padding(.bottom, 10)
                .opacity(showsNumbers ? 0 : 1)
                .allowsHitTesting(!showsNumbers)
                .accessibilityHidden(true, isEnabled: showsNumbers)
                .overlay {
                    if showsNumbers { numberRows.padding(.bottom, NumberKeys.rowGap) }
                }
            // On a narrow, zoomed screen the comma and period give way to the space key.
            ViewThatFits(in: .horizontal) {
                bottomRow(quickMarks: true)
                bottomRow(quickMarks: false)
            }
        }
        // Like the system's own keyboard, it cannot grow without covering the text being written.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .foregroundStyle(.primary)
        .onChange(of: model.asksToCancel) { _, asks in
            if asks { announce(String(localized: "Tap again to discard the recording")) }
        }
        .onChange(of: model.mode) { old, mode in
            switch mode {
            // Straight from a recording: it was discarded, and its key is gone.
            case .ready where old.isRecording:
                microphoneFocused = true
                if let message = model.message {
                    // Said even though the focus moves at the same time.
                    var said = AttributedString(message)
                    said.accessibilitySpeechAnnouncementPriority = .high
                    AccessibilityNotification.Announcement(said).post()
                }
            // Only a recording that stopped by itself has something to say while it is processed.
            case .processing: announce(model.message)
            // The microphone key was just dimmed.
            case .needsSession, .needsFullAccess: announce(mode == .needsSession ? model.message : nil, model.nextStep)
            case .ready, .recording: break
            }
        }
    }

    private var microphonePage: some View {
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
                .buttonStyle(KeyStyle(sunk: model.mode.isRecording, dimmed: model.nextStep != nil, radius: 16))
                .disabled(model.mode == .processing)
                .accessibilityLabel(Text(microphoneLabel))
                .accessibilityHint(Text(verbatim: model.nextStep ?? ""))
                .accessibilityFocused($microphoneFocused)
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
        }
    }

    /// Two rows that share the microphone page's height, whatever its status needs.
    private var numberRows: some View {
        VStack(spacing: NumberKeys.rowGap) {
            HStack(spacing: NumberKeys.gap) {
                ForEach(KeyboardMarks.digits, id: \.self) { digit in
                    numberKey(digit).accessibilityLabel(Text(verbatim: digit))
                }
            }
            HStack(spacing: NumberKeys.gap) {
                Button { model.moreMarksTapped() } label: {
                    Text(verbatim: "#+=")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, 4)
                        .frame(width: 44)
                        .frame(maxHeight: .infinity)
                }
                .buttonStyle(KeyStyle(reach: NumberKeys.gap / 2))
                .accessibilityLabel(Text("More Punctuation"))
                .accessibilityValue(Text("Row \(model.markRowIndex + 1) of \(model.markRows.count)"))
                ForEach(model.markRow.marks, id: \.self) { mark in
                    numberKey(mark).accessibilityLabel(Text(verbatim: KeyboardMarks.name(of: mark)))
                }
                .typesettingLanguage(Locale.Language(identifier: model.markRow.language))
            }
        }
    }

    private func numberKey(_ text: String) -> some View {
        Button { model.insert(text) } label: {
            KeyText(text).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(KeyStyle(reach: NumberKeys.gap / 2))
        .accessibilityAddTraits(.isKeyboardKey)
    }

    /// The same keys in the same places on both pages: beside the digits, a smaller microphone
    /// takes the place of the comma and period.
    private func bottomRow(quickMarks: Bool) -> some View {
        let gap: CGFloat = 6
        return HStack(spacing: gap) {
            if showsGlobe {
                Button { model.nextKeyboard() } label: {
                    Image(systemName: "globe").frame(width: 44, height: 44)
                }
                .buttonStyle(KeyStyle(reach: gap / 2))
                .accessibilityLabel(Text("Next Keyboard"))
            }
            if model.mode.isRecording {
                cancelKey(width: quickMarks ? 136 : 88, reach: gap / 2)
            } else {
                numbersAndMarks(quickMarks: quickMarks, gap: gap)
            }
            Button { model.insertSpace() } label: {
                ViewThatFits(in: .horizontal) {
                    Text("space").lineLimit(1).padding(.horizontal, 4)
                    Image(systemName: "space")
                }
                // The width below which the comma and period leave.
                .frame(minWidth: quickMarks ? 56 : 40, idealWidth: 56, maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            }
            .buttonStyle(KeyStyle(reach: gap / 2))
            .accessibilityLabel(Text("Space"))
            .accessibilityAddTraits(.isKeyboardKey)
            RepeatingKey(action: model.deleteBackward) {
                Image(systemName: "delete.backward").frame(width: 48, height: 44)
            }
            .accessibilityLabel(Text("Delete"))
            .accessibilityAddTraits(.isKeyboardKey)
            Button { model.insertReturn() } label: {
                Image(systemName: "return").frame(width: 48, height: 44)
            }
            .buttonStyle(KeyStyle(reach: gap / 2))
            .accessibilityLabel(Text("Return"))
            .accessibilityAddTraits(.isKeyboardKey)
        }
    }

    /// As wide as the keys it replaces, or as a word needs where the comma and period have left.
    /// Not a keyboard key for VoiceOver: touch typing would press it when the finger lifts.
    private func cancelKey(width: CGFloat, reach: CGFloat) -> some View {
        Button { model.cancelTapped() } label: {
            Text(model.asksToCancel ? LocalizedStringKey("Tap Again") : LocalizedStringKey("Cancel"))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 4)
                .frame(width: width, height: 44)
        }
        .buttonStyle(KeyStyle(sunk: model.asksToCancel, reach: reach))
        .accessibilityLabel(Text("Cancel Recording"))
        .accessibilityHint(model.asksToCancel ? Text("Tap again to discard the recording") : Text(verbatim: ""))
    }

    @ViewBuilder private func numbersAndMarks(quickMarks: Bool, gap: CGFloat) -> some View {
        Button { model.numbersTapped() } label: {
            Text(verbatim: "123")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 4)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(KeyStyle(sunk: showsNumbers, dimmed: !model.canShowNumbers, reach: gap / 2))
        // Read as a switch, with the system's own words for on and off.
        .accessibilityRepresentation {
            Toggle(isOn: Binding(get: { showsNumbers }, set: { _ in model.numbersTapped() })) {
                Text("Numbers and Punctuation")
            }
        }
        .disabled(!model.canShowNumbers)
        if showsNumbers {
            numbersMicrophone(width: quickMarks ? 80 + gap : 44, reach: gap / 2)
        } else if quickMarks {
            ForEach(model.quickMarks, id: \.self) { mark in
                Button { model.insert(mark) } label: {
                    KeyText(mark).frame(width: 40, height: 44)
                }
                .buttonStyle(KeyStyle(reach: gap / 2))
                .accessibilityLabel(Text(verbatim: KeyboardMarks.name(of: mark)))
                .accessibilityAddTraits(.isKeyboardKey)
            }
            .typesettingLanguage(Locale.Language(identifier: model.markRows[0].language))
        }
    }

    private func numbersMicrophone(width: CGFloat, reach: CGFloat) -> some View {
        Button {
            model.numbersMicrophoneTapped()
            // This key is gone now; the large one ends the recording it started.
            Task { @MainActor in microphoneFocused = true }
        } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: width, height: 44)
        }
        .buttonStyle(KeyStyle(dimmed: model.nextStep != nil, reach: reach))
        .accessibilityLabel(Text(model.canRetry ? "Dictate" : microphoneLabel))
        .accessibilityHint(Text(verbatim: model.nextStep ?? ""))
    }

    private func announce(_ sentences: String?...) {
        let present = sentences.compactMap(\.self)
        if !present.isEmpty { AccessibilityNotification.Announcement(present.joined(separator: " ")).post() }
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

/// The digits and marks: as narrow as the system keyboard's, so the gaps take touches too.
private enum NumberKeys {
    static let gap: CGFloat = 5
    static let rowGap: CGFloat = 8
}

/// The characters a key types, shrunk rather than cut when a pair of them is wider than the key.
private struct KeyText: View {
    let text: String
    init(_ text: String) { self.text = text }
    private var isPair: Bool { text.count > 1 }

    var body: some View {
        Text(verbatim: text)
            .font(.title3)
            .lineLimit(1)
            // The Chinese dash is two characters without any space of their own: it needs more room to stay off
            // the edges, and at the largest size on a narrow iPhone less than a third of its width is left.
            .minimumScaleFactor(isPair ? 0.2 : 0.5)
            .padding(.horizontal, isPair ? 3 : 1)
    }
}

/// A raised key that sinks while pressed, or stays sunk while it is active. A dimmed key lies
/// flat until the step above it is done; pressing it only looks again.
private struct KeyStyle: ButtonStyle {
    var sunk = false
    var dimmed = false
    var radius: CGFloat = 10
    var reach: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        KeyFace(pressed: sunk || configuration.isPressed, dimmed: dimmed && !configuration.isPressed, radius: radius, reach: reach) { configuration.label }
    }
}

private struct KeyFace<Label: View>: View {
    let pressed: Bool
    var dimmed = false
    let radius: CGFloat
    /// How far beyond its edges the key takes touches: half the gap to its neighbours.
    var reach: CGFloat = 0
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
            .contentShape(Rectangle().inset(by: -reach))
    }
}

/// Delete repeats while held, like the system keyboard.
private struct RepeatingKey<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: Label
    @State private var pressing = false
    @State private var repeater: Task<Void, Never>?

    var body: some View {
        KeyFace(pressed: pressing, radius: 10, reach: 3) { label }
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
