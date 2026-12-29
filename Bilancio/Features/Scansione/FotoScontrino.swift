import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Foto e file degli scontrini: lettura del testo, misura giusta per l'archivio, miniature. Niente UIKit, così si prova anche sul Mac.
enum FotoScontrino {
    /// Il limite è sulla larghezza, non sul lato più lungo: uno scontrino di mezzo metro resta leggibile, circa 19 punti a carattere.
    nonisolated static let larghezzaArchivio = 800
    /// Finché non è letta la foto resta più grande: serve all'OCR.
    nonisolated static let larghezzaLettura = 1500
    /// Più grande di così un'immagine aperta occupa cento mega e iOS può chiudere l'app: le foto lunghissime si rimpiccioliscono. Bastano
    /// per uno scontrino di tre metri.
    nonisolated static let pixelMassimi = 24_000_000.0
    /// Il lato più lungo che entra in un JPEG.
    nonisolated static let latoMassimo = 60_000.0

    // MARK: Testo

    /// Testo della foto, una riga per ogni riga stampata. `preciso: false` solo per le prove: sul Mac di sviluppo il riconoscimento
    /// preciso di Vision non funziona.
    static func righe(_ foto: Data, preciso: Bool = true) async throws -> [String] {
        return ParserScontrino.ricostruisciRighe(try await richiesta(preciso).perform(on: foto).compactMap { o in
            guard let testo = o.topCandidates(1).first?.string else { return nil }
            let largo = Double(o.topRight.x - o.topLeft.x)
            return ParserScontrino.Frammento(
                testo: testo,
                x: Double(min(o.topLeft.x, o.bottomLeft.x)),
                yCentro: Double(o.topLeft.y + o.bottomLeft.y + o.topRight.y + o.bottomRight.y) / 4,
                altezza: Double(abs(o.topLeft.y - o.bottomLeft.y) + abs(o.topRight.y - o.bottomRight.y)) / 2,
                larghezza: largo,
                pendenza: largo > 0 ? Double(o.topRight.y - o.topLeft.y) / largo : 0)
        })
    }

    private static func richiesta(_ preciso: Bool) -> RecognizeTextRequest {
        var r = RecognizeTextRequest()
        r.recognitionLevel = preciso ? .accurate : .fast
        r.recognitionLanguages = [Locale.Language(identifier: "it-IT")]
        r.usesLanguageCorrection = true
        // di norma Vision ignora il testo più basso di 1/32 della foto: con più di venti righe non leggerebbe quasi niente
        r.minimumTextHeightFraction = 0
        return r
    }

    /// Le parole della foto col loro posto, in pixel: servono nei moduli, dove un numero si capisce dalla casella in cui sta.
    static func parole(_ foto: Data, preciso: Bool = true) async throws -> [ParserEstratto.Parola] {
        guard let sorgente = CGImageSourceCreateWithData(foto as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(sorgente, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double else { return [] }
        let righe = try await richiesta(preciso).perform(on: foto)
        // il foglio è sempre un po' storto: con la pendenza delle righe più lunghe si raddrizza, se no quelle larghe si spezzano
        let storte = righe.compactMap { o -> Double? in
            let dx = Double(o.topRight.x - o.topLeft.x) * w
            return dx > 0.12 * w ? Double(o.topRight.y - o.topLeft.y) * h / dx : nil
        }
        let pendenza = mediana(storte)
        return righe.flatMap { o -> [ParserEstratto.Parola] in
            guard let letto = o.topCandidates(1).first else { return [] }
            // "1367, 07": Vision stacca spesso i decimali
            return letto.string.matches(of: #/\d[\d.]*,\s\d{2,}\S*|\S+/#).compactMap { m -> ParserEstratto.Parola? in
                guard let r = letto.boundingBox(for: m.range) else { return nil }
                let angoli = [r.topLeft, r.bottomLeft, r.topRight, r.bottomRight], x = angoli.map { Double($0.x) * w }, y = angoli.map { Double($0.y) * h - pendenza * Double($0.x) * w }
                let alta = y.max()! - y.min()!, spazio = 0.12 * alta   // Vision divide la riga tra le parole senza lasciare lo spazio in mezzo
                return .init(r: CGRect(x: x.min()! + spazio, y: y.min()!, width: max(1, x.max()! - x.min()! - 2 * spazio), height: alta), testo: String(m.output).replacing(" ", with: ""))
            }
        }
    }

    // MARK: Immagini

    /// JPEG dritto, largo al massimo `larghezza`.
    @concurrent nonisolated static func ridotta(_ foto: Data, larghezza: Int = larghezzaLettura) async -> Data? {
        immagine(foto, larghezza: larghezza).flatMap { jpeg($0, qualita: 0.8) }
    }

    /// Le foto di uno scontrino in una sola, una sotto l'altra, pronta per l'archivio.
    @concurrent nonisolated static func unite(_ foto: [Data]) async -> Data? {
        let pezzi = foto.compactMap { immagine($0, larghezza: larghezzaArchivio) }
        guard pezzi.count > 1 else { return pezzi.first.flatMap { jpeg($0, qualita: 0.6) } }
        let larga = Double(pezzi.map(\.width).max()!), alta = Double(pezzi.reduce(0) { $0 + $1.height })
        guard let quadro = tela(larga, alta, scala: 1) else { return nil }
        var y = alta
        for p in pezzi {
            y -= Double(p.height)
            quadro.draw(p, in: CGRect(x: (larga - Double(p.width)) / 2, y: y, width: Double(p.width), height: Double(p.height)))
        }
        return quadro.makeImage().flatMap { jpeg($0, qualita: 0.6) }
    }

    /// Tela bianca di `larga` × `alta` punti, con `scala` pixel per punto, o meno se verrebbe troppo grande.
    private nonisolated static func tela(_ larga: Double, _ alta: Double, scala: Double) -> CGContext? {
        guard larga > 0, alta > 0, larga.isFinite, alta.isFinite else { return nil }
        let s = min(scala, (pixelMassimi / larga / alta).squareRoot(), latoMassimo / max(larga, alta))
        guard let t = CGContext(data: nil, width: max(1, Int(larga * s)), height: max(1, Int(alta * s)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        t.scaleBy(x: s, y: s)
        t.setFillColor(CGColor(gray: 1, alpha: 1))
        t.fill(CGRect(x: 0, y: 0, width: larga + 1, height: alta + 1))
        return t
    }

    /// Miniatura larga `larghezza` pixel: legge solo ciò che serve, senza decodificare la foto intera.
    @concurrent nonisolated static func miniatura(_ foto: Data, larghezza: Int) async -> CGImage? { immagine(foto, larghezza: larghezza) }

    private nonisolated static func immagine(_ foto: Data, larghezza: Int) -> CGImage? {
        guard let sorgente = CGImageSourceCreateWithData(foto as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(sorgente, 0, nil) as? [CFString: Any],
              var w = p[kCGImagePropertyPixelWidth] as? Int, var h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        if let o = p[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }   // foto girata di un quarto
        let pixel = Double(w) * Double(h)
        guard pixel < 120_000_000 else { return nil }   // un file che dichiara misure assurde: per rimpicciolirlo andrebbe aperto tutto
        let scala = min(1, Double(larghezza) / Double(w), (pixelMassimi / pixel).squareRoot())
        return CGImageSourceCreateThumbnailAtIndex(sorgente, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int((Double(max(w, h)) * scala).rounded())),
        ] as CFDictionary)
    }

    private nonisolated static func jpeg(_ immagine: CGImage, qualita: Double) -> Data? {
        let dati = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(dati, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, immagine, [kCGImageDestinationLossyCompressionQuality: qualita] as CFDictionary)
        return CGImageDestinationFinalize(d) ? dati as Data : nil
    }

    // MARK: Scontrini digitali

    /// Uno scontrino in PDF, dall'app del supermercato o per email: foto delle pagine e testo, già pronto senza OCR. nil se il PDF è altro
    /// (un estratto conto) o non contiene testo.
    static func daPDF(_ url: URL) -> (foto: Data, righe: [String])? {
        guard let pdf = PDFDocument(url: url), (1...5).contains(pdf.pageCount) else { return nil }
        let pagine = (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }
        let righe = pagine.flatMap(righe)
        guard ParserScontrino.èScontrino(righe), let foto = disegna(pagine) else { return nil }
        return (foto, righe)
    }

    /// Le righe di una pagina: come per le foto, descrizione e prezzo stampati alla stessa altezza stanno insieme.
    private static func righe(_ pagina: PDFPage) -> [String] {
        let foglio = pagina.bounds(for: .mediaBox)
        return ParserScontrino.ricostruisciRighe((pagina.selection(for: foglio)?.selectionsByLine() ?? []).compactMap { s in
            guard let testo = s.string else { return nil }
            let r = s.bounds(for: pagina)
            return ParserScontrino.Frammento(testo: testo, x: (r.minX - foglio.minX) / foglio.width, yCentro: (r.midY - foglio.minY) / foglio.height,
                                             altezza: r.height / foglio.height, larghezza: r.width / foglio.width)
        })
    }

    static func disegna(_ pagine: [PDFPage], larghezza: Int = larghezzaArchivio) -> Data? {
        let fogli = pagine.map { $0.bounds(for: .mediaBox) }, larga = fogli.map(\.width).max() ?? 0, alta = fogli.reduce(0) { $0 + $1.height }
        guard let quadro = tela(larga, alta, scala: Double(larghezza) / larga) else { return nil }
        quadro.translateBy(x: 0, y: alta)
        for (p, f) in zip(pagine, fogli) {
            quadro.translateBy(x: 0, y: -f.height)
            quadro.saveGState()
            p.draw(with: .mediaBox, to: quadro)
            quadro.restoreGState()
        }
        return quadro.makeImage().flatMap { jpeg($0, qualita: 0.6) }
    }

    #if DEBUG
    static func autoverifica() async {
        func bianca(_ w: Double, _ h: Double) -> Data { jpeg(tela(w, h, scala: 1)!.makeImage()!, qualita: 0.1)! }
        // due foto unite, larghe quanto la più larga
        let due = await unite([bianca(900, 300), bianca(400, 200)]).flatMap { immagine($0, larghezza: 9_999) }
        assert(due?.width == 800 && (465...468).contains(due?.height ?? 0), "\(String(describing: due))")
        // così alte che insieme non entrano in un JPEG: si rimpiccioliscono, se no resterebbe solo la prima
        let alte = await unite([bianca(100, 45_000), bianca(80, 45_000)]).flatMap { immagine($0, larghezza: 9_999) }
        assert(alte.map { (59_990...60_000).contains($0.height) && (60...70).contains($0.width) } == true, "\(String(describing: alte))")
        // il foglio di un PDF può dichiarare qualunque misura
        assert(tela(1, 1e10, scala: 800).map { $0.height <= 60_000 } == true && tela(.infinity, 10, scala: 1) == nil && tela(0, 10, scala: 1) == nil)
        // uno scontrino digitale: il testo c'è già, con descrizione e prezzo sulla stessa riga. Un estratto conto è un'altra cosa
        func pdf(_ righe: [String]) -> URL {
            let url = URL.temporaryDirectory.appending(path: "prova-\(UUID().uuidString).pdf")
            var foglio = CGRect(x: 0, y: 0, width: 220, height: 300)
            let c = CGContext(url as CFURL, mediaBox: &foglio, nil)!
            c.beginPDFPage(nil)
            for (i, r) in righe.enumerated() {
                for (x, t) in zip([10.0, 170.0], r.components(separatedBy: "  ")) {
                    c.textPosition = CGPoint(x: x, y: 280 - Double(i) * 14)
                    CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, t as CFString, [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 9, nil)] as CFDictionary)!), c)
                }
            }
            c.endPDFPage()
            c.closePDF()
            return url
        }
        let stampate = ["MARKET UNO", "DOCUMENTO COMMERCIALE", "LATTE INTERO  1,29", "PANE  2,10", "TOTALE COMPLESSIVO  3,39", "PAGAMENTO ELETTRONICO  3,39"]
        let digitale = pdf(stampate), estratto = pdf(["ESTRATTO CONTO CARTA", "TOTALE COMPLESSIVO  812,40"])
        defer { for u in [digitale, estratto] { try? FileManager.default.removeItem(at: u) } }
        let letto = daPDF(digitale)
        assert(letto?.righe == stampate.map { $0.replacingOccurrences(of: "  ", with: " ") } && ParserScontrino.analizza(letto!.righe.joined(separator: "\n")).totale == 3.39 && immagine(letto!.foto, larghezza: 9_999)?.width == 800 && daPDF(estratto) == nil, "\(letto?.righe ?? [])")
        print("FotoScontrino.autoverifica OK")
    }
    #endif
}
