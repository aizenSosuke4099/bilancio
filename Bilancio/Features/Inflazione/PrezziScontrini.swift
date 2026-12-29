import Foundation
import SwiftData

/// Un prodotto con tutti i suoi acquisti, letti dagli scontrini.
struct StoriaPrezzi: Identifiable {

    /// Perché un acquisto non si può confrontare con gli altri.
    enum Escluso {
        /// Pagato in un'altra valuta.
        case valuta
        /// Al banco lo scontrino riporta solo l'importo: senza il peso non si sa il prezzo.
        case peso
        /// Lontanissimo dagli altri: di solito una cifra letta male.
        case anomalo
        /// Offerta isolata: chi compra in sconto non vede scendere i prezzi, e alla fine dell'offerta non li vede salire.
        case offerta
    }

    struct Acquisto: Identifiable {
        /// La riga dello scontrino, o il pagamento di un rifornimento.
        let id: PersistentIdentifier
        /// Lo scontrino o il pagamento da cui viene il prezzo.
        let prova: PersistentIdentifier
        let data: Date
        let negozio: String
        let valuta: String
        /// Prezzo di una confezione e quanto contiene, nell'unità del prodotto (nil = non si sa).
        let confezione: Double
        /// Formato stampato sulla riga ("500G"): se c'è, vince su quello del prodotto.
        let scritto: Double?
        let formato: Double?
        let quantita: Double
        /// Dove conta la spesa (`CalcoloInflazione.voce`).
        let voce: String
        var escluso: Escluso?
        /// Un numero intero di pezzi, quindi non un peso letto sullo scontrino.
        var intera: Bool { quantita == quantita.rounded() }
        /// Confrontabile nel tempo: €/kg, €/l o €/pz.
        var prezzo: Double { confezione / (formato ?? 1) }
    }

    /// Il prodotto; `prodotti` ne ha più di uno se è registrato con nomi o formati diversi.
    let id: PersistentIdentifier
    var prodotti: [PersistentIdentifier]
    var nome: String
    /// "pz", "kg" o "l".
    let unita: String
    /// Venduto a peso: la quantità è il peso letto sullo scontrino, il prezzo è al chilo.
    let sfuso: Bool
    let categoria: PersistentIdentifier?
    /// Tutti, dal più vecchio.
    var acquisti: [Acquisto]

    var voce: String { acquisti.last?.voce ?? "" }
    var validi: [Acquisto] { acquisti.filter { $0.escluso == nil } }
    /// Gli acquisti confrontabili negozio per negozio: solo lo stesso negozio dice se un prezzo è salito.
    var negozi: [(nome: String, acquisti: [Acquisto])] { Dictionary(grouping: validi, by: \.negozio).map { ($0.key, $0.value) }.sorted { $0.nome < $1.nome } }
}

/// Prezzi veri, dagli scontrini: il carrello, i rincari, le confezioni rimpicciolite e i negozi dove si spende meno.
extension CalcoloInflazione {

    // MARK: Formato

    private static let misura = try! NSRegularExpression(pattern: #"(?:(\d+)\s*[x×*]\s*)?(\d+(?:[.,]\d+)?)\s*(kg|gr|g|lt|l|ml|cl)\b|\b(kg|lt|l)\.?\s*(\d+[.,]\d+)"#, options: .caseInsensitive)

    /// Quanto contiene una confezione, dal testo della riga o dal nome: "PASTA 500G" → (0,5, "kg"), "ACQUA 6X1,5L" → (9, "l"),
    /// "POLLO KG 0,452" → (0,452, "kg"). L'unico lettore del formato nell'app: lo usa anche chi legge gli scontrini.
    static func formatoDaTesto(_ testo: String) -> (quantita: Double, unita: String)? {
        guard let m = misura.firstMatch(in: testo, range: NSRange(testo.startIndex..., in: testo)) else { return nil }
        func gruppo(_ i: Int) -> String? { Range(m.range(at: i), in: testo).map { testo[$0].lowercased() } }
        guard let simbolo = gruppo(3) ?? gruppo(4), let numero = (gruppo(2) ?? gruppo(5)).flatMap(leggiNumero), numero > 0 else { return nil }
        let quantita = (gruppo(1).flatMap(Double.init) ?? 1) * numero
        switch simbolo {
        case "kg": return (quantita, "kg")
        case "g", "gr": return (quantita / 1000, "kg")
        case "ml": return (quantita / 1000, "l")
        case "cl": return (quantita / 100, "l")
        default: return (quantita, "l")
        }
    }

    // MARK: Storie

    /// Tutti gli acquisti di un prodotto, senza limiti di tempo, compresi quelli registrati con un altro formato.
    static func storia(di prodotto: PersistentIdentifier, in context: ModelContext) -> StoriaPrezzi? {
        let tutti = (try? context.fetch(FetchDescriptor<Prodotto>())) ?? []
        guard let p = tutti.first(where: { $0.persistentModelID == prodotto }) else { return nil }
        let radice = radice(p.nome, p.unita), simili = tutti.filter { self.radice($0.nome, $0.unita) == radice }.map(\.persistentModelID)
        return storie(Lettura(context, dal: .distantPast, oggi: Date(), soli: simili), in: context).first { $0.prodotti.contains(prodotto) }
    }

    /// Il nome senza il formato e senza badare all'ordine delle parole.
    private static func radice(_ nome: String, _ unita: String) -> String {
        let senzaFormato = misura.stringByReplacingMatches(in: nome, range: NSRange(nome.startIndex..., in: nome), withTemplate: " ")
        return Classificatore.normalizza(senzaFormato).split(separator: " ").sorted().joined(separator: " ") + "/" + unita
    }

    static func storie(_ lettura: Lettura, in context: ModelContext) -> [StoriaPrezzi] {
        let schedario = Schedario(context)
        var negozi: [String: String] = [:], formati: [String: (quantita: Double, unita: String)?] = [:]
        // "ESSELUNGA SPA" ed "Esselunga" sono lo stesso negozio
        func negozio(_ nome: String) -> String {
            if let n = negozi[nome] { return n }
            let n = nome.isEmpty ? String(localized: "Senza negozio") : Classificatore.suggerisci(DatiMovimento(descrizione: nome, importo: -1), con: schedario).titolo
            negozi[nome] = n
            return n
        }
        func formato(_ testo: String) -> (quantita: Double, unita: String)? {
            if let f = formati[testo] { return f }
            let f = formatoDaTesto(testo)
            formati[testo] = .some(f)
            return f
        }
        let storie = Dictionary(grouping: lettura.righe.filter { $0.quantita > 0 && $0.totale > 0 }, by: \.prodotto).compactMap { id, righe -> StoriaPrezzi? in
            guard let p = lettura.prodotti[id] else { return nil }
            let acquisti = righe.map { r in
                // con un peso come quantità ("0,735 kg x 2,49") il prezzo è già al chilo
                let pesato = r.quantita != r.quantita.rounded(), scritto = pesato ? nil : formato(r.testo).flatMap { $0.unita == p.unita ? $0.quantita : nil }
                return StoriaPrezzi.Acquisto(id: r.id, prova: r.prova, data: r.data, negozio: negozio(r.negozio), valuta: r.valuta,
                                             confezione: r.prezzoUnitario > 0 ? r.prezzoUnitario : r.totale / r.quantita, scritto: scritto, formato: pesato ? 1 : scritto ?? p.formato,
                                             quantita: r.quantita, voce: r.voce, escluso: r.valuta == "EUR" ? nil : .valuta)
            }
            return StoriaPrezzi(id: id, prodotti: [id], nome: p.nome, unita: p.unita, sfuso: p.unita != "pz" && acquisti.contains { !$0.intera }, categoria: p.categoria, acquisti: acquisti)
        }
        return unisci(storie).map(controlla).sorted { $0.nome.localizedStandardCompare($1.nome) == .orderedAscending }
    }

    /// Toglie dai calcoli i prodotti al banco senza peso, i prezzi letti male e le offerte.
    private static func controlla(_ storia: StoriaPrezzi) -> StoriaPrezzi {
        var s = storia
        // "BANANE 1,83" senza il peso: 1,83 € non è il prezzo al chilo
        if s.sfuso { for i in s.acquisti.indices where s.acquisti[i].escluso == nil && s.acquisti[i].intera && s.acquisti[i].scritto == nil { s.acquisti[i].escluso = .peso } }
        // al banco l'importo cambia ogni volta, di solito di oltre il 10%, e non si ripete quasi mai: è cambiato il peso, non il prezzo
        if s.unita == "pz" {
            let salti = s.negozi.flatMap { n in zip(n.acquisti, n.acquisti.dropFirst()).map { abs(log($1.prezzo / $0.prezzo)) } }
            let senzaFormato = s.validi.filter { $0.formato == nil }
            let ripetuti = senzaFormato.count - Set(senzaFormato.map(\.confezione)).count
            if senzaFormato.count == s.validi.count, mediana(salti) > 0.1, ripetuti * 3 < senzaFormato.count {
                for i in s.acquisti.indices where s.acquisti[i].escluso == nil { s.acquisti[i].escluso = .peso }
            }
        }
        // "12,9" letto al posto di "1,29"
        let prezzi = s.validi.map(\.prezzo).sorted()
        if let tipico = prezzi.isEmpty ? nil : prezzi[prezzi.count / 2] {
            for i in s.acquisti.indices where s.acquisti[i].escluso == nil && !(0.4...2.5).contains(s.acquisti[i].prezzo / tipico) { s.acquisti[i].escluso = .anomalo }
        }
        // un'offerta costa almeno il 10% in meno degli acquisti vicini nello stesso negozio, e si trova meno di una volta su quattro
        let offerte = Set(s.negozi.flatMap { n in
            n.acquisti.indices.filter { k in
                let a = n.acquisti[k], vicini = n.acquisti[max(0, k - 2)..<k] + n.acquisti[(k + 1)..<min(n.acquisti.count, k + 3)]
                return a.prezzo < mediana(vicini.map(\.prezzo)) * 0.9 && n.acquisti.filter { $0.prezzo <= a.prezzo * 1.05 }.count * 4 < n.acquisti.count
            }.map { n.acquisti[$0].id }
        })
        for i in s.acquisti.indices where offerte.contains(s.acquisti[i].id) { s.acquisti[i].escluso = .offerta }
        return s
    }

    /// "Biscotti 350 g" e "Biscotti 320 g" sono registrati come due prodotti: se il secondo comincia quando il primo finisce e la
    /// confezione è cambiata di poco, è lo stesso prodotto rimpicciolito (o ingrandito). Stesso nome e formato: è un doppione.
    private static func unisci(_ storie: [StoriaPrezzi]) -> [StoriaPrezzi] {
        func stesso(_ prima: StoriaPrezzi, _ dopo: StoriaPrezzi) -> Bool {
            guard let a = prima.acquisti.last, let b = dopo.acquisti.first else { return false }
            return a.formato == b.formato || (a.data < b.data && (0.75...1.25).contains((b.formato ?? 0) / (a.formato ?? 1)))
        }
        return Dictionary(grouping: storie, by: { radice($0.nome, $0.unita) }).values.flatMap { gruppo in
            gruppo.sorted { $0.acquisti[0].data < $1.acquisti[0].data }.reduce(into: [StoriaPrezzi]()) { unite, s in
                guard let i = unite.lastIndex(where: { stesso($0, s) }) else { unite.append(s); return }
                let u = unite[i]
                unite[i] = StoriaPrezzi(id: s.id, prodotti: s.prodotti + u.prodotti, nome: s.nome, unita: s.unita, sfuso: s.sfuso || u.sfuso, categoria: s.categoria ?? u.categoria,
                                        acquisti: (u.acquisti + s.acquisti).sorted { $0.data < $1.data })
            }
        }
    }

    // MARK: Carrello

    /// Quanto è cambiato il prezzo di un prodotto in un negozio, dal primo all'ultimo mese in cui è stato comprato.
    struct Variazione {
        let negozio: String
        /// Prezzo tipico (mediana) in quei due mesi: un'offerta isolata pesa poco.
        let prima: Double
        let dopo: Double
        let dal: Date
        let al: Date
        let spesa: Double
        var valore: Double { dopo / prima - 1 }
    }

    /// Prezzi degli ultimi acquisti contro quelli dei primi, in un anno al massimo, e gli stessi mesi secondo l'ISTAT.
    struct Carrello {
        let tu: Double
        /// nil se l'ISTAT non ha ancora pubblicato quei mesi.
        let istat: Double?
        /// Quanto può ballare `tu`: i prezzi confrontati sono pochi e non si muovono tutti insieme.
        let margine: Double
        /// Prodotto → le sue variazioni, una per negozio.
        let variazioni: [PersistentIdentifier: [Variazione]]
        let dal: Date
        let al: Date
        /// Distanza media tra il primo e l'ultimo prezzo.
        let mesi: Double
    }

    static let prodottiMinimi = 5

    /// Media geometrica pesata sulla spesa: un prezzo che sale e poi torna com'era vale zero, a differenza della media
    /// aritmetica mese su mese che continua a salire.
    static func media(_ variazioni: [Variazione]) -> Double {
        exp(variazioni.reduce(0) { $0 + $1.spesa * log($1.dopo / $1.prima) } / variazioni.reduce(0) { $0 + $1.spesa }) - 1
    }

    /// La media delle variazioni di almeno `prodottiMinimi`. L'ISTAT è misurato prodotto per prodotto sugli stessi mesi.
    static func carrello(_ storie: [StoriaPrezzi], serie: ISTAT.Serie, oggi: Date) -> Carrello? {
        func confronta(fino ultimo: Date, con serie: ISTAT.Serie?) -> Carrello? {
            let variazioni = Dictionary(uniqueKeysWithValues: storie.map { ($0.id, $0.variazioni(da: ultimo.aggiungendo(mesi: -12), a: ultimo.inizioMeseSuccessivo)) }.filter { !$0.1.isEmpty })
            guard variazioni.count >= prodottiMinimi else { return nil }
            let tutte = variazioni.values.flatMap { $0 }
            let peso = tutte.reduce(0) { $0 + $1.spesa }
            let tu = media(tutte)
            let scarto = tutte.reduce(0) { $0 + pow($1.spesa / peso * (log($1.dopo / $1.prima) - log(1 + tu)), 2) }.squareRoot()
            let istat = tutte.compactMap { v -> Double? in
                guard let serie, let da = ISTAT.indice(ISTAT.carrello, v.dal, in: serie), let a = ISTAT.indice(ISTAT.carrello, v.al, in: serie) else { return nil }
                return v.spesa / peso * log(a / da)
            }
            return Carrello(tu: tu, istat: istat.count == tutte.count ? exp(istat.reduce(0, +)) - 1 : nil, margine: scarto, variazioni: variazioni,
                            dal: tutte.map(\.dal).min()!, al: tutte.map(\.al).max()!,
                            mesi: tutte.reduce(0) { $0 + $1.spesa / peso * $1.al.timeIntervalSince($1.dal) } / 86_400 / 30.44)
        }
        if let ultimo = ISTAT.ultimoMese(serie), let c = confronta(fino: ultimo, con: serie) { return c }
        return confronta(fino: oggi.inizioMese, con: nil)   // l'ISTAT non ha ancora quei mesi: si mostra solo il proprio
    }

    // MARK: Rincari

    /// Qualcosa che costa più di prima.
    struct Rincaro: Identifiable {
        enum Tipo {
            /// Abbonamento o altro pagamento fisso: `prima` e `dopo` sono gli importi.
            case pagamento
            /// Bolletta che cambia ogni volta: gli ultimi mesi contro gli stessi di un anno prima. Può essere il prezzo o il consumo.
            case bolletta
            /// Prodotto, nello stesso negozio: prezzo della confezione, o al chilo se è venduto a peso.
            case prodotto
            /// Confezione rimpicciolita allo stesso prezzo: `prima` e `dopo` sono quanto contiene.
            case confezione
        }
        let tipo: Tipo
        /// La ricorrenza o il prodotto.
        let oggetto: PersistentIdentifier
        let nome: String
        let categoria: PersistentIdentifier?
        /// Per i prodotti.
        let negozio: String?
        /// "kg" o "l" se `prima` e `dopo` sono al chilo o al litro (o quanto contiene la confezione), "" se sono euro e basta.
        let unita: String
        let prima: Double
        let dopo: Double
        let variazione: Double
        let dal: Date
        /// Quanto costa in più in un anno, per quanto lo si compra.
        let euroAnno: Double
        var id: [AnyHashable] { [oggetto, negozio] }
    }

    /// Ciò che è rincarato nell'ultimo anno e lo è ancora, dal più pesante: pagamenti fissi, bollette, prodotti e confezioni.
    static func rincari(_ storie: [StoriaPrezzi], in context: ModelContext, oggi: Date) -> [Rincaro] {
        let ricorrenze = (try? context.fetch(FetchDescriptor<Ricorrenza>(predicate: #Predicate { $0.attiva && !$0.ignorata }))) ?? []
        let pagamenti = ricorrenze.compactMap { r -> Rincaro? in
            guard r.tipo == .spesa else { return nil }
            func rincaro(_ tipo: Rincaro.Tipo, _ prima: Double, _ dopo: Double, dal: Date, euroAnno: Double) -> Rincaro {
                Rincaro(tipo: tipo, oggetto: r.persistentModelID, nome: r.nome, categoria: r.categoria?.persistentModelID, negozio: nil, unita: "",
                        prima: prima, dopo: dopo, variazione: dopo / prima - 1, dal: dal, euroAnno: euroAnno)
            }
            if r.importoVariabile || aConsumo.contains(r.sottocategoria) { return bolletta(r, oggi: oggi).map { rincaro(.bolletta, $0.prima, $0.dopo, dal: $0.dal, euroAnno: $0.dopo - $0.prima) } }
            return Ricorrenti.rincaro(r, entro: 365, oggi: oggi).map { rincaro(.pagamento, $0.prima, $0.dopo, dal: $0.dal, euroAnno: $0.aumentoAnnuo) }
        }
        let anno = oggi.aggiungendo(mesi: -12), recente = oggi.aggiungendo(mesi: -4)
        let prodotti = storie.flatMap { s in s.negozi.compactMap { rincaro(s, negozio: $0.nome, $0.acquisti, anno: anno, recente: recente, oggi: oggi) } }
        return (pagamenti + prodotti).filter { $0.euroAnno >= 1 }.sorted { $0.euroAnno > $1.euroAnno }   // sotto l'euro l'anno è rumore
    }

    /// Bollette degli ultimi 4 mesi contro quelle degli stessi giorni di un anno prima (almeno il 5% e 5 € in più).
    private static func bolletta(_ r: Ricorrenza, oggi: Date) -> (prima: Double, dopo: Double, dal: Date)? {
        let pagate = r.movimenti.filter { $0.importo < 0 }
        let recenti = pagate.filter { $0.data > oggi.aggiungendo(mesi: -4) && $0.data <= oggi }
        var prima = 0.0
        for m in recenti {
            let atteso = m.data.aggiungendo(mesi: -12)
            guard let v = pagate.min(by: { abs($0.data.timeIntervalSince(atteso)) < abs($1.data.timeIntervalSince(atteso)) }), abs(v.data.timeIntervalSince(atteso)) < 20 * 86_400 else { return nil }
            prima -= v.importo
        }
        let dopo = recenti.reduce(0) { $0 - $1.importo }
        guard let dal = recenti.map(\.data).min(), dopo > prima * 1.05, dopo - prima >= 5 else { return nil }
        return (prima, dopo, dal)
    }

    /// Gli ultimi due prezzi superano di oltre il 5% quello tipico dei 12 mesi prima, nello stesso negozio: uno solo può essere un
    /// errore o la fine di un'offerta. Servono almeno due prezzi di prima, e che il prodotto si compri ancora.
    private static func rincaro(_ s: StoriaPrezzi, negozio: String, _ acquisti: [StoriaPrezzi.Acquisto], anno: Date, recente: Date, oggi: Date) -> Rincaro? {
        guard let ultimo = acquisti.last, ultimo.data > recente else { return nil }
        let anno = acquisti.filter { $0.data > anno }
        let unitaAnno = unitaAnno(anno, oggi: oggi)
        func rincaro(_ tipo: Rincaro.Tipo, _ prima: Double, _ dopo: Double, _ variazione: Double, dal: Date) -> Rincaro {
            Rincaro(tipo: tipo, oggetto: s.id, nome: s.nome, categoria: s.categoria, negozio: negozio, unita: s.sfuso || tipo == .confezione ? s.unita : "",
                    prima: prima, dopo: dopo, variazione: variazione, dal: dal, euroAnno: unitaAnno * ultimo.prezzo * variazione / (1 + variazione))
        }
        if let c = confezionePiùPiccola(anno) { return rincaro(.confezione, c.prima, c.dopo, c.variazione, dal: c.dal) }
        let precedenti = anno.dropLast(2).map(\.prezzo).sorted()
        guard precedenti.count >= 2 else { return nil }
        let tipico = precedenti[precedenti.count / 2]
        guard let dal = anno.suffix(2).allSatisfy({ $0.prezzo > tipico * 1.05 }) ? anno.reversed().prefix(while: { $0.prezzo > tipico * 1.05 }).last?.data : nil else { return nil }
        return rincaro(.prodotto, tipico * (ultimo.formato ?? 1), ultimo.confezione, ultimo.prezzo / tipico - 1, dal: dal)
    }

    /// Ultimo passaggio a una confezione più piccola a un prezzo simile (±5%), se il chilo o il litro costa davvero di più.
    static func confezionePiùPiccola(_ acquisti: [StoriaPrezzi.Acquisto]) -> (prima: Double, dopo: Double, variazione: Double, dal: Date)? {
        guard let i = acquisti.indices.dropFirst().last(where: { (acquisti[$0].formato ?? 0) < (acquisti[$0 - 1].formato ?? 0) * 0.99 }),
              let f0 = acquisti[i - 1].formato, let f1 = acquisti[i].formato, f1 > 0,
              acquisti[i...].allSatisfy({ $0.formato == f1 }), !acquisti[..<i].contains(where: { $0.formato == f1 }) else { return nil }   // non due confezioni comprate a turno
        let prima = mediana(acquisti[..<i].suffix(3).map(\.confezione)), dopo = mediana(acquisti[i...].prefix(3).map(\.confezione))
        let variazione = (dopo / f1) / (prima / f0) - 1
        guard abs(dopo / prima - 1) <= 0.05, variazione > 0.02 else { return nil }
        return (f0, f1, variazione, acquisti[i].data)
    }

    /// Quante unità (kg, litri, pezzi) si comprano in un anno. Con meno di un anno di scontrini si riporta all'anno, ma mai da meno di 3 mesi.
    private static func unitaAnno(_ acquisti: [StoriaPrezzi.Acquisto], oggi: Date) -> Double {
        guard let primo = acquisti.first else { return 0 }
        let giorni = min(max(oggi.timeIntervalSince(primo.data) / 86_400, 90), 365)
        return acquisti.reduce(0) { $0 + $1.quantita * ($1.formato ?? 1) } * 365 / giorni
    }

    // MARK: Dove costa meno

    /// Lo stesso prodotto si trova a meno in un altro negozio dove l'utente va già.
    struct Convenienza: Identifiable {
        let id: PersistentIdentifier
        let nome: String
        let categoria: PersistentIdentifier?
        /// "kg" o "l" se i prezzi sono al chilo o al litro, "" se sono di una confezione.
        let unita: String
        /// Dove costa meno, e l'ultimo prezzo pieno.
        let negozio: String
        let prezzo: Double
        /// Dove si spende di più per questo prodotto, tra gli altri.
        let altro: String
        let prezzoAltro: Double
        /// Risparmio in un anno comprandolo sempre dove costa meno.
        let euroAnno: Double
    }

    /// Prodotti comprati negli ultimi 6 mesi in più negozi (almeno due volte in ognuno), con oltre il 5% di differenza.
    static func convenienze(_ storie: [StoriaPrezzi], oggi: Date) -> [Convenienza] {
        let recenti = oggi.aggiungendo(mesi: -6)
        return storie.compactMap { s in
            let negozi = s.negozi.map { n in (nome: n.nome, acquisti: n.acquisti.filter { $0.data > recenti }) }.filter { $0.acquisti.count >= 2 }
                .map { (nome: $0.nome, prezzo: $0.acquisti.last!.prezzo, unitaAnno: unitaAnno($0.acquisti, oggi: oggi)) }
            guard let migliore = negozi.min(by: { $0.prezzo < $1.prezzo }) else { return nil }
            let cari = negozi.filter { $0.prezzo > migliore.prezzo * 1.05 }
            guard let altro = cari.max(by: { $0.prezzo * $0.unitaAnno < $1.prezzo * $1.unitaAnno }) else { return nil }
            let confezione = s.validi.last?.formato ?? 1
            return Convenienza(id: s.id, nome: s.nome, categoria: s.categoria, unita: s.sfuso ? s.unita : "",
                               negozio: migliore.nome, prezzo: migliore.prezzo * confezione, altro: altro.nome, prezzoAltro: altro.prezzo * confezione,
                               euroAnno: cari.reduce(0) { $0 + ($1.prezzo - migliore.prezzo) * $1.unitaAnno })
        }.sorted { $0.euroAnno > $1.euroAnno }
    }
}

/// Cosa si mette nel serbatoio: un prodotto come gli altri, col prezzo al litro (il metano al chilo). Il distributore lo dice sullo scontrino, o lo
/// scrive l'utente nella pagina del pagamento.
enum Carburante {
    static let voce = "Trasporti/Carburante"
    static var tipi: [(nome: String, unita: String, parole: Set<String>)] {
        [(String(localized: "Benzina"), "l", ["benzina", "piombo", "super", "unleaded", "sp95", "e5", "e10"]), (String(localized: "Diesel"), "l", ["diesel", "gasolio", "b7"]),
         ("GPL", "l", ["gpl", "lpg", "autogas"]), (String(localized: "Metano"), "kg", ["metano", "cng", "gnc"])]
    }
    private static let speciali: Set<String> = ["plus", "premium", "supreme", "power", "hi", "blu", "blue", "optimum", "racing", "100", "speciale", "special", "excellium", "ultimate", "hvo"]

    /// Quello di una riga di scontrino ("GASOLIO SELF"). I carburanti speciali costano di più: restano prodotti a parte.
    static func nome(di testo: String) -> String? {
        let parole = Set(Classificatore.normalizza(testo).split(separator: " ").map(String.init))
        return parole.isDisjoint(with: speciali) ? tipi.first { !parole.isDisjoint(with: $0.parole) }?.nome : nil
    }

    /// "1,789", "1.789" e "1789" sono lo stesso prezzo al litro.
    static func prezzo(_ testo: String) -> Double? {
        guard let v = leggiNumero(testo), v > 0, v.isFinite else { return nil }
        return [1.0, 100, 1000].map { v / $0 }.first { (0.3...3.5).contains($0) } ?? v
    }

    /// L'ultimo segnato: chi ha una macchina sola non deve sceglierlo ogni volta.
    static func ultimo(in context: ModelContext) -> String? {
        var d = FetchDescriptor<Movimento>(predicate: #Predicate { $0.prezzoUnitario != nil }, sortBy: [SortDescriptor(\.data, order: .reverse)])
        d.fetchLimit = 1
        return try? context.fetch(d).first?.carburante?.nome
    }

    /// `prezzo` nil: l'utente l'ha tolto.
    static func segna(_ nome: String, prezzo: Double?, su m: Movimento, in context: ModelContext) {
        let prima = m.carburante
        m.prezzoUnitario = prezzo
        m.carburante = prezzo == nil ? nil : SalvataggioScansione.indiceProdotti(in: context)[SalvataggioScansione.chiaveProdotto(nome)] ?? {
            let p = Prodotto(nome: nome, unita: tipi.first { $0.nome == nome }?.unita ?? "l", formato: 1)
            context.insert(p)
            (p.categoria, p.sottocategoria) = (m.categoria, m.sottocategoria)
            return p
        }()
        if let prima, prima !== m.carburante { SalvataggioScansione.eliminaSenzaAcquisti([prima], in: context) }
    }
}

extension StoriaPrezzi {
    /// Una variazione per ogni negozio in cui il prodotto è stato comprato in almeno due mesi diversi, tra `da` e `a`.
    func variazioni(da: Date, a: Date) -> [CalcoloInflazione.Variazione] {
        negozi.compactMap { negozio, tutti in
            let acquisti = tutti.filter { $0.data >= da && $0.data < a }
            guard let dal = acquisti.first?.data.inizioMese, let al = acquisti.last?.data.inizioMese, dal < al else { return nil }
            let secondo = dal.inizioMeseSuccessivo
            return CalcoloInflazione.Variazione(negozio: negozio, prima: mediana(acquisti.filter { $0.data < secondo }.map(\.prezzo)), dopo: mediana(acquisti.filter { $0.data >= al }.map(\.prezzo)),
                                                dal: dal, al: al, spesa: acquisti.reduce(0) { $0 + $1.confezione * $1.quantita })
        }
    }
}
