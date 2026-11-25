import Foundation
import RouterMonitorCore

final class FileLogger: RouterLogger, @unchecked Sendable {
    private let directory: URL
    private let lock = NSLock()
    private let retentionDays: TimeInterval = 7 * 24 * 3600
    private var lastCleanupDay: String = ""
    private let minLevel: LogLevel

    init(directory: URL, minLevel: LogLevel = .info) {
        self.directory = directory
        self.minLevel = minLevel
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        deleteOldLogs()
    }

    func log(_ level: LogLevel, category: String, message: String, error: Error?) {
        guard level >= minLevel else { return }
        let now = Date()
        let ts = Self.timestampFormatter.string(from: now)
        var line = "\(ts) [\(level.label)] \(category): \(message)"
        if let error {
            line += "\n\(error.localizedDescription)"
        }
        line += "\n"

        lock.lock()
        defer { lock.unlock() }

        let day = Self.dayFormatter.string(from: now)
        if lastCleanupDay != day {
            deleteOldLogsLocked(today: day)
        }

        let fileURL = directory.appendingPathComponent("app-\(day).log")
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: fileURL.path),
               let handle = try? FileHandle(forWritingTo: fileURL)
            {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    private func deleteOldLogs() {
        lock.lock()
        defer { lock.unlock() }
        deleteOldLogsLocked(today: Self.dayFormatter.string(from: Date()))
    }

    private func deleteOldLogsLocked(today: String) {
        lastCleanupDay = today
        let cutoff = Date().addingTimeInterval(-retentionDays)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        for file in files where file.lastPathComponent.hasPrefix("app-") && file.pathExtension == "log" {
            if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
               let modified = values.contentModificationDate,
               modified < cutoff
            {
                try? fm.removeItem(at: file)
            }
        }
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        return f
    }()
}
