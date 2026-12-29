import SwiftUI

/// Il 730 come va copiato: quadro, rigo, colonna, valore, e perché.
struct RigheModelloView: View {
    let stato: StatoFisco

    var body: some View {
        let p = stato.prospetto, righe = p.righe
        List {
            TestaElenco {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sono i valori da confrontare con la precompilata, o da copiare sul sito dell'Agenzia. Tocca un rigo per vedere le colonne e il perché.")
                    if p.risultato == nil, let motivo = motivo(p) { Text(motivo) }
                }
                .font(.subheadline).foregroundStyle(Tinta.secondario)
            }
            ForEach(["C", "E", "F", "W", "M", "730-3"], id: \.self) { quadro in
                let sue = righe.filter { $0.quadro == quadro }
                if !sue.isEmpty {
                    Section(Prospetto.nomeQuadro(quadro)) { ForEach(sue) { RigaRigo(stato: stato, riga: $0) } }
                }
            }
        }
        .overlay { if righe.isEmpty { ContentUnavailableView("Ancora nessun rigo", systemImage: "list.number", description: Text("Compaiono quando segni una spesa o aggiungi la CU.").foregroundStyle(Tinta.secondario)).sfondoPagina() } }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle("Rigo per rigo")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { stato.aggiorna() }
    }

    private func motivo(_ p: Prospetto) -> String? {
        if let primo = p.nonCoperto.first { return String(localized: "Manca il risultato finale: il calcolo non comprende \(primo).") }
        return switch p.statoCU {
        case .manca: String(localized: "Mancano il quadro C e il risultato: servono i numeri della CU.")
        case .daCompletare, .nonTorna: String(localized: "Manca il risultato: i numeri della CU sono da controllare.")
        case .torna: nil
        }
    }
}

private struct RigaRigo: View {
    let stato: StatoFisco
    let riga: RigaModello

    var body: some View {
        DisclosureGroup {
            if riga.campi.count > 1 || riga.campi.first?.colonna != nil {
                ForEach(Array(riga.campi.enumerated()), id: \.offset) { _, c in
                    LabeledContent {
                        Text(c.valore).font(.body.monospacedDigit().weight(.semibold)).foregroundStyle(.primary).textSelection(.enabled)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            if let n = c.colonna { Text("Colonna \(n)").font(.subheadline) }
                            Text(c.nome).font(.footnote).foregroundStyle(Tinta.secondario)
                        }
                    }
                }
            }
            Text(riga.perche).font(.subheadline).foregroundStyle(Tinta.secondario)
            origine
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(riga.rigo).font(.footnote.monospaced().weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.5)))
                    .accessibilityLabel("Rigo \(riga.rigo)")
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) { nome.lineLimit(1); Spacer(minLength: 8); cifra }
                    VStack(alignment: .leading, spacing: 2) { nome; cifra }
                }
            }
        }
    }

    private var nome: some View { Text(riga.nome) }
    @ViewBuilder private var cifra: some View { if let c = riga.cifra { Text(c).monospacedDigit().fontWeight(.semibold) } }

    @ViewBuilder private var origine: some View {
        switch riga.origine {
        case .cu: NavigationLink("Apri la CU") { VistaInterna(stato: stato, pagina: .cu) }
        case .spese(let voce): if stato.prospetto.gruppo(voce) != nil { NavigationLink("Vedi le spese") { VistaInterna(stato: stato, pagina: .gruppo(voce)) } }
        case .affitto: NavigationLink("Dati del contratto") { VistaInterna(stato: stato, pagina: .situazione) }
        case .estero: NavigationLink("Conti e investimenti all'estero") { VistaInterna(stato: stato, pagina: .estero) }
        case .calcolo: EmptyView()
        }
    }
}
