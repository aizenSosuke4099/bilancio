import Foundation
import PDFKit
import SwiftData

/// Che cosa l'app capisce di un documento vero: `strumenti/verifica.sh -documenti <file>…`. Ciò che stampa è privato: mai nel progetto.
enum ProvaDocumenti {
    static func esegui(_ file: [String]) async {
        for f in file where !f.hasPrefix("-") {
            let url = URL(fileURLWithPath: f), fogli: [Foglio]
            // riconoscere una foto è lento: le parole salvate con -salva si rileggono in un attimo
            if url.pathExtension == "parole" {
                let righe = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }.filter { $0.count == 6 }
                fogli = Dictionary(grouping: righe) { Int($0[0])! }.sorted { $0.key < $1.key }.map { _, r in
                    let parole = r.map { ParserEstratto.Parola(r: CGRect(x: Double($0[1])!, y: Double($0[2])!, width: Double($0[3])!, height: Double($0[4])!), testo: $0[5]) }
                    return Foglio(parole: parole, testo: ParserEstratto.righeVisive(parole))
                }
            } else if let pdf = PDFDocument(url: url) { fogli = await Foglio.leggi(pdf) } else if let dati = try? Data(contentsOf: url), let foto = await FotoScontrino.ridotta(dati, larghezza: 2_480) { fogli = await [Foglio.leggi(foto: foto)].compactMap { $0 } } else { print("\(f): non si apre"); continue }
            let testo = fogli.map(\.testo).joined(separator: "\n")
            print("\n\(url.lastPathComponent)")
            if file.contains("-testo") { print(testo) }
            // è roba privata: fuori dal progetto, e solo per chi lo lancia
            if let cartella = file.first(where: { $0.hasPrefix("-salva=") }).map({ URL(fileURLWithPath: String($0.dropFirst(7))).standardizedFileURL }), !cartella.path.hasPrefix(FileManager.default.currentDirectoryPath) {
                let righe = fogli.enumerated().flatMap { i, g in g.parole.map { "\(i)\t\($0.r.minX)\t\($0.r.minY)\t\($0.r.width)\t\($0.r.height)\t\($0.testo)" } }
                FileManager.default.createFile(atPath: cartella.appending(path: url.pathComponents.suffix(3).joined(separator: "_").replacing(" ", with: "") + ".parole").path, contents: Data(righe.joined(separator: "\n").utf8), attributes: [.posixPermissions: 0o600])
            }
            if file.contains("-parole") { for (i, g) in fogli.enumerated() { for p in g.parole { print(i, Int(p.r.minX), Int(p.r.maxX), Int(p.r.midY), Int(p.r.height), p.testo, separator: "\t") } } }
            let cedolini = Cedolino.leggi(fogli.map(\.parole))
            for c in cedolini {
                print("  \(c.nome) \(c.datore): netto \(c.netto) lordo \(c.competenze) contributi \(c.contributi) imposte \(c.imposte) altre \(c.trattenute) quadra \(c.quadra) giorni \(c.giorni) ferie \(c.ferie ?? -999) permessi \(c.permessi ?? -999)")
                print("    fondo «\(c.fondo)» \(c.fondoLavoratore) \(c.fondoAzienda) \(c.fondoTFR); anno \(c.imponibileAnno) \(c.lordaAnno) \(c.detrazioniAnno) \(c.pagataAnno)")
                print("    " + c.voci.map { "\($0.nome) \($0.importo)" }.joined(separator: "; "))
            }
            if !cedolini.isEmpty { continue }
            if let r = ResocontoPensione.leggi(testo) { print("  \(r)") } else { print("  non lo riconosco (\(testo.count) caratteri)") }
        }
    }
}
