import Foundation

/// Archivio generico di esercenti compilato nell'app: marchi, parole di mestiere, codici merceologici (MCC) e operazioni bancarie
/// → tipo, categoria e sottocategoria. Nessun dato personale: ciò che impara dall'utente sta in `RegolaAppresa`.
/// I file di testo sono in `Archivio/`; formato e fonti sono scritti in testa a ciascuno.
enum ArchivioEsercenti {

    struct Voce: Equatable {
        /// "" per le parole di mestiere: resta il nome scritto dalla banca.
        let nome: String
        let tipo: TipoMovimento
        /// Nome italiano iniziale della categoria (nil per giroconti e investimenti).
        let categoria: String?
        let sottocategoria: String
        /// Marketplace, portafoglio, punto di pagamento: dietro lo stesso nome ci sono acquisti di ogni tipo.
        var contenitore = false
        /// Chi emette carte di credito: il suo addebito è il saldo mensile di una carta.
        var emittente: Bool { tipo == .giroconto && sottocategoria == "carta" }
        /// Un investimento dove c'è un prodotto solo.
        var prodotto: TipoStrumento? { tipo != .investimento ? nil : sottocategoria.hasPrefix("pensione") ? .fondoPensione : sottocategoria == "gestione" ? .gestione : nil }
    }

    /// Dove deve stare la chiave: "coop" ovunque a parole intere, "^enel" all'inizio del nome ripulito, "=action" se è tutto il nome,
    /// "~md" all'inizio e senza un'altra parola che dica qualcosa: "MD MOTO" non è il supermercato.
    private enum Vincolo: Int { case ovunque, inizio, solo, esatta }
    private struct Chiave {
        let parole: [String]
        let vincolo: Vincolo
        let voce: Voce
        /// Posizione nel file: tra le parole di mestiere vince la prima.
        let ordine: Int
    }
    private typealias Indice = [String: [Chiave]]

    // l'archivio curato vince: una chiave che ha già non si prende da quello generato, neanche con un altro vincolo
    private static let marchi = indice(righe("archivio-osm"), oltre: indice(righe("archivio-esercenti")))
    /// Le stesse chiavi senza spazi ("leroymerlin"), da cinque lettere in su.
    private static let attaccati: [String: Chiave] = marchi.values.joined().reduce(into: [:]) { r, c in
        let k = c.parole.joined()
        if k.count > 4, c.vincolo != .esatta, r[k].map({ c.ordine < $0.ordine }) ?? true { r[k] = c }
    }
    private static let mestieri = indice(righe("archivio-parole"))
    private static let codici = mcc(righe("archivio-mcc"))
    /// Chiavi (`Classificatore.chiave`) degli esercenti "contenitore".
    static let contenitori = Set(marchi.values.joined().filter(\.voce.contenitore).map { Classificatore.chiave($0.voce.nome) })
    /// Chiavi degli addebiti che sono il saldo di una carta: chi la emette, o la frase della banca.
    static let emittenti = Set(marchi.values.joined().filter(\.voce.emittente).map { Classificatore.chiave($0.voce.nome) } + [Classificatore.chiave("Saldo della carta di credito")])

    // MARK: Ricerca

    private static func corrispondenze(_ indice: Indice, nome: [String], testo: [String]) -> [Chiave] {
        var r: [Chiave] = []
        for i in nome.indices {
            // prima di un marchio cortissimo possono esserci solo parole che non dicono niente: "SELF 24 ORE Q8"
            if i > 0, !Rumore.generica(nome[i - 1]) { break }
            for c in indice[nome[i]] ?? [] where (i == 0 || c.vincolo == .solo) && nome[i...].starts(with: c.parole) {
                let resto = nome.dropFirst(i + c.parole.count)
                let vale = switch c.vincolo {
                case .ovunque: false
                case .inizio: true
                case .solo: resto.first?.allSatisfy(\.isNumber) == true || resto.first == "di" || resto.allSatisfy(Rumore.generica)
                    || resto.contains { mestiere(nome: [$0], testo: [$0])?.categoria == c.voce.categoria }
                case .esatta: resto.isEmpty
                }
                if vale { r.append(c) }
            }
        }
        for i in testo.indices {
            for c in indice[testo[i]] ?? [] where c.vincolo == .ovunque && testo[i...].starts(with: c.parole) { r.append(c) }
        }
        return r
    }

    /// Marchio nel nome dell'esercente: vince la chiave con più parole, poi la più lunga, poi la più precisa.
    /// In un bonifico la controparte può essere una persona che si chiama come un marchio: vale solo un marchio non ambiguo in testa al nome.
    static func marchio(nome: [String], testo scritto: [String], bonifico: Bool = false) -> Voce? {
        let testo = Rumore.haForma(scritto) ? scritto + ["|"] + Rumore.senzaForme(scritto) : scritto
        // "CERVECERIA ALHAMBRA" e "PARCHEGGIO IKEA" sono una birreria e un parcheggio: in mezzo al nome il marchio non vince sul mestiere scritto per primo
        let mestiere = bonifico ? nil : mestiereInTesta(nome)
        func ammesso(_ c: Chiave) -> Bool { mestiere == nil || mestiere?.categoria == c.voce.categoria }
        let trovate = (bonifico ? corrispondenze(marchi, nome: [], testo: nome) : corrispondenze(marchi, nome: nome, testo: testo))
            .filter { nome.starts(with: $0.parole) || (!bonifico && ammesso($0)) }
        func peso(_ c: Chiave) -> (Int, Int, Int, Int) { (c.parole.count, c.parole.reduce(0) { $0 + $1.count }, c.vincolo.rawValue, -c.ordine) }
        return trovate.max { peso($0) < peso($1) }?.voce ?? (bonifico ? nil : attaccato(nome, se: ammesso) ?? attaccato(testo, se: ammesso) ?? tagliato(nome))
    }

    /// Il fondo pensione o la gestione di cui parla un versamento, ovunque sia scritto: "a favore di: Amundi SGR S.p.A - SecondaPensione".
    static func prodotto(nominatoIn testo: [String]) -> Voce? {
        corrispondenze(marchi, nome: testo, testo: testo).filter { $0.voce.prodotto != nil }.max { $0.parole.joined().count < $1.parole.joined().count }?.voce
    }

    /// "JUSTEATITALY", "VODAFONECARD": il marchio è attaccato a una parola che non dice niente. "AUTO GRILL": è staccato in due.
    private static func attaccato(_ nome: [String], se ammesso: (Chiave) -> Bool) -> Voce? {
        for (i, p) in nome.enumerated() {
            func vale(_ k: String) -> Voce? { attaccati[k].flatMap { i == 0 || ($0.vincolo == .ovunque && ammesso($0)) ? $0.voce : nil } }
            if i == 0, p.count > 1, nome.count > 1, let v = vale(p + nome[1]) { return v }
            guard p.count > 6 else { continue }
            for n in (5...p.count).reversed() {
                let coda = String(p.dropFirst(n))
                // "RYANAIR22 224ABC": in fondo c'è l'inizio del codice di prenotazione che segue
                if n == p.count || Rumore.codaDiMarchio(coda) || nome.dropFirst(i + 1).first?.hasPrefix(coda) == true, let v = vale(String(p.prefix(n))) { return v }
            }
        }
        return nil
    }

    private static let inOrdine = attaccati.keys.sorted()
    /// Il campo della banca è finito prima del nome: "AUTOSTRADE PER L ITAL", o solo dell'ultima parola: "CENTRO MEDICO SANTAGOSTIN".
    private static func tagliato(_ nome: [String]) -> Voce? {
        guard nome.count > 1, let ultima = nome.last else { return nil }
        let intero = nome.joined()
        // deve essere finito a metà parola: "Fonte Fondo Pensione" non è l'inizio di un nome più lungo
        if intero.count > 9, let k = Rumore.primo(di: inOrdine, da: intero), let c = attaccati[k], !c.parole.indices.contains(where: { c.parole[...$0].joined().count == intero.count }) { return c.voce }
        guard nome.count + intero.count > 20, ultima.count > 7, let k = Rumore.primo(di: inOrdine, da: ultima), k.count - ultima.count < 4, let c = attaccati[k], c.parole.count == 1 else { return nil }
        return c.voce
    }

    /// Una parola che comincia un marchio o un mestiere.
    static func conosce(_ parola: String) -> Bool { marchi[parola] != nil || mestieri[parola] != nil }

    /// Espressione di mestiere di almeno due parole ("ricarica auto elettrica", "polizza casa"): dice più del marchio, che può fare più cose.
    static func mestierePreciso(_ testo: [String]) -> Voce? {
        corrispondenze(mestieri, nome: [], testo: testo).filter { $0.parole.count >= 2 }.min { $0.ordine < $1.ordine }?.voce
    }

    /// Parola di mestiere ("pizzeria", "farmacia"), per gli esercenti sconosciuti: vince la prima riga del file. Il nome conta più del resto,
    /// ma in un bonifico la `causale` dice per cosa è ("Edilizia Moretti … ristrutturazione bagno"): si guardano insieme.
    static func mestiere(nome: [String], testo: [String], causale: Bool = false) -> Voce? {
        let trovate = causale ? [] : corrispondenze(mestieri, nome: nome, testo: nome)
        return (trovate.isEmpty ? corrispondenze(mestieri, nome: nome, testo: testo) : trovate).min { $0.ordine < $1.ordine }?.voce
    }

    /// Il nome comincia con il suo mestiere ("pasticceria Bertoldi").
    static func mestiereInTesta(_ nome: [String]) -> Voce? { corrispondenze(mestieri, nome: nome, testo: []).min { $0.ordine < $1.ordine }?.voce }

    /// Solo parole di mestiere ("bar", "la tavernetta", "bar pasticceria", "farmacia comunale"): dice cos'è, non quale.
    static func èSoloMestiere(_ nome: [String]) -> Bool {
        let n = Array(nome.drop { ["il", "lo", "la", "l", "i", "gli", "le"].contains($0) })
        return n.isEmpty || (mestieri[n[0]] ?? []).contains { $0.parole == n } || n.allSatisfy { (mestieri[$0] ?? []).contains { $0.vincolo == .inizio && $0.parole.count == 1 } }
    }

    static func perMCC(_ codice: String?) -> Voce? {
        guard let codice, let n = Int(codice) else { return nil }
        return codici.singoli[n] ?? codici.intervalli.first { $0.0.contains(n) }?.1
    }

    // MARK: Operazioni della banca

    /// Una riga di `archivio-operazioni.txt`: un codice o una frase con cui la banca descrive l'operazione.
    struct Operazione {
        let voce: Voce?
        /// true = si prova prima degli esercenti; false = solo se nient'altro ha deciso.
        let decide: Bool
        /// La frase non prova che i soldi restino dell'utente: giroconto solo se l'altro conto è nell'app.
        let verifica: Bool
        /// "Prelievo di contanti".
        let nome: String
        /// Il saldo mensile di una carta di credito, addebitato sul conto o incassato dalla carta.
        var saldoCarta: Bool { nome == "Saldo della carta di credito" }
        fileprivate let segno: String
        fileprivate func vale(_ importo: Double) -> Bool { segno == "*" || (segno == "D") == (importo < 0) }
    }
    private struct Frase { let parole: [String]; let vincolo: Vincolo; let operazione: Operazione; let ordine: Int }

    private static let operazioni: (codici: [(chiave: [String], operazione: Operazione)], frasi: [String: [Frase]]) = {
        var codici: [([String], Operazione)] = [], frasi: [String: [Frase]] = [:]
        for (n, r) in righe("archivio-operazioni").enumerated() where r.count >= 7 {
            let v = r[2] == "-" ? nil : Voce(nome: "", tipo: TipoMovimento(rawValue: r[2]) ?? .spesa, categoria: r[3].isEmpty ? nil : r[3], sottocategoria: r[4])
            let o = Operazione(voce: v, decide: r[5].hasPrefix("decide"), verifica: r[5].hasSuffix("verifica"), nome: r[6], segno: r[1])
            let parti = r[0].split(separator: ":", maxSplits: 1).map(String.init)
            guard parti.count == 2 else { continue }
            if parti[0] == "TESTO" {
                for f in parti[1].split(separator: ",") {
                    let (p, vincolo) = chiave(String(f))
                    if let prima = p.first { frasi[prima, default: []].append(Frase(parole: p, vincolo: vincolo, operazione: o, ordine: n)) }
                }
            } else { codici.append(([parti[0]] + parti[1].split(separator: "-").map(String.init), o)) }
        }
        return (codici, frasi)
    }()

    /// L'operazione detta dalla banca, col codice o a parole. `decisive`: solo quelle che si provano prima degli esercenti, o solo le altre.
    static func operazione(codice: String?, nome: [String], testo: [String], importo: Double, decisive: Bool) -> Operazione? {
        let parole = codice.map { Classificatore.normalizza($0).split(separator: " ").map(String.init) } ?? []
        func frasi(in t: [String]) -> [Frase] {
            t.indices.flatMap { i in (operazioni.frasi[t[i]] ?? []).filter { $0.vincolo == .ovunque && $0.operazione.decide == decisive && $0.operazione.vale(importo) && t[i...].starts(with: $0.parole) } }
        }
        if let codice, let o = perCodice(codice.uppercased(), importo: importo) {
            // il nome scritto accanto al numero ("C05-Imposta di bollo") vale più della tabella ABI: c'è chi usa i numeri a modo suo
            if let sua = frasi(in: parole).min(by: { $0.ordine < $1.ordine }) { return sua.operazione }
            if o.decide == decisive { return o }
        }
        var trovate = frasi(in: testo) + frasi(in: parole)
        if let prima = nome.first {
            for f in operazioni.frasi[prima] ?? [] where f.vincolo != .ovunque && f.operazione.decide == decisive && f.operazione.vale(importo) && nome.starts(with: f.parole) && (f.vincolo == .inizio || nome.count == f.parole.count) { trovate.append(f) }
        }
        return trovate.min { $0.ordine < $1.ordine }?.operazione
    }

    /// Le parole sono proprio una frase della banca ("fondo pensione"), senza un nome accanto ("fondo pensione Cometa").
    static func èSoloFrase(_ parole: [String]) -> Bool { (operazioni.frasi[parole.first ?? ""] ?? []).contains { $0.parole == parole } }

    /// "PMNT-CCRD-CWDL" (ISO 20022, intero o senza dominio) oppure una causale ABI: "043", "W43-Pagamento Visa Debit".
    private static func perCodice(_ codice: String, importo: Double) -> Operazione? {
        let parti = codice.split(separator: "-").map(String.init)
        let iso = parti.count == 3 ? parti : (parti.count == 2 && parti.allSatisfy { $0.count == 4 } ? ["*"] + parti : [])
        if !iso.isEmpty {
            // prima la riga più precisa: quella con meno asterischi
            return operazioni.codici.filter { c in
                c.chiave[0] == "ISO" && c.chiave.count == 4 && c.operazione.vale(importo) && zip(c.chiave.dropFirst(), iso).allSatisfy { $0 == "*" || $1 == "*" || $0 == $1 }
            }.min { $0.chiave.filter { $0 == "*" }.count < $1.chiave.filter { $0 == "*" }.count }?.operazione
        }
        guard let m = parti.first?.wholeMatch(of: #/(?:0|[A-Z])?(\d{2}|Z[0-9A-Z])/#) else { return nil }
        return operazioni.codici.first { $0.chiave == ["ABI", String(m.output.1)] && $0.operazione.vale(importo) }?.operazione
    }

    // MARK: Lettura dei file

    /// Cartella dei file: il bundle dell'app, o `BILANCIO_ARCHIVIO` per le prove da riga di comando.
    private static func testo(_ nome: String) -> String {
        #if DEBUG
        if let cartella = ProcessInfo.processInfo.environment["BILANCIO_ARCHIVIO"] {
            return (try? String(contentsOfFile: cartella + "/\(nome).txt", encoding: .utf8)) ?? ""
        }
        #endif
        guard let url = Bundle.main.url(forResource: nome, withExtension: "txt") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// Righe non vuote e non commentate di un file dell'archivio.
    static func righeSemplici(_ nome: String) -> [String] {
        testo(nome).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    private static func righe(_ nome: String) -> [[String]] {
        righeSemplici(nome).map { $0.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
    }

    /// "giroconto" e "investimento" al posto della categoria sono tipi di movimento; le categorie d'entrata fanno un'entrata.
    private static func voce(nome: String, categoria: String, sottocategoria: String, tipo: String = "") -> Voce? {
        let t = TipoMovimento(rawValue: tipo.isEmpty ? categoria : tipo)
            ?? (DatiIniziali.categorieEntrata.contains { $0.0 == categoria } ? .entrata : .spesa)
        let senzaCategoria = categoria.isEmpty || TipoMovimento(rawValue: categoria) != nil
        return Voce(nome: nome, tipo: t, categoria: senzaCategoria ? nil : categoria, sottocategoria: sottocategoria)
    }

    /// "^enel" → ["enel"] all'inizio, "=action" → ["action"] esatta.
    private static func chiave(_ grezza: String) -> (parole: [String], vincolo: Vincolo) {
        var k = grezza.trimmingCharacters(in: .whitespaces)
        let vincolo: Vincolo = ["^": .inizio, "=": .esatta, "~": .solo][k.prefix(1)] ?? .ovunque
        if vincolo != .ovunque { k.removeFirst() }
        return (Rumore.compatta(k), vincolo)   // come i testi in cui si cerca: "b b hotels" → "b&b hotels"
    }

    private static func indice(_ righe: [[String]], oltre curato: Indice = [:]) -> Indice {
        var indice = curato
        for (n, r) in righe.enumerated() where r.count >= 3 {
            guard var v = voce(nome: r[1], categoria: r[2], sottocategoria: r.count > 3 ? r[3] : "") else { continue }
            v.contenitore = r.count > 4 && r[4] == "contenitore"
            for grezza in r[0].split(separator: ",") {
                let (parole, vincolo) = chiave(String(grezza))
                // "supermercati Rossetto" e "supermercato Rossetto" sono la stessa insegna
                for p in parole.first == "supermercati" ? [parole, ["supermercato"] + parole.dropFirst()] : [parole] {
                    guard let prima = p.first, curato[prima]?.contains(where: { $0.parole == p }) != true else { continue }
                    indice[prima, default: []].append(Chiave(parole: p, vincolo: vincolo, voce: v, ordine: n + (curato.isEmpty ? 0 : 1_000_000)))
                }
            }
        }
        return indice
    }

    private static func mcc(_ righe: [[String]]) -> (singoli: [Int: Voce], intervalli: [(ClosedRange<Int>, Voce)]) {
        var singoli: [Int: Voce] = [:], intervalli: [(ClosedRange<Int>, Voce)] = []
        for r in righe where r.count >= 3 {
            guard let v = voce(nome: "", categoria: r[1], sottocategoria: r[2]) else { continue }
            let estremi = r[0].split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if estremi.count == 2, estremi[0] <= estremi[1] { intervalli.append((estremi[0]...estremi[1], v)) }
            else if let n = estremi.first { singoli[n] = v }
        }
        return (singoli, intervalli)
    }

    #if DEBUG
    /// Ogni categoria e sottocategoria dei file esiste nella `Tassonomia`, e i file ci sono davvero.
    static func autoverifica() {
        precondition(marchi.count > 1000 && mestieri.count > 50 && codici.singoli.count > 100 && operazioni.frasi.count > 50 && operazioni.codici.count > 50,
                     "archivio degli esercenti mancante: \(marchi.count) \(mestieri.count) \(codici.singoli.count) \(operazioni.frasi.count)")
        let voci = marchi.values.joined().map(\.voce) + mestieri.values.joined().map(\.voce) + Array(codici.singoli.values) + codici.intervalli.map(\.1)
            + operazioni.codici.compactMap(\.operazione.voce) + operazioni.frasi.values.joined().compactMap(\.operazione.voce)
        let note = Set(DatiIniziali.categorieSpesa.map(\.0) + DatiIniziali.categorieEntrata.map(\.0))
        precondition(contenitori.isSuperset(of: ["amazon", "paypal", "ebay"]) && !contenitori.contains("esselunga"), "contenitori: \(contenitori.sorted())")
        for v in voci {
            guard let c = v.categoria else { continue }
            precondition(note.contains(c), "categoria sconosciuta: \(c) (\(v.nome))")
            precondition(v.sottocategoria.isEmpty || (Tassonomia.sottocategorie[c] ?? []).contains(v.sottocategoria), "sottocategoria sconosciuta: \(c) › \(v.sottocategoria) (\(v.nome))")
        }
        print("ArchivioEsercenti.autoverifica OK: \(marchi.values.joined().count) chiavi di marchi, \(mestieri.values.joined().count) mestieri, \(codici.singoli.count) MCC, \(operazioni.frasi.values.joined().count) frasi della banca")
    }
    #endif
}
