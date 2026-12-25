import Foundation
import Network
import RouterMonitorCore

/// Works out which router this network has, without logging in anywhere.
enum RouterDetector {
    /// - Parameter current: the kind in use; its own provider already searches for it, so a full subnet
    ///   scan is only worth it for the other kind.
    /// - Returns: nil when neither router was found (the current one is then kept).
    static func detect(settings: AppSettings, current: RouterKind, fullScan: Bool, logger: RouterLogger) async -> RouterKind? {
        let adbURL = URL(string: settings.baseAddress)
        let gatewayIsAdbAddress = adbURL?.host != nil && adbURL?.host == TPLinkDiscovery.defaultGateway()

        if gatewayIsAdbAddress, let adbURL, await AdbVV5822Provider.probe(baseAddress: adbURL, timeout: 6) { return .adb }

        let known = [settings.tpLinkAddress, settings.tpLinkLastHost].filter { !$0.isEmpty }
        if await TPLinkDiscovery.quick(preferred: known, knownMacs: settings.tpLinkMacs) != nil { return .tplink }

        if !gatewayIsAdbAddress, let adbURL, await AdbVV5822Provider.probe(baseAddress: adbURL, timeout: 4) { return .adb }

        if fullScan, current != .tplink, settings.tpLinkAddress.isEmpty,
           await TPLinkDiscovery.find(preferred: [], knownMacs: settings.tpLinkMacs, logger: logger) != nil {
            return .tplink
        }
        return nil
    }
}

/// Tells when the Mac moves to another network or gets its connection back.
final class NetworkWatcher: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "pl.pokjump.routermonitor.network")
    // Only touched on `queue`.
    private var last: String?
    private var pending: DispatchWorkItem?

    /// Called on a background queue once the network has settled for a few seconds.
    func start(onChange: @escaping @Sendable () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let now = "\(path.status) \(path.gateways.map { "\($0)" }.sorted()) \(path.availableInterfaces.map(\.name))"
            defer { last = now }
            guard let last, last != now, path.status == .satisfied else { return }
            pending?.cancel()
            let work = DispatchWorkItem(block: onChange)
            pending = work
            queue.asyncAfter(deadline: .now() + 3, execute: work)
        }
        monitor.start(queue: queue)
    }
}
