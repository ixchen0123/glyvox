extension Shared {
    static let speakerCount = ParameterSpec("speaker-count", .integer(1...12), "How many people speak, with --speakers.",
                                            defaultText: "worked out from the audio")
}

extension CommandCatalog {
    private static let job = Shared.item("job", "Job ID, or its first characters.")

    static let transcription: [CommandSpec] = [
        CommandSpec("transcribe", "Transcribe audio or video files, or every one in a folder.",
                    arguments: [ParameterSpec("path", .inputFiles, "Files or folders.", required: true, repeats: true)],
                    options: [Shared.profile, Shared.model, Shared.language, Shared.refine, Shared.timestamps,
                              Shared.speakers, Shared.speakerCount, Shared.format, Shared.outputFolder,
                              ParameterSpec("recursive", .flag, "Include folders inside folders.", clientOnly: true),
                              ParameterSpec("keep", .choice(["all", "text", "none"]),
                                            "What stays in Glyvox afterwards: transcript and audio, the transcript, or nothing.",
                                            defaultText: "all"),
                              Shared.detach, Shared.overwrite],
                    result: "job: id, state, waiting, items[]: name, state, transcript, text, durationSeconds, notice, gaps[], error; files[]",
                    flags: .streams,
                    notes: "Prints the job ID to stderr first. Control-C cancels the job; losing the connection does not. When a service refuses the files and only a person can help, it ends with 5 or 6: finished files are written, and the others wait in the job. Never inserts, sends or runs a script.",
                    examples: ["glyvox transcribe interview.m4a --profile Meeting --format txt,srt --output-dir out",
                               "glyvox transcribe recordings --recursive --detach --json"]),
        CommandSpec("jobs list", "List transcription jobs, newest first.",
                    options: [ParameterSpec("state", .list(["queued", "running", "paused", "done", "failed", "cancelled"]),
                                            "Only jobs in these states."), Shared.limit],
                    result: "jobs[]: id, state, createdAt, itemCount, doneCount, failedCount, waiting"),
        CommandSpec("jobs show", "Show a job and each of its files.", arguments: [job],
                    result: "job: id, state, createdAt, profile, waiting (reason, message, needsPerson, nextTry), items[]: id, name, state, transcript, error (code, message, reason)"),
        CommandSpec("jobs wait", "Wait for a job and collect its results.", arguments: [job],
                    options: [Shared.format, Shared.timestamps, Shared.outputFolder, Shared.overwrite,
                              ParameterSpec("timeout", .integer(1...86_400), "Seconds to wait before giving up; the job goes on.")],
                    result: "job; files[]", flags: .streams),
        CommandSpec("jobs cancel", "Stop a job. Finished files keep their results.", arguments: [job], result: "job, notice"),
        CommandSpec("jobs resume", "Continue a cancelled job, or one whose files wait. A paused one goes on by itself.", arguments: [job], result: "job, requeued"),
        CommandSpec("jobs retry", "Queue a job's failed and cancelled files again, and continue the ones that wait.", arguments: [job],
                    options: [ParameterSpec("without-speakers", .flag, "Finish files whose speaker identification failed, without speakers.")],
                    result: "job, requeued"),
        CommandSpec("jobs export", "Write a finished job's results again, in any format.", arguments: [job],
                    options: [Shared.format, Shared.timestamps, Shared.outputFolder, Shared.overwrite],
                    result: "job; files[]"),
        CommandSpec("jobs remove", "Forget a job and any results only it holds. Transcripts stay.", arguments: [job],
                    result: "removed[]: id, itemCount, results, retryFiles, kept", flags: .destructive),
    ]
}
