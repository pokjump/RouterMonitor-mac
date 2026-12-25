import Foundation

public struct TPLinkOptions: Sendable {
    /// Address typed in by the user; empty = look for the router on the network.
    public var address: String
    /// Where the router answered last time.
    public var lastHost: String
    /// MACs of the user's router. When known, no other TP-Link is ever logged in to.
    public var knownMacs: [String]
    /// How long to stay away after someone else logs in to the panel.
    public var kickedPause: TimeInterval
    public var timeout: TimeInterval
    public var rawDumpDirectory: String?

    public init(address: String = "", lastHost: String = "", knownMacs: [String] = [], kickedPause: TimeInterval = 300, timeout: TimeInterval = 10, rawDumpDirectory: String? = nil) {
        self.address = Self.hostOnly(address)
        self.lastHost = lastHost
        self.knownMacs = knownMacs
        self.kickedPause = kickedPause
        self.timeout = timeout
        self.rawDumpDirectory = rawDumpDirectory
    }

    /// "http://192.168.0.1/" -> "192.168.0.1"
    public static func hostOnly(_ address: String) -> String {
        var s = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = s.range(of: "://") { s = String(s[scheme.upperBound...]) }
        return s.split(separator: "/").first.map(String.init) ?? ""
    }
}

/// RouterProvider for TP-Link routers with the "tpos" panel (tested on Archer C6 v4, firmware 1.15.0).
///
/// The panel allows one administrator at a time, so the provider keeps a single session, sends one
/// request at a time and backs off when someone opens the panel in a browser.
public final class TPLinkProvider: RouterProvider, @unchecked Sendable {
    private static let category = "TPLinkProvider"

    private let options: TPLinkOptions
    private let logger: RouterLogger
    private let password: @Sendable () async throws -> String
    private let onRouterFound: @Sendable (_ host: String, _ mac: String?) -> Void

    /// Serializes everything that talks to the router.
    private let gate = AsyncLock()
    // Only touched while holding `gate`.
    private var client: TPLinkClient?
    private var networkFailures = 0
    private var lastScan = Date.distantPast
    private var macReported = false

    private let stateLock = NSLock()
    private var _capabilities: RouterCapabilities
    private var _host: String?
    private var _pause: RouterPausedError?
    private var _authError: RouterAuthError?
    private var _snapshot: (value: TPLinkSnapshot, at: Date)?
    private var _connected = false

    /// - Parameters:
    ///   - password: asked for only when logging in (it may show a Keychain prompt).
    ///   - onRouterFound: called with the router's current address and MAC, to be remembered.
    public init(
        options: TPLinkOptions,
        logger: RouterLogger = NullRouterLogger(),
        password: @escaping @Sendable () async throws -> String,
        onRouterFound: @escaping @Sendable (String, String?) -> Void = { _, _ in }
    ) {
        self.options = options
        self.logger = logger
        self.password = password
        self.onRouterFound = onRouterFound
        var caps = RouterCapabilities()
        caps.rateLimits = false // until the first read says otherwise; an access point has none
        caps.priority = false
        caps.blockDisconnects = true
        caps.deviceRemoval = false
        caps.rename = true
        caps.rulesBoundToIp = false
        caps.deviceRates = true
        caps.slowChanges = false
        _capabilities = caps
    }

    public let kind = RouterKind.tplink
    public var capabilities: RouterCapabilities { stateLock.withLock { _capabilities } }

    public var panelURL: URL? {
        let host = stateLock.withLock { _host } ?? (options.address.isEmpty ? options.lastHost : options.address)
        return host.isEmpty ? nil : URL(string: "http://\(host)/")
    }

    // MARK: Session

    public func login() async throws {
        try await gate.withLock { _ = try await self.loggedInClient() }
    }

    public func logout() async throws {
        await gate.withLock { await self.client?.logout() }
    }

    public func pause(for duration: TimeInterval, reason: String) async {
        setPause(reason, duration)
        await gate.withLock { await self.client?.logout() }
    }

    public func resume() async {
        stateLock.withLock {
            _pause = nil
            _authError = nil
        }
        await gate.withLock { self.lastScan = .distantPast }
    }

    private func setPause(_ reason: String, _ duration: TimeInterval) {
        stateLock.withLock { _pause = RouterPausedError(reason: reason, until: Date().addingTimeInterval(duration)) }
    }

    private func checkAllowed() throws {
        try stateLock.withLock {
            if let pause = _pause {
                if pause.until > Date() { throw pause }
                _pause = nil
            }
            if let error = _authError { throw error }
        }
    }

    private func loggedInClient() async throws -> TPLinkClient {
        try checkAllowed()
        if let client, await client.isLoggedIn { return client }

        let c: TPLinkClient
        if let client { c = client } else { c = try await connect() }
        client = c
        do {
            let secret = try await password()
            guard !secret.isEmpty else { throw RouterAuthError("Podaj hasło do panelu TP-Link w Ustawieniach.") }
            try await c.login(password: secret)
            logger.info(Self.category, "Zalogowano do panelu TP-Link (\(c.host)).")
            return c
        } catch let error as RouterAuthError {
            // Repeating it would only get the panel locked; wait for the user.
            stateLock.withLock { _authError = error }
            throw error
        } catch let error as RouterPausedError {
            stateLock.withLock { _pause = error }
            throw error
        } catch is TPLinkSessionLost {
            throw RouterCommunicationError("Router TP-Link zerwał sesję zaraz po zalogowaniu.")
        }
    }

    private func connect() async throws -> TPLinkClient {
        let host: String
        if !options.address.isEmpty {
            host = options.address
        } else {
            let known = [stateLock.withLock { _host }, options.lastHost].compactMap { $0 }
            var found = await TPLinkDiscovery.quick(preferred: known, knownMacs: options.knownMacs)
            // Asking every address in the network is not something to do with each failed poll.
            if found == nil, Date().timeIntervalSince(lastScan) > 60 {
                lastScan = Date()
                found = await TPLinkDiscovery.find(preferred: [], knownMacs: options.knownMacs, logger: logger)
            }
            guard let found else {
                throw RouterCommunicationError("Nie znaleziono routera TP-Link w tej sieci.")
            }
            host = found.host
        }
        stateLock.withLock { _host = host }
        return TPLinkClient(host: host, timeout: options.timeout, logger: logger)
    }

    /// Runs `body` logged in. An expired session is renewed once; if someone else took it over, the
    /// provider pauses instead of throwing them out of the panel.
    private func withSession<T: Sendable>(_ body: @Sendable (TPLinkClient) async throws -> T) async throws -> T {
        try await gate.withLock {
            do {
                let result: T
                do {
                    result = try await body(try await self.loggedInClient())
                } catch let lost as TPLinkSessionLost {
                    guard lost.timedOut else {
                        self.setPause("Ktoś otworzył panel TP-Link w przeglądarce", self.options.kickedPause)
                        self.logger.warning(Self.category, "Sesja przejęta przez inne logowanie do panelu - przerwa \(Int(self.options.kickedPause)) s.")
                        try self.checkAllowed()
                        throw RouterCommunicationError("Router TP-Link zakończył sesję.")
                    }
                    self.logger.info(Self.category, "Sesja wygasła - logowanie ponowne.")
                    result = try await body(try await self.loggedInClient())
                }
                self.networkFailures = 0
                return result
            } catch let error as RouterCommunicationError {
                self.networkFailures += 1
                if self.networkFailures >= 2 { self.client = nil } // the address may have changed: search again
                throw error
            } catch is TPLinkSessionLost {
                throw RouterCommunicationError("Router TP-Link zakończył sesję.")
            }
        }
    }

    // MARK: Reading

    private func fetchSnapshot() async throws -> TPLinkSnapshot {
        let dump = options.rawDumpDirectory
        var succeeded = false
        defer { if !succeeded { stateLock.withLock { _connected = false } } }
        let (blocks, host) = try await withSession { client -> (TPLinkBlocks, String) in
            typealias S = TPLinkSnapshot
            var blocks = try await client.read([S.device, S.system, S.lan, S.wan, S.stations])
            guard blocks.has(S.stations) else { throw RouterError("Ten model TP-Link nie podaje listy urządzeń w znanym formacie.") }
            // Optional blocks separately: one unknown id can spoil a whole answer on other firmware.
            for ids in [S.Network.all.map(\.block) + ["32|1,0,0", "32|2,0,0"], [S.accessControl, S.blackList], [S.features]] {
                do {
                    blocks.merge(try await client.read(ids))
                } catch is RouterError {
                    continue
                }
            }
            return (blocks, client.host)
        }
        if let dump, !dump.isEmpty { Self.dump(blocks, to: dump) }

        let snapshot = TPLinkSnapshot(blocks, host: host)
        stateLock.withLock {
            _snapshot = (snapshot, Date())
            _connected = true
            _capabilities.rateLimits = snapshot.speedLimitSupported
            _capabilities.blocking = snapshot.blockingSupported
        }
        succeeded = true
        await gate.withLock {
            if !self.macReported {
                self.macReported = true
                self.onRouterFound(host, snapshot.routerMac)
            }
        }
        return snapshot
    }

    /// The last read if it's fresh: one poll asks for the overview, devices, limits... separately.
    private func snapshot(maxAge: TimeInterval = 3) async throws -> TPLinkSnapshot {
        if let cached = stateLock.withLock({ _snapshot }), Date().timeIntervalSince(cached.at) < maxAge { return cached.value }
        return try await fetchSnapshot()
    }

    private func invalidate() {
        stateLock.withLock { _snapshot = nil }
    }

    private static func dump(_ blocks: TPLinkBlocks, to directory: String) {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent("tplink-snapshot.txt")
        try? blocks.redactedDescription().write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static func device(_ s: TPLinkSnapshot.Station) -> NetworkDevice {
        var raw = FieldMap()
        raw["Nazwa"] = s.name
        raw["Adres IP"] = s.ip
        raw["MAC"] = s.mac
        return NetworkDevice(
            name: s.name,
            ipAddress: s.ip.isEmpty ? nil : s.ip,
            macAddress: s.mac,
            connectionType: s.online ? s.connection : nil,
            isConnected: s.online,
            hostId: nil,
            rawFields: raw
        )
    }

    public func getOverview() async throws -> RouterOverview { try await fetchSnapshot().overview }
    public func getDevices() async throws -> [NetworkDevice] { try await snapshot().online.map(Self.device) }
    public func getAllKnownDevices() async throws -> [NetworkDevice] { try await snapshot().stationList.map(Self.device) }
    public func getWanStatus() async throws -> WanStatus { WanStatus(sections: try await snapshot().overview.sections) }

    public func getWifi() async throws -> WifiStatus {
        WifiStatus(bands: try await snapshot().overview.sections.filter { $0.title.hasPrefix("WiFi") }.map(WifiBand.fromSection))
    }

    public func getDeviceRates() async throws -> [DeviceRate] {
        // Connecting is up to the regular poll; this only adds to a working connection.
        guard stateLock.withLock({ _connected }) else {
            throw RouterPausedError(reason: "Oczekiwanie na połączenie z routerem", until: Date())
        }
        let blocks = try await withSession { try await $0.read([TPLinkSnapshot.stations]) }
        return TPLinkSnapshot.parseStations(blocks).filter(\.online).map {
            DeviceRate(ipAddress: $0.ip, downloadBps: $0.downBps, uploadBps: $0.upBps)
        }
    }

    // MARK: Changes

    private func station(mac: String) async throws -> TPLinkSnapshot.Station {
        let wanted = MacAddress.normalize(mac)
        guard let station = try await snapshot(maxAge: 30).stationList.first(where: { $0.mac == wanted }) else {
            throw RouterError("Router TP-Link nie zna urządzenia \(mac).")
        }
        return station
    }

    public func getRateLimits() async throws -> [DeviceRateLimit] {
        try await snapshot().stationList
            .filter { $0.downLimitKbps != nil || $0.upLimitKbps != nil }
            .map { DeviceRateLimit(mac: $0.mac, ipAddress: $0.ip, downloadKbps: $0.downLimitKbps, uploadKbps: $0.upLimitKbps) }
    }

    public func setRateLimit(mac: String, ipAddress: String, downloadKbps: Int?, uploadKbps: Int?) async throws {
        guard capabilities.rateLimits else { throw RouterError("Router TP-Link w tym trybie pracy nie obsługuje limitów prędkości.") }
        let station = try await station(mac: mac)
        let limited = downloadKbps != nil || uploadKbps != nil
        try await command("main staMgt -add mac:\(MacAddress.dashed(mac)) name:\(TPCrypto.encodeURIComponent(station.name))"
            + " upload:\((uploadKbps ?? 0) * 1024) download:\((downloadKbps ?? 0) * 1024) slEnable:\(limited ? 1 : 0)")

        let after = try await self.station(mac: mac)
        guard after.downLimitKbps == downloadKbps, after.upLimitKbps == uploadKbps else {
            throw RouterError("Router TP-Link nie zapisał limitu prędkości.")
        }
    }

    public func removeRateLimit(mac: String) async throws {
        try await setRateLimit(mac: mac, ipAddress: "", downloadKbps: nil, uploadKbps: nil)
    }

    public func renameDevice(mac: String, name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { throw RouterError("Nazwa musi mieć od 1 do 32 znaków.") }
        try await command("main staMgt -add mac:\(MacAddress.dashed(mac)) name:\(TPCrypto.encodeURIComponent(trimmed))")
        guard try await station(mac: mac).name == trimmed else { throw RouterError("Router TP-Link nie zapisał nazwy.") }
    }

    public func getBlockedDevices() async throws -> [DeviceBlock] { try await snapshot().blocked }

    public func blockDevice(mac: String, ipAddress: String) async throws {
        let current = try await fetchSnapshot()
        // Switching a whitelist over to a blacklist would let every other stranger in.
        if current.accessControlEnabled && current.isWhiteList {
            throw RouterError("Kontrola dostępu w routerze działa w trybie białej listy – aplikacja jej nie zmienia. Zablokuj urządzenie w panelu routera.")
        }
        let wanted = MacAddress.normalize(mac)
        if current.blocked.contains(where: { $0.mac == wanted }) { return }
        let name = current.stationList.first { $0.mac == wanted }?.name ?? wanted
        if !current.accessControlEnabled { try await command("advanced bm -enable") }
        if current.isWhiteList { try await command("advanced bm -list black") }
        try await command("advanced bm -add list:black name:\(TPCrypto.encodeURIComponent(name)) mac:\(MacAddress.dashed(mac))")
        guard try await fetchSnapshot().blocked.contains(where: { $0.mac == wanted }) else {
            throw RouterError("Router TP-Link nie zapisał blokady.")
        }
    }

    public func unblockDevice(mac: String) async throws {
        try await command("advanced bm rule -del list:black mac:\(MacAddress.dashed(mac))")
        guard try await !fetchSnapshot().blocked.contains(where: { $0.mac == MacAddress.normalize(mac) }) else {
            throw RouterError("Router TP-Link nie usunął blokady.")
        }
    }

    public func getWifiRadios() async throws -> [WifiRadio] { try await snapshot().radios }

    public func setWifiRadioEnabled(id: Int, enabled: Bool) async throws {
        guard let net = TPLinkSnapshot.Network.all.first(where: { $0.id == id }) else { throw RouterError("Nieznana sieć Wi-Fi (\(id)).") }
        logger.warning(Self.category, "\(enabled ? "Włączanie" : "Wyłączanie") Wi-Fi \(net.band).")
        let value = enabled ? "1" : "0"
        // Like the panel: the main network goes together with its radio, a guest network on its own.
        var blocks = [(id: net.block, fields: [("bEnable", value)])]
        if net.isMain { blocks.append((id: net.radioBlock, fields: [("bEnabled", value)])) }
        let request = blocks
        invalidate()
        do {
            try await withSession { try await $0.write(request) }
        } catch let error as RouterCommunicationError {
            // Restarting the radio can cut this very connection; the state below decides.
            logger.warning(Self.category, "Połączenie przerwane podczas zmiany Wi-Fi - sprawdzanie stanu.", error: error)
        }
        for attempt in 0..<6 {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            do {
                if try await fetchSnapshot().radios.first(where: { $0.id == id })?.enabled == enabled { return }
            } catch is RouterCommunicationError where attempt < 5 {
                continue
            }
        }
        throw RouterError("Router TP-Link nie zmienił stanu Wi-Fi \(net.band).")
    }

    public func reboot() async throws {
        try await withSession { try await $0.reboot() }
        invalidate()
        setPause("Router TP-Link uruchamia się ponownie", 90)
    }

    private func command(_ text: String) async throws {
        defer { invalidate() }
        try await withSession { try await $0.instruct(text) }
    }

    // MARK: Not available on this router

    public func deleteDevice(hostId: Int) async throws {
        throw RouterError("TP-Link sam zarządza listą urządzeń – nie da się z niej usuwać.")
    }

    public func getPriority() async throws -> DevicePriority? { nil }

    public func setPriority(mac: String, ipAddress: String, othersDownloadKbps: Int, othersUploadKbps: Int) async throws {
        throw RouterError("Priorytet urządzenia działa tylko z routerem Netia ADB VV5822.")
    }

    public func removePriority() async throws {}
    public func getConnectionCounters() async throws -> [ConnectionCounter] { [] }
}
