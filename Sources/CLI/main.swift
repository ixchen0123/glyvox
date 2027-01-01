import Darwin
import Foundation
import GlyvoxControl

// The `glyvox` command: a thin client of the running app. Everything testable lives in
// GlyvoxControl; this file only connects it to the process.

signal(SIGPIPE, SIG_IGN)

/// Blocks until every byte is out; a closed pipe ends the command quietly. False when the
/// bytes could not be written, such as on a full disk.
@discardableResult
@Sendable func write(_ data: Data, to descriptor: Int32) -> Bool {
    data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
            if count > 0 { offset += count; continue }
            if count < 0, errno == EINTR || errno == EAGAIN { usleep(1_000); continue }
            return count < 0 && errno == EPIPE
        }
        return true
    }
}

/// Reads stdin up to just over the request limit, so an endless pipe cannot fill memory.
@Sendable func readInput() throws -> Data {
    var data = Data()
    while data.count <= ControlProtocol.maximumRequestBytes {
        guard let chunk = try FileHandle.standardInput.read(upToCount: 64 << 10), !chunk.isEmpty else { break }
        data.append(chunk)
    }
    return data
}

/// A person types the key without seeing it; a pipe is read as it is.
@Sendable func readSecret() throws -> String {
    guard isatty(STDIN_FILENO) == 1 else { return String(decoding: try readInput(), as: UTF8.self) }
    var buffer = [CChar](repeating: 0, count: 4_200)
    defer { memset_s(&buffer, buffer.count, 0, buffer.count) }
    guard readpassphrase("API key: ", &buffer, buffer.count, RPP_ECHO_OFF) != nil else { return "" }
    return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
}

let app: AppLocation
do {
    app = try AppLocation.current()
} catch {
    write(Data("glyvox: \(error.message)\n".utf8), to: STDERR_FILENO)
    exit(error.code.exitCode.rawValue)
}
let target = ControlTarget(app: app)
let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let local = LocalCommands(app: app, currentDirectory: folder)
let runner = CommandRunner(environment: CommandEnvironment(
    currentDirectory: folder, version: app.version,
    writeOutput: { write($0, to: STDOUT_FILENO) }, writeError: { _ = write($0, to: STDERR_FILENO) },
    readInput: readInput, readSecret: readSecret,
    inputIsTerminal: isatty(STDIN_FILENO) == 1, errorIsTerminal: isatty(STDERR_FILENO) == 1,
    outputIsTerminal: isatty(STDOUT_FILENO) == 1,
    connect: { () throws(ControlError) in try target.connect() },
    staging: ControlStaging(directory: target.paths.staging),
    runLocally: { (command: ParsedCommand) throws(ControlError) in try local.run(command) },
    describeClient: { local.describeClient() }))

signal(SIGINT, SIG_IGN)
let interrupts = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
// Dispatch calls this off the main actor, where a top-level closure would otherwise trap.
interrupts.setEventHandler { @Sendable in
    if !runner.interrupt() { _exit(ControlExitCode.interrupted.rawValue) }
}
interrupts.resume()

exit(runner.run(Array(CommandLine.arguments.dropFirst())).rawValue)
