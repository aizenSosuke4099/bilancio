import SwiftUI
import SwiftData

/// Pagamenti ed entrate che tornano. Li trova l'app nei movimenti: qui si vede cosa arriva e quanto costa, a mano si aggiunge solo ciò che
/// si paga in contanti.
struct RicorrentiView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Ricorrenza> { !$0.ignorata }, sort: \Ricorrenza.nome) private var ricorrenze: [Ricorrenza]
    @State private var attesi: [Ricorrenti.Atteso] = []
    @State private var rincari: [PersistentIdentifier: Ricorrenti.Rincaro] = [:]
    @State private var aggiungi = false
    @State private var daEliminare: Ricorrenza?
    /// Gli elenchi dei prossimi pagamenti aperti per intero.
    @State private var aperti: Set<Bool> = []

    private var attive: [Ricorrenza] { ricorrenze.filter(\.attiva) }

    var body: some View {
        List {
            if !ricorrenze.isEmpty {
                testa
                inArrivo
                gruppo("Abbonamenti", attive.filter { $0.tipo == .spesa && DatiIniziali.è($0.categoria, "Abbonamenti") })
                gruppo("Casa e bollette", attive.filter { $0.tipo == .spesa && DatiIniziali.è($0.categoria, "Casa e bollette") })
                gruppo("Altri pagamenti", attive.filter { r in r.tipo == .spesa && !["Abbonamenti", "Casa e bollette"].contains { DatiIniziali.è(r.categoria, $0) } })
                gruppo("Investimenti", attive.filter { $0.tipo == .investimento })
                gruppo("Entrate", attive.filter { $0.tipo == .entrata })
                gruppo("In pausa", ricorrenze.filter { !$0.attiva && !($0.automatica && $0.movimenti.isEmpty) })
            }
        }
        .overlay { if ricorrenze.isEmpty { avvio.sfondoPagina() } }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle("Pagamenti fissi")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Aggiungi un pagamento in contanti", systemImage: "plus") { aggiungi = true } }
        .sheet(isPresented: $aggiungi) { NavigationStack { EditorRicorrenza(ricorrenza: nil) } }
        .confirmationDialog("Eliminare \(daEliminare?.nome ?? "") dai pagamenti fissi?", isPresented: Binding(get: { daEliminare != nil }, set: { if !$0 { daEliminare = nil } }), titleVisibility: .visible) {
            Button("Elimina", role: .destructive) { if let r = daEliminare { daEliminare = nil; Ricorrenti.elimina(r, in: context) } }
        } message: { Text("I movimenti restano. Non conterà più nella previsione e non te lo riproporrò.") }
        .aggiornaCoiDati {
            attesi = Ricorrenti.attesi(fino: calendario.startOfDay(for: Date()).aggiungendo(giorni: 31), in: context)
            rincari = Dictionary(Ricorrenti.rincari(in: context).map { ($0.ricorrenza.persistentModelID, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    private var avvio: some View {
        ContentUnavailableView {
            Label("Nessun pagamento fisso", systemImage: "repeat")
        } description: {
            Text("Abbonamenti, bollette e stipendio li trovo da solo nei movimenti. Quelli in contanti li aggiungi tu.").foregroundStyle(Tinta.secondario)
        } actions: {
            NavigationLink("Collega una banca", value: Destinazione.banche).tastoPrincipale()
            Button("Aggiungi un pagamento in contanti") { aggiungi = true }
        }
    }

    private func alMese(_ r: [Ricorrenza]) -> Double { r.reduce(0) { $0 + $1.importoAnnuo } / 12 }

    private var testa: some View {
        let spese = alMese(attive.filter { $0.tipo == .spesa }), entrate = alMese(attive.filter { $0.tipo == .entrata })
        return TestaElenco {
            NumeroPrincipale(titolo: "Ogni mese escono", numero: spese.euroTondo) {
                Text(entrate > 0 ? "\((spese * 12).euroTondo) all'anno. Ne entrano \(entrate.euroTondo) al mese." : "\((spese * 12).euroTondo) all'anno")
            }
        }
    }

    /// Prima ciò che cade entro fine mese: la sua somma è la stessa della Previsione.
    @ViewBuilder private var inArrivo: some View {
        let fine = Date().inizioMeseSuccessivo
        giorni("Entro il \(fine.aggiungendo(giorni: -1).giornoMese)", attesi.filter { $0.data < fine }, questoMese: true)
        giorni("Poi, entro 30 giorni", attesi.filter { $0.data >= fine }, questoMese: false)
    }

    @ViewBuilder private func giorni(_ titolo: LocalizedStringKey, _ lista: [Ricorrenti.Atteso], questoMese: Bool) -> some View {
        let mostrati = aperti.contains(questoMese) || lista.count <= 6 ? lista : Array(lista.prefix(4))
        if !lista.isEmpty {
            Section {
                ForEach(Array(mostrati.enumerated()), id: \.element.id) { i, a in
                    NavigationLink(value: Destinazione.ricorrenza(a.ricorrenza.persistentModelID)) {
                        RigaGiorno(data: a.data, stessoGiorno: i > 0 && mostrati[i - 1].data == a.data, nome: a.ricorrenza.nome, nota: a.nota, importo: a.importo, circa: a.ricorrenza.importoVariabile)
                    }
                }
                if mostrati.count < lista.count { Button("Mostra altri \(lista.count - mostrati.count)") { aperti.insert(questoMese) } }
            } header: { titoloSezione(titolo, "escono \((-lista.reduce(0) { $0 + min($1.importo, 0) }).euroTondo)") }
        }
    }

    private func titoloSezione(_ titolo: LocalizedStringKey, _ totale: LocalizedStringKey?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(titolo)
            Spacer()
            if let totale { Text(totale).font(.subheadline.weight(.regular)).monospacedDigit() }
        }
    }

    @ViewBuilder private func gruppo(_ titolo: LocalizedStringKey, _ lista: [Ricorrenza]) -> some View {
        if !lista.isEmpty {
            Section {
                ForEach(lista.sorted { $0.importoAnnuo > $1.importoAnnuo }) { r in
                    NavigationLink(value: Destinazione.ricorrenza(r.persistentModelID)) { RigaRicorrenza(ricorrenza: r, rincaro: rincari[r.persistentModelID]) }
                        .swipeActions {
                            Button("Elimina", systemImage: "trash") { daEliminare = r }.tint(.red)
                            Button(r.attiva ? "Pausa" : "Riattiva", systemImage: r.attiva ? "pause" : "play") { r.cambiaPausa(in: context) }.tint(.indigo)
                        }
                }
            } header: { titoloSezione(titolo, lista[0].attiva ? "\(alMese(lista).euroTondo) al mese" : nil) }
        }
    }
}

extension Ricorrenza {
    /// Riattivata dopo una pausa, le volte saltate non tornano tutte insieme: si riparte dalla prossima.
    func cambiaPausa(in context: ModelContext) {
        attiva.toggle()
        if attiva, var u = ultimaGenerazione?.inizioMese {
            let passo = max(ogniMesi, 1)
            while Ricorrenti.data(giorno, delMese: u.aggiungendo(mesi: passo)) < calendario.startOfDay(for: Date()) { u = u.aggiungendo(mesi: passo) }
            ultimaGenerazione = u
        }
        try? context.save()
    }

    /// "Ogni mese, il giorno 12"
    var quando: String {
        if ogniMesi == 12 { return String(localized: "Ogni anno, \(Ricorrenti.prossimaData(self).formatted(Date.stile.day().month(.wide)))") }
        return giorno == 31 ? String(localized: "\(etichettaFrequenza(ogniMesi)), l'ultimo giorno") : String(localized: "\(etichettaFrequenza(ogniMesi)), il giorno \(giorno)")
    }
    /// L'importo nella valuta del conto; tondo, se cambia ogni volta.
    var importoScritto: String {
        let codice = conto?.valuta ?? "EUR"
        return importoVariabile ? String(localized: "circa \(abs(importo).formatted(.currency(code: codice).precision(.fractionLength(0))))") : abs(importo).valuta(codice)
    }
}

func etichettaFrequenza(_ ogniMesi: Int) -> String {
    switch ogniMesi {
    case 1: String(localized: "Ogni mese")
    case 12: String(localized: "Ogni anno")
    default: String(localized: "Ogni \(ogniMesi) mesi")
    }
}

// MARK: - Righe

private struct RigaRicorrenza: View {
    let ricorrenza: Ricorrenza
    let rincaro: Ricorrenti.Rincaro?
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        let r = ricorrenza, schema = carattere.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        schema {
            IconaRicorrenza(ricorrenza: r)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.nome).lineLimit(2)
                if let rincaro {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right").foregroundStyle(Tinta.avviso).accessibilityHidden(true)
                        Text("\(rincaro.aumentoAnnuo.euroTondo) in più all'anno")
                    }
                    .font(.caption.weight(.medium))
                } else {
                    Text(r.attiva ? r.quando : r.ultimaGenerazione.map { String(localized: "ultimo pagamento: \($0.meseAnno)") } ?? r.quando).font(.caption).foregroundStyle(Tinta.secondario)
                }
            }
            if !carattere.isAccessibilitySize { Spacer(minLength: 8) }
            VStack(alignment: carattere.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                Text(r.importoScritto).monospacedDigit()
                Text("\(r.importoAnnuo.euroTondo) l'anno").font(.caption).foregroundStyle(Tinta.secondario).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Icona della categoria; gli investimenti non ne hanno una.
private struct IconaRicorrenza: View {
    let ricorrenza: Ricorrenza

    var body: some View {
        if ricorrenza.categoria == nil, ricorrenza.tipo == .investimento {
            Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 30, height: 30).background(Tinta.investito, in: Circle())
        } else { IconaCategoria(categoria: ricorrenza.categoria) }
    }
}

/// Un pagamento nel suo giorno. Sotto l'importo, se c'è, il saldo previsto quella sera.
struct RigaGiorno: View {
    let data: Date
    /// La data è già scritta nella riga sopra.
    var stessoGiorno = false
    let nome: String
    var nota: String? = nil
    let importo: Double
    var circa = false
    var resto: Double? = nil
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        let grande = carattere.isAccessibilitySize, schema = grande ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        schema {
            if grande { Text(data.giornoMese).font(.subheadline).foregroundStyle(Tinta.secondario) } else {
                VStack(spacing: -1) {
                    Text(data.formatted(Date.stile.day())).font(.body.weight(.semibold)).monospacedDigit()
                    Text(data.meseBreve).font(.caption2).foregroundStyle(Tinta.secondario)
                }
                .frame(width: 30)
                .opacity(stessoGiorno ? 0 : 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(nome).lineLimit(2)
                if let nota { Text(nota).font(.caption).foregroundStyle(Tinta.secondario) }
            }
            if !grande { Spacer(minLength: 8) }
            VStack(alignment: grande ? .leading : .trailing, spacing: 2) {
                // come nei movimenti: le uscite senza segno, ciò che entra col più davanti
                let segno = importo > 0 ? "+" : ""
                Text(circa ? String(localized: "circa \(segno + abs(importo).euroTondo)") : segno + abs(importo).euro).monospacedDigit().foregroundStyle(importo > 0 ? Tinta.entrate : .primary)
                if let resto { Text("restano \(resto.euroTondo)").font(.caption).foregroundStyle(Tinta.secondario).monospacedDigit() }
            }
            .fixedSize()   // un importo non va a capo: cede il nome
        }
        // a voce la data si dice sempre, anche dove non si ripete
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([data.giornoEsteso, nome, nota, importo.euro, resto.map { String(localized: "restano \($0.euroTondo)") }].compactMap(\.self).joined(separator: ", "))
    }
}
