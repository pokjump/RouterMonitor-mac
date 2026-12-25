import Foundation
import Security
import RouterMonitorCore

enum RouterChoice: String, Codable, Sendable, CaseIterable {
    case auto, adb, tplink

    var title: String {
        switch self {
        case .auto: "Wykryj automatycznie"
        case .adb: RouterKind.adb.displayName
        case .tplink: RouterKind.tplink.displayName
        }
    }
}

struct AppSettings: Codable, Sendable, Equatable {
    var routerType: RouterChoice = .auto
    /// The router used last; in automatic mode the app starts with it and checks in the background.
    var lastRouter: RouterKind? = nil

    // Netia ADB
    var baseAddress: String = "http://192.168.1.1"
    var username: String = "admin"
    var password: String = ""

    // TP-Link; its password is kept in the Keychain (TPLinkPasswordStore).
    /// Empty = find the router on the network.
    var tpLinkAddress: String = ""
    var tpLinkLastHost: String = ""
    var tpLinkMacs: [String] = []
    var tpLinkPauseSeconds: Int = 300

    var pollIntervalSeconds: Int = 30
    var rawDumpDirectory: String? = nil

    var webServerEnabled: Bool = true
    var webServerPort: Int = 1234
    var webPin: String? = nil

    var notifyDevices: Bool = true
    var notifyOnlyNewDevices: Bool = false
    var notifyInternet: Bool = true

    var autoPriority = AutoPriorityRule()
    var inactiveExclusions: [InactiveExclusion] = []

    enum CodingKeys: String, CodingKey {
        case routerType = "RouterType"
        case lastRouter = "LastRouter"
        case baseAddress = "BaseAddress"
        case username = "Username"
        case password = "Password"
        case tpLinkAddress = "TpLinkAddress"
        case tpLinkLastHost = "TpLinkLastHost"
        case tpLinkMacs = "TpLinkMacs"
        case tpLinkPauseSeconds = "TpLinkPauseSeconds"
        case pollIntervalSeconds = "PollIntervalSeconds"
        case rawDumpDirectory = "RawDumpDirectory"
        case webServerEnabled = "WebServerEnabled"
        case webServerPort = "WebServerPort"
        case webPin = "WebPin"
        case notifyDevices = "NotifyDevices"
        case notifyOnlyNewDevices = "NotifyOnlyNewDevices"
        case notifyInternet = "NotifyInternet"
        case autoPriority = "AutoPriority"
        case inactiveExclusions = "InactiveExclusions"
    }

    /// Names used by the separate TP-Link app, which wrote to the same settings.json.
    private enum LegacyTPLinkKeys: String, CodingKey {
        case manualHost, lastHost, routerMACs, kickedBackoffSeconds, pollIntervalSeconds
        case webServerEnabled, webServerPort, webPin
        case notifyJoinLeave, notifyOnlyNewDevices, notifyInternet, hiddenMACs
    }

    init() {}

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try decoder.container(keyedBy: LegacyTPLinkKeys.self)
        // One missing or mistyped value must not reset the whole file.
        func read<T: Decodable>(_ key: CodingKeys, _ legacy: LegacyTPLinkKeys? = nil, into target: inout T) {
            if let v = (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil {
                target = v
            } else if let legacy, let v = (try? old.decodeIfPresent(T.self, forKey: legacy)) ?? nil {
                target = v
            }
        }
        read(.routerType, into: &routerType)
        lastRouter = (try? c.decodeIfPresent(RouterKind.self, forKey: .lastRouter)) ?? nil
        read(.baseAddress, into: &baseAddress)
        read(.username, into: &username)
        read(.password, into: &password)
        read(.tpLinkAddress, .manualHost, into: &tpLinkAddress)
        read(.tpLinkLastHost, .lastHost, into: &tpLinkLastHost)
        read(.tpLinkMacs, .routerMACs, into: &tpLinkMacs)
        tpLinkMacs = tpLinkMacs.map(MacAddress.normalize)
        read(.tpLinkPauseSeconds, .kickedBackoffSeconds, into: &tpLinkPauseSeconds)
        read(.pollIntervalSeconds, .pollIntervalSeconds, into: &pollIntervalSeconds)
        rawDumpDirectory = (try? c.decodeIfPresent(String.self, forKey: .rawDumpDirectory)) ?? nil
        read(.webServerEnabled, .webServerEnabled, into: &webServerEnabled)
        read(.webServerPort, .webServerPort, into: &webServerPort)
        webPin = ((try? c.decodeIfPresent(String.self, forKey: .webPin)) ?? nil)
            ?? ((try? old.decodeIfPresent(String.self, forKey: .webPin)) ?? nil)
        read(.notifyDevices, .notifyJoinLeave, into: &notifyDevices)
        read(.notifyOnlyNewDevices, .notifyOnlyNewDevices, into: &notifyOnlyNewDevices)
        read(.notifyInternet, .notifyInternet, into: &notifyInternet)
        read(.autoPriority, into: &autoPriority)
        read(.inactiveExclusions, into: &inactiveExclusions)
        if !c.contains(.inactiveExclusions), let hidden = (try? old.decodeIfPresent([String].self, forKey: .hiddenMACs)) ?? nil {
            inactiveExclusions = hidden.map { InactiveExclusion(macAddress: MacAddress.normalize($0)) }
        }
        if lastRouter == nil, old.contains(.lastHost) { lastRouter = .tplink }
    }

    static var appSupportDirectory: URL {
        // A separate data folder, for trying things out without touching the real settings.
        if let custom = ProcessInfo.processInfo.environment["RM_DATA_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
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
            } else if data.range(of: Data("\"\(CodingKeys.routerType.rawValue)\"".utf8)) == nil {
                trySave(loaded) // an older version's file: bring it to the current format
            }
            return loaded
        }

        // An unreadable file is set aside rather than overwritten: it may hold the only copy of a password.
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let backup = appSupportDirectory.appendingPathComponent("settings-uszkodzone-\(f.string(from: Date())).json")
            try? FileManager.default.moveItem(at: settingsURL, to: backup)
        }

        var defaults = AppSettings()
        defaults.webPin = generatePin()
        trySave(defaults)
        return defaults
    }

    @discardableResult
    static func trySave(_ settings: AppSettings) -> Error? {
        do {
            try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(settings)
            try data.write(to: settingsURL, options: .atomic)
            // Holds the Netia panel password and the PIN.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)
            return nil
        } catch {
            return error
        }
    }

    static func generatePin() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let num = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
        return String(format: "%06u", num)
    }
}
