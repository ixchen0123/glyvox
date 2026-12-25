import GlyvoxCore
import Foundation
import Observation

/// One provider's key on iPhone. Core's `CredentialEditor` reads and writes it; the phone only says
/// whether a key is saved, so its field opens empty and never shows the saved one. What is typed
/// belongs to one provider: showing another drops it (AD-351).
@MainActor
@Observable
final class ProviderKeyField {
    enum Status { case checking, saved, missing, unreadable }

    let editor: CredentialEditor
    private(set) var isEditing = false
    /// Why the key could not be read, saved or removed the last time. A new attempt clears it, so it
    /// never stands beside something else.
    private(set) var issue: String?
    private var account = ""

    /// Tests and screenshots pass an editor over a made-up Keychain.
    init(editor: CredentialEditor = CredentialEditor()) { self.editor = editor }

    var status: Status {
        if !editor.savedValue.isEmpty { return .saved }
        if editor.isBusy || account.isEmpty { return .checking }
        return editor.failed && !isEditing ? .unreadable : .missing
    }

    var canSave: Bool { !editor.isBusy && !editor.key.isEmpty }

    /// Coming back to the page keeps what was typed for the same provider.
    func show(_ account: String) async {
        guard account != self.account || !isEditing else { return }
        self.account = account
        await reload()
    }

    func reload() async {
        isEditing = false
        issue = nil
        let account = account
        await editor.load(account: account)
        guard account == self.account, editor.failed else { return }
        issue = editor.message
    }

    func edit() {
        guard !editor.isBusy else { return }
        editor.value = ""
        issue = nil
        isEditing = true
    }

    /// The field closes only once the key is saved; after a failure it keeps what was typed.
    func save() async {
        guard isEditing, canSave else { return }
        let account = account
        issue = nil
        // Typing the saved key again changes nothing.
        guard editor.key != editor.savedValue else { return isEditing = false }
        await editor.save()
        guard account == self.account else { return }
        issue = editor.failed ? editor.message : nil
        isEditing = editor.failed
    }

    func remove() async {
        guard !isEditing, !editor.isBusy, status == .saved else { return }
        let account = account
        editor.value = ""
        issue = nil
        await editor.save()
        guard account == self.account, editor.failed else { return }
        issue = String(localized: "The API key could not be removed. It is still saved on this iPhone.")
    }
}
