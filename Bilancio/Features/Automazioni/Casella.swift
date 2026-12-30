import CryptoKit
import Foundation

/// Un pagamento com'è arrivato da un comando rapido, prima di diventare un movimento.
nonisolated struct PagamentoGrezzo: Codable, Equatable, Sendable {
    enum Fonte: String, Codable { case wallet, notifica }

    var id = UUID()
    var ricevutoIl = Date()
    var fonte: Fonte
    /// L'altra strada da cui è arrivato lo stesso pagamento.
    var anche: Fonte?
    /// Positivo per un acquisto, negativo per un rimborso.
    var importo: Double?
    var valuta: String?
    var esercente: String?
    /// La carta, come la chiama Wallet o come l'ha scritta l'utente nel comando.
    var carta: String?
    /// Titolo, sottotitolo e corpo di una notifica: si interpretano a telefono sbloccato, poi non servono più.
    var testo: String?
    /// Arrivato a telefono bloccato: allora il comando non l'ha lanciato l'utente a mano.
    var bloccato: Bool?
}

/// I pagamenti arrivano anche a telefono bloccato, quando il database non si apre: aspettano qui, uno per file, e diventano movimenti
/// appena si apre l'app. Chi scrive ha solo la chiave pubblica, quindi ciò che è già nella casella si legge solo a telefono sbloccato.
/// HPKE (RFC 9180) con X-Wing, cioè ML-KEM-768 e X25519 insieme: regge anche a chi copiasse oggi i file per aprirli con un computer
/// quantistico.
nonisolated enum Casella {
    typealias Privata = XWingMLKEM768X25519.PrivateKey
    typealias Pubblica = XWingMLKEM768X25519.PublicKey

    enum Errore: Error {
        /// Nella cartella non c'è la chiave pubblica: la mette l'app la prima volta che si apre.
        case senzaChiave
        case rovinata
    }

    /// Fuori da Application Support: lì `Persistenza.proteggi` rende tutto illeggibile a telefono bloccato, e serve la chiave pubblica.
    static var cartella: URL { .libraryDirectory.appending(path: "Casella", directoryHint: .isDirectory) }
    private static func filePubblica(_ cartella: URL) -> URL { cartella.appending(path: "pubblica") }

    // MARK: Buste

    private static let suite = HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256
    private static let info = Data("bilancio.casella.v1".utf8), versione: UInt8 = 1, incapsulata = 1120

    /// Versione (1 byte), chiave incapsulata (1120), testo cifrato. `id` è legato alla busta: scambiando i nomi dei file non si aprono più.
    static func sigilla(_ chiaro: Data, id: String, per pubblica: Pubblica) throws -> Data {
        var mittente = try HPKE.Sender(recipientKey: pubblica, ciphersuite: suite, info: info)
        let cifrato = try mittente.seal(chiaro, authenticating: Data(id.utf8))
        return Data([versione]) + mittente.encapsulatedKey + cifrato
    }

    static func apri(_ busta: Data, id: String, con privata: Privata) throws -> Data {
        let b = Data(busta)   // indici da zero anche se arriva una fetta
        guard b.first == versione, b.count >= 1 + incapsulata + 16 else { throw Errore.rovinata }
        var destinatario = try HPKE.Recipient(privateKey: privata, ciphersuite: suite, info: info, encapsulatedKey: b[1..<(1 + incapsulata)])
        return try destinatario.open(b[(1 + incapsulata)...], authenticating: Data(id.utf8))
    }

    /// Anche a telefono bloccato, dal primo sblocco dopo l'accensione. Un file per pagamento, mai riaperto: da bloccato questi file si
    /// possono creare ma non rileggere.
    static func deposita(_ p: PagamentoGrezzo, in cartella: URL = cartella) throws {
        guard let d = try? Data(contentsOf: filePubblica(cartella)), let pubblica = try? Pubblica(rawRepresentation: d) else { throw Errore.senzaChiave }
        let nome = p.id.uuidString
        try sigilla(JSONEncoder().encode(p), id: nome, per: pubblica).write(to: cartella.appending(path: nome), options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
    }

    /// Le buste, dalla più vecchia. `pagamento` nil: è rovinata, o chiusa per una chiave che non c'è più, e non si aprirà mai.
    static func buste(in cartella: URL = cartella, con privata: Privata) -> [(file: URL, pagamento: PagamentoGrezzo?)] {
        ((try? FileManager.default.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? []).compactMap { f -> (file: URL, pagamento: PagamentoGrezzo?)? in
            let id = f.lastPathComponent
            guard UUID(uuidString: id) != nil, let b = try? Data(contentsOf: f) else { return nil }   // non si legge adesso: il telefono si sta bloccando
            return (f, (try? apri(b, id: id, con: privata)).flatMap { try? JSONDecoder().decode(PagamentoGrezzo.self, from: $0) })
        }
        .sorted { ($0.pagamento?.ricevutoIl ?? .distantPast) < ($1.pagamento?.ricevutoIl ?? .distantPast) }
    }

    // MARK: Chiavi

    private static let servizio = "bilancio.casella", nome = "privata"

    /// Ad app aperta. La privata sta nel Portachiavi e si crea una volta sola; la pubblica si riscrive se manca. A telefono bloccato lancia
    /// l'errore del Portachiavi: non vuol dire che la chiave non c'è, e rifarla renderebbe illeggibili le buste già arrivate.
    static func chiave() throws -> Privata {
        let k: Privata
        if let d = try Portachiavi.leggi(servizio, nome), let sua = try? Privata(integrityCheckedRepresentation: d) { k = sua } else {
            k = try Privata()
            try Portachiavi.scrivi(k.integrityCheckedRepresentation, servizio, nome)
        }
        try? scrivi(k.publicKey, in: cartella)   // se il disco è pieno le buste già arrivate si leggono lo stesso
        return k
    }

    static func scrivi(_ pubblica: Pubblica, in cartella: URL) throws {
        let file = filePubblica(cartella)
        guard (try? Data(contentsOf: file)) != pubblica.rawRepresentation else { return }
        var casella = cartella, valori = URLResourceValues()
        try FileManager.default.createDirectory(at: casella, withIntermediateDirectories: true)
        // su un altro iPhone la chiave privata non c'è: la casella non deve finire in un backup
        valori.isExcludedFromBackup = true
        try? casella.setResourceValues(valori)
        try pubblica.rawRepresentation.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
