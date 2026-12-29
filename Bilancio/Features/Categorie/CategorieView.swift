import SwiftUI
import SwiftData

/// Categorie di spesa e di entrata, con il budget del mese accanto a quanto si spende di solito.
struct CategorieView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Categoria.ordine) private var categorie: [Categoria]
    @State private var proposte: [PersistentIdentifier: Budget.Proposta] = [:]
    @State private var editor: RichiestaEditorCategoria?
    @State private var daEliminare: Categoria?

    var body: some View {
        List {
            testa
            sezione(.spesa, titolo: "Spese")
            sezione(.entrata, titolo: "Entrate")
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle("Categorie e budget")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
            Menu("Nuova categoria", systemImage: "plus") {
                Button("Categoria di spesa") { editor = RichiestaEditorCategoria(categoria: nil, tipo: .spesa) }
                Button("Categoria di entrata") { editor = RichiestaEditorCategoria(categoria: nil, tipo: .entrata) }
            }
        }
        .sheet(item: $editor) { r in
            NavigationStack { EditorCategoria(categoria: r.categoria, tipo: r.tipo, proposta: r.categoria.flatMap { proposte[$0.persistentModelID] }) }
        }
        .sheet(item: $daEliminare) { c in
            NavigationStack { EliminaCategoria(categoria: c) }
        }
        .aggiornaCoiDati { proposte = Budget.proposte(in: context) }
    }

    @ViewBuilder private var testa: some View {
        let budget = categorie.filter { $0.tipo == .spesa }.reduce(0) { $0 + ($1.budgetMensile ?? 0) }
        TestaElenco {
            if budget > 0 {
                NumeroPrincipale(titolo: "Budget di \(Date().meseInFrase)", numero: budget.euroTondo) {
                    Text("Proposto da quanto spendi di solito. Tocca una categoria per scrivere il suo.")
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nessun budget, per ora").font(.title2.bold())
                    Text("Con due mesi di movimenti li propongo io, da quanto spendi di solito. Oppure tocca una categoria e scrivi il suo.").font(.subheadline).foregroundStyle(Tinta.secondario)
                }
            }
        }
    }

    private func sezione(_ tipo: TipoMovimento, titolo: LocalizedStringKey) -> some View {
        let elenco = categorie.filter { $0.tipo == tipo }
        return Section {
            ForEach(elenco) { c in
                Button { editor = RichiestaEditorCategoria(categoria: c, tipo: tipo) } label: { RigaCategoria(categoria: c, proposta: proposte[c.persistentModelID]) }
                    .buttonStyle(.plain)
                    .swipeActions { Button("Elimina", systemImage: "trash") { daEliminare = c }.tint(.red) }
            }
            .onMove { origine, destinazione in
                var v = elenco
                v.move(fromOffsets: origine, toOffset: destinazione)
                for (i, c) in v.enumerated() { c.ordine = (tipo == .entrata ? 100 : 0) + i }
                try? context.save()
            }
        } header: { Text(titolo) } footer: {
            if tipo == .spesa, elenco.contains(where: { $0.budgetAutomatico && $0.budgetMensile != nil }) {
                Text("\(Image(systemName: "wand.and.sparkles")) proposto dall'app: cambia ogni mese con le tue spese.").foregroundStyle(Tinta.secondario)
            }
        }
    }
}

private struct RigaCategoria: View {
    let categoria: Categoria
    let proposta: Budget.Proposta?
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        let c = categoria, grande = carattere.isAccessibilitySize, sotto = Tassonomia.voci(per: c)
        let schema = grande ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        schema {
            IconaCategoria(categoria: c)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.nome).lineLimit(2)
                if !sotto.isEmpty { Text(sotto.map(Tassonomia.mostra).joined(separator: ", ")).font(.caption).foregroundStyle(Tinta.secondario).lineLimit(grande ? 3 : 1) }
            }
            if !grande { Spacer(minLength: 8) }
            if c.tipo == .spesa {
                VStack(alignment: grande ? .leading : .trailing, spacing: 2) {
                    if let b = c.budgetMensile, b > 0 {
                        HStack(spacing: 4) {
                            if c.budgetAutomatico { Image(systemName: "wand.and.sparkles").font(.caption2).foregroundStyle(Tinta.secondario).accessibilityLabel("proposto dall'app") }
                            Text(b.euroTondo).monospacedDigit()
                        }
                    }
                    if let p = proposta, p.abituale >= 1 { Text("di solito \(p.abituale.euroTondo)").font(.caption).foregroundStyle(Tinta.secondario).monospacedDigit() }
                }
                .layoutPriority(1)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

private struct RichiestaEditorCategoria: Identifiable {
    let categoria: Categoria?
    let tipo: TipoMovimento
    var id: AnyHashable { categoria.map { AnyHashable($0.persistentModelID) } ?? AnyHashable("nuova-\(tipo.rawValue)") }
}

// MARK: - Editor

private struct EditorCategoria: View {
    let categoria: Categoria?
    let tipo: TipoMovimento
    let proposta: Budget.Proposta?
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Categoria.ordine) private var categorie: [Categoria]
    @State private var nome = ""
    @State private var icona = "tag"
    @State private var colore = "#2563EB"
    @State private var budget: Double?
    @State private var automatico = true
    @State private var sottocategorie: [(nome: String, alMese: Double)] = []

    private var nomePulito: String { nome.trimmingCharacters(in: .whitespaces) }
    /// I totali raggruppano per nome: due categorie con lo stesso nome si confonderebbero.
    private var nomeDoppio: Bool {
        categorie.contains { $0.persistentModelID != categoria?.persistentModelID && $0.nome.compare(nomePulito, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: icona)
                        .font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40).background(Color(hex: colore), in: Circle())
                        .accessibilityHidden(true)
                    TextField("Nome", text: $nome)
                }
                if nomeDoppio { Label("Esiste già una categoria con questo nome.", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Tinta.spese) }
            }
            if tipo == .spesa { sezioneBudget }
            if !sottocategorie.isEmpty || !Tassonomia.voci(per: categoria).isEmpty { sezioneSottocategorie }
            Section("Icona") { GrigliaIcone(scelta: $icona, colore: Color(hex: colore)) }
            Section("Colore") { GrigliaColori(scelto: $colore, colori: GrigliaColori.categorie) }
        }
        .navigationTitle(categoria == nil ? "Nuova categoria" : "Modifica categoria")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                TastoSalva(azione: salva).disabled(nomePulito.isEmpty || nomeDoppio)
            }
        }
        .onAppear {
            guard let c = categoria, nome.isEmpty else { return }
            nome = c.nome
            icona = c.icona
            colore = c.coloreHex
            budget = c.budgetMensile
            automatico = c.budgetAutomatico
            if tipo == .spesa { sottocategorie = Categorie.perSottocategoria(c, in: context) }
        }
    }

    private var sezioneBudget: some View {
        Section {
            Toggle("Proposto dall'app", isOn: $automatico)
            if automatico {
                LabeledContent("Questo mese") { Text(proposta?.budget?.euroTondo ?? String(localized: "nessun budget")).foregroundStyle(.primary) }
            } else {
                HStack {
                    Text("Ogni mese")
                    Spacer()
                    TextField("nessuno", value: $budget, format: .number.precision(.fractionLength(0...2)))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                    Text("€").foregroundStyle(Tinta.secondario)
                }
            }
            if let p = proposta { LabeledContent("Di solito spendi") { Text(p.abituale.euroTondo).foregroundStyle(.primary) } }
        } header: { Text("Budget") } footer: {
            Text(automatico ? "Parte dalla tua spesa abituale e aggiunge i pagamenti fissi in arrivo. Si aggiorna ogni mese." : "Resta quello che scrivi, finché non lo cambi.").foregroundStyle(Tinta.secondario)
        }
    }

    private var sezioneSottocategorie: some View {
        let altre = Tassonomia.voci(per: categoria).filter { v in !sottocategorie.contains { $0.nome == v } }.map(Tassonomia.mostra)
        return Section {
            ForEach(sottocategorie, id: \.nome) { s in
                LabeledContent(s.nome.isEmpty ? String(localized: "Senza dettaglio") : Tassonomia.mostra(s.nome)) { Text("\(s.alMese.euroTondo) al mese").monospacedDigit() }
            }
            if !altre.isEmpty { Text(altre.joined(separator: ", ")).font(.subheadline).foregroundStyle(Tinta.secondario) }
        } header: { Text("Sottocategorie") }
    }

    private func salva() {
        let c: Categoria
        if let esistente = categoria {
            c = esistente
        } else {
            let ordine = (categorie.filter { $0.tipo == tipo }.map(\.ordine).max() ?? (tipo == .entrata ? 99 : -1)) + 1
            c = Categoria(nome: nomePulito, icona: icona, coloreHex: colore, tipo: tipo, ordine: ordine)
            context.insert(c)
        }
        c.nome = nomePulito   // la chiave non cambia: l'app continua a riconoscerla
        c.icona = icona
        c.coloreHex = colore
        c.budgetAutomatico = automatico
        c.budgetMensile = automatico ? proposta?.budget : budget.flatMap { $0 > 0 ? $0 : nil }
        try? context.save()
        dismiss()
    }
}

// MARK: - Icone e colori

private struct GrigliaIcone: View {
    @Binding var scelta: String
    let colore: Color

    /// Simbolo e nome: VoiceOver legge il nome.
    private static let icone: [(String, String)] = [
        ("cart", String(localized: "Carrello")), ("basket", String(localized: "Cestino")), ("bag", String(localized: "Borsa")), ("house", String(localized: "Casa")),
        ("bolt", String(localized: "Fulmine")), ("drop", String(localized: "Goccia")), ("flame", String(localized: "Fiamma")), ("wifi", String(localized: "Wi-Fi")),
        ("phone", String(localized: "Telefono")), ("car", String(localized: "Auto")), ("bus", String(localized: "Autobus")), ("tram", String(localized: "Tram")),
        ("bicycle", String(localized: "Bicicletta")), ("fuelpump", String(localized: "Benzina")), ("fork.knife", String(localized: "Posate")),
        ("cup.and.saucer", String(localized: "Tazzina")), ("wineglass", String(localized: "Calice")), ("birthday.cake", String(localized: "Torta")),
        ("repeat", String(localized: "Ripetizione")), ("play.tv", String(localized: "Televisione")), ("music.note", String(localized: "Musica")),
        ("gamecontroller", String(localized: "Videogiochi")), ("theatermasks", String(localized: "Teatro")), ("book", String(localized: "Libro")),
        ("graduationcap", String(localized: "Scuola")), ("cross.case", String(localized: "Pronto soccorso")), ("pills", String(localized: "Medicine")),
        ("heart", String(localized: "Cuore")), ("sparkles", String(localized: "Scintille")), ("scissors", String(localized: "Forbici")),
        ("tshirt", String(localized: "Maglietta")), ("shoe", String(localized: "Scarpa")), ("bubbles.and.sparkles", String(localized: "Bolle di sapone")),
        ("hammer", String(localized: "Martello")), ("wrench.and.screwdriver", String(localized: "Attrezzi")), ("pawprint", String(localized: "Zampa")),
        ("leaf", String(localized: "Foglia")), ("airplane", String(localized: "Aereo")), ("suitcase", String(localized: "Valigia")), ("bed.double", String(localized: "Letto")),
        ("desktopcomputer", String(localized: "Computer")), ("iphone", String(localized: "iPhone")), ("gift", String(localized: "Regalo")),
        ("figure.child", String(localized: "Bambino")), ("dumbbell", String(localized: "Palestra")), ("building.columns", String(localized: "Banca")),
        ("doc.text", String(localized: "Documento")), ("creditcard", String(localized: "Carta di credito")), ("banknote", String(localized: "Banconota")),
        ("percent", String(localized: "Percentuale")), ("arrow.uturn.backward.circle", String(localized: "Rimborso")), ("plus.circle", String(localized: "Più")),
        ("tag", String(localized: "Etichetta")), ("ellipsis.circle", String(localized: "Altro")),
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 4) {
            ForEach(Self.icone, id: \.0) { simbolo, nome in
                Button { scelta = simbolo } label: {
                    Image(systemName: simbolo).font(.system(size: 16))
                        .foregroundStyle(simbolo == scelta ? .white : .primary)
                        .frame(width: 38, height: 38)
                        .background(simbolo == scelta ? colore : Color(.tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(nome)
                .accessibilityAddTraits(simbolo == scelta ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
    }
}

/// Colori da scegliere, per categorie e conti: un cerchio ciascuno, con il nome per VoiceOver e la spunta su quello scelto.
struct GrigliaColori: View {
    @Binding var scelto: String
    let colori: [String]

    static let categorie = ["#EF4444", "#F97316", "#F59E0B", "#EAB308", "#84CC16", "#22C55E", "#10B981", "#14B8A6",
                            "#0EA5E9", "#2563EB", "#6366F1", "#8B5CF6", "#A855F7", "#EC4899", "#F43F5E", "#78716C", "#64748B", "#9CA3AF"]
    private static let nomi: [String: String] = [
        "#EF4444": String(localized: "Rosso"), "#F97316": String(localized: "Arancione"), "#F59E0B": String(localized: "Ambra"), "#EAB308": String(localized: "Giallo"),
        "#84CC16": String(localized: "Verde lime"), "#22C55E": String(localized: "Verde"), "#10B981": String(localized: "Smeraldo"), "#14B8A6": String(localized: "Verde acqua"),
        "#0EA5E9": String(localized: "Azzurro"), "#2563EB": String(localized: "Blu"), "#6366F1": String(localized: "Indaco"), "#8B5CF6": String(localized: "Viola"),
        "#A855F7": String(localized: "Porpora"), "#EC4899": String(localized: "Rosa"), "#F43F5E": String(localized: "Corallo"), "#78716C": String(localized: "Tortora"),
        "#64748B": String(localized: "Ardesia"), "#9CA3AF": String(localized: "Grigio"), "#1E3A8A": String(localized: "Blu notte"), "#16A34A": String(localized: "Verde scuro"),
        "#B45309": String(localized: "Marrone"), "#374151": String(localized: "Grigio scuro"), "#111827": String(localized: "Nero"),
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 4) {
            ForEach(colori, id: \.self) { hex in
                Button { scelto = hex } label: {
                    Circle().fill(Color(hex: hex)).frame(width: 34, height: 34)
                        .overlay { if hex == scelto { Image(systemName: "checkmark").font(.callout.bold()).foregroundStyle(.white) } }
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Self.nomi[hex] ?? hex)
                .accessibilityAddTraits(hex == scelto ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Eliminazione

private struct EliminaCategoria: View {
    let categoria: Categoria
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Categoria.ordine) private var categorie: [Categoria]
    @State private var destinazione: Categoria?

    var body: some View {
        let altre = categorie.filter { $0.tipo == categoria.tipo && $0.persistentModelID != categoria.persistentModelID }
        Form {
            Section {
                Text("Movimenti, scontrini e pagamenti fissi di «\(categoria.nome)» passano tutti alla categoria che scegli qui.")
            }
            if altre.isEmpty {
                Section { Text("È l'unica categoria di questo tipo: creane un'altra prima di eliminarla.").foregroundStyle(Tinta.secondario) }
            } else {
                Section {
                    Picker("Categoria", selection: $destinazione) {
                        ForEach(altre) { c in
                            Label { Text(c.nome) } icon: { IconaCategoria(categoria: c, dimensione: 26) }
                                .tag(Optional(c))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text("Sposta tutto in") } footer: {
                    Text("Anche i prossimi movimenti riconosciuti come «\(categoria.nome)» andranno lì.").foregroundStyle(Tinta.secondario)
                }
            }
            Section {
                Button("Elimina «\(categoria.nome)»", role: .destructive) {
                    guard let d = destinazione else { return }
                    Categorie.elimina(categoria, spostandoIn: d, in: context)
                    dismiss()
                }
                .disabled(destinazione == nil)
            }
        }
        .navigationTitle("Elimina categoria")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
    }
}
