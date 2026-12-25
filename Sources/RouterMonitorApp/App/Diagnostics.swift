import Foundation
import RouterMonitorCore

/// `RouterMonitor --diagnose-tplink [--limit-test MAC]`: reads everything from the TP-Link with the
/// app's own settings and Keychain access, prints a summary and, with `RM_DUMP_DIR` set, saves the raw
/// (password-free) answers. Changes nothing unless `--limit-test` is given.
enum Diagnostics {
    private struct ConsoleLogger: RouterLogger {
        func log(_ level: LogLevel, category: String, message: String, error: Error?) {
            print("[\(level.label)] \(category): \(message)\(error.map { " – \($0.localizedDescription)" } ?? "")")
        }
    }

    static func runTPLink(arguments: [String]) async -> Int32 {
        setvbuf(stdout, nil, _IOLBF, 0)
        let settings = AppSettings.loadOrCreateDefault()
        let passwords = TPLinkPasswordStore()
        let provider = TPLinkProvider(
            options: TPLinkOptions(
                address: settings.tpLinkAddress, lastHost: settings.tpLinkLastHost, knownMacs: settings.tpLinkMacs,
                rawDumpDirectory: ProcessInfo.processInfo.environment["RM_DUMP_DIR"]
            ),
            logger: ConsoleLogger(),
            password: { try await passwords.password() }
        )
        var code: Int32 = 0
        do {
            print("Hasło: czekam na Pęk kluczy (macOS może zapytać o zgodę)...")
            let started = Date()
            let overview = try await provider.getOverview()
            print("Odczyt całości: \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
            for section in overview.sections {
                print("[\(section.title)]")
                for f in section.fields { print("   \(f.key): \(f.value)") }
            }
            print("Internet wg routera: \(overview.internetOnline.map { $0 ? "tak" : "nie" } ?? "nie podaje")")
            print("Możliwości: \(provider.capabilities)")
            for d in try await provider.getAllKnownDevices() {
                print("- \(d.name) | \(d.ipAddress ?? "-") | \(d.macAddress ?? "-") | \(d.connectionType ?? "-") | \(d.isConnected == true ? "online" : "offline")")
            }
            print("Limity: \(try await provider.getRateLimits())")
            print("Blokady: \(try await provider.getBlockedDevices())")
            print("Radia: \(try await provider.getWifiRadios().map { "\($0.band)=\($0.enabled)" })")
            for _ in 0..<3 {
                let rates = try await provider.getDeviceRates()
                print("Prędkości: " + rates.map { "\($0.ipAddress) ↓\(Int($0.downloadBps)) ↑\(Int($0.uploadBps))" }.joined(separator: "  "))
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
            if let i = arguments.firstIndex(of: "--limit-test"), i + 1 < arguments.count {
                try await limitTest(provider, mac: arguments[i + 1])
            }
        } catch {
            print("BŁĄD: \(error.localizedDescription)")
            code = 1
        }
        try? await provider.logout()
        print("Wylogowano.")
        return code
    }

    /// Sets a generous limit on one device and takes it away again.
    private static func limitTest(_ provider: TPLinkProvider, mac: String) async throws {
        let before = try await provider.getRateLimits().first { $0.mac == MacAddress.normalize(mac) }
        guard before == nil else {
            print("Test limitu pominięty: urządzenie ma już własny limit.")
            return
        }
        try await provider.setRateLimit(mac: mac, ipAddress: "", downloadKbps: 900_000, uploadKbps: 900_000)
        print("Limit ustawiony: \(try await provider.getRateLimits())")
        try await provider.removeRateLimit(mac: mac)
        print("Limit usunięty, zostało: \(try await provider.getRateLimits())")
    }
}
