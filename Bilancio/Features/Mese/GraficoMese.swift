import SwiftUI
import Charts

/// La curva del mese: speso giorno per giorno, previsione fino a fine mese (a trattini, col suo margine) e mese tipico in grigio.
struct GraficoMese: View {
    let curva: CurvaMese
    /// Primo giorno del mese: serve a scrivere le date.
    let mese: Date
    /// Con assi e un giorno da scegliere scorrendo. Nella panoramica la curva resta quieta e si tocca intera.
    var esplorabile = false
    var altezza: CGFloat = 110
    @State private var giorno: Int?
    @Environment(\.dynamicTypeSize) private var carattere

    private var oggi: Int { curva.speso.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if esplorabile {
                lettura
                grafico.chartXSelection(value: $giorno)
            } else { grafico }
            legenda
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(descrizione)
        .accessibilityAdjustableAction { verso in
            guard esplorabile else { return }
            giorno = min(max((giorno ?? oggi) + (verso == .increment ? 1 : -1), 1), curva.giorni)
        }
        .accessibilityValue(giorno.map(lettura(del:)) ?? "")
    }

    // MARK: Grafico

    private struct Punto: Identifiable {
        let id: Int
        let valore: Double
    }
    /// Dal giorno zero: la curva parte da niente, così si vede quanto pesano le spese del primo giorno.
    private func punti(_ v: [Double]) -> [Punto] { v.isEmpty ? [] : [Punto(id: 0, valore: 0)] + v.enumerated().map { Punto(id: $0.offset + 1, valore: $0.element) } }

    private var grafico: some View {
        let speso = punti(curva.speso)
        let previsto = curva.previsto.isEmpty ? [] : [Punto(id: oggi, valore: curva.speso.last ?? 0)] + curva.previsto.enumerated().map { Punto(id: oggi + $0.offset + 1, valore: $0.element) }
        return Chart {
            ForEach(punti(curva.tipico)) { p in
                LineMark(x: .value("Giorno", p.id), y: .value("Spesa", p.valore), series: .value("Serie", "tipico"))
                    .foregroundStyle(Color(.systemGray)).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            ForEach(speso) { p in
                AreaMark(x: .value("Giorno", p.id), y: .value("Spesa", p.valore))
                    .foregroundStyle(.linearGradient(colors: [Color.accentColor.opacity(0.20), Color.accentColor.opacity(0.03)], startPoint: .top, endPoint: .bottom))
            }
            if esplorabile, curva.margine >= 1 {
                ForEach(previsto) { p in   // si allarga fino a fine mese
                    let m = curva.margine * Double(p.id - oggi) / Double(max(curva.giorni - oggi, 1))
                    AreaMark(x: .value("Giorno", p.id), yStart: .value("Minimo", p.valore - m), yEnd: .value("Massimo", p.valore + m), series: .value("Serie", "margine"))
                        .foregroundStyle(Color.accentColor.opacity(0.12))
                }
            }
            ForEach(previsto) { p in
                LineMark(x: .value("Giorno", p.id), y: .value("Spesa", p.valore), series: .value("Serie", "previsto"))
                    .foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round, dash: [1, 5]))
            }
            ForEach(speso) { p in
                LineMark(x: .value("Giorno", p.id), y: .value("Spesa", p.valore), series: .value("Serie", "speso"))
                    .foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            if let g = giorno {
                RuleMark(x: .value("Giorno", g)).foregroundStyle(Color(.systemGray)).lineStyle(StrokeStyle(lineWidth: 1))
                if let v = valore(g) { punto(g, v) }
            } else if !curva.previsto.isEmpty { punto(oggi, curva.speso.last ?? 0) }
        }
        .chartXScale(domain: 0...curva.giorni)
        .chartYScale(domain: .automatic(includesZero: true, reversed: false))
        .chartXAxis(.hidden)
        .chartYAxis {
            if esplorabile {
                AxisMarks(values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color(.separator))
                    AxisValueLabel { if let d = v.as(Double.self) { Text(d.euroTondo).font(.caption2).foregroundStyle(Tinta.secondario) } }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: giorno)
        .onChange(of: giorno) { _, g in if let g, !(1...curva.giorni).contains(g) { giorno = min(max(g, 1), curva.giorni) } }
        .chartOverlay { grafico in
            GeometryReader { g in
                if let area = grafico.plotFrame.map({ g[$0] }) {
                    ForEach(tacche, id: \.self) { t in
                        let èOggi = t == oggi && !curva.previsto.isEmpty
                        Text(èOggi ? String(localized: "oggi") : String(t)).font(.caption2.weight(èOggi ? .semibold : .regular)).fixedSize()
                            .foregroundStyle(èOggi ? .primary : Tinta.secondario)
                            .position(x: area.minX + min(max(area.width * Double(t) / Double(curva.giorni), 4), area.width - 7), y: area.maxY + 10)
                    }
                }
            }
        }
        .frame(height: altezza)
        .padding(.bottom, 14)
    }

    /// Punto col bordo del colore dello sfondo, così si stacca dalla linea.
    @ChartContentBuilder private func punto(_ g: Int, _ v: Double) -> some ChartContent {
        PointMark(x: .value("Giorno", g), y: .value("Spesa", v)).symbolSize(150).foregroundStyle(Color(.systemBackground))
        PointMark(x: .value("Giorno", g), y: .value("Spesa", v)).symbolSize(70).foregroundStyle(Color.accentColor)
    }

    /// Giorni scritti sotto la curva: qualcuno di riferimento e oggi, senza accavallarsi.
    private var tacche: [Int] {
        let vicino = carattere.isAccessibilitySize ? 6 : 2, fissi = carattere.isAccessibilitySize ? [1, curva.giorni] : [1, 10, 20, curva.giorni]
        guard !curva.previsto.isEmpty else { return fissi }
        return fissi.filter { abs($0 - oggi) > vicino } + [oggi]
    }

    private func valore(_ g: Int) -> Double? {
        let serie = g <= oggi ? curva.speso : curva.previsto, i = g <= oggi ? g - 1 : g - oggi - 1
        return serie.indices.contains(i) ? serie[i] : nil
    }

    // MARK: Parole

    /// "18 dic: 1.106 €, di solito 1.150 €"
    private func lettura(del g: Int) -> String {
        let data = mese.aggiungendo(giorni: g - 1).giornoMese
        let solito = curva.tipico.indices.contains(g - 1) ? curva.tipico[g - 1].euroTondo : nil
        switch (valore(g)?.euroTondo, solito) {
        case let (speso?, solito?): return String(localized: "\(data): \(speso), di solito \(solito)")
        case let (speso?, nil): return "\(data): \(speso)"
        case let (nil, solito?): return String(localized: "\(data): di solito \(solito)")
        default: return data
        }
    }

    /// Il giorno scelto scorrendo, altrimenti l'ultimo.
    private var lettura: some View {
        Text(lettura(del: giorno ?? oggi)).font(.subheadline).foregroundStyle(giorno == nil ? Tinta.secondario : .primary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }

    private var legenda: some View {
        let voci = Group {
            voce("speso", nil, Color.accentColor, tratteggio: false)
            if let p = curva.previsto.last { voce("previsti", p, Color.accentColor, tratteggio: true) }
            if let t = curva.tipico.last { voce("di solito", t, Color(.systemGray), tratteggio: false) }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { voci }
            VStack(alignment: .leading, spacing: 4) { voci }
        }
    }

    private func voce(_ nome: LocalizedStringKey, _ importo: Double?, _ colore: Color, tratteggio: Bool) -> some View {
        HStack(spacing: 5) {
            Path { p in p.move(to: CGPoint(x: 1, y: 2)); p.addLine(to: CGPoint(x: 15, y: 2)) }
                .stroke(colore, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: tratteggio ? [1, 5] : []))
                .frame(width: 16, height: 4)
            Text(nome).foregroundStyle(Tinta.secondario)
            if let importo { Text(importo.euroTondo).foregroundStyle(.primary).monospacedDigit() }
        }
        .font(.caption)
        .fixedSize()
    }

    private var descrizione: String {
        var frasi = [String(localized: "Speso \((curva.speso.last ?? 0).euroTondo).")]
        if let p = curva.previsto.last { frasi.append(String(localized: "Previsti \(p.euroTondo) a fine mese.")) }
        if let t = curva.tipico.last { frasi.append(String(localized: "Di solito in un mese \(t.euroTondo).")) }
        return frasi.joined(separator: " ")
    }
}
