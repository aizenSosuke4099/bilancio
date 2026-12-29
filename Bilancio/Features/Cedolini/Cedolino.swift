import Foundation
import PDFKit

/// Una busta paga. Sta nei dati fiscali del suo anno (`DatiFiscali.cedolini`): dice il lordo e le trattenute che il conto non vede, i contributi al fondo
/// pensione, e ciò che il 730 sa prima che arrivi la Certificazione Unica.
struct Cedolino: Codable, Equatable, Identifiable {
    /// Una riga del cedolino, con segno.
    struct Voce: Codable, Equatable { let nome: String; let importo: Double }

    /// Primo giorno del mese.
    var mese = Date()
    /// 13 e 14 per le mensilità in più, 0 per le altre.
    var aggiuntiva = 0
    var datore = ""
    var netto = 0.0
    /// Il lordo del mese.
    var competenze = 0.0
    /// A carico di chi lavora, fondo pensione compreso.
    var contributi = 0.0
    /// IRPEF e addizionali.
    var imposte = 0.0
    /// Tutto il resto: pasti, assenze, imposte sostitutive.
    var trattenute = 0.0
    var voci: [Voce] = []
    /// Fondo pensione: quanto ci mettono lui, il datore e il TFR.
    var fondo = ""
    var fondoLavoratore = 0.0, fondoAzienda = 0.0, fondoTFR = 0.0
    /// Dall'inizio dell'anno, con questo datore.
    var imponibileAnno = 0.0, lordaAnno = 0.0, detrazioniAnno = 0.0, pagataAnno = 0.0
    /// Giorni di detrazione del mese.
    var giorni = 0
    /// Ore che restano; nil se il cedolino non lo dice.
    var ferie: Double?
    var permessi: Double?

    init() {}
    /// Un campo nuovo, mancante o illeggibile non fa perdere gli altri.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        mese = c.valore(.mese, Date()); aggiuntiva = c.valore(.aggiuntiva, 0); datore = c.valore(.datore, ""); netto = c.valore(.netto, 0); competenze = c.valore(.competenze, 0)
        contributi = c.valore(.contributi, 0); imposte = c.valore(.imposte, 0); trattenute = c.valore(.trattenute, 0); voci = c.valore(.voci, []); fondo = c.valore(.fondo, "")
        fondoLavoratore = c.valore(.fondoLavoratore, 0); fondoAzienda = c.valore(.fondoAzienda, 0); fondoTFR = c.valore(.fondoTFR, 0)
        imponibileAnno = c.valore(.imponibileAnno, 0); lordaAnno = c.valore(.lordaAnno, 0); detrazioniAnno = c.valore(.detrazioniAnno, 0); pagataAnno = c.valore(.pagataAnno, 0)
        giorni = c.valore(.giorni, 0); ferie = c.valore(.ferie, nil); permessi = c.valore(.permessi, nil)
    }

    /// Lo stesso cedolino importato di nuovo prende il posto di quello vecchio.
    var id: String { "\(mese.anno)-\(calendario.component(.month, from: mese))-\(aggiuntiva)-\(Classificatore.chiave(datore))" }
    var alFondo: Double { (fondoLavoratore + fondoAzienda + fondoTFR).centesimi }
    /// Dal lordo, tolte le trattenute, si arriva al netto. Il netto è arrotondato all'euro, e il resto passa al mese dopo.
    var quadra: Bool { abs(competenze - contributi - imposte - trattenute - netto) < 2 }
    var nome: String {
        switch aggiuntiva {
        case 13: String(localized: "Tredicesima \(String(mese.anno))")
        case 14: String(localized: "Quattordicesima \(String(mese.anno))")
        default: mese.meseAnno
        }
    }
}

// MARK: - Lettura

extension Cedolino {
    private typealias Parola = ParserEstratto.Parola
    private typealias Campo = ArchivioCedolini.Campo

    /// Un file può averne più d'uno, e uno può occupare più pagine: i totali stanno sull'ultima.
    static func leggi(_ pagine: [[ParserEstratto.Parola]], imparate: [String: ArchivioCedolini.Campo] = [:]) -> [Cedolino] {
        var letti: [Cedolino] = [], aperto: Cedolino?
        for parole in pagine {
            guard var c = pagina(parole, imparate) else { continue }
            if let a = aperto, a.mese == c.mese, a.aggiuntiva == c.aggiuntiva {
                c.voci = a.voci + c.voci
                (c.fondoLavoratore, c.fondoAzienda, c.fondoTFR) = (max(a.fondoLavoratore, c.fondoLavoratore), max(a.fondoAzienda, c.fondoAzienda), max(a.fondoTFR, c.fondoTFR))
            }
            aperto = c.netto == 0 ? c : nil
            if c.netto > 0 { letti.append(c) }
        }
        return letti
    }

    private static func pagina(_ parole: [Parola], _ imparate: [String: Campo]) -> Cedolino? {
        let righe = righe(parole), testo = Classificatore.normalizza(righe.map { $0.map(\.testo).joined(separator: " ") }.joined(separator: " \n "))
        guard testo.contains(#/\b(?:trattenute|ritenute)\b/#), testo.contains(#/\b(?:irpef|imposta|inps)\b/#), let p = periodo(testo) else { return nil }
        let caselle = caselle(righe)
        /// I numeri che possono essere quel campo, dall'etichetta più precisa.
        func candidati(_ c: Campo) -> [Double] {
            caselle.enumerated().compactMap { i, k in ArchivioCedolini.posto(k.etichetta, c, imparate: imparate).map { ($0, i, k.valore) } }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
        }

        var c = Cedolino()
        (c.mese, c.aggiuntiva) = p
        c.datore = datore(righe)
        leggiVoci(righe, &c)
        let piu = c.voci.reduce(0) { $0 + max(0, $1.importo) }.centesimi, meno = -c.voci.reduce(0) { $0 + min(0, $1.importo) }.centesimi
        /// Senza il totale si sommano le righe.
        func righeDi(_ campo: Campo) -> Double { -c.voci.filter { $0.importo < 0 && ArchivioCedolini.riga($0.nome, campo) }.reduce(0) { $0 + $1.importo }.centesimi }
        c.contributi = candidati(.contributi).first ?? righeDi(.righeContributi)
        c.imposte = candidati(.imposte).first ?? righeDi(.righeImposte)
        // il conto dice se si è capito: dal lordo, tolte le trattenute, si arriva al netto. Certi programmi contano lì anche contributi e imposte, altri no
        let netti = stellato(parole) + candidati(.netto), lordi = candidati(.lordo) + [piu].filter { $0 > 0 }, tutte = candidati(.trattenute) + [0, meno]
        let fisse = c.contributi + c.imposte
        let giusta = netti.lazy.flatMap { n in lordi.lazy.flatMap { l in tutte.lazy.map { (n, l, $0) } } }.first { n, l, t in abs(l - t - n) < 2 && t >= fisse || abs(l - fisse - t - n) < 2 }
        if let (n, l, t) = giusta { (c.netto, c.competenze, c.trattenute) = (n, l, abs(l - fisse - t - n) < 2 ? t : (t - fisse).centesimi) } else {
            (c.competenze, c.trattenute) = (lordi.first ?? 0, tutte[0])
            // nessuna etichetta per il netto: è il più grande, di quelli che fanno tornare il conto
            c.netto = netti.first ?? caselle.filter { k in k.valore > 0 && k.valore < c.competenze && tutte.contains { abs(c.competenze - $0 - k.valore) < 2 || abs(c.competenze - fisse - $0 - k.valore) < 2 } }.max { $0.altezza < $1.altezza }?.valore ?? 0
        }
        // lo stesso nome può stare sul numero del mese e su quello dall'inizio dell'anno, che non è mai più piccolo
        (c.imponibileAnno, c.lordaAnno) = (candidati(.imponibileAnno).max() ?? 0, candidati(.lordaAnno).max() ?? 0)
        (c.detrazioniAnno, c.pagataAnno) = (candidati(.detrazioniAnno).max() ?? 0, candidati(.pagataAnno).max() ?? 0)
        c.giorni = candidati(.giorni).first { $0 <= 31 }.map { Int($0) } ?? testo.firstMatch(of: #/\bgg detr\w* (\d{1,2})\b/#).flatMap { Int($0.output.1) } ?? 0
        (c.ferie, c.permessi) = (candidati(.ferie).first, candidati(.permessi).first)
        for (campo, ore) in residui(righe) + saldi(righe) { if campo == .ferie { c.ferie = ore } else { c.permessi = (c.permessi ?? 0) + ore } }
        if c.fondo.isEmpty, c.alFondo > 0, let v = ArchivioEsercenti.prodotto(nominatoIn: testo.split(separator: " ").map(String.init)), v.prodotto == .fondoPensione { c.fondo = v.nome }
        return c.competenze > 0 || !c.voci.isEmpty ? c : nil
    }

    /// Un numero corretto dall'utente: la casella in cui sta dice con che etichetta cercarlo la prossima volta.
    static func etichetta(di valore: Double, in pagine: [[ParserEstratto.Parola]]) -> String? {
        pagine.lazy.flatMap { caselle(righe($0)) }.first { abs($0.valore - valore) < 0.005 }?.etichetta.joined()
    }

    /// Anche in inglese e in tedesco: le multinazionali, e i cedolini dell'Alto Adige.
    private static let nomiMesi = ["gennaio january januar", "febbraio february februar", "marzo march marz", "aprile april", "maggio may mai", "giugno june juni", "luglio july juli", "agosto august", "settembre september",
                                   "ottobre october oktober", "novembre november", "dicembre december dezember"].map { $0.split(separator: " ") }

    /// "NOVEMBRE 2026", "13MA MENS. 2026", "Tredicesima mensilità 2026", "11/2026".
    private static func periodo(_ testo: String) -> (mese: Date, aggiuntiva: Int)? {
        func primo(_ anno: Substring, _ mese: Int) -> Date { calendario.date(from: DateComponents(year: Int(anno), month: mese))! }
        if let m = testo.firstMatch(of: #/\b(13|14|tredicesima|quattordicesima)\s?(?:ma|a|esima)?(?: mens\w*)? (20\d\d)\b/#) {
            let tredici = m.output.1.hasPrefix("13") || m.output.1.hasPrefix("tre")
            return (primo(m.output.2, tredici ? 12 : 6), tredici ? 13 : 14)
        }
        for m in testo.matches(of: #/\b(\p{L}{3,9}) (20\d\d)\b/#) { if let i = nomiMesi.firstIndex(where: { $0.contains(m.output.1) }) { return (primo(m.output.2, i + 1), 0) } }
        guard let m = testo.firstMatch(of: #/\b(?:periodo|mese|competenza)\b.{0,60}?\b(0?[1-9]|1[0-2]) (20\d\d)\b/#), let mese = Int(m.output.1) else { return nil }
        return (primo(m.output.2, mese), 0)
    }

    /// Accanto a «DITTA», o sotto «DENOMINAZIONE» e «RAGIONE SOCIALE», fino al codice tra parentesi.
    private static func datore(_ righe: [[Parola]]) -> String {
        func nome(_ p: ArraySlice<Parola>) -> String { p.prefix { !$0.testo.hasPrefix("(") }.map(\.testo).filter { $0.contains(where: \.isLetter) || $0 == "&" }.joined(separator: " ") }
        for (i, r) in righe.prefix(20).enumerated() {
            if let k = r.firstIndex(where: { ["denominazione", "ragione"].contains(Classificatore.normalizza($0.testo)) }) {
                // sotto, dalla stessa colonna in poi: a sinistra c'è il codice dell'azienda
                let sotto = righe.dropFirst(i + 1).prefix(3).lazy.map { nome($0.filter { $0.r.maxX > r[k].r.minX }[...]) }.first { $0.count > 2 }
                if let sotto { return sotto }
            } else if let k = r.firstIndex(where: { Classificatore.normalizza($0.testo) == "ditta" }) {
                let accanto = nome(r[(k + 1)...])
                if accanto.count > 2 { return accanto }
            }
        }
        return ""
    }

    // MARK: Caselle

    /// "1.234,56", "1234,56", "12,34567", "7,50-".
    private static func numero(_ s: String) -> Double? {
        guard let m = s.wholeMatch(of: #/(-?)(\d{1,3}(?:\.\d{3})+|\d+)(,\d{2,5})?(-?)€?/#), m.output.3 != nil || m.output.2.count <= 3 else { return nil }
        let v = Double(m.output.2.replacing(".", with: "") + (m.output.3 ?? "").replacing(",", with: "."))!
        return m.output.1.isEmpty && m.output.4.isEmpty ? v : -v
    }

    /// "*****539,00": gli asterischi davanti al netto servono a non farci aggiungere cifre.
    private static func stellato(_ parole: [Parola]) -> [Double] {
        parole.compactMap { $0.testo.firstMatch(of: #/^\*{2,}(\d{1,3}(?:\.\d{3})*,\d{2})/#).flatMap { numero(String($0.output.1)) } }
    }

    private static func righe(_ parole: [Parola]) -> [[Parola]] {
        var righe: [[Parola]] = []
        for p in parole.sorted(by: { $0.r.midY > $1.r.midY }) {
            if let u = righe.last?.first?.r, u.midY - p.r.midY < 0.4 * min(u.height, p.r.height) { righe[righe.count - 1].append(p) } else { righe.append([p]) }
        }
        return righe.map { $0.sorted { $0.r.minX < $1.r.minX } }
    }

    /// Le parole vicine sulla stessa riga.
    private static func etichette(_ righe: [[Parola]]) -> [(parole: [String], r: CGRect)] {
        righe.flatMap { riga in
            var e: [(testo: String, r: CGRect)] = []
            for p in riga where numero(p.testo) == nil && p.testo.contains(where: \.isLetter) {
                if let u = e.last, p.r.minX - u.r.maxX < 0.9 * min(u.r.height, p.r.height), abs(u.r.height - p.r.height) < 2 { e[e.count - 1] = (u.testo + " " + p.testo, u.r.union(p.r)) } else { e.append((p.testo, p.r)) }
            }
            return e.map { (ArchivioCedolini.parole($0.testo), $0.r) }.filter { !$0.0.isEmpty }
        }
    }

    /// Ogni numero con l'etichetta della sua casella: quella che gli sta sopra, se no quella alla sua sinistra sulla stessa riga, se no quella in alto a
    /// sinistra. Le misure sono in altezze del numero, così vale per ogni programma e per le foto.
    private static func caselle(_ righe: [[Parola]]) -> [(etichetta: [String], valore: Double, altezza: CGFloat)] {
        let etichette = etichette(righe), numeri = righe.joined().compactMap { p in numero(p.testo).map { (valore: $0, r: p.r) } }
        return numeri.compactMap { n in
            let h = n.r.height
            func sopra(_ r: CGRect) -> CGFloat { r.midY - n.r.midY }
            let vicine = etichette.filter { sopra($0.r) > -0.4 * h && sopra($0.r) < 2.2 * h && $0.r.minX < n.r.midX }
            let stessaRiga = vicine.filter { sopra($0.r) <= 0.4 * h && $0.r.maxX <= n.r.minX + 1 }.max { $0.r.minX < $1.r.minX }
            let scelta = vicine.filter { sopra($0.r) > 0.4 * h && $0.r.maxX > n.r.minX }.min { sopra($0.r) < sopra($1.r) }
                ?? stessaRiga.flatMap { s in numeri.contains { abs($0.r.midY - n.r.midY) < 0.4 * h && $0.r.minX > s.r.maxX && $0.r.maxX < n.r.minX } ? nil : s }
                ?? vicine.filter { sopra($0.r) > 0.4 * h }.max { $0.r.minX < $1.r.minX }
            return scelta.map { ($0.parole, n.valore, h) }
        }
    }

    /// Ferie e permessi che restano, dove stanno in colonne: la riga «TOT.» si ripete per ognuna, col nome scritto in verticale alla sua sinistra.
    private static func residui(_ righe: [[Parola]]) -> [(campo: ArchivioCedolini.Campo, ore: Double)] {
        func èTotale(_ p: Parola) -> Bool { Classificatore.normalizza(p.testo) == "tot" }
        guard let i = righe.lastIndex(where: { $0.filter(èTotale).count >= 3 }) else { return [] }
        let totali = righe[i].filter(èTotale), y = totali[0].r.midY
        // i numeri, più grandi, possono finire in una riga a sé
        let vicine = righe.joined().filter { abs($0.r.midY - y) < $0.r.height * 0.4 }, sopra = righe.joined().filter { $0.r.midY > y && $0.r.midY < y + 60 }
        return totali.enumerated().compactMap { k, t in
            let da = k == 0 ? 0 : totali[k - 1].r.maxX, a = k + 1 < totali.count ? totali[k + 1].r.minX : .infinity
            let nomi = sopra.filter { $0.r.minX > da && $0.r.minX < t.r.minX }.map { Classificatore.normalizza($0.testo).replacing(" ", with: "") }
            let sue = vicine.filter { $0.r.minX > t.r.maxX && $0.r.minX < a }
            guard let campo: ArchivioCedolini.Campo = nomi.contains("ferie") ? .ferie : nomi.contains(where: ["rol", "par", "permessi"].contains) ? .permessi : nil,
                  let n = sue.lazy.compactMap({ numero($0.testo) }).first else { return nil }
            return (campo, sue.contains { $0.testo == "G" } ? n * 8 : n)
        }
    }

    /// E dove sono una tabella: "Ferie  12,5  20,0  8,0  24,5  ORE" sotto «Residuo AP, Maturato, Goduto, Saldo».
    private static func saldi(_ righe: [[Parola]]) -> [(campo: ArchivioCedolini.Campo, ore: Double)] {
        guard let i = righe.lastIndex(where: { r in let p = r.map { Classificatore.normalizza($0.testo) }; return p.contains("maturato") && p.contains("goduto") && (p.contains("saldo") || p.last == "residuo") }) else { return [] }
        let x = righe[i].last { ["saldo", "residuo"].contains(Classificatore.normalizza($0.testo)) }!.r.midX
        return righe[(i + 1)...].prefix(5).compactMap { r in
            let nome = Classificatore.normalizza(r[0].testo).replacing(" ", with: "")
            guard let campo: ArchivioCedolini.Campo = nome == "ferie" ? .ferie : ["permessi", "rol", "par"].contains(nome) ? .permessi : nil,
                  let n = r.compactMap({ p in numero(p.testo).map { (valore: $0, d: abs(p.r.midX - x)) } }).min(by: { $0.d < $1.d }), n.d < 4 * r[0].r.height else { return nil }
            return (campo, r.contains { ["gg", "giorni"].contains(Classificatore.normalizza($0.testo)) } ? n.valore * 8 : n.valore)
        }
    }

    // MARK: Righe

    /// Le righe sotto le due colonne «competenze» e «trattenute», e quelle del fondo pensione dovunque sia scritto l'importo.
    private static func leggiVoci(_ righe: [[Parola]], _ c: inout Cedolino) {
        let etichette = etichette(righe)
        func colonna(_ e: [String], _ c: ArchivioCedolini.Campo) -> Bool { ArchivioCedolini.posto(e, c) != nil }
        guard let (piu, meno) = etichette.lazy.compactMap({ p in
            colonna(p.parole, .più) ? etichette.first { colonna($0.parole, .meno) && abs($0.r.midY - p.r.midY) < p.r.height && $0.r.minX > p.r.maxX }.map { (p.r, $0.r) } : nil
        }).first else { return }
        let fine = etichette.filter { $0.r.midY < piu.midY && (colonna($0.parole, .lordo) || colonna($0.parole, .netto) || $0.parole.starts(with: ["descrizion", "imponibil"])) }.map(\.r.midY).max() ?? 0
        // dopo le trattenute c'è chi mette il calendario delle presenze
        let destra = etichette.filter { abs($0.r.midY - piu.midY) < piu.height && $0.r.minX > meno.maxX }.map(\.r.minX).min() ?? .infinity
        for r in righe where r[0].r.midY < piu.midY - piu.height && r[0].r.midY > fine + 1 {
            let riga = r.filter { $0.r.minX < destra - 2 }, numeri = riga.filter { $0.testo.contains(",") }.compactMap { p in numero(p.testo).map { (valore: $0, r: p.r) } }
            guard let primo = numeri.first, let ultimo = numeri.last else { continue }
            let parole = riga.filter { $0.r.maxX <= primo.r.minX && !$0.testo.contains("%") }.map(\.testo)
            let nome = parole.drop { $0.allSatisfy { $0.isNumber || $0 == "*" } }.joined(separator: " "), n = Classificatore.normalizza(nome)
            guard n.contains(where: \.isLetter) else { continue }
            // «Fondo pensioni lavoratori dipendenti» invece è l'INPS
            if n.contains(#/\b(?:fpc|f p c|(?:fondo|fdo|f do) (?:pens|prev|compl)\w*|prev\w* (?:compl|integr)\w*)\b/#), !n.contains("lavorator") {
                if n.contains(#/\b(?:tfr|t f r)\b/#) { c.fondoTFR += ultimo.valore }
                else if n.contains(#/\b(?:ditta|azienda|aziendale|datore|az)\b/#) { c.fondoAzienda += ultimo.valore }
                else { c.fondoLavoratore += ultimo.valore }
            }
            let importo = numeri.reduce(0.0) { $1.r.midX > meno.minX - 2 ? $0 - $1.valore : $1.r.midX > piu.minX - 2 ? $0 + $1.valore : $0 }
            if importo != 0 { c.voci.append(Voce(nome: nome, importo: importo.centesimi)) }
        }
        // "FP COMET  12,34": tra i contributi, il nome del fondo e la parte del lavoratore
        for k in caselle(righe) where k.etichetta.first == "fp" && k.etichetta.count == 2 && abs(k.valore - c.fondoLavoratore) < 0.01 {
            c.fondo = ArchivioEsercenti.prodotto(nominatoIn: k.etichetta)?.nome ?? k.etichetta[1].capitalized
        }
    }
}

#if DEBUG
extension Cedolino {
    /// Un modulo scritto come lo stampano i programmi paghe: "y x altezza testo". La larghezza di una parola è mezza altezza a lettera.
    static func modulo(_ righe: String) -> [ParserEstratto.Parola] {
        righe.split(separator: "\n").flatMap { r -> [ParserEstratto.Parola] in
            let p = r.split(separator: " ", maxSplits: 3), y = Double(p[0])!, h = Double(p[2])!
            var x = Double(p[1])!
            return p[3].split(separator: " ").map { t in
                let largo = Double(t.count) * h / 2
                defer { x += largo + h / 2 }
                return .init(r: CGRect(x: x, y: y - h / 2, width: largo, height: h), testo: String(t))
            }
        }
    }

    /// I due moduli più diffusi, con numeri inventati.
    static func autoverifica() {
        let colonne = """
            821 32 8 DITTA
            820 71 12 ALFA S.R.L. (0000001)_
            808 71 12 VIA ROMA 1
            808 460 12 MARZO 2027
            616 29 3 VOCE
            616 108 3 DESCRIZIONE
            616 251 3 VAL.UNIT./NEUTRA
            616 303 3 COMPETENZE
            616 352 3 TRATTENUTE
            616 396 3 Gio
            603 25 8 0001 RETRIBUZIONE ORDINARIA
            603 217 8 26,00
            603 251 8 77,00000
            603 299 8 2.000,00
            603 390 8 01Do
            603 433 8 8,00
            591 25 8 0202 FESTIVITA' NON GODUTE
            591 313 8 80,00
            579 25 8 0491 TRATTENUTA PASTI
            579 366 8 10,00
            471 25 8 8900 Storno T.F.R. a F.P.C.
            471 160 8 100,00%
            471 261 8 140,00
            459 25 8 8901 Contr. FPC dipendente
            459 165 8 1,20%
            459 265 8 25,00
            459 414 8 8,00
            447 25 8 8902 Contr. FPC ditta
            447 265 8 45,00
            339 49 8 F.P.L.D.
            339 97 8 2080,00
            339 341 3 TOTALE COMPETENZE
            327 49 8 F.P.L.D.
            327 102 8 191,15
            327 150 8 FP COMET
            327 208 8 25,00
            327 352 8 2080,00
            317 341 3 TOTALE TRATTENUTE
            303 32 3 IMPONIBILE IRPEF LORDA
            303 97 8 1863,85
            303 136 3 TRATTENUTA IRPEF LORDA
            303 203 8 428,69
            303 238 3 DETRAZIONI
            303 304 8 162,00
            303 361 8 10,00
            293 340 3 TOTALE TRATT.SOCIALI
            291 237 3 TRATTENUTA IRPEF NETTA
            291 304 8 266,69
            279 237 3 TRATTENUTA ARRETR.A.P.
            279 357 8 216,15
            269 338 3 TOTALE TRATT.FISCALE
            255 357 8 286,69
            232 31 3 IMPONIBILE IRPEF ANNUO
            231 92 8 5591,55
            231 136 3 IRPEF LORDA ANNUA
            231 198 8 1286,06
            231 237 3 RITENUTA IRPEF PAGATA
            231 299 8 800,06
            219 32 3 DETRAZIONI IRPEF ANNUE
            219 97 8 486,00
            209 237 3 GG.DETRAZIONI
            207 323 8 31
            131 29 11 FERIE
            125 353 5 NETTO
            124 184 11 R.O.L.
            111 59 8 O
            111 78 8 24,00
            111 213 8 O
            111 237 8 2,50-
            111 352 8 1567,00
            110 34 3 TOT.
            110 112 3 TOT.
            110 189 3 TOT.
            110 268 3 TOT.
            """
        let a = leggi([modulo(colonne)])[0]
        precondition(a.mese == BancoDiProva.giorno(2027, 3, 1).inizioMese && a.aggiuntiva == 0 && a.datore == "ALFA S.R.L." && a.netto == 1_567 && a.competenze == 2_080, "\(a)")
        precondition(a.contributi == 216.15 && a.imposte == 286.69 && a.trattenute == 10 && a.quadra, "\(a)")
        precondition(a.voci == [.init(nome: "RETRIBUZIONE ORDINARIA", importo: 2_000), .init(nome: "FESTIVITA' NON GODUTE", importo: 80), .init(nome: "TRATTENUTA PASTI", importo: -10)], "\(a.voci)")
        precondition(a.fondo == "Cometa" && a.fondoLavoratore == 25 && a.fondoAzienda == 45 && a.fondoTFR == 140, "\(a)")
        precondition(a.imponibileAnno == 5_591.55 && a.lordaAnno == 1_286.06 && a.detrazioniAnno == 486 && a.pagataAnno == 800.06 && a.giorni == 31 && a.ferie == 24 && a.permessi == -2.5, "\(a)")
        // la tredicesima; e su due pagine i totali stanno nella seconda
        let tredici = leggi([modulo(colonne.replacing("MARZO 2027", with: "13MA MENS. 2027"))])[0]
        precondition(tredici.aggiuntiva == 13 && tredici.mese.anno == 2027 && tredici.id != a.id)
        let prima = colonne.split(separator: "\n").filter { Int($0.prefix(3))! > 330 && !$0.hasSuffix("2080,00") }.joined(separator: "\n") + "\n320 20 8 IRPEF", due = leggi([modulo(prima), modulo(colonne)])
        precondition(due.count == 1 && due[0].voci.count == 6 && due[0].netto == 1_567, "\(due)")

        // l'altro modulo: etichette sopra, lettere staccate, asterischi, e le trattenute in un totale solo
        let sopra = """
            775 22 6 COD.AZ
            775 52 6 DENOMINAZIONE
            765 37 10 1 BETA ITALIA S.P.A.
            735 357 4 PERIODO DI RETRIBUZIONE
            725 341 10 Aprile 2027
            654 147 4 FERIE RESIDUE
            643 160 10 16,00
            573 116 4 DESCRIZIONE VOCE
            573 439 4 C O M P E T E N Z E
            573 515 4 T R A T T E N U T E
            552 63 10 GG Detr: 30
            541 18 10 100200 COMPENSO
            541 462 10 700,00
            226 253 4 DESCRIZIONE IMPONIBILE FISCALE
            145 22 4 IMPOSTA LORDA
            145 504 4 IMPOSTA NETTA
            134 63 10 161,00
            134 538 10 161,00
            125 22 4 PROGR. IMPON. FISCALE
            125 127 4 PROGR. IMP. LORDA
            125 354 4 IMPOSTA PAGATA
            114 75 10 1400,00
            114 158 10 322,00
            114 386 10 322,00
            106 428 4 TOT COMPETENZE
            106 504 4 TOT TRATTENUTE
            94 462 10 700,00
            94 538 10 161,00
            86 530 4 NETTO
            71 438 15 *****539,00Modello
            """
        let b = leggi([modulo(sopra)])[0]
        precondition(b.datore == "BETA ITALIA S.P.A." && b.netto == 539 && b.competenze == 700 && b.imposte == 161 && b.trattenute == 0 && b.contributi == 0 && b.quadra, "\(b)")
        precondition(b.imponibileAnno == 1_400 && b.pagataAnno == 322 && b.lordaAnno == 322 && b.giorni == 30 && b.ferie == 16 && b.voci == [.init(nome: "COMPENSO", importo: 700)] && b.alFondo == 0, "\(b)")
        precondition(leggi([modulo("700 20 10 Estratto conto marzo 2027\n600 20 10 STIPENDIO MARZO 2027 1.567,00")]).isEmpty)

        // salvato e riletto, anche se manca un campo
        let j = try! JSONEncoder().encode([a, b])
        precondition(try! JSONDecoder().decode([Cedolino].self, from: j) == [a, b])
        precondition((try! JSONDecoder().decode([Cedolino].self, from: Data(#"[{"netto": 10}]"#.utf8)))[0].netto == 10)
        print("Cedolino.autoverifica OK")
    }
}
#endif
