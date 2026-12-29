import SwiftUI

/// Il numero che conta in una pagina e la frase che lo spiega, in testa a un elenco. La frase continua il numero: "566 €", "in un anno…".
struct Testata: View {
    let numero: String
    let testo: String

    var body: some View {
        TestaElenco {
            VStack(alignment: .leading, spacing: 0) {
                Cifra(numero)
                Text(testo).font(.subheadline).foregroundStyle(Tinta.secondario).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
