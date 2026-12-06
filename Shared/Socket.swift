import Darwin
import Foundation

enum SocketError: Error, CustomStringConvertible {
    case system(String, Int32)
    case pathTooLong(String)
    case closed
    case badResponse

    var description: String {
        switch self {
        case let .system(call, code): "\(call): \(String(cString: strerror(code)))"
        case let .pathTooLong(path): "socket path is too long: \(path)"
        case .closed: "the daemon closed the connection"
        case .badResponse: "the daemon sent something unexpected"
        }
    }
}

enum UnixSocket {
    private static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw SocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }

    private static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    static func connect(path: String) throws -> Int32 {
        var addr = try address(path)
        let fd = try makeSocket()
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("connect", code)
        }
        return fd
    }

    static func listen(path: String) throws -> Int32 {
        var addr = try address(path)
        let fd = try makeSocket()
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("bind", code)
        }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("listen", code)
        }
        return fd
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard var pointer = raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let written = write(fd, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw SocketError.system("write", errno)
                }
                remaining -= written
                pointer += written
            }
        }
    }

    /// Reads whatever is available, blocking until at least one byte arrives.
    /// Returns nil at end of stream.
    static func readSome(_ fd: Int32, max: Int = 65536) throws -> Data? {
        var buffer = [UInt8](repeating: 0, count: max)
        while true {
            let count = read(fd, &buffer, max)
            if count > 0 { return Data(buffer[0 ..< count]) }
            if count == 0 { return nil }
            if errno == EINTR { continue }
            throw SocketError.system("read", errno)
        }
    }
}

/// A blocking connection to the daemon, for one-shot requests and for the
/// long-lived watch/attach streams (read on a background thread).
final class DaemonConnection: @unchecked Sendable {
    let fd: Int32
    private var decoder = FrameDecoder()
    private var pending: [Frame] = []
    private let writeLock = NSLock()

    init(path: String = DDeckPaths.socket) throws {
        fd = try UnixSocket.connect(path: path)
    }

    deinit { close(fd) }

    func send(_ data: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try UnixSocket.writeAll(fd, data)
    }

    func send(_ request: Request) throws {
        try send(Wire.json(request))
    }

    /// The next frame, or nil when the daemon hangs up.
    func nextFrame() throws -> Frame? {
        while pending.isEmpty {
            guard let data = try UnixSocket.readSome(fd) else { return nil }
            pending = try decoder.feed(data)
        }
        return pending.removeFirst()
    }

    func nextResponse() throws -> Response {
        guard let frame = try nextFrame() else { throw SocketError.closed }
        guard frame.type == .json, let response = Wire.decode(Response.self, from: frame) else {
            throw SocketError.badResponse
        }
        return response
    }

    /// Stops a reader blocked in `nextFrame` on another thread.
    func shutdown() {
        Darwin.shutdown(fd, SHUT_RDWR)
    }

    /// Sends one request and returns the daemon's answer.
    static func request(_ request: Request) throws -> Response {
        let connection = try DaemonConnection()
        try connection.send(request)
        return try connection.nextResponse()
    }
}
