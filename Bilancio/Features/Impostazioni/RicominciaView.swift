import SwiftUI
import SwiftData

/// Toglie tutto da questo iPhone, dopo averne fatto una copia. Serve a chi ha provato l'app e ora comincia sul serio.
struct RicominciaView: View {
    @Environment(\.modelContext) private var context
    @Query private var movimenti: [Movimento]
    @Query private var scontrini: [Scontrino]
    @Query private var connessioni: [ConnessioneBanca]
    private let copia = CopiaAutomatica.unica
    @State private var tieniChiave = true
    @State private var capito = false
    @State private var conferma = false
    @State private var lavoro = false
    @State private var pronto = false
    @State private var errore: String?

    var body: some View {
        List {
            Section("Sparisce da questo iPhone") {
                LabeledContent("Movimenti", value: movimenti.count.formatted())
                LabeledContent("Scontrini e foto", value: scontrini.count.formatted())
                LabeledContent("Banche collegate", value: connessioni.count.formatted())
                Text("Anche conti, investimenti, obiettivi, 730, correzioni imparate e copie sul telefono.").font(.footnote)
            }
            Section {
                Label(copia.attiva ? "La copia cifrata: ne faccio una adesso" : "Una copia sul telefono, fatta adesso", systemImage: copia.attiva ? "lock.icloud" : "externaldrive")
                Toggle("La chiave di Enable Banking", isOn: $tieniChiave)
            } header: { Text("Resta") } footer: {
                Text("Con la chiave ricolleghi le banche in un minuto. Senza, dovrai rimetterla dal gestore di password.").foregroundStyle(Tinta.secondario)
            }
            Section {
                Toggle("Ho capito: i dati spariscono da qui", isOn: $capito)
                Button("Ricomincia da zero…", role: .destructive) { conferma = true }.disabled(!capito)
                if let errore { Label { Text(errore) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tinta.avviso) } }
            }
        }
        .overlay { if lavoro { ProgressView("Faccio prima una copia…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .disabled(lavoro)
        .navigationTitle("Ricomincia da zero")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Cancellare tutti i dati?", isPresented: $conferma, titleVisibility: .visible) {
            Button("Cancella tutto", role: .destructive) { Task { await ricomincia() } }
        } message: { Text("Prima faccio una copia. Poi si torna indietro solo da lì.") }
        .fullScreenCover(isPresented: $pronto) { ChiudiBilancioView(titolo: "Fatto", testo: "Chiudi Bilancio e riaprilo: parte vuoto.") }
    }

    private func ricomincia() async {
        guard await Autenticazione.chiedi(String(localized: "Cancella tutti i dati di Bilancio")) else { return }
        lavoro = true
        defer { lavoro = false }
        do {
            try await Azzeramento.prepara(da: context.container, tieniChiaveBanca: tieniChiave)
            pronto = true
        } catch {
            errore = String(localized: "Non ho cancellato nulla: la copia non è riuscita. \(error.localizedDescription)")
        }
    }
}
