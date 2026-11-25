import Foundation
import Security

struct AppSettings: Codable, Sendable, Equatable {
    var baseAddress: String = "http://192.168.1.1"
    var username: String = "admin"
    var password: String = ""
    var pollIntervalSeconds: Int = 30
    var rawDumpDirectory: String? = nil
    var webServerEnabled: Bool = true
    var webServerPort: Int = 1234
    var webPin: String? = nil

    enum CodingKeys: String, CodingKey {
        case baseAddress = "BaseAddress"
        case username = "Username"
        case password = "Password"
        case pollIntervalSeconds = "PollIntervalSeconds"
        case rawDumpDirectory = "RawDumpDirectory"
        case webServerEnabled = "WebServerEnabled"
        case webServerPort = "WebServerPort"
        case webPin = "WebPin"
    }

    static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("RouterMonitor", isDirectory: true)
    }

    static var settingsURL: URL {
        appSupportDirectory.appendingPathComponent("settings.json")
    }

    static var databaseURL: URL {
        appSupportDirectory.appendingPathComponent("history.db")
    }

    static var logsDirectoryURL: URL {
        appSupportDirectory.appendingPathComponent("logs", isDirectory: true)
    }

    static func loadOrCreateDefault() -> AppSettings {
        if let data = try? Data(contentsOf: settingsURL),
           var loaded = try? JSONDecoder().decode(AppSettings.self, from: data)
        {
            if loaded.webPin?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                loaded.webPin = generatePin()
                trySave(loaded)
            }
            return loaded
        }

        var defaults = AppSettings()
        defaults.webPin = generatePin()
        trySave(defaults)
        return defaults
    }

    static func trySave(_ settings: AppSettings) {
        do {
            try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try data.write(to: settingsURL, options: .atomic)
        } catch {
            // Non-fatal
        }
    }

    static func generatePin() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let num = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
        return String(format: "%06u", num)
    }
}
