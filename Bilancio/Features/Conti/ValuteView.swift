import SwiftUI
import SwiftData

/// "Franco svizzero · 1 CHF = 1,0702 €" con quanto ce n'è e quanto vale adesso.
struct RigaValuta: View {
    let saldo: Valute.Saldo

    var body: some View {
        HStack(spacing: 12) {
            Text(saldo.valuta).font(.caption2.bold()).foregroundStyle(.white).minimumScaleFactor(0.7).lineLimit(1)
                .frame(width: 34, height: 34).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { nome; Spacer(minLength: 0); quanto(.trailing) }
                VStack(alignment: .leading, spacing: 4) { nome; quanto(.leading) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var nome: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Valute.nome(saldo.valuta))
            if saldo.valuta != "EUR", let c = Portafoglio.cambioNoto(saldo.valuta) { Text(Valute.scritto(c, di: saldo.valuta)).font(.caption).foregroundStyle(Tinta.secondario) }
        }
    }

    private func quanto(_ lato: HorizontalAlignment) -> some View {
        VStack(alignment: lato, spacing: 2) {
            Text(saldo.totale.valuta(saldo.valuta)).fontWeight(.semibold).foregroundStyle(saldo.totale < 0 ? Tinta.spese : .primary)
            if saldo.valuta != "EUR" { Text(saldo.euro.map { "≈ \($0.euro)" } ?? String(localized: "cambio non ancora arrivato")).font(.caption).foregroundStyle(Tinta.secondario) }
        }
        .monospacedDigit()
        .fixedSize()
    }
}

/// Una valuta: quanto ce n'è, quanto vale adesso, dove sta, i cambi fatti e com'è andato il cambio.
struct ValutaView: View {
    let valuta: String
    @Environment(\.modelContext) private var context
    @State private var saldo: Valute.Saldo?
    @State private var conti: [Conto] = []
    @State private var strumenti: [(strumento: Strumento, valore: Double)] = []
    @State private var cambi: [Valute.Cambio] = []
    @State private var quotazioni: [Prezzi.Chiusura] = []
    @State private var segna = false

    private var estera: Bool { valuta != "EUR" }

    var body: some View {
        List {
            TestaElenco {
                VStack(alignment: .leading, spacing: 2) {
                    Cifra((saldo?.totale ?? 0).valuta(valuta), colore: (saldo?.totale ?? 0) < 0 ? Tinta.spese : .primary)
                    if estera {
                        Group {
                            if let euro = saldo?.euro { Text("Valgono \(euro.euro)") }
                            if let c = Portafoglio.cambioNoto(valuta) { Text([Valute.scritto(c, di: valuta), Portafoglio.cambioDel(valuta)?.daQuanto].compactMap { $0 }.joined(separator: ", ")) }
                            else { Text("Il cambio non è ancora arrivato: riprovo da solo.") }
                        }
                        .font(.subheadline).foregroundStyle(Tinta.secondario)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if !conti.isEmpty { Section("Conti") { ForEach(conti) { c in NavigationLink(value: Destinazione.conto(c.persistentModelID)) { RigaConto(conto: c) } } } }
            if !strumenti.isEmpty {
                Section("Investimenti") {
                    ForEach(strumenti, id: \.strumento.persistentModelID) { s in
                        Apri { DettaglioStrumentoView(strumento: s.strumento) } label: {
                            LabeledContent(Portafoglio.nomeBreve(s.strumento)) { Text(s.valore.valuta(valuta)).monospacedDigit() }
                        }
                    }
                }
            }
            if estera {
                Section {
                    ForEach(cambi.prefix(20)) { c in NavigationLink(value: Destinazione.movimento(c.id)) { RigaCambio(cambio: c, valuta: valuta) } }
                    Button("Segna un cambio", systemImage: "arrow.left.arrow.right") { segna = true }
                } header: { Text("I tuoi cambi") } footer: {
                    Text("Tra due conti collegati, o con i loro estratti, arrivano da soli. Segnali tu solo se un conto non si collega: quando importi l'estratto non raddoppiano.").foregroundStyle(Tinta.secondario)
                }
                if quotazioni.count > 1 {
                    Section("Quanto vale 1 \(valuta)") {
                        GraficoPrezzo(nome: "cambio di fine mese", chiusure: quotazioni, carico: nil, testo: { $0.formatted(.currency(code: "EUR").precision(.fractionLength(2...4))) }).frame(minHeight: 200).padding(.vertical, 6)
                    }
                }
            }
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle(Valute.nome(valuta))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { if await Prezzi.aggiornaCambi(subito: true, in: context) { leggi() } }
        .sheet(isPresented: $segna) { NavigationStack { SegnaCambioView(valuta: valuta) } }
        .ricalcola(quando: 0) {
            leggi()
            if await Prezzi.aggiornaCambi(in: context) { leggi() }
        }
    }

    private func leggi() {
        saldo = Valute.saldi(in: context).first { $0.valuta == valuta }
        let v = valuta
        conti = (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { $0.valuta == v && !$0.archiviato }, sortBy: [SortDescriptor(\.ordine)]))) ?? []
        strumenti = ((try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { $0.valuta == v && !$0.archiviato }))) ?? []).map { ($0, Portafoglio.valore($0)) }.filter { $0.1 != 0 }.sorted { $0.1 > $1.1 }
        cambi = estera ? Valute.cambi(valuta, in: context) : []
        quotazioni = estera ? Prezzi.storicoMensile(Prezzi.storicoCambi(valuta)) : []
    }
}

/// "108,00 € → 98,00 CHF", a che cambio e quanto è costato.
private struct RigaCambio: View {
    let cambio: Valute.Cambio
    let valuta: String

    var body: some View {
        let ottenuto = cambio.ottenuto(valuta)
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(abs(Abbinamento.nelConto(cambio.uscita)).valuta(cambio.uscita.conto?.valuta ?? "EUR")) → \(abs(Abbinamento.nelConto(cambio.entrata)).valuta(cambio.entrata.conto?.valuta ?? "EUR"))").monospacedDigit()
            Text([cambio.uscita.data.breve, Valute.scritto(ottenuto.cambio, di: valuta, in: ottenuto.altra), cambio.costo > 0 ? String(localized: "costo \(cambio.costo.euro)") : String(localized: "nessun costo")].joined(separator: ", "))
                .font(.caption).foregroundStyle(Tinta.secondario)
        }
        .accessibilityElement(children: .combine)
    }
}

/// «Ho dato 108 €, ho ricevuto 98 CHF»: il cambio e il costo si vedono mentre si scrive.
struct SegnaCambioView: View {
    /// Quella della pagina da cui si arriva.
    let valuta: String
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Conto> { !$0.archiviato }, sort: \Conto.ordine) private var tutti: [Conto]

    @State private var da: PersistentIdentifier?
    @State private var a: PersistentIdentifier?
    @State private var dato = ""
    @State private var ricevuto = ""
    @State private var giorno = Date()

    private var conti: [Conto] { tutti.filter { $0.tipo != .contanti && $0.tipo != .carta } }
    private var origine: Conto? { conti.first { $0.persistentModelID == da } }
    private var arrivi: [Conto] { conti.filter { $0.valuta != origine?.valuta } }
    private var arrivo: Conto? { arrivi.first { $0.persistentModelID == a } }
    private var importi: (dato: Double, ricevuto: Double)? {
        guard let d = leggiNumero(dato), let r = leggiNumero(ricevuto), d > 0, r > 0, d.isFinite, r.isFinite else { return nil }
        return (d, r)
    }
    private var presente: Movimento? {
        guard let i = importi, let origine, let arrivo else { return nil }
        return Conti.cambioPresente(i.dato, da: origine, i.ricevuto, a: arrivo, il: giorno, in: context)
    }

    var body: some View {
        Form {
            Section("Ho dato") {
                scelta("Dal conto", $da, conti)
                campo($dato, origine)
            }
            Section {
                scelta("Sul conto", $a, arrivi)
                campo($ricevuto, arrivo)
            } header: { Text("Ho ricevuto") } footer: {
                if origine != nil && arrivi.isEmpty { Text("Serve un conto in un'altra valuta: aggiungilo da Conti e contanti.").foregroundStyle(Tinta.secondario) }
            }
            Section {
                DatePicker("Data", selection: $giorno, in: ...Date(), displayedComponents: .date)
            }
            if let presente {
                Section { Label("Questo cambio c'è già: è del \(presente.data.breve).", systemImage: "checkmark.circle") }
            } else if let i = importi, let origine, let arrivo {
                Section {
                    let sua = origine.valuta == valuta || arrivo.valuta != valuta ? origine : arrivo, altra = sua === origine ? arrivo : origine
                    LabeledContent("Cambio ottenuto", value: Valute.scritto(sua === origine ? i.ricevuto / i.dato : i.dato / i.ricevuto, di: sua.valuta, in: altra.valuta))
                    if let x = Portafoglio.cambioNoto(sua.valuta), let y = Portafoglio.cambioNoto(altra.valuta) {
                        LabeledContent("Cambio di adesso", value: Valute.scritto(x / y, di: sua.valuta, in: altra.valuta))
                        let costo = Contabilita.inEuro(i.dato, valuta: origine.valuta) - Contabilita.inEuro(i.ricevuto, valuta: arrivo.valuta)
                        LabeledContent("Ti è costato circa", value: max(0, costo).euro)
                    }
                } footer: { Text("Il costo vero si calcola col cambio ufficiale di quel giorno e va in Commissioni bancarie. Il resto è solo uno spostamento.").foregroundStyle(Tinta.secondario) }
            }
        }
        .menuLeggibili()
        .navigationTitle("Segna un cambio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { TastoSalva(azione: salva).disabled(importi == nil || origine == nil || arrivo == nil || presente != nil) }
        }
        .onAppear {
            guard da == nil else { return }
            da = conti.first { $0.valuta == "EUR" }?.persistentModelID
            a = conti.first { $0.valuta == valuta }?.persistentModelID
        }
        .onChange(of: da) { if arrivo == nil { a = (arrivi.first { $0.valuta == "EUR" } ?? arrivi.first)?.persistentModelID } }   // franchi che tornano euro
    }

    private func scelta(_ nome: LocalizedStringKey, _ quale: Binding<PersistentIdentifier?>, _ tra: [Conto]) -> some View {
        Picker(nome, selection: quale) {
            Text("Scegli…").tag(PersistentIdentifier?.none)
            ForEach(tra) { c in Text(c.nome).tag(Optional(c.persistentModelID)) }
        }
    }

    private func campo(_ testo: Binding<String>, _ conto: Conto?) -> some View {
        LabeledContent("Importo") {
            TextField("0,00", text: testo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
            Text(conto?.valuta ?? "").foregroundStyle(Tinta.secondario)
        }
    }

    private func salva() {
        guard let i = importi, let origine, let arrivo else { return }
        Conti.cambia(i.dato, da: origine, i.ricevuto, a: arrivo, il: giorno, in: context)
        try? context.save()
        let ctx = context
        Task { await Contabilita.applicaCambiStorici(in: ctx) }   // il cambio ufficiale di quel giorno
        dismiss()
    }
}
