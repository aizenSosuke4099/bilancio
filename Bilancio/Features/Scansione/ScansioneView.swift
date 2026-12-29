import SwiftUI
import SwiftData
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers
import VisionKit

/// Scheda "Scansiona": si apre sulla fotocamera. Le foto si salvano subito e si leggono da sole; qui si vede com'è andata.
struct ScansioneView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @Query private var daControllare: [Scontrino]
    @Query private var ultimi: [Scontrino]
    private let coda = CodaScontrini.unica

    /// La fotocamera si apre da sola una volta a ogni visita della scheda.
    @State private var aperta = false
    @State private var fotocamera = false
    @State private var libreria = false
    @State private var scelte: [PhotosPickerItem] = []
    @State private var file = false
    @State private var spesaManuale = false
    @State private var daRivedere: Scontrino?
    @State private var errore: String?
    @State private var permessoNegato = false

    init() {
        let controllare = Scontrino.daControllare
        _daControllare = Query(filter: #Predicate { $0.statoRaw == controllare }, sort: \.creatoIl, order: .reverse)
        var d = FetchDescriptor<Scontrino>(predicate: #Predicate { $0.statoRaw == "" }, sortBy: [SortDescriptor(\.creatoIl, order: .reverse)])
        d.fetchLimit = 12
        _ultimi = Query(d)
    }

    private var conFotocamera: Bool {
        #if FOTOGRAFO
        true
        #else
        VNDocumentCameraViewController.isSupported
        #endif
    }

    var body: some View {
        NavigationStack {
            List {
                StatoCodaScontrini()
                if !daControllare.isEmpty {
                    Section {
                        ForEach(daControllare) { s in RigaDaControllare(scontrino: s) { daRivedere = s } }
                    } header: { Text("Da controllare") }
                }
                if !ultimi.isEmpty {
                    Section {
                        ForEach(ultimi) { s in NavigationLink(value: Destinazione.scontrino(s.persistentModelID)) { RigaScontrinoElenco(scontrino: s) } }
                        NavigationLink(value: Destinazione.archivio) { Text("Tutti gli scontrini") }
                    } header: { Text("Ultimi scontrini") }
                }
            }
            .overlay { if ultimi.isEmpty, daControllare.isEmpty, coda.rimaste == 0 { vuoto.sfondoPagina() } }
            .navigationTitle("Scansiona")
            .navigationBarTitleDisplayMode(.inline)
            .destinazioni()
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if conFotocamera { Button("Scegli dalle foto", systemImage: "photo.on.rectangle") { libreria = true } }
                        Button("Apri un PDF", systemImage: "doc") { file = true }
                        Divider()
                        Button("Spesa senza scontrino", systemImage: "square.and.pencil") { spesaManuale = true }
                    } label: { Label("Altri modi", systemImage: "plus") }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button { if conFotocamera { apriFotocamera(chiesta: true) } else { libreria = true } } label: {
                    Label(conFotocamera ? "Fotografa gli scontrini" : "Scegli dalle foto", systemImage: conFotocamera ? "camera.fill" : "photo.on.rectangle")
                        .font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }
        }
        .onAppear {
            guard !aperta else { return }
            aperta = true
            if VNDocumentCameraViewController.isSupported { apriFotocamera(chiesta: RichiestaFoto.unica.inAttesa) }
            RichiestaFoto.unica.inAttesa = false
        }
        // la scheda si vede già: la fotocamera era stata chiusa
        .onChange(of: RichiestaFoto.unica.inAttesa) { _, chiesta in
            guard chiesta, aperta else { return }
            RichiestaFoto.unica.inAttesa = false
            if conFotocamera { apriFotocamera(chiesta: true) }
        }
        // la fotocamera a schermo intero può far "sparire" la scheda: non è un cambio di scheda
        .onDisappear { if !fotocamera { aperta = false } }
        .fullScreenCover(isPresented: $fotocamera) {
            FotocameraScansione(
                fatto: { scansione in
                    fotocamera = false
                    metti(inCoda: scansione.pageCount) { scansione.foto($0) }
                },
                annullato: { fotocamera = false },
                errore: { e in
                    fotocamera = false
                    errore = String(localized: "La fotocamera non ha funzionato: \(e.localizedDescription)")
                }
            )
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $libreria, selection: $scelte, selectionBehavior: .ordered, matching: .images)
        .onChange(of: scelte) {
            guard !scelte.isEmpty else { return }
            let foto = scelte
            scelte = []
            metti(inCoda: foto.count) { i in
                guard let dati = try? await foto[i].loadTransferable(type: Data.self) else { return nil }
                return await FotoScontrino.ridotta(dati)
            }
        }
        .fileImporter(isPresented: $file, allowedContentTypes: [.pdf, .image]) { esito in
            guard case .success(let url) = esito else { return }
            Task { if await CodaScontrini.apri(url, in: context) == nil { errore = String(localized: "In questo file non trovo uno scontrino. Se è un estratto conto, aprilo da Altro › Importa estratto conto.") } }
        }
        .sheet(item: $daRivedere) { s in NavigationStack { RevisioneScontrinoView(scontrino: s) } }
        .sheet(isPresented: $spesaManuale) { NavigationStack { MovimentoEditorView().destinazioni() } }
        .alert("Qualcosa non va", isPresented: Binding(get: { errore != nil }, set: { if !$0 { errore = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errore ?? "") }
        .alert("Accesso alla fotocamera negato", isPresented: $permessoNegato) {
            Button("Apri Impostazioni") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Per fotografare gli scontrini consenti a Bilancio di usare la fotocamera in Impostazioni › Bilancio. Intanto puoi scegliere una foto dalla libreria.")
        }
        .sensoryFeedback(.success, trigger: coda.inCorso) { prima, dopo in prima && !dopo && coda.rimaste == 0 }
    }

    // MARK: Parti

    private var vuoto: some View {
        ContentUnavailableView {
            Label("Nessuno scontrino", systemImage: "receipt")
        } description: {
            Text("Fotografali anche tutti insieme, uno dopo l'altro. Leggo io negozio, totale e prodotti, e collego l'addebito della carta quando arriva.").foregroundStyle(Tinta.secondario)
        }
        .padding(.bottom, 60)
    }

    // MARK: Azioni

    /// `chiesta`: l'utente ha toccato il pulsante. Se il permesso manca, aprendo la scheda non si torna a dirglielo ogni volta.
    private func apriFotocamera(chiesta: Bool) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: fotocamera = true
        case .notDetermined: Task { if await AVCaptureDevice.requestAccess(for: .video) { fotocamera = true } }
        default: permessoNegato = chiesta
        }
    }

    /// Se si esce dall'app subito dopo lo scatto, iOS lascia qualche secondo per finire di salvare e leggere.
    private func metti(inCoda numero: Int, foto: @escaping (Int) async -> Data?) {
        Task {
            var attivita = UIBackgroundTaskIdentifier.invalid
            func finita() {
                // `BloccoApp` protegge i file quando si esce dall'app: queste foto sono arrivate dopo
                if UIApplication.shared.applicationState == .background { Persistenza.proteggi() }
                if attivita != .invalid { UIApplication.shared.endBackgroundTask(attivita) }
                attivita = .invalid
            }
            attivita = UIApplication.shared.beginBackgroundTask(expirationHandler: finita)
            let perse = await coda.accoda(numero, in: context, foto: foto)
            if perse > 0 { errore = String(localized: "Foto non salvate: \(perse) su \(numero). Se sono su iCloud aspetta che si scarichino e riprova; se manca spazio sul telefono, liberane un po'.") }
            await coda.leggi(in: context)
            finita()
        }
    }
}
