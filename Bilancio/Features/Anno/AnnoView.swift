import SwiftUI
import SwiftData
import Charts

/// Un anno, solare o gli ultimi 12 mesi: mese per mese, dove sono andati i soldi, quanto vale ciò che si possiede.
struct AnnoView: View {
    let ambito: AmbitoSpese
    let oggi: Date
    /// Toccare un mese apre quel mese.
    let apriMese: (Date) -> Void

    @Environment(\.modelContext) private var context
    @State private var riepilogo: RiepilogoAnno?
    @State private var patrimonio: [CalcoliDashboard.PuntoPatrimonio] = []

    var body: some View {
        ScrollView {
            if let r = riepilogo, !r.mesi.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    testata(r)
                    altriNumeri(r)
                    if !r.categorie.isEmpty {
                        Scheda(titolo: "Categorie", destinazione: .spese(r.ambito)) { ClassificaSpese(voci: r.categorie, quante: 6) }
                        Scheda(titolo: "Dove spendi di più") { ClassificaSpese(voci: r.esercenti, conVolte: true) }
                    }
                    if patrimonio.count > 1 {
                        Scheda(titolo: "Patrimonio", destinazione: .patrimonio) { GraficoPatrimonio(punti: patrimonio) }
                    }
                    TabellaMesi(riepilogo: r, apriMese: apriMese)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .sfondoPagina()
        .overlay {
            if let r = riepilogo, r.mesi.isEmpty {
                ContentUnavailableView("Nessun movimento", systemImage: "calendar", description: Text("In questo periodo non ci sono movimenti.").foregroundStyle(Tinta.secondario)).allowsHitTesting(false)
            }
        }
        .ricalcola(quando: [ambito.da, ambito.a, calendario.startOfDay(for: oggi)]) {
            let nuovo = await RiepilogoAnno(ambito, in: context, oggi: oggi)
            guard !Task.isCancelled else { return }
            riepilogo = nuovo
            await Task.yield()
            patrimonio = nuovo.mesi.isEmpty ? [] : CalcoliDashboard.patrimonio(mesi: nuovo.mesi.map(\.ambito.da), in: context)
        }
    }

    private func testata(_ r: RiepilogoAnno) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: Destinazione.spese(r.ambito)) { TotaleSpeso(importo: r.totali.spese) }.buttonStyle(.plain)
            if let m = r.mediaSpese { Text("In media \(m.euroTondo) al mese").font(.subheadline) }
            if let c = r.confronto { RigaConfronto(confronto: c, precedente: r.precedente) }
            GraficoMesi(mesi: r.mesi, apriMese: apriMese).padding(.top, 4)
            AvvisoDatiMancanti(mancanti: r.mancanti)
        }
        .padding(.top, 4)
    }

    private func altriNumeri(_ r: RiepilogoAnno) -> some View {
        func movimenti(_ titolo: String, _ tipo: TipoMovimento?) -> Destinazione { .movimenti(FiltroMovimenti(titolo: titolo, da: r.ambito.da, a: r.ambito.a, tipo: tipo)) }
        return FilaNumeri(voci: [
            .init(titolo: "Entrate", valore: r.totali.entrate.euroTondo, destinazione: movimenti(String(localized: "Entrate"), .entrata)),
            .init(titolo: "Risparmio", valore: r.totali.risparmio.euroTondo, destinazione: movimenti(r.ambito.nomePeriodo(oggi: oggi), nil)),
            .init(titolo: "Investito", valore: r.totali.investito.euroTondo, destinazione: movimenti(String(localized: "Investito"), .investimento)),
        ])
    }
}

/// Entrate (grigie) e spese mese per mese: toccare un mese lo apre.
private struct GraficoMesi: View {
    let mesi: [RiepilogoAnno.Mese]
    let apriMese: (Date) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart(mesi) { m in
                BarMark(x: .value("Mese", m.ambito.da, unit: .month), y: .value("Importo", m.totali.entrate), width: .fixed(8))
                    .position(by: .value("Serie", "entrate"), axis: .horizontal, span: .fixed(17))
                    .foregroundStyle(Color(.systemGray2))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
                BarMark(x: .value("Mese", m.ambito.da, unit: .month), y: .value("Importo", m.totali.spese), width: .fixed(8))
                    .position(by: .value("Serie", "spese"), axis: .horizontal, span: .fixed(17))
                    // il mese in corso non è finito: più chiaro
                    .foregroundStyle(Color.accentColor.opacity(m.inCorso ? 0.5 : 1))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
            }
            // senza un limite un mese da 5.100 € porterebbe l'asse a 10.000
            .chartYScale(domain: 0...max((mesi.map { max($0.totali.entrate, $0.totali.spese) }.max() ?? 0) * 1.05, 1))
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
            .chartOverlay { grafico in
                GeometryReader { g in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { punto in
                        guard let area = grafico.plotFrame, let data: Date = grafico.value(atX: punto.x - g[area].minX) else { return }
                        if let m = mesi.first(where: { $0.ambito.da == data.inizioMese }) { apriMese(m.ambito.da) }
                    }
                }
            }
            .frame(height: 160)
            let legenda = HStack(spacing: 14) {
                VoceLegenda(nome: "entrate", colore: Color(.systemGray2))
                VoceLegenda(nome: "spese", colore: .accentColor)
            }
            let invito = Text("Tocca un mese per aprirlo").font(.caption).foregroundStyle(Tinta.secondario)
            ViewThatFits(in: .horizontal) {
                HStack { legenda; Spacer(minLength: 12); invito.fixedSize() }
                VStack(alignment: .leading, spacing: 4) { legenda; invito }
            }
        }
        // per VoiceOver gli stessi numeri sono nella tabella "Mese per mese", dove ogni riga si apre
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Entrate e spese mese per mese: \(mesi.map { "\($0.ambito.da.meseInFrase), \($0.totali.entrate.euroTondo), \($0.totali.spese.euroTondo)" }.joined(separator: "; "))")
    }
}

/// Entrate, spese e risparmio di ogni mese. Toccare una riga apre il mese.
private struct TabellaMesi: View {
    let riepilogo: RiepilogoAnno
    let apriMese: (Date) -> Void
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        Scheda(titolo: "Mese per mese") {
            VStack(alignment: .leading, spacing: 0) {
                if !carattere.isAccessibilitySize {
                    HStack(spacing: 6) {
                        Color.clear.frame(width: 52, height: 1)
                        Text("Entrate").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Spese").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Risparmio").frame(maxWidth: .infinity, alignment: .trailing)
                        Text(verbatim: "%").frame(width: 46, alignment: .trailing)
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .font(.caption).foregroundStyle(Tinta.secondario).accessibilityHidden(true)
                }
                ForEach(riepilogo.mesi.reversed()) { m in
                    Divider()
                    Button { apriMese(m.ambito.da) } label: { riga(m.ambito.da.meseBreve.capitalized(with: .current), m.totali, inCorso: m.inCorso) }.buttonStyle(.plain)
                }
                Divider()
                riga(String(localized: "Totale"), riepilogo.totali, inCorso: false).fontWeight(.semibold)
            }
            if riepilogo.mesi.contains(where: { !$0.inCorso && $0.totali.risparmio < 0 }) {
                Label("Mesi in cui hai speso più di quanto è entrato", systemImage: "arrowtriangle.down.fill").font(.caption).foregroundStyle(Tinta.spese)
            }
        }
    }

    @ViewBuilder private func riga(_ nome: String, _ t: Contabilita.Totali, inCorso: Bool) -> some View {
        // il mese in corso è a metà: finché non arriva lo stipendio il segno meno non vuol dire nulla
        let sotto = !inCorso && t.risparmio < 0
        let tasso = t.tassoSignificativo ? CalcoliDashboard.percentoTondo(t.tassoRisparmio) : "–"   // prima dello stipendio sarebbe "-6908%"
        Group {
            if carattere.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(nome).font(.headline)
                    LabeledContent("Entrate", value: t.entrate.euroTondo)
                    LabeledContent("Spese", value: t.spese.euroTondo)
                    LabeledContent("Risparmio", value: t.risparmio.euroTondo).foregroundStyle(sotto ? Tinta.spese : .primary)
                }
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 6) {
                    Text(nome).frame(width: 52, alignment: .leading)
                    Text(CalcoliDashboard.numeroTondo(t.entrate)).frame(maxWidth: .infinity, alignment: .trailing)
                    Text(CalcoliDashboard.numeroTondo(t.spese)).frame(maxWidth: .infinity, alignment: .trailing)
                    HStack(spacing: 3) {
                        if sotto { Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7)) }
                        Text(CalcoliDashboard.numeroTondo(t.risparmio))
                    }
                    .foregroundStyle(sotto ? Tinta.spese : .primary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    Text(tasso).frame(width: 46, alignment: .trailing)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .monospacedDigit()
            }
        }
        .font(.subheadline)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(nome): entrate \(t.entrate.euroTondo), spese \(t.spese.euroTondo), risparmio \(t.risparmio.euroTondo)")
    }
}
