import SwiftUI
import SwiftData

/// Soldi usciti verso un investimento senza uno strumento. Si dice una volta dove vanno: i prossimi seguono da soli.
struct DaAssegnareView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Strumento> { !$0.archiviato }, sort: \Strumento.nome) private var strumenti: [Strumento]
    @Query(filter: #Predicate<PianoPAC> { $0.attivo }, sort: \PianoPAC.nome) private var piani: [PianoPAC]
    @State private var gruppi: [PAC.DaAssegnare] = []
    @State private var foglio: Foglio?
    @State private var daCorreggere: Destinazione?

    private enum Foglio: Identifiable {
        case strumento(String), piano(String)
        var id: String { switch self { case .strumento(let p): "s" + p; case .piano(let p): "p" + p } }
    }

    var body: some View {
        List {
            ForEach(gruppi) { g in
                Section {
                    RigaNumero {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.titolo).font(.headline)
                            Text(g.importo() < 0 ? "Tornati sul conto" : g.movimenti.count == 1 ? "1 versamento" : "\(g.movimenti.count) versamenti").font(.subheadline).foregroundStyle(Tinta.secondario)
                        }
                    } numero: { Text(abs(g.importo()).euro).font(.headline.monospacedDigit()) }
                    Menu {
                        ForEach(strumenti) { s in Button(Portafoglio.nomeBreve(s)) { Task { await PAC.assegna(g.movimenti, a: s, in: context) } } }
                        // il piano c'è, ma la banca chiama la piattaforma con un altro nome: da ora si riconosce con quello
                        ForEach(piani) { p in
                            Button("Nel piano \(p.nome)", systemImage: "calendar") {
                                p.piattaforma = g.titolo
                                Task { await PAC.generaSeServe(in: context) }
                            }
                        }
                        Divider()
                        Button("Nuovo strumento", systemImage: "plus") { foglio = .strumento(g.titolo) }
                        if Portafoglio.piattaformeNote.contains(g.titolo) { Button("Importa il suo file", systemImage: "square.and.arrow.down") { daCorreggere = .importa } }
                        if strumenti.count > 1 { Button("Più strumenti insieme", systemImage: "square.stack.3d.up") { foglio = .piano(g.titolo) } }
                        Button("Non c'è più, i soldi sono tornati", systemImage: "arrow.down.left.circle") {
                            PAC.chiudi(g.movimenti, in: context)
                            gruppi = PAC.daAssegnare(in: context)
                        }
                        Button("Non è un investimento", systemImage: "arrow.uturn.backward") { daCorreggere = g.movimenti.last.map { .movimento($0.persistentModelID) } }
                    } label: {
                        HStack {
                            Text(g.importo() < 0 ? "Da dove arrivano?" : "Dove sono andati?").fontWeight(.medium).foregroundStyle(Color.accentColor)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Color.accentColor)
                        }
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    ForEach(g.movimenti.suffix(3).reversed()) { m in
                        NavigationLink(value: Destinazione.movimento(m.persistentModelID)) {
                            RigaNumero { Text(m.data.formatted(Date.stile.day().month(.wide).year())) } numero: { Text(abs(m.importo).euro).foregroundStyle(Tinta.secondario) }.font(.subheadline)
                        }
                    }
                } footer: {
                    if g.id == gruppi.last?.id {
                        Text("Contano già nel patrimonio, per quanto hai versato. Rispondi una volta sola: i prossimi versamenti verso la stessa piattaforma vanno al loro posto da soli.").foregroundStyle(Tinta.secondario)
                    }
                }
            }
        }
        .overlay {
            if gruppi.isEmpty { ContentUnavailableView("Tutto assegnato", systemImage: "checkmark.circle", description: Text("Ogni versamento è sul suo strumento.").foregroundStyle(Tinta.secondario)) }
        }
        .navigationTitle("Da assegnare")
        .navigationBarTitleDisplayMode(.inline)
        .ricalcola(quando: 0) { gruppi = PAC.daAssegnare(in: context) }
        .navigationDestination(item: $daCorreggere) { VistaDestinazione(destinazione: $0) }
        .sheet(item: $foglio) { f in
            switch f {
            case .strumento(let p): StrumentoEditorView(strumento: nil, piattaformaProposta: p)
            case .piano(let p): PianoPACEditorView(piano: nil, piattaformaProposta: p)
            }
        }
    }
}
