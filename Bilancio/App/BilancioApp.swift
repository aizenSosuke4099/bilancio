import SwiftUI
import SwiftData

#if !FOTOGRAFO   // strumenti/fotografa.sh ha il suo avvio
@main
#endif
struct BilancioApp: App {
    @UIApplicationDelegateAdaptor(Delegato.self) private var delegato

    init() {
        #if !DEBUG
        Avvio.ignoraArgomenti()
        #endif
    }

    // niente database qui: iOS valuta `body` anche quando avvia l'app a telefono bloccato, per un comando rapido
    var body: some Scene {
        WindowGroup { Radice() }
            .backgroundTask(.appRefresh(AggiornamentoInSottofondo.id)) { await AggiornamentoInSottofondo.esegui() }
    }
}

final class Delegato: NSObject, UIApplicationDelegate {
    /// Una tastiera di terze parti vede ciò che si scrive, e con l'accesso completo può mandarlo fuori: qui si usa solo quella di Apple.
    func application(_ application: UIApplication, shouldAllowExtensionPointIdentifier tipo: UIApplication.ExtensionPointIdentifier) -> Bool {
        tipo != .keyboard
    }

    /// Chi chiude l'app dal selettore può farlo prima che passi dal background, dove `BloccoApp` rimette la protezione ai file.
    func applicationWillTerminate(_ application: UIApplication) { Persistenza.proteggi() }
}

/// Apre il database appena i file sono leggibili. Se non si apre mostra il recupero, dietro lo stesso blocco dell'app.
struct Radice: View {
    @Environment(\.scenePhase) private var fase
    @State private var container: ModelContainer?
    @State private var errore: Error?

    var body: some View {
        BloccoApp {
            if let container {
                RootView().modelContainer(container)
            } else if let errore {
                RecuperoView(errore: errore, riprova: apri)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: fase, initial: true) { _, nuova in
            if nuova != .background { apri() }
            if nuova == .active { lavora() }
            if nuova == .background { AggiornamentoInSottofondo.programma() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            if fase != .background { apri() }
        }
    }

    private func apri() {
        guard container == nil else { return }
        do {
            container = try Persistenza.apri()
            errore = nil
            if fase == .active { lavora() }
        } catch Persistenza.Errore.telefonoBloccato {
            // si riprova allo sblocco
        } catch {
            errore = error
        }
    }

    private func lavora() {
        guard let container else { return }
        // a ogni ritorno, anche dopo pochi secondi: chi ha appena pagato vuole vedere la spesa
        Task { await Pagamenti.leggi(in: container.mainContext) }
        // foto di scontrini salvate e non ancora lette: in sottofondo il riconoscimento può essersi fermato
        Task { await CodaScontrini.unica.leggi(in: container.mainContext) }
        Task {
            await Avvio.esegui()
            await EsercentiIA.riconosci(in: container.mainContext)
        }
    }
}
