import Foundation
import Synchronization

/// Everything the tool touches outside its own logic, so tests can stand in for it.
public struct CommandEnvironment: Sendable {
    public var currentDirectory: URL
    public var version: String
    /// False when the text did not get out, such as on a full disk. A reader that has seen
    /// enough and closed the pipe is no failure.
    public var writeOutput: @Sendable (Data) -> Bool
    public var writeError: @Sendable (Data) -> Void
    public var readInput: @Sendable () throws -> Data
    public var readSecret: @Sendable () throws -> String
    public var inputIsTerminal: Bool
    public var errorIsTerminal: Bool
    public var outputIsTerminal: Bool
    /// Connects, starting the app when the switch is on and it is not running.
    public var connect: @Sendable () throws(ControlError) -> ControlConnection
    public var staging: ControlStaging
    /// Commands that never reach the app.
    public var runLocally: @Sendable (ParsedCommand) throws(ControlError) -> ControlResult
    /// What only the tool knows, added to `doctor`.
    public var describeClient: @Sendable () -> JSONValue

    public init(currentDirectory: URL, version: String, writeOutput: @escaping @Sendable (Data) -> Bool,
                writeError: @escaping @Sendable (Data) -> Void, readInput: @escaping @Sendable () throws -> Data,
                readSecret: @escaping @Sendable () throws -> String, inputIsTerminal: Bool, errorIsTerminal: Bool, outputIsTerminal: Bool = false,
                connect: @escaping @Sendable () throws(ControlError) -> ControlConnection, staging: ControlStaging,
                runLocally: @escaping @Sendable (ParsedCommand) throws(ControlError) -> ControlResult,
                describeClient: @escaping @Sendable () -> JSONValue) {
        self.currentDirectory = currentDirectory
        self.version = version
        self.writeOutput = writeOutput
        self.writeError = writeError
        self.readInput = readInput
        self.readSecret = readSecret
        self.inputIsTerminal = inputIsTerminal
        self.errorIsTerminal = errorIsTerminal
        self.outputIsTerminal = outputIsTerminal
        self.connect = connect
        self.staging = staging
        self.runLocally = runLocally
        self.describeClient = describeClient
    }
}

/// One run of the tool: parse, stage, ask the app, write files, print.
public final class CommandRunner: Sendable {
    private struct State {
        var client: ControlClient?
        var interrupted = false
        var staged: [String] = []
        /// The transcription job this command works on, once the app has named it.
        var job: String?
    }

    private let environment: CommandEnvironment
    private let state = Mutex(State())

    public init(environment: CommandEnvironment) { self.environment = environment }

    public func run(_ words: [String]) -> ControlExitCode {
        let invocation: ParsedInvocation
        do throws(UsageError) {
            invocation = try CommandLineParser.parse(words)
        } catch {
            return report(error.error, command: error.command, global: error.global)
        }
        switch invocation {
        case .help(let path, let global):
            let commands = CommandCatalog.commands(under: path).map(CommandCatalog.json)
            guard print(global.json ? envelope("commands", data: ["commands": .array(commands)]) : HelpText.text(for: path)) else {
                return unprinted(next: nil)
            }
            return .success
        case .command(let command):
            do throws(ControlError) {
                return try run(command)
            } catch {
                return report(explained(error, command: command), command: command.spec.id, global: command.global)
            }
        }
    }

    /// What the caller can still do. A job outlives the command that waits for it, so an
    /// error names the job and never leads to a second transcription (AD-359).
    private func explained(_ error: ControlError, command: ParsedCommand) -> ControlError {
        let (interrupted, job) = state.withLock { ($0.interrupted, $0.job) }
        var error = error
        if interrupted, error.code != .cancelled { (error.code, error.message) = (.cancelled, "Interrupted.") }
        if let job, error.details["job"] == nil { error.details["job"] = ["id": .string(job)] }
        let mayHaveRun = error.details[ControlError.mayHaveRun] == true
        // While the switch is off, no other command would be answered either.
        guard interrupted || mayHaveRun, error.code != .cliDisabled else { return error }
        let transcribes = command.spec.id == "transcribe" || command.spec.id == "transcripts transcribe"
        let given = command.spec.id == "jobs wait" ? command.values["job"]?.stringValue : nil
        if let id = job ?? given {
            // Control-C cancels the job only for the command that started it.
            error.details["next"] = .string(interrupted && transcribes ? "glyvox jobs resume \(id)"
                : collecting(id, with: "wait", for: command, overwrite: command.flag("overwrite")))
        } else if transcribes, mayHaveRun {
            error.details["next"] = "glyvox jobs list"
        } else if mayHaveRun, ["dictate stop", "dictate recordings retry"].contains(command.spec.id) {
            // The text may already be pasted, in a file or with a script, so look before using it.
            error.details["next"] = "glyvox dictate last"
        }
        return error
    }

    /// `jobs wait` or `jobs export` for this job, with the output options this command was given.
    /// Without `toFolder`, that command prints the results.
    private func collecting(_ job: String, with verb: String, for command: ParsedCommand, toFolder: Bool = true, overwrite: Bool) -> String {
        var words = ["glyvox jobs", verb, Self.quoted(job)]
        let formats = command.strings("format")
        if !formats.isEmpty { words.append("--format \(formats.joined(separator: ","))") }
        if command.flag("timestamps") { words.append("--timestamps") }
        guard toFolder else { return words.joined(separator: " ") }
        if let folder = command.values["output-dir"]?.stringValue { words.append("--output-dir \(Self.quoted(folder))") }
        if overwrite { words.append("--overwrite") }
        return words.joined(separator: " ")
    }

    /// One shell word, in quotes only where the shell would read it as something else.
    static func quoted(_ word: String) -> String {
        let plain = !word.isEmpty && word.allSatisfy { $0.isLetter || $0.isNumber || "/._-+@%,:".contains($0) }
        return plain ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Control-C. Returns false when there is nothing to stop, so the caller may exit at once.
    public func interrupt() -> Bool {
        let client = state.withLock { state -> ControlClient? in
            // A second Control-C does not wait.
            guard !state.interrupted else { return nil }
            state.interrupted = true
            return state.client
        }
        guard let client else {
            removeStaged()
            return false
        }
        DispatchQueue.global().async {
            client.cancel()
            DispatchQueue.global().asyncAfter(deadline: .now() + ControlProtocol.cancelTimeoutSeconds) { client.close() }
        }
        return true
    }

    private func run(_ command: ParsedCommand) throws(ControlError) -> ControlExitCode {
        let spec = command.spec
        if spec.flags.contains(.local) {
            return try finish(environment.runLocally(command), command: command)
        }
        let inputs = try preflight(command)
        var args = try textArguments(command)
        let connection = try environment.connect()
        defer { removeStaged() }
        for (name, items) in inputs { args[name] = .array(try stage(items)) }
        let client = ControlClient(connection: connection)
        let stopped = state.withLock { state in
            state.client = client
            return state.interrupted
        }
        guard !stopped else { throw ControlError(.cancelled, "Interrupted.") }
        defer { client.close() }
        var result = try client.perform(command: spec.id, args: args, version: environment.version) { event in
            if let job = event.data?["job"]?.stringValue { state.withLock { $0.job = $0.job ?? job } }
            show(event, style: command.global.progress)
        }
        if spec.id == "doctor" { result.data["client"] = environment.describeClient() }
        return try finish(result, command: command)
    }

    /// Finds the inputs and refuses outputs that exist, before any work starts.
    private func preflight(_ command: ParsedCommand) throws(ControlError) -> [String: [InputExpansion.Item]] {
        let spec = command.spec
        let writer = OutputWriter(overwrite: command.flag("overwrite"))
        var inputs: [String: [InputExpansion.Item]] = [:]
        for parameter in spec.parameters where parameter.kind == .inputFiles {
            let paths = command.strings(parameter.name)
            guard !paths.isEmpty else { continue }
            inputs[parameter.key] = try InputExpansion.expand(paths, recursive: command.flag("recursive"),
                                                              currentDirectory: environment.currentDirectory)
        }
        if let file = outputFile(command) {
            try writer.check(file)
            try OutputWriter.checkFolder(file.deletingLastPathComponent())
        }
        if let folder = outputFolder(command) {
            if command.flag("detach") {
                throw .invalid("--detach returns before there are results. Collect them with “jobs wait <job> --output-dir”.")
            }
            let formats = command.strings("format").isEmpty ? ["txt"] : command.strings("format")
            for item in inputs.values.joined() {
                for format in formats { try writer.check(OutputWriter.destination("\(item.output).\(format)", in: folder)) }
            }
            try OutputWriter.checkFolder(folder)
        }
        return inputs
    }

    private func outputFile(_ command: ParsedCommand) -> URL? {
        location(command) { $0 == .outputFile }
    }

    private func outputFolder(_ command: ParsedCommand) -> URL? {
        location(command) { $0 == .outputFolder }
    }

    private func location(_ command: ParsedCommand, _ matches: (ParameterKind) -> Bool) -> URL? {
        guard let parameter = command.spec.parameters.first(where: { matches($0.kind) }),
              let path = command.values[parameter.name]?.stringValue else { return nil }
        return InputExpansion.resolve(path, in: environment.currentDirectory)
    }

    private func textArguments(_ command: ParsedCommand) throws(ControlError) -> [String: JSONValue] {
        let spec = command.spec
        var args: [String: JSONValue] = [:]
        for parameter in spec.parameters where !parameter.clientOnly {
            guard let value = command.values[parameter.name] else { continue }
            switch parameter.kind {
            case .inputFiles: break
            case .textFile:
                let text = try readText(value.stringValue ?? "")
                // The text must also fit the argument it stands for.
                if let target = spec.parameters.first(where: { $0.key == parameter.key }) {
                    args[parameter.key] = try CommandValidator.check(.string(text), parameter: target, label: "--\(parameter.name)")
                }
                // The app gets the text without the name of its file. An option that was given comes later and wins.
                if value.stringValue?.lowercased().hasSuffix(".csv") == true, spec.options.contains(where: { $0.name == "csv" }) { args["csv"] = true }
            case .path:
                args[parameter.key] = .string(InputExpansion.resolve(value.stringValue ?? "", in: environment.currentDirectory).path)
            default: args[parameter.key] = value
            }
        }
        for parameter in spec.parameters where parameter.readsStdin && args[parameter.key] == nil {
            guard !environment.inputIsTerminal else {
                throw .invalid("“\(spec.id)” needs <\(parameter.name)>, or text on stdin.", next: "glyvox help \(spec.id)")
            }
            args[parameter.key] = try CommandValidator.check(.string(readText("-")), parameter: parameter, label: "stdin")
        }
        if spec.flags.contains(.readsSecret) {
            let secret = (try? environment.readSecret())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            args[CommandValidator.secretKey] = try CommandValidator.checkSecret(.string(secret))
        }
        return args
    }

    private func readText(_ path: String) throws(ControlError) -> String {
        let data: Data
        if path == "-" {
            guard let input = try? environment.readInput() else { throw ControlError(.internal, "stdin could not be read.") }
            data = input
        } else {
            let file = InputExpansion.resolve(path, in: environment.currentDirectory)
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= ControlProtocol.maximumRequestBytes else { throw .invalid("“\(file.lastPathComponent)” is larger than 1 MB.") }
            guard let contents = try? Data(contentsOf: file) else { throw .notFound("readable file", path) }
            data = contents
        }
        guard data.count <= ControlProtocol.maximumRequestBytes else { throw .invalid("The text is larger than 1 MB.") }
        guard let text = TextFile.text(in: data) else { throw .invalid("The text is not UTF-8 or UTF-16.") }
        // An agent's empty stdin must not pass for an intentional empty text.
        if path == "-", text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw .invalid("No text arrived on stdin.") }
        return text
    }

    private func stage(_ items: [InputExpansion.Item]) throws(ControlError) -> [JSONValue] {
        var staged: [JSONValue] = []
        for item in items {
            do {
                let name = try environment.staging.add(item.file)
                state.withLock { $0.staged.append(name) }
                let bytes = (try? item.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                staged.append(try JSONValue(encoding: StagedInput(staged: name, name: item.file.lastPathComponent,
                                                                  output: item.output, bytes: bytes)))
            } catch {
                guard !FileCloner.isDiskFull(error) else {
                    throw ControlError(.internal, "The disk has no room for a copy of “\(item.file.lastPathComponent)”. Free some space, then try again.",
                                       details: ["path": .string(item.file.path)])
                }
                throw ControlError(.notFound, "“\(item.file.lastPathComponent)” could not be read.",
                                   details: ["path": .string(item.file.path)])
            }
        }
        return staged
    }

    /// Inputs the app accepted have already moved out of staging; this clears refused ones.
    private func removeStaged() {
        let names = state.withLock { state in
            defer { state.staged = [] }
            return state.staged
        }
        for name in names { environment.staging.remove(name) }
    }

    private func finish(_ result: ControlResult, command: ParsedCommand) throws(ControlError) -> ControlExitCode {
        if let error = result.stopped { return try stop(error, with: result, command: command) }
        var data = result.data
        var text = result.text
        if !result.artifacts.isEmpty {
            defer { for name in result.artifacts.compactMap(\.staged) { environment.staging.remove(name) } }
            let written = try write(result.artifacts, command: command, job: result.data["job"]?["id"]?.stringValue)
            if let written {
                data["files"] = .array(written.map { ["path": .string($0.path)] })
                text = written.map(\.path).joined(separator: "\n")
            } else {
                data["files"] = .array(result.artifacts.map { ["name": .string($0.name), "text": .optional($0.text)] })
                text = text ?? inline(result.artifacts)
            }
        } else if result.partial, command.spec.parameters.contains(where: { $0.kind == .outputFolder }) {
            // Files were asked for and none came.
            data["files"] = []
        }
        guard print(command.global.json ? envelope(command.spec.id, data: data) : text ?? HumanOutput.text(data)) else {
            return unprinted(next: again(result, command: command))
        }
        return result.partial ? .partialFailure : .success
    }

    /// Some files of the job still wait, and the command does not. What is finished is delivered all
    /// the same, and the error names the job, those results and what continues it (AD-431).
    private func stop(_ error: ControlError, with result: ControlResult, command: ParsedCommand) throws(ControlError) -> ControlExitCode {
        var error = error
        error.details.merge(result.data) { own, _ in own }
        var text = result.text
        var collects = true, replaces = command.flag("overwrite")
        error.details["files"] = []
        if !result.artifacts.isEmpty {
            defer { for name in result.artifacts.compactMap(\.staged) { environment.staging.remove(name) } }
            if let targets = try targets(result.artifacts, command: command) {
                let (written, failures) = put(targets, overwrite: replaces)
                error.details["files"] = .array(written.map { ["path": .string($0.path)] })
                text = written.map(\.path).joined(separator: "\n")
                if let first = failures.first?.error {
                    error.details["unwritten"] = Self.unwritten(failures)
                    error.message += " Some finished files could not be written. " + first.message
                    collects = first.code == .invalidArgument || !first.isLasting
                }
                // Only this command's own files may be replaced without asking.
                replaces = replaces || !written.isEmpty && !failures.contains { $0.error.code == .invalidArgument }
            } else {
                error.details["files"] = .array(result.artifacts.map { ["name": .string($0.name), "text": .optional($0.text)] })
                text = text ?? inline(result.artifacts)
            }
        }
        if let job = result.data["job"]?["id"]?.stringValue {
            let collect = collecting(job, with: "wait", for: command, toFolder: collects, overwrite: replaces)
            if error.next == nil { error.details["next"] = .string(collect) } else { error.message += " Then collect all results with: \(collect)" }
        }
        if !command.global.json, let text, !text.isEmpty { _ = print(text) }
        return report(error, command: command.spec.id, global: command.global)
    }

    /// The command did its work and only its answer is lost, so success would hide that and
    /// repeating the command could do the work twice (AD-359).
    private func unprinted(next: String?) -> ControlExitCode {
        let lines = ["glyvox: The result could not be written to stdout. The command itself has finished, so check before repeating it."]
            + (next.map { ["Next: \($0)"] } ?? [])
        environment.writeError(Data((lines.joined(separator: "\n") + "\n").utf8))
        return .failure
    }

    /// The command that reads a job's result again, for a command that has one.
    private func again(_ result: ControlResult, command: ParsedCommand) -> String? {
        guard let job = result.data["job"]?["id"]?.stringValue else { return nil }
        let returnsTexts = ["transcribe", "transcripts transcribe", "jobs wait", "jobs export"].contains(command.spec.id)
        guard returnsTexts, !command.flag("detach"), outputFolder(command) == nil else { return "glyvox jobs show \(Self.quoted(job))" }
        return collecting(job, with: "wait", for: command, overwrite: false)
    }

    /// Nil when the caller named no place, so texts go to stdout. `job` holds these results,
    /// so a failure points to them instead of to another transcription.
    private func write(_ artifacts: [ControlArtifact], command: ParsedCommand, job: String?) throws(ControlError) -> [URL]? {
        guard let targets = try targets(artifacts, command: command) else { return nil }
        let (written, failures) = put(targets, overwrite: command.flag("overwrite"))
        guard var failure = failures.first?.error else { return written }
        failure.details["written"] = .strings(written.map(\.path))
        failure.details["unwritten"] = Self.unwritten(failures)
        if let job {
            // Only a file that was already there is refused as an invalid argument.
            let isInTheWay = failures.contains { $0.error.code == .invalidArgument }
            let isLasting = !isInTheWay && failure.isLasting
            failure.message = "The transcription is finished, so do not run it again. " + (isInTheWay
                ? "A file or folder with the name of a result already exists. Write the results to another folder, or add --overwrite if that file may be replaced."
                : failure.message)
            if isLasting {
                failure.message += " Then run jobs export with --output-dir. Without it, the results are only printed."
                if Self.onlyOwnFilesAreInTheWay(written: written, unwritten: failures.map(\.file)) {
                    failure.message += " To use the same folder again, also add --overwrite: it replaces the files that this command has just written."
                }
            }
            failure.details["job"] = ["id": .string(job)]
            // The files written just now may be replaced; one from before is the caller's to judge.
            // A folder that takes no files is left out, since writing there would only fail again.
            failure.details["next"] = .string(collecting(job, with: "export", for: command, toFolder: !isLasting,
                                                         overwrite: command.flag("overwrite") || !isInTheWay && !written.isEmpty))
        }
        throw failure
    }

    private typealias Unwritten = (file: URL, error: ControlError)

    /// Where each result goes. Nil when the caller named no place.
    private func targets(_ artifacts: [ControlArtifact], command: ParsedCommand) throws(ControlError) -> [(ControlArtifact, URL)]? {
        if let file = outputFile(command) { return artifacts.prefix(1).map { ($0, file) } }
        guard let folder = outputFolder(command) else { return nil }
        var list: [(ControlArtifact, URL)] = []
        for artifact in artifacts { list.append((artifact, try OutputWriter.destination(artifact.name, in: folder))) }
        return list
    }

    /// Writes as many as it can; one that fails does not stop the rest.
    private func put(_ targets: [(ControlArtifact, URL)], overwrite: Bool) -> (written: [URL], failures: [Unwritten]) {
        let writer = OutputWriter(overwrite: overwrite)
        var written: [URL] = []
        var failures: [Unwritten] = []
        for (artifact, file) in targets {
            do throws(ControlError) {
                if let staged = artifact.staged {
                    try writer.copy(environment.staging.url(for: staged), to: file)
                } else {
                    try writer.write(artifact.text ?? "", to: file)
                }
                written.append(file)
            } catch {
                failures.append((file, error))
            }
        }
        return (written, failures)
    }

    private static func unwritten(_ failures: [Unwritten]) -> JSONValue {
        .array(failures.map {
            ["path": .string($0.file.path), "code": .string($0.error.code.rawValue), "message": .string($0.error.message)]
        })
    }

    /// Whether writing everything to the same folder again would replace just what this command wrote.
    /// A place that cannot be looked at, such as a disk that is gone, may hold somebody's file.
    private static func onlyOwnFilesAreInTheWay(written: [URL], unwritten: [URL]) -> Bool {
        var info = stat()
        return !written.isEmpty && written.allSatisfy { lstat($0.path, &info) == 0 }
            && unwritten.allSatisfy { lstat($0.path, &info) != 0 && errno == ENOENT }
    }

    private func inline(_ artifacts: [ControlArtifact]) -> String {
        let texts = artifacts.compactMap { artifact in artifact.text.map { (artifact.name, $0) } }
        guard texts.count > 1 else { return texts.first?.1 ?? "" }
        return texts.map { "==> \($0.0) <==\n\($0.1)" }.joined(separator: "\n\n")
    }

    private func show(_ event: ControlEvent, style: ProgressStyle) {
        if style == .json {
            if let line = try? ControlLine.encode(event) { environment.writeError(line) }
            return
        }
        let isNotice = event.event != "progress"
        let showsProgress = style == .text || style == .auto && environment.errorIsTerminal
        guard isNotice || showsProgress, let message = event.message else { return }
        let percent = event.fraction.map { " \(Int(($0 * 100).rounded(.down)))%" } ?? ""
        // Progress rewrites its own line on a terminal; notices stay.
        let live = environment.errorIsTerminal
        let line = (live ? "\r\u{1B}[K" + HumanOutput.printable(message) : message) + percent + (live && !isNotice ? "" : "\n")
        environment.writeError(Data(line.utf8))
    }

    private func envelope(_ command: String, data: [String: JSONValue]) -> String {
        JSONValue.object(["schema": .int(ControlProtocol.outputSchema), "command": .string(command), "data": .object(data)])
            .text(pretty: true)
    }

    private func print(_ text: String) -> Bool {
        if environment.errorIsTerminal { environment.writeError(Data("\r\u{1B}[K".utf8)) }
        let text = environment.outputIsTerminal ? HumanOutput.printable(text) : text
        return environment.writeOutput(Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
    }

    private func report(_ error: ControlError, command: String, global: GlobalOptions) -> ControlExitCode {
        if global.json {
            let value = (try? JSONValue(encoding: error)) ?? .null
            let printed = print(JSONValue.object(["schema": .int(ControlProtocol.outputSchema), "command": .string(command), "error": value])
                .text(pretty: true))
            if !printed { environment.writeError(Data("glyvox: \(error.message)\n".utf8)) }
        } else {
            var lines = ["glyvox: \(error.message)"]
            for candidate in error.details["candidates"]?.arrayValue ?? [] {
                lines.append("  " + (candidate.objectValue.map { object in
                    [object["id"], object["name"]].compactMap { $0.map(HumanOutput.scalar) }.joined(separator: "  ")
                } ?? HumanOutput.scalar(candidate)))
            }
            if let preview = error.details["preview"]?.objectValue { lines.append(HumanOutput.text(preview)) }
            if let next = error.next { lines.append("Next: \(next)") }
            let text = lines.joined(separator: "\n") + "\n"
            environment.writeError(Data((environment.errorIsTerminal ? "\r\u{1B}[K" + HumanOutput.printable(text) : text).utf8))
        }
        return error.code.exitCode
    }
}
