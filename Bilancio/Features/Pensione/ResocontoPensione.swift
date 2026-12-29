import Foundation
import SwiftData

/// Il resoconto annuale di un fondo pensione italiano. Dal 2021 lo schema è uno per tutti (COVIP, «Prospetto delle prestazioni pensionistiche – fase di
/// accumulo»); prima c'era la «Comunicazione periodica agli iscritti», con le stesse righe e le colonne al contrario. Dice tutto da solo: quanto valeva
/// l'anno prima, quanto è entrato e da chi, quanto vale alla fine.
struct ResocontoPensione: Equatable {
    struct Versati: Equatable {
        var lavoratore = 0.0, azienda = 0.0, tfr = 0.0
        /// Premi convertiti, reintegri, trasferimenti da un altro fondo.
        var altro = 0.0
        var totale: Double { (lavoratore + azienda + tfr + altro).centesimi }
    }
    var fondo = ""
    var anno: Int
    var valore: Double
    var valorePrima: Double?
    var nellAnno = Versati(), inTutto = Versati()
    /// Anticipi, riscatti e RITA: soldi usciti.
    var riscattiAnno = 0.0, riscattiInTutto = 0.0
    /// L'adesione è individuale: i contributi li versa l'iscritto e si deducono nel 730. Se no passano dalla busta paga, già dedotti.
    var individuale = false

    var al: Date { calendario.date(from: DateComponents(year: anno, month: 12, day: 31))! }

    // MARK: Lettura

    /// `testo`: le righe come si vedono sulla pagina (`ParserEstratto.righeVisive`).
    static func leggi(_ testo: String) -> ResocontoPensione? {
        let righe = testo.split(whereSeparator: \.isNewline).map(String.init), normali = righe.map(Classificatore.normalizza), tutto = normali.joined(separator: "\n")
        let nuovo = tutto.contains("prospetto delle prestazioni pensionistiche"), vecchio = tutto.contains("comunicazione periodica agli iscritti")
        guard nuovo || vecchio else { return nil }

        func importi(_ r: String) -> [Double] {
            r.split(whereSeparator: \.isWhitespace).filter { $0.wholeMatch(of: #/-?\d{1,3}(?:\.\d{3}){0,3},\d{2}/#) != nil }.compactMap { ParserEstratto.leggiImporto(String($0), virgolaDecimale: true) }
        }
        // "Posizione individuale al 31/12/2026  1.234,56", "D] POSIZIONE INDIVIDUALE AL 2019  123,45": le due ultime sono l'anno prima e questo
        var posizioni: [Int: Double] = [:]
        for r in righe {
            guard let m = r.firstMatch(of: #/(?i)posizione individuale al (?:\d{2}/\d{2}/)?(20\d{2})(.*)$/#), let anno = Int(m.output.1), let v = importi(String(m.output.2)).first else { continue }
            posizioni[anno] = posizioni[anno] ?? v
        }
        guard let anno = posizioni.keys.max(), let valore = posizioni[anno], valore > 0 else { return nil }
        var r = ResocontoPensione(anno: anno, valore: valore, valorePrima: posizioni[anno - 1])

        // due colonne: dall'iscrizione e nell'anno. Nel modello vecchio prima l'anno, poi il totale
        func colonne(_ parole: String...) -> (anno: Double, inTutto: Double) {
            for (i, n) in normali.enumerated() where parole.contains(where: n.hasPrefix) {
                let v = importi(righe[i])
                if v.count == 2 { return nuovo ? (v[1], v[0]) : (v[0], v[1]) }
            }
            return (0, 0)
        }
        func versati(_ dove: WritableKeyPath<Versati, Double>, _ c: (anno: Double, inTutto: Double)) { r.nellAnno[keyPath: dove] += c.anno; r.inTutto[keyPath: dove] += c.inTutto }
        versati(\.lavoratore, colonne("contributi lavoratore", "contributi aderente"))
        versati(\.azienda, colonne("contributi datore di lavoro", "contributi datore lavoro"))
        versati(\.azienda, colonne("contributi aggiuntivi del datore"))
        versati(\.tfr, colonne("tfr"))
        for altro in ["premi di risultato", "reintegri di anticipazioni", "trasferimenti da altr"] { versati(\.altro, colonne(altro)) }
        for uscita in ["anticipazioni", "riscatti parziali", "rita"] { let c = colonne(uscita); r.riscattiAnno += abs(c.anno); r.riscattiInTutto += abs(c.inTutto) }
        if r.inTutto.totale == 0 {   // l'impaginazione ha staccato le righe: il riquadro in testa ha comunque il totale versato
            guard let i = normali.firstIndex(where: { $0.contains("hai versato") && $0.contains("hai gia richiesto") }), let v = righe[..<i].suffix(3).lazy.map(importi).first(where: { $0.count == 4 }) else { return nil }
            r.inTutto.altro = v[0]
            r.riscattiInTutto = abs(v[1])
        }
        r.individuale = tutto.contains("adesione individuale") || normali.contains { $0.hasPrefix("tipologia di adesione") && $0.contains("individuale") }
        r.fondo = nome(righe, normali)
        return r
    }

    /// Dall'archivio, o la riga sopra «Iscritto all'Albo tenuto dalla COVIP».
    private static func nome(_ righe: [String], _ normali: [String]) -> String {
        if let v = ArchivioEsercenti.prodotto(nominatoIn: normali.prefix(60).joined(separator: " ").split(separator: " ").map(String.init)) { return v.nome }
        guard let i = normali.firstIndex(where: { $0.contains("albo tenuto dalla covip") }) else { return "" }
        // "N. iscrizione 123  Gamma Fondo Pensione": l'ultima colonna
        return righe[..<i].suffix(2).last { Classificatore.normalizza($0).count > 4 }?.components(separatedBy: "  ").last?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    // MARK: Nel portafoglio

    /// Il fondo di cui parla, se è già tra gli investimenti.
    func strumento(in context: ModelContext) -> Strumento? {
        let fondi = ((try? context.fetch(FetchDescriptor<Strumento>())) ?? []).filter { $0.tipo == .fondoPensione }, chiave = Classificatore.chiave(fondo)
        return fondi.first { !chiave.isEmpty && Classificatore.chiave($0.nome + $0.piattaforma).contains(chiave) }
    }

    /// Porta lo strumento a ciò che dice il resoconto. Conta una volta sola ciò che l'app sapeva già, dai movimenti o dai cedolini: aggiunge quello che
    /// manca. I resoconti si possono importare in qualunque ordine.
    @discardableResult
    func registra(su scelto: Strumento?, in context: ModelContext) -> Strumento {
        let s = scelto ?? {
            let nuovo = Strumento(nome: fondo.isEmpty ? String(localized: "Fondo pensione") : fondo, isin: "", tipo: .fondoPensione, piattaforma: fondo)
            nuovo.fondoPensioneItaliano = true
            context.insert(nuovo)
            return nuovo
        }()
        let prima = calendario.date(from: DateComponents(year: anno - 1, month: 12, day: 31))!
        func operazione(_ importo: Double, _ data: Date, _ natura: NaturaVersamento = .volontario, nota: String, _ tipo: TipoOperazione = .versamento) {
            guard importo.centesimi > 0 else { return }
            let op = Operazione(data: data, tipo: tipo, quote: 0, prezzo: 0, importo: importo.centesimi)
            (op.natura, op.nota) = (natura.rawValue, nota)
            context.insert(op)
            op.strumento = s
        }
        // ciò che era stato versato prima di quest'anno: è la situazione iniziale, se non c'è già niente di più vecchio
        let versatoPrima = inTutto.totale - nellAnno.totale - riscattiInTutto + riscattiAnno, iniziale = Portafoglio.situazioneIniziale(s)
        if let i = iniziale, i.data > prima {
            // era partito da un resoconto più recente: quella si accorcia a ciò che è entrato dopo questo
            i.importo = max(0, i.importo - (inTutto.totale - riscattiInTutto)).centesimi
            if i.importo < 1 { context.delete(i) } else { i.nota = String(localized: "Versato fino al \(i.data.breve)") }
            operazione(versatoPrima, prima, nota: String(localized: "Situazione iniziale"))
        } else if iniziale == nil, !s.operazioni.contains(where: { $0.data <= prima && $0.tipo.entraCapitale }) {
            operazione(versatoPrima, prima, nota: String(localized: "Situazione iniziale"))
        }
        let nota = String(localized: "Dal resoconto \(String(anno))")
        func manca(_ atteso: Double, _ sue: (Operazione) -> Bool) -> Double { atteso - s.operazioni.filter { $0.data.anno == anno && !Portafoglio.èSituazioneIniziale($0) && sue($0) }.reduce(0) { $0 + $1.importo } }
        // di chi ha aderito dal lavoro anche la sua parte passa dalla busta paga
        for (natura, atteso) in [(NaturaVersamento.volontario, individuale ? nellAnno.lavoratore : 0), (.bustaPaga, nellAnno.azienda + nellAnno.altro + (individuale ? 0 : nellAnno.lavoratore)), (.tfr, nellAnno.tfr)] {
            let resto = manca(atteso) { $0.tipo.entraCapitale && $0.natura == natura.rawValue }
            if resto > 0.5 { operazione(resto, al, natura, nota: nota) }
        }
        let usciti = manca(riscattiAnno) { $0.tipo.esceCapitale }
        if usciti > 0.5 { operazione(usciti, al, nota: nota, .prelievo) }
        for (data, valore) in [(prima, valorePrima), (al, valore)] {
            guard let valore, valore > 0 else { continue }
            if let v = s.valutazioni.first(where: { calendario.isDate($0.data, inSameDayAs: data) }) { v.valore = valore } else {
                let v = Valutazione(data: data, valore: valore)
                context.insert(v)
                v.strumento = s
            }
        }
        try? context.save()
        return s
    }
}

#if DEBUG
extension ResocontoPensione {
    /// I due modelli con numeri inventati, in ordine sparso, sopra ciò che l'app sapeva già.
    static func autoverifica() {
        func nuovo(_ anno: Int, prima: String, dopo: String, _ righe: [(String, String, String)], adesione: String = "INDIVIDUALE") -> String {
            """
            Gamma Fondo Pensione Aperto
            Iscritto all'Albo tenuto dalla COVIP con il n. 999
            Prospetto delle prestazioni pensionistiche - fase di accumulo (Anno \(anno))
            Tipologia di adesione: \(adesione)
            € 99.999,99 (posizione finale)
            Posizione individuale al 31/12/\(anno - 1)  \(prima)
            Sviluppo della posizione individuale  Dall'iscrizione  Nel corso del \(anno)
            Hai versato
            \(righe.map { "• \($0.0)  \($0.1)  \($0.2)" }.joined(separator: "\n"))
            Risultato netto della gestione  63,00  32,00
            Posizione individuale al 31/12/\(anno)  \(dopo)
            (valori in euro) Posizione individuale a fine 31/12/\(anno - 1) Posizione individuale a fine 31/12/\(anno)
            """
        }
        let terzo = leggi(nuovo(2026, prima: "1.500,00", dopo: "2.263,00", [("contributi lavoratore", "1.800,00", "600,00"), ("contributi datore di lavoro", "100,00", "0,00"), ("TFR", "300,00", "100,00")]))!
        precondition(terzo.fondo == "Gamma Fondo Pensione Aperto" && terzo.anno == 2026 && terzo.valore == 2_263 && terzo.valorePrima == 1_500 && terzo.individuale, "\(terzo)")
        precondition(terzo.nellAnno == Versati(lavoratore: 600, azienda: 0, tfr: 100) && terzo.inTutto.totale == 2_200, "\(terzo)")
        let vecchio = leggi("""
            Comunicazione periodica agli iscritti per l'anno 2019
            Gamma Fondo Pensione Aperto
            Iscritto all'Albo tenuto dalla COVIP con il n. 999
            Dell'anno 2019  Al 31/12/2019
            A] Totale entrate  400,00  700,00
            - contributi lavoratore  400,00  700,00
            - contributi datore lavoro  0,00  0,00
            - TFR  0,00  0,00
            C] POSIZIONE INDIVIDUALE AL 2018  310,00
            D] POSIZIONE INDIVIDUALE AL 2019  725,50
            """)!
        precondition(vecchio.anno == 2019 && vecchio.valore == 725.5 && vecchio.valorePrima == 310 && vecchio.nellAnno.lavoratore == 400 && vecchio.inTutto.totale == 700, "\(vecchio)")
        precondition(leggi("Estratto conto\nSaldo finale 100,00") == nil)

        let b = BancoDiProva()
        func versato(_ s: Strumento) -> Double { Portafoglio.versatoEUR(s.operazioni).centesimi }
        // un versamento del 2026 che l'app conosceva già non si conta due volte
        let s = Strumento(nome: "Gamma", isin: "", tipo: .fondoPensione, piattaforma: "Gamma Fondo Pensione Aperto")
        b.ctx.insert(s)
        let noto = Operazione(data: BancoDiProva.giorno(2026, 3, 5), tipo: .versamento, quote: 0, prezzo: 0, importo: 250)
        b.ctx.insert(noto)
        noto.strumento = s
        try! b.ctx.save()
        precondition(terzo.strumento(in: b.ctx) === s)
        for _ in 1...2 { terzo.registra(su: s, in: b.ctx) }   // importato due volte vale una
        precondition(versato(s) == 2_200 && Portafoglio.valore(s) == 2_263 && Portafoglio.Storia(s).guadagno.centesimi == 63, "\(versato(s)) \(s.operazioni.map { ($0.data.breve, $0.importo, $0.natura, $0.nota) })")
        precondition(s.operazioni.filter { $0.data.anno == 2026 && $0.natura == "" }.reduce(0) { $0 + $1.importo } == 600 && s.valutazioni.count == 2)
        // uno più vecchio, dopo: la situazione iniziale torna indietro e il totale non cambia
        vecchio.registra(su: s, in: b.ctx)
        precondition(versato(s) == 2_200 && Portafoglio.situazioneIniziale(s)?.data.anno == 2018 && Portafoglio.situazioneIniziale(s)?.importo == 300 && s.valutazioni.count == 4, "\(s.operazioni.map { ($0.data.breve, $0.importo, $0.nota) })")
        precondition(Portafoglio.Storia(s).posizione(aFine: BancoDiProva.giorno(2019, 12, 1)).valore == 725.5)
        // quello dell'anno dopo aggiunge solo l'anno
        let quarto = leggi(nuovo(2027, prima: "2.263,00", dopo: "3.100,00", [("contributi lavoratore", "2.400,00", "600,00"), ("contributi datore di lavoro", "100,00", "0,00"), ("TFR", "400,00", "100,00")]))!
        quarto.registra(su: s, in: b.ctx)
        precondition(versato(s) == 2_900 && Portafoglio.valore(s) == 3_100 && s.valutazioni.count == 5, "\(versato(s))")
        // un fondo di categoria, che l'app non conosceva: la parte del lavoratore è già dedotta in busta paga
        let lavoro = leggi(nuovo(2026, prima: "0,00", dopo: "310,00", [("contributi lavoratore", "120,00", "120,00"), ("contributi datore di lavoro", "100,00", "100,00"), ("TFR", "80,00", "80,00")], adesione: "COLLETTIVA"))!
        let c = lavoro.registra(su: nil, in: b.ctx)
        precondition(c.fondoPensioneItaliano && versato(c) == 300 && c.operazioni.filter { $0.natura == "bustaPaga" }.map(\.importo) == [220] && c.operazioni.filter { $0.natura == "tfr" }.map(\.importo) == [80], "\(c.operazioni.map { ($0.importo, $0.natura) })")
        print("ResocontoPensione.autoverifica OK")
    }
}
#endif
