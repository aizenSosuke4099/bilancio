import Foundation
import SwiftData
import UserNotifications

/// Notifiche sui pagamenti fissi e sul mese concluso. Senza importi né nomi: si leggono anche a telefono bloccato.
enum NotifichePagamenti {
    static func programma(in context: ModelContext) async {
        guard let centro = UNUserNotificationCenter.mio else { return }
        // una richiesta sola, che si ripete ogni mese
        try? await centro.add(richiesta("riepilogo.mese", String(localized: "Il mese è finito"), String(localized: "Apri Bilancio per vedere com'è andato."),
                                        DateComponents(day: 1, hour: 9), ripeti: true))

        // ogni rincaro si segnala una volta, la mattina dopo che l'app l'ha trovato
        let nuovi = Ricorrenti.rincari(in: context).filter { r in r.ricorrenza.rincaroNotificato.map { $0 < r.dal } ?? true }
        guard !nuovi.isEmpty else { return }
        for r in nuovi { r.ricorrenza.rincaroNotificato = r.dal }
        try? context.save()
        let domani = calendario.dateComponents([.year, .month, .day], from: Date().aggiungendo(giorni: 1))
        try? await centro.add(richiesta("rincaro", String(localized: "Un pagamento fisso è aumentato"), String(localized: "Apri Bilancio per vedere quale e quanto costa in più all'anno."),
                                        DateComponents(year: domani.year, month: domani.month, day: domani.day, hour: 10), ripeti: false))
    }

    private static func richiesta(_ id: String, _ titolo: String, _ testo: String, _ quando: DateComponents, ripeti: Bool) -> UNNotificationRequest {
        let c = UNMutableNotificationContent()
        c.title = titolo
        c.body = testo
        c.sound = .default
        return UNNotificationRequest(identifier: id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: quando, repeats: ripeti))
    }
}
