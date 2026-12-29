import Foundation
import SwiftData

/// Come finirà il mese: ciò che è già successo, i pagamenti fissi in arrivo e la spesa di tutti i giorni stimata sui mesi passati.
enum Previsione {

    /// Quanto ci sarà la sera di un giorno sui conti da cui si paga.
    struct Saldo: Identifiable {
        let data: Date
        let importo: Double
        /// Quanto può ballare, in più o in meno.
        let margine: Double
        var id: Date { data }
    }

    typealias Addebito = (carta: Conto, data: Date, importo: Double)

    struct Esito {
        let mese: Date
        let giorno: Int
        let giorniMese: Int
        // già successo
        let entrate: Double
        let speso: Double
        /// Versato negli investimenti. Una vendita di titoli non lo porta sotto zero: non è denaro in più da spendere.
        let investito: Double
        // in arrivo entro fine mese
        let attesi: [Ricorrenti.Atteso]
        let entrateAttese: Double
        let fisseAttese: Double
        let investimentiAttesi: Double
        /// Spesa di tutti i giorni da domani a fine mese: mediana degli stessi giorni nei mesi passati (o il ritmo di questo mese).
        let variabile: Double
        /// Quanto può ballare la stima, in più o in meno: due mesi su tre finiscono qui dentro.
        let margine: Double
        /// Conti di cui mancano gli ultimi giorni (la carta il cui estratto non è ancora uscito) e quanto si stima già speso lì questo mese.
        let nonVisti: [(conto: Conto, al: Date, stima: Double)]
        /// Mesi conclusi usati per la stima (0 = solo il ritmo di questo mese).
        let mesiUsati: Int
        /// Da mettere da parte questo mese per gli obiettivi di risparmio.
        let perObiettivi: Double
        /// Spesa accumulata: giorni già passati, poi la previsione fino a fine mese (indice 0 = giorno 1).
        let curva: [Double]
        /// Curva di un mese tipico (mediana), vuota se non c'è storico.
        let curvaTipica: [Double]
        /// Ogni sera da oggi (indice 0) a fine mese, o alla prossima entrata se viene dopo. Vuoto se di un conto non si conosce il saldo.
        let saldi: [Saldo]
        let senzaSaldo: Conto?
        /// Tutti i pagamenti fissi di quel periodo, anche oltre la fine del mese, e i piani di accumulo che non ne fanno parte.
        let inArrivo: [Ricorrenti.Atteso]
        let piani: [(piano: PianoPAC, data: Date)]
        /// Quando le carte di credito escono dal conto, e per quanto. Sono spese già contate il giorno dell'acquisto.
        let addebiti: [Addebito]
        /// Il giorno con meno soldi prima della prossima entrata.
        let minimo: Saldo?

        var stimaNonVista: Double { nonVisti.reduce(0) { $0 + $1.stima } }
        var spesePreviste: Double { speso + stimaNonVista + fisseAttese + variabile }
        var entratePreviste: Double { entrate + entrateAttese }
        /// La sera dell'ultimo giorno del mese, sui conti da cui si paga.
        var saldoPrevisto: Saldo? { saldi.isEmpty ? nil : saldi[giorniMese - giorno] }
        /// La prima sera sotto zero, se succede prima della prossima entrata.
        var primoSottoZero: Saldo? { (minimo?.importo ?? 0) < 0 ? saldi.first { $0.importo < 0 } : nil }
        /// "Puoi ancora spendere": entrate del mese meno ciò che è già uscito, le spese fisse, gli investimenti e gli obiettivi.
        /// nil se questo mese non c'è nessuna entrata, né arrivata né attesa: non si può dire.
        var spendibile: Double? {
            entratePreviste > 0 ? entratePreviste - speso - stimaNonVista - fisseAttese - investito - investimentiAttesi - perObiettivi : nil
        }
        /// Spendibile al giorno, oggi compreso.
        var alGiorno: Double? { spendibile.map { $0 / Double(max(giorniMese - giorno + 1, 1)) } }
    }

    static func calcola(in context: ModelContext, oggi: Date = Date()) -> Esito {
        let adesso = calendario.startOfDay(for: oggi), mese = oggi.inizioMese, fine = oggi.inizioMeseSuccessivo
        let giorno = oggi.giorno, giorniMese = CalcoliDashboard.giorniNelMese(mese)
        let movimenti = Contabilita.movimenti(da: mese, a: adesso.aggiungendo(giorni: 1), in: context)
        let totali = Contabilita.totali(movimenti)
        let conti = (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { !$0.archiviato }))) ?? []

        // oltre la fine del mese: serve al saldo, che va almeno fino alla prossima entrata
        let futuri = Ricorrenti.attesi(fino: adesso.aggiungendo(giorni: 46), in: context, oggi: oggi)
        let attesi = futuri.filter { $0.data < fine }
        func somma(_ tipo: TipoMovimento) -> Double { abs(attesi.filter { $0.ricorrenza.tipo == tipo }.reduce(0) { $0 + $1.importo }) }
        // i piani di accumulo che devono ancora partire questo mese, se non sono già tra i pagamenti fissi riconosciuti
        let piani = ((try? context.fetch(FetchDescriptor<PianoPAC>(predicate: #Predicate { $0.attivo }))) ?? []).filter { p in
            (p.ultimaGenerazione ?? .distantPast) < mese && p.giorno >= giorno
                && !futuri.contains { $0.ricorrenza.tipo == .investimento && abs(abs($0.importo) - p.importoMensile) <= p.importoMensile * 0.05 }
        }

        let passati = mesiConclusi(in: context, oggi: oggi)
        let stima = stima(movimenti, passati: passati, conti: conti, coperture: Contabilita.coperture(in: context, oggi: oggi), oggi: oggi)

        // curva: i giorni passati, poi un po' di spesa ogni giorno e i pagamenti fissi nel loro. Ciò che è già speso ma non si vede
        // ancora, o è in ritardo, dal primo giorno previsto. L'ultimo del mese non c'è un domani: resta ciò che è speso, come nel totale
        var curva = CalcoliDashboard.spesaCumulata(movimenti, mese: mese, giorni: giorno), previste = Array(repeating: 0.0, count: giorniMese + 1)
        previste[min(giorno + 1, giorniMese)] += stima.nonVisti.reduce(0) { $0 + $1.stima }
        for a in attesi where a.ricorrenza.tipo == .spesa { previste[min(max(a.data.giorno, giorno + 1), giorniMese)] -= a.importo }
        for g in giorno..<giorniMese { curva.append(curva[g - 1] + stima.resto / Double(giorniMese - giorno) + previste[g + 1]) }
        let cumulate = passati.filter { !$0.lista.isEmpty }.map { CalcoliDashboard.spesaCumulata($0.lista, mese: $0.mese, giorni: 31) }

        // anche le bollette attese ballano, di circa un quinto
        let bollette = attesi.filter { $0.ricorrenza.importoVariabile && $0.ricorrenza.tipo == .spesa }.reduce(0) { $0 + pow($1.importo * 0.2, 2) }

        // quella che riempie il conto: pochi euro di interessi non contano
        let entrata = futuri.filter { $0.ricorrenza.tipo == .entrata && $0.importo >= 100 }.max { $0.importo < $1.importo }?.data
        let banche = conti.filter { $0.tipo == .corrente || ($0.tipo == .remunerato && stima.usati.contains($0.persistentModelID)) }
        let senzaSaldo = banche.first { $0.saldoBanca == nil && $0.saldoIniziale == 0 }
        var saldi: [Saldo] = [], addebiti: [Addebito] = []
        // senza un saldo di partenza il numero sarebbe inventato
        if senzaSaldo == nil, !banche.isEmpty {
            let orizzonte = max(fine.aggiungendo(giorni: -1), entrata ?? adesso.aggiungendo(giorni: 30))
            (saldi, addebiti) = giornoPerGiorno(da: adesso, fino: orizzonte, banche: banche, conti: conti, attesi: futuri, piani: piani, movimenti: movimenti, stima: stima, in: context)
        }
        let minimo = saldi.filter { $0.data < entrata ?? .distantFuture }.min { $0.importo < $1.importo }
        let tipica = cumulate.count < 2 ? [] : (0..<giorniMese).map { g in mediana(cumulate.map { $0[g] }) }

        return Esito(mese: mese, giorno: giorno, giorniMese: giorniMese, entrate: totali.entrate, speso: totali.spese, investito: max(0, totali.investito),
                     attesi: attesi, entrateAttese: somma(.entrata), fisseAttese: somma(.spesa),
                     investimentiAttesi: somma(.investimento) + piani.reduce(0) { $0 + $1.importoMensile },
                     variabile: stima.resto, margine: sqrt(pow(stima.margine, 2) + bollette), nonVisti: stima.nonVisti, mesiUsati: stima.mesi,
                     perObiettivi: Obiettivi.quotaMensile(in: context, oggi: oggi), curva: curva, curvaTipica: tipica, saldi: saldi, senzaSaldo: senzaSaldo,
                     inArrivo: saldi.isEmpty ? attesi : futuri.filter { $0.data <= saldi.last!.data },
                     piani: piani.map { ($0, Ricorrenti.data($0.giorno, delMese: mese)) }, addebiti: addebiti, minimo: minimo)
    }

    static func avvisi(_ p: Esito) -> [Avviso] {
        guard let minimo = p.minimo, let primo = p.primoSottoZero else { return [] }
        return [Avviso(id: "sottozero-" + ISTAT.chiaveMese(primo.data), gravita: .problema, icona: "exclamationmark.triangle",
                       testo: String(localized: "Sotto zero da \(primo.data.giornoEsteso): prima della prossima entrata mancano circa \((-minimo.importo).euroTondo)."), destinazione: .previsione)]
    }

    /// Spese degli ultimi 6 mesi conclusi in cui l'app aveva già dati (il primo mese, di solito incompleto, non conta).
    static func mesiConclusi(in context: ModelContext, oggi: Date = Date(), quanti: Int = 6) -> [(mese: Date, lista: [Movimento])] {
        var primo = FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])
        primo.fetchLimit = 1
        guard let inizio = (try? context.fetch(primo))?.first?.data else { return [] }
        let completo = inizio.giorno <= 3 ? inizio.inizioMese : inizio.inizioMeseSuccessivo
        return (1...quanti).map { oggi.inizioMese.aggiungendo(mesi: -$0) }.filter { $0 >= completo }.map { m in
            (m, Contabilita.movimenti(mese: m, in: context).filter { $0.tipo == .spesa })
        }
    }

    // MARK: Spesa di tutti i giorni

    private struct Stima {
        /// Da domani a fine mese; `restoConti` è la parte che non passa da una carta di credito.
        var resto = 0.0, restoConti = 0.0
        /// Un mese intero, senza le carte.
        var meseConti = 0.0
        /// Per ogni carta, ciò che si spenderà ancora questo mese o è già speso e non si vede; e lo stesso per i mesi prima.
        var carte: [PersistentIdentifier: Double] = [:], carteArretrate: [PersistentIdentifier: Double] = [:]
        /// Per ogni carta, le spese del mese scorso: sono quelle del prossimo addebito.
        var carteMeseScorso: [PersistentIdentifier: Double] = [:]
        var margine = 0.0, mesi = 0
        var nonVisti: [(conto: Conto, al: Date, stima: Double)] = []
        /// Conti da cui si spende davvero (non un conto deposito, che al massimo paga il bollo).
        var usati: Set<PersistentIdentifier> = []
    }

    /// Una spesa ridotta a ciò che serve per le stime.
    private struct Voce {
        let conto: PersistentIdentifier?
        let mese: Int
        let giorno: Int
        let importo: Double
        /// Pagamento fisso (è già tra gli attesi), o spesa eccezionale: da sola vale più di un terzo del mese, non si prevede che torni.
        let esclusa: Bool
    }

    private static func voci(_ spese: [Movimento], mese: Int) -> [Voce] {
        let spese = spese.filter { !Pagamenti.giàContata($0) }   // un conguaglio, non una spesa che torna
        let soglia = max(150, spese.reduce(0) { $1.ricorrenza == nil ? $0 - $1.impatto : $0 } / 3)
        return spese.map { Voce(conto: $0.conto?.persistentModelID, mese: mese, giorno: $0.data.giorno, importo: -$0.impatto, esclusa: $0.ricorrenza != nil || -$0.impatto > soglia) }
    }

    /// Conti con gli stessi dati a disposizione: si stimano insieme, perché la mediana di una somma sbaglia meno della somma delle mediane.
    private struct Gruppo: Hashable {
        /// Ultimo giorno di questo mese di cui ci sono i dati.
        let finoA: Int
        /// Quali dei mesi passati sono coperti.
        let utili: [Int]
        let carta: Bool
        /// Solo per i conti rimasti indietro, che si stimano uno per uno.
        let fermo: PersistentIdentifier?
    }

    /// Quanto si spende di solito negli stessi giorni, conto per conto: la mediana dei mesi passati in cui c'erano i suoi dati.
    private static func stima(_ movimenti: [Movimento], passati: [(mese: Date, lista: [Movimento])], conti: [Conto], coperture: [PersistentIdentifier: Contabilita.Copertura], oggi: Date) -> Stima {
        let adesso = calendario.startOfDay(for: oggi), mese = oggi.inizioMese, giorno = oggi.giorno, giorniMese = CalcoliDashboard.giorniNelMese(mese)
        let lunghezze = passati.map { CalcoliDashboard.giorniNelMese($0.mese) }
        let storico = passati.enumerated().flatMap { voci($0.element.lista, mese: $0.offset) }
        let correnti = voci(movimenti.filter { $0.tipo == .spesa }, mese: 0)
        let carte = Set(conti.filter { $0.tipo == .carta }.map(\.persistentModelID))
        var s = Stima()

        func gruppo(_ id: PersistentIdentifier?) -> Gruppo {
            let copertura = id.flatMap { coperture[$0] }
            let quante = passati.indices.map { i in storico.reduce(0) { $1.conto == id && $1.mese == i ? $0 + 1 : $0 } }
            if let id, quante.reduce(0, +) + correnti.filter({ $0.conto == id }).count >= 3 { s.usati.insert(id) }
            let abituali = mediana(quante.map(Double.init))
            let utili = passati.indices.filter { i in
                // un mese vuoto su un conto usato di continuo è un buco nei dati, non un mese senza spese
                (copertura?.copre(da: passati[i].mese, a: passati[i].mese.inizioMeseSuccessivo.aggiungendo(giorni: -6)) ?? true) && !(quante[i] == 0 && abituali >= 4)
            }
            guard let al = copertura?.al, al < adesso else { return Gruppo(finoA: giorno, utili: utili, carta: id.map(carte.contains) ?? false, fermo: nil) }
            return Gruppo(finoA: al < mese ? 0 : al.giorno, utili: utili, carta: carte.contains(id!), fermo: id)
        }
        // anche i conti senza spese, se i loro dati sono fermi: va detto
        let fermi = conti.map(\.persistentModelID).filter { id in coperture[id].map { $0.al < adesso } ?? false }
        let gruppi = Dictionary(grouping: Set(storico.map(\.conto) + correnti.map(\.conto) + fermi.map(Optional.some)), by: gruppo)

        var perMese = Array(repeating: 0.0, count: passati.count), confrontabili = Set(passati.indices), daStorico = 0.0
        for (g, membri) in gruppi {
            /// Dal giorno `a` al giorno `b` di un mese passato, in proporzione se era più corto di questo.
            func speso(_ i: Int, _ a: Int, _ b: Int, tutto: Bool = false) -> Double {
                guard a <= b else { return 0 }
                let da = a <= lunghezze[i] ? a : 1, fino = min(b, lunghezze[i])
                let somma = storico.reduce(0) { $1.mese == i && $1.giorno >= da && $1.giorno <= fino && (tutto || !$1.esclusa) && membri.contains($1.conto) ? $0 + $1.importo : $0 }
                return somma * Double(b - a + 1) / Double(fino - da + 1)
            }
            let visti = correnti.filter { !$0.esclusa && membri.contains($0.conto) }
            /// Senza mesi passati vale il ritmo di questo.
            func abituale(_ a: Int, _ b: Int) -> Double {
                if !g.utili.isEmpty { return max(0, mediana(g.utili.map { speso($0, a, b) })) }
                return max(0, visti.reduce(0) { $1.giorno <= g.finoA ? $0 + $1.importo : $0 } / Double(max(g.finoA, 1)) * Double(max(b - a + 1, 0)))
            }

            let resto = abituale(giorno + 1, giorniMese)
            s.resto += resto
            if !g.utili.isEmpty {
                daStorico += resto
                for i in g.utili { perMese[i] += speso(i, giorno + 1, giorniMese) }
                confrontabili.formIntersection(g.utili)
                s.mesi = max(s.mesi, g.utili.count)
            }
            var mancante = 0.0
            if let id = g.fermo, let conto = conti.first(where: { $0.persistentModelID == id }), let al = coperture[id]?.al {
                // gli scontrini già fotografati fanno parte di ciò che si sarebbe stimato
                mancante = max(0, abituale(g.finoA + 1, giorno) - visti.reduce(0) { $1.giorno > g.finoA ? $0 + $1.importo : $0 }).centesimi
                s.nonVisti.append((conto, al, mancante))
                if g.carta, al < mese {
                    let arretrati = Double(min(Abbinamento.giorni(da: al, a: mese) - 1, 62)) / 30.4
                    s.carteArretrate[id] = arretrati * mediana(g.utili.map { speso($0, 1, lunghezze[$0], tutto: true) })
                }
            }
            if g.carta { for id in membri { s.carte[id!] = (resto + mancante) / Double(membri.count) } } else {
                s.restoConti += resto
                s.meseConti += abituale(1, giorniMese)
            }
        }
        s.nonVisti.sort { $0.al < $1.al }
        for id in carte { s.carteMeseScorso[id] = storico.reduce(0) { $1.conto == id && $1.mese == 0 ? $0 + $1.importo : $0 } }
        // tarato fingendo di essere a metà di centinaia di mesi già finiti: quello vero cade nel margine due volte su tre
        let scarti = confrontabili.map { abs(perMese[$0] - daStorico) }
        s.margine = (s.resto - daStorico) * 0.5
            + (scarti.count < 2 ? daStorico * 0.5 : max((1.15 + 3.5 / Double(scarti.count)) * scarti.reduce(0, +) / Double(scarti.count), daStorico * 0.2))
        return s
    }

    // MARK: Saldo giorno per giorno

    /// Saldo di ogni sera sui conti da cui si paga. Un conto deposito da cui non si spende resta fuori, e i giroconti verso di lui non si
    /// prevedono. I contanti non pagano una bolletta: non fanno saldo, ma ciò che si spende in contanti prima o poi si preleva.
    /// Ciò che si paga con la carta di credito esce dal conto tutto insieme, il giorno del suo addebito.
    // ponytail: è la somma dei conti; uno solo può andare in rosso mentre gli altri sono pieni. Per saperlo servirebbe prevedere i giroconti.
    private static func giornoPerGiorno(da adesso: Date, fino fine: Date, banche: [Conto], conti: [Conto], attesi: [Ricorrenti.Atteso], piani: [PianoPAC], movimenti: [Movimento],
                                        stima: Stima, in context: ModelContext) -> (saldi: [Saldo], addebiti: [Addebito]) {
        let mese = adesso.inizioMese, dopo = adesso.inizioMeseSuccessivo, giorni = Abbinamento.giorni(da: adesso, a: fine)
        var flussi = Array(repeating: 0.0, count: giorni + 1)
        /// Ciò che cade oggi, o è in ritardo, si vede da domani: il saldo di oggi è quello vero.
        func metti(_ data: Date, _ importo: Double) {
            let k = max(Abbinamento.giorni(da: adesso, a: data), 1)
            if k <= giorni { flussi[k] += importo }
        }

        let idBanche = Set((banche + conti.filter { $0.tipo == .contanti }).map(\.persistentModelID))
        var nuoveSulleCarte = stima.carte
        for a in attesi {
            if let c = a.ricorrenza.conto, c.tipo == .carta { if a.data < dopo { nuoveSulleCarte[c.persistentModelID, default: 0] -= a.importo } }
            else if a.ricorrenza.conto.map({ idBanche.contains($0.persistentModelID) }) ?? true { metti(a.data, a.importo) }
        }
        for p in piani { metti(Ricorrenti.data(p.giorno, delMese: mese), -p.importoMensile) }
        for n in stima.nonVisti where n.conto.tipo != .carta { metti(adesso, -n.stima) }

        var addebiti: [Addebito] = []
        for c in conti where c.tipo == .carta {
            let id = c.persistentModelID, giroconto = TipoMovimento.giroconto.rawValue, da = mese.aggiungendo(mesi: -6)
            let pagamenti = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.conto?.persistentModelID == id && $0.tipoRaw == giroconto && $0.importo > 0 && $0.data >= da }))) ?? []).map(\.data)
            let g = pagamenti.isEmpty ? 15 : Ricorrenti.giornoAbituale(pagamenti)
            let speseDelMese = movimenti.filter { $0.tipo == .spesa && $0.conto?.persistentModelID == id && !Pagamenti.giàContata($0) }.reduce(0) { $0 - $1.importo }
            // l'addebito di questo mese porta via le spese del mese scorso, comprese quelle che l'estratto non ha ancora mostrato; le nuove
            // escono con il prossimo. Il saldo della carta non serve: senza un punto di partenza non dice quanto si deve
            let questo = Ricorrenti.data(g, delMese: mese), prossimo = Ricorrenti.data(g, delMese: dopo)
            let daPagare = questo >= adesso && !pagamenti.contains { $0 >= mese } ? (stima.carteMeseScorso[id] ?? 0) + (stima.carteArretrate[id] ?? 0) : 0
            for (data, importo) in [(questo, daPagare), (prossimo, speseDelMese + (nuoveSulleCarte[id] ?? 0))] where importo >= 0.5 && data <= fine {
                addebiti.append((c, data, importo.centesimi))
                metti(data, -importo)
            }
        }

        let restanti = CalcoliDashboard.giorniNelMese(mese) - adesso.giorno
        var saldo = banche.reduce(0) { $0 + Contabilita.saldo($1) }
        let saldi = (0...giorni).map { k in
            if k > 0 { saldo += flussi[k] - (k <= restanti ? stima.restoConti / Double(restanti) : stima.meseConti / 30.4) }
            // il margine cresce fino a quello di fine mese; dopo, la spesa del mese nuovo può ballare di circa un quarto
            let nelMese = stima.margine * Double(min(k, restanti)) / Double(max(restanti, 1)), dopo = stima.meseConti / 30.4 * Double(max(k - restanti, 0)) * 0.25
            return Saldo(data: adesso.aggiungendo(giorni: k), importo: saldo, margine: sqrt(nelMese * nelMese + dopo * dopo))
        }
        return (saldi, addebiti.sorted { $0.data < $1.data })
    }
}

/// Budget proposti dall'app: la spesa abituale di ogni categoria più i pagamenti fissi di questo mese, ricalcolati una volta al mese.
enum Budget {

    struct Proposta {
        /// Spesa di un mese tipico: mediana degli ultimi mesi, pagamenti fissi compresi.
        let abituale: Double
        /// nil se la categoria si usa troppo di rado per un budget.
        let budget: Double?
    }

    /// Una proposta per categoria di spesa. Vuoto finché non ci sono due mesi conclusi.
    static func proposte(in context: ModelContext, oggi: Date = Date()) -> [PersistentIdentifier: Proposta] {
        let mesi = mesiCoperti(in: context, oggi: oggi)
        guard mesi.count >= 2 else { return [:] }
        typealias Somme = [PersistentIdentifier: Double]
        func somme(_ spese: [Movimento]) -> Somme {
            Contabilita.quote(spese).reduce(into: [:]) { s, q in if let id = q.categoria?.persistentModelID { s[id, default: 0] += q.importo } }
        }
        let tutte = mesi.map { somme($0.lista) }, variabili = mesi.map { m in somme(m.lista.filter { $0.ricorrenza == nil }) }
        // la bolletta bimestrale c'è o non c'è: vale quella di questo mese, già pagata o attesa
        var fisse = somme(Contabilita.movimenti(mese: oggi, in: context).filter { $0.tipo == .spesa && $0.ricorrenza != nil })
        for a in Ricorrenti.attesi(fino: oggi.inizioMeseSuccessivo, in: context, oggi: oggi) where a.ricorrenza.tipo == .spesa {
            if let id = a.ricorrenza.categoria?.persistentModelID { fisse[id, default: 0] -= a.importo }
        }
        return Set(tutte.flatMap(\.keys)).union(fisse.keys).reduce(into: [:]) { risultato, id in
            let previsto = max(0, mediana(variabili.map { $0[id] ?? 0 })) + (fisse[id] ?? 0)
            risultato[id] = Proposta(abituale: max(0, mediana(tutte.map { $0[id] ?? 0 })), budget: previsto >= 10 ? tondo(previsto) : nil)
        }
    }

    /// I mesi conclusi di cui si conoscono tutti i conti: senza l'estratto della carta un mese sembrerebbe più leggero.
    private static func mesiCoperti(in context: ModelContext, oggi: Date) -> [(mese: Date, lista: [Movimento])] {
        let mesi = Previsione.mesiConclusi(in: context, oggi: oggi), coperture = Contabilita.coperture(in: context, oggi: oggi)
        let conti = Set(mesi.flatMap(\.lista).compactMap { $0.conto?.tipo == .contanti ? nil : $0.conto?.persistentModelID })
        let coperti = mesi.filter { m in conti.allSatisfy { coperture[$0]?.copre(da: m.mese, a: m.mese.inizioMeseSuccessivo.aggiungendo(giorni: -6)) ?? true } }
        return coperti.count >= 2 ? coperti : mesi
    }

    static func aggiorna(in context: ModelContext, oggi: Date = Date()) {
        let categorie = ((try? context.fetch(FetchDescriptor<Categoria>())) ?? []).filter { $0.tipo == .spesa && $0.budgetAutomatico }
        // nel corso del mese non cambiano, a meno che non arrivino altri dati dei mesi passati (l'estratto di una carta)
        let inizio = oggi.inizioMese, passati = (try? context.fetchCount(FetchDescriptor<Movimento>(predicate: #Predicate { $0.data < inizio }))) ?? 0
        let chiave = "budget.mese", questo = "\(ISTAT.chiaveMese(oggi)) \(passati)"
        guard UserDefaults.standard.string(forKey: chiave) != questo || categorie.allSatisfy({ $0.budgetMensile == nil }) else { return }
        let proposte = proposte(in: context, oggi: oggi)
        guard !proposte.isEmpty else { return }
        for c in categorie { c.budgetMensile = proposte[c.persistentModelID]?.budget }
        UserDefaults.standard.set(questo, forKey: chiave)
        try? context.save()
    }

    /// Arrotonda per eccesso a una cifra facile: 5 € fino a 100, 10 fino a 500, poi 50.
    static func tondo(_ v: Double) -> Double {
        let passo = v < 100 ? 5.0 : (v < 500 ? 10.0 : 50.0)
        return (v / passo).rounded(.up) * passo
    }
}

#if DEBUG
extension Previsione {
    @MainActor static func autoverifica() {
        typealias B = BancoProva
        let g = B.g
        let budgetPrima = UserDefaults.standard.string(forKey: "budget.mese")
        defer { UserDefaults.standard.set(budgetPrima, forKey: "budget.mese") }
        func circa(_ a: Double?, _ b: Double, _ cosa: String, entro: Double = 0.01) { precondition(a.map { abs($0 - b) <= entro } ?? false, "\(cosa): \(a.map { "\($0)" } ?? "nil") invece di \(b)") }
        /// Un conto collegato con 10 € di spesa al giorno in un periodo (tranne in certi mesi).
        func ogniGiorno(dal: Date, al: Date, tranne: [Int] = []) -> (b: BancoProva, conto: Conto) {
            let b = BancoProva(), c = b.conto("Banca", sync: al, saldo: 1000)
            let giorni = (0...Abbinamento.giorni(da: dal, a: al)).map { dal.aggiungendo(giorni: $0) }.filter { !tranne.contains($0.mese) }
            for (k, date) in Dictionary(grouping: giorni, by: { $0.giorno % 9 }) { b.paga("Bottega \(k)", -10, date, "Spesa alimentare", conto: c) }
            return (b, c)
        }
        func calcola(_ b: BancoProva, _ oggi: Date) -> Esito { b.aggiorna(oggi); return Previsione.calcola(in: b.ctx, oggi: oggi) }

        // — un mese intero: stipendio il 5, affitto il 20, spesa ogni giorno, un frigorifero a febbraio —
        let (b, banca) = ogniGiorno(dal: g(2027, 1, 1), al: g(2027, 7, 10))
        b.paga("Acme", 2000, B.ogniMese(dal: g(2027, 1, 5), 7), "Stipendio", conto: banca)
        b.paga("Affitto Casa", -600, B.ogniMese(dal: g(2027, 1, 20), 6), "Casa e bollette", "Affitto", conto: banca)
        b.paga("Frigorifero", -900, [g(2027, 2, 25)], "Casa e pulizia", conto: banca)
        let p = calcola(b, g(2027, 7, 10))
        precondition(p.speso == 100 && p.entrate == 2000 && p.entrateAttese == 0 && p.fisseAttese == 600 && p.mesiUsati == 6, "\(p.speso) \(p.entrateAttese) \(p.fisseAttese) \(p.mesiUsati)")
        circa(p.variabile, 210, "21 giorni da 10 €, e la spesa eccezionale non torna")
        circa(p.spendibile, 1300, "spendibile")
        circa(p.curva.last, p.spesePreviste, "la curva finisce alla spesa prevista")
        precondition(p.curva.count == 31 && p.curva[18] < p.curva[19] - 500 && p.curvaTipica.count == 31, "l'affitto sta nel suo giorno")
        // saldo: 1000 − 600 di affitto − 10 al giorno; l'affitto di luglio e agosto cadono prima dello stipendio del 5 agosto
        circa(p.saldoPrevisto?.importo, 1000 - 600 - 210, "saldo a fine luglio")
        circa(p.saldoPrevisto?.margine, p.margine, "a fine mese il margine è quello della spesa")
        precondition(p.saldi.last?.data == g(2027, 8, 5), "fino alla prossima entrata")
        circa(p.minimo?.importo, 1000 - 600 - 250, "minimo il 4 agosto", entro: 3)
        precondition(avvisi(p).isEmpty, "non va sotto zero")
        banca.saldoBanca = 700
        DatiIniziali.contoContanti(in: b.ctx).saldoIniziale = 5000   // i contanti non pagano l'affitto
        precondition(avvisi(Previsione.calcola(in: b.ctx, oggi: g(2027, 7, 10))).map(\.gravita) == [.problema], "sotto zero prima dello stipendio")
        precondition(Previsione.calcola(in: b.ctx, oggi: g(2027, 7, 10)).primoSottoZero?.data == g(2027, 7, 21), "la sera dopo l'affitto: 700 − 600 − 10 al giorno")
        // budget: la spesa abituale più i pagamenti fissi del mese; una spesa eccezionale non fa un budget
        UserDefaults.standard.removeObject(forKey: "budget.mese")
        Budget.aggiorna(in: b.ctx, oggi: g(2027, 7, 10))
        func budget(_ nome: String) -> Double? { Classificatore.categoria(nome: nome, in: b.ctx)?.budgetMensile }
        precondition(budget("Spesa alimentare") == 310 && budget("Casa e bollette") == 600 && budget("Casa e pulizia") == nil, "\(budget("Spesa alimentare") ?? 0) \(budget("Casa e bollette") ?? 0)")
        precondition(Budget.tondo(83) == 85 && Budget.tondo(201) == 210 && Budget.tondo(612) == 650)
        // arriva un estratto dei mesi passati: il budget si rifà anche a mese iniziato, tranne quello scritto dall'utente
        Classificatore.categoria(nome: "Casa e bollette", in: b.ctx)?.budgetAutomatico = false
        for d in 0..<3 { b.paga("Mercato \(d)", -50, B.ogniMese(dal: g(2027, 1, 7 + d), 6), "Spesa alimentare", conto: banca) }
        Budget.aggiorna(in: b.ctx, oggi: g(2027, 7, 10))
        precondition(budget("Spesa alimentare") == 460 && budget("Casa e bollette") == 600, "\(budget("Spesa alimentare") ?? 0)")

        // — mesi di lunghezza diversa, buchi, primo mese —
        circa(calcola(ogniGiorno(dal: g(2026, 9, 1), al: g(2027, 2, 10)).b, g(2027, 2, 10)).variabile, 180, "febbraio: restano 18 giorni")
        circa(calcola(ogniGiorno(dal: g(2026, 9, 1), al: g(2027, 2, 26)).b, g(2027, 2, 26)).variabile, 20, "26 febbraio: ne restano 2")
        circa(calcola(ogniGiorno(dal: g(2026, 9, 1), al: g(2027, 1, 1)).b, g(2027, 1, 1)).variabile, 300, "1° gennaio")
        let buco = calcola(ogniGiorno(dal: g(2026, 10, 1), al: g(2027, 2, 10), tranne: [11]).b, g(2027, 2, 10))
        precondition(buco.mesiUsati == 3, "un mese senza dati non è un mese a zero: \(buco.mesiUsati)")
        let (nuovo, contoNuovo) = ogniGiorno(dal: g(2027, 1, 1), al: g(2027, 1, 6))
        nuovo.paga("Mobili", -900, [g(2027, 1, 2)], "Casa e pulizia", conto: contoNuovo)
        nuovo.paga("Trattoria", -96, [g(2027, 1, 4)], "Ristoranti e bar", conto: contoNuovo)[0].quotaAltri = 86
        let primo = calcola(nuovo, g(2027, 1, 6))
        circa(primo.variabile, 70.0 / 6 * 25, "primo mese: vale il ritmo, senza la spesa eccezionale e con la sola parte propria della cena")
        circa(primo.curva.last, primo.spesePreviste, "la curva usa gli stessi numeri")
        precondition(primo.spendibile == nil && primo.mesiUsati == 0, "senza entrate non si dice quanto si può spendere")

        // — i primi giorni del mese con l'affitto già pagato: non si moltiplica l'affitto, e la spesa media non è quella di pochi giorni —
        let (a, contoA) = ogniGiorno(dal: g(2026, 10, 3), al: g(2027, 1, 5))
        a.paga("Affitto Casa", -750, B.ogniMese(dal: g(2026, 11, 1), 3), "Casa e bollette", "Affitto", conto: contoA)
        circa(calcola(a, g(2027, 1, 5)).spesePreviste, 750 + 310, "5 gennaio", entro: 5)

        // — carta con l'estratto fermo a dicembre —
        let (e, contoE) = ogniGiorno(dal: g(2026, 8, 1), al: g(2027, 1, 10)), carta = e.conto("Carta", .carta)
        for d in [2, 8, 15, 28] { e.paga("Negozio \(d)", -25, B.ogniMese(dal: g(2026, 8, d), 5), "Acquisti vari", conto: carta) }
        let addebiti = e.paga("Saldo carta", 100, B.ogniMese(dal: g(2026, 9, 15), 4), tipo: .giroconto, conto: carta)
        addebiti.forEach { $0.idEsterno = "saldo-carta:" + $0.idEsterno! }
        e.paga("Saldo carta", -100, B.ogniMese(dal: g(2026, 9, 15), 4), tipo: .giroconto, conto: contoE)
        let q = calcola(e, g(2027, 1, 10))
        precondition(q.nonVisti.count == 1 && q.nonVisti[0].stima == 50, "\(q.nonVisti.map(\.stima))")
        circa(q.variabile, 210 + 50, "la carta entra nella stima")
        precondition(q.addebiti.map(\.data) == [g(2027, 1, 15)] && abs(q.addebiti[0].importo - 100) < 12, "il 15 si pagano gli acquisti di dicembre: \(q.addebiti.map(\.importo))")
        // uno scontrino fotografato, pagato con la carta, fa parte di ciò che si era stimato
        e.paga("Libreria", -30, [g(2027, 1, 9)], "Acquisti vari", conto: carta)[0].idEsterno = nil
        circa(calcola(e, g(2027, 1, 10)).nonVisti.first?.stima, 20, "scontrino già visto")
        let ultimo = calcola(e, g(2027, 1, 31))
        precondition(ultimo.stimaNonVista > 0 && ultimo.curva.count == 31, "\(ultimo.stimaNonVista)")
        circa(ultimo.curva.last, ultimo.speso, "l'ultimo giorno la curva non spaccia la stima per spesa")
        // conto senza saldo: niente numeri inventati. Vendita di titoli: non è denaro da spendere
        let (s, contoS) = ogniGiorno(dal: g(2026, 9, 1), al: g(2027, 1, 10))
        contoS.saldoBanca = nil
        s.paga("Acme", 1800, B.ogniMese(dal: g(2026, 9, 27), 4), "Stipendio", conto: contoS)
        s.paga("Broker", 5000, [g(2027, 1, 4)], tipo: .investimento, conto: contoS)
        let v = calcola(s, g(2027, 1, 10))
        precondition(v.saldi.isEmpty && v.senzaSaldo === contoS && v.spendibile == 1700, "\(v.saldi.count) \(v.spendibile ?? 0)")
        print("Previsione.autoverifica OK")
    }
}
#endif
