import CryptoKit
import Foundation
import PDFKit

// Lettura degli estratti conto: funzioni pure (niente SwiftData), verificate dal self-check in fondo al file.

enum ParserEstratto {

    /// Un movimento letto dal file.
    nonisolated struct Riga: Hashable {
        var data: Date
        var descrizione: String
        /// Con segno: < 0 uscita.
        var importo: Double
        /// Tipo di esercente stampato accanto alla descrizione ("Supermercato", "Fast Food"): serve a classificare.
        var dettaglio = ""
        /// Se il file ha una colonna con la valuta. nil = quella del conto.
        var valuta: String?
        /// Dal file di un broker (`FileBroker`): lo strumento comprato o venduto, chi manda o riceve, il codice dell'operazione e quello del negozio.
        var titoli: FileBroker.Titoli?
        var controparte: String?, iban: String?, codice: String?, mcc: String?
    }

    /// Ciò che dice un estratto: movimenti, periodo, saldi stampati, di quale carta o conto.
    nonisolated struct Estratto {
        var righe: [Riga] = []
        /// Chi ha emesso la carta ("American Express"). Vuoto = una banca, o non si sa.
        var emittente = ""
        /// Ultime cifre del numero della carta, o il numero del conto se manca l'IBAN. E l'IBAN del conto.
        var cifre = "", iban: String?
        /// Quella scritta in testa, sopra le colonne o davanti ai saldi: vale per ogni riga che non ne ha una sua.
        var valuta: String?
        /// Se non è scritta, un IBAN svizzero vuol dire franchi: senza, quel conto nascerebbe in euro.
        var valutaProbabile: String { valuta ?? (["CH", "LI"].contains { iban?.hasPrefix($0) == true } ? "CHF" : "EUR") }
        /// In testa c'è scritto che è una carta di credito.
        var carta = false
        /// È l'elenco dei movimenti di un broker, che è `emittente`: un conto con i suoi strumenti, non una carta.
        var broker = false
        /// Giorni coperti, se sono scritti.
        var dal: Date?, al: Date?
        /// Come nell'app: il debito di una carta è negativo.
        var saldoIniziale: Double?, saldoFinale: Double?
        /// Righe con un importo che non sono diventate un movimento, ma forse lo sono: si mostrano se i saldi non tornano.
        var sospette: [String] = []

        /// Quanto manca tra i saldi stampati e le righe lette: 0 = letto tutto e col segno giusto; nil = i saldi non ci sono.
        func differenza(_ importi: [Double]) -> Double? { saldoIniziale.flatMap { i in saldoFinale.map { (($0 - i) - importi.reduce(0, +)).centesimi } } }
        var quadra: Bool? { differenza(righe.map(\.importo)).map { $0 == 0 } }
    }

    /// Come leggere le colonne (rispecchia `ProfiloImport`).
    nonisolated struct Mappatura: Equatable {
        var separatore: Character = ";"
        /// Indice della riga di intestazione tra le righe non vuote: i dati iniziano dalla successiva.
        var righeDaSaltare = 0
        var colData = 0
        var colDescrizione = 1
        var colImporto: Int? = 2
        var colAddebito: Int?
        var colAccredito: Int?
        var formatoData = "dd/MM/yyyy"
        var virgolaDecimale = true
        var invertiSegno = false
    }

    static let formatiData = ["dd/MM/yyyy", "dd/MM/yy", "dd-MM-yyyy", "dd.MM.yyyy", "yyyy-MM-dd", "MM/dd/yyyy", "yyyy/MM/dd", "yyyyMMdd"]

    // MARK: Testo

    /// UTF-16 con BOM (Excel «Testo Unicode»), UTF-8 (con o senza BOM), altrimenti Windows-1252, altrimenti ISO-8859-1.
    static func decodifica(_ dati: Data) -> String {
        let bom = [UInt8](dati.prefix(2))
        let testo = (bom == [0xFF, 0xFE] || bom == [0xFE, 0xFF] ? String(data: dati, encoding: .utf16) : nil)
            ?? String(data: dati, encoding: .utf8) ?? String(data: dati, encoding: .windowsCP1252) ?? String(data: dati, encoding: .isoLatin1) ?? ""
        return testo.hasPrefix("\u{FEFF}") ? String(testo.dropFirst()) : testo
    }

    /// Il separatore che divide le prime righe nello stesso numero (massimo) di campi.
    static func separatore(di testo: String) -> Character {
        let campione = testo.split(whereSeparator: \.isNewline).prefix(30).map(String.init)
        var migliore: (Character, Int) = (";", 0)
        for s in [";", ",", "\t"] as [Character] {
            let conteggi = campione.map { campi(riga: $0, separatore: s).count }.filter { $0 > 1 }
            // conta quante righe hanno il numero di campi più frequente: premia la regolarità
            let frequenze = Dictionary(grouping: conteggi, by: { $0 }).mapValues(\.count)
            guard let moda = frequenze.max(by: { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }) else { continue }
            let punteggio = moda.value * moda.key
            if punteggio > migliore.1 { migliore = (s, punteggio) }
        }
        return migliore.0
    }

    /// CSV con virgolette ("" = virgoletta), anche con a capo dentro i campi.
    static func righeCSV(_ testo: String, separatore: Character) -> [[String]] {
        var righe: [[String]] = []
        var riga: [String] = []
        var campo = ""
        var inVirgolette = false
        var i = testo.startIndex
        while i < testo.endIndex {
            let c = testo[i]
            if inVirgolette {
                if c == "\"" {
                    let dopo = testo.index(after: i)
                    if dopo < testo.endIndex, testo[dopo] == "\"" { campo.append("\""); i = dopo } else { inVirgolette = false }
                } else { campo.append(c) }
            } else if c == "\"", campo.allSatisfy(\.isWhitespace) {   // solo a inizio campo: MONITOR 24" non apre nulla
                inVirgolette = true
            } else if c == separatore {
                riga.append(campo.trimmingCharacters(in: .whitespaces)); campo = ""
            } else if c.isNewline { // "\r\n" è un solo Character
                riga.append(campo.trimmingCharacters(in: .whitespaces)); campo = ""
                if riga.contains(where: { !$0.isEmpty }) { righe.append(riga) }
                riga = []
            } else {
                campo.append(c)
            }
            i = testo.index(after: i)
        }
        riga.append(campo.trimmingCharacters(in: .whitespaces))
        if riga.contains(where: { !$0.isEmpty }) { righe.append(riga) }
        return righe
    }

    private static func campi(riga: String, separatore: Character) -> [String] {
        righeCSV(riga, separatore: separatore).first ?? []
    }

    // MARK: Intestazione e mappatura

    /// L'intestazione è una riga "piena" senza date né numeri, con i dati subito sotto: prima possono esserci righe di preambolo (intestatario,
    /// numero del conto…).
    static func indiceIntestazione(_ righe: [[String]]) -> Int {
        let testa = righe.prefix(40), pieni = testa.map { $0.filter { !$0.isEmpty }.count }
        let minimo = max(2, Int((Double(pieni.max() ?? 0) * 0.6).rounded(.up)))
        func èData(_ cella: String) -> Bool { formatiData.contains { leggiData(cella, formato: $0) != nil } }
        func haDati(_ r: [String]) -> Bool { r.contains { èData($0) || leggiImporto($0, virgolaDecimale: true) != nil } }
        /// Una data e, in un'altra cella, un importo: il periodo o il saldo iniziale scritti in testa non bastano.
        func èMovimento(_ r: [String]) -> Bool { r.contains(where: èData) && r.contains { !èData($0) && leggiImporto($0, virgolaDecimale: true) != nil } }
        let possibili = testa.indices.filter { pieni[$0] >= minimo && !haDati(testa[$0]) }
        func seguita(da ok: ([String]) -> Bool) -> Int? { possibili.first { $0 + 1 < testa.count && ok(testa[$0 + 1]) } }
        return seguita(da: èMovimento) ?? seguita(da: haDati) ?? possibili.first ?? 0
    }

    /// Firma per riconoscere lo stesso tipo di file la prossima volta.
    static func firma(intestazione: [String]) -> String {
        var celle = intestazione.map(normalizza)
        while celle.last?.isEmpty == true { celle.removeLast() }
        return celle.joined(separator: "|")
    }

    /// Indovina la mappatura dai nomi delle colonne e da qualche riga di dati.
    static func proponiMappatura(righe: [[String]], separatore: Character) -> Mappatura {
        var m = Mappatura(separatore: separatore)
        m.righeDaSaltare = indiceIntestazione(righe)
        let intestazione = righe.isEmpty ? [] : righe[m.righeDaSaltare].map(normalizza)
        let dati = Array(righe.dropFirst(m.righeDaSaltare + 1).prefix(40))

        func colonna(_ parole: [String], escluse: Set<Int> = [], evita: [String] = []) -> Int? {
            for p in parole {
                if let i = intestazione.indices.first(where: { i in
                    !escluse.contains(i) && " \(intestazione[i]) ".contains(" \(p) ") && !evita.contains { intestazione[i].contains($0) }
                }) { return i }
            }
            return nil
        }
        // nomi delle colonne in italiano, inglese e tedesco (banche svizzere). Prima il giorno dell'acquisto, come per le banche collegate: con
        // quello in cui viene registrato la spesa del 30 finirebbe nel mese dopo
        m.colData = colonna(["data operazione", "data transazione", "data acquisto", "transaction date", "started date", "abschlussdatum",
                             "data contabile", "completed date", "booking date", "buchungsdatum", "data", "date", "datum"]) ?? 0
        m.colDescrizione = colonna(["descrizione completa", "descrizione estesa", "descrizione operazione", "descrizione", "description", "causale", "dettagli", "operazione", "beneficiario", "merchant", "controparte",
                                    "buchungstext", "buchungsdetails", "avisierungstext", "beschreibung", "beschreibung1", "descrizione1", "verwendungszweck", "text", "testo", "partner name", "activity name"],
                                   escluse: [m.colData]) ?? min(1, max(intestazione.count - 1, 0))
        let usate: Set<Int> = [m.colData, m.colDescrizione]
        let addebito = colonna(["dare", "addebiti", "addebito", "uscite", "debit", "importo dare", "belastung", "belastungsbetrag", "lastschrift", "soll"], escluse: usate)
        let accredito = colonna(["avere", "accrediti", "accredito", "entrate", "credit", "importo avere", "gutschrift", "gutschriftsbetrag", "haben"], escluse: usate)
        if let addebito, let accredito, addebito != accredito {
            m.colImporto = nil
            m.colAddebito = addebito
            m.colAccredito = accredito
        } else {
            // prima la colonna già in euro; mai quella con l'importo nella valuta originale dell'acquisto
            m.colImporto = colonna(["importo eur", "importo in euro", "importo in eur", "controvalore", "importo", "amount", "betrag", "valore", "totale"],
                                   escluse: usate, evita: ["originale", "original", "estera", "foreign", "divisa"]) ?? min(2, max(intestazione.count - 1, 0))
        }

        // formato data: quello che legge più righe. "12/03" è marzo o dicembre? Un estratto copre poche settimane: a pari righe vince quello
        // che le tiene più vicine; a pari distanza il primo (giorno prima del mese)
        let celleData = dati.compactMap { $0.indices.contains(m.colData) ? $0[m.colData] : nil }
        func prova(_ formato: String) -> (Int, TimeInterval) {
            let lette = celleData.compactMap { leggiData($0, formato: formato) }
            return (lette.count, -(lette.max() ?? .distantPast).timeIntervalSince(lette.min() ?? .distantPast))
        }
        m.formatoData = formatiData.max { prova($0) < prova($1) } ?? m.formatoData

        // separatore decimale: guarda l'ultimo tra "," e "." negli importi
        let colonneImporto = [m.colImporto, m.colAddebito, m.colAccredito].compactMap { $0 }
        var virgole = 0, punti = 0
        for r in dati {
            for c in colonneImporto where r.indices.contains(c) {
                let v = r[c]
                switch (v.lastIndex(of: ","), v.lastIndex(of: ".")) {
                case let (a?, b?): if a > b { virgole += 1 } else { punti += 1 }
                case (_?, nil): virgole += 1
                case (nil, _?): punti += 1
                default: break
                }
            }
        }
        m.virgolaDecimale = virgole == punti ? separatore == ";" : virgole > punti
        // Estratti delle carte di credito: gli acquisti sono scritti in positivo. Se quasi tutti gli importi lo sono si propone
        // di invertire il segno (si vede nella schermata delle colonne, dove si può spegnere): altrimenti le spese entrerebbero come entrate.
        if let c = m.colImporto {
            let importi = dati.compactMap { $0.indices.contains(c) ? leggiImporto($0[c], virgolaDecimale: m.virgolaDecimale) : nil }.filter { $0 != 0 }
            // un conto che riceve soltanto (risparmio, deposito) ha in positivo soldi che entrano davvero: che è un conto lo dicono il saldo a ogni riga o la testa
            let testa = normalizza(righe.prefix(m.righeDaSaltare + 1).joined().joined(separator: " "))
            let conto = colonna(["saldo", "balance", "kontostand"]) != nil
                || Classificatore.contiene(testa, ["iban", "kontoauszug", "kontonummer", "conto corrente", "conto deposito"]) && !["carta", "card", "karte"].contains { testa.contains($0) }
            // con pochi acquisti e qualche rimborso lo dice il pagamento mensile: su una carta è un'entrata, se è scritto in negativo il segno è al contrario.
            // "ADDEBITO DIRETTO" solo se non c'è altro: con un nome dopo è una bolletta pagata dal conto
            let pagamentoNegativo = dati.contains { r in
                r.indices.contains(c) && r.indices.contains(m.colDescrizione) && (èPagamentoCarta(r[m.colDescrizione]) || !conto && normalizza(r[m.colDescrizione]) == "addebito diretto")
                    && (leggiImporto(r[c], virgolaDecimale: m.virgolaDecimale) ?? 0) < 0
            }
            m.invertiSegno = pagamentoNegativo || !conto && importi.count >= 5 && Double(importi.filter { $0 > 0 }.count) >= 0.8 * Double(importi.count)
        }
        return m
    }

    /// La riga con cui l'estratto di una carta scrive il pagamento del mese prima.
    static func èPagamentoCarta(_ descrizione: String) -> Bool {
        Classificatore.contiene(normalizza(descrizione), ["addebito in c c salvo buon fine", "pagamento ricevuto", "payment received", "einzahlung", "ihre zahlung"])
    }

    // MARK: Applicazione

    /// Movimenti letti con la mappatura. Le righe senza data o importo validi (saldi, totali) si saltano,
    /// come quelle annullate/in sospeso se il file ha una colonna di stato ("State" negli export di alcune banche online).
    static func applica(_ m: Mappatura, righe: [[String]]) -> [Riga] {
        guard righe.count > m.righeDaSaltare else { return [] }
        let intestazione = righe[m.righeDaSaltare].map(normalizza)
        let colStato = intestazione.firstIndex { ["state", "status", "contabilizzazione"].contains($0) || $0.hasPrefix("stato") }
        let colDettaglio = intestazione.firstIndex(of: "dettagli completi")
        // la valuta della riga; se la colonna scelta è già il controvalore in euro, quella è la valuta dell'acquisto e non conta
        let inEuro = m.colImporto.map { i in ["eur", "euro", "controvalore"].contains { intestazione.indices.contains(i) && intestazione[i].contains($0) } } ?? false
        let colonneValuta = inEuro ? [] : intestazione.indices.filter { ["valuta", "currency", "divisa", "moneta", "wahrung", "debit currency", "credit currency"].contains(intestazione[$0]) }
        // commissione in una colonna a parte ("Fee"): non è dentro l'importo, diventa un movimento suo
        let colCommissione = intestazione.indices.first { $0 != m.colImporto && ["fee", "fees commission", "commissione", "commissioni", "costo", "gebuhr"].contains(intestazione[$0]) }
        let statiEsclusi = ["reverted", "declined", "failed", "pending", "annullato", "annullata", "rifiutato", "rifiutata", "in sospeso", "in attesa", "autorizzato", "autorizzata",
                            "non contabilizzato", "non contabilizzata", "da contabilizzare", "vorgemerkt", "ausstehend", "storniert"]
        var risultato: [Riga] = []
        for r in righe.dropFirst(m.righeDaSaltare + 1) {
            func cella(_ i: Int?) -> String { i.flatMap { r.indices.contains($0) ? r[$0] : nil } ?? "" }
            if let colStato, Classificatore.contiene(normalizza(cella(colStato)), statiEsclusi) { continue }   // anche "OPERAZIONE ANNULLATA"
            guard let data = leggiData(cella(m.colData), formato: m.formatoData) else { continue }
            var importo: Double
            if let c = m.colImporto {
                guard let v = leggiImporto(cella(c), virgolaDecimale: m.virgolaDecimale) else { continue }
                importo = v
            } else {
                let dare = leggiImporto(cella(m.colAddebito), virgolaDecimale: m.virgolaDecimale)
                let avere = leggiImporto(cella(m.colAccredito), virgolaDecimale: m.virgolaDecimale)
                guard dare != nil || avere != nil else { continue }
                importo = abs(avere ?? 0) - abs(dare ?? 0)
            }
            if m.invertiSegno { importo = -importo }
            let descrizione = cella(m.colDescrizione).replacingOccurrences(of: "\n", with: " ")
            if èSaldo(descrizione) { continue }
            let valuta = colonneValuta.lazy.map { cella($0).uppercased() }.first { $0.wholeMatch(of: #/[A-Z]{3}/#) != nil }
            if importo != 0 { risultato.append(Riga(data: data, descrizione: descrizione, importo: importo.centesimi, dettaglio: mestiere(cella(colDettaglio)), valuta: valuta)) }
            if let c = colCommissione, let f = leggiImporto(cella(c), virgolaDecimale: m.virgolaDecimale), f != 0 {
                // "Commissione: …" la manda in Commissioni bancarie (parole chiave del Classificatore)
                risultato.append(Riga(data: data, descrizione: "Commissione: " + descrizione, importo: -abs(f).centesimi, valuta: valuta))
            }
        }
        return risultato
    }

    /// Il testo accanto a un acquisto è un tipo di esercente ("Fast Food"), non un cambio, un importo o un codice.
    private static func mestiere(_ s: String) -> String { s.contains(where: \.isNumber) || s == s.uppercased() ? "" : s }

    private static let saldiIniziali = ["saldo iniziale", "saldo precedente", "saldo riportato", "riporto", "opening balance", "anfangssaldo", "eroffnungssaldo", "saldovortrag", "alter saldo"]
    private static let saldiFinali = ["saldo finale", "saldo contabile", "saldo attuale", "nuovo saldo", "importo totale attuale", "closing balance", "schlusssaldo", "endsaldo", "neuer saldo",
                                      "saldo zu ihren gunsten", "saldo zu unseren gunsten", "saldo zu ihren lasten"]
    /// "Saldo al 31.12.2026", "Saldo per 31.12.2026", "Kontostand": il primo che si incontra è quello di partenza, il secondo quello di arrivo.
    /// "SALDO AL IDRAULICO" è un pagamento.
    private static func èSaldoDelGiorno(_ n: String) -> Bool { n.contains(#/^(?:saldo (?:al|per)(?:$| \d{1,2} (?:\d{1,2}\b|\p{L}{3,10} \d{4}))|kontostand\b)/#) }

    private static func comincia(_ normalizzata: String, _ frasi: [String]) -> Bool { frasi.contains { normalizzata == $0 || normalizzata.hasPrefix($0 + " ") } }

    /// Righe di saldo o di totale che alcune banche scrivono con una data: non sono movimenti.
    static func èSaldo(_ descrizione: String) -> Bool {
        let n = normalizza(descrizione)
        return n == "saldo" || èSaldoDelGiorno(n) || comincia(n, saldiIniziali + saldiFinali + ["saldo disponibile", "totale", "totali", "umsatztotal", "importo dovuto", "importo minimo"])
    }

    /// Saldo iniziale e finale scritti fuori dai movimenti ("Saldo precedente,798.02"), col segno dell'app. Valgono solo se tornano con le righe:
    /// c'è chi scrive il debito di una carta in positivo, e un numero che non si può controllare non serve.
    static func saldi(_ m: Mappatura, righe: [[String]], movimenti: [Riga]) -> (iniziale: Double, finale: Double)? {
        func saldo(_ frasi: [String]) -> Double? {
            for r in righe {
                guard let i = r.firstIndex(where: { comincia(normalizza($0), frasi) }) else { continue }
                if let v = r[(i + 1)...].lazy.filter({ leggiData($0, formato: m.formatoData) == nil }).compactMap({ leggiImporto($0, virgolaDecimale: m.virgolaDecimale) }).first { return v }
            }
            return nil
        }
        guard let iniziale = saldo(saldiIniziali), let finale = saldo(saldiFinali) else { return nil }
        let somma = movimenti.reduce(0) { $0 + $1.importo }
        return [1.0, -1].map { (iniziale * $0, finale * $0) }.first { ($0.1 - $0.0 - somma).centesimi == 0 }
    }

    /// Quante righe dopo l'intestazione hanno una data o un importo scritti ma non leggibili con questa mappatura
    /// (formato della data sbagliato, importo con del testo): l'utente deve saperlo prima di importare.
    static func righeNonLette(_ m: Mappatura, righe: [[String]]) -> Int {
        guard righe.count > m.righeDaSaltare else { return 0 }
        return righe.dropFirst(m.righeDaSaltare + 1).filter { r in
            func cella(_ i: Int?) -> String { i.flatMap { r.indices.contains($0) ? r[$0] : nil } ?? "" }
            let data = cella(m.colData)
            guard data.first?.isNumber == true else { return false }   // righe senza data: totali, note
            guard leggiData(data, formato: m.formatoData) != nil else { return true }
            let importi = (m.colImporto.map { [$0] } ?? [m.colAddebito, m.colAccredito].compactMap { $0 }).map { cella($0) }.filter { !$0.isEmpty && $0 != "-" }
            return !importi.isEmpty && importi.allSatisfy { leggiImporto($0, virgolaDecimale: m.virgolaDecimale) == nil }
        }.count
    }

    private static let valute: Set<String> = ["EUR", "CHF", "USD", "GBP", "JPY", "SEK", "NOK", "DKK", "PLN", "CZK", "HUF", "CAD", "AUD"]

    /// "1.234,56" / "1234.56" / "45,20-" / "(12,00)" / "€ -3,50" / "CHF 45.20" / "12,30 DR". `virgolaDecimale` decide l'ambiguità di "1.234": una o due
    /// cifre dopo l'ultimo segno sono centesimi comunque, "92.50" non è mai 9250.
    static func leggiImporto(_ s: String, virgolaDecimale: Bool) -> Double? {
        var t = s.replacingOccurrences(of: "\u{2212}", with: "-").trimmingCharacters(in: .whitespaces)
        var negativo = false
        if t.hasSuffix("-") { negativo = true; t.removeLast() }
        if t.hasPrefix("("), t.hasSuffix(")") { negativo = true; t = String(t.dropFirst().dropLast()) }
        t = t.filter { "0123456789,.-+".contains($0) }
        guard t.contains(where: \.isNumber) else { return nil }
        // lettere ammesse: un codice valuta e CR/DR in coda (DR = dare). Con altro testo non è un importo (es. una descrizione con cifre)
        var lettere = s.filter(\.isLetter).uppercased()
        if lettere.hasSuffix("DR") { negativo = true; lettere.removeLast(2) } else if lettere.hasSuffix("CR") { lettere.removeLast(2) }
        guard lettere.isEmpty || valute.contains(lettere) else { return nil }
        let coda = t.reversed().prefix(while: \.isNumber).count, segno = t.dropLast(coda).last
        if (1...2).contains(coda) && (segno == "," || segno == ".") ? segno == "," : virgolaDecimale {
            t = t.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        } else {
            t = t.replacingOccurrences(of: ",", with: "")
        }
        guard let v = Double(t), abs(v) < 1e12 else { return nil }   // un numero assurdo non è un importo
        return negativo ? -abs(v) : v
    }

    /// Legge solo la parte di data ("2026-10-03 09:12:44" → 3 ottobre). Anni plausibili soltanto.
    static func leggiData(_ s: String, formato: String) -> Date? {
        if let d = dataConMese(s) { return d }
        let parte = s.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == " " || $0 == "T" }).first.map(String.init) ?? ""
        guard parte.count >= 6, parte.count <= 10 else { return nil }
        let f = formatoData(formato)
        f.isLenient = false
        guard let d = f.date(from: parte) else { return nil }
        let anno = calendario.component(.year, from: d)
        return (1990...2100).contains(anno) ? d : nil
    }

    private static let mesi: [String: Int] = ["gen": 1, "jan": 1, "feb": 2, "mar": 3, "apr": 4, "mag": 5, "may": 5, "mai": 5, "giu": 6, "jun": 6, "lug": 7, "jul": 7,
                                              "ago": 8, "aug": 8, "set": 9, "sep": 9, "ott": 10, "oct": 10, "okt": 10, "nov": 11, "dic": 12, "dec": 12, "dez": 12]

    /// "31-dic-2026", "31 dic 2026", "31. Dez. 2026": giorno, mese a lettere (italiano, inglese, tedesco), anno. Vale con ogni formato.
    private static func dataConMese(_ s: String) -> Date? {
        guard let m = s.firstMatch(of: #/^\s*(\d{1,2})[\s.\-\/]+(\p{L}{3,10})\.?[\s.\-\/,]+(\d{4}|\d{2})(?!\d)/#),
              let giorno = Int(m.output.1), var anno = Int(m.output.3),
              let mese = mesi[String(normalizza(String(m.output.2)).prefix(3))] else { return nil }
        if anno < 100 { anno += 2000 }
        guard (1990...2100).contains(anno), let d = calendario.date(from: DateComponents(year: anno, month: mese, day: giorno)),
              calendario.component(.day, from: d) == giorno else { return nil }
        return d
    }

    // MARK: PDF

    /// Una parola col suo posto sulla pagina, che ha lo zero in basso.
    struct Parola { let r: CGRect; let testo: String }

    /// Nell'ordine di PDFKit. `selection(for:)` e non `characterBounds(at:)`: quello conta i caratteri senza gli a capo e va fuori posto.
    static func parole(_ pagina: PDFPage) -> [Parola] {
        guard let testo = pagina.string else { return [] }
        return testo.split(whereSeparator: \.isWhitespace).compactMap { p in
            pagina.selection(for: NSRange(p.startIndex..<p.endIndex, in: testo)).map { $0.bounds(for: pagina) }.flatMap { $0.width > 0 ? Parola(r: $0, testo: String(p)) : nil }
        }
    }

    /// Le righe come si vedono sulla pagina. `PDFPage.string` legge a colonne e stacca gli importi dalle descrizioni: qui le parole si
    /// raggruppano per altezza e si ordinano da sinistra a destra. Un vuoto largo (tra due colonne, tra negozio e città) resta doppio.
    static func righeVisive(_ pagina: PDFPage) -> String {
        guard let testo = pagina.string else { return "" }
        return listaMovimenti(testo) ?? righeVisive(parole(pagina))
    }

    static func righeVisive(_ parole: [Parola]) -> String {
        var righe: [[Parola]] = []
        for p in parole.sorted(by: { $0.r.minY > $1.r.minY }) {   // dalla cima della pagina
            if let ultima = righe.last?.first?.r, ultima.minY - p.r.minY < 0.4 * min(ultima.height, p.r.height) { righe[righe.count - 1].append(p) } else { righe.append([p]) }
        }
        var colonna: CGFloat?   // dove comincia la descrizione dell'ultimo movimento: ciò che la continua sta sotto, allineato, e si segna con un tab
        return righe.map { r in
            let riga = r.sorted { $0.r.minX < $1.r.minX }, altezza = r[0].r.height
            func èData(_ p: String) -> Bool { p.wholeMatch(of: #/\d{1,2}[\/.\-]\d{1,2}[\/.\-]?(?:\d{4}|\d{2})?/#) != nil }
            if èData(riga[0].testo) { colonna = riga.first { !èData($0.testo) }?.r.minX }
            var s = colonna.map { abs($0 - riga[0].r.minX) < 2 } == true ? "\t" : "", fine: CGFloat = 0
            for p in riga {
                let vuoto = p.r.minX - fine   // "08 . 04 . 26" spezzato da PDFKit torna una data
                if !s.isEmpty, vuoto > 0.15 * altezza { s += vuoto > 0.9 * altezza ? "  " : " " }
                s += p.testo
                fine = p.r.maxX
            }
            return s
        }.joined(separator: "\n")
    }

    /// Con un tetto a ogni casella: senza, una pagina piena di date e senza importi si scorrerebbe tutta per ognuna.
    private static let reLista = #/(\d{2}\.\d{2}\.\d{4})\s(.{1,420}?)\s€\s?(-?[\d.]{1,12},\d{2})/#.dotMatchesNewlines()

    /// La «Lista movimenti» di certe banche è una tabella: ciò che va a capo finisce sopra e sotto la data, e per altezza si mescolerebbe. Qui
    /// l'ordine di PDFKit, una casella dopo l'altra, è quello giusto: data, operazione, contabilizzata o no, categoria della banca, importo.
    /// L'intestazione è solo sulla prima pagina: il formato si riconosce perché ogni importo chiude un movimento e il prossimo comincia subito dopo.
    /// Le operazioni non ancora contabilizzate torneranno, magari con un'altra data: restano fuori.
    static func listaMovimenti(_ grezzo: String) -> String? {
        // uno spazio solo tra le parole: con migliaia di fila la ricerca non finirebbe più
        let testo = grezzo.replacing(#/\s+/#) { $0.output.contains(where: \.isNewline) ? "\n" : " " }, righe = testo.matches(of: reLista)
        guard let prima = righe.first, !prima.output.2.contains(#/\d{2}\.\d{2}\.\d{4}/#), righe.count == testo.matches(of: #/€\s?-?[\d.]{1,12},\d{2}/#).count,
              zip(righe, righe.dropFirst()).allSatisfy({ testo[$0.range.upperBound..<$1.range.lowerBound].allSatisfy(\.isWhitespace) }) else { return nil }
        var lette = [String(testo[..<prima.range.lowerBound])]
        for r in righe {
            // SI o NO è l'ultimo prima della categoria: «BAR NO STOP» è un nome, e la sua riga sparirebbe
            let parole = r.output.2.split(whereSeparator: \.isWhitespace)
            guard let i = parole.lastIndex(where: { $0 == "SI" || $0 == "NO" }) else { return nil }
            if parole[i] == "SI" { lette.append("\(r.output.1)  \(parole[..<i].joined(separator: " "))  \(r.output.3)  \(parole[(i + 1)...].joined(separator: " "))") }
        }
        return lette.joined(separator: "\n")
    }

    // MARK: Testo di un estratto (PDF, o testo senza colonne)

    private static let reData = #/^\s*(\d{1,2})[\/.\-](\d{1,2})[\/.\-](\d{4}|\d{2})(?!\d)/#
    /// "03/11": c'è chi scrive l'anno solo in testa.
    private static let reDataBreve = #/^\s*(\d{1,2})[\/.](\d{1,2})\.?(?=\s)/#
    /// "01.01.2027 - 31.01.2027", o la data di stampa da sola: è ancora la testa, non il primo movimento.
    private static let reSoloDate = #/(?i)^\s*\d{1,2}[\/.]\d{1,2}[\/.]\d{4}\s*(?:$|(?:-|–|al?|bis|to)\s*\d{1,2}[\/.]\d{1,2}[\/.]\d{4})/#
    private static let rePeriodo = #/(?i)(\d{1,2}[\/.]\d{1,2}[\/.]\d{4}|\d{1,2} \p{L}{3,10},? \d{4})\s*(?:-|–|al?|bis|to)\s*(\d{1,2}[\/.]\d{1,2}[\/.]\d{4}|\d{1,2} \p{L}{3,10},? \d{4})/#
    private static let reChiusura = #/(?i)\b(?:al|del|vom|kontoauszug (?:bis|per))[\s:]{1,3}(\d{1,2}[\/.]\d{1,2}[\/.](?:\d{4}|\d{2}))(?!\d)/#
    private static let reCifre = #/[xX*•]{2}[\sxX*•\-]{0,40}(\d{4,5})(?!\d)/#
    /// "Kontonummer: 123.456-7 890", "Numero di conto 123456789".
    private static let reNumeroConto = #/(?i)\b(?:kontonummer|konto-?nr\.?|numero (?:di )?conto|account number)[\s:]{1,3}(?:[A-Z]{1,2} )?(\d[\d.\-\/ ]{4,24}\d)/#
    /// "DIVISA EUR", "Kontowährung: CHF", "Privatkonto CHF"; sopra le colonne "Saldo in (CHF)", "Belastungsbetrag (CHF)", "Addebiti (CHF)".
    private static let reValuta = #/(?i)(?:\b(?:divisa|valuta|währung|kontowährung|currency|conto|saldo|importo|addebit[oi]|accredit[oi]|belastung|gutschrift|lastschrift)|konto|auszug|betrag)(?:\s+in)?[\s:(]{1,6}(EUR|CHF|USD|GBP)\b/#
    private static let reSigla = #/\b(?:EUR|CHF|USD|GBP)\b/#
    private static let reIBAN = #/(?:IT|SM)\d{2}[A-Z]\d{10}[A-Z0-9]{12}|(?:CH|LI)\d{7}[A-Z0-9]{12}/#
    /// American Express: saldo precedente - accrediti + addebiti = saldo attuale.
    private static let reRiepilogo = #/(-?\d[\d.]*,\d{2})\s*-\s*\d[\d.]*,\d{2}\s*\+\s*\d[\d.]*,\d{2}\s*=\s*(-?\d[\d.]*,\d{2})/#
    // dopo un importo non c'è mai un punto ("31.12." è una data) né un % ("2.00 %" è un tasso)
    private static let conVirgola = #/([\-+]\s?)?(\d{1,3}(?:[.'’]\d{3})+|\d{1,12}),(\d{2})(?!\d|,\d|\s?%)([\-+])?/#
    private static let conPunto = #/([\-+]\s?)?(\d{1,3}(?:[,'’]\d{3})+|\d{1,12})\.(\d{2})(?!\d|\.|\s?%)([\-+])?/#

    private struct Importo { let valore: Double; let segno: String; let intervallo: Range<Substring.Index> }

    /// Gli importi di una riga. La virgola o il punto: quello che l'estratto usa di più, così "ORE 12.30", "02.11.26" e un importo in dollari
    /// scritto "58.41" non passano per euro.
    private static func importi(_ s: Substring, virgola: Bool) -> [Importo] {
        s.matches(of: virgola ? conVirgola : conPunto).compactMap { m in
            // non la coda di una data o di un codice
            let inizio = m.output.2.startIndex
            guard inizio == s.startIndex || !"0123456789.,/".contains(s[s.index(before: inizio)]),
                  let v = Double(m.output.2.filter(\.isNumber) + "." + m.output.3), v < 1e12 else { return nil }
            return Importo(valore: v, segno: String((m.output.1 ?? m.output.4 ?? "").filter { "+-".contains($0) }), intervallo: m.range)
        }
    }

    private static func usaVirgola(_ testo: String) -> Bool {
        let t = testo.replacing(#/\d{1,2}[\/.\-]\d{1,2}[\/.\-]\d{2,4}/#, with: " ")   // "25.11.26" non è un importo
        return t.matches(of: #/\d,\d{2}(?!\d)/#).count >= t.matches(of: #/\d\.\d{2}(?!\d)/#).count
    }

    /// Un giorno scritto in testa a un estratto: "15.12.2026", "21 Dic, 2026".
    private static func giorno(_ s: Substring, formato: String = "dd/MM/yyyy") -> Date? {
        let s = String(s.replacing("/", with: ".").replacing(",", with: ""))
        return leggiData(s, formato: (formato == "MM/dd/yyyy" ? "MM.dd." : "dd.MM.") + (s.contains(#/\.\d{2}$/#) ? "yy" : "yyyy"))
    }

    /// La valuta del conto: scritta in testa, o davanti ai saldi.
    static func valuta(_ testa: String, _ linee: [String] = []) -> String? {
        if let m = testa.firstMatch(of: reValuta) { return m.output.1.uppercased() }
        let nominate = Set(testa.matches(of: reSigla).map { String($0.output) })
        if nominate.count == 1 { return nominate.first }
        for r in linee where r.contains(reSigla) && èSaldo(String(conData(r, breveFinoA: nil)?.resto ?? r[...])) { return r.firstMatch(of: reSigla).map { String($0.output) } }
        return nil
    }

    /// Un estratto in righe di testo: ogni movimento comincia con una data e ha un importo con due decimali. Le carte di credito scrivono gli
    /// acquisti senza segno, e gli accrediti col "-" oppure con "CR" sotto l'importo. Negli estratti di una banca il segno, se non è scritto, si
    /// deduce dalle parole.
    /// `formato`: come sono scritte le date, se si sa ("06/21/2027 - 07/20/2027").
    static func leggi(_ testo: String, formato: String = "dd/MM/yyyy") -> Estratto {
        // il segno meno tipografico, e i disegnini davanti a certe righe. Una riga di un estratto non è mai così lunga: un file fatto apposta non deve
        // tenere occupata l'app
        let linee = testo.replacing("\u{2212}", with: "-").replacing("\u{FFFC}", with: " ").components(separatedBy: .newlines).map { $0.utf8.count > 1_000 ? String($0.prefix(1_000)) : $0 }
        var e = Estratto()
        let virgola = usaVirgola(testo)
        let testa = linee.prefix(200).prefix { !$0.contains(reData) && !($0.contains(reDataBreve) && !importi($0[...], virgola: virgola).isEmpty) || $0.contains(reSoloDate) }.joined(separator: "\n"), titolo = normalizza(testa)
        // il nome da solo non basta: nell'estratto di una banca può essere un addebito, per questo si guarda solo la testa
        e.emittente = titolo.contains("american express") || titolo.contains("americanexpress") ? "American Express" : titolo.contains("advanzia") ? "Advanzia" : ""
        e.cifre = testa.firstMatch(of: reCifre).map { String($0.output.1) } ?? ""
        // il suo, se in testa ce n'è uno solo e le cifre di controllo tornano: decide su quale conto va, e quali bonifici sono tra conti propri
        let iban = Set(testa.filter { !$0.isWhitespace }.matches(of: reIBAN).map { String($0.output) }.filter(Classificatore.ibanValido))
        e.iban = e.emittente.isEmpty && iban.count == 1 ? iban.first : nil
        // due conti della stessa banca danno file uguali: senza IBAN li distingue il loro numero
        if e.cifre.isEmpty, e.iban == nil, let n = testa.firstMatch(of: reNumeroConto) { e.cifre = n.output.1.filter(\.isNumber) }
        e.carta = Classificatore.contiene(titolo, ["carta di credito", "credit card", "kreditkarte", "kreditkarten", "kreditkartenabrechnung", "kartenabrechnung"])
        if e.carta, e.emittente.isEmpty, normalizza(testo).contains("advanzia bank") { e.emittente = "Advanzia" }   // si firma solo in fondo, dove dice come pagare
        if let p = testa.firstMatch(of: rePeriodo) { e.dal = giorno(p.output.1, formato: formato); e.al = giorno(p.output.2, formato: formato) }
        if e.al == nil { e.al = testa.firstMatch(of: reChiusura).flatMap { giorno($0.output.1, formato: formato) } }

        e.valuta = valuta(testa, linee)

        if !e.emittente.isEmpty { leggiCarta(linee, virgola: virgola, in: &e); return conValuta(e) }

        // Banca. Di solito il primo importo è il movimento e l'ultimo il saldo; se i saldi stampati dicono che si legge in un altro modo, vale quello.
        // Le date senza anno si provano solo se quelle intere non ci sono
        let conto = !["carta", "card", "karte"].contains { titolo.contains($0) }
        var prove: [(estratto: Estratto, tornano: Int)] = []
        for breve in [false, true] where breve == false || (prove.allSatisfy(\.estratto.righe.isEmpty) && e.al != nil) {
            for scelta in 0...2 { prove.append(leggiBanca(linee, virgola: virgola, breve: breve, scelta: scelta, conto: conto, da: e)) }
        }
        let piene = prove.filter { !$0.estratto.righe.isEmpty }
        var letto = (piene.first { $0.estratto.quadra == true } ?? piene.max { $0.tornano < $1.tornano })?.estratto ?? e
        if e.carta, letto.quadra == true { letto.carta = false }   // i saldi tornano come in un conto: la carta è solo nominata
        else if e.carta {
            // una carta di chi non si sa: gli acquisti non hanno segno e il meno è un accredito, come il pagamento del mese. Se il meno ce l'hanno
            // quasi tutte le righe è scritta come un conto
            var c = e
            leggiCarta(linee, virgola: virgola, in: &c)
            let comeCarta = c.righe.first { èPagamentoCarta($0.descrizione) }.map { $0.importo > 0 } ?? (c.righe.count { $0.importo > 0 } * 2 <= c.righe.count)
            if c.quadra != true { (c.saldoIniziale, c.saldoFinale, c.sospette) = (nil, nil, []) }   // il numero prima del primo acquisto può essere il fido
            if !c.righe.isEmpty, c.quadra == true || comeCarta { letto = c }
        }
        return conValuta(letto)
    }

    /// Le righe che non dicono la loro valuta hanno quella dell'estratto.
    static func conValuta(_ e: Estratto) -> Estratto {
        var e = e
        for i in e.righe.indices where e.righe[i].valuta == nil { e.righe[i].valuta = e.valuta }
        return e
    }

    /// Data in testa alla riga e ciò che segue. Le date possono essere due o tre (contabile, valuta, disponibile), in qualunque ordine: l'acquisto è
    /// del giorno più vecchio, se è credibile.
    private static func conData(_ riga: String, breveFinoA al: Date?) -> (data: Date, resto: Substring)? {
        var giorni: [Date] = [], resto = riga[...]
        while giorni.count < 3, let d = resto.firstMatch(of: reData), let data = leggiData("\(d.output.1).\(d.output.2).\(d.output.3)", formato: d.output.3.count == 4 ? "dd.MM.yyyy" : "dd.MM.yy") {
            giorni.append(data)
            resto = resto[d.range.upperBound...]
        }
        if let prima = giorni.first { return (giorni.filter { $0 <= prima && $0 >= prima.aggiungendo(giorni: -15) }.min() ?? prima, resto) }
        if riga.contains(reData) { return nil }
        guard let al, let d = riga.firstMatch(of: reDataBreve), let g = Int(d.output.1), let m = Int(d.output.2) else { return nil }
        // l'anno della chiusura, o quello prima se il giorno verrebbe dopo
        guard let data = [al.anno, al.anno - 1].lazy.compactMap({ leggiData("\(g).\(m).\($0)", formato: "dd.MM.yyyy") }).first(where: { $0 <= al }) else { return nil }
        resto = riga[d.range.upperBound...]
        return (data, resto.firstMatch(of: reDataBreve).map { resto[$0.range.upperBound...] } ?? resto)
    }

    private static func leggiCarta(_ linee: [String], virgola: Bool, in e: inout Estratto) {
        var partenza: Double?      // l'importo dell'ultima riga prima del primo movimento
        var prelievi = false       // American Express: sezione "Prelievo di contanti a mezzo ATM", le righe non lo ripetono
        for (i, riga) in linee.enumerated() {
            guard let d = conData(riga, breveFinoA: nil) else {
                if e.righe.isEmpty { partenza = importi(riga[...], virgola: virgola).last.map { $0.segno == "-" ? -$0.valore : $0.valore } }
                let titolo = normalizza(riga)
                if !e.righe.isEmpty, e.saldoFinale == nil, comincia(titolo, saldiFinali), let v = importi(riga[...], virgola: virgola).last { e.saldoFinale = v.segno == "-" ? v.valore : -v.valore }
                if titolo.hasPrefix("prelievo di contanti") { prelievi = true } else if ["nuovi addebiti", "interessi altri", "totale"].contains(where: titolo.hasPrefix) { prelievi = false }
                continue
            }
            // l'importo in euro è l'ultimo: prima può esserci quello nella valuta dell'acquisto
            let trovati = importi(d.resto, virgola: virgola)
            guard let imp = trovati.last, let primo = trovati.first, imp.valore != 0 else { continue }
            // "STEAM GAMES - USD 24,99 (CAMBIO 1,1730) BELLEVUE 21,30" → "STEAM GAMES"
            let descrizione = d.resto[..<primo.intervallo.lowerBound].replacing(#/\s+-\s+[A-Z]{3}\s*$/#, with: "").trimmingCharacters(in: .whitespaces)
            guard !descrizione.isEmpty else { e.sospette.append(riga); continue }
            if èSaldo(descrizione) {
                if e.righe.isEmpty { partenza = imp.valore } else { e.saldoFinale = imp.segno == "-" ? imp.valore : -imp.valore }
                continue
            }
            // "CR" sta sotto l'importo, anche dopo le righe piccole: si guarda fino al movimento o al totale successivo
            let sotto = linee[(i + 1)...].prefix { !$0.contains(reData) && !normalizza($0).hasPrefix("totale") }.map { $0.trimmingCharacters(in: .whitespaces) }
            let accredito = imp.segno == "-" || ([String(d.resto[imp.intervallo.upperBound...])] + sotto).contains { $0.split(separator: " ").last == "CR" }
            let accanto = sotto.first.map { $0.hasSuffix("CR") ? String($0.dropLast(2)).trimmingCharacters(in: .whitespaces) : $0 } ?? ""
            e.righe.append(Riga(data: d.data, descrizione: (prelievi ? "Prelievo contanti " : "") + descrizione, importo: accredito ? imp.valore : -imp.valore, dettaglio: mestiere(accanto)))
        }
        if let r = linee.joined(separator: "\n").firstMatch(of: reRiepilogo), let prima = leggiImporto(String(r.output.1), virgolaDecimale: true), let ora = leggiImporto(String(r.output.2), virgolaDecimale: true) {
            (e.saldoIniziale, e.saldoFinale) = (-prima, -ora)
        } else if let partenza {
            e.saldoIniziale = -partenza
            // il saldo finale con la data, comunque si chiami: è la riga che chiude il conto col saldo di partenza
            if e.saldoFinale == nil, e.righe.count > 1, let ultima = e.righe.last, e.righe.dropLast().reduce(-partenza, { $0 + $1.importo }).centesimi == ultima.importo {
                e.righe.removeLast()
                e.saldoFinale = ultima.importo
            }
        }
        // i saldi non tornano: una riga con la cifra che manca, rimasta senza data, è la prima da guardare
        if let d = e.differenza(e.righe.map(\.importo)), d != 0 {
            e.sospette += linee.filter { r in conData(r, breveFinoA: nil) == nil && !èSaldo(r) && importi(r[...], virgola: virgola).contains { $0.valore == abs(d) } }.map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }

    /// Le righe che continuano la descrizione di un movimento: fino al prossimo, a un importo o al fondo della pagina.
    private static func seguito(_ linee: ArraySlice<String>, virgola: Bool) -> [String] {
        Array(linee.prefix(3).prefix { r in !r.contains(reData) && importi(r[...], virgola: virgola).isEmpty && !r.contains(#/(?i)\b(?:pag(?:ina|\.)|seite|page)\s*\d|;.*;/#) })
    }

    /// `scelta`: quale importo della riga è il movimento. 0 = il primo, 1 = l'ultimo, 2 = il penultimo. `conto`: in testa non si parla di carte.
    /// Dice anche quante volte il saldo accanto torna da un movimento all'altro.
    private static func leggiBanca(_ linee: [String], virgola: Bool, breve: Bool, scelta: Int, conto: Bool, da vuoto: Estratto) -> (estratto: Estratto, tornano: Int) {
        var e = vuoto, conMeno = 0, senzaSegno: Set<Int> = []
        var dopo: [Double?] = []   // il saldo stampato accanto a ogni movimento, se c'è
        let entrate = ["accredito", "stipendio", "a vostro favore", "a tuo favore", "bonifico ricevuto", "rimborso", "versamento", "interessi creditori", "storno", "gutschrift", "zahlungseingang", "einzahlung", "habenzins", "lohn"]
        let uscite = ["pagamento", "addebito", "prelievo", "commission", "canone", "bollo", "einkauf", "belastung", "lastschrift", "bezug", "gebuhr"]
        /// Il segno di ciò che non ce l'ha: lo dice il saldo accanto, da un movimento all'altro; se no le parole. Se le uscite hanno il meno (quasi
        /// tutte, o in un conto anche una sola, quando fra le altre nessuna si chiama uscita), ciò che non ce l'ha entra.
        func conSegni() -> (estratto: Estratto, tornano: Int) {
            var x = e
            func dice(_ i: Int, _ parole: [String]) -> Bool { let n = normalizza(x.righe[i].descrizione); return parole.contains { n.contains($0) } }
            let colMeno = conMeno * 2 >= x.righe.count || conto && conMeno > 0 && !senzaSegno.contains { dice($0, uscite) }
            for i in senzaSegno where colMeno || dice(i, entrate) { x.righe[i].importo = abs(x.righe[i].importo) }
            func scorri(_ ordine: [Int]) -> (estratto: Estratto, tornano: Int) {
                var y = x, saldo = x.saldoIniziale, gruppo: [Int] = [], tornano = 0
                for i in ordine {
                    gruppo.append(i)
                    guard let nuovo = dopo[i] else { continue }
                    // c'è chi stampa il saldo solo all'ultimo movimento del giorno: si cambiano meno segni possibile finché torna
                    let incerti = gruppo.filter(senzaSegno.contains)
                    if let prima = saldo, incerti.count <= 12 {
                        let manca = nuovo - prima - gruppo.reduce(0) { $0 + y.righe[$1].importo }
                        let scelte = (0..<(1 << incerti.count)).filter { s in
                            abs(incerti.indices.reduce(0) { s >> $1 & 1 == 1 ? $0 - 2 * y.righe[incerti[$1]].importo : $0 } - manca) < 0.005
                        }
                        if let s = scelte.min(by: { $0.nonzeroBitCount < $1.nonzeroBitCount }) {
                            tornano += 1
                            for k in incerti.indices where s >> k & 1 == 1 { y.righe[incerti[k]].importo.negate() }
                        }
                    }
                    (saldo, gruppo) = (nuovo, [])
                }
                return (y, tornano)
            }
            // gli elenchi scaricati dal sito della banca cominciano dal più recente: lì i saldi si leggono dal basso. Vale il verso in cui tornano di
            // più, e a pari quello delle date
            let giu = scorri(Array(x.righe.indices)), su = scorri(x.righe.indices.reversed())
            let dalRecente = (x.righe.first?.data ?? .distantPast) > (x.righe.last?.data ?? .distantPast)
            return su.tornano > giu.tornano || su.tornano == giu.tornano && dalRecente ? su : giu
        }
        for (i, riga) in linee.enumerated() {
            let d = conData(riga, breveFinoA: breve ? e.al : nil), resto = d?.resto ?? riga[...]
            let trovati = importi(resto, virgola: virgola).filter { m in   // "USD 24,99" è l'importo nella valuta dell'acquisto, se il conto non è in dollari
                resto[..<m.intervallo.lowerBound].split(separator: " ").last.map { $0 == e.valutaProbabile || !valute.contains(String($0)) } ?? true
            }
            guard let ultimo = trovati.last else { continue }
            var descrizione = resto[..<trovati[0].intervallo.lowerBound].trimmingCharacters(in: .whitespaces), dettaglio = mestiere(resto[ultimo.intervallo.upperBound...].trimmingCharacters(in: .whitespaces))
            // c'è chi scrive la descrizione a destra dell'importo, e la continua sotto
            let aDestra = d != nil && descrizione.isEmpty
            if aDestra {
                dettaglio = ""
                descrizione = ([resto[trovati[0].intervallo.upperBound...].trimmingCharacters(in: .whitespaces)] + seguito(linee[(i + 1)...], virgola: virgola)).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if !descrizione.contains(where: \.isLetter) { if trovati.count == 1 { e.sospette.append(riga) }; continue }   // solo numeri: il riassunto scalare
            }
            let n = normalizza(descrizione), coda = resto[ultimo.intervallo.upperBound...].trimmingCharacters(in: .whitespaces).uppercased()
            let saldo = ultimo.segno == "-" || coda.hasPrefix("DR") || coda.hasPrefix("D ") || ["vostro debito", "zu unseren gunsten", "zu ihren lasten"].contains { n.contains($0) } ? -ultimo.valore : ultimo.valore
            if comincia(n, saldiIniziali) || (èSaldoDelGiorno(n) && e.righe.isEmpty && e.saldoIniziale == nil) {
                if e.saldoIniziale == nil { e.saldoIniziale = saldo }
                if let d, e.dal == nil { let dopo = d.data.aggiungendo(giorni: 1); e.dal = dopo.giorno == 1 ? dopo : d.data }   // il saldo di fine mese apre quello dopo
                continue
            }
            if comincia(n, saldiFinali) || èSaldoDelGiorno(n) {
                e.saldoFinale = saldo
                if !e.righe.isEmpty, conSegni().estratto.quadra == true { break }   // letto tutto: ciò che segue (riassunto scalare, interessi) non sono movimenti
                continue
            }
            guard let d, !èSaldo(descrizione) else { continue }
            guard !descrizione.isEmpty else { e.sospette.append(riga); continue }
            let imp = scelta == 0 ? trovati[0] : trovati[max(0, trovati.count - scelta)]
            guard imp.valore != 0 else { continue }
            // i numeri prima dell'importo sono parte della descrizione: "ORE 14.35 BAR SPORT", "CAMBIO 1,17 NEGOZIO"
            if !aDestra { descrizione = resto[..<imp.intervallo.lowerBound].trimmingCharacters(in: .whitespaces) }
            if breve { descrizione = descrizione.replacing(#/\s+\d{1,2}[\/.]\d{1,2}\.?$/#, with: "") }   // il giorno della valuta: ogni volta sarebbe un negozio diverso
            if imp.segno.isEmpty { senzaSegno.insert(e.righe.count) } else if imp.segno == "-" { conMeno += 1 }
            dopo.append(scelta != 1 && trovati.count > (scelta == 0 ? 1 : 2) ? saldo : nil)
            // il negozio può stare sotto, allineato: "Debit-Einkauf", e nella riga dopo dove
            let sotto = seguito(linee[(i + 1)...], virgola: virgola).prefix { $0.hasPrefix("\t") }.map { $0.trimmingCharacters(in: .whitespaces) }
            e.righe.append(Riga(data: d.data, descrizione: ([descrizione] + sotto).joined(separator: " "), importo: imp.segno == "+" ? imp.valore : -imp.valore, dettaglio: dettaglio))
        }
        return conSegni()
    }

    // MARK: Identificativi

    /// Impronta stabile di un movimento (data, importo, descrizione).
    static func impronta(data: Date, importo: Double, descrizione: String) -> String {
        let testo = "\(formatoData("yyyy-MM-dd").string(from: data))|\(String(format: "%.2f", importo))|\(normalizza(descrizione))"
        return impronta(testo)
    }

    static func impronta(_ testo: String) -> String {
        SHA256.hash(data: Data(testo.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    static func normalizza(_ s: String) -> String { Classificatore.normalizza(s) }
}

#if DEBUG
extension ParserEstratto {
    private static func giorno(_ a: Int, _ m: Int, _ g: Int) -> Date {
        calendario.date(from: DateComponents(year: a, month: m, day: g))!
    }

    static func autoverifica() {
        // banca online: inglese, virgola, punto decimale, data con ora, colonna State
        let online = """
        Type,Product,Started Date,Completed Date,Description,Amount,Fee,Currency,State,Balance
        CARD_PAYMENT,Current,2026-10-02 12:31:07,2026-10-03 09:12:44,Esselunga,-45.20,0.00,EUR,COMPLETED,1254.80
        TOPUP,Current,2026-10-01 08:00:00,2026-10-01 08:00:05,Top-Up by *1234,300.00,0.00,EUR,COMPLETED,1300.00
        CARD_PAYMENT,Current,2026-10-05 19:01:00,,Netflix,-12.99,0.00,EUR,REVERTED,
        ATM,Current,2026-10-06 10:00:00,2026-10-06 10:00:01,"Cash withdrawal at ATM, Milano","-1,000.00",0.00,EUR,COMPLETED,254.80
        EXCHANGE,Current,2026-10-07 09:00:00,2026-10-07 09:00:01,Exchanged to CHF,-200.00,1.50,EUR,COMPLETED,53.30
        """
        let sR = ParserEstratto.separatore(di: online)
        precondition(sR == ",", "separatore banca online: \(sR)")
        let righeR = ParserEstratto.righeCSV(online, separatore: sR)
        let mR = ParserEstratto.proponiMappatura(righe: righeR, separatore: sR)
        precondition(mR.righeDaSaltare == 0 && mR.colData == 2 && mR.colDescrizione == 4 && mR.colImporto == 5, "\(mR)")
        precondition(mR.formatoData == "yyyy-MM-dd" && !mR.virgolaDecimale, "\(mR)")
        let movR = ParserEstratto.applica(mR, righe: righeR)
        precondition(movR.count == 5, "banca online: \(movR)")
        precondition(movR[3].importo == -200 && movR[4].importo == -1.5 && movR[4].descrizione == "Commissione: Exchanged to CHF", "\(movR)")
        precondition(movR[0] == .init(data: giorno(2026, 10, 2), descrizione: "Esselunga", importo: -45.20, valuta: "EUR"), "il giorno dell'acquisto")
        precondition(movR[1].importo == 300)
        precondition(movR[2].importo == -1000 && movR[2].descrizione == "Cash withdrawal at ATM, Milano")
        precondition(ParserEstratto.firma(intestazione: righeR[0]) == "type|product|started date|completed date|description|amount|fee|currency|state|balance")

        // banca italiana: preambolo, ";", dd/MM/yyyy, "1.234,56", colonne Dare/Avere, riga di saldo finale, Windows-1252
        let italiano = """
        Conto corrente n. 1234;;;;
        Intestatario: Mario Rossi - Città;;;;
        ;;;;
        Data contabile;Data valuta;Descrizione;Dare;Avere
        03/11/2026;03/11/2026;PAGAMENTO POS ESSELUNGA MILANO;45,20;
        05/11/2026;05/11/2026;"ACCREDITO STIPENDIO; ACME SPA";;1.850,00
        10/11/2026;10/11/2026;PRELIEVO BANCOMAT;1.234,56;
        ;;Saldo finale;;2.000,00
        """
        let dati = italiano.replacingOccurrences(of: "\n", with: "\r\n").data(using: .windowsCP1252)!
        let testo = ParserEstratto.decodifica(dati)
        precondition(testo.contains("Città"), "decodifica Windows-1252")
        let sI = ParserEstratto.separatore(di: testo)
        precondition(sI == ";")
        let righeI = ParserEstratto.righeCSV(testo, separatore: sI)
        let mI = ParserEstratto.proponiMappatura(righe: righeI, separatore: sI)
        precondition(mI.righeDaSaltare == 2 && mI.colData == 0 && mI.colDescrizione == 2, "\(mI)")
        precondition(mI.colImporto == nil && mI.colAddebito == 3 && mI.colAccredito == 4, "\(mI)")
        precondition(mI.formatoData == "dd/MM/yyyy" && mI.virgolaDecimale, "\(mI)")
        let movI = ParserEstratto.applica(mI, righe: righeI)
        precondition(movI.count == 3, "italiano: \(movI)")
        precondition(movI[0] == .init(data: giorno(2026, 11, 3), descrizione: "PAGAMENTO POS ESSELUNGA MILANO", importo: -45.20))
        precondition(movI[1].importo == 1850 && movI[1].descrizione == "ACCREDITO STIPENDIO; ACME SPA")
        precondition(movI[2].importo == -1234.56)
        var invertita = mI
        invertita.invertiSegno = true
        precondition(ParserEstratto.applica(invertita, righe: righeI)[0].importo == 45.20)

        // importo unico con segno e tab, UTF-8 con BOM
        let tab = "\u{FEFF}Data\tCausale\tImporto\n01/02/2026\tNETFLIX.COM\t-12,99\n02/02/2026\tRIMBORSO\t+5,00\n"
        let testoTab = ParserEstratto.decodifica(Data(tab.utf8))
        let sT = ParserEstratto.separatore(di: testoTab)
        precondition(sT == "\t")
        let righeT = ParserEstratto.righeCSV(testoTab, separatore: sT)
        let mT = ParserEstratto.proponiMappatura(righe: righeT, separatore: sT)
        precondition(ParserEstratto.applica(mT, righe: righeT).map(\.importo) == [-12.99, 5])

        // importi
        precondition(ParserEstratto.leggiImporto("45,20-", virgolaDecimale: true) == -45.20)
        precondition(ParserEstratto.leggiImporto("(12,00)", virgolaDecimale: true) == -12)
        precondition(ParserEstratto.leggiImporto("€ 1.234", virgolaDecimale: true) == 1234)
        precondition(ParserEstratto.leggiImporto("1.234", virgolaDecimale: false) == 1.234)
        precondition(ParserEstratto.leggiImporto("-92.50", virgolaDecimale: true) == -92.5 && ParserEstratto.leggiImporto("1'234,5", virgolaDecimale: false) == 1234.5)
        precondition(ParserEstratto.leggiImporto("CARTA 1234", virgolaDecimale: true) == nil)

        // testo da PDF
        let pdf = """
        ESTRATTO CONTO AL 30/11/2026
        03/11/2026 03/11/2026 PAGAMENTO POS ESSELUNGA 45,20
        05/11/26 ACCREDITO STIPENDIO ACME 1.850,00
        07/11/2026 BONIFICO A MARIO -100,00
        Saldo finale 2.000,00
        """
        let movP = ParserEstratto.leggi(pdf)
        precondition(movP.righe.map(\.importo) == [-45.20, 1850, -100] && movP.saldoFinale == 2_000 && movP.saldoIniziale == nil && movP.quadra == nil && movP.al == giorno(2026, 11, 30), "pdf: \(movP)")
        precondition(movP.righe[0].descrizione == "PAGAMENTO POS ESSELUNGA" && movP.righe[1].data == giorno(2026, 11, 5))

        // banca svizzera in tedesco: Belastung/Gutschrift, apostrofo per le migliaia, date col punto, riga di saldo
        let svizzera = """
        Buchungsdatum;Buchungstext;Belastung;Gutschrift;Valuta;Saldo
        30.10.2026;Saldovortrag;;;30.10.2026;1'300.00
        31.10.2026;Kauf/Dienstleistung vom 30.10.2026 Karten-Nr. 1234 LADEN ZUERICH;45.20;;31.10.2026;1'254.80
        02.11.2026;LOHN ACME AG;;5'850.00;02.11.2026;7'104.80
        03.11.2026;MIETE;1'800.00;;03.11.2026;5'304.80
        """
        let righeS = ParserEstratto.righeCSV(svizzera, separatore: ParserEstratto.separatore(di: svizzera))
        let mS = ParserEstratto.proponiMappatura(righe: righeS, separatore: ";")
        precondition(mS.colData == 0 && mS.colDescrizione == 1 && mS.colAddebito == 2 && mS.colAccredito == 3 && !mS.virgolaDecimale, "svizzera: \(mS)")
        precondition(ParserEstratto.applica(mS, righe: righeS).map(\.importo) == [-45.20, 5850, -1800], "svizzera: \(ParserEstratto.applica(mS, righe: righeS))")
        precondition(ParserEstratto.righeNonLette(mS, righe: righeS) == 0)
        precondition(LetturaMovimento(DatiMovimento(descrizione: "Kauf/Dienstleistung vom 30.10.2026 Karten-Nr. 1234 LADEN ZUERICH", importo: -1)).parole.first == "laden")

        // carta con l'importo nella valuta dell'acquisto e il controvalore in euro: vale la colonna in euro
        let carta = "Data operazione;Data registrazione;Descrizione;Importo originale;Valuta;Cambio;Importo EUR\n01/10/2026;02/10/2026;NEGOZIO ONLINE;50,00;USD;1,08;46,30\n"
        let righeC = ParserEstratto.righeCSV(carta, separatore: ";")
        let mC = ParserEstratto.proponiMappatura(righe: righeC, separatore: ";")
        precondition(mC.colImporto == 6 && ParserEstratto.applica(mC, righe: righeC).map(\.importo) == [46.30], "carta: \(mC)")

        // spesa del 31 registrata il 2: conta il giorno dell'acquisto. Saldi stampati: in fondo col segno, o in testa col debito in positivo
        func conSaldi(_ testo: String) -> (righe: [Riga], saldi: (iniziale: Double, finale: Double)?) {
            let s = separatore(di: testo), r = righeCSV(testo, separatore: s), m = proponiMappatura(righe: r, separatore: s), l = applica(m, righe: r)
            return (l, saldi(m, righe: r, movimenti: l))
        }
        let inFondo = conSaldi("Carta di credito;;;\nSaldo iniziale;0,00;;\nData contabile;Data operazione;Descrizione;Importo EUR\n02/11/2026;31/10/2026;LIDL;-77,52\n03/11/2026;02/11/2026;BAR;-1,20\nSaldo finale;;;-78,72\n")
        precondition(inFondo.righe.map(\.data) == [giorno(2026, 10, 31), giorno(2026, 11, 2)] && inFondo.saldi.map { [$0.iniziale, $0.finale] } == [0, -78.72], "\(inFondo)")
        let inTesta = "Saldo precedente,20.00,\nSaldo attuale,34.00,\nData,Descrizione,Importo\n07/13/2027,NEGOZIO,30.00\n07/14/2027,BAR,4.00\n07/05/2027,ADDEBITO IN C/C SALVO BUON FINE,-20.00\n"
        precondition(conSaldi(inTesta).saldi.map { [$0.iniziale, $0.finale] } == [-20, -34] && conSaldi(inTesta.replacing("34.00", with: "35.00")).saldi == nil, "\(conSaldi(inTesta))")

        // saldi con la data, mese a lettere, virgoletta a metà campo, importo con la valuta
        let misto = "Data;Descrizione;Importo\n01-ott-2026;SALDO INIZIALE;1.000,00\n03 ott 2026;MONITOR 24\" NERO;-100,00\n5/10/2026;BAR;EUR -1,20\n31/10/2026;SALDO FINALE;898,80\n"
        let righeM = ParserEstratto.righeCSV(misto, separatore: ";")
        let movM = ParserEstratto.applica(ParserEstratto.proponiMappatura(righe: righeM, separatore: ";"), righe: righeM)
        precondition(movM.map(\.importo) == [-100, -1.2] && movM[0].data == giorno(2026, 10, 3) && movM[1].data == giorno(2026, 10, 5), "misto: \(movM)")
        precondition(movM[0].descrizione == "MONITOR 24\" NERO")
        precondition(ParserEstratto.leggiImporto("CHF -45.20", virgolaDecimale: false) == -45.20 && ParserEstratto.leggiImporto("5'850.00 CHF", virgolaDecimale: false) == 5850)
        precondition(ParserEstratto.leggiImporto("12,30 DR", virgolaDecimale: true) == -12.30 && ParserEstratto.leggiImporto("12,30 CR", virgolaDecimale: true) == 12.30)

        // estratto di una carta di credito: acquisti in positivo, quindi si propone da solo di invertire il segno
        let acquisti = "Data;Descrizione;Importo\n" + (1...6).map { "0\($0)/10/2026;NEGOZIO \($0);\($0)0,00" }.joined(separator: "\n") + "\n07/10/2026;RIMBORSO;-5,00\n"
        let righeA = ParserEstratto.righeCSV(acquisti, separatore: ";")
        let mA = ParserEstratto.proponiMappatura(righe: righeA, separatore: ";")
        precondition(mA.invertiSegno && ParserEstratto.applica(mA, righe: righeA).map(\.importo) == [-10, -20, -30, -40, -50, -60, 5], "carta con acquisti in positivo: \(mA)")
        precondition(!mR.invertiSegno && !mT.invertiSegno)

        // una data scritta in un modo non previsto non fa sparire le righe in silenzio: vengono contate
        var sbagliata = mI
        sbagliata.formatoData = "yyyy-MM-dd"
        precondition(ParserEstratto.righeNonLette(sbagliata, righe: righeI) == 3 && ParserEstratto.righeNonLette(mI, righe: righeI) == 0)

        // Excel «Testo Unicode» (UTF-16 con BOM); testo da PDF svizzero con l'apostrofo nelle migliaia
        let unicode = "Data\tDescrizione\tImporto\n01/10/2026\tCaffè Roma\t-1,20\n"
        precondition(ParserEstratto.decodifica(unicode.data(using: .utf16)!) == unicode, "UTF-16")
        let pdfCH = ParserEstratto.leggi("31.10.2026 31.10.2026 LADEN ZUERICH 1'234.50\n02.11.2026 LOHN ACME AG 5'850.00 7'104.80").righe
        precondition(pdfCH.map(\.importo) == [-1234.50, 5850], "pdf svizzero: \(pdfCH)")

        // CSV: valuta di ogni riga (ma non quella dell'acquisto, se l'importo è già in euro), righe non contabilizzate, descrizione completa, mestiere
        func leggiCSV(_ testo: String) -> [Riga] {
            let s = separatore(di: testo), r = righeCSV(testo, separatore: s)
            return applica(proponiMappatura(righe: r, separatore: s), righe: r)
        }
        precondition(leggiCSV("Date,Description,Amount,Currency\n2026-10-01,SHOP,-50.00,CHF\n2026-10-02,BAR,-20.00,EUR").map(\.valuta) == ["CHF", "EUR"] && ParserEstratto.applica(mC, righe: righeC)[0].valuta == nil)
        let stati = leggiCSV("Data;Descrizione;Descrizione_Completa;Importo;Stato operazione\n01/10/2026;Pagamento;BAR SPORT ROMA;-1,20;Contabilizzato\n02/10/2026;Pagamento;HOTEL;-90,00;Autorizzato\n")
        precondition(stati.map(\.importo) == [-1.2] && stati[0].descrizione == "BAR SPORT ROMA", "\(stati)")
        // pochi acquisti e un pagamento: il segno lo dice quello. Date tutte entro il 12: vince il mese che le tiene vicine
        let poche = leggiCSV("Data,Descrizione,Importo,Dettagli completi\n12/03/2026,NEGOZIO,\"26,90\",Fast Food\n12/11/2026,ADDEBITO IN C/C SALVO BUON FINE,\"-822,69\",\n12/05/2026,STORE,\"3,00\",Commissione 0.54\n")
        precondition(poche.map(\.importo) == [-26.90, 822.69, -3] && poche[0].data == giorno(2026, 12, 3) && poche.map(\.dettaglio) == ["Fast Food", "", ""], "\(poche)")
        precondition(leggiImporto(String(repeating: "9", count: 400), virgolaDecimale: true) == nil)

        // un conto che riceve soltanto non è una carta con gli acquisti in positivo, e una bolletta pagata dal conto non è il pagamento della carta
        let risparmio = leggiCSV("Kontoauszug bis: 30.06.27 ;;;\nKontonummer: 123.456-7 890;;;\nSaldo: CHF 3012.35;;;\nDatum;Buchungstext;Betrag;Valuta\n" + (1...6).map { "0\($0).06.27;Dauerauftrag;500;0\($0).06.27" }.joined(separator: "\n"))
        precondition(risparmio.map(\.importo) == Array(repeating: 500, count: 6) && risparmio[0].data == giorno(2027, 6, 1), "\(risparmio)")
        let bolletta = leggiCSV("Data;Descrizione;Importo\n29/01/2027;PAGAMENTO POS KROMAX;-92,50\n27/01/2027;STIPENDIO ACME;1.850,00\n12/01/2027;ADDEBITO DIRETTO SEPA LUCE ESEMPIO;-61,20\n11/01/2027;SALDO AL IDRAULICO;-300,00\n")
        precondition(bolletta.map(\.importo) == [-92.5, 1_850, -61.2, -300], "\(bolletta)")
        // banca online in italiano: il costo a parte, le operazioni annullate
        let italiana = leggiCSV("Tipo,Prodotto,Data di inizio,Data di completamento,Descrizione,Importo,Costo,Valuta,State,Saldo\nPrelievo,Attuale,2027-01-29 10:00:00,2027-01-29 10:00:01,Prelievo di contanti,-100.00,1.50,CHF,COMPLETATO,651.30\nPagamento con carta,Attuale,2027-01-28 10:00:00,,Kromax,-12.99,0.00,CHF,OPERAZIONE ANNULLATA,\n")
        precondition(italiana.map(\.importo) == [-100, -1.5] && italiana[0].valuta == "CHF", "\(italiana)")
        // banche svizzere: nomi delle colonne, celle con gli a capo, un ordine collettivo con le sue parti senza data, in tedesco e in italiano
        let collettivo = leggiCSV("Auftragsdatum;Buchungstext;Betrag Einzelzahlung (CHF);Belastungsbetrag (CHF);Gutschriftsbetrag (CHF);Valutadatum;Saldo (CHF)\n29.01.2027;\"Zahlungsauftrag\nAnzahl Buchungen: 2\";;300;;29.01.2027;5200\n;Kromax AG;100;;;;\n;Zeltra GmbH;200;;;;\n25.01.2027;ACME AG Lohn;;;5'850.00;25.01.2027;5500\n")
        precondition(collettivo.map(\.importo) == [-300, 5_850] && collettivo[0].descrizione == "Zahlungsauftrag Anzahl Buchungen: 2", "\(collettivo)")
        let ticino = leggiCSV("Data;Data valuta;Tipo di ordine;Testo di contabilizzazione;Addebiti (CHF);Accrediti (CHF);Saldo (CHF)\n29.01.2027;29.01.2027;Carta;Bar Sport;1.711,25;;5.200,00\n")
        precondition(ticino.map(\.importo) == [-1711.25] && ticino[0].descrizione == "Bar Sport", "\(ticino)")
        let dueValute = leggiCSV("DATE;ACTIVITY TYPE;ACTIVITY NAME;DEBIT;DEBIT CURRENCY;CREDIT;CREDIT CURRENCY;FEES/COMMISSION\n04/01/2027;OUT;Bar Sport;-50.40;CHF;;;0.45\n25/01/2027;IN;ACME;;;30.00;EUR;0\n")
        precondition(dueValute.map(\.importo) == [-50.4, -0.45, 30] && dueValute.map(\.valuta) == ["CHF", "CHF", "EUR"] && dueValute[0].descrizione == "Bar Sport", "\(dueValute)")

        autoverificaPDF()
        print("Estratti OK: banche, carte, valute, segni, date, saldi che tornano, PDF letto per posizione")
    }

    /// Estratti inventati, con la disposizione di quelli veri.
    private static func autoverificaPDF() {
        let riepilogo = """
        Carta Oro American Express
        SIG MARIO ROSSI  xxxx-xxxxxx-11001  21.12.2026  21.01.2027
        822,69  -  857,67  +  1.160,42  =  1.125,44  1.125,44  EUR
        L'importo dovuto sarà addebitato salvo buon fine il 04.01.2027
        Operazioni contabilizzate nel periodo  22.11.2026 - 21.12.2026
        20.11.26  20.11.26  ADDEBITO IN C/C SALVO BUON FINE  822,69
        Quota Capitale 816,35
        CR
        Interessi 4,34
        Nuovi addebiti per SIG MARIO ROSSI
        Carta xxxx-xxxxxx-11008
        25.11.26  27.11.26  LA PIADINERIA  MILANO  33,40
        Fast Food
        26.11.26  27.11.26  ESSELUNGA 1234  MILANO  1.062,00
        Supermercato
        28.11.26  01.12.26  TRENITALIA - PT WL  ROMA  14,00
        01.12.26  02.12.26  STORE INC  SAN FRANCISCO  24,20  22,12
        Tasso di Cambio 1.1214 + Commissione pari ad Euro 0,54  Dollari Statunitensi
        03.12.26  04.12.26  LIBRERIA  800-279-6620  6,90
        Totale nuove operazioni riferite a SIG MARIO ROSSI  1.138,42
        Prelievo di contanti a mezzo ATM per SIG MARIO ROSSI
        03.12.26  04.12.26  BANCA PROVA ATM  IT  20,00
        INTERESSI, ALTRI ADDEBITI E ACCREDITI
        05.12.26  05.12.26  LIBRERIA  800-279-6620  19,98
        Vendita prodotti via Internet
        CR
        07.12.26  07.12.26  AGGIUSTAMENTO A DEBITO PER BONUS  0,00
        17.12.26  17.12.26  Shop with Points  15,00
        CR
        21.12.26  21.12.26  IMPOSTA DI BOLLO  2,00
        Totale interessi, altri addebiti e accrediti sopra descritti  32,98
        CR
        """
        let a = leggi(riepilogo)
        precondition(a.righe.map(\.importo) == [822.69, -33.40, -1062, -14, -22.12, -6.90, -20, 19.98, 15, -2] && a.quadra == true, "\(a)")
        precondition(a.emittente == "American Express" && a.cifre == "11001" && a.dal == giorno(2026, 11, 22) && a.al == giorno(2026, 12, 21) && a.saldoIniziale == -822.69 && a.saldoFinale == -1125.44)
        precondition(a.righe.map(\.dettaglio) == ["", "Fast Food", "Supermercato", "", "", "", "", "Vendita prodotti via Internet", "", ""] && a.righe[6].descrizione.hasPrefix("Prelievo contanti"), "\(a.righe)")
        // una riga rimasta senza data: i saldi non tornano, e si sa quale guardare
        let rotto = leggi(riepilogo.replacingOccurrences(of: "25.11.26  27.11.26  LA", with: "LA"))
        precondition(rotto.quadra == false && rotto.differenza(rotto.righe.map(\.importo)) == -33.40 && rotto.sospette == ["LA PIADINERIA  MILANO  33,40"], "\(rotto.sospette)")

        // carta con una data sola: accrediti col meno, importo estero nella stessa riga, saldo finale con la data e con un nome mai visto
        let datato = """
        ESTRATTO CONTO
        Advanzia Bank S.A.
        Mastercard Gold (numero carta: ************1234)
        Periodo dal 08.02.2027 al 07.03.2027  Estratto conto del 07.03.2027
        Data  Descrizione  Luogo  Importo EUR
        SALDO PRECEDENTE  213,45
        22.02.2027  PAGAMENTO  -213,45
        1.03.2027  ESSELUNGA  MILANO  84,20
        03.03.2027  STEAM GAMES - USD 24,99 (CAMBIO 1,1730) BELLEVUE  21,30
        05.03.2027  LIBRERIA  BERLIN  -45,00
        07.03.2027  INTERESSI  2,11
        07.03.2027  RIPORTO XYZ  62,61
        Importo minimo dovuto entro il 26.03.2027  40,17
        """
        for nome in ["CIFRA A DEBITO XYZ", "NUOVO SALDO"] {
            let b = leggi(datato.replacingOccurrences(of: "RIPORTO XYZ", with: nome))
            precondition(b.righe.map(\.importo) == [213.45, -84.20, -21.30, 45, -2.11] && b.quadra == true && b.saldoFinale == -62.61 && b.cifre == "1234" && b.righe[2].descrizione == "STEAM GAMES", "\(nome): \(b)")
        }

        // banche: un addebito dell'emittente non la fa diventare una carta; saldo dopo l'importo; importo estero prima; ora nella descrizione;
        // giorni senza anno a cavallo di Capodanno
        let banca = leggi("BANCA DI PROVA\nIBAN IT60 X054 2811 1010 0000 0123 456\nESTRATTO CONTO AL 31/01/2027\nSaldo iniziale 1.000,00\n04/01/2027 04/01/2027 ADDEBITO SDD AMERICAN EXPRESS ITALIA 125,44 874,56\n05/01/2027 05/01/2027 BONIFICO RICEVUTO ACME 1.850,00 2.724,56\n06/01/2027 POS ORE 12.30 BAR 02.01.27 2,00 2.722,56\n31/01/2027 SALDO FINALE 2.722,56")
        precondition(banca.emittente.isEmpty && banca.righe.map(\.importo) == [-125.44, 1850, -2] && banca.quadra == true && banca.iban == "IT60X0542811101000000123456", "\(banca)")
        // un IBAN letto male, o due in testa: di chi sia non si sa
        precondition(["IBAN IT61X0542811101000000123456", "IBAN IT60X0542811101000000123456 A FAVORE DI CH9300762011623852957"].allSatisfy { leggi("ESTRATTO CONTO\n\($0)\n04.01.2027  BAR SPORT  2,00").iban == nil })
        let estero = leggi("ESTRATTO CONTO AL 05/01/2027\nSaldo iniziale 100,00\n30/12 02/01 PAGAMENTO CARTA USD 24,99 CAMBIO 1,17 AMERICAN EXPRESS 21,30\n03/01 04/01 BAR 1,20\nSaldo finale 77,50")
        precondition(estero.righe.map(\.importo) == [-21.30, -1.20] && estero.righe.map(\.data) == [giorno(2026, 12, 30), giorno(2027, 1, 3)] && estero.quadra == true && estero.emittente.isEmpty, "\(estero)")

        // tre date, il meno staccato, la descrizione a destra che continua sotto; dopo il saldo finale c'è il riassunto scalare, che non sono movimenti
        let destra = leggi("""
        ESTRATTO CONTO CORRENTE ORDINARIO
        AL 31.03.2027
        Saldo finale al 31.03.2027
        + 1.117,40
        31/12/26  1.000,00 SALDO INIZIALE A VOSTRO CREDITO
        04/01/27  30/12/26  30/12/26  - 6,40  PAGAMENTO POS
        CARTA*1234 MC DEBIT-10:30-TRATTORIA BELLA BERL
        IN DEU
        \u{FFFC}  19/01/27  19/01/27  19/01/27  250,00 BON.DA ROSSI MARIO
        GIROCONTO
        22/02/27  22/02/27  22/02/27  - 121,80  SDD CORE: 5AB12345C6DEF
        PAYPAL EUROPE S.A.R.L. ET CIE S.C.A
        INDEX:;01234;0001;ESTRATTO;31/03/2027;1;N  pagina 2 di 4
        Data di riferimento  Del conto
        31.03.2027  00001/000000001234
        31/03/27  01/04/27  01/04/27  - 4,40  COMPETENZE
        31/03/27  1.117,40 SALDO FINALE A VOSTRO CREDITO
        RIASSUNTO SCALARE
        01/01/2027  993,60  18  17.884,80
        19/01/2027  1.243,60  34  42.282,40
        """)
        precondition(destra.righe.map(\.importo) == [-6.40, 250, -121.80, -4.40] && destra.quadra == true && destra.sospette.isEmpty && destra.dal == giorno(2027, 1, 1), "\(destra)")
        precondition(destra.righe[0].data == giorno(2026, 12, 30) && destra.righe[0].descrizione.hasSuffix("TRATTORIA BELLA BERL IN DEU") && destra.righe[2].descrizione == "SDD CORE: 5AB12345C6DEF PAYPAL EUROPE S.A.R.L. ET CIE S.C.A", "\(destra.righe)")

        // dare e avere in colonne senza segno, col saldo solo all'ultimo movimento del giorno: il segno lo dice il saldo, anche contro le parole
        let svizzero = leggi("""
        KONTOAUSZUG PER 31.01.2027
        Saldovortrag 1'300.00
        04.01.2027  KAUF LADEN ZUERICH  45.20  1'254.80
        05.01.2027  ACME AG JANUAR  5'850.00
        05.01.2027  MIETE GUTSCHRIFT VERMIETER  1'800.00
        05.01.2027  APOTHEKE BERN  12.30  5'292.50
        09.01.2027  VERSICHERUNG  92.50  5'200.00
        31.01.2027  Schlusssaldo  5'200.00
        """)
        precondition(svizzero.righe.map(\.importo) == [-45.20, 5850, -1800, -12.30, -92.50] && svizzero.quadra == true && svizzero.righe[0].valuta == nil, "\(svizzero)")
        for testa in ["Kontowährung: CHF", "IBAN CH93 0076 2011 6238 5295 7\nKontokorrent CHF", "Datum  Text  Belastung CHF  Gutschrift CHF  Saldo CHF"] {
            let r = leggi("KONTOAUSZUG\n\(testa)\nSaldovortrag 100.00\n04.01.2027  LADEN ZUERICH  45.20  54.80\nSchlusssaldo 54.80").righe
            precondition(r.map(\.importo) == [-45.20] && r[0].valuta == "CHF", "\(testa): \(r)")
        }

        // il periodo su una riga che comincia con una data, la valuta dopo l'importo, il negozio sotto (il tab lo mette `righeVisive`), il saldo finale a parole
        let mese = leggi("Kontoauszug\n01.01.2027 - 31.01.2027\nPrivatkonto\nIBAN CH93 0076 2011 6238 5295 7\n01.01.27  Saldovortrag  1'300.00\n04.01.27  Debit-Einkauf  45.20  02.01.27  1'254.80\n\t Bar Sport\n15.01.27  Vergütung  250.00  15.01.27  1'504.80\n\tMario Rossi\nMusterbank AG\nUmsatztotal  45.20  250.00\nSaldo zu Ihren Gunsten  CHF 1'504.80")
        precondition(mese.righe.map(\.importo) == [-45.20, 250] && mese.quadra == true && mese.righe.map(\.descrizione) == ["Debit-Einkauf Bar Sport", "Vergütung Mario Rossi"] && mese.righe[0].valuta == "CHF" && mese.iban != nil && mese.al == giorno(2027, 1, 31), "\(mese)")
        // elenco scaricato dal sito, dal più recente: i segni li dice il saldo della riga sotto, anche di due importi uguali di fila
        let elenco = leggi("Kontobewegungen\nPrivatkonto CHF\n29.01.2027  Debit-Einkauf Kromax  300.00  5'000.00\n27.01.2027  Bar Sport  4.50  5'300.00\n26.01.2027  Bar Sport  4.50  5'304.50\n25.01.2027  ACME AG Januar  5'850.00  5'309.00\n12.01.2027  Vermieter AG  1'800.00  -541.00\n04.01.2027  Twint  9.00  1'259.00")
        precondition(elenco.righe.map(\.importo) == [-300, -4.5, -4.5, 5_850, -1_800, -9], "\(elenco.righe)")
        // un'ora scritta come un importo, senza saldi in testa: quale numero è il movimento lo dicono i saldi accanto
        let ore = leggi("Kontobewegungen\nPrivatkonto CHF\n29.01.2027  Kromax 14.35 Uhr  300.00  5'000.00\n27.01.2027  Bar 10.05 Uhr Sport  4.50  5'300.00\n26.01.2027  Bar Sport 9.15 Uhr  4.00  5'304.50")
        precondition(ore.righe.map(\.importo) == [-300, -4.5, -4] && ore.righe[1].descrizione == "Bar 10.05 Uhr Sport", "\(ore.righe)")
        // un conto di risparmio col meno solo sulle uscite
        let colMeno = leggi("Kontobewegungen\nSparkonto CHF\n30.06.2027  Habenzins  12.35\n01.06.2027  Dauerauftrag  500.00\n15.05.2027  Übertrag  -200.00\n01.05.2027  Dauerauftrag  500.00").righe
        precondition(colMeno.map(\.importo) == [12.35, 500, -200, 500], "\(colMeno)")
        // una carta di chi non si sa: il meno, davanti o dietro, è un rimborso o il pagamento. Se ce l'hanno gli acquisti, resta un'uscita
        let ignota = leggi("Kreditkartenabrechnung CHF\nLimite  3'000.00\n12.01.27  13.01.27  Bar Sport  20.00\n20.01.27  21.01.27  Zeltra Retoure  10.00-\n25.01.27  25.01.27  Ihre Zahlung  300.00-")
        precondition(ignota.righe.map(\.importo) == [-20, 10, 300] && ignota.carta && ignota.saldoIniziale == nil && ignota.righe[0].valuta == "CHF", "\(ignota)")
        let reso = leggi("ESTRATTO CONTO CARTA DI CREDITO\n12.01.2027  BAR SPORT  20,00\n14.01.2027  KROMAX  28,50\n20.01.2027  ZELTRA  -10,00"), segnate = leggi("CARTA DI CREDITO\n12.01.2027  BAR SPORT  -20,00\n14.01.2027  KROMAX  -28,50\n20.01.2027  ZELTRA  10,00")
        precondition(reso.righe.map(\.importo) == [-20, -28.5, 10] && segnate.righe.map(\.importo) == [-20, -28.5, 10], "\(reso.righe) \(segnate.righe)")
        // un conto che in testa nomina la carta resta un conto
        let nominata = leggi("ESTRATTO CONTO AL 31.01.2027\nServizi collegati: carta di credito\nSaldo iniziale  1.000,00\n12.01.2027  BAR SPORT  -20,00\n14.01.2027  BONIFICO DA ACME  50,00\nSaldo finale  1.030,00")
        precondition(nominata.righe.map(\.importo) == [-20, 50] && !nominata.carta && nominata.quadra == true, "\(nominata)")
        // date senza anno col punto, che non sono importi; la sigla della valuta davanti a ogni cifra; un acquisto in euro; saldi «per»; un tasso
        let breve = leggi("Kontoauszug in CHF 01.01.2027 - 31.01.2027\n31.12.  Saldovortrag  1'000.00\n04.01.  Einkauf Bar Sport  03.01.  50.40  949.60\n31.01.  Zins 2.00 %  31.01.  0.40  950.00\nSaldo per 31.01.2027  950.00")
        precondition(breve.righe.map(\.importo) == [-50.40, 0.40] && breve.quadra == true && breve.righe[0].descrizione == "Einkauf Bar Sport" && breve.righe.map(\.data) == [giorno(2027, 1, 4), giorno(2027, 1, 31)], "\(breve)")
        let sigle = leggi("Kontoauszug Januar 2027\n01.01.2027  Saldovortrag  CHF 0.00\n04.01.2027  Kromax Berlin EUR 30.00  CHF 28.50  CHF -28.50\n31.01.2027  Saldo zu unseren Gunsten  CHF 28.50")
        precondition(sigle.righe.map(\.importo) == [-28.50] && sigle.quadra == true && sigle.righe[0].valuta == "CHF", "\(sigle)")

        // carta che si firma solo in fondo, periodo in maiuscolo, pagamento col meno, totale senza data
        let firma = leggi("NUMERO DI CARTA DI CREDITO: ************1234\nOPERAZIONI EFFETTUATE DAL 11.03.2027 AL 10.04.2027\nSALDO PRECEDENTE  213,45\n13.03.2027  LIBRERIA  MILANO  84,20\n30.03.2027  ADDEBITO DIRETTO  -213,45\n09.04.2027  BAR SPORT  ROMA  5,00\nIMPORTO TOTALE ATTUALE  89,20\nImporto minimo da rimborsare al 30.04.2027  30,00\nBanca: Advanzia Bank S.A.")
        precondition(firma.righe.map(\.importo) == [-84.20, 213.45, -5] && firma.quadra == true && firma.emittente == "Advanzia" && firma.cifre == "1234" && firma.dal == giorno(2027, 3, 11) && firma.al == giorno(2027, 4, 10), "\(firma)")

        // tabella con le celle che vanno a capo: si legge nell'ordine del PDF, senza ciò che la banca non ha ancora contabilizzato
        let tabella = leggi(listaMovimenti("DATA\nCONTABILE OPERAZIONE CONTABILIZZATO CATEGORIA IMPORTO\n12.03.2027 Bar Sport NO Altre uscite € -4,10\n12.03.2027\nAddebito diretto disposto a\nfavore di LUCE\nESEMPIO SPA\nMANDATO\nE2027\nSI\nDomiciliazioni e\nUtenze\n€ -87,35\n11.03.2027 Zeltra Via Roma SI Ristoranti e bar € -18,45\n11.03.2027 Bonifico istantaneo disposto da\nROSSI MARIO SI Giroconto in\nentrata € 1.250,00")!)
        precondition(tabella.righe.map(\.importo) == [-87.35, -18.45, 1250] && tabella.righe[0].descrizione == "Addebito diretto disposto a favore di LUCE ESEMPIO SPA MANDATO E2027" && tabella.righe[1].dettaglio == "Ristoranti e bar", "\(tabella)")
        precondition(listaMovimenti("ESTRATTO CONTO AL 31.01.2027\n04.01.2027 BAR SI E NO 2,00") == nil)
        // SI, NO e una data dentro il nome: quella riga non sparisce, e la pagina resta una tabella
        let nomi = leggi(listaMovimenti("DATA CONTABILE IMPORTO\n12.03.2027 Bar NO STOP SI Ristoranti e bar € -4,10\n11.03.2027 Rata del 10.03.2027 SI Altre uscite € -50,00\n10.03.2027 Bar SI NO Altre uscite € -7,00\nPagina 1 del 13.03.2027")!)
        precondition(nomi.righe.map(\.importo) == [-4.10, -50] && nomi.righe.map(\.descrizione) == ["Bar NO STOP", "Rata del 10.03.2027"], "\(nomi)")
        let inizio = clock()
        precondition(listaMovimenti(String(repeating: "01.01.2027 SI ", count: 3_000)) == nil && listaMovimenti(String(repeating: "01.01.2027" + String(repeating: " ", count: 300), count: 1_000)) == nil && leggi(String(repeating: "111.", count: 20_000) + "\n" + String(repeating: "x", count: 80_000)).righe.isEmpty)
        precondition(Double(clock() - inizio) / Double(CLOCKS_PER_SEC) < 5, "un file fatto apposta tiene occupata l'app")

        // PDF vero, disegnato una colonna alla volta: il testo di PDFKit stacca gli importi dalle descrizioni, la posizione li rimette insieme
        func disegna(_ colonne: [[(Int, Int, String)]]) -> String {
            var pagina = CGRect(x: 0, y: 0, width: 595, height: 842)
            let dati = NSMutableData(), ctx = CGContext(consumer: CGDataConsumer(data: dati)!, mediaBox: &pagina, nil)!
            ctx.beginPDFPage(nil)
            for (x, y, testo) in colonne.joined() {
                let riga = CTLineCreateWithAttributedString(NSAttributedString(string: testo, attributes: [kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("Helvetica" as CFString, 9, nil)]))
                ctx.textPosition = CGPoint(x: x, y: 842 - y)
                CTLineDraw(riga, ctx)
            }
            ctx.endPDFPage()
            ctx.closePDF()
            return righeVisive(PDFDocument(data: dati as Data)!.page(at: 0)!)
        }
        let letto = leggi(disegna([[(50, 60, "Advanzia Bank S.A."), (50, 100, "SALDO PRECEDENTE"), (50, 120, "22.02.2027"), (50, 140, "01.03.2027"), (50, 160, "03.03.2027"), (50, 180, "07.03.2027")],
                                   [(130, 120, "PAGAMENTO"), (130, 140, "LA PIADINERIA"), (130, 160, "BAR"), (130, 180, "NUOVO SALDO")], [(300, 140, "MILANO"), (300, 160, "ROMA")],
                                   [(500, 100, "213,45"), (500, 120, "-213,45"), (500, 140, "1.084,20"), (500, 160, "1,30"), (500, 180, "1.085,50")]]))
        precondition(letto.righe.map(\.importo) == [213.45, -1084.20, -1.30] && letto.quadra == true && letto.righe[1].descrizione == "LA PIADINERIA  MILANO", "\(letto)")
        // il negozio sotto la descrizione, allineato; ciò che sta sotto ma altrove (il fondo della pagina) non è suo
        let sotto = leggi(disegna([[(50, 100, "04.01.2027"), (50, 140, "05.01.2027"), (50, 170, "Musterbank AG")], [(130, 100, "Debit-Einkauf"), (130, 112, "Bar Sport"), (130, 140, "Gutschrift ACME")], [(400, 100, "45.20"), (400, 140, "50.00")]]))
        precondition(sotto.righe.map(\.descrizione) == ["Debit-Einkauf Bar Sport", "Gutschrift ACME"] && sotto.righe.map(\.importo) == [-45.20, 50], "\(sotto)")
    }
}
#endif
