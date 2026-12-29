import Foundation
import SwiftData

/// Mesi di pagamenti inventati, giorno per giorno: due carte che si aggiornano con l'estratto (importato con comodo, anche dopo l'addebito),
/// una che chiude il 21 e una a fine mese, e un conto collegato, tutti usati con Apple Pay e senza. A ogni apertura dell'app le spese non
/// devono superare quelle vere, e alla fine devono essere quelle vere al centesimo.
enum ProvaPagamenti {
    struct Caso: RandomNumberGenerator {
        var stato: UInt64
        mutating func next() -> UInt64 {   // splitmix64: gli stessi numeri a ogni prova
            stato &+= 0x9E37_79B9_7F4A_7C15
            var z = stato
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct Acquisto {
        /// `carta`: 0 e 1 le due carte, 2 il conto collegato.
        let quando: Date, importo: Double, negozio: String, carta: Int, conWallet: Bool
        /// Giorno in cui la banca lo registra.
        let registrato: Date
        var consegnato = false
    }

    /// `strumenti/verifica.sh -pagamenti 1-10` ne prova dieci lunghi un anno, circa due minuti l'uno.
    static func esegui(semi: ClosedRange<UInt64> = 1...1, giorni: Int = 75) {
        for seme in semi { prova(seme, giorni: giorni); if semi.count > 1 { print("seme \(seme) a posto") } }
        print("ProvaPagamenti: \(giorni) giorni di pagamenti senza doppioni OK")
    }

    private static func prova(_ seme: UInt64, giorni: Int) {
        var caso = Caso(stato: seme)
        func capita(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &caso) < p }
        let b = BancoDiProva(), k = try! Casella.Privata(), cartella = FileManager.default.temporaryDirectory.appending(path: "anno-\(UUID().uuidString)", directoryHint: .isDirectory)
        try! Casella.scrivi(k.publicKey, in: cartella)
        defer { try? FileManager.default.removeItem(at: cartella) }
        let nomi = ["Diners Club", "Nexi Classic", "Fineco"], conti = [b.conto(nomi[0], .carta), b.conto(nomi[1], .carta), b.conto(nomi[2])], corrente = conti[2]
        corrente.ebAccountUid = "u"
        /// Giorni dalla chiusura all'addebito, e come lo scrive la banca.
        let carte = [(dopo: 14, addebito: "ADDEBITO SDD DINERS CLUB", emittente: "Diners Club"), (dopo: 15, addebito: "ADDEBITO SDD NEXI PAYMENTS SPA", emittente: "Nexi")]
        let negozi: [(String, String, ClosedRange<Double>)] = [("Bar Sport", "BAR SPORT  ROMA", 1.2...1.3), ("Esselunga", "ESSELUNGA  MILANO", 12...90), ("Trattoria Rossi", "TRATTORIA ROSSI  ROMA", 18...60), ("Zeltra", "ZELTRA SRL  ROMA", 5...40),
                                                              ("Kromax", "KROMAX  TORINO", 10...10), ("Q8", "Q8 SELF 4521", 20...70), ("Bar della Piazza", "SUMUP *ROSSI MARIO", 1.2...2)]
        var acquisti: [Acquisto] = [], chiusi: [(carta: Int, al: Date, righe: [Int], importa: Date)] = [], debiti = [0.0, 0.0], rifiutati: [(quando: Date, importo: Double)] = []
        let inizio = BancoDiProva.giorno(2027, 1, 1)
        func wallet(_ quando: Date, _ importo: Double, _ negozio: String, _ carta: Int) {
            try! Casella.deposita(PagamentoGrezzo(ricevutoIl: quando, fonte: .wallet, importo: importo, valuta: "EUR", esercente: negozio, carta: nomi[carta]), in: cartella)
        }
        var peggiore = 0.0, mancanza = 0.0
        for g in 0..<(giorni + 65) {
            let oggi = inizio.aggiungendo(giorni: g)
            if g < giorni {
                for _ in 0..<Int.random(in: 0...4, using: &caso) {
                    let (nome, testo, prezzi) = negozi.randomElement(using: &caso)!, quando = oggi.addingTimeInterval(Double.random(in: 8 * 3_600...22 * 3_600, using: &caso))
                    let importo = (nome.hasPrefix("Bar") || nome == "Kromax" ? prezzi.lowerBound : Double.random(in: prezzi, using: &caso)).centesimi, carta = [0, 0, 1, 1, 2].randomElement(using: &caso)!, conWallet = capita(0.7)
                    if conWallet {
                        let cassa = nome == "Q8" ? 101 : nome == "Trattoria Rossi" && capita(0.2) ? (importo / 1.1).centesimi : importo   // cauzione, mancia
                        if capita(0.05) { wallet(quando.addingTimeInterval(-25), cassa, nome, carta) }   // primo tocco rifiutato
                        wallet(quando, cassa, nome, carta)
                    }
                    acquisti.append(Acquisto(quando: quando, importo: importo, negozio: testo, carta: carta, conWallet: conWallet, registrato: oggi.aggiungendo(giorni: [0, 1, 1, 2, 2, 3, 4].randomElement(using: &caso)!)))
                }
                if capita(0.03) {   // rifiutato e basta
                    let quando = oggi.addingTimeInterval(50_000), importo = Double(Int.random(in: 100...4_000, using: &caso)) / 100
                    wallet(quando, importo, "Zeltra", Int.random(in: 0...2, using: &caso))
                    rifiutati.append((quando, importo))
                }
            }
            for k in 0...1 where k == 0 ? oggi.giorno == 21 : oggi.aggiungendo(giorni: 1).giorno == 1 {   // si chiude l'estratto; l'utente lo importa tra 3 e 30 giorni dopo
                let righe = acquisti.indices.filter { acquisti[$0].carta == k && !acquisti[$0].consegnato && acquisti[$0].registrato <= oggi }
                for i in righe { acquisti[i].consegnato = true }
                chiusi.append((k, oggi, righe, oggi.aggiungendo(giorni: Int.random(in: 3...30, using: &caso))))
            }
            guard capita(0.6) || g > giorni + 55 else { continue }   // oggi l'app non si apre

            Pagamenti.svuota(cartella, con: k, in: b.ctx)
            // la banca collegata
            for i in acquisti.indices where acquisti[i].carta == 2 && !acquisti[i].consegnato && acquisti[i].registrato <= oggi {
                acquisti[i].consegnato = true
                b.arriva(calendario.startOfDay(for: acquisti[i].quando), -acquisti[i].importo, "PAGAMENTO POS " + acquisti[i].negozio, corrente)
            }
            for c in chiusi where c.al.aggiungendo(giorni: carte[c.carta].dopo) <= oggi && !b.movimenti.contains(where: { $0.descrizioneOriginale == carte[c.carta].addebito + " \(c.al.breve)" }) {
                let totale = c.righe.reduce(0) { $0 + acquisti[$1].importo }.centesimi
                if totale > 0 { b.arriva(c.al.aggiungendo(giorni: carte[c.carta].dopo), -totale, carte[c.carta].addebito + " \(c.al.breve)", corrente) }
            }
            corrente.ultimaSync = oggi
            // gli estratti di una carta arrivano nell'ordine in cui si chiudono
            while let c = chiusi.first(where: { c in c.importa <= oggi && !conti[c.carta].importazioni.contains { $0.al == c.al } }) {
                var e = ParserEstratto.Estratto(righe: c.righe.map { .init(data: calendario.startOfDay(for: acquisti[$0].quando), descrizione: acquisti[$0].negozio, importo: -acquisti[$0].importo) },
                                                emittente: carte[c.carta].emittente, cifre: "1100\(c.carta)", dal: c.al.aggiungendo(giorni: 1).aggiungendo(mesi: -1), al: c.al)
                e.saldoIniziale = -debiti[c.carta]
                if debiti[c.carta] != 0 { e.righe.append(.init(data: c.al.aggiungendo(giorni: carte[c.carta].dopo - 31), descrizione: "ADDEBITO IN C/C SALVO BUON FINE", importo: debiti[c.carta])) }
                debiti[c.carta] = c.righe.reduce(0) { $0 + acquisti[$1].importo }.centesimi
                e.saldoFinale = -debiti[c.carta]
                let letto = EstrattoLetto(nomeFile: "estratto", estratto: e, firma: ImportEstratto.firma(e)), conto = ImportEstratto.conto(per: letto, in: b.ctx).conto
                precondition(conto === conti[c.carta], "l'estratto di \(nomi[c.carta]) è finito su \(conto.nome)")
                ImportEstratto.importa(letto, ImportEstratto.voci(letto, su: conto, in: b.ctx), su: conto, in: b.ctx).data = .distantPast
            }
            Pagamenti.aggiorna(in: b.ctx)
            try! b.ctx.save()

            let vere = acquisti.reduce(0) { $0 + $1.importo }, viste = b.totali.spese
            // ciò che può ancora mancare o avanzare: i rifiuti non smentiti, la cauzione della pompa di benzina
            let sospese = rifiutati.filter { Abbinamento.giorni(da: $0.quando, a: oggi) < 75 }.reduce(0) { $0 + $1.importo } + acquisti.filter { $0.negozio.hasPrefix("Q8") && $0.conWallet && ($0.carta < 2 ? Abbinamento.giorni(da: $0.quando, a: oggi) < 75 : !$0.consegnato) }.reduce(0) { $0 + 101 - $1.importo }
            peggiore = max(peggiore, viste - vere - sospese)
            // ogni pagamento di Wallet già letto si vede
            let conWallet = acquisti.filter { $0.conWallet && !$0.negozio.hasPrefix("Q8") && !$0.negozio.hasPrefix("TRATTORIA") }.reduce(0) { $0 + $1.importo }
            mancanza = max(mancanza, conWallet - viste)
            precondition(peggiore < 0.01, "seme \(seme), \(oggi.breve): \(viste) invece di \(vere) al massimo, più \(sospese)\(b.elenco)\nveri:\(acquisti.map { "\n\($0.quando.formatted(date: .numeric, time: .shortened)) \($0.importo) \($0.negozio) \(nomi[$0.carta]) wallet \($0.conWallet) registrato \($0.registrato.breve)" }.joined())")
        }
        let vere = acquisti.reduce(0) { $0 + $1.importo }.centesimi, viste = b.totali.spese.centesimi
        precondition(vere == viste && b.movimenti.filter { $0.tipo == .spesa }.count == acquisti.count && !b.movimenti.contains(where: \.daConfermare), "seme \(seme): spese \(viste) invece di \(vere), \(b.movimenti.filter { $0.tipo == .spesa }.count) movimenti invece di \(acquisti.count), in attesa: \(b.movimenti.filter(\.daConfermare).map { "\($0.data.breve) \($0.importo) \($0.titolo) \($0.conto?.nome ?? "")" })")
        precondition(mancanza < 0.01, "seme \(seme): spariti \(mancanza) euro pagati con Wallet")
    }
}
