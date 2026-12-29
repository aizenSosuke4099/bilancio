import SwiftUI
import SwiftData
import Charts

/// Un obiettivo: la strada fatta, quella che manca e da dove viene il numero.
struct DettaglioObiettivoView: View {
    let obiettivo: Obiettivo

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var progresso: Obiettivi.Progresso?
    @State private var modifica = false

    private var eliminato: Bool { obiettivo.isDeleted || obiettivo.modelContext == nil }

    var body: some View {
        Group { if eliminato { Color.clear } else { contenuto } }
            .sheet(isPresented: $modifica, onDismiss: { if eliminato { dismiss() } }) { NavigationStack { EditorObiettivo(obiettivo: obiettivo) } }
    }

    private var contenuto: some View {
        List {
            if let p = progresso {
                Testata(numero: p.accantonato.euroTondo, testo: p.raggiunto ? String(localized: "su \(p.importo.euroTondo).") : String(localized: "su \(p.importo.euroTondo): mancano \(p.mancano.euroTondo)."))
                Section {
                    if !p.storia.isEmpty { GraficoObiettivo(progresso: p, scadenza: obiettivo.scadenza).padding(.vertical, 6) }
                    StatoObiettivo(progresso: p, scadenza: obiettivo.scadenza)
                }
                Section {
                    // quanto è entrato ogni mese: la differenza con la fine del mese prima
                    ForEach(Array(p.storia.enumerated().reversed().prefix(12)), id: \.element.mese) { i, x in
                        let prima = i > 0 ? p.storia[i - 1].accantonato : p.partenza
                        NavigationLink(value: Destinazione.movimenti(FiltroMovimenti(titolo: x.mese.meseAnno, da: x.mese, a: x.mese.inizioMeseSuccessivo, conto: obiettivo.conto?.persistentModelID))) {
                            LabeledContent(x.mese.meseAnno) { Text((x.accantonato >= prima ? "+" : "") + (x.accantonato - prima).euroTondo).monospacedDigit() }
                        }
                    }
                } header: {
                    if !p.storia.isEmpty { Text("Mese per mese") }
                } footer: { Text(spiegazione(p)).foregroundStyle(Tinta.secondario) }
            }
        }
        .listSectionSpacing(20)
        .navigationTitle(obiettivo.nome)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Modifica") { modifica = true } }
        .task(id: modifica) { progresso = Obiettivi.progressi(in: context).first { $0.obiettivo === obiettivo }?.progresso }
    }

    private func spiegazione(_ p: Obiettivi.Progresso) -> String {
        if let c = obiettivo.conto { return String(localized: "Conta il saldo di \(c.nome). Se più obiettivi usano lo stesso conto se lo dividono, a partire da quello più in alto.") }
        let regola = String(localized: "Ogni mese ci va ciò che resta sui conti: entrate meno spese, investimenti e soldi spostati sui conti dedicati. Contano i mesi conclusi di cui ci sono tutti i dati")
        return regola + (p.storia.last.map { String(localized: ", per ora fino a \($0.mese.meseAnno).") } ?? String(localized: ": il primo arriva a fine mese."))
    }
}

/// Accantonato a fine mese, e tratteggiato dove si arriva continuando così.
private struct GraficoObiettivo: View {
    let progresso: Obiettivi.Progresso
    let scadenza: Date?
    @State private var scelto: Date?
    @Environment(\.dynamicTypeSize) private var carattere

    private struct Punto: Identifiable {
        let id: Date
        let valore: Double
    }

    var body: some View {
        // ogni valore è quello di fine mese: si disegna lì, partendo da ciò che c'era all'inizio
        let punti = [Punto(id: progresso.storia[0].mese, valore: progresso.partenza)] + progresso.storia.map { Punto(id: $0.mese.inizioMeseSuccessivo, valore: $0.accantonato) }
        let ultimo = punti.last!, limite = Date().inizioMese.aggiungendo(mesi: 36)
        let arrivo = progresso.arrivo.map { min($0.inizioMeseSuccessivo, limite) }
        let mostrato = scelto.flatMap { s in punti.min { abs($0.id.timeIntervalSince(s)) < abs($1.id.timeIntervalSince(s)) } } ?? ultimo
        let entro = scadenza.flatMap { $0 < limite ? $0 : nil }
        Chart {
            RuleMark(y: .value("Obiettivo", progresso.importo))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(Tinta.secondario)
                .annotation(position: .top, alignment: .leading) { Text("Obiettivo").font(.caption).foregroundStyle(Tinta.secondario) }
            if let entro {
                RuleMark(x: .value("Entro", entro)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(Tinta.secondario)
                    .annotation(position: .leading, alignment: .bottom, spacing: 4) { Text("entro \(entro.meseBreve)").font(.caption).foregroundStyle(Tinta.secondario) }
            }
            if let arrivo {
                let mesi = Double(calendario.dateComponents([.month], from: ultimo.id, to: arrivo).month ?? 0)
                ForEach([ultimo, Punto(id: arrivo, valore: min(progresso.importo, ultimo.valore + max(0, progresso.ritmo ?? 0) * mesi))]) { p in
                    LineMark(x: .value("Mese", p.id), y: .value("Euro", p.valore), series: .value("Serie", "previsione"))
                        .foregroundStyle(Color.accentColor.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 5]))
                }
            }
            ForEach(punti) { p in
                LineMark(x: .value("Mese", p.id), y: .value("Euro", p.valore), series: .value("Serie", "accantonato"))
                    .foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            // sotto a destra non passa nessuna linea: sale tutto. In fondo al grafico invece finirebbe sull'asse
            PointMark(x: .value("Mese", mostrato.id), y: .value("Euro", mostrato.valore)).foregroundStyle(Color.accentColor).symbolSize(60)
                .annotation(position: mostrato.valore > progresso.importo * 0.15 ? .bottomTrailing : .topLeading, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                    Text("\(mostrato.id.aggiungendo(giorni: -1).meseBreve) \(mostrato.valore.euroTondo)").font(.caption.weight(.semibold)).monospacedDigit()
                        .padding(.horizontal, 3).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 3))   // sopra la griglia
                }
        }
        .chartYScale(domain: 0...(max(progresso.importo, punti.map(\.valore).max() ?? 0) * 1.2))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: carattere.isAccessibilitySize ? 2 : 4)) { _ in AxisValueLabel(format: Date.stile.month(.abbreviated).year(.twoDigits)).foregroundStyle(Tinta.secondario) } }
        .chartYAxis {
            AxisMarks(values: [0, progresso.importo / 2, progresso.importo]) { v in
                AxisGridLine()
                AxisValueLabel { if let e = v.as(Double.self) { Text(e.euroTondo).font(.caption2).foregroundStyle(Tinta.secondario) } }
            }
        }
        .chartXSelection(value: $scelto)
        .frame(height: 210)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Andamento dell'obiettivo")
        .accessibilityValue(progresso.storia.map { "\($0.mese.meseAnno) \($0.accantonato.euroTondo)" }.joined(separator: ", "))
    }
}
