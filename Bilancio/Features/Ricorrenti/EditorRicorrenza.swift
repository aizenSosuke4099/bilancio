import SwiftUI
import SwiftData

/// Aggiunge un pagamento che nessuna banca porta (contanti), o corregge una ricorrenza. Di quelle trovate dall'app si cambiano solo il nome e
/// la categoria: importo, giorno e frequenza li dicono i movimenti.
struct EditorRicorrenza: View {
    let ricorrenza: Ricorrenza?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Categoria.ordine) private var categorie: [Categoria]
    @Query(filter: #Predicate<Conto> { !$0.archiviato }, sort: \Conto.ordine) private var conti: [Conto]

    @State private var nome: String
    @State private var importo: String
    @State private var entrata: Bool
    @State private var ogniMesi: Int
    @State private var prossimo: Date
    @State private var categoria: Categoria?
    @State private var conto: Conto?

    init(ricorrenza: Ricorrenza?) {
        self.ricorrenza = ricorrenza
        _nome = State(initialValue: ricorrenza?.nome ?? "")
        _importo = State(initialValue: ricorrenza.map { abs($0.importo).formatted(.number.precision(.fractionLength(2))) } ?? "")
        _entrata = State(initialValue: ricorrenza?.tipo == .entrata)
        _ogniMesi = State(initialValue: ricorrenza?.ogniMesi ?? 1)
        _prossimo = State(initialValue: ricorrenza.map { Ricorrenti.prossimaData($0) } ?? calendario.startOfDay(for: Date()))
        _categoria = State(initialValue: ricorrenza?.categoria)
        _conto = State(initialValue: ricorrenza?.conto)
    }

    private var automatica: Bool { ricorrenza?.automatica ?? false }
    /// Un versamento resta un versamento: tra spesa ed entrata si sceglie solo per gli altri.
    private var conCategoria: Bool { ricorrenza.map { $0.tipo == .spesa || $0.tipo == .entrata } ?? true }
    private var nomePulito: String { nome.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valore: Double? { leggiNumero(importo).map(abs).flatMap { $0 > 0 ? $0.centesimi : nil } }
    /// Solo i conti tenuti a mano: sugli altri il pagamento lo porta la banca, e qui si conterebbe due volte.
    private var contiAMano: [Conto] { conti.filter { GeneratoreRicorrenze.segna($0, in: context) || $0 == ricorrenza?.conto } }

    var body: some View {
        Form {
            Section {
                TextField("Nome (es. Corso di nuoto)", text: $nome)
                if !automatica {
                    HStack {
                        TextField("Importo", text: $importo).keyboardType(.decimalPad)
                        Text(conto.map { $0.valuta == "EUR" ? "€" : $0.valuta } ?? "€").foregroundStyle(Tinta.secondario)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                }
                if !automatica, conCategoria {
                    Picker("Tipo", selection: $entrata) {
                        Text("Spesa").tag(false)
                        Text("Entrata").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                if conCategoria {
                    Picker("Categoria", selection: $categoria) {
                        Text("Nessuna").tag(Categoria?.none)
                        ForEach(categorie.filter { $0.tipo == (entrata ? .entrata : .spesa) }) { c in Text(c.nome).tag(Optional(c)) }
                    }
                }
            } footer: {
                if automatica { Text("La categoria vale per tutti i movimenti di questo esercente, passati e futuri. Importo, giorno e frequenza li aggiorna l'app.").foregroundStyle(Tinta.secondario) }
            }
            if !automatica {
                Section {
                    Picker("Si ripete", selection: $ogniMesi) {
                        ForEach([1, 2, 3, 4, 6, 12], id: \.self) { Text(etichettaFrequenza($0)).tag($0) }
                    }
                    DatePicker("Prossimo pagamento", selection: $prossimo, displayedComponents: .date)
                    if contiAMano.count > 1 {
                        Picker("Conto", selection: $conto) { ForEach(contiAMano) { c in Text(c.nome).tag(Optional(c)) } }
                    }
                } footer: {
                    if let conto, GeneratoreRicorrenze.segna(conto, in: context) {
                        Text("Quel giorno lo segno io tra i movimenti di \(conto.nome), già confermato. Qui va solo ciò che paghi in contanti: il resto lo trovo da solo.").foregroundStyle(Tinta.secondario)
                    } else {
                        Text("Il movimento lo porta la banca: qui serve solo alla previsione.").foregroundStyle(Tinta.secondario)
                    }
                }
            }
        }
        .menuLeggibili()
        .navigationTitle(ricorrenza == nil ? "Pagamento in contanti" : "Modifica")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { TastoSalva(azione: salva).disabled(nomePulito.isEmpty || (!automatica && valore == nil)) }
        }
        .onChange(of: entrata) { categoria = nil }
        .onAppear { if conto == nil { conto = conti.first { $0.tipo == .contanti } } }
    }

    private func salva() {
        if let r = ricorrenza, r.automatica {
            r.nome = nomePulito
            if r.categoria != categoria {
                let sotto = Tassonomia.voci(per: categoria).contains(r.sottocategoria) ? r.sottocategoria : ""
                Classificatore.impara(chiave: r.chiave, tipo: r.tipo, categoria: categoria, sottocategoria: sotto, titolo: r.movimenti.max { $0.data < $1.data }?.titolo ?? r.nome, in: context)
                r.categoria = categoria
                r.sottocategoria = sotto
            }
        } else if let valore {
            let r = ricorrenza ?? {
                let nuova = Ricorrenza(nome: "", importo: 0, tipo: .spesa, giorno: 1)
                context.insert(nuova)
                return nuova
            }()
            r.nome = nomePulito
            r.importo = entrata ? valore : -valore
            if conCategoria { r.tipo = entrata ? .entrata : .spesa }
            r.ogniMesi = ogniMesi
            r.giorno = prossimo.aggiungendo(giorni: 1).giorno == 1 ? 31 : prossimo.giorno   // l'ultimo del mese resta l'ultimo
            r.ultimaGenerazione = prossimo.inizioMese.aggiungendo(mesi: -ogniMesi)
            r.categoria = categoria
            r.conto = conto
            GeneratoreRicorrenze.genera(in: context)
        }
        try? context.save()
        dismiss()
    }
}
