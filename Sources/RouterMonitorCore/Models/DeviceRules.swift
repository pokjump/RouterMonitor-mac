import Foundation

private extension KeyedDecodingContainer {
    /// Missing, null or wrongly typed values fall back to the default: settings are edited by hand.
    func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}

private func same(_ a: String, _ b: String) -> Bool {
    a.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(b.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
}

/// The IP without the suffix some routers add: "192.168.1.2 (DHCP)" -> "192.168.1.2".
public func plainIpAddress(_ ip: String?) -> String? {
    ip?.split(whereSeparator: { $0.isWhitespace || $0 == "(" }).first.map(String.init)
}

/// Priority that switches itself on while a chosen device is in the network.
public struct AutoPriorityRule: Codable, Sendable, Equatable {
    public var enabled = false
    public var deviceName = ""
    public var ipAddress = ""
    public var othersDownloadKbps = 15000
    public var othersUploadKbps = 3000
    /// How long the device may be gone before the priority is taken away.
    public var offlineGraceSeconds = 60

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled = "Enabled", deviceName = "DeviceName", ipAddress = "IpAddress"
        case othersDownloadKbps = "OthersDownloadKbps", othersUploadKbps = "OthersUploadKbps"
        case offlineGraceSeconds = "OfflineGraceSeconds"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutoPriorityRule()
        enabled = c.value(.enabled, or: d.enabled)
        deviceName = c.value(.deviceName, or: d.deviceName)
        ipAddress = c.value(.ipAddress, or: d.ipAddress)
        othersDownloadKbps = c.value(.othersDownloadKbps, or: d.othersDownloadKbps)
        othersUploadKbps = c.value(.othersUploadKbps, or: d.othersUploadKbps)
        offlineGraceSeconds = c.value(.offlineGraceSeconds, or: d.offlineGraceSeconds)
    }

    /// Both the name and the address have to match, so a guest who gets the same IP is not favoured.
    public func matches(_ device: NetworkDevice) -> Bool {
        guard !deviceName.trimmingCharacters(in: .whitespaces).isEmpty,
              let ip = plainIpAddress(device.ipAddress), !ip.isEmpty else { return false }
        return same(device.name, deviceName) && same(ip, ipAddress)
    }
}

/// Decides when to give and take the automatic priority. Pure bookkeeping, no router access.
public struct AutoPriorityTracker: Sendable {
    public enum Action: Sendable, Equatable {
        case none
        case set(mac: String)
        case remove
    }

    public static let retryDelay: TimeInterval = 120

    public let rule: AutoPriorityRule
    private var lastSeen: Date
    private var lastMac: String?
    private var retryAfter = Date.distantPast

    public init(rule: AutoPriorityRule, now: Date = Date()) {
        self.rule = rule
        lastSeen = now // a priority left from the previous run gets the full grace period too
    }

    /// Whether this priority belongs to the rule (as opposed to one set by hand).
    public func manages(_ priority: DevicePriority) -> Bool {
        guard rule.enabled else { return false }
        if let lastMac, same(priority.mac, lastMac) { return true }
        return plainIpAddress(priority.ipAddress).map { same($0, rule.ipAddress) } ?? false
    }

    public mutating func nextAction(online: [NetworkDevice], priority: DevicePriority?, now: Date = Date()) -> Action {
        guard rule.enabled else { return .none }
        if let device = online.first(where: rule.matches), let mac = device.macAddress {
            lastSeen = now
            lastMac = mac
            guard now >= retryAfter else { return .none }
            if let p = priority, same(p.mac, mac), plainIpAddress(p.ipAddress).map({ same($0, rule.ipAddress) }) ?? false,
               p.othersDownloadKbps == rule.othersDownloadKbps, p.othersUploadKbps == rule.othersUploadKbps {
                return .none
            }
            return .set(mac: mac)
        }
        guard let priority, manages(priority), now >= retryAfter,
              now.timeIntervalSince(lastSeen) >= TimeInterval(rule.offlineGraceSeconds) else { return .none }
        return .remove
    }

    public mutating func actionFailed(now: Date = Date()) {
        retryAfter = now.addingTimeInterval(Self.retryDelay)
    }
}

/// A device to leave out of the "inactive devices" lists. Every filled-in field has to match.
public struct InactiveExclusion: Codable, Sendable, Equatable {
    public var note = ""
    public var name = ""
    public var macAddress = ""
    public var ipAddress = ""
    public var connection = ""

    public init(note: String = "", name: String = "", macAddress: String = "", ipAddress: String = "", connection: String = "") {
        self.note = note
        self.name = name
        self.macAddress = macAddress
        self.ipAddress = ipAddress
        self.connection = connection
    }

    enum CodingKeys: String, CodingKey {
        case note = "Note", name = "Name", macAddress = "MacAddress", ipAddress = "IpAddress", connection = "Connection"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(note: c.value(.note, or: ""), name: c.value(.name, or: ""), macAddress: c.value(.macAddress, or: ""),
                  ipAddress: c.value(.ipAddress, or: ""), connection: c.value(.connection, or: ""))
    }

    public var isEmpty: Bool {
        [name, macAddress, ipAddress, connection].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    public func matches(_ device: NetworkDevice) -> Bool {
        guard !isEmpty else { return false }
        func ok(_ wanted: String, _ actual: String?) -> Bool {
            wanted.trimmingCharacters(in: .whitespaces).isEmpty || same(wanted, actual ?? "")
        }
        return ok(name, device.name)
            && ok(macAddress.replacingOccurrences(of: "-", with: ":"), device.macAddress?.replacingOccurrences(of: "-", with: ":"))
            && ok(ipAddress, plainIpAddress(device.ipAddress))
            && ok(connection, device.connectionType)
    }
}

public extension Sequence where Element == NetworkDevice {
    func excluding(_ exclusions: [InactiveExclusion]) -> [NetworkDevice] {
        filter { device in !exclusions.contains { $0.matches(device) } }
    }
}
