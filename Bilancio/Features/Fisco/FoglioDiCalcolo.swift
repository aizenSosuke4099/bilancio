import Foundation
import Compression

/// Legge le celle di un foglio Excel, nuovo (.xlsx: uno zip di XML) o vecchio (.xls: il formato binario di Excel 97, quello che danno
/// ancora i portali pubblici), o di un CSV. Solo testi e numeri: niente formule, colori, formati. Il file arriva da fuori: ogni misura
/// scritta dentro si controlla, e uno rovinato o costruito male dà un errore, mai un crash né la memoria piena.
enum FoglioDiCalcolo {

    enum Cella: Equatable {
        case vuota, testo(String), numero(Double)
        /// Com'è scritta, per cercare parole nell'intestazione.
        var scritta: String {
            switch self {
            case .vuota: ""
            case .testo(let s): s
            case .numero(let n): n.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
            }
        }
    }
    /// Righe non vuote, dall'alto.
    typealias Foglio = [[Cella]]

    enum Errore: LocalizedError {
        case formato, rovinato, protetto, grande
        var errorDescription: String? {
            switch self {
            case .grande: String(localized: "Il file è troppo grande per essere un elenco di spese.")
            case .formato: String(localized: "Non riconosco questo file. Aprilo con Numeri o Excel, salvalo come .xlsx o CSV e riprova.")
            case .rovinato: String(localized: "Il file è incompleto o rovinato: scaricalo di nuovo.")
            case .protetto: String(localized: "Il file è protetto da una password: salvane una copia senza e riprova.")
            }
        }
    }

    /// Il contenuto di un file scelto dall'utente: la misura si guarda prima di aprirlo.
    static func dati(di url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= fileMassimo else { throw Errore.grande }
        return try Data(contentsOf: url)
    }

    /// Passa i fogli uno alla volta a `prova` e si ferma al primo che va bene: gli altri non si leggono nemmeno.
    static func cerca<T>(_ dati: Data, _ prova: (Foglio) throws -> T?) throws -> T? {
        guard dati.count <= fileMassimo else { throw Errore.grande }
        let b = Byte([UInt8](dati)), riserva = Riserva()
        if b.d.starts(with: [0x50, 0x4B]) { return try Excel2007(b, riserva).cerca(prova) }
        if b.d.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return try Excel97(b, riserva).cerca(prova) }
        let testo = ParserEstratto.decodifica(dati)
        // un file binario sconosciuto si legge comunque come testo: i caratteri di controllo lo tradiscono
        guard !testo.isEmpty, !testo.unicodeScalars.prefix(2_000).contains(where: { $0.value < 9 }), !testo.hasPrefix("%PDF"), !testo.hasPrefix("<") else { throw Errore.formato }
        return try prova(ParserEstratto.righeCSV(testo, separatore: ParserEstratto.separatore(di: testo)).map { $0.map { $0.isEmpty ? .vuota : .testo($0) } })
    }

    /// Quanto si può ancora leggere in tutto. Un foglio vero di spese ne usa una parte piccolissima: chi la finisce è un file fatto apposta.
    private final class Riserva {
        private var byte = 20_000_000, celle = 300_000
        func usa(byte n: Int) throws { guard n <= byte else { throw Errore.rovinato }; byte -= n }
        func usa(celle n: Int) throws { guard n <= celle else { throw Errore.rovinato }; celle -= n }
    }

    /// Righe da celle sparse (riga, colonna): le mancanti sono vuote (e contano nella riserva), le righe tutte vuote si saltano.
    private static func componi(_ celle: [Int: [Int: Cella]], _ riserva: Riserva) throws -> Foglio {
        try celle.sorted { $0.key < $1.key }.compactMap { _, r in
            let piene = r.filter { $0.value != .vuota }
            guard let ultima = piene.keys.max() else { return nil }
            try riserva.usa(celle: ultima + 1)
            return (0...ultima).map { piene[$0] ?? .vuota }
        }
    }

    private static func testo(_ s: String) -> Cella {
        // il massimo di Excel per una cella; in scalari, perché un solo carattere può averne migliaia
        let t = String(String.UnicodeScalarView(s.unicodeScalars.prefix(32_767))).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty ? .vuota : .testo(t)
    }

    private static let fileMassimo = 10_000_000, colonneMassime = 256, righeMassime = 1_048_576, fogliMassimi = 255

    /// Byte con numeri "little endian"; fuori dai limiti è un file rovinato.
    fileprivate struct Byte {
        let d: [UInt8]
        init(_ d: [UInt8]) { self.d = d }
        func u8(_ i: Int) throws -> Int { guard d.indices.contains(i) else { throw Errore.rovinato }; return Int(d[i]) }
        func u16(_ i: Int) throws -> Int { try u8(i) | u8(i + 1) << 8 }
        func u32(_ i: Int) throws -> Int { try u16(i) | u16(i + 2) << 16 }
        func pezzo(_ i: Int, _ n: Int) throws -> ArraySlice<UInt8> {
            guard i >= 0, n >= 0, i <= d.count, n <= d.count - i else { throw Errore.rovinato }
            return d[i..<(i + n)]
        }
        func double(_ i: Int) throws -> Double { Double(bitPattern: try pezzo(i, 8).reversed().reduce(0) { $0 << 8 | UInt64($1) }) }
    }

    // MARK: .xlsx

    private struct Excel2007 {
        private let b: Byte, riserva: Riserva
        private var voci: [String: (metodo: Int, compresso: Int, intero: Int, posizione: Int)] = [:]

        init(_ b: Byte, _ riserva: Riserva) throws {
            (self.b, self.riserva) = (b, riserva)
            // l'indice dello zip sta in fondo
            let coda = max(0, b.d.count - 65_600)
            guard b.d.count >= 22, let fine = stride(from: b.d.count - 22, through: coda, by: -1).first(where: { b.d[$0...].starts(with: [0x50, 0x4B, 5, 6]) }) else { throw Errore.rovinato }
            var i = try b.u32(fine + 16)
            for _ in 0..<(try b.u16(fine + 10)) {
                guard try b.u32(i) == 0x0201_4B50 else { throw Errore.rovinato }
                let nome = String(decoding: try b.pezzo(i + 46, b.u16(i + 28)), as: UTF8.self)
                voci[nome] = (try b.u16(i + 10), try b.u32(i + 20), try b.u32(i + 24), try b.u32(i + 42))
                i += 46 + (try b.u16(i + 28)) + (try b.u16(i + 30)) + (try b.u16(i + 32))
            }
        }

        private func file(_ nome: String) throws -> Data? {
            guard let v = voci[nome] else { return nil }
            // la misura dichiarata è anche lo spazio dato al decompressore: se mente, si ferma lì
            try riserva.usa(byte: v.intero)
            let inizio = v.posizione + 30 + (try b.u16(v.posizione + 26)) + (try b.u16(v.posizione + 28))
            let pezzo = try b.pezzo(inizio, v.compresso)
            if v.metodo == 0 { return Data(pezzo) }
            guard v.metodo == 8 else { throw Errore.rovinato }
            var uscita = [UInt8](repeating: 0, count: max(v.intero, 1))
            let n = Array(pezzo).withUnsafeBufferPointer { compression_decode_buffer(&uscita, uscita.count, $0.baseAddress!, $0.count, nil, COMPRESSION_ZLIB) }
            guard n == v.intero else { throw Errore.rovinato }
            return Data(uscita)
        }

        func cerca<T>(_ prova: (Foglio) throws -> T?) throws -> T? {
            let testi = try file("xl/sharedStrings.xml").map { try LettoreXML.leggi($0, riserva).testi } ?? []
            let nomi = voci.keys.filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            guard !nomi.isEmpty, nomi.count <= fogliMassimi else { throw nomi.isEmpty ? Errore.formato : Errore.rovinato }
            for nome in nomi {
                let celle = try LettoreXML.leggi(try file(nome) ?? Data(), riserva).celle.mapValues { $0.mapValues { c in
                    guard case .testo(let s) = c, s.hasPrefix(LettoreXML.condiviso), let i = Int(s.dropFirst()) else { return c }
                    return testi.indices.contains(i) ? testi[i] : .vuota
                } }
                if let t = try prova(componi(celle, riserva)) { return t }
            }
            return nil
        }
    }

    /// Le due sole cose che servono dagli XML di Excel: l'elenco dei testi condivisi e le celle di un foglio.
    private final class LettoreXML: NSObject, XMLParserDelegate {
        /// Segna l'indice di un testo condiviso finché non si conosce l'elenco.
        static let condiviso = "\u{1}"
        private(set) var testi: [Cella] = []
        private(set) var celle: [Int: [Int: Cella]] = [:]
        private var riga = -1, colonna = -1, tipo = "", raccolto = "", inTesto = false, inFonetica = false, dentro = false
        private let riserva: Riserva
        private init(_ riserva: Riserva) { self.riserva = riserva }

        static func leggi(_ dati: Data, _ riserva: Riserva) throws -> LettoreXML {
            let l = LettoreXML(riserva), x = XMLParser(data: dati)
            x.delegate = l
            guard x.parse() else { throw Errore.rovinato }
            return l
        }

        private func nome(_ n: String) -> Substring { n.split(separator: ":").last ?? "" }

        /// Excel non definisce mai entità: chi lo fa vuole far crescere il testo a dismisura.
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName nome: String, value: String?) { parser.abortParsing() }

        func parser(_ parser: XMLParser, didStartElement elemento: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            if ["c", "si"].contains(nome(elemento)) {
                guard !dentro else { return parser.abortParsing() }   // una cella non sta mai dentro un'altra
                dentro = true
            }
            switch nome(elemento) {
            case "row":
                // il numero di riga è scritto nel file: fuori dai limiti di Excel è un file rovinato
                riga = a["r"].map { Int($0) ?? -1 } ?? riga + 1
                guard (0...FoglioDiCalcolo.righeMassime).contains(riga) else { return parser.abortParsing() }
                colonna = -1
            case "c":
                // "AB12" → colonna 27; se manca il riferimento è la cella dopo
                let lettere = (a["r"] ?? "").prefix { $0.isLetter }.uppercased().unicodeScalars
                colonna = lettere.isEmpty ? colonna + 1 : lettere.reduce(0) { min($0 * 26 + Int($1.value) - 64, FoglioDiCalcolo.colonneMassime + 1) } - 1
                tipo = a["t"] ?? "n"
                raccolto = ""
            case "si": raccolto = ""
            case "rPh": inFonetica = true
            case "v", "t": inTesto = !inFonetica
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters s: String) { if inTesto { raccolto += s } }

        func parser(_ parser: XMLParser, didEndElement elemento: String, namespaceURI: String?, qualifiedName: String?) {
            if ["c", "si"].contains(nome(elemento)) { dentro = false }
            switch nome(elemento) {
            case "v", "t": inTesto = false
            case "rPh": inFonetica = false
            case "si": testi.append(FoglioDiCalcolo.testo(raccolto))
            case "c" where colonna >= 0 && colonna < FoglioDiCalcolo.colonneMassime && !raccolto.isEmpty:
                guard (try? riserva.usa(celle: 1)) != nil else { return parser.abortParsing() }
                switch tipo {
                case "s": celle[riga, default: [:]][colonna] = .testo(Self.condiviso + raccolto)
                case "n": celle[riga, default: [:]][colonna] = Double(raccolto).map { .numero($0) } ?? FoglioDiCalcolo.testo(raccolto)
                case "e": break   // #N/D, #RIF!
                default: celle[riga, default: [:]][colonna] = FoglioDiCalcolo.testo(raccolto)
                }
            default: break
            }
        }
    }

    // MARK: .xls

    /// Excel 97-2003: un piccolo file system (OLE) con dentro un flusso di record.
    private struct Excel97 {
        private let libro: Byte, riserva: Riserva

        init(_ b: Byte, _ riserva: Riserva) throws {
            self.riserva = riserva
            let scarto = try b.u16(30), settore = 1 << scarto, mini = 1 << (try b.u16(32))
            guard (9...12).contains(scarto), mini == 64 else { throw Errore.rovinato }
            func dati(_ n: Int) throws -> ArraySlice<UInt8> { try b.pezzo((n + 1) << scarto, settore) }
            func numeri(_ s: ArraySlice<UInt8>) throws -> [Int] { let x = Byte(Array(s)); return try stride(from: 0, to: x.d.count - 3, by: 4).map { try x.u32($0) } }
            // ogni tabella dice, per ciascun settore, qual è il successivo. Un settore si usa una volta sola: se torna, la catena gira in tondo
            func catena(_ inizio: Int, _ tabella: [Int]) throws -> [Int] {
                var r: [Int] = [], visti: Set<Int> = [], n = inizio
                while n < 0xFFFF_FFFA {
                    guard tabella.indices.contains(n), visti.insert(n).inserted else { throw Errore.rovinato }
                    r.append(n)
                    n = tabella[n]
                }
                return r
            }
            var indici = try (0..<109).map { try b.u32(76 + $0 * 4) }.filter { $0 < 0xFFFF_FFFA }
            var altro = try b.u32(68), letti: Set<Int> = []
            while altro < 0xFFFF_FFFA {
                guard letti.insert(altro).inserted else { throw Errore.rovinato }
                let n = try numeri(dati(altro))
                indici += n.dropLast().filter { $0 < 0xFFFF_FFFA }
                altro = n.last ?? 0xFFFF_FFFE
            }
            guard Set(indici).count == indici.count else { throw Errore.rovinato }
            let fat = try indici.flatMap { try numeri(dati($0)) }
            func flusso(_ inizio: Int, _ lunghezza: Int) throws -> [UInt8] { Array(try catena(inizio, fat).flatMap { try dati($0) }.prefix(lunghezza)) }
            let cartella = Byte(try flusso(b.u32(48), .max))
            var voci: [String: (inizio: Int, lunghezza: Int)] = [:], radice: (inizio: Int, lunghezza: Int)?
            for i in stride(from: 0, to: cartella.d.count - 127, by: 128) {
                let nome = String(decoding: try cartella.pezzo(i, max(0, min(64, cartella.u16(i + 64)) - 2)).enumerated().filter { $0.offset % 2 == 0 }.map(\.element), as: UTF8.self)
                voci[nome] = (try cartella.u32(i + 116), try cartella.u32(i + 120))
                if try cartella.u8(i + 66) == 5 { radice = voci[nome] }   // si riconosce dal tipo: alcuni programmi non le danno un nome
            }
            guard voci["EncryptedPackage"] == nil else { throw Errore.protetto }
            guard let v = voci["Workbook"] else { throw Errore.formato }
            if v.lunghezza < (try b.u32(56)), let radice {
                // i flussi piccoli stanno in settori da 64 byte dentro il flusso della radice
                let contenitore = Byte(try flusso(radice.inizio, radice.lunghezza))
                let miniFat = try catena(b.u32(60), fat).flatMap { try numeri(dati($0)) }
                libro = Byte(Array(try catena(v.inizio, miniFat).flatMap { try contenitore.pezzo($0 * mini, min(mini, max(0, contenitore.d.count - $0 * mini))) }.prefix(v.lunghezza)))
            } else {
                libro = Byte(try flusso(v.inizio, v.lunghezza))
            }
        }

        func cerca<T>(_ prova: (Foglio) throws -> T?) throws -> T? {
            var testi: [Cella] = [], inizi: [Int] = [], pezziSST: [ArraySlice<UInt8>] = [], i = 0, ultimo = -1
            // prima parte: elenco dei fogli e testi condivisi
            while i + 4 <= libro.d.count {
                let tipo = try libro.u16(i), n = try libro.u16(i + 2), corpo = try libro.pezzo(i + 4, n)
                switch tipo {
                case 0x002F: throw Errore.protetto
                case 0x0085: inizi.append(try Byte(Array(corpo)).u32(0))
                case 0x00FC: pezziSST = [corpo]
                case 0x003C where ultimo == 0x00FC: pezziSST.append(corpo)
                default: break
                }
                if tipo != 0x003C { ultimo = tipo }
                i += 4 + n
                if tipo == 0x000A { break }
            }
            if !pezziSST.isEmpty { testi = try Self.condivisi(pezziSST) }
            guard (1...fogliMassimi).contains(inizi.count), Set(inizi).count == inizi.count else { throw Errore.rovinato }
            for i in inizi { if let t = try prova(foglio(da: i, testi)) { return t } }
            return nil
        }

        private func foglio(da inizio: Int, _ testi: [Cella]) throws -> Foglio {
            var celle: [Int: [Int: Cella]] = [:], i = inizio
            // ogni record di celle comincia con riga e colonna
            func metti(_ r: Byte, _ v: Cella, dopo k: Int = 0) throws {
                let c = try r.u16(2) + k
                if c < colonneMassime { try riserva.usa(celle: 1); celle[try r.u16(0), default: [:]][c] = v }
            }
            func rk(_ r: Byte, _ p: Int) throws -> Cella {
                let v = try r.u32(p)
                let x = v & 2 != 0 ? Double(Int32(truncatingIfNeeded: v) >> 2) : Double(bitPattern: UInt64(v & 0xFFFF_FFFC) << 32)
                return .numero(v & 1 != 0 ? x / 100 : x)
            }
            while i + 4 <= libro.d.count {
                let tipo = try libro.u16(i), n = try libro.u16(i + 2)
                // tutto si legge dentro il proprio record: una lunghezza che ne esce è un file rovinato
                let r = Byte(Array(try libro.pezzo(i + 4, n)))
                try riserva.usa(byte: n + 4)   // più fogli possono dire di stare negli stessi byte
                switch tipo {
                case 0x000A: return try componi(celle, riserva)
                case 0x00FD: let k = try r.u32(6); if testi.indices.contains(k) { try metti(r, testi[k]) }
                case 0x0203: try metti(r, .numero(try r.double(6)))
                case 0x027E: try metti(r, try rk(r, 6))
                case 0x00BD: for k in 0..<max(0, (n - 6) / 6) { try metti(r, try rk(r, 6 + k * 6), dopo: k) }
                case 0x0204:   // testo scritto nella cella: lunghezza, un byte che dice se i caratteri sono da 1 o 2 byte, caratteri
                    let lunga = try r.u16(6), larga = try r.u8(8) & 1 == 1
                    try metti(r, testo(Self.caratteri(try r.pezzo(9, larga ? lunga * 2 : lunga), larga)))
                default: break
                }
                i += 4 + n
            }
            return try componi(celle, riserva)
        }

        private static func caratteri(_ s: ArraySlice<UInt8>, _ larga: Bool) -> String {
            let b = Array(s)
            return larga ? String(decoding: stride(from: 0, to: b.count - 1, by: 2).map { UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8 }, as: UTF16.self)
                : String(String.UnicodeScalarView(b.map { Unicode.Scalar($0) }))
        }

        /// L'elenco dei testi può essere spezzato in più record: se si spezza in mezzo a un testo, il pezzo nuovo ridice quanto sono larghi i caratteri.
        private static func condivisi(_ pezzi: [ArraySlice<UInt8>]) throws -> [Cella] {
            var resto = pezzi.dropFirst(), r = pezzi[0], testi: [Cella] = []
            func avanti() throws { while r.isEmpty { guard let p = resto.popFirst() else { throw Errore.rovinato }; r = p } }
            func byte() throws -> Int { try avanti(); return Int(r.removeFirst()) }
            func u16() throws -> Int { try byte() | byte() << 8 }
            func u32() throws -> Int { try u16() | u16() << 16 }
            _ = try u32()
            for _ in 0..<(try u32()) {
                var mancano = try u16()
                let modo = try byte()
                var larga = modo & 1 == 1, s = ""
                let stili = modo & 8 != 0 ? try u16() : 0, fonetica = modo & 4 != 0 ? try u32() : 0
                while mancano > 0 {
                    if r.isEmpty { larga = try byte() & 1 == 1 }
                    let n = min(mancano, larga ? r.count / 2 : r.count)
                    guard n > 0 else { throw Errore.rovinato }
                    s += caratteri(r.prefix(larga ? n * 2 : n), larga)
                    r = r.dropFirst(larga ? n * 2 : n)
                    mancano -= n
                }
                testi.append(testo(s))
                // dopo il testo possono esserci stili e pronuncia: si saltano
                var salta = stili * 4 + fonetica
                while salta > 0 { try avanti(); let n = min(salta, r.count); r = r.dropFirst(n); salta -= n }
            }
            return testi
        }
    }
}
