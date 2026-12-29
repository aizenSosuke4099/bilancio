import SwiftUI
import SwiftData

/// Una cosa da chiedere, di qualunque tipo: spese, versamenti, conti esteri, dati che mancano.
private enum VoceDaGuardare: Identifiable {
    case spesa(DomandaFiscale)
    case documento(DocumentoTS)
    /// Tutti quelli dello stesso fondo pensione: di solito arrivano dalla stessa parte.
    case versamenti([Operazione])
    case estero(EsteroFiscale.Rapporto)
    case polizza(SpesaFiscale)
    case contratto, mutuo, giorni

    var id: String {
        switch self {
        case .spesa(let d): "spesa|" + d.id
        case .documento(let d): "documento|" + d.id
        case .versamenti(let o): "versamenti|" + (o.first?.strumento?.nome ?? "")
        case .estero(let r): "estero|" + r.id
        case .polizza(let s): "polizza|" + s.id
        case .contratto: "contratto"
        case .mutuo: "mutuo"
        case .giorni: "giorni"
        }
    }

    static func tutte(_ p: Prospetto) -> [VoceDaGuardare] {
        // prima ciò che completa una risposta già data, poi le spese dalla più grande
        (p.giorniDaChiarire.isEmpty ? [] : [.giorni]) + (p.contrattoDaCompletare ? [.contratto] : []) + (p.mutuoDaCompletare ? [.mutuo] : []) + p.polizzeDaCompletare.map { .polizza($0) }
            + p.domande.map { .spesa($0) } + p.documentiDaChiedere.map { .documento($0) } + p.versamentiDaChiedere.map { .versamenti($0) }
            + p.estero.filter { $0.esito == .daChiedere }.map { .estero($0) }
    }
}

/// Le prime domande nella pagina principale. Senza domande la sezione non c'è.
struct DomandeInBreve: View {
    let stato: StatoFisco
    let apri: (PaginaInterna) -> Void
    private static let massimo = 2

    var body: some View {
        let voci = VoceDaGuardare.tutte(stato.prospetto)
        if !voci.isEmpty || stato.ultima != nil {
            Section("Da guardare") {
                UltimaRisposta(stato: stato)
                ForEach(voci.prefix(Self.massimo)) { RigaDaGuardare(stato: stato, voce: $0, apri: apri) }
                if voci.count > Self.massimo { Button("Vedi tutte (\(voci.count))") { apri(.domande) } }
            }
        }
    }
}

/// Tutte le domande aperte, oppure le farmacie: a quelle risponde il file del Sistema TS, ma chi vuole può farlo da sé.
struct DomandeFiscaliView: View {
    let stato: StatoFisco
    var farmacie = false
    @State private var pagina: PaginaInterna?

    var body: some View {
        let voci = farmacie ? stato.prospetto.farmacie.map { .spesa($0) } : VoceDaGuardare.tutte(stato.prospetto)
        List {
            Section {
                UltimaRisposta(stato: stato)
                ForEach(voci) { RigaDaGuardare(stato: stato, voce: $0) { pagina = $0 } }
            } footer: {
                if !voci.isEmpty { Text(farmacie ? "Puoi anche non rispondere: il file del Sistema TS dice da solo quali erano farmaci." : "Rispondi quando vuoi. Una risposta su un esercente vale anche per i suoi pagamenti passati e futuri.").foregroundStyle(Tinta.secondario) }
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .overlay { if voci.isEmpty, stato.ultima == nil { ContentUnavailableView("Nessuna domanda", systemImage: "checkmark.circle", description: Text("Il resto lo so già.").foregroundStyle(Tinta.secondario)).sfondoPagina() } }
        .navigationTitle(farmacie ? "Farmacie senza scontrino" : "Da guardare")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pagina) { VistaInterna(stato: stato, pagina: $0) }
        .onAppear { stato.aggiorna() }
    }
}

private struct UltimaRisposta: View {
    let stato: StatoFisco
    var body: some View {
        if let u = stato.ultima {
            HStack {
                Label(u.testo, systemImage: "checkmark").font(.subheadline)
                Spacer(minLength: 8)
                Button("Annulla") { withAnimation { u.annulla() } }.font(.subheadline).buttonStyle(.borderless)
            }
        }
    }
}

/// Domanda, perché, e le risposte in un tocco.
private struct RigaDaGuardare: View {
    let stato: StatoFisco
    let voce: VoceDaGuardare
    let apri: (PaginaInterna) -> Void

    var body: some View {
        switch voce {
        case .spesa(let d):
            riga(d.esercente, d.movimenti.count == 1 ? "\(d.totale.euro) · \(d.movimenti[0].data.giornoMese)" : String(localized: "\(d.movimenti.count) pagamenti · \(d.totale.euro)"),
                 d.tipo.testo(conFamiliari: stato.prospetto.dati.situazione.familiariACarico == true), d.tipo.nota, dettaglio: .pagamenti(d.id)) {
                ForEach(d.tipo.risposte) { r in
                    Button(r.testo) {
                        guard let v = r.voce else { return apri(.pagamenti(d.id)) }
                        rispondi(v == VoceSpeciale.no ? String(localized: "\(d.esercente): non va nel 730.") : String(localized: "\(d.esercente): segnato in \(SpeseFiscali.nome(v)).")) { SpeseFiscali.rispondi(d, voce: v, in: stato.context) }
                    }
                }
            }
        case .documento(let d):
            let animale = d.voce == "veterinarie"
            riga(d.nome, "\(d.totale.double.euro) · \(d.pagamento.giornoMese)",
                 animale ? String(localized: "Il Sistema TS la dà in contanti. L'avevi pagata con carta o bonifico?") : String(localized: "Pagata in contanti. Era un ospedale, una ASL o un centro convenzionato?"),
                 animale ? String(localized: "In contanti le visite dal veterinario non si detraggono.") : String(localized: "È nel file del Sistema TS. Se l'hai pagata con carta o bonifico rispondi sì."), dettaglio: .documento(d.id)) {
                ForEach(["si", "no"], id: \.self) { r in
                    Button(r == "si" ? "Sì" : "No") { rispondi(salvata(d.nome)) { convenzionata(d, r); return { convenzionata(d, nil) } } }
                }
            }
        case .versamenti(let o):
            let fondo = o.first?.strumento?.nome ?? "", totale = o.reduce(0) { $0 + ($1.importo + $1.commissioni) * $1.cambioEUR }.euro
            riga(fondo, o.count == 1 ? "\(totale) · \(o[0].data.giornoMese)" : String(localized: "\(o.count) versamenti · \(totale)"), String(localized: "Da dove arrivano questi soldi?"),
                 String(localized: "Si deduce solo ciò che hai versato tu. I soldi passati dalla busta paga li ha già tolti il datore; il TFR, cioè la liquidazione, non conta.")) {
                Button("Li ho versati io") { rispondi(salvata(fondo)) { SpeseFiscali.rispondi(versamenti: o, natura: "", in: stato.context) } }
                Button("Dalla busta paga") { rispondi(salvata(fondo)) { SpeseFiscali.rispondi(versamenti: o, natura: "bustaPaga", in: stato.context) } }
                Button("Sono TFR") { rispondi(salvata(fondo)) { SpeseFiscali.rispondi(versamenti: o, natura: "tfr", in: stato.context) } }
            }
        case .estero(let r):
            riga(r.nome, r.paese.isEmpty ? "" : EsteroFiscale.nomePaese(r.paese), String(localized: "Trattiene lui le imposte italiane al posto tuo?"),
                 String(localized: "È scritto nel rendiconto fiscale: «regime amministrato» vuol dire sì, «regime dichiarativo» no."), dettaglio: .estero) {
                Button("Sì") { sostituto(r, "si") }
                Button("No") { if r.paese.isEmpty { apri(.estero) } else { sostituto(r, "no") } }
                Button("Non so") { sostituto(r, "") }
            }
        case .polizza(let s):
            riga(s.nome, (s.movimento.map { -$0.importo } ?? 0).euro, String(localized: "Quanto del premio copre questi rischi?"), String(localized: "Lo dice la quietanza della compagnia: vale solo quella parte.")) {
                Button("Scrivi l'importo") { apri(.gruppo(s.voce)) }
            }
        case .giorni:
            riga(String(localized: "Certificazione Unica"), "", String(localized: "Per qualche giorno hai lavorato per due datori insieme?"), String(localized: "Quei giorni contano una volta sola: finché non lo so, la stima può essere troppo ottimista.")) {
                Button("Sì") { insieme(true); apri(.cu) }
                Button("No") { rispondi(salvata(String(localized: "Certificazione Unica"))) { let prima = stato.prospetto.dati.cu; insieme(false); return { stato.cambia { $0.cu = prima } } } }
            }
        case .contratto:
            riga(SpeseFiscali.nome(VoceSpeciale.affitto), "", String(localized: "Quando è iniziato il contratto?"), String(localized: "La detrazione dipende dal tipo di contratto, non da quanto paghi ogni mese.")) {
                Button("Completa") { apri(.situazione) }
            }
        case .mutuo:
            riga(SpeseFiscali.nome(VoceSpeciale.mutuo), "", String(localized: "Quanti interessi hai pagato?"), String(localized: "Non conta la rata intera: la cifra è nella certificazione che la banca manda a inizio anno.")) {
                Button("Completa") { apri(.situazione) }
            }
        }
    }

    private func rispondi(_ testo: String, _ azione: () -> () -> Void) { withAnimation { stato.rispondi(testo, azione) } }
    private func salvata(_ nome: String) -> String { String(localized: "\(nome): risposta salvata.") }

    private func convenzionata(_ d: DocumentoTS, _ risposta: String?) {
        stato.cambia { dati in if let i = dati.ts.firstIndex(where: { $0.id == d.id }) { dati.ts[i].convenzionata = risposta } }
    }

    /// Con due sole CU il sì è della seconda; con di più si dice nella loro pagina, una per una.
    private func insieme(_ si: Bool) {
        let aperte = stato.prospetto.giorniDaChiarire.map(\.id)
        guard !si || aperte.count == 1 else { return }
        stato.cambia { d in for i in d.cu.indices where aperte.contains(d.cu[i].id) { d.cu[i].insieme = si } }
    }

    private func sostituto(_ r: EsteroFiscale.Rapporto, _ risposta: String) {
        rispondi(salvata(r.nome)) { EsteroFiscale.rispondi(r, sostituto: risposta, in: stato.context) }
    }

    /// `dettaglio`: i pagamenti di cui si parla, per chi vuole guardarli o rispondere uno per uno.
    private func riga(_ titolo: String, _ sotto: String, _ domanda: String, _ nota: String?, dettaglio: PaginaInterna? = nil, @ViewBuilder _ risposte: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if let dettaglio {
                    Button { apri(dettaglio) } label: { chi(titolo, sotto, tocca: true).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityHint("Mostra i pagamenti")
                } else { chi(titolo, sotto, tocca: false) }
                Text(domanda).font(.headline)
                if let nota { Text(nota).font(.footnote).foregroundStyle(Tinta.secondario) }
            }
            .fixedSize(horizontal: false, vertical: true)
            ACapo { risposte().buttonStyle(.bordered).buttonBorderShape(.capsule) }
        }
        .padding(.vertical, 4)
    }

    private func chi(_ titolo: String, _ sotto: String, tocca: Bool) -> some View {
        let importo = HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(sotto).monospacedDigit()
            if tocca { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) { Text(titolo).lineLimit(1); Spacer(minLength: 8); importo }
            VStack(alignment: .leading, spacing: 0) { Text(titolo); if !sotto.isEmpty { importo } }
        }
        .font(.subheadline).foregroundStyle(Tinta.secondario)
    }
}

/// Pulsanti uno accanto all'altro, che vanno a capo quando non c'è più posto.
private struct ACapo: Layout {
    private let spazio: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { disponi(subviews, proposal.width ?? .infinity).misura }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, disponi(subviews, b.width).punti) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: ProposedViewSize(width: b.width, height: nil)) }
    }

    private func disponi(_ viste: Subviews, _ largo: CGFloat) -> (punti: [CGPoint], misura: CGSize) {
        var punti: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, riga: CGFloat = 0, massimo: CGFloat = 0
        for v in viste {
            let m = v.sizeThatFits(ProposedViewSize(width: largo, height: nil))
            if x > 0, x + m.width > largo { x = 0; y += riga + spazio; riga = 0 }
            punti.append(CGPoint(x: x, y: y))
            massimo = max(massimo, x + m.width)
            x += m.width + spazio
            riga = max(riga, m.height)
        }
        return (punti, CGSize(width: massimo, height: y + riga))
    }
}

/// I pagamenti di una domanda, uno per uno: per chi allo stesso esercente ha comprato cose diverse.
struct PagamentiDomandaView: View {
    let stato: StatoFisco
    let id: String
    /// Restano visibili anche dopo la risposta, che fa sparire la domanda.
    @State private var movimenti: [Movimento] = []

    var body: some View {
        List(movimenti.filter { Fisco.esiste($0) }) { m in
            NavigationLink { VistaInterna(stato: stato, pagina: .spesa(m.persistentModelID)) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    RigaMovimento(movimento: m)
                    if !m.voceFiscale.isEmpty { Text(m.voceFiscale == VoceSpeciale.no ? "Non va nel 730" : "Segnato in \(SpeseFiscali.nome(m.voceFiscale))").font(.footnote).foregroundStyle(Tinta.secondario) }
                }
            }
        }
        .navigationTitle(movimenti.first { Fisco.esiste($0) }?.titolo ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if movimenti.isEmpty { movimenti = (stato.prospetto.domande + stato.prospetto.farmacie).first { $0.id == id }?.movimenti ?? [] } }
    }
}
