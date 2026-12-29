import Foundation

/// Calcoli puri dei consigli, senza database.
enum CalcoliConsigli {
    /// Articolo davanti a un numero ("il 33%", "l'8%", "l'11%"): si elide davanti a 1, 8, 11, 80–89 (non davanti a 18: "il diciotto").
    /// Se l'app non è in italiano restituisce il numero senza articolo.
    static func conArticolo(_ numero: String, normale: String = "il ", eliso: String = "l'") -> String {
        guard Bundle.main.preferredLocalizations.first == "it" else { return numero }
        let intero = Int(numero.prefix { $0.isNumber }) ?? 0
        let vocale = [1, 8, 11].contains(intero) || (80...89).contains(intero) || (800...899).contains(intero)
        return (vocale ? eliso : normale) + numero
    }

    #if DEBUG
    static func autoverifica() {
        func circa(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.005 } ?? false }
        // variazione %
        precondition("Aggiornato il 8 gen".eliso == "Aggiornato l'8 gen" && "Dal 11 dic al 8 gen: il 9 no, del 18 nemmeno.".eliso == "Dall'11 dic all'8 gen: il 9 no, del 18 nemmeno.")
        precondition("il 8% e il 8/01, 11 dic".eliso == "il 8% e il 8/01, 11 dic" && "since 8 Jan".eliso == "since 8 Jan")
        // articoli: solo con l'app in italiano, nelle altre lingue il numero resta senza
        if Bundle.main.preferredLocalizations.first == "it" {
            precondition(conArticolo("33%") == "il 33%")
            precondition(conArticolo("8%") == "l'8%")
            precondition(conArticolo("11%") == "l'11%")
            precondition(conArticolo("1,9%", normale: "del ", eliso: "dell'") == "dell'1,9%")
        } else {
            precondition(conArticolo("8%") == "8%")
        }
    }
    #endif
}

extension String {
    /// "Aggiornato il 8 gen" → "Aggiornato l'8 gen": davanti a 8 e 11 l'articolo si elide. Per le frasi in cui la data arriva già scritta; le
    /// altre lingue non hanno nulla da cambiare.
    var eliso: String {
        replacing(#/\b([Ii]l|[Dd]al|[Aa]l|[Dd]el) (?=(?:8|11) \p{L})/#) { m in
            m.1 == "il" ? "l'" : m.1 == "Il" ? "L'" : String(m.1) + "l'"
        }
    }
}
