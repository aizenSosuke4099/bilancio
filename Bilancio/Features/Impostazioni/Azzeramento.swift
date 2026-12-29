import Foundation
import SwiftData
import UserNotifications

/// «Ricomincia da zero»: si decide adesso, si cancella alla prossima apertura, prima di aprire il database. Si tolgono i file e non le
/// righe: SQLite, eliminando una riga, la lascia leggibile nel file finché non riusa quello spazio.
enum Azzeramento {
    struct Richiesta: Codable {
        /// Application ID e chiave privata di Enable Banking.
        var tieniChiaveBanca: Bool
        /// Nome della copia sul telefono da non cancellare: l'unica rete se quella cifrata non c'è.
        var copiaDaTenere: String?
    }

    static var richiesta: URL { .applicationSupportDirectory.appending(path: "RicominciaDaZero.json") }

    /// Prima una copia dei dati di adesso: cifrata se si può, altrimenti sul telefono. Se non riesce nessuna delle due non si cancella nulla.
    static func prepara(da container: ModelContainer, tieniChiaveBanca: Bool) async throws {
        let contesto = container.mainContext, copia = CopiaAutomatica.unica, inizio = Date()
        try contesto.save()
        await copia.esegui(da: container)
        var daTenere: String?
        if copia.ultima.map({ $0 < inizio }) ?? true, try BackupAperto.haDati(contesto) {
            daTenere = try await Task.detached { try Backup.crea(da: container, primaDiCambiare: true) }.value.lastPathComponent
        }
        let connessioni = try contesto.fetch(FetchDescriptor<ConnessioneBanca>()).map(\.sessionId)
        try JSONEncoder().encode(Richiesta(tieniChiaveBanca: tieniChiaveBanca, copiaDaTenere: daTenere)).write(to: richiesta, options: .atomic)
        // i consensi si chiudono anche dalla banca, ma solo quando è deciso. Senza rete scadono da soli, e senza la chiave non servono a nessuno
        for c in connessioni { try? await EnableBanking.eliminaSessione(c) }
    }

    /// Chiamata da `Persistenza.apri`. La richiesta si toglie per ultima: se qualcosa non si cancella si riprova da capo.
    static func applicaSeRichiesto() throws {
        guard let r = (try? Data(contentsOf: richiesta)).flatMap({ try? JSONDecoder().decode(Richiesta.self, from: $0) }) else { return }
        let fm = FileManager.default
        func contenuto(_ cartella: URL) -> [URL] { (try? fm.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? [] }
        // Library/Casella: i pagamenti Apple Pay non ancora letti.
        for (cartella, tranne) in [(URL.applicationSupportDirectory, richiesta.lastPathComponent), (Backup.cartellaBackup, r.copiaDaTenere),
                                   (URL.documentsDirectory.appending(path: "Inbox"), nil), (URL.libraryDirectory.appending(path: "Casella"), nil)] {
            for f in contenuto(cartella) where f.lastPathComponent != tranne { try fm.removeItem(at: f) }
        }
        try Arrivi.svuota()   // gli estratti condivisi e non ancora aperti
        for f in contenuto(.cachesDirectory) { try? fm.removeItem(at: f) }   // alcune sono di iOS e non si lasciano togliere
        // restano la lingua scelta per l'app, il blocco, il fuso dei conti e la cartella delle copie
        let memoria = UserDefaults.standard
        for chiave in memoria.dictionaryRepresentation().keys where !["Apple", "NS", "copia.", "bloccoFaceID", "fusoConti"].contains(where: chiave.hasPrefix) { memoria.removeObject(forKey: chiave) }
        CopiaAutomatica.unica.dimenticaUltima()
        if !r.tieniChiaveBanca {
            CredenzialiEnableBanking.applicationId = nil
            CredenzialiEnableBanking.chiavePrivata = nil
        }
        #if os(iOS)   // su un programma da terminale (strumenti/verifica.sh) le notifiche non esistono
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        #endif
        try fm.removeItem(at: richiesta)
    }
}
