import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Copia cifrata: i tre passi per accenderla, poi com'è andata l'ultima e le poche cose che si possono volere.
struct CopiaView: View {
    @Environment(\.modelContext) private var context
    private let copia = CopiaAutomatica.unica
    /// Un solo selettore di cartelle per due scopi: due sulla stessa vista si intralciano.
    @State private var perEsportare = false
    @State private var scegli = false
    @State private var codiceDaMostrare: CodiceRecupero?
    @State private var codiceDaRimettere = false
    @State private var disattiva = false
    @State private var messaggio: String?

    var body: some View {
        Group {
            if copia.attiva { attiva } else { AttivaCopiaView() }
        }
        .navigationTitle("Copia cifrata")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var attiva: some View {
        List {
            Section {
                if let e = copia.errore {
                    Label { Text(e) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso) }
                    if manca { Button("Rimetti il codice di recupero") { codiceDaRimettere = true } } else { Button("Scegli la cartella…") { scegliCartella() } }
                }
                LabeledContent("Ultima copia", value: copia.ultima?.daQuanto ?? String(localized: "non ancora"))
                LabeledContent("Dove", value: copia.cartella ?? "")
                Button { Task { await copia.esegui(da: context.container) } } label: {
                    HStack {
                        Label("Fai una copia adesso", systemImage: "arrow.clockwise.icloud")
                        if copia.inCorso { Spacer(); ProgressView() }
                    }
                }
                .disabled(copia.inCorso)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !copia.suICloud { Text("Se questa cartella è solo sull'iPhone e lo perdi, perdi anche la copia: meglio iCloud Drive.").foregroundStyle(Tinta.secondario) }
                    Text("Ogni giorno, dopo aver aggiornato i conti. Restano le ultime 8 e la prima di ogni mese per un anno; ogni foto si salva una volta sola.").foregroundStyle(Tinta.secondario)
                }
            }
            Section {
                Button("Mostra il codice di recupero", systemImage: "key") { Task { await mostraCodice() } }
                Button("Salva una copia anche altrove…", systemImage: "externaldrive.badge.plus") { scegliCartella(perEsportare: true) }
                NavigationLink { RipristinaCifrataView() } label: { Label("Riparti da una copia…", systemImage: "arrow.counterclockwise") }
            }
            Section {
                if copia.errore == nil { Button("Cambia cartella…") { scegliCartella() } }
                Button("Spegni la copia automatica", role: .destructive) { disattiva = true }
            }
        }
        .fileImporter(isPresented: $scegli, allowedContentTypes: [.folder]) { esito in
            guard case .success(let cartella) = esito else { return }
            Task { perEsportare ? await esporta(in: cartella) : await cambia(cartella) }
        }
        .sheet(item: $codiceDaMostrare) { c in NavigationStack { CodiceView(codice: c) } }
        .sheet(isPresented: $codiceDaRimettere) { NavigationStack { RimettiCodiceView { Task { await copia.esegui(da: context.container) } } } }
        .confirmationDialog("Spegnere la copia automatica?", isPresented: $disattiva, titleVisibility: .visible) {
            Button("Spegni", role: .destructive) { copia.disattiva() }
        } message: { Text("Le copie già fatte restano dove sono. I dati nuovi saranno solo su questo iPhone.") }
        .alert(messaggio ?? "", isPresented: Binding(get: { messaggio != nil }, set: { if !$0 { messaggio = nil } })) { Button("OK") {} }
    }

    private func scegliCartella(perEsportare: Bool = false) {
        self.perEsportare = perEsportare
        scegli = true
    }

    private var manca: Bool { (try? CodiceRecupero.salvato()) == .some(nil) }

    private func cambia(_ cartella: URL) async {
        do {
            try copia.attiva(in: cartella)
            await copia.esegui(da: context.container)
        } catch { messaggio = error.localizedDescription }
    }

    private func esporta(in cartella: URL) async {
        do {
            try await copia.esporta(context.container, in: cartella)
            messaggio = String(localized: "Copia salvata e riletta. Si apre con lo stesso codice di recupero.")
        } catch { messaggio = String(localized: "La copia non è riuscita. \(error.localizedDescription)") }
    }

    private func mostraCodice() async {
        guard await Autenticazione.chiedi(String(localized: "Mostra il codice di recupero")) else { return }
        do { codiceDaMostrare = try CodiceRecupero.salvato() } catch { messaggio = error.localizedDescription }
        if codiceDaMostrare == nil, messaggio == nil { codiceDaRimettere = true }
    }
}

extension CodiceRecupero: Identifiable {
    var id: Data { segreto }
}

// MARK: - Accenderla

/// Tre passi in una schermata, una volta sola: salvare il codice, rimetterlo per conferma, scegliere la cartella.
struct AttivaCopiaView: View {
    @Environment(\.modelContext) private var context
    private let copia = CopiaAutomatica.unica
    @State private var codice: CodiceRecupero?
    @State private var riscritto = ""
    @State private var scegli = false
    @State private var errore: String?

    private var confermato: Bool { codice != nil && (try? CodiceRecupero(riscritto)) == codice }

    var body: some View {
        List {
            Section {
                Text("Una copia di tutto, ogni giorno, da sola. Se perdi l'iPhone riparti da lì. È cifrata prima di uscire dal telefono: su iCloud non la legge nessuno.")
                    .font(.subheadline)
            }
            Section {
                if let codice {
                    GruppiCodice(codice: codice)
                    Button("Copia il codice", systemImage: "doc.on.doc") { Appunti.copia(codice.testo) }
                } else {
                    Button("Mostra il codice di recupero", systemImage: "key") { Task { await prepara() } }
                    if let errore { Text(errore).font(.footnote) }
                }
            } header: { PassoCopia(1, "Salva il codice di recupero", fatto: confermato) } footer: {
                Text("Mettilo nel gestore di password. Senza, la copia non la apre più nessuno: nemmeno tu.").foregroundStyle(Tinta.secondario)
            }
            Section {
                CampoCodice(testo: $riscritto, atteso: codice)
            } header: { PassoCopia(2, "Riprendilo da lì e incollalo qui", fatto: confermato) }
            Section {
                Button { scegli = true } label: {
                    HStack {
                        Label("Scegli la cartella…", systemImage: "folder.badge.plus")
                        if copia.inCorso { Spacer(); ProgressView() }
                    }
                }
                .disabled(!confermato || copia.inCorso)
                if codice != nil, let errore { Text(errore).font(.footnote) }
            } header: { PassoCopia(3, "Scegli dove", fatto: false) } footer: {
                Text("Su iCloud Drive: creane una, per esempio «Bilancio». La prima copia parte subito.").foregroundStyle(Tinta.secondario)
            }
            Section { NavigationLink { RipristinaCifrataView() } label: { Label("Hai già una copia? Riparti da lì…", systemImage: "arrow.counterclockwise") } }
        }
        .listSectionSpacing(.compact)
        .task { await prepara() }
        .fileImporter(isPresented: $scegli, allowedContentTypes: [.folder]) { esito in
            guard case .success(let cartella) = esito else { return }
            do { try copia.attiva(in: cartella) } catch { errore = error.localizedDescription; return }
            UIPasteboard.general.items = []
            Task { await copia.esegui(da: context.container) }
        }
    }

    /// Il codice si crea una volta sola: chi lo ha appena salvato e torna qui, anche dopo che iOS ha chiuso l'app, ritrova lo stesso. Quello
    /// che c'era già si vede con Face ID, altrimenti per leggerlo basterebbe spegnere la copia.
    private func prepara() async {
        guard codice == nil else { return }
        do {
            if let c = try CodiceRecupero.salvato() {
                if await Autenticazione.chiedi(String(localized: "Mostra il codice di recupero")) { codice = c }
                return
            }
            let nuovo = CodiceRecupero()
            try nuovo.salva()
            codice = nuovo
        } catch { errore = error.localizedDescription }
    }
}

/// Numero e titolo di un passo; quando è fatto il numero diventa una spunta.
private struct PassoCopia: View {
    let numero: Int, titolo: LocalizedStringKey, fatto: Bool
    init(_ numero: Int, _ titolo: LocalizedStringKey, fatto: Bool) { self.numero = numero; self.titolo = titolo; self.fatto = fatto }

    var body: some View {
        Label { Text(titolo) } icon: { Image(systemName: fatto ? "checkmark.circle.fill" : "\(numero).circle.fill").foregroundStyle(fatto ? Tinta.entrate : .accentColor) }
            .font(.headline).textCase(nil).foregroundStyle(.primary)
            .accessibilityValue(fatto ? Text("Fatto") : Text("Da fare"))
    }
}

/// Il codice a gruppi di quattro, in colonne che si adattano al carattere.
private struct GruppiCodice: View {
    let codice: CodiceRecupero
    @ScaledMetric private var larghezza = 58.0

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: larghezza), spacing: 6)], spacing: 8) {
            ForEach(Array(codice.testo.split(separator: "-").enumerated()), id: \.offset) { _, g in Text(g).font(.callout.monospaced().weight(.medium)) }
        }
        .padding(.vertical, 4)
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Codice di recupero"))
        .accessibilityValue(Text(codice.testo).speechSpellsOutCharacters())
    }
}

/// Dove si rimette il codice: dice subito se è giusto o cosa non va.
private struct CampoCodice: View {
    @Binding var testo: String
    /// nil = va bene qualunque codice scritto senza errori.
    var atteso: CodiceRecupero?

    var body: some View {
        HStack {
            TextField("Codice", text: $testo, axis: .vertical)
                .font(.callout.monospaced()).textInputAutocapitalization(.characters).autocorrectionDisabled().textContentType(.password)
            if testo.isEmpty {
                PasteButton(payloadType: String.self) { testo = $0.first ?? "" }.labelStyle(.titleOnly).buttonBorderShape(.capsule)
            } else {
                Button("Cancella", systemImage: "xmark.circle.fill") { testo = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Tinta.secondario)
            }
        }
        if !testo.isEmpty { Label { Text(esito.testo) } icon: { Image(systemName: esito.giusto ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(esito.giusto ? Tinta.entrate : Tinta.avviso) }.font(.footnote) }
    }

    private var esito: (giusto: Bool, testo: String) {
        do {
            let c = try CodiceRecupero(testo)
            if let atteso, c != atteso { return (false, String(localized: "È un codice valido, ma non quello qui sopra.")) }
            return (true, String(localized: "È giusto."))
        } catch { return (false, error.localizedDescription) }
    }
}

/// Appunti solo di questo iPhone (non passano al Mac), che si svuotano da soli dopo cinque minuti.
enum Appunti {
    static func copia(_ testo: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: testo]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
    }
}

// MARK: - Il codice, dopo

private struct CodiceView: View {
    let codice: CodiceRecupero
    @Environment(\.dismiss) private var dismiss
    @State private var nuovo = false
    @State private var errore: String?

    var body: some View {
        List {
            Section {
                GruppiCodice(codice: codice)
                Button("Copia il codice", systemImage: "doc.on.doc") { Appunti.copia(codice.testo) }
            } footer: { Text("Apre tutte le copie cifrate. Tienilo solo nel gestore di password.").foregroundStyle(Tinta.secondario) }
            Section {
                Button("L'ha visto qualcun altro? Creane uno nuovo", role: .destructive) { nuovo = true }
                if let errore { Text(errore).font(.footnote) }
            }
        }
        .navigationTitle("Codice di recupero")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Fatto") { dismiss() } }
        .confirmationDialog("Creare un codice nuovo?", isPresented: $nuovo, titleVisibility: .visible) {
            Button("Crea un codice nuovo", role: .destructive) {
                do { try CodiceRecupero().salva(); CopiaAutomatica.unica.disattiva(); dismiss() } catch { errore = error.localizedDescription }
            }
        } message: { Text("Rifai i tre passi: le copie nuove useranno solo quello. Le vecchie si aprono ancora col codice di adesso: quando non ti servono più, elimina la loro cartella.") }
    }
}

/// Il codice non è più nel Portachiavi (succede se si toglie il codice dell'iPhone): si rimette quello del gestore di password.
private struct RimettiCodiceView: View {
    let fatto: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var testo = ""
    @State private var errore: String?

    var body: some View {
        List {
            Section {
                CampoCodice(testo: $testo)
                if let errore { Text(errore).font(.footnote) }
            } footer: { Text("È nel tuo gestore di password. Se l'hai perso, spegni la copia e riaccendila: ne avrai uno nuovo.").foregroundStyle(Tinta.secondario) }
        }
        .navigationTitle("Rimetti il codice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Salva") { do { try CodiceRecupero(testo).salva(); dismiss(); fatto() } catch { errore = error.localizedDescription } }
                    .disabled((try? CodiceRecupero(testo)) == nil)
            }
        }
    }
}

// MARK: - Ripartire da una copia

/// Cartella, codice, elenco delle copie. Se la copia automatica è accesa sa già tutto e mostra subito l'elenco.
struct RipristinaCifrataView: View {
    var finito: (() -> Void)?

    @State private var cartella: URL?
    @State private var testo = ""
    @State private var salvato: CodiceRecupero?
    @State private var voci: [CopiaCifrata.Voce] = []
    @State private var carico = false
    @State private var scegli = false
    @State private var errore: String?

    /// Quello di questo iPhone va bene solo se qualcuna di queste copie è sua: su un telefono nuovo serve quello del gestore di password.
    private var codice: CodiceRecupero? {
        if !testo.isEmpty { return try? CodiceRecupero(testo) }
        return salvato.flatMap { s in voci.contains { $0.è(di: s) } ? s : nil }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Cartella", value: cartella.map(CopiaCifrata.nome) ?? String(localized: "da scegliere"))
                Button(cartella == nil ? "Scegli la cartella…" : "Scegline un'altra…") { scegli = true }
                if let errore { Label { Text(errore) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso) } }
            } footer: { Text("Quella dove Bilancio salvava le copie, di solito su iCloud Drive.").foregroundStyle(Tinta.secondario) }
            if !voci.isEmpty {
                Section {
                    CampoCodice(testo: $testo)
                } header: { Text("Codice di recupero") } footer: {
                    Text(codice == nil || !testo.isEmpty ? "È nel tuo gestore di password." : "Serve solo se la copia è stata fatta con un codice diverso da quello di questo iPhone.").foregroundStyle(Tinta.secondario)
                }
            }
            if let codice, let cartella {
                let sue = voci.filter { $0.è(di: codice) }
                Section {
                    ForEach(sue.isEmpty ? voci : sue) { v in   // la cartella può essere stata rinominata
                        NavigationLink {
                            RiepilogoCopiaView(copia: CopiaCifrata.apribile(v, in: cartella, chiave: ChiaveCopie(codice)), finito: finito, riuscito: { ricorda(codice, cartella) })
                        } label: {
                            Text(v.data?.formatted(Date.stile.weekday(.wide).day().month(.wide).year().hour().minute()) ?? v.nome)
                        }
                    }
                } header: { if !voci.isEmpty { Text("Copie") } }
            }
        }
        .overlay { if carico { ProgressView("Cerco le copie…") } }
        .navigationTitle("Riparti da una copia")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $scegli, allowedContentTypes: [.folder]) { esito in
            if case .success(let u) = esito { cartella = u }
        }
        .task(id: cartella) {
            salvato = try? CodiceRecupero.salvato()
            if cartella == nil, CopiaAutomatica.unica.attiva { cartella = try? CopiaCifrata.cartellaRicordata() }
            guard let cartella else { return }
            carico = true
            defer { carico = false }
            do { voci = try await Task.detached { try CopiaCifrata.elenco(in: cartella) }.value; errore = nil }
            catch { voci = []; errore = error.localizedDescription }
        }
    }

    /// Su un telefono nuovo la copia automatica ricomincia da sola, nella stessa cartella e con lo stesso codice (che manca anche quando è
    /// accesa, se era stato tolto il codice dell'iPhone). Se il codice non si salva resta spenta: userebbe quello creato aprendo questa
    /// pagina, che non è nel gestore di password.
    private func ricorda(_ codice: CodiceRecupero, _ cartella: URL) {
        let attuale: CodiceRecupero?
        // Portachiavi illeggibile (il telefono si sta bloccando) non vuol dire che il codice manca: sostituirlo renderebbe inutile quello buono
        do { attuale = try CodiceRecupero.salvato() } catch { return }
        guard !CopiaAutomatica.unica.attiva || attuale == nil, (try? codice.salva()) != nil else { return }
        try? CopiaAutomatica.unica.attiva(in: cartella)
    }
}
