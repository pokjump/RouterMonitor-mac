import Foundation
import RouterMonitorCore

/// Current internet throughput of one device, in bits per second.
struct DeviceUsage: Sendable, Equatable {
    let downloadBps: Double
    let uploadBps: Double
}

/// Current throughput of each device. Some routers report it themselves (`capabilities.deviceRates`);
/// for the others it is measured from the router's connection table:
/// every 10 seconds it reads all flows with their byte counters and divides each LAN IP's byte
/// growth since the previous read by the elapsed time.
///
/// Reading the table costs a few panel pages, so it only runs while someone is looking:
/// the desktop window is open (`windowVisible`) or the phone view asked recently (`touch()`).
/// After an idle gap the first read is only a baseline, so the first rate isn't averaged over the gap.
final class TrafficUsageService: @unchecked Sendable {
    static let interval: TimeInterval = 10
    private static let reportedRatesInterval: TimeInterval = 5
    private static let webDemandWindow: TimeInterval = 30
    /// A flow not seen for this long is forgotten (it closed).
    private static let flowRetention: TimeInterval = 180

    private let provider: RouterProvider
    private let logger: RouterLogger

    private let stateLock = NSLock()
    private var _windowVisible = false
    private var _webDemandUntil: Date = .distantPast
    private var _current: [String: DeviceUsage] = [:]
    private var _updatedAt: Date?
    private var _error: String?
    private var updatedHandlers: [@Sendable ([String: DeviceUsage]) -> Void] = []

    // Only accessed from the single sampling loop task.
    private var flows: [String: (tx: Int64, rx: Int64, seen: Date)] = [:]
    private var lastSample: Date?
    private var loopTask: Task<Void, Never>?

    init(provider: RouterProvider, logger: RouterLogger) {
        self.provider = provider
        self.logger = logger
    }

    var windowVisible: Bool {
        get { stateLock.withLock { _windowVisible } }
        set { stateLock.withLock { _windowVisible = newValue } }
    }

    /// Keeps measuring for a while - the phone view calls this on each refresh.
    func touch() {
        stateLock.withLock {
            _webDemandUntil = Date().addingTimeInterval(Self.webDemandWindow)
        }
    }

    private var isWanted: Bool {
        stateLock.withLock {
            _windowVisible || Date() < _webDemandUntil
        }
    }

    /// Latest rates by LAN IP; empty until two reads have been taken.
    var current: [String: DeviceUsage] {
        stateLock.withLock { _current }
    }

    /// When `current` was measured; nil while there's no fresh value (idle or still taking the baseline).
    var updatedAt: Date? {
        stateLock.withLock { _updatedAt }
    }

    var error: String? {
        stateLock.withLock { _error }
    }

    func onUpdated(_ handler: @escaping @Sendable ([String: DeviceUsage]) -> Void) {
        stateLock.withLock { updatedHandlers.append(handler) }
    }

    func start() {
        guard loopTask == nil else { return }
        loopTask = Task.detached(priority: .utility) { [weak self] in
            await self?.runLoop()
        }
    }

    func stop() async {
        loopTask?.cancel()
        if let task = loopTask {
            await task.value
        }
        loopTask = nil
    }

    private func runLoop() async {
        while !Task.isCancelled {
            if !isWanted {
                goIdle()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            }

            let started = Date()
            await sample()

            var remaining = (provider.capabilities.deviceRates ? Self.reportedRatesInterval : Self.interval) - Date().timeIntervalSince(started)
            while remaining > 0 && isWanted && !Task.isCancelled {
                let step = min(remaining, 1.0)
                try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
                remaining -= step
            }
        }
    }

    private func goIdle() {
        guard lastSample != nil else { return }
        flows.removeAll()
        lastSample = nil
        stateLock.withLock {
            _current = [:]
            _updatedAt = nil
        }
    }

    /// Everything together, as the router's own "current speed"; nil until measured.
    var total: DeviceUsage? {
        stateLock.withLock {
            guard _updatedAt != nil else { return nil }
            return DeviceUsage(
                downloadBps: _current.values.reduce(0) { $0 + $1.downloadBps },
                uploadBps: _current.values.reduce(0) { $0 + $1.uploadBps }
            )
        }
    }

    private func publish(_ rates: [String: DeviceUsage], at time: Date) {
        let handlers: [@Sendable ([String: DeviceUsage]) -> Void] = stateLock.withLock {
            _current = rates
            _updatedAt = time
            _error = nil
            return updatedHandlers
        }
        for handler in handlers {
            handler(rates)
        }
    }

    private func sampleReportedRates() async {
        do {
            let rates = try await provider.getDeviceRates()
            lastSample = Date()
            publish(Dictionary(rates.map { ($0.ipAddress, DeviceUsage(downloadBps: $0.downloadBps, uploadBps: $0.uploadBps)) },
                               uniquingKeysWith: { a, _ in a }), at: Date())
        } catch {
            if error is CancellationError || Task.isCancelled { return }
            // Pauses and login problems are already shown as the connection status.
            if !(error is RouterPausedError || error is RouterAuthError) {
                logger.warning("TrafficUsageService", "Nie udało się odczytać prędkości urządzeń.", error: error)
            }
            lastSample = nil
            stateLock.withLock {
                _current = [:]
                _updatedAt = nil
                _error = error.localizedDescription
            }
        }
    }

    private func sample() async {
        if provider.capabilities.deviceRates {
            await sampleReportedRates()
            return
        }

        let fetched: [ConnectionCounter]
        do {
            fetched = try await provider.getConnectionCounters()
        } catch is CancellationError {
            return
        } catch {
            logger.warning("TrafficUsageService", "Nie udało się odczytać tabeli połączeń routera (zużycie na urządzenie).", error: error)
            stateLock.withLock { _error = error.localizedDescription }
            flows.removeAll()
            lastSample = nil
            return
        }

        let now = Date()
        let isBaseline = (lastSample == nil)
        let elapsed = lastSample.map { now.timeIntervalSince($0) } ?? 0

        var bytes: [String: (up: Int64, down: Int64)] = [:]
        for flow in fetched {
            let up: Int64
            let down: Int64
            if let prev = flows[flow.key] {
                // Counters only grow; a drop means the router reused the 5-tuple for a new flow.
                up = flow.txBytes >= prev.tx ? flow.txBytes - prev.tx : flow.txBytes
                down = flow.rxBytes >= prev.rx ? flow.rxBytes - prev.rx : flow.rxBytes
            } else {
                // Opened since the last read, so all its bytes fall inside this interval.
                up = flow.txBytes
                down = flow.rxBytes
            }

            flows[flow.key] = (flow.txBytes, flow.rxBytes, now)
            let prevSum = bytes[flow.lanIp] ?? (0, 0)
            bytes[flow.lanIp] = (prevSum.up + up, prevSum.down + down)
        }

        let cutoff = now.addingTimeInterval(-Self.flowRetention)
        flows = flows.filter { $0.value.seen >= cutoff }

        lastSample = now
        if isBaseline || elapsed <= 0 {
            stateLock.withLock { _error = nil }
            return
        }

        var rates: [String: DeviceUsage] = [:]
        for (ip, sum) in bytes {
            rates[ip] = DeviceUsage(
                downloadBps: Double(sum.down) * 8.0 / elapsed,
                uploadBps: Double(sum.up) * 8.0 / elapsed
            )
        }

        publish(rates, at: now)
    }

    /// Usage for a device by the IP the router's device list shows - which carries a suffix such as
    /// "192.168.1.2 (Static)" / "(DHCP)", so only the leading address is matched. A device with no
    /// flows right now reads as idle (0/0); nil when `usage` is nil or the IP is unknown.
    static func lookup(_ usage: [String: DeviceUsage]?, deviceIp: String?) -> DeviceUsage? {
        guard let usage, let deviceIp else { return nil }
        let trimmed = deviceIp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ip = trimmed.split(whereSeparator: { $0 == " " || $0 == "(" }).first.map(String.init) ?? ""
        guard !ip.isEmpty else { return nil }
        return usage[ip] ?? DeviceUsage(downloadBps: 0, uploadBps: 0)
    }

    /// "12,3 Mb/s", "850 kb/s", "0" for idle.
    static func format(_ bps: Double) -> String {
        if bps < 1_000 {
            return "0"
        } else if bps < 1_000_000 {
            return "\(Int((bps / 1_000).rounded())) kb/s"
        } else if bps < 10_000_000 {
            let text = String(format: "%.1f", bps / 1_000_000).replacingOccurrences(of: ".", with: ",")
            return "\(text) Mb/s"
        } else {
            return "\(Int((bps / 1_000_000).rounded())) Mb/s"
        }
    }
}
