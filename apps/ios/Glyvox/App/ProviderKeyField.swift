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
    private var account = ""
    private var removalFailed = false

    /// Tests and screenshots pass an editor over a made-up Keychain.
    init(editor: CredentialEditor = CredentialEditor()) { self.editor = editor }

    var status: Status {
        if !editor.savedValue.isEmpty { return .saved }
        if editor.isBusy || account.isEmpty { return .checking }
        return editor.failed && !isEditing ? .unreadable : .missing
    }

    /// Why the key could not be read, saved or removed.
    var issue: String? {
        guard editor.failed else { return nil }
        return removalFailed ? String(localized: "The API key could not be removed. It is still saved on this iPhone.") : editor.message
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
        removalFailed = false
        await editor.load(account: account)
    }

    func edit() {
        guard !editor.isBusy else { return }
        editor.value = ""
        removalFailed = false
        isEditing = true
    }

    /// The field closes only once the key is saved; after a failure it keeps what was typed.
    func save() async {
        guard isEditing, canSave else { return }
        let account = account
        await editor.save()
        guard account == self.account, !editor.failed else { return }
        isEditing = false
    }

    func remove() async {
        guard !isEditing, !editor.isBusy, status == .saved else { return }
        let account = account
        editor.value = ""
        await editor.save()
        guard account == self.account else { return }
        removalFailed = editor.failed
    }
}
