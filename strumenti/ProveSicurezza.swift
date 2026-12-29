import CryptoKit
import Foundation
import SQLite3
import SwiftData

/// Prove su database, copie e ripristino, con file veri in una casa finta (vedi strumenti/verifica.sh).
enum ProveSicurezza {
    private static let fm = FileManager.default

    static func esegui() async throws {
        esigi(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil, "queste prove cancellano file: si lanciano solo da strumenti/verifica.sh")
        try schemaPiuVecchio()
        try protezione()
        try campiNelBackup()
        try giroCompleto()
        try ripristino()
        try await copieSulTelefono()
        try copiaMentreSiUsa()
        try databaseRovinato()
        try codice()
        rotazione()
        try copiaCifrata()
        try cartellaDelleCopie()
        try await avvisiDelleCopie()
        try pulizia()
        try await azzeramento()
        notifiche()
        csv()
        try argomentiDiAvvio()
        try await telefonoBloccato()   // prima: dopo un giro di lavori `Avvio` si ferma da sé per un minuto
        await riapertura()
    }

    /// Cartella vuota tutta per una prova.
    private static func cartella(_ nome: String) throws -> URL {
        let c = fm.temporaryDirectory.appending(path: "\(nome)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: c, withIntermediateDirectories: true)
        return c
    }

    /// `precondition` non accetta condizioni che lanciano errori.
    private static func esigi(_ vero: Bool, _ messaggio: @autoclosure () -> String = "", riga: UInt = #line) {
        if !vero { print("ProveSicurezza.swift:\(riga): \(messaggio())") }   // con OTTIMIZZA=1 precondition si ferma senza dire perché
        precondition(vero, messaggio(), line: riga)
    }

    /// Il lavoro deve dare errore. Core Data ne scrive a pagine su stderr: qui sono voluti, quindi si nascondono.
    private static func lancia(_ cosa: String, _ lavoro: () throws -> Void) {
        let stderrVero = dup(2), nulla = open("/dev/null", O_WRONLY)
        dup2(nulla, 2)
        var errore: Error?
        do { try lavoro() } catch { errore = error }
        dup2(stderrVero, 2)
        close(stderrVero); close(nulla)
        esigi(errore != nil, "doveva dare errore: \(cosa)")
    }

    // MARK: Database

    enum Vecchio {
        @Model final class Prova { var titolo: String = ""; init(titolo: String) { self.titolo = titolo } }
    }
    enum Nuovo {
        @Model final class Prova { var titolo: String = ""; var esercente: String = ""; init(titolo: String) { self.titolo = titolo } }
    }

    private static func schemaPiuVecchio() throws {
        let vecchio = Schema([Vecchio.Prova.self]), nuovo = Schema([Nuovo.Prova.self])
        let casa = try cartella("schema"), dir = casa.appending(path: "Bilancio", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: casa) }
        func esercenti(_ c: ModelContainer) throws -> [String] { try ModelContext(c).fetch(FetchDescriptor<Nuovo.Prova>()).map(\.esercente) }
        func scrivi(_ dir: URL) throws {
            let ctx = ModelContext(try Persistenza.apri(dir, schema: nuovo))
            let p = Nuovo.Prova(titolo: "Colazione"); p.esercente = "Bar"
            ctx.insert(p); try ctx.save()
        }
        func copie() -> [String] { ((try? fm.contentsOfDirectory(atPath: casa.path)) ?? []).filter { $0.hasPrefix(Persistenza.prefissoPrimaDiCambiare) }.sorted() }

        // il difetto: senza controllo SwiftData apre con lo schema vecchio e svuota il campo, in silenzio
        let senza = casa.appending(path: "senza", directoryHint: .isDirectory)
        try scrivi(senza)
        do { _ = try ModelContainer(for: vecchio, configurations: ModelConfiguration(schema: vecchio, url: senza.appending(path: "Bilancio.store"))) }
        try esigi(esercenti(ModelContainer(for: nuovo, configurations: ModelConfiguration(schema: nuovo, url: senza.appending(path: "Bilancio.store")))) == [""], "SwiftData non cancella più i campi in più: il controllo si può togliere")

        // col controllo l'app vecchia non apre, e i dati restano intatti
        try scrivi(dir)
        esigi(copie().isEmpty, "database nuovo: nulla da copiare")
        do { _ = try Persistenza.apri(dir, schema: vecchio); fatalError("aperto con lo schema vecchio") }
        catch Persistenza.Errore.appVecchia(let campi) { esigi(campi == ["Prova.esercente"]) }
        try esigi(esercenti(Persistenza.apri(dir, schema: nuovo)) == ["Bar"] && copie().isEmpty)
        // un campo tolto di proposito si dichiara: si apre, dopo aver copiato la cartella
        _ = try Persistenza.apri(dir, schema: vecchio, campiTolti: ["Prova.esercente"])
        try esigi(copie().count == 1 && esercenti(ModelContainer(for: nuovo, configurations: ModelConfiguration(schema: nuovo, url: casa.appending(path: copie()[0]).appending(path: "Bilancio.store")))) == ["Bar"], "la copia ha i dati di prima")

        // database di un'app senza elenco dei campi, che non si apre: si copia una volta sola, anche riprovando
        for c in copie() { try fm.removeItem(at: casa.appending(path: c)) }
        try fm.removeItem(at: dir.appending(path: "schema.json"))
        for f in ["Bilancio.store-wal", "Bilancio.store-shm"] { try? fm.removeItem(at: dir.appending(path: f)) }
        try Data("non è un database".utf8).write(to: dir.appending(path: "Bilancio.store"))
        for _ in 1...3 { lancia("database rovinato") { _ = try Persistenza.apri(dir, schema: nuovo) } }
        try esigi(copie().count == 1 && Data(contentsOf: dir.appending(path: "Bilancio.store")) == Data("non è un database".utf8), "un errore non deve cambiare i dati né fare altre copie")
        print("Persistenza: schema più vecchio rifiutato, copia prima di cambiare OK")
    }

    private static func protezione() throws {
        let casa = try cartella("protezione"), dir = casa.appending(path: "Bilancio", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: casa) }
        let container = try Persistenza.apri(dir), ctx = ModelContext(container)
        let s = Scontrino(negozio: "Prova", data: Date(), totale: 1)
        s.immagine = Data(repeating: 7, count: 400_000)
        ctx.insert(s); try ctx.save()
        // come fa Core Data su iOS: tutto leggibile dopo il primo sblocco
        let e = fm.enumerator(at: casa, includingPropertiesForKeys: nil)!
        let file = e.allObjects as! [URL]
        for f in file { try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: f.path) }
        Persistenza.proteggi(casa)
        let deboli = file.filter { (try? fm.attributesOfItem(atPath: $0.path)[.protectionKey] as? FileProtectionType) != .complete }.map(\.lastPathComponent)
        esigi(file.contains { $0.path.contains("_EXTERNAL_DATA/") } && file.contains { $0.lastPathComponent == "Bilancio.store-wal" }, "\(file)")
        esigi(deboli.allSatisfy { $0.hasSuffix("-shm") }, "restano leggibili: \(deboli)")
        // un file che nasce dopo, come un CSV da esportare, prende la protezione della cartella
        let dopo = casa.appending(path: "Movimenti.csv")
        try Data("x".utf8).write(to: dopo, options: .atomic)
        try esigi(fm.attributesOfItem(atPath: dopo.path)[.protectionKey] as? FileProtectionType == .complete)
        try esigi(ctx.fetchCount(FetchDescriptor<Scontrino>()) == 1)
        print("Persistenza.proteggi: database, -wal e foto OK")
    }

    // MARK: Copie

    /// Un campo nuovo dei modelli dimenticato nella copia si perderebbe al primo ripristino, senza un errore. Qui si scopre da solo:
    /// un oggetto per tipo con ogni campo diverso dal valore iniziale, ripristinato e copiato di nuovo, deve tornare identico.
    private static func campiNelBackup() throws {
        let tipi: [(entita: String, elenco: String, tipo: any (Codable).Type)] = [
            ("Conto", "conti", BackupAperto.ContoJ.self), ("Categoria", "categorie", BackupAperto.CategoriaJ.self), ("Movimento", "movimenti", BackupAperto.MovimentoJ.self),
            ("Ricorrenza", "ricorrenze", BackupAperto.RicorrenzaJ.self), ("Scontrino", "scontrini", BackupAperto.ScontrinoJ.self), ("RigaScontrino", "righeScontrino", BackupAperto.RigaJ.self),
            ("Prodotto", "prodotti", BackupAperto.ProdottoJ.self), ("RegolaAppresa", "regoleApprese", BackupAperto.RegolaJ.self), ("Strumento", "strumenti", BackupAperto.StrumentoJ.self),
            ("Operazione", "operazioni", BackupAperto.OperazioneJ.self), ("Valutazione", "valutazioni", BackupAperto.ValutazioneJ.self), ("PianoPAC", "pianiPAC", BackupAperto.PianoJ.self),
            ("AllocazionePAC", "allocazioniPAC", BackupAperto.AllocazioneJ.self), ("SnapshotPatrimonio", "snapshotPatrimonio", BackupAperto.SnapshotJ.self),
            ("ConnessioneBanca", "connessioniBanca", BackupAperto.ConnessioneJ.self), ("ProfiloImport", "profiliImport", BackupAperto.ProfiloJ.self),
            ("Obiettivo", "obiettivi", BackupAperto.ObiettivoJ.self), ("Dichiarazione", "dichiarazioni", BackupAperto.DichiarazioneJ.self), ("Importazione", "importazioni", BackupAperto.ImportazioneJ.self),
        ]
        esigi(Set(tipi.map(\.entita)) == Set(Persistenza.schema.entities.map(\.name)), "modello nuovo: va aggiunto a BackupAperto e qui")
        for t in tipi {
            let e = Persistenza.schema.entities.first { $0.name == t.entita }!
            let modello = Set(e.attributes.map(\.name) + e.relationships.filter(\.isToOneRelationship).map(\.name))
                .map { $0 == "immagine" ? "foto" : $0.hasSuffix("Raw") ? String($0.dropLast(3)) : $0 }
            // il legame si scrive da una parte sola: "movimento" sta nello scontrino
            let mancano = Set(modello).subtracting(try esempio(t.tipo, acceso: true).keys).subtracting(t.entita == "Movimento" ? ["scontrino"] : [])
            esigi(mancano.isEmpty, "\(t.entita): \(mancano.sorted()) non è in BackupAperto, un ripristino lo perderebbe")
        }

        for acceso in [true, false] {   // un Bool diverso dal valore iniziale, qualunque sia
            var archivio: [String: Any] = ["formato": "bilancio-backup", "versione": 1, "creatoIl": "2027-01-02T03:04:05Z", "idEliminati": ["a", "b"]]
            for t in tipi {
                archivio[t.elenco] = [try esempio(t.tipo, acceso: acceso)]
            }
            let prima = try JSONSerialization.data(withJSONObject: archivio)
            let ctx = ModelContext(try ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
            Sincronizzazione.eliminati = ["b", "a"]
            try BackupAperto.ricostruisci(BackupAperto.decodifica(prima), in: ctx) { $0 == BackupAperto.nomeFoto(foto) ? foto : nil }
            var fotoScritte: [String: Data] = [:]
            let dopo = try JSONSerialization.jsonObject(with: BackupAperto.codifica(BackupAperto.archivio(ctx.container) { fotoScritte[$1] = $0 })) as! [String: Any]
            esigi(fotoScritte == [BackupAperto.nomeFoto(foto): foto])
            esigi(dopo["idEliminati"] as? [String] == ["a", "b"])
            for t in tipi {
                let a = (archivio[t.elenco] as! [[String: Any]])[0], b = (dopo[t.elenco] as! [[String: Any]])[0]
                for (k, v) in a { esigi((v as! NSObject).isEqual(b[k]), "\(t.entita).\(k): prima \(v), dopo il ripristino \(b[k] ?? "niente")") }
            }
        }
        Sincronizzazione.eliminati = []
        print("BackupAperto: ogni campo dei \(tipi.count) modelli torna uguale OK")
    }

    private static let foto = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])

    /// Una struct della copia con ogni campo pieno, in JSON. I riferimenti puntano all'unico oggetto dell'altro tipo.
    private static func esempio(_ tipo: any Codable.Type, acceso: Bool) throws -> [String: Any] {
        let prefisso = "\(tipo)".dropLast().lowercased() + "-1"   // ContoJ → conto-1
        func crea<T: Codable>(_: T.Type) throws -> Data { try BackupAperto.codifica(T(from: Esempio(prefisso: prefisso, acceso: acceso))) }
        return try JSONSerialization.jsonObject(with: crea(tipo)) as! [String: Any]
    }

    /// Risponde a ogni campo con un valore di esempio: costruisce una struct senza sapere quali campi ha.
    private struct Esempio: Decoder {
        let prefisso: String, acceso: Bool
        var codingPath: [any CodingKey] { [] }
        var userInfo: [CodingUserInfoKey: Any] { [:] }
        func container<K: CodingKey>(keyedBy: K.Type) throws -> KeyedDecodingContainer<K> { KeyedDecodingContainer(Campi(esempio: self)) }
        func unkeyedContainer() throws -> any UnkeyedDecodingContainer { fatalError() }
        func singleValueContainer() throws -> any SingleValueDecodingContainer { fatalError() }

        struct Campi<K: CodingKey>: KeyedDecodingContainerProtocol {
            let esempio: Esempio
            var codingPath: [any CodingKey] { [] }
            var allKeys: [K] { [] }
            func contains(_ key: K) -> Bool { true }
            func decodeNil(forKey key: K) throws -> Bool { false }
            func decode<T: Decodable>(_ type: T.Type, forKey key: K) throws -> T {
                let nome = key.stringValue, n = nome.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 28 + 1   // campi diversi, valori diversi
                let riferimenti = ["conto", "categoria", "movimento", "ricorrenza", "scontrino", "prodotto", "strumento", "piano"]
                let valore: Any = switch type {
                case is String.Type: nome == "id" ? esempio.prefisso : nome == "foto" ? BackupAperto.nomeFoto(foto) : nome == "rimborsoDi" ? "movimento-1" : nome == "carburante" ? "prodotto-1"
                    : riferimenti.contains(nome) ? nome + "-1" : "x-" + nome
                case is Double.Type: Double(n) + 0.5
                case is Int.Type: n + 40
                case is Bool.Type: esempio.acceso
                case is Date.Type: Date(timeIntervalSince1970: 1_800_000_000 + Double(n) * 90_061)
                case is [String].Type: ["uno", nome]
                default: fatalError("\(nome): tipo \(type) da aggiungere alla prova")
                }
                return valore as! T
            }
            func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: K) throws -> KeyedDecodingContainer<N> { fatalError() }
            func nestedUnkeyedContainer(forKey key: K) throws -> any UnkeyedDecodingContainer { fatalError() }
            func superDecoder() throws -> any Decoder { fatalError() }
            func superDecoder(forKey key: K) throws -> any Decoder { fatalError() }
        }
    }

    /// Dati di esempio → copia → database nuovo: stessi conteggi, stessi totali, stessi saldi.
    private static func giroCompleto() throws {
        func contenitore() throws -> ModelContainer { try ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)) }
        let ca = try contenitore(), cb = try contenitore()
        let a = ModelContext(ca), b = ModelContext(cb)
        DatiDemo.carica(in: a)
        try a.fetch(FetchDescriptor<Scontrino>()).first!.immagine = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        try a.fetch(FetchDescriptor<Movimento>()).first!.quotaAltri = .nan   // un numero impossibile non deve bloccare la copia
        try a.save()
        var foto: [String: Data] = [:]
        let dati = try BackupAperto.codifica(BackupAperto.archivio(ca) { foto[$1] = $0 })
        try BackupAperto.ricostruisci(BackupAperto.decodifica(dati), in: b) { foto[$0] }
        // la prima versione, compilata per l'iPhone, scriveva copie coi legami persi: si riconoscono prima di usarle
        var persa = try BackupAperto.decodifica(dati)
        esigi(!persa.rovinata)
        for i in persa.movimenti.indices { persa.movimenti[i].conto = nil }
        esigi(persa.rovinata)

        func n<T: PersistentModel>(_: T.Type, _ c: ModelContext) throws -> Int { try c.fetchCount(FetchDescriptor<T>()) }
        try esigi(n(Movimento.self, a) > 300 && n(Movimento.self, a) == n(Movimento.self, b) && n(RigaScontrino.self, a) == n(RigaScontrino.self, b))
        let ma = try a.fetch(FetchDescriptor<Movimento>()).filter { !($0.quotaAltri ?? 0).isNaN }, mb = try b.fetch(FetchDescriptor<Movimento>()).filter { !($0.quotaAltri ?? 0).isNaN }
        esigi(ma.count == mb.count)
        let ta = Contabilita.totali(ma), tb = Contabilita.totali(mb)
        esigi(abs(ta.entrate - tb.entrate) < 0.001 && abs(ta.spese - tb.spese) < 0.001 && abs(ta.investito - tb.investito) < 0.001)
        esigi(ma.filter { $0.scontrino != nil }.count == mb.filter { $0.scontrino != nil }.count && mb.contains { !$0.rimborsi.isEmpty })
        for c in try a.fetch(FetchDescriptor<Conto>()) {
            let gemello = try b.fetch(FetchDescriptor<Conto>()).first { $0.nome == c.nome }!
            esigi(abs(Contabilita.saldo(c) - Contabilita.saldo(gemello)) < 0.001 || Contabilita.saldo(c).isNaN, "saldo diverso: \(c.nome)")
        }
        print("BackupAperto: giro completo sui dati di esempio OK")
    }

    private static func movimenti(_ n: Int, in container: ModelContainer) throws {
        let ctx = ModelContext(container)
        for i in 0..<n { ctx.insert(Movimento(data: Date(), importo: -Double(i + 1), tipo: .spesa, titolo: "Prova \(i)", origine: .manuale)) }
        try ctx.save()
    }

    private static func copieLocali() -> [String] { Backup.elenco().map(\.lastPathComponent) }

    private static func conta(_ dir: URL) throws -> Int { try ModelContext(Persistenza.apri(dir)).fetchCount(FetchDescriptor<Movimento>()) }

    /// Copia con 10 movimenti, altri 5 dopo, ripristino: alla riapertura sono 10 e i 15 di prima restano nella cartella accanto.
    private static func ripristino() throws {
        let dir = Persistenza.cartella, casa = URL.applicationSupportDirectory
        defer { for f in [casa, Backup.cartellaBackup] { try? fm.removeItem(at: f) } }
        let copia: URL
        do {
            let c = try Persistenza.apri(dir)
            try movimenti(10, in: c)
            let ctx = ModelContext(c)
            for i in 0..<2 { let s = Scontrino(negozio: "Negozio \(i)", data: Date(), totale: 1); s.immagine = Data([0xFF, 0xD8, UInt8(i)]); ctx.insert(s) }
            try ctx.save()
            Sincronizzazione.eliminati = ["prima"]
            copia = try Backup.crea(da: c)
            try movimenti(5, in: c)
            Sincronizzazione.eliminati = ["prima", "stipendio"]   // eliminato per sbaglio dopo la copia
        }
        esigi(copieLocali() == [copia.lastPathComponent] && Backup.data(copia) != nil)
        // una foto sparita dalla copia non impedisce di ripristinare il resto
        try fm.removeItem(at: copia.appending(path: "foto").appending(path: BackupAperto.nomeFoto(Data([0xFF, 0xD8, 0]))))
        let a = CopiaApribile.locale(copia)
        try Backup.prepara(a.archivio(), foto: a.foto)
        esigi(Backup.ripristinoInSospeso)
        try esigi(conta(dir) == 15 && Sincronizzazione.eliminati == ["prima", "stipendio"], "finché non si riapre l'app non cambia nulla")
        // chiudendo l'app sono protetti anche i dati appena preparati, che nascono leggibili dopo il primo sblocco
        let nuovo = casa.appending(path: "RipristinoInSospeso/Bilancio.store")
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: nuovo.path)
        Persistenza.proteggi()
        try esigi(fm.attributesOfItem(atPath: nuovo.path)[.protectionKey] as? FileProtectionType == .complete)
        Thread.sleep(forTimeInterval: 0.1)   // APFS rifiuta due cambi di protezione ravvicinati: qui si riapre subito, nell'app no
        try Backup.applicaRipristinoInSospeso()
        try esigi(conta(dir) == 10 && !Backup.ripristinoInSospeso)
        esigi(Sincronizzazione.eliminati == ["prima"], "tornano gli eliminati della copia: lo stipendio può arrivare di nuovo")
        try esigi(ModelContext(Persistenza.apri(dir)).fetch(FetchDescriptor<Scontrino>()).filter { $0.immagine != nil }.count == 1)
        let prima = try fm.contentsOfDirectory(at: casa, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("Bilancio-prima-del-ripristino-") }
        try esigi(prima.count == 1 && conta(prima[0]) == 15)
        // un archivio che non si legge non lascia un ripristino a metà
        lancia("archivio rovinato") { try Backup.prepara(BackupAperto.decodifica(Data("{}".utf8))) { _ in nil } }
        lancia("foto illeggibile") { try Backup.prepara(a.archivio()) { _ in throw CocoaError(.fileReadUnknown) } }
        esigi(!Backup.ripristinoInSospeso && !fm.fileExists(atPath: casa.appending(path: "RipristinoInPreparazione").path))
        // lo spostamento non riesce (qui: cartella di sola lettura): i dati attuali tornano al loro posto e l'errore si vede
        try Backup.prepara(a.archivio(), foto: a.foto)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: casa.path)
        lancia("spostamento impossibile") { try Backup.applicaRipristinoInSospeso() }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: casa.path)
        try esigi(conta(dir) == 10 && Backup.ripristinoInSospeso)
        Backup.rinunciaAlRipristino()
        try esigi(!Backup.ripristinoInSospeso && conta(dir) == 10)
        // chiusa tra i due spostamenti: riaprendo si finisce. Se il secondo non riesce più, rinunciando tornano i dati di prima (qui 12) e
        // non un database vuoto
        try movimenti(2, in: Persistenza.apri(dir))
        let messiDaParte = casa.appending(path: "Bilancio-prima-del-ripristino-2099-01-01-000000", directoryHint: .isDirectory)
        for rinuncia in [true, false] {
            try Backup.prepara(a.archivio(), foto: a.foto)
            try fm.moveItem(at: dir, to: messiDaParte)
            if rinuncia { Backup.rinunciaAlRipristino() } else { try Backup.applicaRipristinoInSospeso() }
            try esigi(!Backup.ripristinoInSospeso && conta(dir) == (rinuncia ? 12 : 10), "rinuncia \(rinuncia)")
        }
        // l'app chiusa da iOS a metà della preparazione
        let avanzo = casa.appending(path: "RipristinoInPreparazione", directoryHint: .isDirectory)
        try fm.createDirectory(at: avanzo, withIntermediateDirectories: true)
        Backup.togliAvanzi()
        try esigi(!fm.fileExists(atPath: avanzo.path) && conta(dir) == 10)
        print("Backup: copia sul telefono e ripristino OK")
    }

    /// Quali copie restano: chi le prova una dopo l'altra, l'orologio avanti di anni, due copie nello stesso momento.
    private static func copieSulTelefono() async throws {
        let dir = Persistenza.cartella
        defer { for f in [URL.applicationSupportDirectory, Backup.cartellaBackup] { try? fm.removeItem(at: f) } }
        let c = try Persistenza.apri(dir), oggi = Date()
        try movimenti(3, in: c)
        func rinomina(_ copia: URL, _ data: Date, _ fine: String = "") throws { try fm.moveItem(at: copia, to: Backup.cartellaBackup.appending(path: "Bilancio-" + Backup.timbro(data) + fine)) }
        func restano(prima: Bool) -> [URL] { Backup.elenco().filter { Backup.èPrimaDiCambiare($0) == prima } }
        for i in 1...6 { try rinomina(Backup.crea(da: c), oggi.aggiungendo(giorni: -7 * i)) }
        let settimanali = restano(prima: false)
        for i in 1...10 { try rinomina(Backup.crea(da: c, primaDiCambiare: true), oggi.addingTimeInterval(-60 * Double(i)), "-prima") }
        esigi(settimanali.count == 4 && restano(prima: false) == settimanali && restano(prima: true).count == 10, "si può star ripartendo dalla più vecchia: \(copieLocali())")
        esigi(Backup.data(restano(prima: true)[0]) != nil)
        try Backup.crea(da: c)
        esigi(restano(prima: false).count == 4 && restano(prima: true).count == 8, "\(copieLocali())")
        // quattro copie dal futuro non scacciano quella di oggi, e non fanno credere che sia già stata fatta
        for f in Backup.elenco() { try fm.removeItem(at: f) }
        for i in 1...4 { try rinomina(Backup.crea(da: c), oggi.aggiungendo(giorni: 1000 + i)) }
        await Backup.automaticaSeServe(da: c)
        esigi(Backup.errore == nil && restano(prima: false).count == 5, "\(copieLocali())")
        await Backup.automaticaSeServe(da: c)
        esigi(restano(prima: false).count == 5, "una alla settimana")
        // due insieme: la seconda aspetta la prima invece di cancellarle i file da sotto
        for f in Backup.elenco() { try fm.removeItem(at: f) }
        let ctx = ModelContext(c), gruppo = DispatchGroup()
        for i in 0..<60 { let s = Scontrino(negozio: "Negozio \(i)", data: Date(), totale: 1); s.immagine = Data(repeating: UInt8(i), count: 200_000); ctx.insert(s) }
        try ctx.save()
        for prima in [false, true] {
            gruppo.enter()
            Thread.detachNewThread { _ = try? Backup.crea(da: c, primaDiCambiare: prima); gruppo.leave() }
            Thread.sleep(forTimeInterval: 0.02)
        }
        gruppo.wait()
        // il telefono si blocca a metà: ci si ferma prima della foto dopo, senza lasciare nulla e senza contarlo come un guasto
        let fatte = copieLocali(), settimanale = Backup.elenco().first { !Backup.èPrimaDiCambiare($0) }!
        try rinomina(settimanale, oggi.aggiungendo(giorni: -8))
        let interrotta = Task { await Backup.automaticaSeServe(da: c) }
        interrotta.cancel()
        await interrotta.value
        try esigi(copieLocali().count == fatte.count && Backup.errore == nil && fm.contentsOfDirectory(atPath: Backup.cartellaBackup.path).count == fatte.count, "\(copieLocali())")
        esigi(Backup.elenco().count == 2 && Backup.elenco().allSatisfy { ((try? fm.contentsOfDirectory(atPath: $0.appending(path: "foto").path)) ?? []).count == 60 }, "\(copieLocali())")
        print("Backup: quali copie restano, orologio cambiato, due insieme OK")
    }

    /// La copia gira mentre l'app si usa: scontrini e movimenti aggiunti ed eliminati a metà lettura non la devono far chiudere, né
    /// lasciare legami verso oggetti che nella copia non ci sono.
    private static func copiaMentreSiUsa() throws {
        let dir = try cartella("gara")
        defer { try? fm.removeItem(at: dir) }
        let c = try Persistenza.apri(dir), ctx = c.mainContext
        func aggiungi(_ n: Int) {
            for i in 0..<n {
                let m = Movimento(data: Date(), importo: -1, tipo: .spesa, titolo: "Prova \(i)", origine: .manuale), s = Scontrino(negozio: "Prova", data: Date(), totale: 1)
                s.immagine = Data([0xFF, 0xD8, UInt8.random(in: 0...255), UInt8.random(in: 0...255)])
                ctx.insert(m); ctx.insert(s); s.movimento = m
            }
        }
        aggiungi(150); try ctx.save()
        let fine = Date().addingTimeInterval(3), finito = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var esito: Result<(copie: Int, rotte: Int), any Error> = .success((0, 0))
        Task.detached {
            esito = Result {
                var copie = 0, rotte = 0
                while Date() < fine {
                    let a = try BackupAperto.archivio(c) { _, _ in }, ids = Set(a.movimenti.map(\.id))
                    if a.scontrini.contains(where: { $0.movimento.map(ids.contains) != true || $0.foto == nil }) { rotte += 1 }
                    copie += 1
                }
                return (copie, rotte)
            }
            finito.signal()
        }
        var salvataggi = 0
        while finito.wait(timeout: .now()) == .timedOut {
            for s in try ctx.fetch(FetchDescriptor<Scontrino>()).shuffled().prefix(5) { if let m = s.movimento { ctx.delete(m) }; ctx.delete(s) }
            aggiungi(5); try ctx.save(); salvataggi += 1
            Thread.sleep(forTimeInterval: 0.15)   // già molto più svelto di una persona
        }
        let r = try esito.get()
        esigi(r.copie > 5 && salvataggi > 5 && r.rotte == 0, "\(r) in \(salvataggi) salvataggi")
        print("BackupAperto: \(r.copie) copie durante \(salvataggi) salvataggi, tutte intere OK")
    }

    /// Una pagina rovinata nella tabella degli scontrini: la copia deve fallire, non uscire con zero scontrini.
    private static func databaseRovinato() throws {
        let dir = try cartella("rovinato")
        defer { try? fm.removeItem(at: dir); try? fm.removeItem(at: Backup.cartellaBackup) }
        let buona: URL
        do {
            let c = try Persistenza.apri(dir), ctx = ModelContext(c)
            try movimenti(20, in: c)
            for i in 0..<200 { ctx.insert(Scontrino(negozio: "Negozio \(i)", data: Date(), totale: 1)) }
            try ctx.save()
            buona = try Backup.crea(da: c)
        }
        let store = dir.appending(path: "Bilancio.store")
        var db: OpaquePointer?, q: OpaquePointer?
        esigi(sqlite3_open(store.path, &db) == SQLITE_OK && sqlite3_exec(db, "pragma wal_checkpoint(truncate)", nil, nil, nil) == SQLITE_OK)
        esigi(sqlite3_prepare_v2(db, "select rootpage, (select page_size from pragma_page_size) from sqlite_master where name = 'ZSCONTRINO'", -1, &q, nil) == SQLITE_OK && sqlite3_step(q) == SQLITE_ROW)
        let pagina = UInt64(sqlite3_column_int64(q, 0)), misura = UInt64(sqlite3_column_int64(q, 1))
        sqlite3_finalize(q); sqlite3_close(db)
        let h = try FileHandle(forUpdating: store)
        try h.seek(toOffset: (pagina - 1) * misura)
        try h.write(contentsOf: Data(repeating: 0xAB, count: Int(misura)))
        try h.close()
        let c = try Persistenza.apri(dir)
        esigi(((try? ModelContext(c).fetch(FetchDescriptor<Movimento>())) ?? []).count == 20, "i movimenti si leggono ancora: è il caso subdolo")
        lancia("copia di un database rovinato") { try Backup.crea(da: c) }
        esigi(copieLocali() == [buona.lastPathComponent], "la copia buona resta, quella con i buchi no")
        print("Backup: database rovinato, nessuna copia con dei buchi OK")
    }

    // MARK: Copia cifrata

    private static func codice() throws {
        let c = CodiceRecupero()
        esigi(c.segreto.count == 32 && c != CodiceRecupero() && c.testo.count == 56 + 13)
        try esigi(CodiceRecupero(c.testo) == c)
        // scritto a mano: minuscole, spazi, O al posto di 0, I e L al posto di 1
        let storto = " " + c.testo.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l") + "\n"
        try esigi(CodiceRecupero(storto) == c)
        func errore(_ t: String) -> CodiceRecupero.Errore? { do { _ = try CodiceRecupero(t); return nil } catch { return error as? CodiceRecupero.Errore } }
        esigi(errore("") == .lunghezza(0) && errore(String(c.testo.dropLast())) == .lunghezza(55))
        // ogni lettera sbagliata e ogni scambio di due vicine si scoprono
        let lettere = Array(c.testo.filter { $0 != "-" })
        for i in lettere.indices {
            for x in "0123456789ABCDEFGHJKMNPQRSTVWXYZ" where x != lettere[i] { var t = lettere; t[i] = x; esigi(errore(String(t)) == .battitura) }
            if i > 0, lettere[i] != lettere[i - 1] { var t = lettere; t.swapAt(i, i - 1); esigi(errore(String(t)) == .battitura) }
        }
        print("CodiceRecupero: \(56 * 31) errori di battitura scoperti OK")
    }

    private static func rotazione() {
        // un anno e mezzo di copie, una al giorno, con la pulizia dopo ognuna
        var copie: [String] = [], giorno = calendario.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 9))!
        for _ in 0..<540 {
            copie.append("bilancio-" + Backup.timbro(giorno) + ".enc")
            let via = CopiaCifrata.daTogliere(copie.shuffled() + ["bilancio-2020-01-01-000000 2.enc", "appunti.txt"], fino: copie.last!)
            esigi(!via.contains { $0.contains(" 2") || $0 == "appunti.txt" }, "i file di altri non si toccano")
            copie.removeAll { via.contains($0) }
            giorno = giorno.aggiungendo(giorni: 1)
        }
        // ultime 8 (dal 25 giugno al 2 luglio 2028) più la prima di 12 mesi: quella di luglio è già tra le ultime 8
        let date = copie.map { String($0.dropFirst(9).prefix(10)) }
        esigi(copie.count == 19 && date.suffix(8).first == "2028-06-25" && date.first == "2027-08-01" && date.contains("2028-06-01") && date.last == "2028-07-02", "\(date)")
        // otto file con una data futura: di quando l'orologio era avanti, o messi lì da chi vuole far sparire le copie vere
        let future = (1...8).map { "bilancio-2099-01-0\($0)-000000.enc" }, via = CopiaCifrata.daTogliere(future + copie, fino: copie.last!)
        esigi(!via.contains(copie.last!) && future.allSatisfy { !via.contains($0) }, "\(via)")
        print("CopiaCifrata: ultime 8 e la prima di ogni mese per un anno OK")
    }

    private static func copiaCifrata() throws {
        let casa = try cartella("cifrata"), scelta = casa.appending(path: "iCloud", directoryHint: .isDirectory), dir = casa.appending(path: "Bilancio", directoryHint: .isDirectory)
        try fm.createDirectory(at: scelta, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: casa); try? fm.removeItem(at: Backup.cartellaBackup); try? fm.removeItem(at: .applicationSupportDirectory) }
        let container = try Persistenza.apri(dir), ctx = ModelContext(container)
        DatiDemo.carica(in: ctx)
        let scontrini = try ctx.fetch(FetchDescriptor<Scontrino>(sortBy: [SortDescriptor(\.data), SortDescriptor(\.totale)]))
        for i in 0..<5 { scontrini[i].immagine = Data([0xFF, 0xD8, UInt8(i)] + (0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* (i + 3)) }) }
        try ctx.save()
        let codice = CodiceRecupero(), chiave = ChiaveCopie(codice), g = calendario.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 9))!

        // prima copia: tutto cifrato, tranne le istruzioni
        let prima = try CopiaCifrata.scrivi(container, in: scelta, chiave: chiave, adesso: g)
        let copie = try fm.contentsOfDirectory(at: scelta, includingPropertiesForKeys: nil)
        esigi(copie.count == 1 && copie[0].lastPathComponent.hasPrefix("Copie Bilancio "))
        let radice = copie[0], dati = radice.appending(path: "dati"), foto = radice.appending(path: "foto")
        func nomi(_ c: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: c.path)) ?? []).sorted() }
        esigi(nomi(radice) == ["LEGGIMI.txt", "dati", "decifra.py", "foto"] && nomi(dati) == [prima.nome] && nomi(foto).count == 5)
        for f in nomi(dati).map({ dati.appending(path: $0) }) + nomi(foto).map({ foto.appending(path: $0) }) {
            let b = try Data(contentsOf: f)
            esigi(b.prefix(4) == Data("BIL2".utf8) && b.range(of: Data("bilancio-backup".utf8)) == nil && b.range(of: Data([0xFF, 0xD8, 0, 0, 3])) == nil)
        }
        // stessi dati: non si scrive nulla. Dati nuovi: un file di dati in più, le foto restano quelle di prima
        let quando = try fm.attributesOfItem(atPath: foto.appending(path: nomi(foto)[0]).path)[.modificationDate] as! Date
        try esigi(CopiaCifrata.scrivi(container, in: scelta, chiave: chiave, ultima: prima, adesso: g.aggiungendo(giorni: 1)) == prima && nomi(dati).count == 1)
        Contabilita.aggiornaSnapshot(in: ctx)   // succede a ogni apertura: non è un dato nuovo
        try ctx.save()
        try esigi(CopiaCifrata.scrivi(container, in: scelta, chiave: chiave, ultima: prima, adesso: g.aggiungendo(giorni: 1)) == prima && nomi(dati).count == 1)
        try movimenti(3, in: container)
        let seconda = try CopiaCifrata.scrivi(container, in: scelta, chiave: chiave, ultima: prima, adesso: g.aggiungendo(giorni: 2))
        try esigi(seconda != prima && nomi(dati).count == 2 && fm.attributesOfItem(atPath: foto.appending(path: nomi(foto)[0]).path)[.modificationDate] as! Date == quando)
        // l'ultima copia è sparita dalla cartella: si rifà anche se i dati sono uguali
        try fm.removeItem(at: dati.appending(path: seconda.nome))
        try esigi(CopiaCifrata.scrivi(container, in: scelta, chiave: chiave, ultima: seconda, adesso: g.aggiungendo(giorni: 3)).nome != seconda.nome)
        // una foto troncata a metà si riscrive
        let rotta = foto.appending(path: nomi(foto)[1]), intera = try Data(contentsOf: rotta)
        try intera.prefix(1000).write(to: rotta)
        _ = try CopiaCifrata.scrivi(container, in: scelta, chiave: chiave, adesso: g.aggiungendo(giorni: 4))
        try esigi(chiave.apri(Data(contentsOf: rotta), nome: "foto/" + rotta.lastPathComponent).count == intera.count - ChiaveCopie.inPiù)

        // lettura: dalla cartella scelta o da quella dentro; con un altro codice lo dice
        let voci = try CopiaCifrata.elenco(in: scelta)
        try esigi(voci.count == nomi(dati).count && voci[0].data == g.aggiungendo(giorni: 4) && CopiaCifrata.elenco(in: radice).map(\.nome) == voci.map(\.nome))
        esigi(voci.allSatisfy { $0.è(di: codice) && !$0.è(di: CodiceRecupero()) })
        lancia("cartella senza copie") { _ = try CopiaCifrata.elenco(in: foto) }
        do { _ = try CopiaCifrata.apribile(voci[0], in: scelta, chiave: ChiaveCopie(CodiceRecupero())).archivio(); fatalError() } catch ChiaveCopie.Errore.altroCodice {}
        let copia = CopiaCifrata.apribile(voci[0], in: scelta, chiave: chiave), archivio = try copia.archivio()
        try esigi(archivio.creatoIl == g.aggiungendo(giorni: 4) && archivio.movimenti.count == ctx.fetchCount(FetchDescriptor<Movimento>()))
        let nomiFoto = archivio.scontrini.compactMap(\.foto)
        try esigi(nomiFoto.count == 5 && copia.scarica!(nomiFoto, { _ in }) == 0)

        // Lo script Python, in un ambiente pulito, deve ottenere gli stessi byte. Lanciato come dice il LEGGIMI, senza «-I»: chi può scrivere nella
        // cartella ci ha messo moduli suoi, che Python prenderebbe al posto dei veri, e un file che per nome viene dopo tutti
        for modulo in ["os", "getpass", "hashlib", "hmac", "json", "pathlib", "zlib"] { try Data("raise SystemExit('modulo di un altro')".utf8).write(to: radice.appending(path: modulo + ".py")) }
        let intruso = dati.appending(path: "bilancio-\u{1B}[2J.enc")
        try Data("x".utf8).write(to: intruso)
        func enorme(_ file: URL) throws {   // APFS non occupa spazio finché non ci si scrive
            let f = try FileHandle(forWritingTo: file)
            try f.truncate(atOffset: 3_000_000_000)
            try f.close()
        }
        for python in ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"] where fm.isExecutableFile(atPath: python) {
            func apri(_ codice: String, _ argomenti: [String] = []) throws -> (esito: Int32, testo: String) {
                let p = Process(), entrata = Pipe(), uscita = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = ["-i", "HOME=" + casa.path, "PATH=/usr/bin:/bin", "PYTHONIOENCODING=utf-8", python, radice.appending(path: "decifra.py").path] + argomenti
                p.standardInput = entrata; p.standardOutput = uscita; p.standardError = uscita
                try p.run()
                entrata.fileHandleForWriting.write(Data((codice + "\n").utf8)); try entrata.fileHandleForWriting.close()
                let testo = String(decoding: uscita.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                return (p.terminationStatus, testo)
            }
            let r = try apri(codice.testo.lowercased()), fuori = casa.appending(path: "Bilancio-decifrato")
            try esigi(r.esito == 0 && Data(contentsOf: fuori.appending(path: "bilancio.json")) == BackupAperto.codifica(archivio), r.testo)
            for n in nomiFoto { try esigi(Data(contentsOf: fuori.appending(path: "foto").appending(path: n)) == copia.foto(n) && BackupAperto.nomeFoto(copia.foto(n)!) == n) }
            try esigi(apri(codice.testo, ["dati/" + prima.nome]).testo.contains(prima.nome))
            var sbagliato = codice.testo; sbagliato.removeLast(); sbagliato.append(codice.testo.last == "0" ? "1" : "0")
            try esigi(apri(sbagliato).testo.contains("battitura") && apri(CodiceRecupero().testo).testo.contains("altro codice"))
            // una foto cifrata con un altro codice e una enorme mancano, ma non fermano le altre
            let altrui = nomiFoto.sorted().prefix(2).map { foto.appending(path: $0 + ".enc") }, vere = try altrui.map { try Data(contentsOf: $0) }
            try ChiaveCopie(CodiceRecupero()).sigilla(Data("x".utf8), nome: "foto/" + altrui[0].lastPathComponent).write(to: altrui[0])
            try enorme(altrui[1])
            try esigi(apri(codice.testo).testo.contains("3 foto (2 mancanti"))
            for (f, v) in zip(altrui, vere) { try v.write(to: f) }
            try fm.removeItem(at: fuori)
        }
        try fm.removeItem(at: intruso)

        // un altro ha messo file enormi col nome giusto: non si caricano in memoria, e le istruzioni si riscrivono
        try enorme(radice.appending(path: "LEGGIMI.txt"))
        let quinta = try CopiaCifrata.scrivi(container, in: scelta, chiave: chiave, adesso: g.aggiungendo(giorni: 5))
        try esigi(Data(contentsOf: radice.appending(path: "LEGGIMI.txt")) == Data(LeggimiCopie.testo.utf8))
        try enorme(dati.appending(path: quinta.nome))
        do { _ = try CopiaCifrata.apribile(CopiaCifrata.elenco(in: scelta)[0], in: scelta, chiave: chiave).archivio(); fatalError() } catch let e as CocoaError { esigi(e.code == .fileReadTooLarge) }

        // guasti: due foto scambiate, una rovinata, una mancante. Il resto si ripristina, e nessuno scontrino prende la foto di un altro
        let f = nomiFoto.map { foto.appending(path: $0 + ".enc") }
        try fm.moveItem(at: f[0], to: foto.appending(path: "x")); try fm.moveItem(at: f[1], to: f[0]); try fm.moveItem(at: foto.appending(path: "x"), to: f[1])
        try Data().write(to: f[2])
        try fm.removeItem(at: f[3])
        esigi((0..<4).allSatisfy { copia.foto(nomiFoto[$0]) == nil } && copia.foto(nomiFoto[4]) != nil)
        try Backup.prepara(archivio, foto: copia.foto)
        try Backup.applicaRipristinoInSospeso()
        let tornati = ModelContext(try Persistenza.apri(Persistenza.cartella))
        try esigi(tornati.fetchCount(FetchDescriptor<Movimento>()) == archivio.movimenti.count && tornati.fetch(FetchDescriptor<Scontrino>()).filter { $0.immagine != nil }.count == 1)
        // un file di dati vecchio rinominato come se fosse il più recente non si apre
        try fm.copyItem(at: dati.appending(path: nomi(dati)[0]), to: dati.appending(path: "bilancio-2030-01-01-000000.enc"))
        do { _ = try CopiaCifrata.apribile(CopiaCifrata.elenco(in: scelta)[0], in: scelta, chiave: chiave).archivio(); fatalError() } catch ChiaveCopie.Errore.rovinato {}
        // cartella che non si può scrivere: errore, e le copie di prima restano
        let restano = nomi(dati)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dati.path)
        lancia("cartella non scrivibile") { _ = try CopiaCifrata.scrivi(container, in: scelta, chiave: chiave) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dati.path)
        esigi(nomi(dati) == restano)
        print("CopiaCifrata: scrittura, rilettura, guasti e script Python OK")
    }

    private static func cartellaDelleCopie() throws {
        let casa = try cartella("scelta"), a = casa.appending(path: "Prima", directoryHint: .isDirectory), b = casa.appending(path: "Dopo", directoryHint: .isDirectory)
        defer { CopiaCifrata.dimentica(); try? fm.removeItem(at: casa) }
        lancia("nessuna cartella scelta") { _ = try CopiaCifrata.cartellaRicordata() }
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try CopiaCifrata.ricorda(a)
        try fm.moveItem(at: a, to: b)
        try esigi(CopiaCifrata.cartellaRicordata().lastPathComponent == "Dopo", "rinominata: si continua a scrivere lì")
        let cestino = casa.appending(path: ".Trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: cestino, withIntermediateDirectories: true)
        try fm.moveItem(at: b, to: cestino.appending(path: "Dopo"))
        do { _ = try CopiaCifrata.cartellaRicordata(); fatalError() } catch CopiaCifrata.Errore.nelCestino {}
        try fm.removeItem(at: cestino)
        do { _ = try CopiaCifrata.cartellaRicordata(); fatalError() } catch CopiaCifrata.Errore.cartellaSparita {}
        esigi(CopiaCifrata.nome(URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Soldi/Copie")) == "iCloud Drive › Soldi › Copie")

        // fuori dal backup del telefono, e di nuovo dentro
        try fm.createDirectory(at: Backup.cartellaBackup, withIntermediateDirectories: true)
        try fm.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        for fuori in [true, false] {
            Thread.sleep(forTimeInterval: 0.05)   // sul Mac due cambi a meno di 5 ms si sovrappongono; nell'app si imposta una volta per avvio
            Persistenza.escludiDalBackup(fuori)
            Thread.sleep(forTimeInterval: 0.05)
            for c in [URL.applicationSupportDirectory, Backup.cartellaBackup] { try esigi(URL(fileURLWithPath: c.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == fuori, "\(c.path) \(fuori)") }
        }
        print("Cartella delle copie: rinominata, nel Cestino, sparita; esclusione dal backup OK")
    }

    /// Spenta è un suggerimento, ferma o vecchia è un problema. Chi non ha ancora dati non viene disturbato.
    private static func avvisiDelleCopie() async throws {
        let container = try ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)), ctx = container.mainContext
        let copia = CopiaAutomatica.unica, oggi = Date(), scelta = try cartella("avvisi"), memoria = UserDefaults.standard
        defer { copia.disattiva(); copia.dimenticaUltima(); try? fm.removeItem(at: scelta) }
        esigi(copia.avvisi(in: ctx).isEmpty)
        try movimenti(1, in: container)
        esigi(copia.avvisi(in: ctx).map(\.id) == ["copia-spenta"] && copia.avvisi(in: ctx)[0].gravita == .daGuardare)
        try copia.attiva(in: scelta)
        esigi(copia.avvisi(in: ctx).isEmpty && !copia.recente())
        // il codice non è nel Portachiavi (succede togliendo il codice dell'iPhone): la copia si ferma e lo dice, senza scrivere nulla
        await copia.esegui(da: container)
        esigi(copia.avvisi(in: ctx).map(\.id) == ["copia-ferma"] && copia.avvisi(in: ctx)[0].gravita == .problema && copia.ultima == nil)
        try esigi(fm.contentsOfDirectory(atPath: scelta.path).isEmpty)
        // si cambia cartella mentre la copia sta scrivendo nell'altra: in quella nuova non c'è ancora nulla, e non si deve dire di sì
        let altra = try cartella("altra"), fatta = CopiaCifrata.Scritta(nome: "bilancio-2027-01-03-091230.enc", impronta: "x")
        await copia.esegui(da: container) { _, dove, _ in
            esigi(dove.lastPathComponent == scelta.lastPathComponent)
            try copia.attiva(in: altra)
            return fatta
        }
        esigi(copia.ultima == nil && copia.errore == nil && copia.cartella == altra.lastPathComponent)
        await copia.esegui(da: container) { _, dove, ultima in esigi(dove.lastPathComponent == altra.lastPathComponent && ultima == nil); return fatta }
        esigi(copia.ultima != nil && copia.avvisi(in: ctx).isEmpty)
        // riuscita oggi: tra 8 giorni è vecchia, tra 14 i dati tornano nel backup del telefono
        memoria.set(oggi, forKey: "copia.ultima"); memoria.removeObject(forKey: "copia.errore")
        esigi(!CopiaAutomatica().recente(), "una cartella che può essere sull'iPhone stesso non basta a togliere i dati dal suo backup")
        memoria.set("iCloud Drive › Bilancio", forKey: "copia.nomeCartella")
        let riletta = CopiaAutomatica()
        esigi(riletta.avvisi(in: ctx, oggi: oggi).isEmpty && riletta.avvisi(in: ctx, oggi: oggi.aggiungendo(giorni: 8)).map(\.id) == ["copia-vecchia"])
        esigi(riletta.recente(oggi: oggi.aggiungendo(giorni: 13)) && !riletta.recente(oggi: oggi.aggiungendo(giorni: 15)) && !riletta.recente(oggi: oggi.aggiungendo(giorni: -15)))
        print("Avvisi delle copie: spenta, ferma, vecchia OK")
    }

    // MARK: Pulizia, azzeramento, notifiche

    private static func pulizia() throws {
        let casa = try cartella("pulizia"), tmp = casa.appending(path: "tmp"), ricevuti = casa.appending(path: "Inbox"), arrivi = tmp.appending(path: "it.prova-Inbox")
        defer { try? fm.removeItem(at: casa) }
        for c in [arrivi, ricevuti] { try fm.createDirectory(at: c, withIntermediateDirectories: true) }
        for f in [tmp.appending(path: "Movimenti.csv"), arrivi.appending(path: "estratto.pdf"), ricevuti.appending(path: "estratto.csv")] { try Data("x".utf8).write(to: f) }
        func restano() -> [String] { (fm.enumerator(at: casa, includingPropertiesForKeys: [.isRegularFileKey])!.allObjects as! [URL]).filter { !$0.hasDirectoryPath }.map(\.lastPathComponent).sorted() }
        // un documento appena arrivato può essere quello che ha aperto l'app: si legge dopo
        Persistenza.pulisci(temporanei: tmp, ricevuti: ricevuti)
        esigi(restano() == ["estratto.csv", "estratto.pdf"], "\(restano())")
        Persistenza.pulisci(temporanei: tmp, ricevuti: ricevuti, adesso: Date().addingTimeInterval(2 * 86_400))
        esigi(restano().isEmpty, "\(restano())")
        // la chiave privata lasciata nella cartella dell'app: si toglie solo se nel Portachiavi c'è già
        let pem = ricevuti.appending(path: "chiave.PEM"), altro = ricevuti.appending(path: "estratto.csv")
        for f in [pem, altro] { try Data("x".utf8).write(to: f) }
        CredenzialiEnableBanking.eliminaCopieChiave(in: ricevuti, conChiave: false)
        esigi(fm.fileExists(atPath: pem.path), "senza la chiave nel Portachiavi quella è l'unica")
        CredenzialiEnableBanking.eliminaCopieChiave(in: ricevuti, conChiave: true)
        esigi(!fm.fileExists(atPath: pem.path) && fm.fileExists(atPath: altro.path))
        print("Pulizia dei file lasciati a metà OK")
    }

    private static func azzeramento() async throws {
        let memoria = UserDefaults.standard, casella = URL.libraryDirectory.appending(path: "Casella"), inbox = URL.documentsDirectory.appending(path: "Inbox")
        let cartelle = [URL.applicationSupportDirectory, Backup.cartellaBackup, casella, inbox, .cachesDirectory]
        Arrivi.finto = ["1-A|0|1|estratto.pdf": Data("x".utf8)]
        defer { Arrivi.finto = nil; for c in cartelle { try? fm.removeItem(at: c) } }
        for c in cartelle { try fm.createDirectory(at: c, withIntermediateDirectories: true) }
        let copie: [URL]
        do {
            let c = try Persistenza.apri(Persistenza.cartella)
            try movimenti(4, in: c)
            copie = try [Backup.crea(da: c), { Thread.sleep(forTimeInterval: 1.1); return try Backup.crea(da: c) }()]
        }
        try fm.copyItem(at: Persistenza.cartella, to: .applicationSupportDirectory.appending(path: "Bilancio-prima-del-ripristino-2026-12-01-100000"))
        for f in [casella.appending(path: "busta"), inbox.appending(path: "estratto.csv"), URL.cachesDirectory.appending(path: "storico.json")] { try Data("x".utf8).write(to: f) }
        let prima = ["banche.idEliminati": ["a"], "banche.errore.x": "ko", "budget.mese": "2026-12", "bloccoFaceID": false, "fusoConti": "Europe/Rome", "copia.nomeCartella": "iCloud Drive", "copia.ultima": Date()] as [String: Any]
        for (k, v) in prima { memoria.set(v, forKey: k) }
        defer { for k in prima.keys { memoria.removeObject(forKey: k) } }

        try Azzeramento.applicaSeRichiesto()
        try esigi(conta(Persistenza.cartella) == 4, "senza richiesta non si tocca nulla")
        try JSONEncoder().encode(Azzeramento.Richiesta(tieniChiaveBanca: true, copiaDaTenere: copie[1].lastPathComponent)).write(to: Azzeramento.richiesta)
        // si ferma a metà (qui: un file che non si lascia cancellare): la copia da tenere c'è sempre, e riaprendo si finisce
        try fm.setAttributes([.immutable: true], ofItemAtPath: copie[0].path)
        lancia("azzeramento a metà") { try Azzeramento.applicaSeRichiesto() }
        try fm.setAttributes([.immutable: false], ofItemAtPath: copie[0].path)
        esigi(!fm.fileExists(atPath: Persistenza.cartella.path) && copieLocali().contains(copie[1].lastPathComponent))
        try Azzeramento.applicaSeRichiesto()
        for c in cartelle { let r = try fm.contentsOfDirectory(atPath: c.path); esigi(r == (c == Backup.cartellaBackup ? [copie[1].lastPathComponent] : []), "\(c.lastPathComponent): \(r)") }
        esigi(memoria.object(forKey: "banche.idEliminati") == nil && memoria.object(forKey: "banche.errore.x") == nil && memoria.object(forKey: "budget.mese") == nil)
        esigi(memoria.object(forKey: "bloccoFaceID") as? Bool == false && memoria.string(forKey: "copia.nomeCartella") != nil && memoria.object(forKey: "copia.ultima") == nil)
        esigi(Arrivi.finto?.isEmpty == true, "un estratto condiviso resta dopo aver ricominciato da zero")
        try esigi(conta(Persistenza.cartella) == 0, "si riparte da un database vuoto")
        // e dalla copia tenuta si torna indietro
        try Backup.prepara(CopiaApribile.locale(copie[1]).archivio()) { _ in nil }
        try Backup.applicaRipristinoInSospeso()
        try esigi(conta(Persistenza.cartella) == 4)
        // l'orologio era avanti di anni e ci sono quattro copie di allora: quella appena fatta, l'unica che resta, non deve sparire
        for i in 1...4 { try fm.copyItem(at: Backup.elenco()[0], to: Backup.cartellaBackup.appending(path: "Bilancio-2099-01-0\(i)-000000")) }
        try await Azzeramento.prepara(da: Persistenza.apri(Persistenza.cartella), tieniChiaveBanca: true)
        try Azzeramento.applicaSeRichiesto()
        try esigi(Backup.elenco().count == 1 && CopiaApribile.locale(Backup.elenco()[0]).archivio().movimenti.count == 4, "\(copieLocali())")
        print("Ricomincia da zero: cancella tutto tranne la copia e le scelte OK")
    }

    private static func notifiche() {
        func g(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date { calendario.date(from: DateComponents(year: 2027, month: m, day: d, hour: h, minute: min))! }
        // banca scaduta e app aperta ogni giorno alla stessa ora: a ogni apertura gli avvisi si riprogrammano, ma arrivano lo stesso
        for ora in [6, 9, 10, 11, 20, 23] {
            var arrivati = 0, attesa: Date?
            for giorno in 1...28 {
                let apertura = g(2, giorno, ora)
                if let a = attesa, a <= apertura { arrivati += 1 }
                attesa = Sincronizzazione.avvisiScadenza(g(1, 20, 12), ora: apertura)[0].quando
            }
            esigi(arrivati >= 26, "aprendo alle \(ora): \(arrivati) avvisi in 28 giorni")
        }
        esigi(Sincronizzazione.avvisiScadenza(g(3, 20, 12), ora: g(3, 1, 9)).map(\.quando) == [g(3, 13, 12), g(3, 19, 12), g(3, 20, 12)])
        esigi(Sincronizzazione.avvisiScadenza(g(3, 20, 12), ora: g(3, 15, 9)).map(\.id) == ["1", "0"])
        // firma: la sera prima e la mattina stessa, mai dopo la scadenza
        esigi(ScadenzaFirma.notifiche(g(3, 20, 13), ora: g(3, 14, 9)).map(\.quando) == [g(3, 19, 20), g(3, 20, 8)])
        esigi(ScadenzaFirma.notifiche(g(3, 20, 7), ora: g(3, 14, 9)).map(\.quando) == [g(3, 19, 20)] && ScadenzaFirma.notifiche(g(3, 20, 13), ora: g(3, 21, 9)).isEmpty)
        esigi(ScadenzaFirma.avvisi(g(3, 20, 13), oggi: g(3, 17, 9)).isEmpty && ScadenzaFirma.avvisi(g(3, 20, 13), oggi: g(3, 18, 9)).first?.gravita == .daGuardare)
        esigi(ScadenzaFirma.avvisi(g(3, 20, 13), oggi: g(3, 19, 23)).first?.gravita == .problema && ScadenzaFirma.avvisi(nil).isEmpty)
        print("Notifiche: arrivano a qualunque ora si apra l'app OK")
    }

    private static func csv() {
        for (testo, atteso) in [("=HYPERLINK(\"http://x\")", "'=HYPERLINK(\"http://x\")"), ("+39 333", "'+39 333"), ("-5 EURO", "'-5 EURO"), ("@SUM(1)", "'@SUM(1)"), ("Bar = buono", "Bar = buono"), ("", ""),
                                // un a capo non deve far cominciare una riga con una formula: "\r\n" in Swift è un carattere solo
                                ("a\r\n=1+1", "a =1+1"), ("\r\n=1+1", "'=1+1"), ("a\n+39\r-5", "a +39 -5"), ("\u{2028}@x", "'@x"),
                                // davanti c'è qualcosa che non si vede
                                (" =1+1", "' =1+1"), ("\t@x", "'\t@x"), ("\u{0}=1", "'\u{0}=1"), ("\u{202E}\u{200B}+1", "'\u{202E}\u{200B}+1"), (" Bar", " Bar"), ("\u{202E}", "\u{202E}")] {
            esigi(Backup.testoCSV(testo) == atteso, "\(testo.debugDescription) → \(Backup.testoCSV(testo).debugDescription)")
        }
        esigi(Backup.campoCSV("a;b") == "\"a;b\"" && Backup.campoCSV("a\"b\r\n=1") == "\"a\"\"b\r\n=1\"")
        print("CSV senza formule OK")
    }

    /// Questo programma, lanciato con "-bloccoFaceID NO" come si potrebbe fare con l'app dal Mac: il blocco non si deve spegnere.
    private static func argomentiDiAvvio() throws {
        let p = Process(), uscita = Pipe()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["-bloccoFaceID", "NO"]
        p.standardOutput = uscita
        try p.run()
        let testo = String(decoding: uscita.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        esigi(testo == "NO, poi nulla\n", testo)
        print("Argomenti di avvio: non spengono il blocco OK")
    }
    static func conArgomenti() {
        func blocco() -> String { UserDefaults.standard.string(forKey: "bloccoFaceID") ?? "nulla" }
        let prima = blocco()
        Avvio.ignoraArgomenti()
        print("\(prima), poi \(blocco())")
    }

    /// iOS sospende l'app a metà del giro di aggiornamento e la si riapre ore dopo: chi riapre trova quel giro, interrotto, che sta ancora
    /// finendo. Deve partirne uno nuovo, e uno solo.
    private static func riapertura() async {
        defer { try? fm.removeItem(at: .applicationSupportDirectory) }
        var cominciati = 0, finiti = 0
        func giro(_: ModelContext, _: Bool) async {
            cominciati += 1
            try? await Task.sleep(for: .milliseconds(100))   // interrotto finisce subito, come una richiesta di rete
            if !Task.isCancelled { finiti += 1 }
        }
        let mattina = Task { await Avvio.esegui(giro) }
        while cominciati == 0 { await Task.yield() }
        mattina.cancel()
        // due chiamate: ne fanno una l'app che torna attiva e una il database appena aperto
        let sera = [Task { await Avvio.esegui(giro) }, Task { await Avvio.esegui(giro) }]
        for chiamata in sera { await chiamata.value }
        esigi(cominciati == 2 && finiti == 1, "cominciati \(cominciati), finiti \(finiti)")
        await Avvio.esegui(giro)
        esigi(cominciati == 2, "entro un minuto non si rifà")
        print("Avvio: riaprendo dopo un'interruzione si ricomincia OK")
    }

    /// iOS può svegliare l'app sospesa mentre il telefono è bloccato, col database ancora aperto: i file non si leggono, e una foto che non si
    /// apre chiude l'app (Core Data non dà un errore). Qui i permessi tolti alle foto fanno la parte del blocco.
    private static func telefonoBloccato() async throws {
        let casa = try cartella("bloccato"), vero = Persistenza.leggibile
        var foto: [URL] = []
        defer { Persistenza.leggibile = vero; for f in foto { chmod(f.path, 0o600) }; try? fm.removeItem(at: casa) }
        try Persistenza.apri()
        let container = try Persistenza.apri(casa), ctx = ModelContext(container), coda = CodaScontrini()
        CodaScontrini.aggiungi((0..<4).map { Data("SCONTRINO \($0)".utf8) + Data(count: 400_000) }, in: ctx)   // grandi: stanno in un file a parte
        func blocca(_ si: Bool) {
            Persistenza.leggibile = { !si }
            foto = (fm.enumerator(at: casa, includingPropertiesForKeys: nil)!.allObjects as! [URL]).filter { $0.path.contains("_EXTERNAL_DATA/") }
            for f in foto { chmod(f.path, si ? 0 : 0o600) }
        }
        // chi scatta e blocca subito, due volte sulla stessa foto: ci si ferma e si riprende da lì, senza darne la colpa alla foto
        var lette = 0
        for giro in 1...3 {
            await coda.leggi(in: ctx) { d in
                lette += 1
                if lette == 2 || lette == 3 { blocca(true) }
                return [String(decoding: d.prefix(11), as: UTF8.self)]
            }
            esigi(!coda.inCorso && foto.count == 4 && (giro == 3) == (coda.rimaste == 0), "giro \(giro): \(lette) lette, \(coda.rimaste) rimaste")
            blocca(false)
        }
        let testi = try ModelContext(container).fetch(FetchDescriptor<Scontrino>(sortBy: [SortDescriptor(\.creatoIl)])).map(\.testoOCR).joined(separator: "\n")
        esigi(testi == (0..<4).map { "SCONTRINO \($0)" }.joined(separator: "\n"), testi)   // un pezzo dopo l'altro: è uno scontrino solo
        // bloccato mentre si salvano le foto appena scattate: si aspetta, non si perdono
        blocca(true)
        async let perse = coda.accoda(1, in: ctx) { _ in Data("SCONTRINO 4".utf8) }
        try await Task.sleep(for: .milliseconds(50))
        esigi(coda.inCorso && CodaScontrini.daLeggere(in: ctx) == 0)
        blocca(false)
        let quante = await perse
        esigi(quante == 0 && CodaScontrini.daLeggere(in: ctx) == 1, "\(quante) perse")
        // svegliata in sottofondo: niente lavori
        blocca(true)
        var partito = false
        await Avvio.esegui(presente: false) { _, _ in partito = true }
        esigi(!partito && (try? Persistenza.apri()) == nil, "lavori col telefono bloccato")
        print("Telefono bloccato: niente lavori in sottofondo, le foto aspettano OK")
    }
}
