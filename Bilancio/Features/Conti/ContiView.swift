import SwiftUI
import SwiftData

/// Conti, carte e contanti con i saldi. Si apre dalla scheda Altro.
struct ContiView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Conto.ordine) private var conti: [Conto]

    @State private var nuovo = false
    @State private var aggiungiContanti = false
    @State private var contaContanti = false
    @State private var valute: [Valute.Saldo] = []

    private var attivi: [Conto] { conti.filter { !$0.archiviato } }

    var body: some View {
        List {
            TestaElenco {
                NumeroPrincipale(titolo: "In tutto", numero: attivi.reduce(0) { $0 + Contabilita.saldo($1) }.euroTondo) { Text("Conti e contanti, meno il debito delle carte") }
            }
            Section("Contanti") {
                ForEach(attivi.filter { $0.tipo == .contanti }) { c in
                    NavigationLink(value: Destinazione.conto(c.persistentModelID)) { RigaConto(conto: c) }
                }
                Button("Conta i contanti", systemImage: "hand.raised") { contaContanti = true }
                Button("Aggiungi contanti", systemImage: "plus.circle") { aggiungiContanti = true }
            }
            Section("Conti e carte") {
                ForEach(attivi.filter { $0.tipo != .contanti }) { c in
                    NavigationLink(value: Destinazione.conto(c.persistentModelID)) { RigaConto(conto: c) }
                }
                Button("Nuovo conto", systemImage: "plus") { nuovo = true }
                NavigationLink(value: Destinazione.banche) { Label("Banche collegate", systemImage: "link") }
            }
            if valute.contains(where: { $0.valuta != "EUR" }) {
                Section {
                    ForEach(valute) { s in NavigationLink(value: Destinazione.valuta(s.valuta)) { RigaValuta(saldo: s) } }
                } header: { Text("Per valuta") } footer: { Text("Conti e investimenti insieme, al cambio di adesso.").foregroundStyle(Tinta.secondario) }
            }
            let archiviati = conti.filter(\.archiviato)
            if !archiviati.isEmpty {
                Section("Archiviati") {
                    ForEach(archiviati) { c in
                        NavigationLink(value: Destinazione.conto(c.persistentModelID)) { RigaConto(conto: c).opacity(0.5) }
                    }
                }
            }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle("Conti e contanti")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $nuovo) { NavigationStack { EditorConto(conto: nil) } }
        .sheet(isPresented: $aggiungiContanti) { NavigationStack { AggiungiContantiView() } }
        .sheet(isPresented: $contaContanti) { NavigationStack { ContaContantiView() } }
        .ricalcola(quando: 0) {
            valute = Valute.saldi(in: context)
            if await Prezzi.aggiornaCambi(in: context) { valute = Valute.saldi(in: context) }
        }
    }
}

extension Date {
    /// "adesso", "10 minuti fa", "ieri", "10 giorni fa": senza le settimane, che ne farebbero "2 settimane fa".
    var daQuanto: String {
        Date().timeIntervalSince(self) < 60 ? String(localized: "adesso") : formatted(Date.RelativeFormatStyle(allowedFields: [.year, .month, .day, .hour, .minute], presentation: .named, calendar: calendario))
    }
}

fileprivate extension Conto {
    /// Il saldo nella valuta del conto.
    var saldoScritto: String { Contabilita.saldoInValuta(self).valuta(valuta) }
}

struct RigaConto: View {
    let conto: Conto

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: conto.tipo.icona).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(Color(hex: conto.coloreHex), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { nome; Spacer(minLength: 0); saldo(.trailing) }
                VStack(alignment: .leading, spacing: 4) { nome; saldo(.leading) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var nome: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(conto.nome)
            Text(sottotitolo).font(.caption).foregroundStyle(Tinta.secondario)
        }
    }

    private func saldo(_ lato: HorizontalAlignment) -> some View {
        VStack(alignment: lato, spacing: 2) {
            Text(conto.saldoScritto).foregroundStyle(Contabilita.saldo(conto) < 0 ? Tinta.spese : .primary)
            if conto.valuta != "EUR" { Text("≈ \(Contabilita.saldo(conto).euro)").font(.caption).foregroundStyle(Tinta.secondario) }
        }
        .monospacedDigit()
        .fixedSize()
    }

    private var sottotitolo: String {
        if conto.tipo == .contanti { return Contanti.conteggi(conto).first.map { String(localized: "contati il \($0.al.giornoMese)").eliso } ?? String(localized: "mai contati") }
        if conto.ebAccountUid != nil { return conto.ultimaSync.map { String(localized: "aggiornato \($0.daQuanto)") } ?? String(localized: "collegato") }
        if let al = conto.importazioni.map(\.al).max() { return String(localized: "estratto fino al \(al.giornoMese)").eliso }
        return conto.istituto.isEmpty ? conto.tipo.etichetta : conto.istituto
    }
}

// MARK: - Un conto

/// Saldo, movimenti e provenienza dei dati di un conto.
struct ContoView: View {
    let conto: Conto
    @Environment(\.modelContext) private var context
    @Query private var movimenti: [Movimento]
    @Query private var connessioni: [ConnessioneBanca]
    @AppStorage(Contanti.chiaveAutomatici) private var contantiAutomatici = true
    @State private var modifica = false
    @State private var conta = false
    @State private var daAnnullare: Importazione?
    /// Dopo l'eliminazione la vista non deve più leggere il conto (SwiftData chiuderebbe l'app).
    @State private var eliminato = false
    @Environment(\.dismiss) private var dismiss

    init(conto: Conto) {
        self.conto = conto
        let id = conto.persistentModelID
        var ultimi = FetchDescriptor<Movimento>(predicate: #Predicate { $0.conto?.persistentModelID == id }, sortBy: [SortDescriptor(\.data, order: .reverse)])
        ultimi.fetchLimit = 15
        _movimenti = Query(ultimi)
    }

    var body: some View {
        if eliminato { Color(.systemGroupedBackground).ignoresSafeArea() } else { pagina }
    }

    private var pagina: some View {
        List {
            TestaElenco { saldo }
            if conto.tipo == .contanti {
                Section {
                    Button("Conta i contanti", systemImage: "hand.raised") { conta = true }
                    Toggle("Conta come spesi quelli senza scontrino", isOn: $contantiAutomatici)
                } footer: {
                    Text("A mese concluso i contanti prelevati e non spiegati da scontrini diventano una spesa «Contanti senza scontrino». Se poi aggiungi uno scontrino, scende da sola.").foregroundStyle(Tinta.secondario)
                }
            }
            if let c = connessioni.first(where: { conto.ebAccountUid.map($0.accountUids.contains) ?? false }) { banca(c) }
            else if conto.tipo != .contanti { Section { importa } }
            if movimenti.contains(where: { $0.muto && $0.daRiconoscere }) {
                Section { importa } footer: { Text("Di questo conto \(conto.istituto.isEmpty ? conto.nome : conto.istituto) mi manda solo data e importo. Che cosa sono i movimenti lo leggo nel suo estratto: quelli che ci sono già non si ripetono.").foregroundStyle(Tinta.secondario) }
            }
            Section("Ultimi movimenti") {
                if movimenti.isEmpty { Text("Nessun movimento").foregroundStyle(Tinta.secondario) }
                ForEach(movimenti) { m in
                    NavigationLink(value: Destinazione.movimento(m.persistentModelID)) {
                        if conto.valuta == "EUR" { RigaMovimento(movimento: m) } else { RigaInValuta(movimento: m, valuta: conto.valuta) }
                    }
                }
                if movimenti.count == 15 {
                    NavigationLink("Tutti i movimenti", value: Destinazione.movimenti(FiltroMovimenti(titolo: conto.nome, da: .distantPast, a: .distantFuture, conto: conto.persistentModelID)))
                }
            }
            if !conto.importazioni.isEmpty { if conto.tipo == .contanti { conteggi } else { estratti } }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle(conto.nome)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Modifica") { modifica = true } }
        .sheet(isPresented: $modifica) { NavigationStack { EditorConto(conto: conto) { eliminato = true; dismiss() } } }
        .sheet(isPresented: $conta) { NavigationStack { ContaContantiView() } }
        .onChange(of: contantiAutomatici) {
            Contanti.aggiorna(in: context)
            try? context.save()
        }
        .confirmationDialog("Annullare l'importazione?", isPresented: Binding(get: { daAnnullare != nil }, set: { if !$0 { daAnnullare = nil } }), titleVisibility: .visible) {
            Button("Annulla importazione", role: .destructive) {
                guard let i = daAnnullare else { return }
                daAnnullare = nil
                ImportEstratto.annulla(i, in: context)
                let ctx = context
                Task { await Automatismi.esegui(in: ctx) }
            }
        } message: { Text("I movimenti di questo estratto spariscono. Il file si può importare di nuovo.") }
    }

    private var saldo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Cifra(conto.saldoScritto, colore: Contabilita.saldo(conto) < 0 ? Tinta.spese : .primary)
            Group {
                if conto.valuta != "EUR" { Text("≈ \(Contabilita.saldo(conto).euro) al cambio di oggi") }
                Text(provenienza)
                if let t = conto.tassoAnnuo, t > 0 { Text("Interessi stimati: \((Contabilita.saldo(conto) * t / 100 / 12).euro) al mese, prima delle tasse") }
                if let iban = conto.iban { Text(iban).monospaced().textSelection(.enabled) }
            }
            .font(.subheadline).foregroundStyle(Tinta.secondario)
        }
    }

    /// Da dove viene il numero.
    private var provenienza: String {
        if conto.tipo == .contanti { return Contanti.conteggi(conto).first.map { String(localized: "Contati il \($0.al.breve), più i movimenti dopo") } ?? String(localized: "Mai contati: scrivi quanti ne hai") }
        if conto.saldoBanca != nil, let d = conto.saldoBancaData { return String(localized: "Letto dalla banca il \(d.breve)") }
        guard let d = conto.saldoInizialeData else { return conto.saldoIniziale == 0 ? String(localized: "Somma dei movimenti") : String(localized: "\(conto.saldoIniziale.valuta(conto.valuta)) più i movimenti") }
        return String(localized: "\(conto.saldoIniziale.valuta(conto.valuta)) il \(d.breve), più i movimenti dopo")
    }

    private func banca(_ c: ConnessioneBanca) -> some View {
        Section {
            NavigationLink(value: Destinazione.banche) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.banca)
                    if c.scadenza <= Date() { Text("Collegamento scaduto").font(.caption).foregroundStyle(Tinta.spese) }
                    else if let p = Sincronizzazione.problema(c, conto) { Text(p.frase).font(.caption).foregroundStyle(p.azione == .salta ? Tinta.secondario : Tinta.spese) }
                    else { Text(conto.ultimaSync.map { String(localized: "Aggiornato \($0.daQuanto)") } ?? String(localized: "Mai aggiornato")).font(.caption).foregroundStyle(Tinta.secondario) }
                }
            }
        }
    }

    private var conteggi: some View {
        Section {
            ForEach(Contanti.conteggi(conto)) { c in LabeledContent(c.al.breve, value: (c.saldoFinale ?? 0).euro) }
                .onDelete { righe in
                    let tutti = Contanti.conteggi(conto)
                    for i in righe { context.delete(tutti[i]) }
                    Contanti.aggiorna(in: context)
                    try? context.save()
                }
        } header: { Text("Quando li hai contati") } footer: { Text("Se ne hai scritto uno sbagliato, scorri per eliminarlo.").foregroundStyle(Tinta.secondario) }
    }

    private var estratti: some View {
        Section("Estratti importati") {
            ForEach(conto.importazioni.sorted { $0.al > $1.al }) { i in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Dal \(i.dal.giornoMese) al \(i.al.breve)").eliso)
                        Text([i.righe == 0 ? String(localized: "nessun movimento") : i.righe == 1 ? String(localized: "1 movimento") : String(localized: "\(i.righe) movimenti"), i.saldoFinale.map { String(localized: "saldo \($0.valuta(conto.valuta))") }].compactMap { $0 }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(Tinta.secondario)
                    }
                    Spacer()
                    Menu {
                        Button("Annulla importazione", systemImage: "arrow.uturn.backward", role: .destructive) { daAnnullare = i }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel("Altre azioni") }.padding(.trailing, -11)
                }
            }
            if conto.ebAccountUid != nil { importa }
        }
    }

    private var importa: some View {
        Apri { ImportaEstrattoView(partenza: conto) } label: { Label("Importa un estratto", systemImage: "doc.badge.plus") }
    }
}

/// Un movimento di un conto in franchi o dollari: l'importo è quello del conto, sotto il controvalore in euro.
fileprivate struct RigaInValuta: View {
    let movimento: Movimento
    let valuta: String

    var body: some View {
        let v = Contabilita.importo(movimento, in: valuta)
        HStack(spacing: 10) {
            IconaCategoria(categoria: movimento.categoria)
            VStack(alignment: .leading, spacing: 2) {
                Text(movimento.titolo.isEmpty ? movimento.tipo.etichetta : movimento.titolo).lineLimit(1)
                Text("\(movimento.data.giornoMese), \(movimento.categoria?.nome ?? movimento.tipo.etichetta)").font(.caption).foregroundStyle(Tinta.secondario).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text((v > 0 ? "+" : "") + abs(v).valuta(valuta)).font(.callout).foregroundStyle(v > 0 ? Tinta.entrate : .primary)
                Text("≈ \(abs(movimento.importo).euro)").font(.caption).foregroundStyle(Tinta.secondario)
            }
            .monospacedDigit()
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Editor conto

fileprivate struct EditorConto: View {
    let conto: Conto?
    var eliminato: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var tutti: [Conto]

    @State private var nome = ""
    @State private var tipo = TipoConto.corrente
    @State private var istituto = ""
    @State private var valuta = "EUR"
    /// Il saldo di oggi: se cambia (o cambia il giorno) il conto riparte da lì.
    @State private var saldo = ""
    @State private var saldoPrima = ""
    @State private var saldoData = Date()
    @State private var tasso = ""
    @State private var colore = "#2563EB"
    @State private var archiviato = false
    @State private var chiediElimina = false

    private static let colori = ["#2563EB", "#1E3A8A", "#0EA5E9", "#16A34A", "#10B981", "#F59E0B", "#B45309", "#EF4444", "#A855F7", "#EC4899", "#374151", "#111827"]

    private var contanti: Bool { conto?.tipo == .contanti }

    var body: some View {
        if let conto, !conto.esiste { Color(.systemGroupedBackground).ignoresSafeArea() } else { modulo }   // eliminato: il foglio si sta chiudendo
    }

    private var modulo: some View {
        Form {
            Section {
                TextField("Nome", text: $nome)
                if !contanti {
                    Picker("Tipo", selection: $tipo) {
                        // i contanti sono un conto solo, e c'è già
                        ForEach(TipoConto.allCases.filter { $0 != .contanti }) { Label($0.etichetta, systemImage: $0.icona).tag($0) }
                    }
                    TextField("Banca o istituto", text: $istituto)
                    if conto?.ebAccountUid == nil {
                        Picker("Valuta", selection: $valuta) {
                            ForEach(Valute.conosciute + (Valute.conosciute.contains(valuta) ? [] : [valuta]), id: \.self) { Text(verbatim: "\($0) – \(Valute.nome($0))").tag($0) }
                        }
                    }
                }
            } footer: {
                if let c = conto, c.valuta != valuta, !c.movimenti.isEmpty { Text("Gli importi già registrati diventano in \(valuta).").foregroundStyle(Tinta.secondario) }
                else if valuta != "EUR" { Text("Saldo e movimenti restano in \(valuta); nei totali diventano euro al cambio BCE.").foregroundStyle(Tinta.secondario) }
            }
            if conto?.saldoBanca != nil {
                Section { LabeledContent("Saldo", value: conto?.saldoScritto ?? "") } footer: { Text("Arriva dalla banca.").foregroundStyle(Tinta.secondario) }
            } else if !contanti {
                Section {
                    LabeledContent(tipo == .carta ? "Da pagare" : "Sul conto ci sono") {
                        TextField("0,00", text: $saldo).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                    DatePicker("Il giorno", selection: $saldoData, in: ...Date(), displayedComponents: .date)
                } footer: {
                    Text("Da quel giorno in poi il saldo segue i movimenti. Un estratto che riporta il saldo lo corregge da solo.").foregroundStyle(Tinta.secondario)
                }
            }
            if tipo == .remunerato {
                Section {
                    LabeledContent("Tasso annuo lordo") {
                        TextField("0", text: $tasso).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        Text("%")
                    }
                } footer: {
                    if let t = leggiNumero(tasso), let c = conto { Text("Circa \((Contabilita.saldo(c) * t / 100 / 12).euro) al mese, prima delle tasse.").foregroundStyle(Tinta.secondario) }
                }
            }
            Section("Colore") { GrigliaColori(scelto: $colore, colori: Self.colori) }
            if conto != nil, !contanti {
                Section {
                    Toggle("Archiviato", isOn: $archiviato)
                    Button("Elimina conto", role: .destructive) { chiediElimina = true }
                } footer: { Text("Un conto archiviato non conta nel totale e non si aggiorna più: banca, pagamenti fissi e piani si fermano. I suoi movimenti restano.").foregroundStyle(Tinta.secondario) }
            }
        }
        .menuLeggibili()
        .navigationTitle(conto == nil ? "Nuovo conto" : "Modifica conto")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                TastoSalva(azione: salva).disabled(nome.trimmingCharacters(in: .whitespaces).isEmpty || (!saldo.isEmpty && leggiNumero(saldo) == nil))
            }
        }
        .confirmationDialog("Eliminare il conto?", isPresented: $chiediElimina, titleVisibility: .visible) {
            Button("Elimina conto e movimenti", role: .destructive, action: elimina)
        } message: { Text("Spariscono anche i suoi \(conto?.movimenti.count ?? 0) movimenti. Non si può annullare: se il conto è solo chiuso, archivialo.") }
        .onAppear(perform: carica)
    }

    private func carica() {
        guard let c = conto, nome.isEmpty else { return }
        (nome, tipo, istituto, valuta, colore, archiviato) = (c.nome, c.tipo, c.istituto, c.valuta, c.coloreHex, c.archiviato)
        let v = Contabilita.saldoInValuta(c) * (c.tipo == .carta ? -1 : 1)
        saldo = (v + 0).formatted(.number.precision(.fractionLength(2)).grouping(.never))
        saldoPrima = saldo
        tasso = c.tassoAnnuo.map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? ""
    }

    private func salva() {
        let c = conto ?? {
            let nuovo = Conto(nome: "", tipo: tipo, ordine: (tutti.map(\.ordine).max() ?? 0) + 1)
            context.insert(nuovo)
            return nuovo
        }()
        Conti.rinomina(c, nome.trimmingCharacters(in: .whitespaces))
        c.tipo = tipo
        c.istituto = istituto.trimmingCharacters(in: .whitespaces)
        c.coloreHex = colore
        c.tassoAnnuo = tipo == .remunerato ? leggiNumero(tasso) : nil
        if !contanti {
            Conti.cambiaValuta(di: c, in: valuta)
            if c.saldoBanca == nil, saldo != saldoPrima || !calendario.isDateInToday(saldoData), let v = leggiNumero(saldo) { Conti.imposta(saldo: tipo == .carta ? -v : v, al: saldoData, di: c) }
            if archiviato, !c.archiviato { Conti.archivia(c, in: context) } else { c.archiviato = archiviato }
        }
        try? context.save()
        // senza un cambio noto la valuta varrebbe 1:1 con l'euro: lo si scarica subito
        if valuta != "EUR" {
            let v = valuta, ctx = context
            Task {
                if Portafoglio.cambioNoto(v) == nil, let cambio = await Prezzi.cambioAttuale(v) { Portafoglio.salvaCambio(v, cambio) }
                await Contabilita.applicaCambiStorici(in: ctx)
            }
        }
        dismiss()
    }

    private func elimina() {
        guard let c = conto else { return }
        dismiss()
        eliminato()
        Conti.elimina(c, in: context)
        try? context.save()
    }
}

// MARK: - Contanti

/// Prelievo da un conto non collegato, oppure contanti ricevuti.
fileprivate struct AggiungiContantiView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Conto.ordine) private var conti: [Conto]

    @State private var prelievo = true
    @State private var importo = ""
    @State private var data = Date()
    @State private var contoID: PersistentIdentifier?
    @State private var nota = ""

    private var origini: [Conto] { conti.filter { !$0.archiviato && $0.tipo != .contanti && $0.ebAccountUid == nil } }
    private var origine: Conto? { origini.first { $0.persistentModelID == contoID } }

    var body: some View {
        Form {
            Picker("Da dove arrivano", selection: $prelievo) {
                Text("Prelievo").tag(true)
                Text("Ricevuti").tag(false)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            Section {
                LabeledContent("Importo") {
                    TextField("0,00", text: $importo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    Text(prelievo ? origine?.valuta ?? "EUR" : "EUR").foregroundStyle(Tinta.secondario)
                }
                DatePicker("Data", selection: $data, displayedComponents: .date)
                if prelievo {
                    Picker("Dal conto", selection: $contoID) {
                        Text("Scegli…").tag(PersistentIdentifier?.none)
                        ForEach(origini) { c in Text(c.nome).tag(Optional(c.persistentModelID)) }
                    }
                } else {
                    TextField("Da chi (facoltativo)", text: $nota)
                }
            } footer: {
                Text(prelievo
                     ? "I prelievi dai conti collegati arrivano da soli: qui solo quelli degli altri conti."
                     : "Regali, rimborsi in contanti, vendite: conta come entrata.").foregroundStyle(Tinta.secondario)
            }
        }
        .menuLeggibili()
        .navigationTitle("Aggiungi contanti")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                TastoSalva(azione: salva).disabled((leggiNumero(importo) ?? 0) <= 0 || (prelievo && origine == nil))
            }
        }
    }

    private func salva() {
        let valore = abs(leggiNumero(importo) ?? 0)
        if prelievo, let origine { Conti.preleva(valore, da: origine, il: data, in: context) } else {
            let m = Movimento(data: data, importo: valore, tipo: .entrata, titolo: nota.isEmpty ? String(localized: "Contanti ricevuti") : nota, origine: .manuale,
                              stato: .confermato, conto: DatiIniziali.contoContanti(in: context), categoria: Classificatore.categoria(nome: "Altre entrate", in: context))
            m.fonte = .utente
            context.insert(m)
        }
        Contanti.aggiorna(in: context)
        try? context.save()
        dismiss()
    }
}

/// «Conta i contanti»: la differenza con ciò che risulta diventa una spesa senza scontrino. La prima volta dice da dove si parte.
fileprivate struct ContaContantiView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var contati = ""

    var body: some View {
        let contanti = DatiIniziali.contoContanti(in: context), risultano = Contabilita.saldo(contanti)
        let differenza = leggiNumero(contati).map { ($0 - risultano).centesimi } ?? 0
        Form {
            Section {
                LabeledContent("Quanti ne hai") { TextField("0,00", text: $contati).keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit() }
                LabeledContent("Ne risultano", value: risultano.euro)
            } footer: {
                if leggiNumero(contati) == nil { Text("Quelli che mancano erano spese senza scontrino: li segno io.").foregroundStyle(Tinta.secondario) }
                else if differenza < 0 { Text("\(abs(differenza).euro) spesi senza scontrino: diventano una spesa «Contanti non tracciati», che scende se poi trovi gli scontrini.").foregroundStyle(Tinta.secondario) }
                else if differenza > 0, contanti.importazioni.isEmpty { Text("Il conto dei contanti parte da qui.").foregroundStyle(Tinta.secondario) }
                else if differenza > 0 { Text("Ne hai più del previsto: abbasso le spese senza scontrino, e se non basta il resto è un'entrata.").foregroundStyle(Tinta.secondario) }
            }
        }
        .navigationTitle("Conta i contanti")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                TastoSalva {
                    Contanti.conta(leggiNumero(contati) ?? 0, in: context)
                    try? context.save()
                    dismiss()
                }
                .disabled((leggiNumero(contati) ?? -1) < 0)
            }
        }
    }
}
