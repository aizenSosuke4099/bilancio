import SwiftUI
import SwiftData
import Charts

/// Uno strumento: quanto vale, come è andato, cosa possiedi, cosa è successo. I numeri che si possono correggere si toccano.
struct DettaglioStrumentoView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let strumento: Strumento

    @State private var storico: [Prezzi.Chiusura] = []
    @State private var andamento: [Portafoglio.Punto] = []
    @State private var foglio: Foglio?
    @State private var aggiornando = false

    private enum Foglio: Identifiable {
        case modifica, operazione(Operazione?), valore, quote, prezzo, piano(PianoPAC)
        var id: AnyHashable {
            switch self {
            case .modifica: "modifica"
            case .operazione(let op): op?.persistentModelID ?? AnyHashable("nuova")
            case .valore: "valore"
            case .quote: "quote"
            case .prezzo: "prezzo"
            case .piano(let p): p.persistentModelID
            }
        }
    }

    var body: some View {
        if strumento.esiste { contenuto } else { ContentUnavailableView("Strumento eliminato", systemImage: "trash") }
    }

    private var contenuto: some View {
        let s = strumento, storia = Portafoglio.Storia(s)
        return ScrollView {
            VStack(spacing: 14) {
                TestataInvestimenti(titolo: Text(s.nome), valore: storia.valoreOggiEUR, guadagno: storia.guadagno, versato: storia.versato, investito: storia.investito, preciso: true)
                if !Prezzi.fermi([s]).isEmpty { prezzoFermo }
                grafico
                if s.valoreManuale { aggiornaValore }
                if s.fondoPensioneItaliano { deducibilita }
                posizione(storia)
                operazioni
                Text([s.tipo.etichetta, s.isin, s.ticker ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(Tinta.secondario).textSelection(.enabled)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(s.piattaforma)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Nuova operazione", systemImage: "plus") { foglio = .operazione(nil) } }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) { Button("Modifica") { foglio = .modifica } }
        }
        .refreshable { await aggiornaPrezzo() }
        .ricalcola(quando: s.ticker) { await calcola() }
        .sheet(item: $foglio) { f in
            switch f {
            case .modifica:
                StrumentoEditorView(strumento: s, onElimina: {
                    dismiss()
                    context.delete(s)
                    try? context.save()
                })
            case .operazione(let op): OperazioneEditorView(strumento: s, operazione: op)
            case .valore: AggiornaValoreView(strumento: s)
            case .quote:
                FoglioNumeroInvestimenti(titolo: "Quote vere", etichetta: s.tipo == .obbligazione ? "Nominale" : "Quote", unita: nil,
                                         nota: "Quelle che leggi sulla piattaforma. Il versato non cambia.", iniziale: Portafoglio.quote(s)) { Portafoglio.riallinea(s, a: $0, in: context) }
            case .prezzo:
                FoglioNumeroInvestimenti(titolo: "Prezzo a mano", etichetta: s.tipo == .obbligazione ? "Prezzo (% nominale)" : "Prezzo", unita: s.tipo == .obbligazione ? "%" : s.valuta,
                                         nota: (s.ticker ?? "").isEmpty ? "Yahoo non ha questo strumento: aggiorna il prezzo quando vuoi." : "Vale fino al prossimo aggiornamento automatico.", iniziale: s.ultimoPrezzo ?? 0) {
                    s.ultimoPrezzo = $0
                    s.ultimoPrezzoData = Date()
                }
            case .piano(let p): PianoPACEditorView(piano: p)
            }
        }
    }

    // MARK: - Sezioni

    private var prezzoFermo: some View {
        Scheda {
            Label { Text(strumento.ultimoPrezzoData.map { "Prezzo fermo dal \($0.breve): il valore qui sopra è vecchio." } ?? "Manca il prezzo: il valore qui sopra non è vero.") } icon: {
                Image(systemName: "clock.badge.exclamationmark").foregroundStyle(Tinta.avviso)
            }
            .font(.subheadline)
            HStack(spacing: 10) {
                Button { Task { await aggiornaPrezzo() } } label: { Text(aggiornando ? "Aggiorno…" : "Riprova").frame(maxWidth: .infinity, minHeight: 28) }.disabled(aggiornando)
                Button { foglio = .prezzo } label: { Text("Scrivi il prezzo").frame(maxWidth: .infinity, minHeight: 28) }
            }
            .buttonStyle(.bordered)
            Text("Se non riparte, forse quel listino non esiste più: scegline un altro da Modifica.").font(.footnote).foregroundStyle(Tinta.secondario)
        }
    }

    private var aggiornaValore: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { foglio = .valore } label: { Label("Aggiorna il valore", systemImage: "pencil").frame(maxWidth: .infinity, minHeight: 28) }.buttonStyle(.bordered)
            if let v = strumento.valutazioni.max(by: { $0.data < $1.data }) {
                Text("L'ultimo che hai scritto: \(v.valore.valuta(strumento.valuta)) il \(v.data.breve)").font(.footnote).foregroundStyle(Tinta.secondario)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var grafico: some View {
        if strumento.valoreManuale {
            if andamento.count >= 2 { GraficoAndamento(punti: andamento).frame(height: 160) }
        } else if storico.count >= 2 {
            GraficoPrezzo(chiusure: storico, carico: Portafoglio.prezzoMedio(strumento).map { $0 * (strumento.tipo == .obbligazione ? 100 : 1) }, testo: { prezzoTesto($0) }).frame(height: 160)
        }
    }

    /// Il limite è uno per tutti i fondi pensione italiani insieme.
    private var deducibilita: some View {
        let d = Portafoglio.deducibilita(anno: Date().anno, in: context)
        return Scheda(titolo: "Deducibile nel \(String(d.anno))") {
            ProgressView(value: min(d.daTe + d.bustaPaga, d.limite), total: d.limite).tint(.accentColor)
            Text(d.residuo > 0 ? "Hai usato \(corto(d.daTe + d.bustaPaga)) di \(corto(d.limite)): puoi versarne ancora \(corto(d.residuo)) e dedurli." : "Hai raggiunto il limite di \(corto(d.limite)): ciò che versi in più non si deduce.")
                .font(.subheadline)
            Text(d.nel730 > 0 ? "Nel 730 vanno i \(corto(d.nel730)) versati da te. I contributi in busta paga sono già dedotti, il TFR non conta." : "I contributi in busta paga sono già dedotti, il TFR non conta.")
                .font(.footnote).foregroundStyle(Tinta.secondario)
        }
    }

    /// Ciò che possiedi. Le righe con la freccia si toccano per correggere il numero.
    @ViewBuilder private func posizione(_ storia: Portafoglio.Storia) -> some View {
        let s = strumento, incassato = storia.incassato
        if !s.valoreManuale || incassato != 0 || s.valuta != "EUR" || !piani.isEmpty {
            SchedaRighe {
                VStack(spacing: 0) {
                    if !s.valoreManuale {
                        riga(s.tipo == .obbligazione ? "Nominale" : "Quote", Portafoglio.quote(s).quote) { foglio = .quote }
                        riga("Ultimo prezzo", s.ultimoPrezzo.map { prezzoTesto($0) + (s.ultimoPrezzoData.map { " · " + $0.giornoMese } ?? "") } ?? "–") { foglio = .prezzo }
                        if let medio = Portafoglio.prezzoMedio(s) { riga("Pagate in media", prezzoTesto(medio * (s.tipo == .obbligazione ? 100 : 1))) }
                    }
                    ForEach(piani, id: \.piano.persistentModelID) { p in riga("Nel piano \(p.piano.nome)", p.quota.formatted(.percent.precision(.fractionLength(0...1)))) { foglio = .piano(p.piano) } }
                    if s.valuta != "EUR" { riga("Valore in \(s.valuta)", storia.valoreOggi.valuta(s.valuta)); riga("Cambio", "1 \(s.valuta) = " + Portafoglio.cambio(s.valuta).formatted(.number.precision(.fractionLength(4))) + " €") }
                    if incassato != 0 { riga("Dividendi e cedole", "+" + incassato.euro) }
                    if let c = s.cedola { riga("Cedola", String(localized: "\((c / 100).percento) annua")) }
                    if let d = s.scadenza { riga("Scadenza", d.breve) }
                }
            }
        }
    }

    /// Piani attivi che comprano questo strumento, con la quota di oggi.
    private var piani: [(piano: PianoPAC, quota: Double)] {
        Set(strumento.allocazioni.compactMap(\.piano)).filter(\.attivo).compactMap { p in
            let tutte = p.allocazioni.filter { $0.strumento != nil }
            return CalcoliInvestimenti.indiciValidi(tutte.map(\.validaDal), al: Date()).map { tutte[$0] }.first { $0.strumento === strumento }.map { (p, $0.percentuale / 100) }
        }
    }

    private var operazioni: some View {
        let voci = VoceStorico.di(strumento)
        return SchedaRighe(titolo: "Cosa è successo") {
            if voci.isEmpty { Text("Ancora niente: gli acquisti arrivano da soli con i movimenti della banca.").font(.subheadline).foregroundStyle(Tinta.secondario).padding(.bottom, 4) }
            ForEach(voci.prefix(5)) { v in
                if v.id != voci.first?.id { Divider() }
                RigaStorico(voce: v, valuta: strumento.valuta) { foglio = .operazione($0) }
            }
            if voci.count > 5 {
                Divider()
                Apri { StoricoStrumentoView(strumento: strumento) } label: { RigaCollegamentoInvestimenti(icona: "list.bullet", testo: Text("Tutto"), valore: voci.count.formatted()) }
            }
        }
    }

    // MARK: - Supporto

    /// "5.300 €", ma "5.164,57 €".
    private func corto(_ x: Double) -> String { x.centesimi == x.rounded() ? x.euroTondo : x.euro }

    /// Con `azione` la riga si tocca e porta a correggere quel numero.
    @ViewBuilder private func riga(_ titolo: LocalizedStringKey, _ valore: String, azione: (() -> Void)? = nil) -> some View {
        let contenuto = HStack(spacing: 8) {
            RigaNumero { Text(titolo).foregroundStyle(Tinta.secondario) } numero: { Text(valore).monospacedDigit() }
            if !strumento.valoreManuale || !piani.isEmpty { Freccia().opacity(azione == nil ? 0 : 1) }   // il posto resta: i numeri stanno in colonna
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        if let azione { Button(action: azione) { contenuto }.accessibilityHint("Apre la correzione") } else { contenuto.accessibilityElement(children: .combine) }
    }

    /// Per le obbligazioni il prezzo è in % del nominale.
    private func prezzoTesto(_ p: Double) -> String {
        strumento.tipo == .obbligazione ? p.formatted(.number.precision(.fractionLength(2))) + " %" : p.valuta(strumento.valuta)
    }

    /// Lo storico dei prezzi per uno strumento quotato, valore e versato nel tempo per gli altri.
    private func calcola() async {
        guard strumento.esiste else { return }
        if !strumento.valoreManuale {
            guard let t = strumento.ticker, !t.isEmpty else { return storico = [] }
            if Prezzi.storicoMensile(t).isEmpty { _ = await Prezzi.quotazione(t) }
            return storico = Prezzi.storicoMensile(t)
        }
        let storia = Portafoglio.Storia(strumento)
        guard let primo = storia.primo else { return andamento = [] }
        let corrente = Date().inizioMese, inizio = max(primo.inizioMese, corrente.aggiungendo(mesi: -59))
        andamento = (0..<60).map { inizio.aggiungendo(mesi: $0) }.filter { $0 <= corrente }.map { mese in
            if mese == corrente { return .init(mese: mese, valore: storia.valoreOggiEUR, versato: storia.versato) }
            let p = storia.posizione(aFine: mese)
            return .init(mese: mese, valore: p.valore, versato: p.versato)
        }
    }

    private func aggiornaPrezzo() async {
        guard let t = strumento.ticker, !t.isEmpty else { return }
        aggiornando = true
        defer { aggiornando = false }
        if let q = await Prezzi.quotazione(t), q.valuta == strumento.valuta {   // un prezzo in un'altra valuta non è il suo
            strumento.ultimoPrezzo = q.prezzo
            strumento.ultimoPrezzoData = q.data ?? Date()
        }
        try? context.save()
    }
}

/// Prezzo di borsa di fine mese, con la linea di quanto è stata pagata in media una quota: sopra si guadagna, sotto si perde.
struct GraficoPrezzo: View {
    var nome: LocalizedStringKey = "prezzo di borsa"
    let chiusure: [Prezzi.Chiusura]
    let carico: Double?
    let testo: (Double) -> String
    @State private var scelto: Date?

    private var punto: Prezzi.Chiusura? { scelto.flatMap { s in chiusure.min { abs($0.data.timeIntervalSince(s)) < abs($1.data.timeIntervalSince(s)) } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(chiusure, id: \.data) { c in
                    LineMark(x: .value("Mese", c.data), y: .value("Prezzo", c.prezzo))
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .accessibilityLabel(c.data.meseAnno)
                        .accessibilityValue(testo(c.prezzo))
                }
                if let carico { RuleMark(y: .value("Prezzo", carico)).foregroundStyle(Tinta.secondario).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3])).accessibilityHidden(true) }
                if let p = punto {
                    RuleMark(x: .value("Mese", p.data)).foregroundStyle(Tinta.secondario.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1)).accessibilityHidden(true)
                    PointMark(x: .value("Mese", p.data), y: .value("Prezzo", p.prezzo)).foregroundStyle(Color.accentColor).symbolSize(70).accessibilityHidden(true)
                }
            }
            .accessibilityLabel(Text(nome))
            .chartXSelection(value: $scelto)
            .chartYScale(domain: CalcoliInvestimenti.scala(chiusure.map(\.prezzo) + [carico].compactMap { $0 }))
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(Color(.separator).opacity(0.6))
                    AxisValueLabel { if let d = v.as(Double.self) { Text(testo(d)).font(.caption2).foregroundStyle(Tinta.secondario) } }
                }
            }
            .asseMesi(chiusure.map(\.data))
            HStack(spacing: 12) {
                if let p = punto {
                    Text(p.data.meseAnno).fontWeight(.semibold)
                    Text(testo(p.prezzo))
                } else {
                    Tratto(nome: nome, colore: .accentColor, stile: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    if let carico { Tratto(nome: "pagato in media \(testo(carico))", colore: Tinta.secondario, stile: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) }
                }
            }
            .font(.caption)
            .foregroundStyle(punto == nil ? Tinta.secondario : .primary)
            .accessibilityHidden(true)
        }
        .sensoryFeedback(.selection, trigger: punto?.data)
    }
}

// MARK: - Storico

/// Operazioni e valori scritti a mano, in un elenco solo dal più recente.
private struct VoceStorico: Identifiable {
    let id: PersistentIdentifier
    let data: Date
    let operazione: Operazione?
    let valutazione: Valutazione?

    static func di(_ s: Strumento) -> [VoceStorico] {
        // le valutazioni di uno strumento quotato servono solo a ricostruire il passato; i movimenti già compresi nella situazione iniziale non hanno mosso nulla
        let valori = s.valoreManuale ? s.valutazioni.map { VoceStorico(id: $0.persistentModelID, data: $0.data, operazione: nil, valutazione: $0) } : []
        return (s.operazioni.filter { !$0.soloMemoria }.map { VoceStorico(id: $0.persistentModelID, data: $0.data, operazione: $0, valutazione: nil) } + valori).sorted { $0.data > $1.data }
    }
}

private struct RigaStorico: View {
    let voce: VoceStorico
    let valuta: String
    let apri: (Operazione) -> Void

    var body: some View {
        if let op = voce.operazione {
            Button { apri(op) } label: {
                contenuto(titolo: op.nota.isEmpty || !Portafoglio.èSituazioneIniziale(op) ? op.tipo.etichetta : op.nota, sotto: dettagli(op), importo: (op.tipo.esceCapitale ? "−" : "") + op.importo.valuta(valuta), attesa: op.inAttesaDelPrezzo && op.strumento?.valoreManuale == false)
            }
        } else if let v = voce.valutazione {
            contenuto(titolo: String(localized: "Valore scritto da te"), sotto: v.data.breve, importo: v.valore.valuta(valuta), attesa: false)
        }
    }

    private func contenuto(titolo: String, sotto: String, importo: String, attesa: Bool) -> some View {
        RigaNumero {
            VStack(alignment: .leading, spacing: 2) {
                Text(titolo).font(.subheadline)
                Text(sotto).font(.caption).foregroundStyle(Tinta.secondario).fixedSize(horizontal: false, vertical: true)
                if attesa { Label("Aspetto il prezzo di quel giorno", systemImage: "clock").font(.caption).foregroundStyle(Tinta.secondario) }
            }
        } numero: { Text(importo).font(.subheadline.monospacedDigit()) }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func dettagli(_ op: Operazione) -> String {
        var parti = [op.data.breve]
        if op.quote > 0 { parti.append(String(localized: "\(op.quote.quote) quote")) }
        if let n = NaturaVersamento(rawValue: op.natura), n != .volontario { parti.append(n.etichetta) }
        if let m = op.movimento { parti.append(m.titolo) } else if !op.nota.isEmpty, !Portafoglio.èSituazioneIniziale(op) { parti.append(op.nota) }
        return parti.joined(separator: " · ")
    }
}

private struct StoricoStrumentoView: View {
    @Environment(\.modelContext) private var context
    let strumento: Strumento
    @State private var aperta: Operazione?
    @State private var daEliminare: VoceStorico?

    var body: some View {
        List {
            ForEach(VoceStorico.di(strumento)) { v in
                RigaStorico(voce: v, valuta: strumento.valuta) { aperta = $0 }.buttonStyle(.plain)
                    .swipeActions { Button("Elimina", systemImage: "trash") { daEliminare = v }.tint(.red) }
            }
        }
        .confirmationDialog("Eliminare dallo storico?", isPresented: Binding(get: { daEliminare != nil }, set: { if !$0 { daEliminare = nil } }), titleVisibility: .visible) {
            Button("Elimina", role: .destructive) {
                guard let v = daEliminare else { return }
                daEliminare = nil
                if let op = v.operazione { context.delete(op) } else if let x = v.valutazione { context.delete(x) }
                try? context.save()
            }
        } message: { Text("Valore e guadagno si ricalcolano senza. Non si può annullare.") }
        .navigationTitle("Cosa è successo")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $aperta) { OperazioneEditorView(strumento: strumento, operazione: $0) }
    }
}

// MARK: - Fogli

/// Un numero solo: quote vere, prezzo a mano.
private struct FoglioNumeroInvestimenti: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let titolo: LocalizedStringKey
    let etichetta: LocalizedStringKey
    let unita: String?
    let nota: LocalizedStringKey
    let iniziale: Double
    let salva: (Double) -> Void
    @State private var testo = ""

    var body: some View {
        NavigationStack {
            Form {
                Section { CampoNumeroInvestimenti(titolo: etichetta, testo: $testo, unita: unita) } footer: { Text(nota).foregroundStyle(Tinta.secondario) }
            }
            .navigationTitle(titolo)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    TastoSalva {
                        if let v = leggiNumero(testo), v >= 0 { salva(v); try? context.save() }
                        dismiss()
                    }
                    .disabled(leggiNumero(testo) == nil)
                }
            }
            .onAppear { if testo.isEmpty && iniziale > 0 { testo = CalcoliInvestimenti.testoNumero(iniziale) } }
        }
        .presentationDetents([.medium])
    }
}

/// Valore di un fondo o di una gestione, come scritto nel rendiconto. Per un fondo pensione chiede anche ciò che non passa dalla
/// banca (TFR e busta paga): altrimenti sembrerebbe un guadagno.
private struct AggiornaValoreView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let strumento: Strumento
    @State private var valore = ""
    @State private var data = Date()
    @State private var tfr = ""
    @State private var bustaPaga = ""

    private var ultima: Date? { strumento.valutazioni.map(\.data).max() }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    CampoNumeroInvestimenti(titolo: "Valore totale", testo: $valore, unita: strumento.valuta)
                    DatePicker("Alla data del", selection: $data, in: ...Date(), displayedComponents: .date)
                } footer: {
                    Text("Il totale che leggi nell'app o nel rendiconto della piattaforma.").foregroundStyle(Tinta.secondario)
                }
                if strumento.tipo == .fondoPensione {
                    Section {
                        CampoNumeroInvestimenti(titolo: "TFR", testo: $tfr, unita: strumento.valuta)
                        CampoNumeroInvestimenti(titolo: "Contributi in busta paga", testo: $bustaPaga, unita: strumento.valuta)
                    } header: {
                        Text("Arrivati dal lavoro")
                    } footer: {
                        Text(ultima.map { "Quanto è entrato dal \($0.breve) senza passare dalla banca, compresa la parte del datore. Serve a non scambiarlo per un guadagno." }
                             ?? "Quanto è entrato senza passare dalla banca, compresa la parte del datore. Serve a non scambiarlo per un guadagno.").foregroundStyle(Tinta.secondario)
                    }
                }
            }
            .navigationTitle("Aggiorna il valore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { TastoSalva(azione: salva).disabled((leggiNumero(valore) ?? -1) < 0) }
            }
            .onAppear { if valore.isEmpty { valore = CalcoliInvestimenti.testoNumero(Portafoglio.valore(strumento).centesimi) } }
        }
    }

    private func salva() {
        let v = Valutazione(data: data, valore: leggiNumero(valore) ?? 0)
        context.insert(v)
        v.strumento = strumento
        // stessa data del valore: ci sono già dentro
        for (testo, natura) in [(tfr, NaturaVersamento.tfr), (bustaPaga, .bustaPaga)] {
            guard let importo = leggiNumero(testo), importo > 0 else { continue }
            let op = Operazione(data: data, tipo: .versamento, quote: 0, prezzo: 0, importo: importo, cambioEUR: Portafoglio.cambio(strumento.valuta))
            op.natura = natura.rawValue
            context.insert(op)
            op.strumento = strumento
        }
        try? context.save()
        dismiss()
    }
}

/// Aggiunta o modifica di un'operazione su uno strumento.
struct OperazioneEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Strumento> { !$0.archiviato }, sort: \Strumento.nome) private var strumenti: [Strumento]
    let strumento: Strumento
    let operazione: Operazione?

    @State private var tipo: TipoOperazione = .acquisto
    @State private var natura = NaturaVersamento.volontario
    @State private var data = Date()
    @State private var importo = ""
    @State private var quote = ""
    @State private var prezzo = ""
    @State private var commissioni = ""
    @State private var cambio = ""
    @State private var nota = ""
    @State private var caricato = false
    @State private var cercaPrezzo = false
    @State private var chiediElimina = false

    private var conQuote: Bool { tipo == .acquisto || tipo == .vendita }
    private var obbligazione: Bool { strumento.tipo == .obbligazione }

    /// Di importo, quote e prezzo ne bastano due.
    private var valori: (importo: Double, quote: Double, prezzo: Double) {
        let fattore = obbligazione ? 100.0 : 1
        var i = leggiNumero(importo) ?? 0
        guard conQuote else { return (i, 0, 0) }
        var q = leggiNumero(quote) ?? 0, p = leggiNumero(prezzo) ?? 0
        if i == 0 { i = q * p / fattore } else if q == 0, p > 0 { q = i / p * fattore } else if p == 0, q > 0 { p = i / q * fattore }
        return (i, q, p)
    }

    private var valido: Bool { conQuote ? valori.quote > 0 : valori.importo > 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Tipo", selection: $tipo) {
                        ForEach(TipoOperazione.allCases) { Text($0.etichetta).tag($0) }
                    }
                    DatePicker("Data", selection: $data, displayedComponents: .date)
                    if strumento.fondoPensioneItaliano && tipo.entraCapitale {
                        Picker("Da dove arriva", selection: $natura) { ForEach(NaturaVersamento.allCases) { Text($0.etichetta).tag($0) } }
                    }
                } footer: {
                    if strumento.fondoPensioneItaliano && tipo.entraCapitale {
                        Text(natura == .volontario ? "Si deduce nel 730." : natura == .bustaPaga ? "Già dedotto in busta paga: consuma il limite ma non va nel 730." : "Il TFR non si deduce e non consuma il limite.").foregroundStyle(Tinta.secondario)
                    }
                }
                Section {
                    CampoNumeroInvestimenti(titolo: "Importo", testo: $importo, unita: strumento.valuta)
                    if conQuote {
                        HStack {
                            CampoNumeroInvestimenti(titolo: "Prezzo", testo: $prezzo, unita: obbligazione ? "%" : strumento.valuta)
                            if let t = strumento.ticker, !t.isEmpty {
                                Button {
                                    Task {
                                        cercaPrezzo = true
                                        if let p = await Prezzi.prezzo(t, al: data) { prezzo = CalcoliInvestimenti.testoNumero(p) }
                                        cercaPrezzo = false
                                    }
                                } label: {
                                    if cercaPrezzo { ProgressView() } else { Image(systemName: "arrow.down.circle") }
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Prezzo di chiusura del giorno")
                            }
                        }
                        CampoNumeroInvestimenti(titolo: obbligazione ? "Nominale" : "Quote", testo: $quote)
                        CampoNumeroInvestimenti(titolo: "Commissioni", testo: $commissioni, unita: strumento.valuta)
                    }
                    if strumento.valuta != "EUR" {
                        CampoNumeroInvestimenti(titolo: "1 \(strumento.valuta) =", testo: $cambio, unita: "€")
                    }
                } footer: {
                    if conQuote {
                        let v = valori
                        Text("Scrivine due, il terzo lo calcolo io: \(v.quote.quote) quote a \(v.prezzo.formatted(.number.precision(.fractionLength(0...4)))), totale \(v.importo.valuta(strumento.valuta)).").foregroundStyle(Tinta.secondario)
                    }
                }
                if operazione.map({ $0.esiste && Portafoglio.èSituazioneIniziale($0) }) != true {   // la nota della situazione iniziale la riconosce: non si tocca
                    Section("Nota") { TextField("Facoltativa", text: $nota) }
                }
                if let op = operazione, op.esiste {
                    if let m = op.movimento {
                        Section {
                            Apri { VistaDestinazione(destinazione: .movimento(m.persistentModelID)) } label: { LabeledContent(m.titolo, value: m.importo.euro) }
                            Menu("Sposta su un altro strumento") {
                                ForEach(strumenti.filter { $0 !== strumento }) { s in
                                    Button(Portafoglio.nomeBreve(s)) { dismiss(); Task { await PAC.assegna([m], a: s, in: context) } }
                                }
                            }
                        } header: { Text("Movimento della banca") } footer: { Text("Spostandolo, anche i prossimi versamenti verso la stessa controparte seguono la tua scelta.").foregroundStyle(Tinta.secondario) }
                    }
                    Section {
                        Button("Elimina operazione", role: .destructive) { chiediElimina = true }
                            .confirmationDialog("Eliminare dallo storico?", isPresented: $chiediElimina, titleVisibility: .visible) {
                                Button("Elimina", role: .destructive) {
                                    context.delete(op)
                                    try? context.save()
                                    dismiss()
                                }
                            } message: { Text("Valore e guadagno si ricalcolano senza. Non si può annullare.") }
                    }
                }
            }
            .menuLeggibili()
            .navigationTitle(operazione == nil ? "Nuova operazione" : "Modifica operazione")
            .destinazioni()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { TastoSalva(azione: salva).disabled(!valido) }
            }
            .onAppear(perform: carica)
        }
    }

    private func carica() {
        guard !caricato else { return }
        caricato = true
        cambio = CalcoliInvestimenti.testoNumero(Portafoglio.cambio(strumento.valuta))
        if strumento.valoreManuale { tipo = .versamento }
        guard let op = operazione else { return }
        tipo = op.tipo
        natura = NaturaVersamento(rawValue: op.natura) ?? .volontario
        data = op.data
        importo = CalcoliInvestimenti.testoNumero(op.importo)
        quote = op.quote > 0 ? CalcoliInvestimenti.testoNumero(op.quote) : ""
        prezzo = op.prezzo > 0 ? CalcoliInvestimenti.testoNumero(op.prezzo) : ""
        commissioni = op.commissioni > 0 ? CalcoliInvestimenti.testoNumero(op.commissioni) : ""
        cambio = CalcoliInvestimenti.testoNumero(op.cambioEUR)
        nota = op.nota
    }

    private func salva() {
        let v = valori
        let cambioEUR = strumento.valuta == "EUR" ? 1 : (leggiNumero(cambio).flatMap { $0 > 0 ? $0 : nil } ?? Portafoglio.cambio(strumento.valuta))
        let op = operazione ?? Operazione(data: data, tipo: tipo, quote: 0, prezzo: 0, importo: 0)
        if operazione == nil { context.insert(op) }
        op.data = data
        op.tipo = tipo
        op.natura = strumento.fondoPensioneItaliano && tipo.entraCapitale ? natura.rawValue : ""
        op.quote = v.quote
        op.prezzo = v.prezzo
        op.importo = v.importo
        op.commissioni = conQuote ? (leggiNumero(commissioni) ?? 0) : 0
        op.cambioEUR = cambioEUR
        op.nota = nota.trimmingCharacters(in: .whitespaces)
        op.strumento = strumento
        try? context.save()
        dismiss()
    }
}
