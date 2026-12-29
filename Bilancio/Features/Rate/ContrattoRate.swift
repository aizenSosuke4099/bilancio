import Foundation

/// Un acquisto a rate, letto dal contratto, dall'email di conferma o dalla schermata dell'app: quanto, quante volte, da quando. Ciò che non c'è scritto lo
/// completa l'utente: il modulo europeo, per esempio, spesso non dice il giorno della prima rata.
struct ContrattoRate: Equatable {
    /// Chi presta i soldi, o chi li addebita.
    var creditore = ""
    /// Dove, o che cosa si è comprato, se è scritto.
    var acquisto = ""
    var rata = 0.0
    /// L'ultima, se è diversa dalle altre.
    var ultima: Double?
    var numero = 0
    var prima: Date?
    /// Il prezzo di ciò che si è comprato: 0 se non si sa.
    var finanziato = 0.0

    var totale: Double { (rata * Double(max(numero - 1, 0)) + (ultima ?? rata)).centesimi }
    /// Quanto costa pagare a rate.
    var interessi: Double { finanziato > 0 ? max(0, totale - finanziato).centesimi : 0 }
    var fine: Date? { prima.map { Self.scadenza($0, dopo: numero - 1) } }

    /// Stesso giorno del mese; il 31 diventa l'ultimo dei mesi più corti.
    static func scadenza(_ prima: Date, dopo mesi: Int) -> Date { Ricorrenti.data(prima.giorno, delMese: prima.inizioMese.aggiungendo(mesi: mesi)) }

    // MARK: Lettura

    private static let importo = #"(\d{1,3}(?:[. ]\d{3})+,\d{2}|\d+[.,]\d{2}|\d{1,3}(?:\.\d{3})+|\d+)"#
    private static let soldi = #"(?:€|euro|eur)?\s?"#
    private static let data = #"(\d{1,2}[./-]\d{1,2}[./-]\d{4}|\d{1,2}\s\p{L}{3,9}\.?\s\d{4})"#

    /// Che parla di rate, e non è l'estratto di una banca o una linea di credito senza fine.
    private static let indizi = ["informazioni europee di base", "credito ai consumatori", "paga in", "paga a rate", "pagodil", "pagolight", "heylight", "pagamento dilazionato", "piano di rimborso", "piano di ammortamento",
                                 "rate da pagare", "numero rate", "numero di rate", "numero totale di rate", "importo delle rate", "importo rata", "rate mensili", "prima rata", "scadenza rata", "rate senza interessi", "scalapay", "klarna"]

    static func leggi(_ testo: String, oggi: Date = Date()) -> ContrattoRate? {
        // il testo di una foto va a capo dove capita: "fino al\n20/01/2029"
        let t = testo.lowercased().replacing(#/[\s|]+/#, with: " ")
        guard indizi.contains(where: t.contains) || t.contains(#/\b\d{1,3} rate (?:\p{L}+ ){0,3}d[ai] /#), !t.contains("linea di credito revolving"), !t.contains("durata: indeterminata") else { return nil }
        func trova(_ formula: String) -> [Substring?]? {
            guard let r = try? Regex(formula), let m = t.firstMatch(of: r) else { return nil }
            return (1..<m.output.count).map { m.output[$0].substring }
        }
        func primo(_ formule: String...) -> String? { formule.lazy.compactMap { trova($0)?.compactMap { $0 }.first.map(String.init) }.first }

        var c = ContrattoRate()
        // "23 da € 220,83 e 1 da € 220,91", "24 rate mensili da 130,25 €", "5 rate da 41,80 € cadauna e un'ultima rata da 41,83 €"
        let da = #"\b(\d{1,3})\s(?:rate\s|mesi\srate\s)?(?:\p{L}+\s){0,4}?(?:da|di)\s\#(soldi)\#(importo)(?:\s?(?:€|euro|eur))?(?:\s(?!e\s)\p{L}+)?(?:\se\s(?:1|una|un'?)\s?(?:ultima\s)?(?:rata\s)?(?:da|di)\s\#(soldi)\#(importo))?"#
        if let zona = t.range(of: #"rate.{0,30}?"# + da, options: .regularExpression) ?? t.range(of: da, options: .regularExpression), t[zona].contains("rat"),
           let r = try? Regex(da), let m = t[zona].firstMatch(of: r), let n = m.output[1].substring.flatMap({ Int($0) }), n > 1, let v = m.output[2].substring.flatMap({ cifra($0) }) {
            (c.numero, c.rata) = (n, v)
            if let u = m.output[3].substring.flatMap({ cifra($0) }) { (c.numero, c.ultima) = (n + 1, u) }
        }
        // il modulo europeo: ogni dato nella sua casella
        if c.numero == 0 { c.numero = primo(#"(?:numero|n[°.r]*)\s?(?:totale\s)?(?:di\s)?rate(?:\sda\spagare)?\s?:?\s(\d{1,3})\b"#, #"\bn[°.r]*\s?(\d{1,3})\srate\b"#, #"durata[^:]{0,40}:?\s(?:.{0,40}?\s)?(\d{1,3})\smesi"#).flatMap { Int($0) } ?? 0 }
        if c.rata == 0 { c.rata = primo(#"importo\s(?:della\s|delle\s)?rat[ae]\**\s?(?:\(\d\)\s)?:?\s?"# + soldi + importo, #"rata\s(?:mensile|base)\s?:?\s(?:importo\s?:?\s)?"# + soldi + importo, #"rata\sda\s"# + soldi + importo,
                                        #"prossima\srata\s?:?\s"# + soldi + importo).flatMap { cifra($0[...]) } ?? 0 }
        c.prima = primo(#"prima\srata(?:\s?:)?\s(?:il\s|del\s)?"# + data, #"a\spartire\sdal\s"# + data, #"prossima\srata.{0,30}?\bil\s"# + data).flatMap { giorno($0, oggi) }
        let fine = primo(#"\bultima(?:\srata)?(?:\s?:)?\s(?:il\s|del\s)?"# + data, #"fino\sal\s"# + data, #"fine\sprestito\s"# + data).flatMap { giorno($0, oggi) }
        if let p = c.prima, let f = fine, f > p, c.numero == 0 { c.numero = mesi(da: p, a: f) + 1 }
        c.finanziato = primo(#"importo\sdel\sbene/servizio[^€\d]{0,60}"# + soldi + importo, #"importo\s(?:del\sfinanziamento|finanziato|acquisto|richiesto)[^€\d]{0,20}"# + soldi + importo, #"prezzo\sin\scontanti[^€\d]{0,12}"# + soldi + importo,
                             #"importo\stotale\sdel\scredito[^€\d]{0,40}"# + soldi + importo).flatMap { cifra($0[...]) } ?? 0
        let dovuto = primo(#"totale\s(?:dovuto|da\spagare)(?:\sdal\s(?:consumatore|cliente))?[^€\d]{0,20}"# + soldi + importo).flatMap { cifra($0[...]) } ?? 0

        if c.numero < 2 || c.rata == 0, let e = elenco(t, oggi) { (c.numero, c.rata, c.ultima, c.prima) = (e.numero, e.rata, e.ultima, e.prima) }
        if c.rata == 0, dovuto > 0, c.numero > 1 { c.rata = (dovuto / Double(c.numero)).centesimi }
        guard c.numero > 1, c.numero <= 480, c.rata > 0, c.rata < 100_000 else { return nil }
        // "240 € in 6 rate" non è la rata: il totale dice se si è capito
        if dovuto > 0, abs(c.totale - dovuto) > max(c.rata * 1.5, dovuto * 0.15), abs(c.rata - dovuto) < 0.01 { c.rata = (dovuto / Double(c.numero)).centesimi }
        (c.creditore, c.acquisto) = (chi(testo), dove(testo))
        return c
    }

    /// "1.418,00", "60.00", "2 400,50".
    private static func cifra(_ s: Substring) -> Double? {
        let p = s.replacing(" ", with: "")
        return Double(p.contains(",") ? p.replacing(".", with: "").replacing(",", with: ".") : p.wholeMatch(of: #/\d{1,3}(?:\.\d{3})+/#) != nil ? p.replacing(".", with: "") : p)
    }

    private static let nomiMesi = ["gen", "feb", "mar", "apr", "mag", "giu", "lug", "ago", "set", "ott", "nov", "dic"]

    /// "20/02/2027", "12 gennaio 2027", "9 mar", "oggi". Senza anno è il primo che viene.
    private static func giorno(_ s: String, _ oggi: Date) -> Date? {
        if s == "oggi" { return calendario.startOfDay(for: oggi) }
        if let m = s.wholeMatch(of: #/(\d{1,2})[.\/-](\d{1,2})[.\/-](\d{4})/#) { return data(Int(m.output.1)!, Int(m.output.2)!, Int(m.output.3)!) }
        guard let m = s.wholeMatch(of: #/(\d{1,2})\s(\p{L}{3,9})\.?(?:\s(\d{4}))?/#), let mese = nomiMesi.firstIndex(where: { m.output.2.hasPrefix($0) }) else { return nil }
        if let anno = m.output.3 { return data(Int(m.output.1)!, mese + 1, Int(anno)!) }
        return [oggi.anno, oggi.anno + 1].lazy.compactMap { data(Int(m.output.1)!, mese + 1, $0) }.first { $0 > oggi.aggiungendo(giorni: -60) }
    }

    private static func data(_ g: Int, _ m: Int, _ a: Int) -> Date? {
        guard (1...12).contains(m), (1...31).contains(g), (2000...2100).contains(a) else { return nil }
        return calendario.date(from: DateComponents(year: a, month: m, day: g)).flatMap { $0.giorno == g ? $0 : nil }
    }

    private static func mesi(da a: Date, a b: Date) -> Int { (b.anno - a.anno) * 12 + calendario.component(.month, from: b) - calendario.component(.month, from: a) }

    /// Le scadenze una per una: "Prima rata: 43,30 € dovuti il 12/01/2027", o gli importi su una riga e le date sotto ("37,00€ 37,00€", "Oggi 9 Febbraio").
    private static func elenco(_ t: String, _ oggi: Date) -> (numero: Int, rata: Double, ultima: Double?, prima: Date)? {
        let re = #/(?<d>\d{1,2}[.\/-]\d{1,2}[.\/-]\d{4}|\b\d{1,2}\s(?:gen|feb|mar|apr|mag|giu|lug|ago|set|ott|nov|dic)\p{L}*\.?(?:\s\d{4})?|\boggi\b)|(?:€|euro|eur)\s?(?<a>\d[\d.]*[.,]\d{2})\b|(?<b>\d[\d.]*[.,]\d{2})\s?(?:€|euro|eur)/#
        var date: [Date] = [], importi: [Double] = []
        for m in t.matches(of: re) {
            if let d = m.output.d { if let g = giorno(String(d), oggi) { date.append(g) } } else if let v = (m.output.a ?? m.output.b).flatMap({ cifra($0) }), v > 0 { importi.append(v) }
        }
        // la rata è la cifra che torna più spesso; le date devono andare di mese in mese
        date = Array(Set(date)).sorted()
        let volte = Dictionary(grouping: importi) { $0 }.mapValues(\.count)
        guard date.count > 1, let rata = volte.filter({ $0.value > 1 }).max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) })?.key else { return nil }
        let passi = zip(date, date.dropFirst()).map { giorniTra($0, $1) }
        guard passi.allSatisfy({ (13...16).contains($0) || (27...32).contains($0) }) else { return nil }
        // l'ultima, o la prima, può avere dentro i centesimi che avanzano
        let diversa = date.count == volte[rata]! + 1 ? importi.last { abs($0 - rata) < 1 && $0 != rata } : nil
        return (date.count, rata, diversa, date[0])
    }
    private static func giorniTra(_ a: Date, _ b: Date) -> Int { calendario.dateComponents([.day], from: a, to: b).day ?? 0 }

    // MARK: Nomi

    /// La finanziaria nominata per prima, se è una che l'app conosce.
    private static func chi(_ testo: String) -> String {
        let nomi = ["pagodil": "Cofidis", "cofidis": "Cofidis", "agos": "Agos", "findomestic": "Findomestic", "compass": "Compass", "heylight": "HeyLight", "pagolight": "HeyLight", "santander": "Santander Consumer", "fiditalia": "Fiditalia",
                    "younited": "Younited", "klarna": "Klarna", "scalapay": "Scalapay", "clearpay": "Clearpay", "paypal": "PayPal", "alma": "Alma", "oney": "Oney", "satispay": "Satispay", "amazon": "Amazon"]
        for p in Classificatore.normalizza(testo).split(separator: " ") { if let n = nomi[String(p)] { return n } }
        return ""
    }

    /// "…acquisto presso: STUDIO ALFA SRL", "Intermediario del credito  NEGOZIO BETA SPA".
    private static func dove(_ testo: String) -> String {
        let righe = testo.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        for (i, r) in righe.enumerated() {
            for etichetta in ["presso:", "Intermediario del credito", "Indicazione del bene o del servizio", "Negozio:"] {
                guard let k = r.range(of: etichetta, options: .caseInsensitive) else { continue }
                let resto = r[k.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " :|(")), nome = resto.count > 2 ? resto : i + 1 < righe.count ? righe[i + 1] : ""
                if nome.count > 2, nome.count < 60, nome.contains(where: \.isLetter), !nome.hasSuffix(".") { return pulito(nome) }
            }
        }
        return ""
    }

    /// "STUDIO ALFA SRL" → "Studio Alfa".
    private static func pulito(_ nome: String) -> String {
        let forme: Set<String> = ["srl", "srls", "spa", "sas", "snc", "sr", "s", "r", "l", "p", "a"]
        let parole = nome.split(whereSeparator: { !($0.isLetter || $0.isNumber || "&'-".contains($0)) }).map(String.init)
        return parole.filter { !forme.contains($0.lowercased()) }.map { $0 == $0.uppercased() && $0.count > 3 ? $0.capitalized : $0 }.joined(separator: " ")
    }
}

#if DEBUG
extension ContrattoRate {
    /// Contratti, email e schermate, con numeri inventati nella forma vera.
    static func autoverifica() {
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d))! }
        let oggi = g(2027, 1, 9)
        func prova(_ testo: String, _ numero: Int, _ rata: Double, ultima: Double? = nil, prima: Date? = nil, finanziato: Double = 0, chi: String? = nil, dove: String? = nil) {
            guard let c = leggi(testo, oggi: oggi) else { fatalError("non letto: \(testo.prefix(90))") }
            precondition(c.numero == numero && c.rata == rata && c.ultima == ultima && c.prima == prima && c.finanziato == finanziato, "\(c) — \(testo.prefix(90))")
            if let chi { precondition(c.creditore == chi, "\(c)") }
            if let dove { precondition(c.acquisto == dove, "\(c)") }
        }
        prova("""
            grazie per aver scelto PagoDIL by Cofidis per il pagamento del tuo acquisto presso:
            STUDIO ALFA SR
            ( STUDIO ALFA SRL )
            Importo del bene/servizio acquistato con pagamento dilazionato: €
            1.200,00
            Numero e importo delle rate: 11 da € 100,03 e 1 da € 99,67
            Scadenza rata: Il giorno 20 di ogni mese a partire dal 20/03/2027 fino al
            20/02/2028
            """, 12, 100.03, ultima: 99.67, prima: g(2027, 3, 20), finanziato: 1_200, chi: "Cofidis", dove: "Studio Alfa")
        prova("""
            INFORMAZIONI EUROPEE DI BASE SUL CREDITO AI CONSUMATORI
            Finanziatore - Indirizzo  Agos Ducato S.p.A. - Viale Prova 1 - 20100 Milano
            Intermediario del credito  NEGOZIO BETA SPA VERONA
            Importo totale del credito  Euro  900,00
            Durata del contratto di credito  Scadenza prima rata 15/04/2027 ultima 15/03/2028
            Rate ed, eventualmente loro ordine di imputazione  Rate da pagare:
            Importo Rata Euro  78,90
            Numero Rate 12
            Periodicita' Mensile
            Importo totale dovuto dal consumatore  Euro  946,80  S_A000001
            """, 12, 78.9, prima: g(2027, 4, 15), finanziato: 900, chi: "Agos", dove: "Negozio Beta Verona")
        // senza la data della prima rata: la chiede l'app
        prova("Finanziatore Fiditalia\nImporto totale del credito € 1.200,00\nRate da pagare:\nN° rate: 12 | Importo rata**: € 102,60 + € 1,30 di spese di incasso.\nPeriodicità versamento rate: mensile.", 12, 102.6, finanziato: 1_200, chi: "Fiditalia")
        prova("Importo totale del credito | 6.000,00 €\nImporto rata: 148,60 €\nNumero rate: 48 mesi\nYounited", 48, 148.6, finanziato: 6_000, chi: "Younited")
        prova("Nr. 36 rate mensili da € 98,40 cadauna", 36, 98.4)
        prova("Importo totale del credito 240 €\n5 rate da 41,80 € cadauna e un'ultima rata da 41,83€. Cofidis", 6, 41.8, ultima: 41.83, finanziato: 240)
        prova("Paga in 5 rate mensili di Amazon da 24,37 €", 5, 24.37, chi: "Amazon")
        prova("PAGAMENTO IN 3 rate senza interessi da 33,33 €. Prima rata oggi", 3, 33.33)
        prova("""
            PayPal: Finanziamento "Paga in 3 rate"
            A. Importo del Finanziamento | 129,90 €
            Prima rata: 43,30 € dovuti il 12/01/2027
            2ª rata: 43,30 € dovuti il 12/02/2027
            3ª rata: 43,30 € dovuti il 12/03/2027
            """, 3, 43.3, prima: g(2027, 1, 12), finanziato: 129.9, chi: "PayPal")
        prova("Scalapay\nTotale: 148,00€\nPaga in 4\n37,00€ | 37,00€ | 37,00€ | 37,00€\nOggi | 9 Febbraio | 9 Marzo | 9 Aprile", 4, 37, prima: oggi, chi: "Scalapay")
        prova("Alma. Paga in 3 volte, prima rata\n12 gennaio | Pagato\n90,00 €\n12 febbraio | Tra 3 giorni\n90,00 €\n12 marzo\n90,01 €", 3, 90, ultima: 90.01, prima: g(2027, 1, 12), chi: "Alma")
        for altro in ["ESTRATTO CONTO\n12/01/2027 RATA MUTUO 500,00", "Rata assicurazione pagata", "LINEA DI CREDITO REVOLVING: rate da pagare: numero rate 10 da 45,00 €", "Paga in contanti alla consegna, grazie"] { precondition(leggi(altro, oggi: oggi) == nil, altro) }
        let c = leggi("Numero rate: 3\nImporto rata: 100,00 €\nPrima rata: 31/01/2027\nImporto totale del credito 280,00 €", oggi: oggi)!
        precondition(c.fine == g(2027, 3, 31) && scadenza(g(2027, 1, 31), dopo: 1) == g(2027, 2, 28) && c.totale == 300 && c.interessi == 20, "\(c)")
        print("ContrattoRate.autoverifica OK")
    }
}
#endif
