import SwiftUI
import SwiftData
import Charts

/// Quanto si può ancora spendere e come finirà il mese: la cifra, da dove viene, il saldo giorno per giorno.
struct PrevisioneView: View {
    @Environment(\.modelContext) private var context
    @State private var esito: Previsione.Esito?

    var body: some View {
        let vuoto = esito.map { $0.curvaTipica.isEmpty && $0.speso == 0 && $0.entratePreviste == 0 } ?? false
        List {
            if let p = esito, !vuoto {
                TestaElenco { TestaPrevisione(p: p) }
                SommaPrevisione(p: p)
                if !p.nonVisti.isEmpty { NonAggiornati(p: p) }
                SaldoPrevisto(p: p)
            }
        }
        .overlay { if vuoto { avvio.sfondoPagina() } }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle("Previsione del mese")
        .navigationBarTitleDisplayMode(.inline)
        .aggiornaCoiDati { esito = Previsione.calcola(in: context) }
    }

    private var avvio: some View {
        ContentUnavailableView {
            Label("Ancora niente da prevedere", systemImage: "calendar")
        } description: {
            Text("Con due mesi di movimenti ti dico quanto puoi ancora spendere e come finirà il mese.").foregroundStyle(Tinta.secondario)
        } actions: {
            NavigationLink("Collega una banca", value: Destinazione.banche).tastoPrincipale()
            NavigationLink("Importa un estratto conto", value: Destinazione.importa)
        }
    }
}

extension View {
    /// Esegue `azione` quando la schermata compare e ogni volta che i dati cambiano (una sincronizzazione, una correzione).
    func aggiornaCoiDati(_ azione: @escaping () -> Void) -> some View {
        task {
            azione()
            for await _ in NotificationCenter.default.notifications(named: ModelContext.didSave) { azione() }
        }
    }
}

// MARK: - La cifra e la curva del mese

private struct TestaPrevisione: View {
    let p: Previsione.Esito

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let s = p.spendibile {
                NumeroPrincipale(titolo: s >= 0 ? "Puoi ancora spendere" : "Questo mese mancano", numero: abs(s).euroTondo) {
                    if s < 0 {
                        Attenzione("Questo mese esce più di quanto entra")
                    } else if p.giorno < p.giorniMese, let alGiorno = p.alGiorno {
                        Text("\(alGiorno.euroTondo) al giorno fino a fine mese")
                    }
                    if let primo = p.primoSottoZero { Attenzione("Conti sotto zero da \(primo.data.giornoEsteso)") }
                }
            } else {
                NumeroPrincipale(titolo: "Puoi ancora spendere", numero: String(localized: "Non lo so")) {
                    Text("Questo mese non è arrivata nessuna entrata e non ne riconosco una in arrivo.")
                }
            }
            GraficoMese(curva: CurvaMese(p), mese: p.mese, esplorabile: true, altezza: 136)
        }
    }
}

/// Un problema detto a parole: l'arancione sta nel simbolo, il testo resta leggibile.
struct Attenzione: View {
    let testo: LocalizedStringKey
    init(_ testo: LocalizedStringKey) { self.testo = testo }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso).accessibilityHidden(true)
            Text(testo).foregroundStyle(Color.primary)
        }
    }
}

/// Il punto che conta su una linea: da 8 punti, staccato dalla linea con un anello del colore dello sfondo.
struct PuntoGrafico<X: Plottable, Y: Plottable>: ChartContent {
    let x: PlottableValue<X>, y: PlottableValue<Y>
    var sfondo = Color(.systemGroupedBackground)

    var body: some ChartContent {
        PointMark(x: x, y: y).symbol { Circle().fill(Color.accentColor).padding(2).background(sfondo, in: Circle()).frame(width: 13, height: 13) }
    }
}

extension View {
    /// Asse verticale con poche cifre e una griglia che non si nota.
    func assiQuieti(_ valuta: String = "EUR") -> some View {
        chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color(.separator))
                AxisValueLabel {
                    if let d = v.as(Double.self) { Text(d.formatted(.currency(code: valuta).precision(.fractionLength(0)))).font(.caption2).foregroundStyle(Tinta.secondario) }
                }
            }
        }
    }
}

// MARK: - Da dove viene

private struct SommaPrevisione: View {
    let p: Previsione.Esito

    var body: some View {
        let fine = p.mese.inizioMeseSuccessivo
        Section {
            riga("Entrate arrivate", p.entrate, .movimenti(FiltroMovimenti(titolo: String(localized: "Entrate di \(p.mese.meseInFrase)"), da: p.mese, a: fine, tipo: .entrata)))
            if p.entrateAttese > 0 { riga("Entrate in arrivo", p.entrateAttese, attesa(.entrata)) }
            riga("Già speso", -p.speso, .spese(.mese(p.mese)))
            if p.stimaNonVista > 0 {
                // di solito è la carta che aspetta l'estratto; può essere anche una banca che non risponde da giorni
                if p.nonVisti.allSatisfy({ $0.conto.ebAccountUid == nil }) { riga("Speso con la carta", -p.stimaNonVista, .importa, nota: "stima, manca l'estratto") }
                else { riga("Speso ma non ancora visto", -p.stimaNonVista, .banche, nota: "stima, conti non aggiornati") }
            }
            if p.fisseAttese > 0 { riga("Pagamenti fissi in arrivo", -p.fisseAttese, attesa(.spesa)) }
            if p.investito + p.investimentiAttesi > 0 {
                riga("Investimenti", -p.investito - p.investimentiAttesi,
                     p.investito > 0 ? .movimenti(FiltroMovimenti(titolo: String(localized: "Investimenti di \(p.mese.meseInFrase)"), da: p.mese, a: fine, tipo: .investimento)) : attesa(.investimento),
                     nota: p.investito > 0 && p.investimentiAttesi > 0 ? "\(p.investimentiAttesi.euroTondo) devono ancora partire" : nil)
            }
            if p.perObiettivi >= 1 { riga("Da parte per gli obiettivi", -p.perObiettivi, .obiettivi) }
            if let s = p.spendibile { LabeledContent(s >= 0 ? "Puoi ancora spendere" : "Questo mese mancano") { cifra(abs(s)) }.fontWeight(.semibold) }
        } header: { Text("Da dove viene") }

        if p.giorno < p.giorniMese {
            Section {
                riga("Di solito da qui a fine mese", -p.variabile, .budget, nota: "tra \(max(0, p.variabile - p.margine).euroTondo) e \((p.variabile + p.margine).euroTondo)")
                if let s = p.spendibile { LabeledContent(s >= p.variabile ? "Ti resterebbero" : "Ti mancherebbero") { cifra(abs(s - p.variabile)) }.fontWeight(.semibold) }
            } header: { Text("Se spendi come al solito") } footer: {
                Text(p.mesiUsati > 1
                    ? "Stima sui tuoi ultimi \(p.mesiUsati) mesi: due volte su tre il mese finisce dentro il margine. Le spese eccezionali non si prevedono."
                    : "Stima su pochi dati: diventa affidabile con due mesi di movimenti.").foregroundStyle(Tinta.secondario)
            }
        }
    }

    /// Un pagamento solo si apre da sé, più d'uno nel loro elenco.
    private func attesa(_ tipo: TipoMovimento) -> Destinazione {
        let suoi = p.attesi.filter { $0.ricorrenza.tipo == tipo }
        return suoi.count == 1 ? .ricorrenza(suoi[0].ricorrenza.persistentModelID) : (suoi.isEmpty ? .investimenti : .ricorrenti)
    }

    private func cifra(_ v: Double) -> some View { Text(v.euroTondo).monospacedDigit().foregroundStyle(.primary) }

    private func riga(_ nome: LocalizedStringKey, _ importo: Double, _ d: Destinazione, nota: LocalizedStringKey? = nil) -> some View {
        NavigationLink(value: d) {
            LabeledContent { cifra(importo) } label: {
                Text(nome)
                if let nota { Text(nota).foregroundStyle(Tinta.secondario) }
            }
        }
    }
}

private struct NonAggiornati: View {
    let p: Previsione.Esito

    var body: some View {
        Section {
            ForEach(p.nonVisti, id: \.conto.persistentModelID) { n in
                NavigationLink(value: n.conto.ebAccountUid == nil ? Destinazione.importa : .banche) {
                    LabeledContent {
                        if n.stima > 0 { Text("circa \(n.stima.euroTondo)").monospacedDigit() }
                    } label: {
                        Text(n.conto.nome)
                        Text("dati fino a \(n.al.giornoCorto)").foregroundStyle(Tinta.secondario)
                    }
                }
            }
        } header: { Text("Conti non aggiornati") } footer: {
            Text("È quanto spendi lì di solito in questi giorni: l'ho già tolto. Quando arrivano i dati lo sostituiscono i movimenti veri.").foregroundStyle(Tinta.secondario)
        }
    }
}

// MARK: - Saldo giorno per giorno

private struct SaldoPrevisto: View {
    let p: Previsione.Esito
    @State private var toccato: Date?
    @State private var tutti = false

    /// Qualcosa che entra o esce dai conti in un giorno preciso.
    private struct Evento: Identifiable {
        let id: String, data: Date, nome: String, importo: Double, destinazione: Destinazione
        var nota: String? = nil
        var circa = false
    }

    private var eventi: [Evento] {
        let attesi = p.inArrivo.map { a in
            Evento(id: a.id, data: a.data, nome: a.ricorrenza.nome, importo: a.importo, destinazione: .ricorrenza(a.ricorrenza.persistentModelID), nota: a.nota, circa: a.ricorrenza.importoVariabile)
        }
        let piani = p.piani.map { Evento(id: $0.piano.nome, data: $0.data, nome: $0.piano.nome, importo: -$0.piano.importoMensile, destinazione: .investimenti) }
        let carte = p.addebiti.map { a in
            Evento(id: "carta-\(a.carta.nome)-\(a.data)", data: a.data, nome: String(localized: "Addebito \(a.carta.nome)"), importo: -a.importo,
                   destinazione: .movimenti(FiltroMovimenti(titolo: a.carta.nome, da: a.data.aggiungendo(mesi: -1).inizioMese, a: a.data, tipo: .spesa, conto: a.carta.persistentModelID)),
                   nota: String(localized: "spese già contate"), circa: true)
        }
        return (attesi + piani + carte).sorted { ($0.data, $0.nome) < ($1.data, $1.nome) }
    }

    var body: some View {
        if !p.saldi.isEmpty {
            Section { grafico.padding(.vertical, 6) } header: { Text("Saldo dei conti") }
        }
        let eventi = eventi, mostrati = tutti || eventi.count <= 8 ? eventi : Array(eventi.prefix(6))
        if !eventi.isEmpty {
            Section {
                ForEach(Array(mostrati.enumerated()), id: \.element.id) { i, e in
                    NavigationLink(value: e.destinazione) {
                        RigaGiorno(data: e.data, stessoGiorno: i > 0 && mostrati[i - 1].data == e.data, nome: e.nome, nota: e.nota, importo: e.importo, circa: e.circa, resto: saldo(il: e.data)?.importo)
                    }
                }
                if mostrati.count < eventi.count { Button("Mostra altri \(eventi.count - mostrati.count)") { tutti = true } }
            } header: { Text("Giorno per giorno") } footer: {
                if !p.saldi.isEmpty { Text("Sotto ogni importo c'è il saldo previsto la sera, spesa di tutti i giorni compresa. I contanti e i conti da cui non spendi mai non contano.").foregroundStyle(Tinta.secondario) }
            }
        }
        if let c = p.senzaSaldo {
            Section { NavigationLink("Scrivi il saldo di \(c.nome): da lì ti dico quanto avrai ogni sera", value: Destinazione.conti) }
        }
    }

    private func saldo(il giorno: Date) -> Previsione.Saldo? {
        p.saldi.isEmpty ? nil : p.saldi[min(max(Abbinamento.giorni(da: p.saldi[0].data, a: giorno), 1), p.saldi.count - 1)]
    }

    private var grafico: some View {
        let scelto = toccato.flatMap(saldo), fine = p.saldoPrevisto ?? p.saldi.last!, letto = scelto ?? fine, minimo = p.minimo ?? fine
        // lo zero si mostra se è vicino: con un saldo alto schiaccerebbe la linea e non si vedrebbe nulla
        let massimo = p.saldi.map { $0.importo + $0.margine }.max()!, aria = (massimo - minimo.importo) * 0.1
        let basso = minimo.importo - minimo.margine > massimo * 0.4 ? minimo.importo - minimo.margine - aria : min(0, minimo.importo - minimo.margine - aria)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(scelto.map { "La sera di \($0.data.giornoEsteso)" } ?? "A fine mese").font(.caption).foregroundStyle(Tinta.secondario)
                Text("circa \(letto.importo.euroTondo)").font(.title2.weight(.semibold))
                if letto.margine >= 1 { Text("\(letto.margine.euroTondo) in più o in meno").font(.subheadline).foregroundStyle(Tinta.secondario) }
            }
            Chart {
                ForEach(p.saldi) { s in
                    AreaMark(x: .value("Giorno", s.data), yStart: .value("Minimo", s.importo - s.margine), yEnd: .value("Massimo", s.importo + s.margine)).foregroundStyle(Color.accentColor.opacity(0.12))
                    LineMark(x: .value("Giorno", s.data), y: .value("Saldo", s.importo)).foregroundStyle(Color.accentColor)
                }
                if minimo.importo < 0 { RuleMark(y: .value("Zero", 0)).foregroundStyle(Tinta.secondario).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4])) }
                if let scelto { RuleMark(x: .value("Giorno", scelto.data)).foregroundStyle(Color(.systemGray3)).lineStyle(StrokeStyle(lineWidth: 1)) }
                PuntoGrafico(x: .value("Giorno", (scelto ?? minimo).data), y: .value("Saldo", (scelto ?? minimo).importo), sfondo: Color(.secondarySystemGroupedBackground))
            }
            .chartXScale(domain: p.saldi[0].data...p.saldi.last!.data)
            .chartYScale(domain: basso...max(massimo + aria, basso + 1))
            .chartXAxis {
                // qui l'etichetta parte dal suo giorno: centrata, la prima data uscirebbe a sinistra
                AxisMarks(values: stride(from: 0, to: p.saldi.count, by: max(p.saldi.count / 3, 1)).map { p.saldi[$0].data }) { AxisValueLabel(format: Date.stile.day().month(.abbreviated)).foregroundStyle(Tinta.secondario) }
            }
            .assiQuieti()
            .chartXSelection(value: $toccato)
            .frame(height: 140)
            .accessibilityHidden(true)   // i numeri che contano sono scritti sopra e sotto
            Group {
                if let primo = p.primoSottoZero {
                    Attenzione("Sotto zero da \(primo.data.giornoEsteso): nel punto più basso mancano \((-minimo.importo).euroTondo)")
                } else {
                    Text("Nel punto più basso, \(minimo.data.giornoEsteso), circa \(minimo.importo.euroTondo)").foregroundStyle(Tinta.secondario)
                }
            }
            .font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }
}
