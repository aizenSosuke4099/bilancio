import Foundation
import Observation
import SwiftData

/// Le foto si salvano appena scattate e si leggono dopo, una alla volta, mentre l'app è aperta (a telefono bloccato il database non si
/// apre). Se l'app si chiude a metà si riprende da dove si era: ogni foto non letta è uno `Scontrino` "daLeggere" a sé, perché a quale
/// scontrino appartiene si sa solo dopo averla letta.
@Observable final class CodaScontrini {
    static let unica = CodaScontrini()

    /// Foto ancora da leggere. Se la lettura è ferma e ne restano, non si sono lette: si riprova alla prossima apertura.
    private(set) var rimaste = 0
    /// Sta salvando o leggendo.
    var inCorso: Bool { leggendo || salvataggi > 0 }
    private var leggendo = false
    /// Sessioni che si stanno ancora salvando.
    private var salvataggi = 0
    private var maiCompletata = true
    /// Non lette, ma non per colpa loro: tornano in coda (`rimettiInCoda`).
    @ObservationIgnored private var interrotte: [Scontrino] = []

    // MARK: Entrata

    /// Salva le foto di una sessione man mano che si preparano, poi le legge. Restituisce quante non si sono salvate: chi le ha scattate
    /// deve saperlo subito, finché ha ancora in mano lo scontrino.
    func accoda(_ numero: Int, in context: ModelContext, foto: (Int) async -> Data?) async -> Int {
        salvataggi += 1
        defer { salvataggi -= 1 }
        // l'ora tiene in ordine le foto: una sessione comincia dopo quella prima, anche se scelte in fretta dalla libreria sono tante
        let fine = max(Date(), Self.ultimaInCoda(in: context).addingTimeInterval(Double(numero) + 1))
        var perse = 0
        for i in 0..<numero {
            let pronta = await foto(i)
            // il telefono si è bloccato: adesso non si scrive. Una foto appena scattata non è da nessun'altra parte, quindi si aspetta
            while !Persistenza.leggibile(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)) }
            if let f = pronta, Self.aggiungi([f], fine: fine.addingTimeInterval(Double(i + 1 - numero)), in: context) {} else { perse += 1 }
            rimaste = Self.daLeggere(in: context)
            await Task.yield()
        }
        return perse
    }

    /// Mette in coda le foto di una sessione, nell'ordine in cui sono state scattate. Distano un secondo l'una dall'altra: è ciò che le
    /// tiene insieme e distingue una sessione dalla successiva. false = non si sono potute salvare.
    @discardableResult
    static func aggiungi(_ foto: [Data], fine: Date = Date(), in context: ModelContext) -> Bool {
        let ora = Date(timeIntervalSinceReferenceDate: fine.timeIntervalSinceReferenceDate.rounded(.down))
        let nuovi = foto.enumerated().map { i, f in nuovo(f, creatoIl: ora.addingTimeInterval(Double(i + 1 - foto.count)), in: context) }
        do { try context.save(); return true } catch {
            for s in nuovi { context.delete(s) }
            return false
        }
    }

    /// Un file aperto con l'app: se è uno scontrino (il PDF di uno scontrino digitale, o un'immagine) lo mette in coda e dice dove
    /// guardarlo. nil = è un'altra cosa, per esempio un estratto conto.
    static func apri(_ url: URL, in context: ModelContext) async -> Destinazione? {
        let accesso = url.startAccessingSecurityScopedResource()
        defer { if accesso { url.stopAccessingSecurityScopedResource() } }
        // la misura prima di caricarlo: un testo di qualche giga aperto con Bilancio chiuderebbe l'app
        guard let byte = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, byte < 100_000_000 else { return nil }
        let s: Scontrino
        if let pdf = FotoScontrino.daPDF(url) {
            s = nuovo(pdf.foto, creatoIl: Date(), in: context)
            s.testoOCR = pdf.righe.joined(separator: "\n")   // niente da riconoscere: il testo c'è già
        } else if let dati = try? Data(contentsOf: url), !dati.starts(with: Array("%PDF".utf8)), let foto = await FotoScontrino.ridotta(dati) {   // un altro PDF è un estratto conto
            s = nuovo(foto, creatoIl: Date(), in: context)
        } else { return nil }
        do { try context.save() } catch { context.delete(s); return nil }
        FileDaFuori.eliminaCopia(url)
        Task { await unica.leggi(in: context) }
        return .scontrino(s.persistentModelID)
    }

    private static func nuovo(_ foto: Data, creatoIl: Date, in context: ModelContext) -> Scontrino {
        let s = Scontrino(negozio: "", data: creatoIl, totale: 0)
        s.immagine = foto
        s.creatoIl = creatoIl
        s.statoRaw = Scontrino.daLeggere
        context.insert(s)
        return s
    }

    // MARK: Lettura

    /// Legge ciò che è in coda. Si può chiamare quando si vuole: se sta già leggendo, le foto nuove le trova da sé. `insisti`: l'ha
    /// chiesto l'utente, e una foto che non si legge nemmeno adesso passa tra quelle da controllare, dove può scriverla lui o eliminarla.
    func leggi(in context: ModelContext, insisti: Bool = false, ocr: (Data) async throws -> [String] = { try await FotoScontrino.righe($0) }) async {
        guard !leggendo, Persistenza.leggibile() else { return }
        rimettiInCoda(context)
        rimaste = Self.daLeggere(in: context)
        guard rimaste > 0 || maiCompletata else { return }
        maiCompletata = false
        if rimaste > 0 { await leggiFoto(in: context, insisti: insisti, ocr: ocr) }
        if Persistenza.leggibile() { await IntelligenzaScontrino.completa(in: context) }
    }

    /// Com'erano prima. Chi scatta e blocca subito il telefono: iOS lascia ancora qualche secondo, ma poi le foto non si aprono più, e Core
    /// Data non dà un errore, chiude l'app, anche solo salvando uno scontrino. Per questo fino allo sblocco non si tocca niente.
    private func rimettiInCoda(_ context: ModelContext) {
        guard Persistenza.leggibile() else { return }
        for s in interrotte where s.esiste { s.statoRaw = Scontrino.daLeggere }
        interrotte = []
        try? context.save()
    }

    private func leggiFoto(in context: ModelContext, insisti: Bool, ocr: (Data) async throws -> [String]) async {
        leggendo = true
        defer { leggendo = false }
        var gruppo: [Scontrino] = [], righe: [String] = [], ultima = Date.distantPast
        /// Ultima foto rimasta indietro: quelle della sua sessione aspettano con lei, perché possono essere pezzi dello stesso scontrino.
        var indietro = Date.distantPast
        func rimetti(_ foto: [Scontrino]) {
            (gruppo, righe, interrotte) = ([], [], foto)
            rimettiInCoda(context)
        }
        while true {
            guard Persistenza.leggibile() else { return rimetti(gruppo) }
            rimaste = Self.daLeggere(in: context)
            let trovata: Scontrino?
            do { trovata = try Self.prossima(dopo: ultima, in: context) } catch { return rimetti(gruppo) }   // telefono bloccato: il database non si apre
            guard let s = trovata else {
                // il resto dello scontrino può essere in una foto che si sta ancora salvando
                if salvataggi > 0 { try? await Task.sleep(for: .milliseconds(100)); continue }
                if gruppo.isEmpty { break }
                guard await Self.chiudi(gruppo, righe, in: context) else { return rimetti(gruppo) }
                (gruppo, righe) = ([], [])
                continue
            }
            ultima = s.creatoIl
            if ultima.timeIntervalSince(indietro) < 1.5 { indietro = ultima; continue }
            var nuove = s.testoOCR.components(separatedBy: "\n").filter { !$0.isEmpty }
            // se l'app si chiude mentre la legge può essere colpa di questa foto. Lo si scrive prima: alla riapertura ci riprova da sola una
            // volta, e per allora la foto è già tra quelle da controllare, senza il testo che forse la fa chiudere
            if s.statoRaw == Scontrino.tentata { (s.statoRaw, s.testoOCR) = (Scontrino.daControllare, "") } else { s.statoRaw = Scontrino.tentata }
            try? context.save()
            if nuove.isEmpty {
                do {
                    guard let foto = s.immagine else { throw CocoaError(.fileReadNoPermission) }
                    nuove = try await ocr(foto)
                } catch {
                    if !insisti { rimetti(gruppo + [s]); indietro = ultima; continue }
                }
                guard Persistenza.leggibile() else { return rimetti(gruppo + [s]) }
                guard !s.isDeleted, s.modelContext != nil else { continue }   // eliminata mentre si leggeva
                if s.statoRaw == Scontrino.tentata { s.testoOCR = nuove.joined(separator: "\n") }
                try? context.save()
            }
            // la foto continua lo scontrino in corso solo se è della stessa sessione
            if let u = gruppo.last, s.creatoIl.timeIntervalSince(u.creatoIl) < 1.5, let unite = ParserScontrino.continua(righe, con: nuove) {
                gruppo.append(s)
                righe = unite
            } else {
                if !gruppo.isEmpty { guard await Self.chiudi(gruppo, righe, in: context) else { return rimetti(gruppo + [s]) } }
                (gruppo, righe) = ([s], nuove)
            }
        }
    }

    static func daLeggere(in context: ModelContext) -> Int {
        let stati = Scontrino.inCoda
        return (try? context.fetchCount(FetchDescriptor<Scontrino>(predicate: #Predicate { stati.contains($0.statoRaw) }))) ?? 0
    }

    private static func ultimaInCoda(in context: ModelContext) -> Date {
        let stati = Scontrino.inCoda
        var d = FetchDescriptor<Scontrino>(predicate: #Predicate { stati.contains($0.statoRaw) }, sortBy: [SortDescriptor(\.creatoIl, order: .reverse)])
        d.fetchLimit = 1
        return (try? context.fetch(d).first?.creatoIl) ?? .distantPast
    }

    private static func prossima(dopo ultima: Date, in context: ModelContext) throws -> Scontrino? {
        let stati = Scontrino.inCoda
        var d = FetchDescriptor<Scontrino>(predicate: #Predicate { stati.contains($0.statoRaw) && $0.creatoIl > ultima }, sortBy: [SortDescriptor(\.creatoIl)])
        d.fetchLimit = 1
        return try context.fetch(d).first
    }

    /// Le foto di uno scontrino diventano una, il testo diventa righe e spesa. Un salvataggio solo: o tutto o niente. false = intanto si è
    /// bloccato il telefono.
    static func chiudi(_ gruppo: [Scontrino], _ righe: [String], in context: ModelContext) async -> Bool {
        let bozza = ParserScontrino.analizza(righe.joined(separator: "\n")), v = bozza.valuta
        // il primo scontrino in franchi: senza il cambio un addebito in euro già arrivato non si riconosce
        if v != "EUR", Portafoglio.cambioNoto(v) == nil, let c = await Prezzi.cambio(v) { Portafoglio.salvaCambio(v, c) }
        let foto = await FotoScontrino.unite(gruppo.compactMap(\.immagine))
        guard Persistenza.leggibile() else { return false }
        let vive = gruppo.filter { !$0.isDeleted && $0.modelContext != nil }
        guard let s = vive.first else { return true }
        if let foto { s.immagine = foto }
        s.testoOCR = righe.joined(separator: "\n")
        for altra in vive.dropFirst() { context.delete(altra) }
        SalvataggioScansione.salva(ScontrinoInRevisione(bozza, di: s, in: context), in: s, daUtente: false, context: context)
        Contanti.aggiorna(in: context)   // pagato in contanti, spiega una parte di quelli prelevati
        try? context.save()
        return true
    }

    // MARK: Avvisi

    static func avvisi(in context: ModelContext) -> [Avviso] {
        let stato = Scontrino.daControllare
        var d = FetchDescriptor<Scontrino>(predicate: #Predicate { $0.statoRaw == stato })
        d.fetchLimit = 100
        let daControllare = (try? context.fetch(d)) ?? [], daLeggere = daLeggere(in: context)
        var avvisi: [Avviso] = []
        if let s = daControllare.first {
            let testo = daControllare.count > 1 ? String(localized: "\(daControllare.count) scontrini da controllare")
                : s.negozio.isEmpty ? String(localized: "Uno scontrino da controllare") : String(localized: "Scontrino da controllare: \(s.negozio)")
            avvisi.append(Avviso(id: "scontrini.daControllare", gravita: .daGuardare, icona: "receipt", testo: testo, destinazione: daControllare.count > 1 ? .archivio : .scontrino(s.persistentModelID)))
        }
        // mentre legge non c'è niente da fare; se si è fermata lo si dice
        if daLeggere > 0, !unica.inCorso {
            avvisi.append(Avviso(id: "scontrini.daLeggere", gravita: .daGuardare, icona: "doc.text.viewfinder",
                                 testo: daLeggere == 1 ? String(localized: "Una foto di scontrino ancora da leggere") : String(localized: "\(daLeggere) foto di scontrini ancora da leggere"), destinazione: .archivio))
        }
        return avvisi
    }

    #if DEBUG
    /// Coda, gruppi e ripresa con un testo riconosciuto finto: la "foto" contiene già le sue righe.
    static func autoverifica() async {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiIniziali.inserisciSeVuoto(ctx)
        func foto(_ t: String) -> Data { Data(t.utf8) }
        func ocr(_ d: Data) async throws -> [String] { String(decoding: d, as: UTF8.self).components(separatedBy: "\n") }
        func scontrini(_ stato: String? = nil) -> [Scontrino] { try! ctx.fetch(FetchDescriptor<Scontrino>(sortBy: [SortDescriptor(\.creatoIl)])).filter { stato == nil || $0.statoRaw == stato } }
        let oggi = formatoData("dd-MM-yyyy").string(from: Date()), ieri = formatoData("dd-MM-yyyy").string(from: Date().aggiungendo(giorni: -1))
        let bar = "BAR SPORT\nP.IVA 01255720169\nDOCUMENTO COMMERCIALE\nCAFFE 1,20\nCORNETTO 1,50\nTOTALE COMPLESSIVO 2,70\nPAGAMENTO CONTANTE 2,70\n\(oggi) 08:01"
        let lunga1 = "COOP\nP.IVA 00865220156\nDOCUMENTO COMMERCIALE\nPASTA 1,00\nRISO 2,00\nLATTE 1,29\nPANE 2,10", lunga2 = "LATTE 1,29\nPANE 2,10\nACQUA 2,34\nTOTALE COMPLESSIVO 8,73\nPAGAMENTO ELETTRONICO 8,73\n\(oggi) 09:10"
        let farmacia = "FARMACIA CENTRALE\nP.IVA 01234567897\nDOCUMENTO COMMERCIALE\nFARMACO 5,60\nTOTALE COMPLESSIVO 5,60\nPAGAMENTO ELETTRONICO 5,60\n\(oggi) 10:00"
        let coda = CodaScontrini()

        // una sessione: bar, spesa lunga in due foto, farmacia → tre scontrini e tre spese
        let sessione = Date(timeIntervalSinceNow: -600)
        aggiungi([bar, lunga1, lunga2, farmacia].map(foto), fine: sessione, in: ctx)
        assert(daLeggere(in: ctx) == 4 && scontrini().allSatisfy { $0.immagine != nil && $0.movimento == nil } && avvisi(in: ctx).map(\.id) == ["scontrini.daLeggere"])
        await coda.leggi(in: ctx, ocr: ocr)
        assert(scontrini("").map(\.totale) == [2.7, 8.73, 5.6] && scontrini().count == 3 && scontrini()[1].righe.count == 5, "\(scontrini().map { ($0.negozio, $0.totale, $0.statoRaw) })")
        assert(abs(Contabilita.totali(try! ctx.fetch(FetchDescriptor<Movimento>())).spese - 17.03) < 0.001 && avvisi(in: ctx).isEmpty && coda.rimaste == 0)

        // si esce dall'app a metà: di uno scontrino in due foto la prima era già letta, la seconda dà errore. Aspettano insieme, e con loro il
        // resto della sessione; un'altra sessione no. Alla riapertura si riprende senza rifare il lavoro
        struct Guasto: Error {}
        var letture: [String] = []
        func cambia(_ t: String, _ da: String, _ a: String) -> String { t.replacingOccurrences(of: da, with: a) }
        aggiungi([cambia(lunga1, "PASTA", "TONNO"), cambia(lunga2, "09:10", "12:15"), cambia(farmacia, "10:00", "12:30")].map(foto), fine: Date(timeIntervalSinceNow: -300), in: ctx)
        scontrini(Scontrino.daLeggere)[0].testoOCR = cambia(lunga1, "PASTA", "TONNO")
        aggiungi([foto(cambia(bar, "08:01", "11:30"))], fine: Date(timeIntervalSinceNow: -200), in: ctx)
        await coda.leggi(in: ctx) { d in
            letture.append(String(decoding: d.prefix(4), as: UTF8.self))
            if letture.count == 1 { throw Guasto() }
            return try await ocr(d)
        }
        assert(letture == ["LATT", "BAR "] && coda.rimaste == 3 && !coda.inCorso && scontrini(Scontrino.daLeggere).count == 3 && scontrini("").count == 4, "\(letture) \(scontrini().map { ($0.negozio, $0.totale, $0.statoRaw) })")
        await coda.leggi(in: ctx) { d in letture.append(String(decoding: d.prefix(4), as: UTF8.self)); return try await ocr(d) }
        assert(letture == ["LATT", "BAR ", "LATT", "FARM"] && scontrini("").count == 6 && scontrini("").filter { $0.righe.count == 5 }.count == 2 && coda.rimaste == 0, "\(letture)")

        // una foto che fa chiudere l'app: prima di leggerla è già segnata, e la seconda volta è già tra quelle da controllare, senza testo
        aggiungi([foto(cambia(bar, "08:01", "13:00"))], in: ctx)
        let pericolosa = scontrini(Scontrino.daLeggere)[0]
        var stati: [String] = []
        await coda.leggi(in: ctx) { _ in stati.append(pericolosa.statoRaw + "/" + pericolosa.testoOCR); throw Guasto() }
        (pericolosa.statoRaw, pericolosa.testoOCR) = (Scontrino.tentata, "")   // com'è nel database se l'app si chiude lì
        assert(coda.rimaste == 1 && daLeggere(in: ctx) == 1)
        await coda.leggi(in: ctx) { d in stati.append(pericolosa.statoRaw + "/" + pericolosa.testoOCR); return try await ocr(d) }
        assert(stati == ["tentata/", "daControllare/"] && pericolosa.statoRaw == "" && pericolosa.totale == 2.7, "\(stati) \(pericolosa.statoRaw)")

        // foto senza testo: resta, con il motivo
        aggiungi([foto("~")], in: ctx)
        await coda.leggi(in: ctx, ocr: ocr)
        assert(scontrini(Scontrino.daControllare).count == 1 && ScontrinoInRevisione.rivedi(scontrini(Scontrino.daControllare)[0], in: ctx).dubbi == [.testo] && avvisi(in: ctx).map(\.id) == ["scontrini.daControllare"])

        // due sessioni una dietro l'altra: restano in ordine e separate, e si sa quante foto non sono arrivate
        let altri = [bar, lunga1, lunga2, farmacia].map { foto($0.replacingOccurrences(of: oggi, with: ieri)) }
        var perse = await coda.accoda(2, in: ctx) { altri[$0] }
        assert(!coda.inCorso && coda.rimaste == 2)
        perse += await coda.accoda(3, in: ctx) { $0 == 0 ? nil : altri[$0 + 1] }
        let arrivi = scontrini(Scontrino.daLeggere).map(\.creatoIl)
        assert(perse == 1 && arrivi.count == 4 && arrivi[2].timeIntervalSince(arrivi[1]) > 1.5, "\(perse) \(arrivi)")
        // una foto che non si legge mai non resta in coda per sempre: se l'utente insiste diventa uno scontrino da scrivere a mano
        await coda.leggi(in: ctx) { _ in throw Guasto() }
        assert(coda.rimaste == 4 && !coda.inCorso)
        await coda.leggi(in: ctx, insisti: true) { _ in throw Guasto() }
        assert(coda.rimaste == 0 && scontrini(Scontrino.daControllare).count == 5)

        // uno scontrino in contanti del mese scorso spiega una parte dei contanti prelevati: la spesa supposta scende subito
        let contanti = DatiIniziali.contoContanti(in: ctx), scorso = Date().inizioMese.aggiungendo(giorni: -10)
        contanti.saldoInizialeData = scorso.aggiungendo(giorni: -1)
        let prelievo = Movimento(data: scorso, importo: 50, tipo: .giroconto, titolo: "Prelievo", origine: .banca, stato: .confermato)
        ctx.insert(prelievo)
        prelievo.conto = contanti
        Contanti.aggiorna(in: ctx)
        func supposta() -> Double { contanti.movimenti.filter { ($0.idEsterno ?? "").hasPrefix("senza-scontrino:") }.reduce(0) { $0 - $1.importo } }
        let prima = supposta()
        aggiungi([foto(cambia(bar, oggi, formatoData("dd-MM-yyyy").string(from: scorso)))], in: ctx)
        await coda.leggi(in: ctx, ocr: ocr)
        assert(prima > 30 && abs(prima - supposta() - 2.7) < 0.001, "contanti senza scontrino: \(prima) poi \(supposta())")
        // un file di tre giga aperto con l'app non si carica in memoria
        func memoria() -> Int { var u = rusage(); getrusage(RUSAGE_SELF, &u); return u.ru_maxrss }
        let enorme = URL.temporaryDirectory.appending(path: "prova-\(UUID().uuidString).txt"), occupata = memoria()
        defer { try? FileManager.default.removeItem(at: enorme) }
        FileManager.default.createFile(atPath: enorme.path, contents: nil)
        try! FileHandle(forWritingTo: enorme).truncate(atOffset: 3_000_000_000)
        let aperto = await apri(enorme, in: ctx)
        assert(aperto == nil && memoria() - occupata < 500_000_000, "\((memoria() - occupata) / 1_000_000) MB")
        print("CodaScontrini.autoverifica OK")
    }
    #endif
}
