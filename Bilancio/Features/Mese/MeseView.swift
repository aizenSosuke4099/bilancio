import SwiftUI
import SwiftData

/// Un mese: quanto si è speso, com'è andata rispetto al mese prima, dove sono finiti i soldi.
struct MeseView: View {
    let mese: Date
    let oggi: Date

    @Environment(\.modelContext) private var context
    @State private var riepilogo: RiepilogoMese?
    /// Solo per il mese in corso: arriva dopo, serve a disegnare la fine della curva.
    @State private var previsione: CurvaMese?
    @State private var ultimi: [VoceMovimento] = []
    @State private var quanti = 0

    var body: some View {
        ScrollView {
            if let r = riepilogo, quanti > 0 {
                VStack(alignment: .leading, spacing: 12) {
                    testata(r)
                    altriNumeri(r)
                    if !r.categorie.isEmpty {
                        Scheda(titolo: "Categorie", destinazione: .spese(r.ambito)) { ClassificaSpese(voci: r.categorie, quante: 6) }
                        Scheda(titolo: "Dove spendi di più") { ClassificaSpese(voci: r.esercenti, conVolte: true) }
                    }
                    SchedaMovimenti(voci: ultimi, quanti: quanti, tutti: FiltroMovimenti(titolo: r.ambito.nomePeriodo(oggi: oggi), da: r.ambito.da, a: r.ambito.a))
                    collegamenti
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .sfondoPagina()
        .overlay {
            if riepilogo != nil, quanti == 0 {
                ContentUnavailableView {
                    Label("Nessun movimento", systemImage: "calendar")
                } description: {
                    Text("In questo mese non è arrivato nulla.").foregroundStyle(Tinta.secondario)
                } actions: {
                    NavigationLink("Collega una banca", value: Destinazione.banche).tastoPrincipale()
                    NavigationLink("Importa un estratto conto", value: Destinazione.importa)
                }
            }
        }
        .ricalcola(quando: [mese, calendario.startOfDay(for: oggi)]) {
            let nuovo = await RiepilogoMese(mese, in: context, oggi: oggi)
            guard !Task.isCancelled else { return }
            let movimenti = Contabilita.movimenti(mese: mese, in: context)
            ultimi = movimenti.prefix(5).map { VoceMovimento($0) }
            quanti = movimenti.count
            if riepilogo?.ambito != nuovo.ambito { previsione = nil }
            riepilogo = nuovo
            guard mese == oggi.inizioMese else { return }
            await Task.yield()
            previsione = CurvaMese(Previsione.calcola(in: context, oggi: oggi))
        }
    }

    private func testata(_ r: RiepilogoMese) -> some View {
        let inCorso = r.ambito.da == oggi.inizioMese
        return VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: Destinazione.spese(r.ambito)) { TotaleSpeso(importo: r.totali.spese) }.buttonStyle(.plain)
            if let c = r.confronto { RigaConfronto(confronto: c, precedente: r.precedente, giorni: inCorso ? oggi.giorno : nil) }
            GraficoMese(curva: previsione ?? r.curva, mese: r.ambito.da, esplorabile: true, altezza: 160).padding(.top, 4)
            AvvisoDatiMancanti(mancanti: r.mancanti)
        }
        .padding(.top, 4)
    }

    private func altriNumeri(_ r: RiepilogoMese) -> some View {
        func movimenti(_ titolo: String, _ tipo: TipoMovimento?) -> Destinazione { .movimenti(FiltroMovimenti(titolo: titolo, da: r.ambito.da, a: r.ambito.a, tipo: tipo)) }
        return FilaNumeri(voci: [
            .init(titolo: "Entrate", valore: r.totali.entrate.euroTondo, destinazione: movimenti(String(localized: "Entrate"), .entrata)),
            .init(titolo: "Risparmio", valore: r.totali.risparmio.euroTondo, destinazione: movimenti(r.ambito.nomePeriodo(oggi: oggi), nil)),
            .init(titolo: "Investito", valore: r.totali.investito.euroTondo, destinazione: movimenti(String(localized: "Investito"), .investimento)),
        ])
    }

    private var collegamenti: some View {
        NavigationLink(value: Destinazione.controlloMese(mese)) {
            HStack {
                Label("Controllo del mese", systemImage: "checklist").font(.subheadline.weight(.medium))
                Spacer()
                Freccia()
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "1.289 € spesi": il numero in testa alle pagine di spesa.
struct TotaleSpeso: View {
    let importo: Double

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Cifra(importo.euroTondo)
            Text("spesi").font(.subheadline).foregroundStyle(Tinta.secondario)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
