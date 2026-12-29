import SwiftUI
import SwiftData

/// Le spese di una voce del 730, con il conto spiegato.
struct GruppoFiscaleView: View {
    let stato: StatoFisco
    let voce: String

    var body: some View {
        let p = stato.prospetto
        List {
            if let g = p.gruppo(voce) {
                TestaElenco { conto(g, p) }
                if [VoceSpeciale.affitto, VoceSpeciale.mutuo, "universitaNonStatale"].contains(voce) {
                    Section {
                        NavigationLink { VistaInterna(stato: stato, pagina: .situazione) } label: { Text(voce == VoceSpeciale.affitto ? "Dati del contratto" : voce == VoceSpeciale.mutuo ? "Interessi e anno del contratto" : "Area e zona del corso") }
                    }
                }
                if voce == "sanitarie", !p.differenze.isEmpty { differenze(p) }
                Section {
                    ForEach(g.spese) { riga($0) }
                } header: {
                    if !g.spese.isEmpty { Text(g.spese.count == 1 ? "1 pagamento" : "\(g.spese.count) pagamenti") }
                } footer: {
                    if let d = SpeseFiscali.documento(voce, p.regole) { Text("Da tenere: \(d). Si conserva fino al \(Fisco.giorno(.documenti, anno: stato.anno)?.breve ?? "").").foregroundStyle(Tinta.secondario) }
                }
            } else {
                ContentUnavailableView("Nessuna spesa", systemImage: "tray", description: Text("Quando ne segni una la trovi qui.").foregroundStyle(Tinta.secondario))
            }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle(SpeseFiscali.nome(voce))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { stato.aggiorna() }
    }

    private func conto(_ g: Prospetto.Gruppo, _ p: Prospetto) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if g.voce == VoceSpeciale.affitto {
                if let a = p.affitto, a.giorni > 0 {
                    Cifra(p.risultato == nil ? String(localized: "Fino a \(g.vale.euroInteri)") : p.esito[37].euroInteri)
                    Text(p.motivoAffitto).font(.subheadline).foregroundStyle(Tinta.secondario)
                } else { Text("Per calcolare la detrazione mi servono i dati del contratto.") }
            } else {
                Cifra(g.totale.euroInteri)
                Text(spiegazione(g, p)).font(.subheadline).foregroundStyle(Tinta.secondario)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func spiegazione(_ g: Prospetto.Gruppo, _ p: Prospetto) -> String {
        guard let s = p.regole.spesa(g.voce) ?? (g.voce == VoceSpeciale.mutuo ? p.regole.spese.first { $0.gruppo == "mutuo" } : nil) else { return "" }
        if s.tipo == "detrazioneARate" { return String(localized: "Si detraggono in dieci anni, con regole che questo calcolo non comprende.") }
        if g.deduzione {
            var t = String(localized: "\(g.vale.euroInteri) si tolgono dal reddito prima di calcolare le tasse.")
            if g.voce == "previdenzaComplementare" {
                let spazio = Fisco.spazioFondoPensione(p)
                t += " " + (spazio > 0 ? String(localized: "Per il \(String(p.anno)) il massimo è \(p.legge.previdenzaComplementare.limite.euroInteri), compresi i contributi in busta paga: ne restano \(spazio.euroTondo).")
                            : String(localized: "Hai raggiunto il massimo di \(p.legge.previdenzaComplementare.limite.euroInteri). Dillo al fondo entro fine anno prossimo: la parte in più non verrà tassata quando la ritiri."))
            }
            return t
        }
        let percentuale = (s.percentuale ?? 0).double.quote
        // con la CU si conosce il reddito, quindi la cifra è quella vera e non il massimo
        let vale = p.risultato == nil ? String(localized: "fino a \(g.vale.euroInteri)") : g.vale.euroInteri
        if s.franchigia > 0, g.vale == 0 { return String(localized: "Contano solo sopra i \(s.franchigia.euroInteri) nell'anno: per ora non valgono nulla.") }
        if s.franchigia > 0 {
            let massimo = s.massimo.map { g.totale > $0 ? String(localized: "Contano al massimo \($0.euroInteri). ") : "" } ?? ""
            return massimo + String(localized: "I primi \(s.franchigia.euroInteri) non contano: è la franchigia. Del resto si detrae il \(percentuale)%: \(vale).")
        }
        let importo = Decimal(g.totale.double) * (s.percentuale ?? 0) / 100
        if importo.tondo() > g.vale + 1, let m = s.massimo { return String(localized: "Contano al massimo \(m.euroInteri). Si detrae il \(percentuale)%: \(vale).") }
        return String(localized: "Si detrae il \(percentuale)%: \(vale).")
    }

    @ViewBuilder private func riga(_ s: SpesaFiscale) -> some View {
        let etichetta = HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.nome)
                if s.prova != .certificazione {   // contratto e certificazione valgono per tutti: ripeterlo a ogni rata non aiuta
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: s.prova == .manca ? "exclamationmark.circle" : s.prova == .attesaFile ? "clock" : s.prova == .nonServe ? "minus.circle" : "checkmark.circle").foregroundStyle(s.prova == .manca ? AnyShapeStyle(Tinta.avviso) : AnyShapeStyle(Tinta.secondario)).accessibilityHidden(true)
                        Text(prova(s))
                    }
                    .font(.footnote).foregroundStyle(Tinta.secondario)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if voce != VoceSpeciale.affitto && voce != VoceSpeciale.mutuo { Text(s.importo.double.euro).monospacedDigit() } else { Text((s.movimento.map { -$0.impatto } ?? 0).euro).monospacedDigit() }
                Text(s.data.giornoMese).font(.footnote).foregroundStyle(Tinta.secondario)
            }
            .fixedSize()
        }
        if let m = s.movimento, m.tipo == .spesa { NavigationLink { VistaInterna(stato: stato, pagina: .spesa(m.persistentModelID)) } label: { etichetta } }
        else if let d = s.documento { NavigationLink { VistaInterna(stato: stato, pagina: .documento(d.id)) } label: { etichetta } }
        else { NavigationLink(value: Destinazione.investimenti) { etichetta } }
    }

    private func prova(_ s: SpesaFiscale) -> String {
        switch s.prova {
        case .scontrino: String(localized: "Con lo scontrino")
        case .fileTS: String(localized: "Nel file del Sistema TS")
        case .attesaFile: String(localized: "Basterà il file del Sistema TS")
        case .certificazione: ""
        case .manca: String(localized: "Manca il documento")
        case .nonServe: String(localized: "Il massimo è già raggiunto")
        }
    }

    private func differenze(_ p: Prospetto) -> some View {
        Section {
            ForEach(p.differenze) { d in
                switch d {
                case .contanti(_, let m):
                    differenza(m, String(localized: "Pagata con carta, ma il Sistema TS la dà in contanti"), String(localized: "La precompilata la lascerà fuori. Se la aggiungi tu vale fino a \(p.recupera(d).euroInteri): servono la fattura e la prova del pagamento."))
                case .assente(let m):
                    differenza(m, String(localized: "Non è nel file del Sistema TS"), String(localized: "Nella precompilata non ci sarà. Se la aggiungi tu vale fino a \(p.recupera(d).euroInteri): serve il documento."))
                case .esclusa(let doc, let m):
                    differenza(m, String(localized: "Hai detto di no, ma è nel file"), String(localized: "Chi l'ha incassata ha comunicato \(doc.quota(voce: doc.voce, conCarta: true).double.euro) di spese che si detraggono: tocca per cambiare risposta."))
                }
            }
        } header: { Text("Confronto con il Sistema TS") } footer: {
            Text("Se accetti la precompilata così com'è, l'Agenzia non ti chiede i documenti delle spese che contiene. Se la cambi può controllare ciò che hai cambiato.").foregroundStyle(Tinta.secondario)
        }
    }

    private func differenza(_ m: Movimento, _ titolo: String, _ testo: String) -> some View {
        NavigationLink { VistaInterna(stato: stato, pagina: .spesa(m.persistentModelID)) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(m.titolo), \((-m.importo).euro)").font(.subheadline).foregroundStyle(Tinta.secondario)
                Text(titolo).font(.headline)
                Text(testo).font(.footnote).foregroundStyle(Tinta.secondario)
            }
        }
    }
}

/// Come entra nel 730 un singolo pagamento: si può sempre correggere a mano.
struct SpesaFiscaleView: View {
    @Bindable var movimento: Movimento
    var cambiato: () -> Void = {}
    @Environment(\.modelContext) private var context
    @State private var importo = ""
    /// Il documento del file del Sistema TS che corrisponde a questo pagamento.
    @State private var documento: DocumentoTS?
    @FocusState private var scrivo: Bool

    private var regole: Regole730 { .attuali }
    private var anno: Int { movimento.giornoFiscale.anno }
    private var segnato: Bool { !movimento.voceFiscale.isEmpty && movimento.voceFiscale != VoceSpeciale.no }
    private var conPolizza: Bool { ArchivioFiscale.dati(anno, in: context).rimborsiDaPolizza.contains(movimento.identitaFiscale) }

    var body: some View {
        if Fisco.esiste(movimento) { modulo } else { ContentUnavailableView("Non c'è più", systemImage: "trash", description: Text("È stato eliminato o unito a un altro.").foregroundStyle(Tinta.secondario)) }
    }

    private var modulo: some View {
        Form {
            Section { NavigationLink(value: Destinazione.movimento(movimento.persistentModelID)) { RigaMovimento(movimento: movimento) } }
            Section {
                Picker("Voce", selection: Binding(get: { movimento.voceFiscale }, set: scegli)) {
                    Text("Da decidere").tag("")
                    Text("Non va nel 730").tag(VoceSpeciale.no)
                    Section { ForEach(consuete, id: \.self) { Text(SpeseFiscali.nome($0)).tag($0) } }
                    Section("Altre voci") { ForEach(rare, id: \.self) { Text(SpeseFiscali.nome($0)).tag($0) } }
                }
                .pickerStyle(.navigationLink)
                if segnato, ![VoceSpeciale.affitto, VoceSpeciale.mutuo].contains(movimento.voceFiscale) {
                    LabeledContent("Quanto conta") {
                        HStack(spacing: 4) {
                            TextField("0,00", text: $importo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).focused($scrivo).onSubmit(salvaImporto)
                            Text(verbatim: "€").foregroundStyle(Tinta.secondario)
                        }
                    }
                    LabeledContent("Per chi") { TextField("Per me", text: $movimento.personaFiscale).multilineTextAlignment(.trailing) }
                    if movimento.rimborsato > 0 || (movimento.quotaAltri ?? 0) > 0 {
                        Toggle("Rimborsata da una polizza che pago io", isOn: Binding(get: { conPolizza }, set: polizza))
                    }
                }
            } footer: { Text(spiegazione).foregroundStyle(Tinta.secondario) }
            if segnato {
                Section("Documento") {
                    if let s = movimento.scontrino { NavigationLink { ScontrinoDettaglioView(scontrino: s) } label: { Label("Scontrino \(s.negozio)", systemImage: "receipt") } }
                    if let documento { NavigationLink { DocumentoTSView(documento: documento) } label: { Label("Nel file del Sistema TS", systemImage: "checkmark.circle") } }
                    if documento != nil { nota("In caso di controllo basta il prospetto del Sistema TS, con una tua dichiarazione.") }
                    else if movimento.scontrino == nil {
                        if let d = SpeseFiscali.documento(movimento.voceFiscale) { nota("Serve: \(d).") }
                        nota("Fotografa lo scontrino o la fattura dalla scheda Scansiona: lo collego da solo a questo pagamento.")
                    }
                }
            }
        }
        .navigationTitle("Nel 730/\(String(anno + 1))")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if Fisco.esiste(movimento) { leggiImporto() } }
        .task {
            let ts = ArchivioFiscale.dati(anno, in: context).ts, giorno = movimento.data, vicini = Contabilita.movimenti(da: giorno.aggiungendo(giorni: -10), a: giorno.aggiungendo(giorni: 11), in: context)
            documento = FileTS.abbina(ts, vicini).first { $0.value === movimento }.flatMap { k, _ in ts.first { $0.id == k } }
        }
        .onChange(of: scrivo) { _, ora in if !ora { salvaImporto() } }
        .onDisappear { if Fisco.esiste(movimento) { salvaImporto(); try? context.save() }; cambiato() }
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Fatto") { scrivo = false } } }
    }

    private func nota(_ testo: LocalizedStringKey) -> some View { Text(testo).font(.subheadline).foregroundStyle(Tinta.secondario) }

    private var consuete: [String] {
        ["sanitarie", "veterinarie", "abbonamentoTrasporti", "scuola", "universitaStatale", "universitaNonStatale", "sportRagazzi", VoceSpeciale.affitto, "affittoStudenti", VoceSpeciale.mutuo, "ets", "volontariato", "erogazioniUmanitarie"]
    }
    private var rare: [String] { regole.spese.map(\.id).filter { !consuete.contains($0) && !$0.hasPrefix("mutuo20") && !["mutuoFino2021", "mutuoDal2025", "previdenzaComplementare"].contains($0) } }

    private var spiegazione: String {
        if movimento.voceFiscale.isEmpty { return String(localized: "Finché non decidi, questa spesa non conta.") }
        guard segnato else { return String(localized: "Vale solo per questo pagamento.") }
        if movimento.inContanti, let s = regole.spesa(movimento.voceFiscale) {
            if s.pagamento == "tracciabile" { return String(localized: "Pagata in contanti: questa voce si detrae solo se pagata con carta, bonifico o app. Non la conto.") }
            if s.pagamento == "tracciabileConEccezioni" { return String(localized: "In contanti valgono solo farmaci, dispositivi medici e strutture pubbliche o convenzionate.") }
        }
        if DomandaFiscale.Tipo.parziali.contains(movimento.voceFiscale) { return String(localized: "Scrivi solo la parte di premio per i rischi coperti dalla detrazione: è nella quietanza.") }
        if movimento.quotaFiscale(polizza: conPolizza).double < -movimento.importo - 0.005 {
            return String(localized: "Su \((-movimento.importo).euro) pagati conta solo la parte che si detrae ed è rimasta a tuo carico.")
        }
        return SpeseFiscali.perche(movimento, conFile: documento != nil)
    }

    private func scegli(_ voce: String) {
        movimento.voceFiscale = voce
        movimento.importoFiscale = DomandaFiscale.Tipo.parziali.contains(voce) ? 0 : nil
        leggiImporto()
        try? context.save()
    }

    private func leggiImporto() { importo = movimento.quotaFiscale(polizza: conPolizza).double.formatted(.number.precision(.fractionLength(2))) }

    private func salvaImporto() {
        guard segnato, let v = leggiNumero(importo), v >= 0, v <= max(0, -movimento.importo) + 0.005 else { return leggiImporto() }
        if Decimal(centesimi: v) != movimento.quotaFiscale(polizza: conPolizza) { movimento.importoFiscale = v.centesimi }
        leggiImporto()
    }

    private func polizza(_ si: Bool) {
        var d = ArchivioFiscale.dati(anno, in: context)
        d.rimborsiDaPolizza.removeAll { $0 == movimento.identitaFiscale }
        if si { d.rimborsiDaPolizza.append(movimento.identitaFiscale) }
        ArchivioFiscale.salva(d, anno: anno, in: context)
        leggiImporto()
    }
}

/// La riga da mettere nella pagina di un movimento: dice se va nel 730 e apre il dettaglio.
struct RigaFiscaleMovimento: View {
    let movimento: Movimento

    var body: some View {
        NavigationLink { SpesaFiscaleView(movimento: movimento) } label: {
            LabeledContent {
                Text(movimento.voceFiscale == VoceSpeciale.no ? String(localized: "No") : !movimento.voceFiscale.isEmpty ? SpeseFiscali.nome(movimento.voceFiscale)
                     : SpeseFiscali.domanda(movimento, familiari: true) != nil ? String(localized: "Da guardare") : String(localized: "No"))
            } label: { Label("Nel 730", systemImage: "doc.text") }
        }
    }
}

/// Un documento del file del Sistema TS senza un pagamento nell'app.
struct DocumentoTSView: View {
    let documento: DocumentoTS

    var body: some View {
        List {
            Section {
                LabeledContent("Pagato il", value: documento.pagamento.breve)
                LabeledContent("Totale", value: documento.totale.double.euro)
                if !documento.numero.isEmpty { LabeledContent("Numero", value: documento.numero) }
                if let t = documento.tracciato { LabeledContent("Pagamento", value: t ? String(localized: "Con carta o bonifico") : String(localized: "In contanti")) }
            }
            Section {
                ForEach(Array(documento.voci.enumerated()), id: \.offset) { _, v in LabeledContent(v.tipo, value: (v.importo - v.rimborso).double.euro) }
            } header: { Text("Cosa c'è dentro") } footer: {
                if documento.esclusi > 0 { Text("Le «altre spese» di solito sono integratori o parafarmaci: non le conto.").foregroundStyle(Tinta.secondario) }
            }
        }
        .navigationTitle(documento.nome)
        .navigationBarTitleDisplayMode(.inline)
    }
}
