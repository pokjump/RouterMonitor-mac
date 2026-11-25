import Foundation
import RouterMonitorCore

struct RateLimitEntry: Sendable, Equatable {
    let mac: String
    let name: String
    let ipAddress: String?
    let isOnline: Bool
    let downloadKbps: Int?
    let uploadKbps: Int?
    let isPriority: Bool
}

struct PriorityInfo: Sendable, Equatable {
    let mac: String
    let name: String
    let ipAddress: String?
    let isOnline: Bool
    let othersDownloadKbps: Int?
    let othersUploadKbps: Int?
}

final class RateLimitService: @unchecked Sendable {
    private let provider: RouterProvider
    private let logger: RouterLogger
    private let gate = AsyncLock()
    private let stateLock = NSLock()

    private var limits: [DeviceRateLimit]?
    private var priority: DevicePriority?
    private var onlineDevices: [NetworkDevice] = []
    private var names: [String: String] = [:]
    private var ipSyncRunning = false
    private var changedHandlers: [@Sendable () -> Void] = []

    init(provider: RouterProvider, polling: PollingService, logger: RouterLogger) {
        self.provider = provider
        self.logger = logger
        polling.onDataUpdated { [weak self] _, devices in
            self?.onDevicesUpdated(devices)
        }
    }

    var isLoaded: Bool {
        stateLock.withLock { limits != nil }
    }

    func onChanged(_ handler: @escaping @Sendable () -> Void) {
        stateLock.withLock { changedHandlers.append(handler) }
    }

    func getEntries() -> [RateLimitEntry] {
        stateLock.withLock {
            var limitsByMac: [String: DeviceRateLimit] = [:]
            for l in limits ?? [] {
                limitsByMac[l.mac.lowercased()] = l
            }
            let priorityMac = priority?.mac.lowercased()
            func isPrio(_ mac: String) -> Bool { mac.lowercased() == priorityMac }

            var rows: [RateLimitEntry] = []
            for device in onlineDevices {
                guard let mac = device.macAddress, !mac.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                let limit = limitsByMac.removeValue(forKey: mac.lowercased())
                rows.append(RateLimitEntry(
                    mac: mac,
                    name: device.name,
                    ipAddress: Self.cleanIp(device.ipAddress),
                    isOnline: true,
                    downloadKbps: limit?.downloadKbps,
                    uploadKbps: limit?.uploadKbps,
                    isPriority: isPrio(mac)
                ))
            }

            for limit in limitsByMac.values {
                rows.append(RateLimitEntry(
                    mac: limit.mac,
                    name: names[limit.mac.lowercased()] ?? limit.mac,
                    ipAddress: limit.ipAddress,
                    isOnline: false,
                    downloadKbps: limit.downloadKbps,
                    uploadKbps: limit.uploadKbps,
                    isPriority: isPrio(limit.mac)
                ))
            }

            if let p = priority, !rows.contains(where: \.isPriority) {
                rows.append(RateLimitEntry(
                    mac: p.mac,
                    name: names[p.mac.lowercased()] ?? p.mac,
                    ipAddress: p.ipAddress,
                    isOnline: false,
                    downloadKbps: nil,
                    uploadKbps: nil,
                    isPriority: true
                ))
            }

            return rows.sorted { a, b in
                if a.isPriority != b.isPriority { return a.isPriority }
                let aHas = a.downloadKbps != nil || a.uploadKbps != nil
                let bHas = b.downloadKbps != nil || b.uploadKbps != nil
                if aHas != bHas { return aHas }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }
    }

    func getPriority() -> PriorityInfo? {
        stateLock.withLock {
            guard let p = priority else { return nil }
            let device = onlineDevices.first(where: { $0.macAddress?.caseInsensitiveCompare(p.mac) == .orderedSame })
            return PriorityInfo(
                mac: p.mac,
                name: device?.name ?? names[p.mac.lowercased()] ?? p.mac,
                ipAddress: p.ipAddress,
                isOnline: device != nil,
                othersDownloadKbps: p.othersDownloadKbps,
                othersUploadKbps: p.othersUploadKbps
            )
        }
    }

    func refresh() async throws {
        try await gate.withLock {
            try await self.reload()
        }
    }

    func set(mac: String, downloadKbps: Int?, uploadKbps: Int?) async throws {
        try await gate.withLock {
            var thrown: Error?
            do {
                if downloadKbps == nil && uploadKbps == nil {
                    try await self.provider.removeRateLimit(mac: mac)
                } else {
                    guard let ip = self.currentIp(mac: mac) else {
                        throw RouterError("Urządzenie musi być teraz w sieci, żeby ustawić mu limit (potrzebny jest jego adres IP).")
                    }
                    try await self.provider.setRateLimit(mac: mac, ipAddress: ip, downloadKbps: downloadKbps, uploadKbps: uploadKbps)
                }
            } catch {
                thrown = error
            }
            await self.reloadAfterChange()
            if let thrown { throw thrown }
        }
    }

    func remove(mac: String) async throws {
        try await set(mac: mac, downloadKbps: nil, uploadKbps: nil)
    }

    func setPriority(mac: String, othersDownloadKbps: Int, othersUploadKbps: Int) async throws {
        try await gate.withLock {
            var thrown: Error?
            do {
                guard let ip = self.currentIp(mac: mac) else {
                    throw RouterError("Urządzenie musi być teraz w sieci, żeby dać mu priorytet (potrzebny jest jego adres IP).")
                }
                try await self.provider.setPriority(mac: mac, ipAddress: ip, othersDownloadKbps: othersDownloadKbps, othersUploadKbps: othersUploadKbps)
            } catch {
                thrown = error
            }
            await self.reloadAfterChange()
            if let thrown { throw thrown }
        }
    }

    func removePriority() async throws {
        try await gate.withLock {
            var thrown: Error?
            do {
                try await self.provider.removePriority()
            } catch {
                thrown = error
            }
            await self.reloadAfterChange()
            if let thrown { throw thrown }
        }
    }

    private func reloadAfterChange() async {
        do {
            try await reload()
        } catch {
            logger.warning("RateLimitService", "Nie udało się odświeżyć listy limitów po zmianie.", error: error)
        }
    }

    private func reload() async throws {
        let newLimits = try await provider.getRateLimits()
        let newPriority = try await provider.getPriority()
        stateLock.withLock {
            limits = newLimits
            priority = newPriority
        }
        notifyChanged()
    }

    private func currentIp(mac: String) -> String? {
        stateLock.withLock {
            if let device = onlineDevices.first(where: { $0.macAddress?.caseInsensitiveCompare(mac) == .orderedSame }) {
                return Self.cleanIp(device.ipAddress)
            }
            if let l = limits?.first(where: { $0.mac.caseInsensitiveCompare(mac) == .orderedSame }) {
                return l.ipAddress
            }
            if let p = priority, p.mac.caseInsensitiveCompare(mac) == .orderedSame {
                return p.ipAddress
            }
            return nil
        }
    }

    private func onDevicesUpdated(_ devices: [NetworkDevice]) {
        stateLock.withLock {
            onlineDevices = devices
            for d in devices {
                if let mac = d.macAddress {
                    names[mac.lowercased()] = d.name
                }
            }
        }
        notifyChanged()
        Task.detached(priority: .utility) { [weak self] in
            await self?.syncMovedDevices()
        }
    }

    private func syncMovedDevices() async {
        let canStart = stateLock.withLock { () -> Bool in
            if ipSyncRunning { return false }
            ipSyncRunning = true
            return true
        }
        guard canStart else { return }
        defer { stateLock.withLock { ipSyncRunning = false } }

        do {
            if !isLoaded {
                try await refresh()
            }

            let (moved, movedPriority): ([(DeviceRateLimit, String)], DevicePriority?) = stateLock.withLock {
                func ipFor(_ mac: String) -> String? {
                    guard let dev = onlineDevices.first(where: { $0.macAddress?.caseInsensitiveCompare(mac) == .orderedSame }) else {
                        return nil
                    }
                    return Self.cleanIp(dev.ipAddress)
                }

                let m = (limits ?? []).compactMap { limit -> (DeviceRateLimit, String)? in
                    guard let newIp = ipFor(limit.mac), newIp != limit.ipAddress else { return nil }
                    return (limit, newIp)
                }

                var mp: DevicePriority? = nil
                if let p = priority, p.othersDownloadKbps != nil, p.othersUploadKbps != nil,
                   let pIp = ipFor(p.mac), pIp != p.ipAddress
                {
                    mp = p
                }
                return (m, mp)
            }

            for (limit, newIp) in moved {
                logger.warning("RateLimitService", "Urządzenie \(limit.mac) zmieniło adres IP z \(limit.ipAddress ?? "?") na \(newIp) - przenoszenie limitu.")
                try await set(mac: limit.mac, downloadKbps: limit.downloadKbps, uploadKbps: limit.uploadKbps)
            }

            if let mp = movedPriority, let down = mp.othersDownloadKbps, let up = mp.othersUploadKbps {
                logger.warning("RateLimitService", "Urządzenie z priorytetem \(mp.mac) zmieniło adres IP z \(mp.ipAddress ?? "?") - przenoszenie priorytetu.")
                try await setPriority(mac: mp.mac, othersDownloadKbps: down, othersUploadKbps: up)
            }
        } catch {
            logger.error("RateLimitService", "Nie udało się zsynchronizować limitów prędkości z routerem.", error: error)
        }
    }

    private func notifyChanged() {
        let handlers = stateLock.withLock { changedHandlers }
        for h in handlers { h() }
    }

    private static func cleanIp(_ ip: String?) -> String? {
        guard let ip else { return nil }
        let first = ip.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
        return (first?.isEmpty ?? true) ? nil : first
    }
}
