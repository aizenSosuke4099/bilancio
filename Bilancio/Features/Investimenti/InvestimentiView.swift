import SwiftUI
import SwiftData

/// Scheda Investimenti, in una schermata: quanto vale, come è andata, dove sono i soldi. Ciò che non va si vede per primo.
struct InvestimentiView: View {
    @Environment(\.modelContext) private var context
    @AppStorage(Prezzi.chiaveUltimoAggiornamento) private var aggiornatoIl: Double = 0
    @AppStorage("investimenti.vista") private var vista = Vista.strumenti
    @Query(sort: \PianoPAC.nome) private var piani: [PianoPAC]
    @Query(filter: #Predicate<Strumento> { $0.archiviato }, sort: \Strumento.nome) private var archiviati: [Strumento]
    @State private var riepilogo: RiepilogoInvestimenti?
    @State private var foglio: Foglio?
    @State private var importa = false

    private enum Vista: String { case strumenti, piattaforme, tipi }
    private enum Foglio: Identifiable {
        case strumento, piano(PianoPAC?)
        var id: AnyHashable { switch self { case .strumento: "strumento"; case .piano(let p): p?.persistentModelID ?? AnyHashable("piano") } }
    }

    var body: some View {
        ScrollView {
            if let r = riepilogo {
                if r.voci.isEmpty && r.daAssegnare.isEmpty { vuoto } else { contenuto(r) }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Investimenti")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("Aggiungi", systemImage: "plus") {
                Button("Strumento", systemImage: "chart.line.uptrend.xyaxis") { foglio = .strumento }
                Button("Piano di accumulo", systemImage: "calendar") { foglio = .piano(nil) }
                Button("File del broker", systemImage: "square.and.arrow.down") { importa = true }
            }
        }
        .navigationDestination(isPresented: $importa) { ImportaEstrattoView() }
        .refreshable {
            await Prezzi.aggiornaTutto(in: context)
            await PAC.generaSeServe(in: context)
        }
        .ricalcola(quando: aggiornatoIl) { riepilogo = RiepilogoInvestimenti(in: context) }
        .task { await PAC.generaSeServe(in: context) }
        .sheet(item: $foglio) { f in
            switch f {
            case .strumento: StrumentoEditorView(strumento: nil)
            case .piano(let p): PianoPACEditorView(piano: p)
            }
        }
    }

    private func contenuto(_ r: RiepilogoInvestimenti) -> some View {
        VStack(spacing: 12) {
            Apri { SpiegazioneInvestimentiView(riepilogo: r) } label: {
                TestataInvestimenti(titolo: Text("Oggi valgono"), valore: r.valore, guadagno: r.guadagno, versato: r.versato, investito: r.investito, apre: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Mostra come si arriva a questi numeri")
            daGuardare(r)
            if r.andamento.count >= 2 { GraficoAndamento(punti: r.andamento).frame(height: 158) }
            if !r.voci.isEmpty { classifica(r) }
            altro
            Group {
                if r.andamento.count < 2 { Text("Il grafico compare dal mese prossimo: ogni mese si aggiunge un punto.") }
                if aggiornatoIl > 0 {
                    let d = Date(timeIntervalSince1970: aggiornatoIl)
                    Text(String(localized: "Prezzi letti il \(d.giornoMese) alle \(d.formatted(Date.stile.hour().minute()))").eliso)
                }
            }
            .font(.footnote).foregroundStyle(Tinta.secondario).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    /// Prezzi fermi e versamenti senza strumento.
    @ViewBuilder private func daGuardare(_ r: RiepilogoInvestimenti) -> some View {
        let fermi = r.voci.filter(\.fermo).map(\.strumento)
        if !fermi.isEmpty || !r.daAssegnare.isEmpty {
            SchedaRighe {
                if !fermi.isEmpty {
                    Apri {
                        if fermi.count == 1 { DettaglioStrumentoView(strumento: fermi[0]) } else { GruppoInvestimentiView(titolo: String(localized: "Prezzi fermi"), strumenti: fermi) }
                    } label: { RigaCollegamentoInvestimenti(icona: "clock.badge.exclamationmark", tinta: Tinta.avviso, testo: Text(Portafoglio.testoFermi(fermi))) }
                }
                if !fermi.isEmpty && !r.daAssegnare.isEmpty { Divider().padding(.leading, 34) }
                if !r.daAssegnare.isEmpty {
                    Apri { DaAssegnareView() } label: {
                        RigaCollegamentoInvestimenti(icona: "tray.and.arrow.down", tinta: Tinta.avviso, testo: Text(Portafoglio.testoDaAssegnare(r.daAssegnare)))
                    }
                }
            }
        }
    }

    /// Le stesse righe, viste per strumento, per piattaforma o per tipo.
    private func classifica(_ r: RiepilogoInvestimenti) -> some View {
        VStack(spacing: 10) {
            Picker("Vista", selection: $vista) {
                Text("Strumenti").tag(Vista.strumenti)
                Text("Piattaforme").tag(Vista.piattaforme)
                Text("Tipo").tag(Vista.tipi)
            }
            .pickerStyle(.segmented)
            SchedaRighe {
                if vista == .strumenti { ElencoStrumentiInvestimenti(voci: r.voci) } else {
                    let gruppi = r.gruppi { vista == .tipi ? $0.tipo : $0.piattaforma }, totale = gruppi.reduce(0) { $0 + $1.valore }
                    ForEach(gruppi) { g in
                        Apri { GruppoInvestimentiView(titolo: g.nome, strumenti: g.voci.map(\.strumento)) } label: {
                            RigaBarraInvestimenti(nome: g.nome, valore: g.valore, massimo: gruppi[0].valore, dettaglio: totale > 0 ? (g.valore / totale).percento : "")
                        }
                    }
                }
            }
        }
    }

    /// Con un piano solo si apre lui, senza passare dall'elenco.
    private var altro: some View {
        SchedaRighe {
            let mensile = piani.filter(\.attivo).reduce(0) { $0 + $1.importoMensile }
            let riga = RigaCollegamentoInvestimenti(icona: "calendar", testo: Text("Piani di accumulo"), valore: mensile > 0 ? String(localized: "\(mensile.euroTondo) al mese") : nil)
            if piani.count > 1 { Apri { PianiPACView() } label: { riga } } else { Button { foglio = .piano(piani.first) } label: { riga } }
            if !archiviati.isEmpty {
                Divider().padding(.leading, 34)
                Apri { GruppoInvestimentiView(titolo: String(localized: "Archiviati"), strumenti: archiviati) } label: {
                    RigaCollegamentoInvestimenti(icona: "archivebox", testo: Text("Archiviati"), valore: archiviati.count.formatted())
                }
            }
        }
    }

    private var vuoto: some View {
        ContentUnavailableView {
            Label("Nessun investimento", systemImage: "chart.line.uptrend.xyaxis")
        } description: {
            Text("Aggiungi ciò che possiedi: quote e versato li trovi nell'app della piattaforma. Da quel momento ogni versamento che esce dal conto si registra da solo.").foregroundStyle(Tinta.secondario)
        } actions: {
            Button("Aggiungi uno strumento") { foglio = .strumento }.tastoPrincipale()
            Button("Importa il file del broker") { importa = true }
        }
        .containerRelativeFrame(.vertical) { altezza, _ in altezza * 0.85 }
    }
}

/// Strumenti dal valore più alto, con la barra in proporzione.
struct ElencoStrumentiInvestimenti: View {
    let voci: [RiepilogoInvestimenti.Voce]

    var body: some View {
        ForEach(voci) { v in
            Apri { DettaglioStrumentoView(strumento: v.strumento) } label: {
                RigaBarraInvestimenti(nome: v.nome, nota: v.nota, fermo: v.fermo, valore: v.valore, massimo: voci[0].valore, dettaglio: v.rendimento.percentoConSegno, guadagno: v.guadagno)
            }
        }
    }
}

/// Alcuni strumenti insieme: una piattaforma, un tipo, quelli col prezzo fermo, gli archiviati.
struct GruppoInvestimentiView: View {
    let titolo: String
    let strumenti: [Strumento]
    @State private var voci: [RiepilogoInvestimenti.Voce] = []

    var body: some View {
        ScrollView {
            if !voci.isEmpty {
                VStack(spacing: 14) {
                    TestataInvestimenti(titolo: Text("Oggi valgono"), valore: voci.reduce(0) { $0 + $1.valore }, guadagno: voci.reduce(0) { $0 + $1.guadagno },
                                        versato: voci.reduce(0) { $0 + $1.versato }, investito: voci.reduce(0) { $0 + $1.investito })
                    SchedaRighe { ElencoStrumentiInvestimenti(voci: voci) }
                }
                .padding(16)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(titolo)
        .navigationBarTitleDisplayMode(.inline)
        .ricalcola(quando: 0) {
            let vivi = strumenti.filter(\.esiste), fermi = Prezzi.fermi(vivi)
            voci = vivi.map { .init($0, fermi: fermi) }.sorted { $0.valore > $1.valore }
        }
    }
}

/// Da dove vengono valore, versato e guadagno: il conto, anno per anno, strumento per strumento.
struct SpiegazioneInvestimentiView: View {
    let riepilogo: RiepilogoInvestimenti

    var body: some View {
        let r = riepilogo
        List {
            Section {
                riga(Text("Valore di oggi"), r.valore.euro)
                riga(Text("Versato"), (-r.versato).euro)
                if r.incassato != 0 { riga(Text("Dividendi e cedole"), "+" + r.incassato.euro) }
                riga(Text("Guadagno"), conSegno(r.guadagno, \.euro)).fontWeight(.semibold)
            } footer: {
                Text("Il versato comprende le commissioni e toglie ciò che hai venduto o ritirato. Le quote valgono all'ultimo prezzo di borsa, fondi e gestioni all'ultimo valore che hai scritto.").foregroundStyle(Tinta.secondario)
            }
            if !r.anni.isEmpty {
                Section("Anno per anno") {
                    ForEach(r.anni) { a in
                        riga(a.anno.map { Text(String($0)) } ?? Text("Prima di iniziare"), conSegno(a.guadagno), guadagno: a.guadagno, sotto: Text("\(a.versato.euroTondo) versati"))
                    }
                }
            }
            Section("Guadagno per strumento") {
                ForEach(r.voci.sorted { $0.guadagno > $1.guadagno }) { v in
                    Apri { DettaglioStrumentoView(strumento: v.strumento) } label: { riga(Text(v.nome), conSegno(v.guadagno), guadagno: v.guadagno) }
                }
            }
        }
        .navigationTitle("Come si calcola")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func riga(_ nome: Text, _ valore: String, guadagno: Double? = nil, sotto: Text? = nil) -> some View {
        RigaNumero {
            VStack(alignment: .leading, spacing: 2) {
                nome
                if let sotto { sotto.font(.caption).foregroundStyle(Tinta.secondario) }
            }
        } numero: {
            HStack(spacing: 5) {
                if let guadagno { SegnoGuadagno(guadagno: guadagno) }
                Text(valore).monospacedDigit()
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
