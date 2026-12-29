import Foundation
import PDFKit
import SwiftData

/// Che cosa l'app capisce di un documento vero: `strumenti/verifica.sh -documenti <file>…`. Ciò che stampa è privato: mai nel progetto.
enum ProvaDocumenti {
    static func esegui(_ file: [String]) {
        for f in file where f != "-testo" {
            guard let pdf = PDFDocument(url: URL(fileURLWithPath: f)) else { print("\(f): non si apre"); continue }
            let testo = (0..<pdf.pageCount).compactMap { pdf.page(at: $0).map(ParserEstratto.righeVisive) }.joined(separator: "\n")
            print("\n\(f.split(separator: "/").last ?? "")")
            if file.contains("-testo") { print(testo) }
            if let r = ResocontoPensione.leggi(testo) { print("  \(r)") } else { print("  non lo riconosco (\(testo.count) caratteri)") }
        }
    }
}
