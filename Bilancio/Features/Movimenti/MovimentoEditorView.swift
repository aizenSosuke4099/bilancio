import SwiftUI
import SwiftData

/// Crea (movimento == nil) o modifica un movimento. Si presenta in un foglio, dentro un NavigationStack, oppure come pagina.
struct MovimentoEditorView: View {
    let movimento: Movimento?
    /// Aperto da un elenco: si torna con la freccia, e "Annulla" compare solo se c'è qualcosa da perdere.
    var inPagina = false

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Conto> { !$0.archiviato }, sort: \Conto.ordine) private var conti: [Conto]

    @State private var tipo: TipoMovimento
    @State private var importoTesto: String
    /// Spesa: rimborso. Giroconto: entra su questo conto. Investimento: disinvestimento.
    @State private var positivo: Bool
    @State private var data: Date
    @State private var titolo: String
    @State private var categoria: Categoria?
    @State private var sottocategoria: String
    @State private var conto: Conto?
    @State private var nota: String
    /// Al distributore, facoltativi: cosa si è messo e quanto costava al litro.
    @State private var carburante: String
    @State private var prezzoLitro: String
    /// La correzione vale per tutto l'esercente, passato e futuro.
    @State private var perTutti = true
    /// Com'era quando l'editor si è aperto: una sincronizzazione può cambiarlo mentre l'utente scrive.
    @State private var aperto: Correzioni.Modifica?
    /// I movimenti dello stesso esercente, questo compreso.
    @State private var stessi: [Movimento] = []
    @State private var chiediElimina = false
    @State private var errore: String?
    /// Dopo l'eliminazione la vista non deve più leggere il modello (SwiftData chiuderebbe l'app).
    @State private var eliminato = false

    init(movimento: Movimento? = nil, inPagina: Bool = false) {
        self.movimento = movimento
        self.inPagina = inPagina
        _tipo = State(initialValue: movimento?.tipo ?? .spesa)
        // conti in valuta estera: si mostra e si modifica l'importo nella valuta del conto
        _importoTesto = State(initialValue: movimento.map { abs($0.importoOriginale ?? $0.importo).formatted(.number.precision(.fractionLength(2))) } ?? "")
        _positivo = State(initialValue: (movimento?.importo ?? -1) > 0)
        _data = State(initialValue: movimento?.data ?? Date())
        _titolo = State(initialValue: movimento?.titolo ?? "")
        _categoria = State(initialValue: movimento?.categoria)
        _sottocategoria = State(initialValue: movimento?.sottocategoria ?? "")
        _conto = State(initialValue: movimento?.conto)
        _nota = State(initialValue: movimento?.nota ?? "")
        _carburante = State(initialValue: movimento?.carburante?.nome ?? "")
        _prezzoLitro = State(initialValue: movimento?.prezzoUnitario?.formatted(.number.precision(.fractionLength(2...3))) ?? "")
        _aperto = State(initialValue: movimento.map(Correzioni.Modifica.init))
        // dietro un marketplace c'è di tutto: correggere un acquisto non dice niente degli altri
        _perTutti = State(initialValue: movimento.map { !Classificatore.correzioneSoloQui($0) } ?? true)
    }

    // MARK: Valori

    /// Valuta del conto scelto: l'importo si inserisce in questa valuta. Uno scontrino in franchi senza conto resta in franchi.
    private var valuta: String { conto?.valuta ?? movimento?.valutaOriginale ?? "EUR" }
    private var conCategoria: Bool { tipo == .spesa || tipo == .entrata }

    /// Importo con il segno deciso dal tipo (si inserisce sempre positivo).
    private var importoFirmato: Double? {
        guard let v = leggiNumero(importoTesto), v != 0, v.isFinite else { return nil }
        let a = abs(v).centesimi
        if tipo == .entrata { return a }
        return positivo ? a : -a
    }

    private var etichettaSegno: String? {
        switch tipo {
        case .spesa: String(localized: "Rimborso (entra denaro)")
        case .giroconto: String(localized: "In entrata su questo conto")
        case .investimento: String(localized: "Disinvestimento (rientro sul conto)")
        case .entrata: nil
        }
    }

    private var scelta: Correzioni.Scelta {
        let c = conCategoria ? categoria : nil
        return Correzioni.Scelta(titolo: titolo.trimmingCharacters(in: .whitespacesAndNewlines), tipo: tipo, categoria: c, sottocategoria: c == nil ? "" : sottocategoria.trimmingCharacters(in: .whitespaces))
    }

    private func corretto(_ m: Movimento) -> Bool { Correzioni.corretto(m, scelta) }

    private var alDistributore: Bool { tipo == .spesa && sottocategoria == "Carburante" }
    private var prezzoCarburante: Double? { alDistributore ? Carburante.prezzo(prezzoLitro) : nil }
    private func rifornimentoCambiato(_ m: Movimento) -> Bool { prezzoCarburante != m.prezzoUnitario || (prezzoCarburante != nil && carburante != m.carburante?.nome) }

    private var modificato: Bool {
        guard let m = movimento else { return true }
        return corretto(m) || rifornimentoCambiato(m) || Correzioni.importoCambiato(m, importoFirmato ?? 0, valuta: valuta) || data != m.data || conto?.persistentModelID != m.conto?.persistentModelID || nota != m.nota
    }

    /// Conti attivi più quello già assegnato se è archiviato (altrimenti il Picker resta senza selezione).
    private var contiScelta: [Conto] {
        if let c = movimento?.conto, c.archiviato { return conti + [c] }
        return conti
    }

    // MARK: Pagina

    var body: some View {
        if eliminato {
            Color(.systemGroupedBackground).ignoresSafeArea()
        } else if inPagina { modulo } else { modulo.destinazioni() }
    }

    private var modulo: some View {
        Form {
            Section {
                HStack {
                    Text(valuta == "EUR" ? "€" : valuta).font(.title2.bold()).foregroundStyle(Tinta.secondario)
                    TextField("0,00", text: $importoTesto)
                        .keyboardType(.decimalPad)
                        .font(.title2.bold().monospacedDigit())
                }
                TextField("Negozio o controparte", text: $titolo)
                DatePicker("Data", selection: $data, displayedComponents: .date)
                Picker("Tipo", selection: $tipo) { ForEach(TipoMovimento.allCases) { Text($0.etichetta).tag($0) } }
                if let etichettaSegno { Toggle(etichettaSegno, isOn: $positivo) }
            }

            if conCategoria {
                Section {
                    CampiCategoria(tipo: tipo, categoria: $categoria, sottocategoria: $sottocategoria)
                } footer: {
                    if let nota = notaScontrino { Text(nota).foregroundStyle(Tinta.secondario) }
                    else if let m = movimento, m.fonte == .ia, !corretto(m) { Text("È una proposta dell'app. Se è sbagliata correggila: vale per tutti i suoi movimenti.").foregroundStyle(Tinta.secondario) }
                }
            }

            if alDistributore { rifornimento }
            if let m = movimento, corretto(m), stessi.count > 1 || !m.chiave.isEmpty { valePer(m) }
            if let m = movimento { collegamenti(m) }

            Section {
                Picker("Conto", selection: $conto) {
                    Text("Nessuno").tag(Conto?.none)
                    ForEach(contiScelta) { c in Text(c.nome).tag(Optional(c)) }
                }
                TextField("Nota", text: $nota, axis: .vertical)
            } footer: {
                if let m = movimento, VoceMovimento(m).attendeBanca { Text("L'addebito non è ancora arrivato: si collega da solo.").foregroundStyle(Tinta.secondario) }
            }

            if let m = movimento, m.tipo == .spesa { Section { RigaFiscaleMovimento(movimento: m) } }

            if let m = movimento {
                Section {
                    LabeledContent("Origine", value: m.origine.etichetta)
                    if !m.descrizioneOriginale.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.idEsterno != nil ? "Descrizione della banca" : m.origine == .scontrino ? "Sullo scontrino" : "Com'è arrivato").font(.caption).foregroundStyle(Tinta.secondario)
                            Text(m.descrizioneOriginale).font(.callout).textSelection(.enabled)
                        }
                    }
                }
                Section { Button("Elimina movimento", role: .destructive) { chiediElimina = true } }
            }
        }
        .menuLeggibili()
        .navigationTitle(movimento == nil ? "Nuovo movimento" : "Movimento")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(inPagina && modificato)
        .toolbar {
            if !inPagina || modificato { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) { TastoSalva(azione: salva).disabled(importoFirmato == nil || !modificato) }
        }
        .onChange(of: tipo) { _, nuovo in
            positivo = (movimento?.importo ?? -1) > 0   // cambiare il tipo non cambia chi ha pagato chi: il segno resta quello della banca
            let t: TipoMovimento = nuovo == .entrata ? .entrata : .spesa
            if let c = categoria, c.tipo != t { categoria = nil; sottocategoria = "" }
        }
        .onAppear {
            // un movimento inserito a mano di solito è in contanti
            if movimento == nil, conto == nil { conto = conti.first { $0.tipo == .contanti } }
            if let m = movimento, stessi.isEmpty { stessi = m.titolo.isEmpty ? [m] : Correzioni.movimenti(di: m.titolo, in: context) }
        }
        .confirmationDialog("Eliminare il movimento?", isPresented: $chiediElimina, titleVisibility: .visible) {
            Button("Elimina", role: .destructive, action: elimina)
        } message: {
            Text("L'operazione non si può annullare.")
        }
        .alert("Impossibile salvare", isPresented: Binding(get: { errore != nil }, set: { if !$0 { errore = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errore ?? "")
        }
    }

    // MARK: Rifornimento

    private var rifornimento: some View {
        let tipi = Carburante.tipi, unita = tipi.first { $0.nome == carburante }?.unita ?? movimento?.carburante?.unita ?? "l"
        return Section {
            Picker("Carburante", selection: $carburante) {
                ForEach(tipi.map(\.nome) + (carburante.isEmpty || tipi.contains { $0.nome == carburante } ? [] : [carburante]), id: \.self) { Text($0).tag($0) }
            }
            LabeledContent(unita == "kg" ? "Prezzo al chilo" : "Prezzo al litro") {
                TextField("1,789", text: $prezzoLitro).keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
            }
            if let prezzo = prezzoCarburante, let v = importoFirmato {
                LabeledContent(unita == "kg" ? "Chili" : "Litri", value: "\((abs(v) / prezzo).formatted(.number.precision(.fractionLength(0...1)))) \(unita)")
                if let p = movimento?.carburante, p.nome == carburante {
                    Apri { DettaglioProdottoInflazione(prodotto: p) } label: { Label("Com'è cambiato il prezzo", systemImage: "chart.line.uptrend.xyaxis") }
                }
            }
        } header: {
            Text("Rifornimento")
        } footer: {
            Text("Facoltativo. Col prezzo che paghi tu l'inflazione è più precisa, e vedi quale distributore costa meno.").foregroundStyle(Tinta.secondario)
        }
        .onAppear { if carburante.isEmpty { carburante = Carburante.ultimo(in: context) ?? tipi[0].nome } }
    }

    /// Con lo scontrino decidono le sue righe: va detto quali seguono la categoria del movimento.
    private var notaScontrino: String? {
        guard let m = movimento, m.scontrino != nil else { return nil }
        let quante = Contabilita.spesePerCategoria([m]).count, conta = m.categoriaCheConta
        let nome = conta?.nome ?? String(localized: "Senza categoria")
        if quante > 1 { return String(localized: "Lo scontrino divide questa spesa in \(quante) categorie: cambiano solo le righe in «\(nome)».") }
        return conta?.persistentModelID == m.categoria?.persistentModelID ? nil : String(localized: "Le righe dello scontrino sono tutte in «\(nome)»: la spesa conta lì.")
    }

    private func valePer(_ m: Movimento) -> some View {
        let nome = m.titolo.isEmpty ? scelta.titolo : m.titolo
        let cambiano = Correzioni.cambierebbero(stessi, con: scelta).count
        return Section {
            Picker("Vale per", selection: $perTutti) {
                Text("Tutti i movimenti di \(nome)").tag(true)
                Text("Solo questo").tag(false)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Vale per")
        } footer: {
            Text(!perTutti ? "Gli altri restano come sono." : (cambiano <= 1 ? "Cambia questo movimento, e vale per i prossimi." : "Cambiano \(cambiano) movimenti, e vale per i prossimi.")).foregroundStyle(Tinta.secondario)
        }
    }

    @ViewBuilder private func collegamenti(_ m: Movimento) -> some View {
        Section {
            if m.tipo == .spesa, !m.titolo.isEmpty {
                NavigationLink(value: Destinazione.spese(AmbitoSpese(da: m.data.inizioMese, a: m.data.inizioMeseSuccessivo, esercente: m.titolo))) {
                    Label("Quanto spendi da \(m.titolo)", systemImage: "storefront")
                }
            }
            if m.tipo == .spesa, m.importo < 0 {
                let capofila = m.rimborsoDi ?? m, divisa = m.quotaAltri != nil || m.rimborsato != 0, mancano = Rimborsi.daRicevere(capofila)
                Apri { if divisa { DettaglioSpesaDivisaView(spesa: capofila) } else { DividiSpesaView(movimento: m) } } label: {
                    Label(!divisa ? String(localized: "Dividi con altri") : mancano > 0 ? String(localized: "Divisa: aspetti ancora \(mancano.euro)")
                        : String(localized: "Divisa: tutto a posto"), systemImage: "person.2")
                }
            }
            if m.tipo == .entrata {
                Apri { SpeseDelRimborso(entrata: m) { dismiss() } } label: { Label("È un rimborso", systemImage: "arrow.uturn.backward") }
            }
            if let s = m.scontrino {
                Apri { ScontrinoDettaglioView(scontrino: s) } label: {
                    Label(s.righe.count > 1 ? "Scontrino con \(s.righe.count) righe" : "Scontrino", systemImage: "receipt")
                }
            }
            if let r = m.ricorrenza, !r.ignorata {
                NavigationLink(value: Destinazione.ricorrenza(r.persistentModelID)) { Label("Pagamento fisso: \(r.nome)", systemImage: "repeat") }
            }
        }
    }

    // MARK: Azioni

    private func salva() {
        guard let nuovoImporto = importoFirmato else { return }
        let s = scelta
        if let m = movimento, let aperto {
            Correzioni.salva(.init(scelta: s, importo: nuovoImporto, valuta: valuta, data: data, conto: conto, nota: nota), aperto: aperto, perTutti: perTutti, in: m, context: context)
        } else {
            let m = Movimento(data: data, importo: nuovoImporto, tipo: s.tipo, titolo: s.titolo, origine: .manuale, stato: .confermato)
            Contabilita.imposta(m, importoInValuta: nuovoImporto, valuta: valuta)
            m.nota = nota
            m.sottocategoria = s.sottocategoria
            context.insert(m)
            // relazioni dopo l'inserimento, così stanno nello stesso contesto
            m.conto = conto
            m.categoria = s.categoria
            if let prezzo = prezzoCarburante { Carburante.segna(carburante, prezzo: prezzo, su: m, in: context) }
        }
        if let m = movimento, rifornimentoCambiato(m) { Carburante.segna(carburante, prezzo: prezzoCarburante, su: m, in: context) }
        concludi()
    }

    private func elimina() {
        guard let m = movimento else { return }
        eliminato = true
        Contabilita.elimina(m, in: context)
        concludi()
    }

    private func concludi() {
        do {
            Contanti.aggiorna(in: context)   // ciò che si suppone speso in contanti dipende da questo movimento
            try context.save()
            dismiss()
        } catch {
            context.rollback()
            eliminato = false
            errore = error.localizedDescription
        }
    }
}
