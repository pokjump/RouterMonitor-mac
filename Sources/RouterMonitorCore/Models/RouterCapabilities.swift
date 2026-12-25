import Foundation

public enum RouterKind: String, Codable, Sendable, CaseIterable {
    case adb
    case tplink

    public var displayName: String {
        switch self {
        case .adb: "Netia ADB VV5822"
        case .tplink: "TP-Link Archer"
        }
    }
}

/// What the connected router can do, so the UI offers only actions that will work.
public struct RouterCapabilities: Sendable, Equatable {
    /// Per-device speed limits.
    public var rateLimits = true
    /// One device ahead of the others, which share a common limit.
    public var priority = true
    /// Cutting a device off.
    public var blocking = true
    /// A blocked device is thrown out of the whole network, not just the internet.
    public var blockDisconnects = false
    /// Removing remembered, disconnected devices from the router's list.
    public var deviceRemoval = true
    /// Changing a device's name in the router.
    public var rename = false
    /// Limits and blocks are bound to an IP address: the device must be online to set them, and they
    /// have to follow it when its address changes.
    public var rulesBoundToIp = true
    /// The router reports each device's current speed itself (no need to count connections).
    public var deviceRates = false
    /// Changes take minutes, not seconds.
    public var slowChanges = true

    public init() {}

    /// Suffix for progress messages, e.g. " (router odpowiada wolno, to trwa 1–2 minuty)".
    public func slowHint(_ duration: String) -> String {
        slowChanges ? " (router odpowiada wolno, to \(duration))" : ""
    }
}

/// Current throughput of one device as reported by the router, in bits per second.
public struct DeviceRate: Sendable, Equatable {
    public let ipAddress: String
    public let downloadBps: Double
    public let uploadBps: Double

    public init(ipAddress: String, downloadBps: Double, uploadBps: Double) {
        self.ipAddress = ipAddress
        self.downloadBps = downloadBps
        self.uploadBps = uploadBps
    }
}
