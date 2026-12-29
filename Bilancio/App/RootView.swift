import SwiftUI
import SwiftData

struct RootView: View {
    @State private var fileDaImportare: FileDaImportare?
    /// Scheda iniziale: 0 di default; per i test si può avviare con l'argomento `-tab N`.
    @State private var scheda = UserDefaults.standard.integer(forKey: "tab")
    @State private var percorso: [Destinazione] = []
    /// Vedi `Collegamento.perso`.
    @State private var loginPerso = false
    /// Quello che si sta guardando, se è arrivato dal foglio di condivisione.
    @State private var arrivo: URL?
    @Environment(\.scenePhase) private var fase
    @Environment(\.modelContext) private var context

    var body: some View {
        TabView(selection: $scheda) {
            Tab("Panoramica", systemImage: "house", value: 0) { NavigationStack(path: $percorso) { PanoramicaView().destinazioni() } }
            Tab("Spese", systemImage: "chart.bar.xaxis", value: 1) { SpeseView() }
            Tab("Scansiona", systemImage: "doc.viewfinder", value: 2) { ScansioneView() }
            Tab("Investimenti", systemImage: "chart.line.uptrend.xyaxis", value: 3) { NavigationStack { InvestimentiView().destinazioni() } }
            Tab("Altro", systemImage: "ellipsis.circle", value: 4) { AltroView() }
        }
        .environment(\.scheda, $scheda)
        .valoriLeggibili()
        // il tasto Azione può aver aperto l'app: ScansioneView apre la fotocamera
        .onChange(of: RichiestaFoto.unica.inAttesa, initial: true) { _, chiesta in if chiesta { scheda = 2 } }
        // i selettori di data usano lo stesso fuso dei conti
        .environment(\.timeZone, fusoConti)
        .environment(\.calendar, calendario)
        // "Apri con Bilancio" da File/Mail/banca: CSV o PDF dell'estratto conto, o lo scontrino digitale di un supermercato
        .onOpenURL { url in
            if url.isFileURL { apri(url) } else if url.host() == "callback" {
                // bilancio://callback?code=…: ritorno dal login della banca (lo raccoglie CollegaBancaView). Qualunque app può aprire
                // bilancio://, anche scritto maiuscolo: si passa solo il callback, che poi viene controllato con lo state
                if Collegamento.perso(url) { loginPerso = true } else { NotificationCenter.default.post(name: .ritornoBanca, object: url) }
            }
        }
        // e quelli mandati con «Importa in Bilancio»: uno alla volta
        .onChange(of: fase, initial: true) { if fase == .active { apriArrivi() } }
        .sheet(item: $fileDaImportare, onDismiss: { apriArrivi() }) { f in
            NavigationStack { ImportaEstrattoView(fileURL: f.url) }
        }
        .alert("La banca non è collegata", isPresented: $loginPerso) {
            Button("Riprova") { (scheda, percorso) = (0, [.banche]) }
            Button("Annulla", role: .cancel) {}
        } message: { Text("Mentre eri nella pagina della banca iOS ha chiuso Bilancio, e il collegamento è rimasto a metà. Va rifatto.") }
        #if DEBUG
        .task {
            guard UserDefaults.standard.string(forKey: "apri") != nil else { return }
            try? await Task.sleep(for: .seconds(2))   // i dati di esempio si caricano all'avvio
            if let d = Destinazione.daArgomento(in: context) { percorso = [d] }
        }
        #endif
    }

    private func apri(_ url: URL) {
        Task {
            if let scontrino = await CodaScontrini.apri(url, in: context) { (scheda, percorso) = (0, [scontrino]) } else { fileDaImportare = FileDaImportare(url: url) }
        }
    }

    /// Chiuso il foglio, quel file è stato importato o lasciato perdere: si passa al prossimo.
    private func apriArrivi() {
        guard fileDaImportare == nil else { return }
        if let a = arrivo { Arrivi.elimina(a) }
        arrivo = Arrivi.prossimo()
        if let a = arrivo { apri(a) }
    }
}

struct FileDaImportare: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Hub della scheda "Altro".
struct AltroView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Soldi") {
                    voce("Conti e contanti", "building.columns", .conti)
                    voce("Patrimonio", "chart.pie", .patrimonio)
                    voce("Pagamenti fissi", "repeat", .ricorrenti)
                    voce("Obiettivi", "target", .obiettivi)
                    voce("Spese divise", "person.2", .speseDivise)
                }
                Section("Movimenti") {
                    voce("Tutti i movimenti", "list.bullet", .movimenti(FiltroMovimenti(titolo: String(localized: "Tutti i movimenti"), da: .distantPast, a: .distantFuture)))
                    voce("Da riconoscere", "questionmark.circle", .daRiconoscere)
                }
                Section("Analisi") {
                    voce("Previsione del mese", "calendar", .previsione)
                    voce("Consigli", "lightbulb", .consigli)
                    voce("Inflazione", "chart.line.uptrend.xyaxis", .inflazione)
                    voce("Archivio scontrini", "archivebox", .archivio)
                    voce("730", "doc.text", .fisco(Fisco.annoDaPreparare()))
                }
                Section("Dati") {
                    voce("Banche collegate", "link", .banche)
                    voce("Importa estratto conto", "square.and.arrow.down", .importa)
                    voce("Automazioni", "wand.and.stars", .automazioni)
                    voce("Sicurezza e copie", "lock.shield", .backup)
                }
                Section("Impostazioni") {
                    voce("Categorie e budget", "tag", .budget)
                    voce("Impostazioni", "gearshape", .impostazioni)
                }
            }
            .navigationTitle("Altro")
            .navigationBarTitleDisplayMode(.inline)
            .destinazioni()
        }
    }

    private func voce(_ nome: LocalizedStringKey, _ icona: String, _ d: Destinazione) -> some View {
        NavigationLink(value: d) { Label(nome, systemImage: icona) }
    }
}
