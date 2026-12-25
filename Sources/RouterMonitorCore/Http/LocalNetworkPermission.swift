import Foundation
import Network

/// macOS lets the user refuse an app access to the local network. Connections then fail exactly like
/// they do with a router that is switched off, so it has to be asked about separately.
public enum LocalNetworkPermission {
    public static let deniedMessage = "macOS blokuje aplikacji dostęp do sieci lokalnej. Włącz „Router Monitor” w: Ustawienia systemowe → Prywatność i ochrona → Sieć lokalna."

    public static func isDenied() async -> Bool {
        guard let gateway = TPLinkDiscovery.defaultGateway() else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(gateway), port: 80, using: .tcp)
        defer { connection.cancel() }
        connection.start(queue: .global(qos: .utility))
        for _ in 0..<10 {
            if connection.currentPath?.unsatisfiedReason == .localNetworkDenied { return true }
            if case .ready = connection.state { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }
}
