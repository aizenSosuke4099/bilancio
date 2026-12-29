import Foundation
import UserNotifications

/// L'app firmata con un Apple ID gratuito dura 7 giorni. Di solito la rinnova il Mac da solo (strumenti/rinnovo-automatico.sh); qui si
/// legge la scadenza dal profilo di firma e si avvisa se il Mac non c'è riuscito.
enum ScadenzaFirma {

    /// Data di scadenza del profilo `embedded.mobileprovision`. nil su simulatore (il file non c'è).
    static let dataScadenza: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let dati = try? Data(contentsOf: url),
              let inizio = dati.range(of: Data("<?xml".utf8)),
              let fine = dati.range(of: Data("</plist>".utf8), in: inizio.lowerBound..<dati.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: dati[inizio.lowerBound..<fine.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }()

    /// Giorni di calendario che mancano (0 = scade oggi).
    static func giorniMancanti(_ scadenza: Date, da oggi: Date = Date()) -> Int { Abbinamento.giorni(da: oggi, a: scadenza) }

    /// "domani alle 20:14"
    static func quando(_ scadenza: Date, da oggi: Date = Date()) -> String {
        let ora = scadenza.formatted(Date.stile.hour().minute())
        return switch giorniMancanti(scadenza, da: oggi) {
        case ..<1: String(localized: "oggi alle \(ora)")
        case 1: String(localized: "domani alle \(ora)")
        default: scadenza.formatted(Date.stile.weekday(.wide).day().month(.wide).hour().minute())
        }
    }

    /// Il Mac ci prova da quando mancano tre giorni: se ne restano due qualcosa non va, se ne resta uno bisogna pensarci.
    static func avvisi(_ scadenza: Date? = dataScadenza, oggi: Date = Date()) -> [Avviso] {
        guard let scadenza, giorniMancanti(scadenza, da: oggi) <= 2 else { return [] }
        return [Avviso(id: "firma", gravita: giorniMancanti(scadenza, da: oggi) <= 1 ? .problema : .daGuardare, icona: "clock.badge.exclamationmark",
                       testo: String(localized: "Bilancio smette di aprirsi \(quando(scadenza, da: oggi)): collega l'iPhone al Mac e lancia installa.sh. I dati restano."), destinazione: .backup)]
    }

    /// La sera prima e la mattina stessa. Le date dipendono solo dalla scadenza: riprogrammarle a ogni apertura non le sposta.
    /// Se nel frattempo il Mac ha rinnovato l'app, finché non la si riapre restano quelle vecchie: per questo il "se".
    static func notifiche(_ scadenza: Date, ora: Date) -> [(quando: Date, id: String, testo: String)] {
        let giorno = calendario.startOfDay(for: scadenza)
        return [(-1, 20, "scadenza.1"), (0, 8, "scadenza.0")].compactMap { giorni, oraDelGiorno, id in
            guard let data = calendario.date(bySettingHour: oraDelGiorno, minute: 0, second: 0, of: giorno.aggiungendo(giorni: giorni)), data > ora, data < scadenza else { return nil }
            return (data, id, String(localized: "Smette di aprirsi \(quando(scadenza, da: data)), se il Mac non l'ha già rinnovato. Aprilo per controllare: i dati restano."))
        }
    }

    static func programmaNotifiche() async {
        guard let centro = UNUserNotificationCenter.mio else { return }
        let vecchie = await centro.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("scadenza.") || $0.hasPrefix("backup.") }
        centro.removePendingNotificationRequests(withIdentifiers: vecchie)
        guard let dataScadenza, await centro.notificationSettings().authorizationStatus == .authorized else { return }
        for n in notifiche(dataScadenza, ora: Date()) {
            let contenuto = UNMutableNotificationContent()
            contenuto.title = String(localized: "Bilancio va rinnovato")
            contenuto.body = n.testo
            contenuto.sound = .default
            let componenti = calendario.dateComponents([.year, .month, .day, .hour, .minute], from: n.quando)
            try? await centro.add(UNNotificationRequest(identifier: n.id, content: contenuto, trigger: UNCalendarNotificationTrigger(dateMatching: componenti, repeats: false)))
        }
    }
}
