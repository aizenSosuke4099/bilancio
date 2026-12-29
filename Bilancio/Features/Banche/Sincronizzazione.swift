import SwiftUI
import SwiftData
import UserNotifications

/// Scarica movimenti e saldi dalle banche collegate (Enable Banking). Ogni conto fa per sé: quello che dà errore non ferma gli altri.
/// Solo con l'app aperta: il database è leggibile solo a telefono sbloccato (`Persistenza`).
enum Sincronizzazione {

    /// Senza l'utente davanti le banche concedono circa 4 letture al giorno.
    static func intervallo(presente: Bool) -> TimeInterval { presente ? 30 * 60 : 6 * 3_600 }

    /// Cosa sta facendo in questo momento, per le schermate. nil = niente.
    @Observable final class Stato { var frase: String? }
    static let stato = Stato()

    private static var inCorso: Task<Void, Never>?

    /// All'apertura dell'app: salta i conti letti da poco (`intervallo`). `presente`: false se parte da un'automazione, senza l'utente davanti.
    static func sincronizzaSeServe(in context: ModelContext, presente: Bool = true) async {
        await sincronizza(in: context, forza: false, presente: presente)
    }

    /// "Sincronizza ora" e subito dopo un collegamento.
    static func sincronizzaOra(in context: ModelContext) async {
        await sincronizza(in: context, forza: true, presente: true)
        Contabilita.aggiornaSnapshot(in: context)
        try? context.save()
    }

    private static func sincronizza(in context: ModelContext, forza: Bool, presente: Bool) async {
        await inFila(aspettaIlTurno: forza) {
            defer { stato.frase = nil }
            if CredenzialiEnableBanking.complete {
                await Prezzi.scaricaCambiMancanti(in: context)   // prima dei movimenti: a 1 a 1 un cambio tra conti propri non si riconosce
                let connessioni = (try? context.fetch(FetchDescriptor<ConnessioneBanca>())) ?? []
                for c in connessioni where !Task.isCancelled && c.esiste && c.scadenza > Date() { await aggiorna(c, forza: forza, presente: presente, in: context) }
                let conti = (try? context.fetch(FetchDescriptor<Conto>())) ?? []
                await programmaNotificheScadenza(((try? context.fetch(FetchDescriptor<ConnessioneBanca>())) ?? []).filter { Collegamento.usata($0, conti) })
            }
            await Automatismi.esegui(in: context)
        }
    }

    /// Un lavoro alla volta. Chi l'ha chiesto apposta aspetta quello in corso e poi fa il suo: lo storico di una banca appena collegata si può
    /// leggere solo per circa un'ora, perderlo vorrebbe dire non averlo più. Agli altri basta che finisca quello in corso.
    static func inFila(aspettaIlTurno: Bool, _ lavoro: @escaping () async -> Void) async {
        while let altro = inCorso {
            await altro.value
            if !aspettaIlTurno { return }
        }
        let mio = Task {
            await lavoro()
            inCorso = nil
        }
        inCorso = mio
        #if os(iOS)   // strumenti/verifica.sh compila questo file anche sul Mac
        // chi chiude l'app mentre arriva lo storico non lo perde: iOS concede circa 30 secondi per finire. Scaduti ci si ferma e si
        // restituisce il tempo subito, se no iOS chiude l'app
        var tempo = UIBackgroundTaskIdentifier.invalid
        func finisci() { UIApplication.shared.endBackgroundTask(tempo); tempo = .invalid }
        tempo = UIApplication.shared.beginBackgroundTask(withName: "banche") { if !Avvio.lungo { mio.cancel() }; finisci() }
        // il telefono si sta bloccando: tra 10 secondi il database non si legge più, e ciò che c'è già sembrerebbe nuovo
        let blocco = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: nil) { _ in mio.cancel() }
        defer { NotificationCenter.default.removeObserver(blocco); finisci() }
        #endif
        await withTaskCancellationHandler { await mio.value } onCancel: { mio.cancel() }
    }

    // MARK: Lettura dei conti

    static func aggiorna(_ c: ConnessioneBanca, forza: Bool, presente: Bool, in context: ModelContext) async {
        let conti = (try? context.fetch(FetchDescriptor<Conto>())) ?? []
        for uid in c.accountUids {
            guard let conto = conti.first(where: { $0.ebAccountUid == uid && !$0.archiviato }) else { continue }   // l'utente non l'ha voluto
            let ora = Date(), chiave = chiave(c, uid)
            if !forza {
                if let u = conto.ultimaSync, ora.timeIntervalSince(u) < intervallo(presente: presente) { continue }
                if let r = problemi[chiave]?.riprovaDopo, ora < r { continue }
            }
            // mentre si aspetta la rete l'utente può scollegare il conto o eliminare la banca
            func ancoraSuo() -> Bool { conto.esiste && conto.ebAccountUid == uid }
            do {
                stato.frase = String(localized: "Scarico i movimenti di \(conto.nome)…")
                let lette = try await scarica(uid, ultima: conto.ultimaSync, presente: presente)
                if Task.isCancelled { return }
                guard ancoraSuo() else { continue }
                await registra(lette, su: conto, in: context)
                if Task.isCancelled { return }   // ciò che è già salvato resta, il resto si rilegge la prossima volta
                guard ancoraSuo() else { continue }
                conto.ultimaSync = ora
                if c.esiste { c.ultimaSync = ora }
                problemi[chiave] = nil
            } catch where Task.isCancelled {
                return   // interrotta (telefono bloccato, tempo finito): non è un guasto della banca
            } catch {
                let azione = await annota(error, chiave: chiave, connessione: c), codice = EnableBanking.codice(error)
                // consenso morto, limite raggiunto, configurazione, niente rete: gli altri conti della banca darebbero lo stesso errore
                if codice == "RETE" || ([.ricollega, .configura, .aspetta, .appBanca].contains(azione) && codice != contoSparito) { break }
            }
            // il saldo è un tentativo a parte: se manca, i movimenti restano
            if let saldi = try? await EnableBanking.saldi(conto: uid, presente: presente), ancoraSuo() {
                if let s = EnableBanking.saldo(saldi, valuta: conto.valuta, carta: conto.tipo == .carta) {
                    conto.saldoBanca = s.valore
                    conto.saldoBancaData = s.data ?? ora
                } else if conto.tipo == .carta, !saldi.isEmpty {   // dice solo il plafond: il debito si calcola dai movimenti
                    conto.saldoBanca = nil
                    conto.saldoBancaData = nil
                }
            }
            try? context.save()
            try? await Task.sleep(for: EnableBanking.pausa)
        }
    }

    /// La prima volta tutto lo storico che la banca concede; poi da 30 giorni prima dell'ultima lettura, perché le banche contabilizzano
    /// in ritardo e a volte con una data vecchia. Se il periodo è troppo lungo si prova con quelli che danno tutte: 90 giorni (oggi
    /// compreso), poi 30.
    static func scarica(_ uid: String, ultima: Date?, presente: Bool) async throws -> [EnableBanking.Transazione] {
        let oggi = Date()
        let dal = ultima?.aggiungendo(giorni: -30) ?? oggi.aggiungendo(mesi: -60)
        // anche dopo mesi di consenso scaduto si chiede tutto il possibile: appena rinnovato, molte banche vanno oltre i 90 giorni
        let storico = ultima.map { Abbinamento.giorni(da: $0, a: oggi) > 59 } ?? true
        let piani = [(dal: dal, storico: storico)] + [89, 30].map { (dal: oggi.aggiungendo(giorni: -$0), storico: false) }.filter { $0.dal > dal }
        for (n, p) in piani.enumerated() {
            do {
                return try await EnableBanking.transazioni(conto: uid, dal: p.dal, storico: p.storico, presente: presente) { lette in
                    stato.frase = String(localized: "Scarico i movimenti: \(lette) finora…")
                }
            } catch let e as EnableBanking.Errore {
                let rifiutato = e.codice == "WRONG_TRANSACTIONS_PERIOD" || (p.storico && [.segnala, .riprova].contains(EnableBanking.azione(per: e)))
                guard rifiutato, n + 1 < piani.count else { throw e }
            }
        }
        return []
    }

    // MARK: Registrazione

    /// Confronta tutta la lettura di un conto con i movimenti che ha già, e aggiunge solo quelli nuovi. Restituisce quanti sono.
    @discardableResult
    static func registra(_ lette: [EnableBanking.Transazione], su conto: Conto, in context: ModelContext) async -> Int {
        let transazioni = Riconoscimento.daRegistrare(lette), inizio = Date()
        // prima di guardare ciò che c'è già: mentre si aspetta la rete può cambiare
        for v in Set(transazioni.compactMap { $0.valutaEstera(su: conto) }) where Portafoglio.cambioNoto(v) == nil {
            if let c = await Prezzi.cambio(v) { Portafoglio.salvaCambio(v, c) }
        }
        guard conto.esiste else { return 0 }
        let impronte = transazioni.map(Impronta.init)
        let giorni = transazioni.compactMap(\.contabile)
        guard let prima = giorni.min(), let ultima = giorni.max() else { return 0 }
        let salvati = Riconoscimento.salvati(conto, da: prima, a: ultima, in: context)
        Eliminati.riconosciVecchi(transazioni, di: conto)
        // quelli che l'utente ha eliminato contano come già visti, dopo quelli che ci sono ancora
        var esito = Riconoscimento.abbina(letti: impronte, salvati: salvati.map(Impronta.init) + Eliminati.di(conto))
        let nuove = esito.indices.filter { esito[$0] == nil }
        if !nuove.isEmpty {   // l'utente può averne spostato uno in un altro mese: è fuori dai giorni della lettura, ma è lui
            let spostati = Riconoscimento.spostati(conto, da: prima, a: ultima, in: context).map(Impronta.init)
            for (i, j) in zip(nuove, Riconoscimento.abbina(letti: nuove.map { impronte[$0] }, salvati: spostati)) where j != nil { esito[i] = .max }
        }
        let schedario = Schedario(context)
        // in quei giorni c'è qualcosa da completare (scontrini, piani, estratti)? Alla prima lettura no: cercarlo per ogni movimento raddoppia l'attesa
        var daCompletare = Contabilita.movimenti(da: prima.aggiungendo(giorni: -30), a: ultima.aggiungendo(giorni: 30), in: context)
            .contains { !($0.idEsterno ?? "").hasPrefix("eb:") && $0.conto?.tipo != .contanti }
        let uguali = Dictionary(transazioni.indices.filter { esito[$0] == nil }.map { (impronte[$0].centesimi, 1) }, uniquingKeysWith: +)
        var nuovi = 0
        for (i, t) in transazioni.enumerated() {
            if Task.isCancelled || !conto.esiste { break }
            if let j = esito[i] {
                if j < salvati.count {
                    if salvati[j].esiste, Riconoscimento.dellaPrimaVersione(salvati[j]) { cambiaId(di: salvati[j], in: libero(Riconoscimento.idEsterno(impronte[i], conto: conto), context), context) }
                    aggiornaDati(salvati[j], t, conto: conto, con: schedario)
                }
                continue
            }
            // due pagamenti identici nello stesso giorno restano due
            let id = libero(Riconoscimento.idEsterno(impronte[i], conto: conto), context)
            let m = registra(t.dati(su: conto), data: t.data ?? prima, certa: t.giornoAcquisto != nil, unica: uguali[impronte[i].centesimi] == 1, idEsterno: id, conto: conto,
                             origine: .banca, daCompletare: daCompletare, con: schedario, in: context)
            if t.valutaEstera(su: conto) != nil, m.nota.isEmpty { m.nota = abs(t.transaction_amount.valore).valuta(t.transaction_amount.currency!) }
            nuovi += 1
            // con anni di storico: lo schermo resta vivo e se l'app si chiude non si riparte da zero
            if nuovi % 25 == 0 {
                stato.frase = String(localized: "Salvo i movimenti: \(i + 1) di \(transazioni.count)…")
                await Task.yield()
                // intanto l'utente può aver fotografato lo scontrino di un acquisto che arriva tra poco, o importato un estratto
                let estratto = Origine.estratto.rawValue
                if !daCompletare { daCompletare = ((try? context.fetchCount(FetchDescriptor<Movimento>(predicate: #Predicate { $0.creatoIl >= inizio && ($0.idEsterno == nil || $0.origineRaw == estratto) }))) ?? 0) > 0 }
            }
            if nuovi % 100 == 0 { try? context.save() }
        }
        try? context.save()
        return nuovi
    }

    private static func conId(_ id: String, in context: ModelContext) -> [Movimento] {
        let cercato: String? = id
        return (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno == cercato }))) ?? []
    }

    /// Due pagamenti identici nello stesso giorno restano due.
    private static func libero(_ id: String, _ context: ModelContext) -> String {
        var libero = id, n = 1
        while !conId(libero, in: context).isEmpty { libero = id + "#\(n)"; n += 1 }
        return libero
    }

    /// Lo segue il costo del cambio, che porta l'id del movimento in valuta nel suo.
    private static func cambiaId(di m: Movimento, in nuovo: String, _ context: ModelContext) {
        if m.valutaOriginale != nil { for costo in conId(Abbinamento.prefissoCambio + (m.idEsterno ?? ""), in: context) { costo.idEsterno = Abbinamento.prefissoCambio + nuovo } }
        m.idEsterno = nuovo
    }

    /// La banca può completare più tardi un movimento già dato (nome dell'esercente, riferimento). Se nessuno l'aveva riconosciuto si riprova.
    private static func aggiornaDati(_ m: Movimento, _ t: EnableBanking.Transazione, conto: Conto, con s: Schedario) {
        guard m.esiste, m.datiBanca != t.originale else { return }   // eliminato mentre si salvavano gli altri
        // corregge anche il giorno: se era ancora il suo la segue, come se l'avesse detto subito
        if let giorno = t.data, giorno != m.data, m.data == m.datiBanca.flatMap({ try? EnableBanking.Transazione($0) })?.data {
            (m.data, m.cambioStorico) = (giorno, false)
            if !m.coppia.isEmpty, let context = m.modelContext { Abbinamento.sistema(m, in: context) }
        }
        m.datiBanca = t.originale
        let d = t.dati(su: conto)
        guard d.descrizione != m.descrizioneOriginale || d.mcc != m.mcc else { return }
        m.descrizioneOriginale = d.descrizione
        m.mcc = d.mcc
        if m.daRiconoscere { Classificatore.riclassifica(m, con: s) }
    }

    /// Un movimento nuovo della banca o di un estratto. Se è lo stesso pagamento di uno scontrino, di un piano o di un estratto già importato
    /// completa quello; altrimenti lo crea. `certa`: `data` è il giorno dell'acquisto, non solo quello in cui la banca l'ha registrato.
    /// `unica`: nella stessa lettura non ce n'è un'altra della stessa cifra.
    @discardableResult
    static func registra(_ d: DatiMovimento, data: Date, certa: Bool = false, unica: Bool = true, idEsterno: String, conto: Conto?, origine: Origine, daCompletare: Bool = true,
                         con schedario: Schedario, in context: ModelContext) -> Movimento {
        if daCompletare, origine == .banca, let importato = Abbinamento.movimentoDaEstratto(importo: d.importo, data: data, descrizione: d.descrizione, conto: conto, in: context) {
            // il giorno di una lista è quello in cui è stato registrato: la banca può dire quando è successo. Quello di Wallet, o dell'utente, resta
            if ImportEstratto.giorno(di: importato) == importato.data, !(importato.idEsterno ?? "").hasSuffix(ImportEstratto.completata) { importato.data = data }
            importato.idEsterno = idEsterno
            importato.datiBanca = d.originale
            return importato
        }
        if daCompletare, let esistente = Abbinamento.movimentoEsistentePer(importo: d.importo, data: data, certa: certa, conto: conto, descrizione: d.controparte ?? d.descrizione, acquisto: Abbinamento.daCassa(d), in: context) {
            Abbinamento.unisci(esistente, d, idEsterno: idEsterno, conto: conto, impara: certa || unica, con: schedario, in: context)
            return esistente
        }
        return creaMovimento(d, data: data, idEsterno: idEsterno, conto: conto, origine: origine, suggerimento: Classificatore.suggerisci(d, con: schedario, su: conto), con: schedario, in: context)
    }

    /// Crea il movimento, già confermato: lo dice la banca. Poi cerca, o crea, l'altra metà se è uno spostamento tra conti propri.
    @discardableResult
    static func creaMovimento(_ d: DatiMovimento, data: Date, idEsterno: String, conto: Conto?, origine: Origine,
                              suggerimento s: Suggerimento, con schedario: Schedario, in context: ModelContext) -> Movimento {
        let m = Movimento(data: data, importo: d.importo, tipo: s.tipo, titolo: s.titolo, origine: origine, stato: .confermato, conto: conto, categoria: s.categoria)
        Contabilita.imposta(m, importoInValuta: d.importo, valuta: conto?.valuta ?? "EUR")
        m.idEsterno = idEsterno
        m.descrizioneOriginale = d.descrizione
        m.sottocategoria = s.sottocategoria
        m.chiave = s.chiave
        m.fonte = s.fonte
        m.mcc = d.mcc
        m.ibanControparte = d.iban.map(Classificatore.ibanPulito)
        m.codiceOperazione = d.codiceOperazione
        m.datiBanca = d.originale
        context.insert(m)
        Abbinamento.cercaMeta(di: m, s, con: schedario, in: context)
        return m
    }

    // MARK: Movimenti eliminati e conti scollegati

    /// Movimenti che l'utente ha eliminato: ognuno è il JSON di un `Eliminato`, e viaggia anche nel backup. In un file accanto al database: un
    /// ripristino li sostituisce insieme ai dati, e a differenza di UserDefaults non si leggono a telefono bloccato.
    nonisolated static var eliminati: Set<String> {
        get { (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: Persistenza.cartella.appending(path: "eliminati.json")))) ?? [] }
        set { try? salvaEliminati(newValue, in: Persistenza.cartella) }
    }

    nonisolated static func salvaEliminati(_ testi: Set<String>, in cartella: URL) throws {
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        try JSONEncoder().encode(testi.sorted()).write(to: cartella.appending(path: "eliminati.json"), options: [.atomic, .completeFileProtection])
    }

    /// Da chiamare prima di eliminare un movimento: se viene dalla banca o da un estratto, la prossima lettura non lo ricrea.
    static func ricordaEliminato(_ m: Movimento) {
        guard let id = m.idEsterno, !Abbinamento.creataDallApp(m), !id.hasPrefix("costo-cambio:") else { return }
        Eliminati.aggiungi(m)
    }

    /// Il conto non è più collegato: il saldo riparte dall'ultimo letto dalla banca e da lì segue i movimenti.
    static func scollega(_ conto: Conto) {
        if let b = conto.saldoBanca {
            conto.saldoIniziale = b
            conto.saldoInizialeData = (conto.saldoBancaData ?? Date()).fineGiorno
        }
        conto.saldoBanca = nil
        conto.saldoBancaData = nil
        conto.ebAccountUid = nil
    }

    // MARK: Problemi

    /// Perché l'ultima lettura di un conto non è riuscita.
    struct Problema: Codable, Equatable {
        /// Quello di Enable Banking ("ASPSP_ERROR"), o "RETE".
        var codice: String
        var azione: EnableBanking.Azione
        /// Da quando dura.
        var dal: Date
        var tentativi: Int
        /// Prima di allora non si riprova da soli.
        var riprovaDopo: Date?
        var frase: String { EnableBanking.spiega(codice, azione) }
    }

    /// Per conto (`chiave`). Si legge anche a telefono bloccato: solo codici e date, nessun nome e nessun identificativo della banca.
    static var problemi: [String: Problema] {
        get { (UserDefaults.standard.data(forKey: "banche.problemi")).flatMap { try? JSONDecoder().decode([String: Problema].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "banche.problemi") }
    }

    static func chiave(_ c: ConnessioneBanca, _ uid: String) -> String { ParserEstratto.impronta(c.sessionId + "/" + uid) }

    static func problema(_ c: ConnessioneBanca, _ conto: Conto) -> Problema? { conto.ebAccountUid.flatMap { problemi[chiave(c, $0)] } }

    /// Cosa non va in un collegamento, in una frase. nil = tutto bene.
    static func ultimoErrore(per c: ConnessioneBanca) -> String? {
        let tutti = problemi
        return c.accountUids.lazy.compactMap { tutti[chiave(c, $0)] }.first?.frase
    }

    static func dimenticaProblemi(di c: ConnessioneBanca) {
        let suoi = Set(c.accountUids.map { chiave(c, $0) })
        problemi = problemi.filter { !suoi.contains($0.key) }
    }

    /// Chiuso un conto solo: gli altri della banca funzionano ancora.
    private static let contoSparito = "ACCOUNT_DOES_NOT_EXIST"

    private static func annota(_ e: Error, chiave: String, connessione c: ConnessioneBanca) async -> EnableBanking.Azione {
        var codice = EnableBanking.codice(e), azione = EnableBanking.azione(per: e)
        var testo = ""
        if case EnableBanking.Errore.api(_, _, let t) = e { testo = t.lowercased() }
        let prima = problemi[chiave]
        // qualche banca nasconde un consenso morto dietro un errore generico: se si ripete lo si chiede a Enable Banking
        if azione == .riprova, codice != "RETE", prima != nil || testo.contains("unauthorized"),
           (try? await EnableBanking.sessioneValida(c.sessionId)) == false { codice = "EXPIRED_SESSION"; azione = .ricollega }
        let tentativi = (prima?.tentativi ?? 0) + 1
        problemi[chiave] = Problema(codice: codice, azione: azione, dal: prima?.dal ?? Date(), tentativi: tentativi,
                                    riprovaDopo: attesa(codice, azione, testo: testo, tentativi: tentativi, ora: Date()))
        if azione == .ricollega, codice != contoSparito, c.esiste { c.scadenza = min(c.scadenza, Date()) }
        return azione
    }

    static func attesa(_ codice: String, _ azione: EnableBanking.Azione, testo: String, tentativi: Int, ora: Date) -> Date? {
        switch azione {
        case .riprova where codice != "RETE": ora.addingTimeInterval([60, 3_600, 7_200, 14_400][min(tentativi, 4) - 1])
        // il limite è al giorno, oppure passa dopo qualche ora
        case .aspetta: ["daily", "per day", "multiplicity"].contains(where: testo.contains) ? calendario.startOfDay(for: ora).aggiungendo(giorni: 1) : ora.addingTimeInterval(6 * 3_600)
        default: nil
        }
    }

    // MARK: Notifiche di scadenza del consenso

    /// 7 giorni e 1 giorno prima della scadenza, alla scadenza, poi ogni mattina finché non si ricollega.
    static func programmaNotificheScadenza(_ connessioni: [ConnessioneBanca]) async {
        await sostituisciNotifiche("bilancio.banca.", con: connessioni.flatMap { c in
            avvisiScadenza(c.scadenza, ora: Date()).map { a in
                notifica("bilancio.banca." + c.sessionId + "." + a.id, titolo: String(localized: "Una banca va ricollegata"), testo: a.testo, quando: a.quando)
            }
        })
    }

    /// Una notifica si legge anche a telefono bloccato: niente nomi di banche né importi, quelli sono nell'app.
    static func avvisiScadenza(_ scadenza: Date, ora: Date) -> [(quando: Date, id: String, testo: String)] {
        guard scadenza > ora else {
            // le prossime 10, anche di oggi: con "domani alle 10" chi apre l'app ogni giorno sposterebbe l'avviso all'infinito
            let prossime = calendario.nextDate(after: ora, matching: DateComponents(hour: 10, minute: 0), matchingPolicy: .nextTime) ?? ora.aggiungendo(giorni: 1)
            return [(prossime, "scaduta", String(localized: "Un collegamento è scaduto: i movimenti di quella banca non arrivano più. Aprilo da Altro › Banche collegate."))]
        }
        return [
            (scadenza.aggiungendo(giorni: -7), "7", String(localized: "Un collegamento scade tra 7 giorni: rinnovalo da Altro › Banche collegate.")),
            (scadenza.aggiungendo(giorni: -1), "1", String(localized: "Un collegamento scade domani: rinnovalo da Altro › Banche collegate.")),
            (scadenza, "0", String(localized: "Un collegamento è scaduto: i movimenti di quella banca non arrivano più. Aprilo da Altro › Banche collegate.")),
        ].filter { $0.0 > ora }
    }

    static func notifica(_ id: String, titolo: String, testo: String, quando: Date) -> UNNotificationRequest {
        let c = UNMutableNotificationContent()
        c.title = titolo
        c.body = testo
        c.sound = .default
        let quando = calendario.dateComponents([.year, .month, .day, .hour, .minute], from: quando)
        return UNNotificationRequest(identifier: id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: quando, repeats: false))
    }

    /// Toglie le notifiche in attesa con quel prefisso e mette le nuove.
    static func sostituisciNotifiche(_ prefisso: String, con nuove: [UNNotificationRequest]) async {
        guard let centro = UNUserNotificationCenter.mio else { return }
        centro.removePendingNotificationRequests(withIdentifiers: await centro.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefisso) })
        // il permesso lo chiede l'app quando si apre: qui si passa anche senza nessuno davanti
        guard !nuove.isEmpty, await centro.notificationSettings().authorizationStatus == .authorized else { return }
        for n in nuove { try? await centro.add(n) }
    }
}

extension UNUserNotificationCenter {
    /// nil in un programma da terminale (strumenti/verifica.sh): non ha notifiche, e `current()` lo chiuderebbe.
    static var mio: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : current() }
}

#if DEBUG
extension Sincronizzazione {
    /// Una transazione come la manda la banca.
    static func finta(_ giorno: String, _ importo: Double, _ testo: String, rif: String? = nil, codice: String? = nil, valuta: String = "EUR") -> String {
        """
        {"transaction_amount":{"currency":"\(valuta)","amount":"\(abs(importo))"},"credit_debit_indicator":"\(importo < 0 ? "DBIT" : "CRDT")","status":"BOOK","booking_date":"\(giorno)",\
        "entry_reference":\(rif.map { "\"\($0)\"" } ?? "null"),"creditor":null,"remittance_information":["\(testo)"],"bank_transaction_code":{"code":\(codice.map { "\"\($0)\"" } ?? "null")}}
        """
    }

    static func autoverifica() async {
        let b = BancoDiProva(), ctx = b.ctx
        let pausa = EnableBanking.pausa, problemiVeri = problemi
        EnableBanking.pausa = .zero
        defer { EnableBanking.pausa = pausa; EnableBanking.finta = nil; problemi = problemiVeri }
        problemi = [:]
        Portafoglio.salvaCambio("USD", 0.9)
        defer { UserDefaults.standard.removeObject(forKey: "cambio.USD") }
        let oggi = Date()
        func giorno(_ fa: Int) -> String { EnableBanking.giornoISO(oggi.aggiungendo(giorni: -fa)) }

        let corrente = b.conto("Corrente"), secondo = b.conto("Secondo")
        corrente.ebAccountUid = "u1"; secondo.ebAccountUid = "u2"
        let c = ConnessioneBanca(banca: "Banca", sessionId: "s1", scadenza: oggi.aggiungendo(giorni: 100))
        c.accountUids = ["u1", "u2", "mai voluto"]
        ctx.insert(c)
        var richieste: [(String, [String: String])] = []
        /// Cosa risponde la banca: percorso → (stato, JSON). Le pagine si scelgono con la chiave.
        var risposte: [String: (Int, String)] = [:]
        EnableBanking.finta = { percorso, q in
            richieste.append((percorso, q))
            return risposte[percorso + (q["continuation_key"].map { "#" + $0 } ?? "")] ?? risposte[percorso] ?? (404, "{}")
        }
        func pagina(_ t: [String], poi: String? = nil) -> (Int, String) { (200, "{\"transactions\":[\(t.joined(separator: ","))],\"continuation_key\":\(poi.map { "\"\($0)\"" } ?? "null")}") }
        func saldo(_ tipo: String, _ v: String) -> (Int, String) { (200, "{\"balances\":[{\"balance_type\":\"\(tipo)\",\"balance_amount\":{\"currency\":\"EUR\",\"amount\":\"\(v)\"}}]}") }
        func leggi() async { await aggiorna(c, forza: true, presente: false, in: ctx) }
        func di(_ k: Conto) -> [Movimento] { b.movimenti.filter { $0.conto === k } }

        // prima lettura: tutto lo storico, pagine comprese quella vuota con la chiave; il primo conto dà errore e non ferma il secondo
        let bollo = finta(giorno(20), -8.55, "IMPOSTA DI BOLLO E/C E RENDICONTO", rif: "20-1")
        risposte = ["/accounts/u1/transactions": (500, #"{"error":"ASPSP_ERROR","message":"x"}"#), "/accounts/u1/balances": saldo("CLBD", "100.00"),
                    "/accounts/u2/transactions": pagina([finta(giorno(3), -1.2, "PAGAMENTO POS BAR SPORT", rif: "a"), finta(giorno(3), -1.2, "PAGAMENTO POS BAR SPORT", rif: "b")], poi: "k1"),
                    "/accounts/u2/transactions#k1": pagina([], poi: "k2"), "/accounts/u2/transactions#k2": pagina([bollo, finta(giorno(400), 0, "COMMISSIONE", rif: "z")]),
                    "/accounts/u2/balances": (500, "{}")]
        await leggi()
        precondition(di(corrente).isEmpty && corrente.saldoBanca == 100 && corrente.ultimaSync == nil && problema(c, corrente)?.azione == .riprova, "conto in errore")
        precondition(di(secondo).count == 3 && secondo.ultimaSync != nil && secondo.saldoBanca == nil && problema(c, secondo) == nil, b.elenco)
        precondition(richieste.contains { $0.0 == "/accounts/u2/transactions" && $0.1["strategy"] == "longest" } && !richieste.contains { $0.0.contains("mai voluto") })
        precondition(richieste.filter { $0.0 == "/accounts/u1/transactions" }.map { $0.1["strategy"] } == ["longest", nil], "lo storico rifiutato si richiede più corto")

        // lo stesso bollo con lo stesso riferimento sull'altro conto è un altro movimento. Una pagina che fallisce: non si aggiunge nulla
        risposte["/accounts/u1/transactions"] = pagina([bollo], poi: "k")
        risposte["/accounts/u1/transactions#k"] = (500, #"{"error":"ASPSP_ERROR"}"#)
        await leggi()
        precondition(di(corrente).isEmpty, "metà lettura registrata")
        risposte["/accounts/u1/transactions"] = pagina([bollo])
        await leggi()
        precondition(di(corrente).count == 1 && di(secondo).count == 3 && problema(c, corrente) == nil, b.elenco)
        precondition(richieste.last { $0.0 == "/accounts/u2/transactions" }!.1["date_from"] == giorno(30), "riletti gli ultimi 30 giorni")

        // riferimenti cambiati, un caffè in più, la gemella della riga con carta, una spesa in dollari. Una eliminata non torna; una con la data
        // corretta e una spostata su un altro conto dall'utente non raddoppiano
        let bar = di(secondo).filter { $0.titolo == "Bar Sport" }
        Contabilita.elimina(bar[0], in: ctx)
        let miaBollo = di(secondo).first { $0.importo == -8.55 }!
        miaBollo.data = oggi.aggiungendo(mesi: -4)
        bar[1].conto = corrente
        try! ctx.save()
        let caffe = finta(giorno(3), -1.2, "PAGAMENTO POS BAR SPORT", rif: "nuovo")
        risposte["/accounts/u2/transactions"] = pagina([caffe, caffe, caffe.replacingOccurrences(of: "nuovo", with: "terzo"), bollo,
                                                        finta(giorno(2), -9, "NEGOZIO KROMAX", rif: "c", codice: "PMNT-CCRD-POSD"), finta(giorno(2), -9, "KROMAX", rif: "d", codice: "PMNT-MCRD-UPCT"),
                                                        finta(giorno(1), -50, "STORE INC", rif: "e", valuta: "USD"), finta(giorno(1), 3, "NEGOZIO", rif: "f").replacingOccurrences(of: "BOOK", with: "PDNG")])
        await leggi()
        let caffeOra = b.movimenti.filter { $0.importo == -1.2 }
        precondition(caffeOra.count == 2, "un caffè nuovo, uno spostato, uno eliminato: \(b.elenco)")
        precondition(b.movimenti.filter { $0.importo == -8.55 }.count == 2 && b.movimenti.filter { $0.importo == -9 }.count == 1 && b.movimenti.filter { $0.importo == -45 && $0.valutaOriginale == nil && $0.nota == 50.0.valuta("USD") }.count == 1, b.elenco)
        let quanti = b.movimenti.count
        await leggi()
        await leggi()
        precondition(b.movimenti.count == quanti && Set(b.movimenti.compactMap(\.idEsterno)).count == quanti, "rilettura: \(b.elenco)")

        // il primo conto è stato chiuso: il secondo si legge lo stesso, e il collegamento vale ancora
        let letto = risposte["/accounts/u1/transactions"]
        risposte["/accounts/u1/transactions"] = (404, #"{"error":"ACCOUNT_DOES_NOT_EXIST"}"#)
        secondo.ultimaSync = nil
        await leggi()
        precondition(problema(c, corrente)?.azione == .ricollega && secondo.ultimaSync != nil && c.scadenza > Date(), "un conto chiuso ferma gli altri")
        risposte["/accounts/u1/transactions"] = letto

        // la banca completa il nome di un movimento che nessuno aveva riconosciuto
        risposte["/accounts/u1/transactions"] = pagina([finta(giorno(1), -30, "OPERAZIONE 99817", rif: "x")])
        await leggi()
        risposte["/accounts/u1/transactions"] = pagina([finta(giorno(1), -30, "ESSELUNGA MILANO", rif: "x")])
        await leggi()
        precondition(b.movimenti.first { $0.importo == -30 }?.titolo == "Esselunga", b.elenco)

        // l'utente ne ha spostato uno in un altro mese, poi la banca ne cambia riferimento e testo: non torna al suo posto di prima
        let spostato = b.movimenti.first { $0.importo == -30 }!
        spostato.data = oggi.aggiungendo(giorni: -70)
        try! ctx.save()
        risposte["/accounts/u1/transactions"] = pagina([finta(giorno(1), -30, "PAGAMENTO POS ESSELUNGA SPA", rif: "nuovo")])
        await leggi()
        precondition(b.movimenti.filter { $0.importo == -30 }.count == 1 && Abbinamento.giorni(da: spostato.data, a: oggi) == 70, b.elenco)

        // mentre arriva lo storico lo schermo è vivo: una foto dello scontrino di un acquisto non ancora salvato, una categoria eliminata
        let storico = BancoDiProva(), nuovo = storico.conto("Nuovo")
        let anni = try! EnableBanking.pagina(Data(pagina((0..<80).map { finta(giorno(100 - $0), -Double($0 + 3), $0 % 2 == 0 ? "PAGAMENTO POS FARMACIA CENTRALE" : "PAGAMENTO POS KROMAX") } + [finta(giorno(0), -21.65, "PAGAMENTO POS ZELTRA ROMA")]).1.utf8)).transazioni
        let lettura = Task { await registra(anni, su: nuovo, in: storico.ctx) }
        while storico.movimenti.count < 25 { await Task.yield() }
        let foto = storico.scontrino("Zeltra", oggi, 21.65, nil), resta = Classificatore.categoria(nome: "Altro", in: storico.ctx)!
        Categorie.elimina(Classificatore.categoria(nome: "Salute", in: storico.ctx)!, spostandoIn: resta, in: storico.ctx)
        _ = await lettura.value
        precondition(storico.movimenti.count == 81 && foto.idEsterno != nil && storico.movimenti.allSatisfy { $0.categoria != nil || $0 === foto }, storico.elenco)

        // periodo rifiutato: 89 giorni, poi 30
        corrente.ultimaSync = nil
        richieste = []
        EnableBanking.finta = { p, q in richieste.append((p, q)); return p.hasSuffix("balances") ? saldo("ITAV", "2500") : q["date_from"] == giorno(30) ? pagina([]) : (422, #"{"error":"WRONG_TRANSACTIONS_PERIOD"}"#) }
        await leggi()
        precondition(richieste.filter { $0.0.contains("u1/transactions") }.map { $0.1["date_from"]! }.suffix(2) == [giorno(89), giorno(30)] && corrente.ultimaSync != nil)
        // limite raggiunto: si ferma la banca, senza riprovare a ogni apertura. Consenso morto: da rinnovare subito, e gli altri conti non si provano
        EnableBanking.finta = { p, q in richieste.append((p, q)); return (429, #"{"error":"ASPSP_RATE_LIMIT_EXCEEDED","message":"daily limit"}"#) }
        richieste = []
        await leggi()
        precondition(problema(c, corrente)?.azione == .aspetta && richieste.filter { $0.0.hasSuffix("transactions") }.count == 1)
        corrente.ultimaSync = nil; secondo.ultimaSync = nil
        richieste = []
        await aggiorna(c, forza: false, presente: false, in: ctx)
        precondition(!richieste.contains { $0.0.contains("u1") }, "riprovato prima del tempo")
        EnableBanking.finta = { p, _ in p.hasPrefix("/sessions") ? (200, #"{"status":"EXPIRED"}"#) : (400, #"{"error":"ASPSP_ERROR","message":"Unauthorized"}"#) }
        await leggi()
        precondition(c.scadenza <= Date() && problema(c, corrente)?.azione == .ricollega, "consenso morto non riconosciuto")

        // in fila: chi chiede apposta aspetta il suo turno, chi passa di lì no
        var ordine: [String] = []
        async let primo: Void = inFila(aspettaIlTurno: true) { ordine.append("1"); try? await Task.sleep(for: .milliseconds(30)); ordine.append("fine 1") }
        try? await Task.sleep(for: .milliseconds(5))
        async let terzo: Void = inFila(aspettaIlTurno: false) { ordine.append("mai") }
        async let altro: Void = inFila(aspettaIlTurno: true) { ordine.append("2") }
        _ = await (primo, terzo, altro)
        precondition(ordine == ["1", "fine 1", "2"], "\(ordine)")

        // avvisi di scadenza: aprire l'app ogni giorno non li rimanda, e nessuno nomina la banca
        let scadenza = BancoDiProva.giorno(2027, 6, 10).addingTimeInterval(43_200)
        precondition(avvisiScadenza(scadenza, ora: scadenza.aggiungendo(giorni: -20)).map(\.quando) == [-7, -1, 0].map { scadenza.aggiungendo(giorni: $0) })
        for (apertura, avviso) in [(9.0, 10.0), (11, 34)] {
            precondition(avvisiScadenza(scadenza, ora: BancoDiProva.giorno(2027, 6, 20).addingTimeInterval(apertura * 3_600)).map(\.quando) == [BancoDiProva.giorno(2027, 6, 20).addingTimeInterval(avviso * 3_600)])
        }
        precondition(attesa("ASPSP_ERROR", .riprova, testo: "", tentativi: 9, ora: scadenza) == scadenza.addingTimeInterval(14_400) && attesa("RETE", .riprova, testo: "", tentativi: 1, ora: scadenza) == nil)

        // scollegato: il saldo riparte dall'ultimo letto, e una riga già compresa non lo sposta
        corrente.saldoBanca = 1_000; corrente.saldoBancaData = BancoDiProva.giorno(2027, 1, 6)
        scollega(corrente)
        for m in di(corrente) { ctx.delete(m) }
        b.arriva(BancoDiProva.giorno(2027, 1, 4), -30, "NEGOZIO C", corrente, origine: .estratto)
        b.arriva(BancoDiProva.giorno(2027, 1, 7), -5, "NEGOZIO D", corrente, origine: .estratto)
        try! ctx.save()
        precondition(Contabilita.saldo(corrente) == 995, "saldo dopo aver scollegato: \(Contabilita.saldo(corrente))")
        print("Sincronizzazione.autoverifica OK")
    }
}
#endif
