import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Copie sul telefono, ripristino, CSV.
/// Una copia locale è una cartella in Documents/Backup/ con bilancio.json e le foto (`BackupAperto`). È in chiaro, quindi non esce
/// dall'app: non compare nell'app File (vedi Bilancio-Info.plist) e si apre solo da qui, dietro Face ID. Fuori dall'iPhone vanno
/// solo le copie cifrate (`CopiaCifrata`).
/// Il ripristino costruisce un database nuovo in Application Support/RipristinoInSospeso/, che `Persistenza.apri` mette al posto di
/// quello attuale alla prossima apertura.
enum Backup {
    private nonisolated static var supporto: URL { .applicationSupportDirectory }
    private nonisolated static var inSospeso: URL { supporto.appending(path: "RipristinoInSospeso", directoryHint: .isDirectory) }
    private nonisolated static var inPreparazione: URL { supporto.appending(path: "RipristinoInPreparazione", directoryHint: .isDirectory) }
    nonisolated static var cartellaBackup: URL { .documentsDirectory.appending(path: "Backup", directoryHint: .isDirectory) }
    private nonisolated static let prefisso = "Bilancio-", prefissoInCorso = ".in-corso-", prefissoPrima = "Bilancio-prima-del-ripristino-", suffissoPrima = "-prima"

    /// "2026-11-14-103005": ordinabile come testo.
    nonisolated static func timbro(_ data: Date) -> String { formatoData("yyyy-MM-dd-HHmmss").string(from: data) }

    private nonisolated static func contenuto(di cartella: URL, prefisso: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefisso) }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: Copie sul telefono

    /// Scrive una copia dei dati salvati nel database (salvare il contesto prima). O è completa o non c'è: si scrive in una cartella
    /// provvisoria, che `elenco` non mostra, e la si rinomina solo alla fine. Un errore di lettura la fa fallire: una copia con dei
    /// buchi non deve mai prendere il posto di una buona. Mai due insieme: chi arriva secondo aspetta.
    /// `primaDiCambiare`: i dati di adesso, prima di un ripristino o di «Ricomincia da zero». Queste si contano a parte: chi prova le copie
    /// una dopo l'altra non deve perdere quelle settimanali.
    @discardableResult
    nonisolated static func crea(da container: ModelContainer, primaDiCambiare: Bool = false) throws -> URL {
        unaAllaVolta.lock(); defer { unaAllaVolta.unlock() }
        let fm = FileManager.default
        try fm.createDirectory(at: cartellaBackup, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        for avanzo in contenuto(di: cartellaBackup, prefisso: prefissoInCorso) { try? fm.removeItem(at: avanzo) }
        let nome = prefisso + timbro(Date()) + (primaDiCambiare ? suffissoPrima : "")
        let provvisoria = cartellaBackup.appending(path: prefissoInCorso + nome, directoryHint: .isDirectory)
        let foto = provvisoria.appending(path: BackupAperto.cartellaFoto, directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: foto, withIntermediateDirectories: true)
            let precedente = elenco().first?.appending(path: BackupAperto.cartellaFoto)
            let archivio = try BackupAperto.archivio(container) { dati, nome in
                // la foto c'è già nella copia di prima: così APFS non ne duplica lo spazio
                if let gia = precedente?.appending(path: nome), (try? fm.copyItem(at: gia, to: foto.appending(path: nome))) != nil { return }
                try dati.write(to: foto.appending(path: nome))
            }
            try BackupAperto.codifica(archivio).write(to: provvisoria.appending(path: BackupAperto.fileDati))
            try fm.moveItem(at: provvisoria, to: cartellaBackup.appending(path: nome, directoryHint: .isDirectory))
        } catch {
            try? fm.removeItem(at: provvisoria)
            throw error
        }
        Persistenza.proteggi(cartellaBackup)
        // Restano le ultime 4 di ogni settimana e le ultime 8 fatte prima di cambiare i dati. Si sfoltiscono solo con quella settimanale: un
        // ripristino può star leggendo le foto proprio della più vecchia. Quelle con una data che deve ancora venire (l'orologio era avanti)
        // non contano, altrimenti si eliminerebbe la copia appena fatta
        for (prima, quante) in primaDiCambiare ? [] : [(false, 4), (true, 8)] {
            for vecchia in elenco().filter({ èPrimaDiCambiare($0) == prima && $0.lastPathComponent <= nome }).dropFirst(quante) { try? fm.removeItem(at: vecchia) }
        }
        return cartellaBackup.appending(path: nome, directoryHint: .isDirectory)
    }

    private nonisolated static let unaAllaVolta = NSLock()

    nonisolated static func èPrimaDiCambiare(_ copia: URL) -> Bool { copia.lastPathComponent.hasSuffix(suffissoPrima) }

    /// Copie sul telefono, dalla più recente.
    nonisolated static func elenco() -> [URL] {
        contenuto(di: cartellaBackup, prefisso: prefisso).filter { FileManager.default.fileExists(atPath: $0.appending(path: BackupAperto.fileDati).path) }
    }

    /// Quando è stata fatta, dal nome.
    nonisolated static func data(_ copia: URL) -> Date? {
        let testo = copia.lastPathComponent.dropFirst(prefisso.count).dropLast(èPrimaDiCambiare(copia) ? suffissoPrima.count : 0)
        return formatoData("yyyy-MM-dd-HHmmss").date(from: String(testo)) ?? formatoData("yyyy-MM-dd-HHmm").date(from: String(testo))
    }

    /// Una a settimana, da sola (vedi `Avvio`).
    static func automaticaSeServe(da container: ModelContainer) async {
        let ultima = elenco().filter { !èPrimaDiCambiare($0) }.compactMap(data).first { $0 <= Date() }
        if let ultima, Date().timeIntervalSince(ultima) < 7 * 86_400 { return }
        do {
            try container.mainContext.save()   // la copia legge ciò che è salvato: se non si riesce resterebbe indietro senza dirlo
            guard try BackupAperto.haDati(container.mainContext) else { return }
            let lavoro = Task.detached(priority: .utility) { _ = try crea(da: container) }
            try await withTaskCancellationHandler { try await lavoro.value } onCancel: { lavoro.cancel() }
            errore = nil
        } catch where CopiaAutomatica.interrotta {
            // telefono bloccato o tempo finito: non è un guasto, si riprende alla prossima apertura
        } catch {
            errore = error.localizedDescription
        }
    }

    /// Perché l'ultima copia automatica sul telefono non è riuscita (nil = tutto bene). È il primo segno di un database rovinato.
    private(set) static var errore: String? {
        get { UserDefaults.standard.string(forKey: "backup.erroreAutomatico") }
        set { UserDefaults.standard.set(newValue, forKey: "backup.erroreAutomatico") }
    }

    // MARK: Ripristino

    /// Costruisce il database con i dati di una copia: alla prossima apertura prende il posto di quello attuale. Lento con tante foto:
    /// fuori dal main actor. `foto(nome)` dà nil se manca o è rovinata: quello scontrino resta senza.
    nonisolated static func prepara(_ archivio: BackupAperto.Archivio, foto: (String) throws -> Data?) throws {
        let fm = FileManager.default
        // in una cartella a parte, rinominata alla fine: se l'app viene chiusa a metà non resta un database incompleto pronto a
        // prendere il posto di quello vero
        try? fm.removeItem(at: inPreparazione)
        defer { try? fm.removeItem(at: inPreparazione) }
        func costruisci() throws {   // il database si chiude uscendo da qui, prima di spostare la cartella
            let ctx = ModelContext(try Persistenza.apri(inPreparazione))
            try BackupAperto.ricostruisci(archivio, in: ctx, foto: foto)
        }
        try costruisci()
        // vanno insieme ai dati: finché il ripristino non si applica, o se ci si rinuncia, restano quelli di adesso
        try Sincronizzazione.salvaEliminati(Set(archivio.idEliminati ?? []), in: inPreparazione)
        if fm.fileExists(atPath: inSospeso.path) { try fm.removeItem(at: inSospeso) }
        try fm.moveItem(at: inPreparazione, to: inSospeso)
    }

    nonisolated static var ripristinoInSospeso: Bool { FileManager.default.fileExists(atPath: inSospeso.path) }

    /// Una volta per processo, prima di aprire: se iOS ha chiuso l'app mentre preparava un ripristino resta un database a metà.
    static func togliAvanzi() { try? FileManager.default.removeItem(at: inPreparazione) }

    /// I dati attuali restano dove sono. Se l'app si è chiusa a metà dello scambio erano già stati messi da parte: tornano al loro posto.
    static func rinunciaAlRipristino() {
        let fm = FileManager.default
        try? fm.removeItem(at: inSospeso)
        if !fm.fileExists(atPath: Persistenza.cartella.path), let prima = contenuto(di: supporto, prefisso: prefissoPrima).first { try? fm.moveItem(at: prima, to: Persistenza.cartella) }
    }

    /// Chiamata da `Persistenza.apri` prima di aprire il database: mette quello ripristinato al posto dell'attuale, che resta accanto
    /// come "Bilancio-prima-del-ripristino-…". Se non riesce rimette tutto com'era e lancia l'errore.
    static func applicaRipristinoInSospeso() throws {
        let fm = FileManager.default, attuale = Persistenza.cartella
        guard ripristinoInSospeso else { return }
        guard fm.fileExists(atPath: inSospeso.appending(path: "Bilancio.store").path) else { return rinunciaAlRipristino() }
        let prima = supporto.appending(path: prefissoPrima + timbro(Date()), directoryHint: .isDirectory)
        let cera = fm.fileExists(atPath: attuale.path)
        if cera { try fm.moveItem(at: attuale, to: prima) }
        do { try fm.moveItem(at: inSospeso, to: attuale) } catch {
            if cera { try? fm.moveItem(at: prima, to: attuale) }
            throw error
        }
        for vecchia in contenuto(di: supporto, prefisso: prefissoPrima).dropFirst(2) { try? fm.removeItem(at: vecchia) }
    }

    /// Perché un ripristino non è riuscito. Col telefono pieno SwiftData dice solo "errore 1".
    static func spiega(_ e: Error) -> String {
        let liberi = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return liberi.map { $0 < 1_000_000_000 } == true ? String(localized: "Sull'iPhone è rimasto poco spazio: liberane un po' e riprova.") : e.localizedDescription
    }

    // MARK: CSV

    /// Tutti i movimenti in CSV per Excel: separatore `;`, decimali con la virgola, UTF-8 con BOM.
    static func csvMovimenti(in context: ModelContext) throws -> String {
        let movimenti = try context.fetch(FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)]))
        var righe = [String(localized: "Data;Tipo;Titolo;Categoria;Conto;Importo;Stato;Origine;Nota;Descrizione originale", comment: "Intestazione CSV: tenere i 10 campi separati da punto e virgola")]
        for m in movimenti {
            let campi = [
                m.data.breve, m.tipo.etichetta, testoCSV(m.titolo), testoCSV(m.categoria?.nome ?? ""), testoCSV(m.conto?.nome ?? ""),
                m.importo.formatted(.number.precision(.fractionLength(2)).grouping(.never)),
                m.daConfermare ? String(localized: "Da confermare") : String(localized: "Confermato"), m.origine.etichetta, testoCSV(m.nota), testoCSV(m.descrizioneOriginale),
            ]
            righe.append(campi.map(campoCSV).joined(separator: ";"))
        }
        return "\u{FEFF}" + righe.joined(separator: "\r\n") + "\r\n"
    }

    /// Un testo che comincia così per Excel e Fogli Google è una formula ("=HYPERLINK(…)" in una causale), un numero o un errore, anche con
    /// davanti uno spazio o un carattere che non si vede. Gli a capo diventano spazi: una riga nuova potrebbe cominciare allo stesso modo.
    nonisolated static func testoCSV(_ s: String) -> String {
        let s = s.split(whereSeparator: \.isNewline).joined(separator: " ")   // "\r\n" in Swift è un carattere solo: cercare "\n" non lo trova
        guard let primo = s.unicodeScalars.first(where: { !CharacterSet.controlCharacters.contains($0) && !$0.properties.isWhitespace }), "=+-@".unicodeScalars.contains(primo) else { return s }
        return "'" + s
    }

    nonisolated static func campoCSV(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
}

/// Una copia da cui ripartire. Le funzioni leggono file, anche da iCloud: si chiamano fuori dal main actor.
nonisolated struct CopiaApribile: Sendable {
    let data: Date?
    let archivio: @Sendable () throws -> BackupAperto.Archivio
    /// nil se nella copia la foto non c'è o è rovinata.
    let foto: @Sendable (String) -> Data?
    /// Fa arrivare le foto da iCloud, dicendo man mano a quante è, e restituisce quante adesso non arrivano. nil = sono già qui.
    var scarica: (@Sendable ([String], @escaping @Sendable (Int) -> Void) throws -> Int)?

    /// Copia sul telefono.
    static func locale(_ cartella: URL) -> CopiaApribile {
        CopiaApribile(data: Backup.data(cartella)) {
            try BackupAperto.decodifica(Data(contentsOf: cartella.appending(path: BackupAperto.fileDati)))
        } foto: {
            try? Data(contentsOf: cartella.appending(path: BackupAperto.cartellaFoto).appending(path: $0))
        }
    }
}

/// Il CSV per `fileExporter`.
struct DocumentoCSV: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    let dati: Data

    init(dati: Data) { self.dati = dati }
    init(configuration: ReadConfiguration) throws { dati = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: dati) }
}
