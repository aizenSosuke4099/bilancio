import Combine
import SwiftUI
import SwiftData

/// Ciò che le pagine del 730 condividono: l'anno e il prospetto, rifatto dopo ogni risposta.
@Observable final class StatoFisco {
    let context: ModelContext
    var anno: Int { didSet { ultima = nil; aggiorna() } }
    private(set) var prospetto: Prospetto
    /// L'ultima risposta data: si può annullare finché non se ne dà un'altra.
    private(set) var ultima: (testo: String, annulla: () -> Void)?
    @ObservationIgnored private var ascolto: AnyCancellable?

    init(anno: Int, in context: ModelContext) {
        self.context = context
        self.anno = anno
        prospetto = Prospetto(anno: anno, in: context)
        // un pagamento o un conto eliminato mentre queste pagine sono sotto un'altra non si può più leggere: si rifà subito il prospetto
        ascolto = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context).sink { [weak self] n in
            if n.haEliminato { self?.aggiorna() }
        }
    }

    func aggiorna() { prospetto = Prospetto(anno: anno, in: context) }

    func cambia(_ modifica: (inout DatiFiscali) -> Void) {
        var d = ArchivioFiscale.dati(anno, in: context)
        modifica(&d)
        ArchivioFiscale.salva(d, anno: anno, in: context)
        aggiorna()
    }

    /// Dà una risposta; `azione` restituisce come tornare indietro.
    func rispondi(_ testo: String, _ azione: () -> () -> Void) {
        let annulla = azione()
        aggiorna()
        ultima = (testo, { [weak self] in annulla(); self?.ultima = nil; self?.aggiorna() })
    }
}

/// 730 di un anno d'imposta.
struct FiscoView: View {
    let anno: Int
    @Environment(\.modelContext) private var context
    @State private var stato: StatoFisco?

    var body: some View {
        Group {
            if let stato {
                #if DEBUG
                if let p = PaginaInterna.diProva(stato) { VistaInterna(stato: stato, pagina: p) } else { PaginaFisco(stato: stato) }
                #else
                PaginaFisco(stato: stato)
                #endif
            } else {
                Color(.systemGroupedBackground).ignoresSafeArea()
            }
        }
        .task {
            guard stato == nil else { return }
            Fisco.aggiorna(in: context)
            stato = StatoFisco(anno: anno, in: context)
        }
    }
}

/// Le pagine a cui si arriva da quella principale.
enum PaginaInterna: Hashable, Identifiable {
    case righe, situazione, estero, file, cu, domande, farmacie, esporta
    /// Un documento del file del Sistema TS.
    case documento(String)
    /// Un pagamento, per vedere e correggere come entra nel 730.
    case spesa(PersistentIdentifier)
    /// Le spese di una voce.
    case gruppo(String)
    /// I pagamenti di una domanda, per rispondere uno per uno.
    case pagamenti(String)
    var id: Self { self }

    #if DEBUG
    /// `-apri fisco:2026:righe` apre direttamente una pagina interna, per fotografarla.
    static func diProva(_ stato: StatoFisco) -> PaginaInterna? {
        let parti = (UserDefaults.standard.string(forKey: "apri") ?? "").split(separator: ":").map(String.init)
        guard parti.count > 2, parti[0] == "fisco" else { return nil }
        let semplici: [String: PaginaInterna] = ["righe": .righe, "situazione": .situazione, "estero": .estero, "file": .file, "cu": .cu, "domande": .domande, "farmacie": .farmacie, "esporta": .esporta]
        switch parti[2] {
        case "pagamenti": return stato.prospetto.domande.first.map { .pagamenti($0.id) }
        case "spesa": return stato.prospetto.gruppo("sanitarie")?.spese.first { $0.movimento != nil }?.movimento.map { .spesa($0.persistentModelID) }
        default: return semplici[parti[2]] ?? .gruppo(parti[2])
        }
    }
    #endif
}

struct VistaInterna: View {
    let stato: StatoFisco
    let pagina: PaginaInterna

    var body: some View {
        switch pagina {
        case .righe: RigheModelloView(stato: stato)
        case .situazione: SituazioneFiscaleView(stato: stato)
        case .estero: EsteroFiscaleView(stato: stato)
        case .file: FileTSView(stato: stato)
        case .cu: CUView(stato: stato)
        case .domande: DomandeFiscaliView(stato: stato)
        case .farmacie: DomandeFiscaliView(stato: stato, farmacie: true)
        case .esporta: EsportaFiscoView(stato: stato)
        case .gruppo(let voce): GruppoFiscaleView(stato: stato, voce: voce)
        case .pagamenti(let id): PagamentiDomandaView(stato: stato, id: id)
        case .spesa(let id): if let m = stato.context.model(for: id) as? Movimento, Fisco.esiste(m) { SpesaFiscaleView(movimento: m) { stato.aggiorna() } }
        case .documento(let id): if let d = stato.prospetto.dati.ts.first(where: { $0.id == id }) { DocumentoTSView(documento: d) }
        }
    }
}

extension View {
    /// Salva poco dopo l'ultima modifica, e subito quando si esce: mentre si scrive il conto non si rifà a ogni cifra.
    func salvaConCalma(_ valore: some Equatable, _ salva: @escaping () -> Void) -> some View {
        task(id: valore) { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { salva() } }.onDisappear(perform: salva)
    }
}

// MARK: - Pagina principale

struct PaginaFisco: View {
    @Bindable var stato: StatoFisco
    @State private var pagina: PaginaInterna?

    private var anni: [Int] {
        let oggi = Date().anno
        return Set([oggi - 1, oggi, stato.anno]).sorted(by: >)
    }

    var body: some View {
        let p = stato.prospetto
        List {
            TestaElenco { TestataFisco(stato: stato) { pagina = $0 } }
            Section { PercorsoFisco(stato: stato) { pagina = $0 }.id(stato.anno) }
            DomandeInBreve(stato: stato) { pagina = $0 }
            raccolto(p)
            if !p.estero.isEmpty { estero(p) }
            Section {
                NavigationLink { VistaInterna(stato: stato, pagina: .righe) } label: { Label("Rigo per rigo", systemImage: "list.number") }
                NavigationLink { VistaInterna(stato: stato, pagina: .situazione) } label: { Label("La tua situazione", systemImage: "person.text.rectangle") }
                NavigationLink { VistaInterna(stato: stato, pagina: .esporta) } label: { Label("Riepilogo da salvare", systemImage: "square.and.arrow.up") }
            }
            TestaElenco {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Regole730.tradotto(p.regole.avvertenza.titolo)).font(.subheadline.bold())
                    Text(Regole730.tradotto(p.regole.avvertenza.testo)).font(.footnote).foregroundStyle(Tinta.secondario)
                    if let motivo = p.motivoProvvisorio { Text(motivo).font(.footnote).foregroundStyle(Tinta.secondario) }
                }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle(p.modello)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pagina) { VistaInterna(stato: stato, pagina: $0) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Anno", selection: $stato.anno) { ForEach(anni, id: \.self) { Text("730/\(String($0 + 1)), redditi \(String($0))").tag($0) } }
                } label: { Text(verbatim: String(stato.anno)) }
                    .accessibilityLabel("Anno dei redditi: \(String(stato.anno))")
            }
        }
        .onAppear { stato.aggiorna() }
    }

    @ViewBuilder private func raccolto(_ p: Prospetto) -> some View {
        if !p.gruppi.isEmpty || !p.sottoFranchigia.isEmpty || !p.farmacie.isEmpty {
            Section("Spese raccolte") {
                ForEach(p.gruppi) { g in
                    NavigationLink { VistaInterna(stato: stato, pagina: .gruppo(g.voce)) } label: { RigaGruppoFiscale(gruppo: g, prospetto: p) }
                }
                if !p.farmacie.isEmpty {
                    NavigationLink { VistaInterna(stato: stato, pagina: .farmacie) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "pills").font(.title3).foregroundStyle(Tinta.secondario).frame(width: 30).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Farmacie senza scontrino")
                                Text(p.fileCompleto ? "\(p.farmacie.reduce(0) { $0 + $1.totale }.euroTondo) che non sono nel file del Sistema TS: senza codice fiscale non si detraggono."
                                     : "\(p.farmacie.reduce(0) { $0 + $1.totale }.euroTondo) che per ora non conto: li chiarisce il file del Sistema TS.")
                                    .font(.subheadline).foregroundStyle(Tinta.secondario)
                            }
                        }
                    }
                }
                ForEach(p.sottoFranchigia.sorted { $0.key < $1.key }.filter { p.gruppo($0.key) == nil }, id: \.key) { voce, totale in
                    HStack(spacing: 12) {
                        IconaFiscale(voce: voce)
                        Text("\(SpeseFiscali.nome(voce)): \(totale.euroInteri). Contano solo sopra i \((p.regole.spesa(voce)?.franchigia ?? 0).euroInteri), quindi per ora non serve dirmi cos'erano.")
                            .font(.subheadline).foregroundStyle(Tinta.secondario)
                    }
                }
            }
        }
    }

    private func estero(_ p: Prospetto) -> some View {
        let serve = p.estero.filter { if case .serve = $0.esito { true } else { false } }
        let dubbi = p.estero.filter { [.daChiedere, .nonEscluso].contains($0.esito) }
        return Section {
            NavigationLink { VistaInterna(stato: stato, pagina: .estero) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "globe").font(.title3).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Conti e investimenti all'estero")
                        Text(!serve.isEmpty ? "Da dichiarare nel quadro W: \(serve.map(\.nome).formatted(.list(type: .and)))."
                             : dubbi.isEmpty ? "Con i dati che ho, per ora niente da dichiarare." : "Non posso ancora escludere che vadano dichiarati.")
                            .font(.subheadline).foregroundStyle(Tinta.secondario)
                    }
                }
            }
        }
    }
}

/// Il numero della pagina, e a parole a che punto si è.
private struct TestataFisco: View {
    let stato: StatoFisco
    let apri: (PaginaInterna) -> Void

    var body: some View {
        let p = stato.prospetto, t = p.testata()
        VStack(alignment: .leading, spacing: 4) {
            if let cifra = t.cifra {
                Button { apri(.righe) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { sopra(t); if p.provvisorio { Self.provvisorio } }
                            VStack(alignment: .leading, spacing: 2) { sopra(t); if p.provvisorio { Self.provvisorio } }
                        }
                        Cifra(cifra)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Apre il calcolo rigo per rigo")
            } else {
                Text(t.sopra).font(.title.bold()).accessibilityAddTraits(.isHeader)
            }
            ForEach(t.note, id: \.self) { Text($0).font(.subheadline).foregroundStyle(Tinta.secondario) }
            Text(p.frase()).font(.body).padding(.top, 4)
            if t.cifra != nil { Text(p.avvertenzaBreve).font(.caption).foregroundStyle(Tinta.secondario).padding(.top, 2) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sopra(_ t: Prospetto.Testata) -> some View { Text(t.sopra).font(.subheadline).foregroundStyle(Tinta.secondario) }
    /// Le regole di quell'anno non sono ancora definitive: il motivo è in fondo alla pagina.
    private static var provvisorio: some View {
        Text("provvisorio").font(.caption).foregroundStyle(Tinta.secondario).padding(.horizontal, 7).padding(.vertical, 2).overlay(Capsule().strokeBorder(.secondary.opacity(0.5)))
    }
}

/// Le tappe del 730, una sotto l'altra: quella di adesso è aperta e dice cosa fare.
private struct PercorsoFisco: View {
    let stato: StatoFisco
    let apri: (PaginaInterna) -> Void
    @State private var aperto: Prospetto.Passo.Tipo?
    @State private var toccato = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let passi = stato.prospetto.passi()
        let visibile = toccato ? aperto : passi.first { $0.stato == .adesso }?.tipo
        VStack(alignment: .leading, spacing: 0) {
            ForEach(passi) { passo in
                HStack(alignment: .top, spacing: 12) {
                    Punto(stato: passo.stato, ultimo: passo.tipo == passi.last?.tipo)
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            withAnimation(.snappy) { aperto = visibile == passo.tipo ? nil : passo.tipo; toccato = true }
                        } label: { titolo(passo).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .accessibilityHint(visibile == passo.tipo ? "Chiude la spiegazione" : "Spiega cosa fare")
                        if visibile == passo.tipo {
                            Text(passo.testo).font(.subheadline).foregroundStyle(Tinta.secondario).fixedSize(horizontal: false, vertical: true)
                            azione(passo)
                        }
                    }
                    .padding(.bottom, visibile == passo.tipo ? 14 : 10)
                }
                .fixedSize(horizontal: false, vertical: true)   // così la linea è alta quanto il testo accanto
            }
        }
        .padding(.top, 6)
    }

    private func titolo(_ passo: Prospetto.Passo) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) { nome(passo).lineLimit(1); Spacer(minLength: 8); quando(passo).lineLimit(1) }
            VStack(alignment: .leading, spacing: 2) { nome(passo); quando(passo) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(passo.titolo), \(passo.stato == .fatto ? String(localized: "fatto") : passo.stato == .adesso ? String(localized: "da fare adesso") : String(localized: "più avanti")), \(passo.quando)"))
        .accessibilityAddTraits(.isButton)
    }
    private func nome(_ passo: Prospetto.Passo) -> some View {
        Text(passo.titolo).font(passo.stato == .adesso ? .body.weight(.semibold) : .body).foregroundStyle(passo.stato == .dopo ? Tinta.secondario : Color.primary)
    }
    private func quando(_ passo: Prospetto.Passo) -> some View {
        Text(passo.stato == .fatto ? String(localized: "fatto") : passo.quando).font(.footnote).foregroundStyle(Tinta.secondario)
    }

    @ViewBuilder private func azione(_ passo: Prospetto.Passo) -> some View {
        let p = stato.prospetto
        switch passo.azione {
        case .importaFile: pulsante(passo, p.dati.tsImportatoIl == nil ? "Importa il file" : "Vedi il file importato") { apri(.file) }
        case .cu: pulsante(passo, p.dati.cu.isEmpty ? "Aggiungi la CU" : "Apri la CU") { apri(.cu) }
        case .precompilata: pulsante(passo, "Apri il sito dell'Agenzia") { openURL(URL(string: "https://infoprecompilata.agenziaentrate.gov.it")!) }
        case .inviata: pulsante(passo, p.dati.inviataIl == nil ? "L'ho inviata" : "Non l'ho ancora inviata") { withAnimation { stato.cambia { $0.inviataIl = $0.inviataIl == nil ? Date() : nil } } }
        case nil: EmptyView()
        }
    }

    /// Pieno solo per la cosa da fare adesso.
    @ViewBuilder private func pulsante(_ passo: Prospetto.Passo, _ testo: LocalizedStringKey, _ azione: @escaping () -> Void) -> some View {
        if passo.stato == .adesso { Button(testo, action: azione).buttonStyle(.borderedProminent) } else { Button(testo, action: azione).buttonStyle(.bordered) }
    }

    /// Il segno di una tappa con la linea che la unisce alle altre.
    private struct Punto: View {
        let stato: Prospetto.Passo.Stato
        let ultimo: Bool
        @ScaledMetric private var misura = 20

        var body: some View {
            Image(systemName: stato == .fatto ? "checkmark.circle.fill" : stato == .adesso ? "circle.inset.filled" : "circle")
                .font(.system(size: misura)).foregroundStyle(stato == .dopo ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                .frame(maxHeight: .infinity, alignment: .top)
                .background(alignment: .top) {
                    if !ultimo { Rectangle().fill(stato == .fatto ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)).frame(width: 2).padding(.top, misura + 5).padding(.bottom, -1) }
                }
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Pezzi comuni

struct IconaFiscale: View {
    let voce: String
    @ScaledMetric private var misura = 30
    var body: some View {
        Image(systemName: SpeseFiscali.icona(voce)).font(.system(size: misura * 0.55)).foregroundStyle(.tint).frame(width: misura).accessibilityHidden(true)
    }
}

/// Un gruppo di spese: quanto, quante, e quanto può valere.
private struct RigaGruppoFiscale: View {
    let gruppo: Prospetto.Gruppo
    let prospetto: Prospetto

    var body: some View {
        HStack(spacing: 12) {
            IconaFiscale(voce: gruppo.voce)
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) { nome.lineLimit(1); Spacer(minLength: 8); totale }
                    VStack(alignment: .leading, spacing: 2) { nome; totale }
                }
                Text(spiegazione).font(.subheadline).foregroundStyle(Tinta.secondario)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var nome: some View { Text(SpeseFiscali.nome(gruppo.voce)) }
    @ViewBuilder private var totale: some View { if gruppo.totale != 0 { Text(gruppo.totale.euroInteri).monospacedDigit().fontWeight(.semibold) } }

    private var spiegazione: String {
        let mancano = gruppo.spese.filter { $0.prova == .manca }.count
        let documenti = mancano == 0 ? "" : mancano == 1 ? String(localized: " Manca un documento.") : String(localized: " Mancano \(mancano) documenti.")
        if gruppo.voce == VoceSpeciale.affitto, prospetto.contrattoDaCompletare { return String(localized: "Mancano i dati del contratto.") }
        if gruppo.voce == VoceSpeciale.mutuo, prospetto.mutuoDaCompletare { return String(localized: "Mancano gli interessi dell'anno.") }
        if prospetto.regole.spesa(gruppo.voce)?.tipo == "detrazioneARate" { return String(localized: "Si detraggono in dieci anni: il calcolo non li comprende.") + documenti }
        if gruppo.deduzione { return String(localized: "\(gruppo.vale.euroInteri) si tolgono dal reddito.") + documenti }
        if prospetto.risultato != nil, gruppo.vale > 0 { return String(localized: "Detrazione di \(gruppo.vale.euroInteri).") + documenti }
        if gruppo.vale == 0, let f = prospetto.regole.spesa(gruppo.voce)?.franchigia, f > 0 { return String(localized: "Contano solo sopra i \(f.euroInteri).") + documenti }
        return String(localized: "Fino a \(gruppo.vale.euroInteri) di detrazione.") + documenti
    }
}
