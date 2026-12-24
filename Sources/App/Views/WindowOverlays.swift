import AppKit
import AVFoundation
import GlyvoxCore
import SwiftUI

enum WindowOverlay: Hashable {
    case microphone
}

/// The picker and setup share a preview lifetime, independent of dictation's recorder.
struct MicrophonePreviewLifecycle: ViewModifier {
    let previews: MicrophoneLevelPreviews
    let selectedOnly: Bool
    let enabled: Bool
    var usesFixture = false
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var scene
    @Environment(\.appearsActive) private var windowActive
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                visible = true
                container.microphones.refresh()
                container.permissions.refresh()
                synchronize()
            }
            .onDisappear {
                visible = false
                previews.stop()
            }
            .onChange(of: scene) { _, _ in synchronize() }
            .onChange(of: windowActive) { _, _ in synchronize() }
            .onChange(of: enabled) { _, _ in synchronize() }
            .onChange(of: container.pipeline.isBusy) { _, _ in synchronize() }
            .onChange(of: container.timesReturned) { _, _ in synchronize() }
            .onChange(of: container.permissions.microphone) { _, _ in synchronize() }
            .onChange(of: container.settings.microphone) { _, _ in synchronize() }
            .onChange(of: container.microphones.devices) { _, _ in synchronize() }
            .onChange(of: container.microphones.systemDefaultID) { _, _ in synchronize() }
    }

    private func synchronize() {
        Self.update(previews, in: container, selectedOnly: selectedOnly, visible: visible && enabled,
                    scene: usesFixture ? .active : scene, windowActive: usesFixture || windowActive)
    }

    static func update(_ previews: MicrophoneLevelPreviews, in container: AppContainer, selectedOnly: Bool,
                       visible: Bool, scene: ScenePhase, windowActive: Bool) {
        guard visible, scene == .active, windowActive, !container.pipeline.isBusy, !container.pipeline.hasPersonLeft(),
              container.permissions.microphone == .authorized else {
            previews.stop()
            return
        }
        container.openLevelPreviews = previews
        let selection = container.settings.microphone
        let devices = container.microphones.devices
        let defaultID = container.microphones.systemDefaultID
        let targets = selectedOnly ? (container.microphones.selected(selection).map { [$0] } ?? []) : devices
        previews.synchronize(devices: targets, selection: selection, systemDefaultID: defaultID)
    }
}

struct MicrophoneSelectionOverlay: View {
    /// Wide enough for common device names (up to about 175 pt) beside the ten-cell meter;
    /// it grows with the text size.
    static let width: CGFloat = 336

    @Environment(AppContainer.self) private var container
    @Environment(\.textScale) private var textScale
    @State private var previews: MicrophoneLevelPreviews
    private let usesFixture: Bool
    let onClose: () -> Void
    var renderLevel: Float? = nil

    @MainActor init(onClose: @escaping () -> Void, renderLevel: Float? = nil,
                    previews: MicrophoneLevelPreviews? = nil) {
        self.onClose = onClose
        self.renderLevel = renderLevel
        // The silent native UI check hosts injected monitors outside a SwiftUI scene.
        self.usesFixture = previews != nil && RenderMode.isActive
        self._previews = State(initialValue: previews ?? MicrophoneLevelPreviews())
    }

    private var preference: MicrophonePreference { container.settings.microphone }
    private var selected: Microphone? { container.microphones.selected(preference) }
    private var isBusy: Bool { container.pipeline.isBusy }
    private var systemDefault: Microphone? {
        container.microphones.devices.first { $0.id == container.microphones.systemDefaultID }
    }
    private static let rowSpacing: CGFloat = 2
    /// Row inset, checkmark column and its gap: where a device name starts.
    private static let nameInset = Theme.overlayRowInset + 12 + 8
    /// Six rows fit before the list scrolls; each row is as tall as a sidebar destination.
    private static let listHeightCap = 6 * NavigationStyle.rowHeight + 5 * rowSpacing

    private enum Note { case busy, allowAccess, openSettings, restricted }

    /// Live state, or a fixed one while rendering so every note can be inspected.
    private var note: Note? {
        if let forced = RenderMode.value("MIC_NOTE") {
            return ["busy": .busy, "allow": .allowAccess, "denied": .openSettings, "restricted": .restricted][forced]
        }
        guard renderLevel == nil else { return nil }
        if isBusy { return .busy }
        switch container.permissions.microphone {
        case .notDetermined: return .allowAccess
        case .denied: return .openSettings
        case .restricted: return .restricted
        default: return nil
        }
    }

    var body: some View {
        OverlayPanel(title: "Microphone", width: TextStyle.scaled(Self.width, by: textScale), onClose: onClose) {
            ScrollView {
                VStack(spacing: Self.rowSpacing) {
                    choice(title: String(localized: "System Default"), device: systemDefault, selected: preference.uid == nil) {
                        choose(.systemDefault)
                    }
                    ForEach(container.microphones.devices) { device in
                        choice(title: device.name, device: device, selected: preference.uid == device.uid) {
                            choose(MicrophonePreference(uid: device.uid, name: device.name))
                        }
                    }
                    if preference.uid != nil && selected == nil {
                        choice(title: preference.name, device: nil, selected: true) {}
                    }
                }
            }
            .frame(maxHeight: Self.listHeightCap)
            .fixedSize(horizontal: false, vertical: true)

            if let note {
                Group {
                    switch note {
                    case .busy:
                        EmptyNote("Finish the current operation to change microphones.")
                    case .allowAccess:
                        Button("Allow Microphone Access…") {
                            Task { await container.permissions.requestMicrophone() }
                        }
                        .buttonStyle(SoftButtonStyle())
                    case .openSettings:
                        Button("Open Microphone Settings…") {
                            container.openPermissionSettings(.microphone)
                        }
                        .buttonStyle(SoftButtonStyle())
                    case .restricted:
                        EmptyNote("Microphone access is restricted by this Mac's settings.")
                    }
                }
                .padding(.horizontal, Theme.overlayRowInset)
                .padding(.top, 6)
                .padding(.bottom, 2)
            }
        }
        .modifier(MicrophonePreviewLifecycle(previews: previews, selectedOnly: false,
                                             enabled: renderLevel == nil && (!RenderMode.isActive || usesFixture),
                                             usesFixture: usesFixture))
    }

    private func choose(_ newPreference: MicrophonePreference) {
        guard !isBusy else { return }
        container.settings.microphone = container.microphones.selection(newPreference, preservingChannelFrom: preference)
    }

    private func choice(title: String, device: Microphone?, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        let error = device.flatMap { previews.errors[$0.uid] }
        let level = device.map { renderLevel ?? previews.levels[$0.uid] ?? 0 } ?? 0
        return VStack(alignment: .leading, spacing: 2) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .opacity(selected ? 1 : 0)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    Text(title)
                        .appFont(.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    MicrophoneLevelMeter(level: level)
                        .opacity(device == nil || error != nil ? 0.4 : 1)
                }
                .padding(.horizontal, Theme.overlayRowInset)
                .frame(height: NavigationStyle.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(NavigationRowStyle(selected: selected))
            .disabled(device == nil || isBusy)
            .help(device == nil ? String(localized: "\(title) is unavailable. Reconnect it or choose another microphone.") : title)
            .accessibilityLabel(title)
            .accessibilityValue(device == nil ? "Unavailable" : "Input level \(MicrophoneLevelMeter.steps(for: level)) of \(MicrophoneLevelMeter.cellCount)")
            .accessibilityAddTraits(selected ? .isSelected : [])

            if let error {
                EmptyNote(error).padding(.leading, Self.nameInset).padding(.trailing, Theme.overlayRowInset)
            } else if device == nil {
                EmptyNote("Unavailable").padding(.leading, Self.nameInset).padding(.trailing, Theme.overlayRowInset)
            }
        }
    }
}

struct MicrophoneLevelMeter: View {
    @Environment(\.usesFlatSurfaces) private var flat
    let level: Float
    @Environment(\.colorSchemeContrast) private var contrast

    /// The meter's cells, also the "of 10" VoiceOver reads in the interface's digits.
    static let cellCount = 10

    static func steps(for level: Float) -> Int {
        guard level.isFinite else { return 0 }
        return Int((min(1, max(0, level)) * Float(cellCount)).rounded(.up))
    }

    /// Ten cells in a 22 pt well, which leaves a 5 pt margin inside a 32 pt row.
    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(1...Self.cellCount, id: \.self) { step in
                Capsule()
                    .fill(Color.primary.opacity(step <= Self.steps(for: level) ? 0.72
                        // Increase Contrast keeps the empty cells distinct from the well.
                        : contrast == .increased ? 0.25 : 0.08))
                    .overlay {
                        if !flat {
                            Capsule().strokeBorder(.white.opacity(step <= Self.steps(for: level) ? 0.18 : 0), lineWidth: 0.5)
                        }
                    }
                    .physicalLight()
                    .frame(width: 5, height: 12)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background { NeumorphicSurface(shape: Capsule(), inset: true, depth: 1.5) }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

extension View {
    /// A live level as a native level indicator: its name and "3 of 10" for VoiceOver.
    func levelMeterAccessibility(_ label: String, level: Float) -> some View {
        accessibilityRepresentation {
            ProgressView(value: Double(MicrophoneLevelMeter.steps(for: level)), total: 10) { Text(label) }
                .accessibilityValue(Text("\(MicrophoneLevelMeter.steps(for: level)) of \(MicrophoneLevelMeter.cellCount)"))
        }
    }
}
