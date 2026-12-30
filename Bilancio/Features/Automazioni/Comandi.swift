import AppIntents
import BackgroundTasks
import SwiftData
import UIKit

// Le azioni che Bilancio offre a Comandi Rapidi, Siri e al tasto Azione. Chi registra un pagamento funziona a telefono bloccato, perché scrive
// soltanto nella casella; chi legge i dati chiede lo sblocco.

enum ErroreComando: Error, CustomLocalizedStringResourceConvertible {
    case maiAperta, telefonoBloccato

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .maiAperta: "Apri Bilancio una volta, poi riprova."
        case .telefonoBloccato: "Sblocca l'iPhone e riprova: i dati di Bilancio si leggono solo da sbloccato."
        }
    }
}

// MARK: - Pagamenti

/// Per l'automazione di Wallet.
struct RegistraPagamento: AppIntent {
    static let title: LocalizedStringResource = "Registra pagamento"
    static let description = IntentDescription("Per l'automazione di Wallet: segna un pagamento con Apple Pay, anche a telefono bloccato.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    static let supportedModes: IntentModes = .background

    // tutti facoltativi: se ne mancasse uno obbligatorio comparirebbe una domanda, che a telefono bloccato è un errore
    /// Testo e non una cifra: Wallet lo passa scritto («12,50 €»), e a chi aspetta una cifra non arriva niente.
    @Parameter(title: "Importo") var importo: String?
    @Parameter(title: "Esercente") var esercente: String?
    @Parameter(title: "Carta") var carta: String?

    static var parameterSummary: some ParameterSummary { Summary("Registra \(\.$importo) da \(\.$esercente) con \(\.$carta)") }

    func perform() async throws -> some IntentResult {
        let cifra = importo.flatMap(LetturaNotifica.cifra)
        try await deposita(PagamentoGrezzo(fonte: .wallet, importo: cifra?.importo, valuta: cifra?.valuta,
                                           esercente: esercente.map { String($0.prefix(200)) }, carta: carta.map { String($0.prefix(80)) }))
        return .result()
    }
}

/// Per l'automazione «Notifica», da iOS 27: vede anche gli acquisti in rete, che Wallet non passa.
struct RegistraNotifica: AppIntent {
    static let title: LocalizedStringResource = "Registra pagamento da notifica"
    static let description = IntentDescription("Per l'automazione delle notifiche: legge importo ed esercente dal messaggio della tua carta. Se non parla di un pagamento lo ignora.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Titolo") var titolo: String?
    @Parameter(title: "Sottotitolo") var sottotitolo: String?
    @Parameter(title: "Corpo") var corpo: String?
    @Parameter(title: "Carta") var carta: String?

    static var parameterSummary: some ParameterSummary { Summary("Registra \(\.$titolo) \(\.$sottotitolo) \(\.$corpo) della carta \(\.$carta)") }

    func perform() async throws -> some IntentResult {
        let testo = [titolo, sottotitolo, corpo].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        // qui si salva e basta: il testo si interpreta a telefono sbloccato
        if !testo.isEmpty { try await deposita(PagamentoGrezzo(fonte: .notifica, carta: carta.map { String($0.prefix(80)) }, testo: String(testo.prefix(1_000)))) }
        return .result()
    }
}

private func deposita(_ arrivato: PagamentoGrezzo) async throws {
    var p = arrivato
    p.bloccato = !UIApplication.shared.isProtectedDataAvailable
    do { try Casella.deposita(p) } catch Casella.Errore.senzaChiave { throw ErroreComando.maiAperta }
    // se l'app è davanti il pagamento si vede subito, se no appena si apre
    if UIApplication.shared.applicationState == .active, let context = Persistenza.container?.mainContext { await Pagamenti.leggi(in: context) }
}

// MARK: - Aggiornamento

struct AggiornaBilancio: AppIntent {
    static let title: LocalizedStringResource = "Aggiorna Bilancio"
    static let description = IntentDescription("Scarica i movimenti delle banche collegate senza aprire l'app. Se l'ha già fatto da meno di 6 ore non fa nulla.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let supportedModes: IntentModes = .background

    /// Quanti movimenti nuovi. Niente frase: comparirebbe ogni volta che si apre l'app scelta per l'automazione.
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        guard UIApplication.shared.isProtectedDataAvailable else { throw ErroreComando.telefonoBloccato }
        Automazione.aggiorna.ultima = Date()
        let context = try Persistenza.apri().mainContext
        defer { Persistenza.proteggi() }   // aprire il database ne indebolisce la protezione: va rimessa anche quando non c'è niente da fare
        let lette = ((try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { $0.ebAccountUid != nil && !$0.archiviato }))) ?? []).compactMap(\.ultimaSync)
        if let ultima = lette.max(), (0..<Sincronizzazione.intervallo(presente: false)).contains(Date().timeIntervalSince(ultima)) { return .result(value: 0) }

        guard #available(iOS 27.0, *) else { return .result(value: await aggiorna(in: context)) }   // iOS dà 30 secondi
        return .result(value: try await performBackgroundTask {
            // e di più finché il lavoro dice che va avanti: qui per tre minuti al massimo
            progress.totalUnitCount = 100
            let battito = Task { while !Task.isCancelled, progress.completedUnitCount < 99 { try? await Task.sleep(for: .seconds(2)); progress.completedUnitCount += 1 } }
            Avvio.lungo = true
            defer { battito.cancel(); Avvio.lungo = false }
            return await aggiorna(in: context)
        })
    }

    private func aggiorna(in context: ModelContext) async -> Int {
        func quanti() -> Int { (try? context.fetchCount(FetchDescriptor<Movimento>())) ?? 0 }
        let prima = quanti()
        await Avvio.esegui(presente: false)
        return max(0, quanti() - prima)
    }
}

@available(iOS 27.0, *)
extension AggiornaBilancio: LongRunningIntent {}

/// Un di più: iOS lo concede quando vuole, spesso a telefono bloccato, e allora non si può leggere niente. Si conta sull'apertura dell'app e
/// sull'automazione.
nonisolated enum AggiornamentoInSottofondo {
    static let id = "bilancio.aggiorna"

    @MainActor static func programma() {
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date(timeIntervalSinceNow: Sincronizzazione.intervallo(presente: false))
        try? BGTaskScheduler.shared.submit(r)
    }

    @MainActor static func esegui() async {
        programma()
        await Avvio.esegui(presente: false)
    }
}

// MARK: - Scontrino

/// Qualcuno ha chiesto la fotocamera da fuori dell'app: ci pensa la scheda Scansiona appena si vede.
@Observable final class RichiestaFoto {
    static let unica = RichiestaFoto()
    var inAttesa = false
}

struct FotografaScontrino: AppIntent {
    static let title: LocalizedStringResource = "Fotografa scontrino"
    static let description = IntentDescription("Apre Bilancio sulla fotocamera. Perfetta per il tasto Azione.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    /// Sul thread principale: iOS non lo chiama da lì, e `RichiestaFoto` cambia ciò che si vede.
    @MainActor func perform() async throws -> some IntentResult {
        Automazione.scontrino.ultima = Date()
        RichiestaFoto.unica.inAttesa = true
        return .result()
    }
}

// MARK: - Pronte senza configurare nulla

struct ComandiBilancio: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: FotografaScontrino(), phrases: ["Fotografa uno scontrino con \(.applicationName)", "Scansiona uno scontrino con \(.applicationName)"],
                    shortTitle: "Fotografa scontrino", systemImageName: "doc.viewfinder")
        AppShortcut(intent: AggiornaBilancio(), phrases: ["Aggiorna \(.applicationName)", "Aggiorna i movimenti di \(.applicationName)"],
                    shortTitle: "Aggiorna", systemImageName: "arrow.clockwise")
    }
}
