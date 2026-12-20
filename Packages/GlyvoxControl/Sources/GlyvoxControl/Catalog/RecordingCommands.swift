extension CommandCatalog {
    static let recording: [CommandSpec] = [
        CommandSpec("dictate start", "Start dictating, as the shortcut does.", options: [
            ParameterSpec("profile", .string, "Profile for this dictation only.", defaultText: "the active profile"),
        ], result: "state, profile", flags: .usesMicrophone,
           notes: "The text goes to the app in front, like any dictation. The recording window always shows."),
        CommandSpec("dictate stop", "Stop dictating and wait for the text.",
                    options: [ParameterSpec("detach", .flag, "Return without waiting for the text.")],
                    result: "state, text, delivered", flags: .streams),
        CommandSpec("dictate cancel", "Discard the dictation in progress.", result: "state"),
        CommandSpec("dictate last", "Show the last completed dictation.", result: "text, createdAt, delivered"),
        CommandSpec("record start", "Start a recording in Transcribe.",
                    options: [ParameterSpec("title", .string, "Title of the recording."),
                              ParameterSpec("microphone", .toggle, "Record the microphone.", defaultText: "on"),
                              ParameterSpec("app", .string, "Also record this app's sound: an ID from record sources.")],
                    result: "state, startedAt", flags: .usesMicrophone),
        CommandSpec("record stop", "Stop and save the recording.",
                    options: [ParameterSpec("transcribe", .flag, "Queue it for transcription and return the job.")],
                    result: "transcript: id, title, durationSeconds; job", flags: .streams),
        CommandSpec("record status", "Show the recording in progress.",
                    result: "state, title, startedAt, elapsedSeconds, sources[]"),
        CommandSpec("record sources", "List apps whose sound can be recorded.",
                    result: "available, sources[]: id, name"),
    ]
}
