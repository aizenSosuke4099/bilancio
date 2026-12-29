import SwiftUI
import UniformTypeIdentifiers

/// Il file delle spese mediche che si scarica dal Sistema Tessera Sanitaria, una volta l'anno.
struct FileTSView: View {
    let stato: StatoFisco
    @Environment(\.openURL) private var openURL
    @State private var scegliFile = false
    @State private var errore: String?

    var body: some View {
        let p = stato.prospetto
        List {
            if p.dati.tsImportatoIl == nil { istruzioni(p) } else { esito(p) }
        }
        .navigationTitle("File delle spese mediche")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $scegliFile, allowedContentTypes: [.spreadsheet, .commaSeparatedText, .tabSeparatedText, .plainText]) { r in if case .success(let url) = r { importa(url) } }
        .alert("Non l'ho importato", isPresented: Binding(get: { errore != nil }, set: { if !$0 { errore = nil } })) { Button("OK") {} } message: { Text(errore ?? "") }
        .onAppear { stato.aggiorna() }
    }

    @ViewBuilder private func istruzioni(_ p: Prospetto) -> some View {
        Section {
            passo(1, "Apri il sito del Sistema Tessera Sanitaria ed entra con SPID, CIE o la tessera sanitaria.") {
                Button("Apri il sito") { if let url = p.regole.fonti["sistemaTS"]?.url { openURL(url) } }.buttonStyle(.bordered)
            }
            passo(2, "Scegli «Consultazione spese sanitarie» e l'anno di pagamento \(String(stato.anno)).") {}
            passo(3, "Tocca «Scarica tutte le spese»: si salva un file Excel.") {}
            passo(4, "Torna qui e scegli quel file.") { Button("Scegli il file") { scegliFile = true }.buttonStyle(.borderedProminent) }
        } header: { Text("Come si fa") } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let dal = Fisco.giorno(.fileTS, anno: stato.anno), dal > Date() { Text("Le spese del \(String(stato.anno)) sono complete dal \(dal.formatted(Date.stile.day().month(.wide).year())): prima ne mancherebbero.").foregroundStyle(Tinta.secondario) }
                Text("Io non entro al posto tuo e non ti chiedo mai SPID o password. Il file resta sul telefono.").foregroundStyle(Tinta.secondario)
            }
        }
        Section {
            Text("Medici, farmacie e veterinari comunicano già le tue spese. Con questo file so quali erano farmaci e quali integratori senza chiedertelo, trovo le visite che nella precompilata mancano, e in caso di controllo può sostituire gli scontrini.")
                .font(.subheadline).foregroundStyle(Tinta.secondario)
        } header: { Text("A cosa serve") }
    }

    private func passo(_ n: Int, _ testo: LocalizedStringKey, @ViewBuilder _ azione: () -> some View) -> some View {
        Label { VStack(alignment: .leading, spacing: 8) { Text(testo); azione() } } icon: { Image(systemName: "\(n).circle").foregroundStyle(.tint) }
    }

    @ViewBuilder private func esito(_ p: Prospetto) -> some View {
        let documenti = p.dati.ts, abbinati = Set(p.gruppi.flatMap(\.spese).filter { $0.movimento != nil }.compactMap { $0.documento?.id }).count
        let soli = p.gruppi.flatMap(\.spese).filter { $0.movimento == nil && $0.documento != nil }.count
        Section {
            LabeledContent("Documenti", value: "\(documenti.count)")
            LabeledContent("Totale", value: documenti.reduce(0) { $0 + $1.totale }.double.euro)
            LabeledContent("Ritrovati nei tuoi pagamenti", value: "\(abbinati)")
            if soli > 0 { LabeledContent("Aggiunti senza un pagamento", value: "\(soli)") }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !p.fileCompleto, let dal = Fisco.giorno(.fileTS, anno: stato.anno) { Text("Importato il \(p.dati.tsImportatoIl?.breve ?? ""). È completo solo dal \(dal.breve): dopo quel giorno scaricalo di nuovo.").foregroundStyle(Tinta.secondario) }
                else { Text("Importato il \(p.dati.tsImportatoIl?.breve ?? "").").foregroundStyle(Tinta.secondario) }
                if p.movimentiDal == nil { Text("Non ho i tuoi pagamenti di quell'anno, quindi le spese entrano solo dal file.").foregroundStyle(Tinta.secondario) }
            }
        }
        Section {
            if p.gruppo("sanitarie") != nil {
                NavigationLink { VistaInterna(stato: stato, pagina: .gruppo("sanitarie")) } label: { Text(p.differenze.isEmpty ? "Spese mediche" : p.differenze.count == 1 ? "Spese mediche: una differenza da guardare" : "Spese mediche: \(p.differenze.count) differenze da guardare") }
            }
            if p.gruppo("veterinarie") != nil { NavigationLink { VistaInterna(stato: stato, pagina: .gruppo("veterinarie")) } label: { Text("Veterinario") } }
        }
        Section {
            Button("Importa un file più recente") { scegliFile = true }
            Button("Togli il file", role: .destructive) { withAnimation { stato.cambia { $0.ts = []; $0.tsImportatoIl = nil } } }
        } footer: { Text("Togliendo il file, le spese già segnate nei tuoi pagamenti restano.").foregroundStyle(Tinta.secondario) }
    }

    private func importa(_ url: URL) {
        let accesso = url.startAccessingSecurityScopedResource()
        defer { if accesso { url.stopAccessingSecurityScopedResource() } }
        do {
            let anni = Fisco.importa(try FileTS.leggi(try FoglioDiCalcolo.dati(di: url)), in: stato.context)
            // il file di un altro anno va nel suo anno: si mostra quello
            if anni[stato.anno] == nil, let anno = anni.max(by: { $0.value < $1.value })?.key { stato.anno = anno }
            withAnimation { stato.aggiorna() }
        } catch { errore = error.localizedDescription }
    }
}
