extension CommandCatalog {
    public static let cleanupScopes = ["history", "audio", "history-and-audio", "reset-app"]

    private static let key = Shared.item("key", "Setting key, such as appearance.theme.")

    static let settings: [CommandSpec] = [
        CommandSpec("settings list", "List settings with their values.",
                    options: [ParameterSpec("section", .string, "Only keys that start with this word."),
                              ParameterSpec("changed", .flag, "Only settings that differ from their default.")],
                    result: "settings[]: key, value, default, changed"),
        CommandSpec("settings get", "Show one setting's value.", arguments: [key], result: "key, value, default, changed"),
        CommandSpec("settings set", "Change a setting.",
                    arguments: [key, ParameterSpec("value", .text, "New value.", required: true)],
                    result: "key, value, previous, note",
                    examples: ["glyvox settings set appearance.theme dark",
                               "glyvox settings set shortcut.dictation control+option+space"]),
        CommandSpec("settings reset", "Restore settings to their defaults.",
                    arguments: [Shared.item("key", "Setting keys.", repeats: true)],
                    result: "settings[]: key, value, previous"),
        CommandSpec("settings describe", "Explain settings: type, allowed values and default.",
                    arguments: [ParameterSpec("key", .string, "Setting key or the start of one.", defaultText: "all")],
                    result: "settings[]: key, summary, type, choices[], minimum, maximum, default, writable"),
        CommandSpec("microphones list", "List microphones and mark the chosen one.",
                    result: "selected, microphones[]: id, name, transport, channels, selected, available"),
        CommandSpec("microphones use", "Choose a microphone.",
                    arguments: [Shared.item("microphone", "Microphone name or ID, or default for the system's choice.")],
                    options: [ParameterSpec("channel", .integer(1...64), "Input channel of a multichannel device.")],
                    result: "microphone"),
        CommandSpec("permissions", "Report macOS permissions. Never asks for one.",
                    result: "permissions[]: id, name, state (granted, denied, notDetermined), next"),
        CommandSpec("cleanup preview", "Report what a cleanup would remove.",
                    arguments: [ParameterSpec("scope", .choice(cleanupScopes), "What to clean up.", required: true)],
                    result: "scope, items[]: kind, count, bytes"),
        CommandSpec("cleanup request", "Open the app's own confirmation for a cleanup. Only a person can confirm it.",
                    arguments: [ParameterSpec("scope", .choice(cleanupScopes), "What to clean up.", required: true)],
                    result: "scope, requested", flags: .confirmInApp),
        CommandSpec("experiments list", "List experimental features.",
                    result: "experiments[]: id, name, summary, enabled"),
        CommandSpec("experiments set", "Turn an experimental feature on or off.",
                    arguments: [Shared.item("experiment", "Feature ID."),
                                ParameterSpec("state", .choice(["on", "off"]), "New state.", required: true)],
                    result: "experiment"),
    ]
}
