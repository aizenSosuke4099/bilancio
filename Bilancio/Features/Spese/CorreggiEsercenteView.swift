import SwiftUI
import SwiftData

/// Nome, categoria e sottocategoria di un esercente: valgono per tutti i suoi movimenti, passati e futuri. Si presenta in un foglio.
struct CorreggiEsercenteView: View {
    let titolo: String
    /// Riceve il nome salvato.
    var salvato: (String) -> Void = { _ in }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var movimenti: [Movimento] = []
    @State private var nome = ""
    @State private var tipo = TipoMovimento.spesa
    @State private var categoria: Categoria?
    @State private var sottocategoria = ""

    private var scelta: Correzioni.Scelta {
        Correzioni.Scelta(titolo: nome.trimmingCharacters(in: .whitespacesAndNewlines), tipo: tipo, categoria: categoria, sottocategoria: categoria == nil ? "" : sottocategoria.trimmingCharacters(in: .whitespaces))
    }

    var body: some View {
        let cambiano = Correzioni.cambierebbero(movimenti, con: scelta).count
        Form {
            Section("Nome") { TextField("Negozio o controparte", text: $nome) }
            Section {
                CampiCategoria(tipo: tipo, categoria: $categoria, sottocategoria: $sottocategoria)
            } footer: {
                Text(cambiano == 0 ? "Nessun movimento cambia." : (cambiano == 1 ? "Cambia 1 movimento, e vale per i prossimi." : "Cambiano \(cambiano) movimenti, e vale per i prossimi.")).foregroundStyle(Tinta.secondario)
            }
        }
        .navigationTitle("Correggi")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Salva") {
                    Correzioni.applica(scelta, a: movimenti, in: context)
                    try? context.save()
                    salvato(scelta.titolo)
                    dismiss()
                }
                .disabled(scelta.titolo.isEmpty)
            }
        }
        .onAppear {
            guard movimenti.isEmpty else { return }
            movimenti = Correzioni.movimenti(di: titolo, in: context)
            nome = titolo
            // si parte da com'è classificato di solito
            let ultimo = movimenti.filter { $0.tipo == .spesa || $0.tipo == .entrata }.max { ($0.fonte == .utente ? 0 : 1, $0.data) < ($1.fonte == .utente ? 0 : 1, $1.data) }
            tipo = ultimo?.tipo ?? .spesa
            categoria = ultimo?.categoria
            sottocategoria = ultimo?.sottocategoria ?? ""
        }
    }
}

/// Categoria e sottocategoria: quelle proposte per la categoria, più una scritta a mano.
struct CampiCategoria: View {
    let tipo: TipoMovimento
    @Binding var categoria: Categoria?
    @Binding var sottocategoria: String

    @Query(sort: \Categoria.ordine) private var categorie: [Categoria]
    @State private var scrivi = false
    @FocusState private var scrivendo: Bool

    /// Le voci proposte, più quella già scelta se l'ha scritta l'utente.
    private var voci: [String] {
        let proposte = Tassonomia.voci(per: categoria)
        return proposte + (sottocategoria.isEmpty || proposte.contains(sottocategoria) || scrivi ? [] : [sottocategoria])
    }

    var body: some View {
        Picker("Categoria", selection: $categoria) {
            Text("Nessuna").tag(Categoria?.none)
            ForEach(categorie.filter { $0.tipo == (tipo == .entrata ? .entrata : .spesa) || $0 == categoria }) { c in
                Label { Text(c.nome) } icon: { IconaCategoria(categoria: c, dimensione: 26) }.tag(Optional(c))
            }
        }
        .pickerStyle(.navigationLink)
        .onChange(of: categoria) { vecchia, nuova in
            // una sottocategoria appartiene alla sua categoria; quella scritta a mano si tiene solo finché non si cambia
            if vecchia != nil, vecchia != nuova, !Tassonomia.voci(per: nuova).contains(sottocategoria) { sottocategoria = ""; scrivi = false }
        }
        if categoria != nil {
            Picker("Sottocategoria", selection: Binding(get: { scrivi ? Self.altra : sottocategoria }, set: { scrivi = $0 == Self.altra; sottocategoria = $0 == Self.altra ? "" : $0 })) {
                Text("Nessuna").tag("")
                ForEach(voci, id: \.self) { Text(Tassonomia.mostra($0)).tag($0) }
                Text("Scrivine una…").tag(Self.altra)
            }
            .pickerStyle(.navigationLink)   // un menu taglia i nomi lunghi: "Video in…eaming"
            if scrivi {
                TextField("Sottocategoria", text: $sottocategoria).focused($scrivendo).onAppear { scrivendo = true }
                    .onSubmit { scrivi = false }   // resta tra le scelte; vuota, si torna all'elenco
            }
        }
    }

    /// Valore impossibile per una sottocategoria: vuol dire "la scrivo io".
    private static let altra = "\u{1}"
}
