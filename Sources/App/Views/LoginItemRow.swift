import SwiftUI

/// Open at login, in Settings and on setup's last step. Settings applies a change at once;
/// setup passes `choice` and applies it when it finishes.
struct LoginItemRow: View {
    let item: LoginItem
    var choice: Binding<Bool>?

    var body: some View {
        SettingRow(title: "Open at login", detail: detail) {
            HStack(spacing: 8) {
                if item.issue == .needsApproval {
                    Button("Open System Settings") { item.openSettings() }
                        .buttonStyle(SoftButtonStyle())
                        .accessibilityIdentifier("login-item.open-settings")
                }
                Toggle("Open at login", isOn: choice ?? Binding(get: { item.isOn }, set: { item.set($0) }))
                    .labelsHidden().toggleStyle(.softSwitch)
                    .disabled(item.issue == .notInstalled)
                    .accessibilityIdentifier("login-item.switch")
            }
        }
        .onAppear { item.refresh() }
        // System Settings can change it while Glyvox is open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in item.refresh() }
    }

    private var detail: String {
        switch item.issue {
        case .needsApproval: String(localized: "To allow this, turn on Glyvox in Login Items in System Settings")
        case .notInstalled: String(localized: "Move Glyvox to the Applications folder to use this")
        case .failed: String(localized: "macOS couldn’t change this. Try again.")
        case nil: String(localized: "Glyvox waits in the menu bar, without opening a window")
        }
    }
}
