import SwiftUI
import SwiftData

extension URLSession {
    /// L'unica sessione di rete dell'app (mai `.shared`). Niente cache né cookie: su disco resterebbero leggibili anche a telefono
    /// bloccato, e in rete farebbero riconoscere il telefono. Solo TLS 1.3: lo scambio di chiavi che regge anche ai computer
    /// quantistici (X25519MLKEM768) lo aggiunge iOS da solo dove il server lo accetta, come Enable Banking.
    nonisolated static let senzaTracce: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.tlsMinimumSupportedProtocolVersion = .TLSv13
        c.httpCookieStorage = nil
        c.urlCache = nil
        #if DEBUG
        if let serverFinto { c.protocolClasses = [serverFinto] }
        #endif
        return URLSession(configuration: c)
    }()

    #if DEBUG
    /// Per le prove sul Mac (strumenti/ProvaVita.swift): risponde al posto di ogni server. Va scelto prima della prima richiesta.
    nonisolated(unsafe) static var serverFinto: AnyClass?
    #endif
}

/// Database locale. La cartella `cartella` è ciò che un ripristino sostituisce.
enum Persistenza {
    nonisolated static let schema = Schema([
        Conto.self, Movimento.self, Categoria.self,
        Scontrino.self, RigaScontrino.self, Prodotto.self, RegolaAppresa.self,
        Ricorrenza.self,
        Strumento.self, Operazione.self, Valutazione.self, PianoPAC.self, AllocazionePAC.self,
        SnapshotPatrimonio.self, ConnessioneBanca.self, ProfiloImport.self,
        Obiettivo.self, Dichiarazione.self, Importazione.self,
    ])

    /// Campi tolti dai modelli DI PROPOSITO ("Movimento.vecchioCampo"): chi ne toglie uno lo scrive qui, altrimenti l'app si
    /// rifiuta di aprire i dati che ce l'hanno (vedi `apri(_:schema:)`).
    nonisolated static let campiTolti: Set<String> = []

    nonisolated static var cartella: URL { .applicationSupportDirectory.appending(path: "Bilancio", directoryHint: .isDirectory) }

    enum Errore: LocalizedError {
        /// I file si leggono solo a telefono sbloccato: non è un guasto, si aspetta.
        case telefonoBloccato
        /// L'app installata non conosce tutti i campi salvati: aprendo i dati li cancellerebbe.
        case appVecchia([String])

        var errorDescription: String? {
            switch self {
            case .telefonoBloccato: String(localized: "L'iPhone è bloccato: i dati si leggono solo da sbloccato.")
            case .appVecchia: String(localized: "Questa versione di Bilancio è più vecchia dei tuoi dati: aprendoli ne perderesti una parte.")
            }
        }
    }

    // MARK: Apertura

    /// Aperto una volta sola per processo. nil finché il telefono è bloccato o se il database non si apre.
    private(set) static var container: ModelContainer?

    /// Database e foto si leggono solo a telefono sbloccato. Una variabile perché sul Mac le prove possano fingere il blocco.
    static var leggibile: () -> Bool = {
        #if os(iOS)   // strumenti/verifica.sh compila questo file anche sul Mac
        UIApplication.shared.isProtectedDataAvailable
        #else
        true
        #endif
    }

    /// Apre il database. Se non riesce lancia l'errore e non lascia nulla a metà: ogni nuovo tentativo rifà tutta la sequenza,
    /// compreso un ripristino in sospeso.
    @discardableResult
    static func apri() throws -> ModelContainer {
        // anche se è già aperto: iOS può svegliare in sottofondo l'app sospesa mentre il telefono è bloccato. Ciò che non si legge
        // sembrerebbe mancare e verrebbe rifatto, e una foto che non si apre chiude l'app
        guard leggibile() else { throw Errore.telefonoBloccato }
        if let container { return container }
        #if os(iOS) && !targetEnvironment(macCatalyst)   // sul Mac la cartella dei temporanei è di tutti i programmi
        if !pulito { pulisci(temporanei: FileManager.default.temporaryDirectory, ricevuti: ricevuti); Backup.togliAvanzi(); pulito = true }
        #endif
        try Azzeramento.applicaSeRichiesto()
        try Backup.applicaRipristinoInSospeso()
        eraProtetto = illeggibile(cartella)
        let nuovo = try apri(cartella)
        container = nuovo
        return nuovo
    }

    /// Apre o crea il database di `cartella`. Se lo schema dell'app ha meno campi di quello del file, SwiftData cancella quelli in più
    /// senza dire nulla: per questo accanto al database c'è `schema.json`, l'elenco dei campi che conosceva l'ultima app che l'ha
    /// aperto. Se ne manca uno non si apre; se l'elenco è solo diverso, prima si copia la cartella.
    nonisolated static func apri(_ cartella: URL, schema: Schema = schema, campiTolti: Set<String> = campiTolti) throws -> ModelContainer {
        let fm = FileManager.default
        try fm.createDirectory(at: cartella, withIntermediateDirectories: true)
        let store = cartella.appending(path: "Bilancio.store"), elenco = cartella.appending(path: "schema.json")
        let nostri = campi(schema), suoi = (try? Data(contentsOf: elenco)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        if fm.fileExists(atPath: store.path) {
            let persi = (suoi ?? [:]).keys.filter { nostri[$0] == nil && !campiTolti.contains($0) }
            guard persi.isEmpty else { throw Errore.appVecchia(persi.sorted()) }
            if suoi != nostri { try copiaPrimaDiCambiare(cartella, ultimaApertura: elenco) }
        }
        let c = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: store))
        if suoi != nostri { try JSONEncoder().encode(nostri).write(to: elenco, options: .atomic) }
        else { try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: elenco.path) }   // la sua data è quella dell'ultima apertura riuscita
        return c
    }

    /// "Movimento.importo" → "Double". Di un campo rinominato vale anche il nome di prima: SwiftData porta i dati nel nuovo.
    nonisolated static func campi(_ schema: Schema) -> [String: String] {
        var c: [String: String] = [:]
        for e in schema.entities {
            for p in e.storedProperties { c["\(e.name).\(p.name)"] = "\(p.valueType)" }
            for a in e.attributes where !a.originalName.isEmpty { c["\(e.name).\(a.originalName)"] = "\(a.valueType)" }
        }
        return c
    }

    nonisolated static let prefissoPrimaDiCambiare = "Bilancio-prima-dell-aggiornamento-"

    /// Copia istantanea della cartella (APFS non duplica i dati finché non cambiano). Restano le ultime due. Se dopo l'ultima
    /// apertura riuscita una copia c'è già, è un nuovo tentativo sugli stessi dati: rifarla farebbe sparire quella buona.
    private nonisolated static func copiaPrimaDiCambiare(_ cartella: URL, ultimaApertura elenco: URL) throws {
        let fm = FileManager.default, casa = cartella.deletingLastPathComponent()
        func copie() -> [URL] {
            ((try? fm.contentsOfDirectory(at: casa, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix(prefissoPrimaDiCambiare) }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
        let formato = formatoData("yyyy-MM-dd-HHmmss")
        let ultima = ((try? fm.attributesOfItem(atPath: elenco.path)[.modificationDate] as? Date) ?? .distantPast).addingTimeInterval(-1)   // i nomi hanno i secondi interi
        if let gia = copie().first.flatMap({ formato.date(from: String($0.lastPathComponent.dropFirst(prefissoPrimaDiCambiare.count))) }), gia >= ultima { return }
        try fm.copyItem(at: cartella, to: casa.appending(path: prefissoPrimaDiCambiare + formato.string(from: Date()), directoryHint: .isDirectory))
        for vecchia in copie().dropFirst(2) { try? fm.removeItem(at: vecchia) }
    }

    private static var pulito = false
    /// Dove iOS mette i documenti mandati da Mail e altre app.
    private nonisolated static var ricevuti: URL { .documentsDirectory.appending(path: "Inbox") }

    /// Una volta per processo, prima di aprire: ciò che è rimasto da un'altra esecuzione. Un CSV annullato e gli estratti aperti con
    /// "Apri con Bilancio" sono dati in chiaro che nessuno cancellerebbe più. I documenti ricevuti da meno di un giorno restano: può
    /// essere quello che ha appena aperto l'app, e si legge dopo.
    nonisolated static func pulisci(temporanei: URL, ricevuti: URL, adesso: Date = Date()) {
        let fm = FileManager.default
        func file(_ cartella: URL) -> [URL] { (try? fm.contentsOfDirectory(at: cartella, includingPropertiesForKeys: [.addedToDirectoryDateKey])) ?? [] }
        let (arrivi, avanzi) = (file(temporanei).filter { $0.lastPathComponent.hasSuffix("-Inbox") }, file(temporanei).filter { !$0.lastPathComponent.hasSuffix("-Inbox") })
        for f in avanzi { try? fm.removeItem(at: f) }
        for f in file(ricevuti) + arrivi.flatMap(file) {
            let arrivato = (try? f.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate) ?? .distantPast
            if adesso.timeIntervalSince(arrivato) > 86_400 { try? fm.removeItem(at: f) }
        }
    }

    // MARK: Protezione dei file

    /// Com'erano i file prima di aprirli, cioè come li troverebbe chi ha in mano il telefono bloccato: la prova, su quello vero, che
    /// `proteggi` funziona. nil finché non c'è un database.
    private(set) static var eraProtetto: Bool?

    private static func illeggibile(_ cartella: URL) -> Bool? {
        let classi = ["Bilancio.store", "Bilancio.store-wal"].compactMap { try? FileManager.default.attributesOfItem(atPath: cartella.appending(path: $0).path)[.protectionKey] as? FileProtectionType }
        return classi.isEmpty ? nil : classi.allSatisfy { $0 == .complete }
    }

    /// File illeggibili a telefono bloccato, anche con strumenti forensi: cifrati con una chiave legata al codice dell'iPhone.
    /// Core Data, aprendo il database, rimette una protezione più debole (leggibile dopo il primo sblocco) e la dà anche alle foto
    /// nuove: per questo si riapplica ogni volta che l'app va in background, cioè anche quando si blocca il telefono, e alla fine
    /// dei lavori di `Avvio`. Mai prima di aprire: verrebbe annullata subito, e due cambi ravvicinati fanno fallire l'apertura.
    /// Oltre ai dati si proteggono i temporanei, dove resta il CSV di un'esportazione annullata, e i documenti ricevuti: sono in chiaro e
    /// `pulisci` li toglie solo alla prossima apertura da zero. Ciò che nasce dopo in quelle cartelle prende la loro protezione.
    nonisolated static func proteggi(_ cartella: URL? = nil) {
        let fm = FileManager.default
        var cartelle = [cartella ?? .applicationSupportDirectory]
        #if os(iOS) && !targetEnvironment(macCatalyst)   // sul Mac la cartella dei temporanei è di tutti i programmi
        if cartella == nil { cartelle += [fm.temporaryDirectory, ricevuti] }
        #endif
        var file = cartelle
        for c in cartelle {
            let e = fm.enumerator(at: c, includingPropertiesForKeys: nil)
            while let f = e?.nextObject() as? URL { file.append(f) }
        }
        // -shm no: non contiene dati e SQLite lo tiene aperto in memoria, da illeggibile farebbe chiudere l'app
        for f in file where !f.lastPathComponent.hasSuffix("-shm") {
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: f.path)
        }
    }

    /// Il backup iCloud del telefono è cifrato con chiavi che ha Apple (senza la Protezione avanzata dei dati), quello sul Mac può non
    /// esserlo. Quando la copia cifrata funziona i dati ne possono restare fuori; se si ferma ci tornano, perché resta l'unica rete.
    /// Va richiamata a ogni apertura: un ripristino mette una cartella nuova. Per iOS è un'indicazione, non un obbligo.
    nonisolated static func escludiDalBackup(_ fuori: Bool) {
        for cartella in [URL.applicationSupportDirectory, Backup.cartellaBackup] {
            var url = cartella, valori = URLResourceValues()
            valori.isExcludedFromBackup = fuori
            try? url.setResourceValues(valori)
        }
    }
}
