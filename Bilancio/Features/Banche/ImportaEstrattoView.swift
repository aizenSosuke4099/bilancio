import SwiftUI
import SwiftData
import PDFKit
import FoundationModels
import UniformTypeIdentifiers

/// Importa un estratto conto in PDF, CSV o testo. Si apre da Altro o con «Apri con Bilancio». Se i saldi tornano e il conto è noto
/// basta un tocco; le decisioni sono in `ImportEstratto`.
struct ImportaEstrattoView: View {
    /// Aperto con «Apri con Bilancio»: qui la pagina è un foglio.
    var fileURL: URL? = nil
    /// Aperto dalla pagina di un conto: l'estratto è il suo.
    var partenza: Conto? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Conto> { !$0.archiviato }, sort: \Conto.ordine) private var conti: [Conto]

    private enum Fase {
        case scelta, lettura(String), colonne, anteprima, fatto(Importazione)
    }

    @State private var fase = Fase.scelta
    @State private var scegliFile = false
    @State private var errore: String?
    @State private var letto = EstrattoLetto()
    @State private var voci: [ImportEstratto.Voce] = []
    /// Dove si importa: un conto dell'app o la bozza di uno nuovo.
    @State private var conto: Conto?
    @State private var bozza: Conto?
    /// Il conto è stato riconosciuto, o l'ha scelto l'utente.
    @State private var sicuro = false
    @State private var inModifica: Int?
    @State private var mostraRighe = false
    @State private var annulla = false
    /// Le righe del CSV e le sue colonne.
    @State private var tabella: [[String]] = []
    @State private var colonne = ParserEstratto.Mappatura()
    @State private var pdf: (documento: PDFDocument, url: URL)?
    @State private var mancanti: [ImportEstratto.Mancante] = []
    @State private var daArchiviare: Conto?
    @State private var password = ""
    @State private var chiediPassword = false
    @State private var daIA = false

    var body: some View {
        Group {
            switch fase {
            case .scelta: scelta
            case .lettura(let testo): ProgressView(testo).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .colonne: vistaColonne
            case .anteprima: if let conto { anteprima(conto) }
            case .fatto(let i): fatto(i)
            }
        }
        .navigationTitle("Importa estratto conto")
        .navigationBarTitleDisplayMode(.inline)
        // scorrendo l'elenco verso il basso il foglio si chiudeva: addio correzioni, e il file va condiviso di nuovo
        .interactiveDismissDisabled(!finito)
        .toolbar { if fileURL != nil, !finito { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } } }
        .fileImporter(isPresented: $scegliFile, allowedContentTypes: [.pdf, .commaSeparatedText, .plainText, .text]) { esito in
            if case .success(let url) = esito { Task { await apri(url) } }
        }
        .alert("Importazione", isPresented: Binding(get: { errore != nil }, set: { if !$0 { errore = nil } })) {
            Button("OK") {}
        } message: { Text(errore ?? "") }
        .alert("Il PDF è protetto", isPresented: $chiediPassword) {
            SecureField("Password", text: $password)
            Button("Apri") { Task { await sblocca() } }
            Button("Annulla", role: .cancel) { fase = .scelta }
        } message: { Text("Scrivi la password dell'estratto. L'app non la conserva.") }
        .task {
            guard case .scelta = fase else { return }
            if let fileURL { return await apri(fileURL) }
            #if DEBUG   // per le fotografie: -estratto <percorso>
            if let p = UserDefaults.standard.string(forKey: "estratto") { await apri(URL(fileURLWithPath: p)) }
            #endif
        }
    }

    private var finito: Bool { if case .fatto = fase { true } else { false } }

    // MARK: Scelta del file

    private var scelta: some View {
        ScrollView {
            VStack(spacing: 12) {
                Scheda(titolo: "Da dove arriva") {
                    Text("Nell'app della carta o della banca apri l'estratto del mese in PDF, poi Condividi › Bilancio. Se l'hai già salvato, sceglilo qui.")
                        .font(.subheadline)
                    Text("Vanno bene anche i CSV e gli Excel salvati come CSV. Di Trade Republic, Scalable Capital e Trading 212 leggo pure i titoli: cosa hai comprato, quante quote, a che prezzo.").font(.caption).foregroundStyle(Tinta.secondario)
                }
                Button {
                    scegliFile = true
                } label: {
                    Label("Scegli il file", systemImage: "doc.badge.plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                if !mancanti.isEmpty {
                    Scheda(titolo: "Estratti che mancano") {
                        ForEach(mancanti) { m in
                            manca(m)
                            if m.id != mancanti.last?.id { Divider() }
                        }
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .ricalcola(quando: 0) { mancanti = ImportEstratto.mancanti(in: context) }
        .confirmationDialog("Archiviare il conto?", isPresented: Binding(get: { daArchiviare != nil }, set: { if !$0 { daArchiviare = nil } }), titleVisibility: .visible) {
            Button("Archivia", role: .destructive) {
                guard let c = daArchiviare else { return }
                Conti.archivia(c, in: context)
                sistemato()
            }
        } message: { Text("Non ti chiedo più i suoi estratti. I movimenti restano, il saldo esce dal patrimonio. Lo riattivi quando vuoi da Conti e contanti.") }
    }

    /// Tre strade: portare il file, dire che non è successo niente, o che quel conto non si usa più.
    private func manca(_ m: ImportEstratto.Mancante) -> some View {
        let noti = m.noti
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.conto.nome).font(.headline)
                Text(String(localized: "Dal \(m.dal.giornoMese) al \(m.al.giornoMese)").eliso).font(.subheadline).foregroundStyle(Tinta.secondario)
                if noti > 0 { Text(noti == 1 ? "Un movimento di quei giorni c'è già: non è a zero." : "\(noti) movimenti di quei giorni ci sono già: non è a zero.").font(.subheadline).foregroundStyle(Tinta.secondario) }
                else if m.daiSaldi { Text("I saldi dicono che in quei giorni qualcosa è successo.").font(.subheadline).foregroundStyle(Tinta.secondario) }
            }
            .accessibilityElement(children: .combine)
            HStack {
                if noti == 0 {
                    Button(m.daiSaldi ? "Lascia così" : "È a zero") {
                        ImportEstratto.segnaAZero(m, in: context)
                        sistemato()
                    }
                }
                Button("Non lo uso più") { daArchiviare = m.conto }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sistemato() {
        daArchiviare = nil
        try? context.save()
        mancanti = ImportEstratto.mancanti(in: context)
        let ctx = context
        Task { await ImportEstratto.programmaPromemoria(in: ctx) }
    }

    private func apri(_ url: URL) async {
        let accesso = url.startAccessingSecurityScopedResource()
        defer { if accesso { url.stopAccessingSecurityScopedResource() } }
        (tabella, voci, daIA, mostraRighe) = ([], [], false, false)
        letto = EstrattoLetto(nomeFile: url.deletingPathExtension().lastPathComponent)
        fase = .lettura(String(localized: "Leggo \(url.lastPathComponent)…"))
        await Task.yield()
        guard let byte = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, byte < 30_000_000, let dati = try? Data(contentsOf: url) else {
            return fallito(String(localized: "Non riesco a leggere il file."))
        }
        if UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .pdf) == true {
            guard let documento = PDFDocument(data: dati) else { return fallito(String(localized: "Non riesco ad aprire il PDF.")) }
            pdf = (documento, url)
            if documento.isLocked { chiediPassword = true } else { await leggi(documento, url) }
            return
        }
        (letto, tabella, colonne) = ImportEstratto.leggi(testo: ParserEstratto.decodifica(dati), nomeFile: letto.nomeFile, in: context)
        if tabella.isEmpty { return mostra(url, seVuoto: String(localized: "Non ho riconosciuto il formato del file.")) }
        if letto.estratto.righe.isEmpty || letto.nonLette > 0 { fase = .colonne } else { mostra(url) }
    }

    private func sblocca() async {
        guard let pdf else { return }
        let giusta = pdf.documento.unlock(withPassword: password)
        password = ""
        if giusta { await leggi(pdf.documento, pdf.url) } else { fallito(String(localized: "La password non è giusta.")) }
    }

    private func leggi(_ documento: PDFDocument, _ url: URL) async {
        if let broker = FileBroker.leggi(documento, nomeFile: letto.nomeFile) {
            pdf = nil
            letto = broker
            return mostra(url)
        }
        let testo = (0..<documento.pageCount).compactMap { documento.page(at: $0).map(ParserEstratto.righeVisive) }.joined(separator: "\n")
        pdf = nil
        letto.estratto = ParserEstratto.leggi(testo)
        // Apple Intelligence sbaglia spesso segni e importi: solo se le regole non bastano, e se i saldi ci sono devono tornare
        if letto.estratto.righe.isEmpty || letto.estratto.quadra == false {
            var prova = letto.estratto
            prova.righe = await LettoreIA.leggi(testo) { fase = .lettura($0) }
            if !prova.righe.isEmpty, prova.quadra == true || letto.estratto.righe.isEmpty {
                daIA = prova.quadra != true
                letto.estratto = ParserEstratto.conValuta(prova)
            }
        }
        mostra(url, seVuoto: String(localized: "Nel PDF non ho trovato movimenti. Se è una scansione, prova con il CSV."))
    }

    private func fallito(_ messaggio: String) {
        errore = messaggio
        fase = .scelta
    }

    private func mostra(_ url: URL? = nil, seVuoto: String = "") {
        guard !letto.estratto.righe.isEmpty else { return fallito(seVuoto) }
        if let url { FileDaFuori.eliminaCopia(url) }
        letto.ferma()
        if letto.firma.isEmpty { letto.firma = ImportEstratto.firma(letto.estratto) }
        let c = ImportEstratto.conto(per: letto, da: partenza, in: context)
        (conto, sicuro, voci) = (c.conto, c.sicuro, [])
        bozza = c.conto.modelContext == nil ? c.conto : nil
        ricalcola()
        mostraRighe = !(sicuro && affidabile)
        fase = .anteprima
    }

    private func ricalcola() { if let conto { voci = ImportEstratto.voci(letto, su: conto, precedenti: voci, in: context) } }

    // MARK: Anteprima

    /// I saldi tornano, o è un CSV di cui si conoscono già le colonne.
    private var affidabile: Bool { ImportEstratto.differenza(letto, voci).map { $0 == 0 } ?? (letto.colonne != nil && sicuro && letto.nonLette == 0) }

    private func anteprima(_ conto: Conto) -> some View {
        let incluse = voci.filter(\.inclusa).count, nuovo = conto.modelContext == nil
        return List {
            Section {
                Picker("Conto", selection: Binding(get: { nuovo ? nil : conto.persistentModelID }, set: scegli)) {
                    ForEach(conti.filter { $0.tipo != .contanti }) { Text($0.nome).tag(Optional($0.persistentModelID)) }
                    Text("Nuovo").tag(PersistentIdentifier?.none)
                }
                if nuovo {
                    LabeledContent("Nome") { TextField("Nome", text: Binding(get: { conto.nome }, set: { conto.nome = $0 })).multilineTextAlignment(.trailing).foregroundStyle(.primary) }
                    Picker("Tipo", selection: Binding(get: { conto.tipo }, set: { conto.tipo = $0; ricalcola() })) {
                        Text("Carta di credito").tag(TipoConto.carta)
                        Text("Conto corrente").tag(TipoConto.corrente)
                    }
                    if Set(voci.compactMap(\.riga.valuta)).count == 1 { LabeledContent("Valuta", value: conto.valuta) } else {
                        Picker("Valuta", selection: Binding(get: { conto.valuta }, set: { conto.valuta = $0; ricalcola() })) {
                            ForEach(Valute.conosciute, id: \.self) { Text(verbatim: "\($0) – \(Valute.nome($0))").tag($0) }
                        }
                    }
                    if let iban = conto.iban { LabeledContent("IBAN", value: iban) }
                }
                controprova(conto)
            } footer: {
                Text(riassunto).foregroundStyle(Tinta.secondario)
            }
            daGuardare(conto)
            Section {
                DisclosureGroup("Movimenti", isExpanded: $mostraRighe) {
                    ForEach($voci) { $v in
                        HStack(spacing: 10) {
                            Button { v.scelta = !v.inclusa } label: {
                                Image(systemName: v.inclusa ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(v.inclusa ? Color.accentColor : Tinta.secondario)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                                    .accessibilityLabel(v.inclusa ? "Da importare" : "Esclusa")
                            }
                            .buttonStyle(.plain)
                            .padding(-10)   // più grande per il dito, non per l'occhio
                            Button { inModifica = v.id } label: { RigaVoce(voce: v, valuta: conto.valuta) }.buttonStyle(.plain)
                        }
                    }
                }
            } footer: {
                if mostraRighe { Text("Tocca una riga per correggerla: la correzione vale anche per le altre dello stesso negozio, e per i prossimi estratti.").foregroundStyle(Tinta.secondario) }
            }
        }
        .menuLeggibili()
        .sheet(isPresented: Binding(get: { inModifica != nil }, set: { if !$0 { chiudiModifica() } })) {
            if let i = voci.firstIndex(where: { $0.id == inModifica }) {
                NavigationStack { ModificaVoce(voce: $voci[i], conto: conto) { chiudiModifica() } }
            }
        }
        .toolbar {
            if !tabella.isEmpty { Button("Colonne") { fase = .colonne } }
        }
        .safeAreaInset(edge: .bottom) {
            Button { importa(su: conto) } label: {
                Text(incluse == 0 ? "Non c'è nulla da importare" : nuovo ? (incluse == 1 ? "Crea il conto e importa 1 movimento" : "Crea il conto e importa \(incluse) movimenti")
                     : incluse == 1 ? "Importa 1 movimento" : "Importa \(incluse) movimenti")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(incluse == 0 || conto.nome.trimmingCharacters(in: .whitespaces).isEmpty)
            .padding()
            .background(.bar)
        }
    }

    private func scegli(_ id: PersistentIdentifier?) {
        conto = conti.first { $0.persistentModelID == id } ?? bozza ?? {
            let b = ImportEstratto.bozza(letto, ordine: (conti.map(\.ordine).max() ?? 0) + 1)
            bozza = b
            return b
        }()
        sicuro = true
        ricalcola()
    }

    /// "34 movimenti dal 22 nov al 21 dic, 3 già presenti."
    private var riassunto: String {
        func quante(_ s: ImportEstratto.Stato) -> Int { voci.count { $0.stato == s } }
        let completate = voci.count { if case .completa = $0.stato { true } else { false } }, presenti = quante(.presente), eliminate = quante(.eliminata), altre = quante(.altraValuta)
        let dal = letto.dal.giornoMese, al = letto.al.giornoMese
        let parti: [String?] = [
            voci.count == 1 ? String(localized: "1 movimento dal \(dal) al \(al)") : String(localized: "\(voci.count) movimenti dal \(dal) al \(al)"),
            completate == 0 ? nil : completate == 1 ? String(localized: "1 già registrato") : String(localized: "\(completate) già registrati"),
            presenti == 0 ? nil : presenti == 1 ? String(localized: "1 già presente") : String(localized: "\(presenti) già presenti"),
            eliminate == 0 ? nil : eliminate == 1 ? String(localized: "1 eliminato da te") : String(localized: "\(eliminate) eliminati da te"),
            altre == 0 ? nil : String(localized: "\(altre) in un'altra valuta, di un altro conto"),
        ]
        return parti.compactMap { $0 }.joined(separator: ", ").eliso + "."
    }

    @ViewBuilder private func controprova(_ conto: Conto) -> some View {
        switch ImportEstratto.differenza(letto, voci) {
        case 0: Label("I saldi tornano: ho letto tutto.", systemImage: "checkmark.circle.fill").foregroundStyle(Tinta.entrate)
        case let d?: Label("I saldi non tornano: ci sono \(abs(d).valuta(conto.valuta)) di differenza.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso)
        case nil:
            if daIA { Label("Letto da Apple Intelligence: controlla importi e segni.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso) }
            else if letto.colonne == nil { Label("Nell'estratto non trovo i saldi: dai un'occhiata alle righe.", systemImage: "eye").foregroundStyle(Tinta.secondario) }
        }
        if letto.nonLette > 0 {
            Label(letto.nonLette == 1 ? "Una riga del file non si legge: controlla le colonne." : "\(letto.nonLette) righe del file non si leggono: controlla le colonne.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso)
        }
        if letto.senzaSoldi > 0 {
            Label(letto.senzaSoldi == 1 ? "Una riga sposta titoli e non soldi: dopo, controlla le quote." : "\(letto.senzaSoldi) righe spostano titoli e non soldi: dopo, controlla le quote.", systemImage: "square.stack.3d.up").foregroundStyle(Tinta.secondario)
        }
        if ImportEstratto.mancaIlPrecedente(letto, su: conto) { Label("Prima di questo manca un estratto.", systemImage: "calendar.badge.exclamationmark").foregroundStyle(Tinta.avviso) }
    }

    /// Quando i saldi non tornano: le righe che possono spiegare la differenza, ognuna col suo rimedio.
    @ViewBuilder private func daGuardare(_ conto: Conto) -> some View {
        if let d = ImportEstratto.differenza(letto, voci), d != 0 {
            let r = ImportEstratto.daGuardare(letto, voci)
            Section {
                ForEach(r.segno) { v in
                    rimedio(v, conto, "Cambia segno") { if let i = voci.firstIndex(where: { $0.id == v.id }) { ImportEstratto.inverti(&voci[i], su: conto, in: context) } }
                }
                ForEach(r.inPiu) { v in rimedio(v, conto, "Togli") { if let i = voci.firstIndex(where: { $0.id == v.id }) { voci[i].scelta = false } } }
                ForEach(letto.estratto.sospette, id: \.self) { riga in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(riga).font(.subheadline)
                        Button("Aggiungi come movimento") { aggiungi(riga, d) }.font(.subheadline)
                    }
                }
                if r.segno.isEmpty, r.inPiu.isEmpty, letto.estratto.sospette.isEmpty { Text("Confronta le righe con l'estratto: ne manca una, o un importo è sbagliato.").font(.subheadline) }
            } header: { Text("Da guardare") } footer: {
                switch r.segno.count + r.inPiu.count + letto.estratto.sospette.count {
                case 0: EmptyView()
                case 1: Text("È la riga che spiega la differenza.").foregroundStyle(Tinta.secondario)
                default: Text("Basta una di queste a spiegare la differenza.").foregroundStyle(Tinta.secondario)
                }
            }
        }
    }

    private func rimedio(_ v: ImportEstratto.Voce, _ conto: Conto, _ nome: LocalizedStringKey, _ azione: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RigaVoce(voce: v, valuta: conto.valuta, freccia: false)
            Button(nome, action: azione).font(.subheadline)
        }
    }

    /// Una riga rimasta senza data: la cifra è quella che manca, la data la controlla l'utente.
    private func aggiungi(_ riga: String, _ importo: Double) {
        letto.estratto.sospette.removeAll { $0 == riga }
        letto.estratto.righe.append(.init(data: letto.al, descrizione: riga.replacing(#/\s*[\d.,'’]+\s*$/#, with: "").trimmingCharacters(in: .whitespaces), importo: importo))
        ricalcola()
        inModifica = voci.last?.id
    }

    private func chiudiModifica() {
        if let v = voci.first(where: { $0.id == inModifica }) { ImportEstratto.estendi(v, a: &voci) }
        inModifica = nil
    }

    private func importa(su conto: Conto) {
        let i = ImportEstratto.importa(letto, voci, su: conto, in: context)
        fase = .fatto(i)
        aggiornaTutto()
    }

    /// Pagamenti fissi, budget, patrimonio e promemoria seguono i movimenti appena arrivati.
    private func aggiornaTutto() {
        let ctx = context
        Task {
            await Contabilita.applicaCambiStorici(in: ctx)
            await Automatismi.esegui(in: ctx)
            Contabilita.aggiornaSnapshot(in: ctx)
            try? ctx.save()
        }
    }

    // MARK: Fatto

    private func fatto(_ i: Importazione) -> some View {
        let spesi = -voci.filter { $0.inclusa && $0.suggerimento.tipo == .spesa }.reduce(0) { $0 + $1.riga.importo }
        return ContentUnavailableView {
            Label(i.righe == 1 ? "1 movimento importato" : "\(i.righe) movimenti importati", systemImage: "checkmark.circle")
        } description: {
            VStack(spacing: 6) {
                Text(String(localized: "\(i.conto?.nome ?? ""), dal \(i.dal.giornoMese) al \(i.al.giornoMese). Spese: \(spesi.valuta(i.conto?.valuta ?? "EUR")).").eliso)
                if let c = i.conto, c.ebAccountUid == nil, let ultimo = c.importazioni.max(by: { $0.al < $1.al }), let quando = ImportEstratto.promemoria(dopo: ultimo).first(where: { $0 > Date() }) {
                    Text(String(localized: "Ti ricordo il prossimo estratto il \(quando.giornoMese).").eliso)
                }
            }
        } actions: {
            Button("Fine") { dismiss() }.buttonStyle(.borderedProminent)
            Button("Importa un altro file") { fase = .scelta; scegliFile = true }
            Button("Annulla importazione", role: .destructive) { annulla = true }
        }
        .confirmationDialog("Annullare l'importazione?", isPresented: $annulla, titleVisibility: .visible) {
            Button("Annulla importazione", role: .destructive) {
                fase = .scelta
                ImportEstratto.annulla(i, in: context)
                aggiornaTutto()
            }
        } message: { Text("I movimenti di questo estratto spariscono. Il file si può importare di nuovo.") }
    }

    // MARK: Colonne di un CSV

    private var vistaColonne: some View {
        let prova = ImportEstratto.leggi(tabella, colonne: colonne, nomeFile: letto.nomeFile)
        let intestazione = tabella.indices.contains(colonne.righeDaSaltare) ? tabella[colonne.righeDaSaltare] : []
        func pickerColonna(_ titolo: LocalizedStringKey, _ selezione: Binding<Int>) -> some View {
            Picker(titolo, selection: selezione) {
                ForEach(intestazione.indices, id: \.self) { i in
                    Text(intestazione[i].isEmpty ? String(localized: "Colonna \(i + 1)") : intestazione[i]).tag(i)
                }
            }
        }
        return Form {
            Section {
                Stepper("Intestazione alla riga \(colonne.righeDaSaltare + 1)", value: $colonne.righeDaSaltare, in: 0...max(0, min(30, tabella.count - 1)))
                Text(intestazione.joined(separator: " · ")).font(.caption).foregroundStyle(Tinta.secondario)
            } header: { Text("File \(letto.nomeFile)") } footer: {
                Text("Dimmi cosa c'è in ogni colonna: la prossima volta riconosco da solo questo formato.").foregroundStyle(Tinta.secondario)
            }
            Section("Colonne") {
                pickerColonna("Data", $colonne.colData)
                pickerColonna("Descrizione", $colonne.colDescrizione)
                Picker("Importo", selection: Binding(
                    get: { colonne.colImporto != nil },
                    set: { unico in
                        if unico { colonne.colImporto = colonne.colAddebito ?? 0; colonne.colAddebito = nil; colonne.colAccredito = nil }
                        else { colonne.colAddebito = colonne.colImporto ?? 0; colonne.colAccredito = colonne.colImporto ?? 0; colonne.colImporto = nil }
                    })) {
                    Text("Colonna unica").tag(true)
                    Text("Dare e Avere").tag(false)
                }
                .pickerStyle(.segmented)
                if colonne.colImporto != nil {
                    pickerColonna("Importo con segno", Binding(get: { colonne.colImporto ?? 0 }, set: { colonne.colImporto = $0 }))
                } else {
                    pickerColonna("Addebiti (Dare)", Binding(get: { colonne.colAddebito ?? 0 }, set: { colonne.colAddebito = $0 }))
                    pickerColonna("Accrediti (Avere)", Binding(get: { colonne.colAccredito ?? 0 }, set: { colonne.colAccredito = $0 }))
                }
            }
            Section {
                Picker("Data", selection: $colonne.formatoData) {
                    ForEach(ParserEstratto.formatiData, id: \.self) { Text($0.replacingOccurrences(of: "yyyy", with: String(localized: "aaaa", comment: "anno a 4 cifre nel formato data")).replacingOccurrences(of: "yy", with: String(localized: "aa", comment: "anno a 2 cifre nel formato data")).replacingOccurrences(of: "dd", with: String(localized: "gg", comment: "giorno nel formato data"))).tag($0) }
                }
                Toggle("Virgola per i decimali (1.234,56)", isOn: $colonne.virgolaDecimale)
                Toggle("Inverti il segno (carte: positivo = spesa)", isOn: $colonne.invertiSegno)
            } header: { Text("Formato") }
            Section {
                ForEach(Array(prova.estratto.righe.prefix(5).enumerated()), id: \.offset) { _, r in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(r.descrizione).lineLimit(1)
                            Text(r.data.breve).font(.caption).foregroundStyle(Tinta.secondario)
                        }
                        Spacer()
                        Text(r.importo.valuta(r.valuta ?? "EUR")).monospacedDigit().foregroundStyle(r.importo > 0 ? Tinta.entrate : .primary)
                    }
                }
            } header: { Text(prova.estratto.righe.count == 1 ? "Prova: 1 movimento letto" : "Prova: \(prova.estratto.righe.count) movimenti letti") } footer: {
                if prova.nonLette > 0 {
                    Text(prova.nonLette == 1 ? "Una riga ha una data o un importo che non riesco a leggere: controlla il formato della data e le colonne."
                         : "\(prova.nonLette) righe hanno una data o un importo che non riesco a leggere: controlla il formato della data e le colonne.").foregroundStyle(Tinta.avviso)
                }
            }
            Section {
                Button("Continua") { letto = prova; mostra() }.bold().disabled(prova.estratto.righe.isEmpty)
            }
        }
        .menuLeggibili()
    }
}

/// Correzione di una riga dell'estratto prima di importarla.
fileprivate struct ModificaVoce: View {
    @Binding var voce: ImportEstratto.Voce
    let conto: Conto
    let fine: () -> Void
    @Environment(\.modelContext) private var context
    @Query(sort: \Categoria.ordine) private var categorie: [Categoria]
    @State private var importoTesto = ""

    var body: some View {
        let tipo = voce.suggerimento.tipo, sotto = Tassonomia.voci(per: voce.suggerimento.categoria)
        return Form {
            Section("Dall'estratto") { Text(voce.originale.descrizione).font(.footnote).foregroundStyle(Tinta.secondario) }
            Section {
                TextField("Nome", text: Binding(get: { voce.suggerimento.titolo }, set: { voce.suggerimento.titolo = $0; voce.corretta = true }))
                Picker("Tipo", selection: Binding(get: { tipo }, set: { ImportEstratto.imposta($0, in: &voce) })) {
                    ForEach(TipoMovimento.allCases) { Text($0.etichetta).tag($0) }
                }
                if tipo == .spesa || tipo == .entrata {
                    Picker("Categoria", selection: Binding(get: { voce.suggerimento.categoria }, set: { voce.suggerimento.categoria = $0; voce.suggerimento.sottocategoria = ""; voce.corretta = true })) {
                        Text("Nessuna").tag(Categoria?.none)
                        ForEach(categorie.filter { $0.tipo == tipo }) { c in
                            Label { Text(c.nome) } icon: { IconaCategoria(categoria: c, dimensione: 26) }.tag(Optional(c))
                        }
                    }
                    .pickerStyle(.navigationLink)
                    if !sotto.isEmpty {
                        Picker("Sottocategoria", selection: Binding(get: { voce.suggerimento.sottocategoria }, set: { voce.suggerimento.sottocategoria = $0; voce.corretta = true })) {
                            Text("Nessuna").tag("")
                            ForEach(sotto, id: \.self) { Text(Tassonomia.mostra($0)).tag($0) }
                        }
                        .pickerStyle(.navigationLink)
                    }
                }
            }
            Section {
                DatePicker("Data", selection: $voce.riga.data, displayedComponents: .date)
                LabeledContent("Importo") {
                    TextField("0,00", text: $importoTesto)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .onChange(of: importoTesto) { _, t in
                            guard let v = leggiNumero(t), v != 0, abs(v) < 1e12 else { return }
                            voce.riga.importo = (voce.riga.importo > 0 ? abs(v) : -abs(v)).centesimi
                        }
                }
                Toggle("Soldi in arrivo", isOn: Binding(get: { voce.riga.importo > 0 }, set: { if $0 != (voce.riga.importo > 0) { ImportEstratto.inverti(&voce, su: conto, in: context) } }))
            }
            Section { Toggle("Importa questa riga", isOn: Binding(get: { voce.inclusa }, set: { voce.scelta = $0 })) }
        }
        .menuLeggibili()
        .navigationTitle("Correggi")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine", action: fine) } }
        .onAppear { importoTesto = abs(voce.riga.importo).formatted(.number.precision(.fractionLength(2)).grouping(.never)) }
    }
}

fileprivate struct RigaVoce: View {
    let voce: ImportEstratto.Voce
    let valuta: String
    var freccia = true

    var body: some View {
        HStack(spacing: 10) {
            switch voce.suggerimento.tipo {
            case .giroconto: IconaCategoria("arrow.left.arrow.right", "#8E8E93", dimensione: 26)
            case .investimento: IconaCategoria("chart.line.uptrend.xyaxis", "#8E8E93", dimensione: 26)
            case .spesa, .entrata: IconaCategoria(categoria: voce.suggerimento.categoria, dimensione: 26)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(voce.suggerimento.titolo).lineLimit(2)
                Text(dettagli).font(.caption).foregroundStyle(Tinta.secondario).lineLimit(2)
            }
            Spacer()
            Text(voce.riga.importo.valuta(valuta)).font(.callout).monospacedDigit().foregroundStyle(voce.riga.importo > 0 ? Tinta.entrate : .primary)
            if freccia { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
        }
        .contentShape(Rectangle())
        .opacity(voce.inclusa ? 1 : 0.5)
        .accessibilityElement(children: .combine)
    }

    private var dettagli: String {
        let sotto = voce.suggerimento.sottocategoria
        let stato: String? = switch voce.stato {
        case .nuova: nil
        case .completa: String(localized: "già registrato")
        case .presente: String(localized: "già presente")
        case .eliminata: String(localized: "eliminato da te")
        case .altraValuta: String(localized: "in \(voce.riga.valuta ?? "")")
        }
        if let t = voce.riga.titoli { return [voce.riga.data.giornoMese, t.operazione.etichetta, t.quote > 0 ? String(localized: "\(t.quote.quote) quote") : nil, stato].compactMap { $0 }.joined(separator: " · ") }
        return [voce.riga.data.giornoMese, sotto.isEmpty ? voce.suggerimento.categoria?.nome ?? voce.suggerimento.tipo.etichetta : Tassonomia.mostra(sotto), stato].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Apple Intelligence

/// Ultima risorsa per un PDF che le regole non leggono: il modello del telefono, su pezzi brevi (il suo contesto è di circa 4.000 token).
fileprivate enum LettoreIA {

    static func leggi(_ testo: String, avanzamento: (String) -> Void) async -> [ParserEstratto.Riga] {
        guard case .available = SystemLanguageModel.default.availability else { return [] }
        let pezzi = pezzi(testo)
        var righe: [ParserEstratto.Riga] = []
        for (i, pezzo) in pezzi.enumerated() {
            avanzamento(String(localized: "Leggo con Apple Intelligence: \(i + 1) di \(pezzi.count)…"))
            righe += (try? await chiedi(pezzo)) ?? []
        }
        return righe
    }

    /// Mezza pagina circa per volta, tagliando sugli a capo.
    private static func pezzi(_ testo: String, massimo: Int = 2000) -> [String] {
        var pezzi: [String] = []
        var corrente = ""
        for riga in testo.components(separatedBy: .newlines) {
            if corrente.count + riga.count > massimo, !corrente.isEmpty {
                pezzi.append(corrente)
                corrente = ""
            }
            corrente += riga + "\n"
        }
        if !corrente.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { pezzi.append(corrente) }
        return pezzi
    }

    private static func chiedi(_ testo: String) async throws -> [ParserEstratto.Riga] {
        let sessione = LanguageModelSession(instructions: """
            Estrai i movimenti da un pezzo di estratto conto bancario italiano. \
            Ignora intestazioni, saldi iniziali e finali, totali e righe senza importo. \
            Le uscite (addebiti, Dare, pagamenti, prelievi) hanno importo negativo, le entrate (accrediti, Avere) positivo.
            """)
        let risposta = try await sessione.respond(to: testo, generating: MovimentiLettiIA.self)
        return risposta.content.movimenti.compactMap { m in
            guard let data = ["dd/MM/yyyy", "dd/MM/yy", "yyyy-MM-dd", "dd.MM.yyyy"].lazy.compactMap({ ParserEstratto.leggiData(m.data, formato: $0) }).first,
                  m.importo != 0, abs(m.importo) < 1e12, !m.descrizione.isEmpty else { return nil }
            return ParserEstratto.Riga(data: data, descrizione: m.descrizione, importo: m.importo.centesimi)
        }
    }
}

@Generable(description: "Un movimento dell'estratto conto")
fileprivate struct MovimentoLettoIA {
    @Guide(description: "Data dell'operazione, formato gg/mm/aaaa")
    var data: String
    @Guide(description: "Descrizione dell'operazione come è scritta")
    var descrizione: String
    @Guide(description: "Importo in euro con segno: negativo per le uscite, positivo per le entrate")
    var importo: Double
}

@Generable(description: "I movimenti trovati nel testo")
fileprivate struct MovimentiLettiIA {
    @Guide(description: "Tutti i movimenti, nell'ordine; lista vuota se non ce ne sono")
    var movimenti: [MovimentoLettoIA]
}
