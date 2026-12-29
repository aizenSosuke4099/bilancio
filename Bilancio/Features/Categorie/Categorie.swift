import Foundation
import SwiftData

/// Ciò che si può fare a una categoria senza che la classificazione automatica se ne accorga.
enum Categorie {

    /// Elimina `c` spostando tutto in `d`, che ne eredita anche la chiave: i prossimi movimenti riconosciuti come "Salute" finiscono lì
    /// invece di restare senza categoria.
    static func elimina(_ c: Categoria, spostandoIn d: Categoria, in context: ModelContext) {
        for m in Array(c.movimenti) { m.categoria = d }
        for r in Array(c.righe) { r.categoria = d }
        for p in Array(c.prodotti) { p.categoria = d }
        for r in Array(c.ricorrenze) { r.categoria = d }
        for r in Array(c.regole) { r.categoria = d }
        // una categoria creata dall'utente non ha una chiave sua: prende questa e basta
        d.chiave = [d.chiave, c.chiave].filter { !$0.isEmpty }.joined(separator: "|")
        context.delete(c)
        try? context.save()
        // le due spese abituali ora sono una sola
        UserDefaults.standard.removeObject(forKey: "budget.mese")
        Budget.aggiorna(in: context)
    }

    /// Spesa media al mese di ogni sottocategoria negli ultimi mesi conclusi, dalla più alta. "" = senza dettaglio.
    static func perSottocategoria(_ c: Categoria, in context: ModelContext, oggi: Date = Date()) -> [(nome: String, alMese: Double)] {
        let mesi = Previsione.mesiConclusi(in: context, oggi: oggi), id = c.persistentModelID
        let quote = Contabilita.quote(mesi.flatMap(\.lista)).filter { $0.categoria?.persistentModelID == id }
        return Dictionary(grouping: quote, by: \.sottocategoria).map { (nome: $0.key, alMese: $0.value.reduce(0) { $0 + $1.importo } / Double(max(mesi.count, 1))) }
            .filter { $0.alMese >= 0.5 }.sorted { $0.alMese > $1.alMese }
    }

    #if DEBUG
    static func autoverifica() {
        let budgetPrima = UserDefaults.standard.string(forKey: "budget.mese")
        defer { UserDefaults.standard.set(budgetPrima, forKey: "budget.mese") }
        let b = BancoProva(), g = BancoProva.g
        func categoria(_ nome: String) -> Categoria { Classificatore.categoria(nome: nome, in: b.ctx)! }
        let farmacia = b.paga("Farmacia", -12, [g(2026, 10, 3), g(2026, 11, 3), g(2026, 12, 3)], "Salute", "Farmacia")
        b.paga("Dentista", -90, [g(2026, 12, 5)], "Salute", "Dentista")
        precondition(perSottocategoria(categoria("Salute"), in: b.ctx, oggi: g(2027, 1, 5)).map(\.nome) == ["Dentista", "Farmacia"])
        // rinominata: la si riconosce lo stesso
        categoria("Spesa alimentare").nome = "Supermercato"
        precondition(Schedario(b.ctx).categoria("Spesa alimentare")?.nome == "Supermercato" && categoria("Spesa alimentare").nome == "Supermercato")
        // eliminata: chi la riconosce trova quella che ne ha preso il posto, anche due volte di fila
        let altro = categoria("Altro")
        elimina(categoria("Salute"), spostandoIn: altro, in: b.ctx)
        elimina(categoria("Cura personale"), spostandoIn: altro, in: b.ctx)
        for nome in ["Altro", "Salute", "Cura personale"] {
            precondition(Schedario(b.ctx).categoria(nome) === altro && categoria(nome) === altro && DatiIniziali.è(altro, nome), "categoria eliminata: \(nome)")
        }
        precondition(farmacia.allSatisfy { $0.categoria === altro } && Tassonomia.voci(per: altro).contains("Farmacia") && !DatiIniziali.è(altro, "Regali"))
        // spostata in una categoria dell'utente
        let mia = Categoria(nome: "Mia", icona: "tag", coloreHex: "#2563EB")
        b.ctx.insert(mia)
        elimina(categoria("Regali"), spostandoIn: mia, in: b.ctx)
        precondition(categoria("Regali") === mia && mia.nome == "Mia")
        print("Categorie.autoverifica OK")
    }
    #endif
}
