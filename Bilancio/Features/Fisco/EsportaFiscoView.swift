import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// Il riepilogo da salvare o mandare a chi compila il 730. Si crea solo quando lo si condivide.
struct EsportaFiscoView: View {
    let stato: StatoFisco
    @State private var anteprima: UIImage?
    /// Esce dall'app in chiaro, come l'esportazione dei movimenti: lo chiede il proprietario.
    @State private var sbloccato = false

    /// Il file si crea quando il telefono lo chiede, cioè dopo che l'utente ha scelto dove mandarlo.
    private struct FilePDF: Transferable {
        let nome: String
        let crea: @MainActor @Sendable () -> Data
        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .pdf) { await $0.crea() }.suggestedFileName { $0.nome + ".pdf" }
        }
    }
    private struct FileCSV: Transferable {
        let nome: String
        let crea: @MainActor @Sendable () -> Data
        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .commaSeparatedText) { await $0.crea() }.suggestedFileName { $0.nome + ".csv" }
        }
    }

    var body: some View {
        let p = stato.prospetto, nome = Promemoria730.nome(p)
        List {
            Section {
                let testo = VStack(alignment: .leading, spacing: 6) {
                    Text(nome).font(.headline)
                    Text("I righi da copiare, l'elenco delle spese con i documenti, le regole usate.").font(.subheadline).foregroundStyle(Tinta.secondario)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) { foglio; testo.frame(idealWidth: 180, maxWidth: .infinity, alignment: .leading) }
                    VStack(alignment: .leading, spacing: 12) { foglio; testo }
                }
                if sbloccato {
                    ShareLink(item: FilePDF(nome: nome) { Promemoria730.pdf(p) }, preview: SharePreview(nome)) { Label("Salva o condividi il PDF", systemImage: "square.and.arrow.up") }
                    ShareLink(item: FileCSV(nome: nome) { Promemoria730.csv(p) }, preview: SharePreview(nome)) { Label("Salva o condividi la tabella (CSV)", systemImage: "tablecells") }
                } else {
                    Button("Sblocca per salvarlo o condividerlo", systemImage: "lock") { Task { sbloccato = await Autenticazione.chiedi(String(localized: "Condividi il riepilogo del 730")) } }
                }
            } footer: {
                Label("Contiene dati sulla tua salute e sul tuo reddito. Dallo solo a chi ti aiuta con il 730.", systemImage: "hand.raised").font(.footnote).foregroundStyle(Tinta.secondario)
            }
        }
        .navigationTitle("Riepilogo")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: stato.anno) { anteprima = PDFDocument(data: Promemoria730.pdf(p))?.page(at: 0)?.thumbnail(of: CGSize(width: 330, height: 467), for: .mediaBox) }
    }

    @ViewBuilder private var foglio: some View {
        if let anteprima { Image(uiImage: anteprima).resizable().scaledToFit().frame(width: 110).border(.quaternary).shadow(color: .black.opacity(0.12), radius: 4, y: 2).accessibilityHidden(true) }
    }
}
