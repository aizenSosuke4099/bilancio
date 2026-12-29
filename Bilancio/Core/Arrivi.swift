import Foundation
import Security

/// I file mandati a Bilancio dal foglio di condivisione (cartella `Condividi/`). L'estensione e l'app non hanno file in comune, perché con l'Apple ID gratuito
/// un gruppo di app non si crea da riga di comando: il file passa dal Portachiavi, a pezzi, in un gruppo che contiene solo questo. L'estensione non vede le
/// chiavi dell'app, e ciò che lascia si legge solo a telefono sbloccato e non finisce in nessun backup. Resta lì finché l'app non lo apre, importato o no.
nonisolated enum Arrivi {
    static let servizio = "bilancio.arrivi"
    /// Dove si ricompone un file per aprirlo.
    private static var cartella: URL { FileManager.default.temporaryDirectory.appending(path: "Arrivi") }

    /// Un pezzo si chiama "<millisecondi>-<caso>|<numero>|<quanti>|<nome del file>": i primi arrivati hanno il numero più basso.
    private struct Pezzo {
        let conto: String, id: String, numero: Int, quanti: Int, nome: String
        init?(_ conto: String) {
            let c = conto.split(separator: "|", maxSplits: 3).map(String.init)
            guard c.count == 4, let numero = Int(c[1]), let quanti = Int(c[2]), quanti > 0, !c[0].contains("/"), !c[0].hasPrefix(".") else { return nil }
            (self.conto, id, self.numero, self.quanti) = (conto, c[0], numero, quanti)
            // il nome l'ha scelto un'altra app: non deve portare fuori dalla cartella
            let pulito = c[3].replacing("/", with: "-")
            nome = pulito.hasPrefix(".") ? "file" + pulito : pulito
        }
        var arrivato: Date { Date(timeIntervalSince1970: (Double(id.prefix { $0 != "-" }) ?? 0) / 1_000) }
    }

    /// Il primo arrivato e completo. Quelli di più di un mese fa nessuno li ha voluti, e uno a metà dopo un'ora non arriva più: si tolgono.
    static func prossimo(oggi: Date = Date()) -> URL? {
        // se non si riesce a togliere ciò che è di prima non si apre niente: si riprova la prossima volta
        guard (try? dimenticaDiPrima()) != nil, let conti = try? conti() else { return nil }
        for (id, pezzi) in Dictionary(grouping: conti.compactMap(Pezzo.init), by: \.id).sorted(by: { $0.key < $1.key }) {
            let eta = oggi.timeIntervalSince(pezzi[0].arrivato), interi = Set(pezzi.map(\.numero)) == Set(0..<pezzi[0].quanti)
            guard interi, eta < 30 * 86_400 else { if eta > 3_600 { pezzi.forEach { try? togli($0.conto) } }; continue }
            let dati = pezzi.sorted { $0.numero < $1.numero }.compactMap { leggi($0.conto) }
            guard dati.count == pezzi.count else { continue }   // il telefono si è appena bloccato: resta lì
            let file = cartella.appending(path: id).appending(path: pezzi[0].nome)
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(dati.joined()).write(to: file, options: [.atomic, .completeFileProtection])
                return file
            } catch { continue }
        }
        return nil
    }

    /// Solo ciò che ha ricomposto `prossimo`.
    static func elimina(_ file: URL) {
        let sua = file.deletingLastPathComponent(), id = sua.lastPathComponent
        guard sua.deletingLastPathComponent().standardizedFileURL.path == cartella.standardizedFileURL.path else { return }
        for c in (try? conti()) ?? [] where Pezzo(c)?.id == id { try? togli(c) }
        try? FileManager.default.removeItem(at: sua)
    }

    /// Il Portachiavi resta anche togliendo l'app: la prima volta che si apre una nuova installazione, i file condivisi prima che nascesse si eliminano.
    private static func dimenticaDiPrima() throws {
        guard !UserDefaults.standard.bool(forKey: chiaveInstallata), let nata = nascita ?? (try? URL.libraryDirectory.resourceValues(forKeys: [.creationDateKey]))?.creationDate else { return }
        for p in try conti().compactMap(Pezzo.init) where p.arrivato < nata { try togli(p.conto) }
        UserDefaults.standard.set(true, forKey: chiaveInstallata)
    }
    private static let chiaveInstallata = "arrivi.installata"
    /// Per le prove.
    nonisolated(unsafe) private static var nascita: Date?

    /// Ripartendo da zero: tutti insieme, senza passare da un elenco che potrebbe non arrivare.
    static func svuota() throws {
        #if DEBUG
        if finto != nil { finto = [:] }
        #endif
        #if os(iOS)
        let stato = SecItemDelete(richiesta([:]))
        guard stato == errSecSuccess || stato == errSecItemNotFound else { throw Portachiavi.Errore(stato: stato) }
        #endif
        if FileManager.default.fileExists(atPath: cartella.path) { try FileManager.default.removeItem(at: cartella) }
    }

    // MARK: Portachiavi

    #if DEBUG
    /// Per le prove sul Mac.
    nonisolated(unsafe) static var finto: [String: Data]?
    #endif

    private static func richiesta(_ altro: [CFString: Any]) -> CFDictionary { altro.merging([kSecClass: kSecClassGenericPassword, kSecAttrService: servizio]) { $1 } as CFDictionary }

    private static func conti() throws -> [String] {
        #if DEBUG
        if let finto { return Array(finto.keys) }
        #endif
        var trovati: CFTypeRef?
        let stato = SecItemCopyMatching(richiesta([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]), &trovati)
        guard stato == errSecSuccess || stato == errSecItemNotFound else { throw Portachiavi.Errore(stato: stato) }
        return (trovati as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrAccount] as? String }
    }

    private static func leggi(_ conto: String) -> Data? {
        #if DEBUG
        if let finto { return finto[conto] }
        #endif
        var dati: CFTypeRef?
        SecItemCopyMatching(richiesta([kSecAttrAccount: conto, kSecReturnData: true]), &dati)
        return dati as? Data
    }

    private static func togli(_ conto: String) throws {
        #if DEBUG
        if finto != nil { finto![conto] = nil; return }
        #endif
        let stato = SecItemDelete(richiesta([kSecAttrAccount: conto]))
        guard stato == errSecSuccess || stato == errSecItemNotFound else { throw Portachiavi.Errore(stato: stato) }
    }

    #if DEBUG
    static func autoverifica() throws {
        let ora = Date(), fm = FileManager.default
        func id(_ giorniFa: Double, _ caso: String) -> String { String(format: "%.0f-", ora.addingTimeInterval(-giorniFa * 86_400).timeIntervalSince1970 * 1_000) + caso }
        let vecchio = id(40, "A"), primo = id(2, "B"), secondo = id(1, "C"), aMeta = id(0.5, "D"), inCorso = id(0, "E")
        finto = ["\(vecchio)|0|1|vecchio.pdf": Data("x".utf8), "\(primo)|1|2|estratto|di maggio.pdf": Data("due".utf8), "\(primo)|0|2|estratto|di maggio.pdf": Data("uno".utf8),
                 "\(secondo)|0|1|../../fuori.csv": Data("csv".utf8), "\(aMeta)|0|3|meta.pdf": Data("x".utf8), "\(inCorso)|0|2|adesso.pdf": Data("x".utf8), "senza forma": Data()]
        UserDefaults.standard.set(true, forKey: chiaveInstallata)
        defer { try? svuota(); finto = nil; nascita = nil; UserDefaults.standard.removeObject(forKey: chiaveInstallata) }
        let a = prossimo(oggi: ora)
        precondition(a?.lastPathComponent == "estratto|di maggio.pdf" && (try? String(contentsOf: a!, encoding: .utf8)) == "unodue" && finto!.keys.allSatisfy { !$0.contains("vecchio.pdf") }, "\(String(describing: a))")
        elimina(fm.temporaryDirectory.appending(path: "altrove/\(primo)/x.pdf"))   // non è suo: non tocca niente
        precondition(prossimo(oggi: ora) == a)
        elimina(a!)
        let b = prossimo(oggi: ora)
        precondition(b?.lastPathComponent == "file..-..-fuori.csv" && b!.deletingLastPathComponent().lastPathComponent == secondo && !fm.fileExists(atPath: a!.path), "\(String(describing: b))")
        elimina(b!)
        precondition(prossimo(oggi: ora) == nil && finto!.keys.contains { $0.contains("adesso.pdf") } && !finto!.keys.contains { $0.contains("meta.pdf") }, "\(finto!.keys)")
        try svuota()
        precondition(finto!.isEmpty)
        // l'app tolta e rimessa ieri: un file di due giorni fa era dell'installazione di prima, quello di oggi no
        finto = ["\(id(2, "F"))|0|1|prima.pdf": Data("x".utf8), "\(id(0.2, "G"))|0|1|dopo.pdf": Data("x".utf8)]
        nascita = ora.addingTimeInterval(-86_400)
        UserDefaults.standard.removeObject(forKey: chiaveInstallata)
        precondition(prossimo(oggi: ora)?.lastPathComponent == "dopo.pdf" && finto!.count == 1)
        print("Arrivi.autoverifica OK")
    }
    #endif
}
