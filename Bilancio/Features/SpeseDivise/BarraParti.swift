import SwiftUI

/// Una spesa divisa in un colpo d'occhio: la parte propria, ciò che è già tornato (pieno) e ciò che manca (vuoto).
struct BarraParti: View {
    let mia: Double
    var arrivati = 0.0
    let mancano: Double
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        let parti: [(nome: LocalizedStringKey, importo: Double, colore: Color)] = [
            ("La tua parte", mia, Tinta.secondario.opacity(0.45)), ("Arrivati", arrivati, .accentColor), ("Da riavere", mancano, .accentColor.opacity(0.28)),
        ].filter { $0.importo > 0.005 }
        let totale = max(parti.reduce(0) { $0 + $1.importo }, 0.01)
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parti.indices, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 4).fill(parti[i].colore).frame(width: max(4, (g.size.width - 2 * Double(parti.count - 1)) * parti[i].importo / totale))
                    }
                }
            }
            .frame(height: 14)
            .accessibilityHidden(true)
            let legenda = carattere.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            legenda {
                ForEach(parti.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(parti[i].importo.euro).font(.subheadline.weight(.medium)).monospacedDigit()
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2).fill(parti[i].colore).frame(width: 9, height: 9)
                            Text(parti[i].nome).font(.caption).foregroundStyle(Tinta.secondario)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
