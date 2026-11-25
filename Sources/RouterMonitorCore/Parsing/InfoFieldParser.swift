import Foundation

/// A logical section of the dashboard, e.g. "Połączenie DSL", "WiFi-1.1 (2.4GHz)", or one device on the homenet page.
public struct InfoSection: Sendable, Equatable {
    public let title: String
    public let fields: FieldMap

    public init(title: String, fields: FieldMap) {
        self.title = title
        self.fields = fields
    }
}

/// Generic parser for the ADB "epicentro" panel markup.
public enum InfoFieldParser {
    private static let fieldXPath =
        ".//div[contains(concat(' ', normalize-space(@class), ' '), ' infoField ') " +
        "or contains(concat(' ', normalize-space(@class), ' '), ' formField ')]"

    private static let valueXPath =
        ".//*[self::span or self::div][contains(concat(' ', normalize-space(@class), ' '), ' text ')]"

    private static let sectionScanXPath =
        ".//*[(self::label and contains(concat(' ', normalize-space(@class), ' '), ' panel ')) " +
        "or (self::div and (contains(concat(' ', normalize-space(@class), ' '), ' infoField ') " +
        "or contains(concat(' ', normalize-space(@class), ' '), ' formField ')))]"

    private static let noSectionTitle = "(brak sekcji)"

    public static func parseInfoFields(html: String) -> FieldMap {
        guard let doc = HTMLDocument(html: html), let root = doc.rootNode else { return FieldMap() }
        return parseInfoFields(scope: root)
    }

    public static func parseInfoFields(scope: HTMLNode) -> FieldMap {
        var result = FieldMap()
        for field in scope.selectNodes(fieldXPath) {
            let (label, value, _) = extractField(field)
            guard let label else { continue }
            result[label] = value
        }
        return result
    }

    public static func parseSections(html: String) -> [InfoSection] {
        guard let doc = HTMLDocument(html: html) else { return [] }

        var sections: [InfoSection] = []
        var currentTitle = noSectionTitle
        var currentFields = FieldMap()
        var hasPendingSection = false

        func flush() {
            if hasPendingSection {
                sections.append(InfoSection(title: currentTitle, fields: currentFields))
            }
        }

        for node in doc.selectNodes(sectionScanXPath) {
            if node.name == "label" {
                flush()
                currentTitle = node.innerText.trimmingCharacters(in: .whitespacesAndNewlines)
                currentFields = FieldMap()
                hasPendingSection = true
                continue
            }

            let (label, value, isTitleField) = extractField(node)
            guard let label else { continue }

            if isTitleField {
                flush()
                currentTitle = label
                currentFields = FieldMap()
            }

            currentFields[label] = value
            hasPendingSection = true
        }

        flush()
        return sections
    }

    private static func extractField(_ field: HTMLNode) -> (label: String?, value: String, isTitleField: Bool) {
        let labelNode = field.selectSingleNode(".//label")
        let valueNode = field.selectSingleNode(valueXPath)

        let label = labelNode.map { cleanLabel($0.innerText) }
        let value = valueNode?.innerText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isTitleField = labelNode.map { hasClass($0, "title") } ?? false
        return (label, value, isTitleField)
    }

    private static func cleanLabel(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(":") || text.hasSuffix(" ") {
            text.removeLast()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasClass(_ node: HTMLNode, _ className: String) -> Bool {
        let classAttr = node.attribute("class") ?? ""
        let tokens = classAttr.split(whereSeparator: { $0.isWhitespace })
        return tokens.contains(where: { $0.caseInsensitiveCompare(className) == .orderedSame })
    }
}
