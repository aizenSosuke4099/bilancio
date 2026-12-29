import Foundation
import Security

/// Piccoli segreti (chiave della banca, codice di recupero delle copie). La classe è la più severa di iOS: leggibili solo a telefono
/// sbloccato, solo su questo iPhone, mai in un backup né in iCloud. Se si toglie il codice dell'iPhone iOS li cancella: per questo
/// di ognuno va tenuta una copia nel gestore di password.
nonisolated enum Portachiavi {
    struct Errore: LocalizedError {
        let stato: OSStatus
        var errorDescription: String? { String(localized: "Il Portachiavi dell'iPhone non risponde (errore \(String(stato))).") }
    }

    #if DEBUG
    /// Per le prove sul Mac: segreti finti in memoria, così non si tocca il Portachiavi vero.
    nonisolated(unsafe) static var finto: [String: Data]?
    #endif

    private static func base(_ servizio: String, _ nome: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: servizio, kSecAttrAccount: nome]
    }

    /// nil = non c'è. A telefono bloccato lancia un errore: non vuol dire che manca.
    static func leggi(_ servizio: String, _ nome: String) throws -> Data? {
        #if DEBUG
        if let finto { return finto[servizio + "/" + nome] }
        #endif
        var q = base(servizio, nome)
        q[kSecReturnData] = true
        var risultato: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &risultato) {
        case errSecSuccess: return risultato as? Data
        case errSecItemNotFound: return nil
        case let stato: throw Errore(stato: stato)
        }
    }

    /// nil lo cancella.
    static func scrivi(_ dati: Data?, _ servizio: String, _ nome: String) throws {
        #if DEBUG
        if finto != nil { finto![servizio + "/" + nome] = dati; return }
        #endif
        let q = base(servizio, nome)
        guard let dati else {
            let stato = SecItemDelete(q as CFDictionary)
            guard stato == errSecSuccess || stato == errSecItemNotFound else { throw Errore(stato: stato) }
            return
        }
        var stato = errSecSuccess
        // la seconda classe serve solo su un iPhone senza codice, dove la prima non esiste
        for accesso in [kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, kSecAttrAccessibleWhenUnlockedThisDeviceOnly] {
            let valori: [CFString: Any] = [kSecValueData: dati, kSecAttrAccessible: accesso]
            // si aggiorna sul posto: cancellando prima di riscrivere, un errore in mezzo perderebbe il segreto
            stato = SecItemUpdate(q as CFDictionary, valori as CFDictionary)
            if stato == errSecItemNotFound { stato = SecItemAdd(q.merging(valori) { $1 } as CFDictionary, nil) }
            if stato == errSecSuccess { return }
        }
        throw Errore(stato: stato)
    }
}
