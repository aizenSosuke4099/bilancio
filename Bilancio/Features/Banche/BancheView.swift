import SwiftUI
import SwiftData
import UIKit
import AuthenticationServices
import SafariServices
import UniformTypeIdentifiers

/// Banche collegate con Enable Banking: collegamenti, stato di ogni conto, chiave.
/// Si apre dalla scheda Altro (niente NavigationStack proprio).
struct BancheView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \ConnessioneBanca.scadenza) private var connessioni: [ConnessioneBanca]
    @Query(sort: \Conto.ordine) private var conti: [Conto]

    @State private var applicationId = CredenzialiEnableBanking.applicationId ?? ""
    @State private var chiavePresente = CredenzialiEnableBanking.chiavePrivata != nil
    @State private var importaChiave = false
    @State private var rimuoviChiave = false
    @State private var messaggio: String?
    @State private var collega: RichiestaCollegamento?
    @State private var daEliminare: ConnessioneBanca?
    /// La prima volta la guida è già aperta: senza, qui ci sono solo parole mai viste.
    @State private var guida = false

    /// nil = quello scritto non è un Application ID (è un UUID, lo stesso che dà il nome al file .pem).
    private var idValido: String? {
        let t = applicationId.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ".pem", with: "")
        return UUID(uuidString: t) == nil ? nil : t
    }
    private var configurato: Bool { idValido != nil && chiavePresente }

    var body: some View {
        List {
            if configurato { collegamenti } else {
                if !connessioni.isEmpty {
                    Label("Le banche sono ferme: manca la chiave. Rimettila qui sotto e i movimenti riprendono da dove erano.", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline).foregroundStyle(Tinta.spese)
                }
                configurazione
            }
            Section {
                NavigationLink(value: Destinazione.importa) { Label("Importa un estratto conto", systemImage: "doc.text") }
            } footer: {
                Text("Per le carte e le banche che non si possono collegare.").foregroundStyle(Tinta.secondario)
            }
            if configurato { configurazione }
        }
        .navigationTitle("Banche collegate")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { guida = guida || (!configurato && connessioni.isEmpty) }
        .fileImporter(isPresented: $importaChiave, allowedContentTypes: [UTType(filenameExtension: "pem"), .plainText, .data].compactMap { $0 }) { esito in
            if case .success(let url) = esito { leggiChiave(da: url) }
        }
        .sheet(item: $collega) { CollegaBancaView(rinnovata: $0.rinnovata) }
        .confirmationDialog("Eliminare il collegamento?", isPresented: Binding(get: { daEliminare != nil }, set: { if !$0 { daEliminare = nil } }), titleVisibility: .visible) {
            Button("Elimina collegamento", role: .destructive) { if let c = daEliminare { elimina(c) } }
        } message: {
            Text("I movimenti già arrivati restano, quelli nuovi non arrivano più.")
        }
        .confirmationDialog("Rimuovere la chiave?", isPresented: $rimuoviChiave, titleVisibility: .visible) {
            Button("Rimuovi chiave", role: .destructive) {
                CredenzialiEnableBanking.chiavePrivata = nil
                chiavePresente = false
            }
        } message: {
            Text("Le banche si fermano. Per rimetterla serve il file .pem, che non si può scaricare di nuovo.")
        }
        .alert("Enable Banking", isPresented: Binding(get: { messaggio != nil }, set: { if !$0 { messaggio = nil } })) {
            Button("OK") {}
        } message: { Text(messaggio ?? "") }
    }

    // MARK: Collegamenti

    @ViewBuilder private var collegamenti: some View {
        ForEach(connessioni) { c in
            Section {
                let suoi = conti.filter { $0.ebAccountUid.map(c.accountUids.contains) ?? false }
                ForEach(suoi) { conto in
                    NavigationLink(value: Destinazione.movimenti(FiltroMovimenti(titolo: conto.nome, da: .distantPast, a: .distantFuture, conto: conto.persistentModelID))) { rigaConto(conto, di: c) }
                }
                if suoi.isEmpty { Text("Nessun conto importato").foregroundStyle(Tinta.secondario) }
                if daRinnovare(c) { Button("Rinnova il collegamento", systemImage: "arrow.clockwise") { collega = RichiestaCollegamento(rinnovata: c) }.bold() }
            } header: {
                HStack {
                    Text(c.banca).font(.headline).foregroundStyle(.primary)
                    Spacer()
                    scadenza(c).font(.caption)
                    Menu {
                        Button("Rinnova", systemImage: "arrow.clockwise") { collega = RichiestaCollegamento(rinnovata: c) }
                        Button("Elimina collegamento", systemImage: "trash", role: .destructive) { daEliminare = c }
                    } label: { Image(systemName: "ellipsis.circle").font(.body).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel("Altre azioni per \(c.banca)") }
                        .padding(.vertical, -12).padding(.trailing, -11)
                }
                .textCase(nil)
            }
        }
        Section {
            if let frase = Sincronizzazione.stato.frase {
                HStack(spacing: 10) { ProgressView(); Text(frase) }
            } else if !connessioni.isEmpty {
                Button("Aggiorna adesso", systemImage: "arrow.triangle.2.circlepath") { Task { await Sincronizzazione.sincronizzaOra(in: context) } }
            }
            Button("Collega una banca", systemImage: "plus.circle") { collega = RichiestaCollegamento() }
        } footer: {
            if !connessioni.isEmpty { Text("I movimenti arrivano da soli quando apri l'app, al massimo ogni 30 minuti.").foregroundStyle(Tinta.secondario) }
        }
    }

    private func rigaConto(_ conto: Conto, di c: ConnessioneBanca) -> some View {
        // `stato.frase` cambia quando una lettura finisce: rilegge anche i problemi
        let problema = Sincronizzazione.stato.frase == nil ? Sincronizzazione.problema(c, conto) : nil
        return VStack(alignment: .leading, spacing: 3) {
            Text(conto.nome)
            if let problema {
                Label(problema.frase, systemImage: "exclamationmark.triangle.fill").labelStyle(EtichettaStretta()).font(.caption).foregroundStyle(problema.azione == .salta ? Tinta.secondario : Tinta.spese)
            }
            Text(dettaglio(conto)).font(.caption).foregroundStyle(Tinta.secondario)
        }
    }

    /// "Dal 3 gen 2025, aggiornato 10 minuti fa"
    private func dettaglio(_ conto: Conto) -> String {
        guard let sync = conto.ultimaSync else { return String(localized: "Mai aggiornato") }
        let id = conto.persistentModelID
        var primo = FetchDescriptor<Movimento>(predicate: #Predicate { $0.conto?.persistentModelID == id }, sortBy: [SortDescriptor(\.data)])
        primo.fetchLimit = 1
        guard let dal = (try? context.fetch(primo))?.first?.data else { return String(localized: "Nessun movimento, aggiornato \(sync.daQuanto)") }
        return String(localized: "Movimenti dal \(dal.breve), aggiornato \(sync.daQuanto)")
    }

    private func daRinnovare(_ c: ConnessioneBanca) -> Bool { Abbinamento.giorni(da: Date(), a: c.scadenza) <= 7 }

    private func scadenza(_ c: ConnessioneBanca) -> some View {
        let giorni = Abbinamento.giorni(da: Date(), a: c.scadenza)
        return Group {
            if c.scadenza <= Date() { Label("Scaduto", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tinta.spese) }
            else if giorni == 0 { Text("Scade oggi").foregroundStyle(Tinta.avviso) }
            else if giorni == 1 { Text("Scade domani").foregroundStyle(Tinta.avviso) }
            else { Text("Scade tra \(giorni) giorni").foregroundStyle(giorni <= 7 ? Tinta.avviso : Tinta.secondario) }
        }
    }

    private func elimina(_ c: ConnessioneBanca) {
        let id = c.sessionId, rimaste = connessioni.filter { $0 !== c }
        Collegamento.elimina(c, in: context)
        try? context.save()
        Task {
            try? await EnableBanking.eliminaSessione(id)
            await Sincronizzazione.programmaNotificheScadenza(rimaste)
        }
    }

    // MARK: Configurazione

    private var configurazione: some View {
        Section {
            DisclosureGroup("Come si configura", isExpanded: $guida) {
                VStack(alignment: .leading, spacing: 8) {
                    passo(1, "Registrati gratis su enablebanking.com ed entra nel Control Panel.")
                    passo(2, "In «API applications» crea una nuova applicazione scegliendo l'ambiente **Production** (non Sandbox).")
                    passo(3, "Come redirect URL inserisci esattamente: \(EnableBanking.indirizzoRitorno)")
                    // con gli appunti condivisi arriva anche sul Mac, dove di solito si fa il resto
                    Button("Copia l'indirizzo", systemImage: "doc.on.doc") { UIPasteboard.general.string = EnableBanking.indirizzoRitorno }
                        .buttonStyle(.borderless).padding(.leading, 28).frame(minHeight: 44)
                    passo(4, "Genera la chiave durante la creazione e scarica il file .pem con la chiave privata: non si può riscaricare, conservalo.")
                    passo(5, "Importa qui sotto il file .pem: il suo nome è l'Application ID.")
                    passo(6, "Nel Control Panel premi «Activate by linking accounts» e collega i tuoi conti: l'applicazione passa in modalità limitata, gratuita per uso personale, e legge solo i conti collegati.")
                    passo(7, "Torna qui e premi «Collega una banca» per ognuna. Il consenso dura di solito 180 giorni, poi va rinnovato: l'app te lo ricorda.")
                }
                .font(.subheadline)
                .padding(.vertical, 4)
            }
            LabeledContent {
                Text(chiavePresente ? "Presente" : "Manca").foregroundStyle(chiavePresente ? Tinta.entrate : Tinta.secondario)
            } label: { Label("Chiave privata", systemImage: "key") }
            Button("Importa il file .pem", systemImage: "doc") { importaChiave = true }
            LabeledContent("Oppure incollala") {
                PasteButton(payloadType: String.self) { testi in
                    // la chiave non deve restare negli appunti, né in quelli condivisi col Mac
                    if salvaChiave(testi.joined(separator: "\n")) { UIPasteboard.general.items = [] }
                }
                .buttonBorderShape(.capsule)
            }
            VStack(alignment: .leading, spacing: 4) {
                TextField("Application ID", text: $applicationId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.callout.monospaced())
                    .onChange(of: applicationId) { if let idValido { CredenzialiEnableBanking.applicationId = idValido } }
                if idValido == nil, !applicationId.isEmpty {
                    Text("Non è un Application ID: ha 36 caratteri ed è uguale al nome del file .pem.").font(.caption).foregroundStyle(Tinta.spese)
                }
            }
            if chiavePresente { Button("Rimuovi chiave", systemImage: "trash", role: .destructive) { rimuoviChiave = true } }
        } header: {
            Text("Configurazione")
        } footer: {
            Text("Chiave e Application ID restano nel Portachiavi di questo iPhone, fuori da ogni backup. Se togli il codice dell'iPhone, iOS li cancella.").foregroundStyle(Tinta.secondario)
        }
    }

    private func passo(_ n: Int, _ testo: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.caption.bold()).foregroundStyle(.white).frame(width: 20, height: 20).background(Color.accentColor, in: Circle())
            Text(testo).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func leggiChiave(da url: URL) {
        let accesso = url.startAccessingSecurityScopedResource()
        defer { if accesso { url.stopAccessingSecurityScopedResource() } }
        // una chiave è di poche righe: un file grande scelto per sbaglio non si carica nemmeno
        guard let byte = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, byte < 100_000, let testo = try? String(contentsOf: url, encoding: .utf8) else {
            messaggio = String(localized: "Non riesco a leggere il file.")
            return
        }
        guard salvaChiave(testo) else { return }
        // il file scaricato da Enable Banking si chiama <application id>.pem
        let nome = url.deletingPathExtension().lastPathComponent
        if UUID(uuidString: nome) != nil { applicationId = nome }
        FileDaFuori.eliminaCopia(url)
    }

    private func salvaChiave(_ pem: String) -> Bool {
        do {
            _ = try EnableBanking.chiaveRSA(pem: pem)
            CredenzialiEnableBanking.chiavePrivata = pem.trimmingCharacters(in: .whitespacesAndNewlines)
            CredenzialiEnableBanking.eliminaCopieChiave()
            CredenzialiEnableBanking.restringiAccesso()
            chiavePresente = true
            return true
        } catch {
            messaggio = error.localizedDescription
            return false
        }
    }
}

fileprivate struct RichiestaCollegamento: Identifiable {
    let id = UUID()
    /// nil = una banca nuova.
    var rinnovata: ConnessioneBanca?
}

// MARK: - Collegamento di una banca

/// Scelta della banca → consenso sul sito della banca → quale conto è quale, solo se non è già chiaro.
fileprivate struct CollegaBancaView: View {
    let rinnovata: ConnessioneBanca?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Query(sort: \Conto.ordine) private var conti: [Conto]

    /// Ciò che la banca ha appena dato.
    private struct Arrivo { let sessione: EnableBanking.Sessione; let banca: EnableBanking.ASPSP; let scadenza: Date; let valute: [String: String] }
    private enum Fase {
        case scelta
        case attesa(String)
        case abbinamento(Arrivo)
    }

    @State private var fase = Fase.scelta
    @State private var banche: [EnableBanking.ASPSP] = []
    @State private var caricando = true
    @State private var ricerca = ""
    @State private var errore: String?
    @State private var scelte: [String: Collegamento.Scelta] = [:]
    @State private var autenticazione = AutenticazioneWeb()
    /// Login lasciato a metà: chi ha un altro browser predefinito può non riuscire ad aprire l'app della banca.
    @State private var aMetà: EnableBanking.ASPSP?

    var body: some View {
        NavigationStack {
            Group {
                switch fase {
                case .scelta: scelta
                case .attesa(let testo): ProgressView(testo).multilineTextAlignment(.center).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .abbinamento(let a): abbinamento(a)
                }
            }
            .navigationTitle(rinnovata?.banca ?? String(localized: "Collega una banca"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            }
            .alert("Collegamento non riuscito", isPresented: Binding(get: { errore != nil }, set: { if !$0 { errore = nil } })) {
                if errore == EnableBanking.spiega("NO_ACCOUNTS_ADDED", .configura) {
                    Button("Apri il pannello") { fase = .scelta; openURL(EnableBanking.pannello) }
                    Button("Annulla", role: .cancel) { fase = .scelta }
                } else { Button("OK") { fase = .scelta } }
            } message: { Text(errore ?? "") }
            .alert("La banca ti ha detto di scaricare la sua app?", isPresented: Binding(get: { aMetà != nil }, set: { if !$0 { aMetà = nil } }), presenting: aMetà) { b in
                Button("Riprova con Safari") { Task { await avvia(b, storico: rinnovata == nil, conSafari: true) } }
                Button("No", role: .cancel) { chiudi() }
            } message: { _ in Text("Il browser predefinito dell'iPhone, per esempio Chrome, a volte non riesce ad aprirla. Safari sì.") }
        }
        .interactiveDismissDisabled()
        .task { await caricaBanche() }
        // la banca ha aperto la sua app e il ritorno è arrivato da Safari: chiude il login di sistema con quel ritorno
        .onReceive(NotificationCenter.default.publisher(for: .ritornoBanca)) { n in
            if let u = n.object as? URL { autenticazione.ritornoDaFuori(u) }
        }
    }

    private var scelta: some View {
        let filtrate = banche.filter { ricerca.isEmpty || $0.name.localizedCaseInsensitiveContains(ricerca) }
        return List {
            Section {
                ForEach(filtrate) { b in
                    Button { Task { await avvia(b, storico: rinnovata == nil) } } label: {
                        HStack(spacing: 12) {
                            LogoBanca(indirizzo: b.logo).frame(width: 28, height: 28)
                            Text(b.name).foregroundStyle(.primary)
                            if b.beta == true { Text("beta").font(.caption2).foregroundStyle(Tinta.secondario) }
                        }
                    }
                }
            } header: {
                if !banche.isEmpty, ricerca.isEmpty {
                    Group {
                        if let rinnovata { Text("«\(rinnovata.banca)» non c'è più con questo nome: cercala nell'elenco.") }
                        else { Text("La prima volta chiedo anche i movimenti più vecchi: per darli la banca può volere una seconda conferma.") }
                    }
                    .font(.footnote).textCase(nil)
                }
            }
        }
        .overlay {
            if banche.isEmpty {
                if caricando { ProgressView("Carico le banche…") }
                else { ContentUnavailableView("Nessuna banca", systemImage: "building.columns", description: Text("Controlla Application ID, chiave privata e connessione, poi riprova.").foregroundStyle(Tinta.secondario)) }
            }
        }
        .searchable(text: $ricerca, prompt: "Cerca la banca")
    }

    private func abbinamento(_ a: Arrivo) -> some View {
        Form {
            ForEach(a.sessione.accounts.filter { $0.uid != nil }) { c in
                let valuta = EnableBanking.valuta(c.currency)
                Section {
                    Picker("In Bilancio", selection: Binding(get: { scelte[c.uid!] ?? .nuovo }, set: { scelte[c.uid!] = $0 })) {
                        ForEach(conti.filter { $0.tipo != .contanti && !$0.archiviato && (valuta == nil || $0.valuta == valuta) }) { Text($0.nome).tag(Collegamento.Scelta.conto($0.persistentModelID)) }
                        Text("Nuovo conto").tag(Collegamento.Scelta.nuovo)
                        Text("Non importare").tag(Collegamento.Scelta.nonImportare)
                    }
                } header: {
                    Text(c.descrizione).textCase(nil)
                } footer: {
                    Text([c.iban, valuta].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(Tinta.secondario)
                }
            }
            Section {
                Button("Salva e scarica i movimenti") { salva(a) }.bold()
            } footer: {
                Text("Il collegamento vale fino al \(a.scadenza.breve).").foregroundStyle(Tinta.secondario)
            }
        }
        .menuLeggibili()
    }

    // MARK: Azioni

    private func caricaBanche() async {
        guard banche.isEmpty else { return }
        defer { caricando = false }
        do {
            banche = try await EnableBanking.banche(paese: rinnovata?.paese ?? "IT")
            if let nome = rinnovata?.banca, let b = banche.first(where: { $0.name == nome }) { await avvia(b, storico: false) }
        } catch {
            errore = error.localizedDescription
        }
    }

    /// `storico`: anche i movimenti più vecchi di 90 giorni.
    private func avvia(_ banca: EnableBanking.ASPSP, storico: Bool, conSafari: Bool = false) async {
        fase = .attesa(String(localized: "Apro la pagina di \(banca.name)…"))
        let richiesta = Date().addingTimeInterval(Collegamento.durata(banca)), stato = UUID().uuidString
        do {
            let url = try await EnableBanking.avviaAutorizzazione(banca: banca, validoFino: richiesta, storico: storico, state: stato)
            switch Collegamento.leggi(try await autenticazione.avvia(url: url, stato: stato, conSafari: conSafari), stato: stato, storico: storico) {
            case .annullato: chiudi()
            case .senzaStorico: await avvia(banca, storico: false, conSafari: conSafari)
            case .rifiutato(let codice): errore = String(localized: "La banca non ha dato il consenso (\(codice)).")
            case .nonValido: errore = String(localized: "La risposta della banca non è valida. Riprova.")
            case .codice(let codice):
                fase = .attesa(String(localized: "Creo il collegamento…"))
                let sessione = try await EnableBanking.creaSessione(codice: codice)
                guard sessione.accounts.contains(where: { $0.uid != nil }) else {
                    errore = EnableBanking.spiega("NO_ACCOUNTS_ADDED", .configura)
                    return
                }
                let arrivo = Arrivo(sessione: sessione, banca: banca, scadenza: sessione.access?.valid_until.flatMap(EnableBanking.dataOra(da:)) ?? richiesta,
                                    valute: await Collegamento.valuteMancanti(sessione))
                let proposta = Collegamento.proponi(sessione, banca: banca.name, rinnovata: rinnovata, conti: conti)
                scelte = proposta.scelte
                if proposta.certa { salva(arrivo) } else { fase = .abbinamento(arrivo) }
            }
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            if conSafari { chiudi() } else { aMetà = banca }
        } catch {
            errore = error.localizedDescription
        }
    }

    /// Accesso annullato: si torna all'elenco, o alle banche se si stava rinnovando.
    private func chiudi() { if rinnovata == nil { fase = .scelta } else { dismiss() } }

    private func salva(_ a: Arrivo) {
        let daChiudere = Collegamento.salva(a.sessione, banca: a.banca.name, paese: a.banca.country, scadenza: a.scadenza, scelte: scelte, valute: a.valute, rinnovata: rinnovata, in: context)
        let ctx = context
        Task {
            await Sincronizzazione.sincronizzaOra(in: ctx)
            for id in daChiudere { try? await EnableBanking.eliminaSessione(id) }
        }
        dismiss()
    }
}

/// Non `AsyncImage`: usa la sessione di rete condivisa, che scrive su disco indirizzo e immagine. Chi cerca la sua banca nell'elenco lascerebbe lì
/// quale, leggibile anche a telefono bloccato.
private struct LogoBanca: View {
    let indirizzo: String?
    @State private var logo: UIImage?

    var body: some View {
        Group {
            if let logo { Image(uiImage: logo).resizable().scaledToFit() } else { Image(systemName: "building.columns").foregroundStyle(Tinta.secondario) }
        }
        .task(id: indirizzo) {
            guard let url = indirizzo.flatMap(URL.init(string:)), url.scheme == "https" else { return }
            logo = (try? await URLSession.senzaTracce.data(from: url)).flatMap { UIImage(data: $0.0) }
        }
    }
}

// MARK: - Login di sistema

fileprivate final class AutenticazioneWeb: NSObject, ASWebAuthenticationPresentationContextProviding, SFSafariViewControllerDelegate {
    private var sessione: ASWebAuthenticationSession?
    private weak var safari: SFSafariViewController?
    private var continuazione: CheckedContinuation<URL, Error>?
    private var statoAtteso: String?

    /// La pagina della banca nel browser di sistema, che passa bene alle app delle banche. Si chiude da sola quando la pagina ponte
    /// (`EnableBanking.indirizzoRitorno`) apre bilancio://callback.
    /// `conSafari`: il login di sistema usa il browser predefinito, e Chrome non passa all'app della banca (Trade Republic) il collegamento che la apre.
    func avvia(url: URL, stato: String, conSafari: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            continuazione = c
            statoAtteso = stato
            Collegamento.login = stato
            if conSafari {
                let pagina = SFSafariViewController(url: url)
                pagina.delegate = self
                safari = pagina
                var sopra = presentazione.rootViewController
                while let p = sopra?.presentedViewController, !p.isBeingDismissed { sopra = p }
                guard let sopra else { return chiudi(nil, nil) }
                return sopra.present(pagina, animated: true)
            }
            let s = ASWebAuthenticationSession(url: url, callback: .customScheme("bilancio")) { [weak self] ritorno, errore in
                self?.chiudi(ritorno, errore)
            }
            s.presentationContextProvider = self
            sessione = s
            if !s.start() { chiudi(nil, ASWebAuthenticationSessionError(.presentationContextInvalid)) }
        }
    }

    /// Il ritorno è arrivato da fuori (app della banca → Safari → pagina ponte → bilancio://callback): vale quello.
    /// Vale solo se porta lo state del login in corso: un'altra app non può chiuderlo o fingere un errore.
    func ritornoDaFuori(_ url: URL) {
        let stato = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
        guard continuazione != nil, stato != nil, stato == statoAtteso else { return }
        let s = sessione
        chiudi(url, nil)
        s?.cancel()
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) { chiudi(nil, nil) }

    /// Una sola risposta per login, da qualunque parte arrivi.
    private func chiudi(_ url: URL?, _ errore: Error?) {
        safari?.dismiss(animated: true)
        guard let c = continuazione else { return }
        continuazione = nil
        sessione = nil
        Collegamento.login = nil
        if let url { c.resume(returning: url) } else { c.resume(throwing: errore ?? ASWebAuthenticationSessionError(.canceledLogin)) }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { presentazione }

    private var presentazione: UIWindow {
        // il login parte da un tocco dell'utente: una scena attiva c'è sempre
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        return scene.keyWindow ?? scene.windows.first ?? UIWindow(windowScene: scene)
    }
}

extension Notification.Name {
    /// bilancio://callback ricevuto dall'app (vedi RootView.onOpenURL).
    static let ritornoBanca = Notification.Name("bilancio.ritornoBanca")
}
