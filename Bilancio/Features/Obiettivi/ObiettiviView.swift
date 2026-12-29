import SwiftUI
import SwiftData

/// Obiettivi di risparmio: a che punto sono, quanto serve al mese, quando ci si arriva continuando così.
struct ObiettiviView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Obiettivo.ordine), SortDescriptor(\Obiettivo.creatoIl)]) private var obiettivi: [Obiettivo]
    @State private var progressi: [PersistentIdentifier: Obiettivi.Progresso] = [:]
    @State private var nuovo = false
    /// Quelli raggiunti che l'utente vede adesso per la prima volta.
    @State private var festa: Set<PersistentIdentifier> = []

    /// Ciò che cambia i conti: se cambia, si rifanno.
    private var firma: [String] { obiettivi.map { "\($0.persistentModelID.hashValue) \($0.importo) \($0.iniziale) \($0.scadenza?.timeIntervalSince1970 ?? 0) \($0.conto?.nome ?? "")" } }

    var body: some View {
        List {
            if !progressi.isEmpty {
                Testata(numero: progressi.values.reduce(0) { $0 + $1.accantonato.rounded() }.euroTondo, testo: riassunto)   // la somma di ciò che si legge sotto
                Section {
                    ForEach(obiettivi) { o in
                        if let p = progressi[o.persistentModelID] {
                            NavigationLink { DettaglioObiettivoView(obiettivo: o) } label: { RigaObiettivo(obiettivo: o, progresso: p, festeggia: festa.contains(o.persistentModelID)) }
                        }
                    }
                    .onMove(perform: sposta)
                } footer: {
                    if obiettivi.count > 1 { Text("I risparmi riempiono prima quelli in alto: tieni premuto e trascina per cambiare l'ordine.").foregroundStyle(Tinta.secondario) }
                }
            }
        }
        .listSectionSpacing(20)
        .overlay {
            if obiettivi.isEmpty {
                ContentUnavailableView {
                    Label("Nessun obiettivo", systemImage: "target")
                } description: {
                    Text("Un viaggio, una scorta per gli imprevisti, l'anticipo della casa: dimmi quanto ti serve e ti dico quanto mettere da parte e quando ci arrivi.").foregroundStyle(Tinta.secondario)
                } actions: {
                    Button("Nuovo obiettivo") { nuovo = true }.tastoPrincipale()
                }
                .sfondoPagina()
            }
        }
        .navigationTitle("Obiettivi")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Nuovo obiettivo", systemImage: "plus") { nuovo = true } }
        .sheet(isPresented: $nuovo) { NavigationStack { EditorObiettivo(obiettivo: nil) } }
        .sensoryFeedback(.success, trigger: festa) { _, nuovi in !nuovi.isEmpty }
        .task(id: firma) { carica() }
    }

    private func carica() {
        progressi = Dictionary(uniqueKeysWithValues: Obiettivi.progressi(in: context).map { ($0.obiettivo.persistentModelID, $0.progresso) })
        let raggiunti = obiettivi.filter { $0.raggiuntoIl == nil && progressi[$0.persistentModelID]?.raggiunto == true }
        guard !raggiunti.isEmpty else { return }
        for o in raggiunti { o.raggiuntoIl = Date() }   // si festeggia una volta sola
        try? context.save()
        withAnimation(.bouncy) { festa = Set(raggiunti.map(\.persistentModelID)) }
    }

    private func sposta(_ origine: IndexSet, _ destinazione: Int) {
        var v = obiettivi
        v.move(fromOffsets: origine, toOffset: destinazione)
        for (i, o) in v.enumerated() { o.ordine = i }
        try? context.save()
        carica()
    }

    private var riassunto: String {
        let servono = progressi.values.reduce(0) { $0 + ($1.alMese ?? 0) }
        guard servono > 0 else { return String(localized: "da parte per i tuoi obiettivi.") }
        // il ritmo dei risparmi generali: quello di un conto dedicato si legge nel suo obiettivo
        if let ritmo = obiettivi.first(where: { $0.conto == nil }).flatMap({ progressi[$0.persistentModelID]?.ritmo }) {
            return String(localized: "da parte. Per arrivare in tempo servono \(servono.euroTondo) al mese, e di solito te ne restano \(max(0, ritmo).euroTondo).")
        }
        return String(localized: "da parte. Per arrivare in tempo servono \(servono.euroTondo) al mese.")
    }
}

/// Icona di un obiettivo, nel suo colore.
struct IconaObiettivo: View {
    let icona: String
    let coloreHex: String
    var dimensione: CGFloat = 36

    var body: some View {
        Image(systemName: icona).font(.system(size: dimensione * 0.42, weight: .semibold)).foregroundStyle(.white)
            .frame(width: dimensione, height: dimensione).background(Color(hex: coloreHex), in: Circle()).accessibilityHidden(true)
    }
}

private struct RigaObiettivo: View {
    let obiettivo: Obiettivo
    let progresso: Obiettivi.Progresso
    let festeggia: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                IconaObiettivo(icona: obiettivo.icona, coloreHex: obiettivo.coloreHex)
                VStack(alignment: .leading, spacing: 2) {
                    Text(obiettivo.nome).font(.headline)
                    Text("\(progresso.accantonato.euroTondo) di \(progresso.importo.euroTondo)").font(.subheadline).monospacedDigit().foregroundStyle(Tinta.secondario)
                }
            }
            HStack(spacing: 10) {
                ProgressView(value: progresso.quota).tint(progresso.raggiunto ? Tinta.entrate : .accentColor).accessibilityHidden(true)
                Text(CalcoliDashboard.percentoTondo(progresso.quota.arrotondataPerDifetto)).font(.subheadline.weight(.semibold)).monospacedDigit().fixedSize()
            }
            StatoObiettivo(progresso: progresso, scadenza: obiettivo.scadenza).symbolEffect(.bounce.up, options: .repeat(2), value: festeggia)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private extension Double {
    /// 0,997 → 0,99: "100%" si legge solo quando è vero.
    var arrotondataPerDifetto: Double { (self * 100).rounded(.down) / 100 }
}

/// Quanto serve al mese e quando ci si arriva, con un'icona che dice se va bene.
struct StatoObiettivo: View {
    let progresso: Obiettivi.Progresso
    let scadenza: Date?

    private enum Esito { case raggiunto, bene, attenzione, neutro }

    var body: some View {
        let (testo, esito) = stato
        Label {
            Text(testo).foregroundStyle(esito == .raggiunto ? Color.primary : Tinta.secondario)
        } icon: {
            switch esito {
            case .raggiunto: Image(systemName: "checkmark.seal.fill").foregroundStyle(Tinta.entrate)
            case .bene: Image(systemName: "checkmark.circle").foregroundStyle(Tinta.entrate)
            case .attenzione: Image(systemName: "exclamationmark.triangle").foregroundStyle(Tinta.avviso)
            case .neutro: Image(systemName: "calendar").foregroundStyle(Tinta.secondario)
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var stato: (String, Esito) {
        let p = progresso, mese = Date().inizioMese
        if p.raggiunto { return (String(localized: "Ce l'hai fatta."), .raggiunto) }
        let quando = p.arrivo?.meseAnno
        guard let scadenza else {
            if let quando { return (String(localized: "Continuando così ci arrivi entro \(quando)."), .neutro) }
            return p.ritmo == nil ? (String(localized: "Tra due mesi interi di movimenti saprò dirti quando ci arrivi."), .neutro)
                : (String(localized: "Negli ultimi mesi non è rimasto nulla da mettere da parte."), .attenzione)
        }
        if scadenza.inizioMese < mese { return (String(localized: "La data è passata e mancano \(p.mancano.euroTondo)."), .attenzione) }
        let servono = String(localized: "Servono \((p.alMese ?? p.mancano).euroTondo) al mese.")
        if let arrivo = p.arrivo, let quando {
            let ritardo = calendario.dateComponents([.month], from: scadenza.inizioMese, to: arrivo).month ?? 0
            if ritardo <= 0 { return (servono + " " + String(localized: "Continuando così ci arrivi in tempo, entro \(quando)."), .bene) }
            return (servono + " " + (ritardo == 1 ? String(localized: "Continuando così ci arrivi entro \(quando), un mese dopo.")
                                     : ritardo < 24 ? String(localized: "Continuando così ci arrivi entro \(quando), \(ritardo) mesi dopo.")
                                     : String(localized: "Continuando così ci arrivi entro \(quando), \(ritardo / 12) anni dopo.")), .attenzione)
        }
        return p.ritmo == nil ? (servono, .neutro) : (servono + " " + String(localized: "Negli ultimi mesi non è rimasto nulla da mettere da parte."), .attenzione)
    }
}
