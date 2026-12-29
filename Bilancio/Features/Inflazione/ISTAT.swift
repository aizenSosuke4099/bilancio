import Foundation
import SwiftData

/// Prezzi al consumo dell'ISTAT (indice NIC, mensile): quello generale, il carrello della spesa e le voci che servono a
/// `CalcoloInflazione`. Si scaricano tutti insieme con una richiesta uguale per tutti, che quindi non dice nulla di chi usa
/// l'app, e restano sul telefono per l'uso offline.
enum ISTAT {
    static let generale = "00"
    /// Beni alimentari, per la cura della casa e della persona: ciò che si compra al supermercato.
    nonisolated static let carrello = "FOODHPC"

    /// Codice della voce → mese ("2026-11") → indice, base 2025 = 100.
    typealias Serie = [String: [String: Double]]
    private(set) static var serie = (UserDefaults.standard.dictionary(forKey: chiaveSerie) as? Serie) ?? [:]

    private static let chiaveSerie = "istat.serie", chiaveIndirizzo = "istat.indirizzo", chiaveControllo = "istat.controllo"
    /// Ultima volta che il servizio ha risposto, bene o male (senza rete non conta).
    private static var controllo: Date? { UserDefaults.standard.object(forKey: chiaveControllo) as? Date }

    // MARK: Scaricamento

    /// 39 = base 2015 (fino a dicembre 2025), 85 = base 2025 (da gennaio 2026), 4 = indice. Il server rifiuta gli indirizzi
    /// con un tratto più lungo di 260 caratteri: lo controlla `autoverifica`.
    static var indirizzo: String {
        let codici = Set(CalcoloInflazione.codici.values.flatMap { $0.split(separator: "+").map(String.init) }).union([generale, carrello])
        return "https://esploradati.istat.it/SDMXWS/rest/data/IT1,167_745,1.0/M.IT.39+85.4.\(codici.sorted().joined(separator: "+"))?startPeriod=2025-01"
    }

    private static var inCorso: Task<Void, Never>?

    /// All'avvio e aprendo la pagina: se una richiesta è già partita si aspetta quella (il servizio può metterci 15 secondi).
    static func aggiornaSeServe() async {
        let scarico = inCorso ?? Task { await scarica(oggi: Date()); inCorso = nil }
        inCorso = scarico
        await scarico.value
    }

    private static func scarica(oggi: Date) async {
        let memoria = UserDefaults.standard, indirizzo = indirizzo
        let voci = memoria.string(forKey: chiaveIndirizzo) == indirizzo   // false se una versione nuova dell'app ne chiede altre
        guard daScaricare(ultimo: voci ? ultimoMese() : nil, controllo: controllo, oggi: oggi) else { return }
        var richiesta = URLRequest(url: URL(string: indirizzo)!, timeoutInterval: 60)
        richiesta.setValue("application/vnd.sdmx.data+csv;version=1.0.0", forHTTPHeaderField: "Accept")
        guard let (dati, risposta) = try? await URLSession.senzaTracce.data(for: richiesta) else { return }   // senza rete si riprova alla prossima apertura
        memoria.set(oggi, forKey: chiaveControllo)
        guard (risposta as? HTTPURLResponse)?.statusCode == 200 else { return }
        let nuova = leggiCSV(String(decoding: dati, as: UTF8.self))
        // risposta strana o più vecchia di ciò che c'è già: si tengono i dati vecchi
        guard let mese = ultimoMese(nuova), mese >= ultimoMese() ?? .distantPast else { return }
        serie = nuova
        memoria.set(nuova, forKey: chiaveSerie)
        memoria.set(indirizzo, forKey: chiaveIndirizzo)
    }

    /// Al massimo una volta al giorno, e solo da quando può essere uscito il mese dopo l'ultimo che c'è.
    static func daScaricare(ultimo: Date?, controllo: Date?, oggi: Date) -> Bool {
        if let controllo, calendario.isDate(controllo, inSameDayAs: oggi) { return false }
        return ultimo.map { oggi >= $0.aggiungendo(mesi: 2) } ?? true
    }

    /// CSV SDMX, con le colonne trovate dall'intestazione. I valori in base 2015 si dividono per la loro media del 2025:
    /// così la serie prosegue nella base nuova senza salti e le variazioni annue sono quelle ufficiali.
    static func leggiCSV(_ testo: String) -> Serie {
        let righe = testo.split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        guard let testa = righe.first, let cBase = testa.firstIndex(of: "DATA_TYPE"), let cCodice = testa.firstIndex(of: "ECOICOP_2"),
              let cMese = testa.firstIndex(of: "TIME_PERIOD"), let cValore = testa.firstIndex(of: "OBS_VALUE") else { return [:] }
        var base2015: Serie = [:], base2025: Serie = [:]
        for r in righe.dropFirst() where r.count > max(cBase, cCodice, cMese, cValore) {
            guard let v = Double(r[cValore]), v > 0 else { continue }
            if r[cBase] == "85" { base2025[r[cCodice], default: [:]][r[cMese]] = v } else { base2015[r[cCodice], default: [:]][r[cMese]] = v }
        }
        for (codice, valori) in base2015 {
            let del2025 = valori.filter { $0.key.hasPrefix("2025-") }.values
            guard del2025.count == 12 else { continue }
            let media = del2025.reduce(0, +) / 12
            base2025[codice, default: [:]].merge(valori.mapValues { $0 / media * 100 }) { nuovo, _ in nuovo }
        }
        return base2025
    }

    // MARK: Lettura

    static func chiaveMese(_ d: Date) -> String {
        let c = calendario.dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    static func mese(_ chiave: String) -> Date? {
        let p = chiave.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2 else { return nil }
        return calendario.date(from: DateComponents(year: p[0], month: p[1], day: 1))
    }

    /// Ultimo mese pubblicato.
    static func ultimoMese(_ serie: Serie = serie) -> Date? { serie[generale]?.keys.max().flatMap(mese) }

    /// Indice di una voce in un mese. "0116+0117" (frutta e verdura) è la media delle due.
    static func indice(_ codice: String, _ mese: Date, in serie: Serie = serie) -> Double? {
        let chiave = chiaveMese(mese)
        let valori = codice.split(separator: "+").map { serie[String($0)]?[chiave] }
        guard !valori.isEmpty, !valori.contains(nil) else { return nil }
        return valori.compactMap { $0 }.reduce(0, +) / Double(valori.count)
    }

    /// Inflazione ufficiale dell'ultimo mese pubblicato: indice generale contro lo stesso mese dell'anno prima.
    static func ultimaVariazioneAnnua(_ serie: Serie = serie) -> (mese: Date, valore: Double)? {
        guard let m = ultimoMese(serie), let ora = indice(generale, m, in: serie), let prima = indice(generale, m.aggiungendo(mesi: -12), in: serie) else { return nil }
        return (m, ora / prima - 1)
    }

    // MARK: Avviso

    /// Fonte per `Avvisi`: nel 2026 l'ISTAT ha cambiato servizio e il confronto è rimasto fermo per mesi senza che si vedesse.
    static func avvisi() -> [Avviso] { [avviso(ultimo: ultimoMese(), controllo: controllo)].compactMap { $0 } }

    /// Un mese esce a metà di quello dopo (gennaio, il più lento, a fine febbraio). Se il servizio risponde e a tre mesi
    /// dall'ultimo non c'è ancora nulla, si è fermato lui. Senza rete non si può dire, quindi niente avviso. Si dice, ma non è un problema da
    /// risolvere: un allarme rosso per mesi nasconderebbe quelli dei conti.
    static func avviso(ultimo: Date?, controllo: Date?) -> Avviso? {
        guard let controllo else { return nil }
        if let ultimo {
            guard controllo >= ultimo.aggiungendo(mesi: 3) else { return nil }
            return Avviso(id: "istat-\(chiaveMese(ultimo))", gravita: .daGuardare, icona: "chart.line.flattrend.xyaxis",
                          testo: String(localized: "Ultimi prezzi ISTAT: \(ultimo.meseAnno). Il servizio non ne dà di nuovi, quindi l'inflazione non è aggiornata."), destinazione: .inflazione)
        }
        return Avviso(id: "istat-vuoto", gravita: .daGuardare, icona: "chart.line.flattrend.xyaxis",
                      testo: String(localized: "I prezzi ISTAT non si scaricano, quindi l'inflazione non si può calcolare."), destinazione: .inflazione)
    }

    #if DEBUG
    static func autoverifica() {
        func g(_ a: Int, _ m: Int, _ d: Int = 1) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
        // indice generale vero: il 2025 in base 2015, novembre 2026 in base 2025. L'ISTAT ha pubblicato +5,4%
        let del2025 = [121.9, 122.1, 122.5, 122.6, 122.5, 122.7, 123.2, 123.3, 123.1, 122.7, 122.4, 122.6]
        let csv = "DATAFLOW,DATA_TYPE,MEASURE,ECOICOP_2,TIME_PERIOD,OBS_VALUE,OBS_STATUS\n"
            + del2025.enumerated().map { "x,39,4,00,2025-\(String(format: "%02d", $0 + 1)),\($1),\n" }.joined()
            + "x,85,4,00,2026-11,105.2,\nx,85,4,00,2026-12,,\nx,39,4,01,2025-01,100,\nx,85,4,0116,2026-11,110,\nx,85,4,0117,2026-11,120,\n"
        let s = leggiCSV(csv)
        let u = ultimaVariazioneAnnua(s)
        precondition(u?.mese == g(2026, 11).inizioMese && ((u?.valore ?? 0) * 1000).rounded() == 54, "raccordo: \(String(describing: u))")
        precondition(abs((s[generale]!.filter { $0.key.hasPrefix("2025") }.values.reduce(0, +)) / 12 - 100) < 1e-9)
        precondition(s["01"] == nil, "una voce senza tutto il 2025 non si può raccordare")
        precondition(indice("0116+0117", g(2026, 11), in: s) == 115 && indice("0116+09", g(2026, 11), in: s) == nil)
        precondition(leggiCSV("<HTML>Bad Request</HTML>").isEmpty && leggiCSV("").isEmpty)
        // un tratto dell'indirizzo oltre i 260 caratteri e il server risponde 400
        precondition(URL(string: indirizzo)!.pathComponents.allSatisfy { $0.count <= 260 }, "troppe voci ISTAT in una richiesta sola")
        // si scarica una volta al giorno, e solo quando può essere uscito un mese nuovo
        precondition(daScaricare(ultimo: nil, controllo: nil, oggi: g(2027, 1, 5)))
        precondition(!daScaricare(ultimo: g(2026, 11), controllo: g(2026, 12, 20), oggi: g(2026, 12, 31)))
        precondition(daScaricare(ultimo: g(2026, 11), controllo: g(2026, 12, 20), oggi: g(2027, 1, 2)))
        precondition(!daScaricare(ultimo: g(2026, 11), controllo: g(2027, 1, 2), oggi: g(2027, 1, 2)))
        // gennaio esce a fine febbraio: avviso solo se a marzo il servizio risponde ancora senza
        precondition(avviso(ultimo: g(2026, 12), controllo: g(2027, 2, 25)) == nil && avviso(ultimo: g(2026, 12), controllo: g(2027, 3, 2))?.gravita == .daGuardare)
        precondition(avviso(ultimo: nil, controllo: nil) == nil && avviso(ultimo: nil, controllo: g(2027, 1, 2)) != nil)
        print("ISTAT.autoverifica OK")
    }
    #endif
}
