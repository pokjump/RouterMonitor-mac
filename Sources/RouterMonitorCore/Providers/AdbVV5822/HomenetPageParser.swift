import Foundation

public struct HomenetDeviceBlock: Sendable, Equatable {
    public let hostId: Int?
    public let section: InfoSection
}

public enum HomenetPageParser {
    private static let deviceBlockXPath = ".//div[contains(concat(' ', normalize-space(@class), ' '), ' homenetInfo ')]"
    private static let panelLabelXPath = ".//label[contains(concat(' ', normalize-space(@class), ' '), ' panel ')]"

    public static func parseDeviceBlocks(html: String) -> [HomenetDeviceBlock] {
        guard let doc = HTMLDocument(html: html) else { return [] }

        var blocks: [HomenetDeviceBlock] = []
        for div in doc.selectNodes(deviceBlockXPath) {
            let idAttr = div.attribute("id") ?? ""
            let hostId = extractHostId(from: idAttr)

            let title = div.selectSingleNode(panelLabelXPath)?
                .innerText.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "Informacje o urządzeniu"

            let fields = InfoFieldParser.parseInfoFields(scope: div)
            blocks.append(HomenetDeviceBlock(hostId: hostId, section: InfoSection(title: title, fields: fields)))
        }
        return blocks
    }

    private static func extractHostId(from idAttr: String) -> Int? {
        guard let range = idAttr.range(of: #"tipHost(\d+)"#, options: .regularExpression) else {
            return nil
        }
        let matched = String(idAttr[range])
        return Int(matched.dropFirst("tipHost".count))
    }
}
