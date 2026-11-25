import Foundation

/// Abstraction over a home router's web admin panel.
public protocol RouterProvider: Sendable {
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
    func logout() async throws
}
