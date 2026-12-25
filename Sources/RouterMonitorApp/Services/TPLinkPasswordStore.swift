import Foundation
import RouterMonitorCore
import Security

/// The TP-Link panel password: in the macOS Keychain, and in memory once read.
///
/// The former TP-Link app kept it in its own Keychain item. macOS asks the user before letting this
/// app read that one; after a yes it is copied to an item of our own, so the question comes once.
final class TPLinkPasswordStore: @unchecked Sendable {
    private static let service = "pl.pokjump.routermonitor.tplink"
    private static let legacyService = "RouterMonitor.TPLink"
    private static let account = "router-admin"

    private enum State {
        case unread
        case reading
        case ready(String?)
        case denied(OSStatus)
    }

    private let lock = NSLock()
    private var state = State.unread

    /// Waits for the Keychain (possibly for the user's answer to its prompt) without blocking a
    /// concurrency thread; stops waiting when the task is cancelled.
    func password() async throws -> String {
        startReading()
        while true {
            switch lock.withLock({ state }) {
            case .ready(let password?) where !password.isEmpty:
                return password
            case .ready:
                throw RouterAuthError("Podaj hasło do panelu TP-Link w Ustawieniach.")
            case .denied(let status):
                lock.withLock { state = .unread } // "Odśwież" asks again
                throw RouterAuthError("Brak dostępu do hasła TP-Link w Pęku kluczy (\(status)). Kliknij „Odśwież” i zezwól na dostęp albo wpisz hasło w Ustawieniach.")
            case .unread, .reading:
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func startReading() {
        let start = lock.withLock { () -> Bool in
            guard case .unread = state else { return false }
            state = .reading
            return true
        }
        guard start else { return }
        Thread.detachNewThread { [self] in
            let result: State
            switch Self.read(Self.service) {
            case .ready(nil):
                result = Self.read(Self.legacyService)
                if case .ready(let password?) = result { _ = Self.write(password) }
            case let other:
                result = other
            }
            lock.withLock {
                if case .reading = state { state = result }
            }
        }
    }

    /// Stores a new password typed in Settings.
    func save(_ password: String) throws {
        let status = Self.write(password)
        lock.withLock { state = .ready(password) }
        guard status == errSecSuccess else {
            throw RouterError("Nie udało się zapisać hasła w Pęku kluczy (\(status)). Zadziała tylko do zamknięcia aplikacji.")
        }
    }

    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func read(_ service: String) -> State {
        var q = query(service)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess: return .ready((out as? Data).map { String(decoding: $0, as: UTF8.self) })
        case errSecItemNotFound: return .ready(nil)
        case let status: return .denied(status)
        }
    }

    private static func write(_ password: String) -> OSStatus {
        let data = [kSecValueData as String: Data(password.utf8)]
        let status = SecItemUpdate(query(service) as CFDictionary, data as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var item = query(service).merging(data) { a, _ in a }
        item[kSecAttrLabel as String] = "Router Monitor – panel TP-Link"
        return SecItemAdd(item as CFDictionary, nil)
    }
}
