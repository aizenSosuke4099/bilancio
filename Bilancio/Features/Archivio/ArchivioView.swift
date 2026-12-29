import SwiftUI
import SwiftData

/// Tutti gli scontrini, per negozio o per mese. In alto quelli da controllare.
struct ArchivioView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Scontrino> { $0.statoRaw == "" || $0.statoRaw == "daControllare" }, sort: \Scontrino.data, order: .reverse) private var scontrini: [Scontrino]
    @Query(filter: #Predicate<Scontrino> { $0.statoRaw == "daControllare" }, sort: \Scontrino.creatoIl, order: .reverse) private var daControllare: [Scontrino]
    @AppStorage("archivio.perMese") private var perMese = false
    @State private var ricerca = ""
    @State private var gruppi: [GruppoScontrini] = []
    @State private var daRivedere: Scontrino?
    /// Cresce ogni volta che si torna qui: in un dettaglio o in una revisione possono essere cambiati nome, data e totale.
    @State private var ritorni = 0

    var body: some View {
        List {
            StatoCodaScontrini()
            if ricerca.isEmpty, !daControllare.isEmpty {
                Section("Da controllare") {
                    ForEach(daControllare) { s in RigaDaControllare(scontrino: s) { daRivedere = s } }
                }
            }
            if perMese {
                ForEach(gruppi) { g in
                    Section {
                        ForEach(g.scontrini) { s in NavigationLink(value: Destinazione.scontrino(s.persistentModelID)) { RigaScontrinoElenco(scontrino: s) } }
                    } header: {
                        HStack { Text(g.nome); Spacer(); Text(g.totale.euro).monospacedDigit() }
                    }
                }
            } else if !gruppi.isEmpty {
                Section {
                    ForEach(gruppi) { g in
                        NavigationLink { NegozioArchivioView(negozio: g.id, ricerca: ricerca) } label: { RigaNegozioArchivio(gruppo: g) }
                    }
                } header: { if let primo = scontrini.last { Text("Dal \(primo.data.formatted(Date.stile.day().month(.wide).year()))") } }
            }
        }
        .overlay {
            if scontrini.isEmpty {
                ContentUnavailableView("Nessuno scontrino", systemImage: "receipt", description: Text("Quelli che fotografi finiscono qui, divisi per negozio e per mese.").foregroundStyle(Tinta.secondario)).sfondoPagina()
            } else if gruppi.isEmpty, !ricerca.isEmpty {
                ContentUnavailableView.search(text: ricerca).sfondoPagina()
            }
        }
        .navigationTitle("Archivio scontrini")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $ricerca, prompt: "Negozio o prodotto")
        .toolbar {
            if !scontrini.isEmpty {
                ToolbarItem(placement: .principal) {
                    Picker("Raggruppa", selection: $perMese) {
                        Text("Negozi").tag(false)
                        Text("Mesi").tag(true)
                    }
                    .pickerStyle(.segmented).frame(maxWidth: 220)
                }
            }
        }
        .onAppear { ritorni += 1 }
        .sheet(item: $daRivedere, onDismiss: { ritorni += 1 }) { s in NavigationStack { RevisioneScontrinoView(scontrino: s) } }
        // raggruppare e cercare costa: si fa quando cambia qualcosa, non a ogni ridisegno
        .task(id: Chiave(quanti: scontrini.count, ritorni: ritorni, ricerca: ricerca, perMese: perMese)) {
            if !ricerca.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }   // si sta ancora scrivendo
            guard !Task.isCancelled else { return }
            gruppi = GruppoScontrini.raggruppa(GruppoScontrini.cerca(ricerca, tra: scontrini, in: context), perMese: perMese)
        }
    }

    private struct Chiave: Equatable { var quanti, ritorni: Int; var ricerca: String; var perMese: Bool }
}

/// Scontrini dello stesso negozio o dello stesso mese.
struct GruppoScontrini: Identifiable {
    let id: String
    let nome: String
    let scontrini: [Scontrino]
    let totale: Double

    /// Negozi dal più recente; mesi dall'ultimo.
    static func raggruppa(_ scontrini: [Scontrino], perMese: Bool) -> [GruppoScontrini] {
        var ordine: [String] = [], per: [String: [Scontrino]] = [:]
        for s in scontrini {   // già dal più recente
            let k = perMese ? s.data.inizioMese.formatted(.iso8601) : s.negozio
            if per[k] == nil { ordine.append(k) }
            per[k, default: []].append(s)
        }
        return ordine.map { k in
            let g = per[k]!
            let nome = perMese ? g[0].data.meseAnno.capitalized(with: .current) : k.isEmpty ? String(localized: "Senza nome") : k
            return GruppoScontrini(id: k, nome: nome, scontrini: g, totale: g.reduce(0) { $0 + $1.totaleInEuro })
        }
    }

    /// Per negozio, o per un prodotto comprato (anche col nome corretto dall'utente). Senza ricerca quelli a posto: quelli da controllare
    /// stanno già in alto, e di alcuni il totale non è ancora sicuro.
    static func cerca(_ testo: String, tra scontrini: [Scontrino], in context: ModelContext) -> [Scontrino] {
        let q = testo.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return scontrini.filter { $0.statoRaw == "" } }
        var trovati = Set<PersistentIdentifier>()
        for p in (try? context.fetch(FetchDescriptor<Prodotto>(predicate: #Predicate { $0.nome.localizedStandardContains(q) }))) ?? [] {
            for r in p.righe { if let s = r.scontrino { trovati.insert(s.persistentModelID) } }
        }
        for s in (try? context.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.negozio.localizedStandardContains(q) || $0.testoOCR.localizedStandardContains(q) }))) ?? [] {
            trovati.insert(s.persistentModelID)
        }
        return scontrini.filter { trovati.contains($0.persistentModelID) }
    }
}

private struct RigaNegozioArchivio: View {
    let gruppo: GruppoScontrini

    var body: some View {
        HStack(spacing: 12) {
            IconaCategoria(categoria: gruppo.scontrini.first { $0.movimento?.categoria != nil }?.movimento?.categoria, dimensione: 36)
            RigaConValore(valore: Text(gruppo.totale.euro)) {
                Text(gruppo.nome)
                Text(gruppo.scontrini.count == 1 ? "1 scontrino · \(gruppo.scontrini[0].data.giornoMese)" : "\(gruppo.scontrini.count) scontrini · \(gruppo.scontrini[0].data.giornoMese)")
                    .font(.footnote).foregroundStyle(Tinta.secondario)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// Scontrini di un negozio, con le sue spese e il modo di cambiargli nome.
struct NegozioArchivioView: View {
    let negozio: String
    let ricerca: String
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var scontrini: [Scontrino]
    @State private var elenco: [Scontrino] = []
    @State private var altri: [String] = []
    @State private var rinomina = false
    @State private var nuovoNome = ""
    @State private var unireCon: String?

    init(negozio: String, ricerca: String) {
        self.negozio = negozio
        self.ricerca = ricerca
        _scontrini = Query(filter: #Predicate<Scontrino> { $0.negozio == negozio && ($0.statoRaw == "" || $0.statoRaw == "daControllare") }, sort: \Scontrino.data, order: .reverse)
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Totale degli scontrini") { Text(elenco.reduce(0) { $0 + $1.totaleInEuro }.euro).font(.body.bold().monospacedDigit()).foregroundStyle(Color.primary) }
                if let m = scontrini.first(where: { $0.movimento != nil })?.movimento, !m.titolo.isEmpty {
                    NavigationLink(value: Destinazione.spese(AmbitoSpese(da: inizioAnno(m.data.anno), a: inizioAnno(m.data.anno + 1), esercente: m.titolo))) { Label("Tutte le spese qui", systemImage: "chart.bar.xaxis") }
                }
            } footer: { Text("Nelle spese ci sono anche i pagamenti senza scontrino.").foregroundStyle(Tinta.secondario) }
            Section(ricerca.isEmpty ? "Scontrini" : "Con «\(ricerca)»") {
                ForEach(elenco) { s in NavigationLink(value: Destinazione.scontrino(s.persistentModelID)) { RigaScontrinoElenco(scontrino: s, conNegozio: false) } }
            }
        }
        .navigationTitle(negozio.isEmpty ? String(localized: "Senza nome") : negozio)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button("Cambia nome", systemImage: "pencil") { nuovoNome = negozio; rinomina = true }
                if !altri.isEmpty {
                    Menu("Unisci a", systemImage: "arrow.triangle.merge") { ForEach(altri, id: \.self) { n in Button(n) { unireCon = n } } }
                }
            } label: { Label("Azioni", systemImage: "ellipsis") }
        }
        .task(id: scontrini.count) {
            elenco = GruppoScontrini.cerca(ricerca, tra: scontrini, in: context)
            altri = SalvataggioScansione.negoziEsistenti(in: context).filter { $0 != negozio }.sorted()
        }
        .alert("Cambia nome", isPresented: $rinomina) {
            TextField("Nome", text: $nuovoNome)
            Button("Annulla", role: .cancel) {}
            Button("Salva") { applica(nuovoNome) }
        } message: { Text("Vale per tutti gli scontrini e i pagamenti di questo negozio, passati e futuri.") }
        .confirmationDialog("Unire i negozi?", isPresented: Binding(get: { unireCon != nil }, set: { if !$0 { unireCon = nil } }), titleVisibility: .visible) {
            Button("Unisci a \(unireCon ?? "")") { if let n = unireCon { applica(n) } }
        } message: { Text("Scontrini e pagamenti di «\(negozio)» passano a «\(unireCon ?? "")».") }
    }

    private func applica(_ nome: String) {
        SalvataggioScansione.rinomina(negozio: negozio, in: nome, context: context)
        try? context.save()
        dismiss()
    }
}
