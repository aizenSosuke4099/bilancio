import CryptoKit
import Foundation
import SwiftData

/// Tutti i dati in un formato aperto, leggibile da qualsiasi sistema: un JSON (descritto in `LeggimiCopie`) e le foto degli scontrini, una
/// per file. È il contenuto sia delle copie sul telefono sia di quelle cifrate. Lavora fuori dal main actor, con un contesto suo.
nonisolated enum BackupAperto {
    static let fileDati = "bilancio.json"
    static let cartellaFoto = "foto"

    // MARK: Formato (versione 1)
    // I campi aggiunti dopo sono facoltativi: così si leggono ancora i backup fatti con le versioni precedenti.

    struct Archivio: Codable {
        var formato = "bilancio-backup"
        var versione = 1
        var creatoIl = Date()
        var conti: [ContoJ] = []
        var categorie: [CategoriaJ] = []
        var movimenti: [MovimentoJ] = []
        var ricorrenze: [RicorrenzaJ] = []
        var scontrini: [ScontrinoJ] = []
        var righeScontrino: [RigaJ] = []
        var prodotti: [ProdottoJ] = []
        var regoleApprese: [RegolaJ] = []
        var strumenti: [StrumentoJ] = []
        var operazioni: [OperazioneJ] = []
        var valutazioni: [ValutazioneJ] = []
        var pianiPAC: [PianoJ] = []
        var allocazioniPAC: [AllocazioneJ] = []
        var snapshotPatrimonio: [SnapshotJ] = []
        var connessioniBanca: [ConnessioneJ] = []
        var profiliImport: [ProfiloJ] = []
        var obiettivi: [ObiettivoJ]?
        var dichiarazioni: [DichiarazioneJ]?
        var importazioni: [ImportazioneJ]?
        /// Id delle transazioni di banca/estratto eliminate dall'utente: dopo un ripristino non devono ricomparire.
        var idEliminati: [String]?

        /// Le copie fatte sull'iPhone dalla prima versione perdevano i legami (vedi `archivio(_:foto:)`), e rimetterle a posto non si può. Qualche
        /// movimento della banca senza conto è normale, se l'utente ne ha eliminato uno; la maggior parte no.
        var rovinata: Bool {
            let banca = movimenti.filter { $0.idEsterno.map { !$0.hasPrefix("costo-cambio:") } ?? false }
            return banca.filter { $0.conto == nil }.count * 2 > banca.count
        }
    }

    struct ContoJ: Codable {
        var id, nome, tipo, istituto, valuta: String
        var saldoIniziale: Double
        var saldoBanca: Double?, saldoBancaData: Date?, tassoAnnuo: Double?
        var ebAccountUid: String?, iban: String?, ebImpronta: String?, intestatario: String?
        var saldoInizialeData: Date?, ebImpronte: [String]?, ultimaSync: Date?
        var paese: String?, sostitutoImposta: String?, quota: Double?, nomiWallet: [String]?
        var coloreHex: String, ordine: Int, archiviato: Bool
    }
    struct CategoriaJ: Codable {
        var id, nome, icona, coloreHex, tipo: String
        var budgetMensile: Double?, budgetAutomatico: Bool?, detraibile: Bool, ordine: Int, chiave: String?
    }
    struct MovimentoJ: Codable {
        var id: String, data: Date, importo: Double
        var importoOriginale: Double?, valutaOriginale: String?, cambioStorico: Bool?
        var tipo, titolo, nota, descrizioneOriginale, stato, origine: String
        var idEsterno: String?, creatoIl: Date
        var conto: String?, categoria: String?, ricorrenza: String?
        var sottocategoria: String?, chiave: String?, fonte: String?, mcc: String?, ibanControparte: String?, codiceOperazione: String?
        var quotaAltri: Double?, rimborsato: Double?, voceFiscale: String?, importoFiscale: Double?, personaFiscale: String?, rimborsoDi: String?
        /// Il JSON della banca, come testo.
        var datiBanca: String?, coppia: String?, importazione: String?
        var carburante: String?, prezzoUnitario: Double?
    }
    struct RicorrenzaJ: Codable {
        var id, nome: String, importo: Double, tipo: String, giorno, ogniMesi: Int, attiva: Bool
        var ultimaGenerazione: Date?, conto: String?, categoria: String?
        var automatica: Bool?, ignorata: Bool?, importoVariabile: Bool?, chiave: String?, sottocategoria: String?, rincaroNotificato: Date?, saltata: Date?
    }
    struct ScontrinoJ: Codable {
        var id, negozio, indirizzo, partitaIva: String, data: Date, totale: Double
        /// Nome del file in foto/ (nil = senza foto).
        var foto: String?
        var testoOCR: String, creatoIl: Date, movimento: String?
        var stato: String?, valuta: String?, conCodiceFiscale: Bool?
    }
    struct RigaJ: Codable {
        var id, testo: String, quantita, prezzoUnitario, totale: Double, ordine: Int
        var scontrino: String?, categoria: String?, prodotto: String?, sottocategoria: String?, tipoFiscale: String?
    }
    struct ProdottoJ: Codable {
        var id, nome, unita: String, formato: Double?, categoria: String?, sottocategoria: String?
    }
    struct RegolaJ: Codable {
        var id, chiave, ambito: String, categoria: String?, tipo: String?, nomeProdotto: String?, titolo: String?
        var utilizzi: Int, aggiornataIl: Date, sottocategoria: String?, proposta: Bool?
    }
    struct StrumentoJ: Codable {
        var id, nome, isin: String, ticker: String?, tipo, piattaforma, valuta: String
        var ultimoPrezzo: Double?, ultimoPrezzoData: Date?, valoreManuale: Bool
        var cedola: Double?, scadenza: Date?, fondoPensioneItaliano, archiviato: Bool, creatoIl: Date
        var paese: String?, sostitutoImposta: String?
    }
    struct OperazioneJ: Codable {
        var id: String, data: Date, tipo: String, quote, prezzo, importo, commissioni, cambioEUR: Double, nota: String
        var strumento: String?, movimento: String?, natura: String?
    }
    struct ValutazioneJ: Codable {
        var id: String, data: Date, valore: Double, strumento: String?
    }
    struct PianoJ: Codable {
        var id, nome, piattaforma: String, importoMensile: Double, giorno: Int, attivo: Bool
        var ultimaGenerazione: Date?, conto: String?
    }
    struct AllocazioneJ: Codable {
        var id: String, percentuale: Double, validaDal: Date, piano: String?, strumento: String?
    }
    struct SnapshotJ: Codable {
        var id: String, mese: Date, liquidita, investimenti: Double, aggiornatoIl: Date
    }
    struct ConnessioneJ: Codable {
        var id, banca, paese, sessionId: String, scadenza: Date, ultimaSync: Date?, accountUids: [String]
    }
    struct ProfiloJ: Codable {
        var id, nome, firmaIntestazione, separatore: String, righeDaSaltare, colData, colDescrizione: Int
        var colImporto: Int?, colAddebito: Int?, colAccredito: Int?
        var formatoData: String, virgolaDecimale, invertiSegno: Bool, conto: String?, ultimaImportazione: Date?
    }
    struct ObiettivoJ: Codable {
        var id, nome, icona, coloreHex: String, importo: Double, scadenza: Date?, iniziale: Double, ordine: Int
        var creatoIl: Date, raggiuntoIl: Date?, conto: String?
    }
    struct DichiarazioneJ: Codable {
        /// `dati`: il JSON di `DatiFiscali`, come testo.
        var id: String, anno: Int, dati: String, aggiornataIl: Date
    }
    struct ImportazioneJ: Codable {
        var id, codice, nomeFile: String, dal, al: Date, righe: Int, totale: Double, saldoFinale: Double?, data: Date, conto: String?
    }

    // MARK: Scrittura

    /// C'è qualcosa da perdere. Di un database appena nato non si fanno copie: prenderebbero il posto di quelle buone.
    static func haDati(_ ctx: ModelContext) throws -> Bool {
        try ctx.fetchCount(FetchDescriptor<Movimento>()) + ctx.fetchCount(FetchDescriptor<Scontrino>()) + ctx.fetchCount(FetchDescriptor<Strumento>()) > 0
    }

    /// Tutto ciò che è salvato nel database. Un errore di lettura si lancia: un elenco vuoto al suo posto darebbe una copia che sembra
    /// buona. Le foto passano una alla volta da `foto(dati, nome)`; il nome è l'impronta del contenuto, quindi la stessa foto ha
    /// sempre lo stesso nome e si può scrivere una volta sola.
    static func archivio(_ container: ModelContainer, foto: (Data, String) throws -> Void) throws -> Archivio {
        // l'app intanto si può usare: se un salvataggio arriva a metà lettura si rilegge tutto. Dopo tre volte non è una coincidenza ma
        // un legame verso qualcosa che nel database non c'è: si va avanti, altrimenti non si farebbero mai più copie
        for _ in 1...2 { if let a = try leggi(ModelContext(container), completo: true, foto: foto) { return a } }
        return try leggi(ModelContext(container), completo: false, foto: foto)!
    }

    /// nil se `completo` e, mentre si leggeva, qualcuno ha cambiato i dati.
    private static func leggi(_ ctx: ModelContext, completo: Bool, foto: (Data, String) throws -> Void) throws -> Archivio? {
        func tutti<T: PersistentModel>(_: T.Type) throws -> [T] { try ctx.fetch(FetchDescriptor<T>()) }
        let conti = try tutti(Conto.self), categorie = try tutti(Categoria.self), movimenti = try tutti(Movimento.self)
        let ricorrenze = try tutti(Ricorrenza.self), scontrini = try tutti(Scontrino.self), righe = try tutti(RigaScontrino.self)
        let prodotti = try tutti(Prodotto.self), regole = try tutti(RegolaAppresa.self), strumenti = try tutti(Strumento.self)
        let operazioni = try tutti(Operazione.self), valutazioni = try tutti(Valutazione.self), piani = try tutti(PianoPAC.self)
        let allocazioni = try tutti(AllocazionePAC.self), snapshot = try tutti(SnapshotPatrimonio.self)
        let connessioni = try tutti(ConnessioneBanca.self), profili = try tutti(ProfiloImport.self)
        let obiettivi = try tutti(Obiettivo.self), dichiarazioni = try tutti(Dichiarazione.self), importazioni = try tutti(Importazione.self)

        // Id leggibili e stabili dentro il file: "conto-1", "movimento-42"… Si parte da `persistentModelID` e mai dall'indirizzo dell'oggetto:
        // nell'app ottimizzata un elenco già usato si libera subito, il conto di un movimento torna con un indirizzo nuovo, e il vecchio è già
        // di qualcun altro. La copia avrebbe legami persi o scambiati
        var ids: [PersistentIdentifier: String] = [:]
        func numera(_ lista: [any PersistentModel], _ prefisso: String) {
            for (i, o) in lista.enumerated() { ids[o.persistentModelID] = "\(prefisso)-\(i + 1)" }
        }
        numera(conti, "conto"); numera(categorie, "categoria"); numera(movimenti, "movimento"); numera(ricorrenze, "ricorrenza")
        numera(scontrini, "scontrino"); numera(righe, "riga"); numera(prodotti, "prodotto"); numera(regole, "regola")
        numera(strumenti, "strumento"); numera(operazioni, "operazione"); numera(valutazioni, "valutazione"); numera(piani, "piano")
        numera(allocazioni, "allocazione"); numera(snapshot, "snapshot"); numera(connessioni, "connessione"); numera(profili, "profilo")
        numera(obiettivi, "obiettivo"); numera(dichiarazioni, "dichiarazione"); numera(importazioni, "importazione")
        func id(_ o: any PersistentModel) -> String { ids[o.persistentModelID]! }
        var cambiati = false
        func rif(_ o: (any PersistentModel)?) -> String? {
            guard let o else { return nil }
            let suo = ids[o.persistentModelID]
            if suo == nil { cambiati = true }
            return suo
        }

        var a = Archivio()
        a.conti = conti.map { ContoJ(id: id($0), nome: $0.nome, tipo: $0.tipoRaw, istituto: $0.istituto, valuta: $0.valuta,
                                     saldoIniziale: $0.saldoIniziale, saldoBanca: $0.saldoBanca, saldoBancaData: $0.saldoBancaData,
                                     tassoAnnuo: $0.tassoAnnuo, ebAccountUid: $0.ebAccountUid, iban: $0.iban,
                                     ebImpronta: $0.ebImpronta, intestatario: $0.intestatario, saldoInizialeData: $0.saldoInizialeData,
                                     ebImpronte: $0.ebImpronte, ultimaSync: $0.ultimaSync, paese: $0.paese, sostitutoImposta: $0.sostitutoImposta, quota: $0.quota, nomiWallet: $0.nomiWallet,
                                     coloreHex: $0.coloreHex, ordine: $0.ordine, archiviato: $0.archiviato) }
        a.categorie = categorie.map { CategoriaJ(id: id($0), nome: $0.nome, icona: $0.icona, coloreHex: $0.coloreHex, tipo: $0.tipoRaw,
                                                 budgetMensile: $0.budgetMensile, budgetAutomatico: $0.budgetAutomatico, detraibile: $0.detraibile, ordine: $0.ordine, chiave: $0.chiave) }
        a.movimenti = movimenti.map { MovimentoJ(id: id($0), data: $0.data, importo: $0.importo, importoOriginale: $0.importoOriginale,
                                                 valutaOriginale: $0.valutaOriginale, cambioStorico: $0.cambioStorico, tipo: $0.tipoRaw, titolo: $0.titolo, nota: $0.nota,
                                                 descrizioneOriginale: $0.descrizioneOriginale, stato: $0.statoRaw, origine: $0.origineRaw,
                                                 idEsterno: $0.idEsterno, creatoIl: $0.creatoIl,
                                                 conto: rif($0.conto), categoria: rif($0.categoria), ricorrenza: rif($0.ricorrenza),
                                                 sottocategoria: $0.sottocategoria, chiave: $0.chiave, fonte: $0.fonteRaw, mcc: $0.mcc,
                                                 ibanControparte: $0.ibanControparte, codiceOperazione: $0.codiceOperazione, quotaAltri: $0.quotaAltri,
                                                 rimborsato: $0.rimborsato, voceFiscale: $0.voceFiscale, importoFiscale: $0.importoFiscale, personaFiscale: $0.personaFiscale, rimborsoDi: rif($0.rimborsoDi),
                                                 datiBanca: $0.datiBanca.map { String(decoding: $0, as: UTF8.self) }, coppia: $0.coppia, importazione: $0.importazione,
                                                 carburante: rif($0.carburante), prezzoUnitario: $0.prezzoUnitario) }
        a.ricorrenze = ricorrenze.map { RicorrenzaJ(id: id($0), nome: $0.nome, importo: $0.importo, tipo: $0.tipoRaw, giorno: $0.giorno,
                                                    ogniMesi: $0.ogniMesi, attiva: $0.attiva, ultimaGenerazione: $0.ultimaGenerazione,
                                                    conto: rif($0.conto), categoria: rif($0.categoria), automatica: $0.automatica, ignorata: $0.ignorata,
                                                    importoVariabile: $0.importoVariabile, chiave: $0.chiave, sottocategoria: $0.sottocategoria,
                                                    rincaroNotificato: $0.rincaroNotificato, saltata: $0.saltata) }
        a.scontrini = try scontrini.map { s in
            // Il telefono si sta bloccando: tra dieci secondi le foto non si aprono più, e Core Data non dà un errore, chiude l'app
            try Task.checkCancellation()
            // Un contesto usa e getta per foto: quello principale le terrebbe tutte in memoria fino alla fine. Con una ricerca e non con
            // model(for:), che chiude l'app se nel frattempo l'utente ha eliminato lo scontrino.
            let questo = s.persistentModelID
            let nome: String? = try autoreleasepool {
                let trovato = try ModelContext(ctx.container).fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.persistentModelID == questo })).first
                if trovato == nil { cambiati = true }
                guard let dati = trovato?.immagine else { return nil }
                let nome = nomeFoto(dati)
                try foto(dati, nome)
                return nome
            }
            return ScontrinoJ(id: id(s), negozio: s.negozio, indirizzo: s.indirizzo, partitaIva: s.partitaIva, data: s.data, totale: s.totale,
                              foto: nome, testoOCR: s.testoOCR, creatoIl: s.creatoIl, movimento: rif(s.movimento),
                              stato: s.statoRaw, valuta: s.valuta, conCodiceFiscale: s.conCodiceFiscale)
        }
        a.righeScontrino = righe.map { RigaJ(id: id($0), testo: $0.testo, quantita: $0.quantita, prezzoUnitario: $0.prezzoUnitario,
                                             totale: $0.totale, ordine: $0.ordine, scontrino: rif($0.scontrino),
                                             categoria: rif($0.categoria), prodotto: rif($0.prodotto), sottocategoria: $0.sottocategoria, tipoFiscale: $0.tipoFiscale) }
        a.prodotti = prodotti.map { ProdottoJ(id: id($0), nome: $0.nome, unita: $0.unita, formato: $0.formato, categoria: rif($0.categoria), sottocategoria: $0.sottocategoria) }
        a.regoleApprese = regole.map { RegolaJ(id: id($0), chiave: $0.chiave, ambito: $0.ambitoRaw, categoria: rif($0.categoria), tipo: $0.tipoRaw,
                                               nomeProdotto: $0.nomeProdotto, titolo: $0.titolo, utilizzi: $0.utilizzi, aggiornataIl: $0.aggiornataIl, sottocategoria: $0.sottocategoria, proposta: $0.proposta) }
        a.strumenti = strumenti.map { StrumentoJ(id: id($0), nome: $0.nome, isin: $0.isin, ticker: $0.ticker, tipo: $0.tipoRaw,
                                                 piattaforma: $0.piattaforma, valuta: $0.valuta, ultimoPrezzo: $0.ultimoPrezzo,
                                                 ultimoPrezzoData: $0.ultimoPrezzoData, valoreManuale: $0.valoreManuale, cedola: $0.cedola,
                                                 scadenza: $0.scadenza, fondoPensioneItaliano: $0.fondoPensioneItaliano,
                                                 archiviato: $0.archiviato, creatoIl: $0.creatoIl, paese: $0.paese, sostitutoImposta: $0.sostitutoImposta) }
        a.operazioni = operazioni.map { OperazioneJ(id: id($0), data: $0.data, tipo: $0.tipoRaw, quote: $0.quote, prezzo: $0.prezzo,
                                                    importo: $0.importo, commissioni: $0.commissioni, cambioEUR: $0.cambioEUR, nota: $0.nota,
                                                    strumento: rif($0.strumento), movimento: rif($0.movimento), natura: $0.natura) }
        a.valutazioni = valutazioni.map { ValutazioneJ(id: id($0), data: $0.data, valore: $0.valore, strumento: rif($0.strumento)) }
        a.pianiPAC = piani.map { PianoJ(id: id($0), nome: $0.nome, piattaforma: $0.piattaforma, importoMensile: $0.importoMensile,
                                        giorno: $0.giorno, attivo: $0.attivo, ultimaGenerazione: $0.ultimaGenerazione, conto: rif($0.conto)) }
        a.allocazioniPAC = allocazioni.map { AllocazioneJ(id: id($0), percentuale: $0.percentuale, validaDal: $0.validaDal,
                                                          piano: rif($0.piano), strumento: rif($0.strumento)) }
        a.snapshotPatrimonio = snapshot.map { SnapshotJ(id: id($0), mese: $0.mese, liquidita: $0.liquidita,
                                                        investimenti: $0.investimenti, aggiornatoIl: $0.aggiornatoIl) }
        a.connessioniBanca = connessioni.map { ConnessioneJ(id: id($0), banca: $0.banca, paese: $0.paese, sessionId: $0.sessionId,
                                                            scadenza: $0.scadenza, ultimaSync: $0.ultimaSync, accountUids: $0.accountUids) }
        a.profiliImport = profili.map { ProfiloJ(id: id($0), nome: $0.nome, firmaIntestazione: $0.firmaIntestazione, separatore: $0.separatore,
                                                 righeDaSaltare: $0.righeDaSaltare, colData: $0.colData, colDescrizione: $0.colDescrizione,
                                                 colImporto: $0.colImporto, colAddebito: $0.colAddebito, colAccredito: $0.colAccredito,
                                                 formatoData: $0.formatoData, virgolaDecimale: $0.virgolaDecimale,
                                                 invertiSegno: $0.invertiSegno, conto: rif($0.conto), ultimaImportazione: $0.ultimaImportazione) }
        a.obiettivi = obiettivi.map { ObiettivoJ(id: id($0), nome: $0.nome, icona: $0.icona, coloreHex: $0.coloreHex, importo: $0.importo, scadenza: $0.scadenza,
                                                 iniziale: $0.iniziale, ordine: $0.ordine, creatoIl: $0.creatoIl, raggiuntoIl: $0.raggiuntoIl, conto: rif($0.conto)) }
        a.dichiarazioni = dichiarazioni.map { DichiarazioneJ(id: id($0), anno: $0.anno, dati: String(decoding: $0.dati, as: UTF8.self), aggiornataIl: $0.aggiornataIl) }
        a.importazioni = importazioni.map { ImportazioneJ(id: id($0), codice: $0.codice, nomeFile: $0.nomeFile, dal: $0.dal, al: $0.al, righe: $0.righe,
                                                          totale: $0.totale, saldoFinale: $0.saldoFinale, data: $0.data, conto: rif($0.conto)) }

        a.idEliminati = Sincronizzazione.eliminati.sorted()
        return completo && cambiati ? nil : a
    }

    static func codifica(_ a: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        // un solo numero non finito in un movimento non deve impedire la copia di tutto il resto
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try encoder.encode(a)
    }

    /// Impronta SHA-256 del contenuto più l'estensione.
    static func nomeFoto(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() + "." + estensione(d)
    }

    private static func estensione(_ d: Data) -> String {
        let b = [UInt8](d.prefix(12))
        if b.starts(with: [0xFF, 0xD8]) { return "jpg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.count == 12, String(bytes: b[4..<12], encoding: .ascii)?.hasPrefix("ftyphei") == true { return "heic" }
        return "bin"
    }

    // MARK: Lettura

    enum Errore: LocalizedError {
        case formato
        var errorDescription: String? { String(localized: "Il file bilancio.json non è un backup di Bilancio leggibile da questa versione dell'app.") }
    }

    static func decodifica(_ dati: Data) throws -> Archivio {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        guard let a = try? decoder.decode(Archivio.self, from: dati), a.formato == "bilancio-backup", a.versione == 1 else { throw Errore.formato }
        return a
    }

    /// Ricostruisce tutti i dati dentro `ctx`, che deve essere vuoto, e salva. `foto(nome)` dà nil se la foto manca o è rovinata: lo
    /// scontrino resta senza immagine, il resto si ripristina.
    static func ricostruisci(_ a: Archivio, in ctx: ModelContext, foto: (String) throws -> Data?) throws {
        var conti: [String: Conto] = [:], categorie: [String: Categoria] = [:], movimenti: [String: Movimento] = [:]
        var ricorrenze: [String: Ricorrenza] = [:], scontrini: [String: Scontrino] = [:], prodotti: [String: Prodotto] = [:]
        var strumenti: [String: Strumento] = [:], piani: [String: PianoPAC] = [:]

        for j in a.categorie {
            let c = Categoria(nome: j.nome, icona: j.icona, coloreHex: j.coloreHex, detraibile: j.detraibile, ordine: j.ordine)
            c.tipoRaw = j.tipo; c.budgetMensile = j.budgetMensile
            c.chiave = j.chiave ?? ""
            c.budgetAutomatico = j.budgetAutomatico ?? (j.budgetMensile == nil)   // un budget scritto a mano resta tale
            ctx.insert(c); categorie[j.id] = c
        }
        for j in a.conti {
            let c = Conto(nome: j.nome, tipo: .corrente, istituto: j.istituto, saldoIniziale: j.saldoIniziale, coloreHex: j.coloreHex, ordine: j.ordine)
            c.tipoRaw = j.tipo; c.valuta = j.valuta; c.saldoBanca = j.saldoBanca; c.saldoBancaData = j.saldoBancaData
            c.tassoAnnuo = j.tassoAnnuo; c.ebAccountUid = j.ebAccountUid; c.iban = j.iban; c.archiviato = j.archiviato
            c.ebImpronta = j.ebImpronta; c.intestatario = j.intestatario; c.saldoInizialeData = j.saldoInizialeData
            c.ebImpronte = j.ebImpronte ?? []; c.ultimaSync = j.ultimaSync
            c.paese = j.paese ?? "IT"; c.sostitutoImposta = j.sostitutoImposta ?? ""; c.quota = j.quota ?? 1
            c.nomiWallet = j.nomiWallet ?? []
            ctx.insert(c); conti[j.id] = c
        }
        for j in a.prodotti {
            let p = Prodotto(nome: j.nome, unita: j.unita, formato: j.formato)
            p.sottocategoria = j.sottocategoria ?? ""
            ctx.insert(p); p.categoria = j.categoria.flatMap { categorie[$0] }; prodotti[j.id] = p
        }
        for j in a.regoleApprese {
            let r = RegolaAppresa(chiave: j.chiave, ambito: .rigaScontrino)
            r.ambitoRaw = j.ambito; r.tipoRaw = j.tipo; r.nomeProdotto = j.nomeProdotto; r.titolo = j.titolo
            r.utilizzi = j.utilizzi; r.aggiornataIl = j.aggiornataIl; r.sottocategoria = j.sottocategoria ?? ""; r.proposta = j.proposta ?? false
            ctx.insert(r); r.categoria = j.categoria.flatMap { categorie[$0] }
        }
        for j in a.ricorrenze {
            let r = Ricorrenza(nome: j.nome, importo: j.importo, tipo: .spesa, giorno: j.giorno, ogniMesi: j.ogniMesi)
            r.tipoRaw = j.tipo; r.attiva = j.attiva; r.ultimaGenerazione = j.ultimaGenerazione
            r.automatica = j.automatica ?? false; r.ignorata = j.ignorata ?? false; r.importoVariabile = j.importoVariabile ?? false; r.rincaroNotificato = j.rincaroNotificato; r.saltata = j.saltata
            r.chiave = j.chiave ?? ""; r.sottocategoria = j.sottocategoria ?? ""
            ctx.insert(r); r.conto = j.conto.flatMap { conti[$0] }; r.categoria = j.categoria.flatMap { categorie[$0] }
            ricorrenze[j.id] = r
        }
        for j in a.movimenti {
            let m = Movimento(data: j.data, importo: j.importo, tipo: .spesa, titolo: j.titolo, origine: .manuale)
            m.importoOriginale = j.importoOriginale; m.valutaOriginale = j.valutaOriginale; m.cambioStorico = j.cambioStorico ?? false
            m.tipoRaw = j.tipo; m.nota = j.nota; m.descrizioneOriginale = j.descrizioneOriginale
            m.statoRaw = j.stato; m.origineRaw = j.origine; m.idEsterno = j.idEsterno; m.creatoIl = j.creatoIl
            m.sottocategoria = j.sottocategoria ?? ""; m.chiave = j.chiave ?? ""; m.fonteRaw = j.fonte ?? ""
            m.mcc = j.mcc; m.ibanControparte = j.ibanControparte; m.codiceOperazione = j.codiceOperazione
            m.quotaAltri = j.quotaAltri; m.rimborsato = j.rimborsato ?? 0; m.voceFiscale = j.voceFiscale ?? ""
            m.importoFiscale = j.importoFiscale; m.personaFiscale = j.personaFiscale ?? ""
            m.datiBanca = j.datiBanca.map { Data($0.utf8) }; m.coppia = j.coppia ?? ""; m.importazione = j.importazione ?? ""
            ctx.insert(m)
            m.conto = j.conto.flatMap { conti[$0] }; m.categoria = j.categoria.flatMap { categorie[$0] }
            m.ricorrenza = j.ricorrenza.flatMap { ricorrenze[$0] }
            m.carburante = j.carburante.flatMap { prodotti[$0] }; m.prezzoUnitario = j.prezzoUnitario
            movimenti[j.id] = m
        }
        for j in a.movimenti { if let spesa = j.rimborsoDi { movimenti[j.id]?.rimborsoDi = movimenti[spesa] } }
        for j in a.scontrini {
            let s = Scontrino(negozio: j.negozio, data: j.data, totale: j.totale)
            s.indirizzo = j.indirizzo; s.partitaIva = j.partitaIva; s.testoOCR = j.testoOCR; s.creatoIl = j.creatoIl
            s.statoRaw = j.stato ?? ""; s.valuta = j.valuta ?? "EUR"; s.conCodiceFiscale = j.conCodiceFiscale ?? false
            // solo il nome del file: un percorso scritto nel JSON non deve far leggere altro
            s.immagine = try j.foto.flatMap { try foto(($0 as NSString).lastPathComponent) }
            ctx.insert(s); s.movimento = j.movimento.flatMap { movimenti[$0] }
            scontrini[j.id] = s
        }
        for j in a.righeScontrino {
            let r = RigaScontrino(testo: j.testo, quantita: j.quantita, prezzoUnitario: j.prezzoUnitario, totale: j.totale, ordine: j.ordine)
            r.sottocategoria = j.sottocategoria ?? ""; r.tipoFiscale = j.tipoFiscale ?? ""
            ctx.insert(r)
            r.scontrino = j.scontrino.flatMap { scontrini[$0] }; r.categoria = j.categoria.flatMap { categorie[$0] }
            r.prodotto = j.prodotto.flatMap { prodotti[$0] }
        }
        for j in a.strumenti {
            let s = Strumento(nome: j.nome, isin: j.isin, tipo: .etf, piattaforma: j.piattaforma, valuta: j.valuta)
            s.tipoRaw = j.tipo; s.ticker = j.ticker; s.ultimoPrezzo = j.ultimoPrezzo; s.ultimoPrezzoData = j.ultimoPrezzoData
            s.valoreManuale = j.valoreManuale; s.cedola = j.cedola; s.scadenza = j.scadenza
            s.fondoPensioneItaliano = j.fondoPensioneItaliano; s.archiviato = j.archiviato; s.creatoIl = j.creatoIl
            s.paese = j.paese ?? "IT"; s.sostitutoImposta = j.sostitutoImposta ?? ""
            ctx.insert(s); strumenti[j.id] = s
        }
        for j in a.operazioni {
            let o = Operazione(data: j.data, tipo: .acquisto, quote: j.quote, prezzo: j.prezzo, importo: j.importo,
                               commissioni: j.commissioni, cambioEUR: j.cambioEUR)
            o.tipoRaw = j.tipo; o.nota = j.nota; o.natura = j.natura ?? ""
            ctx.insert(o); o.strumento = j.strumento.flatMap { strumenti[$0] }; o.movimento = j.movimento.flatMap { movimenti[$0] }
        }
        for j in a.valutazioni {
            let v = Valutazione(data: j.data, valore: j.valore)
            ctx.insert(v); v.strumento = j.strumento.flatMap { strumenti[$0] }
        }
        for j in a.pianiPAC {
            let p = PianoPAC(nome: j.nome, piattaforma: j.piattaforma, importoMensile: j.importoMensile, giorno: j.giorno)
            p.attivo = j.attivo; p.ultimaGenerazione = j.ultimaGenerazione
            ctx.insert(p); p.conto = j.conto.flatMap { conti[$0] }; piani[j.id] = p
        }
        for j in a.allocazioniPAC {
            let al = AllocazionePAC(percentuale: j.percentuale, validaDal: j.validaDal)
            ctx.insert(al); al.piano = j.piano.flatMap { piani[$0] }; al.strumento = j.strumento.flatMap { strumenti[$0] }
        }
        for j in a.snapshotPatrimonio {
            let s = SnapshotPatrimonio(mese: j.mese, liquidita: j.liquidita, investimenti: j.investimenti)
            s.aggiornatoIl = j.aggiornatoIl
            ctx.insert(s)
        }
        for j in a.connessioniBanca {
            let c = ConnessioneBanca(banca: j.banca, sessionId: j.sessionId, scadenza: j.scadenza)
            c.paese = j.paese; c.ultimaSync = j.ultimaSync; c.accountUids = j.accountUids
            ctx.insert(c)
        }
        for j in a.profiliImport {
            let p = ProfiloImport(nome: j.nome)
            p.firmaIntestazione = j.firmaIntestazione; p.separatore = j.separatore; p.righeDaSaltare = j.righeDaSaltare
            p.colData = j.colData; p.colDescrizione = j.colDescrizione; p.colImporto = j.colImporto
            p.colAddebito = j.colAddebito; p.colAccredito = j.colAccredito; p.formatoData = j.formatoData
            p.virgolaDecimale = j.virgolaDecimale; p.invertiSegno = j.invertiSegno; p.ultimaImportazione = j.ultimaImportazione
            ctx.insert(p); p.conto = j.conto.flatMap { conti[$0] }
        }
        for j in a.obiettivi ?? [] {
            let o = Obiettivo(nome: j.nome, importo: j.importo)
            o.icona = j.icona; o.coloreHex = j.coloreHex; o.scadenza = j.scadenza; o.iniziale = j.iniziale
            o.ordine = j.ordine; o.creatoIl = j.creatoIl; o.raggiuntoIl = j.raggiuntoIl
            ctx.insert(o); o.conto = j.conto.flatMap { conti[$0] }
        }
        for j in a.dichiarazioni ?? [] {
            let d = Dichiarazione(anno: j.anno)
            d.dati = Data(j.dati.utf8); d.aggiornataIl = j.aggiornataIl
            ctx.insert(d)
        }
        for j in a.importazioni ?? [] {
            let i = Importazione(nomeFile: j.nomeFile, dal: j.dal, al: j.al, righe: j.righe, totale: j.totale, saldoFinale: j.saldoFinale, conto: nil)
            i.codice = j.codice; i.data = j.data
            ctx.insert(i); i.conto = j.conto.flatMap { conti[$0] }
        }
        try ctx.save()
    }
}
