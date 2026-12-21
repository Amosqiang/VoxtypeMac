import Foundation

final class VoxtypeLogger {
    static let shared = VoxtypeLogger()

    private let logURL: URL
    private let queue = DispatchQueue(label: "com.amos.voxtype.log")
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Voxtype", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        logURL = dir.appendingPathComponent("voxtype.log")
    }

    var logFilePath: String { logURL.path }

    func installCrashHandlers() {
        NSSetUncaughtExceptionHandler { exception in
            VoxtypeLogger.shared.logSync("FATAL NSException: \(exception.name.rawValue) - \(exception.reason ?? "nil")")
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGTERM] {
            signal(sig) { s in
                VoxtypeLogger.shared.logSync("SIGNAL received: \(s)")
                signal(s, SIG_DFL)
                raise(s)
            }
        }
    }

    func log(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        queue.async { [weak self] in
            self?.append(line)
        }
    }

    func logSync(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        append(line)
    }

    private func append(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        // Rotate if log exceeds 512 KB
        if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? UInt64, size > 512 * 1024 {
            try? FileManager.default.removeItem(at: logURL)
        }
        if FileManager.default.fileExists(atPath: logURL.path),
           let fh = try? FileHandle(forWritingTo: logURL) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }
}
