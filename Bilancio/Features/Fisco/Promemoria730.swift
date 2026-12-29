import Foundation
import CoreText
import CoreGraphics

/// Il riepilogo da salvare: un PDF da tenere accanto al sito dell'Agenzia e un CSV per chi preferisce un foglio. Si creano sul telefono,
/// solo quando l'utente li chiede.
enum Promemoria730 {

    static func nome(_ p: Prospetto) -> String { "Promemoria 730-\(p.anno + 1)" }

    private static func prova(_ s: SpesaFiscale) -> String {
        switch s.prova {
        case .scontrino: String(localized: "sì")
        case .fileTS: String(localized: "file del Sistema TS")
        case .certificazione: String(localized: "contratto o certificazione")
        case .attesaFile, .manca, .nonServe: String(localized: "no")
        }
    }

    /// Le spese che contano, in ordine di voce e di data; affitto e mutuo si calcolano dal contratto e non sono spese da sommare.
    private static func spese(_ p: Prospetto) -> [SpesaFiscale] {
        p.gruppi.filter { ![VoceSpeciale.affitto, VoceSpeciale.mutuo].contains($0.voce) }.flatMap { $0.spese.sorted { $0.data < $1.data } }
    }

    // MARK: CSV

    /// Separatore ";" e decimali con la virgola, come vuole Excel in italiano.
    static func csv(_ p: Prospetto) -> Data {
        func testo(_ s: String) -> String { Backup.campoCSV(Backup.testoCSV(s)) }
        var righe = [["Parte", "Quadro", "Rigo", "Colonna", "Descrizione", "Valore", "Data", "Per chi", "Documento"].map { testo(Regole730.tradotto($0)) }]
        for r in p.righe {
            for c in r.campi { righe.append([testo(String(localized: "modello")), testo(r.quadro), testo(r.rigo), c.colonna.map(String.init) ?? "", testo(c.nome), Decimal(string: c.valore) == nil ? testo(c.valore) : c.valore, "", "", ""]) }
        }
        for s in spese(p) {
            righe.append([testo(String(localized: "spesa")), testo("E"), testo(p.regole.spesa(s.voce)?.rigo ?? ""), "", testo("\(SpeseFiscali.nome(s.voce)): \(s.nome)"),
                          s.importo.double.formatted(.number.precision(.fractionLength(2)).grouping(.never).locale(localeIT)), s.data.breve, testo(s.persona.isEmpty ? String(localized: "per me") : s.persona), testo(prova(s))])
        }
        return Data(("\u{FEFF}" + righe.map { $0.joined(separator: ";") }.joined(separator: "\r\n") + "\r\n").utf8)
    }

    // MARK: PDF

    static func pdf(_ p: Prospetto, oggi: Date = Date()) -> Data {
        let f = Foglio(piede: "\(nome(p)) · \(oggi.breve)"), t = p.testata(oggi: oggi)
        f.testo("Promemoria \(p.modello)", 24, grassetto: true)
        f.testo(String(localized: "Redditi \(String(p.anno)). Creato il \(oggi.breve) con Bilancio. Contiene dati sulla salute: tienilo per te."), 9, grigio: true)
        f.spazio(10)
        if let c = t.cifra { f.testo("\(t.sopra): \(c)" + (p.provvisorio ? String(localized: " (provvisorio)") : ""), 15, grassetto: true) }
        f.testo(([p.frase(oggi: oggi)] + t.note).joined(separator: " "), 10)
        if p.provvisorio { f.testo(p.motivoProvvisorio ?? "", 9, grigio: true) }
        for quadro in ["C", "E", "F", "W", "M", "730-3"] {
            let righe = p.righe.filter { $0.quadro == quadro }
            guard !righe.isEmpty else { continue }
            f.titolo(Prospetto.nomeQuadro(quadro))
            f.tabella([(String(localized: "Rigo"), 62, false), (String(localized: "Colonna"), 48, false), (String(localized: "Che cos'è"), 309, false), (String(localized: "Valore"), 80, true)],
                      // il nome del rigo una volta sola, poi solo quello delle colonne
                      righe.flatMap { r in r.campi.enumerated().map { i, c in [r.rigo, c.colonna.map(String.init) ?? "", r.campi.count == 1 ? r.nome : i == 0 ? "\(r.nome). \(c.nome)" : c.nome, quadro == "730-3" ? r.cifra ?? c.valore : c.valore] } })
        }
        let elenco = spese(p)
        if !elenco.isEmpty {
            f.titolo(String(localized: "Le spese, una per una"))
            f.tabella([(String(localized: "Data"), 66, false), (String(localized: "Voce"), 112, false), (String(localized: "Dove"), 126, false), (String(localized: "Per chi"), 52, false), (String(localized: "Documento"), 75, false), (String(localized: "Importo"), 68, true)],
                      elenco.map { [$0.data.breve, SpeseFiscali.nome($0.voce), $0.nome, $0.persona.isEmpty ? String(localized: "per me") : $0.persona, prova($0), $0.importo.double.euro] })
        }
        f.titolo(String(localized: "Regole usate"))
        f.testo(String(localized: "Anno d'imposta \(String(p.legge.anno)), aggiornate al \(formatoData("yyyy-MM-dd").date(from: p.regole.aggiornatoAl)?.breve ?? p.regole.aggiornatoAl). Fonti dell'Agenzia delle Entrate:"), 9)
        for k in ["istr730_2027", "circ_liquidazione", "istrCU_2027", "istrPF2_2027"] { if let x = p.regole.fonti[k] { f.testo("•  \(x.titolo)", 9) } }
        f.titolo(Regole730.tradotto(p.regole.avvertenza.titolo))
        f.testo(Regole730.tradotto(p.regole.avvertenza.testo), 9)
        return f.chiudi()
    }

    /// Pagine A4 scritte dall'alto in basso: testi che vanno a capo e tabelle che continuano sulla pagina dopo.
    private final class Foglio {
        private let dati = NSMutableData(), ctx: CGContext, piede: String
        private let largo: CGFloat = 595, alto: CGFloat = 842, margine: CGFloat = 48
        private var y: CGFloat = 0, pagina = 0

        init(piede: String) {
            self.piede = piede
            var a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
            ctx = CGContext(consumer: CGDataConsumer(data: dati)!, mediaBox: &a4, nil)!
            nuovaPagina()
        }

        private func attributi(_ s: String, _ corpo: CGFloat, _ grassetto: Bool, _ grigio: Bool, aDestra: Bool = false) -> NSAttributedString {
            var allineamento = aDestra ? CTTextAlignment.right : .left
            let stile = withUnsafeBytes(of: &allineamento) { b in CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: b.baseAddress!)], 1) }
            return NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateUIFontForLanguage(grassetto ? .emphasizedSystem : .system, corpo, nil)!,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: grigio ? 0.4 : 0, alpha: 1), NSAttributedString.Key(kCTParagraphStyleAttributeName as String): stile,
            ])
        }

        private func altezza(_ s: NSAttributedString, _ larghezza: CGFloat) -> CGFloat {
            guard s.length > 0 else { return 0 }
            return ceil(CTFramesetterSuggestFrameSizeWithConstraints(CTFramesetterCreateWithAttributedString(s), CFRange(), nil, CGSize(width: larghezza, height: .greatestFiniteMagnitude), nil).height)
        }

        private func disegna(_ s: NSAttributedString, x: CGFloat, larghezza: CGFloat, alta h: CGFloat) {
            guard s.length > 0 else { return }
            CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(s), CFRange(), CGPath(rect: CGRect(x: x, y: y - h - 1, width: larghezza, height: h + 1), transform: nil), nil), ctx)
        }

        private func linea(_ grigio: CGFloat) {
            ctx.setStrokeColor(CGColor(gray: grigio, alpha: 1))
            ctx.setLineWidth(0.5)
            ctx.strokeLineSegments(between: [CGPoint(x: margine, y: y), CGPoint(x: largo - margine, y: y)])
        }

        private func nuovaPagina() {
            if pagina > 0 { ctx.endPDFPage() }
            pagina += 1
            ctx.beginPDFPage(nil)
            y = 34
            disegna(attributi("\(piede) · \(pagina)", 8, false, true, aDestra: true), x: margine, larghezza: largo - margine * 2, alta: 12)
            y = alto - margine
        }

        func spazio(_ h: CGFloat) { y -= h }

        func testo(_ s: String, _ corpo: CGFloat, grassetto: Bool = false, grigio: Bool = false) {
            let a = attributi(s, corpo, grassetto, grigio), h = altezza(a, largo - margine * 2)
            if y - h < margine { nuovaPagina() }
            disegna(a, x: margine, larghezza: largo - margine * 2, alta: h)
            y -= h + 4
        }

        /// Un titolo non resta mai da solo in fondo a una pagina.
        func titolo(_ s: String) {
            if y < margine + 90 { nuovaPagina() }
            y -= 14
            testo(s, 13, grassetto: true)
        }

        func tabella(_ colonne: [(nome: String, larghezza: CGFloat, aDestra: Bool)], _ righe: [[String]]) {
            func riga(_ celle: [String], testata: Bool) {
                let testi = zip(celle, colonne).map { attributi($0, 9, testata, testata, aDestra: $1.aDestra) }
                let h = zip(testi, colonne).map { altezza($0, $1.larghezza - 8) }.max() ?? 0
                if !testata, y - h - 6 < margine { nuovaPagina(); riga(colonne.map(\.nome), testata: true) }
                y -= 3
                var x = margine
                for (t, c) in zip(testi, colonne) { disegna(t, x: x + (c.aDestra ? 8 : 0), larghezza: c.larghezza - 8, alta: h); x += c.larghezza }
                y -= h + 3
                linea(testata ? 0.4 : 0.85)
            }
            riga(colonne.map(\.nome), testata: true)
            righe.forEach { riga($0, testata: false) }
        }

        func chiudi() -> Data { ctx.endPDFPage(); ctx.closePDF(); return dati as Data }
    }
}
