import SwiftUI
import SwiftData

/// Esercenti che nessuno ha riconosciuto. È facoltativo: contano già nei totali, in "Altro". Un tocco sceglie la categoria per tutti
/// i movimenti, passati e futuri.
struct DaRiconoscereView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var carattere
    @Query(filter: Correzioni.nonRiconosciuti()) private var movimenti: [Movimento]
    @State private var usate: [TipoMovimento: [Categoria]] = [:]
    @State private var daCorreggere: Scelto?
    @State private var fatto: Fatto?

    private struct Scelto: Identifiable { let id: String }
    /// L'ultima scelta, finché non se ne fa un'altra: si può annullare.
    private struct Fatto {
        let testo: String
        let annulla: () -> Void
    }

    var body: some View {
        let gruppi = Correzioni.sconosciuti(tra: movimenti)
        List {
            if !gruppi.isEmpty {
                TestaElenco { Text("Contano già nei totali, in «Altro». Se ne riconosci uno, tocca la sua categoria: vale per tutti i suoi movimenti, anche futuri.").font(.subheadline).foregroundStyle(Tinta.secondario) }
            }
            ForEach(gruppi) { g in
                Section {
                    NavigationLink(value: elenco(g)) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(g.titolo).font(.headline)
                                Spacer(minLength: 8)
                                Text((g.tipo == .entrata ? "+" : "") + g.totale.euro).monospacedDigit().fixedSize()
                            }
                            Text(g.movimenti.count == 1 ? String(localized: "1 movimento, \(g.movimenti[0].data.giornoMese)")
                                 : String(localized: "\(g.movimenti.count) movimenti, l'ultimo il \(g.movimenti.map(\.data).max()!.giornoMese)").eliso)
                                .font(.caption).foregroundStyle(Tinta.secondario)
                        }
                    }
                    scelte(g).listRowSeparator(.hidden).listRowInsets(.top, 0)
                }
            }
        }
        .listSectionSpacing(.compact)
        .overlay {
            if gruppi.isEmpty {
                if ((try? context.fetchCount(FetchDescriptor<Movimento>())) ?? 0) == 0 {
                    ContentUnavailableView("Nessun movimento", systemImage: "tray", description: Text("Qui trovi solo quelli che non capisco da solo.").foregroundStyle(Tinta.secondario)).sfondoPagina()
                } else {
                    ContentUnavailableView("Tutto riconosciuto", systemImage: "checkmark.circle", description: Text("Ogni movimento degli ultimi 12 mesi ha la sua categoria.").foregroundStyle(Tinta.secondario)).sfondoPagina()
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            if let fatto {
                HStack {
                    Text(fatto.testo).font(.subheadline).lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Annulla") { withAnimation { fatto.annulla(); self.fatto = nil } }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
                .padding(.horizontal, 16)
                .glassEffect()
                .padding(.horizontal, 16)
            }
        }
        .navigationTitle("Da riconoscere")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if usate.isEmpty { usate = [.spesa: Correzioni.piùUsate(.spesa, in: context), .entrata: Correzioni.piùUsate(.entrata, in: context)] } }
        .sheet(item: $daCorreggere) { s in NavigationStack { CorreggiEsercenteView(titolo: s.id) } }
    }

    private func elenco(_ g: Correzioni.Sconosciuto) -> Destinazione {
        var suo = AmbitoSpese.ultimi12()
        suo.esercente = g.titolo
        return g.tipo == .spesa ? .spese(suo) : .movimenti(FiltroMovimenti(titolo: g.titolo, da: suo.da, a: suo.a, tipo: .entrata, spese: suo))
    }

    /// Tutte le scelte in vista: le categorie più usate, le altre, lasciarlo dov'è.
    private func scelte(_ g: Correzioni.Sconosciuto) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: carattere.isAccessibilitySize ? 260 : 150), spacing: 8)], spacing: 8) {
            ForEach(usate[g.tipo] ?? []) { c in tasto(c.nome, c.icona) { scegli(c, per: g) } }
            tasto(String(localized: "Altra categoria"), "ellipsis") { daCorreggere = Scelto(id: g.titolo) }
            tasto(String(localized: "Lascia così"), "eye.slash") { scegli(nil, per: g) }
        }
        .padding(.vertical, 4)
    }

    private func tasto(_ nome: String, _ icona: String, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            HStack(spacing: 5) {
                Image(systemName: icona).frame(width: 18).foregroundStyle(Color.accentColor)
                Text(nome).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// nil = resta dov'è, e non torna più in questo elenco.
    private func scegli(_ nuova: Categoria?, per g: Correzioni.Sconosciuto) {
        let prima = g.movimenti.map { ($0, $0.categoria) }, chiavi = Set(g.movimenti.map(\.chiave))
        let scelta = Correzioni.Scelta(titolo: g.titolo, tipo: g.tipo, categoria: nuova ?? g.movimenti[0].categoria, sottocategoria: "")
        withAnimation {
            Correzioni.applica(scelta, a: g.movimenti, in: context)
            try? context.save()
            fatto = Fatto(testo: nuova.map { "\(g.titolo): \($0.nome)" } ?? String(localized: "\(g.titolo) resta com'è")) {
                for (m, c) in prima { m.assegna(c, sottocategoria: ""); m.fonte = .segno }
                for k in chiavi { if let r = Classificatore.regola(chiave: k, ambito: .descrizioneBanca, in: context) { context.delete(r) } }
                try? context.save()
            }
        }
    }
}
