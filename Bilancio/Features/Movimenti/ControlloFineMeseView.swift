import SwiftUI
import SwiftData

/// Controllo del mese: ciò che manca o che l'app non può sapere da sola. Conti senza dati fino a fine mese, scontrini con carta senza addebito,
/// pagamenti senza scontrino dove di solito lo fotografi, contanti nel portafoglio. Vista "pushata".
struct ControlloFineMeseView: View {
    let mese: Date

    @Environment(\.modelContext) private var context
    @Environment(\.scheda) private var scheda
    @State private var mancanti: [DatiMancanti] = []
    @State private var sospesi: [Sospeso] = []
    @State private var senzaScontrino: [VoceMovimento] = []
    /// Solo nel mese in corso: di uno passato non si sa più quanti ce n'erano.
    @State private var contanti: Double?
    @State private var stato: Stato?

    private enum Stato { case vuoto, inOrdine, daGuardare }

    /// Uno scontrino senza addebito e i pagamenti che potrebbero essere il suo.
    private struct Sospeso: Identifiable {
        typealias Pagamento = (movimento: Movimento, voce: VoceMovimento)
        let movimento: Movimento
        let voce: VoceMovimento
        /// Stesso negozio, o stesso importo al centesimo: bastano un tocco.
        let probabili: [Pagamento]
        /// Importo vicino (mancia, valuta estera), nome diverso.
        let altri: [Pagamento]
        var id: PersistentIdentifier { voce.id }
    }

    var body: some View {
        List {
            if !mancanti.isEmpty {
                Section {
                    ForEach(mancanti) { m in
                        NavigationLink(value: m.destinazione) {
                            Label { Text(m.testo) } icon: { Image(systemName: "exclamationmark.circle").foregroundStyle(Tinta.avviso) }
                        }
                    }
                } header: {
                    Text("Dati che mancano")
                } footer: {
                    Text("Finché non arrivano, le spese del mese sembrano più basse di quelle vere.").foregroundStyle(Tinta.secondario)
                }
            }
            if stato == .inOrdine {
                Section {
                    Label { Text("Tutto in ordine") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Tinta.entrate) }.font(.headline)
                } footer: {
                    Text("I conti che usi hanno i dati fino \(fine), e ogni scontrino pagato con carta ha il suo addebito.").foregroundStyle(Tinta.secondario)
                }
            }
            if !sospesi.isEmpty {
                Section {
                    ForEach(sospesi) { riga($0) }
                } header: {
                    Text("Scontrini senza addebito")
                } footer: {
                    Text("Li hai pagati con carta, ma dalla banca non è arrivato nulla. Se restano così contano una volta sola: quella dello scontrino.").foregroundStyle(Tinta.secondario)
                }
            }
            if !senzaScontrino.isEmpty {
                Section {
                    ForEach(senzaScontrino) { v in NavigationLink(value: Destinazione.movimento(v.id)) { RigaMovimento(v) } }
                    Button { scheda.wrappedValue = 2 } label: { Label("Fotografa gli scontrini", systemImage: "doc.viewfinder") }
                } header: {
                    Text("Manca lo scontrino")
                } footer: {
                    Text("In questi negozi di solito lo fotografi. Se lo hai ancora, l'app lo collega da sola al pagamento.").foregroundStyle(Tinta.secondario)
                }
            }
            if let contanti {
                Section {
                    NavigationLink(value: Destinazione.conti) { LabeledContent("Nel portafoglio") { Text(contanti.euro).fixedSize() } }
                } header: {
                    Text("Contanti")
                } footer: {
                    Text("È quanto dovresti avere. Se non torna, contali: la differenza diventa una spesa.").foregroundStyle(Tinta.secondario)
                }
            }
        }
        .overlay {
            if stato == .vuoto { ContentUnavailableView("Nessun movimento", systemImage: "calendar", description: Text("In questo mese non è arrivato nulla.").foregroundStyle(Tinta.secondario)).sfondoPagina() }
        }
        .navigationTitle("Controllo del mese")
        .navigationSubtitle(mese.nomeMese + " " + String(mese.anno))
        .navigationBarTitleDisplayMode(.inline)
        .ricalcola(quando: mese) {
            let inCorso = mese.inizioMese == Date().inizioMese
            mancanti = ControlloMese.mancanti(mese, in: context)
            // anche quelli dei mesi prima, se l'addebito non è mai arrivato
            sospesi = ControlloMese.senzaAddebito(in: context).filter { $0.data < mese.inizioMeseSuccessivo }.map { m in
                let vicini = Abbinamento.pagamentiCollegabili(a: m, in: context).map { ($0, VoceMovimento($0), Abbinamento.distanzaNomi($0.titolo + " " + $0.descrizioneOriginale, m.titolo)) }
                let probabili = vicini.filter { p, v, distanza in distanza == 0 || (distanza != nil && abs(v.intero - m.importo) < 0.011) }.prefix(2)
                return Sospeso(movimento: m, voce: VoceMovimento(m), probabili: probabili.map { ($0.0, $0.1) },
                               altri: vicini.filter { x in !probabili.contains { $0.1.id == x.1.id } }.prefix(8).map { ($0.0, $0.1) })
            }
            senzaScontrino = ControlloMese.senzaScontrino(mese, in: context).map { VoceMovimento($0) }
            let conto = DatiIniziali.contoContanti(in: context)
            contanti = !inCorso || (conto.movimenti.isEmpty && conto.saldoIniziale == 0) ? nil : Contabilita.saldo(conto)
            let pulito = mancanti.isEmpty && sospesi.isEmpty && senzaScontrino.isEmpty
            stato = !pulito ? .daGuardare : Contabilita.movimenti(mese: mese, in: context).isEmpty && contanti == nil ? .vuoto : .inOrdine
        }
    }

    private var fine: String {
        mese.inizioMese == Date().inizioMese ? String(localized: "a oggi") : CalcoliConsigli.conArticolo(mese.inizioMeseSuccessivo.aggiungendo(giorni: -1).giornoMese, normale: "al ", eliso: "all'")
    }

    private func riga(_ s: Sospeso) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink(value: Destinazione.movimento(s.id)) { RigaMovimento(s.voce) }
            ForEach(s.probabili, id: \.voce.id) { b in
                Button { collega(s.movimento, a: b.movimento) } label: {
                    collegamento { Text(String(localized: "È \(b.voce.titolo) del \(b.voce.data.giornoMese)").eliso); Spacer(minLength: 4); Text(abs(b.voce.intero).euro).monospacedDigit() }
                }
                .buttonStyle(.borderless)
            }
            if !s.altri.isEmpty {
                Menu {
                    ForEach(s.altri, id: \.voce.id) { b in
                        Button([b.voce.titolo, b.voce.data.giornoMese, abs(b.voce.intero).euro].joined(separator: ", ")) { collega(s.movimento, a: b.movimento) }
                    }
                } label: {
                    collegamento { Text("Collega a un pagamento"); Spacer(minLength: 4) }
                }
                .buttonStyle(.borderless)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { azioni(s.movimento) }
                VStack(alignment: .leading, spacing: 0) { azioni(s.movimento) }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    private func collegamento(@ViewBuilder _ testo: () -> some View) -> some View {
        HStack(spacing: 8) { Image(systemName: "link").frame(width: 20); testo() }
            .font(.subheadline).foregroundStyle(Color.accentColor).multilineTextAlignment(.leading)
            .padding(.vertical, 4).frame(minHeight: 44).contentShape(Rectangle())
    }

    @ViewBuilder private func azioni(_ m: Movimento) -> some View {
        Button("Era in contanti") { eraInContanti(m) }.frame(minHeight: 44)
        Button("Va bene così") { m.conferma(); salva() }.frame(minHeight: 44)
    }

    // MARK: Azioni

    private func salva() { try? context.save() }

    private func eraInContanti(_ m: Movimento) {
        m.conto = DatiIniziali.contoContanti(in: context)
        m.conferma()
        Contanti.aggiorna(in: context)   // spiega una parte dei contanti prelevati
        salva()
    }

    /// Sposta lo scontrino sul movimento bancario ed elimina il doppione.
    private func collega(_ m: Movimento, a banca: Movimento) {
        guard let s = m.scontrino else { return }
        sospesi.removeAll { $0.movimento === m }
        s.movimento = banca
        if abs(abs(Abbinamento.nelConto(banca)) - abs(s.totale)) < 0.011 { s.valuta = banca.valutaOriginale ?? "EUR" }
        if !m.titolo.isEmpty { banca.titolo = m.titolo; banca.fonte = .utente }
        // lo scontrino l'hai già controllato: la sua categoria vale più di quella indovinata dalla descrizione della banca.
        // L'importo resta quello dell'addebito (mancia, valuta estera).
        if let c = m.categoria { banca.categoria = c; banca.sottocategoria = m.sottocategoria }
        // l'utente dice che sono lo stesso pagamento: la prossima volta quella descrizione avrà già il nome del negozio, se non ne nasconde più d'uno
        if !m.titolo.isEmpty { Abbinamento.ricordaNegozio(banca, in: context) }
        Abbinamento.giornoVero(di: banca, m.data)
        Abbinamento.eredita(banca, da: m)
        banca.conferma()
        Contabilita.elimina(m, in: context)
        salva()
    }
}
