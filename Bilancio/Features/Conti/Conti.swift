import Foundation
import SwiftData

/// Operazioni sui conti che spostano soldi: fuori dalle schermate, così si provano.
enum Conti {

    /// I movimenti eliminati di un conto senza IBAN si ricordano col suo primo nome: cambiandolo non devono tornare.
    static func rinomina(_ c: Conto, _ nome: String) {
        if c.nome != nome { Riconoscimento.ricordaNome(c) }
        c.nome = nome
    }

    /// L'utente dice quanto c'è sul conto alla fine di un giorno: da lì in poi lo muovono i movimenti. Per una carta è il debito, negativo.
    static func imposta(saldo: Double, al giorno: Date, di c: Conto) {
        c.saldoIniziale = saldo
        c.saldoInizialeData = giorno.fineGiorno
    }

    /// La valuta scritta quando il conto è nato era sbagliata: i suoi importi sono nella nuova. Poi serve `Contabilita.applicaCambiStorici`.
    static func cambiaValuta(di c: Conto, in nuova: String) {
        let vecchia = c.valuta
        guard nuova != vecchia else { return }
        c.valuta = nuova
        for m in c.movimenti where (m.valutaOriginale ?? "EUR") == vecchia {
            Contabilita.correggi(m, importoInValuta: Abbinamento.nelConto(m), valuta: nuova)
            // i contanti di un prelievo, o il debito di una carta pagato da qui
            if let context = c.modelContext, let altra = Abbinamento.altraMeta(di: m, in: context), Abbinamento.creataDallApp(altra) { altra.importo = -m.importo }
        }
        if let context = c.modelContext { Contanti.aggiorna(in: context) }
    }

    /// Il conto non si usa più: non conta nella liquidità e niente ci scrive più sopra. I suoi movimenti restano.
    static func archivia(_ c: Conto, in context: ModelContext) {
        c.archiviato = true
        ferma(c, in: context)
    }

    /// Un conto creato per errore, con i suoi movimenti. Le metà di giroconti rimaste sugli altri conti tornano a essere ciò che erano.
    static func elimina(_ c: Conto, in context: ModelContext) {
        guard c.tipo != .contanti else { return }
        ferma(c, in: context)
        for p in piani(c, in: context) { p.conto = nil }   // non ha una relazione inversa: resterebbe un riferimento a un conto che non c'è
        for m in Array(c.movimenti) where !m.isDeleted { Contabilita.elimina(m, ricorda: false, in: context) }
        context.delete(c)
        Contanti.aggiorna(in: context)   // ciò che era stato prelevato da qui
    }

    /// Banca, pagamenti previsti, piani di accumulo e file da importare non lo cercano più.
    private static func ferma(_ c: Conto, in context: ModelContext) {
        Sincronizzazione.scollega(c)
        for r in c.ricorrenze { r.attiva = false }
        for p in piani(c, in: context) { p.attivo = false }
        for p in c.profiliImport { p.conto = nil }
    }

    private static func piani(_ c: Conto, in context: ModelContext) -> [PianoPAC] { ((try? context.fetch(FetchDescriptor<PianoPAC>())) ?? []).filter { $0.conto === c } }

    /// Prelievo da un conto che nessuna banca aggiorna: esce nella valuta del conto, nei contanti entra il controvalore in euro.
    static func preleva(_ importo: Double, da c: Conto, il giorno: Date, in context: ModelContext) {
        let uscita = Movimento(data: giorno, importo: 0, tipo: .giroconto, titolo: String(localized: "Prelievo contanti"), origine: .manuale, stato: .confermato, conto: c)
        Contabilita.imposta(uscita, importoInValuta: -abs(importo), valuta: c.valuta)
        let entrata = Movimento(data: giorno, importo: -uscita.importo, tipo: .giroconto, titolo: String(localized: "Prelievo"), origine: .manuale, stato: .confermato,
                                conto: DatiIniziali.contoContanti(in: context))
        entrata.idEsterno = Abbinamento.prefissoContanti + UUID().uuidString   // segue le correzioni dell'altra metà
        context.insert(uscita)
        context.insert(entrata)
        Abbinamento.lega(uscita, entrata)
    }

    /// Un cambio tra due conti propri che l'utente segna da sé, perché almeno uno dei due non si può collegare. Quando poi arriva con un
    /// estratto, ogni metà si riconosce dalla cifra e dal giorno; se la cifra è un po' diversa, vale quella arrivata.
    static func cambia(_ dato: Double, da: Conto, _ ricevuto: Double, a: Conto, il giorno: Date, in context: ModelContext) {
        guard cambioPresente(dato, da: da, ricevuto, a: a, il: giorno, in: context) == nil else { return }
        func meta(_ importo: Double, _ c: Conto, _ altro: Conto, _ titolo: String) -> Movimento {
            if let m = Abbinamento.giàArrivata(importo, su: c, dallAltraParte: altro, il: giorno, in: context), m.coppia.isEmpty {
                Abbinamento.segnaComeGiroconto(m)
                m.fonte = .utente
                return m
            }
            let m = Movimento(data: giorno, importo: 0, tipo: .giroconto, titolo: titolo, origine: .manuale, stato: .confermato, conto: c)
            Contabilita.imposta(m, importoInValuta: importo, valuta: c.valuta)
            m.fonte = .utente
            context.insert(m)
            return m
        }
        let uscita = meta(-abs(dato), da, a, String(localized: "Verso \(a.nome)")), entrata = meta(abs(ricevuto), a, da, String(localized: "Da \(da.nome)"))
        Abbinamento.lega(uscita, entrata)
        Abbinamento.registraCostoCambio(uscita, entrata, in: context)
    }

    /// L'uscita di quel cambio, se c'è già tutto: l'hanno portato le banche, o l'utente l'aveva segnato. Di due cambi vicini le metà possono essersi incrociate.
    static func cambioPresente(_ dato: Double, da: Conto, _ ricevuto: Double, a: Conto, il giorno: Date, in context: ModelContext) -> Movimento? {
        guard let u = Abbinamento.giàArrivata(-abs(dato), su: da, dallAltraParte: a, il: giorno, in: context), !u.coppia.isEmpty,
              Abbinamento.giàArrivata(abs(ricevuto), su: a, dallAltraParte: da, il: giorno, in: context)?.coppia.isEmpty == false else { return nil }
        return u
    }
}

/// I contanti non hanno un estratto: si sa quanti ne entrano (i prelievi), non sempre dove vanno. L'app lo deduce, e si corregge da sola: a
/// mese concluso ciò che è stato prelevato e non ha uno scontrino è speso; quando l'utente li conta, vale quello che ha contato.
enum Contanti {
    static let chiaveAutomatici = "contanti.senzaScontrino"
    /// Id dei movimenti dedotti: uno per mese concluso, uno per conteggio.
    private static let mensile = "senza-scontrino:", differenza = "conta-contanti:"

    /// A mese concluso i contanti senza scontrino diventano una spesa. Si spegne dalla pagina dei contanti.
    private static var automatici: Bool { UserDefaults.standard.object(forKey: chiaveAutomatici) as? Bool ?? true }

    /// L'utente li ha contati: è come un estratto di quel momento, con solo il saldo.
    static func conta(_ contati: Double, alle ora: Date = Date(), in context: ModelContext) {
        let c = Importazione(nomeFile: "", dal: ora, al: ora, righe: 0, totale: 0, saldoFinale: contati, conto: nil)
        context.insert(c)
        c.conto = DatiIniziali.contoContanti(in: context)
        aggiorna(in: context, oggi: ora)
    }

    /// Dal più recente.
    static func conteggi(_ conto: Conto) -> [Importazione] { conto.importazioni.filter { !$0.isDeleted }.sorted { $0.al > $1.al } }

    /// Ripassa i contanti in ordine di tempo e riscrive ciò che ne deduce: da dove si partiva, le spese senza scontrino dei mesi conclusi, le
    /// differenze trovate contando. Va chiamata quando cambia qualcosa sui contanti: uno scontrino arrivato tardi abbassa la cifra del suo mese.
    static func aggiorna(in context: ModelContext, oggi: Date = Date()) {
        let conto = DatiIniziali.contoContanti(in: context), inizio = conto.saldoInizialeData ?? .distantPast
        func dedotto(_ m: Movimento) -> Bool { [mensile, differenza].contains { (m.idEsterno ?? "").hasPrefix($0) } }
        let miei = conto.movimenti.filter { !$0.isDeleted }
        let vecchi = Dictionary(miei.filter(dedotto).map { ($0.idEsterno!, $0) }) { a, _ in a }
        let eliminati = Set(Eliminati.di(conto).compactMap(\.riferimento))   // li ha tolti l'utente: non tornano
        let attive = automatici
        let conteggi = conteggi(conto).filter { !eliminati.contains(differenza + $0.codice) }
        let eventi = (miei.filter { $0.data > inizio && !dedotto($0) }.map { (quando: $0.data, importo: $0.importo, conteggio: Importazione?.none) } + conteggi.map { ($0.al, 0, $0) })
            .sorted { ($0.quando, $0.conteggio == nil ? 0 : 1) < ($1.quando, $1.conteggio == nil ? 0 : 1) }

        // i dati di esempio hanno un saldo di partenza scritto a mano, senza data; quello vero si deduce ogni volta da capo
        var partenza = conto.saldoInizialeData == nil ? conto.saldoIniziale : 0
        var saldo = partenza, nelMese = 0.0, mese: Date?
        /// Positivo = speso.
        var dedotti: [(id: String, quando: Date, importo: Double)] = []
        /// Quanti `dedotti` vengono prima dell'ultimo conteggio: quelli non si toccano più, i soldi contati c'erano davvero.
        var fissi = 0

        /// Finisce un mese: ciò che è entrato e non risulta uscito si considera speso.
        func chiudi(_ m: Date) {
            let v = min(nelMese, saldo).centesimi, id = mensile + EnableBanking.giornoISO(m).prefix(7)
            if attive, v >= 0.01, !eliminati.contains(id) {
                dedotti.append((id, m.inizioMeseSuccessivo.aggiungendo(giorni: -1), v))
                saldo -= v
            }
            nelMese = 0
        }
        func avanza(fino a: Date) {
            while let m = mese, m < a.inizioMese { chiudi(m); mese = m.inizioMeseSuccessivo }
            mese = mese ?? a.inizioMese
        }
        /// Quei soldi c'erano ancora: le spese supposte nei mesi prima erano troppe, a partire dall'ultima. Restituisce ciò che resta da spiegare.
        func recupera(_ quanto: Double) -> Double {
            var resto = quanto
            for i in dedotti.indices.dropFirst(fissi).reversed() where resto > 0 {
                let v = min(resto, dedotti[i].importo)
                dedotti[i].importo -= v
                resto -= v
            }
            return resto
        }
        for e in eventi {
            avanza(fino: min(e.quando, oggi))   // un movimento con una data futura non chiude il mese in corso
            if let c = e.conteggio {
                let contati = c.saldoFinale ?? 0
                var inPiu = contati - saldo
                if inPiu > 0 { inPiu = recupera(inPiu) }
                if inPiu > 0, c === conteggi.last { partenza += inPiu; inPiu = 0 }   // mai contati prima: li aveva già
                dedotti.append((differenza + c.codice, c.al, -inPiu))
                (saldo, nelMese, fissi) = (contati, 0, dedotti.count)
            } else {
                saldo += e.importo
                nelMese += e.importo
                if saldo < 0 {
                    let resto = recupera(-saldo)
                    // ponytail: dopo un conteggio il saldo può restare sotto zero (soldi arrivati da chissà dove): lo dirà il prossimo
                    if fissi == 0 { partenza += resto; saldo = 0 } else { saldo = -resto }
                }
            }
        }
        if mese != nil { avanza(fino: oggi) }

        if conto.saldoIniziale != partenza.centesimi { conto.saldoIniziale = partenza.centesimi }
        let giusti = dedotti.map { ($0.id, $0.quando, -$0.importo.centesimi) }.filter { $0.2 != 0 }
        for (id, m) in vecchi where !giusti.contains(where: { $0.0 == id }) { context.delete(m) }
        for (id, quando, importo) in giusti { scrivi(vecchi[id], id, quando, importo, su: conto, in: context) }
    }

    /// `m`: quello già scritto l'altra volta. L'utente può averne cambiato categoria o nome: finché resta una spesa si tocca solo l'importo.
    private static func scrivi(_ m: Movimento?, _ id: String, _ quando: Date, _ importo: Double, su conto: Conto, in context: ModelContext) {
        if let m, (m.importo > 0) == (importo > 0) {
            if m.importo != importo { m.importo = importo }
            return
        }
        if let m { context.delete(m) }
        let titolo = importo > 0 ? String(localized: "Contanti in più") : id.hasPrefix(mensile) ? String(localized: "Contanti senza scontrino") : String(localized: "Contanti non tracciati")
        let nuovo = Movimento(data: quando, importo: importo, tipo: importo > 0 ? .entrata : .spesa, titolo: titolo, origine: .manuale, stato: .confermato,
                              categoria: Classificatore.categoria(nome: importo > 0 ? "Altre entrate" : "Altro", in: context))
        nuovo.idEsterno = id
        nuovo.fonte = .regola
        if id.hasPrefix(mensile) { nuovo.nota = String(localized: "Contanti prelevati in questo mese di cui non c'è lo scontrino. Se ne aggiungi uno questa cifra scende da sola.") }
        context.insert(nuovo)
        nuovo.conto = conto   // dopo l'inserimento: solo così `conto.movimenti` lo contiene subito
    }
}

#if DEBUG
extension Conti {
    static func autoverifica() {
        func g(_ m: Int, _ d: Int) -> Date { BancoDiProva.giorno(2027, m, d) }
        let cambioPrima = UserDefaults.standard.double(forKey: "cambio.CHF")
        defer { UserDefaults.standard.set(cambioPrima, forKey: "cambio.CHF") }
        Portafoglio.salvaCambio("CHF", 1.08)
        let b = BancoDiProva(), conto = b.conto("Svizzero"), altro = b.conto("Altro")
        // saldo scritto a una data: i giorni prima c'erano già dentro
        imposta(saldo: 3_000, al: g(1, 1), di: conto)
        b.arriva(g(1, 1), -500, "AFFITTO", conto, origine: .estratto)
        b.arriva(g(1, 2), -100, "NEGOZIO", conto, origine: .estratto)
        precondition(Contabilita.saldo(conto) == 2_900)
        try! b.ctx.save()
        precondition(Contabilita.saldo(conto) == 2_900, "salvato o no è lo stesso, ma si legge in due modi: `Contabilita.movimenti(di:dopo:)`")
        // valuta sbagliata alla nascita: gli importi erano già franchi
        cambiaValuta(di: conto, in: "CHF")
        precondition(Contabilita.saldoInValuta(conto) == 2_900 && b.movimenti.map(\.importo) == [-540, -108] && b.movimenti.allSatisfy { $0.valutaOriginale == "CHF" }, b.elenco)
        cambiaValuta(di: conto, in: "EUR")
        precondition(b.movimenti.map(\.importo) == [-500, -100])
        cambiaValuta(di: conto, in: "CHF")
        // prelievo a mano in franchi: nei contanti entrano euro, la liquidità non cambia; corretto o eliminato segue anche l'altra metà
        let prima = Contabilita.liquidita(in: b.ctx)
        preleva(100, da: conto, il: g(1, 3), in: b.ctx)
        try! b.ctx.save()
        precondition(Contabilita.saldo(b.contanti) == 108 && abs(Contabilita.liquidita(in: b.ctx) - prima) < 0.01, b.elenco)
        precondition(b.arriva(g(1, 4), -100, "BARGELDBEZUG", conto, origine: .estratto).titolo == "Prelievo contanti" && Contabilita.saldo(b.contanti) == 108, "prelievo doppio \(b.elenco)")
        // valuta corretta dopo un prelievo e una cena divisa: contanti e parte degli altri seguono
        let terzo = b.conto("Terzo"), prelevati = Contabilita.saldo(b.contanti)
        preleva(50, da: terzo, il: g(1, 3), in: b.ctx)
        let cena = b.arriva(g(1, 4), -90, "TRATTORIA ROSSI", terzo, origine: .estratto)
        Rimborsi.dividi(cena, quotaAltri: 45)
        cambiaValuta(di: terzo, in: "CHF")
        precondition(Contabilita.saldo(b.contanti) - prelevati == 54 && cena.importo == -97.2 && cena.quotaAltri == 48.6, b.elenco)
        // archiviato: niente ci scrive più sopra. Eliminato: la metà del giroconto sull'altro conto torna una spesa
        let affitto = Ricorrenza(nome: "Affitto", importo: -700, tipo: .spesa, giorno: 1)
        b.ctx.insert(affitto)
        affitto.conto = conto
        conto.ebAccountUid = "u"
        archivia(conto, in: b.ctx)
        precondition(conto.ebAccountUid == nil && !affitto.attiva && conto.archiviato)
        // la carta chiusa, archiviata dopo il suo ultimo estratto: il pagamento di due settimane dopo non è un'altra spesa; quello di una carta senza estratto sì
        let chiusa = b.conto("Diners Club", .carta), senza = b.conto("Nexi", .carta), rimasta = b.conto("Carta Oro", .carta)
        rimasta.ebAccountUid = "oro"
        b.chiudi(chiusa, g(1, 1), g(1, 21), saldo: -83)
        archivia(chiusa, in: b.ctx)
        archivia(senza, in: b.ctx)
        let ultimi = [b.arriva(g(2, 4), -83, "ADDEBITO SDD DINERS CLUB ITALIA", altro), b.arriva(g(2, 4), -84, "ADDEBITO SDD NEXI PAYMENTS SPA", altro)]
        precondition(ultimi.map(\.tipo) == [.giroconto, .spesa] && chiusa.movimenti.map(\.importo) == [83], b.elenco)
        let via = b.arriva(g(2, 1), -60, "BONIFICO A LUCA VERDI", altro)
        let errore = b.conto("Creato per errore"), piano = PianoPAC(nome: "ETF", piattaforma: "Broker", importoMensile: 100, giorno: 5)
        b.arriva(g(2, 2), 60, "BONIFICO DA ANNA NERI", errore)
        b.ctx.insert(piano)
        piano.conto = errore
        preleva(20, da: errore, il: g(2, 3), in: b.ctx)
        Contanti.conta(200, alle: g(2, 5), in: b.ctx)
        precondition(via.tipo == .giroconto)
        elimina(errore, in: b.ctx)
        try! b.ctx.save()
        precondition(Contabilita.saldo(b.contanti) == 200, "contati \(Contabilita.saldo(b.contanti))")
        precondition(via.tipo == .spesa && piano.conto == nil && !piano.attivo && b.movimenti.allSatisfy { $0.conto != nil } && Eliminati.di(errore).isEmpty, b.elenco)
        print("Conti.autoverifica OK")
    }
}

extension Contanti {
    static func autoverifica() {
        func g(_ m: Int, _ d: Int) -> Date { BancoDiProva.giorno(2027, m, d) }
        let scelta = UserDefaults.standard.object(forKey: chiaveAutomatici)
        defer { UserDefaults.standard.set(scelta, forKey: chiaveAutomatici) }
        UserDefaults.standard.removeObject(forKey: chiaveAutomatici)

        let b = BancoDiProva(), corrente = b.conto("Corrente")
        func preleva(_ quando: Date, _ v: Double) { b.arriva(quando, -v, "PRELIEVO BANCOMAT", corrente) }
        func scontrino(_ quando: Date, _ v: Double) { b.scontrino("Bar", quando, v, b.contanti).stato = .confermato }
        /// Le spese supposte per ogni mese, il saldo e il totale speso, dopo aver ricalcolato due volte (la seconda non deve cambiare niente).
        func esito(_ oggi: Date) -> [Double] {
            aggiorna(in: b.ctx, oggi: oggi)
            aggiorna(in: b.ctx, oggi: oggi)
            try! b.ctx.save()
            return b.movimenti.filter { ($0.idEsterno ?? "").hasPrefix(mensile) }.map(\.importo) + [Contabilita.saldo(b.contanti), b.totali.spese]
        }
        func nonTracciati() -> [Double] { b.movimenti.filter { ($0.idEsterno ?? "").hasPrefix(differenza) }.map(\.importo) }

        // a mese concluso ciò che manca è speso; uno scontrino arrivato tardi lo fa scendere; nel mese in corso ancora nulla
        preleva(g(1, 5), 200); scontrino(g(1, 9), 120)
        precondition(esito(g(1, 31)) == [80, 120], b.elenco)
        preleva(g(2, 3), 50)
        precondition(esito(g(2, 10)) == [-80, 50, 200] && !b.movimenti.contains(where: \.daRiconoscere), b.elenco)
        scontrino(g(1, 20), 30)
        precondition(esito(g(2, 10)) == [-50, 50, 200], b.elenco)
        // a febbraio risultano spesi più contanti di quelli prelevati: erano quelli di gennaio
        scontrino(g(2, 8), 70)
        precondition(esito(g(2, 10)) == [-30, 0, 250], b.elenco)
        // contati: ce ne sono 25, quindi a gennaio ne erano stati spesi di meno. Restano anche il mese dopo
        conta(25, alle: g(2, 26), in: b.ctx)
        precondition(esito(g(2, 26)) == [-5, 25, 225] && esito(g(3, 2)) == [-5, 25, 225] && nonTracciati().isEmpty, b.elenco)
        // spesi senza scontrino, poi uno arriva: la differenza si corregge da sola e il saldo resta quello contato
        conta(5, alle: g(3, 10).addingTimeInterval(3_600), in: b.ctx)
        precondition(nonTracciati() == [-20] && esito(g(3, 11)) == [-5, 5, 245], b.elenco)
        scontrino(g(3, 4), 12)
        precondition(esito(g(3, 12)) == [-5, 5, 245] && nonTracciati() == [-8], b.elenco)
        // contati di nuovo, e sono di più: ciò che c'era il 10 marzo è certo, quindi sono soldi arrivati. Un conteggio sbagliato si toglie
        conta(45, alle: g(3, 20), in: b.ctx)
        precondition(nonTracciati() == [-8, 40] && b.totali.entrate == 40 && esito(g(3, 21)) == [-5, 45, 245], b.elenco)
        b.ctx.delete(conteggi(b.contanti)[0])
        precondition(esito(g(3, 21)) == [-5, 5, 245] && b.totali.entrate == 0, b.elenco)
        // eliminata dall'utente non torna; spenta la regola non si suppone più niente
        preleva(g(4, 5), 90)
        precondition(esito(g(5, 1)) == [-5, -90, 5, 335], b.elenco)
        Contabilita.elimina(b.movimenti.first { $0.importo == -90 && $0.conto === b.contanti }!, in: b.ctx)
        Conti.rinomina(b.contanti, "Portafoglio")
        precondition(esito(g(5, 1)) == [-5, 95, 245], b.elenco)
        UserDefaults.standard.set(false, forKey: chiaveAutomatici)
        precondition(esito(g(5, 1)) == [95, 245] && nonTracciati() == [-5, -8], b.elenco)   // la differenza la dice il conteggio
        UserDefaults.standard.removeObject(forKey: chiaveAutomatici)

        // il primo conteggio dice da dove si parte: niente spese negative; i prelievi di prima dell'app sono già spesi
        let nuovo = BancoDiProva(), conto = nuovo.conto("Corrente")
        nuovo.contanti.saldoInizialeData = g(1, 1).addingTimeInterval(-1)
        nuovo.arriva(BancoDiProva.giorno(2026, 11, 3), -150, "PRELIEVO BANCOMAT", conto)
        conta(80, alle: g(1, 4), in: nuovo.ctx)
        precondition(Contabilita.saldo(nuovo.contanti) == 80 && nuovo.totali.spese == 0 && nuovo.totali.entrate == 0 && nuovo.movimenti.count == 2, nuovo.elenco)
        // la banca dà due giorni dopo un prelievo fatto prima di contare: era già tra quelli contati
        nuovo.arriva(g(1, 3), -50, "PRELIEVO BANCOMAT", conto)
        aggiorna(in: nuovo.ctx, oggi: g(1, 6))
        precondition(Contabilita.saldo(nuovo.contanti) == 80 && nuovo.contanti.saldoIniziale == 30 && nuovo.totali.spese == 0, nuovo.elenco)
        // mai contati, e spesi più di quelli prelevati: li aveva prima di cominciare, non si va sotto zero
        let senza = BancoDiProva()
        senza.scontrino("Bar", g(1, 3), 50, senza.contanti).stato = .confermato
        aggiorna(in: senza.ctx, oggi: g(1, 6))
        precondition(Contabilita.saldo(senza.contanti) == 0 && senza.totali.spese == 50, senza.elenco)
        senza.arriva(g(1, 2), -100, "PRELIEVO BANCOMAT", senza.conto("Corrente"))
        aggiorna(in: senza.ctx, oggi: g(1, 7))
        precondition(Contabilita.saldo(senza.contanti) == 50 && senza.contanti.saldoIniziale == 0, senza.elenco)
        print("Contanti.autoverifica OK")
    }
}
#endif
