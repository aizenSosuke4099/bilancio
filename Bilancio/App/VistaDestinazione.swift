import SwiftUI
import SwiftData

extension View {
    /// Da mettere sul contenuto di ogni `NavigationStack`: rende apribile ogni `NavigationLink(value: Destinazione…)`.
    func destinazioni() -> some View {
        navigationDestination(for: Destinazione.self) { VistaDestinazione(destinazione: $0) }
    }
}

/// Come `NavigationLink { pagina } label: { … }`, ma per valore. Dentro una pagina aperta nell'altro modo un `NavigationLink(value:)` apre la sua sotto
/// quella che si sta guardando, e sembra che il tocco non faccia niente (iOS 27). Serve `destinazioni()` sullo stesso `NavigationStack`.
struct Apri<P: View, E: View>: View {
    private let pagina: () -> P, etichetta: E

    init(@ViewBuilder _ pagina: @escaping () -> P, @ViewBuilder label: () -> E) { (self.pagina, etichetta) = (pagina, label()) }

    var body: some View { NavigationLink(value: Destinazione.pagina(Pagina { AnyView(pagina()) })) { etichetta } }
}

/// La schermata di ogni `Destinazione`.
struct VistaDestinazione: View {
    let destinazione: Destinazione
    @Environment(\.modelContext) private var context

    var body: some View {
        switch destinazione {
        case .spese(let ambito): DettaglioSpeseView(ambito: ambito)
        case .movimenti(let f): ElencoMovimentiPeriodoView(filtro: f)
        case .movimento(let id): conOggetto(id) { (m: Movimento) in MovimentoEditorView(movimento: m, inPagina: true) }
        case .scontrino(let id): conOggetto(id) { (s: Scontrino) in ScontrinoDettaglioView(scontrino: s) }
        case .prodotto(let id): conOggetto(id) { (p: Prodotto) in DettaglioProdottoInflazione(prodotto: p) }
        case .daRiconoscere: DaRiconoscereView()
        case .controlloMese(let mese): ControlloFineMeseView(mese: mese)
        case .previsione: PrevisioneView()
        case .budget: CategorieView()
        case .consigli: ConsigliView()
        case .ricorrenti: RicorrentiView()
        case .ricorrenza(let id): conOggetto(id) { (r: Ricorrenza) in DettaglioRicorrenzaView(ricorrenza: r) }
        case .pagina(let p): p.vista()
        case .conti: ContiView()
        case .conto(let id): conOggetto(id) { (c: Conto) in ContoView(conto: c) }
        case .banche: BancheView()
        case .importa: ImportaEstrattoView()
        case .automazioni: AutomazioniView()
        case .inflazione: InflazioneView()
        case .archivio: ArchivioView()
        case .obiettivi: ObiettiviView()
        case .speseDivise: SpeseDiviseView()
        case .investimenti: InvestimentiView()
        case .patrimonio: PatrimonioView()
        case .valuta(let codice): ValutaView(valuta: codice)
        case .fisco(let anno): FiscoView(anno: anno)
        case .backup: SicurezzaView()
        case .copia: CopiaView()
        case .impostazioni: ImpostazioniView()
        }
    }

    /// L'oggetto può essere stato eliminato dopo il tocco (o da una sincronizzazione): si cerca, perché leggere un oggetto che non
    /// c'è più chiude l'app.
    @ViewBuilder private func conOggetto<T: PersistentModel, V: View>(_ id: PersistentIdentifier, @ViewBuilder _ vista: (T) -> V) -> some View {
        if let o = try? context.fetch(FetchDescriptor<T>(predicate: #Predicate { $0.persistentModelID == id })).first { vista(o) } else {
            ContentUnavailableView("Non c'è più", systemImage: "trash", description: Text("È stato eliminato o unito a un altro.").foregroundStyle(Tinta.secondario))
        }
    }
}

#if DEBUG
extension Destinazione {
    /// `-apri previsione` o `-apri "spese:Ristoranti e bar"` (anche `spese:Categoria/Sottocategoria/Esercente`, `movimenti:Categoria`,
    /// `movimento:Titolo`): apre una schermata all'avvio, per provarla senza toccare il simulatore.
    static func daArgomento(in context: ModelContext) -> Destinazione? {
        guard let testo = UserDefaults.standard.string(forKey: "apri") else { return nil }
        if testo.hasPrefix("spese:") {
            let parti = testo.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            var a = AmbitoSpese.mese(Date())
            a.categoria = parti.first.flatMap { $0.isEmpty ? nil : Classificatore.categoria(nome: $0, in: context)?.persistentModelID }
            if parti.count > 1, !parti[1].isEmpty { a.sottocategoria = parti[1] }
            if parti.count > 2, !parti[2].isEmpty { a.esercente = parti[2] }
            return .spese(a)
        }
        if testo.hasPrefix("valuta:") { return .valuta(String(testo.dropFirst(7))) }
        // "fisco:2026" o "fisco:2026:righe": la pagina interna la sceglie FiscoView
        if testo.hasPrefix("fisco:") { return .fisco(testo.split(separator: ":").dropFirst().first.flatMap { Int($0) } ?? Date().anno) }
        if testo.hasPrefix("movimenti") {
            var f = FiltroMovimenti(titolo: Date().nomeMese, da: Date().inizioMese, a: Date().inizioMeseSuccessivo)
            if let c = Classificatore.categoria(nome: String(testo.dropFirst(10)), in: context) { f.spese = AmbitoSpese(da: f.da, a: f.a, categoria: c.persistentModelID) }
            return .movimenti(f)
        }
        if testo.hasPrefix("movimento:") {
            let titolo = String(testo.dropFirst(10))
            return Correzioni.movimenti(di: titolo, in: context).max { $0.data < $1.data }.map { .movimento($0.persistentModelID) }
        }
        // scontrino, scontrino:Farmacia Centrale, prodotto
        if testo.hasPrefix("scontrino") {
            let tutti = (try? context.fetch(FetchDescriptor<Scontrino>(sortBy: [SortDescriptor(\.data, order: .reverse)]))) ?? []
            let nome = testo.dropFirst("scontrino:".count)
            return tutti.first { nome.isEmpty ? $0.statoRaw == "" && $0.righe.count > 5 : $0.negozio == nome }.map { .scontrino($0.persistentModelID) }
        }
        if testo == "prodotto" { return (try? context.fetch(FetchDescriptor<Prodotto>()))?.max { $0.righe.count < $1.righe.count }.map { .prodotto($0.persistentModelID) } }
        if testo == "ricorrenza" { return (try? context.fetch(FetchDescriptor<Ricorrenza>()))?.first { $0.automatica }.map { .ricorrenza($0.persistentModelID) } }
        let semplici: [String: Destinazione] = [
            "previsione": .previsione, "budget": .budget, "consigli": .consigli, "daRiconoscere": .daRiconoscere, "controlloMese": .controlloMese(Date()),
            "ricorrenti": .ricorrenti, "conti": .conti, "banche": .banche, "importa": .importa, "automazioni": .automazioni, "inflazione": .inflazione, "archivio": .archivio,
            "obiettivi": .obiettivi, "speseDivise": .speseDivise, "investimenti": .investimenti, "fisco": .fisco(Date().anno), "backup": .backup,
            "impostazioni": .impostazioni, "patrimonio": .patrimonio,
        ]
        return semplici[testo]
    }
}
#endif
