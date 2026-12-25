import GlyvoxCore
import Security
import SwiftUI

/// The same recovery flow is available from Home and Configuration.
struct AccessibilityPermissionActions: View {
    @State private var showingHelp = false

    var body: some View {
        Button("Set Up…") { showingHelp = true }
            .buttonStyle(SoftButtonStyle())
            .sheet(isPresented: $showingHelp) { AccessibilityPermissionHelp() }
    }
}

struct AccessibilityPermissionHelp: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var installation = PermissionInstallation()
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Allow Glyvox to insert text").appFont(.sheetTitle)
                    Text(container.permissions.accessibility == .someApps
                         ? AccessibilityInstructions.partialSummary
                         : container.permissions.accessibilityGranted
                         ? "macOS now grants this running copy access."
                         : "macOS has not granted this running copy access. An enabled switch for another copy or an older build does not confirm access for this one.")
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(installation.name).appFont(.body, weight: .semibold)
                        Text(installation.path).textSelection(.enabled)
                        Button("Show This Copy in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }.buttonStyle(.link)
                    }
                    .appFont(.body)
                    .padding(Theme.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        SoftRaisedSurface(shape: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous), elevation: .card)
                    }

                    if !installation.otherCopies.isEmpty {
                        Text(String(localized: "Another copy is running. Quit it before changing permissions:")
                             + "\n" + installation.otherCopies.joined(separator: "\n"))
                            .appFont(.body).foregroundStyle(.secondary).textSelection(.enabled)
                    }

                    if !container.permissions.accessibilityGranted {
                        Text(AccessibilityInstructions.purpose)
                        Text(AccessibilityInstructions.reading).foregroundStyle(.secondary)
                        Text("In System Settings, go to Privacy & Security → \(String(localized: AccessibilityPage.current.title)).")
                        AccessibilitySteps(access: container.permissions.accessibility)
                        if AccessibilityPage.current == .protectionOverride {
                            Text(AccessibilityInstructions.reassurance)
                        }
                        Text("If its switch is already on").appFont(.body, weight: .semibold)
                        Text("1. Quit every running copy of Glyvox.\n2. Turn off and remove the old Glyvox entries with the minus button.\n3. Add the copy you installed in Applications with the plus button, then enable it.\n4. Reopen that same copy of Glyvox.")
                            .appFont(.body).lineSpacing(4)
                        Text("If you opened Glyvox from the DMG, drag it into Applications and eject the DMG first. Removing Glyvox from the list in System Settings does not delete your dictation history or settings.")
                            .appFont(.body).foregroundStyle(.secondary)
                        if installation.isAdHoc {
                            Text("This release uses ad-hoc signing. macOS may require these steps again after an update.")
                                .appFont(.body).foregroundStyle(.secondary)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Room for the card's light and shade, which the scroll view would clip at its edges.
            .contentMargins(.horizontal, Theme.controlSpacing, for: .scrollContent)
            .padding(.horizontal, -Theme.controlSpacing)

            HStack {
                Button(copied ? "Copied" : "Copy Diagnostics") {
                    installation = PermissionInstallation()
                    container.permissions.refresh()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(installation.report(access: container.permissions.accessibility), forType: .string)
                    copied = true
                }
                Button("Check Again") {
                    installation = PermissionInstallation()
                    container.permissions.refresh()
                }
                Spacer()
                if !container.permissions.accessibilityGranted {
                    Button("Open Settings…") { container.openPermissionSettings(.accessibility, listsApp: true) }
                        .primaryButtonStyle()
                } else {
                    Button("Reopen Glyvox") { AppRelaunch.request() }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .buttonStyle(SoftButtonStyle())
        }
        .padding(24)
        .frame(width: 620, height: 680)
        .background { PageSurface() }
        .allowsQuitting()
        .onAppear { container.permissions.refresh() }
    }
}

/// No TCC database access, permission resets, settings, or transcript collection.
private struct PermissionInstallation {
    let path = Bundle.main.bundlePath
    let identifier = Bundle.main.bundleIdentifier ?? "unknown"
    let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Glyvox"
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    let otherCopies: [String]
    let signing: String
    let isAdHoc: Bool

    init() {
        let ids = [AppIdentity.bundleID, AppIdentity.legacyBundleID, "com.ixchen.glyvox.debug"]
        otherCopies = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && ids.contains($0.bundleIdentifier ?? "")
        }.compactMap { $0.bundleURL?.path }
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        if SecCodeCopySelf([], &code) == errSecSuccess, let code,
           SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
           SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
           let attributes = info as? [String: Any] {
            let flags = (attributes[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
            isAdHoc = flags & SecCodeSignatureFlags.adhoc.rawValue != 0
            if isAdHoc {
                signing = "Ad-hoc"
            } else if let certificates = attributes[kSecCodeInfoCertificates as String] as? [SecCertificate],
                      let leaf = certificates.first {
                signing = SecCertificateCopySubjectSummary(leaf) as String? ?? "Certificate signed"
            } else {
                signing = "Unknown"
            }
        } else {
            signing = "Unknown"
            isAdHoc = false
        }
    }

    func report(access: AccessibilityAccess) -> String {
        """
        Glyvox permission diagnostics
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        App: \(name) \(version) (\(build))
        Bundle ID: \(identifier)
        Running path: \(path)
        Signing: \(signing)
        Accessibility access: \(access == .someApps ? "some apps only" : access.rawValue)
        Other running copies: \(otherCopies.isEmpty ? "none" : otherCopies.joined(separator: ", "))
        """
    }
}
