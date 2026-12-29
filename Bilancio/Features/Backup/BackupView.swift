import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Copie dei dati: sul telefono e, per Excel, l'elenco dei movimenti.
struct BackupView: View {
    @Environment(\.modelContext) private var context
    @State private var csv: DocumentoCSV?
    @State private var esporta = false
    @State private var messaggio: String?

    var body: some View {
        List {
            if let e = Backup.errore {
                Section { Label("L'ultima copia sul telefono non è riuscita: \(e)", systemImage: "exclamationmark.triangle.fill") }
            }
            ElencoCopieLocali()
            Section {
                Button("Esporta i movimenti per Excel…", systemImage: "tablecells") { Task { await esportaCSV() } }
            } footer: {
                Text("Un file CSV che chiunque può leggere: non è cifrato.").foregroundStyle(Tinta.secondario)
            }
        }
        .navigationTitle("Copie sul telefono")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $esporta, document: csv, contentType: .commaSeparatedText, defaultFilename: "Movimenti-\(Date().breve.replacingOccurrences(of: "/", with: "-")).csv") { esito in
            if case .failure(let e) = esito { messaggio = e.localizedDescription }
        }
        .alert(messaggio ?? "", isPresented: Binding(get: { messaggio != nil }, set: { if !$0 { messaggio = nil } })) { Button("OK") {} }
    }

    /// Tutti i movimenti in chiaro, fuori dall'app, in due tocchi: non deve bastare trovarla aperta.
    private func esportaCSV() async {
        guard await Autenticazione.chiedi(String(localized: "Esporta tutti i movimenti")) else { return }
        do {
            csv = DocumentoCSV(dati: Data(try Backup.csvMovimenti(in: context).utf8))
            esporta = true
        } catch {
            messaggio = String(localized: "Non riesco a leggere i movimenti: \(error.localizedDescription)")
        }
    }
}
