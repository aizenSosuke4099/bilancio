import SwiftUI
import SwiftData
import UIKit

/// Fotografa le schermate dell'app sul Mac, senza simulatore (vedi strumenti/fotografa.sh): dati di esempio in memoria,
/// una finestra grande come un iPhone, un'immagine per ogni schermata richiesta.
@main final class Fotografo: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting sessione: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: sessione.role)
        c.delegateClass = Scena.self
        return c
    }
}

final class Scena: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scena = scene as? UIWindowScene else { return }
        let ambiente = ProcessInfo.processInfo.environment
        Portachiavi.finto = [:]   // quello vero vuole un'app firmata
        // le preferenze restano da un giro all'altro: si tengono solo i prezzi ISTAT, che ci mettono a scaricarsi
        for chiave in (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]).keys where !chiave.hasPrefix("istat.") { UserDefaults.standard.removeObject(forKey: chiave) }
        if let giorno = ambiente["GIORNO"], let sposta = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "orologio_scarto") {
            let ora = calendario.date(from: DateComponents(year: Int(giorno.prefix(4)), month: Int(giorno.dropFirst(5).prefix(2)), day: Int(giorno.dropFirst(8).prefix(2)), hour: 9, minute: 30))!
            unsafeBitCast(sposta, to: (@convention(c) (Double) -> Void).self)(ora.timeIntervalSinceNow)
        }
        // sul Mac il testo non cresce con le impostazioni: per i caratteri grandi (circa 1,7 volte) si restringe lo schermo
        let misura = CGSize(width: Double(ambiente["LARGHEZZA"] ?? "") ?? (ambiente["CARATTERE"] == "grande" ? 236 : 402), height: Double(ambiente["ALTEZZA"] ?? "") ?? 874)
        scena.sizeRestrictions?.minimumSize = misura
        scena.sizeRestrictions?.maximumSize = misura
        let finestra = UIWindow(windowScene: scena)
        window = finestra
        finestra.overrideUserInterfaceStyle = ambiente["SCURO"] == nil ? .light : .dark
        // sul Mac i caratteri restano della stessa misura; così almeno le viste di sistema si dispongono come con quelli grandi
        if ambiente["CARATTERE"] == "grande" { finestra.traitOverrides.preferredContentSizeCategory = .accessibilityLarge }
        finestra.rootViewController = UIViewController()
        finestra.makeKeyAndVisible()
        Task {
            let container = try! Persistenza.apri(), contesto = container.mainContext
            if ambiente["VUOTO"] == nil {
                DatiDemo.carica(in: contesto)
                ScontriniDemo.aggiungi(in: contesto)
                if let fisco = ambiente["FISCO"] { DemoFisco.carica(fisco, in: contesto) }
                if let guasti = ambiente["ROTTO"] { DatiRotti.rompi(guasti, in: contesto) }
            } else { DatiIniziali.inserisciSeVuoto(contesto) }
            let uscita = URL(fileURLWithPath: ambiente["USCITA"] ?? NSTemporaryDirectory())
            for nome in (ambiente["SCHERMATE"] ?? "tab0").split(separator: ",").map(String.init) {
                UserDefaults.standard.set(nome, forKey: "apri")
                let vista: AnyView
                if nome.hasPrefix("tab") {
                    UserDefaults.standard.removeObject(forKey: "apri")
                    UserDefaults.standard.set(Int(nome.dropFirst(3)) ?? 0, forKey: "tab")
                    vista = AnyView(RootView())
                } else if let d = Destinazione.daArgomento(in: contesto) {
                    vista = AnyView(NavigationStack { VistaDestinazione(destinazione: d).destinazioni() })
                } else if let v = ScontriniDemo.schermata(nome, in: contesto) ?? AutomazioniView.schermata(nome, in: contesto) {
                    vista = v
                } else if let v = Self.pagina(nome, in: contesto) {
                    vista = v
                } else { print("schermata sconosciuta: \(nome)"); continue }
                let ospite = UIHostingController(rootView: vista.valoriLeggibili().modelContainer(container)
                    .environment(\.horizontalSizeClass, .compact)
                    .environment(\.dynamicTypeSize, ambiente["CARATTERE"] == "grande" ? .accessibility2 : .large)
                    .environment(\.timeZone, fusoConti).environment(\.calendar, calendario))
                finestra.rootViewController = ospite
                finestra.frame = CGRect(origin: .zero, size: misura)
                // gli stessi margini di un iPhone 16 Pro: 62 punti sopra (orologio), 83 sotto compresa la barra delle schede
                try? await Task.sleep(for: .milliseconds(50))
                ospite.additionalSafeAreaInsets = UIEdgeInsets(top: 62 - finestra.safeAreaInsets.top, left: 0, bottom: 21, right: 0)
                try? await Task.sleep(for: .seconds(Double(ambiente["ATTESA"] ?? "") ?? 1.5))
                let immagine = UIGraphicsImageRenderer(bounds: finestra.bounds).image { _ in finestra.drawHierarchy(in: finestra.bounds, afterScreenUpdates: true) }
                let file = uscita.appending(path: nome.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".png")
                try? immagine.pngData()?.write(to: file)
                print("schermata in \(file.path)")
            }
            exit(0)
        }
    }

    /// Le pagine che si aprono solo toccando qualcosa, senza una `Destinazione`: conto, conto:Carta di credito, strumento, blocco…
    private static func pagina(_ nome: String, in contesto: ModelContext) -> AnyView? {
        let parti = nome.split(separator: ":", maxSplits: 1).map(String.init)
        func primo<T: PersistentModel>(_ t: T.Type, _ va: (T) -> Bool = { _ in true }) -> T? { ((try? contesto.fetch(FetchDescriptor<T>())) ?? []).first(where: va) }
        let spesa = primo(Movimento.self) { $0.quotaAltri != nil }, conto = primo(Conto.self) { parti.count > 1 ? $0.nome == parti[1] : $0.tipo == .corrente }
        let pagina: AnyView? = switch parti[0] {
        case "conto": conto.map { AnyView(ContoView(conto: $0)) }
        case "strumento": primo(Strumento.self) { $0.tipo == (parti.count > 1 ? .fondoPensione : .etf) }.map { AnyView(DettaglioStrumentoView(strumento: $0)) }
        case "nuovoStrumento": AnyView(StrumentoEditorView(strumento: nil))
        case "piani": AnyView(PianiPACView())
        case "piano": primo(PianoPAC.self).map { AnyView(PianoPACEditorView(piano: $0)) }
        case "comeInvestimenti": AnyView(SpiegazioneInvestimentiView(riepilogo: RiepilogoInvestimenti(in: contesto)))
        case "obiettivo": primo(Obiettivo.self) { $0.scadenza != nil }.map { AnyView(DettaglioObiettivoView(obiettivo: $0)) }
        case "nuovoObiettivo": AnyView(EditorObiettivo(obiettivo: nil))
        case "nuovoPagamento": AnyView(EditorRicorrenza(ricorrenza: nil))
        case "dividi": primo(Movimento.self) { $0.tipo == .spesa && $0.quotaAltri == nil }.map { AnyView(DividiSpesaView(movimento: $0)) }
        case "divisa": spesa.map { AnyView(DettaglioSpesaDivisaView(spesa: $0)) }
        case "correggi": AnyView(CorreggiEsercenteView(titolo: "Netflix") { _ in })
        case "nuovoMovimento": AnyView(MovimentoEditorView())
        case "segnaCambio": AnyView(SegnaCambioView(valuta: parti.count > 1 ? parti[1] : "CHF"))
        case "blocco": AnyView(BloccoView())
        case "bloccato": AnyView(ProtezioneBloccoApp(bloccata: true, ripresa: false, errore: nil) {})
        case "registrato": AnyView(ProtezioneBloccoApp(bloccata: false, ripresa: true, errore: nil) {})
        case "recupero": AnyView(RecuperoView(errore: CocoaError(.fileReadCorruptFile)) {})
        case "chiusura": AnyView(ChiudiBilancioView(titolo: "Dati pronti", testo: "Chiudi Bilancio e riaprilo: trovi i dati della copia."))
        case "copia": AnyView(CopiaView())
        case "copieLocali": AnyView(BackupView())
        case "firma": AnyView(FirmaView())
        case "versione": AnyView(AggiornaAppView())
        case "ricomincia": AnyView(RicominciaView())
        case "carrello": AnyView(CarrelloView(r: RiepilogoInflazione()))
        case "voci": AnyView(InflazioneView(parte: .voci))
        case "rincari": AnyView(InflazioneView(parte: .rincari))
        default: nil
        }
        return ["nuovoStrumento", "piano", "bloccato", "registrato", "recupero", "chiusura"].contains(parti[0]) ? pagina : pagina.map { p in AnyView(NavigationStack { p.destinazioni() }) }   // questi hanno già il loro, o non ne vogliono
    }
}
