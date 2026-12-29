import Foundation
import SwiftData

/// Calcoli degli obiettivi di risparmio.
enum Obiettivi {

    struct Progresso {
        let accantonato: Double
        let importo: Double
        /// Quanto mettere da parte ogni mese, questo compreso, per arrivarci in tempo. nil senza scadenza, se è passata o se non manca nulla.
        let alMese: Double?
        /// Quanto si mette da parte di solito in un mese, su quel conto o in tutto. nil se i mesi conclusi sono meno di due.
        let ritmo: Double?
        /// Mese in cui ci si arriva a quel ritmo, dopo gli obiettivi che vengono prima. nil se non ci si arriva o non si sa.
        let arrivo: Date?
        /// Quanto c'era all'inizio del primo mese di `storia`.
        let partenza: Double
        /// Accantonato alla fine di ogni mese, da quello in cui l'obiettivo è stato creato (con un conto dedicato, gli ultimi 12).
        let storia: [(mese: Date, accantonato: Double)]
        var quota: Double { importo > 0 ? min(max(accantonato / importo, 0), 1) : 0 }
        var mancano: Double { max(0, importo - accantonato) }
        var raggiunto: Bool { importo > 0 && mancano < 0.005 }
    }

    /// Con un conto dedicato conta il suo saldo. Gli altri si riempiono con ciò che resta sui conti ogni mese (entrate meno spese,
    /// meno ciò che è andato in investimenti o sui conti dedicati), dal mese in cui l'obiettivo è stato creato, oltre a quanto era già
    /// da parte. Chi sta prima in elenco si riempie prima, e gli ultimi pagano i mesi in rosso.
    /// Contano solo i mesi conclusi e completi: il giorno dello stipendio sembrerebbe tutto risparmio.
    static func progressi(in context: ModelContext, oggi: Date = Date()) -> [(obiettivo: Obiettivo, progresso: Progresso)] {
        let tutti = (try? context.fetch(FetchDescriptor<Obiettivo>(sortBy: [SortDescriptor(\.ordine), SortDescriptor(\.creatoIl)]))) ?? []
        guard !tutti.isEmpty else { return [] }
        let mese = oggi.inizioMese, ultimo = ultimoMeseCompleto(in: context, oggi: oggi)
        let dedicati = Dictionary(tutti.compactMap { $0.conto.map { ($0.persistentModelID, $0) } }, uniquingKeysWith: { a, _ in a })

        var primo = FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])
        primo.fetchLimit = 1
        let inizioDati = (try? context.fetch(primo))?.first?.data ?? oggi
        let creazione = tutti.filter { $0.conto == nil }.map(\.creatoIl.inizioMese).min() ?? mese
        let perMese = Dictionary(grouping: Contabilita.movimenti(da: min(creazione, mese.aggiungendo(mesi: -7)), a: mese, in: context)) { $0.data.inizioMese }
        /// Ciò che un mese lascia sui conti non dedicati.
        func resta(_ m: Date) -> Double {
            let lista = perMese[m] ?? [], t = Contabilita.totali(lista)
            let versoDedicati = lista.filter { $0.conto.map { dedicati[$0.persistentModelID] != nil } ?? false }.reduce(0) { $0 + $1.importo }
            // un investimento o un versamento più grande del risparmio del mese viene da soldi di prima: non toglie nulla agli obiettivi
            return t.risparmio > 0 ? max(0, t.risparmio - max(0, t.investito) - max(0, versoDedicati)) : t.risparmio
        }
        /// Mesi conclusi più recenti, fino a sei, da quando il conto (o l'app) ha dati per un mese intero.
        func ritmo(da inizio: Date, _ valore: (Date) -> Double) -> Double? {
            let mesi = (0..<6).map { ultimo.aggiungendo(mesi: -$0) }.filter { $0 > inizio }
            return mesi.count >= 2 ? mediana(mesi.map(valore)).centesimi : nil
        }

        var progressi: [PersistentIdentifier: Progresso] = [:]
        /// `ora` e `aInizioMese`: accantonato di ogni obiettivo della stessa fonte. La quota mensile parte dall'inizio del mese: spostando
        /// i soldi sul conto dedicato non deve cambiare ciò che resta da spendere.
        func chiudi(_ gruppo: [Obiettivo], partenze: [Double], ora: [Double], aInizioMese: [Double], storie: [[(Date, Double)]], ritmo: Double?, dal: Date) {
            var attesa = 0.0
            for (i, o) in gruppo.enumerated() {
                let manca = max(0, o.importo - ora[i]), mancava = max(0, o.importo - aInizioMese[i])
                attesa += manca
                let mesi = o.scadenza.map { (calendario.dateComponents([.month], from: mese, to: $0.inizioMese).month ?? 0) + 1 } ?? 0
                let passi = ritmo.flatMap { $0 > 0 && attesa / $0 < 600 ? Int((attesa / $0).rounded(.up)) : nil }
                progressi[o.persistentModelID] = Progresso(accantonato: ora[i].centesimi, importo: o.importo, alMese: mancava > 0 && mesi > 0 ? (mancava / Double(mesi)).centesimi : nil,
                                                           ritmo: ritmo, arrivo: manca > 0 ? passi.map { max(dal.aggiungendo(mesi: $0), mese) } : nil,
                                                           partenza: partenze[i].centesimi, storia: storie[i].map { (mese: $0.0, accantonato: $0.1) })
            }
        }

        // risparmi generali, mese per mese
        let generali = tutti.filter { $0.conto == nil }
        if !generali.isEmpty {
            var messi = generali.map(\.iniziale), avanzo = 0.0, storie = generali.map { _ in [(Date, Double)]() }
            var m = creazione
            while m <= ultimo {
                let attivi = generali.indices.filter { generali[$0].creatoIl < m.inizioMeseSuccessivo }
                var s = resta(m)
                if s >= 0 {
                    for i in attivi { let parte = min(s, max(0, generali[i].importo - messi[i])); messi[i] += parte; s -= parte }
                    avanzo += s
                } else {
                    let coperto = min(avanzo, -s)
                    avanzo -= coperto
                    s += coperto
                    for i in attivi.reversed() { let parte = min(-s, messi[i]); messi[i] -= parte; s += parte }
                }
                for i in attivi { storie[i].append((m, messi[i].centesimi)) }
                m = m.aggiungendo(mesi: 1)
            }
            chiudi(generali, partenze: generali.map(\.iniziale), ora: messi, aInizioMese: messi, storie: storie, ritmo: ritmo(da: inizioDati, resta), dal: ultimo)
        }
        // conti dedicati: più obiettivi sullo stesso conto si dividono il saldo, in ordine
        for (id, conto) in dedicati {
            let gruppo = tutti.filter { $0.conto?.persistentModelID == id }, saldo = Contabilita.saldo(conto)
            let movimenti = Dictionary(grouping: conto.movimenti) { $0.data.inizioMese }.mapValues { $0.reduce(0) { $0 + $1.importo } }
            func riparti(_ dopo: Date) -> [Double] {
                var resto = max(0, saldo - movimenti.filter { $0.key >= dopo }.reduce(0) { $0 + $1.value })
                return gruppo.map { o in let parte = min(resto, o.importo); resto -= parte; return parte }
            }
            let mesi = (1...12).map { mese.aggiungendo(mesi: -$0) }.reversed().map { (mese: $0, parti: riparti($0.inizioMeseSuccessivo)) }
            let storie = gruppo.enumerated().map { i, o in mesi.filter { o.creatoIl < $0.mese.inizioMeseSuccessivo }.map { ($0.mese, $0.parti[i].centesimi) } }
            chiudi(gruppo, partenze: storie.enumerated().map { i, s in riparti(s.first?.0 ?? mese)[i] }, ora: riparti(.distantFuture), aInizioMese: riparti(mese), storie: storie,
                   ritmo: ritmo(da: movimenti.keys.min() ?? oggi) { movimenti[$0] ?? 0 }, dal: mese.aggiungendo(mesi: -1))
        }
        return tutti.compactMap { o in progressi[o.persistentModelID].map { (o, $0) } }
    }

    /// Ultimo mese concluso con i dati di tutti i conti: quello appena finito, o uno prima se manca ancora l'estratto di una carta (le
    /// sue spese lo farebbero sembrare più ricco). Un conto fermo da più di 75 giorni non si aspetta più.
    static func ultimoMeseCompleto(in context: ModelContext, oggi: Date = Date(), coperture: [PersistentIdentifier: Contabilita.Copertura]? = nil) -> Date {
        let coperture = coperture ?? Contabilita.coperture(in: context, oggi: oggi)
        let fino = ((try? context.fetch(FetchDescriptor<Conto>())) ?? []).compactMap { c -> Date? in
            guard let al = coperture[c.persistentModelID]?.al, c.ebAccountUid != nil || c.tipo == .carta || !c.profiliImport.isEmpty,
                  Abbinamento.giorni(da: al, a: oggi) <= 75 else { return nil }
            return al
        }.min() ?? oggi
        var m = oggi.inizioMese.aggiungendo(mesi: -1)
        for _ in 0..<2 where fino < m.inizioMeseSuccessivo.aggiungendo(giorni: -7) { m = m.aggiungendo(mesi: -1) }
        return m
    }

    /// Da mettere da parte questo mese per tutti gli obiettivi con una scadenza.
    static func quotaMensile(in context: ModelContext, oggi: Date = Date()) -> Double {
        // serve a ogni apertura della panoramica: senza scadenze non si legge un anno di movimenti
        guard ((try? context.fetch(FetchDescriptor<Obiettivo>())) ?? []).contains(where: { ($0.scadenza ?? .distantPast) >= oggi.inizioMese }) else { return 0 }
        return progressi(in: context, oggi: oggi).reduce(0) { $0 + ($1.progresso.alMese ?? 0) }
    }
}

#if DEBUG
extension Obiettivi {
    @MainActor static func autoverifica() {
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
        func nuovo() -> ModelContext { ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))) }
        func movimento(_ ctx: ModelContext, _ importo: Double, _ data: Date, _ conto: Conto? = nil, tipo: TipoMovimento? = nil) {
            let m = Movimento(data: data, importo: importo, tipo: tipo ?? (importo > 0 ? .entrata : .spesa), titolo: "x", origine: .estratto, stato: .confermato)
            ctx.insert(m); m.conto = conto; m.idEsterno = UUID().uuidString   // arrivato da un estratto: dice fin dove si conosce il conto
        }
        @discardableResult func obiettivo(_ ctx: ModelContext, _ nome: String, _ importo: Double, _ ordine: Int, creato: Date, scadenza: Date? = nil, conto: Conto? = nil, iniziale: Double = 0) -> Obiettivo {
            let o = Obiettivo(nome: nome, importo: importo)
            ctx.insert(o); o.ordine = ordine; o.creatoIl = creato; o.scadenza = scadenza; o.conto = conto; o.iniziale = iniziale
            return o
        }
        func progressi(_ ctx: ModelContext, _ oggi: Date) -> [String: Progresso] {
            Dictionary(uniqueKeysWithValues: Obiettivi.progressi(in: ctx, oggi: oggi).map { ($0.obiettivo.nome, $0.progresso) })
        }

        do {   // 1.000 € risparmiati: 900 riempiono l'auto (100 c'erano già), 100 vanno al viaggio; la scorta è il saldo del conto
            let ctx = nuovo(), deposito = Conto(nome: "Deposito", tipo: .remunerato, saldoIniziale: 250)
            ctx.insert(deposito)
            obiettivo(ctx, "Auto", 1000, 0, creato: g(2027, 1, 1), iniziale: 100)
            obiettivo(ctx, "Viaggio", 600, 1, creato: g(2027, 1, 1), scadenza: g(2027, 6, 30))
            obiettivo(ctx, "Scorta", 500, 2, creato: g(2027, 1, 1), conto: deposito)
            for m in 1...2 { movimento(ctx, 2000, g(2027, m, 5)); movimento(ctx, -1500, g(2027, m, 20)) }
            movimento(ctx, 2000, g(2027, 3, 5))   // il mese in corso non conta ancora
            let p = progressi(ctx, g(2027, 3, 10))
            precondition([p["Auto"]!, p["Viaggio"]!, p["Scorta"]!].map(\.accantonato) == [1000, 100, 250], "\(p.mapValues(\.accantonato))")
            precondition(p["Auto"]!.alMese == nil && p["Auto"]!.raggiunto && p["Viaggio"]!.alMese == 125 && p["Scorta"]!.quota == 0.5)   // 500 € in 4 mesi
            precondition(quotaMensile(in: ctx, oggi: g(2027, 3, 10)) == 125)
            precondition(p["Viaggio"]!.storia.map(\.accantonato) == [0, 100] && p["Viaggio"]!.ritmo == nil)   // un solo mese intero di dati: il ritmo non si sa
        }
        do {   // investimenti e conti dedicati non si contano due volte; chi nasce dopo non prende i risparmi di prima
            let ctx = nuovo(), corrente = Conto(nome: "Corrente", tipo: .corrente), deposito = Conto(nome: "Deposito", tipo: .remunerato, saldoIniziale: 300)
            [corrente, deposito].forEach(ctx.insert)
            for m in 1...5 {
                movimento(ctx, 2000, g(2027, m, 5), corrente); movimento(ctx, -1500, g(2027, m, 20), corrente)
                movimento(ctx, -300, g(2027, m, 6), corrente, tipo: .investimento)
                movimento(ctx, -100, g(2027, m, 7), corrente, tipo: .giroconto); movimento(ctx, 100, g(2027, m, 7), deposito, tipo: .giroconto)
            }
            obiettivo(ctx, "Prima", 300, 0, creato: g(2027, 1, 10)); obiettivo(ctx, "Dopo", 5000, 1, creato: g(2027, 5, 3))
            obiettivo(ctx, "Scorta", 500, 2, creato: g(2027, 1, 1), conto: deposito); obiettivo(ctx, "Auto", 500, 3, creato: g(2027, 1, 1), scadenza: g(2027, 7, 1), conto: deposito)
            obiettivo(ctx, "Scaduto", 900, 4, creato: g(2027, 5, 1), scadenza: g(2027, 4, 30))
            var p = progressi(ctx, g(2027, 6, 10))
            precondition(p["Prima"]!.accantonato == 300 && p["Dopo"]!.accantonato == 100, "\(p.mapValues(\.accantonato))")   // 100 € al mese, non 500
            precondition(p["Scorta"]!.accantonato == 500 && p["Auto"]!.accantonato == 300, "stesso conto contato due volte: \(p.mapValues(\.accantonato))")
            precondition(p["Scaduto"]!.alMese == nil && p["Auto"]!.alMese == 100, "\(p["Auto"]!.alMese ?? 0)")   // 200 € in due mesi
            precondition(p["Dopo"]!.ritmo == 100 && p["Dopo"]!.arrivo == inizioMese(anno: 2031, mese: 6), "\(p["Dopo"]!.arrivo?.breve ?? "mai")")   // 4.900 € a 100 € al mese
            precondition(p["Auto"]!.ritmo == 100 && p["Auto"]!.arrivo == inizioMese(anno: 2027, mese: 7))
            // versando sul conto dedicato la quota di questo mese non cambia: è già quella che si sta mettendo da parte
            movimento(ctx, -100, g(2027, 6, 7), corrente, tipo: .giroconto); movimento(ctx, 100, g(2027, 6, 7), deposito, tipo: .giroconto)
            p = progressi(ctx, g(2027, 6, 10))
            precondition(p["Auto"]!.accantonato == 400 && p["Auto"]!.alMese == 100)
            // mese per mese: 100 € al mese dal primo, che non si prende tutto ciò che sul conto c'era già
            precondition(p["Scorta"]!.partenza == 300 && p["Scorta"]!.storia.map(\.accantonato) == [400, 500, 500, 500, 500], "\(p["Scorta"]!.partenza) \(p["Scorta"]!.storia.map(\.accantonato))")
            // un mese in rosso lo pagano gli ultimi; un investimento fatto con soldi di prima non toglie nulla
            movimento(ctx, -650, g(2027, 5, 25), corrente); movimento(ctx, -8000, g(2027, 4, 9), corrente, tipo: .investimento)
            p = progressi(ctx, g(2027, 6, 10))
            precondition(p["Prima"]!.accantonato == 150 && p["Dopo"]!.accantonato == 0, "\(p.mapValues(\.accantonato))")
        }
        do {   // manca l'estratto di maggio della carta: maggio non conta ancora; dopo 75 giorni la carta non si aspetta più
            let ctx = nuovo(), carta = Conto(nome: "Carta", tipo: .carta)
            ctx.insert(carta)
            for m in 1...4 { movimento(ctx, 2000, g(2027, m, 5)); movimento(ctx, -1500, g(2027, m, 27), carta) }
            movimento(ctx, 2000, g(2027, 5, 5))
            obiettivo(ctx, "Casa", 9000, 0, creato: g(2027, 1, 1))
            precondition(progressi(ctx, g(2027, 6, 5))["Casa"]!.accantonato == 2000 && ultimoMeseCompleto(in: ctx, oggi: g(2027, 6, 5)) == inizioMese(anno: 2027, mese: 4))
            precondition(progressi(ctx, g(2027, 7, 15))["Casa"]!.accantonato == 4000)
            carta.ebAccountUid = "x"   // lo stesso per un conto collegato che non risponde più da mesi
            precondition(ultimoMeseCompleto(in: ctx, oggi: g(2027, 7, 15)) == inizioMese(anno: 2027, mese: 6))
        }
        print("Obiettivi.autoverifica OK")
    }
}
#endif
