import CryptoKit
import Foundation

/// Ciò che apre le copie cifrate: 256 bit casuali, scritti con 56 lettere e cifre a gruppi di 4 (le ultime sono un controllo che scopre
/// gli errori di battitura). Provarli tutti è impossibile anche per un computer quantistico; una password scelta da una persona no.
nonisolated struct CodiceRecupero: Equatable, Sendable {
    let segreto: Data

    enum Errore: LocalizedError, Equatable {
        case lunghezza(Int), battitura
        var errorDescription: String? {
            switch self {
            case .lunghezza(let n): String(localized: "Il codice ha 56 tra lettere e cifre: qui ne vedo \(n).")
            case .battitura: String(localized: "C'è un errore di battitura: ricontrolla il codice.")
            }
        }
    }

    init() { segreto = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    /// Base 32 di Crockford: mancano I, L, O e U. Chi le scrive al posto di 1 e 0 viene capito lo stesso.
    private static let alfabeto = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// "7KQM-2F9X-…"
    var testo: String {
        let byte = [UInt8](segreto + Self.controllo(segreto))   // 35 byte = 56 lettere da 5 bit
        let lettere = stride(from: 0, to: byte.count, by: 5).flatMap { i in
            let n = byte[i..<i + 5].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return (0..<8).map { Self.alfabeto[Int(n >> (35 - 5 * UInt64($0)) & 31)] }
        }
        return stride(from: 0, to: lettere.count, by: 4).map { String(lettere[$0..<$0 + 4]) }.joined(separator: "-")
    }

    init(_ testo: String) throws {
        let valori = testo.uppercased().compactMap { c -> UInt64? in
            let c: Character = c == "O" ? "0" : c == "I" || c == "L" ? "1" : c
            return Self.alfabeto.firstIndex(of: c).map(UInt64.init)
        }
        guard valori.count == 56 else { throw Errore.lunghezza(valori.count) }
        var byte = Data()
        for i in stride(from: 0, to: 56, by: 8) {
            let n = valori[i..<i + 8].reduce(UInt64(0)) { $0 << 5 | $1 }
            byte.append(contentsOf: (0..<5).map { UInt8(truncatingIfNeeded: n >> (32 - 8 * UInt64($0))) })
        }
        guard Self.controllo(byte.prefix(32)) == byte.suffix(3) else { throw Errore.battitura }
        segreto = Data(byte.prefix(32))
    }

    private static func controllo(_ segreto: Data) -> Data { Data(SHA256.hash(data: Data("bilancio-codice".utf8) + segreto).prefix(3)) }

    // MARK: Portachiavi

    private static let servizio = "bilancio.copie", nome = "codice"

    static func salvato() throws -> CodiceRecupero? { try Portachiavi.leggi(servizio, nome).map { CodiceRecupero(segreto: $0) } }
    func salva() throws { try Portachiavi.scrivi(segreto, Self.servizio, Self.nome) }

    private init(segreto: Data) { self.segreto = segreto }
}

/// La chiave che cifra i file, ricavata dal codice con HKDF-SHA256 (RFC 5869).
nonisolated struct ChiaveCopie: Sendable {
    private let chiave: SymmetricKey
    /// Dice con quale codice è stato cifrato un file, senza rivelarlo.
    let impronta: Data

    init(_ codice: CodiceRecupero) {
        func deriva(_ uso: String, _ byte: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: codice.segreto), info: Data("bilancio-copia-2 \(uso)".utf8), outputByteCount: byte)
        }
        chiave = deriva("chiave", 32)
        impronta = deriva("impronta", 8).withUnsafeBytes { Data($0) }
    }

    enum Errore: LocalizedError {
        case altroCodice, rovinato
        var errorDescription: String? {
            switch self {
            case .altroCodice: String(localized: "Questa copia è stata fatta con un altro codice di recupero.")
            case .rovinato: String(localized: "Il file è rovinato, o è stato rinominato.")
            }
        }
    }

    /// Byte in più di un file cifrato rispetto al suo contenuto.
    static let inPiù = 12 + 12 + 16
    private var testa: Data { Data("BIL2".utf8) + impronta }

    /// "BIL2" | impronta del codice (8 byte) | nonce (12) | AES-256-GCM | tag (16). Sono autenticati anche i primi 12 byte e il nome del
    /// file ("foto/….enc"): un file scambiato con un altro, o rimesso al posto di uno più nuovo, non si apre.
    func sigilla(_ chiaro: Data, nome: String) throws -> Data {
        try testa + AES.GCM.seal(chiaro, using: chiave, authenticating: testa + Data(nome.utf8)).combined!
    }

    func apri(_ file: Data, nome: String) throws -> Data {
        let file = Data(file)   // indici da zero anche se arriva una fetta
        guard file.count >= Self.inPiù, file.prefix(4) == testa.prefix(4) else { throw Errore.rovinato }
        guard file.prefix(12) == testa else { throw Errore.altroCodice }
        do { return try AES.GCM.open(AES.GCM.SealedBox(combined: file.dropFirst(12)), using: chiave, authenticating: testa + Data(nome.utf8)) }
        catch { throw Errore.rovinato }
    }
}
