import SwiftUI
import SwiftData

/// Lavori che l'app fa da sola: ricorrenti, cambi, banche, piani di accumulo, prezzi, copie, ISTAT.
enum Avvio {
    /// Argomento di avvio `-demo` (niente blocco, dati finti a database vuoto): solo nelle build di sviluppo.
    /// In Release nessun argomento di avvio può togliere il blocco o scrivere dati demo nel database vero.
    static var demo: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-demo")
        #else
        false
        #endif
    }

    /// Chi avvia l'app dal Mac può passarle qualunque preferenza, anche "-bloccoFaceID NO". Svuotare l'elenco funziona, `removeVolatileDomain`
    /// no: gli argomenti restano validi.
    static func ignoraArgomenti() { UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain) }

    /// Lo chiede un comando rapido a cui iOS ha concesso più dei soliti 30 secondi: scaduti quelli non ci si ferma.
    static var lungo = false

    private static var inCorso: Task<Void, Never>?
    private static var ultimo: Date?

    /// Chiamata quando l'app si apre e, con `presente: false`, da un comando rapido o in background: qui dentro niente interfaccia.
    /// Chi arriva mentre il lavoro è in corso ne aspetta la fine. Si può interrompere: ciò che è già arrivato resta, il resto si
    /// riprende la volta dopo.
    static func esegui(presente: Bool = true, _ giro: @escaping @MainActor (ModelContext, Bool) async -> Void = lavori(in:presente:)) async {
        while let corso = inCorso {
            await corso.value
            // Interrotto a metà: iOS aveva sospeso l'app, e la si può riaprire dopo ore. Se ne comincia uno nuovo, tranne quando chi lo
            // aspettava non è più davanti
            if !corso.isCancelled || (presente && inBackground) { return }
            await Task.yield()   // chi l'aveva cominciato deve ancora liberare `inCorso`
        }
        if let u = ultimo, abs(Date().timeIntervalSince(u)) < 60 { return }
        guard let ctx = try? Persistenza.apri().mainContext else { return }
        // avviata da un comando rapido: aprire il database l'ha reso leggibile a telefono bloccato, e iOS può sospendere l'app prima della fine
        if inBackground { Persistenza.proteggi() }
        Persistenza.escludiDalBackup(CopiaAutomatica.unica.recente())

        let lavoro = Task { await giro(ctx, presente) }
        inCorso = lavoro
        #if os(iOS)   // strumenti/verifica.sh compila questo file anche sul Mac
        // chi apre l'app per un attimo non perde la sincronizzazione: iOS concede circa 30 secondi. Scaduti, si restituisce il tempo
        // subito: una copia ferma ad aspettare iCloud non si lascia interrompere, e iOS chiuderebbe l'app
        tempo = UIApplication.shared.beginBackgroundTask(withName: "aggiornamento") { if !lungo { lavoro.cancel() }; restituisciTempo() }
        // il telefono si sta bloccando: tra 10 secondi i file non si leggono più
        let blocco = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: nil) { _ in lavoro.cancel() }
        defer { NotificationCenter.default.removeObserver(blocco); restituisciTempo() }
        #endif
        await withTaskCancellationHandler { await lavoro.value } onCancel: { lavoro.cancel() }
        if !lavoro.isCancelled { ultimo = Date() }
        inCorso = nil
        // se l'app è già in background `BloccoApp` ha protetto i file prima che arrivassero questi
        if inBackground { Persistenza.proteggi() }
    }

    private static var inBackground: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }

    #if os(iOS)
    private static var tempo = UIBackgroundTaskIdentifier.invalid

    private static func restituisciTempo() {
        UIApplication.shared.endBackgroundTask(tempo)
        tempo = .invalid
    }
    #endif

    private static func lavori(in ctx: ModelContext, presente: Bool) async {
        DatiIniziali.inserisciSeVuoto(ctx)
        Eliminati.spostaVecchi()                // chi arriva dalla prima versione
        Classificatore.rileggiVecchi(in: ctx)   // anche questo
        #if DEBUG
        if demo, ((try? ctx.fetchCount(FetchDescriptor<Movimento>())) ?? 0) == 0 { DatiDemo.carica(in: ctx) }
        #endif
        CredenzialiEnableBanking.eliminaCopieChiave()
        CredenzialiEnableBanking.restringiAccesso()
        await Pagamenti.leggi(in: ctx)   // prima delle banche: l'addebito trova il pagamento già scritto
        GeneratoreRicorrenze.genera(in: ctx)
        await ScadenzaFirma.programmaNotifiche()

        // ognuno per conto suo: un servizio che non risponde non ferma quelli dopo
        let passi: [() async -> Void] = [
            { await Prezzi.scaricaCambiMancanti(in: ctx) },   // prima delle banche: senza, i franchi in arrivo varrebbero come euro
            { await Sincronizzazione.sincronizzaSeServe(in: ctx, presente: presente) },
            { await Contabilita.applicaCambiStorici(in: ctx) },
            { await PAC.generaSeServe(in: ctx) },
            { await Prezzi.aggiornaSeVecchi(in: ctx) },
            { Contabilita.aggiornaSnapshot(in: ctx); await Backup.automaticaSeServe(da: ctx.container) },
            { await CopiaAutomatica.unica.seServe(da: ctx.container) },
            { await ISTAT.aggiornaSeServe() },   // per ultimo: il servizio ISTAT è lento
        ]
        for passo in passi where !Task.isCancelled { await passo() }
        try? ctx.save()
    }
}
