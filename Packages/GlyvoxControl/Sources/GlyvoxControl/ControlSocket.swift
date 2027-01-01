import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Where one app copy's control files live, under its data directory.
public struct ControlPaths: Sendable, Equatable {
    /// Private (0700), so nobody else can reach the socket even before its own mode is set.
    public let directory: URL
    /// Normally inside `directory`. A socket address holds only 103 bytes, so a data
    /// folder with a longer path uses the user's private temporary folder instead, under
    /// a name both ends derive from that path.
    public var socket: URL {
        let usual = directory.appendingPathComponent("control.sock")
        guard usual.path.utf8.count >= MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { return usual }
        let digest = SHA256.hash(data: Data(directory.standardizedFileURL.path.utf8)).prefix(8)
        let name = "glyvox-" + digest.map { String(format: "%02x", $0) }.joined() + ".sock"
        return Self.userTemporaryFolder.appendingPathComponent(name)
    }

    /// Asked of the system rather than `TMPDIR`, which a shell can change.
    private static var userTemporaryFolder: URL {
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &path, path.count) > 0 else { return FileManager.default.temporaryDirectory }
        return path.withUnsafeBufferPointer { URL(fileURLWithPath: String(cString: $0.baseAddress!), isDirectory: true) }
    }

    public var staging: URL { directory.appendingPathComponent("Staging", isDirectory: true) }

    public init(dataDirectory: URL) {
        directory = dataDirectory.appendingPathComponent("Control", isDirectory: true)
    }

    /// Creates the private folders, and tightens them when they already exist.
    public func prepare() throws {
        for folder in [directory, staging] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
                throw ControlError(.internal, "The control folder is not a private folder.")
            }
            guard chmod(folder.path, 0o700) == 0 else { throw SocketError.system("chmod", errno) }
        }
    }
}

public enum SocketError: Error, Equatable, Sendable {
    case pathTooLong
    case lineTooLong
    case foreignPeer
    case timedOut
    case closed
    case system(String, Int32)
}

/// One connected end. Reads belong to one thread at a time; writes are serialized.
public final class ControlConnection: Sendable {
    private let descriptor: Int32
    private let writing = Mutex(())
    private let buffer = Mutex(Data())

    init(descriptor: Int32) {
        self.descriptor = descriptor
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(descriptor, F_GETFL)
        if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        Self.setTimeout(descriptor, SO_SNDTIMEO, seconds: 10)
    }

    deinit { close(descriptor) }

    /// Connects to a listening app copy of the same user.
    public static func connect(to path: String) throws -> ControlConnection {
        var address = try socketAddress(path)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw SocketError.system("socket", errno) }
        let connection = ControlConnection(descriptor: descriptor)
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else { throw SocketError.system("connect", errno) }
        guard connection.peerIsSameUser else { throw SocketError.foreignPeer }
        return connection
    }

    /// Two connected ends, for tests.
    public static func pair() throws -> (ControlConnection, ControlConnection) {
        var ends: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw SocketError.system("socketpair", errno) }
        return (ControlConnection(descriptor: ends[0]), ControlConnection(descriptor: ends[1]))
    }

    public var peerIsSameUser: Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(descriptor, &user, &group) == 0 && user == geteuid()
    }

    /// Nil waits forever.
    public func setReadTimeout(_ seconds: Double?) {
        Self.setTimeout(descriptor, SO_RCVTIMEO, seconds: seconds ?? 0)
    }

    private static func setTimeout(_ descriptor: Int32, _ option: Int32, seconds: Double) {
        var time = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(descriptor, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    /// The other end has ten seconds to make room each time it is full. `keepsWaiting` is asked then, and
    /// yes gives it ten more; an error can leave part of the line behind, so nothing may follow it.
    public func send(_ line: Data, keepsWaiting: () -> Bool = { false }) throws {
        try writing.withLock { _ in
            try line.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if count > 0 { offset += count; continue }
                    if count < 0, errno == EINTR { continue }
                    if count < 0, errno == EAGAIN {
                        if keepsWaiting() { continue }
                        throw SocketError.timedOut
                    }
                    throw count < 0 && errno != EPIPE ? SocketError.system("write", errno) : SocketError.closed
                }
            }
        }
    }

    /// The next line without its newline, or nil when the other end closed.
    /// A line over the limit throws before it is ever held whole.
    public func readLine(maximumBytes: Int) throws -> Data? {
        try buffer.withLock { pending in
            var chunk = [UInt8](repeating: 0, count: 64 << 10)
            var searched = 0
            while true {
                if let end = pending[(pending.startIndex + searched)...].firstIndex(of: 0x0A) {
                    let line = Data(pending[pending.startIndex..<end])
                    pending = Data(pending[(end + 1)...])
                    guard line.count <= maximumBytes else { throw SocketError.lineTooLong }
                    return line
                }
                searched = pending.count
                guard pending.count <= maximumBytes else { throw SocketError.lineTooLong }
                let count = read(descriptor, &chunk, chunk.count)
                if count > 0 { pending.append(contentsOf: chunk[0..<count]); continue }
                if count == 0 { return nil }
                if errno == EINTR { continue }
                if errno == EAGAIN { throw SocketError.timedOut }
                if errno == ECONNRESET { return nil }
                throw SocketError.system("read", errno)
            }
        }
    }

    /// Wakes a blocked reader and ends the connection; the descriptor closes with the last reference.
    public func finish() { shutdown(descriptor, SHUT_RDWR) }

    static func socketAddress(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw SocketError.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }
}

/// The app's listening end. Accepting runs on its own queue.
public final class ControlListener: Sendable {
    public let path: String
    private let identity: (dev_t, ino_t)
    private let source: Mutex<(any DispatchSourceRead)?>

    /// Only the copy holding the data lease may listen, so a socket left at this path
    /// belongs to a copy that is gone and is replaced.
    public init(path: String, onConnection: @escaping @Sendable (ControlConnection) -> Void) throws {
        self.path = path
        var address = try ControlConnection.socketAddress(path)
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else {
                throw ControlError(.internal, "Another file is in the place of the control socket.")
            }
            unlink(path)
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw SocketError.system("socket", errno) }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 16) == 0, lstat(path, &info) == 0 else {
            let code = errno
            close(descriptor)
            if bound == 0 { unlink(path) }
            throw SocketError.system("listen", code)
        }
        identity = (info.st_dev, info.st_ino)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor,
                                                   queue: DispatchQueue(label: "glyvox.control.accept"))
        source.setEventHandler {
            while true {
                let client = accept(descriptor, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    return
                }
                let connection = ControlConnection(descriptor: client)
                // Anyone else is dropped without a word.
                if connection.peerIsSameUser { onConnection(connection) }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = Mutex(source)
    }

    /// Stops accepting and removes the socket, unless another copy already replaced it.
    public func stop() {
        guard let source = source.withLock({ value -> (any DispatchSourceRead)? in
            defer { value = nil }
            return value
        }) else { return }
        source.cancel()
        var info = stat()
        if lstat(path, &info) == 0, (info.st_dev, info.st_ino) == identity { unlink(path) }
    }

    deinit { stop() }
}
