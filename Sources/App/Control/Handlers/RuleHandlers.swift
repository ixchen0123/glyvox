import AppKit
import GlyvoxControl
import GlyvoxCore

/// The rules that choose a profile by app.
@MainActor
enum RuleHandlers {
    static let handlers: [String: ControlOperation] = [
        "rules list": list, "rules add": add, "rules set": set, "rules remove": remove,
        "rules enable": { try await turn(on: true, $0) }, "rules disable": { try await turn(on: false, $0) },
    ]

    /// The catalog's name for each kind of app.
    static let families: [AppFamily: String] = [
        .code: "code", .terminal: "terminal", .email: "email", .workChat: "work-chat",
        .personalChat: "personal-chat", .document: "document",
    ]

    static func describe(_ rule: AppProfileRule, _ container: AppContainer) -> JSONValue {
        let profile = container.profiles.profiles.first { $0.id == rule.profileID }
        let (app, family): (String?, String?) = switch rule.match {
        case .app(let bundleID): (bundleID, nil)
        case .family(let family): (nil, families[family] ?? family.rawValue)
        }
        return ["id": .string(rule.id.uuidString), "app": .optional(app), "family": .optional(family),
                "name": .string(name(rule)),
                "profile": ["id": .string(rule.profileID.uuidString), "name": .optional(profile?.displayName)]]
    }

    private static func name(_ rule: AppProfileRule) -> String {
        switch rule.match {
        case .app(let bundleID): InstalledApplications.entry(for: bundleID).name ?? rule.appName ?? bundleID
        case .family(let family): families[family] ?? family.rawValue
        }
    }

    private static func find(_ query: String, in container: AppContainer) throws(ControlError) -> AppProfileRule {
        try ControlMatch.one(query, in: container.profiles.appRules, kind: "rule", next: "glyvox rules list",
                             id: { $0.id.uuidString },
                             names: { rule in
                                 var names = MainActor.assumeIsolated { [name(rule)] }
                                 if case .app(let bundleID) = rule.match { names.append(bundleID) }
                                 return names
                             },
                             describe: { rule in MainActor.assumeIsolated { describe(rule, container) } })
    }

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.profiles
        return ControlResult(["enabled": .bool(store.choosesProfileByApp),
                              "rules": .array(store.appRules.map { describe($0, context.container) })])
    }

    private static func add(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let profile = try ProfileHandlers.find(context.arguments.required("profile"), in: container)
        let match: AppProfileRule.Match
        var appName: String?
        switch (context.arguments.string("app"), context.arguments.string("family")) {
        case (let query?, nil):
            let app = try application(query)
            match = .app(bundleID: app.bundleID)
            appName = app.name
        case (nil, let name?):
            guard let family = families.first(where: { $0.value == name })?.key else { throw ControlError.notFound("kind of app", name) }
            match = .family(family)
        default: throw ControlError.invalid("Give either --app or --family.", next: "glyvox help rules add")
        }
        // An app has one rule, so adding another changes the one it has.
        let previous = container.profiles.appRules.first { $0.match.covers(match) }?.profileID
        guard let rule = container.profiles.addAppRule(match, profileID: profile.id, appName: appName) else {
            throw ControlError.invalid("That app cannot have a rule.")
        }
        try ProfileHandlers.checkSaved(context)
        if !container.profiles.choosesProfileByApp {
            context.notice("The rule is saved but not used yet. Turn rules on with: glyvox rules enable")
        }
        var data: [String: JSONValue] = ["rule": describe(rule, container), "replaced": .null]
        if let previous {
            let name = container.profiles.profiles.first { $0.id == previous }?.displayName
            data["replaced"] = ["id": .string(previous.uuidString), "name": .optional(name)]
        }
        return ControlResult(data)
    }

    /// A running app by name, or any installed app by bundle ID. Folders are never searched.
    private static func application(_ query: String) throws(ControlError) -> FrontmostApplication.App {
        let key = ControlMatch.key(query)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: query),
           let bundleID = Bundle(url: url)?.bundleIdentifier {
            return .init(bundleID: bundleID, name: InstalledApplications.displayName(of: url))
        }
        var found = InstalledApplications.running().filter { ControlMatch.key($0.name) == key }
        if found.isEmpty, !query.contains("/"), !query.contains("\0") {
            for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities"] {
                let url = URL(filePath: folder).appending(path: "\(query).app", directoryHint: .isDirectory)
                guard let bundleID = Bundle(url: url)?.bundleIdentifier else { continue }
                found = [.init(bundleID: bundleID, name: InstalledApplications.displayName(of: url))]
                break
            }
        }
        guard let first = found.first else {
            throw ControlError(.notFound, "No installed app matches “\(query)”. Use its bundle ID, such as com.apple.mail.")
        }
        guard Set(found.map(\.bundleID)).count == 1 else {
            throw .ambiguous("app", query, candidates: found.map { ["id": .string($0.bundleID), "name": .string($0.name)] })
        }
        guard first.bundleID != Bundle.main.bundleIdentifier else { throw .invalid("Glyvox never dictates into itself.") }
        return first
    }

    private static func set(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let rule = try find(context.arguments.required("rule"), in: container)
        let profile = try ProfileHandlers.find(context.arguments.required("profile"), in: container)
        container.profiles.setProfile(profile.id, forRule: rule.id)
        try ProfileHandlers.checkSaved(context)
        return try ControlResult(["rule": describe(find(rule.id.uuidString, in: container), container)])
    }

    private static func remove(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let rule = try find(context.arguments.required("rule"), in: container)
        let removed = describe(rule, container)
        if !context.isDryRun {
            container.profiles.removeAppRule(id: rule.id)
            try ProfileHandlers.checkSaved(context)
        }
        return ControlResult(["removed": [removed]])
    }

    private static func turn(on: Bool, _ context: ControlContext) async throws -> ControlResult {
        context.container.profiles.setChoosesProfileByApp(on)
        try ProfileHandlers.checkSaved(context)
        return ControlResult(["enabled": .bool(context.container.profiles.choosesProfileByApp)])
    }
}
