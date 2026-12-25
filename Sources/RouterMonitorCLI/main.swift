import Foundation
import RouterMonitorCore

struct ConsoleLogger: RouterLogger {
    func log(_ level: LogLevel, category: String, message: String, error: Error?) {
        guard level >= .info else { return }
        let line = "[\(level.label)] \(category): \(message)"
        FileHandle.standardError.write(Data((line + "\n").utf8))
        if let error {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        }
    }
}

@main
struct RouterMonitorCLI {
    static func main() async {
        let args = CommandLine.arguments
        let dumpRequested = args.contains("--dump")
        let env = ProcessInfo.processInfo.environment

        let baseUrlString = env["ROUTER_BASEURL"] ?? "http://192.168.1.1"
        guard let baseURL = URL(string: baseUrlString) else {
            fputs("Nieprawidłowy ROUTER_BASEURL: \(baseUrlString)\n", stderr)
            exit(1)
        }

        let dumpDir: String? = dumpRequested
            ? (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent("dumps")
            : nil

        let logger = ConsoleLogger()

        if env["ROUTER_TYPE"]?.lowercased() == "tplink" {
            let password = env["ROUTER_PASSWORD"] ?? ""
            exit(await run(TPLinkProvider(
                options: TPLinkOptions(address: env["ROUTER_BASEURL"] ?? "", rawDumpDirectory: dumpDir),
                logger: logger,
                password: { password }
            ), logger: logger))
        }

        let options = AdbVV5822Options(
            baseAddress: baseURL,
            username: env["ROUTER_USERNAME"] ?? "admin",
            password: env["ROUTER_PASSWORD"] ?? "",
            rawDumpDirectory: dumpDir
        )

        exit(await run(AdbVV5822Provider(options: options, logger: logger), logger: logger))
    }

    private static func run(_ provider: RouterProvider, logger: RouterLogger) async -> Int32 {
        var exitCode: Int32 = 0
        do {
            try await provider.login()

            let overview = try await provider.getOverview()
            printOverview(overview)

            let devices = try await provider.getDevices()
            printDevices(devices)
        } catch {
            logger.error("CLI", "Nie udało się pobrać danych z routera.", error: error)
            exitCode = 1
        }

        try? await provider.logout()
        return exitCode
    }

    private static func printOverview(_ overview: RouterOverview) {
        print("")
        print("=== Przegląd routera ===")
        print("Model:      \(overview.model ?? "?")")
        print("Firmware:   \(overview.firmware ?? "?")")
        print("MAC:        \(overview.mac ?? "?")")
        print("Uptime:     \(overview.uptime ?? "?")")
        print("WAN IP:     \(overview.wanIp ?? "?")")
        print("Brama:      \(overview.gateway ?? "?")")
        print("DNS:        \(overview.dns ?? "?")")
        print("")
        print("-- Wszystkie sekcje (\(overview.sections.count)) --")
        for section in overview.sections {
            print("[\(section.title)]")
            for entry in section.fields {
                print("    \(entry.key): \(entry.value)")
            }
        }
    }

    private static func printDevices(_ devices: [NetworkDevice]) {
        print("")
        print("=== Urządzenia w sieci (\(devices.count)) ===")
        for device in devices {
            print("- \(device.name) | IP: \(device.ipAddress ?? "?") | MAC: \(device.macAddress ?? "?") | Połączenie: \(device.connectionType ?? "?")")
        }
    }
}
