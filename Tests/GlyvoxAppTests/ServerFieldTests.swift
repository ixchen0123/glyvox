import AppKit
@testable import GlyvoxCore
import SwiftUI
import Synchronization
import XCTest

/// Every letter typed into a server's address or a model ID was saved at once, and whatever follows
/// the settings then asked the half-typed address (AD-467).
@MainActor
final class ServerFieldTests: XCTestCase {
    private let old = "http://localhost:1234/v1"
    private let new = "http://studio.example:1234/v1"

    private func isolatedServers() -> IsolatedContainer {
        let isolated = IsolatedContainer()
        let settings = isolated.container.settings
        settings.llm.select(.openAICompatible)
        (settings.llm.baseURL, settings.llm.model) = (old, "first")
        settings.asr.select(.openAICompatible)
        (settings.asr.baseURL, settings.asr.model) = (old, "first")
        return isolated
    }

    /// The queue, the readiness checks, LM Studio's status and the model list all follow the settings,
    /// so settings that stay the same keep all of them quiet.
    func testTheSettingsChangeOnlyWhenTypingEnds() {
        let isolated = isolatedServers()
        defer { isolated.tearDown() }
        let app = isolated.container, settings = app.settings, drafts = app.navigation.drafts
        func value(_ field: EditingDrafts.ServerField) -> String {
            switch field {
            case .speechAddress: settings.asr.baseURL
            case .speechModel: settings.asr.model
            case .refinementAddress: settings.llm.baseURL
            case .refinementModel: settings.llm.model
            }
        }
        for field in EditingDrafts.ServerField.allCases {
            let typed = [.speechAddress, .refinementAddress].contains(field) ? new : "second"
            let speech = settings.asr, refinement = settings.llm
            for length in 0...typed.count {
                drafts.type(String(typed.prefix(length)), for: field, in: settings)
                XCTAssertEqual(drafts.text(field, in: settings), String(typed.prefix(length)))
                XCTAssertTrue(drafts.isTyping(field, in: settings))
                XCTAssertEqual(settings.asr, speech, "\(field)")
                XCTAssertEqual(settings.llm, refinement, "\(field)")
            }
            drafts.type(typed + " \n", for: field, in: settings)
            drafts.finish(field, in: settings)
            XCTAssertEqual(value(field), typed, "\(field)")
            XCTAssertEqual(drafts.text(field, in: settings), typed)
            XCTAssertFalse(drafts.isTyping(field, in: settings))

            // Typed and taken back, or only spaces added: nothing to use.
            let saved = value(field)
            drafts.type(saved + "x", for: field, in: settings)
            drafts.type(saved, for: field, in: settings)
            XCTAssertFalse(drafts.isTyping(field, in: settings))
            drafts.type(saved + " ", for: field, in: settings)
            drafts.finish(field, in: settings)
            XCTAssertEqual(value(field), saved)
        }
    }

    /// A menu or a command may choose another server while a field holds unfinished text.
    func testAServerChosenMeanwhileWins() {
        let isolated = isolatedServers()
        defer { isolated.tearDown() }
        let app = isolated.container, settings = app.settings, drafts = app.navigation.drafts
        drafts.type("http://stu", for: .refinementAddress, in: settings)
        drafts.type("sec", for: .refinementModel, in: settings)
        let ollama = EndpointPreset.llm[1]
        settings.llm.select(ollama)
        XCTAssertEqual(drafts.text(.refinementAddress, in: settings), ollama.baseURL)
        let chosen = settings.llm
        drafts.finishServers(in: settings)
        XCTAssertEqual(settings.llm, chosen)
    }

    /// A model typed just before going to another app was not used there. Half an address must not be:
    /// the person may be on the way to copy the rest of it.
    func testAnotherAppUsesATypedModelButNeverAnUnfinishedAddress() {
        typealias Field = EditingDrafts.ServerField
        for (address, model) in [(Field.speechAddress, Field.speechModel), (.refinementAddress, .refinementModel)] {
            let isolated = isolatedServers()
            defer { isolated.tearDown() }
            let app = isolated.container, settings = app.settings, drafts = app.navigation.drafts
            func used() -> [String] {
                address == .speechAddress ? [settings.asr.baseURL, settings.asr.model] : [settings.llm.baseURL, settings.llm.model]
            }
            func switchApp(_ fields: [Field]) { for field in fields { drafts.switchApp(field, in: settings) } }

            drafts.type("second", for: model, in: settings)
            switchApp([address, model])
            XCTAssertEqual(used(), [old, "second"])

            // Whatever happens to the focus then, and on coming back, the address waits.
            let half = String(new.prefix(12))
            drafts.type(half, for: address, in: settings)
            switchApp([address, model])
            drafts.leave(address, in: settings)
            XCTAssertEqual(used(), [old, "second"])
            XCTAssertEqual(drafts.text(address, in: settings), half)
            // More typing makes leaving the field the end of typing again.
            drafts.type(new, for: address, in: settings)
            drafts.leave(address, in: settings)
            XCTAssertEqual(used(), [new, "second"])

            // A model beside an unfinished address waits for it, in either order and also with Return.
            for fields in [[address, model], [model, address]] {
                let before = used()
                drafts.type(old, for: address, in: settings)
                drafts.type("third", for: model, in: settings)
                switchApp(fields)
                drafts.leave(model, in: settings)
                drafts.finish(model, in: settings)
                XCTAssertEqual(used(), before)
                XCTAssertEqual(drafts.text(model, in: settings), "third")
                drafts.finish(address, in: settings)
                XCTAssertEqual(used(), [old, "third"])
                XCTAssertFalse(drafts.isTyping(address, in: settings) || drafts.isTyping(model, in: settings))
                drafts.type(new, for: address, in: settings)
                drafts.type("second", for: model, in: settings)
                drafts.finish(address, in: settings)
                XCTAssertEqual(used(), [new, "second"])
            }

            // Quitting still keeps what was typed.
            drafts.type(old, for: address, in: settings)
            switchApp([address, model])
            QuitReview.finishEditing(in: app)
            XCTAssertEqual(used(), [old, "second"])
        }
    }

    func testQuittingKeepsWhatWasTyped() {
        let isolated = isolatedServers()
        defer { isolated.tearDown() }
        let app = isolated.container, settings = app.settings, drafts = app.navigation.drafts
        for field in EditingDrafts.ServerField.allCases {
            drafts.type([.speechAddress, .refinementAddress].contains(field) ? new : "second", for: field, in: settings)
        }
        QuitReview.finishEditing(in: app)
        let reopened = AppSettings(defaults: isolated.defaults)
        XCTAssertEqual([reopened.asr.baseURL, reopened.asr.model], [new, "second"])
        XCTAssertEqual([reopened.llm.baseURL, reopened.llm.model], [new, "second"])
    }

    /// The first letter also made LM Studio give up the model that was in use.
    func testLMStudioIsAskedOnlyAtTheWholeAddress() async throws {
        let isolated = isolatedServers()
        defer { isolated.tearDown() }
        let app = isolated.container, settings = app.settings, drafts = app.navigation.drafts
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        FakeServer.asked.withLock { $0 = [] }
        let models = ModelLifecycle(settings: settings, factory: app.factory, engineStatus: app.engineStatus, profiles: app.profiles,
                                    lmStudio: LMStudioControl(session: URLSession(configuration: configuration)))
        models.start(preloadsSpeech: false)
        await models.loadLLMIfNeeded()
        XCTAssertEqual(models.llmStatus.state, .loaded(instance: "first-1"))
        // The watcher passes the idle time on in the step in which it looks at the server (AD-348).
        func watcherLooks(_ minutes: Int) async throws {
            settings.idleUnloadMinutes = minutes
            try await waitUntil { await app.factory.idleUnloadMinutes == minutes }
        }
        try await watcherLooks(10)
        // The status at the start and the model that was loaded each asked once.
        try await waitUntil { FakeServer.asked.withLock { $0.count } >= 2 }
        FakeServer.asked.withLock { $0 = [] }

        for length in 0...new.count { drafts.type(String(new.prefix(length)), for: .refinementAddress, in: settings) }
        try await watcherLooks(5)
        XCTAssertEqual(FakeServer.asked.withLock { $0 }, [])
        XCTAssertEqual(models.llmStatus.state, .loaded(instance: "first-1"))

        drafts.finish(.refinementAddress, in: settings)
        let whole = "http://studio.example:1234/api/v1/models"
        try await waitUntil { FakeServer.asked.withLock { $0.contains(whole) } }
        let others = FakeServer.asked.withLock { $0.filter { $0 != whole && !$0.hasPrefix("http://localhost:1234/") } }
        XCTAssertEqual(others, [], "Only the server before and the whole address")
    }

    private struct RefinementRows: View {
        var body: some View {
            VStack {
                ServerAddressRow(field: .refinementAddress)
                RefinementModelRow()
            }
        }
    }

    private struct SpeechRows: View {
        @Environment(AppContainer.self) private var container
        var body: some View {
            @Bindable var settings = container.settings
            VStack {
                ServerAddressRow(field: .speechAddress)
                ModelField(title: "Model", model: $settings.asr.model, baseURL: settings.asr.baseURL, apiKeyRef: settings.asr.apiKeyRef)
            }
        }
    }

    /// The real rows with a real field editor, in a window nobody sees and that never takes focus.
    func testTheModelListIsAskedForOnceAfterReturn() async throws {
        for (name, rows, field) in [("refinement", AnyView(RefinementRows()), EditingDrafts.ServerField.refinementAddress),
                                    ("speech", AnyView(SpeechRows()), .speechAddress)] {
            let isolated = isolatedServers()
            defer { isolated.tearDown() }
            let app = isolated.container, drafts = app.navigation.drafts
            let asked = Asked(), notes = Mutex<[String]>([])
            func saysReturn() -> Bool { notes.withLock { $0.contains(String(localized: "Press Return to use this address")) } }
            let lists = ServerModelLists(speech: { url, _ in asked.add(url.absoluteString) }, refinement: { asked.add($0.baseURL) })
            // Rows give their descriptions to the settings search, which is how they are read here.
            let host = NSHostingView(rootView: AnyView(rows.environment(app).environment(\.serverModelLists, lists)
                .environment(\.settingsSearch, SettingsSearchState())
                .onPreferenceChange(SettingsSearchDocumentsKey.self) { rows in notes.withLock { $0 = rows.map(\.detail) } }))
            host.sizingOptions = []
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.animationBehavior = .none
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.contentView = host
            panel.orderBack(nil)
            defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
            func fields(_ view: NSView? = nil) -> [NSTextField] {
                let view = view ?? host
                return [view as? NSTextField].compactMap { $0?.isEditable == true ? $0 : nil } + view.subviews.flatMap { fields($0) }
            }

            // With its list, the model is a menu, so the address is the only field.
            try await waitUntil("\(name): the first list") { asked.addresses == [old] && fields().count == 1 }
            let address = try XCTUnwrap(fields().first, name)
            XCTAssertEqual(address.stringValue, old, name)
            XCTAssertFalse(saysReturn(), name)
            func edit(_ address: NSTextField) throws -> NSTextView {
                XCTAssertTrue(panel.makeFirstResponder(address), name)
                return try XCTUnwrap(address.currentEditor() as? NSTextView, name)
            }
            func type(_ text: some StringProtocol, in editor: NSTextView) async {
                for letter in text {
                    editor.insertText(String(letter), replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
                    // The rows are drawn again for each letter.
                    await Task.yield()
                    host.layoutSubtreeIfNeeded()
                }
            }
            let half = String(new.prefix(12))
            var editor = try edit(address)
            editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            await type(half, in: editor)
            // The list of the server before is gone while its address is being replaced.
            try await waitUntil("\(name): a field for the model and a note") { fields().count == 2 && saysReturn() }

            // Another app comes forward to copy the rest, and the field loses the focus meanwhile. Had that
            // used the half address, the list below would also have been asked for there.
            NotificationCenter.default.post(name: NSApplication.willResignActiveNotification, object: NSApplication.shared)
            XCTAssertTrue(panel.makeFirstResponder(nil), name)
            XCTAssertNil(address.currentEditor(), name)
            for _ in 0..<5 { await Task.yield(); host.layoutSubtreeIfNeeded() }
            XCTAssertEqual(drafts.text(field, in: app.settings), half, name)
            XCTAssertTrue(drafts.isTyping(field, in: app.settings), name)

            editor = try edit(XCTUnwrap(fields().first { $0.stringValue == half }, name))
            await type(new.dropFirst(half.count), in: editor)
            XCTAssertEqual(drafts.text(field, in: app.settings), new, name)
            XCTAssertEqual(asked.addresses, [old], name)
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitUntil("\(name): the list of the whole address") { asked.addresses.count > 1 && fields().count == 1 && !saysReturn() }
            XCTAssertEqual(asked.addresses, [old, new], name)

            // Leaving the page ends typing too.
            drafts.type(old, for: field, in: app.settings)
            host.rootView = AnyView(EmptyView())
            try await waitUntil("\(name): the address after leaving") {
                (field == .speechAddress ? app.settings.asr.baseURL : app.settings.llm.baseURL) == old
            }
            XCTAssertEqual(asked.addresses, [old, new], name)
        }
    }
}

/// Lists two models and remembers which addresses were asked for them.
private final class Asked: Sendable {
    private let list = Mutex<[String]>([])
    var addresses: [String] { list.withLock { $0 } }
    func add(_ address: String) -> [String] {
        list.withLock { $0.append(address) }
        return ["first", "second"]
    }
}

/// Answers in place of LM Studio; nothing reaches the network.
private final class FakeServer: URLProtocol {
    static let asked = Mutex<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        Self.asked.withLock { $0.append(url.absoluteString) }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"models":[{"key":"first","loaded_instances":[{"id":"first-1"}]}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
