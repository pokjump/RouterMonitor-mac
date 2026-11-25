import Foundation

public struct AdbLoginPage: Sendable, Equatable {
    public let action: URL
    public let nonce: String
    public let code1: String
    public let code2: String
    public let code3: String
    public let language: String
}

public enum AdbLoginPageParser {
    public static func parse(html: String, baseAddress: URL) throws -> AdbLoginPage {
        guard let doc = HTMLDocument(html: html) else {
            throw RouterError("Nie udało się sparsować strony logowania /ui/login.")
        }

        guard let form = doc.selectSingleNode("//form[@name='form']") ?? doc.selectSingleNode("//form") else {
            throw RouterError(
                "Nie znaleziono formularza logowania na stronie /ui/login. " +
                "Włącz tryb surowego zrzutu HTML i sprawdź rzeczywisty markup."
            )
        }

        let actionAttr = form.attribute("action") ?? "/ui/login"
        guard let actionURL = URL(string: actionAttr, relativeTo: baseAddress)?.absoluteURL else {
            throw RouterError("Nieprawidłowy atrybut action formularza logowania: \(actionAttr)")
        }

        let nonce = try requireInputValue(form: form, name: "nonce")
        let code1 = try requireInputValue(form: form, name: "code1")
        let code2 = try requireInputValue(form: form, name: "code2")
        let code3 = try requireInputValue(form: form, name: "code3")

        let language = form.selectSingleNode(".//select[@name='language']/option[@selected]")?
            .attribute("value") ?? "PL"

        return AdbLoginPage(
            action: actionURL,
            nonce: nonce,
            code1: code1,
            code2: code2,
            code3: code3,
            language: language
        )
    }

    private static func requireInputValue(form: HTMLNode, name: String) throws -> String {
        guard let node = form.selectSingleNode(".//input[@name='\(name)']") else {
            throw RouterError(
                "Brak oczekiwanego pola '\(name)' na stronie logowania - firmware mógł się zmienić. " +
                "Sprawdź surowy zrzut HTML strony /ui/login."
            )
        }
        return node.attribute("value") ?? ""
    }
}
