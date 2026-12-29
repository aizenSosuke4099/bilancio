import Foundation
import SwiftData

/// Da dove arriva un versamento al fondo pensione (`Operazione.natura`): decide se si può dedurre.
enum NaturaVersamento: String, CaseIterable, Identifiable {
    case volontario = "", bustaPaga, tfr
    var id: String { rawValue }
    var etichetta: String {
        switch self {
        case .volontario: String(localized: "Versato da te")
        case .bustaPaga: String(localized: "Dalla busta paga")
        case .tfr: String(localized: "TFR")
        }
    }
}

extension Operazione {
    /// Il denaro è uscito ma il prezzo di quel giorno non è ancora arrivato: fino ad allora l'operazione vale quanto è costata.
    var inAttesaDelPrezzo: Bool { (tipo == .acquisto || tipo == .vendita) && quote == 0 && importo > 0 }
    /// Collegata solo per memoria: il movimento era già nella situazione iniziale (vedi `PAC.registra`).
    var soloMemoria: Bool { movimento != nil && importo == 0 && quote == 0 }
}

extension PersistentModel {
    /// Falso dopo un'eliminazione: leggere un oggetto che non c'è più chiude l'app, e una schermata può ridisegnarsi mentre si chiude.
    var esiste: Bool { !isDeleted && modelContext != nil }

    /// Scrive solo se cambia. Per SwiftData anche lo stesso valore, riscritto, è una modifica: a ogni apertura si salverebbe per niente, e ogni
    /// salvataggio fa ricalcolare le pagine aperte.
    func aggiorna<V: Equatable>(_ campo: ReferenceWritableKeyPath<Self, V>, a nuovo: V) { if self[keyPath: campo] != nuovo { self[keyPath: campo] = nuovo } }
}

/// Calcoli su una posizione di investimento. Valute: lo strumento ha la sua (es. CHF per un fondo svizzero),
/// i totali sono in EUR usando l'ultimo cambio salvato in UserDefaults ("cambio.CHF").
enum Portafoglio {

    // MARK: Quote e versato

    /// Quote possedute (acquisti − vendite).
    static func quote(_ operazioni: [Operazione]) -> Double {
        operazioni.reduce(0) { $0 + ($1.tipo == .acquisto ? $1.quote : $1.tipo == .vendita ? -$1.quote : 0) }
    }
    static func quote(_ s: Strumento) -> Double { quote(s.operazioni) }

    /// Capitale versato netto in EUR (acquisti/versamenti + commissioni − quanto incassato da vendite e prelievi,
    /// tolte le loro commissioni), al cambio storico. È l'unica regola: vale per uno strumento, un mese o un anno.
    static func versatoEUR(_ operazioni: [Operazione]) -> Double {
        operazioni.reduce(0) { acc, op in
            if op.tipo.entraCapitale { return acc + (op.importo + op.commissioni) * op.cambioEUR }
            if op.tipo.esceCapitale { return acc - (op.importo - op.commissioni) * op.cambioEUR }
            if op.tipo == .commissione { return acc + op.importo * op.cambioEUR }
            return acc
        }
    }

    /// Prezzo medio di carico delle quote ancora possedute (valuta strumento): una vendita toglie quote al loro costo medio.
    static func prezzoMedio(_ s: Strumento) -> Double? {
        var quote = 0.0, costo = 0.0
        // nello stesso giorno prima gli acquisti: non si vende ciò che non si è ancora comprato
        for op in s.operazioni.sorted(by: { ($0.data, $0.tipo == .vendita ? 1 : 0) < ($1.data, $1.tipo == .vendita ? 1 : 0) }) where !op.inAttesaDelPrezzo {
            if op.tipo == .acquisto {
                costo += op.importo + op.commissioni
                quote += op.quote
            } else if op.tipo == .vendita, quote > 0 {
                let vendute = min(op.quote, quote)
                costo -= costo / quote * vendute
                quote -= vendute
            }
        }
        return quote > 1e-9 ? costo / quote : nil
    }

    /// L'operazione «Situazione iniziale» creata aggiungendo lo strumento riassume gli anni passati:
    /// non è un versamento di quest'anno, né un guadagno.
    static func èSituazioneIniziale(_ op: Operazione) -> Bool { noteSituazione.contains(op.nota) }
    private static let noteSituazione: Set<String> = ["Situazione iniziale", "Starting position", String(localized: "Situazione iniziale")]
    static func situazioneIniziale(_ s: Strumento) -> Operazione? { s.operazioni.first(where: èSituazioneIniziale) }

    // MARK: Valore

    /// Valore attuale nella valuta dello strumento.
    static func valore(_ s: Strumento) -> Double { Storia(s).valoreOggi }
    static func valoreEUR(_ s: Strumento) -> Double { Storia(s).valoreOggiEUR }

    // MARK: Nel tempo

    /// Operazioni e valutazioni di uno strumento, lette dal database una volta sola: tutti i suoi numeri escono da qui. Rileggerle per
    /// ognuno di 60 mesi bloccherebbe la schermata (con dieci strumenti, quasi un secondo).
    struct Storia {
        /// Un'operazione con i segni già a posto: più se entra, meno se esce. `capitale` è nella valuta dello strumento.
        private struct Voce { let data: Date; let quote, versato, capitale, incassato: Double; let sospesa, vendita: Bool }
        private let voci: [Voce]
        private let valutazioni: [(data: Date, valore: Double)]
        private let ticker: String?
        /// Ultimo prezzo di uno strumento quotato; nil se il valore si scrive a mano o il prezzo non è mai arrivato.
        private let prezzo: Double?
        private let quotato: Bool
        /// Per le obbligazioni il prezzo è in % del nominale.
        private let divisore: Double
        private let valuta: String
        private let cambio: Double
        /// Fine del giorno della «Situazione iniziale».
        private let inizio: Date
        /// Prima data conosciuta.
        let primo: Date?

        init(_ s: Strumento) {
            let operazioni = s.operazioni
            voci = operazioni.map { op in
                let segno = op.tipo.entraCapitale ? 1.0 : op.tipo.esceCapitale ? -1 : 0
                return Voce(data: op.data, quote: op.tipo == .acquisto || op.tipo == .vendita ? op.quote * segno : 0, versato: versatoEUR([op]), capitale: op.importo * segno,
                            incassato: op.tipo == .dividendo || op.tipo == .cedola ? (op.importo - op.commissioni) * op.cambioEUR : 0,
                            sospesa: op.inAttesaDelPrezzo, vendita: op.tipo == .vendita)
            }
            valutazioni = s.valutazioni.map { ($0.data, $0.valore) }
            ticker = s.ticker
            quotato = !s.valoreManuale
            prezzo = quotato ? s.ultimoPrezzo : nil
            divisore = s.tipo == .obbligazione ? 100 : 1
            valuta = s.valuta
            cambio = Portafoglio.cambio(valuta)
            inizio = operazioni.first(where: èSituazioneIniziale).map { calendario.startOfDay(for: $0.data).aggiungendo(giorni: 1) } ?? .distantPast
            primo = (voci.map(\.data) + valutazioni.map(\.data)).min()
        }

        // MARK: oggi

        /// Nella valuta dello strumento.
        var valoreOggi: Double { prezzo.map { valore(al: $0, prima: .distantFuture) } ?? stima(prima: .distantFuture) }
        var valoreOggiEUR: Double { valoreOggi * cambio }
        var versato: Double { voci.reduce(0) { $0 + $1.versato } }
        /// Tutto ciò che è stato messo (acquisti, versamenti, commissioni) senza togliere le vendite: è il denominatore del
        /// rendimento. Col versato netto, dopo una vendita la percentuale esploderebbe.
        var investito: Double { voci.reduce(0) { $1.capitale < 0 ? $0 : $0 + $1.versato } }
        /// Dividendi e cedole incassati, al netto delle commissioni: fanno parte del guadagno.
        var incassato: Double { voci.reduce(0) { $0 + $1.incassato } }
        func incassato(anno: Int) -> Double { voci.reduce(0) { $1.incassato != 0 && $1.data.anno == anno ? $0 + $1.incassato : $0 } }
        /// Valore di oggi + dividendi e cedole incassati − capitale versato netto.
        var guadagno: Double { valoreOggiEUR - versato + incassato }
        var rendimento: Double { investito > 0 ? guadagno / investito : 0 }

        // MARK: nel tempo

        private func somma(_ campo: KeyPath<Voce, Double>, prima fine: Date) -> Double { voci.reduce(0) { $1.data < fine ? $0 + $1[keyPath: campo] : $0 } }

        /// Quote al prezzo dato, più gli acquisti che aspettano ancora il loro prezzo.
        func valore(al prezzo: Double, prima fine: Date) -> Double {
            somma(\.quote, prima: fine) * prezzo / divisore + voci.reduce(0) { $1.sospesa && $1.data < fine ? $0 + $1.capitale : $0 }
        }

        /// Senza un prezzo: l'ultima valutazione più i versamenti venuti dopo; se non ce n'è nessuna, il versato.
        func stima(prima fine: Date, cambio allora: Double? = nil) -> Double {
            if voci.contains(where: { $0.vendita && $0.data < fine }), abs(somma(\.quote, prima: fine)) < 1e-9 { return max(0, valore(al: 0, prima: fine)) }   // venduto tutto
            guard let v = valutazioni.filter({ $0.data < fine }).max(by: { $0.data < $1.data }) else { return max(0, somma(\.versato, prima: fine) / (allora ?? cambio)) }
            return max(0, voci.reduce(v.valore) { $1.data > v.data && $1.data < fine ? $0 + $1.capitale : $0 })
        }

        /// Valore e versato in euro alla fine di un mese passato: le quote di allora al prezzo e al cambio di allora.
        /// Prima della «Situazione iniziale» lo strumento c'era già: vale quanto quel giorno, così aggiungerlo non sembra un guadagno.
        /// `stimata`: manca il prezzo di allora di uno strumento quotato.
        func posizione(aFine mese: Date, oggi: Date = Date()) -> (valore: Double, versato: Double, stimata: Bool) {
            let fine = max(mese.inizioMeseSuccessivo, inizio), versato = somma(\.versato, prima: fine)
            let cambio = Prezzi.cambio(valuta, aFine: fine.aggiungendo(giorni: -1), oggi: oggi)
            guard quotato, inizio < fine, somma(\.quote, prima: fine) > 1e-9 else { return (stima(prima: fine, cambio: cambio) * cambio, versato, false) }
            guard let prezzo = ticker.flatMap({ Prezzi.chiusuraMensile($0, mese) }) else { return (stima(prima: fine, cambio: cambio) * cambio, versato, true) }
            return (valore(al: prezzo, prima: fine) * cambio, versato, false)
        }
    }

    struct Punto: Identifiable {
        /// Primo giorno del mese: i valori sono quelli a fine mese (oggi per il mese in corso).
        let mese: Date
        let valore: Double
        let versato: Double
        var id: Date { mese }
    }

    /// Tutto il portafoglio alla fine di ogni mese, compresi i versamenti ancora da assegnare. È l'unica fonte per il grafico degli
    /// investimenti e per il patrimonio. Dove manca il prezzo di allora vale la fotografia salvata quel mese, più gli strumenti che
    /// l'app non conosceva ancora.
    // ponytail: se una fotografia serve davvero, un addebito arrivato dalla banca dopo la fine del mese lì manca
    static func andamento(mesi: [Date], in context: ModelContext, oggi: Date = Date()) -> [Punto] {
        let tutti = (try? context.fetch(FetchDescriptor<Strumento>())) ?? []
        let storie = tutti.map { (strumento: $0, storia: Storia($0)) }
        let attivi = storie.filter { !$0.strumento.archiviato }.map(\.storia)
        let passati = storie.filter { !$0.strumento.archiviato || $0.storia.valoreOggi < 0.01 }   // venduti e poi archiviati: prima c'erano
        let sospesi = PAC.daAssegnare(in: context)
        let fotografie = Dictionary(((try? context.fetch(FetchDescriptor<SnapshotPatrimonio>())) ?? []).map { ($0.mese.inizioMese, $0) },
                                    uniquingKeysWith: { a, b in a.aggiornatoIl > b.aggiornatoIl ? a : b })
        return mesi.map { mese in
            if mese >= oggi.inizioMese {
                let daAssegnare = sospesi.reduce(0) { $0 + $1.importo() }
                return Punto(mese: mese, valore: attivi.reduce(daAssegnare) { $0 + $1.valoreOggiEUR }, versato: attivi.reduce(daAssegnare) { $0 + $1.versato })
            }
            let fine = mese.inizioMeseSuccessivo
            let daAssegnare = sospesi.reduce(0) { $0 + $1.importo(prima: fine) }
            let posizioni = passati.map { (strumento: $0.strumento, posizione: $0.storia.posizione(aFine: mese, oggi: oggi)) }.filter { !$0.strumento.archiviato || $0.posizione.valore > 0 }
            var valore = posizioni.reduce(daAssegnare) { $0 + $1.posizione.valore }
            if posizioni.contains(where: \.posizione.stimata), let f = fotografie[mese] {
                let sconosciuti = posizioni.filter { $0.strumento.creatoIl > f.aggiornatoIl || (situazioneIniziale($0.strumento)?.data ?? .distantPast) >= fine }
                valore = sconosciuti.reduce(f.investimenti) { $0 + $1.posizione.valore }
            }
            return Punto(mese: mese, valore: valore, versato: posizioni.reduce(daAssegnare) { $0 + $1.posizione.versato })
        }
    }

    // MARK: Fondo pensione

    /// Massimo che si può dedurre in un anno per la previdenza complementare, tutti i fondi insieme. La cifra sta nelle regole del 730.
    static func limiteDeducibile(anno: Int) -> Double { Fisco.limiteFondoPensione(anno: anno) }

    struct Deducibilita {
        let anno: Int
        /// Versati di tasca propria: si deducono nel 730.
        var daTe = 0.0
        /// Passati dalla busta paga (del lavoratore e del datore): già dedotti, ma consumano il limite.
        var bustaPaga = 0.0
        /// Il TFR non si deduce e non consuma il limite.
        var tfr = 0.0
        var limite: Double { Portafoglio.limiteDeducibile(anno: anno) }
        var residuo: Double { max(0, limite - daTe - bustaPaga) }
        var nel730: Double { min(daTe, max(0, limite - bustaPaga)) }
    }

    /// Versamenti di un anno ai fondi pensione italiani, divisi per come contano nel 730.
    static func deducibilita(anno: Int, in context: ModelContext) -> Deducibilita {
        var d = Deducibilita(anno: anno)
        let fondi = (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { $0.fondoPensioneItaliano }))) ?? []
        for op in fondi.flatMap(\.operazioni) where op.tipo.entraCapitale && op.data.anno == anno && !èSituazioneIniziale(op) {
            let euro = versatoEUR([op])
            switch NaturaVersamento(rawValue: op.natura) ?? .volontario {
            case .volontario: d.daTe += euro
            case .bustaPaga: d.bustaPaga += euro
            case .tfr: d.tfr += euro
            }
        }
        return d
    }

    // MARK: Quote vere

    /// Porta le quote a quelle che si leggono sulla piattaforma; il versato non cambia. Se ci sono acquisti (o vendite) senza prezzo
    /// la differenza è la loro, altrimenti diventa un'operazione a importo zero.
    static func riallinea(_ s: Strumento, a reali: Double, in context: ModelContext) {
        let differenza = reali - quote(s)
        guard abs(differenza) > 1e-9 else { return }
        let tipo: TipoOperazione = differenza > 0 ? .acquisto : .vendita
        let sospese = s.operazioni.filter { $0.inAttesaDelPrezzo && $0.tipo == tipo }
        let costo = sospese.reduce(0) { $0 + $1.importo }
        if costo > 0 {
            for op in sospese {
                op.quote = abs(differenza) * op.importo / costo
                op.prezzo = op.importo / op.quote * (s.tipo == .obbligazione ? 100 : 1)
            }
            return
        }
        let op = Operazione(data: Date(), tipo: tipo, quote: abs(differenza), prezzo: 0, importo: 0, cambioEUR: cambio(s.valuta))
        op.nota = String(localized: "Riallineamento")
        context.insert(op)
        op.strumento = s
    }

    // MARK: Avvisi

    /// Cosa non va negli investimenti: prezzi fermi, valori che l'utente non scrive da più di un mese, cambi che mancano, versamenti che nessuno
    /// ha saputo assegnare.
    static func avvisi(in context: ModelContext, oggi: Date = Date()) -> [Avviso] {
        var a: [Avviso] = []
        let strumenti = (try? context.fetch(FetchDescriptor<Strumento>())) ?? [], fermi = Prezzi.fermi(strumenti, oggi: oggi)
        if !fermi.isEmpty { a.append(Avviso(id: "prezzi-fermi", gravita: .problema, icona: "clock.badge.exclamationmark", testo: testoFermi(fermi), destinazione: .investimenti)) }
        // un fondo pensione, una gestione: quanto valgono lo sa solo la piattaforma
        let vecchi = strumenti.filter { $0.valoreManuale && !$0.archiviato && valore($0) != 0 }.compactMap { s in s.valutazioni.map(\.data).max().map { (s, $0) } }
            .filter { Abbinamento.giorni(da: $0.1, a: oggi) > 35 }.sorted { $0.1 < $1.1 }
        if let (s, dal) = vecchi.first {
            a.append(Avviso(id: "valori-fermi-\(ISTAT.chiaveMese(oggi))", gravita: .daGuardare, icona: "pencil.and.list.clipboard",
                            testo: vecchi.count == 1 ? String(localized: "\(nomeBreve(s)): il valore è del \(dal.giornoMese). Aggiornalo.").eliso
                                                     : String(localized: "\(vecchi.count) investimenti da aggiornare: il più vecchio è fermo al \(dal.giornoMese).").eliso, destinazione: .investimenti))
        }
        for valuta in Prezzi.cambiMancanti(in: context) {
            a.append(Avviso(id: "cambio-\(valuta)", gravita: .problema, icona: "eurosign.arrow.circlepath",
                            testo: String(localized: "Manca il cambio \(valuta): per ora gli importi in \(valuta) contano come euro. Riprovo da solo."), destinazione: .investimenti))
        }
        let sospesi = PAC.daAssegnare(in: context)
        if !sospesi.isEmpty {
            a.append(Avviso(id: "versamenti-da-assegnare", gravita: .daGuardare, icona: "tray.and.arrow.down", testo: testoDaAssegnare(sospesi), destinazione: .investimenti))
        }
        return a
    }

    /// `fermi`: dal più vecchio (`Prezzi.fermi`), almeno uno.
    static func testoFermi(_ fermi: [Strumento]) -> String {
        guard let dal = fermi[0].ultimoPrezzoData?.giornoMese else { return String(localized: "Manca il prezzo di \(nomeBreve(fermi[0]))") }
        return (fermi.count == 1 ? String(localized: "Prezzo fermo dal \(dal): \(nomeBreve(fermi[0]))") : String(localized: "\(fermi.count) prezzi fermi dal \(dal)")).eliso
    }

    static func testoDaAssegnare(_ sospesi: [PAC.DaAssegnare]) -> String {
        let n = sospesi.reduce(0) { $0 + $1.movimenti.count }, totale = sospesi.reduce(0) { $0 + $1.importo() }
        if totale < 0 { return String(localized: "Da quale strumento arrivano \((-totale).euroTondo)?") }   // una vendita o un ritiro
        return n == 1 ? String(localized: "1 investimento da assegnare: \(totale.euroTondo)") : String(localized: "\(n) investimenti da assegnare: \(totale.euroTondo)")
    }

    /// "Vanguard FTSE All-World UCITS ETF (Acc)" → "Vanguard FTSE All-World": in un elenco le sigle uguali per tutti tolgono posto al nome.
    static func nomeBreve(_ s: Strumento) -> String {
        let parole = s.nome.split(separator: " ").filter { !["ucits", "etf", "etc", "(acc)", "(dist)", "acc", "dist", "usd", "eur", "accumulation", "accumulating", "distributing"].contains($0.lowercased()) }
        return parole.isEmpty ? s.nome : parole.joined(separator: " ")
    }

    // MARK: Cambi

    /// Ultimo cambio noto: 1 unità di `valuta` = x EUR.
    static func cambio(_ valuta: String) -> Double { cambioNoto(valuta) ?? 1 }

    /// nil se il cambio non è mai stato scaricato.
    static func cambioNoto(_ valuta: String) -> Double? {
        if valuta == "EUR" { return 1 }
        let v = UserDefaults.standard.double(forKey: "cambio.\(valuta)")
        return v > 0 ? v : nil
    }

    static func salvaCambio(_ valuta: String, _ valore: Double) {
        UserDefaults.standard.set(valore, forKey: "cambio.\(valuta)")
        UserDefaults.standard.set(Date(), forKey: "cambioDel.\(valuta)")
    }
    static func cambioDel(_ valuta: String) -> Date? { UserDefaults.standard.object(forKey: "cambioDel.\(valuta)") as? Date }

    /// Un conto dove i soldi aspettano di essere investiti.
    static func èBroker(_ c: Conto) -> Bool {
        let nome = Classificatore.chiave(c.nome + " " + c.istituto)
        return c.tipo != .carta && piattaformeNote.contains { nome.contains(Classificatore.chiave($0)) }
    }

    /// Piattaforme proposte quando si aggiunge uno strumento.
    static let piattaformeNote = ["BG Saxo", "Degiro", "Directa", "eToro", "Fineco", "Interactive Brokers", "Moneyfarm", "Scalable Capital", "Trade Republic", "Trading 212", "XTB"]
}

#if DEBUG
extension Portafoglio {
    static func versatoEUR(_ s: Strumento) -> Double { versatoEUR(s.operazioni) }

    /// Vendite, carico, dividendi, patrimonio nel tempo, fondo pensione, avvisi.
    @MainActor static func autoverifica() {
        var ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        func nuovo() { ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))) }
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
        func circa(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
        func strumento(_ ops: [(TipoOperazione, Double, Double)], prezzo: Double) -> Strumento {
            let s = Strumento(nome: "Prova", isin: "", tipo: .etf, piattaforma: "Prova", valuta: "EUR")
            ctx.insert(s)
            for (i, o) in ops.enumerated() {
                let op = Operazione(data: Date().aggiungendo(giorni: i - 10), tipo: o.0, quote: o.1, prezzo: o.1 > 0 ? o.2 / o.1 : 0, importo: o.2, cambioEUR: 1)
                ctx.insert(op)
                op.strumento = s
            }
            s.ultimoPrezzo = prezzo
            return s
        }
        // compro 10 quote per 1.000 €, il prezzo sale a 150, ne vendo 5 per 750 €: guadagno 500 € su 1.000 investiti (non +200%)
        let a = strumento([(.acquisto, 10, 1000), (.vendita, 5, 750)], prezzo: 150)
        assert(circa(Storia(a).guadagno, 500) && circa(Storia(a).rendimento, 0.5) && circa(versatoEUR(a), 250), "vendita parziale: \(Storia(a).rendimento)")
        // vendo tutto e ricompro: il carico medio è quello del riacquisto
        let b = strumento([(.acquisto, 10, 1000), (.vendita, 10, 1200), (.acquisto, 10, 1300)], prezzo: 130)
        assert(circa(prezzoMedio(b) ?? 0, 130), "carico medio: \(String(describing: prezzoMedio(b)))")
        // un dividendo è guadagno
        let c = strumento([(.acquisto, 10, 1000), (.dividendo, 0, 50)], prezzo: 100)
        assert(circa(Storia(c).guadagno, 50), "dividendo: \(Storia(c).guadagno)")

        // MARK: patrimonio nel tempo (oggi = 20 marzo 2027)
        let oggi = g(2027, 3, 20), dicembre = g(2026, 12, 1), gennaio = g(2027, 1, 1), febbraio = g(2027, 2, 1), marzo = g(2027, 3, 1)
        nuovo()
        func conto(_ nome: String, _ saldo: Double, valuta: String = "EUR") -> Conto {
            let c = Conto(nome: nome, tipo: .corrente)
            c.saldoBanca = saldo
            c.valuta = valuta
            ctx.insert(c)
            return c
        }
        @discardableResult
        func movimento(_ data: Date, _ importo: Double, _ tipo: TipoMovimento, _ conto: Conto, _ titolo: String = "x") -> Movimento {
            let m = Movimento(data: data, importo: importo, tipo: tipo, titolo: titolo, origine: .banca, stato: .confermato, conto: conto)
            Contabilita.imposta(m, importoInValuta: importo, valuta: conto.valuta)
            m.idEsterno = UUID().uuidString
            ctx.insert(m)
            return m
        }
        func totali(_ mesi: [Date]) -> [Double] { CalcoliDashboard.patrimonio(mesi: mesi, in: ctx, oggi: oggi).map { $0.totale.centesimi } }
        // senza conti né strumenti non si fotografa nulla; una fotografia vuota già salvata si toglie
        Contabilita.aggiornaSnapshot(in: ctx, oggi: g(2026, 12, 30))
        assert(try! ctx.fetchCount(FetchDescriptor<SnapshotPatrimonio>()) == 0, "fotografia senza niente da fotografare")
        // app aperta a dicembre con una fotografia a zero (vecchia versione); a gennaio arrivano una banca e un ETF che c'erano già
        let vuota = SnapshotPatrimonio(mese: dicembre, liquidita: 0, investimenti: 0)
        vuota.aggiornatoIl = g(2026, 12, 30)
        ctx.insert(vuota)
        let banca = conto("Banca", 5300)
        movimento(g(2027, 1, 15), -862, .spesa, banca)
        let etf = Strumento(nome: "ETF", isin: "", tipo: .etf, piattaforma: "Broker")
        ctx.insert(etf)
        etf.ticker = "PROVA-ETF"
        etf.creatoIl = g(2027, 1, 10)
        etf.ultimoPrezzo = 120
        let iniziale = Operazione(data: g(2027, 1, 10), tipo: .acquisto, quote: 100, prezzo: 100, importo: 10_000)
        iniziale.nota = "Situazione iniziale"
        ctx.insert(iniziale)
        iniziale.strumento = etf
        let allora = Valutazione(data: g(2027, 1, 10), valore: 12_000)
        ctx.insert(allora)
        allora.strumento = etf
        assert(totali([dicembre, gennaio, marzo]) == [18_162, 17_300, 17_300], "ciò che c'era già non è un guadagno: \(totali([dicembre, gennaio, marzo]))")
        // i prezzi di fine mese scaricati contano, per il patrimonio come per il grafico degli investimenti
        Prezzi.storici["PROVA-ETF"] = [.init(data: gennaio.inizioMese, prezzo: 118), .init(data: febbraio.inizioMese, prezzo: 125)]
        defer { Prezzi.storici["PROVA-ETF"] = nil }
        assert(andamento(mesi: [dicembre, gennaio, febbraio, marzo].map(\.inizioMese), in: ctx, oggi: oggi).map(\.valore) == [12_000, 11_800, 12_500, 12_000])
        // una seconda banca collegata a marzo c'era anche prima: niente buchi nel grafico
        let seconda = conto("Seconda", 8000)
        assert(totali([dicembre, gennaio, febbraio, marzo]) == [26_162, 25_100, 25_800, 25_300], "\(totali([dicembre, gennaio, febbraio, marzo]))")
        // conto chiuso e archiviato: i soldi passati sull'altro conto c'erano già
        let chiuso = conto("Chiuso", 0)
        movimento(g(2027, 2, 10), -3000, .giroconto, chiuso)
        movimento(g(2027, 2, 10), 3000, .giroconto, seconda)
        chiuso.archiviato = true
        assert(totali([dicembre, gennaio, febbraio, marzo]) == [26_162, 25_100, 25_800, 25_300], "conto archiviato: \(totali([gennaio, febbraio]))")
        // il saldo di un conto a una data torna con la somma di tutti; uno scontrino che la banca non ha ancora visto non sposta il passato
        let sospeso = Movimento(data: g(2027, 3, 19), importo: -20, tipo: .spesa, titolo: "Bar", origine: .scontrino, stato: .daConfermare, conto: banca)
        ctx.insert(sospeso)
        assert(Contabilita.saldo(banca, al: g(2027, 1, 14)) == 6162 && Contabilita.saldo(banca, al: g(2027, 1, 15)) == 5300 && Contabilita.saldo(chiuso, al: g(2027, 2, 9)) == 3000)
        assert(Contabilita.liquidita(aFine: [gennaio], in: ctx, oggi: oggi)[0] == [banca, seconda, chiuso].reduce(0) { $0 + Contabilita.saldo($1, al: g(2027, 1, 31)) })
        // conto in franchi aperto a febbraio: a gennaio valeva zero, non la differenza tra due cambi
        let cambioPrima = UserDefaults.standard.double(forKey: "cambio.CHF")
        defer { UserDefaults.standard.set(cambioPrima, forKey: "cambio.CHF") }
        salvaCambio("CHF", 1.10)
        let svizzero = conto("Svizzero", 3000, valuta: "CHF")
        movimento(g(2027, 2, 5), 3000, .giroconto, svizzero).importo = 3150
        assert(Contabilita.saldo(svizzero, al: g(2027, 1, 31)) == 0 && circa(Contabilita.liquidita(aFine: [febbraio], in: ctx, oggi: oggi)[0], 25_800 - 12_500 + 3300))
        // saputo il cambio di fine febbraio, i franchi di allora valgono quello, sul conto e in un fondo; quelli di oggi il cambio di oggi
        Prezzi.storici[Prezzi.storicoCambi("CHF")] = [.init(data: febbraio.inizioMese, prezzo: 1.05)]
        defer { Prezzi.storici[Prezzi.storicoCambi("CHF")] = nil }
        assert(circa(Contabilita.liquidita(aFine: [febbraio], in: ctx, oggi: oggi)[0], 25_800 - 12_500 + 3150) && circa(Contabilita.liquidita(aFine: [marzo], in: ctx, oggi: oggi)[0], Contabilita.liquidita(in: ctx)))
        let inFranchi = Strumento(nome: "Fondo in franchi", isin: "", tipo: .fondo, piattaforma: "Svizzera")
        inFranchi.valuta = "CHF"
        ctx.insert(inFranchi)
        let suoValore = Valutazione(data: g(2027, 2, 20), valore: 1000)
        ctx.insert(suoValore)
        suoValore.strumento = inFranchi
        assert(circa(Storia(inFranchi).posizione(aFine: febbraio, oggi: oggi).valore, 1050) && circa(valoreEUR(inFranchi), 1100))
        ctx.delete(inFranchi)
        // versato uguale ovunque anche con una vendita e la sua commissione
        for (tipo, importo, commissione) in [(TipoOperazione.acquisto, 1000.0, 0.0), (.vendita, 500, 10)] {
            let op = Operazione(data: g(2027, 2, 15), tipo: tipo, quote: importo / 100, prezzo: 100, importo: importo, commissioni: commissione)
            ctx.insert(op)
            op.strumento = etf
        }
        assert(versatoEUR(etf) == 10_510 && andamento(mesi: [febbraio.inizioMese], in: ctx, oggi: oggi)[0].versato == 10_510)
        // strumento quotato senza prezzi scaricati: vale la fotografia di quel mese, più ciò che allora l'app non conosceva
        Prezzi.storici["PROVA-ETF"] = []
        let foto = SnapshotPatrimonio(mese: febbraio.inizioMese, liquidita: 0, investimenti: 13_333)
        foto.aggiornatoIl = g(2027, 2, 27)
        ctx.insert(foto)
        let nuovoFondo = Strumento(nome: "Fondo", isin: "", tipo: .fondo, piattaforma: "Altra")
        nuovoFondo.creatoIl = g(2027, 3, 2)
        ctx.insert(nuovoFondo)
        let valutazione = Valutazione(data: g(2027, 3, 2), valore: 700), inizioFondo = Operazione(data: g(2027, 3, 2), tipo: .versamento, quote: 0, prezzo: 0, importo: 600)
        inizioFondo.nota = "Situazione iniziale"
        ctx.insert(valutazione); ctx.insert(inizioFondo)
        valutazione.strumento = nuovoFondo; inizioFondo.strumento = nuovoFondo
        assert(andamento(mesi: [febbraio.inizioMese], in: ctx, oggi: oggi)[0].valore == 14_033, "fotografia: \(andamento(mesi: [febbraio.inizioMese], in: ctx, oggi: oggi)[0].valore)")

        // MARK: fondo pensione
        assert(limiteDeducibile(anno: 2025) == 5_164.57 && limiteDeducibile(anno: 2026) == 5_300 && limiteDeducibile(anno: 2027) == 5_300)
        nuovo()
        let fondo = Strumento(nome: "Fondo pensione", isin: "", tipo: .fondoPensione, piattaforma: "Fondo")
        fondo.fondoPensioneItaliano = true
        ctx.insert(fondo)
        for (importo, natura, nota) in [(4000.0, "", "Situazione iniziale"), (1200, "", ""), (1500, "bustaPaga", ""), (2560, "tfr", "")] {
            let op = Operazione(data: g(2027, 2, 1), tipo: .versamento, quote: 0, prezzo: 0, importo: importo)
            op.natura = natura; op.nota = nota
            ctx.insert(op)
            op.strumento = fondo
        }
        let d = deducibilita(anno: 2027, in: ctx)
        assert(d.daTe == 1200 && d.bustaPaga == 1500 && d.tfr == 2560 && d.residuo == 2600 && d.nel730 == 1200, "TFR contato come deducibile: \(d)")
        assert(deducibilita(anno: 2026, in: ctx).residuo == 5_300)

        // MARK: avvisi
        for s in (try? ctx.fetch(FetchDescriptor<Strumento>())) ?? [] { s.archiviato = true }
        assert(avvisi(in: ctx).isEmpty)
        let fermo = Strumento(nome: "Vanguard FTSE All-World UCITS ETF (Acc)", isin: "", tipo: .etf, piattaforma: "Broker")
        ctx.insert(fermo)
        fermo.ticker = "PROVA-FERMO"
        fermo.ultimoPrezzo = 100
        fermo.ultimoPrezzoData = Date().aggiungendo(giorni: -9)
        assert(avvisi(in: ctx).isEmpty, "senza quote il prezzo non interessa")
        let quota = Operazione(data: g(2027, 1, 1), tipo: .acquisto, quote: 1, prezzo: 100, importo: 100)
        ctx.insert(quota)
        quota.strumento = fermo
        assert(avvisi(in: ctx).map(\.id) == ["prezzi-fermi"] && avvisi(in: ctx)[0].gravita == .problema && avvisi(in: ctx)[0].testo.contains("Vanguard FTSE All-World"))
        fermo.ultimoPrezzoData = Date().aggiungendo(giorni: -5)
        assert(avvisi(in: ctx).isEmpty)
        fermo.valuta = "ISK"   // valuta di cui non è mai stato scaricato il cambio
        assert(avvisi(in: ctx).map(\.id) == ["cambio-ISK"])
        fermo.archiviato = true
        // un fondo pensione di cui l'utente non scrive il valore da più di un mese
        let gestione = Strumento(nome: "Gestione", isin: "", tipo: .fondoPensione, piattaforma: "Broker")
        ctx.insert(gestione)
        func scrivi(_ quanto: Double, _ giorniFa: Int) {
            let v = Valutazione(data: Date().aggiungendo(giorni: -giorniFa), valore: quanto)
            ctx.insert(v)
            v.strumento = gestione
        }
        assert(avvisi(in: ctx).isEmpty, "mai scritto: non c'è niente da aggiornare")
        scrivi(900, 80); scrivi(1_000, 36)
        assert(avvisi(in: ctx).map(\.gravita) == [.daGuardare] && avvisi(in: ctx)[0].testo.hasPrefix("Gestione"), "\(avvisi(in: ctx))")
        scrivi(1_010, 2)
        assert(avvisi(in: ctx).isEmpty)
        print("Portafoglio.autoverifica OK")
    }
}
#endif
