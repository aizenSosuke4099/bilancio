import Foundation
import SwiftData

/// Misura il classificatore su un file di movimenti di prova (`-classificatore <cartella>`): non ferma la verifica, dice cosa sbaglia.
enum ProvaClassificatore {
    static func esegui(cartella: String) {
        let contenitore = try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(contenitore)
        DatiIniziali.inserisciSeVuoto(ctx)
        // i conti di chi ha questi movimenti: il nome di una banca o "ricarica" fanno un giroconto solo se quel conto è nell'app
        for (nome, tipo) in [("Revolut", TipoConto.corrente), ("Hype", .corrente), ("Satispay", .corrente), ("Prepagata Postepay", .corrente), ("Risparmio", .remunerato), ("Carta di credito", .carta)] {
            ctx.insert(Conto(nome: nome, tipo: tipo))
        }
        let schedario = Schedario(ctx)
        let righe = (try? String(contentsOfFile: cartella + "/prova-classificatore.tsv", encoding: .utf8))?.split(separator: "\n").dropFirst() ?? []
        var giuste = [0, 0, 0, 0], n = 0
        _ = Classificatore.suggerisci(DatiMovimento(descrizione: "BAR", importo: -1), con: schedario)   // carica l'archivio fuori dalla misura
        let inizio = Date()
        for r in righe {
            let c = r.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 7, let importo = Double(c[1].replacingOccurrences(of: ",", with: ".")) else { continue }
            n += 1
            let s = Classificatore.suggerisci(DatiMovimento(descrizione: c[0], importo: importo, controparte: c.count > 8 && !c[8].isEmpty ? c[8] : nil, mcc: c[2].isEmpty ? nil : c[2]), con: schedario)
            // scelta di progetto: il rimborso di un negozio conosciuto riduce la sua categoria, non è un'entrata
            let rimborso = importo > 0 && c[6] == "Rimborsi da negozi" && s.tipo == .spesa && s.categoria != nil
            let tipo = s.tipo.rawValue == c[4] || rimborso, conCategoria = s.tipo == .spesa || s.tipo == .entrata
            let categoria = tipo && (rimborso || !conCategoria || (s.categoria?.nome ?? "") == c[5]), sotto = categoria && (rimborso || !conCategoria || s.sottocategoria == c[6])
            let nome = c[3].isEmpty || Classificatore.chiave(s.titolo) == Classificatore.chiave(c[3])
            for (i, ok) in [tipo, categoria, sotto, nome].enumerated() where ok { giuste[i] += 1 }
            if !categoria || !sotto { print("✗ \(c[0]) [\(c[1])] atteso \(c[4])/\(c[5])/\(c[6]) · trovato \(s.tipo.rawValue)/\(s.categoria?.nome ?? "")/\(s.sottocategoria) «\(s.titolo)» \(s.fonte.rawValue)") }
            else if !nome { print("~ \(c[0]) nome atteso «\(c[3])» · trovato «\(s.titolo)»") }
        }
        print("\((Date().timeIntervalSince(inizio) / Double(max(n, 1)) * 1000).formatted(.number.precision(.fractionLength(2)))) ms a movimento")
        print("tipo \(giuste[0])/\(n) · categoria \(giuste[1])/\(n) · sottocategoria \(giuste[2])/\(n) · nome \(giuste[3])/\(n)")

        let gruppi = (try? String(contentsOfFile: cartella + "/prova-raggruppamento.tsv", encoding: .utf8))?.split(separator: "\n").dropFirst() ?? []
        var chiavi: [String: Set<String>] = [:]
        for r in gruppi {
            let c = r.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 3 else { continue }
            chiavi[c[0], default: []].insert(Classificatore.suggerisci(DatiMovimento(descrizione: c[1], importo: -10), con: schedario).chiave)
        }
        // "unire-…": stesso esercente scritto in modi diversi. "separare-…": esercenti diversi con nomi simili.
        let sbagliati = chiavi.filter { $0.key.hasPrefix("unire") ? $0.value.count > 1 : $0.value.count == 1 }
        for (g, k) in sbagliati.sorted(by: { $0.key < $1.key }) { print("≠ gruppo \(g): \(k.sorted())") }
        print("gruppi giusti \(chiavi.count - sbagliati.count)/\(chiavi.count)")
    }
}
