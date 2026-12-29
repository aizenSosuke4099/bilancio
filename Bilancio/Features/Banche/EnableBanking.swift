import Foundation
import Security

// Client minimo per l'API Enable Banking (PSD2, accesso ai conti).
// Documentazione: https://enablebanking.com/docs/api/reference/
// Autenticazione: JWT RS256 firmato con la chiave privata dell'applicazione (header kid = application id),
// iss "enablebanking.com", aud "api.enablebanking.com", durata massima 24 h (qui 1 h).

/// Un campo `Tollerante` che manca vale nil (senza questo la chiave sarebbe obbligatoria).
nonisolated extension KeyedDecodingContainer {
    func decode<T>(_ tipo: EnableBanking.Tollerante<T>.Type, forKey k: Key) throws -> EnableBanking.Tollerante<T> { try decodeIfPresent(tipo, forKey: k) ?? .init(wrappedValue: nil) }
}

enum EnableBanking {

    static let baseURL = URL(string: "https://api.enablebanking.com")!

    // MARK: Risposte dell'API (solo i campi che usiamo)

    nonisolated struct ASPSP: Decodable, Identifiable, Hashable {
        let name: String
        let country: String
        let logo: String?
        /// Durata massima del consenso, in secondi.
        let maximum_consent_validity: Int?
        let beta: Bool?
        var id: String { country + "/" + name }
    }

    nonisolated struct IdentificativoConto: Decodable, Hashable {
        let iban: String?
        let other: Altro?
        nonisolated struct Altro: Decodable, Hashable { let identification: String?; let scheme_name: String? }
    }

    nonisolated struct ContoEB: Decodable, Identifiable, Hashable {
        let uid: String?
        let account_id: IdentificativoConto?
        let name: String?
        let details: String?
        let product: String?
        let currency: String?
        let cash_account_type: String?
        /// Impronte dello stesso conto anche con un consenso nuovo (l'uid invece cambia). La principale può cambiare: si salvano tutte.
        let identification_hash: String?
        let identification_hashes: [String]?
        var id: String { uid ?? identification_hash ?? "" }
        var iban: String? { account_id?.iban ?? account_id?.other?.identification }
        var impronte: [String] { ([identification_hash].compactMap { $0 } + (identification_hashes ?? [])) }
        var valuta: String { EnableBanking.valuta(currency) ?? "EUR" }
        /// Nome leggibile: prodotto, dettagli, IBAN; il "nome" per ultimo perché alcune banche ci mettono l'intestatario.
        var descrizione: String {
            [product, details].compactMap { $0 }.first { !$0.isEmpty } ?? iban ?? name ?? String(localized: "Conto")
        }
        /// Una prepagata è una carta per la banca, ma tiene soldi propri: si comporta come un conto.
        var tipo: TipoConto {
            let parole = [product, details].compactMap { $0?.lowercased() }.joined(separator: " ")
            if ["prepagat", "ricaricabil", "postepay", "prepaid"].contains(where: parole.contains) { return .corrente }
            // il tipo dichiarato non è sempre giusto: niente IBAN e un numero mascherato dicono carta
            if cash_account_type == "CARD" || (account_id?.iban == nil && account_id?.other?.scheme_name == "CPAN") { return .carta }
            return cash_account_type == "SVGS" ? .remunerato : .corrente
        }
    }

    /// "XXX" vuol dire che la banca non sa la valuta (conti multivaluta): vale come assente.
    nonisolated static func valuta(_ v: String?) -> String? {
        guard let v = v?.trimmingCharacters(in: .whitespaces).uppercased(), v.count == 3, v != "XXX" else { return nil }
        return v
    }

    nonisolated struct Accesso: Decodable { let valid_until: String? }

    nonisolated struct Sessione: Decodable {
        let session_id: String
        let accounts: [ContoEB]
        let access: Accesso?
    }

    nonisolated struct Importo: Decodable {
        let currency: String?
        let valore: Double
        private enum CodingKeys: String, CodingKey { case currency, amount }

        /// `amount` è un testo col punto decimale. Se non è un numero la lettura fallisce: un importo a zero sarebbe un movimento perso in silenzio.
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            currency = try? c.decodeIfPresent(String.self, forKey: .currency)
            let letto = (try? c.decode(String.self, forKey: .amount)).flatMap(Double.init) ?? (try? c.decode(Double.self, forKey: .amount))
            guard let letto, abs(letto) < 1e12 else { throw DecodingError.dataCorruptedError(forKey: .amount, in: c, debugDescription: "importo") }
            valore = letto
        }
    }

    nonisolated struct Saldo: Decodable {
        let balance_amount: Importo
        let balance_type: String?
        let reference_date: String?
        let last_change_date_time: String?
        /// Momento a cui si riferisce, se la banca lo dice.
        var data: Date? { last_change_date_time.flatMap(EnableBanking.dataOra(da:)) ?? reference_date.flatMap(EnableBanking.giorno(da:)) }
    }

    /// Un campo secondario scritto in una forma imprevista vale come mancante: non deve far fallire tutta la pagina.
    @propertyWrapper nonisolated struct Tollerante<T: Decodable>: Decodable {
        var wrappedValue: T?
        init(wrappedValue: T?) { self.wrappedValue = wrappedValue }
        init(from d: Decoder) { wrappedValue = try? T(from: d) }
    }

    nonisolated struct Parte: Decodable {
        @Tollerante var name: String?
        @Tollerante var postal_address: Indirizzo?
        nonisolated struct Indirizzo: Decodable { @Tollerante var address_line: [String]? }
        /// Alcune banche lasciano vuoto il nome e lo scrivono nell'indirizzo.
        var nome: String? { [name, postal_address?.address_line?.joined(separator: " ")].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } }
    }
    nonisolated struct CodiceTransazione: Decodable {
        @Tollerante var description: String?
        @Tollerante var code: String?
        @Tollerante var sub_code: String?
    }

    nonisolated struct Transazione: Decodable {
        let transaction_amount: Importo
        @Tollerante var entry_reference: String?
        @Tollerante var creditor: Parte?
        @Tollerante var creditor_account: IdentificativoConto?
        @Tollerante var debtor: Parte?
        @Tollerante var debtor_account: IdentificativoConto?
        @Tollerante var credit_debit_indicator: String?
        @Tollerante var status: String?
        @Tollerante var booking_date: String?
        @Tollerante var value_date: String?
        @Tollerante var transaction_date: String?
        @Tollerante var remittance_information: [String]?
        @Tollerante var bank_transaction_code: CodiceTransazione?
        @Tollerante var merchant_category_code: String?
        @Tollerante var note: String?
        /// Il JSON della banca senza i campi vuoti: si salva con il movimento (`Movimento.datiBanca`).
        var originale = Data()
        private enum CodingKeys: String, CodingKey {
            case transaction_amount, entry_reference, creditor, creditor_account, debtor, debtor_account, credit_debit_indicator, status, booking_date, value_date,
                 transaction_date, remittance_information, bank_transaction_code, merchant_category_code, note
        }

        init(_ dati: Data) throws {
            self = try JSONDecoder().decode(Transazione.self, from: dati)
            originale = dati
        }

        var entra: Bool { credit_debit_indicator == "CRDT" || (credit_debit_indicator != "DBIT" && transaction_amount.valore > 0) }

        /// Importo con segno: DBIT → uscita (negativo), CRDT → entrata. Il segno scritto nell'importo non conta (qualche banca lo mette, le altre no).
        var importoConSegno: Double { (entra ? 1 : -1) * abs(transaction_amount.valore) }

        /// Testo per classificare: controparte + causale + codice operazione (senza ripetizioni).
        var descrizione: String {
            var parti: [String] = []
            for p in [controparte] + (remittance_information ?? []).map(Optional.some) + [note, bank_transaction_code?.description] {
                guard let t = p?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty,
                      !parti.contains(where: { $0.localizedCaseInsensitiveContains(t) }) else { continue }
                // "ESSELUNGA" + "PAGAMENTO POS ESSELUNGA MILANO" → solo il secondo
                if let i = parti.firstIndex(where: { t.localizedCaseInsensitiveContains($0) }) { parti[i] = t } else { parti.append(t) }
            }
            return parti.joined(separator: " ")
        }

        /// Chi riceve un'uscita o paga un'entrata. Mai l'altra parte: è l'intestatario.
        var controparte: String? { (entra ? debtor : creditor)?.nome }

        /// Codice ISO 20022 "PMNT-CCRD-POSD" (dominio, famiglia, sottofamiglia) o quello della banca ("W43-Pagamento Visa Debit"), se c'è.
        var codiceOperazione: String? {
            let parti = [bank_transaction_code?.code, bank_transaction_code?.sub_code].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return parti.isEmpty ? nil : parti.joined(separator: "-").uppercased()
        }

        /// Giorno in cui la banca l'ha registrata: insieme all'importo è ciò che non cambia da una lettura all'altra.
        var contabile: Date? { [booking_date, value_date, transaction_date].compactMap { $0 }.lazy.compactMap(EnableBanking.giorno(da:)).first }

        /// Il giorno in cui è successo, se la banca lo dà ed è credibile: la contabile può arrivare giorni dopo, a mese finito.
        var data: Date? { giornoAcquisto ?? primaDellaContabile(value_date.flatMap(EnableBanking.giorno(da:))) ?? contabile }

        /// Quando è stato fatto l'acquisto, detto dalla banca. Molte banche italiane lo scrivono solo nel testo dei pagamenti con carta
        /// ("Data operazione 04/12/2026", "del 04/12/2026 alle ore"). La valuta di solito è lo stesso giorno, ma non è una prova.
        var giornoAcquisto: Date? {
            let nelTesto = (remittance_information ?? []).joined(separator: " ").firstMatch(of: Self.dataCarta)
                .flatMap { m in formatoData(m.output.3.count == 4 ? "dd/MM/yyyy" : "dd/MM/yy").date(from: "\(m.output.1)/\(m.output.2)/\(m.output.3)") }
            return primaDellaContabile(transaction_date.flatMap(EnableBanking.giorno(da:))) ?? primaDellaContabile(nelTesto)
        }

        private func primaDellaContabile(_ d: Date?) -> Date? {
            guard let d, let contabile, (0...15).contains(contabile.timeIntervalSince(d) / 86_400) else { return nil }
            return d
        }

        /// Si prepara una volta sola: costa quanto leggere cento descrizioni.
        private nonisolated(unsafe) static let dataCarta = #/(?i)\b(?:pos|postamat\S*|gestori|nfc|mastercard|visa|maestro|carta|effettuato|pag\.|operazione|storno|preliev\w+|prelevament\w+)(?:\s+\S+){0,3}?\s+(\d{2})[\/.](\d{2})[\/.](\d{4}|\d{2})\b/#

        /// La valuta dell'importo, se non è quella del conto (può capitare sui conti con più valute).
        @MainActor func valutaEstera(su conto: Conto) -> String? {
            let v = EnableBanking.valuta(transaction_amount.currency)
            return v == conto.valuta ? nil : v
        }

        /// `su`: il conto su cui è arrivata. L'importo è sempre nella valuta del conto; di una valuta senza cambio è zero, perché 50 dollari
        /// non sono 50 euro.
        @MainActor func dati(su conto: Conto) -> DatiMovimento {
            // alcune banche scrivono al posto dell'IBAN della controparte quello del conto stesso: non dice nulla
            let iban = (entra ? debtor_account : creditor_account)?.iban.map(Classificatore.ibanPulito)
            let cambio = valutaEstera(su: conto).map { (Portafoglio.cambioNoto($0) ?? 0) / Portafoglio.cambio(conto.valuta) } ?? 1
            return DatiMovimento(descrizione: descrizione, importo: (importoConSegno * cambio).centesimi, controparte: controparte, mcc: merchant_category_code ?? DatiMovimento.mcc(in: descrizione),
                                 iban: iban == conto.iban.map(Classificatore.ibanPulito) ? nil : iban, codiceOperazione: codiceOperazione, data: contabile, originale: originale)
        }
    }

    /// Le transazioni di una pagina e la chiave della successiva. Una transazione senza importo leggibile fa fallire la pagina: meglio
    /// un errore visibile di un movimento perso.
    nonisolated static func pagina(_ dati: Data) throws -> (transazioni: [Transazione], prossima: String?) {
        guard let o = try JSONSerialization.jsonObject(with: dati) as? [String: Any], let lista = o["transactions"] as? [Any] else {
            throw Errore.api(codice: "RISPOSTA_ILLEGGIBILE", stato: 200, testo: "")
        }
        // fragmentsAllowed: un elemento che non è un oggetto diventa un errore di lettura. Senza, JSONSerialization chiuderebbe l'app, a ogni apertura
        let transazioni = try lista.map { try Transazione(JSONSerialization.data(withJSONObject: senzaVuoti($0) ?? [:], options: [.sortedKeys, .fragmentsAllowed])) }
        return (transazioni, (o["continuation_key"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Toglie null, testi ed elenchi vuoti: metà del JSON di una transazione, moltiplicata per anni di movimenti.
    nonisolated private static func senzaVuoti(_ v: Any) -> Any? {
        switch v {
        case is NSNull: return nil
        case let t as String: return t.isEmpty ? nil : t
        case let e as [Any]: let r = e.compactMap(senzaVuoti); return r.isEmpty ? nil : r
        case let d as [String: Any]: let r = d.compactMapValues(senzaVuoti); return r.isEmpty ? nil : r
        default: return v
        }
    }

    // MARK: Errori

    /// Cosa può fare l'app, o l'utente, davanti a un errore.
    enum Azione: String, Codable {
        /// La banca non risponde: si riprova da soli.
        case riprova
        /// Troppe letture: si riprova dopo qualche ora.
        case aspetta
        /// Il consenso non vale più.
        case ricollega
        /// La banca vuole qualcosa dall'utente nella sua app (questionario, conferma).
        case appBanca
        /// La banca non lascia leggere quel conto: si va avanti con gli altri.
        case salta
        /// Application ID, chiave o applicazione su Enable Banking da sistemare.
        case configura
        /// Non previsto: resta scritto il codice.
        case segnala
    }

    enum Errore: LocalizedError {
        case credenzialiMancanti
        case chiaveNonValida(String)
        /// `codice` è quello di Enable Banking ("EXPIRED_SESSION"): decide più del numero HTTP, che è lo stesso per cose diverse.
        case api(codice: String, stato: Int, testo: String)

        var codice: String {
            switch self {
            case .credenzialiMancanti, .chiaveNonValida: "CONFIGURAZIONE"
            case .api(let codice, let stato, _): codice.isEmpty ? "HTTP \(stato)" : codice
            }
        }

        var errorDescription: String? {
            switch self {
            case .credenzialiMancanti: String(localized: "Imposta Application ID e chiave privata di Enable Banking.")
            case .chiaveNonValida(let m): String(localized: "Chiave privata non valida: \(m)")
            case .api: EnableBanking.spiega(codice, EnableBanking.azione(per: self))
            }
        }
    }

    static func codice(_ e: Error) -> String { (e as? Errore)?.codice ?? (e is URLError ? "RETE" : "RISPOSTA_ILLEGGIBILE") }

    static func azione(per e: Error) -> Azione {
        guard let e = e as? Errore else { return e is URLError ? .riprova : .segnala }
        guard case .api(let codice, let stato, _) = e else { return .configura }
        switch codice {
        case "EXPIRED_SESSION", "REVOKED_SESSION", "CLOSED_SESSION", "SESSION_DOES_NOT_EXIST", "WRONG_SESSION_STATUS", "ACCOUNT_DOES_NOT_EXIST": return .ricollega
        case "ASPSP_PSU_ACTION_REQUIRED": return .appBanca
        case "ASPSP_ACCOUNT_NOT_ACCESSIBLE": return .salta
        case "ASPSP_RATE_LIMIT_EXCEEDED": return .aspetta
        case "UNAUTHORIZED_ACCESS", "AUTHORIZATION_NOT_PROVIDED", "ACCESS_DENIED", "NO_ACCOUNTS_ADDED", "REDIRECT_URI_NOT_ALLOWED", "UNAUTHORIZED_IP", "INVALID_HOST": return .configura
        case "ASPSP_ERROR", "ASPSP_TIMEOUT", "PSU_HEADER_NOT_PROVIDED", "PSU_HEADER_INVALID": return .riprova
        default: return stato == 429 ? .aspetta : (stato == 408 || stato >= 500 ? .riprova : (codice.isEmpty && stato == 401 ? .configura : .segnala))
        }
    }

    /// Una frase per l'utente: cosa succede e cosa fare.
    static func spiega(_ codice: String, _ azione: Azione) -> String {
        switch (codice, azione) {
        case ("RETE", _): String(localized: "Non riesco a collegarmi a internet. Riprovo da solo.")
        case ("NO_ACCOUNTS_ADDED", _): String(localized: "Prima questa banca va aggiunta nel tuo pannello di Enable Banking: lì tocca «Link accounts», scegli la banca e accedi. Poi torna qui e riprova.")
        case ("REDIRECT_URI_NOT_ALLOWED", _): String(localized: "Nell'applicazione su Enable Banking manca l'indirizzo di ritorno: aggiungi \(indirizzoRitorno)")
        case (_, .riprova): String(localized: "La banca non risponde. Riprovo da solo più tardi.")
        case (_, .aspetta): String(localized: "La banca ha ricevuto troppe richieste. Riprovo da solo tra qualche ora.")
        case (_, .ricollega): String(localized: "Il collegamento non vale più: rinnovalo.")
        case (_, .appBanca): String(localized: "La banca aspetta qualcosa da te: apri la sua app, completa ciò che chiede e torna qui.")
        case (_, .salta): String(localized: "La banca non lascia leggere questo conto. Gli altri funzionano.")
        case (_, .configura): String(localized: "Enable Banking non riconosce l'app: controlla Application ID e chiave.")
        case (_, .segnala): String(localized: "Errore non previsto (\(codice)).")
        }
    }

    /// Dove si aggiungono i conti che l'applicazione può leggere.
    static let pannello = URL(string: "https://enablebanking.com/cp/applications")!

    /// Pagina ponte https (Enable Banking non accetta altri schemi) che rimanda a bilancio://callback. Vedi docs/callback/index.html.
    static let indirizzoRitorno = "https://aizensosuke4099.github.io/bilancio/callback/"

    // MARK: Chiamate

    static func banche(paese: String = "IT") async throws -> [ASPSP] {
        nonisolated struct R: Decodable { let aspsps: [ASPSP] }
        let r: R = try await chiama("GET", "/aspsps", query: ["country": paese, "psu_type": "personal", "service": "AIS"])
        return r.aspsps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Avvia il consenso: restituisce l'URL della banca da aprire. `storico`: anche i movimenti più vecchi di 90 giorni; molte banche italiane
    /// per darli chiedono una seconda conferma, e qualcuna fa fallire il collegamento.
    static func avviaAutorizzazione(banca: ASPSP, validoFino: Date, storico: Bool, state: String) async throws -> URL {
        nonisolated struct R: Decodable { let url: String }
        let corpo: [String: Any] = [
            "access": ["valid_until": rfc3339(validoFino), "balances": true, "transactions": true, "transactions_extended_history": storico],
            "aspsp": ["name": banca.name, "country": banca.country],
            "state": state,
            "redirect_url": indirizzoRitorno,
            "psu_type": "personal",
            "language": "it",
        ]
        let r: R = try await chiama("POST", "/auth", corpo: corpo)
        guard let url = URL(string: r.url), url.scheme == "https" else { throw Errore.api(codice: "RISPOSTA_ILLEGGIBILE", stato: 200, testo: "") }
        return url
    }

    static func creaSessione(codice: String) async throws -> Sessione {
        try await chiama("POST", "/sessions", corpo: ["code": codice])
    }

    /// Il consenso vale ancora? Alcune banche rispondono con un errore generico anche quando è morto.
    static func sessioneValida(_ id: String) async throws -> Bool {
        nonisolated struct R: Decodable { let status: String }
        let r: R = try await chiama("GET", "/sessions/\(id)")
        return r.status == "AUTHORIZED"
    }

    static func eliminaSessione(_ id: String) async throws {
        nonisolated struct R: Decodable {}
        let _: R = try await chiama("DELETE", "/sessions/\(id)")
    }

    /// `presente`: l'utente sta usando l'app (non è un aggiornamento da solo), vedi `intestazioniPSU`.
    static func saldi(conto uid: String, presente: Bool) async throws -> [Saldo] {
        nonisolated struct R: Decodable { let balances: [Saldo] }
        let r: R = try await chiama("GET", "/accounts/\(uid)/balances", presente: presente)
        return r.balances
    }

    /// Saldo da mostrare: quello contabile, che torna con i movimenti. Il disponibile comprende fido e spese in attesa, quindi vale solo se
    /// non c'è altro; per una carta mai, perché è il plafond che resta. nil = la banca non dà un saldo che si possa usare.
    static func saldo(_ saldi: [Saldo], valuta: String, carta: Bool) -> (valore: Double, data: Date?)? {
        let ordine = [["ITBD", "CLBD"], ["XPCD"], ["OPBD", "PRCD"]] + (carta ? [] : [["ITAV", "CLAV"], ["OPAV", "FWAV", "VALU", "INFO", "OTHR"]])
        let miei = saldi.filter { (EnableBanking.valuta($0.balance_amount.currency) ?? valuta) == valuta }
        for tipi in ordine {
            let trovati = tipi.compactMap { t in miei.first { $0.balance_type == t } }
            guard let s = trovati.enumerated().max(by: { ($0.element.data ?? .distantPast, -$0.offset) < ($1.element.data ?? .distantPast, -$1.offset) })?.element else { continue }
            // il segno del debito di una carta cambia da banca a banca: una carta di credito non ha soldi propri
            return (carta ? -abs(s.balance_amount.valore) : s.balance_amount.valore, s.data)
        }
        return nil
    }

    /// Pausa tra una chiamata e l'altra: qualche banca blocca le raffiche.
    static var pausa = Duration.milliseconds(250)

    /// Tutte le transazioni di un periodo, una pagina dopo l'altra. Se una pagina fallisce fallisce tutto: chi confronta e registra deve
    /// avere la lettura intera. `storico`: dalla più vecchia che la banca concede; va chiesto subito dopo il consenso, perché dopo circa
    /// un'ora molte banche danno solo gli ultimi 90 giorni.
    static func transazioni(conto uid: String, dal: Date, al: Date? = nil, storico: Bool = false, presente: Bool, lette: (Int) -> Void = { _ in }) async throws -> [Transazione] {
        var tutte: [Transazione] = [], chiave: String?
        var pagine: Set<[Impronta]> = [], chiavi: Set<String> = []
        var fatte = 0
        repeat {
            var q = ["date_from": giornoISO(dal)]
            if let al { q["date_to"] = giornoISO(al) }
            if storico { q["strategy"] = "longest" }
            if let chiave { q["continuation_key"] = chiave }
            let p = try pagina(try await dati("GET", "/accounts/\(uid)/transactions", query: q, presente: presente))
            // qualche banca rimanda all'infinito la stessa pagina con la stessa chiave
            let paginaVista = !pagine.insert(p.transazioni.map(Impronta.init)).inserted
            let chiaveVista = p.prossima.map { !chiavi.insert($0).inserted } ?? false
            if paginaVista && chiaveVista { break }
            tutte += p.transazioni
            lette(tutte.count)
            chiave = p.prossima
            fatte += 1
            // mai fermarsi in silenzio a metà: mancherebbero movimenti senza che nessuno lo sappia
            guard fatte < 2_000 else { throw Errore.api(codice: "PAGINE_SENZA_FINE", stato: 200, testo: "") }
            if chiave != nil { try await Task.sleep(for: pausa) }
        } while chiave != nil

        // qualche carta dà al massimo 100 movimenti e non lo dice: si rilegge il periodo diviso a metà, finché ogni parte ci sta
        let inizio = max(dal, Date().aggiungendo(mesi: -24)), fine = al ?? Date()
        guard chiavi.isEmpty, tutte.count == 100, Abbinamento.giorni(da: inizio, a: fine) >= 1 else { return tutte }
        let meta = inizio.aggiungendo(giorni: Abbinamento.giorni(da: inizio, a: fine) / 2)
        var divise: [Transazione] = []
        for (da, a) in [(inizio, meta), (meta.aggiungendo(giorni: 1), fine)] {
            try await Task.sleep(for: pausa)
            do { divise += try await transazioni(conto: uid, dal: da, al: a, presente: presente) }
            catch let e as Errore where e.codice == "WRONG_TRANSACTIONS_PERIOD" { continue }   // più indietro di quanto la banca conceda
        }
        return divise.count > tutte.count ? divise : tutte
    }

    // MARK: HTTP

    /// Intestazioni PSU: dicono alla banca che l'utente sta usando l'app, così non vale il limite di circa 4 letture al giorno. O tutte o
    /// nessuna: IP e nome dell'app sono le uniche che le banche pretendono.
    private static func intestazioniPSU() async -> [String: String] {
        guard let ip = await ipPubblico() else { return [:] }
        let versione = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        return ["Psu-Ip-Address": ip, "Psu-User-Agent": "Bilancio/\(versione) (iOS \(ProcessInfo.processInfo.operatingSystemVersionString))"]
    }

    /// Resta solo in memoria, per qualche minuto: non si scrive da nessuna parte. nil dentro = l'ultima richiesta non è riuscita.
    private static var ipLetto: (ip: String?, alle: Date)?

    /// IPv4 con cui il telefono esce su internet: l'indirizzo del Wi-Fi è privato e diverse banche lo rifiutano. L'indirizzo numerico
    /// del servizio obbliga a usare IPv4 (qualche banca non accetta IPv6).
    private static func ipPubblico() async -> String? {
        if let l = ipLetto, Date().timeIntervalSince(l.alle) < 300 { return l.ip }
        let r = URLRequest(url: URL(string: "https://1.1.1.1/cdn-cgi/trace")!, timeoutInterval: 5)
        let ip = (try? await URLSession.senzaTracce.data(for: r)).flatMap { ipv4(nella: String(decoding: $0.0, as: UTF8.self)) }
        ipLetto = (ip, Date())
        return ip
    }

    /// "ip=203.0.113.7" nella risposta, se è davvero un IPv4.
    static func ipv4(nella traccia: String) -> String? {
        guard let riga = traccia.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("ip=") }) else { return nil }
        let ip = String(riga.dropFirst(3)), parti = ip.split(separator: ".", omittingEmptySubsequences: false)
        return parti.count == 4 && parti.allSatisfy { UInt8($0) != nil } ? ip : nil
    }

    private static func chiama<T: Decodable>(_ metodo: String, _ percorso: String, query: [String: String] = [:], corpo: [String: Any]? = nil,
                                             presente: Bool = false) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await dati(metodo, percorso, query: query, corpo: corpo, presente: presente))
    }

    private static func dati(_ metodo: String, _ percorso: String, query: [String: String] = [:], corpo: [String: Any]? = nil, presente: Bool = false) async throws -> Data {
        let psu = presente ? await intestazioniPSU() : [:]
        do { return try await invia(metodo, percorso, query: query, corpo: corpo, intestazioni: psu) } catch let e as Errore {
            switch e.codice {
            case "PSU_HEADER_INVALID" where !psu.isEmpty: return try await invia(metodo, percorso, query: query, corpo: corpo, intestazioni: [:])
            case "PSU_HEADER_NOT_PROVIDED" where psu.isEmpty:   // questa banca le pretende sempre
                let servono = await intestazioniPSU()
                guard !servono.isEmpty else { throw e }
                return try await invia(metodo, percorso, query: query, corpo: corpo, intestazioni: servono)
            default: throw e
            }
        }
    }

    #if DEBUG
    /// Per le prove: risponde al posto di Enable Banking (percorso, parametri → stato HTTP, JSON).
    static var finta: ((String, [String: String]) -> (Int, String))?
    #endif

    private static func invia(_ metodo: String, _ percorso: String, query: [String: String], corpo: [String: Any]?, intestazioni: [String: String]) async throws -> Data {
        #if DEBUG
        if let finta {
            let (stato, testo) = finta(percorso, query)
            return try controlla(Data(testo.utf8), stato: stato)
        }
        #endif
        guard let appId = CredenzialiEnableBanking.applicationId, let pem = CredenzialiEnableBanking.chiavePrivata else { throw Errore.credenzialiMancanti }
        var comp = URLComponents(url: baseURL.appending(path: percorso), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comp.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var req = URLRequest(url: comp.url!, timeoutInterval: 60)
        req.httpMethod = metodo
        req.setValue("Bearer " + (try jwt(applicationId: appId, chiavePEM: pem)), forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in intestazioni { req.setValue(v, forHTTPHeaderField: k) }
        if let corpo {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: corpo)
        }
        let (dati, risposta) = try await URLSession.senzaTracce.data(for: req)
        return try controlla(dati, stato: (risposta as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func controlla(_ dati: Data, stato: Int) throws -> Data {
        guard !(200..<300).contains(stato) else { return dati }
        nonisolated struct R: Decodable { let message: String?; let error: String? }
        let e = try? JSONDecoder().decode(R.self, from: dati)
        throw Errore.api(codice: e?.error ?? "", stato: stato, testo: e?.message ?? "")
    }

    // MARK: JWT RS256

    /// JWT per l'header Authorization. `ora` è parametrico per il self-check.
    static func jwt(applicationId: String, chiavePEM: String, ora: Date = Date()) throws -> String {
        let iat = Int(ora.timeIntervalSince1970)
        let header: [String: Any] = ["typ": "JWT", "alg": "RS256", "kid": applicationId]
        let payload: [String: Any] = ["iss": "enablebanking.com", "aud": "api.enablebanking.com", "iat": iat, "exp": iat + 3600]
        let h = base64URL(try JSONSerialization.data(withJSONObject: header, options: .sortedKeys))
        let p = base64URL(try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys))
        let daFirmare = Data((h + "." + p).utf8)
        let chiave = try chiaveRSA(pem: chiavePEM)
        var errore: Unmanaged<CFError>?
        guard let firma = SecKeyCreateSignature(chiave, .rsaSignatureMessagePKCS1v15SHA256, daFirmare as CFData, &errore) as Data? else {
            throw Errore.chiaveNonValida(errore?.takeRetainedValue().localizedDescription ?? String(localized: "firma non riuscita"))
        }
        return h + "." + p + "." + base64URL(firma)
    }

    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Chiave privata RSA da PEM, PKCS#1 ("BEGIN RSA PRIVATE KEY") o PKCS#8 ("BEGIN PRIVATE KEY").
    /// Security vuole PKCS#1: da un PKCS#8 si estrae l'OCTET STRING interno.
    static func chiaveRSA(pem: String) throws -> SecKey {
        if pem.contains("ENCRYPTED") { throw Errore.chiaveNonValida(String(localized: "la chiave è protetta da password: esportala senza password")) }
        let b64 = pem.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
        guard var der = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !der.isEmpty else {
            throw Errore.chiaveNonValida(String(localized: "formato PEM non riconosciuto"))
        }
        if let interna = pkcs1DaPKCS8(der) { der = interna }
        let attributi: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        var errore: Unmanaged<CFError>?
        guard let chiave = SecKeyCreateWithData(der as CFData, attributi as CFDictionary, &errore) else {
            throw Errore.chiaveNonValida(errore?.takeRetainedValue().localizedDescription ?? String(localized: "chiave RSA non leggibile"))
        }
        return chiave
    }

    /// PKCS#8 = SEQUENCE { INTEGER versione, SEQUENCE algoritmo, OCTET STRING pkcs1 }.
    /// In un PKCS#1 il secondo elemento è un INTEGER (modulo): in quel caso restituisce nil.
    private static func pkcs1DaPKCS8(_ der: Data) -> Data? {
        let b = [UInt8](der)
        var i = 0
        func elemento() -> (tag: UInt8, inizio: Int, fine: Int)? {
            guard i + 2 <= b.count else { return nil }
            let tag = b[i]
            var lunghezza = Int(b[i + 1])
            var pos = i + 2
            if lunghezza & 0x80 != 0 {
                let n = lunghezza & 0x7F
                guard n > 0, n <= 4, pos + n <= b.count else { return nil }
                lunghezza = b[pos..<pos + n].reduce(0) { $0 << 8 | Int($1) }
                pos += n
            }
            guard pos + lunghezza <= b.count else { return nil }
            return (tag, pos, pos + lunghezza)
        }
        guard let seq = elemento(), seq.tag == 0x30 else { return nil }
        i = seq.inizio
        guard let versione = elemento(), versione.tag == 0x02 else { return nil }
        i = versione.fine
        guard let algoritmo = elemento(), algoritmo.tag == 0x30 else { return nil }
        i = algoritmo.fine
        guard let ottetti = elemento(), ottetti.tag == 0x04 else { return nil }
        return Data(b[ottetti.inizio..<ottetti.fine])
    }

    // MARK: Date

    /// "2027-05-13T10:00:00+00:00" (RFC 3339 con offset, come chiede /auth).
    nonisolated static func rfc3339(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'+00:00'"
        return f.string(from: d)
    }

    /// Legge date-time ISO 8601 anche con microsecondi ("…T10:00:00.123456+00:00").
    nonisolated static func dataOra(da s: String) -> Date? {
        let senzaFrazione = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: senzaFrazione)
    }

    /// "2026-11-03" → mezzanotte locale di quel giorno.
    nonisolated static func giorno(da s: String) -> Date? {
        let n = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard n.count == 3, (1900...2200).contains(n[0]), (1...12).contains(n[1]), (1...31).contains(n[2]) else { return nil }
        return calendario.date(from: DateComponents(year: n[0], month: n[1], day: n[2]))
    }

    nonisolated static func giornoISO(_ d: Date) -> String { formatoData("yyyy-MM-dd").string(from: d) }
}

// MARK: - Credenziali nel Portachiavi

/// Application ID e chiave privata, solo nel Portachiavi (vedi `Portachiavi`): mai in UserDefaults, mai in un backup.
enum CredenzialiEnableBanking {
    private static let servizio = "bilancio.enablebanking"

    static var applicationId: String? {
        get { leggi("applicationId") }
        set { scrivi("applicationId", newValue) }
    }

    static var chiavePrivata: String? {
        get { leggi("chiavePrivata") }
        set { scrivi("chiavePrivata", newValue) }
    }

    static var complete: Bool { !(applicationId ?? "").isEmpty && chiavePrivata != nil }

    /// Con la chiave già nel Portachiavi, una copia .pem lasciata nella cartella dell'app (che finisce nei backup del telefono) è solo un
    /// rischio: si cancella. Senza no: potrebbe essere l'unica.
    static func eliminaCopieChiave(in cartella: URL = .documentsDirectory, conChiave: Bool = chiavePrivata != nil) {
        guard conChiave else { return }
        for f in (try? FileManager.default.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension.lowercased() == "pem" {
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// Quelle salvate dalle versioni precedenti finivano nei backup del telefono: riscriverle sul posto le porta alla classe più severa.
    static func restringiAccesso() {
        for nome in ["applicationId", "chiavePrivata"] { if let valore = leggi(nome) { scrivi(nome, valore) } }
    }

    private static func leggi(_ nome: String) -> String? {
        guard let dati = try? Portachiavi.leggi(servizio, nome) else { return nil }
        return String(data: dati, encoding: .utf8)
    }

    private static func scrivi(_ nome: String, _ valore: String?) {
        try? Portachiavi.scrivi(valore.flatMap { $0.isEmpty ? nil : Data($0.utf8) }, servizio, nome)
    }
}

// MARK: - Self-check della firma JWT
// Genera chiavi RSA di prova con openssl (PKCS#1 e PKCS#8), firma un JWT e verifica la firma con SecKeyVerifySignature.
#if DEBUG && os(macOS)
enum VerificaJWT {
    static func shell(_ comando: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", comando]
        let pipe = Pipe()
        p.standardOutput = pipe
        try! p.run()
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!
    }

    static func autoverifica() throws {
        let cartella = FileManager.default.temporaryDirectory.appending(path: "verifica_jwt_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        let pkcs1 = cartella.appending(path: "k1.pem").path
        _ = shell("openssl genrsa -traditional -out '\(pkcs1)' 2048 2>/dev/null || openssl genrsa -out '\(pkcs1)' 2048 2>/dev/null")
        let pemPKCS1 = shell("cat '\(pkcs1)'")
        let pemPKCS8 = shell("openssl pkcs8 -topk8 -nocrypt -in '\(pkcs1)'")
        assert(pemPKCS1.contains("BEGIN RSA PRIVATE KEY"), "attesa chiave PKCS#1")
        assert(pemPKCS8.contains("BEGIN PRIVATE KEY"), "attesa chiave PKCS#8")

        let ora = Date(timeIntervalSince1970: 1_800_000_000)
        for pem in [pemPKCS1, pemPKCS8] {
            let token = try EnableBanking.jwt(applicationId: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", chiavePEM: pem, ora: ora)
            let parti = token.split(separator: ".").map(String.init)
            precondition(parti.count == 3)
            func decodifica(_ s: String) -> Data {
                var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while b.count % 4 != 0 { b += "=" }
                return Data(base64Encoded: b)!
            }
            let header = try JSONSerialization.jsonObject(with: decodifica(parti[0])) as! [String: Any]
            let payload = try JSONSerialization.jsonObject(with: decodifica(parti[1])) as! [String: Any]
            precondition(header["alg"] as? String == "RS256" && header["typ"] as? String == "JWT")
            precondition(header["kid"] as? String == "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
            precondition(payload["iss"] as? String == "enablebanking.com" && payload["aud"] as? String == "api.enablebanking.com")
            precondition(payload["iat"] as? Int == 1_800_000_000 && payload["exp"] as? Int == 1_800_003_600)
            let pubblica = SecKeyCopyPublicKey(try EnableBanking.chiaveRSA(pem: pem))!
            var errore: Unmanaged<CFError>?
            let ok = SecKeyVerifySignature(pubblica, .rsaSignatureMessagePKCS1v15SHA256,
                                           Data((parti[0] + "." + parti[1]).utf8) as CFData, decodifica(parti[2]) as CFData, &errore)
            precondition(ok, "firma non valida")
            // verifica anche con openssl, indipendente da Security
            let base = cartella.appending(path: UUID().uuidString).path
            try Data((parti[0] + "." + parti[1]).utf8).write(to: URL(fileURLWithPath: base + ".txt"))
            try decodifica(parti[2]).write(to: URL(fileURLWithPath: base + ".sig"))
            let esito = shell("openssl rsa -in '\(pkcs1)' -pubout -out '\(base).pub' 2>/dev/null; openssl dgst -sha256 -verify '\(base).pub' -signature '\(base).sig' '\(base).txt'")
            precondition(esito.contains("Verified OK"), "openssl: \(esito)")
        }
        // una chiave cifrata va rifiutata con un messaggio chiaro
        do { _ = try EnableBanking.chiaveRSA(pem: "-----BEGIN ENCRYPTED PRIVATE KEY-----\nAAAA\n-----END ENCRYPTED PRIVATE KEY-----"); preconditionFailure() } catch {}
        precondition(EnableBanking.rfc3339(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00+00:00")
        precondition(EnableBanking.dataOra(da: "2027-05-13T10:00:00.123456+00:00") == Date(timeIntervalSince1970: 1_810_202_400))
        try? FileManager.default.removeItem(at: cartella)
        print("JWT OK: PKCS#1 e PKCS#8 firmano, la firma è verificata da Security e da openssl")
    }
}
#endif

#if DEBUG
extension EnableBanking {
    /// Lettura delle risposte: i formati veri delle banche italiane, con dati inventati.
    static func autoverifica() async throws {
        let conto = Conto(nome: "Conto", tipo: .corrente)
        conto.iban = "IT60 X054 2811 1010 0000 0123 456"
        func leggi(_ json: String) throws -> Transazione { try pagina(Data("{\"transactions\":[\(json)]}".utf8)).transazioni[0] }
        // carta: nome solo nella causale, tipo dell'operazione nel codice, giorno dell'acquisto nel testo
        let carta = try leggi(#"{"entry_reference":"f1","transaction_amount":{"currency":"EUR","amount":"23.40"},"creditor":null,"credit_debit_indicator":"DBIT","status":"BOOK","booking_date":"2026-12-06","bank_transaction_code":{"description":null,"code":"W43-Pagamento Visa Debit"},"remittance_information":["ESSELUNGA MILANO IT Carta N. ***** 123 Data operazione 04/12/2026"]}"#)
        precondition(carta.importoConSegno == -23.4 && carta.data == giorno(da: "2026-12-04") && carta.contabile == giorno(da: "2026-12-06") && carta.codiceOperazione == "W43-PAGAMENTO VISA DEBIT")
        precondition(!String(decoding: carta.originale, as: UTF8.self).contains("null"))
        // la banca mette nel campo della controparte l'IBAN del conto stesso: non deve sembrare un giroconto
        let proprio = try leggi(#"{"transaction_amount":{"currency":"EUR","amount":"18.20"},"creditor_account":{"iban":"IT60X0542811101000000123456"},"credit_debit_indicator":"DBIT","status":"BOOK","booking_date":"2026-12-04","remittance_information":["Operazione Mastercard del 03/12/2026 alle ore 12:30 con Carta *4321 presso BAR DEL CORSO - Transazione C-less"]}"#)
        precondition(proprio.dati(su: conto).iban == nil && proprio.data == giorno(da: "2026-12-03"))
        // solo la data di valuta: è quando è successo, ma non prova il giorno dell'acquisto. Una valuta successiva non conta
        let valuta = try leggi(#"{"transaction_amount":{"currency":"CHF","amount":"7.50"},"credit_debit_indicator":"DBIT","booking_date":"2027-04-01","value_date":"2027-03-30"}"#)
        precondition(valuta.data == giorno(da: "2027-03-30") && valuta.giornoAcquisto == nil && valuta.contabile == giorno(da: "2027-04-01") && carta.giornoAcquisto == carta.data)
        // nome nell'indirizzo; l'intestatario non è mai la controparte; campi secondari in forme impreviste; importo col segno
        let indirizzo = try leggi(#"{"transaction_amount":{"currency":"USD","amount":"30.00"},"creditor":{"name":null,"postal_address":{"address_line":["ACME STORE MILANO"]}},"credit_debit_indicator":"DBIT","booking_date":"2026-12-05","merchant_category_code":5411}"#)
        precondition(indirizzo.controparte == "ACME STORE MILANO" && indirizzo.valutaEstera(su: conto) == "USD" && indirizzo.merchant_category_code == nil)
        let solo = try leggi(#"{"transaction_amount":{"currency":"XXX","amount":"-70.000000"},"creditor":"?","debtor":{"name":"MARIO ROSSI"},"credit_debit_indicator":"DBIT","booking_date":"2026-12-05","remittance_information":null}"#)
        precondition(solo.controparte == nil && solo.importoConSegno == -70 && solo.valutaEstera(su: conto) == nil && solo.dati(su: conto).importo == -70)
        // il periodo di una bolletta non è il giorno dell'acquisto
        let bolletta = try leggi(#"{"transaction_amount":{"currency":"EUR","amount":"65"},"credit_debit_indicator":"DBIT","booking_date":"2026-12-10","remittance_information":["Estratto conto al 30/11/2026 Carta di credito"]}"#)
        precondition(bolletta.data == giorno(da: "2026-12-10"))
        // un importo illeggibile è un errore, non un movimento perso
        for rotta in [#"{"transaction_amount":{"currency":"EUR","amount":"dodici"},"booking_date":"2026-12-05"}"#, #""testo""#, "5", "true", "null", "[1]"] {
            do { _ = try leggi(rotta); preconditionFailure("accettata: \(rotta)") } catch is DecodingError {}
        }

        // saldi: contabile prima del disponibile, il più recente; mai il plafond di una carta né un'altra valuta
        func saldi(_ s: [(String, String, String, String?)]) -> [Saldo] {
            s.map { t, v, valuta, d in try! JSONDecoder().decode(Saldo.self, from: Data("{\"balance_type\":\"\(t)\",\"balance_amount\":{\"currency\":\"\(valuta)\",\"amount\":\"\(v)\"}\(d.map { ",\"reference_date\":\"\($0)\"" } ?? "")}".utf8)) }
        }
        precondition(saldo(saldi([("ITAV", "2000", "EUR", nil), ("ITBD", "500", "EUR", nil)]), valuta: "EUR", carta: false)?.valore == 500)
        precondition(saldo(saldi([("CLBD", "700", "EUR", "2026-12-04"), ("ITBD", "650", "EUR", "2026-12-05"), ("ITBD", "9", "USD", "2026-12-06")]), valuta: "EUR", carta: false)?.valore == 650)
        precondition(saldo(saldi([("ITAV", "2500", "EUR", nil)]), valuta: "EUR", carta: true) == nil && saldo(saldi([("ITAV", "2500", "XXX", nil)]), valuta: "EUR", carta: false)?.valore == 2_500)
        precondition(saldo(saldi([("CLBD", "310", "EUR", nil)]), valuta: "EUR", carta: true)?.valore == -310)

        precondition(ipv4(nella: "fl=1\nip=203.0.113.7\nts=1") == "203.0.113.7" && ipv4(nella: "ip=2001:db8::1") == nil && ipv4(nella: "ip=1.2.3.400") == nil)
        precondition(azione(per: Errore.api(codice: "EXPIRED_SESSION", stato: 401, testo: "")) == .ricollega && azione(per: Errore.api(codice: "UNAUTHORIZED_ACCESS", stato: 401, testo: "")) == .configura
                     && azione(per: Errore.api(codice: "", stato: 504, testo: "")) == .riprova && azione(per: URLError(.timedOut)) == .riprova && azione(per: Errore.credenzialiMancanti) == .configura)

        // pagine: la stessa pagina con la stessa chiave non si ripete all'infinito
        let prima = pausa
        pausa = .zero
        defer { pausa = prima; finta = nil }
        func t(_ g: String, _ n: Int) -> String { #"{"transaction_amount":{"currency":"EUR","amount":"\#(n)"},"credit_debit_indicator":"DBIT","status":"BOOK","booking_date":"\#(g)"}"# }
        let cento = (1...100).map { t("2026-12-02", $0) }.joined(separator: ",")
        finta = { _, _ in (200, "{\"transactions\":[\(cento)],\"continuation_key\":\"sempre la stessa\"}") }
        let ripetute = try await transazioni(conto: "u", dal: Date().aggiungendo(giorni: -30), presente: false)
        precondition(ripetute.count == 100, "pagina ripetuta: \(ripetute.count)")
        // una carta che ne dà al massimo 100 senza dirlo: 250 movimenti in 50 giorni si leggono tutti
        let inizio = calendario.startOfDay(for: Date()).aggiungendo(giorni: -49)
        let tutti = (0..<250).map { (g: inizio.aggiungendo(giorni: $0 / 5), n: $0 + 1) }
        finta = { _, q in
            let da = q["date_from"].flatMap(giorno(da:))!, a = q["date_to"].flatMap(giorno(da:)) ?? .distantFuture
            return (200, "{\"transactions\":[\(tutti.filter { $0.g >= da && $0.g <= a }.suffix(100).map { t(giornoISO($0.g), $0.n) }.joined(separator: ","))]}")
        }
        let tagliate = try await transazioni(conto: "u", dal: inizio, presente: false)
        precondition(Set(tagliate.map(\.importoConSegno)).count == 250 && tagliate.count == 250, "taglio a 100: \(tagliate.count)")
        print("EnableBanking.autoverifica OK")
    }
}
#endif
