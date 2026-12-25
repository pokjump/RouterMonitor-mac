import Foundation

public struct QosPolicerRow: Sendable, Equatable {
    public let instance: Int
    public let name: String
}

public struct QosClassRow: Sendable, Equatable {
    public let instance: Int
    public let name: String
    public let criteria: FieldMap
}

public enum QosPageParser {
    public static let savedMarker = "zapisane poprawnie"

    public static func parsePolicers(html: String) -> [QosPolicerRow] {
        var rows: [QosPolicerRow] = []
        for tr in formRows(html: html) {
            let cells = tr.childElements(named: "td")
            guard !cells.isEmpty, let instance = findInstance(in: tr, pattern: #"policersedit\?instance=(\d+)"#) else {
                continue
            }
            rows.append(QosPolicerRow(instance: instance, name: cleanText(cells[0])))
        }
        return rows
    }

    public static func parseClasses(html: String) -> [QosClassRow] {
        var rows: [QosClassRow] = []
        for tr in formRows(html: html) {
            let cells = tr.childElements(named: "td")
            guard cells.count >= 3, let instance = findInstance(in: tr, pattern: #"classes/classification\?instance=(\d+)"#) else {
                continue
            }

            var criteria = FieldMap()
            for labelCell in cells[2].selectNodes(".//td[@class='label']") {
                let valueCell = labelCell.nextElementSibling(named: "td")
                criteria[cleanText(labelCell)] = valueCell.map(cleanText) ?? ""
            }

            rows.append(QosClassRow(instance: instance, name: cleanText(cells[1]), criteria: criteria))
        }
        return rows
    }

    public static func readFormDefaults(html: String) throws -> [String: String] {
        var fields: [String: String] = [:]
        for (name, value) in try readFormFields(html: html) {
            fields[name] = value
        }
        return fields
    }

    /// Like `readFormDefaults`, but keeps every value in form order - forms with several
    /// same-named checkboxes (e.g. the Wi-Fi page's "wpsMode") need all of them resent.
    public static func readFormFields(html: String) throws -> [(String, String)] {
        guard let doc = HTMLDocument(html: html),
              let form = doc.selectSingleNode("//form[@method='post' or @method='POST']") else {
            throw RouterError("Na stronie routera nie znaleziono formularza do zapisu.")
        }

        var fields: [(String, String)] = []
        for input in form.selectNodes(".//input[@name]") {
            let name = input.attribute("name") ?? ""
            let type = (input.attribute("type") ?? "text").lowercased()
            let value = input.attribute("value") ?? ""
            switch type {
            case "button", "submit", "image", "reset":
                break
            case "radio", "checkbox":
                if input.hasAttribute("checked") {
                    fields.append((name, (type == "checkbox" && value.isEmpty) ? "on" : value))
                }
            default:
                fields.append((name, value))
            }
        }

        for select in form.selectNodes(".//select[@name]") {
            let name = select.attribute("name") ?? ""
            let options = select.selectNodes(".//option")
            let chosen = options.first(where: { $0.hasAttribute("selected") }) ?? options.first
            fields.append((name, chosen?.attribute("value") ?? ""))
        }

        return fields
    }

    public static func findOptionValue(html: String, selectName: String, text: String) -> String? {
        let escapedSelect = NSRegularExpression.escapedPattern(for: selectName)
        let selectPattern = #"<select[^>]*name=["']"# + escapedSelect + #"["'][^>]*>(.*?)</select>"#
        guard let selectRegex = try? NSRegularExpression(pattern: selectPattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return nil
        }
        let nsHtml = html as NSString
        guard let selectMatch = selectRegex.firstMatch(in: html, range: NSRange(location: 0, length: nsHtml.length)),
              selectMatch.numberOfRanges > 1 else {
            return nil
        }
        let inner = nsHtml.substring(with: selectMatch.range(at: 1))
        let escapedText = NSRegularExpression.escapedPattern(for: text)
        let optPattern = #"<option[^>]*value=['"]([^'"]*)['"][^>]*>\s*"# + escapedText + #"\s*</option>"#
        guard let optRegex = try? NSRegularExpression(pattern: optPattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return nil
        }
        let nsInner = inner as NSString
        guard let optMatch = optRegex.firstMatch(in: inner, range: NSRange(location: 0, length: nsInner.length)),
              optMatch.numberOfRanges > 1 else {
            return nil
        }
        return nsInner.substring(with: optMatch.range(at: 1))
    }

    public static func readIntInput(html: String, name: String) -> Int? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"name=""# + escaped + #""\s+value="(\d+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsHtml = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: nsHtml.length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        return Int(nsHtml.substring(with: match.range(at: 1)))
    }

    private static func formRows(html: String) -> [HTMLNode] {
        guard let doc = HTMLDocument(html: html) else { return [] }
        return doc.selectNodes("//table[contains(@class,'formTable')]//tr[contains(@class,'formRow')]")
    }

    private static func findInstance(in row: HTMLNode, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for a in row.selectNodes(".//a[@href]") {
            let href = a.attribute("href") ?? ""
            let nsHref = href as NSString
            if let match = regex.firstMatch(in: href, range: NSRange(location: 0, length: nsHref.length)),
               match.numberOfRanges > 1,
               let num = Int(nsHref.substring(with: match.range(at: 1))) {
                return num
            }
        }
        return nil
    }

    private static func cleanText(_ node: HTMLNode) -> String {
        node.innerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
