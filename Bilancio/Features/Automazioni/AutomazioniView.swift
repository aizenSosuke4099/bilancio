import CryptoKit
import SwiftUI
import SwiftData

/// Ciò che si prepara una volta in iOS perché Bilancio faccia da solo, con accanto se sta funzionando davvero.
struct AutomazioniView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var fase
    @State private var domande: [(nome: String, conti: [Conto])] = []
    @State private var carte: [(nome: String, conto: Conto)] = []
    @State private var conti: [Conto] = []
    /// Quando ognuna ha funzionato l'ultima volta; si rilegge quando arriva un pagamento e quando si torna nell'app.
    @State private var stati: [Automazione: StatoAutomazione] = [:]

    var body: some View {
        List {
            ForEach(domande, id: \.nome) { d in domanda(d) }
            Section {
                riga(.scontrino)
                riga(.aggiorna)
            } footer: {
                Text("Si preparano una volta sola. Poi a te restano solo gli scontrini.").foregroundStyle(Tinta.secondario)
            }
            Section {
                riga(.wallet)
                if #available(iOS 27, *) { riga(.notifica) }
            } header: {
                Text("Carte che non si collegano")
            } footer: {
                Text("La spesa conta subito. Quando arriva l'estratto resta una sola, e un pagamento rifiutato si toglie da solo.").foregroundStyle(Tinta.secondario)
            }
            if !carte.isEmpty {
                Section {
                    ForEach(carte, id: \.nome) { c in
                        Picker(selection: Binding(get: { c.conto.persistentModelID }, set: { id in cambia(c.nome, id) })) {
                            ForEach(conti) { Text($0.nome).tag($0.persistentModelID) }
                        } label: {
                            Text(c.nome.isEmpty ? String(localized: "Senza nome") : c.nome)
                        }
                    }
                } header: {
                    Text("Carte di Wallet")
                } footer: {
                    Text("A sinistra il nome che dà Wallet, a destra il conto da cui escono i soldi.").foregroundStyle(Tinta.secondario)
                }
            }
        }
        .navigationTitle("Automazioni")
        .navigationBarTitleDisplayMode(.inline)
        .ricalcola(quando: fase) {
            domande = Pagamenti.carteDaAssegnare(in: context)
            conti = Pagamenti.conti(in: context)
            carte = conti.flatMap { c in c.nomiWallet.map { ($0, c) } }
            stati = Dictionary(uniqueKeysWithValues: Automazione.tutte.map { ($0, StatoAutomazione($0)) })
        }
    }

    private func riga(_ a: Automazione) -> some View {
        Apri { GuidaAutomazione(automazione: a) } label: { RigaAutomazione(automazione: a, stato: stati[a] ?? StatoAutomazione(a)) }
    }

    /// Un tocco, una volta per carta.
    private func domanda(_ d: (nome: String, conti: [Conto])) -> some View {
        Section {
            ForEach(d.conti) { c in
                Button { Pagamenti.assegna(d.nome, a: c, in: context) } label: { Label { Text(c.nome).foregroundStyle(Color.primary) } icon: { Image(systemName: c.tipo.icona) } }
            }
            Button { Pagamenti.assegna(d.nome, a: nil, in: context) } label: { Label("Aggiungila come carta nuova", systemImage: "plus") }
        } header: {
            Text(d.nome.isEmpty ? "Da quale conto escono?" : "Di quale conto è «\(d.nome)»?").font(.headline).foregroundStyle(Color.primary).textCase(nil)
        } footer: {
            Text(d.nome.isEmpty ? "I pagamenti arrivano senza il nome della carta. Contano già: scegli il conto e non te lo chiedo più."
                                : "È il nome che arriva coi suoi pagamenti. Contano già: scegli il conto e non te lo chiedo più.").foregroundStyle(Tinta.secondario)
        }
    }

    private func cambia(_ nome: String, _ id: PersistentIdentifier) {
        guard let c = conti.first(where: { $0.persistentModelID == id }) else { return }
        Pagamenti.assegna(nome, a: c, in: context)
    }
}

/// Mai usata, a posto, o arrivata male.
private struct StatoAutomazione {
    let testo: String
    let ultima: Date?
    var male = false

    init(_ a: Automazione) {
        ultima = a.ultima
        guard let ultima else {
            testo = switch a {
            case .scontrino: String(localized: "Mai usato")
            case .aggiorna: String(localized: "Mai partito")
            case .wallet, .notifica: String(localized: "Mai arrivato niente")
            }
            return
        }
        let ora = ultima.formatted(Date.stile.hour().minute())
        let quando = calendario.isDateInToday(ultima) ? String(localized: "oggi alle \(ora)") : calendario.isDateInYesterday(ultima) ? String(localized: "ieri alle \(ora)") : String(localized: "il \(ultima.giornoMese)").eliso
        if a == .wallet, Automazione.campiVuoti {
            testo = String(localized: "Arrivato \(quando) senza importo: controlla i campi del comando")
            male = true
            return
        }
        if a == .wallet, Automazione.provata == ultima { testo = String(localized: "Provato \(quando): aspetto il primo pagamento"); return }
        testo = switch a {
        case .scontrino: String(localized: "Usato \(quando)")
        case .aggiorna: String(localized: "Partito \(quando)")
        case .wallet, .notifica: String(localized: "Ultimo arrivato \(quando)")
        }
    }
}

private struct RigaAutomazione: View {
    let automazione: Automazione
    let stato: StatoAutomazione
    @Environment(\.dynamicTypeSize) private var carattere

    var body: some View {
        HStack(spacing: 12) {
            if !carattere.isAccessibilitySize { Image(systemName: automazione.icona).font(.title3).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(automazione.titolo).font(.headline)
                RigaStato(stato: stato).font(.subheadline)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct RigaStato: View {
    let stato: StatoAutomazione

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if stato.ultima != nil {
                Image(systemName: stato.male ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(stato.male ? Tinta.avviso : Tinta.entrate).accessibilityHidden(true)
            }
            Text(stato.testo).foregroundStyle(stato.ultima == nil ? Tinta.secondario : Color.primary)
        }
    }
}

/// Il comando già pronto, se c'è, e i passi per farlo a mano, coi nomi che i menu hanno in iOS 27.
private struct GuidaAutomazione: View {
    let automazione: Automazione
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var fase
    @State private var stato: StatoAutomazione?
    @State private var pronto: URL?

    var body: some View {
        List {
            Section {
                Text(automazione.aCosaServe)
                RigaStato(stato: stato ?? StatoAutomazione(automazione))
            }
            if let pronto {
                Section {
                    ShareLink(item: pronto) { Label("Aggiungi il comando già pronto", systemImage: "plus.circle.fill").font(.headline) }
                    passi(automazione.passiPronti)
                } footer: {
                    Text("Dentro i campi sono già collegati. L'automazione la aggiungi tu, perché iOS vuole così.").foregroundStyle(Tinta.secondario)
                }
            }
            Section {
                if pronto == nil { passi(automazione.passi) } else { DisclosureGroup("Oppure fallo a mano") { passi(automazione.passi) } }
            } footer: {
                Text(automazione.nota).foregroundStyle(Tinta.secondario)
            }
            if automazione != .scontrino, let url = URL(string: "shortcuts://") {
                Section { Button { openURL(url) } label: { Label("Apri Comandi Rapidi", systemImage: "arrow.up.forward.app") } }
            }
        }
        .navigationTitle(automazione.titolo)
        .navigationBarTitleDisplayMode(.inline)
        // mentre si prova, l'ora deve comparire da sola
        .ricalcola(quando: fase) { stato = StatoAutomazione(automazione) }
        .onAppear { if pronto == nil { pronto = automazione.pronto } }
    }

    private func passi(_ elenco: [LocalizedStringKey]) -> some View {
        ForEach(Array(elenco.enumerated()), id: \.offset) { i, passo in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(i + 1)").font(.headline).monospacedDigit().foregroundStyle(.tint).frame(minWidth: 18, alignment: .trailing)
                Text(passo)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
    }
}

private extension Automazione {
    static let tutte: [Automazione] = [.scontrino, .aggiorna, .wallet, .notifica]

    /// Il comando con dentro la sua automazione, firmato da chi ha installato l'app (`strumenti/comandi.py`). Il nome del file diventa quello del comando.
    var pronto: URL? {
        guard let file = Bundle.main.url(forResource: rawValue, withExtension: "shortcut") else { return nil }
        let nome = switch self {
        case .wallet: String(localized: "Pagamenti con Apple Pay")
        case .notifica: String(localized: "Acquisti dalle notifiche")
        default: String(localized: "Aggiorna Bilancio")
        }
        let copia = FileManager.default.temporaryDirectory.appending(path: nome + ".shortcut")
        try? FileManager.default.removeItem(at: copia)
        return (try? FileManager.default.copyItem(at: file, to: copia)) == nil ? nil : copia
    }

    var icona: String {
        switch self {
        case .scontrino: "doc.viewfinder"
        case .aggiorna: "arrow.clockwise"
        case .wallet: "wallet.bifold"
        case .notifica: "bell.badge"
        }
    }

    var titolo: LocalizedStringKey {
        switch self {
        case .scontrino: "Scontrino col tasto Azione"
        case .aggiorna: "Aggiornamento da solo"
        case .wallet: "Pagamenti con Apple Pay"
        case .notifica: "Acquisti dalle notifiche"
        }
    }

    var aCosaServe: LocalizedStringKey {
        switch self {
        case .scontrino: "Tieni premuto il tasto e si apre la fotocamera, pronta per lo scontrino."
        case .aggiorna: "Ogni volta che apri un'app che usi tutti i giorni, Bilancio legge le tue banche senza aprirsi."
        case .wallet: "Paghi con il telefono e la spesa è già qui, anche se la carta non si può collegare."
        case .notifica: "Se l'app della carta ti avvisa a ogni acquisto, Bilancio legge quell'avviso: così vede anche ciò che compri in rete."
        }
    }

    // i nomi in grassetto sono quelli dei menu italiani di iOS 27.3 (Impostazioni e Comandi Rapidi)
    var passi: [LocalizedStringKey] {
        switch self {
        case .scontrino: ["Apri **Impostazioni** e tocca **Tasto Azione**.",
                          "Scorri fino a **Comando rapido** e tocca **Scegli un comando rapido…**",
                          "Cerca Bilancio e scegli **Fotografa scontrino**."]
        case .aggiorna: ["In **Comandi Rapidi** tocca **+**, poi **Modifica**. Sotto **Cerca** tocca **Automazioni** e scegli **App**.",
                         "Nel blocco che compare tocca **App** e scegli un'app che apri ogni giorno. Lascia **Aperta**.",
                         "Tocca **Cerca** e aggiungi **Aggiorna Bilancio**."]
        // prima il blocco dell'automazione: solo dopo si può scegliere «Transazione» o «Notifica». «Input comando rapido» non le ha dentro
        case .wallet: ["In **Comandi Rapidi** tocca **+**, poi **Modifica**.",
                       "Sotto **Cerca** tocca **Automazioni** e scegli **Wallet**.",
                       "Tocca **Cerca** e aggiungi **Registra pagamento**.",
                       "Tocca **0**, poi **Seleziona variabile** e **Transazione**. Ritocca la parola azzurra e scegli **Importo**.",
                       "Fai lo stesso con **Esercente** e con **Carta**: lì scegli **Esercente** e **Carta o biglietto**.",
                       "Fai il primo pagamento a telefono sbloccato: iOS può chiederti il permesso."]
        case .notifica: ["Nell'app della carta accendi l'avviso per ogni spesa.",
                         "In **Comandi Rapidi** tocca **+**, poi **Modifica**. Sotto **Cerca** tocca **Automazioni** e scegli **Notifica**.",
                         "Nel blocco che compare tocca **App** e scegli l'app della carta.",
                         "Tocca **Cerca** e aggiungi **Registra pagamento da notifica**.",
                         "Tocca **Titolo**, poi **Seleziona variabile** e **Notifica**. Ritocca la parola azzurra e scegli **Titolo**. Fai lo stesso con **Sottotitolo** e **Corpo**.",
                         "In **Carta** scrivi come la chiami tu: la prima volta ti chiedo a quale conto corrisponde."]
        }
    }

    /// Col comando già pronto resta da aggiungere l'automazione: una arrivata nel file sarebbe spenta. Il triangolo dà il permesso adesso, a telefono sbloccato.
    var passiPronti: [LocalizedStringKey] {
        let blocco: [LocalizedStringKey] = switch self {
        case .wallet: ["Tocca **Cerca**, poi **Automazioni**, e scegli **Wallet**."]
        case .notifica: ["Tocca **Cerca**, poi **Automazioni**, e scegli **Notifica**.", "Nel blocco che compare tocca **App** e scegli l'app della carta."]
        default: ["Tocca **Cerca**, poi **Automazioni**, e scegli **App**.", "Nel blocco che compare tocca **App** e scegli un'app che apri ogni giorno. Lascia **Aperta**."]
        }
        return ["Tocca qui sopra e scegli **Comandi Rapidi**.", "Tocca **Aggiungi comando rapido**, poi **Modifica**."] + blocco + ["Tocca il triangolo in basso a destra e scegli **Consenti**."]
    }

    var nota: LocalizedStringKey {
        switch self {
        case .scontrino: "Puoi fotografarne più di uno di fila. L'addebito della carta lo collego io quando arriva."
        case .aggiorna: "Le banche si leggono al massimo ogni 6 ore: senza di te davanti non concedono di più. Quando apri Bilancio si aggiorna comunque."
        case .wallet: "Alla fine si legge: Registra **Importo** EUR da **Esercente** con **Carta o biglietto**. Vale per i pagamenti in negozio: quelli in rete e con la carta fisica arrivano con l'estratto, o dalle notifiche."
        case .notifica: "Codici, saldi e pubblicità si scartano. Se la stessa spesa arriva anche da Wallet ne resta una. Serve solo per le carte che non si collegano: le banche collegate mandano già tutto."
        }
    }
}

#if DEBUG
extension AutomazioniView {
    /// Per strumenti/fotografa.sh: "guida:wallet", oppure "domanda" (Wallet ha appena passato una carta mai vista).
    static func schermata(_ nome: String, in context: ModelContext) -> AnyView? {
        if nome.hasPrefix("guida:"), let a = Automazione(rawValue: String(nome.dropFirst(6))) { return AnyView(NavigationStack { GuidaAutomazione(automazione: a) }) }
        let cartella = FileManager.default.temporaryDirectory.appending(path: "casella")
        guard nome == "domanda", let k = try? Casella.Privata(), (try? Casella.scrivi(k.publicKey, in: cartella)) != nil else { return nil }
        for (fa, importo, chi) in [(3_600.0, 12.5, "Bar Sport"), (90_000, 41.9, "Esselunga")] {
            try? Casella.deposita(PagamentoGrezzo(ricevutoIl: Date().addingTimeInterval(-fa), fonte: .wallet, importo: importo, valuta: "EUR", esercente: chi, carta: "Carta Blu"), in: cartella)
        }
        Pagamenti.svuota(cartella, con: k, in: context)
        Automazione.aggiorna.ultima = Date().addingTimeInterval(-90_000)
        if let c = Pagamenti.conti(in: context).first { c.nomiWallet = ["Carta di debito"] }
        return AnyView(NavigationStack { AutomazioniView().destinazioni() })
    }
}
#endif
