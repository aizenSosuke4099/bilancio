import Foundation
import SwiftData

/// Qualcosa che merita attenzione. Se non ce ne sono, è tutto a posto.
struct Avviso: Identifiable, Hashable {
    enum Gravita: Int, Comparable {
        /// Una scelta facoltativa: guardarci migliora i numeri.
        case daGuardare
        /// Qualcosa non funziona: finché resta così mancano dati.
        case problema
        static func < (a: Gravita, b: Gravita) -> Bool { a.rawValue < b.rawValue }
    }
    /// Stabile: serve a non riproporre un avviso già visto.
    let id: String
    let gravita: Gravita
    let icona: String
    let testo: String
    let destinazione: Destinazione?
    /// Il pagamento fisso che manca: si può dire che questo mese non c'è (`Ricorrenti.salta`).
    var saltabile: PersistentIdentifier? = nil
}

enum Avvisi {
    /// Ogni parte dell'app aggiunge qui la funzione che dice cosa non va.
    private static func fonti(_ previsione: Previsione.Esito?) -> [(ModelContext) -> [Avviso]] { [
        { Collegamento.avvisi(in: $0) },
        { ImportEstratto.avvisi(in: $0) },
        { Pagamenti.avvisi(in: $0) },
        { CopiaAutomatica.unica.avvisi(in: $0) },
        { _ in ScadenzaFirma.avvisi() },
        CodaScontrini.avvisi,
        { scontriniSenzaAddebito(in: $0) },
        { esercentiDaRiconoscere(in: $0) },
        { Portafoglio.avvisi(in: $0) },
        { Previsione.avvisi(previsione ?? Previsione.calcola(in: $0)) },
        { Ricorrenti.avvisi(in: $0) },
        Rimborsi.avvisi,
        { _ in ISTAT.avvisi() },
        Fisco.avvisi,
    ] }

    /// `previsione`: chi l'ha già calcolata la passa, è il conto più lungo. Tra una parte e l'altra lo schermo respira.
    static func attuali(in context: ModelContext, previsione: Previsione.Esito? = nil) async -> [Avviso] {
        var avvisi: [Avviso] = []
        for f in fonti(previsione) where !Task.isCancelled {
            avvisi += f(context)
            await Task.yield()
        }
        return avvisi.sorted { $0.gravita > $1.gravita }
    }

    // MARK: Movimenti

    static func scontriniSenzaAddebito(in context: ModelContext, oggi: Date = Date()) -> [Avviso] {
        let m = ControlloMese.senzaAddebito(in: context, oggi: oggi)
        guard let primo = m.first else { return [] }
        return [Avviso(id: "scontrini-senza-addebito", gravita: .daGuardare, icona: "receipt",
                       testo: m.count == 1 ? String(localized: "Uno scontrino pagato con carta non ha ancora un addebito.")
                                           : String(localized: "\(m.count) scontrini pagati con carta non hanno ancora un addebito."),
                       destinazione: .controlloMese(primo.data.inizioMese))]
    }

    /// Solo gli esercenti sconosciuti che pesano: per due caffè in "Altro" non serve disturbare.
    static func esercentiDaRiconoscere(in context: ModelContext, oggi: Date = Date()) -> [Avviso] {
        let pesanti = Correzioni.sconosciuti(in: context, oggi: oggi).filter { $0.totale >= 50 }
        guard let primo = pesanti.first else { return [] }
        // il più grande, per nome: spesso basta leggerlo. La somma di tutti mischierebbe spese ed entrate
        let nome = primo.titolo, importo = primo.totale.euroTondo, altri = pesanti.count - 1
        return [Avviso(id: "da-riconoscere", gravita: .daGuardare, icona: "questionmark.circle",
                       testo: altri == 0 ? String(localized: "Non so cos'è «\(nome)»: \(importo) in 12 mesi.")
                            : altri == 1 ? String(localized: "Da riconoscere: «\(nome)», \(importo) in 12 mesi, e un altro.")
                                         : String(localized: "Da riconoscere: «\(nome)», \(importo) in 12 mesi, e altri \(altri)."),
                       destinazione: .daRiconoscere)]
    }
}

#if DEBUG
extension Avvisi {
    @MainActor static func autoverifica() async {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiIniziali.inserisciSeVuoto(ctx)
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
        let vuoto = await attuali(in: ctx)
        precondition(vuoto.isEmpty, "database vuoto: \(vuoto)")
        let carta = Conto(nome: "Carta", tipo: .carta)
        ctx.insert(carta)
        func paga(_ importo: Double, _ data: Date, _ nome: String) {
            let m = Movimento(data: data, importo: importo, tipo: .spesa, titolo: nome, origine: .estratto, stato: .confermato)
            ctx.insert(m)
            m.conto = carta
            m.chiave = Classificatore.chiave(nome)
            m.fonte = .segno
        }
        paga(-20, g(2027, 1, 10), "Zeta")
        paga(-29, g(2027, 1, 24), "Zeta")
        try! ctx.save()
        // 49 € non meritano un avviso, 51 sì
        precondition(esercentiDaRiconoscere(in: ctx, oggi: g(2027, 3, 1)).isEmpty)
        paga(-2, g(2027, 1, 25), "Zeta")
        try! ctx.save()
        precondition(esercentiDaRiconoscere(in: ctx, oggi: g(2027, 3, 1)).count == 1 && scontriniSenzaAddebito(in: ctx, oggi: g(2027, 3, 1)).isEmpty)
        // più d'uno: l'importo è quello del più grande, non la somma di spese ed entrate
        for i in 0..<2 { paga(-60 - Double(i), g(2027, 1, 26), "Teta \(i)") }
        try! ctx.save()
        let testo = esercentiDaRiconoscere(in: ctx, oggi: g(2027, 3, 1))[0].testo
        precondition(testo.contains((61.0).euroTondo) && !testo.contains((172.0).euroTondo) && testo.hasSuffix("e altri 2."), testo)
        print("Avvisi.autoverifica OK")
    }
}
#endif
