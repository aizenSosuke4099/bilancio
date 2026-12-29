import Foundation
import SwiftData

/// La curva di un mese: quanto si è speso giorno per giorno, come finirà e com'è di solito.
struct CurvaMese {
    /// Spesa accumulata dal giorno 1 a oggi, o a fine mese (indice 0 = giorno 1).
    let speso: [Double]
    /// Previsione da domani a fine mese: vuota se il mese è concluso.
    let previsto: [Double]
    /// Mese tipico (mediana degli ultimi mesi conclusi): vuoto se non c'è abbastanza storico.
    let tipico: [Double]
    /// Di quanto può sbagliare la previsione a fine mese, in più o in meno.
    var margine = 0.0
    var giorni: Int { max(speso.count + previsto.count, tipico.count, 28) }

    init(speso: [Double], previsto: [Double] = [], tipico: [Double]) {
        self.speso = speso
        self.previsto = previsto
        self.tipico = tipico
    }

    init(_ e: Previsione.Esito) {
        self.init(speso: Array(e.curva.prefix(e.giorno)), previsto: Array(e.curva.dropFirst(e.giorno)), tipico: e.curvaTipica)
        margine = e.margine
    }

    /// Spesa accumulata un giorno dopo l'altro.
    static func cumulata(_ spese: [Spesa], giorni: Int) -> [Double] {
        var alGiorno = Array(repeating: 0.0, count: giorni)
        for s in spese where s.data.giorno <= giorni { alGiorno[s.data.giorno - 1] += s.importo }
        var somma = 0.0
        return alGiorno.map { somma += $0; return somma }
    }
}

/// La pagina di un mese.
struct RiepilogoMese {
    let ambito: AmbitoSpese
    let totali: Contabilita.Totali
    let curva: CurvaMese
    let categorie: [VoceSpesa]
    let esercenti: [VoceSpesa]
    /// Con il mese prima, agli stessi giorni.
    let confronto: Confronto?
    let precedente: AmbitoSpese
    let mancanti: [DatiMancanti]

    init(_ mese: Date, in context: ModelContext, oggi: Date = Date()) async {
        ambito = .mese(mese)
        precedente = ambito.precedente(oggi: oggi)
        let conti = StatoConti(in: context, oggi: oggi), aspetto = AspettoCategorie(in: context)
        // i sei mesi prima servono al mese tipico, come in `Previsione`
        let letti = await MesiLetti.leggi(da: ambito.da.aggiungendo(mesi: -6), a: ambito.a, in: context, oggi: oggi)
        let questo = letti.first { [ambito] in $0.mese == ambito.da }
        let spese = questo?.spese ?? [], prima = letti.first { [precedente] in $0.mese == precedente.da }?.spese.filter(precedente.nelPeriodo) ?? []

        totali = questo?.totali ?? Contabilita.Totali()
        categorie = ambito.voci(per: .categoria, spese, aspetto)
        esercenti = ambito.voci(per: .esercente, spese, aspetto)
        confronto = conti.confronta(spese, ambito, con: prima, precedente)
        mancanti = conti.mancanti(letti.suffix(3).flatMap(\.spese), in: ambito)

        let giorni = CalcoliDashboard.giorniNelMese(ambito.da), inCorso = ambito.da == oggi.inizioMese
        let passati = letti.filter { [ambito] in $0.mese < ambito.da && $0.mese >= conti.primoMese }.map { CurvaMese.cumulata($0.spese, giorni: 31) }
        curva = CurvaMese(speso: CurvaMese.cumulata(spese, giorni: inCorso ? oggi.giorno : giorni),
                          tipico: passati.count >= 2 ? (0..<giorni).map { g in mediana(passati.map { $0[g] }) } : [])
    }
}

/// La pagina di un anno: solare, oppure gli ultimi 12 mesi.
struct RiepilogoAnno {
    struct Mese: Identifiable {
        let ambito: AmbitoSpese
        let totali: Contabilita.Totali
        let inCorso: Bool
        /// Concluso e con i dati di tutti i conti: solo questi entrano nelle medie.
        let completo: Bool
        var id: Date { ambito.da }
    }
    let ambito: AmbitoSpese
    let totali: Contabilita.Totali
    let mesi: [Mese]
    /// Media al mese, sui mesi completi. nil se non ce n'è nessuno.
    let mediaSpese: Double?
    let categorie: [VoceSpesa]
    let esercenti: [VoceSpesa]
    let confronto: Confronto?
    let precedente: AmbitoSpese
    let mancanti: [DatiMancanti]

    init(_ ambito: AmbitoSpese, in context: ModelContext, oggi: Date = Date()) async {
        self.ambito = ambito
        precedente = ambito.precedente(oggi: oggi)
        let conti = StatoConti(in: context, oggi: oggi), aspetto = AspettoCategorie(in: context)
        let letti = await MesiLetti.leggi(da: ambito.da, a: ambito.a, in: context, oggi: oggi)
        let spese = letti.flatMap(\.spese), usati = Set(spese.map(\.conto))

        var somma = Contabilita.Totali()
        for m in letti {
            somma.entrate += m.totali.entrate
            somma.spese += m.totali.spese
            somma.investito += m.totali.investito
        }
        totali = somma
        // si parte dal primo mese con qualcosa dentro; vuoto se non c'è nulla
        let primo = letti.firstIndex { !$0.spese.isEmpty || $0.totali.entrate != 0 || $0.totali.investito != 0 } ?? letti.count
        mesi = letti[primo...].map { m in
            let p = AmbitoSpese.mese(m.mese), inCorso = m.mese == oggi.inizioMese
            return Mese(ambito: p, totali: m.totali, inCorso: inCorso, completo: !inCorso && usati.allSatisfy { conti.copre($0, p) })
        }
        let completi = mesi.filter(\.completo)
        mediaSpese = completi.isEmpty ? nil : completi.reduce(0) { $0 + $1.totali.spese } / Double(completi.count)
        categorie = ambito.voci(per: .categoria, spese, aspetto)
        esercenti = ambito.voci(per: .esercente, spese, aspetto)
        mancanti = conti.mancanti(spese, in: ambito)
        // l'anno prima si legge solo se di quell'anno ci sono i dati
        if precedente.da >= conti.primoMese {
            let prima = await MesiLetti.leggi(da: precedente.da, a: precedente.a, in: context, oggi: oggi).flatMap(\.spese).filter(precedente.nelPeriodo)
            confronto = conti.confronta(spese, ambito, con: prima, precedente)
        } else { confronto = nil }
    }
}

/// La pagina di una categoria, di una sottocategoria o di un esercente: dodici mesi in memoria, poi si sceglie il periodo.
struct RiepilogoDettaglio {
    /// Un periodo dell'ambito: un mese o tutti e dodici.
    struct Parte {
        let ambito: AmbitoSpese
        let totale: Double
        /// Il livello sotto, se divide davvero la spesa.
        let sotto: [VoceSpesa]
        let livello: LivelloSpese
        let esercenti: [VoceSpesa]
        /// Movimenti con la loro parte di spesa, dal più recente.
        let movimenti: [(id: PersistentIdentifier, importo: Double)]
        let confronto: Confronto?
        let precedente: AmbitoSpese
        let mancanti: [DatiMancanti]
    }
    struct Visite {
        let numero: Int
        let media: Double
        /// Giorni tra una visita e l'altra: nil se sono meno di tre.
        let ogniGiorni: Int?
    }

    /// I dodici mesi della pagina, dal più vecchio.
    let mesi: [AmbitoSpese]
    let importi: [Double]
    let tutti: AmbitoSpese
    /// Media al mese, sui mesi completi.
    let media: Double?
    let visite: Visite?
    /// Budget mensile della categoria, se la pagina la guarda intera.
    let budget: Double?
    /// Quanto si spende da questo esercente anche in altre categorie, se la pagina ne guarda una sola.
    let altrove: Double
    let nome: String
    /// Il livello sopra ("Ristoranti e bar" per "Bar e caffè").
    let sopra: String?
    /// nil per tutte le spese insieme.
    let icona: String?
    let coloreHex: String
    private let ambito: AmbitoSpese
    private let spese: [Spesa]
    private let conti: StatoConti
    private let aspetto: AspettoCategorie

    init(_ ambito: AmbitoSpese, in context: ModelContext, oggi: Date = Date()) async {
        self.ambito = ambito
        conti = StatoConti(in: context, oggi: oggi)
        aspetto = AspettoCategorie(in: context)
        // gli ultimi dodici mesi; se la pagina guarda più indietro, i dodici che finiscono col suo periodo
        let ultimo = oggi.inizioMeseSuccessivo
        let fine = ambito.da < ultimo.aggiungendo(mesi: -12) ? ambito.a : ultimo
        mesi = (0..<12).map { AmbitoSpese.mese(fine.aggiungendo(mesi: $0 - 12)) }.map(ambito.nel)
        tutti = ambito.nel(AmbitoSpese(da: fine.aggiungendo(mesi: -12), a: fine))
        // un mese in più: serve a confrontare il primo
        let letti = await MesiLetti.leggi(da: tutti.da.aggiungendo(mesi: -1), a: fine, in: context, oggi: oggi).flatMap(\.spese)
        spese = letti.filter(ambito.comprende)

        importi = mesi.map { [spese] m in spese.filter(m.nelPeriodo).reduce(0) { $0 + $1.importo } }
        let usati = Set(spese.map(\.conto))
        let completi = zip(mesi, importi).filter { [conti] m, _ in m.da < oggi.inizioMese && usati.allSatisfy { conti.copre($0, m) } }.map(\.1)
        media = completi.isEmpty ? nil : completi.reduce(0, +) / Double(completi.count)
        budget = ambito.sottocategoria == nil && ambito.esercente == nil ? aspetto.budget(ambito.categoria) : nil
        visite = ambito.esercente == nil ? nil : Self.visite(spese.filter(tutti.nelPeriodo))
        var ovunque = ambito
        ovunque.categoria = nil; ovunque.sottocategoria = nil; ovunque.senzaCategoria = false
        altrove = ambito.esercente == nil ? 0 : letti.filter { [tutti] in ovunque.comprende($0) && tutti.nelPeriodo($0) }.reduce(0) { $0 + $1.importo }
            - spese.filter(tutti.nelPeriodo).reduce(0) { $0 + $1.importo }

        let conCategoria = ambito.categoria != nil || ambito.senzaCategoria
        let categoria = conCategoria ? ambito.categoria : spese.last?.categoria
        icona = conCategoria || ambito.esercente != nil ? aspetto.icona(categoria) : nil
        coloreHex = aspetto.colore(categoria)
        let dettaglio = ambito.sottocategoria.map { $0.isEmpty ? String(localized: "Senza dettaglio") : Tassonomia.mostra($0) }
        let livelli = [conCategoria ? aspetto.nome(ambito.categoria) : nil, dettaglio, ambito.esercente.map { $0.isEmpty ? String(localized: "Senza nome") : $0 }].compactMap { $0 }
        nome = livelli.last ?? String(localized: "Tutte le spese")
        sopra = livelli.count > 1 ? livelli[livelli.count - 2] : nil
    }

    func parte(_ periodo: AmbitoSpese, oggi: Date = Date()) -> Parte {
        let qui = ambito.nel(periodo), prec = qui.precedente(oggi: oggi)
        let ora = spese.filter(qui.nelPeriodo), prima = spese.filter(prec.nelPeriodo)
        // la prima divisione che dice qualcosa: con una voce sola ripeterebbe il totale
        let livelli: [LivelloSpese] = [.categoria, .sottocategoria].filter {
            $0 == .categoria ? qui.categoria == nil && !qui.senzaCategoria : qui.sottocategoria == nil && (qui.categoria != nil || qui.esercente != nil)
        }
        let divisioni = livelli.map { ($0, qui.voci(per: $0, ora, aspetto)) }
        let scelta = divisioni.first { $0.1.count > 1 }
        var importi: [PersistentIdentifier: Double] = [:], ordine: [PersistentIdentifier] = []
        for s in ora.sorted(by: { $0.data > $1.data }) {
            if importi[s.movimento] == nil { ordine.append(s.movimento) }
            importi[s.movimento, default: 0] += s.importo
        }
        return Parte(ambito: qui, totale: ora.reduce(0) { $0 + $1.importo }, sotto: scelta?.1 ?? [], livello: scelta?.0 ?? .sottocategoria,
                     esercenti: qui.esercente == nil ? qui.voci(per: .esercente, ora, aspetto) : [],
                     movimenti: ordine.map { ($0, importi[$0] ?? 0) },
                     confronto: prec.da >= mesi[0].da.aggiungendo(mesi: -1) ? conti.confronta(ora, qui, con: prima, prec) : nil, precedente: prec,
                     mancanti: conti.mancanti(spese, in: qui))
    }

    /// Visite a un esercente: contano gli acquisti, non i rimborsi.
    static func visite(_ spese: [Spesa]) -> Visite? {
        let acquisti = Dictionary(grouping: spese, by: \.movimento).values.map { ($0[0].data, $0.reduce(0) { $0 + $1.importo }) }.filter { $0.1 > 0 }
        guard !acquisti.isEmpty else { return nil }
        let giorni = Set(acquisti.map { calendario.startOfDay(for: $0.0) }).sorted()
        let intervallo = giorni.count >= 3 ? Abbinamento.giorni(da: giorni.first!, a: giorni.last!) : nil
        return Visite(numero: acquisti.count, media: acquisti.reduce(0) { $0 + $1.1 } / Double(acquisti.count),
                      ogniGiorni: intervallo.map { max(1, Int((Double($0) / Double(giorni.count - 1)).rounded())) })
    }
}

#if DEBUG
extension RiepilogoMese {
    /// Controlla letture, confronti e riepiloghi su un database in memoria con date fisse.
    static func autoverifica() async {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiIniziali.inserisciSeVuoto(ctx)
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
        func categoria(_ nome: String) -> Categoria { Classificatore.categoria(nome: nome, in: ctx)! }
        @discardableResult
        func paga(_ nome: String, _ importo: Double, _ data: Date, _ cat: String?, _ conto: Conto?, sotto: String = "", tipo: TipoMovimento = .spesa) -> Movimento {
            let m = Movimento(data: data, importo: importo, tipo: tipo, titolo: nome, origine: .banca, stato: .confermato)
            ctx.insert(m)
            m.conto = conto
            m.categoria = cat.map(categoria)
            m.sottocategoria = sotto
            m.idEsterno = UUID().uuidString   // arrivato dalla banca o da un estratto
            return m
        }
        func circa(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.005 }

        // parità di giorni, anche quando il mese prima è più corto
        precondition(AmbitoSpese.mese(g(2026, 12, 1)).precedente(oggi: g(2026, 12, 28)).a == calendario.startOfDay(for: g(2026, 11, 29)))
        precondition(AmbitoSpese.mese(g(2027, 3, 1)).precedente(oggi: g(2027, 3, 30)) == AmbitoSpese.mese(g(2027, 2, 1)))
        precondition(AmbitoSpese.mese(g(2026, 11, 1)).precedente(oggi: g(2026, 12, 28)) == AmbitoSpese.mese(g(2026, 10, 1)))

        // ottobre, novembre e dicembre: 20 € al giorno dal conto collegato, 15 € con una carta di cui si importa l'estratto
        let conto = Conto(nome: "Conto", tipo: .corrente), carta = Conto(nome: "Carta", tipo: .carta)
        ctx.insert(conto); ctx.insert(carta)
        conto.ebAccountUid = "uid"
        let banca = ConnessioneBanca(banca: "Banca", sessionId: "s", scadenza: g(2027, 6, 1))
        ctx.insert(banca)
        banca.accountUids = ["uid"]
        for m in [g(2026, 10, 1), g(2026, 11, 1), g(2026, 12, 1), g(2027, 1, 1)] {
            for d in 1...(m.mese == 1 ? 20 : CalcoliDashboard.giorniNelMese(m)) {
                paga("Alimentari", -20, g(m.anno, m.mese, d), "Spesa alimentare", conto, sotto: "Negozi alimentari")
                if m.mese != 1, !(m.mese == 12 && d > 28) { paga(d % 2 == 0 ? "Bar Uno" : "Bar Due", -15, g(m.anno, m.mese, d), "Ristoranti e bar", carta, sotto: "Bar e caffè") }
            }
        }
        let gennaio = g(2027, 1, 20)
        banca.ultimaSync = gennaio
        try! ctx.save()
        // stessa spesa nei due mesi: senza l'estratto di gennaio la carta resta fuori dal confronto (prima diceva "-43%", in verde)
        var r = await RiepilogoMese(gennaio, in: ctx, oggi: gennaio)
        precondition(r.totali.spese == 400 && r.confronto == Confronto(differenza: 0, esclusi: ["Carta"]), "\(r.totali.spese) \(String(describing: r.confronto))")
        precondition(r.mancanti.map(\.conto) == ["Carta"] && r.mancanti[0].al?.mese == 12, "\(r.mancanti)")
        // uno scontrino di gennaio pagato con la carta e il saldo dell'estratto di dicembre non sono l'estratto di gennaio
        let foto = Movimento(data: g(2027, 1, 16), importo: -10, tipo: .spesa, titolo: "Bar Uno", origine: .scontrino, stato: .daConfermare, conto: carta, categoria: categoria("Ristoranti e bar"))
        let saldo = Movimento(data: g(2027, 1, 15), importo: 420, tipo: .giroconto, titolo: "Pagamento estratto conto", origine: .banca, stato: .confermato, conto: carta)
        saldo.idEsterno = Abbinamento.prefissoSaldoCarta + "x"
        ctx.insert(foto); ctx.insert(saldo)
        try! ctx.save()
        r = await RiepilogoMese(gennaio, in: ctx, oggi: gennaio)
        precondition(r.mancanti.first?.al?.mese == 12 && r.confronto?.esclusi == ["Carta"], "carta con uno scontrino: \(r.mancanti)")
        ctx.delete(foto); ctx.delete(saldo)
        try! ctx.save()
        // l'ultimo acquisto è del 28: dicembre con quella carta è completo lo stesso
        r = await RiepilogoMese(g(2026, 12, 1), in: ctx, oggi: gennaio)
        precondition(r.mancanti.isEmpty && r.confronto == Confronto(differenza: 20 - 30, esclusi: []), "dicembre: \(r.mancanti) \(String(describing: r.confronto))")
        // con l'estratto importato vale il suo periodo, non il primo e l'ultimo acquisto
        let estratto = Importazione(nomeFile: "dicembre.pdf", dal: g(2026, 9, 15), al: g(2026, 12, 20), righe: 28, totale: -420, conto: carta)
        ctx.insert(estratto)
        try! ctx.save()
        let periodo = Contabilita.coperture(in: ctx, oggi: gennaio)[carta.persistentModelID]!
        precondition(periodo.dal == calendario.startOfDay(for: g(2026, 9, 15)) && periodo.al == g(2026, 12, 20), "\(periodo)")
        ctx.delete(estratto)
        // la banca non risponde dal giorno 8: nessun confronto, e si dice perché
        banca.ultimaSync = g(2027, 1, 8)
        try! ctx.save()
        r = await RiepilogoMese(gennaio, in: ctx, oggi: gennaio)
        precondition(r.confronto == nil && Set(r.mancanti.map(\.conto)) == ["Carta", "Conto"], "\(String(describing: r.confronto)) \(r.mancanti)")
        banca.ultimaSync = gennaio

        // scontrino da 85 € diviso in due categorie, cena divisa con altri, spesa senza categoria
        let spesa = paga("Supermercato", -85, g(2027, 1, 12), "Spesa alimentare", conto)
        let s = Scontrino(negozio: "Supermercato", data: spesa.data, totale: 85)
        ctx.insert(s)
        s.movimento = spesa
        for (i, (testo, totale, cat)) in [("PANE", 79.8, "Spesa alimentare"), ("DETERSIVO", 5.2, "Casa e pulizia")].enumerated() {
            let riga = RigaScontrino(testo: testo, quantita: 1, prezzoUnitario: totale, totale: totale, ordine: i)
            ctx.insert(riga)
            riga.scontrino = s
            riga.categoria = categoria(cat)
        }
        paga("Trattoria", -96, g(2027, 1, 13), "Ristoranti e bar", conto, sotto: "Ristoranti").quotaAltri = 72
        paga("Ignoto", -7, g(2027, 1, 14), nil, conto)
        try! ctx.save()   // il salvataggio fa dimenticare i mesi letti
        r = await RiepilogoMese(gennaio, in: ctx, oggi: gennaio)
        precondition(circa(r.totali.spese, 516) && circa(r.categorie.reduce(0) { $0 + $1.importo }, 516) && circa(r.esercenti.reduce(0) { $0 + $1.importo }, 516), "\(r.totali.spese)")
        let pulizia = r.categorie.first { $0.nome == categoria("Casa e pulizia").nome }!
        precondition(circa(pulizia.importo, 5.2) && r.categorie.last { $0.ambito.senzaCategoria }?.importo == 7)
        // toccando una voce si apre una pagina con lo stesso numero, e il movimento mostra solo la sua parte
        for v in r.categorie + r.esercenti {
            let pagina = await RiepilogoDettaglio(v.ambito, in: ctx, oggi: gennaio), parte = pagina.parte(v.ambito, oggi: gennaio)
            precondition(circa(parte.totale, v.importo) && circa(parte.movimenti.reduce(0) { $0 + $1.importo }, v.importo) && pagina.nome == v.nome, "\(v.nome): \(v.importo) \(parte.totale)")
        }
        // la curva finisce col totale, ed è la stessa della previsione
        let esito = CurvaMese(Previsione.calcola(in: ctx, oggi: gennaio))
        precondition(circa(r.curva.speso.last!, 516) && esito.speso.count == 20 && zip(esito.speso, r.curva.speso).allSatisfy(circa), "curva: \(esito.speso.last!) e \(r.curva.speso.last!)")
        precondition(r.curva.tipico.count == 31 && zip(esito.tipico, r.curva.tipico).allSatisfy(circa), "mese tipico: \(esito.tipico.last ?? 0) e \(r.curva.tipico.last ?? 0)")

        // esercente: scende dalla categoria, conta le visite e i giorni tra una e l'altra
        let bar = r.ambito.nel(.mese(g(2026, 12, 1)))
        var uno = bar
        uno.categoria = categoria("Ristoranti e bar").persistentModelID
        uno.esercente = "Bar Uno"
        let pagina = await RiepilogoDettaglio(uno, in: ctx, oggi: gennaio)
        precondition(pagina.nome == "Bar Uno" && pagina.mesi.count == 12 && pagina.importi.suffix(4) == [225, 225, 210, 0] && pagina.media == 220, "\(pagina.importi) \(pagina.media ?? 0)")
        precondition(pagina.visite?.numero == 44 && pagina.visite?.media == 15 && pagina.visite?.ogniGiorni == 2 && pagina.altrove == 0)
        // gennaio per quella carta non c'è ancora: la media non lo conta e il confronto non si fa
        precondition(pagina.parte(.mese(gennaio), oggi: gennaio).confronto == nil && pagina.parte(.mese(gennaio), oggi: gennaio).mancanti.count == 1)
        precondition(pagina.parte(pagina.tutti, oggi: gennaio).totale == 660)
        var ristoranti = r.ambito
        ristoranti.categoria = categoria("Ristoranti e bar").persistentModelID
        let categoriaIntera = await RiepilogoDettaglio(ristoranti, in: ctx, oggi: gennaio)
        precondition(categoriaIntera.parte(categoriaIntera.tutti, oggi: gennaio).sotto.map(\.ambito.sottocategoria) == ["Bar e caffè", "Ristoranti"])
        // il budget è mensile: su dodici mesi non si confronta
        categoria("Ristoranti e bar").budgetMensile = 100
        try! ctx.save()
        let tutte = await RiepilogoDettaglio(r.ambito, in: ctx, oggi: gennaio), ristorante = await RiepilogoDettaglio(ristoranti, in: ctx, oggi: gennaio)
        precondition(tutte.parte(.mese(gennaio), oggi: gennaio).sotto.contains { $0.budget == 100 } && tutte.parte(tutte.tutti, oggi: gennaio).sotto.allSatisfy { $0.budget == nil })
        precondition(ristorante.budget == 100 && tutte.budget == nil && pagina.budget == nil)

        // anno: a gennaio quello solare è vuoto e il tasso di risparmio non vuol dire nulla
        paga("Interessi", 12, g(2027, 1, 2), "Interessi e dividendi", conto, tipo: .entrata)
        try! ctx.save()
        let solare = await RiepilogoAnno(.anno(2027), in: ctx, oggi: gennaio)
        precondition(solare.mesi.count == 1 && solare.mediaSpese == nil && !solare.totali.tassoSignificativo && solare.totali.tassoRisparmio < -40)
        let dodici = await RiepilogoAnno(AmbitoSpese(da: g(2026, 2, 1).inizioMese, a: g(2027, 2, 1).inizioMese), in: ctx, oggi: gennaio)
        // quattro mesi con dati; le medie si fanno su ottobre, novembre e dicembre; il 2026 prima di ottobre non c'è, quindi nessun confronto
        precondition(dodici.mesi.count == 4 && dodici.mesi.filter(\.completo).count == 3 && circa(dodici.mediaSpese!, (1085 + 1050 + 1040) / 3), "\(dodici.mesi.map(\.completo)) \(dodici.mediaSpese ?? 0)")
        precondition(dodici.confronto == nil && circa(dodici.totali.spese, dodici.categorie.reduce(0) { $0 + $1.importo }))
        let vuoto = await RiepilogoAnno(.anno(2025), in: ctx, oggi: gennaio)
        precondition(vuoto.mesi.isEmpty && vuoto.mediaSpese == nil && vuoto.categorie.isEmpty)
        print("Riepiloghi.autoverifica OK")
    }
}
#endif
