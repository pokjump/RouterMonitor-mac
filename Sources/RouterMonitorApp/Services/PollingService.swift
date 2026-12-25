import Foundation
import RouterMonitorCore

extension Error {
    /// What to show as the connection status.
    var connectionStatusText: String {
        self is RouterPausedError || self is RouterAuthError ? localizedDescription : "Błąd połączenia: \(localizedDescription)"
    }
}

struct DeviceStatusChange: Sendable {
    let device: NetworkDevice
    let isNew: Bool
}

final class PollingService: @unchecked Sendable {
    private let provider: RouterProvider
    private let db: HistoryDatabase
    private let logger: RouterLogger
    private let interval: TimeInterval

    private let pollGate = AsyncLock()
    private let stateLock = NSLock()
    private var loopTask: Task<Void, Never>?
    private var isFirstPoll = true
    private var consecutiveFailures = 0
    private var onlineDevices: [String: NetworkDevice] = [:]

    private var dataUpdatedHandlers: [@Sendable (RouterOverview, [NetworkDevice]) -> Void] = []
    private var pollFailedHandlers: [@Sendable (Error) -> Void] = []
    private var devicesConnectedHandlers: [@Sendable ([DeviceStatusChange]) -> Void] = []
    private var devicesDisconnectedHandlers: [@Sendable ([NetworkDevice]) -> Void] = []
    private var progressHandlers: [@Sendable (Int, String) -> Void] = []

    init(provider: RouterProvider, db: HistoryDatabase, logger: RouterLogger, interval: TimeInterval) {
        self.provider = provider
        self.db = db
        self.logger = logger
        self.interval = max(5, interval)
    }

    func onDataUpdated(_ handler: @escaping @Sendable (RouterOverview, [NetworkDevice]) -> Void) {
        stateLock.withLock { dataUpdatedHandlers.append(handler) }
    }

    func onPollFailed(_ handler: @escaping @Sendable (Error) -> Void) {
        stateLock.withLock { pollFailedHandlers.append(handler) }
    }

    func onDevicesConnected(_ handler: @escaping @Sendable ([DeviceStatusChange]) -> Void) {
        stateLock.withLock { devicesConnectedHandlers.append(handler) }
    }

    func onDevicesDisconnected(_ handler: @escaping @Sendable ([NetworkDevice]) -> Void) {
        stateLock.withLock { devicesDisconnectedHandlers.append(handler) }
    }

    func onConnectionProgressChanged(_ handler: @escaping @Sendable (Int, String) -> Void) {
        stateLock.withLock { progressHandlers.append(handler) }
    }

    func start() {
        stateLock.withLock {
            guard loopTask == nil else { return }
            isFirstPoll = true
            loopTask = Task.detached(priority: .utility) { [weak self] in
                await self?.runLoop()
            }
        }
    }

    func stop() async {
        let task = stateLock.withLock { () -> Task<Void, Never>? in
            let t = loopTask
            loopTask = nil
            return t
        }
        task?.cancel()
        await task?.value
    }

    func pollNow() async {
        await pollGate.withLock {
            await self.pollOnce()
        }
    }

    private func runLoop() async {
        while !Task.isCancelled {
            await pollGate.withLock {
                await self.pollOnce()
            }
            if Task.isCancelled { return }
            // After a failure try again soon at first (the Mac just woke up, Wi-Fi is coming back...).
            let failures = stateLock.withLock { consecutiveFailures }
            let pause = failures == 0 ? interval : min(interval, 5 * pow(2, Double(min(failures, 10) - 1)))
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
        }
    }

    private func pollOnce() async {
        do {
            emitProgress(10, "Łączenie z routerem...")
            let overview = try await provider.getOverview()

            emitProgress(55, "Pobieranie listy urządzeń...")
            let devices = try await provider.getDevices()
            let now = Date()

            emitProgress(80, "Zapisywanie danych...")
            let newMacs = try await db.registerKnownDevices(timestamp: now, devices: devices)

            emitProgress(100, "Połączono")

            let handlers = stateLock.withLock { dataUpdatedHandlers }
            for h in handlers { h(overview, devices) }

            raiseConnectivityChanges(devices: devices, newMacs: Set(newMacs))
            stateLock.withLock {
                isFirstPoll = false
                consecutiveFailures = 0
            }
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            var error = error
            if error is RouterPausedError || error is RouterAuthError {
                stateLock.withLock { consecutiveFailures = 0 } // no hurry, waiting on purpose
            } else {
                stateLock.withLock { consecutiveFailures += 1 }
                if await LocalNetworkPermission.isDenied() { error = RouterError(LocalNetworkPermission.deniedMessage) }
            }
            if error is RouterPausedError {
                logger.info("PollingService", "Przerwa w odpytywaniu: \(error.localizedDescription)")
            } else {
                logger.error("PollingService", "Odpytywanie routera nie powiodło się.", error: error)
            }
            let handlers = stateLock.withLock { pollFailedHandlers }
            for h in handlers { h(error) }
        }
    }

    private func raiseConnectivityChanges(devices: [NetworkDevice], newMacs: Set<String>) {
        var currentByMac: [String: NetworkDevice] = [:]
        for d in devices {
            if let mac = d.macAddress {
                currentByMac[mac] = d
            }
        }

        let (connected, disconnected, connHandlers, discHandlers): ([DeviceStatusChange], [NetworkDevice], [@Sendable ([DeviceStatusChange]) -> Void], [@Sendable ([NetworkDevice]) -> Void]) = stateLock.withLock {
            if isFirstPoll {
                onlineDevices = currentByMac
                return ([], [], [], [])
            }

            var conn: [DeviceStatusChange] = []
            for (mac, device) in currentByMac {
                if onlineDevices[mac] == nil {
                    conn.append(DeviceStatusChange(device: device, isNew: newMacs.contains(mac)))
                }
                onlineDevices[mac] = device
            }

            let discMacs = onlineDevices.keys.filter { currentByMac[$0] == nil }
            let disc = discMacs.compactMap { onlineDevices[$0] }
            for mac in discMacs {
                onlineDevices.removeValue(forKey: mac)
            }

            return (conn, disc, devicesConnectedHandlers, devicesDisconnectedHandlers)
        }

        if !connected.isEmpty {
            for h in connHandlers { h(connected) }
        }
        if !disconnected.isEmpty {
            for h in discHandlers { h(disconnected) }
        }
    }

    private func emitProgress(_ percent: Int, _ message: String) {
        let handlers = stateLock.withLock { progressHandlers }
        for h in handlers { h(percent, message) }
    }
}
