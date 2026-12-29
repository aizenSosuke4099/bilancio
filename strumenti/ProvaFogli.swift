import Foundation
import Compression
import SwiftData

/// Prove della lettura dei file Excel e del file del Sistema Tessera Sanitaria: i file si costruiscono qui, byte per byte, con le
/// stranezze di quelli veri (celle unite, titoli prima dell'intestazione, date come testo e come numero, riga del totale).
enum ProvaFogli {
    typealias Cella = FoglioDiCalcolo.Cella

    // MARK: Costruttori

    private static func u16(_ n: Int) -> [UInt8] { [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF)] }
    private static func u32(_ n: Int) -> [UInt8] { u16(n & 0xFFFF) + u16(n >> 16 & 0xFFFF) }
    private static func zeri(_ n: Int) -> [UInt8] { [UInt8](repeating: 0, count: n) }

    /// Uno zip con i file dati; `compressi` decide se comprimerli (Excel lo fa sempre, altri programmi no).
    static func zip(_ file: [(String, String)], compressi: Bool = true) -> Data {
        var d: [UInt8] = [], indice: [UInt8] = []
        for (nome, testo) in file {
            let intero = Array(testo.utf8), n = Array(nome.utf8)
            var pezzo = intero
            if compressi {
                var uscita = [UInt8](repeating: 0, count: intero.count + 1_000)
                let k = compression_encode_buffer(&uscita, uscita.count, intero, intero.count, nil, COMPRESSION_ZLIB)
                pezzo = Array(uscita.prefix(k))
            }
            var comuni = u16(20) + u16(0) + u16(compressi ? 8 : 0) + zeri(8)
            comuni += u32(pezzo.count) + u32(intero.count) + u16(n.count)
            indice += [0x50, 0x4B, 1, 2] + u16(20) + comuni + zeri(12) + u32(d.count) + n
            d += [0x50, 0x4B, 3, 4] + comuni + u16(0) + n + pezzo
        }
        d += indice + [0x50, 0x4B, 5, 6] + zeri(4)
        let dove = d.count - indice.count - 8
        return Data(d + u16(file.count) + u16(file.count) + u32(indice.count) + u32(dove) + u16(0))
    }

    static func xlsx(_ righe: [[Cella]], compressi: Bool = true) -> Data {
        var testi: [String] = [], xml = ""
        func puro(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        for (i, r) in righe.enumerated() {
            xml += "<row r=\"\(i + 1)\">"
            for (j, c) in r.enumerated() {
                let dove = "\(Character(Unicode.Scalar(65 + j)!))\(i + 1)"
                switch c {
                case .vuota: xml += "<c r=\"\(dove)\" s=\"1\"/>"
                case .numero(let n): xml += "<c r=\"\(dove)\" s=\"2\"><v>\(n)</v></c>"
                case .testo(let s) where j % 3 == 2: xml += "<c r=\"\(dove)\" t=\"inlineStr\"><is><t>\(puro(s))</t></is></c>"
                case .testo(let s): xml += "<c r=\"\(dove)\" t=\"s\"><v>\(testi.count)</v></c>"; testi.append(s)
                }
            }
            xml += "</row>"
        }
        // un testo può essere spezzato in parti con stili diversi, e avere una pronuncia da ignorare
        let condivisi = testi.map { "<si><r><t>\(puro(String($0.prefix(2))))</t></r><r><t>\(puro(String($0.dropFirst(2))))</t></r><rPh sb=\"0\" eb=\"1\"><t>x</t></rPh></si>" }.joined()
        return grezzo(["<sheetData>\(xml)</sheetData>"], testi: condivisi, compressi: compressi)
    }

    /// Un xlsx con fogli scritti a mano, per provarne di sbagliati.
    static func grezzo(_ fogli: [String], testi: String = "", prologo: String = "", compressi: Bool = true) -> Data {
        zip([("[Content_Types].xml", "<Types/>"), ("xl/workbook.xml", "<workbook/>"), ("xl/sharedStrings.xml", "<?xml version=\"1.0\"?><sst>\(testi)</sst>")]
            + fogli.enumerated().map { ("xl/worksheets/sheet\($0 + 1).xml", "<?xml version=\"1.0\"?>\(prologo)<worksheet>\($1)</worksheet>") }, compressi: compressi)
    }

    /// Un vero .xls di Excel 97: contenitore OLE più record BIFF. `spezza` divide l'elenco dei testi in due record, a metà di una parola.
    /// `ripetuti`: dichiara lo stesso foglio più volte, `sparsi` più fogli in posizioni diverse e senza senso. `scritti`: i testi stanno
    /// nelle celle e non nell'elenco, dichiarati più lunghi di quanto sono.
    static func xls(_ righe: [[Cella]], spezza: Bool = false, protetto: Bool = false, ripetuti: Int = 1, sparsi: Int = 0, scritti: Int? = nil) -> Data {
        func record(_ tipo: Int, _ corpo: [UInt8]) -> [UInt8] { u16(tipo) + u16(corpo.count) + corpo }
        var testi: [String] = [], celle: [UInt8] = []
        for (i, r) in righe.enumerated() {
            for (j, c) in r.enumerated() {
                let dove = u16(i) + u16(j) + u16(0)
                switch c {
                case .vuota: celle += record(0x0201, dove)
                case .testo(let s) where scritti != nil && s.unicodeScalars.allSatisfy { $0.value < 256 }: celle += record(0x0204, dove + u16(s.unicodeScalars.count + scritti!) + [0] + s.unicodeScalars.map { UInt8($0.value) })
                case .testo(let s): celle += record(0x00FD, dove + u32(testi.count)); testi.append(s)
                case .numero(let n) where n == n.rounded() && abs(n) < 500_000: celle += record(0x027E, dove + u32(Int(n) << 2 & 0xFFFF_FFFF | 2))   // intero "RK"
                case .numero(let n) where abs(n * 100 - (n * 100).rounded()) < 1e-6 && abs(n) < 1_000: celle += record(0x00BD, u16(i) + u16(j) + u16(0) + u32(Int((n * 100).rounded()) << 2 | 3) + u16(j))
                case .numero(let n): celle += record(0x0203, dove + (0..<8).map { UInt8(n.bitPattern >> (8 * UInt64($0)) & 0xFF) })
                }
            }
        }
        // i testi con accenti stanno in due byte per carattere, gli altri in uno
        var corpoTesti = u32(testi.count) + u32(testi.count), taglio = 0, largoAlTaglio = false
        for (k, s) in testi.enumerated() {
            let largo = s.unicodeScalars.contains { $0.value > 255 } || k % 5 == 4
            corpoTesti += u16(s.utf16.count) + [largo ? 1 : 0]
            if spezza, k == testi.count / 2 { taglio = corpoTesti.count + (largo ? 4 : 2); largoAlTaglio = largo }
            corpoTesti += largo ? s.utf16.flatMap { u16(Int($0)) } : s.utf16.map { UInt8($0) }
        }
        let elenco = spezza ? record(0x00FC, Array(corpoTesti[..<taglio])) + record(0x003C, [largoAlTaglio ? 1 : 0] + corpoTesti[taglio...]) : record(0x00FC, corpoTesti)
        let inizio = record(0x0809, u16(0x0600) + u16(5) + zeri(12)) + (protetto ? record(0x002F, u16(0)) : [])
        let foglio = record(0x0809, u16(0x0600) + u16(0x10) + zeri(12)) + celle + record(0x000A, [])
        func globali(_ dove: Int) -> [UInt8] {
            let posizioni = Array(repeating: dove, count: ripetuti) + (0..<sparsi).map { dove + $0 + 1 }
            return inizio + posizioni.flatMap { record(0x0085, u32($0) + [0, 0, 3, 0] + Array("Uno".utf8)) } + elenco + record(0x000A, [])
        }
        let libro = globali(globali(0).count) + foglio

        // contenitore: intestazione, FAT, cartella, (mini FAT e mini flusso se il libro è piccolo), libro
        let piccolo = libro.count < 4_096
        func piena(_ b: [UInt8], _ n: Int = 512) -> [UInt8] { b + zeri((n - b.count % n) % n) }
        let dati = piena(piccolo ? piena(libro, 64) : libro), nDati = dati.count / 512
        let inizioDati = piccolo ? 3 : 2
        var fat = [0xFFFF_FFFD, 0xFFFF_FFFE] + (piccolo ? [0xFFFF_FFFE] : []) + (0..<nDati).map { $0 == nDati - 1 ? 0xFFFF_FFFE : inizioDati + $0 + 1 }
        precondition(fat.count <= 128, "file di prova troppo grande")
        fat += Array(repeating: 0xFFFF_FFFF, count: 128 - fat.count)
        let nMini = (libro.count + 63) / 64
        let mini = (0..<128).map { $0 < nMini - 1 ? $0 + 1 : ($0 == nMini - 1 ? 0xFFFF_FFFE : 0xFFFF_FFFF) }
        func voce(_ nome: String, _ tipo: UInt8, _ inizio: Int, _ lunghezza: Int) -> [UInt8] {
            var v: [UInt8] = nome.utf16.flatMap { u16(Int($0)) } + [0, 0]
            let lungo = v.count
            v += zeri(64 - lungo) + u16(lungo)
            v += [tipo, 1] + [UInt8](repeating: 0xFF, count: 12) + zeri(36)
            return v + u32(inizio) + u32(lunghezza) + u32(0)
        }
        let cartella = voce(protetto ? "Root Entry" : "", 5, piccolo ? inizioDati : 0xFFFF_FFFE, piccolo ? nMini * 64 : 0) + voce("Workbook", 2, piccolo ? 0 : inizioDati, libro.count)
        var file: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + zeri(16)
        file += [0x3E, 3, 0xFFFE, 9, 6].flatMap(u16) + zeri(10)
        file += [1, 1, 0, 4_096, piccolo ? 2 : 0xFFFF_FFFE, piccolo ? 1 : 0, 0xFFFF_FFFE, 0, 0].flatMap(u32)
        file += (0..<108).flatMap { _ in u32(0xFFFF_FFFF) }
        file += fat.flatMap(u32) + piena(cartella)
        if piccolo { file += mini.flatMap(u32) }
        return Data(file + dati)
    }

    // MARK: Prove

    private static func t(_ s: String) -> Cella { s.isEmpty ? .vuota : .testo(s) }
    private static func giorno(_ g: Int, _ m: Int, _ a: Int = 2026) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: g))! }
    private static func eur(_ s: String) -> Decimal { Decimal(string: s)! }

    /// Come il file vero: titolo, riga vuota, intestazione, celle unite per le voci dello stesso documento, totale in fondo.
    static let vero: [[Cella]] = [
        [t("Spese sanitarie 2026 di MARIO ROSSI")], [],
        ["Data emissione", "Data pagamento", "Numero", "Metodo pagamento", "Tipologia", "Denominazione", "Partita IVA", "Totale Importo (€)", "Tipologia", "Importo pagato (€)",
         "Rimborsi, storni e note di credito emessi dall'erogatore (€)"].map(t),
        [t("13/09/2026"), t("13/09/2026"), t("660001720002"), t("Tracciato"), t("Farmacie"), t("FARMACIA CENTRALE"), t("01234567890"), .numero(23.9), t("FC - Farmaco"), .numero(23.9), .numero(0)],
        [t("24/06/2026"), t("27/06/2026"), t("SBCI4123"), t("Tracciato"), t("Parafarmacie"), t("FARMACIA DEL CORSO"), t("09876543210"), .numero(119.32), t("AA - Altre spese"), .numero(3.19), .numero(0)],
        [.vuota, .vuota, .vuota, .vuota, .vuota, .vuota, .vuota, .vuota, t("AD - Dispositivo medico"), .numero(73.87), .numero(0)],
        [.vuota, .vuota, .vuota, .vuota, .vuota, .vuota, .vuota, .vuota, t("FC - Farmaco"), .numero(42.26), .numero(10)],
        [t("07/06/2026"), t("10/06/2026"), t("1600-3362"), t("Non Tracciato"), t("Strutture specialistiche"), t("STUDIO ODONTOIATRICO VERDI"), t("11122233344"), .numero(147), t("SR - Visita o intervento di specialistica"), .numero(145), .numero(0)],
        [.vuota, .vuota, .vuota, .vuota, .vuota, .vuota, .vuota, .vuota, t("SR - Visita o intervento di specialistica"), .numero(2), .numero(0)],
        [t("18/06/2026"), t("18/06/2026"), t("6985521"), t("Non Tracciato"), t("Farmacie"), t("FARMACIA CENTRALE"), t("01234567890"), .numero(13.9), t("TK - Ticket"), .numero(13.9), .numero(0)],
        [t("20/05/2026"), t("20/05/2026"), t("77"), t("Tracciato"), t("Veterinari"), t("AMBULATORIO VETERINARIO"), t("55566677788"), .numero(60), t("SV - Spese veterinarie"), .numero(60), .numero(0)],
        [], [.vuota, .vuota, .vuota, .vuota, .vuota, .vuota, t("Totale importo:"), .numero(364.12)],
    ]

    private static func controllaVero(_ d: [DocumentoTS], _ cosa: String) {
        precondition(d.count == 5, "\(cosa): \(d.count) documenti")
        precondition(d[0].pagamento == giorno(13, 9) && d[0].quota(voce: "sanitarie", conCarta: false) == eur("23.9") && d[0].tracciato == true, "\(cosa): \(d[0])")
        // conta il giorno del pagamento, non quello della fattura; "altre spese" fuori, lo storno si toglie
        precondition(d[1].pagamento == giorno(27, 6) && d[1].voci.count == 3 && d[1].quota(voce: "sanitarie", conCarta: false) == eur("106.13") && d[1].esclusi == eur("3.19"), "\(cosa): \(d[1])")
        precondition(d[1].partitaIva == "09876543210" && d[1].erogatore == "FARMACIA DEL CORSO" && d[1].numero == "SBCI4123" && d[1].totale == eur("119.32"))
        // una visita in contanti vale solo se la struttura è convenzionata, o se l'app l'ha vista pagare con la carta
        precondition(d[2].quota(voce: "sanitarie", conCarta: false) == 0 && d[2].daChiedere(conCarta: false) == 147 && d[2].quota(voce: "sanitarie", conCarta: true) == 147, "\(cosa): \(d[2])")
        // un ticket in contanti vale sempre
        precondition(d[3].tracciato == false && d[3].quota(voce: "sanitarie", conCarta: false) == eur("13.9") && d[3].daChiedere(conCarta: false) == 0)
        precondition(d[4].voce == "veterinarie" && d[4].quota(voce: "veterinarie", conCarta: false) == 60 && d[4].quota(voce: "sanitarie", conCarta: false) == 0)
    }

    static func autoverifica() {
        for (nome, dati) in [("xlsx", xlsx(vero)), ("xlsx non compresso", xlsx(vero, compressi: false)), ("xls", xls(vero)), ("xls con i testi spezzati", xls(vero, spezza: true))] {
            controllaVero(try! FileTS.leggi(dati), nome)
        }
        // file grande: il libro sta nei settori normali invece che in quelli piccoli
        let tante = Array(vero[0...2]) + (0..<90).map { i in [t("0\(i % 9 + 1)/03/2026"), t("0\(i % 9 + 1)/03/2026"), t("N\(i)"), t("Tracciato"), t("Farmacie"), t("FARMACIA \(i)"), t("01234567890"),
                                                              .numero(Double(i) + 0.5), t("FC - Farmaco"), .numero(Double(i) + 0.5), .numero(0)] }
        let grande = xls(tante)
        precondition(grande.count > 8_000 && (try! FileTS.leggi(grande)).map(\.totale).reduce(0, +) == eur("4050"), "xls grande")

        // intestazioni diverse, date come numeri di Excel, importi come testo all'italiana, colonne in altro ordine, dati ripetuti a ogni voce
        let altro: [[Cella]] = [
            ["Tipo di spesa", "Importo", "Pagamento tracciato", "Data pagamento", "N. documento", "Emesso da", "P. IVA", "Tipologia erogatore"].map(t),
            [t("Farmaco"), t("1.012,50 €"), t("SI"), .numero(46_096), t("A1"), t("Farmacia Nord"), t("IT01234567890"), t("Farmacia")],
            [t("Parafarmaco"), t("7,00"), t("SI"), .numero(46_096), t("A1"), t("Farmacia Nord"), t("IT01234567890"), t("Farmacia")],
            [t("Visita specialistica (esclusi interventi di chirurgia estetica)"), t("80"), t("NO"), .numero(46_097.5), t("B2"), t("Dott. Neri"), .vuota, t("Medico")],
            [.vuota, .vuota, .vuota, .vuota, .vuota, .vuota, .vuota, .vuota],
        ]
        for dati in [xlsx(altro), xls(altro)] {
            let d = try! FileTS.leggi(dati)
            precondition(d.count == 2 && d[0].pagamento == giorno(15, 3) && d[0].totale == eur("1019.5") && d[0].quota(voce: "sanitarie", conCarta: false) == eur("1012.5") && d[0].partitaIva == "01234567890", "\(d)")
            precondition(d[1].pagamento == giorno(16, 3) && d[1].daChiedere(conCarta: false) == 80, "\(d[1])")
        }
        // lo stesso file salvato come CSV, da Excel italiano e da Numbers
        let csv = vero.map { r in r.map { c in if case .numero(let n) = c { String(format: "%.2f", n).replacingOccurrences(of: ".", with: ",") } else { c.scritta } } }
        controllaVero(try! FileTS.leggi(csv.map { $0.joined(separator: ";") }.joined(separator: "\r\n").data(using: .windowsCP1252)!), "csv ;")
        controllaVero(try! FileTS.leggi(Data(csv.map { $0.map { "\"\($0)\"" }.joined(separator: ",") }.joined(separator: "\n").utf8)), "csv ,")
        // riscaricando il file gli stessi documenti hanno lo stesso identificativo, e due uguali restano due
        let ids = try! FileTS.leggi(xls(vero)).map(\.id)
        precondition(ids == (try! FileTS.leggi(xlsx(vero))).map(\.id) && Set(ids).count == 5)
        let doppi = try! FileTS.leggi(xls([vero[2], vero[3].map { $0 == t("660001720002") ? .vuota : $0 }, vero[3].map { $0 == t("660001720002") ? .vuota : $0 }]))
        precondition(doppi.count == 2 && doppi[0].id != doppi[1].id, "due scontrini uguali: \(doppi)")

        // file sbagliati o rovinati: un errore che dice cosa fare, mai un crash
        func errore(_ d: Data) -> Error? { do { _ = try FileTS.leggi(d); return nil } catch { return error } }
        precondition(errore(xls(vero, protetto: true)) as? FoglioDiCalcolo.Errore == .protetto)
        precondition(errore(Data("%PDF-1.7 …".utf8)) as? FoglioDiCalcolo.Errore == .formato && errore(Data()) != nil)
        precondition(errore(Data("<html><table><tr><td>Data".utf8)) as? FoglioDiCalcolo.Errore == .formato)
        if case .colonne(let viste)? = errore(xlsx([[t("Nome"), t("Cognome"), t("Città")]])) as? FileTS.Errore { precondition(viste == ["Nome", "Cognome", "Città"]) } else { preconditionFailure() }
        if case .vuoto? = errore(xls(Array(vero[0...2]))) as? FileTS.Errore {} else { preconditionFailure("file senza spese") }
        var caso = SystemRandomNumberGenerator()
        for intero in [xls(vero), xlsx(vero), xls(vero, spezza: true), xls(tante)] {
            for k in stride(from: 1, to: intero.count, by: max(1, intero.count / 15)) { _ = errore(intero.prefix(k)) }   // troncato
            for _ in 0..<60 {   // byte cambiati a caso, ogni volta diversi: con qualche secondo si può lasciare acceso sempre
                var guasto = intero
                for _ in 0..<Int.random(in: 1...12, using: &caso) { guasto[Int.random(in: 0..<guasto.count, using: &caso)] = UInt8.random(in: 0...255, using: &caso) }
                _ = errore(guasto)
            }
        }
        malevoli()
        abbinamento()
        // per provare un file vero del Sistema TS senza telefono: FILE_TS=uno.xls,due.csv strumenti/verifica.sh
        for f in (ProcessInfo.processInfo.environment["FILE_TS"] ?? "").split(separator: ",").map(String.init) {
            do { for d in try FileTS.leggi(FoglioDiCalcolo.dati(di: URL(fileURLWithPath: f))) { print("FILE_TS", d.pagamento.breve, d.numero, d.nome, d.partitaIva, d.tracciato.map { $0 ? "tracciato" : "contanti" } ?? "?", d.totale, d.voci.map { "\($0.tipo) \($0.importo)" }) } }
            catch { print("FILE_TS \(f): \(error.localizedDescription)") }
        }
        print("ProvaFogli.autoverifica OK: xls, xlsx, csv, intestazioni diverse, celle unite, date, 300 file rovinati, file fatti apposta")
    }

    /// File costruiti per bloccare chi li legge: devono dare un errore, e subito.
    private static func malevoli() {
        func rifiuta(_ d: Data, _ cosa: String) {
            let inizio = clock()   // lavoro del processore, non orologio: su un Mac occupato la prova non deve dare falsi allarmi
            do { _ = try FileTS.leggi(d); preconditionFailure("accettato: \(cosa)") } catch { precondition(error is FoglioDiCalcolo.Errore || error is FileTS.Errore, "\(cosa): \(error)") }
            let secondi = Double(clock() - inizio) / Double(CLOCKS_PER_SEC)
            precondition(secondi < 5, "\(cosa): \(secondi) secondi")
        }
        let cella = "<c r=\"A1\"><v>1</v></c>"
        // numero di riga oltre i limiti di Excel, e la riga dopo senza numero
        for r in ["9223372036854775807", "1048577", "-3", "99999999999999999999", "x"] { rifiuta(grezzo(["<row r=\"\(r)\">\(cella)</row><row>\(cella)</row>"]), "riga \(r)") }
        // poche celle in fondo a destra: riempire i vuoti occuperebbe tutta la memoria
        rifiuta(grezzo([(1...20_000).map { "<row r=\"\($0)\"><c r=\"IV\($0)\"><v>1</v></c></row>" }.joined()]), "celle di riempimento")
        rifiuta(grezzo([String(repeating: "<row>" + String(repeating: "<c><v>1</v></c>", count: 200) + "</row>", count: 2_000)]), "troppe celle")
        // tanto testo che compresso pesa niente, diviso in più fogli per restare sotto un limite per foglio
        rifiuta(grezzo(Array(repeating: "<!--" + String(repeating: "a", count: 6_000_000) + "-->", count: 5)), "decompressione")
        rifiuta(grezzo(Array(repeating: "", count: 300)), "300 fogli")
        rifiuta(grezzo(["&b;"], prologo: "<!DOCTYPE x [<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;&a;\">]>"), "entità")
        // .xls: tabella dei settori che gira in tondo o si ripete, fogli ripetuti o a centinaia
        var tondo = [UInt8](xls(vero)), doppia = tondo
        tondo.replaceSubrange(68..<72, with: u32(3))
        tondo.replaceSubrange(512 * 5 - 4..<512 * 5, with: u32(3))
        rifiuta(Data(tondo), "catena in tondo")
        doppia.replaceSubrange(80..<84, with: u32(0))
        rifiuta(Data(doppia), "settore ripetuto")
        rifiuta(xls(vero, ripetuti: 2), "foglio ripetuto")
        rifiuta(xls(vero, sparsi: 300), "300 fogli nel vecchio formato")
        precondition((try? FileTS.leggi(xls(vero, scritti: 0)))?.count == (try? FileTS.leggi(xls(vero)))?.count, "testi scritti nelle celle")
        rifiuta(xls(vero, scritti: 1), "testo che esce dal suo record")
        rifiuta(grezzo(["<row><c t=\"s\"><v>0</v></c></row>"], testi: "<si><si><t>a</t></si></si>"), "testi annidati")
        rifiuta(grezzo(["<row><c><c><v>1</v></c></c></row>"]), "celle annidate")
        // un carattere solo fatto di 40.000 accenti: il limite si conta in scalari
        let accenti = "a" + String(repeating: "\u{301}", count: 40_000)
        guard case .testo(let corto)? = try! FoglioDiCalcolo.cerca(grezzo(["<row><c t=\"inlineStr\"><is><t>\(accenti)</t></is></c></row>"]), { $0 })?.first?.first else { preconditionFailure("accenti") }
        precondition(corto.unicodeScalars.count == 32_767)
        // un file enorme si rifiuta prima di aprirlo, anche se è un CSV
        let enorme = FileManager.default.temporaryDirectory.appending(path: "enorme.csv")
        try! Data(count: 10_000_001).write(to: enorme)
        defer { try? FileManager.default.removeItem(at: enorme) }
        do { _ = try FoglioDiCalcolo.dati(di: enorme); preconditionFailure("file enorme accettato") } catch { precondition(error as? FoglioDiCalcolo.Errore == .grande) }
        // i testi liberi restano nel database: si tagliano prima, e il nome da mostrare si calcola solo qui
        let lungo = try! FileTS.leggi(Data("Data pagamento;Importo;Denominazione;Numero;Tipologia\n13/09/2026;12,50;\(String(repeating: "Z", count: 900));\(String(repeating: "9", count: 900));\(String(repeating: "x", count: 900))".utf8))[0]
        precondition([lungo.erogatore, lungo.numero, lungo.voci[0].tipo, lungo.nome].allSatisfy { $0.count == 200 })
        let letto = try! FileTS.leggi(xls(vero))
        precondition(letto[0].nome == "Farmacia Centrale" && (try! JSONDecoder().decode([DocumentoTS].self, from: JSONEncoder().encode(letto))) == letto, letto[0].nome)
        // un foglio di copertina prima di quello giusto: si passa oltre
        let righe = [["Data pagamento", "Importo"], ["13/09/2026", "12,50"]].map { r in "<row>" + r.map { "<c t=\"inlineStr\"><is><t>\($0)</t></is></c>" }.joined() + "</row>" }.joined()
        precondition((try? FileTS.leggi(grezzo([cella, righe])))?.first?.totale == eur("12.5"), "secondo foglio")
    }

    private static func abbinamento() {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiIniziali.inserisciSeVuoto(ctx)
        let corrente = Conto(nome: "Corrente", tipo: .corrente)
        ctx.insert(corrente)
        func paga(_ g: Int, _ m: Int, _ importo: Double, _ titolo: String, _ categoria: String?) -> Movimento {
            let x = Movimento(data: giorno(g, m), importo: -importo, tipo: .spesa, titolo: titolo, origine: .banca, stato: .confermato)
            ctx.insert(x)
            x.conto = corrente
            x.categoria = categoria.flatMap { Classificatore.categoria(nome: $0, in: ctx) }
            return x
        }
        let documenti = try! FileTS.leggi(xls(vero))
        let farmacia = paga(15, 9, 23.9, "Farmacia Centrale", "Salute")
        _ = paga(13, 9, 23.9, "Esselunga", "Spesa alimentare")        // stesso importo e giorno, ma è un supermercato
        let dentista = paga(11, 6, 147, "Bonifico Dr Verdi", "Altro")   // nome in comune, categoria sconosciuta
        _ = paga(9, 9, 13.9, "Farmacia Centrale", "Salute")            // troppo lontano dal ticket del 18 giugno
        _ = paga(1, 6, 147, "Studio Verdi", "Salute")                  // un pagamento non precede il documento di nove giorni
        let e = FileTS.abbina(documenti, try! ctx.fetch(FetchDescriptor<Movimento>()))
        precondition(e.count == 2 && e[documenti[0].id] === farmacia && e[documenti[2].id] === dentista, "abbinati: \(e.values.map(\.titolo))")
        // due documenti uguali e un pagamento solo: ne prende uno
        var gemello = documenti[0]
        gemello.id = "altro"
        precondition(FileTS.abbina([documenti[0], gemello], [farmacia]).count == 1)
    }
}
