import Foundation

/// Abstraction over a home router's web admin panel.
public protocol RouterProvider: Sendable {
    var kind: RouterKind { get }
    /// May change after the first successful read (e.g. a router working as an access point).
    var capabilities: RouterCapabilities { get }
    /// Address of the router's own web panel, once known.
    var panelURL: URL? { get }
    func login() async throws
    func getOverview() async throws -> RouterOverview
    func getDevices() async throws -> [NetworkDevice]
    func getAllKnownDevices() async throws -> [NetworkDevice]
    func deleteDevice(hostId: Int) async throws
    func getWanStatus() async throws -> WanStatus
    func getWifi() async throws -> WifiStatus
    func reboot() async throws
    func getRateLimits() async throws -> [DeviceRateLimit]
    func setRateLimit(mac: String, ipAddress: String, downloadKbps: Int?, uploadKbps: Int?) async throws
    func removeRateLimit(mac: String) async throws
    func getPriority() async throws -> DevicePriority?
    func setPriority(mac: String, ipAddress: String, othersDownloadKbps: Int, othersUploadKbps: Int) async throws
    func removePriority() async throws
    func getBlockedDevices() async throws -> [DeviceBlock]
    func blockDevice(mac: String, ipAddress: String) async throws
    func unblockDevice(mac: String) async throws
    func getWifiRadios() async throws -> [WifiRadio]
    func setWifiRadioEnabled(id: Int, enabled: Bool) async throws
    func getConnectionCounters() async throws -> [ConnectionCounter]
    func logout() async throws

    // Only for routers whose `capabilities` say so.
    func getDeviceRates() async throws -> [DeviceRate]
    func renameDevice(mac: String, name: String) async throws

    /// Logs out and stays away for a while, so the user can use the panel in a browser.
    func pause(for duration: TimeInterval, reason: String) async
    /// The user asked to connect now: forget pauses and previous login failures.
    func resume() async
}

public extension RouterProvider {
    func getDeviceRates() async throws -> [DeviceRate] {
        throw RouterError("Ten router nie podaje prędkości urządzeń.")
    }

    func renameDevice(mac: String, name: String) async throws {
        throw RouterError("Ten router nie pozwala zmieniać nazw urządzeń.")
    }

    func pause(for duration: TimeInterval, reason: String) async {}
    func resume() async {}
}
