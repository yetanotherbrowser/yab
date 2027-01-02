import Foundation

/// A yes while it runs: "Send" says "Sending". A page's button keeps the
/// page's own words (AgentPage.commits), so they can be in any language,
/// and only an English verb takes an -ing.
enum GoingWords {
    /// Yab's own words, always English: "Move to Trash", "Moving to Trash".
    static func english(_ title: String) -> String {
        let word = title.prefix { $0 != " " }
        let lower = word.lowercased()
        let doubled: Set = ["submit", "ship", "drop", "plan", "transfer"]
        let stem: Substring
        if doubled.contains(lower), let last = word.last {
            stem = word + String(last)
        } else if lower.hasSuffix("e"), !lower.hasSuffix("ee"), lower.count > 2 {
            stem = word.dropLast()
        } else {
            stem = word
        }
        return stem + (shouts(word) ? "ING" : "ing") + title.dropFirst(word.count)
    }

    /// A page's words: in a language known here, its own way to say it is
    /// under way; otherwise as they are, with the spinner beside them.
    static func page(_ title: String) -> String {
        let lower = title.lowercased()
        for (words, going) in others where lower.hasPrefix(words) {
            let rest = title.dropFirst(words.count)
            // "Enviar" isn't the start of "Enviaremos".
            if let next = rest.first, next.isLetter || next.isNumber { continue }
            switch going {
            case .verb(let verb): return cased(verb, like: title.prefix(words.count)) + rest
            case .whole(let status): return cased(status, like: title.prefix(words.count))
            }
        }
        return verbs.contains(String(lower.prefix { $0 != " " })) ? english(title) : title
    }

    private enum Going {
        /// Takes the verb's place, and what follows stays: "Enviando a Ana".
        case verb(String)
        /// Says it alone: these languages have no form that what follows
        /// could stay behind ("Envoi en cours", "Wird gesendet").
        case whole(String)
    }

    /// The English verbs a page's last step starts with.
    private static let verbs: Set = [
        "send", "post", "publish", "tweet", "pay", "buy", "place", "order", "purchase", "complete", "confirm", "submit",
        "transfer", "withdraw", "donate", "delete", "empty", "cancel", "finish", "turn", "end", "upload", "continue",
        "book", "reserve", "subscribe", "upgrade", "renew", "start", "save", "add", "join", "register", "proceed",
    ]

    /// The words AgentPage.commits asks for in other languages. A word
    /// added there is added here.
    private static let others: [(String, Going)] = [
        // Spanish and Portuguese.
        ("enviar", .verb("enviando")), ("publicar", .verb("publicando")), ("pagar", .verb("pagando")),
        ("comprar", .verb("comprando")), ("realizar", .verb("realizando")), ("finalizar", .verb("finalizando")),
        ("confirmar", .verb("confirmando")), ("donar", .verb("donando")), ("doar", .verb("doando")),
        ("eliminar", .verb("eliminando")), ("excluir", .verb("excluindo")), ("borrar", .verb("borrando")),
        // German.
        ("senden", .whole("wird gesendet")), ("absenden", .whole("wird gesendet")),
        ("veröffentlichen", .whole("wird veröffentlicht")),
        ("bezahlen", .whole("wird bezahlt")), ("jetzt bezahlen", .whole("wird bezahlt")),
        ("kaufen", .whole("wird gekauft")), ("jetzt kaufen", .whole("wird gekauft")),
        ("bestellen", .whole("wird bestellt")), ("zahlungspflichtig bestellen", .whole("wird bestellt")),
        ("überweisen", .whole("wird überwiesen")), ("spenden", .whole("wird gespendet")),
        ("löschen", .whole("wird gelöscht")), ("endgültig löschen", .whole("wird gelöscht")),
        // French.
        ("envoyer", .whole("envoi en cours")), ("publier", .whole("publication en cours")),
        ("payer", .whole("paiement en cours")), ("acheter", .whole("achat en cours")),
        ("commander", .whole("commande en cours")), ("valider", .whole("validation en cours")),
        ("confirmer", .whole("confirmation en cours")), ("faire un don", .whole("don en cours")),
        ("supprimer", .whole("suppression en cours")),
        // Italian.
        ("invia", .whole("invio in corso")), ("pubblica", .whole("pubblicazione in corso")),
        ("paga", .whole("pagamento in corso")), ("acquista", .whole("acquisto in corso")),
        ("ordina", .whole("ordine in corso")), ("conferma", .whole("conferma in corso")),
        ("dona", .whole("donazione in corso")), ("elimina", .whole("eliminazione in corso")),
    ]

    private static func shouts(_ words: Substring) -> Bool {
        words.count > 1 && words == words.uppercased() && words != words.lowercased()
    }

    /// "ENVIAR", "Enviar" and "enviar" each keep their capitals.
    private static func cased(_ going: String, like words: Substring) -> String {
        if shouts(words) { return going.uppercased() }
        return words.first?.isUppercase == true ? going.prefix(1).uppercased() + going.dropFirst() : going
    }
}
