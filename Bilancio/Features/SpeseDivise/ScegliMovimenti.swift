import SwiftUI
import SwiftData

/// Elenco in cui scegliere un movimento, o più di uno per coprire una cifra: l'entrata di un amico, le spese di una trasferta.
struct ScegliMovimenti: View {
    let titolo: LocalizedStringKey
    let vuoto: LocalizedStringKey
    let movimenti: [Movimento]
    /// Se c'è, si scelgono più movimenti e si vede quanto manca a questa cifra.
    var cifra: Double?
    var iniziali: Set<PersistentIdentifier> = []
    let fatto: ([Movimento]) -> Void

    @State private var scelti: Set<PersistentIdentifier> = []
    @State private var ricerca = ""

    private var elenco: [Movimento] {
        let t = Classificatore.normalizza(ricerca)
        return t.isEmpty ? movimenti : movimenti.filter { Classificatore.normalizza("\($0.titolo) \($0.nota) \(abs($0.importo).euro)").contains(t) }
    }

    /// Ciò che un rimborso può coprire: di una spesa già divisa solo quello che manca.
    private func daCoprire(_ m: Movimento) -> Double { m.quotaAltri == nil ? abs(m.importo) : Rimborsi.daRicevere(m) }

    var body: some View {
        let somma = movimenti.filter { scelti.contains($0.persistentModelID) }.reduce(0) { $0 + daCoprire($1) }
        List {
            if let cifra, !movimenti.isEmpty {
                Testata(numero: somma.euro, testo: abs(somma - cifra) < 0.01 ? String(localized: "su \(cifra.euro): il conto torna.") : String(localized: "su \(cifra.euro). Tocca le spese che ti ha rimborsato."))
            }
            Section {
                ForEach(elenco) { m in
                    Button { tocca(m) } label: {
                        HStack(spacing: 12) {
                            if cifra != nil {
                                Image(systemName: scelti.contains(m.persistentModelID) ? "checkmark.circle.fill" : "circle").font(.title3)
                                    .foregroundStyle(scelti.contains(m.persistentModelID) ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                RigaMovimento(movimento: m)
                                if cifra != nil, m.quotaAltri != nil {
                                    Text("Da riavere \(daCoprire(m).euro)").font(.caption).foregroundStyle(Tinta.secondario).padding(.leading, 40)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(scelti.contains(m.persistentModelID) ? .isSelected : [])
                }
            }
        }
        .listSectionSpacing(20)
        .overlay { if movimenti.isEmpty { ContentUnavailableView(titolo, systemImage: "tray", description: Text(vuoto).foregroundStyle(Tinta.secondario)).sfondoPagina() } }
        .searchable(text: $ricerca, prompt: "Cerca")
        .navigationTitle(titolo)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if cifra != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Collega") { fatto(movimenti.filter { scelti.contains($0.persistentModelID) }) }.disabled(scelti.isEmpty)
                }
            }
        }
        .onAppear { if scelti.isEmpty { scelti = iniziali } }
    }

    private func tocca(_ m: Movimento) {
        guard cifra != nil else { return fatto([m]) }
        if scelti.remove(m.persistentModelID) == nil { scelti.insert(m.persistentModelID) }
    }
}
