import SwiftUI
import SwiftData

/// Uno scontrino salvato: ogni parte porta alla sua spiegazione. Vista "pushata": niente NavigationStack.
struct ScontrinoDettaglioView: View {
    let scontrino: Scontrino

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var carattere
    @State private var foto: UIImage?
    @State private var revisione = false
    @State private var rilettura = false
    /// Testo appena riletto dalla foto: vale solo se poi si salva.
    @State private var riletto: String?
    @State private var chiediEliminazione = false
    @State private var dubbi: [Dubbio] = []
    /// Addebiti a cui si può collegare, quando non ce n'è ancora uno.
    @State private var collegabili: [Movimento] = []
    /// Pagamento misto: la parte in contanti è un movimento a sé.
    @State private var parte: Movimento?
    @State private var errore: String?
    /// Dopo l'eliminazione la vista non deve più leggere il modello (SwiftData andrebbe in crash).
    @State private var eliminato = false

    var body: some View {
        if eliminato || scontrino.modelContext == nil {   // eliminato qui, o da un'altra scheda
            Color(.systemGroupedBackground).ignoresSafeArea()
        } else if Scontrino.inCoda.contains(scontrino.statoRaw) {
            List { StatoCodaScontrini() }   // appena aperto da un file: tra un attimo è letto
        } else { contenuto }
    }

    private var nome: String { scontrino.negozio.isEmpty ? String(localized: "Scontrino") : scontrino.negozio }

    /// "venerdì 25 dicembre, 14:03"; l'anno solo se non è questo.
    private var quando: String {
        let giorno = Date.stile.weekday(.wide).day().month(.wide)
        return scontrino.data.formatted(scontrino.data.anno == Date().anno ? giorno : giorno.year()) + ", " + scontrino.data.formatted(Date.stile.hour().minute())
    }

    private var contenuto: some View {
        List {
            inTesta
            if !dubbi.isEmpty { daControllare }
            pagamento
            righe
            if scontrino.conCodiceFiscale || scontrino.righe.contains(where: { !$0.tipoFiscale.isEmpty }) { fisco }
            if !scontrino.indirizzo.isEmpty || !scontrino.partitaIva.isEmpty {
                Section("Negozio") {
                    if !scontrino.indirizzo.isEmpty { LabeledContent("Indirizzo", value: scontrino.indirizzo) }
                    if !scontrino.partitaIva.isEmpty { LabeledContent("Partita IVA", value: scontrino.partitaIva) }
                }
            }
        }
        .navigationTitle("Scontrino")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Modifica", systemImage: "pencil") { revisione = true }
                    Button("Rileggi", systemImage: "arrow.clockwise") { rileggi() }
                    Divider()
                    Button("Elimina scontrino", systemImage: "trash", role: .destructive) { chiediEliminazione = true }
                } label: { Label("Azioni", systemImage: "ellipsis") }
                .disabled(rilettura)
            }
        }
        .overlay { if rilettura { ProgressView("Rileggo…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous)) } }
        .onAppear(perform: aggiorna)
        .fullScreenCover(isPresented: Binding(get: { foto != nil }, set: { if !$0 { foto = nil } })) {
            if let foto { FotoSchermoInteroScansione(immagine: foto) }
        }
        .sheet(isPresented: $revisione, onDismiss: { riletto = nil; if scontrino.isDeleted || scontrino.modelContext == nil { eliminato = true; dismiss() } else { aggiorna() } }) {
            NavigationStack { RevisioneScontrinoView(scontrino: scontrino, riletto: riletto) }
        }
        .confirmationDialog("Eliminare lo scontrino?", isPresented: $chiediEliminazione, titleVisibility: .visible) {
            if SalvataggioScansione.spesaNata(da: scontrino) != nil {
                Button("Elimina scontrino e spesa", role: .destructive) { elimina(conSpesa: true) }
                Button("Elimina solo lo scontrino", role: .destructive) { elimina(conSpesa: false) }
            } else {
                Button("Elimina scontrino", role: .destructive) { elimina(conSpesa: false) }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            if let m = SalvataggioScansione.spesaNata(da: scontrino) {
                Text("La spesa di \(abs(m.importo).euro) viene da questo scontrino: puoi eliminarla insieme o tenerla.")
            } else if scontrino.movimento != nil {
                Text("Il pagamento resta: si eliminano la foto e i prodotti.")
            } else {
                Text("Si eliminano la foto e i prodotti.")
            }
        }
        .alert("Non riuscito", isPresented: Binding(get: { errore != nil }, set: { if !$0 { errore = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errore ?? "") }
    }

    // MARK: Sezioni

    private var inTesta: some View {
        Section {
            let testa = carattere.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            testa {
                if let dati = scontrino.immagine {
                    Button { foto = UIImage(data: dati) } label: { MiniaturaScansione(scontrino: scontrino, larghezza: 78, altezza: 104) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Apri la foto dello scontrino")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(nome).font(.title3.weight(.semibold))
                    Text(quando).font(.subheadline).foregroundStyle(Tinta.secondario)
                    Text(scontrino.totale.valuta(scontrino.valuta)).font(.largeTitle.bold().monospacedDigit()).minimumScaleFactor(0.5).lineLimit(1).padding(.top, 6)
                    if scontrino.totale < 0 { Text("Reso: riduce le spese").font(.footnote).foregroundStyle(Tinta.secondario) }
                }
            }
            .padding(.vertical, 4)
            if let m = scontrino.movimento, !m.titolo.isEmpty {
                NavigationLink(value: Destinazione.spese(AmbitoSpese(da: inizioAnno(scontrino.data.anno), a: inizioAnno(scontrino.data.anno + 1), esercente: m.titolo))) {
                    Label("Quanto spendi qui", systemImage: "chart.bar.xaxis")
                }
            }
        }
    }

    private var daControllare: some View {
        Section {
            Button { revisione = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(Tinta.avviso)
                    RigaConValore(valore: Text("Controlla").foregroundStyle(Color.accentColor)) {
                        ForEach(dubbi, id: \.self) { Text($0.testo(scontrino.valuta)) }
                        Text(scontrino.movimento == nil ? "Finché non lo controlli questa spesa non conta." : "La spesa conta già, col totale stampato.").font(.footnote).foregroundStyle(Tinta.secondario)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var pagamento: some View {
        Section("Pagamento") {
            if let m = scontrino.movimento {
                NavigationLink(value: Destinazione.movimento(m.persistentModelID)) { RigaPagamentoScontrino(scontrino: scontrino, movimento: m, parte: parte) }
                if let parte { NavigationLink(value: Destinazione.movimento(parte.persistentModelID)) { RigaPagamentoScontrino(scontrino: scontrino, movimento: parte, parte: m) } }
            } else {
                Text("Nei movimenti non c'è una spesa per questo scontrino.").font(.subheadline).foregroundStyle(Tinta.secondario)
                if dubbi.isEmpty {
                    Menu("Crea la spesa") {
                        Button("Con la carta", systemImage: "creditcard") { creaSpesa(inContanti: false) }
                        Button("In contanti", systemImage: "banknote") { creaSpesa(inContanti: true) }
                    }
                }
            }
            if !collegabili.isEmpty {
                Menu("Collega a un addebito") {
                    ForEach(collegabili.prefix(8)) { b in
                        Button { collega(b) } label: {
                            Text("\(b.titolo) · \(abs(Abbinamento.nelConto(b)).valuta(b.conto?.valuta ?? "EUR"))")
                            Text([b.data.giornoMese, b.conto?.nome ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        }
                    }
                }
            }
        }
    }

    private var righe: some View {
        let somma = scontrino.righe.reduce(0) { $0 + $1.totale }.centesimi
        return Section {
            if scontrino.righe.isEmpty { Text("Nessun prodotto letto.").font(.subheadline).foregroundStyle(Tinta.secondario) }
            ForEach(scontrino.righeOrdinate) { r in
                if let p = r.prodotto {
                    NavigationLink(value: Destinazione.prodotto(p.persistentModelID)) { RigaRevisioneScansione(riga: RigaInRevisione(r), categoria: r.categoria ?? scontrino.movimento?.categoria, valuta: scontrino.valuta) }
                } else {
                    RigaRevisioneScansione(riga: RigaInRevisione(r), categoria: r.categoria ?? scontrino.movimento?.categoria, valuta: scontrino.valuta)
                }
            }
        } header: {
            Text(scontrino.righe.isEmpty ? String(localized: "Prodotti") : prodotti(scontrino.righe.count))
        } footer: {
            if !scontrino.righe.isEmpty, abs(somma - scontrino.totale) >= 0.005 { Text("I prodotti letti fanno \(somma.valuta(scontrino.valuta)): nelle categorie si dividono il totale in proporzione.").foregroundStyle(Tinta.secondario) }
        }
    }

    private var fisco: some View {
        let tipi = [("farmaco", "Farmaci"), ("dispositivo", "Dispositivi medici"), ("ticket", "Ticket"), ("parafarmaco", "Parafarmaci, non detraibili")] as [(String, LocalizedStringKey)]
        return Section {
            NavigationLink(value: Destinazione.fisco(scontrino.data.anno)) {
                Label(scontrino.conCodiceFiscale ? "Con codice fiscale" : "Senza codice fiscale", systemImage: scontrino.conCodiceFiscale ? "checkmark.seal" : "exclamationmark.circle")
            }
            ForEach(tipi, id: \.0) { tipo, nome in
                let importo = scontrino.righe.filter { $0.tipoFiscale == tipo }.reduce(0) { $0 + $1.totale }
                if importo != 0 { LabeledContent { Text(importo.valuta(scontrino.valuta)).monospacedDigit() } label: { Text(nome) } }
            }
        } header: { Text("Per il 730") } footer: {
            if !scontrino.conCodiceFiscale { Text("Senza codice fiscale sullo scontrino i farmaci non si detraggono.").foregroundStyle(Tinta.secondario) }
        }
    }

    // MARK: Azioni

    private func aggiorna() {
        dubbi = scontrino.statoRaw == Scontrino.daControllare ? ScontrinoInRevisione.rivedi(scontrino, in: context).dubbi : []
        parte = SalvataggioScansione.parteInContanti(di: scontrino, in: context)
        let aperto = scontrino.movimento.map { $0.idEsterno == nil && $0.conto?.tipo != .contanti } ?? true
        collegabili = aperto && scontrino.totale != 0
            ? Abbinamento.pagamentiCollegabili(data: scontrino.data, importo: scontrino.movimento.map(Abbinamento.nelConto) ?? -scontrino.totale, escluso: scontrino.movimento, in: context) : []
    }

    private func salva() {
        Contanti.aggiorna(in: context)   // può essere passato in contanti, o non esserlo più
        do { try context.save() } catch { context.rollback(); errore = error.localizedDescription }
        aggiorna()
    }

    private func collega(_ banca: Movimento) {
        var r = ScontrinoInRevisione.rivedi(scontrino, in: context)
        if r.dubbi.contains(.totale) { r.totale = abs(Abbinamento.nelConto(banca)) }   // non si leggeva: adesso lo dice la banca
        r.pagamento = banca
        r.registraSpesa = true
        r.dubbi = []
        SalvataggioScansione.salva(r, in: scontrino, daUtente: true, context: context)
        salva()
    }

    private func creaSpesa(inContanti: Bool) {
        var r = ScontrinoInRevisione.rivedi(scontrino, in: context)
        r.inContanti = inContanti
        r.registraSpesa = true
        SalvataggioScansione.salva(r, in: scontrino, daUtente: true, context: context)
        salva()
    }

    /// Ripassa la foto con il lettore di adesso, poi fa vedere il risultato: niente cambia finché non si salva.
    private func rileggi() {
        rilettura = true
        Task {
            defer { rilettura = false }
            do {
                // uno scontrino digitale ha il testo vero: si ripassa quello
                riletto = scontrino.testoOCR
                if let dati = scontrino.immagine {
                    let lette = try await FotoScontrino.righe(dati)
                    if !lette.isEmpty { riletto = lette.joined(separator: "\n") }
                }
                revisione = true
            } catch { errore = error.localizedDescription }
        }
    }

    private func elimina(conSpesa: Bool) {
        eliminato = true
        SalvataggioScansione.elimina(scontrino, conSpesa: conSpesa, in: context)
        Contanti.aggiorna(in: context)
        do { try context.save(); dismiss() } catch {
            context.rollback()
            eliminato = false
            errore = error.localizedDescription
        }
    }
}

/// Come è stato pagato, e se la banca l'ha già detto.
private struct RigaPagamentoScontrino: View {
    let scontrino: Scontrino
    let movimento: Movimento
    /// L'altra parte di un pagamento misto: ha la sua riga.
    let parte: Movimento?

    var body: some View {
        let contanti = movimento.conto?.tipo == .contanti, arrivato = !contanti && movimento.idEsterno != nil
        let pagato = abs(Abbinamento.nelConto(movimento)), valuta = movimento.valutaOriginale ?? "EUR"
        // in un'altra valuta la differenza è il cambio
        let altro = valuta == scontrino.valuta && (parte == nil || valuta == "EUR") ? (abs(scontrino.totale) - pagato - abs(parte?.importo ?? 0)).centesimi : 0
        HStack(spacing: 12) {
            Image(systemName: contanti ? "banknote" : arrivato ? "creditcard" : "clock").font(.title3).foregroundStyle(Tinta.secondario).frame(width: 30)
            RigaConValore(valore: Text(pagato.valuta(valuta))) {
                Text(contanti ? String(localized: "In contanti") : arrivato ? movimento.conto?.nome ?? String(localized: "Con la carta") : String(localized: "Con la carta"))
                Group {
                    if arrivato { Text(String(localized: "Addebitato il \(movimento.data.giornoMese)").eliso) }
                    else if !contanti { Text("L'addebito non è ancora arrivato: si collega da solo.") }
                    if altro >= 0.01, !contanti || parte == nil { Text("Il resto, \(altro.valuta(scontrino.valuta)), con buoni o in altro modo") }
                }
                .font(.footnote).foregroundStyle(Tinta.secondario)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
