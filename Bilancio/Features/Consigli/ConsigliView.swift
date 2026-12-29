import SwiftUI
import SwiftData

/// Tutti i consigli, dagli euro in gioco più alti. Un tocco apre ciò da cui viene il numero, scorrendo si nasconde.
struct ConsigliView: View {
    @Environment(\.modelContext) private var context
    @State private var tutti: [Consiglio]?
    @State private var nascosti: Set<String> = []
    /// Ci sono abbastanza mesi interi da sapere cosa è normale.
    @State private var confrontabile = false

    var body: some View {
        let attuali = (tutti ?? []).filter { !nascosti.contains($0.id) }
        let conEuro = attuali.filter { $0.euroAnno != nil }, promemoria = attuali.filter { $0.euroAnno == nil }
        List {
            if !conEuro.isEmpty {
                // la somma delle cifre che si leggono sotto
                Testata(numero: conEuro.reduce(0) { $0 + ($1.euroAnno ?? 0).rounded() }.euroTondo, testo: String(localized: "in gioco in un anno, nei consigli qui sotto."))
                Section { ForEach(conEuro) { riga($0, massimo: conEuro[0].euroAnno ?? 0) } }
            }
            if !promemoria.isEmpty {
                Section("Da tenere a mente") { ForEach(promemoria) { riga($0, massimo: 0) } }
            }
            if !nascosti.isEmpty {
                Section {
                    Button("Mostra di nuovo quelli nascosti") {
                        nascosti.forEach(Consigli.mostraDiNuovo)
                        withAnimation { nascosti = [] }
                    }
                } footer: {
                    Text(nascosti.count == 1 ? "1 consiglio nascosto: torna da solo dopo 60 giorni." : "\(nascosti.count) consigli nascosti: tornano da soli dopo 60 giorni.").foregroundStyle(Tinta.secondario)
                }
            }
        }
        .listSectionSpacing(20)
        .contentMargins(.top, 0, for: .scrollContent)
        .overlay { if tutti != nil && attuali.isEmpty && nascosti.isEmpty { vuoto.sfondoPagina() } }
        .navigationTitle("Consigli")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let c = Consigli.tutti(in: context)
            nascosti = Set(c.map(\.id).filter { Consigli.èNascosto($0) })
            if c.isEmpty { confrontabile = !CalcoliDashboard.confrontabili(prima: Date().inizioMese, Contabilita.coperture(in: context)).mesi.isEmpty }
            tutti = c
        }
    }

    private func riga(_ c: Consiglio, massimo: Double) -> some View {
        let riga = RigaConsiglio(consiglio: c, massimo: massimo)
        return Group {
            if let d = c.destinazione { NavigationLink(value: d) { riga } } else { riga }
        }
        .swipeActions {
            Button("Nascondi", systemImage: "eye.slash") {
                Consigli.nascondi(c.id)
                withAnimation { _ = nascosti.insert(c.id) }
            }
            .tint(.gray)
        }
    }

    @ViewBuilder private var vuoto: some View {
        if ((try? context.fetchCount(FetchDescriptor<Movimento>())) ?? 0) == 0 {
            ContentUnavailableView {
                Label("Ancora nessun consiglio", systemImage: "lightbulb")
            } description: {
                Text("Nascono dai tuoi movimenti: servono due o tre mesi per sapere cosa è normale per te.").foregroundStyle(Tinta.secondario)
            } actions: {
                NavigationLink("Collega una banca", value: Destinazione.banche).tastoPrincipale()
            }
        } else if !confrontabile {
            ContentUnavailableView("Ancora pochi dati", systemImage: "hourglass",
                                   description: Text("Per ora non c'è nulla da segnalare. Con tre mesi interi di movimenti saprò anche cosa è fuori dal tuo solito.").foregroundStyle(Tinta.secondario))
        } else {
            ContentUnavailableView("Niente da segnalare", systemImage: "checkmark.seal",
                                   description: Text("Abbonamenti, bollette, costi della banca e spese di tutti i giorni sono come al solito.").foregroundStyle(Tinta.secondario))
        }
    }
}

private struct RigaConsiglio: View {
    let consiglio: Consiglio
    /// La cifra più alta dell'elenco: le barre si confrontano con lei.
    let massimo: Double
    @ScaledMetric private var icona = 26.0
    @ScaledMetric private var cifra = 56.0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: consiglio.icona).foregroundStyle(Tinta.secondario).frame(width: icona).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(consiglio.testo).fontWeight(.medium)
                if let e = consiglio.euroAnno {
                    HStack(spacing: 8) {
                        GeometryReader { g in Capsule().fill(.tint).frame(width: max(6, g.size.width * (massimo > 0 ? e / massimo : 0))) }.frame(height: 6).accessibilityHidden(true)
                        Text(e.euroTondo).font(.subheadline.weight(.semibold)).monospacedDigit().frame(minWidth: cifra, alignment: .trailing)
                            .accessibilityLabel("\(e.euroTondo) in un anno")
                    }
                }
                Text(consiglio.dettaglio).font(.subheadline).foregroundStyle(Tinta.secondario)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
