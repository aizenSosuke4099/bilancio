import SwiftUI
import SwiftData
import Charts

/// Il valore, grande, e sotto in una frase quanto si è guadagnato e su quanto versato.
struct TestataInvestimenti: View {
    let titolo: Text
    let valore: Double
    let guadagno: Double
    let versato: Double
    /// Denominatore della percentuale (0 = non si mostra).
    let investito: Double
    /// Con i centesimi (il singolo strumento) o senza (il totale).
    var preciso = false
    /// Si apre: c'è la freccia.
    var apre = false

    var body: some View {
        let importo: (Double) -> String = { preciso ? $0.euro : $0.euroTondo }
        let percentuale = investito > 0 && abs(guadagno) >= 0.5 ? " (\((guadagno / investito).percentoConSegno))" : ""
        VStack(alignment: .leading, spacing: 0) {
            titolo.font(.subheadline).foregroundStyle(Tinta.secondario).fixedSize(horizontal: false, vertical: true)
            Cifra(importo(valore))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                SegnoGuadagno(guadagno: guadagno)
                Text("\(Text(conSegno(guadagno, importo) + percentuale).fontWeight(.semibold)) \(Text("su \(importo(versato)) versati").foregroundStyle(Tinta.secondario))")
                if apre { Freccia() }
            }
            .font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(titolo): \(importo(valore)), guadagno \(importo(guadagno))\(percentuale), versati \(importo(versato))")
    }
}

/// "+812 €", "-30 €", "0 €": il più solo se dopo l'arrotondamento resta qualcosa.
func conSegno(_ x: Double, _ testo: (Double) -> String = \.euroTondo) -> String { (x > 0 && testo(x) != testo(0) ? "+" : "") + testo(x) }

/// Freccia verde in su o rossa in giù: il colore non è mai da solo. Niente se non è cambiato nulla.
struct SegnoGuadagno: View {
    let guadagno: Double

    var body: some View {
        if abs(guadagno) >= 0.5 {
            Image(systemName: guadagno > 0 ? "arrow.up.right" : "arrow.down.right").fontWeight(.bold)
                .foregroundStyle(guadagno > 0 ? Tinta.entrate : Tinta.spese).imageScale(.small)
        }
    }
}

/// Valore (linea piena) e versato (tratteggiata) a fine mese: lo spazio colorato in mezzo è il guadagno.
/// Toccando si leggono i numeri di quel mese al posto della legenda.
struct GraficoAndamento: View {
    let punti: [Portafoglio.Punto]
    @State private var scelto: Date?

    private var punto: Portafoglio.Punto? { scelto.flatMap { s in punti.min { abs($0.mese.timeIntervalSince(s)) < abs($1.mese.timeIntervalSince(s)) } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(punti) { p in
                    AreaMark(x: .value("Mese", p.mese), yStart: .value("Versato", p.versato), yEnd: .value("Valore", p.valore))
                        .foregroundStyle(Color.accentColor.opacity(0.18))
                        .accessibilityHidden(true)
                    LineMark(x: .value("Mese", p.mese), y: .value("Euro", p.versato), series: .value("Serie", "versato"))
                        .foregroundStyle(Tinta.secondario)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .accessibilityHidden(true)
                    LineMark(x: .value("Mese", p.mese), y: .value("Euro", p.valore), series: .value("Serie", "valore"))
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .accessibilityLabel(p.mese.meseAnno)
                        .accessibilityValue("Valore \(p.valore.euroTondo), versati \(p.versato.euroTondo)")
                }
                if let p = punto { RuleMark(x: .value("Mese", p.mese)).foregroundStyle(Tinta.secondario.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1)).accessibilityHidden(true) }
                if let p = punto ?? punti.last {
                    PointMark(x: .value("Mese", p.mese), y: .value("Euro", p.valore)).foregroundStyle(Color.accentColor).symbolSize(70).accessibilityHidden(true)
                }
            }
            .accessibilityLabel("Valore e versato mese per mese")
            .chartXSelection(value: $scelto)
            .chartXScale(range: .plotDimension(endPadding: 8))   // il punto di oggi non tocca i numeri dell'asse
            .chartYScale(domain: CalcoliInvestimenti.scala(punti.flatMap { [$0.valore, $0.versato] }))
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(Color(.separator).opacity(0.6))
                    AxisValueLabel { if let d = v.as(Double.self) { Text(d.euroTondo).font(.caption2).foregroundStyle(Tinta.secondario) } }
                }
            }
            .asseMesi(punti.map(\.mese))
            legenda
        }
        .sensoryFeedback(.selection, trigger: punto?.mese)
    }

    private var legenda: some View {
        HStack(spacing: 12) {
            if let p = punto {
                Text(p.mese.meseAnno).fontWeight(.semibold)
                Text("valore \(p.valore.euroTondo)")
                Text("versati \(p.versato.euroTondo)")
            } else {
                Tratto(nome: "valore", colore: .accentColor, stile: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                Tratto(nome: "versato", colore: Tinta.secondario, stile: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
        }
        .font(.caption)
        .foregroundStyle(punto == nil ? Tinta.secondario : .primary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)   // i numeri li legge il grafico, mese per mese
    }
}

/// Voce di legenda: il tratto com'è disegnato e il suo nome.
struct Tratto: View {
    let nome: LocalizedStringKey
    let colore: Color
    let stile: StrokeStyle

    var body: some View {
        HStack(spacing: 5) {
            Path { $0.move(to: CGPoint(x: 1, y: 4)); $0.addLine(to: CGPoint(x: 17, y: 4)) }.stroke(colore, style: stile).frame(width: 18, height: 8)
            Text(nome)
        }
    }
}

extension View {
    /// Date sotto un grafico di mesi: gli anni se sono tanti, "gen 27" e "lug 27" se sono pochi, altrimenti i mesi.
    func asseMesi(_ mesi: [Date]) -> some View {
        let segni: [Date] = mesi.count > 30 ? mesi.filter { $0.mese == 1 } : mesi.count > 14 ? mesi.filter { $0.mese == 1 || $0.mese == 7 }
            : mesi.enumerated().filter { $0.offset % max(1, (mesi.count + 3) / 5) == 0 }.map(\.element)
        return chartXAxis {
            AxisMarks(values: segni) { v in
                AxisValueLabel {
                    if let d = v.as(Date.self) {
                        Text(mesi.count > 30 ? String(d.anno) : mesi.count > 14 ? d.formatted(Date.stile.month(.abbreviated).year(.twoDigits)) : d.meseBreve).font(.caption2).foregroundStyle(Tinta.secondario)
                    }
                }
            }
        }
    }
}

/// Riga di una classifica: nome e valore, sotto la barra in proporzione alla più lunga.
struct RigaBarraInvestimenti: View {
    let nome: String
    var nota: String?
    var fermo = false
    let valore: Double
    let massimo: Double
    /// "+9,8%" (con la freccia) o la quota del totale "46%".
    let dettaglio: String
    var guadagno: Double?
    @Environment(\.dynamicTypeSize) private var carattere
    /// Stessa larghezza in tutte le righe, altrimenti le barre non si confronterebbero.
    @ScaledMetric(relativeTo: .subheadline) private var colonna = 84

    var body: some View {
        let grande = carattere.isAccessibilitySize
        let disposizione = grande ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        disposizione {
            VStack(alignment: .leading, spacing: 6) {
                Text(nome).font(.subheadline).lineLimit(grande ? 3 : 1)
                GeometryReader { g in
                    Capsule().fill(Color.accentColor).frame(width: max(3, g.size.width * (massimo > 0 ? max(0, valore) / massimo : 0)))
                }
                .frame(height: 6)
                if let nota {
                    HStack(spacing: 4) {
                        if fermo { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso) }
                        Text(nota)
                    }
                    .font(.caption).foregroundStyle(Tinta.secondario)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: grande ? .leading : .trailing, spacing: 1) {
                Text(valore.euroTondo).font(.subheadline.weight(.semibold)).monospacedDigit()
                HStack(spacing: 3) {
                    if let guadagno { SegnoGuadagno(guadagno: guadagno) }
                    Text(dettaglio).monospacedDigit()
                }
                .font(.caption).foregroundStyle(Tinta.secondario)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: grande ? nil : colonna, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([nome, valore.euroTondo, dettaglio, nota].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }
}

/// Riga che porta altrove: icona, testo, valore a destra.
struct RigaCollegamentoInvestimenti: View {
    let icona: String
    var tinta: Color = Tinta.secondario
    let testo: Text
    var valore: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icona).foregroundStyle(tinta).frame(width: 24).accessibilityHidden(true)
            testo.font(.subheadline).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let valore { Text(valore).font(.subheadline).monospacedDigit().foregroundStyle(Tinta.secondario) }
            Freccia()
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Nome a sinistra e numero a destra. Il numero non va mai a capo: coi caratteri molto grandi sta sotto al nome.
struct RigaNumero<Nome: View, Numero: View>: View {
    @ViewBuilder let nome: Nome
    @ViewBuilder let numero: Numero
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        if carattere.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) { nome; numero }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                nome.frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 6) { numero }.lineLimit(1).fixedSize()
            }
        }
    }
}

/// Righe una sotto l'altra in una scheda: il margine sopra e sotto serve al tocco, non all'occhio.
struct SchedaRighe<Contenuto: View>: View {
    var titolo: LocalizedStringKey?
    @ViewBuilder var contenuto: Contenuto

    var body: some View {
        Scheda(titolo: titolo) { VStack(alignment: .leading, spacing: 0) { contenuto }.padding(.vertical, titolo == nil ? -8 : -4).buttonStyle(.plain) }
    }
}

/// Campo numerico all'italiana con unità a destra (usato in tutta l'area Investimenti).
struct CampoNumeroInvestimenti: View {
    let titolo: LocalizedStringKey
    @Binding var testo: String
    var unita: String? = nil

    var body: some View {
        HStack {
            Text(titolo)
            Spacer()
            TextField("0", text: $testo)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 140)
                .accessibilityLabel(titolo)
            if let unita { Text(unita).foregroundStyle(Tinta.secondario) }
        }
    }
}
