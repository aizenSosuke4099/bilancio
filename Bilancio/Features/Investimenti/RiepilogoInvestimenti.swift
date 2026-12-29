import Foundation
import SwiftData

/// I numeri della scheda Investimenti, calcolati una volta quando si apre e dopo ogni salvataggio: mai dentro `body`.
struct RiepilogoInvestimenti {

    /// Uno strumento con i suoi numeri già pronti da mostrare.
    struct Voce: Identifiable {
        let strumento: Strumento
        let id: PersistentIdentifier
        let nome: String
        let piattaforma: String
        let tipo: String
        /// Da quando è vecchio il valore, se lo è: "Prezzo fermo dal 12 dic", "Valore del 30 set".
        let nota: String?
        let fermo: Bool
        let valore: Double
        let versato: Double
        let investito: Double
        let guadagno: Double
        let rendimento: Double
        fileprivate let storia: Portafoglio.Storia

        init(_ s: Strumento, fermi: [Strumento] = [], oggi: Date = Date()) {
            strumento = s
            storia = Portafoglio.Storia(s)
            id = s.persistentModelID
            nome = Portafoglio.nomeBreve(s)
            piattaforma = s.piattaforma.isEmpty ? DatiIniziali.localizzato("Altro") : s.piattaforma
            tipo = s.tipo.etichetta
            fermo = fermi.contains { $0 === s }
            valore = storia.valoreOggiEUR
            versato = storia.versato
            investito = storia.investito
            guadagno = storia.guadagno
            rendimento = storia.rendimento
            let scritto = s.valoreManuale ? s.valutazioni.map(\.data).max() : ((s.ticker ?? "").isEmpty ? s.ultimoPrezzoData : nil)
            if fermo { nota = s.ultimoPrezzoData.map { String(localized: "Prezzo fermo dal \($0.giornoMese)").eliso } ?? String(localized: "Manca il prezzo") }
            else if let scritto, scritto < oggi.aggiungendo(giorni: -31) { nota = String(localized: "Valore del \(scritto.breve)") } else { nota = nil }
        }
    }

    /// Strumenti della stessa piattaforma o dello stesso tipo.
    struct Gruppo: Identifiable {
        let nome: String
        let voci: [Voce]
        var id: String { nome }
        var valore: Double { voci.reduce(0) { $0 + $1.valore } }
    }

    /// Quanto è stato versato e guadagnato in un anno. `anno` nil: prima che l'app conoscesse gli strumenti.
    struct Anno: Identifiable {
        let anno: Int?
        let versato: Double
        let guadagno: Double
        var id: Int { anno ?? 0 }
    }

    /// Dal valore più alto.
    let voci: [Voce]
    let daAssegnare: [PAC.DaAssegnare]
    let valore: Double
    let versato: Double
    let guadagno: Double
    /// Denominatore della percentuale: tutto ciò che è stato messo, senza togliere le vendite.
    let investito: Double
    let incassato: Double
    /// Fine mese per fine mese, al massimo 5 anni; l'ultimo punto è oggi.
    let andamento: [Portafoglio.Punto]
    /// Dal più recente. La somma torna con `versato` e `guadagno`.
    let anni: [Anno]

    init(in context: ModelContext, oggi: Date = Date()) {
        let strumenti = (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { !$0.archiviato }))) ?? []
        let fermi = Prezzi.fermi(strumenti, oggi: oggi)
        voci = strumenti.map { Voce($0, fermi: fermi, oggi: oggi) }.sorted { ($0.valore, $1.nome) > ($1.valore, $0.nome) }
        daAssegnare = PAC.daAssegnare(in: context)
        let sospeso = daAssegnare.reduce(0) { $0 + $1.importo() }
        valore = voci.reduce(sospeso) { $0 + $1.valore }
        versato = voci.reduce(sospeso) { $0 + $1.versato }
        guadagno = voci.reduce(0) { $0 + $1.guadagno }
        investito = voci.reduce(max(0, sospeso)) { $0 + $1.investito }
        let storie = voci.map(\.storia)
        incassato = storie.reduce(0) { $0 + $1.incassato }

        guard let primo = (storie.compactMap(\.primo) + daAssegnare.flatMap(\.movimenti).map(\.data)).min() else { andamento = []; anni = []; return }
        let corrente = oggi.inizioMese, inizio = max(primo.inizioMese, corrente.aggiungendo(mesi: -59))
        let mesi = (0..<60).map { inizio.aggiungendo(mesi: $0) }.filter { $0 <= corrente }
        // a dicembre di ogni anno, a partire da quello prima del primo versamento: lì c'è solo la «Situazione iniziale»
        let dicembri = (primo.anno - 1...oggi.anno).map { $0 == oggi.anno ? corrente : inizioMese(anno: $0, mese: 12) }
        let punti = Dictionary(Portafoglio.andamento(mesi: Array(Set(mesi + dicembri)), in: context, oggi: oggi).map { ($0.mese, $0) }, uniquingKeysWith: { a, _ in a })
        andamento = mesi.compactMap { punti[$0] }
        var elenco: [Anno] = [], precedente = (versato: 0.0, guadagno: 0.0)
        for (n, dicembre) in dicembri.enumerated() {
            guard let p = punti[dicembre] else { continue }
            let anno = primo.anno - 1 + n
            let a = Anno(anno: n == 0 ? nil : anno, versato: p.versato - precedente.versato,
                         guadagno: p.valore - p.versato - precedente.guadagno + storie.reduce(0) { $0 + $1.incassato(anno: anno) })
            precedente = (p.versato, p.valore - p.versato)
            if n > 0 || abs(a.versato) > 0.5 || abs(a.guadagno) > 0.5 { elenco.append(a) }
        }
        anni = elenco.reversed()
    }

    func gruppi(per nome: (Voce) -> String) -> [Gruppo] {
        Dictionary(grouping: voci, by: nome).map { Gruppo(nome: $0, voci: $1) }.sorted { ($0.valore, $1.nome) > ($1.valore, $0.nome) }
    }
}

#if DEBUG
extension RiepilogoInvestimenti {
    static func autoverifica() {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
        let oggi = g(2027, 3, 20)
        precondition(RiepilogoInvestimenti(in: ctx, oggi: oggi).andamento.isEmpty)
        func strumento(_ nome: String, _ piattaforma: String, _ tipo: TipoStrumento, _ operazioni: [(TipoOperazione, Date, Double, Double, String)], valori: [(Date, Double)] = []) -> Strumento {
            let s = Strumento(nome: nome, isin: "", tipo: tipo, piattaforma: piattaforma)
            ctx.insert(s)
            for (t, d, quote, importo, nota) in operazioni {
                let op = Operazione(data: d, tipo: t, quote: quote, prezzo: quote > 0 ? importo / quote : 0, importo: importo)
                op.nota = nota
                ctx.insert(op)
                op.strumento = s
            }
            for (d, v) in valori { let x = Valutazione(data: d, valore: v); ctx.insert(x); x.strumento = s }
            return s
        }
        let etf = strumento("Mondo UCITS ETF (Acc)", "Broker", .etf, [(.acquisto, g(2027, 1, 10), 100, 10_000, "Situazione iniziale"), (.acquisto, g(2027, 2, 2), 2, 240, ""), (.dividendo, g(2027, 3, 1), 0, 50, "")],
                            valori: [(g(2027, 1, 10), 12_000)])
        etf.ultimoPrezzo = 125
        etf.ultimoPrezzoData = oggi
        _ = strumento("Gestione", "Robo", .gestione, [(.versamento, g(2025, 6, 1), 0, 1_000, ""), (.versamento, g(2026, 6, 1), 0, 500, "")], valori: [(g(2025, 12, 31), 1_050), (g(2026, 12, 31), 1_650)])
        let m = Movimento(data: g(2027, 3, 1), importo: -300, tipo: .investimento, titolo: "Ignoto", origine: .banca, stato: .confermato)
        ctx.insert(m)
        try! ctx.save()
        let r = RiepilogoInvestimenti(in: ctx, oggi: oggi)
        precondition(r.voci.map(\.nome) == ["Mondo", "Gestione"] && r.valore == 12_750 + 1_650 + 300 && r.versato == 10_240 + 1_500 + 300 && r.guadagno == 2_510 + 50 + 150, "\(r.valore) \(r.versato) \(r.guadagno)")
        precondition(r.andamento.last?.valore == r.valore && r.andamento.last?.versato == r.versato && r.andamento.count == 22 && r.valore == Contabilita.investimenti(in: ctx))
        // anno per anno: la somma torna, e ciò che l'ETF aveva guadagnato prima di entrare nell'app non è del 2027
        precondition(abs(r.anni.reduce(0) { $0 + $1.versato } - r.versato) < 0.01 && abs(r.anni.reduce(0) { $0 + $1.guadagno } - r.guadagno) < 0.01)
        precondition(r.anni.map(\.anno) == [2027, 2026, 2025, nil] && r.anni[0].versato == 540 && r.anni[0].guadagno == 560 && r.anni[1].guadagno == 100 && r.anni[3].guadagno == 2_000, "\(r.anni)")
        precondition(r.voci[1].nota != nil && !r.voci[1].fermo && r.voci[0].nota == nil, "un valore di due mesi fa va detto")
        precondition(r.gruppi { $0.piattaforma }.map(\.nome) == ["Broker", "Robo"])
        print("RiepilogoInvestimenti.autoverifica OK")
    }
}
#endif
