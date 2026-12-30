import CryptoKit
import Foundation
import SwiftData

/// Ciò che si prepara una volta sola, e quando ha funzionato l'ultima volta. In UserDefaults, che si legge anche a telefono bloccato: solo
/// date, niente nomi né importi.
enum Automazione: String {
    case scontrino, aggiorna, wallet, notifica

    var ultima: Date? {
        get { UserDefaults.standard.object(forKey: "automazioni." + rawValue) as? Date }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "automazioni." + rawValue) }
    }
    /// L'ultimo pagamento di Wallet è arrivato senza importo: nel comando i campi non sono collegati.
    static var senzaImporto: Date? {
        get { UserDefaults.standard.object(forKey: "automazioni.senzaImporto") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "automazioni.senzaImporto") }
    }
    /// Che cosa c'era nell'ultimo arrivato da Wallet: «importo», «negozio», «carta». Solo i nomi dei campi, mai che cosa c'è scritto.
    static var arrivato: [String] {
        get { UserDefaults.standard.stringArray(forKey: "automazioni.arrivato") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "automazioni.arrivato") }
    }
    /// Conta solo se è l'ultimo arrivato: un segno rimasto da prima non dice niente di adesso.
    static var campiVuoti: Bool { senzaImporto != nil && senzaImporto == wallet.ultima }
    /// Il comando di Wallet lanciato a mano: arriva tutto vuoto. iOS lo pretende, prima di far accendere un'automazione arrivata da un file.
    static var provata: Date? {
        get { UserDefaults.standard.object(forKey: "automazioni.provata") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "automazioni.provata") }
    }
}

/// Dai pagamenti registrati con i comandi rapidi ai movimenti. Ognuno conta subito, in attesa dell'addebito: quando arriva, dalla banca o da
/// un estratto, resta un movimento solo. Se non arriva mai (carta rifiutata, cauzione di una pompa di benzina) si toglie da solo.
enum Pagamenti {

    // MARK: Dalla casella ai movimenti

    /// A ogni apertura dell'app, prima di leggere le banche.
    static func leggi(in context: ModelContext) async {
        guard let k = try? Casella.chiave() else { return }   // telefono bloccato: le buste aspettano
        let mancano = svuota(con: k, in: context)
        guard !mancano.isEmpty else { return }
        for (valuta, c) in await Prezzi.insieme(mancano, { await Prezzi.cambio($0) }) { Portafoglio.salvaCambio(valuta, c) }
        svuota(con: k, in: context)
    }

    /// Senza pause in mezzo: due letture insieme registrerebbero due volte la stessa busta. Restituisce le valute senza un cambio: i loro
    /// pagamenti restano nella casella, perché cinquemila yen non sono cinquemila euro.
    @discardableResult
    static func svuota(_ cartella: URL = Casella.cartella, con k: Casella.Privata, in context: ModelContext) -> Set<String> {
        let buste = Casella.buste(in: cartella, con: k)
        guard !buste.isEmpty else { return [] }
        DatiIniziali.inserisciSeVuoto(context)
        let schedario = Schedario(context)
        var sospesi = sospesi(in: context), mancano: Set<String> = [], lette: [URL] = []
        for b in buste {
            if let arrivato = b.pagamento {
                segna(arrivato)
                if let p = completo(arrivato) {
                    if let v = p.valuta, Portafoglio.cambioNoto(v) == nil { mancano.insert(v); continue }
                    registra(p, tra: &sospesi, con: schedario, in: context)
                }
            }
            lette.append(b.file)
        }
        // prima si salva e poi si tolgono le buste: se l'app si chiude in mezzo, l'id evita i doppioni
        guard (try? context.save()) != nil else { return [] }
        for f in lette { try? FileManager.default.removeItem(at: f) }
        aggiorna(in: context)
        try? context.save()
        return mancano
    }

    private static func segna(_ p: PagamentoGrezzo) {
        let strada: Automazione = p.fonte == .wallet ? .wallet : .notifica
        strada.ultima = max(strada.ultima ?? .distantPast, p.ricevutoIl)
        guard p.fonte == .wallet else { return }
        Automazione.arrivato = [("importo", (p.importo ?? 0) != 0), ("negozio", !(p.esercente ?? "").isEmpty), ("carta", !(p.carta ?? "").isEmpty)].filter(\.1).map(\.0)
        // tutto vuoto è il comando lanciato a mano, quante volte si vuole. A telefono bloccato no: è un pagamento, e i campi non sono collegati
        let vuoto = (p.importo ?? 0) == 0, prova = vuoto && p.bloccato != true && [p.esercente, p.carta].allSatisfy { ($0 ?? "").isEmpty }
        if prova { Automazione.provata = p.ricevutoIl }
        Automazione.senzaImporto = vuoto && !prova ? p.ricevutoIl : nil
    }

    /// Pronto da registrare. nil = la notifica non parla di un pagamento, o manca l'importo (a volte Wallet passa zero).
    private static func completo(_ arrivato: PagamentoGrezzo) -> PagamentoGrezzo? {
        var p = arrivato
        if let testo = p.testo {
            let daWallet = Classificatore.normalizza(p.carta ?? "") == "wallet"
            guard let l = LetturaNotifica(testo) ?? (daWallet ? LetturaNotifica(wallet: testo) : nil) else { return nil }
            (p.importo, p.valuta, p.esercente, p.testo) = (l.importo, l.valuta, l.esercente, nil)
            if daWallet { p.carta = nil }   // è il nome dell'app, non quello di una carta
        }
        guard let v = p.importo, v.isFinite, abs(v) < 1_000_000, v.centesimi != 0 else { return nil }
        p.importo = v.centesimi
        p.valuta = EnableBanking.valuta(p.valuta)
        p.esercente = p.esercente.map { String($0.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80)) }
        return p
    }

    /// Un movimento nato da un pagamento registrato, che la banca non ha ancora confermato.
    private struct Sospeso {
        let movimento: Movimento
        var pagamento: PagamentoGrezzo { didSet { scrivi() } }
        /// Con il movimento resta ciò che era arrivato: l'id della busta, l'ora esatta, il nome della carta.
        func scrivi() { movimento.datiBanca = try? JSONEncoder().encode(pagamento) }
    }

    private static func sospesi(in context: ModelContext) -> [Sospeso] {
        inAttesa(in: context).compactMap { m in pagamento(di: m).map { Sospeso(movimento: m, pagamento: $0) } }
    }

    /// Movimenti in attesa dell'addebito, dal più vecchio.
    static func inAttesa(in context: ModelContext) -> [Movimento] {
        let origine = Origine.applePay.rawValue
        return (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.origineRaw == origine && $0.idEsterno == nil }, sortBy: [SortDescriptor(\.data)]))) ?? []
    }

    /// Ciò che avevano detto Wallet o la notifica. La banca, quando conferma, ci scrive sopra i suoi dati; un estratto no.
    private static func pagamento(di m: Movimento) -> PagamentoGrezzo? { m.datiBanca.flatMap { try? JSONDecoder().decode(PagamentoGrezzo.self, from: $0) } }

    private static func registra(_ p: PagamentoGrezzo, tra sospesi: inout [Sospeso], con s: Schedario, in context: ModelContext) {
        guard !sospesi.contains(where: { $0.pagamento.id == p.id }) else { return }
        let conto = conto(della: p.carta ?? "", con: s, in: context), nome = p.esercente ?? "", importo = -(p.importo ?? 0), valuta = p.valuta ?? conto?.valuta ?? "EUR"
        var r = Classificatore.suggerisci(DatiMovimento(descrizione: nome, importo: importo), con: s, su: conto)
        if r.titolo.isEmpty { r.titolo = String(localized: "Pagamento con carta") }
        // su una carta i soldi tornano da un negozio: riducono quella spesa, non sono un guadagno
        if importo > 0, r.tipo == .entrata { r.tipo = .spesa; r.categoria = s.categoria("Altro"); r.sottocategoria = "" }

        /// Lo stesso pagamento detto due volte: da Wallet e dalla notifica della carta, o da due tocchi di fila sul lettore (il primo rifiutato).
        func gemello(_ x: Sospeso) -> Bool {
            let secondi = abs(x.pagamento.ricevutoIl.timeIntervalSince(p.ricevutoIl)), altraStrada = x.pagamento.fonte != p.fonte
            guard altraStrada ? secondi < 900 && x.pagamento.anche == nil : secondi < 60, conto == nil || x.movimento.conto == nil || x.movimento.conto === conto,
                  let distanza = Abbinamento.distanzaNomi(x.pagamento.esercente ?? "", nome) else { return false }
            // in viaggio Wallet può dire i franchi e la notifica gli euro
            return Abbinamento.stessaCifra(-(x.pagamento.importo ?? 0), x.pagamento.valuta ?? valuta, importo, valuta) { distanza == 0 }
        }
        if let i = sospesi.firstIndex(where: gemello) {
            let m = sospesi[i].movimento
            if sospesi[i].pagamento.fonte != p.fonte { sospesi[i].pagamento.anche = p.fonte }
            if (sospesi[i].pagamento.esercente ?? "").isEmpty { sospesi[i].pagamento.esercente = p.esercente }   // se l'estratto che lo conferma si annulla, il nome serve ancora
            if m.conto == nil, let conto { m.conto = conto; sospesi[i].pagamento.carta = p.carta }
            if m.fonte == .segno, r.fonte != .segno { classifica(m, r, nome) }
            return
        }

        // c'è già uno scontrino, o l'ha scritto l'utente
        let altri = Set(sospesi.map(\.movimento.persistentModelID))
        if let m = Abbinamento.movimentoEsistentePer(importo: importo, data: p.ricevutoIl, conto: conto, descrizione: nome, escludendo: altri, in: context),
           m.idEsterno == nil, m.tipo == .spesa, m.origine != .pac, let distanza = Abbinamento.distanzaNomi(m.titolo, nome),
           m.scontrino == nil ? abs(Abbinamento.giorni(da: m.data, a: p.ricevutoIl)) <= 1 : Abbinamento.stessoMomento(scontrino: m.data, wallet: p.ricevutoIl, stessoNome: distanza == 0) {
            m.origine = .applePay
            if let conto { m.conto = conto }
            return aggiungi(m)
        }
        let m = Movimento(data: p.ricevutoIl, importo: importo, tipo: r.tipo, titolo: r.titolo, origine: .applePay)
        context.insert(m)
        m.conto = conto
        classifica(m, r, nome)
        Contabilita.imposta(m, importoInValuta: importo, valuta: valuta)
        aggiungi(m)

        func aggiungi(_ m: Movimento) {
            let x = Sospeso(movimento: m, pagamento: p)
            x.scrivi()
            sospesi.append(x)
        }
    }

    private static func classifica(_ m: Movimento, _ r: Suggerimento, _ nome: String) {
        (m.tipo, m.categoria, m.sottocategoria, m.titolo, m.chiave, m.fonte, m.descrizioneOriginale) = (r.tipo, r.categoria, r.sottocategoria, r.titolo, r.chiave, r.fonte, nome)
    }

    // MARK: Di quale conto è una carta

    private static func stesso(_ a: String, _ b: String) -> Bool { Classificatore.normalizza(a) == Classificatore.normalizza(b) }

    /// I conti da cui si può pagare con una carta.
    static func conti(in context: ModelContext) -> [Conto] {
        ((try? context.fetch(FetchDescriptor<Conto>(sortBy: [SortDescriptor(\.ordine), SortDescriptor(\.nome)]))) ?? []).filter { !$0.archiviato && $0.tipo != .contanti }
    }

    /// Quello già detto dall'utente; o l'unico che può essere, e allora se lo ricorda.
    private static func conto(della carta: String, con s: Schedario, in context: ModelContext) -> Conto? {
        if let c = conti(in: context).first(where: { $0.nomiWallet.contains { stesso($0, carta) } }) { return c }
        let trovati = s.conti(dellaCarta: carta)
        guard trovati.certo, let c = trovati.conti.first else { return nil }
        c.nomiWallet.append(carta)
        return c
    }

    /// Carte che hanno pagato e di cui non si sa il conto, con i conti più probabili per primi. I pagamenti contano già.
    static func carteDaAssegnare(in context: ModelContext) -> [(nome: String, conti: [Conto])] {
        let senza = sospesi(in: context).filter { $0.movimento.conto == nil }
        guard !senza.isEmpty else { return [] }
        let s = Schedario(context), tutti = conti(in: context)
        return Dictionary(grouping: senza) { Classificatore.normalizza($0.pagamento.carta ?? "") }.sorted { $0.key < $1.key }.map { _, suoi in
            let nome = suoi[0].pagamento.carta ?? "", probabili = s.conti(dellaCarta: nome).conti
            return (nome, probabili + tutti.filter { c in !probabili.contains { $0 === c } }.sorted { ($0.tipo == .carta ? 0 : 1) < ($1.tipo == .carta ? 0 : 1) })
        }
    }

    /// L'utente dice di quale conto è una carta: vale per i pagamenti in attesa e per i prossimi. `conto` nil: è una carta che l'app non
    /// conosceva, e nasce adesso.
    static func assegna(_ carta: String, a conto: Conto?, in context: ModelContext) {
        let tutti = (try? context.fetch(FetchDescriptor<Conto>())) ?? []
        let suo = conto ?? {
            let nuovo = Conto(nome: carta.isEmpty ? String(localized: "Carta") : carta, tipo: .carta, ordine: (tutti.map(\.ordine).max() ?? 0) + 1)
            context.insert(nuovo)
            return nuovo
        }()
        for c in tutti where c !== suo { c.nomiWallet.removeAll { stesso($0, carta) } }
        if !suo.nomiWallet.contains(where: { stesso($0, carta) }) { suo.nomiWallet.append(carta) }
        for x in sospesi(in: context) where stesso(x.pagamento.carta ?? "", carta) { x.movimento.conto = suo }
        aggiorna(in: context)
        try? context.save()
    }

    /// L'estratto che l'aveva confermato è stato annullato: torna ad aspettare, sul conto della sua carta e col nome che aveva. `corretta`: la cifra l'ha
    /// scritta l'utente, e resta.
    static func riapri(_ m: Movimento, corretta: Bool, in context: ModelContext) {
        let p = pagamento(di: m), nome = p.map { $0.esercente ?? "" } ?? m.scontrino?.negozio ?? m.titolo
        // la cifra della cassa: quella dell'estratto poteva essere la mancia, o un altro acquisto
        if !corretta {
            if let v = p?.importo, m.scontrino == nil { Contabilita.correggi(m, importoInValuta: -v, valuta: p?.valuta ?? "EUR") }
            else if let s = m.scontrino, s.valuta != m.valutaOriginale ?? "EUR" { Contabilita.correggi(m, importoInValuta: m.importo < 0 ? -s.totale : s.totale, valuta: s.valuta) }   // pagato in franchi
        }
        m.stato = .daConfermare
        m.conto = p.flatMap { p in conti(in: context).first { $0.nomiWallet.contains { stesso($0, p.carta ?? "") } } }
        var r = Classificatore.suggerisci(DatiMovimento(descrizione: nome, importo: Abbinamento.nelConto(m)), con: Schedario(context), su: m.conto)
        if r.titolo.isEmpty { r.titolo = String(localized: "Pagamento con carta") }
        if m.scontrino == nil, m.fonte != .utente, m.fonte != nil { classifica(m, r, nome) } else { (m.chiave, m.descrizioneOriginale) = (r.chiave, nome) }
    }

    /// La carta di un estratto, qualunque nome abbia: quella su cui Wallet ha già registrato più acquisti uguali a quelli scritti lì.
    static func carta(di righe: [ParserEstratto.Riga], in context: ModelContext) -> (conto: Conto, acquisti: Int)? {
        func giornoECifra(_ data: Date, _ importo: Double) -> Impronta { Impronta(riferimento: nil, giorno: data, importo: importo, testo: "") }
        let nelFile = Set(righe.map { giornoECifra($0.data, $0.importo) })
        let suoi = inAttesa(in: context).filter { nelFile.contains(giornoECifra($0.data, Abbinamento.nelConto($0))) }.compactMap(\.conto)
        return Dictionary(grouping: suoi, by: \.persistentModelID).values.max { $0.count < $1.count }.map { ($0[0], $0.count) }
    }

    // MARK: Conferme e smentite

    /// Dopo ogni lettura della banca, ogni estratto e ogni pagamento nuovo. Si può ripetere quante volte si vuole.
    static func aggiorna(in context: ModelContext) {
        // un conto tenuto a mano non riceverà mai un addebito: i suoi pagamenti restano così
        let attesa = inAttesa(in: context).filter { m in m.daConfermare && (m.conto.map { $0.ebAccountUid != nil || !$0.importazioni.isEmpty } ?? true) }
        // l'addebito era arrivato prima, o non si sapeva di quale conto fosse la carta; prima le cifre uguali, poi quelle cambiate dopo la cassa. Di due
        // caffè uguali in due giorni di fila, prima quello che ha l'addebito del suo giorno
        for anchePrimaODopo in [false, true] {
            for m in attesa where m.esiste && m.idEsterno == nil && m.scontrino == nil {
                if let b = Abbinamento.addebito(di: m, esatta: true, in: context), anchePrimaODopo || Abbinamento.giorni(da: m.data, a: b.data) == 0 { unisci(m, con: b, in: context) }
            }
        }
        for m in attesa where m.esiste && m.idEsterno == nil && m.scontrino == nil {
            guard let b = Abbinamento.addebito(di: m, esatta: false, in: context) else { continue }
            // la mancia (di più) e il benzinaio (di meno) si capiscono subito; negli altri negozi può ancora arrivare quello giusto
            let passati = { (letto: Date) in letto > m.data && !Abbinamento.registrato(m.data, letto) }
            if abs(b.importo) > abs(m.importo) || m.sottocategoria == "Carburante" || doveva(m, banca: passati, estratto: passati, in: context) { unisci(m, con: b, in: context) }
        }
        for m in attesa where m.esiste && m.idEsterno == nil && !annotato(m) && smentito(m, in: context) { Contabilita.elimina(m, ricorda: false, in: context) }
        giàContati(in: context)
    }

    /// Ci ha scritto qualcosa l'utente: non si butta.
    private static func annotato(_ m: Movimento) -> Bool { m.scontrino != nil || !m.nota.isEmpty || m.quotaAltri != nil || !m.rimborsi.isEmpty || !m.voceFiscale.isEmpty || m.prezzoUnitario != nil }

    /// Resta il pagamento, completato come se fosse arrivato prima lui: l'utente può averlo aperto davanti, e se l'estratto che lo conferma si annulla
    /// torna ad aspettare. L'addebito resta solo se ha già una storia sua: l'utente l'ha corretto, o è un prelievo coi suoi contanti.
    private static func unisci(_ m: Movimento, con addebito: Movimento, in context: ModelContext) {
        if annotato(addebito) || addebito.fonte == .utente || !addebito.coppia.isEmpty {
            Abbinamento.giornoVero(di: addebito, m.data)
            Abbinamento.eredita(addebito, da: m)
            // il nome lo dà chi ne sa di più: l'utente, poi chi ha riconosciuto il negozio
            if m.fonte == .utente ? addebito.fonte != .utente : addebito.fonte == .segno && m.fonte != .segno {
                (addebito.tipo, addebito.categoria, addebito.sottocategoria, addebito.titolo, addebito.fonte) = (m.tipo, m.categoria, m.sottocategoria, m.titolo, m.fonte)
            }
            addebito.origine = .applePay   // preso: un secondo caffè uguale cercherà il suo
            Contabilita.elimina(m, ricorda: false, in: context)
        } else {
            var d = DatiMovimento(addebito)
            d.originale = addebito.datiBanca
            let id = addebito.idEsterno ?? "", daFile = id.hasPrefix("file:") && !id.hasSuffix(ImportEstratto.completata)
            Abbinamento.unisci(m, d, idEsterno: daFile ? id + ImportEstratto.completata : id, conto: addebito.conto, con: Schedario(context), in: context)
            m.importazione = addebito.importazione
            Contabilita.elimina(addebito, ricorda: false, in: context)
        }
    }

    /// Un acquisto si contabilizza con qualche giorno di ritardo, e quello degli ultimi giorni finisce nell'estratto dopo. Un estratto appena importato
    /// può essere di un'altra carta: per un giorno non smentisce niente, così annullandolo i pagamenti ci sono ancora.
    private static func smentito(_ m: Movimento, in context: ModelContext) -> Bool {
        doveva(m, banca: { Abbinamento.giorni(da: m.data, a: $0) > Abbinamento.giorniAddebito }, estratto: { Abbinamento.giorni(da: m.data, a: $0) >= 5 && !Abbinamento.registrato(m.data, $0) },
               importatoEntro: Date().aggiungendo(giorni: -1), in: context)
    }

    /// I dati del suo conto arrivano abbastanza oltre quel giorno: lo dice `banca` se è collegato, `estratto` se si aggiorna coi file.
    private static func doveva(_ m: Movimento, banca: (Date) -> Bool, estratto: (Date) -> Bool, importatoEntro limite: Date = .distantFuture, in context: ModelContext) -> Bool {
        guard let c = m.conto else { return false }
        if c.ebAccountUid != nil, let letto = c.ultimaSync, banca(letto) {
            // qualche banca consegna gli acquisti di una carta tutti insieme, una volta al mese: finché dopo quel giorno non c'è niente non si sa
            let id = c.persistentModelID, da = m.data
            if ((try? context.fetchCount(FetchDescriptor<Movimento>(predicate: #Predicate { $0.conto?.persistentModelID == id && $0.data > da && $0.idEsterno != nil }))) ?? 0) > 0 { return true }
        }
        // il periodo non è sempre stampato: tra un estratto e il seguente può restare qualche giorno senza righe. Tra un elenco e un estratto no
        let periodi = c.importazioni.filter { !$0.aZero && $0.data <= limite }.sorted { $0.dal < $1.dal }.reduce(into: [(dal: Date, al: Date, conSaldo: Bool)]()) { p, i in
            let conSaldo = i.saldoFinale != nil
            if let u = p.last, Abbinamento.giorni(da: u.al, a: i.dal) <= (u.conSaldo == conSaldo ? 7 : 1) { p[p.count - 1] = (u.dal, max(u.al, i.al), conSaldo) } else { p.append((i.dal, i.al, conSaldo)) }
        }
        return periodi.contains { Abbinamento.giorni(da: $0.dal, a: m.data) >= 0 && estratto($0.al) }
    }

    // MARK: Addebito mensile senza estratto

    static let prefissoGiàContati = "gia-contati:"
    static func giàContata(_ m: Movimento) -> Bool { (m.idEsterno ?? "").hasPrefix(prefissoGiàContati) }

    /// Finché manca l'estratto, l'addebito mensile di una carta conta per intero; ma gli acquisti registrati da Wallet contavano già. Una riga
    /// sulla carta li restituisce: il mese non li paga due volte e il debito si chiude. Con l'estratto l'addebito diventa uno spostamento, e
    /// la riga sparisce.
    private static func giàContati(in context: ModelContext) {
        let applePay = Origine.applePay.rawValue, spesa = TipoMovimento.spesa.rawValue, attesa = StatoMovimento.daConfermare.rawValue, emittenti = Array(ArchivioEsercenti.emittenti)
        let scritte = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.origineRaw == applePay && $0.importo > 0 && $0.idEsterno != nil }))) ?? []).filter(giàContata)
        let acquisti = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.statoRaw == attesa && $0.tipoRaw == spesa && $0.idEsterno == nil }))) ?? []).filter { $0.conto?.tipo == .carta }
        var giuste: Set<String> = []
        if !acquisti.isEmpty {
            let s = Schedario(context)
            for a in (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { emittenti.contains($0.chiave) && $0.tipoRaw == spesa && $0.importo < 0 && $0.idEsterno != nil }))) ?? [] where a.conto?.tipo != .carta {
                let l = LetturaMovimento(DatiMovimento(a)), marchio = ArchivioEsercenti.marchio(nome: l.parole, testo: l.base, bonifico: l.bonifico)
                let emittente = marchio?.emittente == true ? marchio : nil
                guard let carta = s.carta(pagataDa: l, emittente: emittente, diversaDa: a.conto) ?? emittente.flatMap({ s.carteArchiviate(di: $0).first }), carta.ebAccountUid == nil else { continue }
                let periodo = periodo(di: carta, pagatoIl: a.data), suoi = acquisti.filter { $0.conto === carta && $0.data > periodo.dopo && $0.data <= periodo.al }
                let importo = min(-suoi.reduce(0) { $0 + $1.importo }, -a.importo).centesimi, id = prefissoGiàContati + (a.idEsterno ?? "")
                guard importo > 0 else { continue }
                giuste.insert(id)
                let riga = scritte.first { $0.idEsterno == id } ?? {
                    let nuova = Movimento(data: a.data, importo: importo, tipo: .spesa, titolo: String(localized: "Già contati con Apple Pay"), origine: .applePay, stato: .confermato)
                    context.insert(nuova)
                    nuova.idEsterno = id
                    nuova.conto = carta
                    nuova.fonte = .banca
                    nuova.nota = String(localized: "Acquisti di «\(carta.nome)» che contavano già: senza questa riga l'addebito li conterebbe due volte. Sparisce quando importi l'estratto.")
                    return nuova
                }()
                if riga.importo != importo { riga.importo = importo }
                if riga.data != a.data { riga.data = a.data }
                if riga.categoria !== a.categoria { riga.categoria = a.categoria }
            }
        }
        for r in scritte where !giuste.contains(r.idEsterno ?? "") { context.delete(r) }
    }

    /// Gli acquisti che un addebito paga vanno da una chiusura all'altra, lo stesso giorno degli altri estratti. Se non ce n'è ancora uno si
    /// stima: chi addebita verso la metà del mese chiude a fine mese, gli altri un paio di settimane prima.
    // ponytail: gli acquisti degli ultimi giorni possono finire nel mese accanto; l'estratto, quando arriva, mette tutto a posto
    private static func periodo(di carta: Conto, pagatoIl giorno: Date) -> (dopo: Date, al: Date) {
        guard let ultimo = carta.importazioni.map(\.al).filter({ $0 < giorno }).max() else {
            let al = (8...20).contains(giorno.giorno) ? giorno.inizioMese.aggiungendo(giorni: -1) : giorno.aggiungendo(giorni: -14)
            return (al.aggiungendo(mesi: -1).fineGiorno, al.fineGiorno)
        }
        var mesi = 0
        while ultimo.aggiungendo(mesi: mesi + 1) <= giorno.aggiungendo(giorni: -7) { mesi += 1 }
        // ciò che aspetta ancora dopo un estratto importato è dei suoi ultimi giorni: lo porta il seguente
        return (mesi == 1 ? .distantPast : ultimo.aggiungendo(mesi: mesi - 1).fineGiorno, ultimo.aggiungendo(mesi: mesi).fineGiorno)
    }

    // MARK: Avvisi

    static func avvisi(in context: ModelContext, oggi: Date = Date()) -> [Avviso] {
        let nuove = carteDaAssegnare(in: context).prefix(1).map { c in
            Avviso(id: "wallet-carta", gravita: .daGuardare, icona: "wallet.bifold", testo: c.nome.isEmpty ? String(localized: "I pagamenti con Apple Pay arrivano: dimmi da quale conto escono.")
                                                                                                     : String(localized: "Di quale conto è la carta «\(c.nome)»?"), destinazione: .automazioni)
        }
        let mai = inAttesa(in: context).filter { $0.daConfermare && $0.scontrino == nil && annotato($0) && smentito($0, in: context) }.prefix(1).map { m in
            Avviso(id: "mai-addebitato", gravita: .daGuardare, icona: "clock.badge.questionmark", testo: String(localized: "«\(m.titolo)» del \(m.data.giornoMese) non è mai stato addebitato. Se la carta era stata rifiutata, eliminalo."),
                   destinazione: .movimento(m.persistentModelID))
        }
        // tutti senza importo: nel comando i campi non sono collegati, e quei pagamenti vanno persi
        let applePay = Origine.applePay.rawValue
        let vuoti = !Automazione.campiVuoti || ((try? context.fetchCount(FetchDescriptor<Movimento>(predicate: #Predicate { $0.origineRaw == applePay }))) ?? 0) > 0 ? [] : [
            Avviso(id: "wallet-vuoti", gravita: .problema, icona: "wallet.bifold", testo: String(localized: "L'ultimo pagamento con Apple Pay è arrivato senza importo. Se la carta è collegata lo manda la banca."), destinazione: .automazioni)]
        return vuoti + nuove + mai + conti(in: context).filter { mute($0, in: context, oggi: oggi) }.prefix(1).map { c in
            Avviso(id: "wallet-muto", gravita: .problema, icona: "wallet.bifold", testo: String(localized: "Da settimane i pagamenti con «\(c.nome)» non arrivano più da Wallet. Controlla l'automazione."), destinazione: .automazioni)
        }
    }

    /// L'automazione ha funzionato e adesso tace, ma la carta si usa: dieci acquisti di fila in almeno tre settimane senza che Wallet ne abbia
    /// detto uno, e prima ne diceva troppi perché sia un caso. Dopo quattro mesi si smette di ripeterlo.
    private static func mute(_ c: Conto, in context: ModelContext, oggi: Date) -> Bool {
        guard !c.nomiWallet.isEmpty else { return false }
        let id = c.persistentModelID, da = oggi.aggiungendo(mesi: -4), spesa = TipoMovimento.spesa.rawValue
        let recenti = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.conto?.persistentModelID == id && $0.data >= da && $0.tipoRaw == spesa && $0.importo < 0 }, sortBy: [SortDescriptor(\.data, order: .reverse)]))) ?? [])
        guard let i = recenti.firstIndex(where: { $0.origine == .applePay }), i >= 10, Abbinamento.giorni(da: recenti[i].data, a: recenti[0].data) >= 21 else { return false }
        let prima = recenti[i...], quota = Double(prima.count { $0.origine == .applePay } + 1) / Double(prima.count + 2)
        return pow(1 - quota, Double(i)) < 0.01
    }
}

#if DEBUG
extension Pagamenti {
    /// Una casella vera, con la sua chiave, in una cartella temporanea: i pagamenti passano da lì come sul telefono.
    @MainActor private final class Prova {
        let b = BancoDiProva(), k = try! Casella.Privata()
        let cartella = FileManager.default.temporaryDirectory.appending(path: "casella-\(UUID().uuidString)", directoryHint: .isDirectory)

        init() { try! Casella.scrivi(k.publicKey, in: cartella) }
        deinit { try? FileManager.default.removeItem(at: cartella) }

        static func alle(_ m: Int, _ g: Int, _ ora: Int = 12, _ minuto: Int = 0, _ secondo: Int = 0) -> Date {
            calendario.date(from: DateComponents(year: 2027, month: m, day: g, hour: ora, minute: minuto, second: secondo))!
        }
        func deposita(_ p: PagamentoGrezzo) { try! Casella.deposita(p, in: cartella) }
        func wallet(_ quando: Date, _ importo: Double?, _ esercente: String?, _ carta: String? = "Carta Blu", valuta: String = "EUR", bloccato: Bool = false) {
            deposita(PagamentoGrezzo(ricevutoIl: quando, fonte: .wallet, importo: importo, valuta: valuta, esercente: esercente, carta: carta, bloccato: bloccato))
        }
        func notifica(_ quando: Date, _ testo: String, _ carta: String? = "Carta Blu") { deposita(PagamentoGrezzo(ricevutoIl: quando, fonte: .notifica, carta: carta, testo: testo)) }
        @discardableResult func apri() -> Set<String> { svuota(cartella, con: k, in: b.ctx) }
        var buste: Int { ((try? FileManager.default.contentsOfDirectory(atPath: cartella.path)) ?? []).count - 1 }   // c'è anche la chiave pubblica
        /// La carta che si aggiorna con l'estratto, già legata a Wallet.
        func blu() -> Conto { let c = b.conto("Blu", .carta); c.nomiWallet = ["Carta Blu"]; return c }

        func estratto(_ dal: Date, _ al: Date, da debito: Double, _ righe: [(Date, Double, String)]) -> EstrattoLetto {
            var e = ParserEstratto.Estratto(righe: righe.map { .init(data: calendario.startOfDay(for: $0.0), descrizione: $0.2, importo: $0.1) }, emittente: "Diners Club", cifre: "11001", dal: dal, al: al)
            e.saldoIniziale = -debito
            e.saldoFinale = (righe.reduce(-debito) { $0 + $1.1 }).centesimi
            return EstrattoLetto(nomeFile: "estratto", estratto: e, firma: ImportEstratto.firma(e))
        }
        /// Come dalla schermata: riconosce il conto, confronta le righe, scrive; poi i lavori che seguono ogni importazione, qualche giorno dopo.
        @discardableResult func importa(_ e: EstrattoLetto, su c: Conto? = nil, appena: Bool = false) -> Importazione {
            let conto = c ?? ImportEstratto.conto(per: e, in: b.ctx).conto
            let i = ImportEstratto.importa(e, ImportEstratto.voci(e, su: conto, in: b.ctx), su: conto, in: b.ctx)
            if !appena { i.data = .distantPast }
            aggiorna(in: b.ctx)
            return i
        }
        /// La banca collegata è stata letta quel giorno.
        func letta(_ c: Conto, _ giorno: Date) { c.ultimaSync = giorno; aggiorna(in: b.ctx) }
        func collegato(_ nome: String) -> Conto { let c = b.conto(nome); c.ebAccountUid = nome; return c }
    }

    static func autoverifica() {
        func g(_ m: Int, _ d: Int, _ ora: Int = 12, _ minuto: Int = 0, _ secondo: Int = 0) -> Date { Prova.alle(m, d, ora, minuto, secondo) }
        let memoria = ["wallet", "notifica", "senzaImporto", "provata", "arrivato"].map { ($0, UserDefaults.standard.object(forKey: "automazioni." + $0)) }, cambi = ["CHF", "JPY"].map { ($0, UserDefaults.standard.object(forKey: "cambio." + $0)) }
        defer {
            for (k, v) in memoria { UserDefaults.standard.set(v, forKey: "automazioni." + k) }
            for (k, v) in cambi { UserDefaults.standard.set(v, forKey: "cambio." + k) }
        }

        do {   // carta collegata alla banca: il pagamento conta subito, poi arriva l'addebito e resta uno; e al contrario
            let p = Prova(), conto = p.collegato("Hype")
            p.wallet(g(1, 11, 13, 5), 12.5, "Esselunga", "Hype")
            p.apri()
            let m = p.b.movimenti[0]
            precondition(p.b.movimenti.count == 1 && m.conto === conto && conto.nomiWallet == ["Hype"] && m.daConfermare && m.data == g(1, 11, 13, 5) && p.buste == 0, p.b.elenco)
            precondition(DatiIniziali.è(m.categoria, "Spesa alimentare") && m.titolo == "Esselunga" && p.b.totali.spese == 12.5 && VoceMovimento(m).attendeBanca, p.b.elenco)
            precondition(p.b.arriva(g(1, 13), -12.5, "PAGAMENTO POS ESSELUNGA MILANO", conto) === m && !m.daConfermare && p.b.movimenti.count == 1 && p.b.totali.spese == 12.5, p.b.elenco)
            // l'addebito è già lì quando si legge la casella
            p.b.arriva(g(1, 14), -7.8, "PAGAMENTO POS KROMAX TORINO", conto)
            p.wallet(g(1, 14, 9), 7.8, "Kromax", "Hype")
            p.apri()
            precondition(p.b.movimenti.count == 2 && p.b.movimenti.allSatisfy { $0.origine == .applePay && $0.idEsterno != nil && !$0.daConfermare } && p.b.totali.spese == 20.3, p.b.elenco)
            // la banca non dice chi è, Wallet sì: resta il nome buono, e la volta dopo la descrizione è già nota
            p.wallet(g(1, 15), 3.7, "Bar della Piazza", "Hype")
            p.apri()
            precondition(p.b.arriva(g(1, 16), -3.7, "SUMUP *ROSSI MARIO", conto).titolo == "Bar della Piazza" && p.b.arriva(g(1, 25), -1.4, "SUMUP *ROSSI MARIO", conto).titolo == "Bar della Piazza", p.b.elenco)
            // Wallet non lo riconosce, la banca sì (codice merceologico)
            p.wallet(g(1, 18), 21, "Zeltra", "Hype")
            p.apri()
            let zeltra = Sincronizzazione.registra(DatiMovimento(descrizione: "ZELTRA MILANO", importo: -21, mcc: "5411"), data: g(1, 19), idEsterno: "prova-z", conto: conto, origine: .banca, con: Schedario(p.b.ctx), in: p.b.ctx)
            precondition(zeltra.origine == .applePay && zeltra.fonte == .mcc && DatiIniziali.è(zeltra.categoria, "Spesa alimentare"), p.b.elenco)
        }
        do {   // due caffè uguali lo stesso giorno, in ogni ordine: restano due
            for ordine in ["wwbb", "wbwb", "bwwb", "bbww", "bwbw", "wbbw"] {
                let p = Prova(), conto = p.collegato("Hype")
                var w = 0
                for c in ordine {
                    if c == "w" { w += 1; p.wallet(g(1, 11, 8 + w * 3), 1.2, "Bar Sport", "Hype"); p.apri() } else { p.b.arriva(g(1, 11), -1.2, "PAGAMENTO POS BAR SPORT", conto) }
                }
                aggiorna(in: p.b.ctx)
                precondition(p.b.movimenti.count == 2 && p.b.movimenti.allSatisfy { !$0.daConfermare && $0.origine == .applePay } && p.b.totali.spese == 2.4, "\(ordine) \(p.b.elenco)")
            }
        }
        do {   // rifiutato, o mai addebitato: si toglie da solo quando la banca è andata oltre, non prima
            let p = Prova(), conto = p.collegato("Hype")
            p.wallet(g(1, 11), 30, "Kromax", "Hype")
            p.wallet(g(1, 11, 15), 45, "Zeltra", "Hype")
            p.apri()
            p.b.movimenti.first { $0.importo == -45 }!.nota = "cena con Anna"
            p.letta(conto, g(1, 20))
            precondition(p.b.movimenti.count == 2)
            p.letta(conto, g(1, 25))
            precondition(p.b.movimenti.count == 2, "la banca non ha ancora mandato niente di quei giorni")
            p.b.arriva(g(1, 22), -5, "PAGAMENTO POS ALTRO", conto)
            p.letta(conto, g(1, 25))
            // quello su cui l'utente ha scritto non si butta: si dice
            precondition(p.b.movimenti.map(\.importo).sorted() == [-45, -5] && avvisi(in: p.b.ctx).map(\.id) == ["mai-addebitato"], p.b.elenco)
            // rifiutato e subito riprovato: due tocchi in un minuto sono uno; dopo cinque minuti sono due
            p.wallet(g(2, 1, 10, 0, 0), 9, "Kromax", "Hype"); p.wallet(g(2, 1, 10, 0, 40), 9, "Kromax", "Hype"); p.wallet(g(2, 1, 10, 6), 9, "Kromax", "Hype")
            p.apri()
            precondition(p.b.movimenti.filter { $0.importo == -9 }.count == 2, p.b.elenco)
        }
        do {   // la cifra vera si sa dopo: la mancia, la cauzione della pompa di benzina
            let p = Prova(), conto = p.collegato("Hype")
            p.wallet(g(1, 11), 101, "Q8", "Hype"); p.wallet(g(1, 12), 50, "Trattoria Rossi", "Hype"); p.wallet(g(1, 12, 15), 60, "Kromax", "Hype")
            p.apri()
            let cena = p.b.movimenti.first { $0.importo == -50 }!
            cena.quotaAltri = 25
            p.b.arriva(g(1, 12), -45.3, "PAGAMENTO POS Q8 SELF 4521", conto); p.b.arriva(g(1, 13), -55, "PAGAMENTO POS TRATTORIA ROSSI", conto); p.b.arriva(g(1, 13), -90, "PAGAMENTO POS KROMAX", conto)
            p.letta(conto, g(1, 13))
            precondition(p.b.movimenti.map(\.importo).sorted() == [-90, -60, -55, -45.3] && cena.importo == -55 && cena.quotaAltri == 25 && !cena.daConfermare, p.b.elenco)   // 90 euro non sono la mancia di 60
            // al supermercato una cifra più bassa può essere un'altra spesa, pagata con la carta: si aspetta quella giusta
            p.wallet(g(1, 20), 45.2, "Esselunga", "Hype"); p.wallet(g(1, 20, 18), 31, "Esselunga", "Hype")
            p.apri()
            p.b.arriva(g(1, 20), -3.1, "PAGAMENTO POS ESSELUNGA MILANO", conto)
            p.letta(conto, g(1, 21))
            precondition(p.b.movimenti.count == 7, p.b.elenco)
            p.b.arriva(g(1, 22), -45.2, "PAGAMENTO POS ESSELUNGA MILANO", conto); p.b.arriva(g(1, 23), -2, "PAGAMENTO POS ALTRO", conto)
            p.letta(conto, g(1, 24))
            precondition(p.b.movimenti.contains { $0.importo == -31 }, "è domenica: in banca sono passati due giorni soli \(p.b.elenco)")
            p.letta(conto, g(1, 26))
            precondition(p.b.movimenti.suffix(3).map(\.importo).sorted() == [-45.2, -3.1, -2], p.b.elenco)   // i 31 euro sono diventati 3,10: merce resa alla cassa
        }
        do {   // sull'addebito, illeggibile, l'utente ha già scritto; poi Wallet dice che negozio era: nome e nota insieme
            let p = Prova(), conto = p.collegato("Hype"), addebito = p.b.arriva(g(1, 12), -9, "SUMUP *ROSSI MARIO", conto)
            addebito.nota = "con Anna"
            p.wallet(g(1, 12), 9, "Farmacia Centrale", "Hype")
            p.apri()
            precondition(p.b.movimenti == [addebito] && addebito.titolo == "Farmacia Centrale" && addebito.categoria?.nome == "Salute" && addebito.nota == "con Anna", p.b.elenco)
        }
        do {   // la mancia, con una carta che si aggiorna con l'estratto: annullata l'importazione il pagamento torna ad aspettare. Quello corretto dall'utente resta suo
            let p = Prova(), carta = p.blu()
            p.wallet(g(1, 12), 50, "Trattoria Rossi"); p.wallet(g(1, 13), 60, "Trattoria Bianchi")
            p.apri()
            let mio = p.b.movimenti[1]
            (mio.titolo, mio.fonte) = ("Compleanno", .utente)
            let i = p.importa(p.estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 12), -55, "TRATTORIA ROSSI  ROMA"), (g(1, 13), -66, "TRATTORIA BIANCHI  ROMA")]), su: carta)
            precondition(p.b.movimenti.map(\.importo) == [-55, -66] && p.b.movimenti[1].titolo == "Compleanno" && !p.b.movimenti.contains(where: \.daConfermare), p.b.elenco)
            Contabilita.correggi(mio, importoInValuta: -58, valuta: "EUR")
            ImportEstratto.annulla(i, in: p.b.ctx)
            aggiorna(in: p.b.ctx)
            precondition(p.b.movimenti.count == 2 && p.b.movimenti.allSatisfy { $0.daConfermare && $0.idEsterno == nil && $0.conto === carta && $0.descrizioneOriginale.hasPrefix("Trattoria") }, p.b.elenco)
            // l'estratto di un'altra carta importato qui per sbaglio non li cancella: c'è il tempo di accorgersene
            let altro = p.importa(p.estratto(g(1, 1), g(1, 28), da: 0, [(g(1, 5), -8, "KROMAX  TORINO")]), su: carta, appena: true)
            precondition(p.b.movimenti.count == 3, p.b.elenco)
            ImportEstratto.annulla(altro, in: p.b.ctx)
            precondition(p.b.movimenti.map(\.importo) == [-50, -58], p.b.elenco)
        }
        do {   // due pieni uguali in due giorni, e Wallet dice la cauzione: ognuno prende la riga del suo giorno, anche se il file comincia dall'ultimo
            let p = Prova(), carta = p.blu()
            p.wallet(g(1, 12, 13), 101, "Q8"); p.wallet(g(1, 13, 15), 101, "Q8")
            p.apri()
            p.importa(p.estratto(g(1, 9), g(1, 21), da: 0, [(g(1, 13), -21.46, "Q8 SELF 4521"), (g(1, 12), -21.46, "Q8 SELF 4521")]), su: carta)
            precondition(p.b.movimenti.map(\.importo) == [-21.46, -21.46] && p.b.movimenti.allSatisfy { !$0.daConfermare }, p.b.elenco)
        }
        do {   // due cene uguali in due sere di fila; l'elenco, arrivato prima di Wallet, ha solo la seconda: ognuna prende la riga del suo giorno, l'altra aspetta
            let p = Prova(), carta = p.blu()
            p.importa(p.estratto(g(1, 13), g(1, 21), da: 0, [(g(1, 13), -50, "TRATTORIA ROSSI  ROMA")]), su: carta)
            p.wallet(g(1, 12, 20), 50, "Trattoria Rossi"); p.wallet(g(1, 13, 13), 50, "Trattoria Rossi")
            p.apri()
            precondition(p.b.movimenti.map(\.daConfermare) == [true, false], p.b.elenco)
        }
        do {   // archiviata con un pagamento ancora in attesa, e poi l'addebito: quell'acquisto conta una volta
            let p = Prova(), conto = p.collegato("Hype"), carta = p.b.conto("Diners Club", .carta)
            carta.nomiWallet = ["Carta Blu"]
            p.wallet(g(1, 3), 29.47, "Farmacia Centrale")
            p.apri()
            Conti.archivia(carta, in: p.b.ctx)
            p.b.arriva(g(2, 5), -29.47, "ADDEBITO SDD DINERS CLUB ITALIA", conto)
            aggiorna(in: p.b.ctx)
            precondition(p.b.totali.spese == 29.47 && Contabilita.saldo(carta) == 0, p.b.elenco)
        }
        do {   // la stessa cifra due volte: ogni riga va all'acquisto del suo giorno, anche se di uno scontrino non si sa il conto, e prima a chi ha il suo nome
            let p = Prova(), carta = p.blu()
            p.wallet(g(1, 8), 22.05, "Kromax"); p.wallet(g(1, 12, 16), 6.39, "Zara")
            p.apri()
            let foto = [p.b.scontrino("Kromax", g(1, 10, 15), 22.05, nil), p.b.scontrino("Bar della Piazza", g(1, 12, 8), 6.39, nil)]
            p.importa(p.estratto(g(1, 9), g(1, 21), da: 0, [(g(1, 10), -22.05, "KROMAX  TORINO"), (g(1, 12), -6.39, "SUMUP  *ROSSI MARIO"), (g(1, 12), -6.39, "ZARA  MILANO")]), su: carta)
            precondition(p.b.movimenti.count == 4 && foto.allSatisfy { !$0.daConfermare && $0.conto === carta }, p.b.elenco)
        }
        do {   // scontrino e Wallet insieme, in ogni ordine, poi l'addebito: un movimento solo
            let p = Prova(), conto = p.collegato("Hype")
            let pane = p.b.scontrino("Panetteria", g(1, 11, 9), 6.4, nil)
            p.wallet(g(1, 11, 9, 2), 6.4, "Panetteria", "Hype")
            p.apri()
            precondition(p.b.movimenti.count == 1 && pane.conto === conto && pane.origine == .applePay && pane.scontrino != nil && Abbinamento.attendeBanca(pane), p.b.elenco)
            // un secondo pagamento uguale non è di quello scontrino, né lo è uno di giorni prima
            p.wallet(g(1, 11, 18), 6.4, "Panetteria", "Hype"); p.wallet(g(1, 14), 6.4, "Panetteria", "Hype")
            p.apri()
            precondition(p.b.movimenti.count == 3, p.b.elenco)
            // lo scontrino di ieri, pagato con un'altra carta, non è del pagamento uguale di stamattina
            let ieri = p.b.scontrino("Zeltra", g(1, 17, 11), 2.99, nil)
            p.wallet(g(1, 18, 10), 2.99, "Zeltra", "Hype")
            p.apri()
            precondition(p.b.movimenti.count == 5 && ieri.conto == nil && Abbinamento.movimentoBancaPer(totale: 2.99, data: g(1, 17, 11), negozio: "Zeltra", in: p.b.ctx) == nil, p.b.elenco)
            for m in p.b.movimenti where m.importo == -2.99 { p.b.ctx.delete(m) }
            // la cena con la mancia di ieri e una uguale stasera: l'addebito di ieri non è di stasera
            p.wallet(g(1, 21, 13), 50, "Trattoria Rossi", "Hype"); p.wallet(g(1, 22, 20), 55, "Trattoria Rossi", "Hype")
            p.apri()
            p.b.arriva(g(1, 21), -55, "PAGAMENTO POS TRATTORIA ROSSI", conto)
            aggiorna(in: p.b.ctx)
            precondition(p.b.movimenti.filter { $0.data >= g(1, 21) }.map { "\($0.importo) \($0.daConfermare)" } == ["-55.0 false", "-55.0 true"], p.b.elenco)
            for m in p.b.movimenti where m.importo == -55 { p.b.ctx.delete(m) }
            // la stessa cifra lo stesso giorno, in un altro negozio e a un'altra ora: lo scontrino non è suo
            p.wallet(g(1, 19, 17, 5), 23.67, "Zeltra", "Hype")
            p.apri()
            precondition(Abbinamento.movimentoBancaPer(totale: 23.67, data: g(1, 19, 13, 24), negozio: "Kromax", in: p.b.ctx) == nil
                && Abbinamento.movimentoBancaPer(totale: 23.67, data: g(1, 19, 16, 58), negozio: "Kromax", in: p.b.ctx) != nil && Abbinamento.movimentoBancaPer(totale: 23.67, data: g(1, 19, 13, 24), negozio: "Zeltra", in: p.b.ctx) != nil)
            for m in p.b.movimenti where m.importo == -23.67 { p.b.ctx.delete(m) }
            // la cena senza la mancia: tra il caffè del giorno dopo e il conto vero, che hanno un nome in comune, vince la cifra vicina
            p.wallet(g(1, 26, 20), 34.45, "Trattoria Rossi", "Hype")
            p.apri()
            p.b.arriva(g(1, 27), -3.54, "PAGAMENTO POS SUMUP *ROSSI MARIO", conto); p.b.arriva(g(1, 28), -37.9, "PAGAMENTO POS TRATTORIA ROSSI", conto)
            aggiorna(in: p.b.ctx)
            precondition(p.b.movimenti.filter { $0.data >= g(1, 26) }.map { "\($0.importo) \($0.origineRaw)" } == ["-37.9 applePay", "-3.54 banca"], p.b.elenco)
            for m in p.b.movimenti where [-37.9, -3.54].contains(m.importo) { p.b.ctx.delete(m) }
            // Wallet dice i franchi, il conto è in euro: lo scontrino attaccato resta in franchi
            p.wallet(g(1, 24, 10), 34.41, "Kiosk Muster", "Hype", valuta: "CHF")
            p.apri()
            let foto = Scontrino(negozio: "Kiosk Muster", data: g(1, 24, 10), totale: 34.41), franchi = p.b.movimenti.first { $0.importoOriginale == -34.41 }!
            (foto.valuta, franchi.conto) = ("CHF", conto)
            p.b.ctx.insert(foto)
            SalvataggioScansione.collega(foto, a: franchi, categoria: nil, sottocategoria: "", in: p.b.ctx)
            precondition(foto.valuta == "CHF" && franchi.valutaOriginale == "CHF", p.b.elenco)
            for m in p.b.movimenti where m === franchi { foto.movimento = nil; p.b.ctx.delete(m) }
            // Wallet non ha detto il negozio, e lo stesso giorno c'è un addebito uguale che ne ha il nome: vince chi ha pagato in quel minuto
            p.wallet(g(1, 25, 14, 34), 22.64, nil, "Hype")
            p.apri()
            p.b.arriva(g(1, 25), -22.64, "PAGAMENTO POS ESSELUNGA MILANO", p.b.conto("Altro"))
            precondition(Abbinamento.movimentoBancaPer(totale: 22.64, data: g(1, 25, 14, 36), negozio: "Esselunga", in: p.b.ctx)?.movimento.origine == .applePay, p.b.elenco)
            for m in p.b.movimenti where m.importo == -22.64 { p.b.ctx.delete(m) }
            // Wallet non ha detto il negozio: lo scontrino di cinque ore dopo è di un altro acquisto della stessa cifra
            p.wallet(g(1, 19, 11), 22.36, nil, "Hype")
            p.apri()
            precondition(Abbinamento.movimentoBancaPer(totale: 22.36, data: g(1, 19, 16), negozio: "Zara", in: p.b.ctx) == nil && Abbinamento.movimentoBancaPer(totale: 22.36, data: g(1, 19, 11, 10), negozio: "Zara", in: p.b.ctx) != nil, p.b.elenco)
            for m in p.b.movimenti where m.importo == -22.36 { p.b.ctx.delete(m) }
            let trovato = Abbinamento.movimentoBancaPer(totale: 6.4, data: g(1, 14, 12, 5), negozio: "Panetteria", in: p.b.ctx)
            precondition(trovato?.movimento.data == g(1, 14) && trovato?.nome == true && Abbinamento.movimentoBancaPer(totale: 6.4, data: g(1, 8), negozio: "Panetteria", in: p.b.ctx) == nil)
            for _ in 1...3 { p.b.arriva(g(1, 15), -6.4, "POS PANETTERIA", conto) }
            p.letta(conto, g(2, 10))
            precondition(p.b.movimenti.count == 3 && p.b.totali.spese.centesimi == 19.2 && pane.scontrino != nil && !pane.daConfermare, p.b.elenco)
        }
        do {   // la foto dello scontrino dopo il pagamento, con la carta dell'estratto: aspetta ancora l'addebito, che quando arriva da solo non lo conta di nuovo
            let p = Prova(), corrente = p.collegato("Corrente"), carta = p.blu()
            p.wallet(g(1, 11), 40, "Panetteria"); p.wallet(g(1, 12), 60, "Kromax")
            p.apri()
            let pane = p.b.movimenti[0], s = Scontrino(negozio: "Panetteria", data: g(1, 11), totale: 40)
            p.b.ctx.insert(s)
            SalvataggioScansione.collega(s, a: pane, categoria: pane.categoria, sottocategoria: pane.sottocategoria, in: p.b.ctx)
            precondition(pane.scontrino === s && pane.daConfermare && pane.origine == .applePay)
            // anche se l'utente ha messo l'addebito della carta in una sua categoria
            Classificatore.impara(chiave: "dinersclub", tipo: .spesa, categoria: Classificatore.categoria(nome: "Acquisti vari", in: p.b.ctx), sottocategoria: "", titolo: "La mia Diners", in: p.b.ctx)
            carta.istituto = "Diners Club"
            p.b.arriva(g(2, 4), -130, "ADDEBITO SDD DINERS CLUB ITALIA", corrente)
            p.letta(corrente, g(2, 4))
            precondition(p.b.totali.spese == 130 && Contabilita.saldo(carta) == 0 && p.b.movimenti.count == 4, p.b.elenco)
            // eliminato uno dei due pagamenti, la riga lo segue
            Contabilita.elimina(p.b.movimenti.first { $0.importo == -60 }!, in: p.b.ctx)
            aggiorna(in: p.b.ctx)
            try! p.b.ctx.save()
            precondition(p.b.totali.spese == 130 && Contabilita.saldo(carta) == 0, p.b.elenco)
        }
        do {   // pagati l'ultimo giorno e registrati dopo la chiusura: sono dell'estratto seguente, e il suo addebito non li conta di nuovo
            let p = Prova(), corrente = p.collegato("Corrente"), carta = p.b.conto("Nexi Classic", .carta)
            carta.nomiWallet = ["Carta Blu"]
            p.wallet(g(1, 20), 15, "Kromax"); p.wallet(g(1, 31), 80, "Zeltra"); p.wallet(g(2, 10), 20, "Kromax"); p.wallet(g(3, 5), 7, "Kromax")
            p.apri()
            p.importa(p.estratto(g(1, 1), g(1, 31), da: 0, [(g(1, 20), -15, "KROMAX  TORINO")]))
            p.b.arriva(g(3, 15), -100, "ADDEBITO SDD NEXI PAYMENTS SPA", corrente)   // l'estratto di febbraio non c'è ancora
            p.letta(corrente, g(3, 15))
            precondition(p.b.totali.spese == 122, p.b.elenco)
            // saltato anche quello di marzo: ognuno paga il suo mese
            p.b.arriva(g(4, 15), -7, "ADDEBITO SDD NEXI PAYMENTS SPA", corrente)
            p.letta(corrente, g(4, 15))
            precondition(p.b.totali.spese == 122, p.b.elenco)
        }
        do {   // quella riga è un conguaglio: la previsione della carta non cambia
            let p = Prova(), corrente = p.collegato("Corrente"), carta = p.blu()
            for mese in 1...2 { for giorno in [2, 6, 10, 14, 18] { p.b.arriva(g(mese, giorno), -20, "KROMAX  TORINO", carta, origine: .estratto) } }
            for mese in 1...2 { p.b.chiudi(carta, g(mese, 1), g(mese, 28), saldo: nil) }   // l'ultimo è di due mesi e mezzo prima dell'addebito
            for giorno in [3, 9, 15] { p.wallet(g(4, giorno), 30, "Zeltra") }
            p.wallet(g(5, 2), 7, "Zeltra")
            p.apri()
            func stima() -> [Double] { let e = Previsione.calcola(in: p.b.ctx, oggi: g(5, 13, 0)); return [e.nonVisti.first { $0.conto === carta }?.stima ?? -1, e.variabile, e.speso] }
            let prima = stima()
            p.b.arriva(g(5, 12), -110, "ADDEBITO DINERS CLUB ITALIA", corrente)
            p.letta(corrente, g(5, 12))
            precondition(p.b.movimenti.contains { giàContata($0) && $0.importo == 90 } && stima()[0] == prima[0] && stima()[2].centesimi == (prima[2] + 20).centesimi, "\(prima) \(stima()) \(p.b.elenco)")
        }
        do {   // Wallet e notifica della stessa carta: uno solo; due caffè detti da tutti e due restano due; ciò che non è un pagamento si scarta
            let p = Prova(), conto = p.blu()
            (Automazione.wallet.ultima, Automazione.notifica.ultima) = (nil, nil)
            p.wallet(g(1, 11, 10), 1.3, "Bar Sport"); p.notifica(g(1, 11, 10, 1), "Hai speso 1,30 € presso BAR SPORT MILANO")
            p.notifica(g(1, 11, 10, 5), "Hai speso 1,30 € presso BAR SPORT MILANO"); p.wallet(g(1, 11, 10, 6), 1.3, "Bar Sport")
            p.notifica(g(1, 11, 20), "Hai speso 19,99 € presso ZALANDO.IT"); p.notifica(g(1, 11, 21), "Il codice per il pagamento di 45,00 € è 123456"); p.notifica(g(1, 11, 22), "Rimborso di 10,00 € da ZARA")
            p.wallet(g(1, 11, 23), 0, "Kromax"); p.wallet(g(1, 11, 23), nil, nil)
            p.apri()
            precondition(p.b.movimenti.count == 4 && p.b.movimenti.allSatisfy { $0.conto === conto } && p.b.totali.spese.centesimi == 12.59 && p.b.totali.entrate == 0 && p.buste == 0, p.b.elenco)
            precondition(Automazione.wallet.ultima == g(1, 11, 23) && Automazione.notifica.ultima == g(1, 11, 22) && Automazione.senzaImporto == g(1, 11, 23))
        }
        do {   // la carta che si aggiorna con l'estratto: si vede subito, e l'estratto non la conta due volte
            let p = Prova(), corrente = p.collegato("Corrente")
            // il nome è nuovo e l'app non ha ancora quella carta: i pagamenti contano, e si chiede una volta sola
            for (giorno, importo, chi) in [(3, 30.0, "La Piadineria"), (9, 12.4, "Esselunga"), (12, 1.2, "Bar Sport"), (12, 1.2, "Bar Sport"), (15, 80, "Kromax"), (19, 9, "Bar Sport")] { p.wallet(g(1, giorno, Int(importo) % 24), importo, chi); p.apri() }
            p.wallet(g(1, 12, 18), 1.2, "Bar Sport")
            p.apri()
            let domanda = carteDaAssegnare(in: p.b.ctx)
            precondition(domanda.count == 1 && domanda[0].nome == "Carta Blu" && p.b.movimenti.count == 6 && p.b.totali.spese.centesimi == 133.8 && avvisi(in: p.b.ctx).map(\.id) == ["wallet-carta"], p.b.elenco)
            assegna("Carta Blu", a: nil, in: p.b.ctx)
            let carta = p.b.movimenti[0].conto!
            precondition(carta.nome == "Carta Blu" && carta.tipo == .carta && p.b.movimenti.allSatisfy { $0.conto === carta } && carteDaAssegnare(in: p.b.ctx).isEmpty && avvisi(in: p.b.ctx).isEmpty && Contabilita.saldo(carta).centesimi == -133.8)
            p.wallet(g(1, 22, 9), 5, "Bar Sport", "carta blu")   // già nel periodo dopo
            p.apri()
            precondition(p.b.movimenti.last?.conto === carta)

            // l'addebito arriva prima dell'estratto: conta solo ciò che Wallet non sapeva
            let addebito = p.b.arriva(g(2, 4), -183, "ADDEBITO SDD DINERS CLUB ITALIA", corrente)
            p.letta(corrente, g(2, 4))
            precondition(addebito.tipo == .spesa && p.b.totali.spese.centesimi == 188 && Contabilita.saldo(carta).centesimi == -5, "contati due volte: \(p.b.totali.spese) \(p.b.elenco)")
            aggiorna(in: p.b.ctx)
            precondition(p.b.totali.spese.centesimi == 188 && p.b.movimenti.count == 9)

            // l'estratto si riconosce dagli acquisti, qualunque nome abbia la carta. Kromax era stato rifiutato; l'ultimo caffè è di due giorni prima
            // della chiusura e può essere nell'estratto dopo; in più c'è un acquisto in rete che Wallet non vede
            let righe = [(g(1, 3), -30.0, "LA PIADINERIA  MILANO"), (g(1, 9), -12.4, "ESSELUNGA  MILANO"), (g(1, 12), -1.2, "BAR SPORT  ROMA"), (g(1, 12), -1.2, "BAR SPORT  ROMA"), (g(1, 14), -138.2, "AMAZON.IT  LUXEMBOURG")]
            let gennaio = p.estratto(g(1, 1), g(1, 21), da: 0, righe)
            precondition(ImportEstratto.conto(per: gennaio, in: p.b.ctx).conto === carta)
            let i = p.importa(gennaio)
            precondition(i.righe == 5 && p.b.totali.spese.centesimi == 197 && addebito.tipo == .giroconto && p.b.movimenti.filter { $0.titolo == "La Piadineria" }.count == 1, "\(p.b.totali.spese) \(p.b.elenco)")   // 183 più 9 e 5 del periodo dopo
            precondition(!p.b.movimenti.contains(where: giàContata) && p.b.movimenti.filter(\.daConfermare).map(\.importo).sorted() == [-9, -5])

            // lo stesso estratto un'altra volta non cambia niente
            let prima = p.b.elenco
            p.importa(gennaio)
            precondition(p.b.elenco == prima, "\(prima)\n—\(p.b.elenco)")
            carta.importazioni.sorted { $0.data < $1.data }.dropFirst().forEach { ImportEstratto.annulla($0, in: p.b.ctx) }

            // annullato: i pagamenti tornano ad aspettare sulla loro carta, e reimportandolo tornano a posto
            ImportEstratto.annulla(carta.importazioni[0], in: p.b.ctx)
            aggiorna(in: p.b.ctx)
            precondition(p.b.movimenti.filter { $0.daConfermare && $0.conto === carta }.count == 6 && addebito.tipo == .spesa && p.b.totali.spese.centesimi == 188, "\(p.b.totali.spese) \(p.b.elenco)")
            p.importa(gennaio)
            precondition(p.b.totali.spese.centesimi == 197, p.b.elenco)

            // l'estratto dopo porta il caffè in ritardo; quello del 22 non c'è, e i suoi giorni sono coperti
            p.importa(p.estratto(g(1, 22), g(2, 21), da: 183, [(g(2, 4), 183, "ADDEBITO IN C/C SALVO BUON FINE"), (g(1, 19), -9, "BAR SPORT  ROMA"), (g(2, 10), -50, "KROMAX  TORINO")]))
            precondition(p.b.totali.spese.centesimi == 242 && Contabilita.saldo(carta).centesimi == -59 && !p.b.movimenti.contains(where: \.daConfermare), "\(p.b.totali.spese) \(Contabilita.saldo(carta)) \(p.b.elenco)")
        }
        do {   // una riga corretta nell'anteprima dell'estratto: vale anche se completa un pagamento di Wallet, e per i prossimi
            let p = Prova(), carta = p.blu()
            p.wallet(g(1, 11), 25, "Zeltra"); p.wallet(g(1, 12), 20, "Amazon")
            p.apri()
            let e = p.estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 11), -25, "ZELTRA SRL  ROMA"), (g(1, 12), -20, "AMAZON.IT  LUXEMBOURG")])
            var v = ImportEstratto.voci(e, su: carta, in: p.b.ctx)
            for i in v.indices { v[i].suggerimento.categoria = Classificatore.categoria(nome: "Regali", in: p.b.ctx); v[i].suggerimento.sottocategoria = "Regali"; v[i].corretta = true }
            ImportEstratto.importa(e, v, su: carta, in: p.b.ctx)
            precondition(p.b.movimenti.count == 2 && p.b.movimenti.allSatisfy { DatiIniziali.è($0.categoria, "Regali") && !$0.daConfermare }, p.b.elenco)
            p.wallet(g(1, 25), 26, "Zeltra"); p.wallet(g(1, 25, 13), 21, "Amazon")
            p.apri()
            precondition(p.b.movimenti.suffix(2).map { DatiIniziali.è($0.categoria, "Regali") } == [true, false], p.b.elenco)   // dietro Amazon c'è di tutto
        }
        do {   // una ricorrenza dello stesso importo non è l'acquisto; la spesa scritta a mano sì
            let p = Prova(), carta = p.blu()
            for (nome, v) in [("Palestra Olimpia", -40.0), ("Cena da Gino", -52)] {
                let m = Movimento(data: g(1, 11), importo: v, tipo: .spesa, titolo: nome, origine: v == -40 ? .ricorrente : .manuale, stato: .confermato)
                p.b.ctx.insert(m)
                m.conto = carta
            }
            p.wallet(g(1, 11), 40, "Esselunga"); p.wallet(g(1, 11, 21), 52, "Trattoria da Gino")
            p.apri()
            precondition(p.b.movimenti.count == 3 && p.b.totali.spese == 132, p.b.elenco)
            // e il nome che le ha dato resta anche dopo l'estratto
            p.importa(p.estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 11), -52, "TRATTORIA DA GINO SNC  ROMA"), (g(1, 11), -40, "ESSELUNGA  MILANO"), (g(1, 11), -40, "PALESTRA OLIMPIA  ROMA")]))
            precondition(p.b.movimenti.count == 3 && p.b.movimenti.contains { $0.titolo == "Cena da Gino" && $0.idEsterno != nil } && p.b.movimenti.allSatisfy { $0.idEsterno != nil }, p.b.elenco)
        }
        do {   // l'elenco degli ultimi giorni, e l'estratto di due mesi dopo: di ciò che c'è in mezzo non si sa niente
            let p = Prova(), carta = p.blu()
            p.wallet(g(1, 20), 28, "Kromax")
            p.apri()
            p.b.chiudi(carta, g(1, 8), g(1, 16), saldo: nil); p.b.chiudi(carta, g(1, 22), g(2, 21), saldo: 0)
            for i in carta.importazioni { i.data = .distantPast }
            aggiorna(in: p.b.ctx)
            precondition(p.b.movimenti.count == 1, p.b.elenco)
        }
        do {   // un buco tra due estratti: di quei giorni non si sa niente, e il pagamento resta
            let p = Prova(), carta = p.blu()
            p.wallet(g(2, 10), 30, "Kromax")
            p.apri()
            p.b.chiudi(carta, g(1, 1), g(1, 21), saldo: nil); p.b.chiudi(carta, g(2, 22), g(3, 21), saldo: nil)
            aggiorna(in: p.b.ctx)
            precondition(p.b.movimenti.count == 1)
            p.b.chiudi(carta, g(1, 25), g(2, 21), saldo: nil)
            aggiorna(in: p.b.ctx)
            precondition(p.b.movimenti.count == 1)   // appena importato: può ancora essere annullato
            for i in carta.importazioni { i.data = .distantPast }
            aggiorna(in: p.b.ctx)
            precondition(p.b.movimenti.isEmpty)
        }
        do {   // valuta estera: in franchi con una carta in euro. Senza cambio aspetta nella casella
            Portafoglio.salvaCambio("CHF", 1.07)
            UserDefaults.standard.removeObject(forKey: "cambio.JPY")
            let p = Prova(), carta = p.b.conto("Diners Club", .carta)
            carta.nomiWallet = ["Carta Blu"]
            p.wallet(g(1, 11), 9.5, "Kiosk Muster", valuta: "CHF"); p.wallet(g(1, 12), 5_000, "Ramen Uno", valuta: "JPY")
            precondition(p.apri() == ["JPY"] && p.buste == 1 && p.b.movimenti.map(\.importo) == [-10.17] && p.b.movimenti[0].valutaOriginale == "CHF", p.b.elenco)
            Portafoglio.salvaCambio("JPY", 0.006)
            precondition(p.apri().isEmpty && p.buste == 0 && p.b.totali.spese.centesimi == 40.17, p.b.elenco)
            p.importa(p.estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 12), -10.3, "KIOSK MUSTER  BASEL"), (g(1, 13), -31, "RAMEN UNO  TOKYO")]))
            precondition(p.b.movimenti.count == 2 && p.b.totali.spese.centesimi == 41.3 && p.b.movimenti.allSatisfy { $0.valutaOriginale == nil && !$0.daConfermare } && Contabilita.saldo(carta).centesimi == -41.3, p.b.elenco)
        }
        do {   // in viaggio: Wallet dice i franchi, la notifica gli euro
            Portafoglio.salvaCambio("CHF", 1.07)
            let p = Prova()
            _ = p.blu()
            p.wallet(g(1, 11, 10), 9.5, "Kiosk Muster", valuta: "CHF"); p.notifica(g(1, 11, 10, 1), "Pagamento di 9,50 CHF (10,12 €) presso KIOSK MUSTER BASEL")
            p.apri()
            precondition(p.b.movimenti.count == 1 && p.b.totali.spese.centesimi == 10.17, p.b.elenco)
        }
        do {   // con Apple Pay si preleva anche: quando la banca lo dice, i soldi sono nei contanti
            let p = Prova(), conto = p.collegato("Hype")
            p.wallet(g(1, 11), 100, "Atm Milano", "Hype")
            p.apri()
            precondition(p.b.arriva(g(1, 12), -100, "PRELIEVO BANCOMAT ATM MILANO", conto).origine == .applePay && p.b.totali.spese == 0 && Contabilita.saldo(p.b.contanti) == 100, p.b.elenco)
            // un pagamento con la carta non è mai metà di un giroconto, anche se altrove entra la stessa cifra
            p.wallet(g(1, 13), 77, "Zeltra", "Hype")
            p.apri()
            precondition(p.b.arriva(g(1, 13), 77, "BONIFICO DA LUCA VERDI", p.b.conto("Altro")).tipo == .entrata && p.b.totali.spese == 77, p.b.elenco)
        }
        do {   // di quale conto è: stessa banca ma carta diversa, due conti possibili, nome mai visto. Nel dubbio si chiede
            let p = Prova(), corrente = p.b.conto("Fineco", istituto: "Fineco"), diners = p.b.conto("Diners Club", .carta), s = { Schedario(p.b.ctx) }
            precondition(s().conti(dellaCarta: "Fineco Debit").certo && !s().conti(dellaCarta: "Fineco Credit Card").certo && !s().conti(dellaCarta: "Fineco Gold").certo && s().conti(dellaCarta: "Carta Blu Diners Club").conti.first === diners)
            precondition(s().conti(dellaCarta: "Visa").conti.isEmpty && s().conti(dellaCarta: "Fineco Gold").conti.first === corrente)
            _ = p.b.conto("Fineco Oro", .carta, istituto: "Fineco")
            precondition(!s().conti(dellaCarta: "Fineco").certo)
            p.wallet(g(1, 11), 10, "Kromax", nil)
            p.apri()
            precondition(carteDaAssegnare(in: p.b.ctx).map(\.nome) == [""] && carteDaAssegnare(in: p.b.ctx)[0].conti.count == 3)
            assegna("", a: corrente, in: p.b.ctx)
            p.wallet(g(1, 12), 11, "Kromax", "")
            p.apri()
            precondition(p.b.movimenti.allSatisfy { $0.conto === corrente })
        }
        do {   // l'estratto di una carta mai vista non va proposto su quella che si conosce da Wallet; uno in comune può essere un caso, due no
            let p = Prova(), blu = p.blu()
            p.wallet(g(1, 11), 10, "Kromax"); p.wallet(g(1, 12), 11, "Kromax")
            p.apri()
            func conto(_ righe: (Date, Double, String)...) -> (conto: Conto, sicuro: Bool) { ImportEstratto.conto(per: p.estratto(g(1, 1), g(1, 21), da: 0, righe), in: p.b.ctx) }
            precondition(conto((g(1, 11), -33, "ZELTRA")).conto.modelContext == nil && conto((g(1, 11), -10, "ZELTRA")).conto === blu && !conto((g(1, 11), -10, "ZELTRA")).sicuro)
            precondition(conto((g(1, 11), -10, "KROMAX"), (g(1, 12), -11, "KROMAX")).sicuro)
        }
        do {   // il comando lanciato a mano arriva tutto vuoto, anche due giorni di fila: non è un errore, e un segno vecchio non deve restare
            let p = Prova()
            (Automazione.provata, Automazione.senzaImporto, Automazione.wallet.ultima) = (nil, g(1, 9, 23, 33), g(1, 9, 23, 33))
            for d in [g(1, 10, 7, 26), g(1, 11, 8)] {
                p.wallet(d, nil, "", "")
                p.apri()
                precondition(avvisi(in: p.b.ctx).isEmpty && p.b.movimenti.isEmpty && Automazione.provata == d && Automazione.wallet.ultima == d, "\(avvisi(in: p.b.ctx).map(\.id))")
            }
            // a telefono bloccato nessuno lancia un comando: era un pagamento, e i campi non sono collegati. Si dice finché non ne arriva uno buono
            p.wallet(g(1, 11, 18), nil, nil, nil, bloccato: true)
            p.apri()
            precondition(avvisi(in: p.b.ctx).map(\.id) == ["wallet-vuoti"] && p.b.movimenti.isEmpty && Automazione.arrivato.isEmpty)
            _ = p.blu()
            p.wallet(g(1, 12), 5, "Kromax")
            p.apri()
            precondition(avvisi(in: p.b.ctx).isEmpty && Automazione.senzaImporto == nil)
        }
        do {   // buste rovinate, chiuse per un'altra chiave, col nome scambiato: si scartano; le altre arrivano. L'app che si chiude a metà non raddoppia
            let p = Prova()
            _ = p.blu()
            let fm = FileManager.default, buona = PagamentoGrezzo(ricevutoIl: g(1, 11), fonte: .wallet, importo: 12, valuta: "EUR", esercente: "Kromax", carta: "Carta Blu")
            p.deposita(buona)
            let busta = try! Data(contentsOf: p.cartella.appending(path: buona.id.uuidString))
            var alterata = busta
            alterata[busta.count - 3] ^= 1
            for rovinata in [Data(), Data("ciao".utf8), busta.prefix(600), alterata, busta] { try! rovinata.write(to: p.cartella.appending(path: UUID().uuidString)) }
            try! Data("x".utf8).write(to: p.cartella.appending(path: "un altro file"))
            p.apri()
            precondition(p.b.movimenti.count == 1 && p.buste == 1 && fm.fileExists(atPath: p.cartella.appending(path: "un altro file").path), "\(p.buste) \(p.b.elenco)")
            try! busta.write(to: p.cartella.appending(path: buona.id.uuidString))   // salvata ma non tolta
            p.apri()
            precondition(p.b.movimenti.count == 1 && p.buste == 1, p.b.elenco)
        }
        do {   // duecento buste insieme, dopo una vacanza senza aprire l'app
            let p = Prova(), carta = p.blu(), inizio = Date()
            for i in 0..<200 { p.wallet(g(1, 1).addingTimeInterval(Double(i) * 7_200), Double(i % 7) + 0.5, ["Bar Sport", "Esselunga", "Kromax", "Q8"][i % 4]) }
            let chiuse = Date()
            p.apri()
            let secondi = Date().timeIntervalSince(chiuse)
            precondition(p.b.movimenti.count == 200 && p.buste == 0 && p.b.movimenti.allSatisfy { $0.conto === carta && $0.daConfermare }, "\(p.b.movimenti.count) \(p.buste)")
            precondition(secondi < 5, "duecento buste in \(secondi) secondi")
            print(String(format: "Casella: 200 buste chiuse in %.2f s e lette in %.2f s", chiuse.timeIntervalSince(inizio), secondi))
        }
        do {   // l'automazione funzionava e tace, ma la carta si usa
            let p = Prova(), carta = p.blu()
            p.wallet(g(1, 5), 10, "Kromax")
            p.apri()
            p.b.arriva(g(1, 5), -10, "KROMAX  TORINO", carta, origine: .estratto)
            for d in 0..<9 { p.b.arriva(g(1, 6).aggiungendo(giorni: d * 3), -8, "ZELTRA  ROMA", carta, origine: .estratto) }
            precondition(avvisi(in: p.b.ctx, oggi: g(2, 5)).isEmpty)
            p.b.arriva(g(2, 4), -8, "ZELTRA  ROMA", carta, origine: .estratto)
            precondition(avvisi(in: p.b.ctx, oggi: g(2, 5)).map(\.id) == ["wallet-muto"] && avvisi(in: p.b.ctx, oggi: g(6, 5)).isEmpty)
        }
        print("Pagamenti.autoverifica OK")
    }
}
#endif
