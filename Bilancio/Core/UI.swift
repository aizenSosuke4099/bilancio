import Combine
import SwiftUI
import SwiftData

/// Colori fissi del bilancio, usati in tutte le schermate. Ognuno ha la sua versione per il tema scuro e si legge anche in piccolo:
/// almeno 4,5 a 1 sulle schede e sullo sfondo.
enum Tinta {
    /// Va bene: entrate, budget rispettato, tutto a posto.
    static let entrate = colore("#147A3A", "#30D158")
    /// Va male: oltre il budget, più uscite che entrate, errori.
    static let spese = colore("#C81E1E", "#FF6961")
    static let investito = colore("#2563EB", "#4A85F7")
    /// Serve attenzione, ma non è un errore.
    static let avviso = colore("#B84A05", "#FF9F0A")
    /// Testo secondario: il grigio di sistema (`.secondary`) si ferma a 3,4 a 1.
    static let secondario = colore("#66666B", "#A6A6AC")

    private static func colore(_ chiaro: String, _ scuro: String) -> Color {
        let c = UIColor(Color(hex: chiaro)), s = UIColor(Color(hex: scuro))
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? s : c })
    }
}

extension Color {
    /// "#RRGGBB"
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt64(s, radix: 16) ?? 0x8E8E93
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

extension EnvironmentValues {
    /// La scheda aperta: cambiarla porta in un'altra parte dell'app (2 = Scansiona, 3 = Investimenti).
    @Entry var scheda: Binding<Int> = .constant(0)
}

extension View {
    /// Lo sfondo delle pagine a schede. Prende tutto lo schermo anche quando la pagina è ancora vuota: uno `ScrollView` senza
    /// contenuto si riduce a zero, e con lui sfondo e messaggi.
    func sfondoPagina() -> some View { frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.systemGroupedBackground)) }

    /// Con i caratteri grandi un menu taglia ciò che hai scelto ("O…se" al posto di "Ogni mese"): allora si sceglie da un elenco, che lo scrive intero.
    func menuLeggibili() -> some View { modifier(MenuLeggibili()) }

    /// Il valore accanto a un nome («Conto: Carta») nel grigio che si legge: quello di sistema si ferma a 3,2 a 1. Si mette alla radice.
    func valoriLeggibili() -> some View { labeledContentStyle(ValoreLeggibile()) }

    /// Il tasto di una pagina vuota: ce n'è uno, e si vede.
    func tastoPrincipale() -> some View { buttonStyle(.borderedProminent).controlSize(.large) }

    /// Fa un calcolo pesante fuori da `body`: quando la vista compare, quando cambia `id` e dopo ogni salvataggio nel database.
    /// Tornando indietro da un'altra pagina non lo rifà, se nel frattempo non è cambiato nulla.
    func ricalcola(quando id: some Equatable, _ calcolo: @escaping () async -> Void) -> some View { modifier(Ricalcolo(id: id, calcolo: calcolo)) }
}

/// «Salva» di un foglio che aggiunge qualcosa. Mentre il foglio si chiude il tasto si può ancora toccare: senza questo, un doppio tocco
/// aggiungerebbe due volte la stessa spesa. Non resta spento: se il salvataggio non riesce si deve poter riprovare.
struct TastoSalva: View {
    let azione: () -> Void
    @State private var ultimo = Date.distantPast

    var body: some View {
        Button("Salva") {
            guard Date().timeIntervalSince(ultimo) > 1 else { return }
            azione()
            ultimo = Date()   // dopo: un salvataggio lento non deve consumare l'attesa
        }
    }
}

private struct Ricalcolo<ID: Equatable>: ViewModifier {
    private struct Motivo: Equatable {
        let id: ID
        let salvataggi: Int
    }
    let id: ID
    let calcolo: () async -> Void
    @State private var salvataggi = 0
    @State private var fatto: Motivo?

    func body(content: Content) -> some View {
        let motivo = Motivo(id: id, salvataggi: salvataggi)
        content
            .task(id: motivo) {
                guard fatto != motivo else { return }
                // una sincronizzazione salva più volte di fila: vale un ricalcolo solo
                if fatto?.id == id { try? await Task.sleep(for: .milliseconds(250)) }
                guard !Task.isCancelled else { return }
                await calcolo()
                if !Task.isCancelled { fatto = motivo }
            }
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: DispatchQueue.main)) { _ in salvataggi += 1 }
    }
}

private struct ValoreLeggibile: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent { configuration.content.foregroundStyle(Tinta.secondario) } label: { configuration.label }
    }
}

private struct MenuLeggibili: ViewModifier {
    @Environment(\.dynamicTypeSize) private var carattere

    func body(content: Content) -> some View {
        if carattere.isAccessibilitySize { content.pickerStyle(.navigationLink) } else { content }
    }
}

// MARK: - In testa a una pagina

/// Il numero che conta in una pagina: uno solo, grande uguale dappertutto.
struct Cifra: View {
    let testo: String
    let colore: Color
    init(_ testo: String, colore: Color = .primary) { self.testo = testo; self.colore = colore }
    @ScaledMetric(relativeTo: .largeTitle) private var corpo = 46

    var body: some View {
        Text(testo).font(.system(size: corpo, weight: .bold)).foregroundStyle(colore).lineLimit(1).minimumScaleFactor(0.5).contentTransition(.numericText())
    }
}

/// Il numero con sopra cos'è e sotto una riga che lo spiega.
struct NumeroPrincipale<Sotto: View>: View {
    let titolo: LocalizedStringKey
    let numero: String
    @ViewBuilder let sotto: Sotto

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(titolo).font(.subheadline).foregroundStyle(Tinta.secondario)
            Cifra(numero)
            sotto.font(.subheadline).foregroundStyle(Tinta.secondario).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Ciò che apre un elenco, senza riquadro e a filo delle schede, come nelle pagine che non sono elenchi. Sta nell'intestazione di una
/// sezione vuota: in una riga gli angoli tondi taglierebbero il testo.
struct TestaElenco<Contenuto: View>: View {
    @ViewBuilder let contenuto: Contenuto

    var body: some View {
        Section {} header: {
            contenuto
                .font(.body).foregroundStyle(Color.primary).textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
        }
    }
}

// MARK: - Schede e numeri

/// Una voce della legenda di un grafico a barre o ad aree.
struct VoceLegenda: View {
    let nome: LocalizedStringKey
    let colore: Color

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(colore).frame(width: 9, height: 9)
            Text(nome).foregroundStyle(Tinta.secondario).fixedSize()
        }
        .font(.caption)
    }
}

/// Riquadro arrotondato con titolo facoltativo; con una `destinazione` il titolo si tocca.
struct Scheda<Contenuto: View>: View {
    var titolo: LocalizedStringKey?
    var etichetta: LocalizedStringKey?
    var destinazione: Destinazione?
    @ViewBuilder var contenuto: Contenuto

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if titolo != nil {
                if let destinazione {
                    NavigationLink(value: destinazione) { testata.contentShape(Rectangle().inset(by: -11)) }.buttonStyle(.plain)
                } else { testata }
            }
            contenuto
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var testata: some View {
        HStack {
            if let titolo { Text(titolo).font(.headline).accessibilityAddTraits(.isHeader) }
            Spacer()
            if let etichetta { Text(etichetta).font(.caption).foregroundStyle(Tinta.secondario) }
            if destinazione != nil { Freccia() }
        }
    }
}

/// La freccetta delle righe che si aprono.
struct Freccia: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
    }
}

/// Pochi numeri uno accanto all'altro, ognuno con la sua destinazione. Coi caratteri molto grandi diventano righe.
struct FilaNumeri: View {
    struct Voce {
        let titolo: LocalizedStringKey
        let valore: String
        var destinazione: Destinazione? = nil
    }
    let voci: [Voce]
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        let righe = carattere.isAccessibilitySize
        let disposizione = righe ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        disposizione {
            ForEach(voci.indices, id: \.self) { i in
                if let d = voci[i].destinazione {
                    NavigationLink(value: d) { cella(voci[i], riga: righe) }.buttonStyle(.plain)
                } else { cella(voci[i], riga: righe) }
            }
        }
    }

    private func cella(_ v: Voce, riga: Bool) -> some View {
        let disposizione = riga ? AnyLayout(HStackLayout(alignment: .firstTextBaseline)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        return disposizione {
            Text(v.titolo).font(riga ? .subheadline : .caption).foregroundStyle(Tinta.secondario).lineLimit(1).minimumScaleFactor(0.8)
            if riga { Spacer(minLength: 12) }
            Text(v.valore).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Consigli: ognuno porta al posto in cui si può agire.
struct SchedaConsigli: View {
    let consigli: [Consiglio]

    var body: some View {
        if !consigli.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(consigli) { c in
                    if c.id != consigli.first?.id { Divider().padding(.leading, 34) }
                    if let d = c.destinazione {
                        NavigationLink(value: d) { riga(c) }.buttonStyle(.plain)
                    } else { riga(c) }
                }
            }
            .padding(.horizontal, 14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func riga(_ c: Consiglio) -> some View {
        HStack(spacing: 10) {
            Image(systemName: c.icona).foregroundStyle(Tinta.secondario).frame(width: 24).accessibilityHidden(true)
            Text(c.testo).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if c.destinazione != nil { Freccia() }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Categorie e movimenti

/// Icona tonda di una categoria.
struct IconaCategoria: View {
    private let icona: String
    private let coloreHex: String
    private let dimensione: CGFloat

    init(categoria: Categoria?, dimensione: CGFloat = 30) { self.init(categoria?.icona ?? "questionmark", categoria?.coloreHex ?? "#8E8E93", dimensione: dimensione) }
    init(_ icona: String, _ coloreHex: String, dimensione: CGFloat = 30) {
        self.icona = icona
        self.coloreHex = coloreHex
        self.dimensione = dimensione
    }

    var body: some View {
        Image(systemName: icona)
            .font(.system(size: dimensione * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: dimensione, height: dimensione)
            .background(Color(hex: coloreHex), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Voci ordinate, ognuna toccabile, con una barra in proporzione alla più alta. Le barre hanno tutte lo stesso colore: dicono
/// quanto, non quale. Lo sfondo della barra arriva al budget; chi lo supera lo dice anche a parole.
struct ClassificaSpese: View {
    let voci: [VoceSpesa]
    var quante = 5
    /// Quante volte (visite a un negozio).
    var conVolte = false
    /// false nella panoramica: per il resto c'è il titolo della scheda.
    var espandibile = true
    /// false dentro una categoria, dove l'icona sarebbe sempre la stessa.
    var conIcone = true
    @State private var tutte = false

    var body: some View {
        let massimo = voci.map { max($0.importo, $0.budget ?? 0) }.max() ?? 0
        VStack(alignment: .leading, spacing: 0) {
            ForEach(tutte ? voci : Array(voci.prefix(quante))) { v in
                NavigationLink(value: Destinazione.spese(v.ambito)) { RigaBarra(voce: v, massimo: massimo, conVolte: conVolte, conIcona: conIcone) }.buttonStyle(.plain)
            }
            if espandibile, voci.count > quante {
                Button { withAnimation { tutte.toggle() } } label: {
                    Text(tutte ? "Mostra meno" : "Mostra tutte (\(voci.count))").font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
            }
        }
        .padding(.vertical, -5)   // il margine delle righe serve al tocco, non all'occhio
    }
}

private struct RigaBarra: View {
    let voce: VoceSpesa
    let massimo: Double
    let conVolte: Bool
    let conIcona: Bool

    private var oltre: Double? { voce.budget.flatMap { voce.importo >= $0 + 0.5 ? voce.importo - $0 : nil } }

    var body: some View {
        HStack(spacing: 10) {
            if conIcona { IconaCategoria(voce.icona, voce.coloreHex, dimensione: 28) }
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) { nome.lineLimit(1); Spacer(minLength: 8); numeri }
                    VStack(alignment: .leading, spacing: 2) { nome; numeri }
                }
                barra
            }
        }
        .padding(.vertical, 5)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var nome: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(voce.nome).font(.subheadline)
            if conVolte, voce.volte > 1 { Text("\(voce.volte) volte").font(.caption).foregroundStyle(Tinta.secondario).fixedSize() }
        }
    }

    private var numeri: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(voce.importo.euroTondo).font(.subheadline.weight(.semibold)).monospacedDigit()
            if let oltre {
                HStack(spacing: 3) { Image(systemName: "exclamationmark.triangle.fill"); Text("\(oltre.euroTondo) oltre") }.font(.caption.weight(.medium)).foregroundStyle(Tinta.spese)
            } else if let b = voce.budget {
                Text("di \(b.euroTondo)").font(.caption).foregroundStyle(Tinta.secondario).monospacedDigit()
            }
        }
        .fixedSize()
    }

    /// Speso in tinta piena sullo sfondo del budget; la parte oltre il budget è rossa, staccata di due punti.
    private var barra: some View {
        GeometryReader { g in
            let scala = massimo > 0 ? g.size.width / massimo : 0
            let piena = max(max(voce.importo, 0) * scala, 3), budget = (voce.budget ?? 0) * scala
            ZStack(alignment: .leading) {
                if budget > 0 { Capsule().fill(Color.accentColor.opacity(0.16)).frame(width: budget) }
                if oltre == nil {
                    Capsule().fill(Color.accentColor).frame(width: piena)
                } else {
                    HStack(spacing: 2) {
                        UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3).fill(Color.accentColor).frame(width: max(budget - 2, 0))
                        UnevenRoundedRectangle(bottomTrailingRadius: 3, topTrailingRadius: 3).fill(Tinta.spese).frame(width: max(piena - budget, 3))
                    }
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// Riga standard di un movimento in una lista. Le uscite sono senza segno, ciò che entra ha il più davanti.
struct RigaMovimento: View {
    private let voce: VoceMovimento
    /// false quando il giorno è già nel titolo della sezione.
    private let conData: Bool
    /// Il giorno al posto del nome, quando il nome è uguale in tutte le righe.
    private let giornoComeTitolo: Bool
    @Environment(\.dynamicTypeSize) private var carattere

    init(movimento: Movimento) { self.init(VoceMovimento(movimento)) }
    init(_ voce: VoceMovimento, conData: Bool = true, giornoComeTitolo: Bool = false) {
        self.voce = voce
        self.conData = conData && !giornoComeTitolo
        self.giornoComeTitolo = giornoComeTitolo
    }

    var body: some View {
        let grande = carattere.isAccessibilitySize
        let disposizione = grande ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        HStack(spacing: 10) {
            IconaCategoria(voce.icona, voce.coloreHex)
            disposizione {
                VStack(alignment: .leading, spacing: 2) {
                    Text(giornoComeTitolo ? voce.data.titoloGiorno : voce.titolo).lineLimit(grande ? 3 : 1)
                    HStack(spacing: 5) {
                        Text(conData ? "\(voce.data.giornoMese), \(voce.dettaglio)" : voce.dettaglio).lineLimit(grande ? 3 : 1)
                        if voce.conScontrino { Image(systemName: "receipt").accessibilityLabel("Con scontrino") }
                        if voce.inContanti { Image(systemName: "banknote").accessibilityLabel("In contanti") }
                        if voce.attendeBanca { Image(systemName: "clock").accessibilityLabel("Aspetta l'addebito della banca") }
                    }
                    .font(.caption)
                    .foregroundStyle(Tinta.secondario)
                }
                if !grande { Spacer(minLength: 0) }
                VStack(alignment: grande ? .leading : .trailing, spacing: 2) {
                    Text((voce.importo > 0 ? "+" : "") + abs(voce.importo).euro).font(.callout).monospacedDigit().foregroundStyle(colore)
                    if voce.parziale { Text("di \(abs(voce.intero).euro)").font(.caption).monospacedDigit().foregroundStyle(Tinta.secondario) }
                }
                .fixedSize()
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var colore: Color {
        switch voce.tipo {
        case .entrata: Tinta.entrate
        case .investimento: Tinta.investito
        case .giroconto: Tinta.secondario
        case .spesa: voce.importo > 0 ? Tinta.entrate : .primary
        }
    }
}
