import Foundation

/// One read of everything the app shows, parsed from the panel's data blocks.
struct TPLinkSnapshot: Sendable {
    /// Panel constants SYSTEM_MODE_*.
    enum Mode: Int, Sendable {
        case router = 1, accessPoint, rangeExtender, wisp, client, multiSsid, meshNode

        var label: String {
            switch self {
            case .router: "Router"
            case .accessPoint: "Punkt dostępu"
            case .rangeExtender: "Wzmacniacz sygnału"
            case .wisp: "WISP"
            case .client: "Klient Wi-Fi"
            case .multiSsid: "Punkt dostępu (wiele SSID)"
            case .meshNode: "Węzeł mesh"
            }
        }
    }

    struct Station: Sendable, Equatable {
        let mac: String
        let ip: String
        let name: String
        let online: Bool
        let type: Int
        let downBps: Double
        let upBps: Double
        let downLimitKbps: Int?
        let upLimitKbps: Int?

        /// Panel constants STATION_*.
        var connection: String {
            switch type {
            case 0: "Kabel (LAN)"
            case 1, 5, 6, 7, 8: "Wi-Fi 2,4 GHz"
            case 2: "Wi-Fi gościnne 2,4 GHz"
            case 3, 9, 10, 11, 12: "Wi-Fi 5 GHz"
            case 4: "Wi-Fi gościnne 5 GHz"
            case 13: "Wi-Fi IoT 2,4 GHz"
            case 14: "Wi-Fi IoT 5 GHz"
            default: "Nieznane"
            }
        }
    }

    /// A Wi-Fi network the app can switch. `id` = radio * 10 + network index of block 33.
    struct Network: Sendable {
        let id: Int
        let band: String

        var radio: Int { id / 10 }
        var isMain: Bool { id % 10 == 1 }
        var block: String { "33|\(radio),\(id % 10),0" }
        var radioBlock: String { "32|\(radio),0,0" }

        static let all = [
            Network(id: 11, band: "2,4 GHz"), Network(id: 21, band: "5 GHz"),
            Network(id: 12, band: "Gościnna 2,4 GHz"), Network(id: 22, band: "Gościnna 5 GHz"),
        ]
    }

    static let device = "0|1,0,0", system = "1|1,0,0", lan = "4|1,0,0", stations = "13|1,0,0", wan = "23|1,0,0"
    static let accessControl = "58|1,0,0", blackList = "73|1,0,0", features = "85|1,0,0"
    static let emptyMac = "00:00:00:00:00:00"

    let mode: Mode
    let speedLimitSupported: Bool
    let overview: RouterOverview
    let stationList: [Station]
    let radios: [WifiRadio]
    let blocked: [DeviceBlock]
    let accessControlEnabled: Bool
    let isWhiteList: Bool
    let blockingSupported: Bool
    let routerMac: String?

    var online: [Station] { stationList.filter(\.online) }

    init(_ b: TPLinkBlocks, host: String) {
        let dev = b.fields(Self.device), sys = b.fields(Self.system), lanInfo = b.fields(Self.lan), wanInfo = b.fields(Self.wan)
        mode = sys["mode"].flatMap(Int.init).flatMap(Mode.init) ?? .router
        speedLimitSupported = b.fields(Self.features)["speedLimit"] == "1" && (mode == .router || mode == .wisp)

        let macs = b.values(Self.system, "mac").map(MacAddress.normalize)
        routerMac = macs.first
        let ownMacs = Set(macs)
        stationList = Self.parseStations(b).filter { !ownMacs.contains($0.mac) }

        let ac = b.fields(Self.accessControl)
        accessControlEnabled = ac["ctrlEnable"] == "1"
        isWhiteList = ac["isWhiteList"] == "1"
        // As in the panel: everything except a Wi-Fi client can refuse devices.
        blockingSupported = b.has(Self.accessControl) && mode != .client && mode != .meshNode
        let ips = Dictionary(stationList.map { ($0.mac, $0.ip) }, uniquingKeysWith: { a, _ in a })
        blocked = accessControlEnabled && !isWhiteList
            ? b.rows(Self.blackList).compactMap { row in
                guard let mac = row["mac"].map(MacAddress.normalize), !mac.isEmpty, mac != Self.emptyMac else { return nil }
                return DeviceBlock(mac: mac, ipAddress: ips[mac])
            }
            : []

        let radios = Network.all.compactMap { net -> WifiRadio? in
            let f = b.fields(net.block)
            guard let enabled = f["bEnable"] else { return nil }
            let radioOn = !net.isMain || b.fields(net.radioBlock)["bEnabled"] != "0"
            return WifiRadio(id: net.id, title: "WiFi \(net.band)", band: net.band, ssid: Self.unquote(f["cSsid"]), enabled: enabled == "1" && radioOn, isOpen: f["SecurityType"] == "1" || f["bSecurityEnable"] == "0")
        }

        self.radios = radios

        // Labels match the ones RouterOverview looks for, so the rest of the app needs no special cases.
        let isGateway = mode == .router || mode == .wisp
        var router = FieldMap()
        router["Model"] = [Self.unquote(dev["modelName"]), Self.unquote(dev["modelVer"])].compactMap { $0 }.joined(separator: " ")
        router["Wersja oprogramowania"] = Self.unquote(dev["softVer"])
        router["Tryb pracy"] = mode.label
        router["Adres MAC"] = routerMac

        var connection = FieldMap()
        if isGateway {
            connection["Czas pracy połączenia"] = wanInfo["upTime"].flatMap(Int.init).map { Self.duration($0 / 100) }
            connection["Adres IP WAN"] = Self.realIp(wanInfo["ip"])
            connection["Brama"] = Self.realIp(wanInfo["gateway"])
            connection["Serwery DNS"] = Self.dnsList(b.values(Self.wan, "dns"))
        } else {
            connection["Adres IP WAN"] = Self.realIp(lanInfo["ip"]) ?? host
            connection["Brama"] = Self.realIp(lanInfo["gateway"])
            connection["Serwery DNS"] = Self.dnsList(b.values(Self.lan, "dns"))
        }

        let wifi = Network.all.compactMap { net -> InfoSection? in
            guard let radio = radios.first(where: { $0.id == net.id }) else { return nil }
            // Guest networks are listed only while they are on; most homes never use them.
            guard net.isMain || radio.enabled else { return nil }
            var f = FieldMap()
            f[radio.title] = radio.enabled ? "Włączona" : "Wyłączona"
            f["SSID"] = radio.ssid
            f["Zabezpieczenia"] = Self.security(b.fields(net.block)["SecurityType"])
            return InfoSection(title: radio.title, fields: f)
        }

        // The condition the panel's network map uses, in router and access point mode alike.
        var internet: Bool?
        if let status = wanInfo["status"], let detected = wanInfo["internetDnsDetect"].flatMap(Int.init) {
            internet = status == "1" && (wanInfo["code"] ?? "0") == "0" && detected & 1 == 1
        }

        overview = RouterOverview(
            sections: [
                InfoSection(title: "Urządzenie", fields: router),
                InfoSection(title: "Internet", fields: connection),
            ] + wifi,
            internetOnline: internet,
            isGateway: isGateway
        )
    }

    static func parseStations(_ b: TPLinkBlocks) -> [Station] {
        b.rows(stations).compactMap { r in
            guard let mac = r["mac"].map(MacAddress.normalize), !mac.isEmpty, mac != emptyMac else { return nil }
            let online = r["online"] == "1"
            let ip = realIp(r["ip"])
            guard online || ip != nil else { return nil }
            let limited = r["slEnable"] == "1"
            // The panel stores kb/s * 1024; 0 means no limit in that direction.
            func limit(_ key: String) -> Int? {
                guard limited, let raw = r[key].flatMap(Int.init), raw > 0 else { return nil }
                return max(1, raw / 1024)
            }
            return Station(
                mac: mac,
                ip: ip ?? "",
                name: unquote(r["name"]) ?? mac,
                online: online,
                type: r["type"].flatMap(Int.init) ?? -1,
                downBps: r["down"].flatMap(Double.init) ?? 0,
                upBps: r["up"].flatMap(Double.init) ?? 0,
                downLimitKbps: limit("downLimit"),
                upLimitKbps: limit("upLimit")
            )
        }
    }

    /// Values are percent-encoded; empty ones become nil.
    static func unquote(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s.removingPercentEncoding ?? s
    }

    static func realIp(_ s: String?) -> String? {
        guard let s, !s.isEmpty, s != "0.0.0.0" else { return nil }
        return s
    }

    static func dnsList(_ servers: [String]) -> String? {
        let real = servers.compactMap(realIp)
        return real.isEmpty ? nil : real.joined(separator: ", ")
    }

    static func duration(_ seconds: Int) -> String {
        let d = seconds / 86400, h = seconds % 86400 / 3600, m = seconds % 3600 / 60
        if d > 0 { return "\(d) d \(h) h \(m) min" }
        if h > 0 { return "\(h) h \(m) min" }
        return "\(m) min"
    }

    /// Panel constants SEC_TYPE_*.
    static func security(_ type: String?) -> String? {
        switch type.flatMap(Int.init) {
        case 1: "Bez hasła"
        case 2: "WPA2"
        case 3: "WPA/WPA2"
        case 4: "WPA3"
        case 5: "WPA2/WPA3"
        case 6: "WPA2 Enterprise"
        case 7: "WPA/WPA2 Enterprise"
        default: nil
        }
    }
}
