import Foundation
import CoreText
import PDFKit

/// Prove della Certificazione Unica: i conti con una o più CU, e la lettura del PDF su modelli disegnati qui (i numeri dei punti stanno
/// dove li mette il modello ufficiale 2027, ricavati dal PDF dell'Agenzia; i valori sono inventati).
enum ProvaCU {

    private static func eur(_ s: String) -> Decimal { Decimal(string: s)! }
    private static let a2026 = Regole730.attuali.anno(2026)

    /// 24.000 € in un anno intero: i risultati del datore sono quelli della tabella 5.3 della specifica.
    static let semplice = CU(punti: [1: 24_000, 6: 365, 14: 24_000, 21: 2_244, 22: 350, 26: 60, 27: 130, 29: 57, 361: 5_520, 367: eur("2276.05"), 368: 1_000,
                                     374: eur("3276.05"), 375: eur("2243.95"), 390: 2, 718: 1, 719: 24_000, 721: 365, 724: 2])

    static func autoverifica() {
        func esito(_ c: CU...) -> CertificazioneUnica.Esito { CertificazioneUnica.controlla(c, anno: a2026) }
        func con(_ c: CU, _ cambi: [Int: Decimal]) -> CU { var x = c; x.id = UUID(); for (p, v) in cambi { x[p] = v }; return x }
        func saldo(_ c: [CU]) -> Decimal { Motore730.calcola(CertificazioneUnica.ingresso(c, anno: a2026), anno: a2026)[91] }

        precondition(esito() == .manca && esito(CU()) == .manca && esito(semplice) == .torna && saldo([semplice]) == 0)
        // un numero scritto male si vede subito; uno dimenticato si chiede
        precondition(esito(con(semplice, [1: 42_000])) == .nonTorna([361, 367, 368, 374, 375]))
        precondition(esito(con(semplice, [375: 0, 374: 0])) == .daCompletare([375]) && esito(con(semplice, [21: 0, 390: 0])) == .daCompletare([21, 390]))
        // reddito basso con i due bonus: se mancassero i punti 390-391 e 724-725 l'app prometterebbe 1.836 € già ricevuti
        let bassa = CU(punti: [1: 12_000, 6: 365, 21: 805, 361: 2_760, 367: 1_955, 374: 1_955, 375: 805, 390: 1, 391: 1_200, 718: 1, 719: 12_000, 721: 365, 724: 1, 725: 636])
        precondition(esito(bassa) == .torna && saldo([bassa]) == 0)
        precondition(esito(con(bassa, [390: 0, 391: 0, 724: 0, 725: 0])) == .daCompletare([390, 724]) && esito(con(bassa, [391: 0])) == .daCompletare([391]))
        // bonus non pagato dal datore (codice 2): torna con il 730
        precondition(esito(con(bassa, [390: 2, 391: 0])) == .torna && saldo([con(bassa, [390: 2, 391: 0])]) == -1_200)
        // sei mesi a termine: il datore riduce la detrazione minima, il controllo lo sa, e il 730 restituisce la differenza
        let breve = CU(punti: [2: 8_500, 6: 180, 21: 991, 361: 1_955, 367: eur("964.11"), 374: eur("964.11"), 375: eur("990.89"), 390: 1, 391: eur("591.78"), 718: 1, 719: 8_500, 721: 180, 724: 1, 725: 408])
        precondition(esito(breve) == .torna && saldo([breve]) == -416, "\(esito(breve)) \(saldo([breve]))")
        // uno stage non dà il taglio del cuneo: il punto 718 vale 2
        let stage = CU(punti: [1: 6_000, 6: 180, 361: 1_380, 367: eur("964.11"), 374: eur("964.11"), 375: eur("415.89"), 21: 416, 390: 1, 391: eur("591.78"), 718: 2])
        precondition(esito(stage) == .torna, "\(CertificazioneUnica.riscontri(stage, anno: a2026).map { "\($0.punto) \($0.scritto) \($0.calcolato)" })")

        // due datori che non si sono parlati: esempio 4 della specifica, 6.666 € di debito
        func meta(_ giorni: Decimal, _ ritenute: Decimal, _ lavoro: Decimal, _ cuneo: Decimal) -> CU {
            CU(punti: [1: 30_000, 6: giorni, 21: ritenute, 361: 7_100, 367: lavoro, 368: cuneo, 374: lavoro + cuneo, 375: ritenute, 390: 2, 718: 1, 719: 30_000, 721: giorni, 724: 2])
        }
        let primo = meta(182, eur("5670.59"), eur("930.78"), eur("498.63")), secondo = meta(183, eur("5662.98"), eur("935.65"), eur("501.37"))
        precondition(esito(primo, secondo) == .torna && saldo([primo, secondo]) == 6_666, "\(esito(primo, secondo)) \(saldo([primo, secondo]))")
        // se il secondo ha conguagliato, la sua CU comprende già la prima
        let unica = con(semplice, [531: 9_000]), vecchia = CU(punti: [1: 9_000, 6: 130, 21: 500])
        precondition(CertificazioneUnica.usate([vecchia, unica]).map(\.id) == [unica.id] && CertificazioneUnica.usate([primo, secondo]).count == 2)
        var detta = semplice
        detta.comprendeAltre = true
        precondition(CertificazioneUnica.usate([vecchia, primo, detta]).map(\.id) == [detta.id])
        // un PDF letto di nuovo aggiorna la sua CU e tiene le risposte; quello di un altro datore non cancella il primo: si chiede
        let riletta = CertificazioneUnica.rilette([CU(), detta], con: [con(semplice, [21: 2_000])])
        precondition(riletta?.count == 1 && riletta?[0].comprendeAltre == true && riletta?[0][21] == 2_000)
        precondition(CertificazioneUnica.rilette([CU()], con: [primo])?.map(\.id) == [primo.id] && CertificazioneUnica.rilette([primo], con: [secondo]) == nil)
        // spese già detratte dal datore, acconti, affitto già pagato
        let oneri = con(semplice, [341: 1, 342: 629, 343: 40, 344: 250, 374: 0, 375: 2_101, 21: 2_101, 121: 100, 122: 150, 371: 50])
        let i = CertificazioneUnica.ingresso([oneri], anno: a2026)
        precondition(i.spese.map(\.id) == ["sanitarie", "abbonamentoTrasporti"] && i.acconti == 200 && esito(oneri) == .torna, "\(esito(oneri)) \(i)")
        // ciò che il motore non comprende si dice
        precondition(CertificazioneUnica.nonCoperti([semplice]).isEmpty && CertificazioneUnica.nonCoperti([con(semplice, [362: 700, 341: 94, 342: 100])]).count == 2)

        // importi come li scrivono i programmi delle paghe
        let scritte: [(String, Decimal?)] = [("24.000,55", eur("24000.55")), ("24000,55", eur("24000.55")), ("24.000 55", eur("24000.55")), ("24.000 ,55", eur("24000.55")), ("24.000", 24_000), ("365", 365),
                                             ("giorno mese anno", nil), ("€ 12,50", eur("12.5")), ("", nil), ("-5,00", nil)]
        for (s, v) in scritte { precondition(CertificazioneUnica.importo(s) == v, "importo «\(s)»: \(String(describing: CertificazioneUnica.importo(s)))") }

        for (s, v) in [("24.000", eur("24000")), ("2276.05", eur("2276.05")), ("2276,05", eur("2276.05")), ("24.000,50", eur("24000.5")), ("1,234.56", eur("1234.56")), ("24.", 24), ("9,", 9), ("1.7", eur("1.7"))] {
            precondition(CertificazioneUnica.scritto(s) == v, "scritto «\(s)»: \(String(describing: CertificazioneUnica.scritto(s)))")
        }
        precondition(CertificazioneUnica.scritto("") == nil && CertificazioneUnica.scritto("abc") == nil)

        pdf()
        print("ProvaCU.autoverifica OK")
        // per provare un PDF vero senza telefono: CU_PDF=uno.pdf,due.pdf strumenti/verifica.sh
        for f in (ProcessInfo.processInfo.environment["CU_PDF"] ?? "").split(separator: ",").map(String.init) {
            guard let documento = PDFDocument(url: URL(fileURLWithPath: f)) else { print("CU_PDF \(f): non si apre"); continue }
            let l = CertificazioneUnica.leggi(documento)
            for c in l.cu { print("CU_PDF \(f), redditi \(l.anno.map(String.init) ?? "?"):", c.punti.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "), esito(c)) }
            if l.cu.isEmpty { print("CU_PDF \(f): nessuna CU") }
        }
    }

    // MARK: PDF

    /// Punto, distanza da sinistra e altezza da terra, in punti tipografici, sulle pagine 4, 5, 6 e 8 del modello.
    private static let modello: [String] = [
        "1:122,745 2:233,745 3:343,745 4:453,745 5:122,703 6:230,703 7:281,703 8:331,703 9:418,703 10:504,703 11:533,703 12:122,661 13:230,661 14:338,661 21:123,625 22:210,625 23:298,625 24:386,625 25:122,590 26:210,589 27:298,589 28:386,590 29:475,589 30:122,553 31:210,553 32:298,553 33:122,517 34:210,517 35:298,517 36:403,517 61:122,458 62:209,458 63:299,457 64:403,457 121:123,277 122:201,277 123:287,278 124:324,277 125:409,278 126:481,277",
        "331:275,553 332:379,553 333:483,553 341:122,529 342:154,529 343:241,529 344:273,529 345:360,529 346:392,529 347:122,505 348:154,505 349:241,505 350:273,505 351:360,505 352:392,505 361:122,469 362:235,469 367:347,469 368:461,469 369:122,432 370:236,433 371:348,433 372:461,433 373:122,396 374:236,396 375:348,397 376:461,397 377:122,360 378:236,360 379:348,361 380:461,361 390:122,229 391:151,229 392:230,229 393:309,229 394:396,229 395:482,229",
        "411:122,763 412:159,763 413:266,763 415:481,763 416:115,709 417:225,709 418:328,709 431:115,601 432:224,601 433:260,601 441:424,565 442:115,529 443:226,529 444:326,529 461:266,409 462:316,408 463:344,408 464:409,408 465:438,408",
        "701:123,613 702:216,613 703:288,613 704:346,613 718:123,505 719:159,505 720:238,505 721:324,505 722:374,505 723:475,505 724:123,469 725:166,469 726:245,469 727:324,470 728:403,470 729:482,470",
    ]

    private static func posizioni(_ s: String) -> [Int: CGPoint] {
        Dictionary(uniqueKeysWithValues: s.split(separator: " ").map { v in
            let p = v.split(whereSeparator: { ":,".contains($0) }).compactMap { Double($0) }
            return (Int(p[0]), CGPoint(x: p[1], y: p[2]))
        })
    }

    /// Disegna un modello compilato. `corpo` è la misura dei valori: i programmi delle paghe usano caratteri diversi. `primo`: il punto disegnato
    /// subito dopo i titoli, che PDFKit mette nella loro riga.
    static func disegna(_ cu: [CU], pagine: [[Int: CGPoint]], carattere: String = "Helvetica", corpo: CGFloat = 8, scala: CGFloat = 1, sposta: CGSize = .zero, aDestra: Bool = true,
                        titolo: String = "CERTIFICAZIONE UNICA2027", primo: Int = 0) -> PDFDocument {
        let dati = NSMutableData()
        var foglio = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: dati)!, mediaBox: &foglio, nil)!
        func scrivi(_ s: String, _ x: CGFloat, _ y: CGFloat, _ corpo: CGFloat, _ carattere: String = "Helvetica", finoA destra: CGFloat? = nil) {
            let font = CTFontCreateWithName(carattere as CFString, corpo, nil)
            let riga = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
            ctx.textPosition = CGPoint(x: destra.map { max(x, $0 - CGFloat(CTLineGetTypographicBounds(riga, nil, nil, nil))) } ?? x, y: y)
            CTLineDraw(riga, ctx)
        }
        for c in cu {
            ctx.beginPDFPage(nil)   // il frontespizio: qui i punti da 1 in poi sono nomi e luoghi
            scrivi(titolo, 40, 780, 12)
            scrivi("1", 122, 640, 5); scrivi("ROSSI", 135, 632, 8); scrivi("2", 233, 640, 5); scrivi("MARIO", 245, 632, 8); scrivi("6", 343, 640, 5); scrivi("99", 350, 632, 8)
            ctx.endPDFPage()
            for (k, pagina) in pagine.enumerated() {
                ctx.beginPDFPage(nil)
                ctx.translateBy(x: sposta.width, y: sposta.height)
                ctx.scaleBy(x: scala, y: scala)
                if k == 0 { scrivi("DATI FISCALI Redditi con contratto a tempo indeterminato e assimilati", 40, 800, 6); scrivi("Ritenute Irpef", 125, 632, 6) }
                for (n, p) in pagina.sorted(by: { ($0.key == primo ? 0 : $0.key) < ($1.key == primo ? 0 : $1.key) }) {
                    scrivi("\(n)", p.x, p.y - 4.5, 5)
                    // la descrizione della casella sta sopra il numero e spesso contiene cifre ("Saldo 2026", "nel punto 13")
                    scrivi(n % 3 == 0 ? "compresi nel punto 13" : "Saldo 2026", p.x + 12, p.y + 3, 5.5)
                    guard c[n] > 0 else { continue }
                    let intero = [6, 721, 341, 343, 390, 411, 702, 718, 724].contains(n)
                    let valore = NSDecimalNumber(decimal: c[n]).doubleValue.formatted(.number.precision(.fractionLength(intero ? 0 : 2)).locale(Locale(identifier: "it_IT")))
                    let accanto = pagina.values.filter { abs($0.y - p.y) < 3 && $0.x > p.x }.map(\.x).min() ?? p.x + 90
                    scrivi(valore, p.x + 7, p.y - 10.5, corpo, carattere, finoA: aDestra ? min(accanto, p.x + 90) - 8 : nil)
                }
                ctx.endPDFPage()
            }
            ctx.beginPDFPage(nil)   // le note numerate in fondo: gli stessi numeri, ma non sono importi
            for n in 1...40 { scrivi("\(n)", 60, 800 - CGFloat(n) * 18, 5); scrivi("9.999,00", 70, 792 - CGFloat(n) * 18, 8) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return PDFDocument(data: dati as Data)!
    }

    private static func pdf() {
        let ufficiali = modello.map(posizioni)
        let piena = CU(punti: semplice.punti.merging([341: 1, 342: eur("629.40"), 343: 40, 344: 250, 121: 12, 411: 1, 412: 600, 413: eur("99.90"), 463: 1, 704: 80, 702: 1, 531: 0]) { a, _ in a })
        func confronta(_ l: CertificazioneUnica.Lettura, _ attesa: [CU], _ cosa: String) {
            precondition(l.anno == 2026 && l.cu.map(\.punti) == attesa.map { $0.punti.filter { $0.value > 0 } }, "\(cosa): \(String(describing: l.anno)) \(l.cu.map { $0.punti.sorted { $0.key < $1.key } })")
        }
        confronta(CertificazioneUnica.leggi(disegna([piena], pagine: ufficiali)), [piena], "modello ufficiale")
        confronta(CertificazioneUnica.leggi(disegna([piena], pagine: ufficiali, carattere: "Courier", corpo: 9, scala: 0.94, sposta: CGSize(width: 14, height: 22), aDestra: false)), [piena], "altri margini e carattere")
        confronta(CertificazioneUnica.leggi(disegna([piena], pagine: ufficiali, corpo: 6)), [piena], "valori piccoli")
        // la versione breve che riceve il dipendente: stessi numeri, altra impaginazione, una pagina sola
        let punti = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 13, 14, 21, 22, 26, 27, 29, 30, 33, 34, 121, 122, 124, 341, 342, 343, 344, 345, 346, 361, 362, 367, 368, 369, 370, 371, 374, 375, 390, 391, 392,
                     411, 412, 413, 441, 444, 462, 463, 701, 702, 703, 704, 718, 719, 720, 721, 724, 725, 726]
        let breve = Dictionary(uniqueKeysWithValues: punti.enumerated().map { i, n in (n, CGPoint(x: 60 + CGFloat(i % 5) * 98, y: 770 - CGFloat(i / 5) * 27)) })
        for primo in punti { confronta(CertificazioneUnica.leggi(disegna([piena], pagine: [breve], primo: primo)), [piena], "modello breve, \(primo) per primo") }
        // due CU nello stesso file; un modello in bianco; un PDF qualunque
        var seconda = semplice
        seconda[1] = 9_000
        confronta(CertificazioneUnica.leggi(disegna([semplice, seconda], pagine: ufficiali)), [semplice, seconda], "due CU")
        precondition(CertificazioneUnica.leggi(disegna([CU()], pagine: ufficiali)).cu.isEmpty, "un modello in bianco non ha numeri")
        precondition(CertificazioneUnica.leggi(disegna([semplice], pagine: [])).cu.isEmpty)
    }
}
