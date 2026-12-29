import Foundation
import SwiftData

/// Prezzi da Yahoo Finance e cambi BCE da Frankfurter. Tutti gli errori sono silenziosi:
/// senza rete l'app continua con l'ultimo prezzo salvato (o quello inserito a mano).
enum Prezzi {
    typealias Listino = CalcoliInvestimenti.Listino
    typealias Quotazione = CalcoliInvestimenti.Quotazione
    typealias Chiusura = CalcoliInvestimenti.Chiusura

    /// UserDefaults: istante (secondi dal 1970) dell'ultimo aggiornamento riuscito.
    static let chiaveUltimoAggiornamento = "investimenti.prezziAggiornatiIl"

    static var ultimoAggiornamento: Date? {
        let t = UserDefaults.standard.double(forKey: chiaveUltimoAggiornamento)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// All'apertura: aggiorna solo se l'ultimo aggiornamento ha più di 6 ore, o se manca del tutto il cambio di una valuta in uso.
    static func aggiornaSeVecchi(in context: ModelContext) async {
        if let u = ultimoAggiornamento, Date().timeIntervalSince(u) < 6 * 3600, cambiMancanti(in: context).isEmpty { return }
        await aggiornaTutto(in: context)
    }

    private static var inCorso = false

    /// Aggiornamento manuale (pull-to-refresh): prezzi degli strumenti quotati con ticker e cambi delle valute presenti, tutti insieme.
    static func aggiornaTutto(in context: ModelContext) async {
        guard !inCorso else { return }
        inCorso = true
        defer { inCorso = false }

        let strumenti = (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { !$0.archiviato }))) ?? []
        let ticker = Set(strumenti.filter { !$0.valoreManuale }.compactMap(\.ticker).filter { !$0.isEmpty })
        let valute = valuteInUso(in: context)
        async let richiestaPrezzi = insieme(ticker) { await quotazione($0) }
        async let richiestaCambi = insieme(valute) { await cambioAttuale($0) }
        let (quotazioni, cambi) = await (richiestaPrezzi, richiestaCambi)
        var prezzi = 0
        for s in strumenti where s.esiste && !s.valoreManuale {
            // una quotazione in un'altra valuta (listino cambiato, valuta corretta a mano) non è il prezzo dello strumento
            if let q = quotazioni[s.ticker ?? ""], q.valuta == s.valuta {
                s.ultimoPrezzo = q.prezzo
                s.ultimoPrezzoData = q.data ?? Date()
                prezzi += 1
            }
        }
        for (valuta, c) in cambi { Portafoglio.salvaCambio(valuta, c) }
        // L'ora di aggiornamento è quella dei prezzi: se arrivano solo i cambi non si segna, così si riprova
        // alla prossima apertura (e la schermata non dice "aggiornato" con i prezzi fermi).
        if ticker.isEmpty ? (!cambi.isEmpty || valute.isEmpty) : prezzi > 0 {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: chiaveUltimoAggiornamento)
        }
        try? context.save()
    }

    /// Una richiesta per chiave, tutte insieme: se una è lenta le altre non aspettano in fila.
    static func insieme<V: Sendable>(_ chiavi: Set<String>, _ f: @escaping @Sendable (String) async -> V?) async -> [String: V] {
        await withTaskGroup(of: (String, V?).self) { gruppo in
            for k in chiavi { gruppo.addTask { (k, await f(k)) } }
            var risultato: [String: V] = [:]
            for await (k, v) in gruppo { risultato[k] = v }
            return risultato
        }
    }

    /// Strumenti col prezzo fermo da più di 7 giorni, dal più vecchio: Yahoo non risponde o il listino non esiste più.
    /// Quelli senza ticker no: il loro prezzo lo scrive l'utente quando vuole.
    static func fermi(_ strumenti: [Strumento], oggi: Date = Date()) -> [Strumento] {
        let limite = oggi.aggiungendo(giorni: -7)
        return strumenti.filter { !$0.archiviato && !$0.valoreManuale && !($0.ticker ?? "").isEmpty && ($0.ultimoPrezzoData ?? .distantPast) < limite && Portafoglio.quote($0) > 0 }
            .sorted { ($0.ultimoPrezzoData ?? .distantPast) < ($1.ultimoPrezzoData ?? .distantPast) }
    }

    // MARK: - Yahoo Finance

    /// Listini di uno strumento a partire dall'ISIN, quelli in euro per primi.
    static func cerca(isin: String) async -> [Listino] {
        guard let d = await scarica(urlRicerca(isin)) else { return [] }
        var trovati = CalcoliInvestimenti.listini(daRicerca: d)
        // la ricerca per ISIN spesso restituisce solo il listino principale (es. Londra):
        // cercando il nome completo arrivano anche XETRA, Milano, Amsterdam…
        if let nome = trovati.first(where: { $0.nome != $0.simbolo })?.nome,
           let d2 = await scarica(urlRicerca(nome)) {
            for l in CalcoliInvestimenti.listini(daRicerca: d2) where l.nome == nome && !trovati.contains(where: { $0.simbolo == l.simbolo }) {
                trovati.append(l)
            }
        }
        return CalcoliInvestimenti.ordinaPerEuro(trovati)
    }

    /// Gli strumenti nati da un file hanno solo l'ISIN: si cerca il listino nella loro valuta, una volta al giorno finché non c'è. Se Yahoo non li ha, vale il
    /// prezzo dell'ultimo acquisto, o quello scritto a mano.
    static func trovaListini(in context: ModelContext) async {
        let chiave = "investimenti.listini", oggi = calendario.startOfDay(for: Date())
        var cercati = UserDefaults.standard.dictionary(forKey: chiave) as? [String: Date] ?? [:]
        let senza = ((try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { !$0.archiviato && !$0.valoreManuale && $0.isin != "" }))) ?? [])
            .filter { ($0.ticker ?? "").isEmpty && cercati[$0.isin] != oggi && CalcoliInvestimenti.isinValido($0.isin) }
        guard !senza.isEmpty else { return }
        for s in senza {
            let isin = s.isin, listini = await cerca(isin: isin)
            cercati[isin] = oggi
            for l in listini.prefix(4) {
                guard let q = await quotazione(l.simbolo) else { continue }
                guard s.esiste, (s.ticker ?? "").isEmpty else { break }
                guard q.valuta == s.valuta else { continue }
                (s.ticker, s.ultimoPrezzo, s.ultimoPrezzoData) = (l.simbolo, q.prezzo, q.data ?? Date())
                if ["ETF", "Fund"].contains(l.tipo), s.tipo == .azione { s.tipo = .etf } else if l.tipo == "Equity", s.tipo == .etf { s.tipo = .azione }
                break
            }
        }
        UserDefaults.standard.set(cercati, forKey: chiave)
        try? context.save()
    }

    /// Chiusure giornaliere da `da` (e dai 10 giorni prima: la borsa può essere chiusa) ad `a`.
    static func chiusureGiornaliere(_ ticker: String, da: Date, a: Date) async -> [Chiusura] {
        let giorno = calendario.startOfDay(for: da)
        let parametri = ["period1": String(Int(giorno.aggiungendo(giorni: -10).timeIntervalSince1970)),
                         "period2": String(Int(calendario.startOfDay(for: a).aggiungendo(giorni: 1).timeIntervalSince1970)),
                         "interval": "1d"]
        guard let d = await scarica(urlGrafico(ticker, parametri)) else { return [] }
        return CalcoliInvestimenti.chiusure(daGrafico: d)
    }

    /// Chiusura del giorno (o dell'ultimo giorno di borsa precedente).
    static func prezzo(_ ticker: String, al data: Date) async -> Double? {
        CalcoliInvestimenti.chiusura(await chiusureGiornaliere(ticker, da: data, a: data), al: data)
    }

    /// Prezzo di adesso e valuta di un listino. La stessa risposta porta le chiusure mensili degli ultimi 5 anni, che restano sul telefono.
    static func quotazione(_ ticker: String) async -> Quotazione? {
        guard let d = await scarica(urlGrafico(ticker, ["range": "5y", "interval": "1mo"])) else { return nil }
        conserva(CalcoliInvestimenti.chiusure(daGrafico: d), di: ticker)
        return CalcoliInvestimenti.quotazione(daGrafico: d)
    }

    /// Chiusure mensili già scaricate, per ticker. In un file solo: il contenuto a telefono bloccato non si legge, ma i nomi dei file sì, e uno
    /// per strumento direbbe cosa possiedi.
    static var storici = (try? Data(contentsOf: fileStorici)).flatMap { try? JSONDecoder().decode([String: [Chiusura]].self, from: $0) } ?? [:]
    private static var fileStorici: URL { .cachesDirectory.appending(path: "storici.json") }

    private static func conserva(_ chiusure: [Chiusura], di ticker: String) {
        let mensili = CalcoliInvestimenti.mensili(chiusure)
        guard !mensili.isEmpty else { return }
        storici[ticker] = mensili
        try? JSONEncoder().encode(storici).write(to: fileStorici, options: [.atomic, .completeFileProtection])
    }

    /// Storico mensile sul telefono, dal più vecchio (vuoto se non è mai stato scaricato).
    static func storicoMensile(_ ticker: String) -> [Chiusura] { storici[ticker] ?? [] }

    /// Prezzo alla fine di un mese (primo giorno del mese), se è già sul telefono.
    static func chiusuraMensile(_ ticker: String, _ mese: Date) -> Double? { storicoMensile(ticker).first { $0.data == mese }?.prezzo }

    // MARK: - Cambi BCE

    /// 1 unità di `valuta` = x euro, all'ultimo fixing BCE o a una data (fixing del giorno lavorativo precedente).
    static func cambio(_ valuta: String, al data: Date = Date()) async -> Double? {
        if valuta == "EUR" { return 1 }
        return CalcoliInvestimenti.chiusura(await cambi(valuta, da: data, a: data), al: data)
    }

    /// Cambio di questo momento, da Yahoo: la stessa risposta porta quelli di fine mese degli ultimi 5 anni. Se non risponde vale l'ultimo
    /// fixing BCE, con i suoi fine mese.
    static func cambioAttuale(_ valuta: String) async -> Double? {
        if valuta == "EUR" { return 1 }
        if let q = await quotazione(storicoCambi(valuta)), q.valuta == "EUR" { return q.prezzo }
        let oggi = Date(), tutti = await cambi(valuta, da: oggi.aggiungendo(mesi: -60), a: oggi)
        conserva(tutti, di: storicoCambi(valuta))
        return CalcoliInvestimenti.chiusura(tutti, al: oggi)
    }

    /// Dove stanno i cambi di fine mese: il "ticker" di Yahoo.
    static func storicoCambi(_ valuta: String) -> String { valuta + "EUR=X" }

    /// 1 unità di `valuta` = x euro alla fine di un mese passato: il patrimonio di allora vale al cambio di allora. Quello di oggi per il
    /// mese in corso, o se di quel mese non si sa.
    static func cambio(_ valuta: String, aFine mese: Date, oggi: Date = Date()) -> Double {
        if valuta == "EUR" { return 1 }
        return (mese.inizioMese < oggi.inizioMese ? chiusuraMensile(storicoCambi(valuta), mese.inizioMese) : nil) ?? Portafoglio.cambio(valuta)
    }

    /// Tutti i fixing dell'intervallo con una richiesta sola (si parte 10 giorni prima: nei festivi la BCE non pubblica).
    static func cambi(_ valuta: String, da: Date, a: Date) async -> [Chiusura] {
        let formato = formatoData("yyyy-MM-dd")
        let intervallo = formato.string(from: da.aggiungendo(giorni: -10)) + ".." + formato.string(from: a)
        for indirizzo in ["https://api.frankfurter.dev/v1/\(intervallo)?base=\(valuta)&symbols=EUR", "https://api.frankfurter.app/\(intervallo)?from=\(valuta)&to=EUR"] {
            if let d = await scarica(URL(string: indirizzo)), let r = try? JSONDecoder().decode(RispostaCambi.self, from: d), !r.rates.isEmpty {
                return r.rates.compactMap { g, v in
                    guard let giorno = formato.date(from: g), let eur = v["EUR"], eur > 0 else { return nil }
                    return Chiusura(data: giorno, prezzo: eur)
                }
            }
        }
        return []
    }

    private struct RispostaCambi: Decodable { let rates: [String: [String: Double]] }

    private static func valuteInUso(in context: ModelContext) -> Set<String> {
        let strumenti = (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { !$0.archiviato && $0.valuta != "EUR" }))) ?? []
        let conti = (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { !$0.archiviato && $0.valuta != "EUR" }))) ?? []
        // pagato in franchi con una carta in euro: senza il cambio lo scontrino e il suo addebito non si riconoscono
        let scontrini = (try? context.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.valuta != "EUR" }))) ?? []
        return Set(strumenti.map(\.valuta) + conti.map(\.valuta) + scontrini.map(\.valuta))
    }

    /// Valute in uso senza nemmeno un cambio: fino ad allora varrebbero come l'euro, 1 a 1.
    static func cambiMancanti(in context: ModelContext) -> [String] { valuteInUso(in: context).filter { Portafoglio.cambioNoto($0) == nil }.sorted() }

    private static var cambiChiesti = Date.distantPast

    /// Per le pagine che dicono quanto vale adesso: richiede i cambi di più di un'ora fa (`subito`: tutti). Vero se ne è arrivato uno nuovo.
    static func aggiornaCambi(subito: Bool = false, in context: ModelContext) async -> Bool {
        let vecchi = valuteInUso(in: context).filter { subito || (Portafoglio.cambioDel($0).map { Date().timeIntervalSince($0) > 3_600 } ?? true) }
        // la pagina lo richiede a ogni salvataggio: senza rete non si insiste
        guard !vecchi.isEmpty, subito || Date().timeIntervalSince(cambiChiesti) > 60 else { return false }
        cambiChiesti = Date()
        let nuovi = await insieme(vecchi) { await cambioAttuale($0) }
        for (valuta, c) in nuovi { Portafoglio.salvaCambio(valuta, c) }
        return !nuovi.isEmpty
    }

    /// Appena nasce un conto o uno strumento in un'altra valuta, senza aspettare l'aggiornamento dei prezzi.
    static func scaricaCambiMancanti(in context: ModelContext) async {
        for (valuta, c) in await insieme(Set(cambiMancanti(in: context)), { await cambioAttuale($0) }) { Portafoglio.salvaCambio(valuta, c) }
    }

    // MARK: - Rete

    private static func urlRicerca(_ testo: String) -> URL? {
        var c = URLComponents(string: "https://query2.finance.yahoo.com/v1/finance/search")
        c?.queryItems = [URLQueryItem(name: "q", value: testo),
                         URLQueryItem(name: "quotesCount", value: "10"),
                         URLQueryItem(name: "newsCount", value: "0")]
        return c?.url
    }

    private static func urlGrafico(_ ticker: String, _ parametri: [String: String]) -> URL? {
        guard let simbolo = ticker.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        var c = URLComponents(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(simbolo)")
        c?.queryItems = parametri.map { URLQueryItem(name: $0.key, value: $0.value) }
        return c?.url
    }

    private static func scarica(_ url: URL?) async -> Data? {
        guard let url else { return nil }
        var richiesta = URLRequest(url: url, timeoutInterval: 10)
        // User-Agent generico: con quello completo di un browser Yahoo risponde 429 (verificato con curl)
        richiesta.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (dati, risposta) = try? await URLSession.senzaTracce.data(for: richiesta),
              (risposta as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return dati
    }
}
