import Darwin
import Foundation

/// The protocol output stream. `install()` keeps the real stdout as a private descriptor
/// and points fd 1 at stderr, so stray prints from Swift, C or ScanCore never
/// land on the wire.
public final class ProtocolStream: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    public init(fd: Int32) {
        self.fd = fd
    }

    /// Duplicates fd 1 for the protocol and redirects fd 1 to fd 2.
    public static func install() -> ProtocolStream {
        fflush(stdout)
        let duped = dup(STDOUT_FILENO)
        if duped >= 0 {
            _ = fcntl(duped, F_SETFD, FD_CLOEXEC)
        }
        dup2(STDERR_FILENO, STDOUT_FILENO)
        setvbuf(stdout, nil, _IONBF, 0)
        return ProtocolStream(fd: duped)
    }

    public func writeLine(_ value: JSONValue) {
        write(JSONCodec.encodeLine(value))
    }

    public func writeLine(_ object: JSONObject) {
        writeLine(.object(object))
    }

    public func write(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, fd >= 0 else { return }
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { buffer in
                Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), bytes.count - offset)
            }
            if written < 0 {
                if errno == EINTR { continue }
                closed = true
                return
            }
            if written == 0 {
                closed = true
                return
            }
            offset += written
        }
    }
}
