import Foundation

/// La notifica di una carta: quanto, in che valuta, dove. nil se non dice di un pagamento già fatto (un codice, una richiesta da
/// autorizzare, un rifiuto, un bonifico, un riepilogo del mese). Nel dubbio nil: quel pagamento arriva comunque con l'estratto, uno
/// inventato no.
struct LetturaNotifica: Equatable {
    /// Positivo per un acquisto, negativo per un rimborso.
    let importo: Double
    let valuta: String
    /// "" se non si capisce.
    let esercente: String

    init?(_ notifica: String) {
        // spazi speciali e caratteri invisibili fuori, le righe restano: titolo, sottotitolo, corpo
        let testo = String(String.UnicodeScalarView(notifica.unicodeScalars.prefix(1_000).map { c in
            c == "\n" ? c : c.properties.isWhitespace || CharacterSet.controlCharacters.contains(c) ? " " : c
        })).split(separator: "\n").map { $0.split(separator: " ").joined(separator: " ") }.filter { !$0.isEmpty }.joined(separator: "\n")
        let parole = Classificatore.normalizza(testo)
        let rimborso = Classificatore.contiene(parole, Self.rimborsi)
        guard rimborso || Classificatore.contiene(parole, Self.pagamenti), !Classificatore.contiene(parole, Self.nonFatti), !parole.contains(Self.periodo),
              rimborso || !Classificatore.contiene(parole, Self.altriMovimenti) else { return nil }

        let importi = Self.unImporto.matches(in: testo, range: NSRange(testo.startIndex..., in: testo)).compactMap { m -> (dove: Range<String.Index>, valore: Double, valuta: String)? in
            func pezzo(_ i: Int) -> Substring? { Range(m.range(at: i), in: testo).map { testo[$0] } }
            guard let dove = Range(m.range, in: testo), let valuta = Self.valuta(pezzo(1)) ?? Self.valuta(pezzo(3)), let v = pezzo(2).flatMap(Self.numero), v > 0, v < 1_000_000 else { return nil }
            return (dove, v, valuta)
        }
        let suoi = importi.filter { !Self.èUnAltraCifra(testo, $0.dove) }
        // "9,50 CHF (10,12 €)": vale quello in euro, che è ciò che scriverà l'estratto
        guard let primo = suoi.first(where: { $0.valuta == "EUR" }) ?? suoi.first else { return nil }
        importo = rimborso ? -primo.valore : primo.valore
        valuta = primo.valuta
        // al posto di ogni importo un segno solo, così le frasi attorno si riconoscono
        esercente = Self.negozio(importi.reversed().reduce(into: testo) { $0.replaceSubrange($1.dove, with: "¤") })
    }

    /// Wallet avvisa senza verbi: il negozio nel titolo, l'importo sotto. Avvisano da lì anche biglietti e carte fedeltà («10,00 € di sconto»), quindi vale solo
    /// questa forma esatta: due righe, e la seconda è una cifra e nient'altro.
    init?(wallet testo: String) {
        let righe = testo.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard righe.count == 2, Self.cifra(righe[0]) == nil, let c = Self.cifra(righe[1]), c.valuta != nil,
              Self.unImporto.firstMatch(in: righe[1], range: NSRange(righe[1].startIndex..., in: righe[1]))?.range.length == righe[1].utf16.count else { return nil }
        self.init("Pagamento di \(righe[1]) presso \(righe[0])")
    }

    /// Un importo scritto da solo, come lo passa Wallet: «12,50 €», «CHF 9.50», «12.5».
    static func cifra(_ testo: String) -> (importo: Double, valuta: String?)? {
        let t = String(testo.prefix(60).map { $0.isWhitespace ? " " : $0 })
        guard let m = unImporto.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        func pezzo(_ i: Int) -> Substring? { Range(m.range(at: i), in: t).map { t[$0] } }
        guard let v = pezzo(2).flatMap(numero), v > 0, v < 1_000_000 else { return nil }
        return (t.contains(where: "-−".contains) ? -v : v, valuta(pezzo(1)) ?? valuta(pezzo(3)))
    }

    // MARK: Che cosa dice

    private static let pagamenti = ["speso", "pagato", "pagati", "pagamento", "acquisto", "acquistato", "addebito", "addebitato", "addebitati", "addebitata", "transazione", "spesa", "operazione", "utilizzata",
                                    "spent", "paid", "payment", "purchase", "purchased", "charged", "charge", "transaction", "debited"]
    private static let rimborsi = ["rimborso", "rimborsato", "rimborsati", "rimborsata", "riaccredito", "riaccreditato", "riaccreditati", "storno", "stornato", "stornata", "refund", "refunded", "reversal", "reversed"]
    /// Rifiutati, ancora da autorizzare, futuri; e le cifre di un periodo intero.
    private static let nonFatti = [
        "rifiutato", "rifiutata", "negato", "negata", "respinto", "respinta", "non autorizzato", "non autorizzata", "non riuscito", "non riuscita", "non e riuscito", "non e riuscita", "non e andato", "non e andata",
        "non completato", "non completata", "non e stato", "non e stata", "fallito", "fallita", "annullato", "annullata", "bloccato", "bloccata", "insufficiente", "insufficienti",
        "autorizza", "approva", "conferma il", "conferma l", "conferma la", "confermi", "per confermare", "per autorizzare", "per approvare", "da autorizzare", "da confermare", "in attesa di", "richiesta di", "richiede",
        "otp", "il codice", "tuo codice", "codice di", "codice per", "password", "non condividere", "non comunicare",
        "sara addebitato", "sara addebitata", "verra addebitato", "verra addebitata", "prossimo addebito", "prossimo pagamento", "prossima rata", "scade", "scadra", "scadenza", "in scadenza", "promemoria", "ricordati", "previsto", "programmato",
        "questo mese", "questa settimana", "nel mese", "finora", "in totale", "un totale", "totale di", "riepilogo", "limite", "plafond", "budget", "estratto conto", "ricevi", "ottieni", "vinci", "approfitta", "scopri",
        "settimana", "settimanale", "settimanali", "mensile", "mensili", "scorso mese", "ultimi giorni", "negli ultimi", "situazione", "andamento", "in media", "media di", "spesa media", "dovuto", "dovuta", "minimo", "da pagare", "da versare", "entro il", "saldo della carta",
        "saldo carta", "saldo della tua carta", "saldo attuale", "saldo mensile", "saldo contabile",
        "declined", "rejected", "refused", "failed", "unsuccessful", "not authorised", "not authorized", "cancelled", "canceled", "blocked", "insufficient",
        "approve", "to confirm", "confirm your", "confirm the", "confirm this", "verify", "verification", "one time", "passcode", "security code", "your code", "code is", "do not share", "never share", "request", "requested",
        "will be", "due", "upcoming", "scheduled", "reminder", "this month", "this week", "last week", "last month", "weekly", "monthly", "since", "so far", "in total", "total of", "summary", "snapshot", "average", "minimum", "limit", "budget", "statement", "current balance"]
    /// "dal 20/12 al 27/12", "dal 20 al 27 dicembre", "ultimi 7 giorni", "3 operazioni": la cifra è di più spese insieme.
    private static let periodo = #/\bdal? \d{1,2}(?: \d{1,2}| \p{L}+)?(?: \d{2,4})? al \d|\b(?:ultimi|ultime|last|past) \d+\b|\b\d+ (?:operazioni|transazioni|acquisti|pagamenti|spese|transactions|purchases|payments)\b/#
    /// Soldi che si spostano senza comprare niente.
    private static let altriMovimenti = [
        "bonifico", "bonifici", "accredito", "accreditato", "accreditati", "hai ricevuto", "ricevuto da", "ricevuto il", "pagamento ricevuto", "ti ha inviato", "ti ha pagato", "stipendio", "ricaricato", "ricarica effettuata", "ricarica completata",
        "ricarica del conto", "ricarica automatica", "prelievo", "prelevato", "versamento", "giroconto", "trasferito", "trasferimento", "interessi", "dividendo", "cedola",
        "received", "sent you", "paid you", "deposit", "deposited", "salary", "topped up", "top up", "withdrawal", "withdrew", "withdrawn", "transfer", "transferred", "interest", "dividend"]

    // MARK: Quanto

    /// Valuta davanti o dietro, numero con le migliaia in qualunque stile.
    private static let unImporto = try! NSRegularExpression(pattern: #"(?:(€|\$|£|¥|\b(?:[Ee]uro|Fr\.|[A-Z]{3})(?![A-Za-z]))\s?)?[-−+]?\s?(?<![\d.,])(\d{1,3}(?:[.,'’ ]\d{3})+(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?)(?!\d|[.,]\d)(?:\s?(€|\$|£|¥|(?:[Ee]uro|Fr\.|[A-Z]{3})(?![A-Za-z])))?"#)
    /// Quelle di cui la BCE dà il cambio: di un'altra non si saprebbe comunque quanto vale.
    private static let valute: Set<String> = ["EUR", "USD", "GBP", "CHF", "JPY", "SEK", "NOK", "DKK", "ISK", "PLN", "CZK", "HUF", "RON", "BGN", "TRY", "AUD", "CAD", "NZD", "CNY", "HKD", "SGD", "KRW", "THB", "INR",
                                              "IDR", "MYR", "PHP", "MXN", "BRL", "ZAR", "ILS"]

    private static func valuta(_ s: Substring?) -> String? {
        guard let s else { return nil }
        switch s {
        case "€", "euro", "Euro": return "EUR"
        case "$": return "USD"
        case "£": return "GBP"
        case "¥": return "JPY"
        case "Fr.": return "CHF"
        default: return valute.contains(String(s)) ? String(s) : nil
        }
    }

    /// "1.234,50", "1,234.50", "1'234.50", "1234,5": i decimali sono le ultime una o due cifre dopo un separatore.
    private static func numero(_ s: Substring) -> Double? {
        let gruppi = s.split(whereSeparator: { !$0.isNumber })
        guard gruppi.count > 1, let ultimo = gruppi.last, ultimo.count < 3 else { return Double(gruppi.joined()) }
        return Double(gruppi.dropLast().joined() + "." + ultimo)
    }

    /// Il saldo, una commissione, un premio: nella stessa frase la cifra è detta per un altro motivo.
    private static func èUnAltraCifra(_ testo: String, _ dove: Range<String.Index>) -> Bool {
        func fine(_ c: Character) -> Bool { "\n;•|·()¤".contains(c) }
        var prima = testo[..<dove.lowerBound].suffix(40), dopo = testo[dove.upperBound...].prefix(24)
        if let i = prima.lastIndex(where: fine) { prima = prima[prima.index(after: i)...] }
        if let r = prima.ranges(of: ". ").last { prima = prima[r.upperBound...] }
        if let i = dopo.firstIndex(where: fine) { dopo = dopo[..<i] }
        if let r = dopo.firstRange(of: ". ") { dopo = dopo[..<r.lowerBound] }
        return Classificatore.contiene(Classificatore.normalizza(String(prima)), ["saldo", "disponibile", "disponibili", "disponibilita", "residuo", "residua", "restano", "rimangono", "commissione", "commissioni", "costo", "cashback", "risparmiato", "arrotondamento",
                                                                                 "sconto", "balance", "available", "remaining", "fee", "fees", "saved", "earned", "round up"])
            || Classificatore.contiene(Classificatore.normalizza(String(dopo)), ["disponibili", "disponibile", "rimanenti", "residui", "di cashback", "di sconto", "di commissione", "di commissioni", "available", "left", "remaining", "cashback", "off", "fee"])
    }

    // MARK: Dove

    /// Il nome finisce dove comincia un'altra informazione: la carta, il giorno, l'ora, il saldo.
    private static let fine = #"(?=\s+(?:con\s+(?:la|le|il|carta|apple|google|contactless|visa|mastercard|\*)|(?:tramite|utilizzando|usando|using)\b|(?:il|alle|ore|at|on|del|dated)\s+(?:ore\s+)?\d|(?:in data|oggi|today|on\s+(?:mon|tue|wed|thu|fri|sat|sun|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\w*)\b|(?:sulla|dalla|alla|sul|dal|on|from|with|to|via)\s+(?:la\s+)?(?:tua|tuo|your|carta|conto|card|account|visa|mastercard|apple|google)\b|[èe]['’]?\s+(?:stat|and|riuscit)|(?:has|have|was|is)\s|(?:autorizzat|approvat|eseguit|effettuat|completat|approved|completed|confirmed)|(?:di|per|for|of|da)\s*¤|(?:carta|card|saldo|balance|ending)\b)|\s*[;:!()\[\]\n¤•|·*]|,\s|\.(?:\s|$)|\s+[-–—]\s|\s*$)"#
    private static let modelli: [NSRegularExpression] = {
        let luogo = #"(?:(?:da|dal|dalla|dallo|a|al|alla|allo|ai|agli|su|sul|sulla|in|at|to|from|with|by)\s+|(?:dall|all|sull|nell)['’]\s*)"#
        return [
            #"\b(?:presso|c/o)\s+(.+?)"#,
            #"\b(?:esercente|negozio|merchant)\s*[:\-]?\s+(.+?)"#,
            "¤(?:\\s+(?:è stato|è stata|autorizzat[oa]|effettuat[oa]|eseguit[oa]|approvat[oa]|addebitat[oa]|was|has been|spent|paid|charged))*\\s+\(luogo)(?!(?:tua|tuo|your|carta|conto|card)\\b)(.+?)",
            "\\b(?:pagamento|acquisto|transazione|operazione|addebito|spesa|rimborso|storno|pagato|speso|payment|purchase|transaction|charge|refund|paid|spent)\\s+\(luogo)(?!(?:tua|tuo|your|carta|conto|card)\\b)(.+?)",
            #"(?:^|\n)(.+?)\s+(?:ti ha addebitato|ha addebitato|charged you|has charged)\s*¤"#,
            #"¤\s*[:,\-–—]?\s*(?=(?-i:[A-Z0-9]))(.+?)"#,
            #"(?:^|\n)([^¤\n]+?)\s*[:\-–—]?\s*¤"#,
        ].compactMap { m in try? NSRegularExpression(pattern: m.hasSuffix("(.+?)") ? m + fine : m, options: .caseInsensitive) }
    }()
    /// Parole che da sole non sono il nome di un negozio.
    private static let generiche: Set<String> = ["carta", "conto", "card", "account", "nuova", "nuovo", "new", "avviso", "alert", "notifica", "notification", "apple", "google", "pay", "wallet", "visa", "mastercard", "hai", "you", "ve", "your", "con",
                                                 "tua", "tuo", "la", "il", "un", "una", "di", "del", "della", "per", "for", "the", "a", "of", "with", "to", "from", "at", "da", "e", "stato", "stata", "autorizzato", "autorizzata", "approvato",
                                                 "approvata", "effettuato", "effettuata", "eseguito", "eseguita", "approved", "completed", "confirmed", "ok", "riuscito", "riuscita", "confermato", "confermata", "importo", "amount", "euro", "ending", "was", "has", "been", "used", "termina", "che",
                                                 "pos", "online", "contactless", "internet", "estero", "saldo", "balance", "disponibile", "disponibilita", "available", "grazie", "thanks"]

    private static func negozio(_ testo: String) -> String {
        for m in modelli {
            for r in m.matches(in: testo, range: NSRange(testo.startIndex..., in: testo)) {
                if let d = Range(r.range(at: 1), in: testo), let n = pulito(testo[d]) { return n }
            }
        }
        // solo nel titolo, se non è il nome della banca
        guard let titolo = testo.split(separator: "\n").first, testo.contains("\n"), !titolo.contains("¤"), let n = pulito(titolo) else { return "" }
        let p = Classificatore.normalizza(n).split(separator: " ").map(String.init)
        return ArchivioEsercenti.marchio(nome: p, testo: p)?.tipo == .giroconto ? "" : n
    }

    /// nil se sono solo parole della frase ("Pagamento autorizzato"), non un nome.
    private static func pulito(_ s: Substring) -> String? {
        let n = s.drop { !$0.isLetter && !$0.isNumber }
        let fine = n.lastIndex { $0.isLetter || $0.isNumber || $0 == ")" }.map { n.index(after: $0) } ?? n.startIndex
        let nome = String(n[..<fine].prefix(60)), parole = Classificatore.parole(nome).subtracting(generiche).subtracting(pagamenti).subtracting(rimborsi)
        return parole.contains { $0.contains(where: \.isLetter) } ? nome : nil
    }
}

#if DEBUG
extension LetturaNotifica {
    /// Frasi inventate, nei modi in cui le scrivono banche e carte. nil = non è un pagamento.
    static func autoverifica() {
        // l'importo che passa Wallet, nella lingua del telefono
        for (testo, v, valuta) in [("12,50 €", 12.5, "EUR"), ("12,50\u{00A0}€", 12.5, "EUR"), ("€12.50", 12.5, "EUR"), ("1.234,50 €", 1234.5, "EUR"), ("9.50 CHF", 9.5, "CHF"), ("CHF 9.50", 9.5, "CHF"), ("-8,00 €", -8, "EUR"), ("12.5", 12.5, nil)] as [(String, Double, String?)] {
            let c = cifra(testo)
            precondition(c?.importo == v && c?.valuta == valuta, "\(testo): \(String(describing: c))")
        }
        precondition(["", " ", "Importo", "0,00 €"].allSatisfy { cifra($0) == nil })
        let avviso = LetturaNotifica(wallet: "Esselunga\n12,50 €")
        precondition(avviso?.importo == 12.5 && avviso?.valuta == "EUR" && avviso?.esercente == "Esselunga", "\(String(describing: avviso))")
        for altro in ["Carta aggiunta\nPronta per Apple Pay", "Esselunga\n12,50 €\nPagamento rifiutato", "Carta fedeltà\nHai 10,00 € di sconto", "Concerto\nIl prezzo è sceso a 25,00 €", "Buono da 5,00 €\n5,00 €", "12,50 €"] {
            precondition(LetturaNotifica(wallet: altro) == nil, altro)
        }
        let casi: [(String, Double?, String, String)] = [
            // italiane
            ("Hai speso 12,50 € presso ESSELUNGA MILANO", 12.5, "EUR", "ESSELUNGA MILANO"),
            ("Diners Club\nHai speso € 1.234,50 presso KROMAX con la Carta che termina con 11001", 1234.5, "EUR", "KROMAX"),
            ("Pagamento autorizzato\nPagamento di 45,00 EUR presso AMAZON.IT il 12/01 alle 12:30 con carta *1234. Disponibilità residua 1.200,00 EUR", 45, "EUR", "AMAZON.IT"),
            ("Autorizzato pagamento di €23,40 a BAR SPORT con carta **** 1234", 23.4, "EUR", "BAR SPORT"),
            ("Pagamento a TRENITALIA di 19,90 € completato", 19.9, "EUR", "TRENITALIA"),
            ("Hai pagato 8,99 € a Netflix. Il tuo saldo è di 120,00 €", 8.99, "EUR", "Netflix"),
            ("Bar del Corso\nHai pagato 3,20 €", 3.2, "EUR", "Bar del Corso"),
            ("Trattoria da Gino\nPagamento con carta di 45 €", 45, "EUR", "Trattoria da Gino"),
            ("Carta di credito: addebito di 7,5 euro effettuato presso Farmacia Centrale", 7.5, "EUR", "Farmacia Centrale"),
            ("È stato effettuato un acquisto di EUR 30,00 su ZALANDO.IT il 03/02/2027", 30, "EUR", "ZALANDO.IT"),
            ("Transazione di 15,00€ da Lidl alle 18:42", 15, "EUR", "Lidl"),
            ("Operazione autorizzata: 62,18 EUR - ESERCENTE: Q8 VIA ROMA - 12/01/2027 08:15", 62.18, "EUR", "Q8 VIA ROMA"),
            ("Pagamento di 9,50 CHF (10,12 €) presso KIOSK BASEL", 10.12, "EUR", "KIOSK BASEL"),
            ("Hai speso 9,50 CHF presso KIOSK BASEL", 9.5, "CHF", "KIOSK BASEL"),
            ("Addebito di 1'250.00 CHF presso Hotel Alpi", 1250, "CHF", "Hotel Alpi"),
            ("Pagamento con Apple Pay\nEsselunga, 34,10 €", 34.1, "EUR", "Esselunga"),
            ("Spotify ha addebitato 10,99 € sulla tua carta", 10.99, "EUR", "Spotify"),
            ("La tua carta è stata utilizzata per 18,00 € presso Ristorante Con Vista, saldo 300,00 €", 18, "EUR", "Ristorante Con Vista"),
            ("Pagamento 5 € effettuato", 5, "EUR", ""),
            ("Nexi\nPagamento di 21,00 € autorizzato", 21, "EUR", ""),
            ("Hai pagato 100 € da IKEA. Cashback: 1 €", 100, "EUR", "IKEA"),
            ("Commissione di 1,50 € per il pagamento di 60,00 € presso MUSEO", 60, "EUR", "MUSEO"),
            ("Pagamento POS 12,00 € ESSELUNGA MILANO", 12, "EUR", "ESSELUNGA MILANO"), ("Acquisto online 19,99 EUR ZALANDO", 19.99, "EUR", "ZALANDO"), ("Pagamento contactless 3,20 €. Saldo 100,00 €", 3.2, "EUR", ""),
            ("Nuovo acquisto: 23,50 € da PAM (MILANO)", 23.5, "EUR", "PAM"), ("Hai pagato con la carta 12,30 € al Bar Centrale!", 12.3, "EUR", "Bar Centrale"), ("Carrefour Express\nAcquisto con carta *1234\n8,40 €", 8.4, "EUR", "Carrefour Express"),
            // inglesi
            ("You spent €12.50 at Starbucks", 12.5, "EUR", "Starbucks"),
            ("Esselunga\nPaid €34.10 with Apple Pay", 34.1, "EUR", "Esselunga"),
            ("You paid £1,234.50 to British Airways on 12 January. Balance: £300.00", 1234.5, "GBP", "British Airways"),
            ("Purchase of USD 20.00 at BLUE BOTTLE COFFEE approved. Available balance USD 480.00", 20, "USD", "BLUE BOTTLE COFFEE"),
            ("Your card ending 1234 was charged $15.99 by Hulu", 15.99, "USD", "Hulu"), ("Pagamento di 14,00 € all'Osteria Nuova", 14, "EUR", "Osteria Nuova"),
            ("Netflix charged you €12.99", 12.99, "EUR", "Netflix"),
            ("Payment to Uber: €9.40", 9.4, "EUR", "Uber"),
            ("Card payment\nMARKS & SPENCER - £7.25", 7.25, "GBP", "MARKS & SPENCER"),
            ("Transaction approved: 12.00 EUR at Café de Flore, Paris", 12, "EUR", "Café de Flore"),
            // rimborsi
            ("Rimborso di 39,95 € da ZARA", -39.95, "EUR", "ZARA"),
            ("Hai ricevuto un rimborso di 20,00 € da Decathlon", -20, "EUR", "Decathlon"),
            ("Storno di 12,00 € presso BAR SPORT", -12, "EUR", "BAR SPORT"),
            ("You've been refunded €25.00 from ASOS", -25, "EUR", "ASOS"),
            // non sono pagamenti
            ("Pagamento di 45,00 € presso AMAZON rifiutato: fondi insufficienti", nil, "", ""), ("Il pagamento di 12 € non è andato a buon fine", nil, "", ""),
            ("Your payment of €12.50 at Starbucks was declined", nil, "", ""), ("Autorizza il pagamento di 45,00 € presso AMAZON", nil, "", ""),
            ("Approve your payment of €45.00 to Amazon", nil, "", ""), ("Il codice per il pagamento di 45,00 € è 123456. Non condividerlo", nil, "", ""),
            ("123456 is your code for a €45.00 purchase at Amazon", nil, "", ""), ("Hai ricevuto 50,00 € da Mario Rossi", nil, "", ""), ("Mario ti ha inviato 20 €", nil, "", ""),
            ("Bonifico di 700,00 € eseguito a favore di Mario Rossi", nil, "", ""), ("Bonifico in entrata di 1.850,00 €", nil, "", ""), ("Prelievo di 100,00 € presso ATM MILANO", nil, "", ""),
            ("Ricarica effettuata: 50,00 €", nil, "", ""), ("Your account was topped up with €50", nil, "", ""), ("Questo mese hai speso 1.234,00 €", nil, "", ""), ("You've spent €850 so far this month", nil, "", ""),
            ("Hai speso 900 € e stai per superare il limite di 1.000 €", nil, "", ""), ("Il tuo estratto conto è pronto: addebito di 512,30 € il 5 febbraio", nil, "", ""),
            ("Il prossimo pagamento di 9,99 € per Spotify sarà il 12 gennaio", nil, "", ""), ("Your payment of €500 is due tomorrow", nil, "", ""), ("Abbiamo ricevuto il tuo pagamento di 812,40 €", nil, "", ""),
            // la situazione della carta, che certe mandano ogni settimana: cifre vere, ma di più spese insieme o ancora da pagare
            ("American Express\nIl tuo saldo attuale è di 345,67 €", nil, "", ""), ("La tua situazione settimanale\nHai speso 120,50 € dal 20/12 al 27/12. Saldo: 512,30 €", nil, "", ""), ("Hai speso 120,50 € dal 20 al 27 dicembre", nil, "", ""),
            ("Riepilogo: hai speso 88,00 € negli ultimi 7 giorni", nil, "", ""), ("3 transazioni recenti\nHai speso 89,40 €", nil, "", ""), ("Pagamento minimo dovuto: 50,00 € entro il 10/01/2027", nil, "", ""),
            ("Abbiamo addebitato 512,30 € per il saldo della carta", nil, "", ""), ("Saldo carta: 512,30 €. Addebito su conto il 10/01/2027", nil, "", ""), ("La tua spesa media è di 85,00 €", nil, "", ""), ("Spesa settimanale: 64,20 €", nil, "", ""),
            ("Your weekly snapshot: you've spent €123.45 since 21 December", nil, "", ""), ("Your current balance is €512.30. Payment of €50.00 minimum by 10 January", nil, "", ""), ("Your payment of €512.30 for last month was charged", nil, "", ""),
            // e un acquisto vero che dice anche il saldo resta un acquisto
            ("American Express\nAcquisto di 45,20 € presso LIBRERIA ALFA. Saldo: 512,30 €", 45.2, "EUR", "LIBRERIA ALFA"),
            ("Fai un acquisto di 50 € e ricevi 10 € di sconto", nil, "", ""), ("Saldo disponibile: 1.200,00 €", nil, "", ""), ("Buongiorno! Novità nell'app", nil, "", ""), ("Pagamento effettuato presso Esselunga", nil, "", ""), ("", nil, "", ""),
        ]
        for (testo, importo, valuta, esercente) in casi {
            let l = LetturaNotifica(testo)
            precondition(l?.importo == importo && (importo == nil || (l?.valuta == valuta && l?.esercente == esercente)), "«\(testo)»: \(l.map { "\($0.importo) \($0.valuta) «\($0.esercente)»" } ?? "nil") invece di \(importo.map { "\($0) \(valuta) «\(esercente)»" } ?? "nil")")
        }
        // testo ostile: lunghissimo, con caratteri invisibili, numeri assurdi. Non deve bloccare né inventare
        let lungo = LetturaNotifica("Hai speso 5,00 € presso " + String(repeating: "A ", count: 50_000))
        precondition(lungo?.importo == 5 && (lungo?.esercente.count ?? 0) <= 60)
        precondition(LetturaNotifica("Hai speso 99999999999999999999 € presso X") == nil && LetturaNotifica("Hai speso 0,00 € presso BAR") == nil)
        precondition(LetturaNotifica("Hai\u{202E} speso\u{00A0}12,50\u{202F}€\u{0000} presso\u{200B} BAR") == LetturaNotifica("Hai speso 12,50 € presso BAR"), "\(String(describing: LetturaNotifica("Hai\u{202E} speso\u{00A0}12,50\u{202F}€\u{0000} presso\u{200B} BAR")))")
        print("LetturaNotifica.autoverifica OK")
    }
}
#endif
