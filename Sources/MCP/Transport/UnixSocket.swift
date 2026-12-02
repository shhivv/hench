import Darwin
import Foundation

/// The system calls behind the socket server and client.
enum UnixSocket {
    /// How long a write may block on a peer that stopped reading before the connection is given up.
    static let sendTimeout: TimeInterval = 30

    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw TransportError.pathTooLong(path) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    /// A stream socket that is not inherited by child processes (the host runs shell commands and opens apps).
    static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TransportError.lastError("socket") }
        configure(fd)
        return fd
    }

    /// Close-on-exec, no SIGPIPE, blocking, bounded writes.
    static func configure(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Accepted sockets inherit O_NONBLOCK from the listener on macOS; the transport's reader blocks.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Int(sendTimeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    static func bind(_ fd: Int32, _ path: String) throws {
        var address = try address(path)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { throw TransportError.lastError("bind") }
    }

    /// Connects, returning the socket. ENOENT and ECONNREFUSED mean nothing is listening.
    static func connect(_ path: String) throws -> Int32 {
        var address = try address(path)
        let fd = try makeSocket()
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            let error = TransportError.lastError("connect")
            Darwin.close(fd)
            throw error
        }
        return fd
    }

    /// Creates the socket's directory if needed and makes sure only this user can enter it.
    static func preparePrivateDirectory(_ directory: String) throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory, &info) == 0 else { throw TransportError.lastError("lstat") }
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid() else { throw TransportError.insecureDirectory(directory) }
        if info.st_mode & 0o077 != 0, chmod(directory, 0o700) != 0 { throw TransportError.insecureDirectory(directory) }
    }

    /// Removes a socket file nobody listens on any more. Throws if a server answers, or the path is no socket.
    static func removeStaleSocket(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw TransportError.notASocket(path) }
        do {
            Darwin.close(try connect(path))
            throw TransportError.addressInUse(path)
        } catch TransportError.system(call: "connect", errno: ECONNREFUSED) {
            unlink(path)
        }
    }

    /// The inode of the file at `path`, to remove only the socket this process created.
    static func inode(_ path: String) -> ino_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : nil
    }
}

/// Connects to an MCP server's Unix socket.
public enum UnixSocketClient {
    /// A transport over a new connection. Throws `TransportError.system` with ENOENT or ECONNREFUSED when no
    /// server is listening.
    public static func connect(path: String) throws -> FileDescriptorTransport {
        let fd = try UnixSocket.connect(path)
        return FileDescriptorTransport(readFD: fd, writeFD: fd, ownsDescriptors: true, label: "mcp.client")
    }
}
