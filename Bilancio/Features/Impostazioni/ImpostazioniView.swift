import SwiftUI
import SwiftData
import UserNotifications

struct ImpostazioniView: View {
    @Environment(\.openURL) private var openURL
    @State private var notifiche: UNAuthorizationStatus?
    #if DEBUG
    @Environment(\.modelContext) private var context
    @State private var messaggio: String?
    #endif

    var body: some View {
        List {
            Section {
                NavigationLink(value: Destinazione.backup) { Label("Sicurezza e copie", systemImage: "lock.shield") }
            }
            Section {
                Button { apri(UIApplication.openNotificationSettingsURLString) } label: { voce("Notifiche", "bell", descriviNotifiche) }
                Button { apri(UIApplication.openSettingsURLString) } label: { voce("Lingua dell'app", "globe", Locale.current.localizedString(forLanguageCode: Bundle.main.preferredLocalizations.first ?? "it") ?? "") }
            } footer: {
                Text("Si cambiano nelle impostazioni di iOS. La voce Lingua compare lì se l'iPhone ha almeno due lingue.").foregroundStyle(Tinta.secondario)
            }
            Section {
                NavigationLink { AggiornaAppView() } label: { voce("Versione", "arrow.down.circle", versione) }
            }
            Section {
                NavigationLink { RicominciaView() } label: { Label("Ricomincia da zero…", systemImage: "arrow.triangle.2.circlepath") }
            } footer: {
                Text("Per chi ha provato l'app e ora comincia sul serio.").foregroundStyle(Tinta.secondario)
            }
            #if DEBUG
            Section("Sviluppo") { Button("Carica dati demo", action: caricaDemo) }
            #endif
        }
        .navigationTitle("Impostazioni")
        .navigationBarTitleDisplayMode(.inline)
        .task { notifiche = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
        #if DEBUG
        .alert(messaggio ?? "", isPresented: Binding(get: { messaggio != nil }, set: { if !$0 { messaggio = nil } })) { Button("OK", role: .cancel) {} }
        #endif
    }

    private func voce(_ titolo: LocalizedStringKey, _ icona: String, _ valore: String) -> some View {
        LabeledContent { Text(valore) } label: { Label { Text(titolo).foregroundStyle(Color.primary) } icon: { Image(systemName: icona).foregroundStyle(.tint) } }
    }

    private func apri(_ indirizzo: String) { if let url = URL(string: indirizzo) { openURL(url) } }

    private var descriviNotifiche: String {
        switch notifiche {
        case .authorized, .provisional, .ephemeral: String(localized: "Accese")
        case .denied: String(localized: "Spente")
        case .notDetermined: String(localized: "Non ancora chieste")
        default: "…"
        }
    }

    private var versione: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

    #if DEBUG
    private func caricaDemo() {
        guard ((try? context.fetchCount(FetchDescriptor<Movimento>())) ?? 0) == 0 else {
            messaggio = String(localized: "Ci sono già dei movimenti: ricomincia prima da zero, altrimenti i dati demo si aggiungerebbero ai tuoi.")
            return
        }
        DatiDemo.carica(in: context)
        messaggio = String(localized: "Dati demo caricati.")
    }
    #endif
}
