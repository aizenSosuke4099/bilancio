import SwiftUI
import SwiftData
import Charts

// Dagli scontrini: il carrello, ogni prodotto con i suoi prezzi, e le correzioni (nome, formato, unione di due prodotti).

/// Il tuo carrello contro quello dell'ISTAT, e i prodotti che lo fanno.
struct CarrelloView: View {
    @Environment(\.modelContext) private var context
    @Query private var categorie: [Categoria]
    @State var r: RiepilogoInflazione
    @State private var ricerca = ""

    var body: some View {
        let trovate = ricerca.isEmpty ? r.storie : r.storie.filter { $0.nome.localizedStandardContains(ricerca) }
        let confrontate = trovate.compactMap { s in r.scontrini?.variazioni[s.id].map { (storia: s, variazioni: $0, media: CalcoloInflazione.media($0)) } }.sorted { $0.media > $1.media }
        let altre = trovate.filter { r.scontrini?.variazioni[$0.id] == nil }
        List {
            if let c = r.scontrini, ricerca.isEmpty { Section { confronto(c) } }
            if !confrontate.isEmpty {
                Section {
                    ForEach(confrontate, id: \.storia.id) { x in
                        let v = x.variazioni.max { $0.spesa < $1.spesa }!
                        riga(x.storia, dettaglio: "\(v.negozio), \(x.storia.mostra(v.prima, v.dopo))", valore: x.media.segno,
                             nota: x.variazioni.count > 1 ? String(localized: "in \(x.variazioni.count) negozi") : nil)
                    }
                } header: { Text("Prezzi confrontati") }
            }
            if !altre.isEmpty {
                Section {
                    ForEach(altre) { s in riga(s, dettaglio: motivo(s), valore: s.acquisti.last?.confezione.valuta(s.acquisti.last?.valuta ?? "EUR") ?? "") }
                } header: { Text("Non ancora confrontabili") }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 8, for: .scrollContent)
        .overlay {
            if r.storie.isEmpty { ContentUnavailableView("Nessun prodotto", systemImage: "cart", description: Text("I prodotti nascono dalle righe degli scontrini.").foregroundStyle(Tinta.secondario)) }
            else if trovate.isEmpty { ContentUnavailableView.search(text: ricerca) }
        }
        .navigationTitle("Il tuo carrello")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $ricerca, prompt: "Cerca un prodotto")
        .task { r = await CalcoloInflazione.riepilogo(in: context) }
    }

    private func riga(_ s: StoriaPrezzi, dettaglio: String, valore: String, nota: String? = nil) -> some View {
        Apri { DettaglioProdottoInflazione(storia: s) } label: {
            RigaInflazione(categoria: categorie.first { $0.persistentModelID == s.categoria }, nome: s.nome, dettaglio: dettaglio, valore: valore, nota: nota)
        }
    }

    // MARK: Tu e l'ISTAT

    private func confronto(_ c: CalcoloInflazione.Carrello) -> some View {
        let massimo = max(abs(c.tu), abs(c.istat ?? 0), 0.001), mesi = Int(c.mesi.rounded())
        return VStack(alignment: .leading, spacing: 12) {
            Text(frase(c)).font(.headline)
            barra(String(localized: "Tu"), c.tu, massimo, .accentColor)
            if let istat = c.istat { barra(String(localized: "Italia"), istat, massimo, Tinta.secondario) }
            Text("Prezzi tra \(c.dal.meseAnno) e \(c.al.meseAnno), in media a \(mesi <= 1 ? String(localized: "un mese") : String(localized: "\(mesi) mesi")) di distanza. Con questi prodotti il tuo numero può ballare di \(c.margine.punti) punti.")
                .font(.footnote).foregroundStyle(Tinta.secondario)
        }
        .padding(.vertical, 4)
    }

    private func frase(_ c: CalcoloInflazione.Carrello) -> LocalizedStringKey {
        guard let istat = c.istat else { return "I tuoi prezzi. L'ISTAT non ha ancora pubblicato questi mesi" }
        // una differenza più piccola del margine non è una differenza
        if abs(c.tu - istat) <= max(c.margine, 0.003) { return "Aumenta come il carrello medio in Italia" }
        return c.tu > istat ? "Aumenta più del carrello medio in Italia" : "Aumenta meno del carrello medio in Italia"
    }

    private func barra(_ nome: String, _ valore: Double, _ massimo: Double, _ colore: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(nome)
                Spacer()
                Text(valore.segno).fontWeight(.semibold).monospacedDigit()
            }
            .font(.subheadline)
            GeometryReader { g in Capsule().fill(colore).frame(width: max(4, g.size.width * abs(valore) / massimo)) }.frame(height: 8)
        }
        .accessibilityElement(children: .combine)
    }

    private func motivo(_ s: StoriaPrezzi) -> String {
        if s.validi.isEmpty, let e = s.acquisti.last?.escluso { return e.spiegazione }
        if s.validi.count == 1 { return String(localized: "Comprato una volta sola") }
        if s.variazioni(da: .distantPast, a: .distantFuture).isEmpty { return String(localized: "Mai in due mesi diversi nello stesso negozio") }
        return r.scontrini == nil ? String(localized: "Il confronto parte con \(CalcoloInflazione.prodottiMinimi) prodotti") : String(localized: "Aspetta i prossimi prezzi ISTAT")
    }
}

// MARK: - Un prodotto

/// I prezzi di un prodotto nel tempo, negozio per negozio, con gli scontrini come prova.
struct DettaglioProdottoInflazione: View {
    private let prodotto: PersistentIdentifier
    private let nome: String
    @State private var storia: StoriaPrezzi?
    @State private var letta = false
    @Environment(\.modelContext) private var context
    @State private var scelta: Date?
    @Environment(\.dynamicTypeSize) private var carattere

    init(prodotto p: Prodotto) { (prodotto, nome) = (p.persistentModelID, p.nome) }

    /// Con l'ultimo anno già letto da un elenco, per non aspettare.
    init(storia s: StoriaPrezzi) {
        (prodotto, nome) = (s.id, s.nome)
        _storia = State(initialValue: s)
    }

    var body: some View {
        List { if let storia { contenuto(storia) } }
            .overlay { if letta, storia == nil { ContentUnavailableView("Nessun acquisto", systemImage: "cart", description: Text("I prezzi si leggono dagli scontrini.").foregroundStyle(Tinta.secondario)) } }
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationTitle(storia?.nome ?? nome)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Apri { ModificaProdottoView(id: prodotto) } label: { Text("Modifica") } }
            // tutta la storia, non solo l'ultimo anno; e di nuovo dopo una modifica
            .task {
                storia = CalcoloInflazione.storia(di: prodotto, in: context)
                letta = true
            }
    }

    @ViewBuilder private func contenuto(_ storia: StoriaPrezzi) -> some View {
        let validi = storia.validi, negozi = perNegozio(storia)
        TestaElenco {
            VStack(alignment: .leading, spacing: 0) {
                if let ultimo = validi.last {
                    Text("Ultimo prezzo").font(.subheadline).foregroundStyle(Tinta.secondario)
                    Cifra(storia.mostra(ultimo.prezzo))
                    Text("\(ultimo.negozio), \(ultimo.data.formatted(Date.stile.day().month(.wide).year()))").font(.subheadline)
                    if validi.count > 1 { grafico(storia, negozi.map(\.nome)).padding(.top, 12) }
                } else if let e = storia.acquisti.last?.escluso {
                    ContentUnavailableView("Prezzi non confrontabili", systemImage: "scalemass", description: Text(e.spiegazione).foregroundStyle(Tinta.secondario))
                }
            }
        }
        if let c = storia.negozi.compactMap({ CalcoloInflazione.confezionePiùPiccola($0.acquisti) }).max(by: { $0.dal < $1.dal }) {
            Label {
                Text("Da \(c.dal.meseAnno) la confezione contiene \(StoriaPrezzi.quantita(c.dopo, storia.unita)) invece di \(StoriaPrezzi.quantita(c.prima, storia.unita)), a un prezzo simile. Al \(storia.unita == "kg" ? String(localized: "chilo") : String(localized: "litro")) vuol dire \(c.variazione.segno).")
            } icon: { Image(systemName: "arrow.down.right.and.arrow.up.left").foregroundStyle(Tinta.avviso) }
            .font(.subheadline)
        }
        if !negozi.isEmpty {
            Section {
                ForEach(negozi, id: \.nome) { n in
                    RigaInflazione(nome: n.nome, dettaglio: n.recente ? n.variazione.map { String(localized: "\($0.valore.segno) da \($0.dal.meseAnno)") } ?? String(localized: "Comprato in un solo mese")
                                       : String(localized: "Ultimo acquisto: \(n.ultimo.data.meseAnno)"),
                                   valore: storia.mostra(n.ultimo.prezzo), nota: n.recente && n.nome == negozi[0].nome && negozi.dropFirst().contains(where: \.recente) ? String(localized: "costa meno") : nil)
                }
            } header: { Text("Negozio per negozio") } footer: { Text("L'ultimo prezzo pieno in ogni negozio, senza le offerte.").foregroundStyle(Tinta.secondario) }
        }
        Section {
            ForEach(storia.acquisti.reversed()) { a in
                Apri { ProvaDelPrezzo(id: a.prova) } label: {
                    RigaInflazione(nome: a.data.formatted(Date.stile.day().month(.abbreviated).year()), dettaglio: [a.negozio, a.escluso?.spiegazione].compactMap { $0 }.joined(separator: ". "),
                                   valore: a.confezione.valuta(a.valuta) + (storia.sfuso ? "/\(storia.unita)" : ""), nota: storia.sfuso ? "\(a.quantita.quote) \(storia.unita)" : (a.quantita == 1 ? nil : "× \(a.quantita.quote)"))
                }
            }
        } header: { Text("Acquisti") }
    }

    private typealias Negozio = (nome: String, ultimo: StoriaPrezzi.Acquisto, recente: Bool, variazione: CalcoloInflazione.Variazione?)

    /// Dal più conveniente; in fondo quelli dove non si compra da più di 6 mesi, perché il prezzo può essere cambiato.
    private func perNegozio(_ storia: StoriaPrezzi) -> [Negozio] {
        let variazioni = Dictionary(uniqueKeysWithValues: storia.variazioni(da: .distantPast, a: .distantFuture).map { ($0.negozio, $0) }), limite = Date().aggiungendo(mesi: -6)
        return storia.negozi.map { ($0.nome, $0.acquisti.last!, $0.acquisti.last!.data > limite, variazioni[$0.nome]) }
            .sorted { $0.recente == $1.recente ? $0.ultimo.prezzo < $1.ultimo.prezzo : $0.recente }
    }

    private func grafico(_ storia: StoriaPrezzi, _ negozi: [String]) -> some View {
        let validi = storia.validi
        let scelto = scelta.flatMap { d in validi.min { abs($0.data.timeIntervalSince(d)) < abs($1.data.timeIntervalSince(d)) } }
        let fattore = storia.alChilo ? 1 : (validi.last?.formato ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(validi) { a in
                    LineMark(x: .value("Data", a.data), y: .value("Prezzo", a.prezzo * fattore), series: .value("Negozio", a.negozio))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(by: .value("Negozio", a.negozio))
                    PointMark(x: .value("Data", a.data), y: .value("Prezzo", a.prezzo * fattore)).symbolSize(16).foregroundStyle(by: .value("Negozio", a.negozio))
                }
                if let scelto { RuleMark(x: .value("Data", scelto.data)).foregroundStyle(Color(.systemGray)).lineStyle(StrokeStyle(lineWidth: 1)) }
            }
            .chartForegroundStyleScale(domain: negozi.sorted(), range: [Color.accentColor, .orange, .green, .purple, .gray])   // in ordine alfabetico: un negozio ha lo stesso colore in ogni prodotto
            .chartYScale(domain: .automatic(includesZero: false))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color(.separator))
                    AxisValueLabel { if let x = v.as(Double.self) { Text(x.euro).font(.caption2).foregroundStyle(Tinta.secondario) } }
                }
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: carattere >= .xxLarge ? 2 : 4)) { v in AxisValueLabel(anchor: .top) { if let d = v.as(Date.self) { Text(d.meseBreve).font(.caption2).foregroundStyle(Tinta.secondario) } } } }
            .chartLegend(negozi.count > 1 ? .visible : .hidden)
            .chartXSelection(value: $scelta)
            .frame(height: 170)
            .accessibilityElement()
            .accessibilityLabel("Prezzi nel tempo")
            .accessibilityValue(validi.suffix(12).map { "\($0.data.breve), \($0.negozio), \(storia.mostra($0.prezzo))" }.joined(separator: "; "))
            if let scelto {
                Apri { ProvaDelPrezzo(id: scelto.prova) } label: {
                    LabeledContent("\(scelto.data.breve), \(scelto.negozio)", value: storia.mostra(scelto.prezzo)).font(.subheadline)
                }
            }
        }
    }
}

/// Da dove viene un prezzo: il pagamento di un rifornimento, o lo scontrino.
private struct ProvaDelPrezzo: View {
    let id: PersistentIdentifier
    var body: some View { if id.entityName == "Movimento" { VistaDestinazione(destinazione: .movimento(id)) } else { ScontrinoSalvato(id: id) } }
}

private struct ScontrinoSalvato: View {
    @Query private var trovati: [Scontrino]
    init(id: PersistentIdentifier) { _trovati = Query(filter: #Predicate { $0.persistentModelID == id }) }

    var body: some View {
        if let s = trovati.first { ScontrinoDettaglioView(scontrino: s) } else {
            ContentUnavailableView("Non c'è più", systemImage: "trash", description: Text("Lo scontrino è stato eliminato.").foregroundStyle(Tinta.secondario))
        }
    }
}

// MARK: - Correzioni

private struct ModificaProdottoView: View {
    @Query private var trovati: [Prodotto]
    init(id: PersistentIdentifier) { _trovati = Query(filter: #Predicate { $0.persistentModelID == id }) }

    var body: some View {
        if let p = trovati.first { EditorProdotto(prodotto: p) } else { ContentUnavailableView("Non c'è più", systemImage: "trash", description: Text("È stato eliminato o unito a un altro.").foregroundStyle(Tinta.secondario)) }
    }
}

private struct EditorProdotto: View {
    @Bindable var prodotto: Prodotto
    @Environment(\.modelContext) private var context
    @Query(sort: \Categoria.ordine) private var categorie: [Categoria]
    @State private var nomeDiPrima = ""
    @State private var sceltaUnione = false

    var body: some View {
        Form {
            Section("Nome") { TextField("Nome del prodotto", text: $prodotto.nome) }
            Section {
                Picker("Unità", selection: $prodotto.unita) {
                    Text("Pezzi").tag("pz")
                    Text("Chilogrammi").tag("kg")
                    Text("Litri").tag("l")
                }
                LabeledContent("Quanto contiene") {
                    TextField("es. 0,5 per 500 g", value: $prodotto.formato, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
                Picker("Categoria", selection: $prodotto.categoria) {
                    Text("Nessuna").tag(Categoria?.none)
                    ForEach(categorie.filter { $0.tipo == .spesa }) { c in Text(c.nome).tag(Optional(c)) }
                }
            } header: {
                Text("Formato")
            } footer: {
                Text("Quantità di una confezione nell'unità scelta: serve per il prezzo al kg o al litro. Se la riga dello scontrino riporta il formato (es. \"500G\"), vale quello.").foregroundStyle(Tinta.secondario)
            }
            Section {
                Button { sceltaUnione = true } label: { Label("Unisci un altro prodotto in questo…", systemImage: "arrow.triangle.merge") }
            } footer: {
                Text("Utile quando lo stesso prodotto è stato registrato con nomi diversi: le righe dell'altro passano qui e l'altro viene eliminato.").foregroundStyle(Tinta.secondario)
            }
        }
        .menuLeggibili()
        .navigationTitle("Modifica prodotto")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if nomeDiPrima.isEmpty { nomeDiPrima = prodotto.nome } }
        .onDisappear(perform: salva)
        .sheet(isPresented: $sceltaUnione) {
            NavigationStack { SceltaProdottoDaUnire(destinazione: prodotto) }
        }
    }

    private func salva() {
        prodotto.nome = prodotto.nome.trimmingCharacters(in: .whitespaces)
        if prodotto.nome.isEmpty { prodotto.nome = nomeDiPrima }
        if prodotto.nome != nomeDiPrima { aggiornaRegole(da: nomeDiPrima, a: prodotto.nome, in: context) }
        nomeDiPrima = prodotto.nome
        try? context.save()
    }
}

/// Le regole imparate puntano al prodotto per nome: vanno tenute allineate.
private func aggiornaRegole(da vecchio: String, a nuovo: String, in context: ModelContext) {
    for r in (try? context.fetch(FetchDescriptor<RegolaAppresa>())) ?? [] where r.nomeProdotto == vecchio { r.nomeProdotto = nuovo }
}

private struct SceltaProdottoDaUnire: View {
    let destinazione: Prodotto
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Prodotto.nome) private var prodotti: [Prodotto]
    @State private var ricerca = ""
    @State private var daUnire: Prodotto?

    var body: some View {
        let altri = prodotti.filter { $0.persistentModelID != destinazione.persistentModelID && (ricerca.isEmpty || $0.nome.localizedStandardContains(ricerca)) }
        List(altri) { p in
            Button { daUnire = p } label: { Text(p.nome).foregroundStyle(.primary) }
        }
        .navigationTitle("Unisci in \(destinazione.nome)")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $ricerca)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        .confirmationDialog("Unire i prodotti?", isPresented: Binding(get: { daUnire != nil }, set: { if !$0 { daUnire = nil } }), titleVisibility: .visible) {
            Button("Unisci") { unisci() }
        } message: {
            Text("Le righe di «\(daUnire?.nome ?? "")» passano a «\(destinazione.nome)», poi «\(daUnire?.nome ?? "")» viene eliminato.")
        }
    }

    private func unisci() {
        guard let altro = daUnire else { return }
        for r in Array(altro.righe) { r.prodotto = destinazione }
        for m in Array(altro.rifornimenti) { m.carburante = destinazione }
        if destinazione.formato == nil, destinazione.unita == altro.unita { destinazione.formato = altro.formato }
        if destinazione.categoria == nil { destinazione.categoria = altro.categoria }
        aggiornaRegole(da: altro.nome, a: destinazione.nome, in: context)
        context.delete(altro)
        try? context.save()
        dismiss()
    }
}

// MARK: - Testi

extension StoriaPrezzi {
    /// Al chilo (o al litro) se è venduto a peso o se la confezione è cambiata, altrimenti il prezzo della confezione.
    var alChilo: Bool { sfuso || Set(validi.map(\.formato)).count > 1 }

    /// Un `prezzo` per unità, come si legge sullo scaffale.
    func mostra(_ prezzo: Double) -> String { (prezzo * confezione).euro + (alChilo ? "/" + unita : "") }
    func mostra(_ prima: Double, _ dopo: Double) -> String { "\((prima * confezione).euro) → \(mostra(dopo))" }
    private var confezione: Double { alChilo ? 1 : validi.last?.formato ?? 1 }

    /// 0,32 kg → "320 g"
    static func quantita(_ q: Double, _ unita: String) -> String {
        q < 1 && unita != "pz" ? "\((q * 1000).formatted(.number.precision(.fractionLength(0)))) \(unita == "kg" ? "g" : "ml")" : "\(q.quote) \(unita)"
    }
}

extension StoriaPrezzi.Escluso {
    var spiegazione: String {
        switch self {
        case .valuta: String(localized: "Pagato in un'altra valuta")
        case .peso: String(localized: "Venduto a peso, ma lo scontrino non dice quanto")
        case .anomalo: String(localized: "Prezzo lontano dagli altri, forse letto male")
        case .offerta: String(localized: "In offerta, non conta come calo")
        }
    }
}
