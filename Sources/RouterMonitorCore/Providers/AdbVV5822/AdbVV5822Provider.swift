import Foundation

/// RouterProvider implementation for the ADB VV5822 ("epicentro" panel), firmware VV5822_NETIA_7.6.0.0010.
public final class AdbVV5822Provider: RouterProvider, @unchecked Sendable {
    public let kind = RouterKind.adb
    public let capabilities = RouterCapabilities()
    public var panelURL: URL? { options.baseAddress }

    let options: AdbVV5822Options
    let http: RouterHttpClient
    let logger: RouterLogger
    let sessionLock = AsyncLock()
    let qosLock = AsyncLock()

    private let stateLock = NSLock()
    private var _loggedIn = false
    var loggedIn: Bool {
        get { stateLock.withLock { _loggedIn } }
        set { stateLock.withLock { _loggedIn = newValue } }
    }

    private var _knownWifiIds: Set<Int> = []
    func recordWifiIds(_ ids: [Int]) -> [Int] {
        stateLock.withLock {
            for id in ids { _knownWifiIds.insert(id) }
            if _knownWifiIds.isEmpty {
                _knownWifiIds.formUnion([1, 3])
            }
            return _knownWifiIds.sorted()
        }
    }

    public init(options: AdbVV5822Options, logger: RouterLogger = NullRouterLogger()) {
        self.options = options
        self.logger = logger
        self.http = RouterHttpClient(
            baseAddress: options.baseAddress,
            logger: logger,
            timeout: options.timeout,
            maxRetries: options.maxRetries
        )
    }

    public func login() async throws {
        logger.info("AdbVV5822Provider", "Logowanie do panelu routera \(options.baseAddress.absoluteString)...")

        let loginPageHtml = try await http.getHtml(options.loginPath)
        dumpIfEnabled(loginPageHtml, name: "login-page")
        guard !options.password.isEmpty else {
            throw RouterAuthError("Podaj hasło do panelu Netia w Ustawieniach.")
        }

        let page = try AdbLoginPageParser.parse(html: loginPageHtml, baseAddress: options.baseAddress)
        let (userPwd, code998, code999) = LoginHash.computeLoginFields(password: options.password, nonce: page.nonce)

        let postFields: [String: String] = [
            "userName": options.username,
            "userPwd": userPwd,
            "nonce": page.nonce,
            "code1": page.code1,
            "code2": page.code2,
            "code3": page.code3,
            "code998": code998,
            "code999": code999,
            "language": page.language,
            "login": "Zaloguj",
        ]

        let actionPath = pathAndQuery(from: page.action)
        let resultHtml = try await http.postForm(actionPath, fields: postFields)
        dumpIfEnabled(resultHtml, name: "login-result")

        if Self.looksLikeLoginPage(resultHtml) {
            throw RouterError(
                "Logowanie nie powiodło się - po POST nadal widoczna jest strona logowania. " +
                "Sprawdź hasło/login oraz zrzut 'login-result' w trybie surowego dumpu."
            )
        }

        loggedIn = true
        logger.info("AdbVV5822Provider", "Zalogowano pomyślnie.")
    }

    /// Whether this router's login page answers at `baseAddress` (nothing is sent to it).
    public static func probe(baseAddress: URL, timeout: TimeInterval = 10) async -> Bool {
        let client = RouterHttpClient(baseAddress: baseAddress, logger: NullRouterLogger(), timeout: timeout, maxRetries: 1)
        guard let html = try? await client.getHtml(AdbVV5822Options(baseAddress: baseAddress, username: "", password: "").loginPath) else {
            return false
        }
        return (try? AdbLoginPageParser.parse(html: html, baseAddress: baseAddress)) != nil
    }

    public func logout() async throws {
        guard loggedIn else { return }
        _ = try await http.getHtml(options.logoutPath)
        loggedIn = false
        logger.info("AdbVV5822Provider", "Wylogowano.")
    }

    public func getOverview() async throws -> RouterOverview {
        let sections = try await getSections(path: options.overviewPath, dumpName: "overview")
        return RouterOverview(sections: sections)
    }

    public func getDevices() async throws -> [NetworkDevice] {
        let devices = try await getHomenetDevices()
        return devices.filter { $0.isConnected != false }
    }

    public func getAllKnownDevices() async throws -> [NetworkDevice] {
        try await getHomenetDevices()
    }

    public func deleteDevice(hostId: Int) async throws {
        logger.info("AdbVV5822Provider", "Usuwanie urządzenia (hostid=\(hostId)) z listy znanych urządzeń.")
        let html = try await getHtmlEnsureSession(
            "\(options.homenetPath)?action=delhost&hostid=\(hostId)",
            timeout: options.homenetTimeout
        )
        dumpIfEnabled(html, name: "delhost-\(hostId)")
    }

    public func reboot() async throws {
        logger.info("AdbVV5822Provider", "Wysyłanie żądania ponownego uruchomienia routera...")
        _ = try await getHtmlEnsureSession("/ui/dboard?level=2")

        let rebootPageHtml = try await getHtmlEnsureSession(options.rebootPath)
        dumpIfEnabled(rebootPageHtml, name: "reboot-page")

        let actionKey = try RebootPageParser.parseActionKey(html: rebootPageHtml)
        let postFields: [String: String] = [
            "action__key": actionKey,
            "reboot": "Uruchom ponownie",
        ]

        defer { loggedIn = false }
        do {
            _ = try await http.postForm(options.rebootActionPath, fields: postFields)
            logger.info("AdbVV5822Provider", "Żądanie ponownego uruchomienia zostało wysłane do routera.")
        } catch let err as RouterCommunicationError {
            logger.info("AdbVV5822Provider", "Połączenie przerwane w trakcie restartu routera - oczekiwane zachowanie (\(err.localizedDescription)).")
        }
    }

    public func getWanStatus() async throws -> WanStatus {
        let sections = try await getSections(path: options.overviewPath, dumpName: "overview")
        return WanStatus(sections: sections)
    }

    public func getWifi() async throws -> WifiStatus {
        let sections = try await getSections(path: options.overviewPath, dumpName: "overview")
        let bands = sections
            .filter { $0.title.range(of: "wifi", options: .caseInsensitive) != nil && !$0.fields.isEmpty }
            .map(WifiBand.fromSection)
        return WifiStatus(bands: bands)
    }

    private func getHomenetDevices() async throws -> [NetworkDevice] {
        let start = Date()
        let html = try await getHtmlEnsureSession(options.homenetPath, timeout: options.homenetTimeout)
        dumpIfEnabled(html, name: "homenet")

        let elapsed = Date().timeIntervalSince(start)
        if elapsed > options.homenetTimeout / 2 {
            logger.warning(
                "AdbVV5822Provider",
                String(format: "Strona %@ generowała się %.1f s (limit %.0f s) - router wolno renderuje długą listę znanych urządzeń; usunięcie nieaktywnych urządzeń ją przyspieszy.",
                       options.homenetPath, elapsed, options.homenetTimeout)
            )
        }

        let blocks = HomenetPageParser.parseDeviceBlocks(html: html)
        if blocks.isEmpty {
            logger.warning("AdbVV5822Provider", "Strona \(options.homenetPath) nie zwróciła żadnych urządzeń - sprawdź zrzut 'homenet'.")
        }

        return blocks.compactMap { block -> NetworkDevice? in
            guard !block.section.fields.isEmpty else { return nil }
            return NetworkDevice.fromSection(block.section, hostId: block.hostId)
        }
    }

    private func getSections(path: String, dumpName: String) async throws -> [InfoSection] {
        let html = try await getHtmlEnsureSession(path)
        dumpIfEnabled(html, name: dumpName)

        let sections = InfoFieldParser.parseSections(html: html)
        if sections.isEmpty {
            logger.warning("AdbVV5822Provider", "Strona \(path) nie zwróciła żadnych sekcji .infoField/.panel - sprawdź zrzut '\(dumpName)'.")
        }
        return sections
    }

    func getHtmlEnsureSession(_ path: String, timeout: TimeInterval? = nil) async throws -> String {
        try await ensureLoggedIn()
        let html = try await http.getHtml(path, timeout: timeout)
        if !Self.looksLikeLoginPage(html) {
            return html
        }

        logger.warning("AdbVV5822Provider", "Sesja wygasła podczas pobierania \(path) - logowanie ponowne.")
        try await forceLogin()
        return try await http.getHtml(path, timeout: timeout)
    }

    private func ensureLoggedIn() async throws {
        if loggedIn { return }
        try await sessionLock.withLock {
            if !self.loggedIn {
                try await self.login()
            }
        }
    }

    private func forceLogin() async throws {
        try await sessionLock.withLock {
            try await self.login()
        }
    }

    static func looksLikeLoginPage(_ html: String) -> Bool {
        let hasPassword = html.range(of: #"type\s*=\s*["']?password"#, options: [.regularExpression, .caseInsensitive]) != nil
        let hasInfoField = html.range(of: "infoField", options: .caseInsensitive) != nil
        return hasPassword && !hasInfoField
    }

    func dumpIfEnabled(_ html: String, name: String) {
        guard let dir = options.rawDumpDirectory, !dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let fileName = "\(formatter.string(from: Date()))-\(name).html"
        let fullPath = (dir as NSString).appendingPathComponent(fileName)
        try? html.write(toFile: fullPath, atomically: true, encoding: .utf8)
        logger.debug("AdbVV5822Provider", "Zapisano surowy zrzut HTML: \(fullPath)")
    }

    private func pathAndQuery(from url: URL) -> String {
        if let query = url.query, !query.isEmpty {
            return "\(url.path)?\(query)"
        }
        return url.path.isEmpty ? "/ui/login" : url.path
    }
}
