import AppKit
import GlyvoxControl
import GlyvoxCore

@MainActor
enum ProfileHandlers {
    static let handlers: [String: ControlOperation] = [
        "profiles list": list, "profiles show": show, "profiles create": create, "profiles duplicate": duplicate,
        "profiles rename": rename, "profiles edit": edit, "profiles use": use, "profiles reset": reset,
        "profiles delete": delete, "profiles export": export, "profiles import": importProfiles,
    ]

    static func find(_ query: String, in container: AppContainer) throws(ControlError) -> RefinementProfile {
        try ControlMatch.one(query, in: container.profiles.profiles, kind: "profile", next: "glyvox profiles list",
                             id: { $0.id.uuidString }, names: { [$0.displayName, $0.name] },
                             describe: { ["id": .string($0.id.uuidString), "name": .string($0.displayName)] })
    }

    // MARK: Reading

    private static func list(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.profiles
        let hidden: Set<String> = ["instructions", "task", "sendTo", "file", "sendAutomatically", "review", "symbol"]
        return ControlResult([
            "active": .string(store.activeProfileID.uuidString),
            "profiles": .array(store.profiles.map { profile in
                .object(describe(profile, context.container).filter { !hidden.contains($0.key) })
            }),
        ])
    }

    private static func show(_ context: ControlContext) async throws -> ControlResult {
        try result(find(context.arguments.required("profile"), in: context.container), context)
    }

    private static func result(_ profile: RefinementProfile, _ context: ControlContext) -> ControlResult {
        ControlResult(["profile": .object(describe(profile, context.container))])
    }

    private static func describe(_ profile: RefinementProfile, _ container: AppContainer) -> [String: JSONValue] {
        content(profile, container).merging([
            "id": .string(profile.id.uuidString),
            "active": .bool(profile.id == container.profiles.activeProfileID),
            "builtIn": .bool(profile.isBuiltIn),
            "customized": .bool(!profile.isBuiltIn || !container.profiles.isDefault(profile)),
        ]) { $1 }
    }

    /// What export writes and import reads back. A model is named by its catalogue ID, so
    /// a shared file can never point speech at someone else's server.
    private static func content(_ profile: RefinementProfile, _ container: AppContainer) -> [String: JSONValue] {
        [
            "name": .string(profile.displayName),
            "refine": .bool(profile.usesLLM),
            "instructions": .string(profile.instructions),
            "task": .string(profile.task),
            "speechModel": .optional(profile.speechModel.flatMap { SpeechModelResolver.chosenID(of: $0.applying(to: container.settings.asr)) }),
            "sendTo": .string(profile.output?.kind.rawValue ?? "default"),
            "file": .optional(profile.output?.kind == .file ? profile.output?.filePath : nil),
            "sendAutomatically": .bool(profile.sendsAutomatically),
            "review": .bool(profile.reviewBeforePasting),
            "symbol": .string(profile.symbol),
        ]
    }

    // MARK: Changing

    private static func create(_ context: ControlContext) async throws -> ControlResult {
        let name = try freeName(context.arguments.required("name"), context.container)
        var profile = RefinementProfile(name: name, instructions: "")
        if let source = context.arguments.string("from") { profile = try copy(find(source, in: context.container), named: name) }
        profile.nameIsCustom = true
        try apply(context.arguments, to: &profile, context.container)
        profile = context.container.profiles.add(profile)
        if context.arguments.flag("use") { context.container.profiles.setActive(profile.id) }
        try checkSaved(context)
        return result(profile, context)
    }

    private static func duplicate(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.profiles
        let source = try find(context.arguments.required("profile"), in: context.container)
        let made: RefinementProfile
        if let name = context.arguments.string("name") {
            made = try store.add(copy(source, named: freeName(name, context.container)))
        } else {
            guard let next = store.duplicate(id: source.id) else { throw ControlError.notFound("profile", source.displayName) }
            made = next
        }
        try checkSaved(context)
        return result(made, context)
    }

    private static func rename(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.profiles
        let profile = try find(context.arguments.required("profile"), in: context.container)
        switch store.rename(id: profile.id, to: try context.arguments.required("name")) {
        case .renamed, .unchanged: break
        case .empty: throw ControlError.invalid("A profile needs a name.")
        case .duplicate(let other): throw taken(other)
        case .missing: throw ControlError.notFound("profile", profile.displayName)
        }
        try checkSaved(context)
        return try result(find(profile.id.uuidString, in: context.container), context)
    }

    private static func edit(_ context: ControlContext) async throws -> ControlResult {
        var profile = try find(context.arguments.required("profile"), in: context.container)
        guard CommandCatalog.profileOptions.contains(where: { context.arguments.has($0.key) }) else {
            throw ControlError.invalid("Say what to change.", next: "glyvox help profiles edit")
        }
        try apply(context.arguments, to: &profile, context.container)
        context.container.profiles.update(profile)
        try checkSaved(context)
        return result(profile, context)
    }

    private static func use(_ context: ControlContext) async throws -> ControlResult {
        let profile = try find(context.arguments.required("profile"), in: context.container)
        context.container.profiles.setActive(profile.id)
        try checkSaved(context)
        return result(profile, context)
    }

    private static func reset(_ context: ControlContext) async throws -> ControlResult {
        if context.arguments.flag("all") { return try resetAll(context) }
        let store = context.container.profiles
        guard let name = context.arguments.string("profile") else {
            throw ControlError.invalid("Name a profile, or use --all.", next: "glyvox help profiles reset")
        }
        let profile = try find(name, in: context.container)
        guard profile.isBuiltIn else { throw ControlError.invalid("Only a built-in profile has an original to restore.") }
        let changed = !store.isDefault(profile)
        if changed, !context.isDryRun { store.resetProfile(id: profile.id) }
        // Also when nothing is left to change: an earlier reset may still not be on disk.
        if !context.isDryRun { try checkSaved(context) }
        var outcome = try result(find(profile.id.uuidString, in: context.container), context)
        outcome.data["changed"] = .bool(changed)
        return outcome
    }

    private static func resetAll(_ context: ControlContext) throws -> ControlResult {
        guard !context.arguments.has("profile") else { throw ControlError.invalid("Give either a profile or --all.") }
        let store = context.container.profiles
        let custom = store.profiles.filter { !$0.isBuiltIn }
        let result = ControlResult([
            "changed": .bool(!custom.isEmpty || !store.appRules.isEmpty || store.profiles.contains { $0.isBuiltIn && !store.isDefault($0) }
                || !store.baseRulesAreDefault || !store.languageNotesAreDefault || store.choosesProfileByApp
                || store.activeProfileID != RefinementProfile.cleanID),
            "reset": .strings(store.profiles.filter { $0.isBuiltIn && !store.isDefault($0) }.map(\.displayName)),
            "removed": .array(custom.map { profile in
                ["id": .string(profile.id.uuidString), "name": .string(profile.displayName),
                 "rules": .int(store.appRules.filter { $0.profileID == profile.id }.count)]
            }),
            "rules": .int(store.appRules.count),
            "prompts": .strings((store.baseRulesAreDefault ? [] : ["base"]) + store.languageNotes.keys.sorted()),
        ])
        if !context.isDryRun {
            store.resetAll()
            try checkSaved(context)
        }
        return result
    }

    private static func delete(_ context: ControlContext) async throws -> ControlResult {
        let store = context.container.profiles
        var targets: [RefinementProfile] = []
        // Every name must fit before anything is removed.
        for query in context.arguments.strings("profile") {
            let profile = try find(query, in: context.container)
            guard !profile.isBuiltIn else {
                throw ControlError.invalid("“\(profile.displayName)” is built in and cannot be deleted.",
                                           next: "glyvox profiles reset \(ReadinessChecks.quoted(profile.displayName))")
            }
            if !targets.contains(where: { $0.id == profile.id }) { targets.append(profile) }
        }
        let removed: [JSONValue] = targets.map { profile in
            ["id": .string(profile.id.uuidString), "name": .string(profile.displayName),
             "rules": .int(store.appRules.filter { $0.profileID == profile.id }.count),
             "wasActive": .bool(store.activeProfileID == profile.id),
             "shortcuts": .int(context.container.settings.profileHotkeys.filter { $0.profileID == profile.id }.count)]
        }
        if !context.isDryRun {
            for profile in targets { store.remove(id: profile.id) }
            try checkSaved(context)
        }
        return ControlResult(["removed": .array(removed)])
    }

    private static func apply(_ arguments: ControlArguments, to profile: inout RefinementProfile,
                              _ container: AppContainer) throws(ControlError) {
        if let text = arguments.string("instructions") { profile.instructions = text }
        if let text = arguments.string("task") { profile.task = text }
        if let refine = arguments.bool("refine") { profile.usesLLM = refine }
        if let send = arguments.bool("send-automatically") { profile.sendsAutomatically = send }
        if let review = arguments.bool("review") { profile.reviewBeforePasting = review }
        if let model = arguments.string("speech-model") {
            profile.speechModel = model == "default" ? nil
                : ProfileSpeechModel(config: try SpeechModelResolver(container).resolve(model).config)
        }
        if let symbol = arguments.string("symbol") {
            guard NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil else {
                throw .invalid("“\(symbol)” is not an SF Symbol name.")
            }
            profile.symbol = symbol
        }
        let file = arguments.string("file")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = arguments.string("send-to") ?? profile.output?.kind.rawValue ?? "default"
        switch kind {
        case "file":
            // Only the shape of the path: looking at the folder could make macOS ask for access.
            let path = file ?? (profile.output?.kind == .file ? profile.output?.filePath : nil) ?? ""
            guard path.hasPrefix("/"), !path.hasSuffix("/"), !path.contains("\0") else {
                throw .invalid("--send-to file needs --file with the full path of a file.")
            }
            profile.output = ProfileOutput(kind: .file, filePath: path)
        default:
            guard file == nil else { throw .invalid("--file works with --send-to file.") }
            profile.output = kind == "cursor" ? .cursor : kind == "copy" ? .copy : nil
        }
    }

    private static func copy(_ source: RefinementProfile, named name: String) -> RefinementProfile {
        var copy = source
        copy.id = UUID()
        copy.name = name
        copy.nameIsCustom = true
        copy.isBuiltIn = false
        // As in the app, a copy starts without it.
        copy.reviewBeforePasting = false
        return copy
    }

    private static func freeName(_ typed: String, _ container: AppContainer) throws(ControlError) -> String {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw .invalid("A profile needs a name.") }
        if let other = named(name, container) { throw taken(other.displayName) }
        return name
    }

    private static func named(_ name: String, _ container: AppContainer) -> RefinementProfile? {
        let key = ControlMatch.key(name)
        return container.profiles.profiles.first { ControlMatch.key($0.displayName) == key || ControlMatch.key($0.name) == key }
    }

    private static func taken(_ name: String) -> ControlError {
        .invalid("A profile named “\(name)” already exists.", next: "glyvox profiles show \(ReadinessChecks.quoted(name))")
    }

    static func checkSaved(_ context: ControlContext) throws(ControlError) {
        guard context.container.profiles.persistenceError == nil else {
            throw ControlError(.internal, "The change is in use but could not be saved to disk. Check free space and folder access.",
                               next: "glyvox doctor --retry")
        }
    }

    // MARK: Files

    private static let fileKind = "glyvox-profiles"

    private static func export(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let names = context.arguments.strings("profile")
        var chosen: [RefinementProfile] = names.isEmpty ? container.profiles.profiles : []
        for name in names {
            let profile = try find(name, in: container)
            if !chosen.contains(where: { $0.id == profile.id }) { chosen.append(profile) }
        }
        let profiles = JSONValue.array(chosen.map { .object(content($0, container)) })
        let file: JSONValue = ["kind": .string(fileKind), "version": 1, "profiles": profiles]
        var result = ControlResult(["profiles": profiles])
        result.artifacts = [ControlArtifact(name: "profiles.json", text: file.text(pretty: true) + "\n")]
        return result
    }

    private struct Plan {
        var profile: RefinementProfile
        var action: String
    }

    /// Everything is checked before the first profile is written.
    private static func importProfiles(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        let store = container.profiles
        guard let file = try? JSONDecoder().decode(JSONValue.self, from: Data(context.arguments.required("file").utf8)).objectValue,
              file["kind"]?.stringValue == fileKind, let entries = file["profiles"]?.arrayValue else {
            throw ControlError.invalid("That is not a file from “glyvox profiles export”.")
        }
        guard file["version"]?.intValue == 1 else { throw ControlError.invalid("A newer version of Glyvox exported that file.") }
        let conflict = context.arguments.string("on-conflict") ?? "error"
        var used = Set(store.profiles.flatMap { [ControlMatch.key($0.displayName), ControlMatch.key($0.name)] })
        var seen = Set<String>()
        var plans: [Plan] = []
        for entry in entries {
            let values = try profileArguments(entry)
            let name = try values.required("name").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(ControlMatch.key(name)).inserted else {
                throw ControlError.invalid("Every profile in the file needs a name of its own.")
            }
            var profile = RefinementProfile(name: name, instructions: "")
            profile.nameIsCustom = true
            guard let existing = named(name, container) else {
                try apply(values, to: &profile, container)
                used.insert(ControlMatch.key(name))
                plans.append(Plan(profile: profile, action: "created"))
                continue
            }
            var replacement = existing
            replacement.output = nil
            try apply(values, to: &replacement, container)
            if replacement == existing || conflict == "skip" {
                plans.append(Plan(profile: existing, action: "skipped"))
            } else if conflict == "replace" {
                plans.append(Plan(profile: replacement, action: "replaced"))
            } else if conflict == "rename" {
                try apply(values, to: &profile, container)
                var number = 2
                while !used.insert(ControlMatch.key("\(name) \(number)")).inserted { number += 1 }
                profile.name = "\(name) \(number)"
                plans.append(Plan(profile: profile, action: "renamed"))
            } else {
                throw ControlError(.invalidArgument, "A profile named “\(existing.displayName)” already exists. Choose what to do with --on-conflict.",
                                   details: ["name": .string(existing.displayName)])
            }
        }
        for plan in plans {
            switch plan.action {
            case "created", "renamed": store.add(plan.profile)
            case "replaced": store.update(plan.profile)
            default: break
            }
        }
        try checkSaved(context)
        return ControlResult(["imported": .array(plans.map {
            ["id": .string($0.profile.id.uuidString), "name": .string($0.profile.displayName), "action": .string($0.action)]
        })])
    }

    /// An exported profile as the options `apply` reads, checked like typed ones.
    private static func profileArguments(_ entry: JSONValue) throws(ControlError) -> ControlArguments {
        guard let entry = entry.objectValue else { throw .invalid("A profile in the file is not readable.") }
        let keys = ["refine": "refine", "instructions": "instructions", "task": "task", "speechModel": "speech-model", "sendTo": "send-to",
                    "file": "file", "sendAutomatically": "send-automatically", "review": "review", "symbol": "symbol"]
        var values: [String: JSONValue] = [:]
        for (name, option) in keys {
            if let value = entry[name], value != .null { values[option] = value }
        }
        // A replacement must also clear what the file leaves out.
        if values["speech-model"] == nil { values["speech-model"] = "default" }
        if values["send-to"] == nil { values["send-to"] = "default" }
        guard let spec = CommandCatalog.command("profiles edit") else { throw ControlError(.internal, "The catalog has no profile options.") }
        values["profile"] = "imported"
        values = try CommandValidator.validate(values, for: spec)
        values["name"] = entry["name"]
        return ControlArguments(values: values)
    }
}
