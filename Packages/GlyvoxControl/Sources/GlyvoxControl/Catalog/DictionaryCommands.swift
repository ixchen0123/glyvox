extension CommandCatalog {
    private static let entry = Shared.item("entry", "Term or entry ID.")
    private static let misheard = ParameterSpec("misheard", .list([]), "Spellings to replace with the term. One Chinese, Japanese or Korean character is ignored.")
    private static let caseSensitive = ParameterSpec("case-sensitive", .toggle, "Match misheard spellings exactly.")

    static let dictionary: [CommandSpec] = [
        CommandSpec("dictionary list", "List vocabulary terms.",
                    options: [ParameterSpec("search", .string, "Only entries that contain this text.")],
                    result: "entries[]: id, term, misheard[], caseSensitive"),
        CommandSpec("dictionary add", "Add a term with the spellings it is misheard as.",
                    arguments: [Shared.item("term", "Preferred spelling.")], options: [misheard, caseSensitive],
                    result: "entry", examples: ["glyvox dictionary add Glyvox --misheard \"Cliff Ox,Glee Vox\""]),
        CommandSpec("dictionary edit", "Change an entry; what you leave out stays.", arguments: [entry],
                    options: [ParameterSpec("term", .string, "New preferred spelling."), misheard, caseSensitive],
                    result: "entry"),
        CommandSpec("dictionary remove", "Remove entries.",
                    arguments: [Shared.item("entry", "Terms or entry IDs.", repeats: true)],
                    result: "removed[]: id, term", flags: .destructive),
        CommandSpec("dictionary export", "Export the dictionary as JSON.",
                    options: [Shared.output("File to write."), Shared.overwrite], result: "entries[], files[]"),
        CommandSpec("dictionary import", "Import entries exported by this command.",
                    arguments: [ParameterSpec("file", .textFile, "Exported file, or - for stdin.", required: true)],
                    options: [ParameterSpec("on-conflict", .choice(["error", "skip", "merge", "replace"]),
                                            "What to do when a term exists.", defaultText: "merge")],
                    result: "imported[]: id, term, action (created, merged, replaced, skipped)"),
    ]
}
