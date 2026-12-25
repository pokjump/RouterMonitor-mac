import Foundation

/// Turning the Wi-Fi networks on and off via their edit pages (`/ui/dboard/wifi?edit=wifi&if=N`,
/// e.g. if=1 = 2.4 GHz, if=3 = 5 GHz on firmware 7.6.0.0010). The page is one big form (SSID, password,
/// channel, WPS...); saving resends every field as rendered with only `enable` changed, so nothing
/// else is touched.
extension AdbVV5822Provider {
    private static let wifiEditLinkRegex = try! NSRegularExpression(pattern: #"wifi\?edit=wifi&(?:amp;)?if=(\d+)"#)
    private static let wifiTitleRegex = try! NSRegularExpression(
        pattern: #"<label class="panel">\s*Wi-Fi\s*-\s*(.*?)\s*</label>"#,
        options: [.dotMatchesLineSeparators]
    )
    private static let wifiBandRegex = try! NSRegularExpression(
        pattern: #"\((\d+(?:[.,]\d+)?\s*GHz)\)"#,
        options: [.caseInsensitive]
    )
    private static let aclScriptRegex = try! NSRegularExpression(
        pattern: #"var values = new Array\(\);(.*?)aclMACListFieldList\.init"#,
        options: [.dotMatchesLineSeparators]
    )
    private static let macRegex = try! NSRegularExpression(pattern: #"[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5}"#)

    public func getWifiRadios() async throws -> [WifiRadio] {
        let overview = try await getHtmlEnsureSession(options.overviewPath)
        let ns = overview as NSString
        let matches = Self.wifiEditLinkRegex.matches(in: overview, range: NSRange(location: 0, length: ns.length))
        let foundIds = matches.compactMap { m -> Int? in
            guard m.numberOfRanges > 1 else { return nil }
            return Int(ns.substring(with: m.range(at: 1)))
        }
        let ids = recordWifiIds(foundIds)

        var radios: [WifiRadio] = []
        for id in ids {
            let html = try await getWifiPage(id: id)
            radios.append(try Self.parseWifiPage(id: id, html: html))
        }
        return radios
    }

    public func setWifiRadioEnabled(id: Int, enabled: Bool) async throws {
        let html = try await getWifiPage(id: id)
        let radio = try Self.parseWifiPage(id: id, html: html)
        logger.warning("AdbVV5822Provider", "\(enabled ? "Włączanie" : "Wyłączanie") Wi-Fi \(radio.title).")
        if radio.enabled == enabled {
            return
        }

        var fields = try QosPageParser.readFormFields(html: html)
        guard fields.contains(where: { $0.0 == "action__key" }) else {
            throw RouterError("Strona Wi-Fi nie zawiera klucza action__key - sesja mogła wygasnąć.")
        }
        guard fields.contains(where: { $0.0 == "enable" }) else {
            throw RouterError("Na stronie Wi-Fi nie znaleziono przełącznika „Włącz”.")
        }

        fields = fields.map { pair in
            pair.0 == "enable" ? ("enable", enabled ? "true" : "false") : pair
        }

        // Resend the MAC access list as the browser's script would, so saving never empties it.
        let nsHtml = html as NSString
        if let aclMatch = Self.aclScriptRegex.firstMatch(in: html, range: NSRange(location: 0, length: nsHtml.length)),
           aclMatch.numberOfRanges > 1 {
            let aclBody = nsHtml.substring(with: aclMatch.range(at: 1))
            let nsAcl = aclBody as NSString
            for macMatch in Self.macRegex.matches(in: aclBody, range: NSRange(location: 0, length: nsAcl.length)) {
                fields.append(("aclMAC", nsAcl.substring(with: macMatch.range)))
            }
        }

        fields.append(("apply", "Zastosuj"))

        do {
            let result = try await http.postForm(Self.wifiPagePath(id: id), fields: fields, timeout: options.qosTimeout)
            dumpIfEnabled(result, name: "wifi-post-\(id)")
        } catch let err as RouterCommunicationError where !enabled {
            // Switching off the band this Mac itself is on drops the connection before the answer comes.
            logger.warning("AdbVV5822Provider", "Połączenie przerwane podczas wyłączania Wi-Fi \(radio.title) - sprawdzanie stanu.", error: err)
        }

        // The radio needs a moment to change state; read back until the page agrees.
        for attempt in 0..<5 {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            do {
                let updated = try Self.parseWifiPage(id: id, html: try await getWifiPage(id: id))
                if updated.enabled == enabled {
                    return
                }
            } catch is RouterCommunicationError where attempt < 4 {
                continue
            }
        }

        throw RouterError("Router nie zmienił stanu Wi-Fi \(radio.title).")
    }

    private func getWifiPage(id: Int) async throws -> String {
        let html = try await getHtmlEnsureSession(Self.wifiPagePath(id: id), timeout: options.qosTimeout)
        dumpIfEnabled(html, name: "wifi-\(id)")
        let ns = html as NSString
        guard Self.wifiTitleRegex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) != nil else {
            throw RouterError("Router nie zwrócił strony ustawień Wi-Fi (if=\(id)).")
        }
        return html
    }

    private static func wifiPagePath(id: Int) -> String {
        "/ui/dboard/wifi?edit=wifi&if=\(id)"
    }

    public static func parseWifiPage(id: Int, html: String) throws -> WifiRadio {
        let ns = html as NSString
        let rawTitle: String
        if let titleMatch = wifiTitleRegex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
           titleMatch.numberOfRanges > 1 {
            let raw = ns.substring(with: titleMatch.range(at: 1))
            let decoded = raw.contains("&") ? (HTMLDocument(html: "<span>\(raw)</span>")?.rootNode?.innerText ?? raw) : raw
            rawTitle = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            rawTitle = "if=\(id)"
        }

        let nsTitle = rawTitle as NSString
        let band: String
        if let bandMatch = wifiBandRegex.firstMatch(in: rawTitle, range: NSRange(location: 0, length: nsTitle.length)),
           bandMatch.numberOfRanges > 1 {
            band = nsTitle.substring(with: bandMatch.range(at: 1)).replacingOccurrences(of: " ", with: "")
        } else {
            band = rawTitle
        }

        guard let doc = HTMLDocument(html: html),
              let enabledValue = doc.selectSingleNode("//input[@name='enable' and @checked]")?.attribute("value") else {
            throw RouterError("Nie udało się odczytać stanu Wi-Fi \(rawTitle).")
        }
        let ssid = doc.selectSingleNode("//input[@name='ssid']")?.attribute("value")

        return WifiRadio(id: id, title: rawTitle, band: band, ssid: ssid, enabled: enabledValue == "true")
    }
}
