import Foundation
import SwiftData

/// Calcoli condivisi da Anno, Mese, Consigli: totali, categorie, saldi, patrimonio.
enum Contabilita {

    struct Totali {
        var entrate = 0.0
        var spese = 0.0
        var investito = 0.0
        var risparmio: Double { entrate - spese }
        var tassoRisparmio: Double { entrate > 0 ? risparmio / entrate : 0 }
        /// Il tasso ha senso da mostrare: c'è un'entrata e le spese non superano il doppio
        /// (a metà mese, prima dello stipendio, verrebbe "-7726% delle entrate").
        var tassoSignificativo: Bool { entrate > 0 && tassoRisparmio >= -1 }
    }

    /// Una fetta di spesa: un movimento intero, o la riga di uno scontrino. Ogni ripartizione (categoria, sottocategoria,
    /// esercente) si ottiene raggruppando queste, così i totali coincidono in tutte le schermate.
    nonisolated struct Quota {
        let movimento: Movimento
        let riga: RigaScontrino?
        let categoria: Categoria?
        /// "" = nessun dettaglio.
        let sottocategoria: String
        let importo: Double
        /// Negozio o controparte.
        var esercente: String { movimento.titolo }
    }

    struct VoceCategoria: Identifiable {
        let categoria: Categoria?
        var importo: Double
        var id: String { categoria?.nome ?? String(localized: "Senza categoria") }
        var nome: String { categoria?.nome ?? String(localized: "Senza categoria") }
        var coloreHex: String { categoria?.coloreHex ?? "#9CA3AF" }
    }

    /// Movimenti con data in [da, a), dal più recente.
    static func movimenti(da: Date, a: Date, in context: ModelContext) -> [Movimento] {
        let descr = FetchDescriptor<Movimento>(
            predicate: #Predicate { $0.data >= da && $0.data < a },
            sortBy: [SortDescriptor(\.data, order: .reverse)]
        )
        return (try? context.fetch(descr)) ?? []
    }

    static func movimenti(mese: Date, in context: ModelContext) -> [Movimento] {
        movimenti(da: mese.inizioMese, a: mese.inizioMeseSuccessivo, in: context)
    }

    static func movimenti(anno: Int, in context: ModelContext) -> [Movimento] {
        movimenti(da: inizioAnno(anno), a: inizioAnno(anno + 1), in: context)
    }

    /// Entrate, spese e investito. I giroconti non contano. Una spesa con importo positivo (rimborso) riduce le spese;
    /// di una spesa divisa conta solo la parte propria (`Movimento.impatto`).
    static func totali(_ movimenti: [Movimento]) -> Totali {
        var t = Totali()
        for m in movimenti {
            switch m.tipo {
            case .spesa: t.spese -= m.impatto
            case .entrata: t.entrate += m.importo
            case .investimento: t.investito -= m.importo
            case .giroconto: break
            }
        }
        return t
    }

    /// Spese divise in quote: gli scontrini con righe si ripartiscono riga per riga, così una spesa al supermercato può
    /// finire in più categorie.
    nonisolated static func quote(_ movimenti: [Movimento]) -> [Quota] {
        var quote: [Quota] = []
        quote.reserveCapacity(movimenti.count)
        for m in movimenti where m.tipo == .spesa {
            let totale = -m.impatto
            if let s = m.scontrino, !s.righe.isEmpty {
                let somma = s.righe.reduce(0) { $0 + $1.totale }
                if somma != 0 {
                    for r in s.righe {
                        let stessa = r.categoria == nil || r.categoria?.persistentModelID == m.categoria?.persistentModelID
                        quote.append(Quota(movimento: m, riga: r, categoria: r.categoria ?? m.categoria,
                                           sottocategoria: !r.sottocategoria.isEmpty ? r.sottocategoria : (stessa ? m.sottocategoria : ""),
                                           importo: totale * r.totale / somma))
                    }
                    continue
                }
            }
            quote.append(Quota(movimento: m, riga: nil, categoria: m.categoria, sottocategoria: m.sottocategoria, importo: totale))
        }
        return quote
    }

    /// Spese per categoria, dalla più alta.
    static func spesePerCategoria(_ movimenti: [Movimento]) -> [VoceCategoria] {
        var accumulo: [String: VoceCategoria] = [:]
        for q in quote(movimenti) {
            let chiave = q.categoria?.nome ?? String(localized: "Senza categoria")
            accumulo[chiave, default: VoceCategoria(categoria: q.categoria, importo: 0)].importo += q.importo
        }
        return accumulo.values.filter { abs($0.importo) >= 0.005 }.sorted { $0.importo > $1.importo }
    }

    /// Da quando a quando l'app conosce i movimenti di un conto. Una carta da estratto resta indietro fino al prossimo
    /// estratto: confrontare i periodi senza saperlo farebbe sembrare un risparmio ciò che manca.
    struct Copertura {
        let dal: Date
        /// Fine compresa. I conti collegati arrivano all'ultima sincronizzazione riuscita, quelli da estratto all'ultima riga
        /// importata, i contanti e quelli tenuti a mano a oggi.
        let al: Date
        func copre(da: Date, a: Date) -> Bool { dal <= da && al >= a }
    }

    /// Copertura di ogni conto attivo che ha movimenti. I dati "di oggi" valgono se la banca ha risposto negli ultimi 3 giorni.
    static func coperture(in context: ModelContext, oggi: Date = Date()) -> [PersistentIdentifier: Copertura] {
        let conti = (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { !$0.archiviato }))) ?? []
        let connessioni = (try? context.fetch(FetchDescriptor<ConnessioneBanca>())) ?? []
        let estratto = Origine.estratto.rawValue, giroconto = TipoMovimento.giroconto.rawValue
        var risultato: [PersistentIdentifier: Copertura] = [:]
        for c in conti {
            // solo il primo e l'ultimo movimento: caricarli tutti, con qualche anno di storico, bloccherebbe lo schermo mezzo secondo
            let id = c.persistentModelID
            func estremo(_ ordine: SortOrder, _ quali: Predicate<Movimento>) -> Date? {
                var d = FetchDescriptor<Movimento>(predicate: quali, sortBy: [SortDescriptor(\.data, order: ordine)])
                d.fetchLimit = 1
                return (try? context.fetch(d))?.first?.data
            }
            // contano i movimenti arrivati da banca o estratto: uno scontrino fotografato, o il saldo della carta visto dal conto,
            // non vogliono dire che di quei giorni si sa tutto
            let arrivati = #Predicate<Movimento> { $0.conto?.persistentModelID == id && $0.tipoRaw != giroconto && ($0.idEsterno != nil || $0.origineRaw == estratto) }
            guard let primo = estremo(.forward, arrivati), let ultimo = estremo(.reverse, arrivati) else {
                // tenuto a mano: vale ciò che c'è scritto
                if let primo = estremo(.forward, #Predicate { $0.conto?.persistentModelID == id }) { risultato[id] = Copertura(dal: primo.giorno <= 3 ? primo.inizioMese : calendario.startOfDay(for: primo), al: oggi) }
                continue
            }
            let inizio = min(primo, c.importazioni.map(\.dal).min() ?? primo)
            let dal = inizio.giorno <= 3 ? inizio.inizioMese : calendario.startOfDay(for: inizio)
            let al: Date
            if let uid = c.ebAccountUid, let sync = c.ultimaSync ?? connessioni.first(where: { $0.accountUids.contains(uid) })?.ultimaSync {
                al = oggi.timeIntervalSince(sync) < 3 * 86_400 ? oggi : sync
            } else if c.tipo == .contanti { al = oggi } else if let fine = (c.importazioni.map(\.al) + [c.ultimaSync].compactMap { $0 }).max() {
                al = fine   // un estratto copre tutto il suo periodo, anche i giorni senza acquisti; la banca, finché era collegata, fino all'ultima lettura
            } else {
                // periodo sconosciuto: di rado l'ultimo acquisto cade l'ultimo giorno del mese, ma quel mese nell'estratto c'è tutto
                let fineMese = ultimo.inizioMeseSuccessivo.aggiungendo(giorni: -1)
                al = fineMese < oggi && Abbinamento.giorni(da: ultimo, a: fineMese) <= 10 ? fineMese : ultimo
            }
            risultato[id] = Copertura(dal: dal, al: al)
        }
        return risultato
    }

    /// Saldo nella valuta del conto: quello letto dalla banca se c'è, altrimenti saldo iniziale + movimenti.
    static func saldoInValuta(_ conto: Conto) -> Double {
        if let b = conto.saldoBanca { return b }
        return conto.saldoIniziale + movimenti(di: conto, dopo: conto.saldoInizialeData ?? .distantPast).reduce(0) { $0 + importo($1, in: conto.valuta) }
    }

    /// Per il saldo bastano quelli venuti dopo l'ultimo punto di partenza (di una carta, l'ultimo estratto): `conto.movimenti` li carica tutti, e
    /// con anni di uso ogni pagina aspetterebbe un quinto di secondo. Finché c'è qualcosa da salvare vale l'elenco del conto, che lo contiene già.
    private static func movimenti(di conto: Conto, dopo giorno: Date) -> [Movimento] {
        let id = conto.persistentModelID
        if let context = conto.modelContext, !context.hasChanges,
           let trovati = try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.conto?.persistentModelID == id && $0.data > giorno })) { return trovati }
        return conto.movimenti.filter { $0.data > giorno }
    }

    /// Importo di un movimento nella valuta del suo conto: quello originale se è in quella valuta, altrimenti il controvalore.
    static func importo(_ m: Movimento, in valuta: String) -> Double {
        if let o = m.importoOriginale, m.valutaOriginale == valuta { return o }
        return valuta == "EUR" ? m.importo : (m.importo / Portafoglio.cambio(valuta)).centesimi
    }

    /// Saldo in euro (i conti in valuta estera al cambio di oggi).
    static func saldo(_ conto: Conto) -> Double { saldoInValuta(conto) * Portafoglio.cambio(conto.valuta) }

    #if DEBUG   // la prova di `liquidita(aFine:)`: lo stesso numero, conto per conto
    /// Saldo alla fine di un giorno passato, nella valuta del conto: quello di oggi meno i movimenti venuti dopo.
    static func saldoInValuta(_ conto: Conto, al giorno: Date) -> Double {
        let fine = calendario.startOfDay(for: giorno).aggiungendo(giorni: 1)
        return conto.movimenti.filter { $0.data >= fine && nelSaldo($0, di: conto) }.reduce(saldoInValuta(conto)) { $0 - Abbinamento.nelConto($1) }
    }

    /// Come `saldoInValuta(_:al:)`, in euro al cambio di quel mese.
    static func saldo(_ conto: Conto, al giorno: Date) -> Double { saldoInValuta(conto, al: giorno) * Prezzi.cambio(conto.valuta, aFine: giorno) }
    #endif

    /// Il saldo letto dalla banca non comprende ancora ciò che la banca non ha contabilizzato (uno scontrino di ieri).
    private static func nelSaldo(_ m: Movimento, di conto: Conto) -> Bool { !(conto.saldoBanca != nil && m.idEsterno == nil && m.daConfermare) }

    /// Importo nella valuta di un conto → euro, all'ultimo cambio noto (poi `applicaCambiStorici` usa quello del giorno).
    static func inEuro(_ importo: Double, valuta: String) -> Double {
        valuta == "EUR" ? importo : (importo * Portafoglio.cambio(valuta)).centesimi
    }

    /// Imposta l'importo di un movimento dato nella valuta del suo conto: `importo` in euro, l'originale a parte.
    static func imposta(_ m: Movimento, importoInValuta v: Double, valuta: String) {
        m.importo = inEuro(v, valuta: valuta)
        m.importoOriginale = valuta == "EUR" ? nil : v
        m.valutaOriginale = valuta == "EUR" ? nil : valuta
        m.cambioStorico = false
    }

    /// Come `imposta`, per un movimento che c'era già: la parte degli altri, i rimborsi e le operazioni di investimento seguono la nuova cifra.
    static func correggi(_ m: Movimento, importoInValuta v: Double, valuta: String) {
        let stato = m.stato
        m.conferma(nuovoImporto: inEuro(v, valuta: valuta))
        imposta(m, importoInValuta: v, valuta: valuta)
        m.stato = stato   // uno scontrino pagato con carta aspetta ancora la banca
    }

    /// Ricalcola in euro i movimenti in valuta estera col cambio BCE del loro giorno (serve internet; chi resta
    /// senza cambio riprova alla prossima apertura). Ricalcola anche il costo dei cambi tra conti propri.
    static func applicaCambiStorici(in context: ModelContext) async {
        let daFare = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.valutaOriginale != nil && !$0.cambioStorico }))) ?? [])
        for (valuta, movimenti) in Dictionary(grouping: daFare, by: { $0.valutaOriginale ?? "" }) {
            let date = movimenti.map(\.data)
            let cambi = await Prezzi.cambi(valuta, da: date.min()!, a: date.max()!)   // tutto l'intervallo con una richiesta
            for m in movimenti where m.esiste {
                guard let originale = m.importoOriginale, let cambio = CalcoliInvestimenti.chiusura(cambi, al: m.data) else { continue }
                let vecchio = m.importo
                m.importo = (originale * cambio).centesimi
                Rimborsi.importoCambiato(m, da: vecchio)
                m.cambioStorico = CalcoliInvestimenti.definitiva(cambi, al: m.data)
                // coi cambi di anni fa l'importo provvisorio era lontano: solo adesso si vede se è metà di un cambio tra conti propri
                if m.tipo == .giroconto || Abbinamento.generico(m) { Abbinamento.segnaGiroconto(m, in: context) }
            }
        }
        if !daFare.isEmpty { try? context.save() }
    }

    /// Somma dei saldi dei conti attivi (le carte di credito pesano in negativo).
    static func liquidita(in context: ModelContext) -> Double {
        let conti = (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { !$0.archiviato }))) ?? []
        return conti.reduce(0) { $0 + saldo($1) }
    }

    /// Liquidità alla fine di ogni mese, al cambio di allora: quella di oggi meno i movimenti venuti dopo, anche quelli dei conti poi
    /// archiviati (i loro soldi sono passati su altri conti). Non si legge dalla fotografia, che non conosce i conti aggiunti dopo:
    /// sembrerebbero un guadagno.
    static func liquidita(aFine mesi: [Date], in context: ModelContext, oggi: Date = Date()) -> [Double] {
        let fini = mesi.map { $0 >= oggi.inizioMese ? .distantFuture : $0.inizioMeseSuccessivo }   // il mese in corso vale quanto oggi
        guard let primo = fini.min() else { return [] }
        let conti = (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { !$0.archiviato }))) ?? []
        // valuta → quanto ce n'era alla fine di ogni mese
        var saldi = Dictionary(grouping: conti, by: \.valuta).mapValues { suoi in Array(repeating: suoi.reduce(0) { $0 + saldoInValuta($1) }, count: fini.count) }
        for m in movimenti(da: primo, a: .distantFuture, in: context) {
            guard let conto = m.conto, nelSaldo(m, di: conto) else { continue }
            let data = m.data, importo = Abbinamento.nelConto(m)
            for i in fini.indices where data >= fini[i] { saldi[conto.valuta, default: Array(repeating: 0, count: fini.count)][i] -= importo }
        }
        return mesi.indices.map { i in saldi.reduce(0) { $0 + $1.value[i] * Prezzi.cambio($1.key, aFine: mesi[i], oggi: oggi) } }
    }

    /// Valore degli strumenti attivi, più ciò che è uscito verso un investimento e non è ancora su nessuno strumento.
    static func investimenti(in context: ModelContext) -> Double {
        let strumenti = (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { !$0.archiviato }))) ?? []
        return strumenti.reduce(0) { $0 + Portafoglio.valoreEUR($1) } + PAC.daAssegnare(in: context).reduce(0) { $0 + $1.importo() }
    }

    /// Aggiorna (o crea) la fotografia del patrimonio del mese corrente. Senza conti né strumenti non c'è niente da fotografare:
    /// uno zero salvato oggi farebbe sembrare un guadagno tutto ciò che si aggiunge domani.
    static func aggiornaSnapshot(in context: ModelContext, oggi: Date = Date()) {
        let mese = oggi.inizioMese
        let esistente = try? context.fetch(FetchDescriptor<SnapshotPatrimonio>(predicate: #Predicate { $0.mese == mese })).first
        let liq = liquidita(in: context), inv = investimenti(in: context)
        guard liq != 0 || inv != 0 else {
            if let esistente { context.delete(esistente) }
            return
        }
        if let e = esistente, abs(e.liquidita - liq) < 0.005, abs(e.investimenti - inv) < 0.005 {
            // uguale: non si riscrive (vedi `aggiorna(_:a:)`). Tranne se è nato uno strumento: `Portafoglio.andamento` capisce dalla data se qui
            // era già contato
            let scattata = e.aggiornatoIl
            if ((try? context.fetchCount(FetchDescriptor<Strumento>(predicate: #Predicate { $0.creatoIl > scattata }))) ?? 1) == 0 { return }
        }
        let s = esistente ?? SnapshotPatrimonio(mese: mese, liquidita: liq, investimenti: inv)
        if esistente == nil { context.insert(s) }
        s.liquidita = liq
        s.investimenti = inv
        s.aggiornatoIl = oggi
    }

    /// Elimina un movimento senza lasciare conti sbagliati: la banca non lo ricrea, i rimborsi collegati tornano entrate, l'altra metà di
    /// uno spostamento sparisce (contanti di un prelievo, pagamento sulla carta) o torna a essere ciò che era.
    /// `ricorda`: false se non l'ha eliminato l'utente (un'importazione annullata si può rifare).
    static func elimina(_ m: Movimento, ricorda: Bool = true, in context: ModelContext) {
        if ricorda { Sincronizzazione.ricordaEliminato(m) }
        for r in Array(m.rimborsi) { Rimborsi.scollega(r) }
        Abbinamento.sciogli(m, in: context)
        if let spesa = m.rimborsoDi { m.rimborsoDi = nil; Rimborsi.ricalcola(spesa, senza: m) }
        context.delete(m)
    }
}

extension Movimento {
    /// Conferma il movimento. Se l'importo cambia e ci sono operazioni collegate (PAC),
    /// le riproporziona al nuovo importo.
    func conferma(nuovoImporto: Double? = nil) {
        if let nuovo = nuovoImporto, nuovo != importo, importo != 0 {
            let rapporto = nuovo / importo
            for op in operazioni {
                op.quote *= rapporto
                op.importo *= rapporto
            }
            let vecchio = importo
            importo = nuovo
            Rimborsi.importoCambiato(self, da: vecchio)
        }
        stato = .confermato
    }
}
