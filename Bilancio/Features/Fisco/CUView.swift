import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// La Certificazione Unica: si legge dal PDF o si copiano i numeri, in caselle disegnate come sulla carta.
struct CUView: View {
    let stato: StatoFisco
    @State private var cu: [CU] = []
    @State private var pronto = false
    @State private var scegliFile = false
    @State private var messaggio: String?
    /// CU lette dal PDF quando ce n'è già un'altra: di un altro datore o al suo posto, lo dice l'utente.
    @State private var daUnire: [CU]?

    var body: some View {
        let p = stato.prospetto
        ScrollViewReader { pagina in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    testata(p)
                    ForEach($cu) { $c in
                        ModuloCU(cu: $c, titolo: cu.count > 1 ? String(localized: "CU numero \((cu.firstIndex { $0.id == c.id } ?? 0) + 1)") : nil, conAltre: cu.count > 1,
                                 dopoUnAltra: CertificazioneUnica.usate(cu).dropFirst().contains { $0.id == c.id }, sbagliati: sbagliati(p), regole: p.regole) { cu.removeAll { $0.id == c.id } }
                    }
                    if !cu.isEmpty { Button("Hai cambiato lavoro? Aggiungi un'altra CU", systemImage: "plus") { cu.append(CU()) }.font(.subheadline) }
                }
                .padding(16)
            }
            // chi arriva dalla domanda sui giorni in comune trova subito dove scriverli
            .task {
                guard let c = p.giorniDaChiarire.first(where: { $0.insieme == true }) else { return }
                try? await Task.sleep(for: .milliseconds(100))   // le caselle compaiono dopo `onAppear`
                pagina.scrollTo(c.id, anchor: .top)
            }
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Certificazione Unica")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !cu.isEmpty { Button("Leggi il PDF", systemImage: "doc.viewfinder") { scegliFile = true } } }
        .fileImporter(isPresented: $scegliFile, allowedContentTypes: [.pdf]) { esito in if case .success(let url) = esito { leggi(url) } }
        .alert("Certificazione Unica", isPresented: Binding(get: { messaggio != nil }, set: { if !$0 { messaggio = nil } })) { Button("OK") {} } message: { Text(messaggio ?? "") }
        .alert("C'è già una CU", isPresented: Binding(get: { daUnire != nil }, set: { if !$0 { daUnire = nil } }), presenting: daUnire) { lette in
            Button("È di un altro datore") { usa(cu.filter { !$0.punti.isEmpty } + lette) }
            Button("Prende il posto dell'altra", role: .destructive) { usa(lette) }
            Button("Annulla", role: .cancel) {}
        } message: { _ in Text("Redditi \(String(stato.anno)). Se hai cambiato lavoro servono tutte e due.") }
        .onAppear { cu = p.dati.cu; pronto = true }
        .salvaConCalma(cu) { if pronto, cu != stato.prospetto.dati.cu { stato.cambia { $0.cu = cu } } }
    }

    private func sbagliati(_ p: Prospetto) -> Set<Int> {
        switch p.statoCU {
        case .daCompletare(let punti), .nonTorna(let punti): Set(punti)
        default: []
        }
    }

    // MARK: Testata

    @ViewBuilder private func testata(_ p: Prospetto) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch p.statoCU {
            case .manca:
                Text("Dove la trovo?").font(.title3.bold())
                Text("Te la dà il datore di lavoro entro il \(Fisco.giorno(.cu, anno: stato.anno)?.formatted(Date.stile.day().month(.wide)) ?? "16 marzo"), spesso in PDF insieme alla busta paga. È anche nel cassetto fiscale, sul sito dell'Agenzia delle Entrate.").foregroundStyle(Tinta.secondario)
                if cu.isEmpty {
                    Button { scegliFile = true } label: { Label("Leggi il PDF", systemImage: "doc.viewfinder").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).controlSize(.large)
                    Button { cu = [CU()] } label: { Text("Copio i numeri a mano").frame(maxWidth: .infinity) }.buttonStyle(.bordered).controlSize(.large)
                    Text("Prendo solo le cifre: nomi e codici fiscali non li leggo. Il PDF non viene conservato.").font(.footnote).foregroundStyle(Tinta.secondario)
                } else { Text("Le caselle sono disegnate come sulla carta: il titolo in maiuscolo è stampato a sinistra, il numero piccolo dentro la casella. Quelle vuote lasciale vuote.").foregroundStyle(Tinta.secondario) }
            case .daCompletare(let punti):
                stato("questionmark.circle.fill", Tinta.secondario, String(localized: "Mancano dei numeri"))
                Text("Guarda \(elenco(punti)). Mi servono per controllare di aver capito bene la CU.").foregroundStyle(Tinta.secondario)
            case .nonTorna(let punti):
                stato("exclamationmark.triangle.fill", Tinta.avviso, String(localized: "I conti non tornano"))
                Text(confronto(punti, p)).foregroundStyle(Tinta.secondario)
            case .torna:
                stato("checkmark.circle.fill", Tinta.entrate, String(localized: "I conti tornano"))
                Text("Da questi numeri ritrovo le tasse calcolate dal tuo datore: posso usarli per la stima.").foregroundStyle(Tinta.secondario)
                if let primo = p.nonCoperto.first { Text("Però il calcolo non comprende \(primo), quindi non ti do il risultato.").foregroundStyle(Tinta.secondario) }
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
    }

    private func stato(_ icona: String, _ colore: Color, _ testo: String) -> some View {
        Label { Text(testo).foregroundStyle(.primary) } icon: { Image(systemName: icona).foregroundStyle(colore) }.font(.title3.bold())
    }

    private func elenco(_ punti: [Int]) -> String {
        punti.count == 1 ? String(localized: "il punto \(punti[0])") : String(localized: "i punti \(punti.map(String.init).formatted(.list(type: .and)))")
    }

    /// "Al punto 361 c'è scritto 5.520 €, a me viene 8.750 €."
    private func confronto(_ punti: [Int], _ p: Prospetto) -> String {
        let r = CertificazioneUnica.usate(p.dati.cu).flatMap { CertificazioneUnica.riscontri($0, anno: p.legge, regole: p.regole) }.first { !$0.torna }
        let primo = r.map { String(localized: "Al punto \($0.punto) c'è \($0.scritto.euroInteri), a me viene \($0.calcolato.euroInteri).") + " " } ?? ""
        return primo + String(localized: "Controlla di aver copiato bene i punti 1, 2, 6 e \(elenco(punti)). Finché non torna non ti mostro il risultato.")
    }

    // MARK: PDF

    private func leggi(_ url: URL) {
        let accesso = url.startAccessingSecurityScopedResource()
        defer { if accesso { url.stopAccessingSecurityScopedResource() } }
        guard let dati = try? FoglioDiCalcolo.dati(di: url), let pdf = PDFDocument(data: dati), !pdf.isLocked else { return messaggio = String(localized: "Non riesco ad aprire il PDF.") }
        let l = CertificazioneUnica.leggi(pdf)
        guard !l.cu.isEmpty else { return messaggio = String(localized: "In questo PDF non trovo i numeri della CU. Se è una fotografia o una scansione, copiali a mano.") }
        // una CU di un altro anno va nel suo anno
        let altroAnno = l.anno.flatMap { $0 != stato.anno && (2024...Date().anno).contains($0) ? $0 : nil }
        if let altroAnno { stato.anno = altroAnno; cu = stato.prospetto.dati.cu }
        // con due datori i PDF sono due: il secondo non deve cancellare il primo
        guard let nuove = CertificazioneUnica.rilette(cu, con: l.cu) else { return daUnire = l.cu }
        usa(nuove)
        if let altroAnno { messaggio = String(localized: "È la CU dei redditi \(String(altroAnno)): l'ho messa in quell'anno.") }
        else if stato.prospetto.statoCU != .torna { messaggio = String(localized: "L'ho letta, ma i conti non tornano: controlla i numeri che ti mostro.") }
    }

    private func usa(_ nuove: [CU]) {
        cu = nuove
        stato.cambia { $0.cu = nuove }
    }
}

/// I numeri di una CU, nell'ordine e con i titoli del modello.
private struct ModuloCU: View {
    @Binding var cu: CU
    let titolo: String?
    let conAltre: Bool
    /// Non è la prima di quelle che si sommano: i suoi giorni possono essere già contati.
    let dopoUnAltra: Bool
    let sbagliati: Set<Int>
    let regole: Regole730
    let elimina: () -> Void
    @State private var chiediElimina = false
    @State private var mostraAltri = false

    /// Titolo stampato a sinistra sul modello, e i punti che servono di quella parte.
    private static let sezioni: [(LocalizedStringKey, [Int])] = [
        ("Redditi", [1, 2, 6]),
        ("Ritenute", [21, 22, 26, 27, 29]),
        ("Detrazioni e crediti", [361, 367, 368, 374, 375, 390, 391]),
        ("Somma che non concorre alla formazione del reddito", [718, 719, 721, 724, 725]),
    ]
    private static let rari = [121, 122, 124, 341, 342, 343, 344, 345, 346, 362, 370, 371, 411, 412, 413, 463, 531, 532, 571, 572, 573, 576, 578, 579, 665, 666, 667, 669, 702, 704, 3, 4, 5, 652]
    /// Tutto ciò che è stato letto dal PDF si deve poter vedere e correggere, anche un punto rarissimo.
    @State private var altri: [Int] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let titolo {
                HStack {
                    Text(titolo).font(.headline)
                    Spacer()
                    Button(role: .destructive) { chiediElimina = true } label: { Text("Elimina").frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle()) }.font(.subheadline)
                }
                .padding(.vertical, -10)
                .confirmationDialog("Eliminare questa CU?", isPresented: $chiediElimina, titleVisibility: .visible) { Button("Elimina", role: .destructive, action: elimina) }
            }
            if conAltre { SiNo(domanda: "Comprende già gli stipendi degli altri datori?", valore: $cu.comprendeAltre) }
            if dopoUnAltra {
                SiNo(domanda: "Negli stessi giorni lavoravi anche per un altro datore?", valore: $cu.insieme)
                if cu.insieme == true { CampoNumero(titolo: "Per quanti giorni", unita: "", valore: $cu.giorniInsieme) }
            }
            ForEach(Array(Self.sezioni.enumerated()), id: \.offset) { _, s in sezione(s.0, s.1) }
            DisclosureGroup(isExpanded: $mostraAltri) {
                sezione("Solo se sono compilati", altri).padding(.top, 8)
            } label: { Text("Altri punti, se nella tua CU sono compilati").font(.subheadline) }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear {
            let principali = Set(Self.sezioni.flatMap(\.1))
            altri = Self.rari + cu.punti.keys.filter { !principali.contains($0) && !Self.rari.contains($0) }.sorted()
            mostraAltri = altri.contains { cu[$0] > 0 && ![14, 369].contains($0) }   // questi due li ha ogni CU e non servono al calcolo
        }
    }

    private func sezione(_ nome: LocalizedStringKey, _ punti: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(nome).font(.footnote.weight(.semibold)).textCase(.uppercase).foregroundStyle(Tinta.secondario).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10, alignment: .bottom)], alignment: .leading, spacing: 12) {
                ForEach(punti, id: \.self) { p in CasellaCU(punto: p, nome: Self.nome(p, regole), sbagliata: sbagliati.contains(p), valore: $cu[p]) }
            }
        }
    }

    private static func nome(_ p: Int, _ regole: Regole730) -> String {
        switch p {
        case 1: String(localized: "Reddito, tempo indeterminato")
        case 2: String(localized: "Reddito, tempo determinato")
        case 6: String(localized: "Giorni di lavoro")
        case 341, 343, 345, 347, 349, 351: String(localized: "Oneri detraibili: codice")
        case 342, 344, 346, 348, 350, 352: String(localized: "Oneri detraibili: importo")
        case 12, 13: String(localized: "Altri redditi")
        case 370: String(localized: "Detrazione per l'affitto")
        case 374: String(localized: "Totale detrazioni")
        case 375: String(localized: "Imposta netta")
        case 376: String(localized: "Imposte pagate all'estero")
        case 383, 384, 385: String(localized: "Comparto sicurezza")
        case 456, 457: String(localized: "Lavoro da frontaliere")
        case 463: String(localized: "Redditi esenti")
        case 531, 532: String(localized: "Redditi di altri datori già compresi")
        case 571, 591: String(localized: "Premi di risultato: tipo di limite")
        case 572, 592: String(localized: "Premi a imposta sostitutiva")
        case 573, 593: String(localized: "Premi: benefit")
        case 576, 596: String(localized: "Premi: imposta sostitutiva")
        case 578, 598: String(localized: "Premi a tassazione ordinaria")
        case 579, 599: String(localized: "Premi: benefit a tassazione ordinaria")
        case 702: String(localized: "Spese rimborsate: codice")
        case 704: String(localized: "Spese rimborsate: importo")
        case 3: String(localized: "Redditi di pensione")
        case 5: String(localized: "Assegni del coniuge")
        case 652: String(localized: "Mance a imposta sostitutiva")
        default: Regole730.tradotto(regole.punto(p)?.nome ?? "")
        }
    }
}

/// Una casella come sul modello: numero del punto piccolo in alto a sinistra, bordo tratteggiato, valore a destra.
private struct CasellaCU: View {
    let punto: Int
    let nome: String
    let sbagliata: Bool
    @Binding var valore: Decimal
    @State private var testo = ""
    @FocusState private var scrivo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(nome).font(.caption).foregroundStyle(Tinta.secondario).lineLimit(3)
            TextField("", text: $testo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).font(.body.monospacedDigit()).focused($scrivo)
                .padding(.top, 14).padding(.bottom, 6).padding(.horizontal, 8)
                .overlay(alignment: .topLeading) { Text(verbatim: "\(punto)").font(.caption2).foregroundStyle(sbagliata ? AnyShapeStyle(Tinta.avviso) : AnyShapeStyle(Tinta.secondario)).padding(4).accessibilityHidden(true) }
                .background(RoundedRectangle(cornerRadius: 3).strokeBorder(sbagliata ? AnyShapeStyle(Tinta.avviso) : AnyShapeStyle(.secondary.opacity(0.6)), style: StrokeStyle(lineWidth: sbagliata ? 1.5 : 1, dash: sbagliata ? [] : [3, 2])))
                .contentShape(Rectangle())
                .onTapGesture { scrivo = true }
                .accessibilityLabel(Text("Punto \(punto), \(nome)"))
        }
        .onAppear(perform: mostra)
        .onChange(of: valore) { if !scrivo { mostra() } }
        // il valore segue ciò che si scrive: chi esce senza chiudere la tastiera non perde l'ultima cifra
        .onChange(of: testo) { if scrivo { valore = CertificazioneUnica.scritto(testo) ?? 0 } }
        .onChange(of: scrivo) { mostra() }
    }

    /// Mentre si scrive niente punti delle migliaia: togliendo una cifra diventerebbero decimali.
    private func mostra() { testo = valore == 0 ? "" : valore.formatted(.number.precision(.fractionLength(0...2)).grouping(scrivo ? .never : .automatic).locale(localeIT)) }
}
