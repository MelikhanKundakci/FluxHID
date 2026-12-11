import Foundation

/// Temporary diagnostic sink for the "browser goes back on relaunch" report.
/// Writes to /tmp/fluxhid-nav.log; removed once the source is identified.
public enum NavDebugLog {
    /// Developer-only switch (`defaults write dev.fluxhid.app FluxHIDDebugInputLog -bool YES`).
    public static let isEnabled = UserDefaults.standard.bool(forKey: "FluxHIDDebugInputLog")
    private static let lock = NSLock()
    private static let url = URL(fileURLWithPath: "/tmp/fluxhid-nav.log")
    public static func log(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let line = "\(formatter.string(from: Date())) [\(ProcessInfo.processInfo.processIdentifier)] \(message)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
