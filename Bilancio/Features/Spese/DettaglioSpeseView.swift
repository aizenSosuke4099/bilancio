import SwiftUI
import SwiftData
import Charts

/// Spese di una categoria, di una sottocategoria o di un esercente: lo stesso schermo, un livello più in basso a ogni tocco.
struct DettaglioSpeseView: View {
    /// Cosa si guarda; il periodo si sceglie toccando i mesi.
    @State private var ambito: AmbitoSpese
    /// Il periodo con cui si è aperta la pagina decide quali dodici mesi mostrare.
    private let iniziale: AmbitoSpese
    @State private var riepilogo: RiepilogoDettaglio?
    @State private var parte: RiepilogoDettaglio.Parte?
    @State private var movimenti: [VoceMovimento] = []
    @State private var correggi = false
    @Environment(\.modelContext) private var context

    init(ambito: AmbitoSpese) {
        iniziale = ambito
        _ambito = State(initialValue: ambito)
    }

    var body: some View {
        ScrollView {
            if let r = riepilogo, let p = parte, r.importi.contains(where: { $0 != 0 }) {
                VStack(alignment: .leading, spacing: 12) {
                    testata(r, p)
                    if let v = r.visite { visite(v, .movimenti(FiltroMovimenti(titolo: r.nome, da: r.tutti.da, a: r.tutti.a, spese: r.tutti))) }
                    if !p.sotto.isEmpty {
                        Scheda(titolo: p.livello == .categoria ? "Categorie" : "Sottocategorie") { ClassificaSpese(voci: p.sotto, quante: 6, conIcone: p.livello == .categoria) }
                    }
                    if !p.esercenti.isEmpty { Scheda(titolo: "Dove spendi di più") { ClassificaSpese(voci: p.esercenti, quante: 6, conVolte: true, conIcone: ambito.categoria == nil && !ambito.senzaCategoria) } }
                    if r.altrove >= 0.5, let e = ambito.esercente { altrove(e, r.altrove) }
                    if movimenti.isEmpty {
                        Text("Nessuna spesa in questo periodo.").font(.subheadline).foregroundStyle(Tinta.secondario).frame(maxWidth: .infinity, minHeight: 60)
                    } else {
                        SchedaMovimenti(voci: movimenti, quanti: p.movimenti.count, tutti: FiltroMovimenti(titolo: r.nome, da: p.ambito.da, a: p.ambito.a, spese: p.ambito),
                                        stessoEsercente: ambito.esercente != nil)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .sfondoPagina()
        .overlay {
            if let r = riepilogo, r.importi.allSatisfy({ $0 == 0 }) {
                ContentUnavailableView("Nessuna spesa", systemImage: r.icona ?? "chart.bar.xaxis", description: Text("In questi 12 mesi qui non hai speso nulla.").foregroundStyle(Tinta.secondario))
            }
        }
        .navigationTitle(riepilogo?.nome ?? ambito.esercente ?? "")
        .navigationSubtitle(riepilogo?.sopra ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let e = ambito.esercente, !e.isEmpty { Button("Correggi") { correggi = true } }
        }
        .sheet(isPresented: $correggi) {
            NavigationStack {
                CorreggiEsercenteView(titolo: ambito.esercente ?? "") { nuovo in
                    // con un nome o una categoria diversi la pagina vecchia resterebbe vuota
                    ambito = AmbitoSpese(da: ambito.da, a: ambito.a, esercente: nuovo)
                }
            }
        }
        .ricalcola(quando: ambito.nel(iniziale)) {
            let nuovo = await RiepilogoDettaglio(ambito.nel(iniziale), in: context)
            guard !Task.isCancelled else { return }
            riepilogo = nuovo
            scegli(ambito)
        }
    }

    /// Cambiare mese non rilegge nulla: i dodici mesi sono già in memoria.
    private func scegli(_ periodo: AmbitoSpese) {
        guard let r = riepilogo else { return }
        ambito.da = periodo.da
        ambito.a = periodo.a
        let nuova = r.parte(periodo)
        parte = nuova
        movimenti = SchedaMovimenti.voci(nuova.movimenti, in: context, quante: 8)
    }

    // MARK: Testata

    private func testata(_ r: RiepilogoDettaglio, _ p: RiepilogoDettaglio.Parte) -> some View {
        let unMese = p.ambito.mesi == 1, inCorso = p.ambito.da == Date().inizioMese
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if let icona = r.icona { IconaCategoria(icona, r.coloreHex, dimensione: 44) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(p.ambito.nomePeriodo()).font(.subheadline).foregroundStyle(Tinta.secondario)
                    TotaleSpeso(importo: p.totale)
                }
            }
            if unMese, let b = r.budget { budget(speso: p.totale, su: b) }
            if let c = p.confronto { RigaConfronto(confronto: c, precedente: p.precedente, giorni: inCorso ? Date().giorno : nil) }
            ColonneMesi(mesi: r.mesi, importi: r.importi, media: r.media, scelto: p.ambito) { scegli($0) }.padding(.top, 4)
            ViewThatFits(in: .horizontal) {
                HStack { legenda(r.media); Spacer(minLength: 12); dodiciMesi(r, unMese: unMese) }
                VStack(alignment: .leading, spacing: 0) { legenda(r.media); dodiciMesi(r, unMese: unMese) }
            }
            .padding(.vertical, -6)
            AvvisoDatiMancanti(mancanti: p.mancanti)
        }
        .padding(.top, 4)
    }

    /// "Restano 80 € del budget di 150 €": si tocca per cambiarlo.
    private func budget(speso: Double, su budget: Double) -> some View {
        let oltre = speso >= budget + 0.5
        return NavigationLink(value: Destinazione.budget) {
            RigaFatto(icona: oltre ? "exclamationmark.triangle.fill" : "checkmark.circle", colore: oltre ? Tinta.spese : Tinta.entrate,
                      testo: oltre ? String(localized: "\((speso - budget).euroTondo) oltre il budget di \(budget.euroTondo)")
                                   : String(localized: "Restano \((budget - speso).euroTondo) del budget di \(budget.euroTondo)"))
                .contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func legenda(_ media: Double?) -> some View {
        if let media, media > 0 {
            HStack(spacing: 5) {
                Path { p in p.move(to: CGPoint(x: 0, y: 2)); p.addLine(to: CGPoint(x: 18, y: 2)) }
                    .stroke(Tinta.secondario, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])).frame(width: 18, height: 4)
                Text("in media \(media.euroTondo) al mese").foregroundStyle(Tinta.secondario)
            }
            .font(.caption)
            .fixedSize()
        }
    }

    @ViewBuilder private func dodiciMesi(_ r: RiepilogoDettaglio, unMese: Bool) -> some View {
        if unMese {
            Button { withAnimation { scegli(r.tutti) } } label: { Text("Tutti i 12 mesi").font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle()) }.fixedSize()
        } else {
            Text("Tocca un mese per sceglierlo").font(.caption).foregroundStyle(Tinta.secondario).frame(minHeight: 44).fixedSize()
        }
    }

    private func visite(_ v: RiepilogoDettaglio.Visite, _ d: Destinazione) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            FilaNumeri(voci: [
                .init(titolo: "Volte", valore: String(v.numero), destinazione: d),
                .init(titolo: "Spesa media", valore: v.media.euro, destinazione: d),
                .init(titolo: "Una ogni", valore: v.ogniGiorni.map { $0 == 1 ? String(localized: "1 giorno") : String(localized: "\($0) giorni") } ?? "–", destinazione: d),
            ])
            Text("Negli ultimi 12 mesi").font(.caption).foregroundStyle(Tinta.secondario)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// La pagina guarda una categoria sola, ma dallo stesso negozio arrivano anche altre spese.
    private func altrove(_ esercente: String, _ importo: Double) -> some View {
        NavigationLink(value: Destinazione.spese(AmbitoSpese(da: ambito.da, a: ambito.a, esercente: esercente))) {
            HStack {
                Text("Altri \(importo.euroTondo) da \(esercente) in altre categorie").font(.subheadline)
                Spacer(minLength: 4)
                Freccia()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Dodici colonne, una per mese: toccarne una la sceglie. Quelle scelte sono piene, le altre più chiare; la media è la linea a tratti.
private struct ColonneMesi: View {
    let mesi: [AmbitoSpese]
    let importi: [Double]
    let media: Double?
    let scelto: AmbitoSpese
    let scegli: (AmbitoSpese) -> Void

    var body: some View {
        Chart {
            ForEach(mesi.indices, id: \.self) { i in
                BarMark(x: .value("Mese", mesi[i].da, unit: .month), y: .value("Spesa", max(importi[i], 0)), width: .ratio(0.65))
                    .foregroundStyle(Color.accentColor.opacity(mesi[i].da >= scelto.da && mesi[i].da < scelto.a ? 1 : 0.35))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
            }
            if let media, media > 0 {
                RuleMark(y: .value("Media", media)).foregroundStyle(Tinta.secondario).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
        }
        .chartYScale(domain: 0...max((importi + [media ?? 0]).max()! * 1.08, 1))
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
                    if let m = mesi.first(where: { $0.da == data.inizioMese }), m.da <= Date() { scegli(m) }
                }
            }
        }
        .frame(height: 150)
        .sensoryFeedback(.selection, trigger: scelto)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(media.map { String(localized: "Spesa mese per mese, in media \($0.euroTondo)") } ?? String(localized: "Spesa mese per mese"))
        .accessibilityValue(mesi.indices.filter { mesi[$0].da >= scelto.da && mesi[$0].da < scelto.a }.map { "\(mesi[$0].da.meseAnno) \(importi[$0].euroTondo)" }.joined(separator: ", "))
        .accessibilityHint("Scorri in su o in giù per cambiare mese")
        .accessibilityAdjustableAction { verso in
            let ora = scelto.mesi == 1 ? mesi.firstIndex { $0.da == scelto.da } ?? mesi.count - 1 : mesi.count
            let i = min(max(ora + (verso == .increment ? 1 : -1), 0), mesi.count - 1)
            scegli(mesi[i])
        }
    }
}
