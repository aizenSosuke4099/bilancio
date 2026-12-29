import SwiftUI
import SwiftData

/// Spese divise con altri: chi deve ancora ridare quanto, da quanto tempo, e le entrate che forse sono rimborsi.
struct SpeseDiviseView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Movimento> { $0.quotaAltri != nil || $0.rimborsato != 0 }, sort: \.data) private var divise: [Movimento]
    @State private var proposte: [Rimborsi.Proposta] = []
    @State private var foglio: FoglioSpeseDivise?
    /// Proposta a cui l'utente ha detto di no: resta da sapere se è per altre spese o se non è un rimborso.
    @State private var rifiutata: Rimborsi.Proposta?

    var body: some View {
        // quelle raccolte da un'altra spesa si vedono dentro la capofila
        let visibili = divise.filter { $0.tipo == .spesa && $0.rimborsoDi == nil }
        let aperte = visibili.filter { Rimborsi.daRicevere($0) > 0 }, chiuse = visibili.filter { Rimborsi.daRicevere($0) == 0 }
        List {
            if !visibili.isEmpty { Testata(numero: aperte.reduce(0) { $0 + Rimborsi.daRicevere($1) }.euro, testo: riassunto(aperte)) }
            sezioneProposte
            sezione("Da ricevere", aperte)
            sezione("Concluse", chiuse.suffix(20).reversed())
        }
        .listSectionSpacing(20)
        .overlay {
            if visibili.isEmpty && proposte.isEmpty {
                ContentUnavailableView {
                    Label("Nessuna spesa divisa", systemImage: "person.2")
                } description: {
                    Text("Hai pagato tu per tutti, o per il lavoro? Dividi la spesa: conta solo la tua parte, e l'app ti dice chi deve ancora ridarti i soldi.").foregroundStyle(Tinta.secondario)
                } actions: {
                    Button("Dividi una spesa") { foglio = .nuova }.tastoPrincipale()
                }
                .sfondoPagina()
            }
        }
        .navigationTitle("Spese divise")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Dividi una spesa", systemImage: "plus") { foglio = .nuova } }
        .task(id: divise.map { [$0.quotaAltri ?? 0, $0.rimborsato] }) { proposte = Rimborsi.proposte(in: context) }
        .confirmationDialog("Che cos'è?", isPresented: Binding(get: { rifiutata != nil }, set: { if !$0 { rifiutata = nil } }), titleVisibility: .visible, presenting: rifiutata) { p in
            Button("Un rimborso per altre spese") { foglio = .spese(p.entrata) }
            Button("Non è un rimborso") { nascondi(p) }
        }
        .sheet(item: $foglio) { f in
            NavigationStack {
                Group {
                    switch f {
                    case .nuova: NuovaSpesaDivisa { foglio = nil }
                    case .spese(let entrata): SpeseDelRimborso(entrata: entrata) { foglio = nil }
                    }
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { foglio = nil } } }
            }
        }
    }

    private func riassunto(_ aperte: [Movimento]) -> String {
        guard let vecchia = aperte.first else { return String(localized: "Non aspetti soldi da nessuno.") }
        let quanto = Rimborsi.daQuanto(vecchia)
        return aperte.count == 1 ? String(localized: "da ricevere per una spesa, \(quanto).") : String(localized: "da ricevere per \(aperte.count) spese, la più vecchia \(quanto).")
    }

    @ViewBuilder private func sezione(_ titolo: LocalizedStringKey, _ spese: [Movimento]) -> some View {
        if !spese.isEmpty {
            Section(titolo) {
                ForEach(spese) { s in NavigationLink { DettaglioSpesaDivisaView(spesa: s) } label: { RigaSpesaDivisa(spesa: s) } }
            }
        }
    }

    @ViewBuilder private var sezioneProposte: some View {
        let vive = proposte.filter(\.esiste)
        if !vive.isEmpty { Section("Forse è un rimborso") { ForEach(vive) { proposta($0) } } }
    }

    private func proposta(_ p: Rimborsi.Proposta) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            RigaEntrata(entrata: p.entrata)
            Text(p.spese.isEmpty ? String(localized: "Se ti ha rimborsato delle spese, dimmi quali: così non sembra un guadagno.")
                 : p.spese.count == 1 ? String(localized: "È per \(p.spese[0].titolo) del \(p.spese[0].data.giornoMese)? Mancano \(Rimborsi.daRicevere(p.spese[0]).euro).").eliso
                 : String(localized: "Copre le \(p.spese.count) spese che hai anticipato?"))
                .font(.subheadline).foregroundStyle(Tinta.secondario)
            // con i caratteri grandi i due pulsanti vanno uno sotto l'altro
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { risposte(p) }
                VStack(spacing: 10) { risposte(p) }
            }
            .controlSize(.large)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func risposte(_ p: Rimborsi.Proposta) -> some View {
        Button { if p.spese.isEmpty { foglio = .spese(p.entrata) } else { Rimborsi.collega(p.entrata, a: p.spese); aggiorna() } } label: {
            Text(p.spese.isEmpty ? "Scegli le spese" : "Sì, collega").lineLimit(1).fixedSize().frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        Button { if p.spese.isEmpty { nascondi(p) } else { rifiutata = p } } label: { Text("No").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
    }

    private func nascondi(_ p: Rimborsi.Proposta) {
        Consigli.nascondi(Rimborsi.idProposta(p.entrata))
        aggiorna()
    }

    private func aggiorna() {
        try? context.save()
        withAnimation { proposte = Rimborsi.proposte(in: context) }
    }
}

private enum FoglioSpeseDivise: Identifiable {
    case nuova, spese(Movimento)
    var id: AnyHashable {
        switch self {
        case .nuova: "nuova"
        case .spese(let m): m.persistentModelID
        }
    }
}

/// Chi ha mandato i soldi, quando e quanti.
private struct RigaEntrata: View {
    let entrata: Movimento

    var body: some View {
        // un nome lungo, o i caratteri grandi, mandano l'importo sotto: niente nomi tagliati
        ViewThatFits(in: .horizontal) {
            HStack { chi; Spacer(minLength: 8); importo }
            VStack(alignment: .leading, spacing: 4) { chi; importo }
        }
        .accessibilityElement(children: .combine)
    }

    private var chi: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entrata.titolo).fixedSize(horizontal: false, vertical: true)
            Text(entrata.data.giornoMese).font(.subheadline).foregroundStyle(Tinta.secondario)
        }
    }

    private var importo: some View { Text(entrata.importo.euro).monospacedDigit().fixedSize() }
}

private struct RigaSpesaDivisa: View {
    let spesa: Movimento
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        let manca = Rimborsi.daRicevere(spesa), tardi = manca > 0 && Abbinamento.giorni(da: spesa.data, a: Date()) > 30
        HStack(spacing: 10) {
            IconaCategoria(categoria: spesa.categoria)
            VStack(alignment: .leading, spacing: 2) {
                Text(spesa.titolo)
                if manca == 0 { Text(spesa.data.giornoMese).font(.caption).foregroundStyle(Tinta.secondario) } else {
                    let chi = Rimborsi.èAnticipata(spesa) && Rimborsi.persone(spesa).isEmpty ? String(localized: "Anticipata") : Rimborsi.chiManca(spesa)
                    if !chi.isEmpty { Text(chi).font(.caption).foregroundStyle(Tinta.secondario) }
                    HStack(spacing: 4) {
                        if tardi { Image(systemName: "clock.badge.exclamationmark").accessibilityLabel("In ritardo") }
                        Text(Rimborsi.daQuanto(spesa))
                    }
                    .font(.caption).foregroundStyle(tardi ? Tinta.avviso : Tinta.secondario)
                    if carattere.isAccessibilitySize { Text(manca.euro).monospacedDigit() }
                }
            }
            Spacer()
            if manca > 0 { if !carattere.isAccessibilitySize { Text(manca.euro).monospacedDigit().fixedSize() } } else {
                Image(systemName: "checkmark").foregroundStyle(Tinta.secondario).accessibilityLabel("Conclusa")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Una spesa divisa: le parti, i rimborsi arrivati e cosa si può fare.
struct DettaglioSpesaDivisaView: View {
    let spesa: Movimento

    @Environment(\.modelContext) private var context
    @State private var foglio: Foglio?
    @State private var chiediChiudi = false

    private enum Foglio: String, Identifiable {
        case entrata, dividi
        var id: String { rawValue }
    }

    var body: some View {
        if spesa.isDeleted || spesa.modelContext == nil { ContentUnavailableView("Non c'è più", systemImage: "trash") } else { contenuto }
    }

    private var contenuto: some View {
        let r = Rimborsi.riepilogo(spesa), insieme = spesa.rimborsi.filter { $0.importo < 0 }
        let arrivati = ([spesa] + insieme).flatMap(\.rimborsi).filter { $0.importo > 0 }.sorted { $0.data > $1.data }
        return List {
            Testata(numero: abs(r.mancano > 0 ? r.mancano : r.mia).euro, testo: riassunto(r))
            Section {
                BarraParti(mia: r.mia, arrivati: r.arrivati, mancano: r.mancano).padding(.vertical, 6)
                NavigationLink(value: Destinazione.movimento(spesa.persistentModelID)) { RigaMovimento(movimento: spesa) }
                ForEach(insieme) { s in NavigationLink(value: Destinazione.movimento(s.persistentModelID)) { RigaMovimento(movimento: s) } }
            } footer: {
                if !insieme.isEmpty { Text("Le ha coperte lo stesso bonifico, quindi stanno insieme.").foregroundStyle(Tinta.secondario) }
            }
            if !arrivati.isEmpty {
                Section {
                    ForEach(arrivati) { m in
                        NavigationLink(value: Destinazione.movimento(m.persistentModelID)) { RigaEntrata(entrata: m) }
                            .swipeActions {
                                Button("Scollega", systemImage: "link.badge.minus") {
                                    Rimborsi.scollega(m)
                                    Consigli.nascondi(Rimborsi.idProposta(m))   // l'ha deciso l'utente: non si ricollega da sola
                                    try? context.save()
                                }
                                .tint(Tinta.avviso)
                            }
                    }
                } header: { Text("Arrivati") } footer: { Text("Non contano come guadagno. Scorri su uno per scollegarlo.").foregroundStyle(Tinta.secondario) }
            }
            Section {
                Button("Collega un'entrata", systemImage: "link") { foglio = .entrata }
                Button("Cambia la divisione", systemImage: "person.2") { foglio = .dividi }
                if r.mancano > 0 { Button("Rinuncia al resto", systemImage: "xmark.circle") { chiediChiudi = true } }
            }
        }
        .listSectionSpacing(20)
        .navigationTitle(spesa.titolo)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Rinunciare a \(r.mancano.euro)?", isPresented: $chiediChiudi, titleVisibility: .visible) {
            Button("Rinuncia al resto") { Rimborsi.chiudi(spesa); try? context.save() }
        } message: { Text("Diventano una tua spesa e l'app smette di aspettarli.") }
        .sheet(item: $foglio) { f in
            NavigationStack {
                Group {
                    switch f {
                    case .dividi: DividiSpesaView(movimento: spesa)
                    case .entrata:
                        ScegliMovimenti(titolo: "Collega un'entrata", vuoto: "Non ci sono entrate libere dopo questa spesa.", movimenti: Rimborsi.entrate(per: spesa, in: context)) { scelti in
                            if let e = scelti.first { Rimborsi.collega(e, a: spesa); try? context.save() }
                            foglio = nil
                        }
                    }
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { foglio = nil } } }
            }
        }
    }

    private func riassunto(_ r: Rimborsi.Riepilogo) -> String {
        guard r.mancano > 0 else {
            return r.mia < 0 ? String(localized: "in più dei \(r.totale.euro) che avevi speso. Tutto a posto.") : String(localized: "è la tua parte su \(r.totale.euro). Tutto a posto.")
        }
        let chi = Rimborsi.chiManca(spesa), quanto = Rimborsi.daQuanto(spesa)
        return chi.isEmpty ? String(localized: "da ricevere \(quanto).") : Rimborsi.mancano(spesa).count == 1 ? String(localized: "da ricevere \(quanto). Manca \(chi).")
            : String(localized: "da ricevere \(quanto). Mancano \(chi).")
    }
}

/// Prima si sceglie la spesa, poi si divide.
private struct NuovaSpesaDivisa: View {
    let fatto: () -> Void
    @Environment(\.modelContext) private var context
    @State private var scelta: Movimento?

    var body: some View {
        ScegliMovimenti(titolo: "Quale spesa?", vuoto: "Non ci sono spese negli ultimi tre mesi.", movimenti: Rimborsi.spese(prima: Date(), in: context).filter { $0.quotaAltri == nil }) { scelta = $0.first }
            .navigationDestination(item: $scelta) { DividiSpesaView(movimento: $0, alTermine: fatto) }
    }
}

/// Le spese coperte da un'entrata: anche più di una, come una trasferta. Si apre anche dal movimento dell'entrata.
struct SpeseDelRimborso: View {
    let entrata: Movimento
    let fatto: () -> Void
    @Environment(\.modelContext) private var context

    var body: some View {
        ScegliMovimenti(titolo: "Quali spese?", vuoto: "Non ci sono spese nei tre mesi prima.", movimenti: Rimborsi.spese(prima: entrata.data, in: context), cifra: entrata.importo,
                        iniziali: Set(Rimborsi.proposte(in: context).first { $0.entrata === entrata }?.spese.map(\.persistentModelID) ?? [])) { scelte in
            Rimborsi.collega(entrata, a: scelte)
            try? context.save()
            fatto()
        }
    }
}
