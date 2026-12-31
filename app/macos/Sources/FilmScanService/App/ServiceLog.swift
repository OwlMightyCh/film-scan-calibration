import Darwin
import Foundation

/// The window's log file, appended as `[YYYY-MM-DD HH:MM:SS]\n<text>\n`.
/// Failures are ignored.
public enum ServiceLog {
    private static let lock = NSLock()

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    public static func write(_ text: String) {
        let path = Paths.logPath()
        let stamp = formatter.string(from: Date())
        let entry = "[\(stamp)]\n\(text)\n"
        let bytes = Array(entry.utf8)
        lock.lock()
        defer { lock.unlock() }
        let directory = (path as NSString).deletingLastPathComponent
        if !directory.isEmpty {
            try? FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true)
        }
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o666)
        guard fd >= 0 else { return }
        defer { _ = Darwin.close(fd) }
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { buffer in
                Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), bytes.count - offset)
            }
            if written <= 0 {
                if written < 0 && errno == EINTR { continue }
                break
            }
            offset += written
        }
    }
}
