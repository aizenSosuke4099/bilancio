import SwiftUI
import SwiftData

/// Aggiunta o modifica di uno strumento. Dall'ISIN cerca i listini su Yahoo e compila nome, valuta e prezzo.
struct StrumentoEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let strumento: Strumento?
    /// Controparte di un versamento da assegnare: lo strumento nasce per lei.
    var piattaformaProposta: String?
    /// Chiamata quando l'utente elimina lo strumento (chi apre l'editor chiude il dettaglio).
    var onElimina: (() -> Void)? = nil

    @Query(sort: \Strumento.creatoIl, order: .reverse) private var altri: [Strumento]

    private static let altra = "__altra"

    @State private var tipo: TipoStrumento = .etf
    @State private var isin = ""
    @State private var nome = ""
    @State private var nomeAutomatico = ""
    @State private var ticker: String?
    @State private var listini: [Prezzi.Listino] = []
    @State private var cercando = false
    @State private var quotazione: Prezzi.Quotazione?
    /// "" = da scegliere: una piattaforma proposta a caso finirebbe salvata.
    @State private var piattaforma = ""
    @State private var piattaformaAltra = ""
    @State private var valuta = "EUR"
    @State private var valoreManuale = false
    @State private var cedola = ""
    @State private var conScadenza = false
    @State private var scadenza = Date()
    @State private var fondoPensioneItaliano = false
    @State private var archiviato = false
    // posizione iniziale (solo per un nuovo strumento)
    @State private var conSituazione = true
    @State private var quoteIniziali = ""
    @State private var versatoIniziale = ""
    @State private var valoreIniziale = ""
    @State private var dataIniziale = Date()
    @State private var caricato = false
    @State private var chiediElimina = false
    @State private var tickerScritto = ""
    @State private var esitoTicker: String?
    @State private var salvando = false
    @State private var errore: String?

    private var isinPulito: String { isin.trimmingCharacters(in: .whitespaces).uppercased() }
    private var isinObbligatorio: Bool { tipo.quotato && tipo != .cripto }
    private var isinOK: Bool { isinPulito.isEmpty ? !isinObbligatorio : CalcoliInvestimenti.isinValido(isinPulito) }
    private var nomePiattaforma: String { piattaforma == Self.altra ? piattaformaAltra.trimmingCharacters(in: .whitespaces) : piattaforma }
    private var conQuote: Bool { !valoreManuale }
    /// La ricerca per ISIN è finita: ticker e altre scelte servono solo da qui in poi.
    private var cercato: Bool { CalcoliInvestimenti.isinValido(isinPulito) && !cercando }
    /// Quelle note e quelle che usi già.
    private var piattaforme: [String] {
        Portafoglio.piattaformeNote + Set(altri.map(\.piattaforma)).subtracting(Portafoglio.piattaformeNote + [""]).sorted()
    }
    private var valute: [String] { Array(Set(["EUR", "CHF", "USD", "GBP", valuta])).sorted { $0 == "EUR" ? true : ($1 == "EUR" ? false : $0 < $1) } }

    private var situazioneOK: Bool {
        guard strumento == nil, conSituazione else { return true }
        let versato = leggiNumero(versatoIniziale) ?? 0
        if conQuote { return (leggiNumero(quoteIniziali) ?? 0) > 0 && versato >= 0 }
        return versato > 0 || (leggiNumero(valoreIniziale) ?? 0) > 0
    }

    private var valido: Bool {
        !nome.trimmingCharacters(in: .whitespaces).isEmpty && isinOK && !nomePiattaforma.isEmpty && situazioneOK
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Tipo", selection: $tipo) {
                        ForEach(TipoStrumento.allCases) { Text($0.etichetta).tag($0) }
                    }
                    LabeledContent("ISIN") {
                        TextField(isinObbligatorio ? "IE00…" : "Facoltativo", text: $isin)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.primary)
                    }
                    if !isinPulito.isEmpty && !CalcoliInvestimenti.isinValido(isinPulito) {
                        Text(isinPulito.count == 12 ? "Cifra di controllo errata: ricontrolla l'ISIN." : "L'ISIN ha 12 caratteri: 2 lettere del paese, 9 caratteri, 1 cifra.")
                            .font(.caption).foregroundStyle(Tinta.spese)
                    }
                    if cercando {
                        HStack { ProgressView(); Text("Cerco su Yahoo Finance…").foregroundStyle(Tinta.secondario) }
                    } else if !listini.isEmpty || ticker != nil {
                        Picker("Listino", selection: $ticker) {
                            Text("Nessuno (prezzo a mano)").tag(String?.none)
                            ForEach(listini) { l in
                                Text("\(l.simbolo) · \(l.borsa)").tag(Optional(l.simbolo))
                            }
                            if let t = ticker, !listini.contains(where: { $0.simbolo == t }) {
                                Text(t).tag(Optional(t))
                            }
                        }
                    }
                    if let q = quotazione {
                        LabeledContent("Prezzo", value: q.prezzo.valuta(q.valuta) + (tipo == .obbligazione ? " (%)" : ""))
                        // il nome che Yahoo dà a questo ticker: deve essere lo strumento che intendi
                        if let n = q.nome { LabeledContent("Su Yahoo", value: n) }
                    }
                    LabeledContent("Nome") { TextField("Come vuoi chiamarlo", text: $nome).multilineTextAlignment(.trailing).foregroundStyle(.primary) }
                    if tipo.quotato && (cercato || tipo == .cripto) {
                        LabeledContent("Ticker") {
                            HStack {
                                TextField("Se il listino è sbagliato", text: $tickerScritto)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .multilineTextAlignment(.trailing)
                                    .foregroundStyle(.primary)
                                    .onSubmit { Task { await usaTicker() } }
                                if !tickerScritto.isEmpty { Button("Usa") { Task { await usaTicker() } }.buttonStyle(.borderless) }
                            }
                        }
                        if let esitoTicker { Text(esitoTicker).font(.caption).foregroundStyle(Tinta.spese) }
                    }
                    if cercato, tipo == .etf,
                       let scheda = URL(string: "https://www.justetf.com/\(Bundle.main.preferredLocalizations.first == "it" ? "it" : "en")/etf-profile.html?isin=\(isinPulito)") {
                        Link("Controlla su justETF", destination: scheda)
                    }
                } footer: {
                    if cercato && listini.isEmpty && ticker == nil {
                        Text("Yahoo non ha questo strumento: il prezzo lo scrivi tu, quando vuoi.").foregroundStyle(Tinta.secondario)
                    } else if cercato {
                        Text("Controlla che nome e valuta siano quelli giusti.").foregroundStyle(Tinta.secondario)
                    } else if isinObbligatorio {
                        Text("Dall'ISIN trovo da solo nome, borsa e prezzo.").foregroundStyle(Tinta.secondario)
                    } else {
                        Text("Di fondi pensione e gestioni il valore lo aggiorni tu, quando arriva il rendiconto.").foregroundStyle(Tinta.secondario)
                    }
                }

                Section {
                    Picker("Piattaforma", selection: $piattaforma) {
                        if piattaforma.isEmpty { Text("Scegli…").tag("") }
                        ForEach(piattaforme, id: \.self) { Text($0).tag($0) }
                        Text("Altra…").tag(Self.altra)
                    }
                    if piattaforma == Self.altra {
                        LabeledContent("Quale") { TextField("Come la scrive la banca", text: $piattaformaAltra).multilineTextAlignment(.trailing).foregroundStyle(.primary) }
                    }
                    // la valuta di un listino la dice Yahoo
                    if quotazione == nil {
                        Picker("Valuta", selection: $valuta) {
                            ForEach(valute, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    if cercato || strumento != nil { Toggle("Valore aggiornato a mano", isOn: $valoreManuale) }
                } footer: {
                    Text("Il nome della piattaforma mi serve per riconoscere i versamenti sull'estratto conto.").foregroundStyle(Tinta.secondario)
                }

                if tipo == .obbligazione {
                    Section {
                        CampoNumeroInvestimenti(titolo: "Cedola annua", testo: $cedola, unita: "%")
                        Toggle("Ha una scadenza", isOn: $conScadenza)
                        if conScadenza { DatePicker("Scadenza", selection: $scadenza, displayedComponents: .date) }
                    } header: {
                        Text("Obbligazione")
                    } footer: {
                        Text("Il prezzo è in % del nominale; le quote sono il valore nominale posseduto.").foregroundStyle(Tinta.secondario)
                    }
                }

                if tipo == .fondoPensione {
                    Section {
                        Toggle("Fondo pensione italiano (deducibile)", isOn: $fondoPensioneItaliano)
                    } footer: {
                        Text("Il dettaglio mostra quanto puoi ancora dedurre: fino a \(Portafoglio.limiteDeducibile(anno: Date().anno).euro) l'anno.").foregroundStyle(Tinta.secondario)
                    }
                }

                if strumento == nil {
                    Section {
                        Picker("Posizione iniziale", selection: $conSituazione) {
                            Text("Lo possiedo già").tag(true)
                            Text("Parto da zero").tag(false)
                        }
                        .pickerStyle(.segmented)
                        if conSituazione {
                            if conQuote { CampoNumeroInvestimenti(titolo: tipo == .obbligazione ? "Nominale posseduto" : "Quote possedute", testo: $quoteIniziali) }
                            CampoNumeroInvestimenti(titolo: "Totale versato", testo: $versatoIniziale, unita: valuta)
                            if !conQuote || quotazione == nil { CampoNumeroInvestimenti(titolo: "Valore attuale", testo: $valoreIniziale, unita: valuta) }
                            DatePicker("Alla data del", selection: $dataIniziale, in: ...Date(), displayedComponents: .date)
                        }
                    } footer: {
                        Text(conSituazione ? "Li trovi nell'app della piattaforma. I versamenti fino a quella data sono già compresi: non li conto due volte."
                                           : "Gli acquisti arrivano da soli con i movimenti della banca, anche quelli già importati.").foregroundStyle(Tinta.secondario)
                    }
                }

                if strumento != nil {
                    Section {
                        Toggle("Archiviato", isOn: $archiviato)
                        Button("Elimina strumento", role: .destructive) { chiediElimina = true }
                    } footer: {
                        Text("Gli strumenti archiviati non contano nei totali. Eliminando lo strumento si cancellano anche le sue operazioni.").foregroundStyle(Tinta.secondario)
                    }
                }
            }
            .menuLeggibili()
            .navigationTitle(strumento == nil ? "Nuovo strumento" : "Modifica strumento")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Salva") { salva() }.disabled(!valido || salvando) }
            }
            .confirmationDialog("Eliminare \(nome)?", isPresented: $chiediElimina, titleVisibility: .visible) {
                Button("Elimina", role: .destructive) {
                    dismiss()
                    onElimina?()
                }
            } message: {
                Text("Si cancellano anche operazioni e valutazioni. I movimenti dei conti restano.")
            }
            .onAppear(perform: carica)
            .alert(errore ?? "", isPresented: Binding(get: { errore != nil }, set: { if !$0 { errore = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .onChange(of: tipo) { _, nuovo in
                guard strumento == nil else { return }
                valoreManuale = !nuovo.quotato
                fondoPensioneItaliano = nuovo == .fondoPensione && valuta == "EUR"
            }
            .onChange(of: valuta) { _, nuova in if strumento == nil && nuova != "EUR" { fondoPensioneItaliano = false } }
            .task(id: isinPulito) { await cercaListini() }
            .onChange(of: ticker) { _, nuovo in
                Task { await scegliListino(nuovo) }
            }
        }
    }

    // MARK: - Azioni

    private func carica() {
        guard !caricato else { return }
        caricato = true
        guard let s = strumento else {
            valoreManuale = !tipo.quotato
            // di solito se ne aggiungono più d'uno della stessa piattaforma
            if let p = piattaformaProposta ?? altri.first?.piattaforma, !p.isEmpty { scegli(piattaforma: p) }
            return
        }
        tipo = s.tipo
        isin = s.isin
        nome = s.nome
        ticker = s.ticker
        scegli(piattaforma: s.piattaforma)
        valuta = s.valuta
        valoreManuale = s.valoreManuale
        cedola = CalcoliInvestimenti.testoNumero(s.cedola)
        conScadenza = s.scadenza != nil
        scadenza = s.scadenza ?? Date()
        fondoPensioneItaliano = s.fondoPensioneItaliano
        archiviato = s.archiviato
    }

    private func scegli(piattaforma p: String) {
        if piattaforme.contains(p) { piattaforma = p } else { piattaforma = Self.altra; piattaformaAltra = p }
    }

    private func cercaListini() async {
        guard CalcoliInvestimenti.isinValido(isinPulito) else { listini = []; cercando = false; return }
        // modifica: l'ISIN salvato ha già il suo listino, non si rifà la ricerca all'apertura
        if let s = strumento, s.isin == isinPulito, s.ticker != nil, listini.isEmpty, ticker == s.ticker { return }
        cercando = true
        let trovati = await Prezzi.cerca(isin: isinPulito)
        guard !Task.isCancelled else { return }
        cercando = false
        listini = trovati
        if let primo = trovati.first, ticker == nil || !trovati.contains(where: { $0.simbolo == ticker }) {
            ticker = primo.simbolo
        }
    }

    private func scegliListino(_ simbolo: String?) async {
        guard let simbolo else { quotazione = nil; return }
        if let l = listini.first(where: { $0.simbolo == simbolo }), nome.isEmpty || nome == nomeAutomatico {
            nome = l.nome
            nomeAutomatico = l.nome
        }
        guard let q = await Prezzi.quotazione(simbolo), ticker == simbolo else { return }
        quotazione = q
        valuta = q.valuta
        if nome.isEmpty, let n = q.nome { nome = n; nomeAutomatico = n }
    }

    /// Ticker scritto a mano: vale solo se Yahoo lo conosce. Nome, valuta e prezzo trovati compaiono subito, per controllo.
    private func usaTicker() async {
        let t = tickerScritto.trimmingCharacters(in: .whitespaces).uppercased()
        guard !t.isEmpty else { return }
        esitoTicker = nil
        guard await Prezzi.quotazione(t) != nil else {
            esitoTicker = String(localized: "Yahoo Finance non conosce il ticker \(t).")
            return
        }
        ticker = t   // prezzo, valuta e nome li carica scegliListino
        tickerScritto = ""
    }

    private func salva() {
        salvando = true
        Task {   // «Salva» torna toccabile solo se non riesce: mentre il foglio si chiude, un altro tocco aggiungerebbe un secondo strumento
            var prezzoAllora: Double?
            if strumento == nil && conSituazione {
                // La situazione iniziale fissa il cambio del giorno: per una valuta mai vista va scaricato prima,
                // altrimenti varrebbe 1 per sempre e l'app mostrerebbe un guadagno mai avuto.
                if Portafoglio.cambioNoto(valuta) == nil {
                    guard let c = await Prezzi.cambio(valuta) else {
                        errore = String(localized: "Non riesco a scaricare il cambio \(valuta) → EUR, che serve per registrare quanto hai versato. Riprova con la rete attiva.")
                        salvando = false
                        return
                    }
                    Portafoglio.salvaCambio(valuta, c)
                }
                if conQuote, let t = ticker { prezzoAllora = await Prezzi.prezzo(t, al: dataIniziale) }
            }
            salvaOra(prezzoAllora: prezzoAllora)
            await Prezzi.scaricaCambiMancanti(in: context)
            await PAC.generaSeServe(in: context)   // i versamenti già arrivati per questa piattaforma
        }
    }

    private func salvaOra(prezzoAllora: Double?) {
        let s = strumento ?? Strumento(nome: nome, isin: isinPulito, tipo: tipo, piattaforma: nomePiattaforma, valuta: valuta)
        if strumento == nil { context.insert(s) }
        s.nome = nome.trimmingCharacters(in: .whitespaces)
        s.isin = isinPulito
        s.tipo = tipo
        if s.ticker != ticker { s.ultimoPrezzo = nil; s.ultimoPrezzoData = nil }
        s.ticker = ticker
        s.piattaforma = nomePiattaforma
        s.valuta = valuta
        s.valoreManuale = valoreManuale
        s.cedola = tipo == .obbligazione ? leggiNumero(cedola) : nil
        s.scadenza = tipo == .obbligazione && conScadenza ? scadenza : nil
        s.fondoPensioneItaliano = tipo == .fondoPensione && fondoPensioneItaliano
        s.archiviato = archiviato
        if let q = quotazione, q.valuta == valuta {
            s.ultimoPrezzo = q.prezzo
            s.ultimoPrezzoData = q.data ?? Date()
        }
        if strumento == nil && conSituazione { creaSituazione(s, prezzoAllora: prezzoAllora) }
        try? context.save()
        dismiss()
    }

    /// Un'operazione che riassume quanto posseduto e il valore di quel giorno: così ciò che era già maturato non sembra un
    /// guadagno di quest'anno.
    private func creaSituazione(_ s: Strumento, prezzoAllora: Double?) {
        let versato = leggiNumero(versatoIniziale) ?? 0, scritto = leggiNumero(valoreIniziale).flatMap { $0 > 0 ? $0 : nil }
        let quote = conQuote ? (leggiNumero(quoteIniziali) ?? 0) : 0, fattore = tipo == .obbligazione ? 100.0 : 1
        let op = Operazione(data: dataIniziale, tipo: conQuote ? .acquisto : .versamento, quote: quote, prezzo: quote > 0 ? versato / quote * fattore : 0,
                            importo: versato, cambioEUR: Portafoglio.cambio(valuta))
        op.nota = String(localized: "Situazione iniziale")
        context.insert(op)
        op.strumento = s
        if quote > 0, s.ultimoPrezzo == nil, let scritto {
            s.ultimoPrezzo = scritto / quote * fattore
            s.ultimoPrezzoData = dataIniziale
        }
        if let valore = scritto ?? prezzoAllora.map({ quote * $0 / fattore }) {
            let v = Valutazione(data: dataIniziale, valore: valore)
            context.insert(v)
            v.strumento = s
        }
    }
}
