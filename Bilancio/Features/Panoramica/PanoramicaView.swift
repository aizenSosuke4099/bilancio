import SwiftUI
import SwiftData

/// Prima scheda: come va il mese, in una schermata. Dall'alto: se è tutto a posto, quanto si può ancora spendere, dove vanno i soldi,
/// cosa sta per arrivare. Ogni cosa si tocca.
struct PanoramicaView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var fase
    @State private var oggi = Date()
    @State private var riepilogo: RiepilogoPanoramica?
    // per ultimi: servono più letture, e il numero del mese non li aspetta
    @State private var avvisi: [Avviso]?
    @State private var consiglio: Consiglio?
    /// Si vedono anche le cose facoltative: un problema si vede sempre.
    @State private var avvisiAperti = false
    @AppStorage("panoramica.avvioNascosto") private var avvioNascosto = false

    var body: some View {
        ScrollView {
            if let r = riepilogo {
                VStack(alignment: .leading, spacing: 8) {
                    if r.vuoto {
                        ElencoAvvio(passi: r.passi)
                    } else {
                        if problemi > 0 || (avvisiAperti && facoltativi > 0) { elenco }
                        numeroDelMese(r)
                        quattroNumeri(r)
                        if !r.categorie.isEmpty {
                            Scheda(titolo: "Dove vanno i soldi", destinazione: .spese(r.mese)) { ClassificaSpese(voci: r.categorie, quante: 4, espandibile: false) }
                        }
                        if !r.pagamenti.isEmpty { inArrivo(r.pagamenti) }
                        SchedaConsigli(consigli: consiglio.map { [$0] } ?? [])
                        let mancano = r.passi.filter { !$0.fatto }
                        if !avvioNascosto, !mancano.isEmpty { ElencoAvvio(passi: mancano) { avvioNascosto = true } }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
        .sfondoPagina()
        .safeAreaBar(edge: .top) { testata }
        .navigationTitle("Panoramica")
        .toolbar(.hidden, for: .navigationBar)
        .refreshable {
            await Sincronizzazione.sincronizzaOra(in: context)
            Contabilita.aggiornaSnapshot(in: context)
            try? context.save()
        }
        .ricalcola(quando: calendario.startOfDay(for: oggi), calcola)
        .onChange(of: fase) { _, nuova in if nuova == .active { oggi = Date() } }
    }

    private func calcola() async {
        let previsione = Previsione.calcola(in: context)   // serve anche agli avvisi
        let nuovo = await RiepilogoPanoramica(in: context, previsione: previsione)
        guard !Task.isCancelled else { return }
        riepilogo = nuovo
        guard !nuovo.vuoto else { return avvisi = [] }
        await Task.yield()
        let nuovi = await Avvisi.attuali(in: context, previsione: previsione)
        guard !Task.isCancelled else { return }
        avvisi = nuovi
        let primo = await Consigli.primo(in: context)
        guard !Task.isCancelled else { return }
        consiglio = primo.map { Consiglio(id: $0.id, icona: $0.icona, testo: $0.testo, euroAnno: $0.euroAnno, destinazione: $0.destinazione ?? .consigli) }
    }

    // MARK: Stato

    private var problemi: Int { avvisi?.count { $0.gravita == .problema } ?? 0 }
    private var facoltativi: Int { (avvisi?.count ?? 0) - problemi }

    private var testata: some View {
        HStack(spacing: 8) {
            if let r = riepilogo, r.vuoto {
                Text("Per cominciare").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            } else if facoltativi == 0 { titolo } else {
                Button { withAnimation { avvisiAperti.toggle() } } label: {
                    HStack(spacing: 8) {
                        titolo
                        Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Tinta.secondario).rotationEffect(.degrees(avvisiAperti ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(avvisiAperti ? "Chiude l'elenco" : "Apre l'elenco")
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 46)
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var titolo: some View {
        if problemi > 0 {
            stato("exclamationmark.triangle.fill", Tinta.spese, problemi == 1 ? String(localized: "C'è un problema") : String(localized: "Ci sono \(problemi) problemi"))
        } else if facoltativi > 0 {
            stato("exclamationmark.circle.fill", Tinta.avviso, facoltativi == 1 ? String(localized: "1 cosa da guardare") : String(localized: "\(facoltativi) cose da guardare"))
        } else {
            stato("checkmark.circle.fill", Tinta.entrate, avvisi == nil ? " " : String(localized: "Tutto a posto"))
        }
    }

    private func stato(_ icona: String, _ colore: Color, _ testo: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icona).font(.title2).foregroundStyle(avvisi == nil ? .clear : colore).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(testo).font(.title3.bold())
                if let quando = riepilogo?.aggiornato.map(quando) { Text(quando).font(.caption).foregroundStyle(Tinta.secondario) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func quando(_ d: Date) -> String {
        let ora = d.formatted(Date.stile.hour().minute())
        if calendario.isDateInToday(d) { return String(localized: "Aggiornato alle \(ora)") }
        if calendario.isDateInYesterday(d) { return String(localized: "Aggiornato ieri alle \(ora)") }
        return String(localized: "Aggiornato il \(d.giornoMese)").eliso
    }

    /// I problemi, e se è aperto anche il resto: così il numero del mese resta in vista.
    private var elenco: some View {
        let mostrati = (avvisi ?? []).filter { avvisiAperti || $0.gravita == .problema }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(mostrati) { a in
                if a.id != mostrati.first?.id { Divider().padding(.leading, 34) }
                if let d = a.destinazione { NavigationLink(value: d) { riga(a) }.buttonStyle(.plain) } else { riga(a) }
                if let id = a.saltabile {
                    Button {
                        guard let r = context.model(for: id) as? Ricorrenza, r.esiste else { return }
                        withAnimation { avvisi?.removeAll { $0.id == a.id } }
                        Ricorrenti.salta(r, in: context)
                    } label: { Text("Questo mese no").font(.subheadline.weight(.medium)).padding(.leading, 34).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }
                }
            }
            if !avvisiAperti, facoltativi > 0 {
                Divider().padding(.leading, 34)
                Button { withAnimation { avvisiAperti = true } } label: {
                    Text(facoltativi == 1 ? "E una cosa da guardare" : "E \(facoltativi) cose da guardare").font(.subheadline.weight(.medium))
                        .padding(.leading, 34).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func riga(_ a: Avviso) -> some View {
        HStack(spacing: 10) {
            Image(systemName: a.icona).foregroundStyle(a.gravita == .problema ? Tinta.spese : Tinta.avviso).frame(width: 24).accessibilityHidden(true)
            // alcuni sono frasi e altri solo il fatto: in un elenco devono sembrare scritti dalla stessa mano
            Text(a.testo.eliso + (a.testo.last.map { ".?".contains($0) } == true ? "" : ".")).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if a.destinazione != nil { Freccia() }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: Il mese

    private func numeroDelMese(_ r: RiepilogoPanoramica) -> some View {
        NavigationLink(value: Destinazione.previsione) {
            VStack(alignment: .leading, spacing: 6) {
                NumeroDelMese(riepilogo: r)
                GraficoMese(curva: r.curva, mese: r.mese.da, altezza: 86)
                if let nota = nota(r.stimati) { Text(nota).font(.caption).foregroundStyle(Tinta.secondario) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
    }

    /// I soldi già spesi con una carta di cui manca l'estratto sono una stima, e va detto.
    private func nota(_ s: (conti: [String], importo: Double)) -> String? {
        guard let primo = s.conti.first, s.importo >= 0.5 else { return nil }   // i primi del mese c'è poco o niente da stimare
        return s.conti.count == 1 ? String(localized: "Con \(s.importo.euroTondo) stimati: mancano dati di \(primo).")
                                  : String(localized: "Con \(s.importo.euroTondo) stimati: mancano dati di \(s.conti.count) conti.")
    }

    private func quattroNumeri(_ r: RiepilogoPanoramica) -> some View {
        let nome = r.mese.nomePeriodo()
        return FilaNumeri(voci: [
            .init(titolo: "Entrate", valore: r.totali.entrate.euroTondo, destinazione: .movimenti(FiltroMovimenti(titolo: String(localized: "Entrate"), da: r.mese.da, a: r.mese.a, tipo: .entrata))),
            .init(titolo: "Spese", valore: r.totali.spese.euroTondo, destinazione: .spese(r.mese)),
            .init(titolo: "Risparmio", valore: r.totali.risparmio.euroTondo, destinazione: .movimenti(FiltroMovimenti(titolo: nome, da: r.mese.da, a: r.mese.a))),
            .init(titolo: "Patrimonio", valore: r.patrimonio.euroTondo, destinazione: .patrimonio),
        ])
    }

    private func inArrivo(_ pagamenti: [RiepilogoPanoramica.Pagamento]) -> some View {
        Scheda(titolo: "In arrivo", destinazione: .ricorrenti) { ProssimiPagamenti(pagamenti: pagamenti).padding(.bottom, -5) }
    }
}

/// Il numero più grande dell'app: quanto si può ancora spendere questo mese.
private struct NumeroDelMese: View {
    let riepilogo: RiepilogoPanoramica

    var body: some View {
        let r = riepilogo
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .lastTextBaseline) { numero(r); Spacer(minLength: 12); lato(r, .trailing) }
            VStack(alignment: .leading, spacing: 4) { numero(r); lato(r, .leading) }
        }
        .accessibilityElement(children: .combine)
    }

    private func numero(_ r: RiepilogoPanoramica) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                switch r.spendibile {
                case nil: Text("Speso in \(r.mese.da.meseInFrase)")
                case let s? where s < 0: Text("Questo mese mancano")
                default: Text("Puoi ancora spendere")
                }
            }
            .font(.subheadline).foregroundStyle(Tinta.secondario)
            Cifra(abs(r.spendibile ?? r.totali.spese).euroTondo).fixedSize()
        }
    }

    @ViewBuilder private func lato(_ r: RiepilogoPanoramica, _ verso: HorizontalAlignment) -> some View {
        VStack(alignment: verso, spacing: 0) {
            if let s = r.spendibile, let g = r.alGiorno, s >= 0 {
                if g < s { Text("\(g.euroTondo) al giorno").font(.headline) }   // l'ultimo giorno sarebbe lo stesso numero
                Text("fino al \(r.mese.a.aggiungendo(giorni: -1).giornoMese)").font(.caption).foregroundStyle(Tinta.secondario)   // mai 8 né 11
            } else {
                Text(r.spendibile != nil ? "per coprire spese fisse, investimenti e obiettivi" : "Senza entrate del mese non so dirti quanto ti resta.")
                    .font(.caption).foregroundStyle(Tinta.secondario).frame(width: 170, alignment: verso == .trailing ? .trailing : .leading)
            }
        }
        .multilineTextAlignment(verso == .trailing ? .trailing : .leading)
    }
}

/// I prossimi pagamenti fissi, uno accanto all'altro nell'ordine in cui arrivano. Coi caratteri molto grandi diventano righe.
private struct ProssimiPagamenti: View {
    let pagamenti: [RiepilogoPanoramica.Pagamento]
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        let righe = carattere.isAccessibilitySize
        let disposizione = righe ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        disposizione {
            ForEach(pagamenti) { p in
                NavigationLink(value: Destinazione.ricorrenza(p.ricorrenza)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.nome).font(.subheadline).lineLimit(righe ? 3 : 1)
                        let importo = Text((p.circa ? "≈ " : "") + p.importo.euroTondo).font(.subheadline.weight(.semibold)).monospacedDigit()
                            .accessibilityLabel(p.circa ? Text("circa \(p.importo.euroTondo)") : Text(p.importo.euroTondo))
                        let quando = Text(p.quando).font(.caption).foregroundStyle(Tinta.secondario)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) { importo; quando }
                            VStack(alignment: .leading, spacing: 0) { importo; quando }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// I passi per cominciare, ognuno col suo stato.
private struct ElencoAvvio: View {
    let passi: [RiepilogoPanoramica.Passo]
    /// Quando ci sono già dati l'elenco è un promemoria che si può togliere.
    var nascondi: (() -> Void)? = nil
    @Environment(\.scheda) private var scheda

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if nascondi == nil {
                Text("Bilancio si riempie da solo: dopo questi passi non devi più scrivere nulla.").font(.subheadline).foregroundStyle(Tinta.secondario)
            }
            Scheda(titolo: nascondi == nil ? nil : "Per completare") {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(passi) { p in
                        if p.id != passi.first?.id { Divider().padding(.leading, 42) }
                        if let d = p.destinazione {
                            NavigationLink(value: d) { riga(p) }.buttonStyle(.plain)
                        } else {
                            Button { scheda.wrappedValue = 2 } label: { riga(p) }.buttonStyle(.plain)
                        }
                    }
                }
                if let nascondi { Button("Nascondi", action: nascondi).font(.subheadline).frame(minHeight: 44) }
            }
            // telefono nuovo: chi ha una copia non deve ricominciare, e qui è la prima cosa che cerca
            if nascondi == nil {
                NavigationLink { RipristinaCifrataView() } label: {
                    Label("Hai già una copia? Riparti da lì…", systemImage: "arrow.counterclockwise").font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
                }
            }
        }
    }

    private func riga(_ p: RiepilogoPanoramica.Passo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: p.fatto ? "checkmark.circle.fill" : p.icona)
                .font(.title3).foregroundStyle(p.fatto ? Tinta.entrate : Color.accentColor).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.titolo).foregroundStyle(p.fatto ? Tinta.secondario : .primary)
                Text(p.fatto ? String(localized: "Fatto") : p.testo).font(.caption).foregroundStyle(Tinta.secondario).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Freccia()
        }
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
