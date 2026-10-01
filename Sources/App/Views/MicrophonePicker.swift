import GlyvoxCore
import SwiftUI

/// Every choice is saved as Glyvox's default, without changing other apps.
struct MicrophonePicker: View {
    @Environment(AppContainer.self) private var container
    var title = "Microphone"
    /// Device names come from hardware; the menu bar fits them to its width.
    var fitsMenu = false

    var body: some View {
        let store = container.microphones
        let preference = container.settings.microphone
        Picker(title, selection: Binding(
            get: { container.settings.microphone.uid ?? "" },
            set: { uid in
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
        )) {
            Text("System default").tag("")
            ForEach(store.devices) { device in Text(label(device.name)).tag(device.uid) }
            if let uid = preference.uid, store.selected(preference) == nil {
                Text(label("\(preference.name) · unavailable")).tag(uid)
            }
        }
        .disabled(container.pipeline.state.isBusy)
        .onAppear { store.refresh() }
        .help("Saved as Glyvox's default microphone. Finish dictation before switching.")
    }

    private func label(_ name: String) -> String { fitsMenu ? MenuTitle.fit(name) : name }
}

struct MicrophoneSettings: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        let store = container.microphones
        let preference = container.settings.microphone
        PageSection("Microphone") {
            SettingsCard {
                SettingRow(title: "Default microphone") {
                    MicrophonePicker().settingsPicker(width: 230)
                }
                let channelCount = store.selected(preference)?.inputChannelCount ?? 0
                let selectedChannel = preference.channelIndex ?? 0
                if channelCount > 1 || selectedChannel != 0 {
                    RowDivider()
                    SettingRow(title: "Input channel", subtitle: "Your microphone’s physical input") {
                        Picker("Input channel", selection: Binding(
                            get: { container.settings.microphone.channelIndex ?? 0 },
                            set: { container.settings.microphone.channelIndex = $0 }
                        )) {
                            ForEach(0..<channelCount, id: \.self) { channel in
                                Text("Input \(channel + 1)").tag(channel)
                            }
                            if selectedChannel >= channelCount || selectedChannel < 0 {
                                Text("Input \(selectedChannel + 1) · unavailable").tag(selectedChannel)
                            }
                        }
                        .settingsPicker(width: 230)
                        .disabled(container.pipeline.isBusy)
                    }
                }
                if store.selected(preference) == nil {
                    RowDivider()
                    EmptyNote("Microphone unavailable. Connect it or choose another.")
                }
            }
        }
    }
}
