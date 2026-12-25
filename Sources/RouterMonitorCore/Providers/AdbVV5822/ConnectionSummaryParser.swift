import Foundation
import Darwin

/// Parses Diagnostyka -> Połączenia (/ui/dboard/diagnostics/consummary?p=N). Each page is a table of
/// up to 50 flows; columns: #, protocol, LAN ip:port, modem (NAT) ip:port, WAN ip:port, status, TTL,
/// bytes "TX/RX", packets "TX/RX", ALG, WAN device, routing type, direction, flags.
public enum ConnectionSummaryParser {
    private static let rowRegex = try! NSRegularExpression(
        pattern: #"<tr class='formRow'>(.*?)</tr>"#,
        options: [.dotMatchesLineSeparators, .caseInsensitive]
    )
    private static let cellRegex = try! NSRegularExpression(
        pattern: #"<td[^>]*>(.*?)</td>"#,
        options: [.dotMatchesLineSeparators, .caseInsensitive]
    )
    private static let pageLinkRegex = try! NSRegularExpression(
        pattern: #"href='\?p=(\d+)'"#,
        options: [.caseInsensitive]
    )
    private static let tagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#)

    /// True when the HTML is the connection table (the panel shows something else outside advanced mode).
    public static func isConnectionPage(_ html: String) -> Bool {
        html.range(of: "id='totallines'", options: .caseInsensitive) != nil
    }

    /// Highest page number linked from this page (1 when there is no paging).
    public static func parsePageCount(_ html: String) -> Int {
        let ns = html as NSString
        let matches = pageLinkRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var maxPage = 1
        for m in matches where m.numberOfRanges > 1 {
            if let p = Int(ns.substring(with: m.range(at: 1))), p > maxPage {
                maxPage = p
            }
        }
        return maxPage
    }

    public static func parseRows(_ html: String) -> [ConnectionCounter] {
        var result: [ConnectionCounter] = []
        let nsHtml = html as NSString
        let rowMatches = rowRegex.matches(in: html, range: NSRange(location: 0, length: nsHtml.length))

        for rowMatch in rowMatches where rowMatch.numberOfRanges > 1 {
            let rowInner = nsHtml.substring(with: rowMatch.range(at: 1))
            let nsRow = rowInner as NSString
            let cellMatches = cellRegex.matches(in: rowInner, range: NSRange(location: 0, length: nsRow.length))
            let cells = cellMatches.compactMap { m -> String? in
                guard m.numberOfRanges > 1 else { return nil }
                let raw = nsRow.substring(with: m.range(at: 1))
                let stripped = tagRegex.stringByReplacingMatches(
                    in: raw,
                    range: NSRange(location: 0, length: (raw as NSString).length),
                    withTemplate: ""
                )
                return decodeHtmlEntities(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            guard cells.count >= 9 else { continue }

            let bytes = cells[7].split(separator: "/")
            guard bytes.count == 2,
                  let tx = Int64(bytes[0]),
                  let rx = Int64(bytes[1]) else {
                continue
            }

            let lan = cells[2]
            let lanIp: String
            if let colon = lan.lastIndex(of: ":"), colon > lan.startIndex {
                lanIp = String(lan[..<colon])
            } else {
                lanIp = lan
            }
            guard isValidIPAddress(lanIp) else { continue }

            result.append(ConnectionCounter(
                protocolName: cells[1],
                lanEndpoint: lan,
                remoteEndpoint: cells[4],
                lanIp: lanIp,
                txBytes: tx,
                rxBytes: rx
            ))
        }

        return result
    }

    private static func isValidIPAddress(_ ip: String) -> Bool {
        var v4 = in_addr()
        if ip.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            return true
        }
        var v6 = in6_addr()
        return ip.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1
    }

    private static func decodeHtmlEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        if let decoded = HTMLDocument(html: "<span>\(text)</span>")?.rootNode?.innerText {
            return decoded
        }
        return text
    }
}
