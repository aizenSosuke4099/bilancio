import SwiftUI
import SwiftData

/// Movimenti di un periodo, giorno per giorno, con ricerca e filtri (tipo, conto, categoria). Vista "pushata".
/// Con un filtro di categoria di uno scontrino diviso conta solo la sua parte: "5,20 € di 85,00 €".
struct ElencoMovimentiPeriodoView: View {
    let filtro: FiltroMovimenti

    @Environment(\.modelContext) private var context
    @Query(sort: \Categoria.ordine) private var categorie: [Categoria]
    @Query(sort: \Conto.ordine) private var conti: [Conto]
    @State private var ricerca = ""
    @State private var tipo: TipoMovimento?
    @State private var conto: PersistentIdentifier?
    /// Categoria, sottocategoria ed esercente. Il periodo è quello di `filtro`.
    @State private var ambito: AmbitoSpese

    @State private var righe: [RigaElenco] = []
    @State private var spese: [Spesa] = []
    @State private var elenco = ElencoPerGiorno()
    @State private var letto = false

    init(filtro: FiltroMovimenti) {
        self.filtro = filtro
        _tipo = State(initialValue: filtro.tipo)
        _conto = State(initialValue: filtro.conto)
        _ambito = State(initialValue: (filtro.spese ?? AmbitoSpese(da: filtro.da, a: filtro.a)).nel(AmbitoSpese(da: filtro.da, a: filtro.a)))
    }

    var body: some View {
        List {
            if elenco.numero > 0 { totali.listRowSeparator(.hidden) }
            ForEach(elenco.giorni) { g in
                Section {
                    ForEach(g.voci) { v in NavigationLink(value: Destinazione.movimento(v.id)) { RigaMovimento(v, conData: false) } }
                } header: {
                    Text(g.id.titoloGiorno).font(.subheadline.weight(.semibold)).foregroundStyle(Tinta.secondario)
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .overlay {
            if letto, elenco.numero == 0 {
                ContentUnavailableView("Nessun movimento", systemImage: "tray",
                                       description: Text(filtri.isEmpty && ricerca.isEmpty ? "In questo periodo non ci sono movimenti." : "Prova a cambiare ricerca o filtri.").foregroundStyle(Tinta.secondario))
            }
        }
        .safeAreaBar(edge: .top) { if !filtri.isEmpty { barraFiltri } }
        .searchable(text: $ricerca, prompt: "Negozio, nota, importo")
        .navigationTitle(filtro.titolo)
        .navigationSubtitle(periodo)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { menuFiltri } }
        .ricalcola(quando: filtro, leggi)
        .task(id: Vista(tipo: tipo, conto: conto, ambito: ambito, ricerca: ricerca, righe: righe.count)) { filtra() }
    }

    // MARK: Letture

    private struct Vista: Equatable {
        let tipo: TipoMovimento?, conto: PersistentIdentifier?, ambito: AmbitoSpese, ricerca: String, righe: Int
    }

    /// Un mese alla volta, dal più recente: con anni di movimenti i primi si vedono subito.
    private func leggi() async {
        var primo = FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])
        primo.fetchLimit = 1
        let da = max(filtro.da, (try? context.fetch(primo))?.first?.data ?? Date())   // "tutti" parte da un passato lontanissimo
        var nuove: [RigaElenco] = []
        var mese = min(filtro.a, Date().aggiungendo(mesi: 12)).aggiungendo(giorni: -1).inizioMese
        while mese >= da.inizioMese {
            nuove += Contabilita.movimenti(da: max(mese, filtro.da), a: min(mese.inizioMeseSuccessivo, filtro.a), in: context).map(RigaElenco.init)
            if !letto, !nuove.isEmpty { righe = nuove }
            await Task.yield()
            if Task.isCancelled { return }
            mese = mese.aggiungendo(mesi: -1)
        }
        spese = await MesiLetti.leggi(da: da, a: filtro.a, in: context).flatMap(\.spese)
        guard !Task.isCancelled else { return }
        righe = nuove
        letto = true
        filtra()
    }

    private func filtra() {
        // arrivando da una pagina di spesa le entrate si vedono solo se si chiedono
        let quote = ElencoPerGiorno.quote(ambito, spese: spese, righe: righe, conEntrate: filtro.spese == nil || tipo == .entrata)
        elenco = ElencoPerGiorno(righe, tipo: tipo, conto: conto, quote: quote, ricerca: ricerca)
    }

    // MARK: Parti

    private var periodo: String { filtro.da == .distantPast || filtro.titolo == ambito.nomePeriodo() ? "" : ambito.nomePeriodo() }

    private var totali: some View {
        let t = elenco.totali
        let importi: [(LocalizedStringKey, Double)] = [("Entrate", t.entrate), ("Spese", t.spese), ("Investito", t.investito)].filter { abs($0.1) >= 0.005 }
        let tondi = importi.contains { abs($0.1) >= 1000 }   // coi centesimi quattro numeri non ci starebbero
        return FilaNumeri(voci: [.init(titolo: "Movimenti", valore: String(elenco.numero))] + importi.map { .init(titolo: $0.0, valore: tondi ? $0.1.euroTondo : $0.1.euro) })
    }

    /// I filtri attivi, ognuno con la sua croce.
    private var filtri: [(nome: String, togli: () -> Void)] {
        var f: [(String, () -> Void)] = []
        if let tipo { f.append((tipo.etichetta, { self.tipo = nil })) }
        if let id = conto, let c = conti.first(where: { $0.persistentModelID == id }) { f.append((c.nome, { conto = nil })) }
        if ambito.senzaCategoria { f.append((String(localized: "Senza categoria"), { ambito.senzaCategoria = false })) }
        if let id = ambito.categoria, let c = categorie.first(where: { $0.persistentModelID == id }) { f.append((c.nome, { ambito.categoria = nil; ambito.sottocategoria = nil })) }
        if let s = ambito.sottocategoria { f.append((s.isEmpty ? String(localized: "Senza dettaglio") : Tassonomia.mostra(s), { ambito.sottocategoria = nil })) }
        if let e = ambito.esercente { f.append((e.isEmpty ? String(localized: "Senza nome") : e, { ambito.esercente = nil })) }
        return f
    }

    private var barraFiltri: some View {
        let attivi = filtri
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(attivi.indices, id: \.self) { i in
                    Button { attivi[i].togli() } label: {
                        HStack(spacing: 6) { Text(attivi[i].nome); Image(systemName: "xmark").font(.caption2.weight(.bold)) }.font(.subheadline)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Togli il filtro \(attivi[i].nome)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }

    private enum SceltaCategoria: Hashable { case tutte, senza, una(PersistentIdentifier) }

    private var menuFiltri: some View {
        Menu {
            Picker("Tipo", selection: $tipo) {
                Text("Tutti i tipi").tag(TipoMovimento?.none)
                ForEach(TipoMovimento.allCases) { Label($0.etichetta, systemImage: $0.icona).tag(Optional($0)) }
            }
            .pickerStyle(.menu)
            Picker("Conto", selection: $conto) {
                Text("Tutti i conti").tag(PersistentIdentifier?.none)
                ForEach(conti) { Label($0.nome, systemImage: $0.tipo.icona).tag(Optional($0.persistentModelID)) }
            }
            .pickerStyle(.menu)
            Picker("Categoria", selection: Binding(
                get: { ambito.senzaCategoria ? .senza : ambito.categoria.map(SceltaCategoria.una) ?? .tutte },
                set: { (nuova: SceltaCategoria) in
                    ambito.sottocategoria = nil
                    ambito.senzaCategoria = nuova == .senza
                    if case .una(let id) = nuova { ambito.categoria = id } else { ambito.categoria = nil }
                }
            )) {
                Text("Tutte le categorie").tag(SceltaCategoria.tutte)
                Text("Senza categoria").tag(SceltaCategoria.senza)
                ForEach(categorie) { Label($0.nome, systemImage: $0.icona).tag(SceltaCategoria.una($0.persistentModelID)) }
            }
            .pickerStyle(.menu)
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Filtri")
    }
}
