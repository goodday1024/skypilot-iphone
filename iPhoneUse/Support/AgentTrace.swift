import Foundation

/// A small, append-only trace in Documents for diagnosing voice and 「待命」 on a device.
/// It never contains API keys; transcripts and prompts are already written to agent.log too.
enum AgentTrace {
    private static let url = URL.documentsDirectory.appending(path: "agent-trace.log")
    private static let lock = NSLock()

    /// Voice diagnostics are for Debug builds only by default. A release install can opt in
    /// with `-skydiveTrace YES` (launch argument) when a device-side audio issue needs tracing.
    static let isEnabled: Bool = {
        #if DEBUG
        return true
        #else
        return UserDefaults.standard.bool(forKey: "skydiveTrace")
        #endif
    }()

    @inline(__always)
    static func log(_ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        lock.lock()
        defer { lock.unlock() }
        let line = "\(Date().ISO8601Format()) \(message())\n"
        guard let data = line.data(using: .utf8) else { return }
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
           size.intValue > 2_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
