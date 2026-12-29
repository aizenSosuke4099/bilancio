import Foundation
import SwiftData

/// Categorie e conti creati al primo avvio (modificabili dopo), salvati nella lingua del telefono.
/// Le tabelle restano in italiano perché le usano anche le parole chiave del Classificatore;
/// le traduzioni stanno nel catalogo `DatiIniziali.xcstrings`.
enum DatiIniziali {

    /// Nome iniziale nella lingua del telefono ("Spesa alimentare" → "Groceries").
    static func localizzato(_ nome: String) -> String {
        Bundle.main.localizedString(forKey: nome, value: nome, table: "DatiIniziali")
    }

    /// Vero se `nome` è il nome iniziale `nomeIT`, in italiano o nella lingua del telefono.
    static func corrisponde(_ nome: String?, a nomeIT: String) -> Bool {
        nome == nomeIT || nome == localizzato(nomeIT)
    }

    /// Vero se è la categoria iniziale `nomeIT`, anche rinominata, o quella che ne ha preso il posto quando è stata eliminata
    /// (`Categorie.elimina`: la chiave diventa "Altro|Salute").
    static func è(_ categoria: Categoria?, _ nomeIT: String) -> Bool {
        guard let chiave = categoria?.chiave else { return false }
        return chiave == nomeIT || (chiave.isEmpty ? corrisponde(categoria?.nome, a: nomeIT) : chiave.contains("|") && chiave.split(separator: "|").contains { $0 == nomeIT })
    }

    private static func nuovaCategoria(_ nome: String, _ icona: String, _ colore: String, _ tipo: TipoMovimento, detraibile: Bool = false, ordine: Int) -> Categoria {
        let c = Categoria(nome: localizzato(nome), icona: icona, coloreHex: colore, tipo: tipo, detraibile: detraibile, ordine: ordine)
        c.chiave = nome
        return c
    }

    static let categorieSpesa: [(String, String, String, Bool)] = [
        // nome, SF Symbol, colore, detraibile
        ("Spesa alimentare", "cart", "#F59E0B", false),
        ("Casa e bollette", "house", "#2563EB", false),
        ("Trasporti", "car", "#10B981", false),
        ("Ristoranti e bar", "fork.knife", "#EF4444", false),
        ("Abbonamenti", "repeat", "#A855F7", false),
        ("Salute", "cross.case", "#EC4899", true),
        ("Cura personale", "sparkles", "#F472B6", false),
        ("Casa e pulizia", "bubbles.and.sparkles", "#22C55E", false),
        ("Abbigliamento", "tshirt", "#14B8A6", false),
        ("Svago e cultura", "theatermasks", "#8B5CF6", false),
        ("Viaggi", "airplane", "#0EA5E9", false),
        ("Tecnologia", "desktopcomputer", "#64748B", false),
        ("Regali", "gift", "#F43F5E", false),
        ("Istruzione", "book", "#6366F1", true),
        ("Tasse e imposte", "building.columns", "#78716C", false),
        ("Commissioni bancarie", "creditcard", "#A16207", false),
        ("Acquisti vari", "bag", "#D946EF", false),
        ("Animali domestici", "pawprint", "#0891B2", true),
        ("Altro", "ellipsis.circle", "#9CA3AF", false),
    ]

    static let categorieEntrata: [(String, String, String)] = [
        ("Stipendio", "banknote", "#16A34A"),
        ("Rimborsi", "arrow.uturn.backward.circle", "#65A30D"),
        ("Interessi e dividendi", "percent", "#0D9488"),
        ("Altre entrate", "plus.circle", "#84CC16"),
    ]

    /// Conti iniziali: solo Contanti. Gli altri nascono collegando una banca o da Altro › Conti.
    static let conti: [(String, TipoConto, String, String)] = [
        ("Contanti", .contanti, "", "#16A34A"),
    ]

    /// I contanti contano da quando nasce il conto: i prelievi dei mesi prima, che arrivano con lo storico della banca, sono già stati spesi.
    private static var ieri: Date { calendario.startOfDay(for: Date()).addingTimeInterval(-1) }

    static func inserisciSeVuoto(_ context: ModelContext) {
        guard let tutte = try? context.fetch(FetchDescriptor<Categoria>()) else { return }   // se non si leggono non sono zero
        guard tutte.isEmpty else { return aggiorna(tutte, in: context) }
        for (i, c) in categorieSpesa.enumerated() {
            context.insert(nuovaCategoria(c.0, c.1, c.2, .spesa, detraibile: c.3, ordine: i))
        }
        for (i, c) in categorieEntrata.enumerated() {
            context.insert(nuovaCategoria(c.0, c.1, c.2, .entrata, ordine: 100 + i))
        }
        for (i, c) in conti.enumerated() {
            let conto = Conto(nome: localizzato(c.0), tipo: c.1, istituto: c.2, coloreHex: c.3, ordine: i)
            conto.saldoInizialeData = ieri
            context.insert(conto)
        }
        try? context.save()
    }

    /// Chi ha l'app dalla prima versione non ha le categorie nate dopo, e le sue sono senza chiave: la si scrive, così succede una volta sola e una
    /// categoria eliminata non torna.
    private static func aggiorna(_ tutte: [Categoria], in context: ModelContext) {
        guard tutte.allSatisfy(\.chiave.isEmpty) else { return }
        for c in tutte { c.chiave = (categorieSpesa.map(\.0) + categorieEntrata.map(\.0)).first { corrisponde(c.nome, a: $0) } ?? "" }
        guard tutte.contains(where: { !$0.chiave.isEmpty }) else { return }
        for (i, c) in categorieSpesa.enumerated() where ["Acquisti vari", "Animali domestici"].contains(c.0) && !tutte.contains(where: { $0.chiave == c.0 }) {
            context.insert(nuovaCategoria(c.0, c.1, c.2, .spesa, detraibile: c.3, ordine: i))
        }
        tutte.first { $0.chiave == "Altro" }?.ordine = categorieSpesa.count - 1   // resta l'ultima
        try? context.save()
    }

    /// Il conto Contanti (esiste sempre).
    static func contoContanti(in context: ModelContext) -> Conto {
        let tipo = TipoConto.contanti.rawValue
        if let c = try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { $0.tipoRaw == tipo }, sortBy: [SortDescriptor(\.ordine)])).first {
            return c
        }
        let c = Conto(nome: localizzato("Contanti"), tipo: .contanti, coloreHex: "#16A34A", ordine: 99)
        c.saldoInizialeData = ieri
        context.insert(c)
        return c
    }
}
