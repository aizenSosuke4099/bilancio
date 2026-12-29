import Foundation
import SwiftData

/// Calcoli in memoria usati da Anno, Mese, Previsione e Consigli. Quelli generali stanno in `Contabilita`.
enum CalcoliDashboard {

    // MARK: Formattazione

    /// 0.331 → "33%"
    static func percentoTondo(_ x: Double) -> String { x.formatted(.percent.precision(.fractionLength(0))) }
    /// 2650.4 → "2.650"
    static func numeroTondo(_ x: Double) -> String { x.formatted(.number.precision(.fractionLength(0))) }

    // MARK: Mesi

    static func giorniNelMese(_ mese: Date) -> Int {
        calendario.range(of: .day, in: .month, for: mese)?.count ?? 30
    }

    /// Spesa accumulata giorno per giorno nel mese, dal giorno 1 al giorno `giorni` (indice 0 = giorno 1).
    static func spesaCumulata(_ movimenti: [Movimento], mese: Date, giorni: Int) -> [Double] {
        let da = mese.inizioMese, a = mese.inizioMeseSuccessivo
        var giornaliere = Array(repeating: 0.0, count: max(giorni, 1))
        for m in movimenti where m.tipo == .spesa && m.data >= da && m.data < a {
            let g = m.data.giorno
            if g <= giornaliere.count { giornaliere[g - 1] -= m.impatto }
        }
        var somma = 0.0
        return giornaliere.map { somma += $0; return somma }
    }

    /// Un conto copre un mese se l'app aveva già suoi dati prima (il primo mese può cominciare a metà) e se arrivano fino in
    /// fondo: l'ultimo acquisto di un estratto può cadere qualche giorno prima della fine.
    static func copre(_ c: Contabilita.Copertura, _ mese: Date) -> Bool {
        c.dal < mese && c.al >= mese.inizioMeseSuccessivo.aggiungendo(giorni: -7)
    }

    /// Mesi di fila prima di `mese` che si possono confrontare (da `minimo` a 6) e i conti che li coprono tutti. Un conto con meno
    /// storico, o fermo prima di `mese`, resta fuori da tutti i mesi: altrimenti sembrerebbe un aumento o un risparmio.
    static func confrontabili(prima mese: Date, _ coperture: [PersistentIdentifier: Contabilita.Copertura], minimo: Int = 3) -> (mesi: [Date], conti: Set<PersistentIdentifier>) {
        let coperti = coperture.mapValues { c in (1...6).prefix { copre(c, mese.aggiungendo(mesi: -$0)) }.count }.filter { $0.value >= minimo }
        return ((1...6).prefix(coperti.values.min() ?? 0).map { mese.aggiungendo(mesi: -$0) }, Set(coperti.keys))
    }

    // MARK: Patrimonio nel tempo

    struct PuntoPatrimonio: Identifiable {
        /// Primo giorno del mese: il valore è quello a fine mese.
        let mese: Date
        let liquidita: Double
        let investimenti: Double
        var totale: Double { liquidita + investimenti }
        var id: Date { mese }
    }

    /// Patrimonio a fine mese per ciascun mese richiesto (si fermano al mese corrente, che vale quanto oggi). La liquidità si
    /// ricostruisce dai movimenti, gli investimenti da quote, prezzi e valutazioni: aggiungere un conto o uno strumento che si
    /// possedeva già cambia tutti i mesi, non è un guadagno.
    static func patrimonio(mesi: [Date], in context: ModelContext, oggi: Date = Date()) -> [PuntoPatrimonio] {
        let mesi = mesi.map(\.inizioMese).filter { $0 <= oggi.inizioMese }
        let liquidita = Contabilita.liquidita(aFine: mesi, in: context, oggi: oggi)
        let investimenti = Portafoglio.andamento(mesi: mesi, in: context, oggi: oggi)
        return zip(liquidita, investimenti).map { PuntoPatrimonio(mese: $1.mese, liquidita: $0, investimenti: $1.valore) }
    }
}
