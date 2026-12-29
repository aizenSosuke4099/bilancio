import Foundation
import SwiftData

/// Dal denaro che esce dal conto alle quote sugli strumenti, senza chiedere nulla. Comanda la banca: data e importo sono quelli
/// veri. Il calendario dei piani scrive l'addebito solo sui conti che l'app non vede.
enum PAC {
    private static var inCorso = false, daRifare = false

    /// Da chiamare quando arrivano movimenti o cambia un piano o uno strumento: riguarda sempre tutti i movimenti ancora senza
    /// operazioni, quindi non conta chi è arrivato prima.
    static func generaSeServe(in context: ModelContext) async {
        daRifare = true
        guard !inCorso else { return }
        inCorso = true
        defer { inCorso = false }
        while daRifare {
            daRifare = false
            if context.hasChanges { try? context.save() }   // le ricerche per relazione leggono ciò che è salvato
            genera(in: context)
            creaProdotti(in: context)
            assegna(in: context)
            if context.hasChanges { try? context.save() }
            await Prezzi.trovaListini(in: context)
            await completa(in: context)
        }
    }

    // MARK: Calendario

    /// Addebiti dei piani sui conti non collegati, già confermati. Su un conto collegato li porta la banca.
    static func genera(in context: ModelContext, oggi: Date = Date()) {
        let r = Riferimenti(context)
        for (piano, _) in r.piani where piano.conto?.ebAccountUid == nil && piano.importoMensile > 0 {
            for mese in CalcoliInvestimenti.mesiDaGenerare(ultimaGenerazione: piano.ultimaGenerazione, giorno: piano.giorno, oggi: oggi) {
                piano.ultimaGenerazione = mese
                let data = CalcoliInvestimenti.dataEsecuzione(mese: mese, giorno: piano.giorno)
                // l'addebito vero c'è già (estratto importato, conto collegato dopo)
                let giaArrivato = Contabilita.movimenti(da: data.aggiungendo(giorni: -Abbinamento.giorniTolleranza), a: data.aggiungendo(giorni: Abbinamento.giorniAddebito + 1), in: context)
                    .contains { $0.tipo == .investimento && r.piano(per: $0, Nome($0)) === piano }
                guard !giaArrivato else { continue }
                context.insert(Movimento(data: data, importo: -piano.importoMensile, tipo: .investimento, titolo: titolo(piano), origine: .pac,
                                         stato: .confermato, conto: piano.conto))
            }
        }
    }

    private static func titolo(_ p: PianoPAC) -> String { String(localized: "PAC \(p.nome)") }

    // MARK: Assegnazione

    /// Le parole con cui si riconosce una piattaforma o un movimento, calcolate una volta sola.
    private struct Nome {
        let parole: Set<String>
        let chiave: String

        init(_ piattaforma: String) { parole = Classificatore.parole(piattaforma); chiave = Classificatore.chiave(piattaforma) }
        init(_ m: Movimento) { parole = Classificatore.parole(m.titolo + " " + m.descrizioneOriginale); chiave = m.chiave }

        /// Il movimento parla di questa piattaforma: tutte le parole del suo nome sono nel titolo o nella descrizione, in qualunque ordine.
        func èIn(_ movimento: Nome) -> Bool { !parole.isEmpty && (parole.isSubset(of: movimento.parole) || chiave == movimento.chiave) }
    }

    /// Strumenti e piani attivi, letti una volta sola.
    private struct Riferimenti {
        let strumenti: [(strumento: Strumento, nome: Nome)]
        let piani: [(piano: PianoPAC, nome: Nome)]

        init(_ context: ModelContext) {
            strumenti = ((try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { !$0.archiviato }))) ?? []).map { ($0, Nome($0.piattaforma)) }
            piani = ((try? context.fetch(FetchDescriptor<PianoPAC>(predicate: #Predicate { $0.attivo }))) ?? []).filter { $0.allocazioni.contains { $0.strumento != nil } }.map { ($0, Nome($0.piattaforma)) }
        }

        /// Piano a cui appartiene un addebito: quello scritto dal calendario ha il suo nome, gli altri nominano la piattaforma.
        /// Con due piani sulla stessa piattaforma vale quello con l'importo più vicino.
        func piano(per m: Movimento, _ nome: Nome) -> PianoPAC? {
            piani.first { m.origine == .pac && m.titolo == titolo($0.piano) }?.piano
                ?? piani.filter { $0.nome.èIn(nome) }.map(\.piano).min { abs($0.importoMensile + m.importo) < abs($1.importoMensile + m.importo) }
        }
        func suPiattaforma(di nome: Nome) -> [Strumento] { strumenti.filter { $0.nome.èIn(nome) }.map(\.strumento) }
    }

    private static func senzaOperazioni(in context: ModelContext) -> [Movimento] {
        let tipo = TipoMovimento.investimento.rawValue
        return (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.tipoRaw == tipo && $0.operazioni.isEmpty }, sortBy: [SortDescriptor(\.data)]))) ?? []
    }

    /// Mette ogni movimento di investimento sugli strumenti giusti. Quelli non chiari restano `daAssegnare`.
    static func assegna(in context: ModelContext) {
        let r = Riferimenti(context)
        // l'utente ha detto che non era un investimento: le quote comprate con quel movimento non esistono
        let tipo = TipoMovimento.investimento.rawValue
        for op in (try? context.fetch(FetchDescriptor<Operazione>(predicate: #Predicate { $0.movimento != nil && $0.movimento?.tipoRaw != tipo }))) ?? [] where !op.tipo.provento { context.delete(op) }
        riconosci(r, in: context)
        var ultimeVolte: [String: [Parte]?] = [:]
        for m in senzaOperazioni(in: context) where m.esiste {
            guard m.valutaOriginale == nil || m.cambioStorico else { continue }   // l'importo in euro è ancora provvisorio
            guard let parti = parti(di: m, r, &ultimeVolte, in: context), parti.allSatisfy({ Portafoglio.cambioNoto($0.strumento.valuta) != nil }) else { continue }
            registra(m, parti, in: context)
            ultimeVolte[controparte(m)] = nil   // il prossimo della stessa controparte segue questo
        }
    }

    private static let chiaveCreati = "investimenti.creati"

    /// Un fondo pensione o una gestione hanno un prodotto solo: nasce col primo versamento, e i prossimi ci vanno da soli. Una volta sola: se l'utente lo
    /// elimina, o ne ha già uno con quel nome, non torna.
    static func creaProdotti(in context: ModelContext) {
        let ci = ((try? context.fetch(FetchDescriptor<Strumento>())) ?? []).map { Nome($0.piattaforma) }
        var creati = Set(UserDefaults.standard.stringArray(forKey: chiaveCreati) ?? [])
        for m in senzaOperazioni(in: context) where m.importo < 0 {
            let nome = Nome(m)
            guard let v = ArchivioEsercenti.prodotto(nominatoIn: LetturaMovimento(DatiMovimento(m)).testo), let tipo = v.prodotto, !ci.contains(where: { $0.èIn(nome) }), creati.insert(v.nome).inserted else { continue }
            let s = Strumento(nome: v.nome, isin: "", tipo: tipo, piattaforma: v.nome, valuta: m.conto?.valuta ?? "EUR")
            s.fondoPensioneItaliano = v.sottocategoria == "pensione"
            if tipo == .fondoPensione, !s.fondoPensioneItaliano { s.paese = "CH" }
            context.insert(s)
        }
        UserDefaults.standard.set(creati.sorted(), forKey: chiaveCreati)
        if context.hasChanges { try? context.save() }
    }

    /// Un bonifico alla piattaforma di uno strumento è un investimento anche se sembrava una spesa o la ricarica di un altro conto
    /// (Fineco è anche una banca), a meno che quel conto non sia davvero nell'app.
    private static func riconosci(_ r: Riferimenti, in context: ModelContext) {
        let conti = ((try? context.fetch(FetchDescriptor<Conto>())) ?? []).map { Classificatore.chiave($0.nome + " " + $0.istituto) }
        let tipo = TipoMovimento.investimento.rawValue
        for nome in Dictionary(r.strumenti.map { ($0.nome.chiave, $0.nome) }, uniquingKeysWith: { a, _ in a }).values {
            let parole = nome.parole, chiave = nome.chiave
            guard !parole.isEmpty, !conti.contains(where: { $0.contains(chiave) }) else { continue }
            for m in (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.chiave.contains(chiave) && $0.tipoRaw != tipo }))) ?? []
            where parole.isSubset(of: Classificatore.parole(m.titolo)) && m.rimborsoDi == nil && (m.fonte == .segno || (m.tipo == .giroconto && m.fonte == .archivio)) {
                m.tipo = .investimento
                m.categoria = nil
                m.sottocategoria = ""
                m.fonte = .archivio
            }
        }
    }

    typealias Parte = (strumento: Strumento, quota: Double)

    /// Dove vanno i soldi di un movimento e in che proporzione (0…1). nil = non è chiaro, lo dice l'utente.
    private static func parti(di m: Movimento, _ r: Riferimenti, _ ultimeVolte: inout [String: [Parte]?], in context: ModelContext) -> [Parte]? {
        let nome = Nome(m)
        // la descrizione porta l'ISIN
        if let s = r.strumenti.first(where: { !$0.strumento.isin.isEmpty && nome.parole.contains($0.strumento.isin.lowercased()) }) { return [(s.strumento, 1)] }
        if m.importo < 0, let p = r.piano(per: m, nome) {
            aggiorna(p, con: m, in: context)
            let allocazioni = p.allocazioni.filter { $0.strumento != nil }
            let valide = CalcoliInvestimenti.indiciValidi(allocazioni.map(\.validaDal), al: m.data).map { allocazioni[$0] }
            return valide.map { ($0.strumento!, $0.percentuale / 100) }
        }
        let ultima = ultimeVolte[controparte(m)] ?? comeUltimaVolta(m, in: context)
        ultimeVolte[controparte(m)] = .some(ultima)
        if let ultima { return ultima }
        let suoi = r.suPiattaforma(di: nome)
        // un fondo, una gestione, un fondo pensione: se lì c'è solo quello, è un versamento
        if suoi.count == 1, suoi[0].valoreManuale { return [(suoi[0], 1)] }
        // non si sa su quale, ma è già nella situazione iniziale di tutti
        if !suoi.isEmpty, suoi.allSatisfy({ compreso(m, in: $0) }) { return [(suoi[0], 1)] }
        return nil
    }

    private static func controparte(_ m: Movimento) -> String { m.chiave + (m.importo < 0 ? "-" : "+") }

    /// Stessa controparte, stesso verso: la ripartizione dell'ultimo movimento già assegnato, da un piano o dall'utente.
    private static func comeUltimaVolta(_ m: Movimento, in context: ModelContext) -> [Parte]? {
        guard !m.chiave.isEmpty else { return nil }
        let chiave = m.chiave, tipo = TipoMovimento.investimento.rawValue
        let precedenti = (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.chiave == chiave && $0.tipoRaw == tipo && !$0.operazioni.isEmpty },
                                                                       sortBy: [SortDescriptor(\.data, order: .reverse)]))) ?? []
        for p in precedenti where (p.importo < 0) == (m.importo < 0) {
            let operazioni = p.operazioni.filter { !$0.soloMemoria && $0.strumento?.archiviato == false }
            let totale = Portafoglio.versatoEUR(operazioni)
            if totale != 0 { return operazioni.map { ($0.strumento!, Portafoglio.versatoEUR([$0]) / totale) } }
        }
        return nil
    }

    /// La banca (o un estratto) dice quando il piano parte davvero.
    private static func aggiorna(_ p: PianoPAC, con m: Movimento, in context: ModelContext) {
        guard m.idEsterno != nil else { return }
        // il calendario aveva già scritto lo stesso addebito con un altro importo: vale quello vero
        for scritto in Contabilita.movimenti(da: m.data.aggiungendo(giorni: -Abbinamento.giorniAddebito), a: m.data.aggiungendo(giorni: Abbinamento.giorniTolleranza + 1), in: context)
        where scritto.origine == .pac && scritto.idEsterno == nil && scritto.titolo == titolo(p) { context.delete(scritto) }
        p.ultimaGenerazione = max(p.ultimaGenerazione ?? .distantPast, m.data.inizioMese)
        if p.conto == nil { p.conto = m.conto }
        if p.conto?.ebAccountUid != nil { p.giorno = m.data.giorno }
    }

    /// Era già successo quando hai scritto la «Situazione iniziale» dello strumento: c'è già dentro.
    static func compreso(_ m: Movimento, in s: Strumento) -> Bool {
        guard let inizio = Portafoglio.situazioneIniziale(s) else { return false }
        return calendario.startOfDay(for: m.data) <= calendario.startOfDay(for: inizio.data)
    }

    /// Crea le operazioni di un movimento, con la data e l'importo veri. Le quote degli strumenti quotati le mette `completa`.
    static func registra(_ m: Movimento, _ parti: [Parte], in context: ModelContext) {
        func operazione(_ s: Strumento, _ importo: Double, cambio: Double) {
            let tipo: TipoOperazione = s.valoreManuale ? (m.importo < 0 ? .versamento : .prelievo) : (m.importo < 0 ? .acquisto : .vendita)
            let op = Operazione(data: m.data, tipo: tipo, quote: 0, prezzo: 0, importo: importo, cambioEUR: cambio)
            context.insert(op)
            op.strumento = s
            op.movimento = m
        }
        let nuove = parti.filter { !compreso(m, in: $0.strumento) }
        guard !nuove.isEmpty else { return operazione(parti[0].strumento, 0, cambio: 1) }   // solo per ricordare che è a posto
        // già scritte a mano sugli strumenti: si collegano, non si raddoppiano
        let aMano = nuove.flatMap(\.strumento.operazioni).filter { op in
            op.movimento == nil && op.natura.isEmpty && (m.importo < 0 ? op.tipo.entraCapitale : op.tipo.esceCapitale) && !Portafoglio.èSituazioneIniziale(op)
                && abs(Abbinamento.giorni(da: m.data, a: op.data)) <= Abbinamento.giorniAddebito
        }
        if !aMano.isEmpty, abs(abs(Portafoglio.versatoEUR(aMano)) - abs(m.importo)) <= max(1, abs(m.importo) * 0.005) {
            for op in aMano { op.movimento = m }
            return
        }
        for (s, quota) in nuove {
            // stessa valuta del conto: l'importo è esatto, senza passare dagli euro
            let cambio = m.valutaOriginale == s.valuta ? m.importo / (m.importoOriginale ?? m.importo) : Portafoglio.cambio(s.valuta)
            operazione(s, abs(m.importo) * quota / cambio, cambio: cambio)
        }
    }

    /// La piattaforma è chiusa e i soldi sono rientrati: erano solo passati di là. Vale anche per gli altri movimenti con lo stesso nome.
    static func chiudi(_ movimenti: [Movimento], in context: ModelContext) {
        for m in movimenti {
            (m.tipo, m.categoria, m.sottocategoria, m.fonte) = (.giroconto, nil, "", .regola)
            Classificatore.impara(chiave: m.chiave, tipo: .giroconto, categoria: nil, sottocategoria: "", titolo: m.titolo, in: context)
        }
        try? context.save()
    }

    /// Scelta dell'utente: vale per questi movimenti e, da lì in poi, per i prossimi della stessa controparte.
    static func assegna(_ movimenti: [Movimento], a s: Strumento, in context: ModelContext) async {
        for m in movimenti {
            for op in Array(m.operazioni) { context.delete(op) }
            registra(m, [(s, 1)], in: context)
        }
        try? context.save()
        await completa(in: context)
    }

    // MARK: Quote

    /// Mette prezzo e quote agli acquisti che li aspettano, con la chiusura di quel giorno. Se non si scarica si riprova alla
    /// prossima apertura: usare in silenzio il prezzo di oggi darebbe quote sbagliate per sempre.
    static func completa(in context: ModelContext, oggi: Date = Date(),
                         prezzi: @escaping @Sendable (String, Date, Date) async -> [CalcoliInvestimenti.Chiusura] = { await Prezzi.chiusureGiornaliere($0, da: $1, a: $2) },
                         cambi: @escaping @Sendable (String, Date, Date) async -> [CalcoliInvestimenti.Chiusura] = { await Prezzi.cambi($0, da: $1, a: $2) }) async {
        // la chiusura di oggi c'è solo domani
        let inizioOggi = calendario.startOfDay(for: oggi), acquisto = TipoOperazione.acquisto.rawValue, vendita = TipoOperazione.vendita.rawValue
        let sospese = ((try? context.fetch(FetchDescriptor<Operazione>(predicate: #Predicate {
            $0.quote == 0 && $0.importo > 0 && $0.data < inizioOggi && ($0.tipoRaw == acquisto || $0.tipoRaw == vendita)
        }))) ?? []).filter { $0.strumento?.valoreManuale == false }
        guard let primo = sospese.map(\.data).min() else { return }
        let ticker = Set(sospese.compactMap { $0.strumento?.ticker }.filter { !$0.isEmpty })
        let valute = Set(sospese.compactMap { $0.strumento?.valuta }).subtracting(["EUR"])
        async let chiusure = Prezzi.insieme(ticker) { await prezzi($0, primo, oggi) }
        async let fixing = Prezzi.insieme(valute) { await cambi($0, primo, oggi) }
        let (listini, listiniCambi) = await (chiusure, fixing)
        for op in sospese where op.esiste && op.inAttesaDelPrezzo {
            guard let s = op.strumento else { continue }
            let t = s.ticker ?? ""
            // senza ticker l'unico prezzo è quello scritto a mano
            guard let prezzo = t.isEmpty ? s.ultimoPrezzo : CalcoliInvestimenti.chiusura(listini[t] ?? [], al: op.data), prezzo > 0 else { continue }
            if s.valuta != "EUR", op.movimento?.valutaOriginale != s.valuta {
                guard let cambio = CalcoliInvestimenti.chiusura(listiniCambi[s.valuta] ?? [], al: op.data) else { continue }
                op.importo *= op.cambioEUR / cambio   // gli euro usciti dal conto restano quelli
                op.cambioEUR = cambio
            }
            if t.isEmpty, let scritto = s.ultimoPrezzoData { op.nota = String(localized: "Al prezzo del \(scritto.giornoMese)").eliso }
            let quote = op.importo / (s.tipo == .obbligazione ? prezzo / 100 : prezzo), possedute = Portafoglio.quote(s)
            op.prezzo = prezzo
            // non si vende alla chiusura esatta: se manca poco a tutto, era tutto
            op.quote = op.tipo == .vendita && possedute > 0 && quote > possedute * 0.97 ? possedute : quote
        }
        try? context.save()
    }

    // MARK: Da assegnare

    /// Soldi usciti verso un investimento senza sapere su quale strumento: contano nel patrimonio per quanto è stato versato.
    struct DaAssegnare: Identifiable {
        /// Controparte.
        let titolo: String
        let movimenti: [Movimento]
        /// Riguarda strumenti che sono nell'app: un rientro è una vendita ancora da registrare e toglie valore. Altrimenti i soldi
        /// tornano da qualcosa che l'app non ha mai visto.
        fileprivate let conosciuta: Bool
        var id: String { titolo }
        /// Versato meno rientrato.
        func importo(prima fine: Date = .distantFuture) -> Double {
            let netto = movimenti.reduce(0) { $1.data < fine ? $0 - $1.importo : $0 }
            return conosciuta ? netto : max(0, netto)
        }
    }

    /// Dal più grande. Vale per tutte le schermate: `Contabilita.investimenti` li somma agli strumenti.
    static func daAssegnare(in context: ModelContext) -> [DaAssegnare] {
        let movimenti = senzaOperazioni(in: context)
        guard !movimenti.isEmpty else { return [] }
        let r = Riferimenti(context)
        return Dictionary(grouping: movimenti, by: \.titolo).map { titolo, lista in
            DaAssegnare(titolo: titolo, movimenti: lista, conosciuta: !r.suPiattaforma(di: Nome(lista[0])).isEmpty || puòEssereUnaVendita(lista, r))
        }
        .filter { $0.importo() != 0 }
        .sorted { $0.importo() > $1.importo() }
    }

    /// Soldi rientrati da una controparte sconosciuta ("RIMBORSO TITOLI SCADUTI"): possono venire da uno strumento che c'era già
    /// quel giorno e che vale abbastanza. Quelli di prima della situazione iniziale no.
    private static func puòEssereUnaVendita(_ movimenti: [Movimento], _ r: Riferimenti) -> Bool {
        let rientrati = movimenti.filter { $0.importo > 0 }
        guard !rientrati.isEmpty, movimenti.reduce(0, { $0 + $1.importo }) <= r.strumenti.reduce(0, { $0 + Portafoglio.valoreEUR($1.strumento) }) else { return false }
        return rientrati.contains { m in r.strumenti.contains { s, _ in s.operazioni.contains { $0.data < m.data } && !compreso(m, in: s) } }
    }
}

#if DEBUG
extension PAC {
    /// Movimenti della banca, piani e strumenti in ogni ordine di arrivo, senza rete: i prezzi li dà la prova.
    static func autoverifica() async {
        let cambioPrima = UserDefaults.standard.double(forKey: "cambio.CHF")
        defer { UserDefaults.standard.set(cambioPrima, forKey: "cambio.CHF") }
        Portafoglio.salvaCambio("CHF", 1.08)
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d))! }
        var ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        func nuovo() { ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))) }
        func conto(_ nome: String, collegato: Bool = true, valuta: String = "EUR") -> Conto {
            let c = Conto(nome: nome, tipo: .corrente)
            c.valuta = valuta
            if collegato { c.ebAccountUid = nome }
            ctx.insert(c)
            return c
        }
        @discardableResult
        func banca(_ data: Date, _ importo: Double, _ titolo: String, _ conto: Conto, _ descrizione: String = "", tipo: TipoMovimento = .investimento, fonte: FonteClassificazione = .archivio) -> Movimento {
            let m = Movimento(data: data, importo: importo, tipo: tipo, titolo: titolo, origine: .banca, stato: .confermato, conto: conto)
            Contabilita.imposta(m, importoInValuta: importo, valuta: conto.valuta)
            m.cambioStorico = true
            m.idEsterno = UUID().uuidString
            m.chiave = Classificatore.chiave(titolo)
            m.descrizioneOriginale = descrizione
            m.fonte = fonte
            ctx.insert(m)
            return m
        }
        func strumento(_ nome: String, _ piattaforma: String, _ tipo: TipoStrumento = .etf, isin: String = "", valuta: String = "EUR") -> Strumento {
            let s = Strumento(nome: nome, isin: isin, tipo: tipo, piattaforma: piattaforma, valuta: valuta)
            if tipo.quotato { s.ticker = nome }
            ctx.insert(s)
            return s
        }
        func situazione(_ s: Strumento, _ data: Date, _ importo: Double, quote: Double = 0) {
            let op = Operazione(data: data, tipo: s.valoreManuale ? .versamento : .acquisto, quote: quote, prezzo: 0, importo: importo)
            op.nota = "Situazione iniziale"
            ctx.insert(op)
            op.strumento = s
        }
        func piano(_ nome: String, _ piattaforma: String, _ importo: Double, giorno: Int = 1, conto: Conto?, dal: Date, _ parti: [(Strumento, Double)]) -> PianoPAC {
            let p = PianoPAC(nome: nome, piattaforma: piattaforma, importoMensile: importo, giorno: giorno)
            ctx.insert(p)
            p.conto = conto
            p.ultimaGenerazione = dal.inizioMese.aggiungendo(mesi: -1)
            for (s, percentuale) in parti { let a = AllocazionePAC(percentuale: percentuale, validaDal: dal); ctx.insert(a); a.piano = p; a.strumento = s }
            return p
        }
        func passa(_ oggi: Date) { try! ctx.save(); genera(in: ctx, oggi: oggi); assegna(in: ctx); try! ctx.save() }
        func movimenti() -> [Movimento] { try! ctx.fetch(FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])) }
        func circa(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.005 }
        // il 6 gennaio la borsa è chiusa: vale la chiusura del 5
        let listino: @Sendable (String, Date, Date) async -> [CalcoliInvestimenti.Chiusura] = { t, _, _ in
            t == "SENZA" ? [] : [(5, t == "A" ? 100.0 : 50), (7, 110)].map { .init(data: calendario.date(from: DateComponents(year: 2027, month: 1, day: $0.0, hour: 9))!, prezzo: $0.1) }
        }
        let muto: @Sendable (String, Date, Date) async -> [CalcoliInvestimenti.Chiusura] = { _, _, _ in [] }

        // 1. l'addebito arriva prima che esista il piano: un movimento solo, ripartito con data e importo veri al prezzo di quel giorno
        let corrente = conto("Corrente")
        let addebito = banca(g(2027, 1, 6), -400, "Degiro", corrente)
        passa(g(2027, 1, 7))
        precondition(daAssegnare(in: ctx).first?.importo() == 400 && Contabilita.investimenti(in: ctx) == 400, "un versamento non ancora capito deve contare nel patrimonio")
        let a = strumento("A", "Degiro"), b = strumento("B", "Degiro")
        passa(g(2027, 1, 7))
        precondition(addebito.operazioni.isEmpty, "due strumenti senza piano: non è chiaro")
        let pac = piano("ETF", "Degiro", 380, conto: corrente, dal: g(2027, 1, 1), [(a, 75), (b, 25)])
        passa(g(2027, 1, 7))
        precondition(movimenti().count == 1 && addebito.operazioni.count == 2 && daAssegnare(in: ctx).isEmpty, "doppione del piano: \(movimenti().map(\.importo))")
        precondition(circa(Portafoglio.versatoEUR(a), 300) && circa(Portafoglio.versatoEUR(b), 100) && a.operazioni[0].data == g(2027, 1, 6))
        precondition(pac.giorno == 6 && pac.ultimaGenerazione == g(2027, 1, 1), "il piano impara il giorno dalla banca")
        // 2. prezzo che non si scarica: si rimanda, l'acquisto vale quanto è costato; poi arriva e le quote sono quelle di quel giorno
        a.ultimoPrezzo = 999
        await completa(in: ctx, oggi: g(2027, 1, 8), prezzi: muto)
        precondition(Portafoglio.quote(a) == 0 && circa(Portafoglio.valore(a), 300), "prezzo di oggi usato di nascosto: \(Portafoglio.quote(a))")
        await completa(in: ctx, oggi: g(2027, 1, 6), prezzi: listino)
        precondition(Portafoglio.quote(a) == 0, "la chiusura di oggi c'è solo domani")
        await completa(in: ctx, oggi: g(2027, 1, 8), prezzi: listino)
        precondition(circa(Portafoglio.quote(a), 3) && circa(Portafoglio.quote(b), 2) && a.operazioni[0].prezzo == 100, "quote: \(Portafoglio.quote(a)) \(Portafoglio.quote(b))")
        passa(g(2027, 1, 9))
        precondition(movimenti().count == 1 && a.operazioni.count == 1, "rifarlo non cambia nulla")
        // 3. la vendita di un ETF (ISIN nella descrizione) e il rientro sul conto
        a.isin = "IE00BK5BQT80"
        let vendita = banca(g(2027, 1, 7), 110, "Degiro", corrente, "VENDITA TITOLI ISIN IE00BK5BQT80")
        passa(g(2027, 1, 8))
        await completa(in: ctx, oggi: g(2027, 1, 8), prezzi: listino)
        precondition(vendita.operazioni.first?.tipo == .vendita && circa(Portafoglio.quote(a), 2), "vendita: \(Portafoglio.quote(a))")
        // venduto tutto a un prezzo un po' diverso dalla chiusura: non restano briciole
        banca(g(2027, 1, 7), 217, "Degiro", corrente, "VENDITA TITOLI ISIN IE00BK5BQT80")
        passa(g(2027, 1, 8))
        await completa(in: ctx, oggi: g(2027, 1, 8), prezzi: listino)
        precondition(Portafoglio.quote(a) == 0 && Portafoglio.valore(a) == 0, "resto dopo la vendita: \(Portafoglio.quote(a))")
        // la banca chiama la piattaforma con un altro nome: basta dirlo una volta al piano
        let depositaria = banca(g(2027, 1, 8), -400, "Banca Depositaria", corrente)
        passa(g(2027, 1, 9))
        precondition(depositaria.operazioni.isEmpty && daAssegnare(in: ctx).map(\.titolo) == ["Banca Depositaria"])
        pac.piattaforma = "Banca Depositaria"
        passa(g(2027, 1, 9))
        precondition(depositaria.operazioni.count == 2 && daAssegnare(in: ctx).isEmpty)
        // 4. l'utente corregge: quel movimento non era un investimento
        addebito.tipo = .spesa
        passa(g(2027, 1, 9))
        precondition(addebito.operazioni.isEmpty && Portafoglio.versatoEUR(b) == 100 && Portafoglio.quote(b) == 0, "quote rimaste dopo la correzione")

        // 5. bonifico a una gestione con un solo strumento: versamento, il patrimonio non cambia
        nuovo()
        let c5 = conto("Corrente")
        let gestione = strumento("Portafoglio 5", "Euclidea", .gestione)
        situazione(gestione, g(2026, 12, 31), 3000)
        let bonifico = banca(g(2027, 1, 4), -500, "Euclidea", c5, "BONIFICO EUCLIDEA SIM")
        // già dentro la situazione iniziale: non si aggiunge, e non resta da assegnare
        let vecchio = banca(g(2026, 11, 4), -200, "Euclidea", c5)
        passa(g(2027, 1, 5))
        precondition(bonifico.operazioni.first?.tipo == .versamento && Portafoglio.versatoEUR(gestione) == 3500 && Contabilita.investimenti(in: ctx) == 3500)
        precondition(vecchio.operazioni.first?.soloMemoria == true && daAssegnare(in: ctx).isEmpty, "versamento già compreso: \(Portafoglio.versatoEUR(gestione))")
        banca(g(2027, 1, 20), 100, "Euclidea", c5)
        passa(g(2027, 1, 20))
        precondition(Portafoglio.versatoEUR(gestione) == 3400, "un rientro è un prelievo")
        // 6. non è chiaro (due fondi sulla stessa piattaforma): decide l'utente una volta, i prossimi seguono da soli
        let altra = strumento("Portafoglio 2", "Euclidea", .gestione)
        let ignota = banca(g(2027, 2, 1), -150, "Fondo Rossi", c5, tipo: .investimento)
        passa(g(2027, 2, 1))
        precondition(ignota.operazioni.isEmpty && daAssegnare(in: ctx).map(\.titolo) == ["Fondo Rossi"])
        await assegna([ignota], a: altra, in: ctx)
        let dopo = banca(g(2027, 3, 1), -170, "Fondo Rossi", c5)
        passa(g(2027, 3, 1))
        precondition(dopo.operazioni.first?.strumento === altra && Portafoglio.versatoEUR(altra) == 320, "la scelta dell'utente non vale per i prossimi")
        // 7. una piattaforma che è anche una banca sembra un giroconto: con uno strumento lì è un investimento, con un conto nell'app no
        let btp = strumento("BTP", "Fineco", .fondo)
        let verso = banca(g(2027, 3, 2), -250, "Fineco", c5, tipo: .giroconto)
        passa(g(2027, 3, 2))
        precondition(verso.tipo == .investimento && Portafoglio.versatoEUR(btp) == 250, "soldi spariti verso una banca che l'app non ha")
        _ = conto("Fineco")
        let ricarica = banca(g(2027, 3, 9), -250, "Fineco", c5, tipo: .giroconto)
        passa(g(2027, 3, 9))
        precondition(ricarica.tipo == .giroconto)
        // 8. rientri da controparti sconosciute: prima della situazione iniziale, o più grandi di tutto ciò che c'è, non riguardano gli
        //    strumenti; un titolo rimborsato adesso sì: finché non si dice quale, il patrimonio non lo conta due volte
        let prima = Contabilita.investimenti(in: ctx)
        banca(g(2026, 12, 20), 900, "Broker Chiuso", c5)
        banca(g(2027, 3, 10), 50_000, "Vecchia Polizza", c5)
        passa(g(2027, 3, 10))
        precondition(Contabilita.investimenti(in: ctx) == prima && daAssegnare(in: ctx).isEmpty, "\(daAssegnare(in: ctx).map(\.titolo))")
        let rimborso = banca(g(2027, 3, 11), 250, "Rimborso titoli", c5)
        passa(g(2027, 3, 11))
        precondition(Contabilita.investimenti(in: ctx) == prima - 250 && Portafoglio.testoDaAssegnare(daAssegnare(in: ctx)).contains("250"))
        await assegna([rimborso], a: btp, in: ctx)
        precondition(daAssegnare(in: ctx).isEmpty && Portafoglio.versatoEUR(btp) == 0 && Contabilita.investimenti(in: ctx) == prima - 250)

        // 9. conto che l'app non vede: l'addebito lo scrive il calendario, uno al mese e già confermato
        nuovo()
        let manuale = conto("Altra banca", collegato: false)
        let etf = strumento("A", "Directa")
        let mensile = piano("Mensile", "Directa", 200, giorno: 5, conto: manuale, dal: g(2027, 1, 1), [(etf, 100)])
        passa(g(2027, 2, 10))
        precondition(movimenti().map(\.importo) == [-200, -200] && movimenti().allSatisfy { !$0.daConfermare && $0.operazioni.count == 1 })
        // l'estratto importato dopo porta l'addebito vero, con le commissioni: prende il posto di quello previsto
        let estratto = banca(g(2027, 2, 8), -201.5, "Directa SIM", manuale, "DIRECTA SIM SPA")
        estratto.origine = .estratto
        passa(g(2027, 2, 12))
        precondition(movimenti().map(\.importo) == [-200, -201.5] && circa(Portafoglio.versatoEUR(etf), 401.5), "doppione: \(movimenti().map(\.importo))")
        // ... e se arriva prima del calendario, il calendario non lo riscrive
        let marzo = banca(g(2027, 3, 4), -200, "Directa SIM", manuale)
        passa(g(2027, 3, 10))
        precondition(movimenti().count == 3 && marzo.operazioni.count == 1)
        // da quando il conto è collegato comanda la banca
        manuale.ebAccountUid = "ora collegato"
        passa(g(2027, 4, 20))
        precondition(movimenti().count == 3 && mensile.ultimaGenerazione == g(2027, 3, 1), "il calendario scrive su un conto collegato")
        // 10. acquisto scritto a mano prima che arrivasse la banca: si collega, non si raddoppia
        let mano = Operazione(data: g(2027, 4, 21), tipo: .acquisto, quote: 2, prezzo: 100, importo: 200)
        ctx.insert(mano)
        mano.strumento = etf
        let aprile = banca(g(2027, 4, 22), -200, "Directa SIM", manuale)
        passa(g(2027, 4, 22))
        precondition(aprile.operazioni.count == 1 && aprile.operazioni.first === mano, "acquisto a mano raddoppiato")

        // 11. fondo in franchi: da un conto in franchi l'importo è esatto, da uno in euro restano esatti gli euro
        nuovo()
        let inEuro = conto("Corrente"), inFranchi = conto("Svizzero", valuta: "CHF")
        let pilastro = strumento("Pilastro", "VIAC", .fondoPensione, valuta: "CHF")
        banca(g(2027, 1, 4), -108, "VIAC", inEuro)
        let franchi = banca(g(2027, 1, 5), -100, "VIAC", inFranchi)
        franchi.importo = -107   // cambio storico di quel giorno
        passa(g(2027, 1, 5))
        precondition(circa(Portafoglio.versatoEUR(pilastro), 215) && circa(pilastro.operazioni.reduce(0) { $0 + $1.importo }, 200), "franchi: \(pilastro.operazioni.map(\.importo))")
        // 12. il riallineamento dà le quote vere agli acquisti che aspettano, invece di contarle due volte
        let senza = strumento("SENZA", "Directa")
        _ = piano("P", "Directa", 100, conto: inEuro, dal: g(2027, 1, 1), [(senza, 100)])
        banca(g(2027, 1, 7), -100, "Directa", inEuro)
        passa(g(2027, 1, 8))
        await completa(in: ctx, oggi: g(2027, 1, 9), prezzi: listino)
        precondition(senza.operazioni.first?.inAttesaDelPrezzo == true)
        Portafoglio.riallinea(senza, a: 4, in: ctx)
        precondition(senza.operazioni.count == 1 && Portafoglio.quote(senza) == 4 && senza.operazioni[0].prezzo == 25 && Portafoglio.versatoEUR(senza) == 100)
        // un fondo pensione nasce col primo versamento, e i prossimi ci vanno da soli; eliminato dall'utente non torna. In un broker no: lì ci sono tanti strumenti
        nuovo()
        UserDefaults.standard.removeObject(forKey: chiaveCreati)
        defer { UserDefaults.standard.removeObject(forKey: chiaveCreati) }
        let stipendio = conto("Corrente"), svizzero = conto("Franchi", valuta: "CHF")
        banca(g(2027, 1, 18), -50, "SecondaPensione", stipendio, "ORDINE PERMANENTE DI BONIFICO Bonifico da Voi disposto a favore di: Amundi SGR S.p.A - SecondaPensione ABC123")
        banca(g(2027, 1, 20), -300, "finpension", svizzero, "To Finpension Vorsorgestiftung")
        banca(g(2027, 1, 21), -80, "Scalable Capital", stipendio, "SDD Scalable Capital Bank GmbH")
        func nati() -> [Strumento] { ((try? ctx.fetch(FetchDescriptor<Strumento>(sortBy: [SortDescriptor(\.nome)]))) ?? []) }
        try! ctx.save()
        creaProdotti(in: ctx)
        passa(g(2027, 1, 31))
        precondition(Set(nati().map(\.nome)) == ["SecondaPensione", "finpension"] && nati().allSatisfy { $0.tipo == .fondoPensione && $0.valoreManuale }, "\(nati().map(\.nome))")
        let seconda = nati().first { $0.nome == "SecondaPensione" }!, terzo = nati().first { $0.nome == "finpension" }!
        precondition(seconda.fondoPensioneItaliano && !terzo.fondoPensioneItaliano && terzo.valuta == "CHF" && Portafoglio.versatoEUR(seconda.operazioni) == 50 && daAssegnare(in: ctx).map(\.titolo) == ["Scalable Capital"], "\(daAssegnare(in: ctx).map(\.titolo))")
        banca(g(2027, 2, 18), -50, "SecondaPensione", stipendio, "Bonifico da Voi disposto a favore di: Amundi SGR S.p.A - SecondaPensione ABC123")
        passa(g(2027, 2, 28))
        precondition(Portafoglio.versatoEUR(seconda.operazioni) == 100)
        ctx.delete(terzo)
        try! ctx.save()
        creaProdotti(in: ctx)
        precondition(nati().count == 1, "eliminato, non torna")
        print("PAC.autoverifica OK")
    }
}
#endif
