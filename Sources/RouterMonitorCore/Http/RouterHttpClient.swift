import Foundation

public struct RouterCommunicationError: LocalizedError, Sendable {
    public let message: String
    public let underlyingError: Error?

    public init(_ message: String, underlyingError: Error? = nil) {
        self.message = message
        self.underlyingError = underlyingError
    }

    public var errorDescription: String? {
        if let underlyingError {
            return "\(message) (\(underlyingError.localizedDescription))"
        }
        return message
    }
}

public struct RouterError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Thin HTTP wrapper around a cookie-based session with the router's web UI:
/// actor-serialized requests (so only one request is ever in flight), Connection: close,
/// per-attempt timeouts, and exponential backoff retries.
public actor RouterHttpClient {
    public let baseAddress: URL
    private let session: URLSession
    private let logger: RouterLogger
    private let maxRetries: Int
    private let defaultTimeout: TimeInterval

    public init(baseAddress: URL, logger: RouterLogger, timeout: TimeInterval = 10, maxRetries: Int = 3) {
        self.baseAddress = baseAddress
        self.logger = logger
        self.maxRetries = max(1, maxRetries)
        self.defaultTimeout = timeout

        let config = URLSessionConfiguration.ephemeral
        // Keep ephemeral's built-in in-memory HTTPCookieStorage — calling HTTPCookieStorage()
        // directly on macOS creates an unbacked instance that silently drops all cookies.
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 1
        // We enforce per-request timeout explicitly.
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 300

        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func getHtml(_ path: String, timeout: TimeInterval? = nil) async throws -> String {
        let url = try resolveURL(path)
        return try await sendWithRetry(path: path, timeout: timeout) { attemptTimeout in
            var req = URLRequest(url: url, timeoutInterval: attemptTimeout)
            req.httpMethod = "GET"
            req.setValue("close", forHTTPHeaderField: "Connection")
            return req
        }
    }

    public func postForm(_ path: String, fields: [String: String], timeout: TimeInterval? = nil) async throws -> String {
        let ordered = fields.sorted(by: { $0.key < $1.key }).map { ($0.key, $0.value) }
        return try await postForm(path, fields: ordered, timeout: timeout)
    }

    public func postForm(_ path: String, fields: [(String, String)], timeout: TimeInterval? = nil) async throws -> String {
        let url = try resolveURL(path)
        let bodyData = Self.encodeForm(fields)
        return try await sendWithRetry(path: path, timeout: timeout) { attemptTimeout in
            var req = URLRequest(url: url, timeoutInterval: attemptTimeout)
            req.httpMethod = "POST"
            req.setValue("close", forHTTPHeaderField: "Connection")
            req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
            return req
        }
    }

    private func resolveURL(_ path: String) throws -> URL {
        guard let url = URL(string: path, relativeTo: baseAddress)?.absoluteURL else {
            throw RouterError("Nieprawidłowy adres ścieżki: \(path)")
        }
        return url
    }

    private func sendWithRetry(
        path: String,
        timeout: TimeInterval?,
        requestBuilder: @Sendable (TimeInterval) -> URLRequest
    ) async throws -> String {
        let attemptTimeout = timeout ?? defaultTimeout

        var attempt = 1
        while true {
            try Task.checkCancellation()
            do {
                let request = requestBuilder(attemptTimeout)
                let (data, response) = try await fetchWithTimeout(request: request, timeout: attemptTimeout, path: path)
                guard let http = response as? HTTPURLResponse else {
                    throw RouterCommunicationError("Nieprawidłowa odpowiedź HTTP dla \(path).")
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw RouterCommunicationError("Router zwrócił status HTTP \(http.statusCode) dla \(path).")
                }
                return String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? ""
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if attempt >= maxRetries {
                    throw RouterCommunicationError("Żądanie HTTP \(path) nie powiodło się po \(maxRetries) próbach.", underlyingError: error)
                }
                let delayMs = UInt64(300.0 * pow(2.0, Double(attempt - 1)))
                logger.warning(
                    "RouterHttpClient",
                    "Żądanie HTTP \(path) nieudane (próba \(attempt)/\(maxRetries)), ponawiam za \(delayMs) ms",
                    error: error
                )
                try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                attempt += 1
            }
        }
    }

    private func fetchWithTimeout(request: URLRequest, timeout: TimeInterval, path: String) async throws -> (Data, URLResponse) {
        let session = self.session
        return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask {
                try await session.data(for: request)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(1.0, timeout) * 1_000_000_000))
                throw RouterCommunicationError("Router nie odpowiedział na \(path) w ciągu \(Int(timeout)) s.")
            }
            guard let first = try await group.next() else {
                throw RouterCommunicationError("Brak odpowiedzi dla \(path).")
            }
            group.cancelAll()
            return first
        }
    }

    public static func encodeForm(_ fields: [String: String]) -> Data {
        encodeForm(fields.sorted(by: { $0.key < $1.key }).map { ($0.key, $0.value) })
    }

    public static func encodeForm(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        let encoded = fields
            .map { key, value -> String in
                let k = (key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)
                    .replacingOccurrences(of: "%20", with: "+")
                let v = (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)
                    .replacingOccurrences(of: "%20", with: "+")
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
        return Data(encoded.utf8)
    }
}
