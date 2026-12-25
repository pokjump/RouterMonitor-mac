import Foundation

extension AdbVV5822Provider {
    private static let connectionSummaryPath = "/ui/dboard/diagnostics/consummary"
    /// Safety cap: at 50 flows per page this is 1000 flows, far above what a home network keeps open.
    private static let maxConnectionPages = 20

    public func getConnectionCounters() async throws -> [ConnectionCounter] {
        let first = try await getConnectionPage(page: 1)
        var all = ConnectionSummaryParser.parseRows(first)

        let pages = min(ConnectionSummaryParser.parsePageCount(first), Self.maxConnectionPages)
        if pages >= 2 {
            for p in 2...pages {
                let html = try await getConnectionPage(page: p)
                all.append(contentsOf: ConnectionSummaryParser.parseRows(html))
            }
        }

        // Flows shift between pages while they are fetched, so one can show up twice - keep the later copy.
        var byKey: [String: ConnectionCounter] = [:]
        var order: [String] = []
        for flow in all {
            if byKey[flow.key] == nil {
                order.append(flow.key)
            }
            byKey[flow.key] = flow
        }
        return order.compactMap { byKey[$0] }
    }

    /// The page only renders in advanced mode, which a re-login drops - re-enter it and retry once.
    private func getConnectionPage(page: Int) async throws -> String {
        let path = "\(Self.connectionSummaryPath)?p=\(page)"
        var html = try await getHtmlEnsureSession(path)
        if ConnectionSummaryParser.isConnectionPage(html) {
            return html
        }

        try await enterAdvancedMode()
        html = try await getHtmlEnsureSession(path)
        if !ConnectionSummaryParser.isConnectionPage(html) {
            dumpIfEnabled(html, name: "consummary-\(page)")
            throw RouterError("Router nie zwrócił tabeli połączeń (Diagnostyka → Połączenia).")
        }
        return html
    }
}
