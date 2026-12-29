import Foundation

/// Uno scontrino o una fattura comunicati al Sistema Tessera Sanitaria da farmacie, medici e strutture.
struct DocumentoTS: Codable, Equatable, Identifiable {
    struct Voce: Codable, Equatable {
        /// Com'è scritto nel file: "FC - Farmaco", "AA - Altre spese"…
        var tipo: String
        var importo: Decimal
        /// Reso dallo stesso venditore (storno, nota di credito).
        var rimborso: Decimal = 0
    }

    /// Stabile tra un'importazione e l'altra: così una risposta dell'utente non si perde riscaricando il file.
    var id: String
    var pagamento: Date
    var numero: String
    var erogatore: String
    var partitaIva: String
    /// nil = il file non lo dice.
    var tracciato: Bool?
    var totale: Decimal
    var voci: [Voce]
    /// Risposta dell'utente su una visita che il file dà in contanti: "si" = struttura pubblica o convenzionata, o pagata con la carta; "no"; nil = da chiedere.
    var convenzionata: String?
    /// Il file scrive tutto in maiuscolo: qui il nome è pulito come quelli della banca. Si calcola una volta sola, all'importazione.
    private(set) var nome = ""

    init(id: String, pagamento: Date, numero: String, erogatore: String, partitaIva: String, tracciato: Bool?, totale: Decimal, voci: [Voce]) {
        (self.id, self.pagamento, self.numero, self.erogatore, self.partitaIva, self.tracciato, self.totale, self.voci) = (id, pagamento, numero, erogatore, partitaIva, tracciato, totale, voci)
        let n = LetturaMovimento(DatiMovimento(descrizione: erogatore, importo: 0, controparte: erogatore)).nome
        nome = n.contains(" ") ? n : erogatore.capitalized(with: localeIT)   // "Farmacia Roma" senza la città non dice più quale
    }

    /// Tipi di spesa del Sistema TS, raggruppati per cosa ne fa il 730.
    enum Genere {
        /// Farmaci, ticket, dispositivi medici, protesi: valgono anche se pagati in contanti.
        case farmaco
        /// Visite, esami, cure: in contanti valgono solo se la struttura è pubblica o convenzionata.
        case prestazione
        case farmacoVeterinario, visitaVeterinaria
        /// Integratori, parafarmaci, estetica: di norma non si detraggono.
        case esclusa
    }

    static func genere(_ tipo: String) -> Genere {
        let n = Classificatore.normalizza(tipo)
        let codice = n.split(separator: " ").first.map(String.init) ?? ""
        switch codice {
        case "tk", "fc", "ad", "pi": return .farmaco
        case "fv": return .farmacoVeterinario
        case "sv": return .visitaVeterinaria
        case "aa", "ic": return .esclusa
        case "sr", "sp", "as", "ct": return .prestazione
        default: break
        }
        func dice(_ parole: String...) -> Bool { parole.contains { n.contains($0) } }
        if dice("veterinar") { return dice("farmac", "medicinal") ? .farmacoVeterinario : .visitaVeterinaria }
        if dice("ticket", "dispositiv", "protes") || (dice("farmac", "medicinal") && !dice("parafarmac")) { return .farmaco }
        if dice("altre spese", "parafarmac", "integrator", "cosmetic") || (dice("estetic") && !dice("esclus")) { return .esclusa }
        return .prestazione
    }

    private func somma(_ generi: Genere...) -> Decimal {
        voci.filter { generi.contains(Self.genere($0.tipo)) }.reduce(0) { $0 + $1.importo - $1.rimborso }
    }

    var esclusi: Decimal { somma(.esclusa) }
    /// Visite pagate in contanti: valgono solo da una struttura pubblica o convenzionata, e il file non dice se lo è. Chi incassa può
    /// anche aver dimenticato di scrivere che era stata usata la carta.
    func daChiedere(conCarta: Bool) -> Decimal { tracciato == false && !conCarta && convenzionata == nil ? somma(.prestazione, .visitaVeterinaria) : 0 }
    /// Quanto vale per il 730. `conCarta`: l'app ha visto il pagamento su un conto, quindi è tracciabile anche se il file dice di no.
    func quota(voce: String, conCarta: Bool) -> Decimal {
        let ancheInContanti = voce == "veterinarie" ? somma(.farmacoVeterinario) : somma(.farmaco)
        let soloTracciate = voce == "veterinarie" ? somma(.visitaVeterinaria) : somma(.prestazione)
        let vale = tracciato != false || conCarta || convenzionata == "si"
        return max(0, ancheInContanti + (vale ? soloTracciate : 0))
    }
    /// "sanitarie" o "veterinarie": uno scontrino di farmacia con tutte e due conta per la parte più grande.
    var voce: String { somma(.farmacoVeterinario, .visitaVeterinaria) > somma(.farmaco, .prestazione) ? "veterinarie" : "sanitarie" }
}

/// Il file che ogni cittadino scarica dal Sistema Tessera Sanitaria ("Consultazione spese sanitarie", "Scarica tutte le spese").
/// Le colonne si riconoscono dall'intestazione, mai dalla posizione: il portale le ha già cambiate.
enum FileTS {

    enum Errore: LocalizedError {
        case colonne([String])
        case vuoto
        var errorDescription: String? {
            switch self {
            case .colonne(let trovate) where trovate.isEmpty: String(localized: "Nel file non trovo una tabella di spese.")
            case .colonne(let trovate): String(localized: "Nel file non trovo le colonne con la data e l'importo delle spese. Ho visto: \(trovate.prefix(8).joined(separator: ", ")).")
            case .vuoto: String(localized: "Nel file ci sono le colonne giuste ma nessuna spesa. Hai scelto l'anno giusto sul sito?")
            }
        }
    }

    struct Colonne: Equatable {
        var pagamento, emissione, numero, erogatore, partitaIva, metodo, totale, tipo, importo, rimborso: Int?
        /// Senza una data e un importo non è una tabella di spese.
        var valide: Bool { (pagamento ?? emissione) != nil && (importo ?? totale) != nil }
    }

    static func leggi(_ dati: Data) throws -> [DocumentoTS] {
        var viste: [String] = []
        let trovati = try FoglioDiCalcolo.cerca(dati) { f -> [DocumentoTS]? in
            // le prime righe portano il titolo e il nome dell'assistito
            for (i, r) in f.prefix(40).enumerated() {
                let c = colonne(r.map(\.scritta), righe: Array(f.dropFirst(i + 1).prefix(60)))
                if c.valide { return documenti(f.dropFirst(i + 1), c) }
            }
            if viste.isEmpty { viste = f.max { $0.count < $1.count }?.map(\.scritta).filter { !$0.isEmpty } ?? [] }
            return nil
        }
        guard let trovati else { throw Errore.colonne(viste) }
        guard !trovati.isEmpty else { throw Errore.vuoto }
        return trovati
    }

    static func colonne(_ intestazione: [String], righe: [[FoglioDiCalcolo.Cella]]) -> Colonne {
        var c = Colonne(), tipi: [Int] = []
        for (i, scritta) in intestazione.enumerated() {
            let n = " " + Classificatore.normalizza(scritta) + " "
            func dice(_ parole: String...) -> Bool { parole.contains { n.contains($0) } }
            func metti(_ campo: WritableKeyPath<Colonne, Int?>) { if c[keyPath: campo] == nil { c[keyPath: campo] = i } }
            if dice("rimbors", "storn", "note di credito") { metti(\.rimborso) }
            else if dice(" data ") {
                if dice("pagament") { metti(\.pagamento) } else if !dice("invio", "trasmission", "inseriment", "nascita") { metti(\.emissione) }
            }
            else if dice("partita iva", " p iva ", " piva ") { metti(\.partitaIva) }
            else if dice("codice fiscale") { continue }
            else if dice("metodo", "modalita", "tracciat", "tracciabil") { metti(\.metodo) }
            else if dice("importo", "spesa sostenuta", " euro ", "totale") { if dice("total", "document") { metti(\.totale) } else { metti(\.importo) } }
            else if dice("tipo", "natura", "voce di spesa", "categoria") { tipi.append(i) }
            else if dice("denominazione", "erogatore", "emess", "ragione sociale", "struttura") { metti(\.erogatore) }
            else if dice("numero", " n documento", " n fattura", " num ") { metti(\.numero) }
        }
        // "Tipologia" c'è due volte: chi ha emesso il documento (Farmacie…) e la spesa ("FC - Farmaco"). La seconda ha un codice di due
        // lettere; senza codici è quella subito prima dell'importo.
        func codici(_ i: Int) -> Int { righe.filter { r in r.indices.contains(i) && r[i].scritta.prefixMatch(of: #/[A-Z]{2}(\s*-|$)/#) != nil }.count }
        let dellErogatore = tipi.filter { Classificatore.normalizza(intestazione[$0]).contains("erogatore") }
        let candidati = tipi.filter { !dellErogatore.contains($0) }
        c.tipo = candidati.filter { codici($0) > 0 }.max { codici($0) < codici($1) }
            ?? candidati.last { t in c.importo.map { t < $0 } ?? true } ?? candidati.last
        return c
    }

    private static func documenti(_ righe: ArraySlice<[FoglioDiCalcolo.Cella]>, _ c: Colonne) -> [DocumentoTS] {
        var fatti: [DocumentoTS] = [], visti: [String: Int] = [:]
        for r in righe {
            func cella(_ i: Int?) -> FoglioDiCalcolo.Cella { i.flatMap { r.indices.contains($0) ? r[$0] : nil } ?? .vuota }
            // nomi e numeri veri sono brevi: un testo lunghissimo resterebbe nel database per sempre
            func scritta(_ i: Int?) -> String { String(String.UnicodeScalarView(cella(i).scritta.unicodeScalars.prefix(200))) }
            if r.contains(where: { (Classificatore.normalizza($0.scritta) + " ").hasPrefix("totale ") }) { continue }   // l'ultima riga del file
            let pagato = importo(cella(c.importo)), totale = importo(cella(c.totale))
            let voce = (pagato ?? totale).map { DocumentoTS.Voce(tipo: scritta(c.tipo), importo: $0, rimborso: abs(importo(cella(c.rimborso)) ?? 0)) }
            guard let giorno = data(cella(c.pagamento)) ?? data(cella(c.emissione)) else {
                // celle unite: le altre voci dello stesso scontrino hanno vuota la parte del documento
                if let voce, !fatti.isEmpty, scritta(c.numero).isEmpty, scritta(c.erogatore).isEmpty { fatti[fatti.count - 1].voci.append(voce) }
                continue
            }
            guard let voce else { continue }
            let numero = scritta(c.numero), piva = scritta(c.partitaIva).filter(\.isNumber), chi = scritta(c.erogatore)
            // un file che ripete i dati del documento a ogni voce: stesso numero, stesso venditore, stesso giorno
            if !numero.isEmpty, let u = fatti.last, u.numero == numero, u.partitaIva == piva, u.erogatore == chi, u.pagamento == giorno {
                fatti[fatti.count - 1].voci.append(voce)
                if c.totale == nil { fatti[fatti.count - 1].totale += voce.importo }
                continue
            }
            let metodo = Classificatore.normalizza(scritta(c.metodo))
            let tracciato: Bool? = metodo.isEmpty ? nil : !(metodo.hasPrefix("non") || metodo.hasPrefix("no") || metodo.contains("contant"))
            let base = ParserEstratto.impronta("\(numero)|\(piva)|\(Classificatore.chiave(chi))|\(formatoData("yyyy-MM-dd").string(from: giorno))|\(totale ?? voce.importo)")
            let n = visti[base, default: 0]
            visti[base] = n + 1
            fatti.append(DocumentoTS(id: base + (n > 0 ? "#\(n)" : ""), pagamento: giorno, numero: numero, erogatore: chi, partitaIva: piva,
                                     tracciato: tracciato, totale: totale ?? voce.importo, voci: [voce]))
        }
        return fatti
    }

    /// Un giorno scritto come testo ("13/09/2026") o come numero di Excel (giorni dal 30 dicembre 1899).
    static func data(_ c: FoglioDiCalcolo.Cella) -> Date? {
        switch c {
        case .vuota: return nil
        case .numero(let n):
            guard (36_526..<73_051).contains(n) else { return nil }   // dal 2000 al 2099
            return calendario.date(byAdding: .day, value: Int(n), to: calendario.date(from: DateComponents(year: 1899, month: 12, day: 30))!)
        case .testo(let s): return ["dd/MM/yyyy", "dd-MM-yyyy", "yyyy-MM-dd", "dd.MM.yyyy", "dd/MM/yy"].lazy.compactMap { ParserEstratto.leggiData(s, formato: $0) }.first
        }
    }

    static func importo(_ c: FoglioDiCalcolo.Cella) -> Decimal? {
        switch c {
        case .vuota: nil
        case .numero(let n): abs(n) < 1_000_000 ? Decimal(centesimi: n) : nil
        case .testo(let s):
            // "1.234" con tre cifre dopo il punto sono migliaia, "12.50" no
            ParserEstratto.leggiImporto(s, virgolaDecimale: s.contains(",") || s.firstMatch(of: #/\.\d{3}(\D|$)/#) != nil).flatMap { abs($0) < 1_000_000 ? Decimal(centesimi: $0) : nil }
        }
    }

    // MARK: Abbinamento ai movimenti

    /// Per ogni documento il pagamento dell'app che gli corrisponde: stesso importo, nei giorni giusti, e un nome, una partita IVA o una
    /// categoria che parli di salute. Un pagamento vale per un documento solo.
    static func abbina(_ documenti: [DocumentoTS], _ movimenti: [Movimento]) -> [String: Movimento] {
        var esito: [String: Movimento] = [:], usati: Set<ObjectIdentifier> = []
        var coppie: [(peso: (Int, Int), documento: DocumentoTS, movimento: Movimento)] = []
        let perImporto = Dictionary(grouping: movimenti.filter { $0.tipo == .spesa && $0.importo < 0 }) { Decimal(centesimi: -$0.importo) }
        for d in documenti {
            for m in perImporto[d.totale] ?? [] {
                let giorni = Abbinamento.giorni(da: d.pagamento, a: m.data)   // la banca contabilizza dopo
                guard (-1...Abbinamento.giorniAddebito).contains(giorni) else { continue }
                let stessaPiva = !d.partitaIva.isEmpty && m.scontrino?.partitaIva.filter(\.isNumber) == d.partitaIva
                let nome = d.erogatore.isEmpty ? 1 : Abbinamento.distanzaNomi(m.titolo + " " + m.descrizioneOriginale, d.erogatore)
                let salute = ["Salute", "Animali domestici"].contains { DatiIniziali.è(m.categoria, $0) }
                let sconosciuto = m.categoria == nil || DatiIniziali.è(m.categoria, "Altro")
                // stesso importo e stesso giorno non bastano: una spesa al supermercato non diventa una visita
                guard stessaPiva || nome == 0 || (nome != nil && (salute || sconosciuto)) else { continue }
                coppie.append(((stessaPiva ? 0 : nome == 0 ? 1 : salute ? 2 : 3, abs(giorni)), d, m))
            }
        }
        for c in coppie.sorted(by: { $0.peso < $1.peso }) where esito[c.documento.id] == nil && usati.insert(ObjectIdentifier(c.movimento)).inserted {
            esito[c.documento.id] = c.movimento
        }
        return esito
    }
}
