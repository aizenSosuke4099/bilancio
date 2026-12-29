import Foundation
import SwiftData

/// Le autoverifiche guardano una funzione alla volta: qui si guarda che i conti tornino alla fine di tutto il giro, con una banca finta.
enum ProvaBanche {
    private struct Voce { let giorno: Date, importo: Double, testo: String }

    static func esegui() async {
        let pausa = EnableBanking.pausa, problemi = Sincronizzazione.problemi
        EnableBanking.pausa = .zero
        defer { EnableBanking.pausa = pausa; EnableBanking.finta = nil; Sincronizzazione.problemi = problemi }
        await mesi()
        await storico()
        await dallaPrimaVersione()
        await senzaNovita()
    }

    /// Ogni salvataggio fa ricalcolare le pagine aperte: riaprire l'app quando non c'è niente di nuovo non ne deve fare nemmeno uno.
    private static func senzaNovita() async {
        let b = BancoDiProva(), conto = b.conto("Banca"), oggi = Date()
        b.contanti.saldoInizialeData = oggi.aggiungendo(mesi: -8)
        for m in 1...6 {
            for (importo, testo) in [(-12.99, "NETFLIX.COM"), (1_800, "ACCREDITO STIPENDIO ACME SPA"), (-100, "PRELIEVO BANCOMAT")] { b.arriva(oggi.aggiungendo(mesi: -m), importo, testo, conto) }
        }
        let farmaci = b.arriva(oggi.aggiungendo(giorni: -40), -30, "PAGAMENTO POS FARMACIA CENTRALE", conto)
        Fisco.importa([DocumentoTS(id: "1", pagamento: calendario.startOfDay(for: farmaci.data), numero: "1", erogatore: "FARMACIA CENTRALE", partitaIva: "", tracciato: true, totale: 30,
                                   voci: [.init(tipo: "FC - Farmaco", importo: 30)])], in: b.ctx)
        var salvataggi = 0
        let ascolto = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: b.ctx, queue: nil) { _ in salvataggi += 1 }
        defer { NotificationCenter.default.removeObserver(ascolto) }
        for _ in 1...2 {
            salvataggi = 0
            GeneratoreRicorrenze.genera(in: b.ctx)
            await Automatismi.esegui(in: b.ctx)
            Contabilita.aggiornaSnapshot(in: b.ctx)
            try! b.ctx.save()
        }
        let fissi = (try? b.ctx.fetchCount(FetchDescriptor<Ricorrenza>())) ?? 0
        precondition(salvataggi == 0 && fissi == 2 && farmaci.voceFiscale == "sanitarie", "\(salvataggi) salvataggi, \(fissi) pagamenti fissi, \(farmaci.voceFiscale)")
        print("ProvaBanche OK: riaprire senza novità non salva niente")
    }

    /// Dal database vuoto a febbraio: banca, scontrini, due estratti della carta, contanti. I totali attesi sono scritti a mano.
    private static func mesi() async {
        let b = BancoDiProva(), ctx = b.ctx
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { BancoDiProva.giorno(a, m, d) }
        b.contanti.saldoInizialeData = g(2027, 1, 1).addingTimeInterval(-1)   // l'app si comincia a usare il 1° gennaio
        var movimenti = [Voce(giorno: g(2026, 11, 3), importo: -150, testo: "PRELIEVO BANCOMAT"), Voce(giorno: g(2026, 12, 27), importo: 1_800, testo: "ACCREDITO STIPENDIO ACME SPA"),
                         Voce(giorno: g(2027, 1, 4), importo: -125.44, testo: "ADDEBITO SDD NEXI PAYMENTS SPA"), Voce(giorno: g(2027, 1, 5), importo: -100, testo: "PRELIEVO BANCOMAT"),
                         Voce(giorno: g(2027, 1, 9), importo: -40, testo: "PAGAMENTO POS ESSELUNGA MILANO")]
        EnableBanking.finta = { percorso, _ in
            if percorso.hasSuffix("balances") { return (200, #"{"balances":[{"balance_type":"CLBD","balance_amount":{"currency":"EUR","amount":"2000"}}]}"#) }
            return (200, "{\"transactions\":[\(movimenti.map { Sincronizzazione.finta(EnableBanking.giornoISO($0.giorno), $0.importo, $0.testo) }.joined(separator: ","))]}")
        }
        let sessione = Collegamento.finta("s", [("u", "IT60X0542811101000000123456", "EUR", "CACC", ["h"])])
        _ = Collegamento.salva(sessione, banca: "Banca Verde", paese: "IT", scadenza: Date().aggiungendo(giorni: 180), scelte: ["u": .nuovo], rinnovata: nil, in: ctx)
        let c = try! ctx.fetch(FetchDescriptor<ConnessioneBanca>())[0]
        func leggi(_ oggi: Date) async {
            await Sincronizzazione.aggiorna(c, forza: true, presente: false, in: ctx)
            Contanti.aggiorna(in: ctx, oggi: oggi)
            try! ctx.save()
        }
        /// Entrate e spese di un mese.
        func mese(_ a: Int, _ m: Int) -> [Double] { let t = Contabilita.totali(Contabilita.movimenti(mese: g(a, m, 1), in: ctx)); return [t.entrate.centesimi, t.spese.centesimi] }
        func estratto(_ al: Date, da debito: Double, _ righe: [(Date, Double, String)]) -> EstrattoLetto {
            var e = ParserEstratto.Estratto(righe: righe.map { .init(data: $0.0, descrizione: $0.2, importo: $0.1) }, emittente: "Nexi", cifre: "11001", dal: al.aggiungendo(mesi: -1).aggiungendo(giorni: 1), al: al)
            e.saldoIniziale = -debito
            e.saldoFinale = righe.reduce(-debito) { $0 + $1.1 }.centesimi
            return EstrattoLetto(nomeFile: "estratto", estratto: e, firma: ImportEstratto.firma(e))
        }
        @discardableResult func importa(_ e: EstrattoLetto) -> Importazione {
            let conto = ImportEstratto.conto(per: e, in: ctx).conto
            return ImportEstratto.importa(e, ImportEstratto.voci(e, su: conto, in: ctx), su: conto, in: ctx)
        }

        // lo scontrino del supermercato arriva prima dell'addebito; senza l'estratto della carta il suo addebito è l'unica traccia di quelle spese
        _ = b.scontrino("Esselunga", g(2027, 1, 8), 40, nil)
        await leggi(g(2027, 1, 10))
        precondition(mese(2026, 12) == [1_800, 0] && mese(2027, 1) == [0, 165.44] && Contabilita.saldo(b.contanti) == 100 && Contabilita.liquidita(in: ctx) == 2_100, b.elenco)
        // l'estratto di dicembre: le spese vanno nel loro mese e l'addebito diventa uno spostamento
        importa(estratto(g(2026, 12, 21), da: 822.69, [(g(2026, 11, 30), 822.69, "ADDEBITO IN C/C SALVO BUON FINE"), (g(2026, 12, 5), -65.44, "KROMAX  TORINO"), (g(2026, 12, 12), -60, "LA PIADINERIA  MILANO")]))
        let carta = try! ctx.fetch(FetchDescriptor<Conto>()).first { $0.tipo == .carta }!
        precondition(mese(2026, 12) == [1_800, 125.44] && mese(2027, 1) == [0, 40] && Contabilita.saldo(carta) == 0, b.elenco)
        // quello di gennaio, con la riga del pagamento già vista dal conto e un reso
        let gennaio = estratto(g(2027, 1, 21), da: 125.44, [(g(2027, 1, 4), 125.44, "ADDEBITO IN C/C SALVO BUON FINE"), (g(2027, 1, 10), -90, "ZARA  MILANO"), (g(2027, 1, 15), 10, "ZARA  MILANO")])
        let importazione = importa(gennaio)
        precondition(mese(2027, 1) == [0, 120] && Contabilita.saldo(carta) == -80 && !ImportEstratto.mancaIlPrecedente(gennaio, su: carta), b.elenco)
        // 100 € prelevati, 20 al bar, 30 rimasti: gli altri 50 sono spesi senza scontrino
        b.scontrino("Bar", g(2027, 1, 20), 20, b.contanti).stato = .confermato
        Contanti.conta(30, alle: g(2027, 1, 31), in: ctx)
        movimenti.append(Voce(giorno: g(2027, 2, 4), importo: -80, testo: "ADDEBITO SDD NEXI PAYMENTS SPA"))
        await leggi(g(2027, 2, 5))
        func aPosto() { precondition(mese(2027, 1) == [0, 190] && mese(2027, 2) == [0, 0] && Contabilita.saldo(carta) == 0 && Contabilita.saldo(b.contanti) == 30 && Contabilita.liquidita(in: ctx) == 2_030, b.elenco) }
        aPosto()
        // annullato e rifatto: a metà strada l'addebito di febbraio aspetta il suo estratto, alla fine tutto è come prima
        ImportEstratto.annulla(importazione, in: ctx)
        precondition(mese(2027, 1) == [0, 110] && mese(2027, 2) == [0, 0] && Contabilita.saldo(carta) == 80, b.elenco)
        importa(gennaio)
        await leggi(g(2027, 2, 6))
        aPosto()
        precondition(!b.movimenti.contains(where: \.daConfermare) && Set(b.movimenti.compactMap(\.idEsterno)).count == b.movimenti.compactMap(\.idEsterno).count, b.elenco)
        print("ProvaBanche OK: tre mesi con banca, scontrini, due estratti e contanti")
    }

    /// Anni di movimenti: non manca e non si ripete nulla con una lettura interrotta a metà, riferimenti che slittano, un consenso rinnovato e
    /// una carta di cui si sa solo il plafond.
    private static func storico() async {
        let b = BancoDiProva(), ctx = b.ctx

        // 3.000 movimenti in tre anni, sempre gli stessi; ogni tanto due pagamenti identici nello stesso giorno
        var seme: UInt64 = 7
        func caso(_ n: Int) -> Int { seme = seme &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seme >> 33) % n }
        let negozi = ["PAGAMENTO POS ESSELUNGA MILANO", "PAGAMENTO POS BAR SPORT ROMA", "ADDEBITO SDD ENEL ENERGIA SPA", "PAGAMENTO POS KROMAX TORINO", "NETFLIX.COM", "SUMUP *ROSSI MARIO"]
        var movimenti: [Voce] = []
        for i in 0..<3_000 {
            let giorno = BancoDiProva.giorno(2024, 1, 1).aggiungendo(giorni: i * 1_095 / 3_000)
            if i % 50 == 49, let u = movimenti.last { movimenti.append(u) } else { movimenti.append(Voce(giorno: giorno, importo: -Double(100 + caso(9_900)) / 100, testo: negozi[caso(negozi.count)])) }
        }
        let carta = [Voce(giorno: BancoDiProva.giorno(2026, 12, 5), importo: -640, testo: "NEGOZIO XYZW")]
        /// Pagine da 100, dalla più recente. Il riferimento è la posizione nel giorno: un movimento in più li fa slittare tutti.
        func pagine(_ voci: [Voce], _ chiave: String?) -> String {
            var posizioni: [Date: Int] = [:]
            let righe = voci.sorted { $0.giorno > $1.giorno }.map { v -> String in
                posizioni[v.giorno, default: 0] += 1
                return Sincronizzazione.finta(EnableBanking.giornoISO(v.giorno), v.importo, v.testo, rif: "\(EnableBanking.giornoISO(v.giorno))-\(posizioni[v.giorno]!)")
            }
            let da = Int(chiave ?? "0")!, a = min(da + 100, righe.count)
            return "{\"transactions\":[\(righe[da..<a].joined(separator: ","))],\"continuation_key\":\(a < righe.count ? "\"\(a)\"" : "null")}"
        }
        EnableBanking.finta = { percorso, q in
            let suCarta = percorso.contains("carta")
            if percorso.hasSuffix("balances") {
                return (200, #"{"balances":[{"balance_type":"\#(suCarta ? "ITAV" : "CLBD")","balance_amount":{"currency":"EUR","amount":"\#(suCarta ? "2360" : "1500")"}}]}"#)
            }
            return (200, pagine(suCarta ? carta : movimenti, q["continuation_key"]))
        }
        func sessione(_ n: Int) -> EnableBanking.Sessione {
            Collegamento.finta("s\(n)", [("conto\(n)", "IT60X0542811101000000123456", "EUR", "CACC", ["ha"]), ("carta\(n)", nil, "EUR", "CARD", ["hc"])])
        }
        func conti() -> [Conto] { (try? ctx.fetch(FetchDescriptor<Conto>())) ?? [] }
        func collega(_ n: Int, rinnova: ConnessioneBanca?) -> ConnessioneBanca {
            let s = sessione(n), p = Collegamento.proponi(s, banca: "Banca Verde", rinnovata: rinnova, conti: conti())
            precondition(p.certa == (n > 1), "al rinnovo non si chiede nulla")
            _ = Collegamento.salva(s, banca: "Banca Verde", paese: "IT", scadenza: Date().aggiungendo(giorni: 180), scelte: p.scelte, rinnovata: rinnova, in: ctx)
            return try! ctx.fetch(FetchDescriptor<ConnessioneBanca>()).first { $0.sessionId == "s\(n)" }!
        }
        func leggi(_ c: ConnessioneBanca) async { await Sincronizzazione.aggiorna(c, forza: true, presente: false, in: ctx) }
        /// Nell'app c'è esattamente ciò che dice la banca.
        func torna(_ quando: String) {
            let miei = b.movimenti.filter { $0.conto?.tipo == .corrente }
            precondition(miei.count == movimenti.count && miei.reduce(0) { $0 + $1.importo }.centesimi == movimenti.reduce(0) { $0 + $1.importo }.centesimi, "\(quando): \(miei.count) movimenti invece di \(movimenti.count)")
            precondition(Set(miei.compactMap(\.idEsterno)).count == miei.count, "\(quando): id ripetuti")
        }

        let prima = collega(1, rinnova: nil)
        // l'app si chiude a metà dello storico: ciò che è salvato resta, il resto arriva la volta dopo
        let inizio = Date()
        let lettura = Task { await leggi(prima) }
        while ((try? ctx.fetchCount(FetchDescriptor<Movimento>())) ?? 0) < 1_200 { await Task.yield() }
        lettura.cancel()
        await lettura.value
        let meta = b.movimenti.count
        precondition((1_200..<3_000).contains(meta) && conti().allSatisfy { $0.ultimaSync == nil }, "interrotta a \(meta)")
        await leggi(prima)
        torna("ripresa dopo l'interruzione")
        let secondi = Date().timeIntervalSince(inizio)
        let mia = conti().first { $0.tipo == .carta }!
        precondition(mia.saldoBanca == nil && Contabilita.saldo(mia) == -640, "il plafond non è un saldo")

        // tre movimenti nuovi in giorni già letti: i riferimenti di quei giorni slittano
        for (g, testo) in [(20, "PAGAMENTO POS KROMAX TORINO"), (20, "NETFLIX.COM"), (28, "PAGAMENTO POS BAR SPORT ROMA")] { movimenti.append(Voce(giorno: BancoDiProva.giorno(2026, 12, g), importo: -12.34, testo: testo)) }
        await leggi(prima)
        torna("riferimenti slittati")
        // consenso rinnovato: cambiano gli identificativi, i conti e i movimenti restano quelli
        let quanti = conti().count, dopo = collega(2, rinnova: prima)
        await leggi(dopo)
        torna("rinnovo")
        precondition(conti().count == quanti && b.movimenti.filter { $0.importo == -640 }.count == 1)
        print("ProvaBanche OK: \(movimenti.count) movimenti, tre letture, un'interruzione e un rinnovo (prima lettura \(secondi.formatted(.number.precision(.fractionLength(0)))) s, non ottimizzato)")
    }

    /// Chi aggiorna la prima versione dell'app con una banca già collegata: di ogni movimento c'è solo un id (quello della banca, che a volte
    /// cambia, o un'impronta), e gli eliminati sono un elenco di id tra le preferenze. La banca rimanda tutto: non si rifà e non torna niente.
    private static func dallaPrimaVersione() async {
        let b = BancoDiProva(), ctx = b.ctx, conto = b.conto("Conto"), oggi = Date()
        func transazione(_ fa: Int, lettura: Int) -> EnableBanking.Transazione {
            let j = Sincronizzazione.finta(EnableBanking.giornoISO(oggi.aggiungendo(giorni: -fa)), -Double(10 + fa / 2 % 4), "PAGAMENTO POS NEGOZIO \(["KROMAX", "ZELTRA", "QWERTZ"][fa % 3])", rif: fa % 3 == 1 ? "E\(fa)" : nil)
            return try! .init(Data(j.replacingOccurrences(of: "\"creditor\"", with: (fa % 3 == 2 ? "\"transaction_id\":\"T\(lettura)-\(fa)\"," : "") + "\"creditor\"").utf8))
        }
        func id(_ t: EnableBanking.Transazione, _ fa: Int) -> String {
            fa % 3 == 2 ? "T1-\(fa)" : t.entry_reference ?? "eb:" + ParserEstratto.impronta(data: t.contabile!, importo: t.importoConSegno, descrizione: t.descrizione)
        }
        func movimenti() -> [Movimento] { b.movimenti.filter { $0.conto === conto } }
        for fa in 1...30 {
            let t = transazione(fa, lettura: 1), m = Movimento(data: t.contabile!, importo: t.importoConSegno, tipo: .spesa, titolo: "Negozio", origine: .banca, conto: nil)
            ctx.insert(m)
            (m.conto, m.idEsterno, m.descrizioneOriginale) = (conto, id(t, fa), t.descrizione)
        }
        // uno in valuta, col costo del suo cambio
        let cambio = movimenti()[0], costo = Movimento(data: cambio.data, importo: -0.3, tipo: .spesa, titolo: "Costo del cambio", origine: .banca)
        (cambio.importoOriginale, cambio.valutaOriginale, costo.idEsterno) = (cambio.importo, "EUR", Abbinamento.prefissoCambio + cambio.idEsterno!)
        ctx.insert(costo)
        let eliminati = [4, 5, 6]   // uno per ogni forma di id
        for fa in eliminati { ctx.delete(movimenti().first { $0.idEsterno == id(transazione(fa, lettura: 1), fa) }!) }
        try! ctx.save()
        UserDefaults.standard.set(eliminati.map { id(transazione($0, lettura: 1), $0) } + ["mai più visto"], forKey: "banche.idEliminati")
        Eliminati.spostaVecchi()
        precondition(UserDefaults.standard.object(forKey: "banche.idEliminati") == nil && Sincronizzazione.eliminati.count == 4)
        for lettura in 1...3 {
            await Sincronizzazione.registra((1...30).map { transazione($0, lettura: lettura) }, su: conto, in: ctx)
            precondition(movimenti().count == 27 && Eliminati.di(conto).count == 3, "lettura \(lettura): \(movimenti().count) movimenti invece di 27, \(Eliminati.di(conto).count) eliminati\n" + b.elenco)
        }
        let ids = movimenti().compactMap(\.idEsterno)
        precondition(ids.allSatisfy { $0.hasPrefix(Riconoscimento.prefissi(conto)[0]) } && Set(ids).count == 27 && costo.idEsterno == Abbinamento.prefissoCambio + cambio.idEsterno!, b.elenco)
        print("ProvaBanche OK: aggiornando dalla prima versione niente si ripete e gli eliminati non tornano")
    }
}
