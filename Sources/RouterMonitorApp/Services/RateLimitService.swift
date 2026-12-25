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
    let isBlocked: Bool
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
    private var blocks: [DeviceBlock] = []
    private var onlineDevices: [NetworkDevice] = []
    private var names: [String: String] = [:]
    private var ipSyncRunning = false
    private var autoPriority: AutoPriorityTracker
    private var changedHandlers: [@Sendable () -> Void] = []

    init(provider: RouterProvider, polling: PollingService, autoPriority: AutoPriorityRule, logger: RouterLogger) {
        self.provider = provider
        self.autoPriority = AutoPriorityTracker(rule: autoPriority)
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
            let blockedMacs = Set(blocks.map { $0.mac.lowercased() })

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
                    isPriority: isPrio(mac),
                    isBlocked: blockedMacs.contains(mac.lowercased())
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
                    isPriority: isPrio(limit.mac),
                    isBlocked: blockedMacs.contains(limit.mac.lowercased())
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
                    isPriority: true,
                    isBlocked: blockedMacs.contains(p.mac.lowercased())
                ))
            }

            for block in blocks where !rows.contains(where: { $0.mac.caseInsensitiveCompare(block.mac) == .orderedSame }) {
                rows.append(RateLimitEntry(
                    mac: block.mac,
                    name: names[block.mac.lowercased()] ?? block.mac,
                    ipAddress: block.ipAddress,
                    isOnline: false,
                    downloadKbps: nil,
                    uploadKbps: nil,
                    isPriority: false,
                    isBlocked: true
                ))
            }

            return rows.sorted { a, b in
                if a.isBlocked != b.isBlocked { return a.isBlocked }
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
                    guard let ip = self.ruleIp(mac: mac) else {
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

    func setBlocked(mac: String, blocked: Bool) async throws {
        try await gate.withLock {
            var thrown: Error?
            do {
                if blocked {
                    if self.provider.capabilities.blockDisconnects, let ip = self.currentIp(mac: mac), WebServer.getLanIPv4Addresses().contains(ip) {
                        throw RouterError("To jest Mac, na którym działa ta aplikacja – po zablokowaniu nie dałoby się go odblokować.")
                    }
                    guard let ip = self.ruleIp(mac: mac) else {
                        throw RouterError("Urządzenie musi być teraz w sieci, żeby je zablokować (potrzebny jest jego adres IP).")
                    }
                    try await self.provider.blockDevice(mac: mac, ipAddress: ip)
                } else {
                    try await self.provider.unblockDevice(mac: mac)
                }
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
        let newBlocks = try await provider.getBlockedDevices()
        stateLock.withLock {
            limits = newLimits
            priority = newPriority
            blocks = newBlocks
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
            if let b = blocks.first(where: { $0.mac.caseInsensitiveCompare(mac) == .orderedSame }) {
                return b.ipAddress
            }
            if let p = priority, p.mac.caseInsensitiveCompare(mac) == .orderedSame {
                return p.ipAddress
            }
            return nil
        }
    }

    /// The address a rule has to be bound to; empty when this router needs none, nil when it's unknown.
    private func ruleIp(mac: String) -> String? {
        currentIp(mac: mac) ?? (provider.capabilities.rulesBoundToIp ? nil : "")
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
            let capabilities = provider.capabilities
            // A fast router can be asked every time, so changes made in its own panel show up too.
            if !isLoaded || !capabilities.slowChanges {
                try await refresh()
            }
            guard capabilities.rulesBoundToIp else { return }

            let (moved, movedPriority, movedBlocks): ([(DeviceRateLimit, String)], DevicePriority?, [DeviceBlock]) = stateLock.withLock {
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
                if let p = priority, !autoPriority.manages(p), p.othersDownloadKbps != nil, p.othersUploadKbps != nil,
                   let pIp = ipFor(p.mac), pIp != p.ipAddress
                {
                    mp = p
                }

                let mb = blocks.filter { block in
                    guard let newIp = ipFor(block.mac) else { return false }
                    return newIp != block.ipAddress
                }
                return (m, mp, mb)
            }

            // Blocks first: a blocked device on a new IP would otherwise be back online.
            for block in movedBlocks {
                logger.warning("RateLimitService", "Zablokowane urządzenie \(block.mac) zmieniło adres IP z \(block.ipAddress ?? "?") - przenoszenie blokady.")
                try await setBlocked(mac: block.mac, blocked: true)
            }

            for (limit, newIp) in moved {
                logger.warning("RateLimitService", "Urządzenie \(limit.mac) zmieniło adres IP z \(limit.ipAddress ?? "?") na \(newIp) - przenoszenie limitu.")
                try await set(mac: limit.mac, downloadKbps: limit.downloadKbps, uploadKbps: limit.uploadKbps)
            }

            if let mp = movedPriority, let down = mp.othersDownloadKbps, let up = mp.othersUploadKbps {
                logger.warning("RateLimitService", "Urządzenie z priorytetem \(mp.mac) zmieniło adres IP z \(mp.ipAddress ?? "?") - przenoszenie priorytetu.")
                try await setPriority(mac: mp.mac, othersDownloadKbps: down, othersUploadKbps: up)
            }

            if capabilities.priority { try await applyAutoPriority() }
        } catch is CancellationError {
            return
        } catch let error as RouterPausedError {
            logger.info("RateLimitService", "Limity nieodczytane: \(error.localizedDescription)")
        } catch {
            logger.error("RateLimitService", "Nie udało się zsynchronizować limitów prędkości z routerem.", error: error)
        }
    }

    private func applyAutoPriority() async throws {
        let action = stateLock.withLock { autoPriority.nextAction(online: onlineDevices, priority: priority) }
        let rule = stateLock.withLock { autoPriority.rule }
        do {
            switch action {
            case .none:
                return
            case .set(let mac):
                logger.warning("RateLimitService", "Automatyczny priorytet: \(rule.deviceName) jest w sieci - włączanie.")
                try await setPriority(mac: mac, othersDownloadKbps: rule.othersDownloadKbps, othersUploadKbps: rule.othersUploadKbps)
            case .remove:
                logger.warning("RateLimitService", "Automatyczny priorytet: \(rule.deviceName) zniknęło z sieci - wyłączanie.")
                try await removePriority()
            }
        } catch {
            stateLock.withLock { autoPriority.actionFailed() }
            throw error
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
