import SwiftUI
import SwiftData

/// Crea o modifica un obiettivo. Sta in un foglio.
struct EditorObiettivo: View {
    let obiettivo: Obiettivo?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Conto.ordine) private var conti: [Conto]
    @Query private var altri: [Obiettivo]

    @State private var nome = ""
    @State private var importo = ""
    @State private var icona = Self.icone[0].nome
    @State private var conScadenza = false
    @State private var scadenza = Date().inizioMese.aggiungendo(mesi: 12)
    @State private var contoID: PersistentIdentifier?
    @State private var iniziale = ""
    @State private var chiediElimina = false
    /// Letti una volta sola, non a ogni lettera: ciò che i mesi passati hanno già messo, e il saldo del conto scelto.
    @State private var daiMesi = 0.0
    @State private var saldo = 0.0

    /// Ogni icona ha il suo colore: una scelta in meno.
    private static let icone: [(nome: String, colore: String, etichetta: LocalizedStringKey)] = [
        ("target", "#0EA5E9", "Obiettivo"), ("lifepreserver", "#EF4444", "Imprevisti"), ("airplane", "#2563EB", "Viaggio"), ("house", "#F59E0B", "Casa"),
        ("car", "#10B981", "Auto"), ("graduationcap", "#6366F1", "Studio"), ("heart", "#EC4899", "Famiglia"), ("laptopcomputer", "#64748B", "Computer"),
        ("bicycle", "#84CC16", "Bici"), ("sofa", "#A16207", "Arredamento"), ("gift", "#A855F7", "Regalo"), ("camera", "#0891B2", "Passione"),
    ]

    /// Una data già passata resta com'è finché non la si cambia.
    private let primaData: Date

    /// I campi si riempiono qui e non in `onAppear`: tornando dalla scelta del conto si perderebbe ciò che si è appena scelto.
    init(obiettivo o: Obiettivo?) {
        obiettivo = o
        let esistente = o.flatMap { $0.isDeleted || $0.modelContext == nil ? nil : $0 }   // appena eliminato, mentre il foglio si chiude
        primaData = min(esistente?.scadenza ?? Date(), Date())
        guard let o = esistente else { return }
        func testo(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }
        _nome = State(initialValue: o.nome)
        _importo = State(initialValue: testo(o.importo))
        _icona = State(initialValue: o.icona)
        _conScadenza = State(initialValue: o.scadenza != nil)
        if let entro = o.scadenza { _scadenza = State(initialValue: entro) }
        _contoID = State(initialValue: o.conto?.persistentModelID)
        _iniziale = State(initialValue: o.iniziale > 0 ? testo(o.iniziale) : "")
    }

    private var cifra: Double? { leggiNumero(importo).flatMap { $0 > 0 ? $0 : nil } }
    private var conto: Conto? { conti.first { $0.persistentModelID == contoID } }
    private var nomePulito: String { nome.trimmingCharacters(in: .whitespaces) }

    /// Quanto serve al mese con ciò che c'è scritto adesso.
    private var servono: Double? {
        guard let cifra, conScadenza else { return nil }
        let mesi = (calendario.dateComponents([.month], from: Date().inizioMese, to: scadenza.inizioMese).month ?? 0) + 1
        let messi = conto != nil ? max(0, saldo) : daiMesi + (leggiNumero(iniziale) ?? 0)
        return mesi > 0 && cifra > messi ? (cifra - messi) / Double(mesi) : nil
    }

    var body: some View {
        Form {
            Section {
                TextField("Nome (es. Viaggio, Imprevisti)", text: $nome).textInputAutocapitalization(.sentences)
                LabeledContent("Quanto serve") {
                    TextField("0", text: $importo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    Text("€").foregroundStyle(Tinta.secondario)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 8) {
                    ForEach(Self.icone, id: \.nome) { i in
                        Button { icona = i.nome } label: {
                            Image(systemName: i.nome).font(.system(size: 17))
                                .foregroundStyle(i.nome == icona ? Color.white : .primary)
                                .frame(width: 44, height: 44)
                                .background(i.nome == icona ? Color(hex: i.colore) : Color(.tertiarySystemFill), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(i.etichetta)
                        .accessibilityAddTraits(i.nome == icona ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                Toggle("Entro una data", isOn: $conScadenza.animation())
                if conScadenza { DatePicker("Entro", selection: $scadenza, in: primaData..., displayedComponents: .date) }
            } footer: {
                if let servono { Text("Servono \(servono.euroTondo) al mese, questo compreso.").foregroundStyle(Tinta.secondario) }
            }
            Section {
                Picker("Dove", selection: $contoID) {
                    Text("Risparmi di ogni mese").tag(PersistentIdentifier?.none)
                    ForEach(conti.filter { (!$0.archiviato && $0.tipo != .carta) || $0.persistentModelID == contoID }) { c in Label(c.nome, systemImage: c.tipo.icona).tag(Optional(c.persistentModelID)) }
                }
                .pickerStyle(.navigationLink)
                if contoID == nil {
                    LabeledContent("Già da parte") {
                        TextField("0", text: $iniziale).keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                        Text("€").foregroundStyle(Tinta.secondario)
                    }
                }
            } footer: {
                if let conto { Text("Conta il saldo di \(conto.nome): oggi \(saldo.euroTondo).").foregroundStyle(Tinta.secondario) }
                else { Text("Ogni mese concluso ci va ciò che resta sui conti, tolte spese e investimenti. Se hai un conto apposta, scegli quello.").foregroundStyle(Tinta.secondario) }
            }
            if obiettivo != nil {
                Section { Button("Elimina obiettivo", role: .destructive) { chiediElimina = true } } footer: {
                    Text("Se i soldi li hai spesi eliminalo pure: gli altri obiettivi riprendono da lì.").foregroundStyle(Tinta.secondario)
                }
            }
        }
        .navigationTitle(obiettivo == nil ? "Nuovo obiettivo" : "Modifica obiettivo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { TastoSalva(azione: salva).disabled(nomePulito.isEmpty || cifra == nil) }
        }
        .confirmationDialog("Eliminare l'obiettivo?", isPresented: $chiediElimina, titleVisibility: .visible) {
            Button("Elimina", role: .destructive) {
                if let obiettivo { context.delete(obiettivo); try? context.save() }
                dismiss()
            }
        } message: { Text("I soldi e i movimenti restano dove sono.") }
        .onChange(of: contoID, initial: true) { saldo = conto.map(Contabilita.saldo) ?? 0 }
        .task {
            guard let o = obiettivo, o.conto == nil else { return }
            daiMesi = (Obiettivi.progressi(in: context).first { $0.obiettivo === o }?.progresso.accantonato ?? o.iniziale) - o.iniziale
        }
    }

    private func salva() {
        guard let cifra else { return }
        let o = obiettivo ?? {
            let nuovo = Obiettivo(nome: "", importo: 0)
            nuovo.ordine = (altri.map(\.ordine).max() ?? -1) + 1
            context.insert(nuovo)
            return nuovo
        }()
        if o.importo != cifra { o.raggiuntoIl = nil }   // è un traguardo nuovo
        o.nome = nomePulito
        o.importo = cifra
        o.icona = icona
        o.coloreHex = Self.icone.first { $0.nome == icona }?.colore ?? o.coloreHex
        o.scadenza = conScadenza ? scadenza : nil
        o.conto = conto
        o.iniziale = contoID == nil ? max(0, leggiNumero(iniziale) ?? 0) : 0
        try? context.save()
        dismiss()
    }
}
