import XCTest
@testable import Fast

/// The chat's field as a surface: a Send?'s yes saying Sending until what
/// it sends has gone or failed, and a question's choices picked by keys.
@MainActor
final class ChatFieldSurfacesTests: XCTestCase {
    private func press(_ label: String) -> String {
        let permit = AgentPermit(kind: .press(label: label, ref: "e1"), session: "s", detail: "")
        return permit.going(permit.answers[0])
    }

    func testYesRewordsAroundTheSameWord() {
        for (label, going) in [
            ("Send", "Sending"), ("Post", "Posting"), ("Delete", "Deleting"), ("Submit payment", "Submitting payment"),
            ("Send Reply", "Sending Reply"), ("SEND", "SENDING"), ("Transfer", "Transferring"),
        ] { XCTAssertEqual(press(label), going) }
        let upload = AgentPermit(kind: .upload(files: [], ref: "e1"), session: "s", detail: "")
        XCTAssertEqual(upload.going(upload.answers[0]), "Uploading")
        let move = AgentPermit(kind: .mailChange(label: "Move to Trash", act: "trash"), session: "s", detail: "")
        XCTAssertEqual(move.going(move.answers[0]), "Moving to Trash")
        XCTAssertEqual(MorphWords.shared("Send", "Sending"), "Send")
    }

    /// A page's button in another language never takes an English -ing.
    func testYesRewordsInThePagesLanguage() {
        for (label, going) in [
            // Spanish and Portuguese.
            ("Enviar a Ana", "Enviando a Ana"), ("ENVIAR", "ENVIANDO"), ("enviar", "enviando"), ("Publicar", "Publicando"),
            ("Pagar", "Pagando"), ("Comprar", "Comprando"), ("Realizar pedido", "Realizando pedido"),
            ("Finalizar compra", "Finalizando compra"), ("Confirmar pagamento", "Confirmando pagamento"),
            ("Donar", "Donando"), ("Doar", "Doando"), ("Eliminar", "Eliminando"), ("Excluir", "Excluindo"), ("Borrar", "Borrando"),
            // German.
            ("Senden", "Wird gesendet"), ("Absenden", "Wird gesendet"), ("Veröffentlichen", "Wird veröffentlicht"),
            ("Bezahlen", "Wird bezahlt"), ("Jetzt bezahlen", "Wird bezahlt"), ("Kaufen", "Wird gekauft"),
            ("Jetzt kaufen", "Wird gekauft"), ("Bestellen", "Wird bestellt"), ("Zahlungspflichtig bestellen", "Wird bestellt"),
            ("Überweisen", "Wird überwiesen"), ("Spenden", "Wird gespendet"), ("Löschen", "Wird gelöscht"),
            ("Endgültig löschen", "Wird gelöscht"),
            // French.
            ("Envoyer le message", "Envoi en cours"), ("Publier", "Publication en cours"), ("Payer", "Paiement en cours"),
            ("Acheter", "Achat en cours"), ("Commander", "Commande en cours"), ("Valider ma commande", "Validation en cours"),
            ("Confirmer le paiement", "Confirmation en cours"), ("Faire un don", "Don en cours"), ("Supprimer", "Suppression en cours"),
            // Italian.
            ("Invia", "Invio in corso"), ("Pubblica", "Pubblicazione in corso"), ("Paga", "Pagamento in corso"),
            ("Acquista", "Acquisto in corso"), ("Ordina", "Ordine in corso"), ("Conferma ordine", "Conferma in corso"),
            ("Dona", "Donazione in corso"), ("Elimina", "Eliminazione in corso"),
        ] { XCTAssertEqual(press(label), going) }
    }

    /// Words it can't put in motion stay as they are.
    func testYesKeepsWordsItDoesNotKnow() {
        for label in ["Weiter", "Отправить", "送信", "Next", "Don't renew", "Yes, cancel plan", "Enviaremos"] {
            XCTAssertEqual(press(label), label)
        }
        let names = AgentPermit(kind: .signIn(host: "x.com", users: ["anna", "ben"]), session: "s", detail: "")
        XCTAssertEqual(names.answers.map(names.going), ["anna", "ben"])
        let one = AgentPermit(kind: .signIn(host: "x.com", users: ["anna"]), session: "s", detail: "")
        XCTAssertEqual(one.going(one.answers[0]), "Signing in")
    }

    func testOnlyWhatSendsSaysSending() {
        XCTAssertTrue(AgentPermit(kind: .sendMail(to: "Anna", mail: "m"), session: "s", detail: "").sends)
        XCTAssertTrue(AgentPermit(kind: .sendMessage(to: "Anna"), session: "s", detail: "").sends)
        XCTAssertTrue(AgentPermit(kind: .press(label: "Send", ref: "e1"), session: "s", detail: "").sends)
        // A payment has its own sheet; a sign-in or a tab's use sends nothing.
        var pay = AgentPermit(kind: .press(label: "Pay", ref: "e2"), session: "s", detail: "")
        pay.pays = true
        XCTAssertFalse(pay.sends)
        XCTAssertFalse(AgentPermit(kind: .use, session: "s", detail: "").sends)
        XCTAssertFalse(AgentPermit(kind: .signIn(host: "x.com", users: ["a"]), session: "s", detail: "").sends)
    }

    func testFailedSendKeepsTheCardAndTryAgainSendsOnce() async {
        let agents = Agents()
        let tab = Tab(bench: true)
        let permit = AgentPermit(kind: .sendMessage(to: "Anna"), session: "s", detail: "Messages", draft: "Hi")
        agents.going(tab, permit)
        XCTAssertNotNil(tab.sending)
        // A message says how it went itself: the yes taken is not "sent".
        tab.approved = ("s", "imessage:Anna", Date())
        tab.approved = nil
        XCTAssertNotNil(tab.sending)
        XCTAssertNil(tab.sending?.failure)

        var tries = 0
        agents.sent(tab, trouble: "Messages isn't signed in") {
            tries += 1
            return nil
        }
        XCTAssertEqual(tab.sending?.failure, "Messages isn't signed in")
        agents.sendAgain(tab)
        XCTAssertNil(tab.sending?.failure, "Sending again while it tries")
        for _ in 0..<50 where tries == 0 { await Task.yield() }
        XCTAssertEqual(tries, 1)

        // Not Now after a failure: the card goes.
        agents.going(tab, permit)
        agents.sent(tab, trouble: "no") { nil }
        agents.dropSending(tab)
        XCTAssertNil(tab.sending)
    }

    func testAPressIsSentOnceItsYesIsTaken() async {
        let agents = Agents()
        let tab = Tab(bench: true)
        let permit = AgentPermit(kind: .press(label: "Send", ref: "e1"), session: "s", detail: "")
        agents.going(tab, permit)
        tab.approved = ("s", "e1", Date())
        let started = tab.sending?.at
        XCTAssertNotNil(started)
        // Agents.shared hears the yes taken (Tab.approved); here the bench's own.
        agents.consumed(tab)
        // Sending has its beat first, then the card goes.
        XCTAssertNotNil(tab.sending)
        try? await Task.sleep(for: .milliseconds(650))
        XCTAssertNil(tab.sending)
    }

    func testChoicesByKeys() {
        let choosing = ChatChoosing()
        let tab = Tab(bench: true)
        tab.choices = ["Tue 10:30", "Wed 2:00", "Thu 9:00"]
        choosing.take(tab)
        choosing.move(tab, by: 1)
        XCTAssertEqual(choosing.lit, 0)
        choosing.move(tab, by: 1)
        choosing.move(tab, by: 1)
        choosing.move(tab, by: 1)
        XCTAssertEqual(choosing.lit, 2, "stops at the last")
        choosing.move(tab, by: -1)
        XCTAssertEqual(choosing.lit, 1)

        // Esc puts them away, keeping the question; ↑ brings them back.
        XCTAssertTrue(choosing.putAway(tab))
        XCTAssertEqual(choosing.away, tab.id)
        XCTAssertFalse(choosing.pickLit(tab))
        choosing.move(tab, by: 1)
        XCTAssertEqual(choosing.away, tab.id, "↓ doesn't bring them back")
        choosing.move(tab, by: -1)
        XCTAssertNil(choosing.away)

        // ↑ from nothing lit starts at the last.
        choosing.take(tab, fresh: true)
        choosing.move(tab, by: -1)
        XCTAssertEqual(choosing.lit, 2)
        XCTAssertTrue(choosing.pickLit(tab))
        XCTAssertEqual(choosing.picked, 2)
        // Picked: nothing moves any more.
        choosing.move(tab, by: -1)
        XCTAssertEqual(choosing.lit, 2)
        // Its answer, a beat later, finds the question gone: nothing told.
        tab.choices = []
    }
}
