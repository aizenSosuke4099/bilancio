import SwiftUI
import SwiftData
import Charts

// "Quanto mi è aumentata la vita?": la risposta in alto (tu, l'Italia, da cosa dipende), poi scontrini, rincari e negozi più convenienti.

struct InflazioneView: View {
    enum Parte { case voci, rincari, convenienze }
    /// nil = la pagina; altrimenti solo quell'elenco, completo.
    var parte: Parte?
    @Environment(\.modelContext) private var context
    @Query private var categorie: [Categoria]
    /// Calcolato fuori dal body, e la lettura del database fuori dal thread principale. nil = non ancora.
    @State var r: RiepilogoInflazione?
    @State private var scarico = false

    var body: some View {
        List {
            if let r {
                switch parte {
                case nil:
                    RispostaInflazione(r: r, scarico: scarico)
                    if r.personale != nil { voci(r) }
                    scontrini(r)
                    if !r.rincari.isEmpty { rincari(r.rincari) }
                    if !r.convenienze.isEmpty { convenienze(r.convenienze) }
                    ComeSiCalcola()
                case .voci: voci(r)
                case .rincari: rincari(r.rincari)
                case .convenienze: convenienze(r.convenienze)
                }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 0, for: .scrollContent)
        .overlay { if r == nil { ProgressView() } }
        .navigationTitle(titolo)
        .navigationBarTitleDisplayMode(.inline)
        // rifatto a ogni ritorno sulla pagina: nel frattempo si può essere corretto un prodotto
        .task {
            r = await CalcoloInflazione.riepilogo(in: context)
            let prima = ISTAT.ultimoMese()
            scarico = true
            await ISTAT.aggiornaSeServe()
            scarico = false
            if ISTAT.ultimoMese() != prima { r = await CalcoloInflazione.riepilogo(in: context) }
        }
    }

    private var titolo: LocalizedStringKey {
        switch parte {
        case nil: "Inflazione"
        case .voci: "Da cosa dipende"
        case .rincari: "Rincari"
        case .convenienze: "Dove costa meno"
        }
    }

    private func categoria(_ id: PersistentIdentifier?) -> Categoria? { categorie.first { $0.persistentModelID == id } }

    /// I primi di un elenco nella pagina, tutti nell'elenco completo.
    private func primi<T>(_ n: Int, di tutti: [T]) -> [T] { parte == nil ? Array(tutti.prefix(n)) : tutti }

    @ViewBuilder private func tutti(_ nome: LocalizedStringKey, _ parte: Parte, _ quanti: Int, oltre n: Int) -> some View {
        if self.parte == nil, quanti > n { Apri { InflazioneView(parte: parte, r: r) } label: { LabeledContent(nome, value: quanti.formatted()) } }
    }

    // MARK: Da cosa dipende

    @ViewBuilder private func voci(_ r: RiepilogoInflazione) -> some View {
        Section {
            ForEach(primi(4, di: r.voci)) { v in
                Apri { VoceInflazioneView(voce: v, r: r) } label: {
                    RigaInflazione(categoria: categoria(v.categoria), nome: v.nome,
                                   dettaglio: String(localized: "Prezzi \(v.variazione.segno), \(v.quota.parte) della spesa"), valore: r.euroAlMese(v.contributo).euroConSegno,
                                   nota: abs(v.contributo) < 0.0005 ? nil : String(localized: "\(v.contributo.punti) punti"),
                                   barra: v.contributo < 0.0005 ? nil : v.contributo / r.voci[0].contributo)
                }
            }
            tutti("Tutte le voci", .voci, r.voci.count, oltre: 4)
        } header: { IntestazioneInflazione(titolo: parte == nil ? "Da cosa dipende" : "In tutto \((r.personale ?? 0).segno)", valore: "al mese") } footer: {
            if parte != nil { Text("Gli euro sono quanto spendi in più al mese per le stesse cose. I punti dicono quanta parte di \((r.personale ?? 0).segno) viene da ogni voce.").foregroundStyle(Tinta.secondario) }
        }
        if parte != nil, !r.fuori.isEmpty {
            Section {
                ForEach(r.fuori) { v in
                    NavigationLink(value: Destinazione.spese(v.ambito)) { RigaInflazione(categoria: categoria(v.categoria), nome: v.nome, valore: v.spesa.euroTondo) }
                }
            } header: { Text("Fuori dal calcolo") } footer: {
                Text("Tasse, mutuo e donazioni non hanno un prezzo al consumo, e di una spesa non riconosciuta non si sa cosa sia. Tocca per vederle.").foregroundStyle(Tinta.secondario)
            }
        }
    }

    // MARK: Scontrini

    @ViewBuilder private func scontrini(_ r: RiepilogoInflazione) -> some View {
        let ricomprati = r.storie.filter { !$0.variazioni(da: .distantPast, a: .distantFuture).isEmpty }.count
        Section {
            if let c = r.scontrini {
                Apri { CarrelloView(r: r) } label: {
                    RigaInflazione(simbolo: "cart", nome: String(localized: "Il tuo carrello"), dettaglio: c.descrizione, valore: c.tu.segno,
                                   nota: c.istat.map { String(localized: "Italia \($0.segno)") })
                }
            } else {
                Text(r.storie.isEmpty
                     ? "Scansiona gli scontrini della spesa: quando ricompri un prodotto nello stesso negozio, qui vedi se è aumentato e dove costa meno."
                     : "Per confrontare il tuo carrello servono \(CalcoloInflazione.prodottiMinimi) prodotti ricomprati nello stesso negozio in due mesi diversi. Finora: \(ricomprati).")
                    .font(.subheadline).foregroundStyle(Tinta.secondario)
            }
            if r.scontrini == nil, !r.storie.isEmpty {
                Apri { CarrelloView(r: r) } label: { LabeledContent("Tutti i prodotti", value: r.storie.count.formatted()) }
            }
        } header: { Text("Dai tuoi scontrini") }
    }

    // MARK: Rincari

    private func rincari(_ elenco: [CalcoloInflazione.Rincaro]) -> some View {
        Section {
            ForEach(primi(3, di: elenco)) { x in
                let riga = RigaInflazione(categoria: categoria(x.categoria), nome: x.nome, dettaglio: x.descrizione, valore: x.euroAnno.euroConSegno, nota: x.variazione.segno)
                switch x.tipo {
                case .pagamento, .bolletta: NavigationLink(value: Destinazione.ricorrenza(x.oggetto)) { riga }
                case .prodotto, .confezione: collegamentoProdotto(x.oggetto) { riga }
                }
            }
            tutti("Tutti i rincari", .rincari, elenco.count, oltre: 3)
        } header: { IntestazioneInflazione(titolo: parte == nil ? "Rincari" : "In tutto", valore: "\(elenco.reduce(0) { $0 + $1.euroAnno }.euroConSegno) l'anno") } footer: {
            if parte != nil {
                Text("Un prodotto è rincarato se gli ultimi due prezzi superano di oltre il 5% quello solito nello stesso negozio. Gli euro all'anno dipendono da quanto lo compri. Le bollette si confrontano con gli stessi mesi di un anno prima: può essere cambiato il prezzo o il consumo.").foregroundStyle(Tinta.secondario)
            }
        }
    }

    // MARK: Dove costa meno

    private func convenienze(_ elenco: [CalcoloInflazione.Convenienza]) -> some View {
        Section {
            ForEach(primi(3, di: elenco)) { x in
                collegamentoProdotto(x.id) {
                    RigaInflazione(categoria: categoria(x.categoria), nome: x.nome,
                                   dettaglio: "\(x.negozio) \(x.prezzo.euro)\(x.unita.alUnita), \(x.altro) \(x.prezzoAltro.euro)\(x.unita.alUnita)", valore: (-x.euroAnno).euroConSegno)
                }
            }
            tutti("Tutti i prodotti", .convenienze, elenco.count, oltre: 3)
        } header: { IntestazioneInflazione(titolo: parte == nil ? "Dove costa meno" : "In tutto", valore: "fino a \(elenco.reduce(0) { $0 + $1.euroAnno }.euroTondo) l'anno") } footer: {
            if parte != nil {
                Text("Prodotti comprati negli ultimi 6 mesi almeno due volte in più negozi, con oltre il 5% di differenza. Il risparmio è quello di un anno comprandoli sempre dove costano meno.").foregroundStyle(Tinta.secondario)
            }
        }
    }

    @ViewBuilder private func collegamentoProdotto(_ id: PersistentIdentifier, @ViewBuilder _ riga: () -> some View) -> some View {
        if let s = r?.storie.first(where: { $0.id == id }) { Apri { DettaglioProdottoInflazione(storia: s) } label: { riga() } } else { riga() }
    }
}

// MARK: - La risposta

/// Il numero, cosa vuol dire in euro, e come ci si è arrivati mese per mese.
private struct RispostaInflazione: View {
    let r: RiepilogoInflazione
    /// I prezzi ISTAT si stanno scaricando.
    let scarico: Bool

    var body: some View {
        TestaElenco {
            VStack(alignment: .leading, spacing: 0) {
                let avviso = ISTAT.avvisi().first?.testo
                if let v = r.personale ?? r.istat, let mese = r.mese {
                    if let avviso {
                        Label { Text(avviso) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso) }.font(.subheadline).padding(.bottom, 8)
                    }
                    Text(r.personale == nil ? "Inflazione in Italia, \(mese.meseAnno)" : "La tua inflazione, \(mese.meseAnno)").font(.subheadline).foregroundStyle(Tinta.secondario)
                    Cifra(v.segno)
                    Text(frase).font(.subheadline)
                    GraficoInflazione(punti: r.curva.map { .init(mese: $0.mese, tu: $0.tu, italia: $0.italia) }).padding(.top, 12)
                } else if scarico {
                    ProgressView("Scarico i prezzi ISTAT…").frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    ContentUnavailableView("Mancano i prezzi ISTAT", systemImage: avviso == nil ? "wifi.slash" : "exclamationmark.triangle",
                                           description: Text(avviso ?? String(localized: "Si scaricano da soli appena c'è internet.")).foregroundStyle(Tinta.secondario))
                }
            }
        }
        if r.personale == nil, r.giorni == 0 {
            Section {
                NavigationLink(value: Destinazione.banche) { Label("Collega una banca", systemImage: "link") }
                NavigationLink(value: Destinazione.importa) { Label("Importa un estratto conto", systemImage: "square.and.arrow.down") }
            }
        }
    }

    private var frase: String {
        guard let tu = r.personale, let italia = r.istat else {
            return r.giorni == 0 ? String(localized: "Per calcolare la tua mi servono le tue spese.")
                : String(localized: "Per calcolare la tua servono \(CalcoloInflazione.giorniMinimi) giorni di spese. Finora: \(r.giorni).")
        }
        let confronto = abs(tu - italia) < 0.003 ? String(localized: "Come la media in Italia.") : (tu > italia ? String(localized: "Più della media in Italia.") : String(localized: "Meno della media in Italia."))
        let euro = r.euroAlMese(tu)
        let costo = abs(euro) < 1 ? String(localized: "Per le stesse cose spendi come un anno prima.")
            : euro > 0 ? String(localized: "Per le stesse cose spendi circa \(euro.euroTondo) in più al mese.") : String(localized: "Per le stesse cose spendi circa \((-euro).euroTondo) in meno al mese.")
        let stima = r.giorni < 330 ? String(localized: "È una stima su \(r.giorni) giorni di spese.") : nil
        return [confronto, costo, stima].compactMap { $0 }.joined(separator: " ")
    }
}

/// Due linee che partono insieme un anno prima e arrivano ai due numeri: tu e l'Italia (o una voce e l'Italia).
struct GraficoInflazione: View {
    struct Punto: Identifiable {
        let mese: Date
        let tu: Double?
        let italia: Double
        var id: Date { mese }
    }
    let punti: [Punto]
    var nome = String(localized: "Tu")
    var confronto = String(localized: "Italia")
    /// false se il nome è già il titolo della pagina: in fondo alla linea resta il numero.
    var conNome = true
    @Environment(\.dynamicTypeSize) private var carattere
    @State private var scelta: Date?
    @ScaledMetric(relativeTo: .caption) private var etichette = 58
    private let altezza = 150.0

    var body: some View {
        let valori: [Double] = punti.map(\.italia) + punti.compactMap(\.tu)
        let minimo = min(valori.min() ?? 0, 0), massimo = max(valori.max() ?? 0, 0.01), ampiezza = massimo - minimo
        let scelto = scelta.flatMap { d in punti.min { abs($0.mese.timeIntervalSince(d)) < abs($1.mese.timeIntervalSince(d)) } }
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(punti) { p in
                    LineMark(x: .value("Mese", p.mese), y: .value("Prezzi", p.italia), series: .value("Serie", "Italia")).foregroundStyle(Tinta.secondario)
                    if let tu = p.tu { LineMark(x: .value("Mese", p.mese), y: .value("Prezzi", tu), series: .value("Serie", "Tu")).foregroundStyle(Color.accentColor) }
                }
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if let ultimo = punti.last {
                    // le due etichette non si devono toccare quando i numeri sono vicini
                    let distanza = ultimo.tu.map { ($0 - ultimo.italia) / ampiezza * altezza * 0.75 } ?? 100
                    let spinta = max(0, 32 - abs(distanza)) / 2 * (distanza < 0 ? -1 : 1)
                    PointMark(x: .value("Mese", ultimo.mese), y: .value("Prezzi", ultimo.italia)).foregroundStyle(Tinta.secondario).symbolSize(30)
                        .annotation(position: .trailing, spacing: 6, overflowResolution: .init(x: .disabled, y: .disabled)) { etichetta(confronto, ultimo.italia).offset(y: spinta) }
                    if let tu = ultimo.tu {
                        PointMark(x: .value("Mese", ultimo.mese), y: .value("Prezzi", tu)).foregroundStyle(Color.accentColor).symbolSize(30)
                            .annotation(position: .trailing, spacing: 6, overflowResolution: .init(x: .disabled, y: .disabled)) { etichetta(conNome ? nome : nil, tu).offset(y: -spinta) }
                    }
                }
                if let scelto { RuleMark(x: .value("Mese", scelto.mese)).foregroundStyle(Color(.systemGray)).lineStyle(StrokeStyle(lineWidth: 1)) }
            }
            .chartYScale(domain: (minimo - ampiezza * 0.05)...(massimo + ampiezza * 0.1))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color(.separator))
                    AxisValueLabel { if let x = v.as(Double.self) { Text(x.formatted(.percent.precision(.fractionLength(0)))).font(.caption2).foregroundStyle(Tinta.secondario) } }
                }
            }
            .chartXAxis {
                AxisMarks(values: punti.enumerated().filter { $0.offset % (carattere >= .xxLarge ? 12 : 4) == 0 }.map(\.element.mese)) { v in
                    // la prima e l'ultima etichetta stanno dentro il grafico, altrimenti vengono tolte
                    let prima = v.index == 0, ultima = v.index == v.count - 1
                    AxisValueLabel(anchor: prima ? .topLeading : (ultima ? .topTrailing : .top)) {
                        if let d = v.as(Date.self) { Text(prima || ultima ? d.formatted(Date.stile.month(.abbreviated).year(.twoDigits)) : d.meseBreve).font(.caption2).foregroundStyle(Tinta.secondario) }
                    }
                }
            }
            .chartXSelection(value: $scelta)
            .padding(.trailing, etichette)   // lo spazio dei nomi in fondo alle linee
            .frame(height: altezza)
            .accessibilityElement()
            .accessibilityLabel("Andamento dei prezzi in un anno")
            .accessibilityValue(punti.map(descrizione).joined(separator: "; "))

            if let scelto { Text(descrizione(scelto)).font(.footnote).foregroundStyle(Tinta.secondario).monospacedDigit() }
        }
    }

    private func etichetta(_ nome: String?, _ valore: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let nome { Text(nome).font(.caption2).foregroundStyle(Tinta.secondario).fixedSize() }
            Text(valore.segno).font(.caption.weight(.semibold)).monospacedDigit().fixedSize()
        }
        .frame(width: etichette, alignment: .leading)
    }

    private func descrizione(_ p: Punto) -> String {
        "\(p.mese.meseAnno): " + (p.tu.map { "\(nome) \($0.segno), " } ?? "") + "\(confronto) \(p.italia.segno)"
    }
}

// MARK: - Una voce

/// Perché una voce pesa: quanto ci spendi, quanto è cambiato il suo prezzo, e i prezzi che paghi tu se si conoscono.
struct VoceInflazioneView: View {
    let voce: CalcoloInflazione.Voce
    let r: RiepilogoInflazione
    @Query private var ricorrenze: [Ricorrenza]

    var body: some View {
        let pagamenti = voce.pagamenti.compactMap { id in ricorrenze.first { $0.persistentModelID == id } }
        List {
            TestaElenco {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Prezzi in un anno").font(.subheadline).foregroundStyle(Tinta.secondario)
                    Cifra(voce.variazione.segno)
                    Text("\(r.periodo) ci hai speso \(voce.spesa.euroTondo) (\(voce.quota.parte) del totale).").font(.subheadline)
                    Text(costo).font(.subheadline)
                    if let mese = r.mese {
                        GraficoInflazione(punti: zip(voce.livelli, r.livelliISTAT).enumerated().map { k, l in .init(mese: mese.aggiungendo(mesi: k - 12), tu: l.0 - 1, italia: l.1 - 1) },
                                          nome: voce.nome, confronto: String(localized: "In media"), conNome: false).padding(.top, 12)
                    }
                }
            }
            if !pagamenti.isEmpty {
                Section {
                    ForEach(pagamenti) { p in NavigationLink(value: Destinazione.ricorrenza(p.persistentModelID)) { rigaPagamento(p) } }
                } header: { Text("Il prezzo che paghi tu") } footer: {
                    Text("Di un pagamento fisso conosco il prezzo, quindi uso quello. Per i mesi prima del primo pagamento che ho visto uso l'aumento medio in Italia.").foregroundStyle(Tinta.secondario)
                }
            }
            if !voce.prodotti.isEmpty {
                Section {
                    ForEach(voce.prodotti.prefix(6)) { s in
                        Apri { DettaglioProdottoInflazione(storia: s) } label: {
                            let cambi = s.variazioni(da: Date().aggiungendo(mesi: -12), a: .distantFuture)
                            RigaInflazione(nome: s.nome, dettaglio: s.validi.last.map { "\($0.negozio), \($0.data.meseAnno)" }, valore: s.validi.last.map { s.mostra($0.prezzo) } ?? "",
                                           nota: cambi.isEmpty ? nil : CalcoloInflazione.media(cambi).segno)
                        }
                    }
                } header: { Text("Il prezzo che paghi tu") } footer: {
                    Text("Di ciò che ricompri nello stesso posto conosco il prezzo, quindi uso quello. Per il resto uso l'aumento medio in Italia.").foregroundStyle(Tinta.secondario)
                }
            }
            Section {
                NavigationLink(value: Destinazione.spese(voce.ambito)) { LabeledContent("Le tue spese", value: voce.spesa.euroTondo) }
            } footer: {
                if !voce.codice.isEmpty, let mese = r.mese { Text("Prezzi al consumo ISTAT, voce \(voce.codice), \(mese.meseAnno).").foregroundStyle(Tinta.secondario) }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle(voce.nome)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var costo: String {
        let euro = r.euroAlMese(voce.contributo), punti = voce.contributo.punti, tutti = (r.personale ?? 0).punti
        if euro >= 1 { return String(localized: "Ti costa circa \(euro.euroTondo) in più al mese: \(punti) dei tuoi \(tutti) punti di inflazione.") }
        if euro <= -1 { return String(localized: "Ti costa circa \((-euro).euroTondo) in meno al mese: \(punti) punti sui tuoi \(tutti) di inflazione.") }
        return String(localized: "Cambia meno di 1 € al mese.")
    }

    private func rigaPagamento(_ p: Ricorrenza) -> some View {
        let pagati = p.movimenti.filter { $0.importo < 0 }.sorted { $0.data < $1.data }
        let prima = -(pagati.first?.importo ?? 0), dopo = -(pagati.last?.importo ?? 0), dal = pagati.first?.data ?? Date()
        return RigaInflazione(nome: p.nome, dettaglio: abs(dopo - prima) < 0.01 ? String(localized: "Uguale da \(dal.meseAnno)") : String(localized: "Prima \(prima.euro) (\(dal.meseAnno))"),
                              valore: dopo.euro)
    }
}

// MARK: - Spiegazione

private struct ComeSiCalcola: View {
    var body: some View {
        Section {
            DisclosureGroup("Come si calcola") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("**La tua inflazione** è quanto spendi in ogni voce per quanto sono cambiati i suoi prezzi in un anno secondo l'ISTAT. Per affitto, abbonamenti e altri pagamenti fissi uso il prezzo che paghi tu. È una stima: il tuo negozio può aumentare più o meno della media.")
                    Text("**Il carrello** confronta ogni prodotto con sé stesso, nello stesso negozio, tra il primo e l'ultimo mese in cui l'hai comprato. L'ISTAT è misurato sugli stessi mesi. Se cambi negozio o compri in offerta il numero non si muove.")
                    Text("**Restano fuori** i prodotti al banco senza il peso sullo scontrino, i prezzi letti male e gli acquisti in un'altra valuta.")
                }
                .font(.subheadline).foregroundStyle(Tinta.secondario)
            }
        }
    }
}

// MARK: - Pezzi in comune

/// Una riga: di cosa si parla, perché, e il numero. Con i caratteri grandi il numero va sotto.
struct RigaInflazione: View {
    var categoria: Categoria?
    /// Al posto dell'icona della categoria.
    var simbolo: String?
    let nome: String
    var dettaglio: String?
    let valore: String
    var nota: String?
    /// Lunghezza della barra, da 0 a 1.
    var barra: Double?
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        Group {
            if carattere >= .xxLarge {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) { icona; Text(nome).fixedSize(horizontal: false, vertical: true) }
                    spiegazione
                    HStack(alignment: .firstTextBaseline, spacing: 12) { numero }
                }
            } else {
                HStack(spacing: 12) {
                    icona
                    VStack(alignment: .leading, spacing: 4) { Text(nome).lineLimit(2); spiegazione }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 4) { numero }.layoutPriority(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([nome, dettaglio?.replacingOccurrences(of: "→", with: String(localized: "a", comment: "da un prezzo a un altro, letto da VoiceOver")), valore, nota].compactMap { $0 }.joined(separator: ", "))
    }

    @ViewBuilder private var icona: some View {
        if let simbolo {
            Image(systemName: simbolo).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).frame(width: 32, height: 32).background(Color.accentColor, in: Circle())
        } else if let categoria { IconaCategoria(categoria: categoria, dimensione: 32) }
    }

    @ViewBuilder private var spiegazione: some View {
        if let barra {
            GeometryReader { g in Capsule().fill(Color.accentColor).frame(width: max(4, g.size.width * min(max(barra, 0), 1))) }.frame(height: 5)
        }
        if let dettaglio { Text(dettaglio).font(.footnote).foregroundStyle(Tinta.secondario) }
    }

    @ViewBuilder private var numero: some View {
        Text(valore).fontWeight(.semibold).monospacedDigit()
        if let nota { Text(nota).font(.footnote).foregroundStyle(Tinta.secondario).monospacedDigit() }
    }
}

/// Titolo di una sezione con il suo totale a destra.
struct IntestazioneInflazione: View {
    let titolo: LocalizedStringKey
    let valore: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(titolo)
            Spacer()
            Text(valore).font(.subheadline).fontWeight(.regular).monospacedDigit()
        }
    }
}

extension Double {
    /// 0,037 → "+3,7%"; ciò che si arrotonda a zero non ha segno.
    var segno: String {
        let x = (self * 1000).rounded() / 1000
        return x == 0 ? 0.0.percento : x.percentoConSegno
    }
    /// 0,0242 → "2,4": punti di inflazione.
    var punti: String { (((self * 1000).rounded() + 0) / 10).formatted(.number.precision(.fractionLength(1))) }
    /// Parte di un totale: "8%", "<1%".
    var parte: String { self < 0.005 ? "<" + 0.01.formatted(.percent.precision(.fractionLength(0))) : formatted(.percent.precision(.fractionLength(0))) }
    /// "+24 €"
    var euroConSegno: String { (rounded() > 0 ? "+" : "") + euroTondo }
}

extension String {
    /// Unità dopo un prezzo: "kg" → "/kg", "" → "".
    var alUnita: String { isEmpty ? "" : "/" + self }
}

extension RiepilogoInflazione {
    /// Il periodo delle spese, all'inizio di una frase.
    var periodo: String { giorni < 330 ? String(localized: "In \(giorni) giorni") : String(localized: "In un anno") }
}

extension CalcoloInflazione.Voce {
    /// Le spese di questa voce negli ultimi 12 mesi.
    var ambito: AmbitoSpese {
        let domani = calendario.startOfDay(for: Date()).aggiungendo(giorni: 1)
        return AmbitoSpese(da: domani.aggiungendo(mesi: -12), a: domani, categoria: categoria, sottocategoria: sottocategoria)
    }
}

extension CalcoloInflazione.Carrello {
    var descrizione: String { String(localized: "\(variazioni.count) prodotti, tra \(dal.meseInFrase) e \(al.meseInFrase)") }
}

extension CalcoloInflazione.Rincaro {
    var descrizione: String {
        switch tipo {
        case .pagamento: String(localized: "Da \(dal.meseBreve), \(prima.euro) → \(dopo.euro)")
        case .bolletta: String(localized: "Ultimi mesi \(dopo.euroTondo), un anno prima \(prima.euroTondo)")
        case .prodotto: "\(negozio ?? ""), \(prima.euro) → \(dopo.euro)\(unita.alUnita)"
        case .confezione: "\(negozio ?? ""), \(StoriaPrezzi.quantita(prima, unita)) → \(StoriaPrezzi.quantita(dopo, unita))"
        }
    }
}
