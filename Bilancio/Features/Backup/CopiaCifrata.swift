import CryptoKit
import Foundation
import SwiftData

/// Copia cifrata dei dati in una cartella scelta dall'utente: iCloud Drive, un altro cloud, una chiavetta. Un formato solo per quella
/// automatica e per quelle fatte a mano, descritto in `LeggimiCopie` insieme allo script che la apre senza l'app:
///   Copie Bilancio 3F9A2C/     dall'impronta del codice: con un codice nuovo si comincia una cartella nuova, la vecchia resta apribile
///     LEGGIMI.txt, decifra.py
///     dati/bilancio-2027-01-03-091230.enc
///     foto/<impronta>.jpg.enc  ogni foto una volta sola: non cambia mai
/// iCloud può far aspettare: tutto qui si chiama fuori dal main actor.
nonisolated enum CopiaCifrata {
    enum Errore: LocalizedError {
        case cartellaSparita, nelCestino, nonRiletta, codiceMancante, nessunaCopia, inCorso, nienteDaCopiare
        var errorDescription: String? {
            switch self {
            case .cartellaSparita: String(localized: "La cartella delle copie non c'è più, o Bilancio non può più aprirla: sceglila di nuovo.")
            case .nelCestino: String(localized: "La cartella delle copie è nel Cestino: rimettila a posto o scegline un'altra.")
            case .nonRiletta: String(localized: "La copia appena scritta non si rilegge.")
            case .codiceMancante: String(localized: "Il codice di recupero non è più su questo iPhone: rimettilo.")
            case .inCorso: String(localized: "Ne sto già facendo una: riprova tra poco.")
            case .nienteDaCopiare: String(localized: "Non c'è ancora nessun movimento.")
            case .nessunaCopia: String(localized: "Qui non ci sono copie di Bilancio. Scegli la cartella «Copie Bilancio…», o quella che la contiene.")
            }
        }
    }

    // MARK: Cartella scelta

    private static let segnalibro = "copia.cartella"

    /// Da chiamare subito dopo la scelta. Il permesso vale anche per tutto ciò che la cartella conterrà.
    static func ricorda(_ scelta: URL) throws {
        try conAccesso(scelta) { UserDefaults.standard.set(try $0.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil), forKey: segnalibro) }
    }

    static func dimentica() { UserDefaults.standard.removeObject(forKey: segnalibro) }

    /// La cartella scelta la prima volta, anche se nel frattempo è stata rinominata o spostata.
    static func cartellaRicordata() throws -> URL {
        var daRifare = false
        guard let dati = UserDefaults.standard.data(forKey: segnalibro),
              let url = try? URL(resolvingBookmarkData: dati, options: [], relativeTo: nil, bookmarkDataIsStale: &daRifare) else { throw Errore.cartellaSparita }
        try conAccesso(url) { u in
            guard (try? u.checkResourceIsReachable()) == true else { throw Errore.cartellaSparita }
            // il segnalibro la segue anche nel Cestino: lì le copie sparirebbero senza dire nulla
            var relazione = FileManager.URLRelationship.other
            try? FileManager.default.getRelationship(&relazione, of: .trashDirectory, in: .allDomainsMask, toItemAt: u)
            guard relazione != .contains, !u.pathComponents.contains(".Trash") else { throw Errore.nelCestino }
        }
        if daRifare { try? ricorda(url) }
        return url
    }

    static func conAccesso<T>(_ scelta: URL, _ lavoro: (URL) throws -> T) rethrows -> T {
        let accesso = scelta.startAccessingSecurityScopedResource()
        defer { if accesso { scelta.stopAccessingSecurityScopedResource() } }
        return try lavoro(scelta)
    }

    /// "iCloud Drive › Bilancio".
    static func nome(_ scelta: URL) -> String {
        let parti = scelta.pathComponents
        guard let i = parti.firstIndex(of: "com~apple~CloudDocs") else { return scelta.lastPathComponent }
        return (["iCloud Drive"] + parti[(i + 1)...]).joined(separator: " › ")
    }

    private static let prefissoCasa = "Copie Bilancio "
    private static func nomeCasa(_ chiave: ChiaveCopie) -> String { prefissoCasa + chiave.impronta.prefix(3).map { String(format: "%02X", $0) }.joined() }

    /// La cartella di Bilancio dentro quella scelta, o la scelta stessa se è già quella.
    private static func casa(in scelta: URL, _ chiave: ChiaveCopie) -> URL {
        let nome = nomeCasa(chiave)
        return scelta.lastPathComponent == nome ? scelta : scelta.appending(path: nome, directoryHint: .isDirectory)
    }

    // MARK: Scrittura

    struct Scritta: Codable, Equatable, Sendable {
        let nome: String
        /// SHA-256 dei dati senza la data della copia: dice se dopo è cambiato qualcosa.
        let impronta: String
    }

    /// Cifra in `scelta` i dati salvati nel database e le foto che ancora non ci sono. Ogni file scritto si rilegge e si decifra: solo se
    /// torna uguale si tolgono le copie vecchie. Se i dati sono quelli di `ultima`, che c'è ancora, non scrive nulla.
    static func scrivi(_ container: ModelContainer, in scelta: URL, chiave: ChiaveCopie, ultima: Scritta? = nil, adesso: Date = Date()) throws -> Scritta {
        try conAccesso(scelta) { scelta in
            let casa = casa(in: scelta, chiave), dati = casa.appending(path: "dati", directoryHint: .isDirectory), foto = casa.appending(path: "foto", directoryHint: .isDirectory)
            for c in [dati, foto] { try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true) }
            for (nome, testo) in [("LEGGIMI.txt", LeggimiCopie.testo), ("decifra.py", LeggimiCopie.script)] {
                let file = casa.appending(path: nome)
                if (try? leggi(file)) != Data(testo.utf8) { try scrivi(Data(testo.utf8), in: file) }
            }

            func cifraERileggi(_ chiaro: Data, _ nome: String) throws {
                let file = casa.appending(path: nome)
                try scrivi(chiave.sigilla(chiaro, nome: nome), in: file)
                guard try chiave.apri(leggi(file), nome: nome) == chiaro else { throw Errore.nonRiletta }
            }
            // prima le foto, poi i dati: un file di dati non deve mai citare foto che non ci sono
            let presenti = try contenuto(foto)
            var archivio = try BackupAperto.archivio(container) { contenuto, nome in
                // una troncata si riscrive; di una che è solo su iCloud la misura può non sapersi
                if let misura = presenti[nome + ".enc"], misura == nil || misura == contenuto.count + ChiaveCopie.inPiù { return }
                try cifraERileggi(contenuto, "foto/" + nome + ".enc")
            }

            let impronta = try impronta(archivio)
            if let ultima, ultima.impronta == impronta, try contenuto(dati)[ultima.nome] != nil { return ultima }
            archivio.creatoIl = adesso
            let nuova = Scritta(nome: "bilancio-" + Backup.timbro(adesso) + ".enc", impronta: impronta)
            try cifraERileggi((BackupAperto.codifica(archivio) as NSData).compressed(using: .zlib) as Data, "dati/" + nuova.nome)
            // ponytail: le foto degli scontrini eliminati restano, cifrate; per toglierle bisognerebbe aprire tutte le copie rimaste
            for vecchia in daTogliere(Array(try contenuto(dati).keys), fino: nuova.nome) { try? elimina(dati.appending(path: vecchia)) }
            return nuova
        }
    }

    /// Le date che cambiano a ogni apertura non contano come dati nuovi.
    private static func impronta(_ a: BackupAperto.Archivio) throws -> String {
        var a = a
        a.creatoIl = .distantPast
        for i in a.snapshotPatrimonio.indices { a.snapshotPatrimonio[i].aggiornatoIl = .distantPast }
        return SHA256.hash(data: try BackupAperto.codifica(a)).map { String(format: "%02x", $0) }.joined()
    }

    private static func èCopia(_ nome: String) -> Bool { nome.wholeMatch(of: #/bilancio-\d{4}-\d{2}-\d{2}-\d{6}\.enc/#) != nil }

    /// Restano le ultime 8 copie e la prima di ogni mese per un anno. I file con altri nomi non si toccano, e quelli con una data dopo
    /// `nuova` non contano: sono di quando l'orologio era avanti, o messi lì apposta, e farebbero eliminare le copie vere.
    static func daTogliere(_ nomi: [String], fino nuova: String) -> [String] {
        let copie = nomi.filter { èCopia($0) && $0 <= nuova }.sorted()
        let prime = Dictionary(grouping: copie) { $0.dropFirst(9).prefix(7) }.sorted { $0.key < $1.key }.suffix(12).compactMap(\.value.first)
        let restano = Set(copie.suffix(8)).union(prime)
        return copie.filter { !restano.contains($0) }
    }

    // MARK: Lettura

    struct Voce: Identifiable, Hashable, Sendable {
        /// La cartella con dentro "dati" e "foto".
        let casa: URL
        let nome: String
        var id: String { casa.lastPathComponent + "/" + nome }
        var data: Date? { formatoData("yyyy-MM-dd-HHmmss").date(from: String(nome.dropFirst(9).dropLast(4))) }
        /// Fatta con questo codice, a giudicare dal nome della cartella.
        func è(di codice: CodiceRecupero) -> Bool { casa.lastPathComponent == nomeCasa(ChiaveCopie(codice)) }
    }

    /// Le copie della cartella scelta, dalla più recente: va bene sia quella di Bilancio sia quella che la contiene.
    static func elenco(in scelta: URL) throws -> [Voce] {
        let voci = try conAccesso(scelta) { scelta in
            let figlie = try contenuto(scelta).keys.filter { $0.hasPrefix(prefissoCasa) }.map { scelta.appending(path: $0, directoryHint: .isDirectory) }
            return ([scelta] + figlie).flatMap { casa in
                ((try? contenuto(casa.appending(path: "dati", directoryHint: .isDirectory))) ?? [:]).keys.filter(èCopia).map { Voce(casa: casa, nome: $0) }
            }
        }
        guard !voci.isEmpty else { throw Errore.nessunaCopia }
        return voci.sorted { $0.nome > $1.nome }
    }

    static func apribile(_ v: Voce, in scelta: URL, chiave: ChiaveCopie) -> CopiaApribile {
        let foto = v.casa.appending(path: "foto", directoryHint: .isDirectory)
        var copia = CopiaApribile(data: v.data) {
            try conAccesso(scelta) { _ in
                let nome = "dati/" + v.nome
                let compresso = try chiave.apri(leggi(v.casa.appending(path: nome)), nome: nome)
                return try BackupAperto.decodifica((compresso as NSData).decompressed(using: .zlib) as Data)
            }
        } foto: { nome in
            conAccesso(scelta) { _ in try? chiave.apri(leggi(foto.appending(path: nome + ".enc")), nome: "foto/" + nome + ".enc") }
        }
        copia.scarica = { nomi, avanti in try conAccesso(scelta) { _ in try scarica(nomi.map { foto.appending(path: $0 + ".enc") }, avanti: avanti) } }
        return copia
    }

    /// Fa arrivare i file da iCloud e dice quanti adesso non arrivano (manca la rete). Uno che nella copia non c'è è un'altra cosa: lo
    /// conta il ripristino, aspettare non servirebbe.
    private static func scarica(_ file: [URL], avanti: @Sendable (Int) -> Void) throws -> Int {
        for f in file { try? FileManager.default.startDownloadingUbiquitousItem(at: f) }   // tutti insieme, poi si aspettano uno a uno
        var mancano = 0, diFila = 0
        for (i, f) in file.enumerated() {
            try Task.checkCancellation()
            do { _ = try leggi(f); diFila = 0 }
            catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { diFila = 0 }
            catch { mancano += 1; diFila += 1 }
            if diFila == 5 { return mancano + file.count - i - 1 }   // la rete non c'è: inutile provarli tutti
            avanti(i + 1)
        }
        return mancano
    }

    // MARK: File

    /// Un file vero sta sotto i dieci mega.
    private static let misuraMassima = 100_000_000

    /// La lettura coordinata scarica da iCloud un file che non è ancora sul telefono. Nella cartella può scrivere anche altri: un file enorme
    /// col nome giusto, caricato in memoria, farebbe chiudere l'app a ogni apertura.
    private static func leggi(_ url: URL) throws -> Data {
        var errore: NSError?, esito = Result<Data, any Error>.failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &errore) { u in
            esito = Result {
                let file = try FileHandle(forReadingFrom: u)
                defer { try? file.close() }
                let dati = try file.read(upToCount: misuraMassima + 1) ?? Data()
                guard dati.count <= misuraMassima else { throw CocoaError(.fileReadTooLarge) }
                return dati
            }
        }
        if let errore { throw errore }
        return try esito.get()
    }

    /// Un file intero o niente: iCloud non deve mai vederne uno a metà.
    private static func scrivi(_ dati: Data, in url: URL) throws {
        try coordina(url, .forReplacing) { try dati.write(to: $0, options: .atomic) }
    }

    private static func elimina(_ url: URL) throws {
        try coordina(url, .forDeleting) { try FileManager.default.removeItem(at: $0) }
    }

    private static func coordina(_ url: URL, _ opzioni: NSFileCoordinator.WritingOptions, _ lavoro: (URL) throws -> Void) throws {
        var errore: NSError?, interno: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: url, options: opzioni, error: &errore) { u in do { try lavoro(u) } catch { interno = error } }
        if let e = errore ?? interno { throw e }
    }

    /// Nome → misura dei file di una cartella. Uno ancora solo su iCloud può comparire come ".nome.icloud": c'è, ma la misura non si sa.
    private static func contenuto(_ cartella: URL) throws -> [String: Int?] {
        var errore: NSError?, esito = Result<[URL], any Error>.success([])
        NSFileCoordinator().coordinate(readingItemAt: cartella, options: [], error: &errore) { u in
            esito = Result { try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.fileSizeKey]) }
        }
        if let errore { throw errore }
        return Dictionary(try esito.get().map { f in
            let n = f.lastPathComponent
            if n.hasPrefix("."), n.hasSuffix(".icloud") { return (String(n.dropFirst().dropLast(7)), nil) }
            return (n, try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        }, uniquingKeysWith: { a, _ in a })
    }
}
