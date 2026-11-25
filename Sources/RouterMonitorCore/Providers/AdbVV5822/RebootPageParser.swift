import Foundation

public enum RebootPageParser {
    public static func parseActionKey(html: String) throws -> String {
        guard let doc = HTMLDocument(html: html),
              let node = doc.selectSingleNode("//input[@name='action__key']") else {
            throw RouterError(
                "Nie znaleziono pola 'action__key' na stronie restartu - firmware mógł się zmienić. " +
                "Sprawdź surowy zrzut HTML strony /ui/dboard/system/reboot (tryb surowego dumpu)."
            )
        }
        return node.attribute("value") ?? ""
    }
}
