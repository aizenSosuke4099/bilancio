import Foundation
import PDFKit

/// Una pagina di un documento: le parole col loro posto, e il testo riga per riga come lo vede l'occhio. Da un PDF è il suo testo; da una foto o da una
/// scansione lo riconosce il telefono, senza mandare niente a nessuno.
struct Foglio {
    let parole: [ParserEstratto.Parola]
    let testo: String

    /// Le pagine di una scansione si disegnano grandi: nei moduli le scritte sono alte un millimetro.
    private static let largaScansione = 2_480

    static func leggi(_ documento: PDFDocument) async -> [Foglio] {
        var fogli: [Foglio] = []
        for i in 0..<min(documento.pageCount, 60) {
            guard let pagina = documento.page(at: i) else { continue }
            if (pagina.string ?? "").filter(\.isLetter).count > 20 { fogli.append(Foglio(parole: ParserEstratto.parole(pagina), testo: ParserEstratto.righeVisive(pagina))) }
            else if i < 6, let foto = FotoScontrino.disegna([pagina], larghezza: largaScansione), let f = await leggi(foto: foto) { fogli.append(f) }
            await Task.yield()
        }
        return fogli
    }

    static func leggi(foto: Data) async -> Foglio? {
        guard let parole = try? await FotoScontrino.parole(foto), !parole.isEmpty else { return nil }
        return Foglio(parole: parole, testo: ParserEstratto.righeVisive(parole))
    }
}
