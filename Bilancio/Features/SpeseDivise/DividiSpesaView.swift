import SwiftUI
import SwiftData

/// Divide una spesa con altri: quanto è mio e quanto mi devono ridare. Sta in un `NavigationStack`, aperta con un tocco o in un foglio.
struct DividiSpesaView: View {
    let movimento: Movimento
    /// Se la pagina è l'ultimo passo di un foglio, lo chiude tutto.
    var alTermine: (() -> Void)?

    private enum Modo { case parti, mia, tutta }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var carattere
    @State private var modo: Modo
    @State private var siamo: Int
    @State private var parteMia: String
    @State private var persone: String

    init(movimento: Movimento, alTermine: (() -> Void)? = nil) {
        self.movimento = movimento
        self.alTermine = alTermine
        let altri = movimento.quotaAltri ?? 0, mia = -movimento.importo - altri
        let uguali = altri > 0 ? Rimborsi.aTesta(movimento).map { abs($0 - mia) < 0.02 } ?? false : true
        _modo = State(initialValue: Rimborsi.èAnticipata(movimento) ? .tutta : uguali ? .parti : .mia)
        _siamo = State(initialValue: altri > 0 && uguali ? Int((altri / mia).rounded()) + 1 : 2)
        _parteMia = State(initialValue: altri > 0 ? mia.formatted(.number.precision(.fractionLength(2)).grouping(.never)) : "")
        _persone = State(initialValue: Rimborsi.persone(movimento).joined(separator: ", "))
    }

    private var totale: Double { -movimento.importo }
    private var nomi: [String] { Rimborsi.nomi(persone) }
    /// Con i nomi il conto si fa da solo: loro e tu.
    private var quanti: Int { nomi.isEmpty ? siamo : nomi.count + 1 }
    /// Quanto devono ridare gli altri. nil se la parte propria non è un numero sensato.
    private var altri: Double? {
        switch modo {
        case .parti: return (totale - (totale / Double(quanti)).centesimi).centesimi
        case .mia:
            guard let v = leggiNumero(parteMia), v >= 0, v < totale else { return nil }
            return (totale - v).centesimi
        case .tutta: return totale
        }
    }

    private var spiegazione: String {
        guard let altri else { return String(localized: "Scrivi quanto hai speso per te: il resto te lo devono ridare.") }
        let mia = (totale - altri).euro, titolo = movimento.titolo
        if modo == .tutta { return String(localized: "da riavere, tutta la spesa di \(titolo). Non conta tra le tue.") }
        return modo == .parti && quanti > 2 ? String(localized: "da riavere su \(totale.euro) di \(titolo), \((altri / Double(quanti - 1)).euro) da ognuno. A te costa \(mia).")
            : String(localized: "da riavere su \(totale.euro) di \(titolo). A te costa \(mia).")
    }

    var body: some View {
        Form {
            Testata(numero: (altri ?? 0).euro, testo: spiegazione)
            Section {
                BarraParti(mia: totale - (altri ?? 0), mancano: altri ?? 0).padding(.vertical, 6)
                // i segmenti non crescono con i caratteri: per chi li vuole grandi diventano tre righe
                if carattere.isAccessibilitySize { come.pickerStyle(.inline).labelsHidden() } else { come.pickerStyle(.segmented).listRowSeparator(.hidden, edges: .top) }
                if modo == .parti {
                    if nomi.isEmpty { Stepper("Siamo in \(siamo)", value: $siamo, in: 2...30) }
                    else { LabeledContent("Siamo in", value: "\(quanti)") }
                }
                if modo == .mia {
                    LabeledContent("La mia parte") {
                        TextField("0,00", text: $parteMia).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                }
                TextField(modo == .tutta ? "Da chi (se è il lavoro lascia vuoto)" : "Con chi: Luca, Anna", text: $persone).textInputAutocapitalization(.words).autocorrectionDisabled()
            } footer: {
                Text(modo == .tutta ? "Quando arriva un bonifico di questa cifra l'app lo collega da sola, anche se copre più spese anticipate insieme. Così non sembra un guadagno."
                                    : "Quando arriva il bonifico di uno di loro l'app lo collega da sola. Con i nomi sa anche chi manca.").foregroundStyle(Tinta.secondario)
            }
            if movimento.quotaAltri != nil {
                Section {
                    Button("Non dividere più", role: .destructive) { salva(nil) }
                } footer: {
                    if movimento.rimborsato > 0 { Text("Ciò che è già arrivato resta collegato a questa spesa.").foregroundStyle(Tinta.secondario) }
                }
            }
        }
        .listSectionSpacing(20)
        .navigationTitle("Dividi la spesa")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Salva") { salva(altri) }.disabled((altri ?? 0) <= 0) }
        }
    }

    private var come: some View {
        Picker("Come", selection: $modo) {
            Text("Parti uguali").tag(Modo.parti)
            Text("La mia parte").tag(Modo.mia)
            Text("Anticipata").tag(Modo.tutta)
        }
    }

    private func salva(_ quota: Double?) {
        Rimborsi.dividi(movimento, quotaAltri: quota)
        Rimborsi.imposta(movimento, persone: quota == nil ? "" : persone)
        try? context.save()
        Rimborsi.abbina(in: context, dal: movimento.data)   // i bonifici possono essere arrivati prima
        if let alTermine { alTermine() } else { dismiss() }
    }
}
