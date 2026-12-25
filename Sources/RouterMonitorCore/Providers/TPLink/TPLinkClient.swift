import Foundation

/// The panel is reachable, but the app deliberately stays logged out for a while (someone else is
/// using the panel, the router is restarting...). Not a fault - the UI shows it as a pause.
public struct RouterPausedError: LocalizedError, Sendable {
    public let reason: String
    public let until: Date

    public init(reason: String, until: Date) {
        self.reason = reason
        self.until = until
    }

    public var errorDescription: String? {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return "\(reason) – wznowienie o \(f.string(from: until))"
    }
}

/// Login problem that retrying on its own will not fix (missing/wrong password, router lockout).
/// The provider stops logging in until the user acts, so the router never locks the panel.
public struct RouterAuthError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The router no longer accepts our session. `timedOut` = it simply expired; otherwise someone else
/// has most likely logged in to the panel.
struct TPLinkSessionLost: Error, Sendable {
    let timedOut: Bool
}

/// Client for TP-Link's "tpos" panel (Archer C80 and relatives): `POST /?code=N&asyn=M`.
///
/// The session token is the XOR-encoded password mixed with a challenge; an AES key is exchanged via
/// RSA, and from then on bodies are AES-CBC encrypted and signed with RSA. The request order follows
/// the panel's own JavaScript (challenge -> RSA key -> login -> AES key).
///
/// The router answers "not logged in" - including the login challenge itself - with HTTP 401 and a
/// regular body, so the status code alone says nothing: the body has to be read.
actor TPLinkClient {
    struct Reply: Sendable {
        let status: Int
        let text: String
        var lines: [String] { text.components(separatedBy: "\r\n") }
        var code: String { lines.first?.trimmingCharacters(in: .whitespaces) ?? "" }
    }

    /// What the router says along with a login challenge or a refused request.
    struct Challenge: Sendable, Equatable {
        let state: Int
        let failedAttempts: Int
        let key: String
        let dictionary: String

        // Panel constants HTTP_CLIENT_*.
        static let full = 0, locked = 1, timeout = 2, wrongPassword = 3, normal = 4, invalid = 5, illegalPassword = 6
        static let maxAttempts = 10

        /// Body: error code, state, failed attempts, key, dictionary (one per line).
        static func parse(_ text: String) -> Challenge? {
            let l = text.components(separatedBy: "\r\n")
            guard l.count >= 5, let state = Int(l[1]), !l[3].isEmpty, !l[4].isEmpty else { return nil }
            return Challenge(state: state, failedAttempts: Int(l[2]) ?? 0, key: l[3], dictionary: l[4])
        }
    }

    let host: String
    private let session: URLSession
    private let logger: RouterLogger

    private var token: String?
    private var rsaN = "", rsaE = "", seq = 0
    private var aesKey = "", aesIV = ""
    private var plainData = false

    var isLoggedIn: Bool { token != nil }

    init(host: String, timeout: TimeInterval = 10, logger: RouterLogger = NullRouterLogger()) {
        self.host = host
        self.logger = logger
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout * 2
        cfg.httpMaximumConnectionsPerHost = 1
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        self.session = URLSession(configuration: cfg)
    }

    deinit { session.invalidateAndCancel() }

    // MARK: Transport

    private func send(code: Int, asyn: Int, withToken: Bool, body: String?, attempts: Int) async throws -> Reply {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.percentEncodedHost = host
        comps.path = "/"
        var query = "code=\(code)&asyn=\(asyn)"
        if withToken, let token { query += "&id=\(token)" }
        comps.percentEncodedQuery = query
        guard let url = comps.url else { throw RouterError("Nieprawidłowy adres routera: \(host)") }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("http://\(host)/", forHTTPHeaderField: "Referer")
        req.setValue("http://\(host)", forHTTPHeaderField: "Origin")
        req.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data((body ?? "").utf8)

        var attempt = 1
        while true {
            do {
                let (data, response) = try await session.data(for: req)
                return Reply(status: (response as? HTTPURLResponse)?.statusCode ?? 0, text: String(decoding: data, as: UTF8.self))
            } catch {
                if Task.isCancelled { throw CancellationError() }
                guard attempt < attempts else {
                    throw RouterCommunicationError("Router TP-Link (\(host)) nie odpowiada.", underlyingError: error)
                }
                try await Task.sleep(nanoseconds: UInt64(400_000_000 * attempt))
                attempt += 1
            }
        }
    }

    // MARK: Login

    /// Whether a TP-Link panel of this kind answers at `host` (no login, nothing is changed).
    static func probe(host: String, timeout: TimeInterval = 2) async -> Bool {
        let client = TPLinkClient(host: host, timeout: timeout)
        guard let reply = try? await client.send(code: 16, asyn: 0, withToken: false, body: "get", attempts: 1) else { return false }
        return parseRsaKey(reply.text) != nil
    }

    static func parseRsaKey(_ text: String) -> (e: String, n: String, seq: Int)? {
        let l = text.components(separatedBy: "\r\n")
        guard l.count >= 4, l[0] == "00000", BigUInt(hex: l[1]) != nil, let n = BigUInt(hex: l[2]), n.bitWidth >= 256,
              let seq = Int(l[3].trimmingCharacters(in: .whitespaces)) else { return nil }
        return (l[1], l[2], seq)
    }

    func login(password: String) async throws {
        token = nil
        plainData = false

        let hello = try await send(code: 2, asyn: 1, withToken: false, body: nil, attempts: 3)
        guard let challenge = Challenge.parse(hello.text) else {
            throw RouterCommunicationError("Router TP-Link nie podał danych do logowania (HTTP \(hello.status), kod \(hello.code)).")
        }
        if challenge.state == Challenge.locked {
            throw RouterAuthError("Router zablokował logowanie po zbyt wielu błędnych próbach. Odczekaj około 2 godziny albo uruchom router ponownie.")
        }

        let keyReply = try await send(code: 16, asyn: 0, withToken: false, body: "get", attempts: 3)
        guard let rsa = Self.parseRsaKey(keyReply.text) else {
            throw RouterCommunicationError("Router TP-Link nie podał klucza szyfrowania.")
        }
        (rsaE, rsaN, seq) = (rsa.e, rsa.n, rsa.seq)
        aesKey = TPCrypto.randomHex(bytes: 8)
        aesIV = TPCrypto.randomHex(bytes: 8)

        let encoded = TPCrypto.xorEncode(password, key: TPCrypto.passwordKey, encoding: TPCrypto.passwordEncoding)
        token = TPCrypto.encodeURIComponent(TPCrypto.xorEncode(encoded, key: challenge.key, encoding: challenge.dictionary))

        do {
            // Never repeated: a refused login counts towards the router's lockout.
            let auth = try await send(code: 7, asyn: 0, withToken: true, body: nil, attempts: 1)
            guard auth.code == "00000" else { throw Self.loginError(auth) }

            guard let wrapped = TPCrypto.rsaEncryptHex("k=\(aesKey)&i=\(aesIV)", modulusHex: rsaN, exponentHex: rsaE) else {
                throw RouterError("Nie udało się zaszyfrować klucza sesji TP-Link.")
            }
            let set = try await send(code: 16, asyn: 0, withToken: true, body: "set \(wrapped)", attempts: 2)
            guard set.code == "00000" else {
                throw RouterCommunicationError("Router TP-Link odrzucił klucz szyfrowania (kod \(set.code)).")
            }
            let check = try await request("0|1,0,0", code: 2, asyn: 1)
            guard check.contains("id 0|1,0,0") else {
                throw RouterCommunicationError("Router TP-Link przyjął hasło, ale nie zwraca danych.")
            }
        } catch {
            token = nil
            throw error
        }
    }

    private static func loginError(_ reply: Reply) -> Error {
        guard let c = Challenge.parse(reply.text) else {
            return RouterCommunicationError("Logowanie do TP-Link nieudane (HTTP \(reply.status), kod \(reply.code)).")
        }
        switch c.state {
        case Challenge.full:
            return RouterPausedError(reason: "Panel TP-Link jest zajęty przez innego użytkownika", until: Date().addingTimeInterval(120))
        case Challenge.locked:
            return RouterAuthError("Router zablokował logowanie po zbyt wielu błędnych próbach. Odczekaj około 2 godziny albo uruchom router ponownie.")
        case Challenge.wrongPassword, Challenge.invalid, Challenge.illegalPassword:
            let left = max(0, Challenge.maxAttempts - c.failedAttempts)
            return RouterAuthError("Hasło do panelu TP-Link jest nieprawidłowe – popraw je w Ustawieniach (pozostało prób: \(left)).")
        default:
            return RouterCommunicationError("Logowanie do TP-Link nieudane (stan \(c.state)).")
        }
    }

    func logout() async {
        guard token != nil else { return }
        _ = try? await send(code: 11, asyn: 0, withToken: true, body: nil, attempts: 1)
        token = nil
    }

    // MARK: Encrypted requests

    private func sign(dataLength: Int) -> String {
        let text = Array("k=\(aesKey)&i=\(aesIV)&s=\(seq + dataLength)")
        return stride(from: 0, to: text.count, by: 53).map { start in
            TPCrypto.rsaEncryptHex(String(text[start..<min(start + 53, text.count)]), modulusHex: rsaN, exponentHex: rsaE) ?? ""
        }.joined()
    }

    private func encrypt(_ text: String) throws -> String {
        guard let data = TPCrypto.aesEncryptBase64(text, key: aesKey, iv: aesIV) else {
            throw RouterError("Nie udało się zaszyfrować żądania do routera TP-Link.")
        }
        return "sign=\(sign(dataLength: data.count))\r\ndata=\(data)"
    }

    static func isPlain(_ text: String) -> Bool {
        let first = text.components(separatedBy: "\r\n").first ?? ""
        return first.count == 5 && first.allSatisfy(\.isNumber)
    }

    private func decrypt(_ text: String) -> String? {
        if text.isEmpty || Self.isPlain(text) { return text }
        guard let plain = TPCrypto.aesDecryptBase64(text, key: aesKey, iv: aesIV), Self.isPlain(plain) else { return nil }
        return plain
    }

    /// Sends one request in the current session and returns the decrypted answer (its first line is "00000").
    private func request(_ text: String, code: Int, asyn: Int) async throws -> String {
        guard token != nil else { throw TPLinkSessionLost(timedOut: true) }
        // Only reads are repeated after a network error; a change might already have been applied.
        let attempts = code == 2 ? 3 : 1
        var reply = try await send(code: code, asyn: asyn, withToken: true, body: plainData ? text : encrypt(text), attempts: attempts)
        if !plainData, reply.text.hasPrefix("00006") {
            plainData = true // encryption switched off in the panel
            reply = try await send(code: code, asyn: asyn, withToken: true, body: text, attempts: attempts)
        }

        let plain = decrypt(reply.text)
        if reply.status == 401 || reply.status == 403 || plain == nil {
            token = nil
            let state = plain.flatMap(Challenge.parse)?.state
            throw TPLinkSessionLost(timedOut: state == Challenge.timeout)
        }
        guard let plain, (200..<300).contains(reply.status) else {
            throw RouterCommunicationError("Router TP-Link zwrócił błąd HTTP \(reply.status).")
        }
        let status = plain.components(separatedBy: "\r\n").first ?? ""
        if status == "00007" {
            token = nil
            throw TPLinkSessionLost(timedOut: false)
        }
        guard status == "00000" || plain.contains("\r\nid ") else {
            throw RouterError("Router TP-Link odrzucił polecenie (kod \(status)).")
        }
        return plain
    }

    /// Reads data blocks, e.g. `["13|1,0,0"]`.
    func read(_ ids: [String]) async throws -> TPLinkBlocks {
        TPLinkBlocks(try await request(ids.joined(separator: "#"), code: 2, asyn: 1))
    }

    /// Runs a panel command, e.g. `main staMgt -add ...`.
    func instruct(_ command: String) async throws {
        _ = try await request(command, code: 0, asyn: 0)
    }

    /// Writes selected fields of one or more blocks.
    func write(_ blocks: [(id: String, fields: [(String, String)])]) async throws {
        let text = blocks.map { b in
            (["id \(b.id)"] + b.fields.map { "\($0.0) \($0.1)" }).joined(separator: "\r\n")
        }.joined(separator: "\r\n")
        _ = try await request(text, code: 1, asyn: 0)
    }

    /// The connection usually drops mid-answer, which is what a restart looks like.
    func reboot() async throws {
        guard token != nil else { throw TPLinkSessionLost(timedOut: true) }
        defer { token = nil }
        do {
            let reply = try await send(code: 6, asyn: 1, withToken: true, body: nil, attempts: 1)
            if reply.status == 401 || reply.status == 403 { throw TPLinkSessionLost(timedOut: false) }
        } catch is RouterCommunicationError {
            logger.info("TPLinkClient", "Połączenie przerwane podczas restartu routera - oczekiwane zachowanie.")
        }
    }
}

/// Decoded answer of the panel: `id N|a,b,c` headers followed by `key value` / `key index value` lines.
struct TPLinkBlocks: Sendable {
    private(set) var blocks: [String: [String]] = [:]

    init(_ text: String) {
        var current: String?
        for line in text.components(separatedBy: "\r\n") {
            if line.hasPrefix("id "), line.contains("|") {
                let id = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                current = id
                blocks[id] = blocks[id] ?? []
            } else if let current, !line.isEmpty {
                blocks[current, default: []].append(line)
            }
        }
    }

    mutating func merge(_ other: TPLinkBlocks) {
        blocks.merge(other.blocks) { _, new in new }
    }

    func has(_ id: String) -> Bool { blocks[id] != nil }

    /// "key value" lines; the first occurrence of a key wins.
    func fields(_ id: String) -> [String: String] {
        var d: [String: String] = [:]
        for line in blocks[id] ?? [] {
            guard let space = line.firstIndex(of: " ") else { continue }
            let key = String(line[..<space])
            if d[key] == nil { d[key] = String(line[line.index(after: space)...]) }
        }
        return d
    }

    /// "key index value" lines grouped by index.
    func rows(_ id: String) -> [[String: String]] {
        var rows: [Int: [String: String]] = [:]
        for line in blocks[id] ?? [] {
            let p = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard p.count >= 2, let index = Int(p[1]) else { continue }
            rows[index, default: [:]][String(p[0])] = p.count == 3 ? String(p[2]) : ""
        }
        return rows.keys.sorted().compactMap { rows[$0] }
    }

    /// All values of an indexed field, e.g. every `dns 0 ...`, `dns 1 ...`.
    func values(_ id: String, _ key: String) -> [String] {
        rows(id).compactMap { $0[key] }
    }

    /// For diagnostics: the content with passwords and keys blanked out.
    func redactedDescription() -> String {
        let secret = ["cPskSecret", "cRadiusSecret", "cKeyVal", "cUsrPIN", "cPassWD", "authKey", "paswd", "psword"]
        return blocks.keys.sorted().map { id in
            let lines = (blocks[id] ?? []).map { line in
                let key = line.split(separator: " ").first.map(String.init) ?? ""
                return secret.contains(key) ? "\(key) ***" : line
            }
            return "id \(id)\n" + lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
