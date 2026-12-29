import SwiftUI
import SwiftData
import Charts

/// Un pagamento fisso: quanto costa, quando torna, com'è cambiato il prezzo e i movimenti che ne fanno parte.
struct DettaglioRicorrenzaView: View {
    let ricorrenza: Ricorrenza

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    /// Dal più recente.
    @State private var pagamenti: [Movimento] = []
    @State private var variazioni: [Ricorrenti.Rincaro] = []
    @State private var tutti = false
    @State private var modifica = false
    @State private var chiediElimina = false
    @State private var toccato: Int?

    private var r: Ricorrenza { ricorrenza }
    private var valuta: String { r.conto?.valuta ?? "EUR" }
    private func importo(_ m: Movimento) -> Double { abs(Abbinamento.nelConto(m)) }

    var body: some View {
        // eliminata mentre la schermata si chiude: i suoi dati non ci sono più
        if r.isDeleted || r.modelContext == nil { Color.clear } else { contenuto }
    }

    private var contenuto: some View {
        List {
            TestaElenco {
                VStack(alignment: .leading, spacing: 18) {
                    NumeroPrincipale(titolo: "\(r.quando)", numero: r.importoScritto) { Text(prossimo) }
                    if pagamenti.count > 1 { grafico }
                }
            }

            if r.attiva, Ricorrenti.prossimaData(r) < calendario.startOfDay(for: Date()) { manca }
            if !variazioni.isEmpty { cambi }
            costo
            if !pagamenti.isEmpty { elenco }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle(r.nome)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("Azioni", systemImage: "ellipsis") {
                Button("Modifica", systemImage: "pencil") { modifica = true }
                Button(r.attiva ? "Metti in pausa" : "Riattiva", systemImage: r.attiva ? "pause" : "play") { r.cambiaPausa(in: context) }
                Button("Elimina", systemImage: "trash", role: .destructive) { chiediElimina = true }
            }
        }
        .sheet(isPresented: $modifica) { NavigationStack { EditorRicorrenza(ricorrenza: r) } }
        .confirmationDialog("Eliminare \(r.nome) dai pagamenti fissi?", isPresented: $chiediElimina, titleVisibility: .visible) {
            Button("Elimina", role: .destructive) {
                dismiss()
                Ricorrenti.elimina(r, in: context)
            }
        } message: {
            Text("I movimenti restano. Non conterà più nella previsione e non te lo riproporrò.")
        }
        .aggiornaCoiDati {
            guard !r.isDeleted, r.modelContext != nil else { return }
            pagamenti = r.movimenti.sorted { $0.data > $1.data }
            variazioni = Ricorrenti.variazioni(r)
        }
    }

    private var manca: some View {
        Section {
            Button("Questo mese no", systemImage: "calendar.badge.minus") { Ricorrenti.salta(r, in: context) }
            Button("È finito", systemImage: "stop.circle") { r.cambiaPausa(in: context) }
        } footer: { Text("Un mese può saltare: aspetto il prossimo. Se non arriva per due mesi di fila lo considero finito, e se riparte lo riattivo da solo.").foregroundStyle(Tinta.secondario) }
    }

    // MARK: Importo e andamento

    private var prossimo: String {
        guard r.attiva else { return String(localized: "In pausa: non conta nella previsione") }
        let data = Ricorrenti.prossimaData(r), giorni = Abbinamento.giorni(da: Date(), a: data)
        if giorni < 0 { return String(localized: "Era atteso \(data.giornoEsteso), non è ancora arrivato") }
        if giorni < 2 { return giorni == 0 ? String(localized: "Atteso oggi") : String(localized: "Atteso domani") }
        return String(localized: "Il prossimo: \(data.giornoEsteso), tra \(giorni) giorni")
    }

    /// Una colonna per pagamento, dal più vecchio. Toccandola se ne legge l'importo.
    private var grafico: some View {
        let mostrati = Array(pagamenti.prefix(24).reversed()), ultimo = mostrati.count - 1
        let scelto = toccato.map { min(max($0, 0), ultimo) }, letto = mostrati[scelto ?? ultimo]
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { legenda(letto) }
                VStack(alignment: .leading, spacing: 3) { legenda(letto) }
            }
            .font(.subheadline)
            Chart {
                ForEach(mostrati.indices, id: \.self) { i in
                    BarMark(x: .value("Pagamento", i), y: .value("Importo", importo(mostrati[i])), width: .fixed(min(14, 190 / Double(mostrati.count))))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .foregroundStyle(Color.accentColor.opacity(scelto == nil || scelto == i ? 1 : 0.35))
                }
                if r.importoVariabile { RuleMark(y: .value("Media", abs(r.importo))).foregroundStyle(Tinta.secondario).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4])) }
            }
            .chartXScale(domain: -0.6...Double(ultimo) + 0.6)
            .chartXAxis {
                // un mese ogni tanti, contando dall'ultimo
                AxisMarks(preset: .aligned, values: mostrati.indices.filter { (ultimo - $0) % (mostrati.count / 5 + 1) == 0 }) { v in
                    AxisValueLabel { Text(mostrati[v.as(Int.self) ?? 0].data.meseBreve).font(.caption2).foregroundStyle(Tinta.secondario) }
                }
            }
            .assiQuieti(valuta)
            .chartXSelection(value: $toccato)
            .frame(height: 130)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ultimi \(mostrati.count) pagamenti: da \(mostrati.map(importo).min()!.valuta(valuta)) a \(mostrati.map(importo).max()!.valuta(valuta)), l'ultimo di \(importo(mostrati[ultimo]).valuta(valuta)).")
    }

    @ViewBuilder private func legenda(_ m: Movimento) -> some View {
        Text("\(m.data.formatted(Date.stile.day().month(.abbreviated).year())): \(importo(m).valuta(valuta))")
        if r.importoVariabile {
            HStack(spacing: 6) {
                HStack(spacing: 3) { ForEach(0..<2, id: \.self) { _ in Rectangle().fill(Tinta.secondario).frame(width: 6, height: 1.5) } }
                Text("media \(abs(r.importo).valuta(valuta))").foregroundStyle(Tinta.secondario)
            }
        }
    }

    // MARK: Elenchi

    private var cambi: some View {
        Section("Cambi di prezzo") {
            ForEach(variazioni, id: \.dal) { v in
                let sale = v.aumentoAnnuo > 0, riga = HStack(spacing: 12) {
                    Image(systemName: sale ? "arrow.up.right" : "arrow.down.right").foregroundStyle(sale == (r.importo < 0) ? Tinta.avviso : Tinta.entrate).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Da \(v.prima.euro) a \(v.dopo.euro)")
                        Text(sale ? "\(v.aumentoAnnuo.euroTondo) in più l'anno, da \(v.dal.meseAnno)" : "\((-v.aumentoAnnuo).euroTondo) in meno l'anno, da \(v.dal.meseAnno)")
                            .font(.subheadline).foregroundStyle(Tinta.secondario)
                    }
                }
                if let m = pagamenti.first(where: { $0.data == v.dal }) { NavigationLink(value: Destinazione.movimento(m.persistentModelID)) { riga } } else { riga }
            }
        }
    }

    private var costo: some View {
        let ultimoAnno = pagamenti.filter { $0.data > Date().aggiungendo(mesi: -12) }
        return Section {
            LabeledContent("In un anno") { Text(r.importoVariabile ? String(localized: "circa \(r.importoAnnuo.euroTondo)") : r.importoAnnuo.euroTondo).foregroundStyle(.primary) }
            if ultimoAnno.count > 1 {
                LabeledContent(r.importo > 0 ? "Ricevuti negli ultimi 12 mesi" : "Pagati negli ultimi 12 mesi") { Text(abs(ultimoAnno.reduce(0) { $0 + $1.importo }).euroTondo).foregroundStyle(.primary) }
            }
            if let c = r.conto {
                NavigationLink(value: Destinazione.conti) { LabeledContent("Conto", value: c.nome) }
            }
            if r.tipo == .spesa, let titolo = pagamenti.first?.titolo {
                NavigationLink("Le spese degli ultimi 12 mesi", value: Destinazione.spese(AmbitoSpese(da: Date().inizioMese.aggiungendo(mesi: -11), a: Date().inizioMeseSuccessivo, esercente: titolo)))
            }
        } footer: {
            if r.automatica { Text("Trovato nei movimenti: importo, giorno e frequenza si aggiornano da soli.").foregroundStyle(Tinta.secondario) }
        }
    }

    private var elenco: some View {
        Section("Pagamenti") {
            ForEach(tutti ? pagamenti : Array(pagamenti.prefix(6))) { m in
                NavigationLink(value: Destinazione.movimento(m.persistentModelID)) {
                    LabeledContent(m.data.formatted(Date.stile.day().month(.wide).year())) { Text(importo(m).valuta(valuta)).monospacedDigit().foregroundStyle(.primary) }
                }
            }
            if !tutti, pagamenti.count > 6 { Button("Mostra tutti i \(pagamenti.count) pagamenti") { tutti = true } }
        }
    }
}
