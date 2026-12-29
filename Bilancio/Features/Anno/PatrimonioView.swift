import SwiftUI
import SwiftData
import Charts

/// Quanto vale ciò che si possiede: conti, contanti e investimenti, mese per mese.
struct PatrimonioView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scheda) private var scheda
    @State private var punti: [CalcoliDashboard.PuntoPatrimonio] = []
    @State private var valute: [Valute.Saldo] = []

    private var vuoto: Bool { !punti.isEmpty && punti.allSatisfy { $0.liquidita == 0 && $0.investimenti == 0 } }

    var body: some View {
        ScrollView {
            if let ora = punti.last, !vuoto {
                VStack(alignment: .leading, spacing: 12) {
                    GraficoPatrimonio(punti: punti, grande: true)
                    Scheda {
                        VStack(spacing: 0) {
                            NavigationLink(value: Destinazione.conti) { riga("Conti e contanti", "building.columns", ora.liquidita) }
                            Divider()
                            Button { scheda.wrappedValue = 3 } label: { riga("Investimenti", "chart.line.uptrend.xyaxis", ora.investimenti) }
                        }
                        .buttonStyle(.plain)
                    }
                    if valute.contains(where: { $0.valuta != "EUR" }) {
                        Scheda(titolo: "Per valuta") {
                            VStack(spacing: 0) {
                                ForEach(valute) { s in
                                    NavigationLink(value: Destinazione.valuta(s.valuta)) { HStack { RigaValuta(saldo: s); Freccia() }.padding(.vertical, 6).contentShape(Rectangle()) }.buttonStyle(.plain)
                                    if s.id != valute.last?.id { Divider() }
                                }
                            }
                        }
                    }
                    Text("Le carte di credito pesano in meno: è debito da pagare.").font(.caption).foregroundStyle(Tinta.secondario)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
        .sfondoPagina()
        .overlay {
            if vuoto {
                ContentUnavailableView {
                    Label("Ancora niente da sommare", systemImage: "chart.pie")
                } description: {
                    Text("Qui vedi quanto hai tra conti, contanti e investimenti, e come cambia ogni mese.").foregroundStyle(Tinta.secondario)
                } actions: {
                    NavigationLink("Collega una banca", value: Destinazione.banche).tastoPrincipale()
                    Button("Aggiungi un investimento") { scheda.wrappedValue = 3 }
                }
            }
        }
        .navigationTitle("Patrimonio")
        .navigationBarTitleDisplayMode(.inline)
        .ricalcola(quando: Date().inizioMese) {
            var primo = FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])
            primo.fetchLimit = 1
            let inizio = (try? context.fetch(primo))?.first?.data.inizioMese ?? Date().inizioMese
            let mesi = (0..<12).map { Date().inizioMese.aggiungendo(mesi: $0 - 11) }.filter { $0 >= inizio }
            punti = CalcoliDashboard.patrimonio(mesi: mesi, in: context)
            valute = Valute.saldi(in: context)
            if await Prezzi.aggiornaCambi(in: context) { valute = Valute.saldi(in: context) }
        }
    }

    private func riga(_ nome: LocalizedStringKey, _ icona: String, _ importo: Double) -> some View {
        let cosa = Label { Text(nome) } icon: { Image(systemName: icona).foregroundStyle(Color.accentColor) }, quanto = Text(importo.euroTondo).monospacedDigit().fontWeight(.semibold)
        return HStack {
            ViewThatFits(in: .horizontal) {
                HStack { cosa; Spacer(); quanto }
                VStack(alignment: .leading, spacing: 2) { cosa; quanto }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Freccia()
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Patrimonio a fine mese: sotto gli investimenti, sopra conti e contanti. Scorrendo si legge un mese.
struct GraficoPatrimonio: View {
    let punti: [CalcoliDashboard.PuntoPatrimonio]
    /// Da solo nella sua pagina; piccolo dentro una scheda.
    var grande = false
    @State private var scelto: Date?
    /// Due gradazioni dello stesso colore: insieme fanno il patrimonio.
    private static let conti = Color.accentColor.opacity(0.28), investimenti = Color.accentColor.opacity(0.62)

    private var letto: CalcoliDashboard.PuntoPatrimonio? { scelto.flatMap { s in punti.last { $0.mese <= s.inizioMese } } ?? punti.last }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = letto {
                VStack(alignment: .leading, spacing: 0) {
                    Text(p.mese == Date().inizioMese ? String(localized: "Oggi") : String(localized: "A fine \(p.mese.meseAnno)")).font(.subheadline).foregroundStyle(Tinta.secondario)
                    if grande { Cifra(p.totale.euroTondo) } else { Text(p.totale.euroTondo).font(.title3.bold()) }
                }
            }
            if punti.count > 1 {
                Chart {
                    ForEach(punti) { p in
                        AreaMark(x: .value("Mese", p.mese, unit: .month), yStart: .value("Da", 0), yEnd: .value("Investimenti", p.investimenti), series: .value("Serie", "investimenti"))
                            .foregroundStyle(Self.investimenti)
                        AreaMark(x: .value("Mese", p.mese, unit: .month), yStart: .value("Da", p.investimenti), yEnd: .value("Totale", p.totale), series: .value("Serie", "conti"))
                            .foregroundStyle(Self.conti)
                        LineMark(x: .value("Mese", p.mese, unit: .month), y: .value("Totale", p.totale), series: .value("Serie", "totale"))
                            .foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    if scelto != nil, let p = letto {
                        RuleMark(x: .value("Mese", p.mese, unit: .month)).foregroundStyle(Color(.systemGray)).lineStyle(StrokeStyle(lineWidth: 1))
                        PointMark(x: .value("Mese", p.mese, unit: .month), y: .value("Totale", p.totale)).foregroundStyle(Color.accentColor).symbolSize(70)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .month, calendar: calendario)) { _ in
                        AxisValueLabel(format: Date.stile.month(.narrow), centered: true).foregroundStyle(Tinta.secondario)
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color(.separator))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(d.euroTondo).font(.caption2).foregroundStyle(Tinta.secondario) } }
                    }
                }
                .chartXSelection(value: $scelto)
                .frame(height: grande ? 200 : 130)
                let voci = Group {
                    VoceLegenda(nome: "conti e contanti", colore: Self.conti)
                    VoceLegenda(nome: "investimenti", colore: Self.investimenti)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { voci }
                    VStack(alignment: .leading, spacing: 4) { voci }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Patrimonio mese per mese")
        .accessibilityValue(punti.map { "\($0.mese.meseAnno) \($0.totale.euroTondo)" }.joined(separator: ", "))
    }
}
