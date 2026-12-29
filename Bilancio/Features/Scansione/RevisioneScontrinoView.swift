import SwiftUI
import SwiftData

/// Controlla o corregge uno scontrino. Si apre in un foglio, solo quando l'utente vuole: quelli letti bene si salvano da soli.
struct RevisioneScontrinoView: View {
    let scontrino: Scontrino
    /// Testo riletto adesso dalla foto: si propone al posto di ciò che è salvato.
    var riletto: String? = nil
    @Environment(\.modelContext) private var context
    @State private var iniziale: ScontrinoInRevisione?

    var body: some View {
        Group {
            if let iniziale { ModuloScontrino(scontrino: scontrino, riletto: riletto, iniziale) } else { Color(.systemGroupedBackground).ignoresSafeArea() }
        }
        .onAppear {
            guard iniziale == nil else { return }
            iniziale = riletto.map { ScontrinoInRevisione(ParserScontrino.analizza($0), di: scontrino, in: context) } ?? .rivedi(scontrino, in: context)
        }
    }
}

private struct ModuloScontrino: View {
    let scontrino: Scontrino
    let riletto: String?
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var s: ScontrinoInRevisione
    /// Addebito già arrivato che può essere questo: resta proposto anche se l'utente lo stacca.
    @State private var trovato: Movimento?
    @State private var negozi: [String] = []
    @State private var pagamentoMisto: Bool
    @State private var foto: UIImage?
    @State private var errore: String?
    /// Dopo l'eliminazione la vista non deve più leggere il modello (SwiftData andrebbe in crash).
    @State private var eliminato = false

    init(scontrino: Scontrino, riletto: String?, _ iniziale: ScontrinoInRevisione) {
        self.scontrino = scontrino
        self.riletto = riletto
        _s = State(initialValue: iniziale)
        _trovato = State(initialValue: iniziale.pagamento)
        _pagamentoMisto = State(initialValue: iniziale.altro > 0 || iniziale.parteInContanti > 0 || iniziale.dubbi.contains(.pagato))
    }

    private var nome: String { s.negozio.trimmingCharacters(in: .whitespaces) }
    private var importo: FloatingPointFormatStyle<Double> { .number.precision(.fractionLength(2)) }

    var body: some View {
        if eliminato { Color(.systemGroupedBackground).ignoresSafeArea() } else { modulo }
    }

    private var modulo: some View {
        Form {
            if !s.dubbi.isEmpty || scontrino.immagine != nil { inTesta }
            ForEach(parti, id: \.self) { p in
                switch p {
                case .negozio: negozio
                case .totale: totale
                case .pagamento: pagamento
                case .righe: SezioneRigheScansione(righe: $s.righe, categoria: s.categoria, valuta: s.valuta)
                }
            }
            Section { Toggle("È un reso", isOn: $s.reso) }
        }
        .navigationTitle(s.dubbi.isEmpty ? "Modifica scontrino" : "Controlla lo scontrino")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Salva", action: salva).disabled(nome.isEmpty || s.totale <= 0) }
        }
        .interactiveDismissDisabled()
        .fullScreenCover(isPresented: Binding(get: { foto != nil }, set: { if !$0 { foto = nil } })) {
            if let foto { FotoSchermoInteroScansione(immagine: foto) }
        }
        .alert("Salvataggio non riuscito", isPresented: Binding(get: { errore != nil }, set: { if !$0 { errore = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errore ?? "") }
        .onAppear {
            guard negozi.isEmpty else { return }
            negozi = SalvataggioScansione.negoziEsistenti(in: context)
            if trovato == nil { cercaPagamento(collega: false) }
        }
        .onChange(of: s.totale) { cercaPagamento(collega: true) }
        .onChange(of: s.valuta) { cercaPagamento(collega: true) }
        .onChange(of: s.data) { cercaPagamento(collega: true) }
        .onChange(of: s.altro) { cercaPagamento(collega: true) }
        .onChange(of: s.parteInContanti) { cercaPagamento(collega: true) }
        .onChange(of: s.inContanti) { cercaPagamento(collega: true) }
        .onChange(of: pagamentoMisto) { if !pagamentoMisto { s.altro = 0; s.parteInContanti = 0 } }
    }

    // MARK: Sezioni

    private enum Parte: CaseIterable { case negozio, totale, pagamento, righe }
    /// Subito sotto la spiegazione c'è ciò che va guardato.
    private var parti: [Parte] {
        let prima: Parte? = switch s.dubbi.first {
        case .totale, .data: .totale
        case .somma, .righe: .righe
        case .pagamento, .pagato: .pagamento
        default: nil
        }
        return [prima].compactMap { $0 } + Parte.allCases.filter { $0 != prima }
    }

    private func campo(_ nome: LocalizedStringKey, _ valore: Binding<Double>) -> some View {
        LabeledContent(nome) { TextField("0,00", value: valore, format: importo).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
    }

    private var inTesta: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                if let dati = scontrino.immagine {
                    Button { foto = UIImage(data: dati) } label: {
                        MiniaturaScansione(scontrino: scontrino, larghezza: 72, altezza: 96)
                            .overlay(alignment: .bottomTrailing) { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption2.bold()).padding(5).background(.regularMaterial, in: Circle()).padding(4) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Apri la foto dello scontrino")
                }
                VStack(alignment: .leading, spacing: 10) {
                    if s.dubbi.isEmpty {
                        Text("Quello che cambi vale anche per i prossimi scontrini.").font(.subheadline).foregroundStyle(Tinta.secondario)
                    }
                    ForEach(s.dubbi, id: \.self) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            Label { Text(d.testo(s.valuta)).font(.subheadline.weight(.semibold)) } icon: { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Tinta.avviso) }
                                .labelStyle(EtichettaStretta())
                            Text(d.spiegazione).font(.footnote).foregroundStyle(Tinta.secondario)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            if let via: LocalizedStringKey = s.dubbi.contains(.doppione) ? "Elimina questa copia" : s.dubbi.contains(.testo) ? "Elimina questa foto" : nil {
                Button(via, systemImage: "trash", role: .destructive, action: elimina)
            }
        }
    }

    private var negozio: some View {
        Section("Negozio") {
            HStack {
                TextField("Nome del negozio", text: $s.negozio).font(.headline)
                if !negozi.isEmpty {
                    Menu {
                        ForEach(negozi.prefix(30), id: \.self) { n in Button(n) { s.negozio = n } }
                    } label: { Image(systemName: "chevron.up.chevron.down").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Scegli un negozio già usato")
                }
            }
            if !simili.isEmpty {
                // stesso negozio scritto in un altro modo: un tocco e resta uno solo
                ForEach(simili, id: \.self) { n in Button { s.negozio = n } label: { Label("È \(n)", systemImage: "arrow.turn.down.right") } }
            }
            SceltaCategoriaScontrino(categoria: $s.categoria, sottocategoria: $s.sottocategoria, nessuna: "Non lo so")
        }
    }

    private var totale: some View {
        Section {
            LabeledContent(s.reso ? "Rimborsato" : "Totale") {
                HStack(spacing: 4) {
                    TextField("0,00", value: $s.totale, format: importo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).font(.body.bold().monospacedDigit())
                    Picker("Valuta", selection: $s.valuta) { ForEach(["EUR", "CHF"], id: \.self) { Text(verbatim: $0 == "EUR" ? "€" : $0) } }.labelsHidden().tint(Tinta.secondario)
                }
            }
            if !s.righe.isEmpty, abs(s.sommaRighe - s.totale) >= 0.005 {
                Button("I prodotti fanno \(s.sommaRighe.valuta(s.valuta)): usa questo") { s.totale = s.sommaRighe }
            }
            ViewThatFits(in: .horizontal) {
                DatePicker("Data", selection: $s.data)
                // coi caratteri molto grandi l'etichetta andrebbe a capo a ogni lettera
                VStack(alignment: .leading) { Text("Data").accessibilityHidden(true); DatePicker("Data", selection: $s.data).labelsHidden() }
            }
        }
    }

    private var pagamento: some View {
        Section {
            if !s.registraSpesa {
                Toggle("Registra la spesa", isOn: $s.registraSpesa)
            } else {
                Picker("Pagato", selection: $s.inContanti) {
                    Text("Con la carta").tag(false)
                    Text("In contanti").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                if !s.inContanti, let m = trovato {
                    Toggle(isOn: Binding(get: { s.pagamento != nil }, set: { s.pagamento = $0 ? m : nil })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("È l'addebito di \(m.titolo)")
                            Text([abs(Abbinamento.nelConto(m)).valuta(m.conto?.valuta ?? "EUR"), m.data.giornoMese, m.conto?.nome ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(Tinta.secondario)
                        }
                    }
                }
                Toggle("Pagato in più modi", isOn: $pagamentoMisto)
                if pagamentoMisto {
                    if !s.inContanti { campo("Di cui in contanti", $s.parteInContanti) }
                    campo("Di cui buoni pasto o altro", $s.altro)
                }
            }
        } header: { Text("Pagamento") } footer: {
            if s.registraSpesa, !s.inContanti, s.pagamento == nil {
                Text("Quale carta, lo dice la banca: quando arriva l'addebito si collega da solo.").foregroundStyle(Tinta.secondario)
            } else if s.altro > 0 {
                Text("Come spesa conta solo ciò che è uscito da te: \(s.speso.valuta(s.valuta)).").foregroundStyle(Tinta.secondario)
            }
        }
    }

    // MARK: Azioni

    /// Negozi già usati con una parola in comune: per non avere due nomi per lo stesso.
    private var simili: [String] {
        let parole = Classificatore.parole(s.negozio).filter { $0.count >= 4 }
        guard !parole.isEmpty, !negozi.contains(s.negozio) else { return [] }
        return negozi.filter { !parole.isDisjoint(with: Classificatore.parole($0)) }.prefix(2).map { $0 }
    }

    private func cercaPagamento(collega: Bool) {
        if let trovato, trovato === scontrino.movimento { return }   // già collegato: lo stacca solo l'utente
        let p = s.pagamentoTrovato(in: context)
        guard p?.movimento !== trovato else { return }
        (trovato, s.proposto) = (p?.movimento, p?.movimento)
        if collega { s.pagamento = p.flatMap { $0.nome || $0.unico ? $0.movimento : nil } }
    }

    private func salva() {
        if s.inContanti { s.pagamento = nil }
        if let riletto { scontrino.testoOCR = riletto }
        SalvataggioScansione.salva(s, in: scontrino, daUtente: true, context: context)
        fine()
    }

    private func elimina() {
        eliminato = true
        SalvataggioScansione.elimina(scontrino, conSpesa: true, in: context)
        fine()
    }

    private func fine() {
        Contanti.aggiorna(in: context)   // pagato in contanti, spiega una parte di quelli prelevati
        do {
            try context.save()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        } catch {
            context.rollback()
            eliminato = false
            errore = String(localized: "Non sono riuscito a salvare lo scontrino: \(error.localizedDescription)")
        }
    }
}
