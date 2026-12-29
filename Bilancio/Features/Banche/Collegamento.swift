import Foundation
import SwiftData

/// Dai conti che una banca ha appena dato a quelli dell'app: quale è quale, cosa si salva, cosa non va. Fuori dalla schermata, così si prova.
enum Collegamento {

    enum Scelta: Hashable {
        case nuovo, nonImportare
        case conto(PersistentIdentifier)
    }

    // MARK: Consenso

    /// Lo `state` del login aperto adesso. Resta scritto anche nelle preferenze: se iOS chiude l'app mentre l'utente è nella pagina della
    /// banca, quando torna non lo aspetta più nessuno, ma almeno si può dire che va rifatto.
    static var login: String? { didSet { UserDefaults.standard.set(login, forKey: chiaveLogin) } }
    private static let chiaveLogin = "banche.login"

    /// Il ritorno di un login che nessuno aspetta più. Con un altro state non è nostro: qualunque app può aprire bilancio://.
    static func perso(_ ritorno: URL) -> Bool {
        guard login == nil, let stato = UserDefaults.standard.string(forKey: chiaveLogin) else { return false }
        return leggi(ritorno, stato: stato, storico: true) != .nonValido
    }

    /// Quanto chiedere: lo decide la banca (di solito 180 giorni, qualcuna 90 o 7). Dieci minuti di margine per gli orologi.
    static func durata(_ banca: EnableBanking.ASPSP) -> TimeInterval {
        TimeInterval(banca.maximum_consent_validity.flatMap { $0 > 3_600 ? $0 : nil } ?? 180 * 86_400) - 600
    }

    enum Ritorno: Equatable {
        case codice(String), annullato, rifiutato(String), nonValido
        /// La banca non sa dare lo storico lungo: si rifà la richiesta senza.
        case senzaStorico
    }

    /// Ciò che la banca risponde tornando nell'app: bilancio://callback?state=…&code=… oppure &error=….
    static func leggi(_ ritorno: URL, stato: String, storico: Bool) -> Ritorno {
        let parametri = URLComponents(url: ritorno, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func valore(_ nome: String) -> String? { parametri.first { $0.name == nome }?.value }
        // lo state prima di tutto: un link con un altro state non viene dalla nostra richiesta
        guard valore("state") == stato else { return .nonValido }
        switch valore("error") {
        case nil: return valore("code").map(Ritorno.codice) ?? .nonValido
        case "access_denied": return .annullato
        case "server_error" where storico: return .senzaStorico
        case let e?: return .rifiutato(e)
        }
    }

    // MARK: Quale conto è quale

    /// A quale conto dell'app corrisponde ognuno di quelli della banca (per uid). `certa`: tutti riconosciuti senza dubbi, non c'è nulla da
    /// chiedere. `rinnovata`: il collegamento che si sta sostituendo.
    static func proponi(_ sessione: EnableBanking.Sessione, banca: String, rinnovata: ConnessioneBanca?, conti: [Conto]) -> (scelte: [String: Scelta], certa: Bool) {
        let dati = sessione.accounts.filter { $0.uid != nil }
        var scelte: [String: Scelta] = [:], usati: Set<PersistentIdentifier> = []
        /// Conti ancora liberi, solo nella stessa valuta: una banca online può dare un IBAN solo al conto in euro e a quello in franchi.
        func liberi(_ a: EnableBanking.ContoEB) -> [Conto] {
            let valuta = EnableBanking.valuta(a.currency)
            return conti.filter { $0.tipo != .contanti && !usati.contains($0.persistentModelID) && (valuta == nil || valuta == $0.valuta) }
        }
        func scegli(_ c: Conto, per a: EnableBanking.ContoEB) {
            scelte[a.uid!] = c.archiviato ? .nonImportare : .conto(c.persistentModelID)   // archiviato: l'utente non lo vuole più
            usati.insert(c.persistentModelID)
        }
        // 1. l'impronta che la banca dà al conto, o il suo numero
        for a in dati {
            let numero = a.iban.map(Classificatore.ibanPulito)
            let trovati = liberi(a).filter { c in !Set(a.impronte).isDisjoint(with: c.ebImpronte + [c.ebImpronta].compactMap { $0 }) || (numero != nil && numero == c.iban.map(Classificatore.ibanPulito)) }
            if trovati.count == 1 { scegli(trovati[0], per: a) }
        }
        let certa = scelte.count == dati.count
        // 2. una proposta: stessa banca e stesso genere (carta o conto), se non è già collegato altrove
        let nomeBanca = Classificatore.normalizza(banca)
        for a in dati where scelte[a.uid!] == nil {
            let simili = liberi(a).filter { c in
                let n = Classificatore.normalizza(c.istituto.isEmpty ? c.nome : c.istituto)
                return !c.archiviato && (c.tipo == .carta) == (a.tipo == .carta) && n.count > 2 && (nomeBanca.contains(n) || n.contains(nomeBanca))
                    && (c.ebAccountUid == nil || rinnovata?.accountUids.contains(c.ebAccountUid!) == true)
            }
            if let c = simili.first(where: { $0.tipo == a.tipo }) ?? simili.first { scegli(c, per: a) } else { scelte[a.uid!] = .nuovo }
        }
        return (scelte, certa)
    }

    /// Valuta dei conti nuovi di cui la banca non la dice ("XXX"): quella in cui dà il saldo.
    static func valuteMancanti(_ sessione: EnableBanking.Sessione) async -> [String: String] {
        var valute: [String: String] = [:]
        for a in sessione.accounts where a.uid != nil && EnableBanking.valuta(a.currency) == nil {
            valute[a.uid!] = (try? await EnableBanking.saldi(conto: a.uid!, presente: true))?.compactMap { EnableBanking.valuta($0.balance_amount.currency) }.first
        }
        return valute
    }

    // MARK: Salvataggio

    /// Scrive il collegamento e restituisce le sessioni che non servono più, da chiudere presso la banca. Un rinnovo sostituisce `rinnovata`:
    /// i conti che la banca non ha più dato restano nell'app, scollegati. Un secondo accesso alla stessa banca non tocca il primo.
    static func salva(_ sessione: EnableBanking.Sessione, banca: String, paese: String, scadenza: Date, scelte: [String: Scelta], valute: [String: String] = [:],
                      rinnovata: ConnessioneBanca?, in context: ModelContext) -> [String] {
        let conti = (try? context.fetch(FetchDescriptor<Conto>(sortBy: [SortDescriptor(\.ordine)]))) ?? []
        let c = ConnessioneBanca(banca: banca, sessionId: sessione.session_id, scadenza: scadenza)
        c.paese = paese
        c.accountUids = sessione.accounts.compactMap(\.uid)
        context.insert(c)

        var tutti = conti
        for a in sessione.accounts {
            guard let uid = a.uid, let scelta = scelte[uid], scelta != .nonImportare else { continue }
            let conto: Conto
            if case .conto(let id) = scelta, let mio = conti.first(where: { $0.persistentModelID == id }) { conto = mio; Riconoscimento.ricordaNome(mio) } else {
                let valuta = EnableBanking.valuta(a.currency) ?? valute[uid] ?? "EUR"
                conto = Conto(nome: nome(banca: banca, tipo: a.tipo, valuta: valuta, numero: a.iban, esistenti: tutti), tipo: a.tipo, istituto: banca, ordine: (tutti.map(\.ordine).max() ?? 0) + 1)
                conto.valuta = valuta
                context.insert(conto)
                tutti.append(conto)
            }
            conto.ebAccountUid = uid
            conto.ebImpronta = a.identification_hash ?? conto.ebImpronta
            // si tengono tutte: la banca può cambiare la principale, e i movimenti già salvati portano quella di prima
            conto.ebImpronte = Array(Set(conto.ebImpronte + a.impronte + [conto.ebImpronta].compactMap { $0 })).sorted()
            conto.intestatario = a.name ?? conto.intestatario
            if let iban = a.iban { conto.iban = iban }
        }

        var daChiudere: [String] = []
        for vecchia in (try? context.fetch(FetchDescriptor<ConnessioneBanca>())) ?? [] where vecchia !== c {
            let suoi = tutti.filter { $0.ebAccountUid.map(vecchia.accountUids.contains) ?? false }
            // rimasta senza conti (sono passati a quella nuova): resterebbe lì a scadere, anche se la banca ha cambiato nome
            guard vecchia === rinnovata || suoi.isEmpty else { continue }
            suoi.forEach(Sincronizzazione.scollega)
            daChiudere.append(vecchia.sessionId)
            elimina(vecchia, in: context)
        }
        try? context.save()
        return daChiudere
    }

    /// Toglie un collegamento; i suoi conti restano nell'app, scollegati.
    static func elimina(_ c: ConnessioneBanca, in context: ModelContext) {
        for conto in (try? context.fetch(FetchDescriptor<Conto>())) ?? [] where conto.ebAccountUid.map(c.accountUids.contains) ?? false { Sincronizzazione.scollega(conto) }
        Sincronizzazione.dimenticaProblemi(di: c)
        context.delete(c)
    }

    /// "Banca X", "Banca X – carta", "Banca X CHF"; se c'è già, "Banca X – deposito" o le ultime cifre del numero. Non si usa il nome dato
    /// dalla banca: alcune banche italiane ci mettono l'intestatario.
    static func nome(banca: String, tipo: TipoConto, valuta: String, numero: String?, esistenti: [Conto]) -> String {
        let base = banca + (tipo == .carta ? " – " + String(localized: "carta") : "") + (valuta == "EUR" ? "" : " " + valuta)
        let presi = Set(esistenti.map(\.nome))
        let modi = [base, tipo == .remunerato ? base + " – " + String(localized: "deposito") : nil, numero.map { base + " " + $0.suffix(4) }].compactMap { $0 } + (2...99).map { "\(base) \($0)" }
        return modi.first { !presi.contains($0) } ?? base
    }

    // MARK: Avvisi

    /// Porta ancora i movimenti di qualche conto: se no, che scada non importa a nessuno.
    static func usata(_ c: ConnessioneBanca, _ conti: [Conto]) -> Bool { conti.contains { $0.ebAccountUid.map(c.accountUids.contains) ?? false } }

    /// Una voce per banca: scaduta, in scadenza, in errore. `credenziali`: Application ID e chiave ci sono.
    static func avvisi(in context: ModelContext, oggi: Date = Date(), credenziali: Bool = CredenzialiEnableBanking.complete) -> [Avviso] {
        // la banca dei dati di esempio (`DatiDemo`) non ha una chiave, e non le manca
        let connessioni = ((try? context.fetch(FetchDescriptor<ConnessioneBanca>(sortBy: [SortDescriptor(\.scadenza)]))) ?? []).filter { $0.sessionId != "demo" }
        guard !connessioni.isEmpty else { return [] }
        func avviso(_ id: String, _ gravita: Avviso.Gravita, _ testo: String) -> Avviso { Avviso(id: "banca-" + id, gravita: gravita, icona: "building.columns", testo: testo, destinazione: .banche) }
        // dopo un ripristino su un telefono nuovo: la chiave non sta in nessun backup
        guard credenziali else { return [avviso("chiave", .problema, String(localized: "Le banche sono ferme: manca la chiave."))] }
        let conti = (try? context.fetch(FetchDescriptor<Conto>())) ?? []
        return connessioni.filter { usata($0, conti) }.compactMap { c in
            let giorni = Abbinamento.giorni(da: oggi, a: c.scadenza)
            if c.scadenza <= oggi { return avviso("scaduta-" + c.sessionId, .problema, String(localized: "\(c.banca): il collegamento è scaduto e i movimenti non arrivano. Rinnovalo.")) }
            let problemi = conti.compactMap { Sincronizzazione.problema(c, $0) }
            // ciò che può sistemare solo l'utente subito; una banca che non risponde spesso torna da sola, si dice dopo tre giorni
            if let p = problemi.first(where: { [.ricollega, .appBanca, .configura].contains($0.azione) }) { return avviso("errore-" + c.sessionId, .problema, "\(c.banca). \(p.frase)") }
            if let p = problemi.filter({ $0.azione != .salta }).min(by: { $0.dal < $1.dal }), Abbinamento.giorni(da: p.dal, a: oggi) >= 3 {
                return avviso("errore-" + c.sessionId, .problema, String(localized: "\(c.banca): da \(Abbinamento.giorni(da: p.dal, a: oggi)) giorni non arrivano movimenti."))
            }
            guard giorni <= 7 else { return nil }
            return avviso("scadenza-" + c.sessionId, .daGuardare, giorni == 0 ? String(localized: "\(c.banca): il collegamento scade oggi. Rinnovalo.")
                          : giorni == 1 ? String(localized: "\(c.banca): il collegamento scade domani. Rinnovalo.") : String(localized: "\(c.banca): il collegamento scade tra \(giorni) giorni. Rinnovalo."))
        }
    }
}

#if DEBUG
extension Collegamento {
    /// Una sessione come la manda Enable Banking: uid, IBAN o numero, valuta, tipo, impronte.
    static func finta(_ id: String, _ conti: [(uid: String, numero: String?, valuta: String, tipo: String, impronte: [String])]) -> EnableBanking.Sessione {
        let j = conti.map { c in
            let numero = c.numero.map { $0.hasPrefix("IT") ? "{\"iban\":\"\($0)\"}" : "{\"other\":{\"identification\":\"\($0)\",\"scheme_name\":\"CPAN\"}}" } ?? "null"
            return "{\"uid\":\"\(c.uid)\",\"account_id\":\(numero),\"currency\":\"\(c.valuta)\",\"cash_account_type\":\"\(c.tipo)\",\"identification_hash\":\"\(c.impronte[0])\",\"identification_hashes\":[\(c.impronte.map { "\"\($0)\"" }.joined(separator: ","))]}"
        }
        return try! JSONDecoder().decode(EnableBanking.Sessione.self, from: Data("{\"session_id\":\"\(id)\",\"accounts\":[\(j.joined(separator: ","))],\"access\":null}".utf8))
    }

    static func autoverifica() async {
        func ritorno(_ q: String, storico: Bool = true) -> Ritorno { leggi(URL(string: "bilancio://callback?" + q)!, stato: "s", storico: storico) }
        precondition(ritorno("state=s&code=abc") == .codice("abc") && ritorno("state=altro&code=abc") == .nonValido && ritorno("code=abc") == .nonValido && ritorno("state=s") == .nonValido)
        // iOS ha chiuso l'app durante il login: il ritorno si riconosce dallo state rimasto scritto, uno qualunque no
        let tornato = URL(string: "bilancio://callback?state=s&code=abc")!
        login = "s"
        precondition(!perso(tornato), "lo aspetta la schermata")
        login = nil
        precondition(!perso(tornato), "già finito")
        UserDefaults.standard.set("s", forKey: chiaveLogin)
        precondition(perso(tornato) && !perso(URL(string: "bilancio://callback?state=altro&code=abc")!))
        login = nil
        precondition(ritorno("state=s&error=access_denied") == .annullato && ritorno("state=s&error=server_error") == .senzaStorico && ritorno("state=s&error=server_error", storico: false) == .rifiutato("server_error"))
        // un link fatto da altri: state ripetuto, quasi uguale, assente, lunghissimo
        precondition(["state=altro&state=s&code=abc", "state=S&code=abc", "state=s%20&code=abc", "state=&code=abc", "code=abc&stato=s", "state=" + String(repeating: "s", count: 200_000)].allSatisfy { ritorno($0) == .nonValido })
        precondition(leggi(URL(string: "bilancio://callback")!, stato: "", storico: true) == .nonValido && ritorno("code=abc&state=s&code=altro&state=altro") == .codice("abc"))
        func durataMassima(_ s: Int?) -> TimeInterval { durata(.init(name: "", country: "IT", logo: nil, maximum_consent_validity: s, beta: nil)) }
        precondition(durataMassima(7 * 86_400) == 604_200 && durataMassima(nil) == 180 * 86_400 - 600 && durataMassima(0) == durataMassima(nil))

        let b = BancoDiProva(), ctx = b.ctx, oggi = BancoDiProva.giorno(2027, 3, 1), poi = BancoDiProva.giorno(2027, 8, 28)
        let problemiVeri = Sincronizzazione.problemi
        defer { Sincronizzazione.problemi = problemiVeri }
        Sincronizzazione.problemi = [:]
        func conti() -> [Conto] { try! ctx.fetch(FetchDescriptor<Conto>(sortBy: [SortDescriptor(\.ordine)])).filter { $0.tipo != .contanti } }
        func connessioni() -> [ConnessioneBanca] { try! ctx.fetch(FetchDescriptor<ConnessioneBanca>()) }
        func collega(_ s: EnableBanking.Sessione, _ banca: String = "Banca Verde", rinnova: ConnessioneBanca? = nil, valute: [String: String] = [:]) -> (certa: Bool, chiuse: [String]) {
            let p = proponi(s, banca: banca, rinnovata: rinnova, conti: conti())
            return (p.certa, salva(s, banca: banca, paese: "IT", scadenza: poi, scelte: p.scelte, valute: valute, rinnovata: rinnova, in: ctx))
        }
        func di(_ uid: String) -> Conto? { conti().first { $0.ebAccountUid == uid } }

        // primo collegamento: nomi diversi per conti della stessa banca; un IBAN solo per euro e franchi; la valuta che manca la dice il saldo
        let primo = finta("s1", [("a1", "IT60X0542811101000000123456", "EUR", "CACC", ["ha"]), ("a2", "IT60X0542811101000000123456", "CHF", "CACC", ["ha"]), ("a3", nil, "XXX", "CARD", ["hc", "hc2"]),
                                 ("a4", "IT28W8000000292100645211151", "EUR", "SVGS", ["hd"])])
        precondition(!collega(primo, valute: ["a3": "USD"]).certa && conti().map(\.nome) == ["Banca Verde", "Banca Verde CHF", "Banca Verde – carta USD", "Banca Verde – deposito"], "\(conti().map(\.nome))")
        precondition(conti().map(\.valuta) == ["EUR", "CHF", "USD", "EUR"] && conti().map(\.tipo) == [.corrente, .corrente, .carta, .remunerato])

        // rinnovo: uid nuovi, ordine diverso, banca rinominata, impronta principale della carta cambiata: nessuna domanda e nessun doppione
        let euro = di("a1")!, franchi = di("a2")!, carta = di("a3")!, deposito = di("a4")!
        let secondo = finta("s2", [("b3", nil, "USD", "CARD", ["nuova", "hc2"]), ("b2", "IT60X0542811101000000123456", "CHF", "CACC", ["ha"]), ("b1", "IT60 X054 2811 1010 0000 0123 456", "EUR", "CACC", ["ha"]),
                                   ("b4", "IT28W8000000292100645211151", "EUR", "SVGS", ["hd"])])
        let rinnovo = collega(secondo, "Banca Verde Italia", rinnova: connessioni().first)
        precondition(rinnovo.certa && rinnovo.chiuse == ["s1"] && connessioni().map(\.sessionId) == ["s2"] && conti().count == 4)
        precondition(di("b1") === euro && di("b2") === franchi && di("b3") === carta && di("b4") === deposito && Set(carta.ebImpronte) == ["hc", "hc2", "nuova"])

        // un altro accesso alla stessa banca (conto cointestato): il primo resta com'è, e non gli si ruba nessun conto
        let cointestato = collega(finta("s3", [("c1", "IT11X0000000000000000000000", "EUR", "CACC", ["hz"])]))
        precondition(!cointestato.certa && cointestato.chiuse.isEmpty && connessioni().count == 2 && conti().count == 5 && di("b1") === euro && di("c1")!.nome == "Banca Verde 0000", "\(conti().map(\.nome))")
        // carta senza numero elencata prima del conto, impronte tutte nuove: si propone per genere, ma lo si chiede
        let incerta = proponi(finta("s4", [("d3", nil, "USD", "CARD", ["x"]), ("d1", nil, "EUR", "CACC", ["y"])]), banca: "Banca Verde", rinnovata: connessioni().first { $0.sessionId == "s2" }, conti: conti())
        precondition(!incerta.certa && incerta.scelte["d3"] == .conto(carta.persistentModelID) && incerta.scelte["d1"] == .conto(euro.persistentModelID))
        // un conto archiviato non torna; uno che la banca non dà più resta, scollegato
        deposito.archiviato = true
        deposito.saldoBanca = 50
        let terzo = finta("s5", [("e1", "IT60X0542811101000000123456", "EUR", "CACC", ["ha"]), ("e4", "IT28W8000000292100645211151", "EUR", "SVGS", ["hd"])])
        precondition(proponi(terzo, banca: "Banca Verde", rinnovata: nil, conti: conti()).scelte["e4"] == .nonImportare)
        precondition(collega(terzo, rinnova: connessioni().first { $0.sessionId == "s2" }).certa && di("e1") === euro && franchi.ebAccountUid == nil && deposito.ebAccountUid == nil && deposito.saldoIniziale == 50)

        // avvisi: senza chiave è fermo tutto; ciò che tocca all'utente si dice subito, una banca che non risponde dopo tre giorni
        precondition(avvisi(in: ctx, oggi: oggi, credenziali: false).map(\.id) == ["banca-chiave"] && avvisi(in: ctx, oggi: oggi, credenziali: true).isEmpty)
        let c = connessioni().first { $0.sessionId == "s5" }!
        func problema(_ codice: String, _ azione: EnableBanking.Azione, giorni: Int) {
            Sincronizzazione.problemi = [Sincronizzazione.chiave(c, "e1"): .init(codice: codice, azione: azione, dal: oggi.aggiungendo(giorni: -giorni), tentativi: 1, riprovaDopo: nil)]
        }
        problema("ASPSP_ERROR", .riprova, giorni: 2)
        precondition(avvisi(in: ctx, oggi: oggi, credenziali: true).isEmpty && Sincronizzazione.ultimoErrore(per: c) != nil)
        problema("ASPSP_ERROR", .riprova, giorni: 3)
        precondition(avvisi(in: ctx, oggi: oggi, credenziali: true).map(\.gravita) == [.problema])
        problema("ASPSP_PSU_ACTION_REQUIRED", .appBanca, giorni: 0)
        precondition(avvisi(in: ctx, oggi: oggi, credenziali: true).count == 1)
        Sincronizzazione.dimenticaProblemi(di: c)
        c.scadenza = oggi.aggiungendo(giorni: 7)
        precondition(avvisi(in: ctx, oggi: oggi, credenziali: true).map(\.gravita) == [.daGuardare] && avvisi(in: ctx, oggi: oggi.aggiungendo(giorni: -1), credenziali: true).isEmpty)
        precondition(avvisi(in: ctx, oggi: oggi.aggiungendo(giorni: 7), credenziali: true).map(\.id) == ["banca-scaduta-s5"])
        Conti.archivia(euro, in: ctx)
        precondition(avvisi(in: ctx, oggi: oggi.aggiungendo(giorni: 7), credenziali: true).isEmpty, "scadenza di una banca senza più conti")

        // un conto tenuto a mano con la lista scaricata dal sito, poi collegato: ciò che l'utente ne aveva eliminato non torna dalla banca
        let aMano = Conto(nome: "Banca Rossa", tipo: .corrente, istituto: "Banca Rossa")
        ctx.insert(aMano)
        Contabilita.elimina(b.arriva(BancoDiProva.giorno(2027, 2, 3), -709, "BONIFICO A LUIGI BIANCHI", aMano, origine: .estratto), in: ctx)
        _ = collega(finta("s9", [("r1", nil, "EUR", "CACC", ["hr"])]), "Banca Rossa")
        precondition(di("r1") === aMano && Eliminati.di(aMano).count == 1)
        print("Collegamento.autoverifica OK")
    }
}
#endif
