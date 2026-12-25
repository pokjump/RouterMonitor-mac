import Foundation
import Network
import CryptoKit
import Darwin
import RouterMonitorCore

/// Embedded HTTP/1.1 server on LAN (Network.framework) serving the mobile web UI and JSON API.
final class WebServer: @unchecked Sendable {
    private static let cookieName = "rm_session"
    private static let maxFailedLogins = 5
    private static let lockoutDuration: TimeInterval = 5 * 60

    private let provider: RouterProvider
    private let polling: PollingService
    private let rateLimits: RateLimitService
    private let usage: TrafficUsageService
    private let exclusions: [InactiveExclusion]
    private let logger: RouterLogger
    let port: UInt16
    private let pin: String
    private let sessionToken: String

    private let stateLock = NSLock()
    private var overview: RouterOverview?
    private var devices: [NetworkDevice] = []
    private var isOnline = false
    private var statusMessage = "Łączenie z routerem..."
    private var lastUpdated: Date?

    private let loginLock = NSLock()
    private var failedLogins = 0
    private var lockedUntil: Date = .distantPast

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "pl.pokjump.routermonitor.webserver", qos: .userInitiated)
    private let pageHTML: String

    init(
        provider: RouterProvider,
        polling: PollingService,
        rateLimits: RateLimitService,
        usage: TrafficUsageService,
        exclusions: [InactiveExclusion],
        port: Int,
        pin: String,
        logger: RouterLogger
    ) {
        self.provider = provider
        self.polling = polling
        self.rateLimits = rateLimits
        self.usage = usage
        self.exclusions = exclusions
        self.port = UInt16(clamping: port)
        self.pin = pin
        self.logger = logger

        let key = SymmetricKey(data: Data(pin.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data("RouterMonitor.WebSession.v1".utf8), using: key)
        self.sessionToken = mac.map { String(format: "%02X", $0) }.joined()
        self.pageHTML = Self.loadPageHTML()

        polling.onDataUpdated { [weak self] overview, devices in
            self?.onDataUpdated(overview: overview, devices: devices)
        }
        polling.onPollFailed { [weak self] error in
            self?.onPollFailed(error: error)
        }
    }

    var urls: [String] {
        Self.getLanIPv4Addresses().map { "http://\($0):\(port)" }
    }

    func start() async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw RouterError("Nieprawidłowy numer portu: \(port)")
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params, on: nwPort)
        self.listener = listener

        final class OnceGate: @unchecked Sendable {
            private let lock = NSLock()
            private var fired = false
            func tryFire() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if fired { return false }
                fired = true
                return true
            }
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = OnceGate()

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.tryFire() { continuation.resume() }
                case .failed(let error):
                    if gate.tryFire() { continuation.resume(throwing: error) }
                case .cancelled:
                    if gate.tryFire() { continuation.resume(throwing: RouterError("Serwer WWW został zatrzymany podczas uruchamiania.")) }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            listener.start(queue: queue)
        }

        logger.info("WebServer", "Serwer WWW nasłuchuje na porcie \(port): \(urls.joined(separator: ", "))")
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var acc = buffer
            if let data { acc.append(data) }

            if let parsed = Self.tryParseHTTPRequest(acc) {
                let remoteIp = Self.remoteAddress(of: connection)
                Task.detached(priority: .userInitiated) {
                    let response = await self.route(parsed, remoteIp: remoteIp)
                    self.sendResponse(response, on: connection)
                }
                return
            }

            if isComplete || acc.count > 1_048_576 {
                connection.cancel()
                return
            }
            self.receiveRequest(on: connection, buffer: acc)
        }
    }

    private func sendResponse(_ response: HTTPResponse, on connection: NWConnection) {
        let data = response.serialize()
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func route(_ req: HTTPRequest, remoteIp: String) async -> HTTPResponse {
        let path = req.path
        let isPublic = (path == "/" || path == "/api/login")

        if !isPublic && !isAuthenticated(req) {
            return HTTPResponse(status: 401, reason: "Unauthorized")
        }

        if req.method == "POST" && req.header("x-routermonitor") != "1" {
            return HTTPResponse(status: 400, reason: "Bad Request")
        }

        switch (req.method, path) {
        case ("GET", "/"):
            return HTTPResponse(status: 200, reason: "OK", contentType: "text/html; charset=utf-8", body: Data(pageHTML.utf8))

        case ("POST", "/api/login"):
            return handleLogin(req, remoteIp: remoteIp)

        case ("POST", "/api/logout"):
            return HTTPResponse(
                status: 200,
                reason: "OK",
                extraHeaders: ["Set-Cookie": "\(Self.cookieName)=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict"]
            )

        case ("GET", "/api/state"):
            usage.touch()
            return .json(buildState())

        case ("POST", "/api/retry"):
            usage.touch()
            await provider.resume()
            await polling.pollNow()
            return .json(buildState())

        case ("POST", "/api/reboot"):
            do {
                try await provider.reboot()
                logger.warning("WebServer", "Router został zrestartowany z telefonu (\(remoteIp)).")
                return HTTPResponse(status: 200, reason: "OK")
            } catch {
                logger.error("WebServer", "Nie udało się zrestartować routera (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

        case ("GET", "/api/inactive"):
            do {
                let all = try await provider.getAllKnownDevices()
                let removable = provider.capabilities.deviceRemoval
                let inactive = all
                    .filter { $0.isConnected == false && ($0.hostId != nil || !removable) }
                    .excluding(exclusions)
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    .map(Self.deviceDto)
                return .json(inactive)
            } catch {
                logger.error("WebServer", "Nie udało się wczytać nieaktywnych urządzeń (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

        case ("GET", "/api/limits"):
            let refresh = req.queryParams["refresh"]?.lowercased() == "true"
            do {
                if refresh || !rateLimits.isLoaded {
                    try await rateLimits.refresh()
                }
            } catch {
                logger.error("WebServer", "Nie udało się wczytać limitów prędkości (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

            let entries = rateLimits.getEntries().map { e -> [String: Any] in
                var dict: [String: Any] = [
                    "mac": e.mac,
                    "name": e.name,
                    "online": e.isOnline,
                    "priority": e.isPriority,
                    "blocked": e.isBlocked,
                ]
                dict["ip"] = e.ipAddress ?? NSNull()
                dict["downKbps"] = e.downloadKbps ?? NSNull()
                dict["upKbps"] = e.uploadKbps ?? NSNull()
                return dict
            }
            return .json(entries)

        case ("GET", "/api/priority"):
            guard let p = rateLimits.getPriority() else {
                return HTTPResponse(status: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: Data("null".utf8))
            }
            let obj: [String: Any] = [
                "mac": p.mac,
                "name": p.name,
                "ip": p.ipAddress ?? NSNull(),
                "online": p.isOnline,
                "othersDownKbps": p.othersDownloadKbps ?? NSNull(),
                "othersUpKbps": p.othersUploadKbps ?? NSNull(),
            ]
            return .json(obj)

        case ("POST", "/api/priority"):
            guard let body = try? JSONDecoder().decode(PriorityRequest.self, from: req.body) else {
                return .json(["error": "Nieprawidłowe dane priorytetu."], status: 400)
            }
            let remove = (body.mac?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if !remove {
                guard let down = body.othersDownKbps, let up = body.othersUpKbps,
                      down > 0, down <= 1_000_000, up > 0, up <= 1_000_000
                else {
                    return .json(["error": "Nieprawidłowe dane priorytetu."], status: 400)
                }
            }
            do {
                if remove {
                    try await rateLimits.removePriority()
                } else {
                    try await rateLimits.setPriority(mac: body.mac!, othersDownloadKbps: body.othersDownKbps!, othersUploadKbps: body.othersUpKbps!)
                }
                logger.warning("WebServer", "Priorytet z telefonu (\(remoteIp)): \(remove ? "wyłączony" : body.mac!), pozostałe ↓ \(body.othersDownKbps.map(String.init) ?? "-") kbps, ↑ \(body.othersUpKbps.map(String.init) ?? "-") kbps.")
                return HTTPResponse(status: 200, reason: "OK")
            } catch {
                logger.error("WebServer", "Nie udało się zmienić priorytetu (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

        case ("POST", "/api/limits"):
            guard let body = try? JSONDecoder().decode(RateLimitRequest.self, from: req.body),
                  let mac = body.mac?.trimmingCharacters(in: .whitespacesAndNewlines), !mac.isEmpty
            else {
                return .json(["error": "Nieprawidłowe dane limitu."], status: 400)
            }
            if let d = body.downKbps, d <= 0 || d > 1_000_000 {
                return .json(["error": "Nieprawidłowe dane limitu."], status: 400)
            }
            if let u = body.upKbps, u <= 0 || u > 1_000_000 {
                return .json(["error": "Nieprawidłowe dane limitu."], status: 400)
            }
            do {
                try await rateLimits.set(mac: mac, downloadKbps: body.downKbps, uploadKbps: body.upKbps)
                logger.warning("WebServer", "Limit prędkości z telefonu (\(remoteIp)) dla \(mac): pobieranie \(body.downKbps.map(String.init) ?? "brak") kbps, wysyłanie \(body.upKbps.map(String.init) ?? "brak") kbps.")
                return HTTPResponse(status: 200, reason: "OK")
            } catch {
                logger.error("WebServer", "Nie udało się zmienić limitu prędkości dla \(mac) (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

        case ("POST", "/api/block"):
            guard let body = try? JSONDecoder().decode(BlockRequest.self, from: req.body),
                  let mac = body.mac?.trimmingCharacters(in: .whitespacesAndNewlines), !mac.isEmpty,
                  let blocked = body.blocked
            else {
                return .json(["error": "Nieprawidłowe dane blokady."], status: 400)
            }
            do {
                try await rateLimits.setBlocked(mac: mac, blocked: blocked)
                logger.warning("WebServer", "\(blocked ? "Zablokowano" : "Odblokowano") internet z telefonu (\(remoteIp)) dla \(mac).")
                return HTTPResponse(status: 200, reason: "OK")
            } catch {
                logger.error("WebServer", "Nie udało się zmienić blokady dla \(mac) (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

        case ("POST", "/api/rename"):
            guard let body = try? JSONDecoder().decode(RenameRequest.self, from: req.body),
                  let mac = body.mac?.trimmingCharacters(in: .whitespacesAndNewlines), !mac.isEmpty,
                  let name = body.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
            else {
                return .json(["error": "Podaj nazwę urządzenia."], status: 400)
            }
            do {
                try await provider.renameDevice(mac: mac, name: name)
                logger.warning("WebServer", "Zmieniono nazwę \(mac) na „\(name)” z telefonu (\(remoteIp)).")
                await polling.pollNow()
                return HTTPResponse(status: 200, reason: "OK")
            } catch {
                logger.error("WebServer", "Nie udało się zmienić nazwy \(mac) (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

        case ("GET", "/api/wifi"):
            do {
                let radios = try await provider.getWifiRadios()
                let list: [[String: Any]] = radios.map { r in
                    [
                        "id": r.id,
                        "band": r.band,
                        "ssid": r.ssid ?? NSNull(),
                        "enabled": r.enabled,
                        "open": r.isOpen,
                    ]
                }
                return .json(list)
            } catch {
                logger.error("WebServer", "Nie udało się wczytać stanu Wi-Fi (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

        case ("POST", "/api/wifi"):
            guard let body = try? JSONDecoder().decode(WifiRequest.self, from: req.body),
                  let id = body.id,
                  let enabled = body.enabled
            else {
                return .json(["error": "Nieprawidłowe dane Wi-Fi."], status: 400)
            }
            do {
                try await provider.setWifiRadioEnabled(id: id, enabled: enabled)
                logger.warning("WebServer", "\(enabled ? "Włączono" : "Wyłączono") Wi-Fi (if=\(id)) z telefonu (\(remoteIp)).")
                return HTTPResponse(status: 200, reason: "OK")
            } catch {
                logger.error("WebServer", "Nie udało się zmienić stanu Wi-Fi (żądanie z telefonu).", error: error)
                return .json(["error": error.localizedDescription], status: 502)
            }

        default:
            if req.method == "POST", let hostId = Self.parseDeleteHostId(path) {
                do {
                    try await provider.deleteDevice(hostId: hostId)
                    return HTTPResponse(status: 200, reason: "OK")
                } catch {
                    logger.error("WebServer", "Nie udało się usunąć urządzenia hostid=\(hostId) (żądanie z telefonu).", error: error)
                    return .json(["error": error.localizedDescription], status: 502)
                }
            }
            return HTTPResponse(status: 404, reason: "Not Found")
        }
    }

    private func handleLogin(_ req: HTTPRequest, remoteIp: String) -> HTTPResponse {
        let decoded = try? JSONDecoder().decode(LoginRequest.self, from: req.body)
        let candidate = decoded?.pin?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let outcome: HTTPResponse? = loginLock.withLock {
            if Date() < lockedUntil {
                return .json(["error": "Za dużo błędnych prób. Spróbuj ponownie za kilka minut."], status: 429)
            }

            if !Self.constantTimeEquals(candidate, pin) {
                failedLogins += 1
                if failedLogins >= Self.maxFailedLogins {
                    failedLogins = 0
                    lockedUntil = Date().addingTimeInterval(Self.lockoutDuration)
                    logger.warning("WebServer", "Serwer WWW: zablokowano logowanie po \(Self.maxFailedLogins) błędnych PIN-ach (ostatnio z \(remoteIp)).")
                }
                return .json(["error": "Nieprawidłowy PIN."], status: 401)
            }

            failedLogins = 0
            return nil
        }

        if let errResp = outcome {
            return errResp
        }

        logger.info("WebServer", "Serwer WWW: zalogowano z \(remoteIp).")
        let maxAge = 180 * 24 * 3600
        return HTTPResponse(
            status: 200,
            reason: "OK",
            extraHeaders: ["Set-Cookie": "\(Self.cookieName)=\(sessionToken); Path=/; Max-Age=\(maxAge); HttpOnly; SameSite=Strict"]
        )
    }

    private func isAuthenticated(_ req: HTTPRequest) -> Bool {
        guard let value = req.cookies[Self.cookieName] else { return false }
        return Self.constantTimeEquals(value, sessionToken)
    }

    private func buildState() -> [String: Any] {
        let c = provider.capabilities
        let caps: [String: Any] = [
            "limits": c.rateLimits, "priority": c.priority, "blocking": c.blocking, "blockDisconnects": c.blockDisconnects,
            "removal": c.deviceRemoval, "rename": c.rename, "slow": c.slowChanges,
        ]
        let total = c.deviceRates ? usage.total : nil
        return stateLock.withLock {
            let o = overview
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"

            let wifi: [[String: Any]] = o?.sections
                .filter { $0.title.range(of: "wifi", options: .caseInsensitive) != nil }
                .map(WifiBand.fromSection)
                .map { b in
                    [
                        "title": b.title,
                        "state": b.enabled ?? NSNull(),
                        "ssid": b.ssid ?? NSNull(),
                        "encryption": b.encryption ?? NSNull(),
                    ]
                } ?? []

            let usageUpdatedAt = usage.updatedAt
            let usageMap = usageUpdatedAt == nil ? nil : usage.current
            let sortedDevices: [[String: Any]] = devices
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                .map { d in
                    let u = TrafficUsageService.lookup(usageMap, deviceIp: d.ipAddress)
                    return [
                        "hostId": d.hostId ?? NSNull(),
                        "name": d.name,
                        "ip": d.ipAddress ?? NSNull(),
                        "mac": d.macAddress ?? NSNull(),
                        "connection": d.connectionType ?? NSNull(),
                        "downBps": u?.downloadBps ?? NSNull(),
                        "upBps": u?.uploadBps ?? NSNull(),
                    ]
                }

            return [
                "online": isOnline,
                "status": statusMessage,
                "lastUpdated": lastUpdated.map { formatter.string(from: $0) } ?? NSNull(),
                "model": o?.model ?? NSNull(),
                "firmware": o?.firmware ?? NSNull(),
                "uptime": o?.uptime ?? NSNull(),
                "wanIp": o?.wanIp ?? NSNull(),
                "gateway": o?.gateway ?? NSNull(),
                "dns": o?.dns ?? NSNull(),
                "downstream": o?.find("transfer pobiera", "downstream", "download") ?? total.map { TrafficUsageService.format($0.downloadBps) } ?? NSNull(),
                "upstream": o?.find("transfer wysył", "upstream", "upload") ?? total.map { TrafficUsageService.format($0.uploadBps) } ?? NSNull(),
                "workMode": o?.workMode ?? NSNull(),
                "isGateway": o?.isGateway ?? true,
                "caps": caps,
                "wifi": wifi,
                "devices": sortedDevices,
                "usageUpdated": usageUpdatedAt.map { formatter.string(from: $0) } ?? NSNull(),
            ]
        }
    }

    private static func deviceDto(_ d: NetworkDevice) -> [String: Any] {
        [
            "hostId": d.hostId ?? NSNull(),
            "name": d.name,
            "ip": d.ipAddress ?? NSNull(),
            "mac": d.macAddress ?? NSNull(),
            "connection": d.connectionType ?? NSNull(),
        ]
    }

    private func onDataUpdated(overview: RouterOverview, devices: [NetworkDevice]) {
        stateLock.withLock {
            self.overview = overview
            self.devices = devices
            self.isOnline = true
            self.statusMessage = "Połączono"
            self.lastUpdated = Date()
        }
    }

    private func onPollFailed(error: Error) {
        stateLock.withLock {
            self.isOnline = false
            self.statusMessage = error.connectionStatusText
        }
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    private static func parseDeleteHostId(_ path: String) -> Int? {
        let prefix = "/api/devices/"
        let suffix = "/delete"
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { return nil }
        let inner = path.dropFirst(prefix.count).dropLast(suffix.count)
        return Int(inner)
    }

    private static func remoteAddress(of connection: NWConnection) -> String {
        switch connection.endpoint {
        case .hostPort(let host, _):
            return "\(host)"
        default:
            return "unknown"
        }
    }

    private static func loadPageHTML() -> String {
        if let url = Bundle.module.url(forResource: "index", withExtension: "html"),
           let html = try? String(contentsOf: url, encoding: .utf8)
        {
            return html
        }
        if let url = Bundle.main.url(forResource: "index", withExtension: "html"),
           let html = try? String(contentsOf: url, encoding: .utf8)
        {
            return html
        }
        return "<!doctype html><html><body><h1>Router Monitor</h1><p>Brak zasobu index.html</p></body></html>"
    }

    static func getLanIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                if name.hasPrefix("en") || name.hasPrefix("bridge") {
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(decoding: hostBuffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        if !ip.hasPrefix("169.254.") && !result.contains(ip) {
                            result.append(ip)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }

    // MARK: - Minimal HTTP/1.1 parser & serializer

    struct HTTPRequest {
        let method: String
        let path: String
        let queryParams: [String: String]
        let headers: [String: String]
        let cookies: [String: String]
        let body: Data

        func header(_ name: String) -> String? {
            headers[name.lowercased()]
        }
    }

    struct HTTPResponse {
        let status: Int
        let reason: String
        var contentType: String?
        var body: Data = Data()
        var extraHeaders: [String: String] = [:]

        static func json(_ object: Any, status: Int = 200) -> HTTPResponse {
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data("{}".utf8)
            let reason: String
            switch status {
            case 200: reason = "OK"
            case 400: reason = "Bad Request"
            case 401: reason = "Unauthorized"
            case 429: reason = "Too Many Requests"
            case 502: reason = "Bad Gateway"
            default: reason = "Error"
            }
            return HTTPResponse(status: status, reason: reason, contentType: "application/json; charset=utf-8", body: data)
        }

        func serialize() -> Data {
            var headerLines = [
                "HTTP/1.1 \(status) \(reason)",
                "Cache-Control: no-store",
                "Content-Length: \(body.count)",
                "Connection: close",
            ]
            if let contentType {
                headerLines.append("Content-Type: \(contentType)")
            }
            for (k, v) in extraHeaders {
                headerLines.append("\(k): \(v)")
            }
            var data = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
            data.append(body)
            return data
        }
    }

    private static func tryParseHTTPRequest(_ data: Data) -> HTTPRequest? {
        let separator = Data([13, 10, 13, 10]) // \r\n\r\n
        guard let headerRange = data.range(of: separator) else { return nil }

        let headerData = data[..<headerRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerRange.upperBound
        let availableBody = data.count - bodyStart
        if availableBody < contentLength {
            return nil
        }

        let body = contentLength > 0 ? data[bodyStart..<(bodyStart + contentLength)] : Data()

        let (path, queryParams): (String, [String: String])
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            let queryStr = String(rawTarget[rawTarget.index(after: qIdx)...])
            var qp: [String: String] = [:]
            for pair in queryStr.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    qp[String(kv[0])] = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                }
            }
            queryParams = qp
        } else {
            path = rawTarget
            queryParams = [:]
        }

        var cookies: [String: String] = [:]
        if let cookieHeader = headers["cookie"] {
            for pair in cookieHeader.split(separator: ";") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    cookies[kv[0].trimmingCharacters(in: .whitespaces)] = kv[1].trimmingCharacters(in: .whitespaces)
                }
            }
        }

        return HTTPRequest(
            method: method,
            path: path,
            queryParams: queryParams,
            headers: headers,
            cookies: cookies,
            body: Data(body)
        )
    }

    private struct LoginRequest: Decodable {
        let pin: String?
    }

    private struct RateLimitRequest: Decodable {
        let mac: String?
        let downKbps: Int?
        let upKbps: Int?
    }

    private struct PriorityRequest: Decodable {
        let mac: String?
        let othersDownKbps: Int?
        let othersUpKbps: Int?
    }

    private struct BlockRequest: Decodable {
        let mac: String?
        let blocked: Bool?
    }

    private struct RenameRequest: Decodable {
        let mac: String?
        let name: String?
    }

    private struct WifiRequest: Decodable {
        let id: Int?
        let enabled: Bool?
    }
}
