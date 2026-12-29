import SwiftUI
import SwiftData

/// Cosa c'è in una copia, e il pulsante per rimetterla al posto dei dati attuali.
struct RiepilogoCopiaView: View {
    let copia: CopiaApribile
    /// Dalla schermata di recupero: il database non è aperto, quindi si riprova subito senza chiudere l'app.
    var finito: (() -> Void)?
    /// Quando i dati sono pronti a prendere il posto di quelli attuali.
    var riuscito: () -> Void = {}

    @State private var archivio: BackupAperto.Archivio?
    @State private var errore: String?
    @State private var conferma = false
    @State private var lavoro: LocalizedStringKey?
    /// Foto che adesso non arrivano da iCloud: si riprova, o si riparte senza.
    @State private var nonArrivate = 0
    @State private var fotoPerse = 0
    @State private var senzaCopia = false
    @State private var pronto = false

    var body: some View {
        List {
            if let a = archivio {
                Section {
                    LabeledContent("Fatta il", value: a.creatoIl.formatted(Date.stile.day().month(.wide).year().hour().minute()))
                    LabeledContent("Movimenti", value: a.movimenti.count.formatted())
                    if let primo = a.movimenti.map(\.data).min(), let ultimo = a.movimenti.map(\.data).max() {
                        LabeledContent("Periodo", value: "\(primo.breve) – \(ultimo.breve)")
                    }
                    LabeledContent("Conti", value: a.conti.count.formatted())
                    LabeledContent("Scontrini", value: a.scontrini.count.formatted())
                    LabeledContent("Strumenti d'investimento", value: a.strumenti.count.formatted())
                    if a.rovinata {
                        Label { Text("Ai movimenti di questa copia manca il loro conto: è un errore delle copie della prima versione. Se puoi, usane un'altra.") } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso)
                        }
                    }
                }
                Section {
                    Button("Riparti da questa copia", role: .destructive) { conferma = true }
                } footer: {
                    Text("Prende il posto di tutti i dati attuali. Quelli di adesso restano in una copia sul telefono, così puoi tornare indietro.").foregroundStyle(Tinta.secondario)
                }
            } else if let errore {
                ContentUnavailableView("La copia non si apre", systemImage: "externaldrive.badge.xmark", description: Text(errore).foregroundStyle(Tinta.secondario))
            }
        }
        .overlay { if archivio == nil && errore == nil { ProgressView("Apro la copia…") } }
        .overlay { if let lavoro { ProgressView { Text(lavoro) }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .disabled(lavoro != nil)
        .navigationBarBackButtonHidden(lavoro != nil)
        // con centinaia di foto da scaricare ci vogliono minuti: se lo schermo si spegne iOS sospende l'app e si ricomincia
        .onChange(of: lavoro == nil) { _, finito in UIApplication.shared.isIdleTimerDisabled = !finito }
        .navigationTitle(copia.data?.formatted(Date.stile.day().month(.wide)) ?? String(localized: "Copia"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard archivio == nil else { return }
            do { archivio = try await Task.detached { [copia] in try copia.archivio() }.value } catch { errore = error.localizedDescription }
        }
        .confirmationDialog("Sostituire i dati attuali?", isPresented: $conferma, titleVisibility: .visible) {
            // cambia tutti i dati, e da qui in poi anche cartella e codice della copia automatica: come per «Ricomincia da zero», chi trova l'app
            // aperta non deve poterlo fare
            Button("Sostituisci", role: .destructive) { Task { if await Autenticazione.chiedi(String(localized: "Sostituisci i dati di Bilancio")) { await scarica() } } }
        } message: { Text("Tornano i dati di questa copia.") }
        .alert("Foto non arrivate: \(nonArrivate)", isPresented: Binding(get: { nonArrivate > 0 }, set: { if !$0 { nonArrivate = 0 } })) {
            Button("Riprova") { Task { await scarica() } }
            Button("Riparti senza", role: .destructive) { Task { await ripristina() } }
            Button("Annulla", role: .cancel) {}
        } message: { Text("Sono nella copia, ma adesso non arrivano da iCloud. Controlla la connessione e riprova: senza, quegli scontrini restano senza foto.") }
        .alert("Non sono riuscito a ripristinare", isPresented: Binding(get: { archivio != nil && errore != nil }, set: { if !$0 { errore = nil } })) {
            Button("OK") {}
        } message: { Text("\(errore ?? "") I dati attuali non sono cambiati.") }
        .fullScreenCover(isPresented: $pronto) {
            ChiudiBilancioView(titolo: "Dati pronti", testo: "Chiudi Bilancio e riaprilo: trovi i dati della copia.", note: [
                fotoPerse > 0 ? "Foto di scontrini perse: \(fotoPerse). Nella copia non c'erano o erano rovinate." : nil,
                senzaCopia ? "I dati di prima non si leggono per intero: di quelli non ho potuto fare una copia." : nil,
            ].compactMap { $0 })
        }
    }

    /// Prima le foto, che possono essere ancora solo su iCloud.
    private func scarica() async {
        let nomi = Array(Set(archivio?.scontrini.compactMap(\.foto) ?? []))
        guard let arrivo = copia.scarica, !nomi.isEmpty else { return await ripristina() }
        lavoro = "Scarico le foto…"
        do {
            let mancano = try await Task.detached { try arrivo(nomi) { n in
                // un avviso arrivato in ritardo non deve far ricomparire l'attesa quando è finita
                Task { @MainActor in if lavoro != nil { lavoro = "Scarico le foto: \(n) di \(nomi.count)" } }
            } }.value
            lavoro = nil
            if mancano > 0 { nonArrivate = mancano } else { await ripristina() }
        } catch {
            lavoro = nil
            errore = error.localizedDescription
        }
    }

    private func ripristina() async {
        guard let archivio else { return }
        lavoro = "Preparo i dati…"
        defer { lavoro = nil }
        do {
            let copia = copia
            let container = Persistenza.container
            try? container?.mainContext.save()
            (fotoPerse, senzaCopia) = try await Task.detached {
                // Prima la copia dei dati di adesso: se l'app venisse chiusa a metà, il ripristino non deve applicarsi senza. Se non riesce si
                // va avanti lo stesso, perché è proprio quando i dati attuali hanno un problema che serve ripartire, ma si dice.
                var senzaCopia = false
                if let container, (try? BackupAperto.haDati(ModelContext(container))) != false { senzaCopia = (try? Backup.crea(da: container, primaDiCambiare: true)) == nil }
                var perse = 0
                try Backup.prepara(archivio) { nome in
                    let foto = copia.foto(nome)
                    if foto == nil { perse += 1 }
                    return foto
                }
                return (perse, senzaCopia)
            }.value
            riuscito()
            if let finito { finito() } else { pronto = true }
        } catch {
            errore = Backup.spiega(error)
        }
    }
}

/// Dopo un ripristino c'è una sola cosa da fare. Ciò che si scrivesse adesso finirebbe nei dati che stanno per essere sostituiti.
struct ChiudiBilancioView: View {
    let titolo: LocalizedStringKey
    let testo: LocalizedStringKey
    var note: [LocalizedStringKey] = []

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Tinta.entrate).accessibilityHidden(true)
            Text(titolo).font(.title2.bold())
            Text(testo).multilineTextAlignment(.center)
            ForEach(note.indices, id: \.self) { Text(note[$0]).font(.subheadline).multilineTextAlignment(.center) }
            Button(action: chiudi) { Text("Chiudi Bilancio").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .interactiveDismissDisabled()
    }

    /// Chiudendosi da sola l'app non passa dal background, dove `BloccoApp` rimette la protezione ai file: qui ci sono sia i dati di adesso
    /// sia quelli appena preparati, e senza resterebbero leggibili a telefono bloccato fino alla prossima apertura.
    private func chiudi() {
        try? Persistenza.container?.mainContext.save()
        Persistenza.proteggi()
        exit(0)
    }
}
