import GlyvoxCore
import SwiftUI

/// Every choice is saved as Glyvox's default, without changing other apps.
struct MicrophonePicker: View {
    @Environment(AppContainer.self) private var container
    var title = String(localized: "Microphone")
    /// Device names come from hardware; the menu bar fits them to its width.
    var fitsMenu = false
    /// Pages show the raised soft picker at this width; the menu bar keeps the native menu.
    var width: CGFloat? = nil

    var body: some View {
        Group {
            if let width {
                SoftPicker(title, selection: selection, width: width) { choices }
            } else {
                Picker(title, selection: selection) { choices }
            }
        }
        .disabled(container.pipeline.isBusy)
        .accessibilityIdentifier("microphone.device-picker")
        .onAppear { container.microphones.refresh() }
        .help(String(localized: "\(container.settings.microphone.displayName). Saved as Glyvox's default microphone. Finish the current operation before switching."))
    }

    private var selection: Binding<String> {
        let store = container.microphones
        return Binding(
            get: { container.settings.microphone.uid ?? "" },
            set: { uid in
                guard !container.pipeline.isBusy else { return }
                let next: MicrophonePreference
                if let device = store.devices.first(where: { $0.uid == uid }) {
                    next = MicrophonePreference(uid: device.uid, name: device.name)
                } else if uid.isEmpty {
                    next = .systemDefault
                } else {
                    return
                }
                container.settings.microphone = store.selection(next, preservingChannelFrom: container.settings.microphone)
            }
        )
    }

    @ViewBuilder private var choices: some View {
        let store = container.microphones
        let preference = container.settings.microphone
        // Pre-localized: the menu bar's native NSMenu does not resolve SwiftUI keys.
        Text(String(localized: "System Default")).tag("")
        ForEach(store.devices) { device in Text(label(device.name)).help(device.name).tag(device.uid) }
        if let uid = preference.uid, store.selected(preference) == nil {
            let unavailable = String(localized: "\(preference.name) · unavailable")
            Text(label(unavailable)).help(unavailable).tag(uid)
        }
    }

    private func label(_ name: String) -> String { fitsMenu ? MenuTitle.fit(name) : name }
}

struct MicrophoneSettings: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.revealSearchSettings) private var revealSearchSettings
    /// Followed outside the body, since asking macOS can take a moment.
    @State private var canMuteOutput = true

    var body: some View {
        @Bindable var settings = container.settings
        let store = container.microphones
        let preference = container.settings.microphone
        PageSection("Microphone") {
            SettingsCard {
                SettingRow(title: "Default microphone") {
                    MicrophonePicker(width: 230)
                }
                let channelCount = store.selected(preference)?.inputChannelCount ?? 0
                let selectedChannel = preference.channelIndex ?? 0
                if channelCount > 1 || selectedChannel != 0 || revealSearchSettings {
                    RowDivider()
                    SettingRow(title: "Input channel", detail: channelCount > 1 || selectedChannel != 0 ? String(localized: "Your microphone’s physical input") : String(localized: "Requires a microphone with multiple physical inputs")) {
                        SoftPicker("Input channel", selection: Binding(
                            get: { container.settings.microphone.channelIndex ?? 0 },
                            set: { channel in
                                guard !container.pipeline.isBusy else { return }
                                container.settings.microphone.channelIndex = channel
                            }
                        ), width: 230) {
                            ForEach(0..<channelCount, id: \.self) { channel in
                                Text("Input \(channel + 1)").tag(channel)
                            }
                            if selectedChannel >= channelCount || selectedChannel < 0 {
                                Text("Input \(selectedChannel + 1) · unavailable").tag(selectedChannel)
                            }
                        }
                        .disabled(container.pipeline.isBusy || channelCount <= 1 && selectedChannel == 0)
                        .accessibilityIdentifier("microphone.channel-picker")
                    }
                }
                if store.selected(preference) == nil {
                    RowDivider()
                    EmptyNote("Microphone unavailable. Connect it or choose another.")
                }
                RowDivider()
                SettingRow(title: "Mute other sounds while dictating",
                           detail: canMuteOutput ? String(localized: "Music, videos and calls stay silent until you stop") : String(localized: "Your current speakers can’t be muted")) {
                    Toggle("Mute other sounds while dictating", isOn: $settings.mutesOtherSounds)
                        .labelsHidden().toggleStyle(.softSwitch)
                }
            }
        }
        .task {
            for await canMute in container.outputs.canMuteUpdates() { canMuteOutput = canMute }
        }
    }
}
