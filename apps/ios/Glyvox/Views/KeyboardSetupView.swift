import SwiftUI

/// How to turn on the Glyvox keyboard and use it with a keyboard session.
struct KeyboardSetupView: View {
    var body: some View {
        SoftPage {
            SoftSection(title: "Turn on the keyboard") {
                Step(number: 1, text: "Open Glyvox in Settings, then Keyboards.")
                RowDivider()
                Step(number: 2, text: "Turn on Glyvox, then Allow Full Access.")
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.softProminent)
                Text("Full Access lets the keyboard receive your dictation from the Glyvox app. Glyvox never records what you type.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SoftSection(title: "Dictate in any app") {
                Step(number: 1, text: "Start a keyboard session in Glyvox, from Control Center or with the Action Button.")
                RowDivider()
                Step(number: 2, text: "In any app, switch to the Glyvox keyboard with the globe key.")
                RowDivider()
                Step(number: 3, text: "Tap the microphone, speak, then tap it again. Your text appears where you were typing.")
                Text("iOS does not let keyboards use the microphone, so the Glyvox app listens for the keyboard while a session is on. A Live Activity shows when it is.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .navigationTitle("Keyboard")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct Step: View {
    let number: Int
    let text: LocalizedStringKey
    @ScaledMetric(relativeTo: .headline) private var side = 28

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .font(.headline.monospacedDigit())
                .frame(width: side, height: side)
                .background { NeumorphicSurface(shape: Circle(), inset: true, depth: 1.5) }
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
