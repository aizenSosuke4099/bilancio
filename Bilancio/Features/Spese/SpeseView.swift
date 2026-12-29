import SwiftUI
import SwiftData

/// Scheda "Spese": un mese o un anno. Il periodo scelto resta quando si passa dall'uno all'altro.
struct SpeseView: View {
    /// Per le prove si può aprire sull'anno con l'argomento `-anno YES`.
    @State private var anno = UserDefaults.standard.bool(forKey: "anno")
    @State private var mese = Date().inizioMese
    /// nil = gli ultimi 12 mesi: a gennaio l'anno solare è vuoto.
    @State private var annoScelto: Int?
    @State private var oggi = Date()
    @State private var primo = Date()
    @State private var nuovo = false
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var fase

    private var periodo: AmbitoSpese { annoScelto.map { .anno($0) } ?? .ultimi12(oggi: oggi) }

    var body: some View {
        NavigationStack {
            Group {
                if anno {
                    AnnoView(ambito: periodo, oggi: oggi) { m in
                        mese = m
                        anno = false
                    }
                } else { MeseView(mese: mese, oggi: oggi) }
            }
            .safeAreaBar(edge: .top) { selettore }
            .navigationTitle("Spese")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Periodo", selection: $anno) {
                        Text("Mese").tag(false)
                        Text("Anno").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Nuovo movimento", systemImage: "plus") { nuovo = true } }
            }
            .destinazioni()
        }
        .sheet(isPresented: $nuovo) { NavigationStack { MovimentoEditorView() } }
        .ricalcola(quando: 0) {
            var d = FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])
            d.fetchLimit = 1
            primo = (try? context.fetch(d))?.first?.data ?? oggi
        }
        // il 1° gennaio si riapre su gennaio e sull'anno nuovo, se si stava guardando il periodo corrente
        .onChange(of: fase) { _, nuova in
            guard nuova == .active else { return }
            let ora = Date()
            if mese == oggi.inizioMese { mese = ora.inizioMese }
            if annoScelto == oggi.anno { annoScelto = ora.anno }
            oggi = ora
        }
    }

    // MARK: Selettore

    /// ‹ Dicembre 2026 ›: le frecce scorrono, il nome apre l'elenco.
    private var selettore: some View {
        HStack {
            freccia("chevron.left", "Periodo precedente", attiva: anno ? (annoScelto ?? oggi.anno + 1) > primo.anno : mese > primo.inizioMese) {
                if anno { annoScelto = (annoScelto ?? oggi.anno + 1) - 1 } else { mese = mese.aggiungendo(mesi: -1) }
            }
            Spacer(minLength: 4)
            Menu {
                if anno {
                    Picker("Anno", selection: $annoScelto) {
                        Text("Ultimi 12 mesi").tag(Int?.none)
                        ForEach(Array((min(primo.anno, oggi.anno)...oggi.anno).reversed()), id: \.self) { Text(String($0)).tag(Optional($0)) }
                    }
                } else {
                    Picker("Mese", selection: $mese) { ForEach(mesiRecenti, id: \.self) { Text($0.nomeMese + " " + String($0.anno)).tag($0) } }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(anno ? (annoScelto.map(String.init) ?? String(localized: "Ultimi 12 mesi")) : mese.nomeMese + " " + String(mese.anno)).font(.title3.bold())
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Tinta.secondario)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            freccia("chevron.right", "Periodo successivo", attiva: anno ? annoScelto != nil : mese < oggi.inizioMese) {
                if anno { annoScelto = annoScelto == oggi.anno ? nil : annoScelto.map { $0 + 1 } } else { mese = mese.aggiungendo(mesi: 1) }
            }
        }
        .padding(.horizontal, 8)
    }

    private func freccia(_ icona: String, _ nome: LocalizedStringKey, attiva: Bool, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) { Image(systemName: icona).font(.body.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .disabled(!attiva)
            .accessibilityLabel(nome)
    }

    private var mesiRecenti: [Date] {
        var mesi = [oggi.inizioMese]
        while mesi.count < 24, let u = mesi.last, u > primo.inizioMese { mesi.append(u.aggiungendo(mesi: -1)) }
        if !mesi.contains(mese) { mesi.append(mese) }
        return mesi
    }
}

// MARK: - Parti comuni alle pagine di spesa

/// Una frase con la sua icona di stato: il colore non è mai da solo.
struct RigaFatto: View {
    let icona: String
    let colore: Color
    let testo: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icona).foregroundStyle(colore).frame(width: 20).accessibilityHidden(true)
            Text(testo).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }
}

/// Quanto è cambiato rispetto al periodo prima: a parole e con una freccia, mai solo col colore. Se è uguale non dice nulla.
struct RigaConfronto: View {
    let confronto: Confronto
    let precedente: AmbitoSpese
    /// Mese in corso: si confrontano solo i primi giorni.
    var giorni: Int? = nil

    var body: some View {
        if abs(confronto.differenza) >= 1 {
            let più = confronto.differenza > 0
            VStack(alignment: .leading, spacing: 2) {
                RigaFatto(icona: più ? "arrow.up.right" : "arrow.down.right", colore: più ? Tinta.spese : Tinta.entrate, testo: testo(più))
                if !confronto.esclusi.isEmpty {
                    Text("Il confronto non conta \(confronto.esclusi.formatted(.list(type: .and))).").font(.caption).foregroundStyle(Tinta.secondario).padding(.leading, 28)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func testo(_ più: Bool) -> String {
        let importo = abs(confronto.differenza).euroTondo
        if precedente.mesi == 1 {
            let mese = precedente.da.meseInFrase
            let base = più ? String(localized: "\(importo) in più di \(mese)") : String(localized: "\(importo) in meno di \(mese)")
            guard let giorni, giorni < CalcoliDashboard.giorniNelMese(precedente.da) else { return base }   // contro il mese intero
            return base + (giorni == 1 ? String(localized: ", stesso giorno") : String(localized: ", primi \(giorni) giorni"))
        }
        if precedente.da.mese == 1 {
            let anno = String(precedente.da.anno)
            return più ? String(localized: "\(importo) in più del \(anno)") : String(localized: "\(importo) in meno del \(anno)")
        }
        return più ? String(localized: "\(importo) in più dei 12 mesi prima") : String(localized: "\(importo) in meno dei 12 mesi prima")
    }
}

/// Conti di cui mancano dati, ognuno con il posto dove rimediare.
struct AvvisoDatiMancanti: View {
    let mancanti: [DatiMancanti]

    var body: some View {
        ForEach(mancanti) { m in
            NavigationLink(value: m.destinazione) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Tinta.avviso).accessibilityHidden(true)
                    Text(m.testo).font(.footnote).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Freccia()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Movimenti già pronti, con il collegamento all'elenco completo.
struct SchedaMovimenti: View {
    let voci: [VoceMovimento]
    let quanti: Int
    let tutti: FiltroMovimenti
    /// Nella pagina di un esercente il nome è sempre lo stesso: le righe si riconoscono dal giorno.
    var stessoEsercente = false

    var body: some View {
        Scheda(titolo: "Movimenti", destinazione: .movimenti(tutti)) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(voci) { v in
                    if v.id != voci.first?.id { Divider().padding(.leading, 40) }
                    NavigationLink(value: Destinazione.movimento(v.id)) { RigaMovimento(v, giornoComeTitolo: stessoEsercente).padding(.vertical, 7).frame(minHeight: 44) }.buttonStyle(.plain)
                }
                if quanti > voci.count {
                    NavigationLink(value: Destinazione.movimenti(tutti)) {
                        Text("Mostra tutti (\(quanti))").font(.subheadline.weight(.medium)).foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, -5)
        }
    }

    /// Le righe da mostrare, lette dal database una volta.
    static func voci(_ movimenti: [(id: PersistentIdentifier, importo: Double)], in context: ModelContext, quante: Int = 5) -> [VoceMovimento] {
        movimenti.prefix(quante).compactMap { m in (context.model(for: m.id) as? Movimento).map { VoceMovimento($0, quota: m.importo) } }
    }
}
