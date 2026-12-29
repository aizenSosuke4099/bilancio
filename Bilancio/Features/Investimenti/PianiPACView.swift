import SwiftUI
import SwiftData

/// Elenco dei piani di accumulo: quanto esce ogni mese e su cosa si divide.
struct PianiPACView: View {
    @Query(sort: \PianoPAC.nome) private var piani: [PianoPAC]
    @State private var nuovo = false
    @State private var aperto: PianoPAC?

    var body: some View {
        ScrollView {
            if piani.isEmpty {
                ContentUnavailableView {
                    Label("Nessun piano di accumulo", systemImage: "calendar")
                } description: {
                    Text("Scrivi quanto va ogni mese su ciascuno strumento. Quando arriva l'addebito lo divido così, con la data e l'importo veri.").foregroundStyle(Tinta.secondario)
                } actions: {
                    Button("Crea un piano") { nuovo = true }.tastoPrincipale()
                }
                .containerRelativeFrame(.vertical) { altezza, _ in altezza * 0.85 }
            } else {
                VStack(spacing: 14) {
                    ForEach(piani) { p in Button { aperto = p } label: { SchedaPianoPAC(piano: p) }.buttonStyle(.plain) }
                }
                .padding(16)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Piani di accumulo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Nuovo piano", systemImage: "plus") { nuovo = true } }
        .sheet(isPresented: $nuovo) { PianoPACEditorView(piano: nil) }
        .sheet(item: $aperto) { PianoPACEditorView(piano: $0) }
    }
}

/// Le allocazioni raggruppate per data di validità, dalla più recente.
private func setAllocazioniPAC(_ piano: PianoPAC) -> [(dal: Date, voci: [AllocazionePAC])] {
    Dictionary(grouping: piano.allocazioni.filter { $0.strumento != nil }) { calendario.startOfDay(for: $0.validaDal) }
        .map { (dal: $0.key, voci: $0.value.sorted { $0.percentuale > $1.percentuale }) }
        .sorted { $0.dal > $1.dal }
}

private struct SchedaPianoPAC: View {
    let piano: PianoPAC

    var body: some View {
        Scheda {
            HStack(spacing: 8) {
                RigaNumero { Text(piano.nome).font(.headline) } numero: { Text("\(piano.importoMensile.euro) al mese").font(.subheadline.monospacedDigit()) }
                Freccia()
            }
            ForEach(setAllocazioniPAC(piano).first?.voci ?? []) { a in
                RigaNumero { Text(a.strumento.map(Portafoglio.nomeBreve) ?? "") } numero: { Text((piano.importoMensile * a.percentuale / 100).euro).monospacedDigit() }
                .font(.subheadline).foregroundStyle(Tinta.secondario)
            }
            Text(quando).font(.footnote).foregroundStyle(Tinta.secondario)
        }
        .opacity(piano.attivo ? 1 : 0.6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var quando: String {
        guard piano.attivo else { return String(localized: "In pausa") }
        guard let conto = piano.conto else { return String(localized: "Ogni mese il \(piano.giorno)") }
        return conto.ebAccountUid != nil ? String(localized: "Quando arriva l'addebito su \(conto.nome)") : String(localized: "Ogni mese il \(piano.giorno) da \(conto.nome)")
    }
}

/// Creazione e modifica di un piano: basta scrivere gli euro per strumento. Cambiarli crea un nuovo gruppo "valido dal": lo storico resta.
struct PianoPACEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let piano: PianoPAC?
    /// Controparte di un versamento da assegnare: il piano nasce per lei.
    var piattaformaProposta: String?

    @Query(filter: #Predicate<Strumento> { !$0.archiviato }, sort: \Strumento.nome) private var strumenti: [Strumento]
    @Query(filter: #Predicate<Conto> { !$0.archiviato }, sort: \Conto.ordine) private var conti: [Conto]

    private struct Riga: Identifiable {
        let id = UUID()
        var strumento: Strumento?
        var importo = ""
        var euro: Double { leggiNumero(importo) ?? 0 }
    }

    @State private var righe: [Riga] = []
    @State private var nome = ""
    @State private var conto: Conto?
    @State private var giorno = 1
    @State private var attivo = true
    @State private var validaDal = Date()
    @State private var ultimoAddebito: Movimento?
    @State private var caricato = false
    @ScaledMetric private var campo = 72
    @Environment(\.dynamicTypeSize) private var carattere
    @State private var chiediElimina = false

    /// Quelle con un importo: le altre erano solo proposte.
    private var scelte: [Riga] { righe.filter { $0.euro > 0 } }
    private var totale: Double { righe.reduce(0) { $0 + $1.euro } }
    private var collegato: Bool { conto?.ebAccountUid != nil }
    private var valido: Bool {
        let strumenti = scelte.compactMap { $0.strumento?.persistentModelID }
        return !strumenti.isEmpty && strumenti.count == scelte.count && Set(strumenti).count == strumenti.count
    }
    private var ripartizioneCambiata: Bool {
        guard let attuale = piano.flatMap({ setAllocazioniPAC($0).first?.voci }), attuale.count == scelte.count, totale > 0 else { return true }
        return !scelte.allSatisfy { r in attuale.contains { $0.strumento === r.strumento && abs($0.percentuale - r.euro / totale * 100) < 0.01 } }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach($righe) { $r in
                        let disposizione = carattere.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                        disposizione {
                            Menu {
                                Picker("Strumento", selection: $r.strumento) { ForEach(strumenti) { s in Text(Portafoglio.nomeBreve(s)).tag(Optional(s)) } }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(r.strumento.map(Portafoglio.nomeBreve) ?? String(localized: "Scegli…")).lineLimit(carattere.isAccessibilitySize ? 3 : 1).multilineTextAlignment(.leading).foregroundStyle(r.strumento == nil ? Color.accentColor : .primary)
                                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(Tinta.secondario)
                                }
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                            HStack {
                                TextField("0", text: $r.importo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: campo)
                                    .accessibilityLabel("Euro al mese")
                                Text("€").foregroundStyle(Tinta.secondario)
                            }
                        }
                    }
                    .onDelete { righe.remove(atOffsets: $0) }
                    Button("Aggiungi strumento", systemImage: "plus") { righe.append(Riga()) }.disabled(strumenti.isEmpty)
                    if righe.count > 1 { LabeledContent("Totale") { Text(totale.euro).foregroundStyle(.primary) }.fontWeight(.semibold) }
                    if piano != nil && valido && ripartizioneCambiata {
                        DatePicker("Vale dal", selection: $validaDal, displayedComponents: .date)
                    }
                } header: {
                    Text("Quanto al mese su ogni strumento")
                } footer: {
                    if strumenti.isEmpty { Text("Prima aggiungi gli strumenti con il tasto + in Investimenti.").foregroundStyle(Tinta.secondario) }
                    else if let m = ultimoAddebito { Text("L'ultimo addebito: \((-m.importo).euro) il \(m.data.breve).").foregroundStyle(Tinta.secondario) }
                }

                Section {
                    Picker("Addebito su", selection: $conto) {
                        Text("Nessun conto").tag(Conto?.none)
                        ForEach(conti) { c in Text(c.nome).tag(Optional(c)) }
                    }
                    .menuLeggibili()
                    if !collegato { Picker("Giorno del mese", selection: $giorno) { ForEach(1...31, id: \.self) { Text($0.formatted()).tag($0) } } }
                    LabeledContent("Nome") { TextField("Facoltativo", text: $nome).multilineTextAlignment(.trailing) }
                    if piano != nil { Toggle("Attivo", isOn: $attivo) }
                } footer: {
                    Text(collegato ? "Quando la banca mostra l'addebito lo divido così, con la data e l'importo veri. Anche se un mese versi di più o di meno."
                                   : "L'app non vede questo conto: l'addebito lo scrivo io ogni mese, a partire dal prossimo.").foregroundStyle(Tinta.secondario)
                }

                if let p = piano, p.esiste {
                    let storico = setAllocazioniPAC(p)
                    if storico.count > 1 {
                        Section("Com'era prima") {
                            ForEach(storico.dropFirst(), id: \.dal) { set in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("dal \(set.dal.breve)").font(.caption).foregroundStyle(Tinta.secondario)
                                    Text(set.voci.map { ($0.percentuale / 100).percento + " " + ($0.strumento.map(Portafoglio.nomeBreve) ?? "") }.joined(separator: " · ")).font(.subheadline)
                                }
                            }
                        }
                    }
                    Section {
                        Button("Elimina piano", role: .destructive) { chiediElimina = true }
                    } footer: {
                        Text("I versamenti già registrati restano.").foregroundStyle(Tinta.secondario)
                    }
                }
            }
            .navigationTitle(piano == nil ? "Nuovo piano" : "Piano di accumulo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { TastoSalva(azione: salva).disabled(!valido) }
            }
            .confirmationDialog("Eliminare il piano?", isPresented: $chiediElimina, titleVisibility: .visible) {
                Button("Elimina", role: .destructive) {
                    if let p = piano { context.delete(p); try? context.save() }
                    dismiss()
                }
            }
            .onAppear(perform: carica)
        }
    }

    private func carica() {
        guard !caricato else { return }
        caricato = true
        guard let p = piano else {
            ultimoAddebito = PAC.daAssegnare(in: context).first { $0.titolo == piattaformaProposta }?.movimenti.last
            conto = ultimoAddebito?.conto ?? conti.first { $0.ebAccountUid != nil && $0.tipo == .corrente } ?? conti.first { $0.ebAccountUid != nil }
            giorno = ultimoAddebito?.data.giorno ?? 1
            // gli strumenti di quella piattaforma (o del broker con più ETF) sono già in elenco: basta scrivere gli euro
            let broker = Dictionary(grouping: strumenti.filter { !$0.valoreManuale }, by: \.piattaforma).max { $0.value.count < $1.value.count }?.key
            let piattaforma = Classificatore.parole(piattaformaProposta ?? broker)
            let suoi = strumenti.filter { Classificatore.parole($0.piattaforma).isSubset(of: piattaforma) }
            righe = (suoi.isEmpty ? strumenti : suoi).map { Riga(strumento: $0) }
            return
        }
        nome = p.nome
        giorno = p.giorno
        conto = p.conto
        attivo = p.attivo
        righe = (setAllocazioniPAC(p).first?.voci ?? []).map { Riga(strumento: $0.strumento, importo: CalcoliInvestimenti.testoNumero((p.importoMensile * $0.percentuale / 100).centesimi)) }
        ultimoAddebito = p.allocazioni.compactMap(\.strumento).flatMap(\.operazioni).compactMap(\.movimento).filter { $0.importo < 0 }.max { $0.data < $1.data }
    }

    private func salva() {
        let piattaforma = piattaformaProposta ?? scelte.first?.strumento?.piattaforma ?? ""
        let cambiata = ripartizioneCambiata
        let p = piano ?? PianoPAC(nome: "", piattaforma: piattaforma, importoMensile: 0, giorno: giorno)
        if piano == nil { context.insert(p) }
        let scritto = nome.trimmingCharacters(in: .whitespaces)
        p.nome = scritto.isEmpty ? p.piattaforma : scritto
        p.importoMensile = totale
        p.giorno = giorno
        p.conto = conto
        // nuovo, o riattivato dopo una pausa: il calendario riparte dal prossimo giorno di addebito, gli arretrati sono già nella situazione iniziale
        if piano == nil || (attivo && !p.attivo) {
            let oggi = Date()
            p.ultimaGenerazione = CalcoliInvestimenti.dataEsecuzione(mese: oggi, giorno: giorno) <= oggi ? oggi.inizioMese : oggi.inizioMese.aggiungendo(mesi: -1)
        }
        p.attivo = attivo
        if cambiata {
            let dal = calendario.startOfDay(for: piano == nil ? Date() : validaDal)   // la prima ripartizione vale anche per gli addebiti già arrivati
            p.allocazioni.filter { calendario.startOfDay(for: $0.validaDal) == dal }.forEach(context.delete)
            for r in scelte {
                let a = AllocazionePAC(percentuale: r.euro / totale * 100, validaDal: dal)
                context.insert(a)
                a.piano = p
                a.strumento = r.strumento
            }
        }
        try? context.save()
        dismiss()
        Task { await PAC.generaSeServe(in: context) }
    }
}
