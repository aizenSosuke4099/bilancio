import SwiftUI
import SwiftData

/// La copia cifrata che si fa da sola: quando, dove, com'è andata. Dopo la prima attivazione l'utente non deve più pensarci.
@Observable final class CopiaAutomatica {
    static let unica = CopiaAutomatica()

    private(set) var inCorso = false
    /// Ultima volta che i dati nella cartella sono risultati aggiornati: scritti e riletti, o già uguali.
    private(set) var ultima = memoria.object(forKey: "copia.ultima") as? Date { didSet { Self.memoria.set(ultima, forKey: "copia.ultima") } }
    /// Perché l'ultima non è riuscita. nil = tutto bene.
    private(set) var errore = memoria.string(forKey: "copia.errore") { didSet { Self.memoria.set(errore, forKey: "copia.errore") } }
    /// Dove, da mostrare ("iCloud Drive › Bilancio"). nil = non attiva.
    private(set) var cartella = memoria.string(forKey: "copia.nomeCartella") { didSet { Self.memoria.set(cartella, forKey: "copia.nomeCartella") } }

    @ObservationIgnored private var scritta = memoria.data(forKey: "copia.scritta").flatMap { try? JSONDecoder().decode(CopiaCifrata.Scritta.self, from: $0) } {
        didSet { Self.memoria.set(scritta.flatMap { try? JSONEncoder().encode($0) }, forKey: "copia.scritta") }
    }
    private static let memoria = UserDefaults.standard

    var attiva: Bool { cartella != nil }

    /// Riuscita da meno di 14 giorni e fuori dal telefono: il backup dell'iPhone può fare a meno dei dati. Di una cartella che non è su
    /// iCloud Drive non si sa se è altrove o sull'iPhone stesso: nel dubbio i dati restano anche nel backup.
    func recente(oggi: Date = Date()) -> Bool { suICloud && ultima.map { abs(oggi.timeIntervalSince($0)) < 14 * 86_400 } == true }

    var suICloud: Bool { cartella?.hasPrefix("iCloud Drive") == true }

    // MARK: Quando

    /// Una al giorno, se i dati sono cambiati (vedi `Avvio`). Se l'ultima non è riuscita si riprova a ogni apertura.
    func seServe(da container: ModelContainer) async {
        guard attiva, errore != nil || !(ultima.map(calendario.isDateInToday) ?? false) else { return }
        await esegui(da: container)
    }

    /// Mai due insieme, e fuori dal main actor.
    func esegui(da container: ModelContainer, _ scrivi: (ModelContainer, URL, CopiaCifrata.Scritta?) async throws -> CopiaCifrata.Scritta = CopiaAutomatica.scrivi) async {
        guard attiva, !inCorso else { return }
        inCorso = true
        defer { inCorso = false }
        do {
            guard try haDati(container) else { return }
            let scelta = try CopiaCifrata.cartellaRicordata(), dove = cartella
            let fatta = try await scrivi(container, scelta, scritta)
            guard dove == cartella else { return }   // intanto l'utente l'ha cambiata: in quella nuova non c'è ancora nulla
            scritta = fatta
            ultima = Date()
            errore = nil
            Persistenza.escludiDalBackup(recente())
        } catch where Self.interrotta {
            // telefono bloccato o tempo finito: non è un guasto, si riprende alla prossima apertura
        } catch {
            errore = error.localizedDescription
        }
    }

    /// Una copia completa in un'altra cartella (chiavetta, altro cloud), con lo stesso codice.
    func esporta(_ container: ModelContainer, in scelta: URL) async throws {
        guard !inCorso else { throw CopiaCifrata.Errore.inCorso }
        inCorso = true
        defer { inCorso = false }
        guard try haDati(container) else { throw CopiaCifrata.Errore.nienteDaCopiare }
        _ = try await Self.scrivi(container, scelta, nil)
    }

    /// La copia legge ciò che è salvato.
    private func haDati(_ container: ModelContainer) throws -> Bool {
        try container.mainContext.save()
        return try BackupAperto.haDati(container.mainContext)
    }

    static func scrivi(_ container: ModelContainer, _ scelta: URL, _ ultima: CopiaCifrata.Scritta?) async throws -> CopiaCifrata.Scritta {
        guard let codice = try CodiceRecupero.salvato() else { throw CopiaCifrata.Errore.codiceMancante }
        let lavoro = Task.detached(priority: .utility) { try CopiaCifrata.scrivi(container, in: scelta, chiave: ChiaveCopie(codice), ultima: ultima) }
        return try await withTaskCancellationHandler { try await lavoro.value } onCancel: { lavoro.cancel() }
    }

    /// Il telefono si è bloccato o il tempo in background è finito: un errore arrivato adesso non è un guasto.
    static var interrotta: Bool { Task.isCancelled || !Persistenza.leggibile() }

    // MARK: Accendere e spegnere

    func attiva(in scelta: URL) throws {
        try CopiaCifrata.ricorda(scelta)
        cartella = CopiaCifrata.nome(scelta)
        scritta = nil
        ultima = nil
        errore = nil
    }

    /// Le copie già fatte restano nella cartella.
    func disattiva() {
        CopiaCifrata.dimentica()
        cartella = nil
        errore = nil
        Persistenza.escludiDalBackup(false)
    }

    /// Dopo «Ricomincia da zero»: la prima copia dei dati nuovi si fa subito, senza aspettare domani.
    func dimenticaUltima() {
        scritta = nil
        ultima = nil
        errore = nil
    }

    // MARK: Avvisi

    /// Spenta è un suggerimento, ferma è un problema.
    func avvisi(in context: ModelContext, oggi: Date = Date()) -> [Avviso] {
        func avviso(_ id: String, _ gravita: Avviso.Gravita, _ testo: String, _ dove: Destinazione = .copia) -> Avviso { Avviso(id: id, gravita: gravita, icona: "lock.icloud", testo: testo, destinazione: dove) }
        var avvisi: [Avviso] = []
        if let e = Backup.errore { avvisi.append(avviso("copia-telefono", .problema, String(localized: "La copia sul telefono non è riuscita: \(e)"), .backup)) }
        if !attiva {
            if (try? BackupAperto.haDati(context)) == true {
                avvisi.append(avviso("copia-spenta", .daGuardare, String(localized: "I tuoi dati sono solo su questo iPhone: attiva la copia cifrata su iCloud Drive.")))
            }
        } else if let errore {
            avvisi.append(avviso("copia-ferma", .problema, String(localized: "La copia cifrata non è riuscita. \(errore)")))
        } else if let ultima, oggi.timeIntervalSince(ultima) > 7 * 86_400 {
            avvisi.append(avviso("copia-vecchia", .problema, String(localized: "L'ultima copia cifrata è di \(Abbinamento.giorni(da: ultima, a: oggi)) giorni fa. Ne faccio una nuova appena finisco di aggiornare.")))
        }
        return avvisi
    }
}
