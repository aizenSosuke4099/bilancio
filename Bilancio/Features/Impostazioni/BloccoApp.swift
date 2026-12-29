import SwiftUI
import SwiftData
import UIKit
import LocalAuthentication
import UserNotifications

/// Avvolge tutta l'app, anche la schermata di recupero: blocco con Face ID (o codice dell'iPhone), copertura nel selettore delle app
/// e mentre lo schermo è registrato o condiviso; quando l'app va in background salva e rimette la protezione ai file.
/// Con l'argomento di avvio `-demo` niente blocco.
struct BloccoApp<Contenuto: View>: View {
    @ViewBuilder var contenuto: Contenuto

    @AppStorage("bloccoFaceID") private var bloccoAttivo = true
    @Environment(\.scenePhase) private var fase
    /// Registrazione dello schermo, AirPlay, condivisione in una chiamata: chi guarda dall'altra parte non deve vedere i conti.
    @Environment(\.isSceneCaptured) private var ripresa
    @State private var sbloccata = false
    @State private var daChiedere = true
    @State private var errore: String?

    private var demo: Bool { Avvio.demo }
    private var bloccata: Bool { bloccoAttivo && !demo && !sbloccata }
    private var coperta: Bool { bloccata || fase != .active || (ripresa && !demo) }

    var body: some View {
        contenuto
            // copre il primo fotogramma; la finestra sotto copre anche i fogli aperti
            .overlay { if coperta { protezione } }
            .onChange(of: fase, initial: true) { _, nuova in
                switch nuova {
                case .background:
                    sbloccata = false
                    daChiedere = true
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    try? Persistenza.container?.mainContext.save()
                    let tempo = UIApplication.shared.beginBackgroundTask(withName: "protezione")
                    Persistenza.proteggi()
                    UIApplication.shared.endBackgroundTask(tempo)
                case .active where bloccata && daChiedere:
                    // solo all'avvio o al ritorno dal background: un annullamento non deve riaprire il prompt all'infinito
                    daChiedere = false
                    Task { await sblocca() }
                default:
                    break
                }
                aggiornaFinestra()
            }
            .onChange(of: bloccata) { aggiornaFinestra() }
            .onChange(of: ripresa) { aggiornaFinestra() }
            .onChange(of: errore) { aggiornaFinestra() }
            // Il permesso per le notifiche si chiede qui e non dove si programmano, perché lì si passa anche in background. E solo a schermo
            // scoperto: al primo avvio iOS chiede anche quello per Face ID, e due sue domande insieme si coprirebbero
            .task(id: coperta) { if !coperta, !demo { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) } }
    }

    private var protezione: ProtezioneBloccoApp {
        ProtezioneBloccoApp(bloccata: bloccata, ripresa: ripresa, errore: errore) { Task { await sblocca() } }
    }

    private func aggiornaFinestra() {
        if coperta { FinestraProtezione.mostra(protezione) } else { FinestraProtezione.nascondi() }
    }

    private func sblocca() async {
        let riuscita = await Autenticazione.chiedi(String(localized: "Sblocca i tuoi dati finanziari"))
        // la risposta può arrivare quando l'app è già in background: al ritorno si richiede
        sbloccata = riuscita && UIApplication.shared.applicationState != .background
        errore = riuscita ? nil : String(localized: "Autenticazione non riuscita. Riprova.")
    }
}

/// Face ID, o il codice dell'iPhone.
enum Autenticazione {
    static func chiedi(_ motivo: String) async -> Bool {
        if Avvio.demo { return true }
        let ctx = LAContext()
        var problema: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problema) else {
            // solo un telefono senza codice non ha modo di chiedere: per ogni altro motivo si resta fuori
            return problema?.code == LAError.passcodeNotSet.rawValue
        }
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: motivo)) ?? false
    }
}

/// Schermata di blocco, avviso durante una registrazione, o copertura sfocata nel selettore delle app.
struct ProtezioneBloccoApp: View {
    let bloccata: Bool
    let ripresa: Bool
    let errore: String?
    let sblocca: () -> Void

    var body: some View {
        if bloccata {
            VStack(spacing: 16) {
                Image(systemName: "faceid").font(.system(size: 56)).foregroundStyle(.tint)
                Text("Bilancio è bloccato").font(.title2.bold())
                if let errore { Text(errore).font(.footnote).foregroundStyle(Tinta.secondario).multilineTextAlignment(.center) }
                Button("Sblocca", action: sblocca).tastoPrincipale()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
        } else if ripresa {
            ContentUnavailableView("Lo schermo è registrato o condiviso", systemImage: "eye.slash",
                                   description: Text("Finché dura, qui i tuoi conti restano coperti.").foregroundStyle(Tinta.secondario))
                .background(Color(.systemGroupedBackground))
        } else {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
            }
            .ignoresSafeArea()
        }
    }
}

/// Finestra sopra a tutto (anche ai fogli e agli alert dell'app) che ospita la protezione.
private enum FinestraProtezione {
    static var finestra: UIWindow?

    static func mostra(_ vista: ProtezioneBloccoApp) {
        if let ospite = finestra?.rootViewController as? UIHostingController<ProtezioneBloccoApp> {
            ospite.rootView = vista
            return
        }
        guard let scena = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let w = UIWindow(windowScene: scena)
        w.windowLevel = .alert + 1
        // senza questo VoiceOver e Leggi schermata leggerebbero saldi e movimenti che stanno sotto
        w.accessibilityViewIsModal = true
        let ospite = UIHostingController(rootView: vista)
        ospite.view.backgroundColor = .clear
        w.rootViewController = ospite
        w.isHidden = false
        finestra = w
    }

    static func nascondi() {
        finestra?.isHidden = true
        finestra = nil
    }
}
