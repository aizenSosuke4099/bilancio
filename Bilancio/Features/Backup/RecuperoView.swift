import SwiftUI

/// Al posto dell'app quando il database non si apre: i dati restano dove sono, si riprova o si riparte da una copia.
struct RecuperoView: View {
    let errore: Error
    let riprova: () -> Void

    /// Dati più nuovi dell'app: da una copia si perderebbero gli stessi campi, serve solo l'app nuova.
    private var appVecchia: Bool { if case Persistenza.Errore.appVecchia = errore { true } else { false } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Image(systemName: appVecchia ? "clock.arrow.circlepath" : "externaldrive.badge.exclamationmark")
                            .font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
                        Text(appVecchia ? "Serve la versione nuova di Bilancio" : "Non riesco ad aprire i dati").font(.title2.bold())
                        if appVecchia {
                            Text("Quella installata è più vecchia dei tuoi dati e ne cancellerebbe una parte, quindi non li apro. Sono intatti: installa l'ultima versione dal Mac con installa.sh.")
                        } else {
                            Text("Sono ancora su questo iPhone, non è stato cancellato nulla. Riprova; se non basta, riparti da una copia.")
                        }
                        Button { riprova() } label: { Text("Riprova").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                    }
                    .padding(.vertical, 8)
                }
                if Backup.ripristinoInSospeso {
                    Section {
                        Button("Lascia stare il ripristino") { Backup.rinunciaAlRipristino(); riprova() }
                    } footer: { Text("Stavi ripartendo da una copia. Così tornano i dati di prima.").foregroundStyle(Tinta.secondario) }
                }
                if !appVecchia {
                    ElencoCopieLocali(titolo: "Copie sul telefono", finito: riprova)
                    Section { NavigationLink { RipristinaCifrataView(finito: riprova) } label: { Label("Riparti da una copia cifrata…", systemImage: "lock.icloud") } }
                }
                Section("Dettagli per chi deve ripararlo") {
                    Text((errore as NSError).debugDescription).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            .navigationTitle("Bilancio")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Le copie sul telefono: si toccano per vedere cosa contengono e ripartire da lì.
struct ElencoCopieLocali: View {
    var titolo: LocalizedStringKey?
    var finito: (() -> Void)?
    @State private var copie = Backup.elenco()
    @State private var daEliminare: URL?

    var body: some View {
        Section {
            if copie.isEmpty { Text("Nessuna copia sul telefono").foregroundStyle(Tinta.secondario) }
            ForEach(copie, id: \.self) { c in
                NavigationLink { RiepilogoCopiaView(copia: .locale(c), finito: finito) } label: {
                    VStack(alignment: .leading) {
                        Text(Backup.data(c)?.formatted(Date.stile.weekday(.wide).day().month(.wide).hour().minute()) ?? c.lastPathComponent)
                        if Backup.èPrimaDiCambiare(c) { Text("Fatta prima di sostituire i dati").font(.footnote).foregroundStyle(Tinta.secondario) }
                    }
                }
                .swipeActions(allowsFullSwipe: false) { Button("Elimina", role: .destructive) { daEliminare = c } }
            }
        } header: {
            if let titolo { Text(titolo) }
        } footer: {
            Text("L'app ne fa una alla settimana e tiene le ultime 4, più quelle fatte prima di sostituire i dati. Restano dentro Bilancio, dietro Face ID.").foregroundStyle(Tinta.secondario)
        }
        .confirmationDialog("Eliminare questa copia?", isPresented: Binding(get: { daEliminare != nil }, set: { if !$0 { daEliminare = nil } }), titleVisibility: .visible) {
            Button("Elimina la copia", role: .destructive) {
                if let d = daEliminare { try? FileManager.default.removeItem(at: d) }
                copie = Backup.elenco()
            }
        } message: { Text("Non si può recuperare.") }
        .onAppear { copie = Backup.elenco() }
    }
}
