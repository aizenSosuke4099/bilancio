import Foundation
import SwiftData

/// Mesi di vita inventati a caso, fatti arrivare all'app col suo codice vero nell'ordine in cui capita: banca, estratti, liste, scontrini, Wallet e, in
/// mezzo, l'utente che corregge, divide, elimina, annulla, ripristina. I fatti veri si conoscono, l'app no: a ogni passo si controlla ciò che deve
/// valere sempre (`Vita.controlla`), e quando è arrivato tutto ogni fatto dev'essere nel suo mese, una volta sola, al centesimo.
///
/// `strumenti/verifica.sh -caos 1-300` prova trecento vite di quattro mesi (OTTIMIZZA=1: tre volte più in fretta; `-giorni 45` le accorcia). Una vita
/// che fallisce, o che chiude il programma, si riduce da sola: si tolgono passi e fatti finché fallisce ancora, e si racconta ciò che resta
/// (`-inFretta` non lo fa). `-caos 12 -senzaPassi 3,4 -senzaFatti 7` rifà proprio quella. `-mescola`: insiemi e dizionari in un ordine diverso a ogni
/// lancio, come sul telefono (una vita che fallisce solo così non si lascia ridurre, ma il difetto c'è).
///
/// Ciò che l'app non può sapere, e che qui si accetta (dove serve c'è scritto nel controllo):
/// - due acquisti uguali detti da strade diverse, uno da Wallet e l'altro dalla banca, sembrano lo stesso finché non arriva la terza notizia;
/// - lo stesso negozio, o due che hanno un nome in comune, pochi giorni dopo e poco più: può essere il conto con la mancia;
/// - un pagamento rifiutato e uno più piccolo nello stesso negozio: la cifra addebitata può essere scesa (merce resa alla cassa);
/// - un acquisto del 31 di cui la banca dice solo quando l'ha registrato, se nessun altro c'era;
/// - due acquisti uguali nello stesso negozio in due o tre giorni, con carte diverse: lo scontrino di uno può prendere l'addebito dell'altro;
/// - la metà di un cambio, o l'addebito di una carta senza il suo estratto: finché manca il resto sono soldi usciti;
/// - se una spesa scritta a mano è l'acquisto in quel negozio o il bonifico della stessa cifra;
/// - com'era una riga letta solo in un file, se l'utente ne ha corretto giorno o cifra prima che la desse anche la banca;
/// - di una carta, se il numero della banca è un debito o un credito.
enum ProvaCaos {
    typealias Caso = ProvaPagamenti.Caso

    /// Una regola che non vale.
    struct Rotta: Error { let regola, dettaglio: String }

    // MARK: I fatti

    enum Dove: Int, CaseIterable { case corrente, svizzero, oro, blu, contanti
        var valuta: String { self == .svizzero ? "CHF" : "EUR" }
        /// Collegati alla banca; `blu` si aggiorna solo con l'estratto.
        static let collegati = [corrente, svizzero, oro]
    }

    /// Una cosa successa davvero.
    struct Fatto {
        enum Genere { case acquisto, cena, reso, stipendio, affitto, abbonamento, rimborso, piano, cambio, prelievo, saldoOro, saldoBlu, contanti, rifiutato, bonifico }
        var genere: Genere, dove: Dove, quando: Date
        /// Con segno, nella valuta del conto.
        var importo: Double
        /// Giorno in cui la banca, o la carta, lo registra.
        var registrato: Date
        /// In `negozi`; di un rimborso o di un bonifico la persona.
        var chi = 0
        /// L'altra metà di uno spostamento.
        var arrivo: Dove?, importoArrivo = 0.0, registratoArrivo = Date.distantFuture
        /// Rimborso: di quale cena. Cena: in quanti altri si divide.
        var cena: Int?, altri = 0
        /// Prima la banca scrive un giorno, poi quello dopo.
        var slitta = false
        /// Cambio: le due metà si dichiarano, o sembrano bonifici qualunque.
        var dichiarato = false
        /// Ciò che si sa alla cassa, se non è quello che poi si paga: la cauzione del benzinaio, il conto senza la mancia, i franchi pagati con una
        /// carta in euro (`inViaggio`: qui lo dice anche lo scontrino, e l'app deve riconoscerlo dal cambio).
        var allaCassa: Double?, inViaggio = false
        var cassa: (importo: Double, valuta: String) { (allaCassa ?? abs(importo), inViaggio ? "CHF" : dove.valuta) }
        /// Wallet non dice il negozio.
        var anonimo = false
    }

    /// Come una banca scrive i suoi movimenti.
    struct Stile {
        enum Riferimenti: CaseIterable { case fissi, assenti, posizione, nuoviColConsenso }
        var riferimenti: Riferimenti
        /// Il giorno dell'acquisto sta nel testo; se no si sa solo quando l'ha registrato.
        var giornoNelTesto: Bool
        /// Tre giorni dopo la descrizione cambia.
        var testoCambia: Bool
        /// Due righe per ogni acquisto: quella della carta e quella dell'esercente.
        var gemelle: Bool
    }

    /// Nome nell'app, come lo scrivono la banca (due volte diverse), l'estratto, lo scontrino, una riga di prodotto.
    static let negozi: [(nome: String, banca: [String], estratto: String, scontrino: String, riga: String, prezzi: ClosedRange<Double>)] = [
        ("Esselunga", ["ESSELUNGA MILANO", "ESSELUNGA SPA MILANO ITA"], "ESSELUNGA  MILANO", "ESSELUNGA S.P.A.", "PASTA", 12...95),
        ("Bar Sport", ["BAR SPORT ROMA", "BAR SPORT DI ROSSI ROMA"], "BAR SPORT  ROMA", "BAR SPORT", "CAFFE", 1...9),
        ("Kromax", ["KROMAX TORINO", "KROMAX SRL TORINO ITA"], "KROMAX  TORINO", "KROMAX", "ARTICOLO XK", 10...60),
        ("Zeltra", ["ZELTRA ROMA", "ZELTRA ROMA ITA"], "ZELTRA SRL  ROMA", "ZELTRA", "ARTICOLO ZT", 5...80),
        ("Farmacia Centrale", ["FARMACIA CENTRALE MILANO", "FARMACIA CENTRALE DOTT BIANCHI MILANO"], "FARMACIA CENTRALE  MILANO", "FARMACIA CENTRALE", "FARMACO", 4...50),
        ("Trattoria Rossi", ["TRATTORIA ROSSI ROMA", "TRATTORIA ROSSI SNC ROMA"], "TRATTORIA ROSSI  ROMA", "TRATTORIA ROSSI", "MENU", 15...90),
        ("Bar della Piazza", ["SUMUP *ROSSI MARIO", "SUMUP *ROSSI MARIO ROMA"], "SUMUP *ROSSI MARIO", "BAR DELLA PIAZZA", "CORNETTO", 1...9),   // la banca non dice chi è
        ("Zara", ["ZARA MILANO", "ZARA ITALIA MILANO"], "ZARA  MILANO", "ZARA", "MAGLIA", 15...90),
        ("Q8", ["Q8 SELF 4521", "Q8 SELF 4521 MILANO"], "Q8 SELF 4521", "Q8", "SENZA PIOMBO", 20...70),
        // solo in franchi: per l'app lo stesso negozio in due valute, a cifre che col cambio tornano, è un acquisto pagato con la carta in euro
        ("Migros", ["MIGROS LUGANO", "MIGROS LUGANO CHE"], "MIGROS  LUGANO", "MIGROS", "PASTA", 5...90),
        ("Zzgrotto", ["ZZGROTTO BELLINZONA", "ZZGROTTO SAGL BELLINZONA"], "ZZGROTTO  BELLINZONA", "ZZGROTTO", "MENU", 12...60),
        ("Kiosk Muster", ["KIOSK MUSTER BASEL", "KIOSK MUSTER BASEL CHE"], "KIOSK MUSTER  BASEL", "KIOSK MUSTER", "SANDWICH", 5...60),   // in franchi con la carta in euro
        // solo rifiutati: un pagamento mai addebitato e un altro più piccolo lì vicino per l'app sono lo stesso, perché la cifra vera può scendere (merce resa alla cassa)
        ("Quixo", [""], "", "QUIXO", "ARTICOLO QX", 5...80),
    ]
    /// Per l'app possono essere lo stesso: hanno un nome in comune, come il bar e la trattoria dei Rossi.
    static let confondibili: [Set<Int>] = negozi.indices.map { a in
        func nomi(_ i: Int) -> [String] { [negozi[i].nome] + negozi[i].banca }
        return Set(negozi.indices.filter { b in a == b || nomi(a).contains { x in nomi(b).contains { Abbinamento.distanzaNomi(x, $0) == 0 } } })
    }
    static let persone = ["LUCA VERDI", "ANNA NERI", "MARCO BLU", "SARA GIALLI"]

    // MARK: I passi

    /// Ciò che l'utente cambia in un movimento.
    enum Modifica { case nome(perTutti: Bool), giroconto, giorni(Int), importo(Double), conto(Dove), nota }

    /// Gli `Int` sono fatti, o il numero di un estratto.
    indirect enum Azione {
        case apri(guasto: Dove?), aggiorna, automatismi, wallet(Int), notifica(Int), scontrino(Int, leggibile: Bool), rivedi(Int)
        case estratto(Int), ultimiGiorni(Int), estrattoSbagliato(Int, su: Dove), annulla(Int), rinnova
        /// La lista dei movimenti del conto corrente, scaricata dal sito della banca; un acquisto scritto a mano prima che arrivi; due foto dello stesso scontrino.
        case lista(Int, giorni: Int), aMano(Int), rifoto(Int)
        case correggi(Int, Modifica), dividi(Int), scollega(Int), elimina(Int), eliminaScontrino(Int, conSpesa: Bool)
        case conta(Double), eliminaCategoria(String), archivia(Dove), eliminaConto(Dove), eliminaStrumento, provaValuta
        case copia, ripristina, riapri
        /// Il telefono chiude l'app mentre aspetta l'ennesima risposta della banca: resta ciò che era già salvato.
        case chiusa(Int)
        /// L'utente fa questo mentre la banca sta rispondendo.
        case mentreLegge(Azione)
        /// Una pagina aperta prima di un aggiornamento e salvata dopo: l'editor di un movimento, la revisione di uno scontrino, l'anteprima di un estratto
        /// (e intanto si finisce di leggere una foto).
        case conEditorAperto(Int, Modifica), conRevisioneAperta(Int), conAnteprimaAperta(Int, foto: Int)
        case eliminaCollegamento, dueInsieme
        /// L'utente segna un cambio prima, dopo o in mezzo a ciò che dicono le banche; dice a zero i mesi di cui non trova l'estratto.
        case cambioAMano(Int), aZero
    }
    struct Passo { let quando: Date; let azione: Azione }

    struct Mondo { var fatti: [Fatto] = [], passi: [Passo] = [], stili: [Dove: Stile] = [:], inizio = Date(), installata = Date(), fine = Date(), contanti = 0.0
        /// Qualcuno la banca la collega dopo: fino ad allora il conto corrente lo tiene a mano, con la lista scaricata dal sito.
        var collegata = Date()
    }

    /// I numeri si estraggono tutti qui: togliendo un passo o un fatto gli altri restano quelli.
    static func inventa(_ seme: UInt64, giorni: Int) -> Mondo {
        var caso = Caso(stato: seme)
        func capita(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &caso) < p }
        func tra(_ r: ClosedRange<Int>) -> Int { Int.random(in: r, using: &caso) }
        func ore(_ d: Date, _ r: ClosedRange<Int> = 8...21) -> Date { calendario.startOfDay(for: d).addingTimeInterval(Double(tra(r) * 3_600 + tra(0...59) * 60)) }
        var usate: Set<Int> = []
        /// La banca registra in qualche giorno di apertura: ciò che si paga il venerdì sera può arrivare il mercoledì.
        func registra(_ d: Date, _ r: ClosedRange<Int>) -> Date {
            var g = calendario.startOfDay(for: d), n = tra(r)
            while n > 0 { g = g.aggiungendo(giorni: 1); if !Abbinamento.festivo(g) { n -= 1 } }
            return g
        }
        /// Una cifra che nessun altro ha: così di ogni movimento si sa di chi è.
        func cifra(_ r: ClosedRange<Double>) -> Double {
            while true { let c = Int((Double.random(in: r, using: &caso) * 100).rounded()); if usate.insert(c).inserted { return Double(c) / 100 } }
        }

        var m = Mondo()
        m.inizio = [BancoDiProva.giorno(2026, 11, 3), BancoDiProva.giorno(2026, 12, 10), BancoDiProva.giorno(2027, 1, 25), BancoDiProva.giorno(2027, 9, 8)].randomElement(using: &caso)!
        m.installata = m.inizio.aggiungendo(giorni: tra(0...20))
        m.fine = m.inizio.aggiungendo(giorni: giorni)
        m.collegata = m.installata.aggiungendo(giorni: capita(0.7) ? 0 : tra(3...25))
        m.contanti = Double(tra(0...20) * 10)
        for d in Dove.collegati { m.stili[d] = Stile(riferimenti: Stile.Riferimenti.allCases.randomElement(using: &caso)!, giornoNelTesto: capita(0.5), testoCambia: capita(0.4), gemelle: capita(0.25)) }
        func passo(_ quando: Date, _ a: Azione) { m.passi.append(Passo(quando: max(quando, m.installata.addingTimeInterval(3_600)), azione: a)) }
        func fatto(_ f: Fatto) -> Int { m.fatti.append(f); return m.fatti.count - 1 }
        let mensili = [cifra(600...900), cifra(9...20), cifra(150...300)]

        for g in 0..<giorni {
            let oggi = m.inizio.aggiungendo(giorni: g)
            for _ in 0..<tra(0...2) {
                var dove = [Dove.corrente, .corrente, .svizzero, .oro, .blu, .blu, .blu].randomElement(using: &caso)!
                let quando = ore(oggi)
                if dove == .oro, m.collegata > m.installata, oggi < m.collegata.aggiungendo(giorni: 1) { dove = .corrente }   // di una carta che l'app non conosce vale solo il nome del negozio
                var chi = tra(dove == .svizzero ? 9...10 : 0...8), v = cifra(negozi[chi].prezzi)
                // la stessa cifra pochi giorni dopo: un altro caffè, o un altro negozio
                if capita(0.15), (4...20).contains(oggi.giorno), let u = m.fatti.last(where: { $0.genere == .acquisto && $0.dove.valuta == dove.valuta && $0.quando > oggi.aggiungendo(giorni: -3) && $0.quando.mese == oggi.mese && $0.quando.giorno >= 4 }) {
                    v = -u.importo
                    if capita(0.6) { chi = u.chi }
                }
                let i = fatto(Fatto(genere: .acquisto, dove: dove, quando: quando, importo: -v, registrato: registra(oggi, 0...3), chi: chi, slitta: capita(0.2)))
                if chi == 8 || (chi == 5 && capita(0.2)), dove != .svizzero, usate.insert(chi == 8 ? 0 : Int((v / 1.1 * 100).rounded())).inserted || chi == 8 { m.fatti[i].allaCassa = chi == 8 ? 101 : (v / 1.1).centesimi } else { m.fatti[i].anonimo = capita(0.07) }
                fonti(i)
            }
            if capita(0.05), !m.fatti.contains(where: { $0.inViaggio && $0.quando > oggi.aggiungendo(giorni: -14) }) {   // la banca usa il suo cambio
                let franchi = cifra(negozi[11].prezzi), euro = (franchi * Rete.cambio(oggi) * (1 + Double(tra(0...20)) / 1_000)).centesimi
                if usate.insert(Int((euro * 100).rounded())).inserted {
                    let i = fatto(Fatto(genere: .acquisto, dove: [.corrente, .oro, .blu].randomElement(using: &caso)!, quando: ore(oggi), importo: -euro, registrato: registra(oggi, 0...3), chi: 11, allaCassa: franchi, inViaggio: true))
                    fonti(i)
                }
            }
            if capita(0.1) {
                let i = fatto(Fatto(genere: .contanti, dove: .contanti, quando: ore(oggi), importo: -cifra(2...30), registrato: oggi, chi: tra(0...8)))
                passo(m.fatti[i].quando.addingTimeInterval(Double(tra(1...240) * 3_600)), .scontrino(i, leggibile: capita(0.85)))
                passo(m.fatti[i].quando.addingTimeInterval(300 * 3_600), .rivedi(i))
            }
            if capita(0.07) { let v = Double(tra(2...30) * 10); if usate.insert(Int(v * 100)).inserted { _ = fatto(Fatto(genere: .prelievo, dove: capita(0.8) ? .corrente : .svizzero, quando: ore(oggi), importo: -v, registrato: oggi.aggiungendo(giorni: tra(0...2)))) } }
            if capita(0.06) {   // a una persona, qualche volta la stessa cifra di un acquisto
                let u = m.fatti.last { $0.genere == .acquisto && $0.allaCassa == nil && $0.dove.valuta == "EUR" && $0.quando > oggi.aggiungendo(giorni: -3) && $0.quando.mese == oggi.mese }
                _ = fatto(Fatto(genere: .bonifico, dove: .corrente, quando: ore(oggi), importo: capita(0.6) ? u?.importo ?? -cifra(10...90) : -cifra(10...90), registrato: oggi.aggiungendo(giorni: tra(0...1)), chi: tra(0...3)))
            }
            if capita(0.05) {   // una cena divisa: gli altri ridanno la loro parte
                let altri = tra(1...3), quota = cifra(8...30), i = fatto(Fatto(genere: .cena, dove: [.corrente, .oro, .blu].randomElement(using: &caso)!, quando: ore(oggi, 19...22), importo: -(quota * Double(altri + 1)).centesimi, registrato: registra(oggi, 1...3), chi: 5, altri: altri))
                usate.insert(Int((-m.fatti[i].importo * 100).rounded()))
                fonti(i)
                for k in 0..<altri { let g = oggi.aggiungendo(giorni: tra(1...25)); _ = fatto(Fatto(genere: .rimborso, dove: .corrente, quando: ore(g), importo: quota, registrato: g.aggiungendo(giorni: tra(0...1)), chi: k, cena: i)) }
                passo(m.fatti[i].quando.addingTimeInterval(Double(tra(1...480) * 3_600)), .dividi(i))
                if capita(0.3) { passo(oggi.aggiungendo(giorni: tra(20...40)), .scollega(m.fatti.count - 1)) }
            }
            if capita(0.05) { fonti(fatto(Fatto(genere: .reso, dove: [.corrente, .oro, .blu].randomElement(using: &caso)!, quando: ore(oggi), importo: cifra(10...60), registrato: registra(oggi, 1...3), chi: 7))) }
            if capita(0.04) {
                let v = cifra(200...900), d = oggi.aggiungendo(giorni: tra(0...1))
                let i = fatto(Fatto(genere: .cambio, dove: .corrente, quando: ore(oggi), importo: -v, registrato: d, arrivo: .svizzero, importoArrivo: (v / Rete.cambio(oggi) * (1 - Double(tra(0...10)) / 1_000)).centesimi,
                                registratoArrivo: d.aggiungendo(giorni: tra(0...2)), dichiarato: capita(0.4)))
                if capita(0.5) { passo(m.fatti[i].quando.addingTimeInterval([0.1, 5, 30, 60].randomElement(using: &caso)! * 3_600), .cambioAMano(i)) }
            }
            if capita(0.03) { let i = fatto(Fatto(genere: .rifiutato, dove: capita(0.5) ? .blu : .corrente, quando: ore(oggi), importo: -cifra(5...80), registrato: .distantFuture, chi: 12)); passo(m.fatti[i].quando, .wallet(i)) }
            // le cose di ogni mese
            if oggi.giorno == 27 { _ = fatto(Fatto(genere: .stipendio, dove: .corrente, quando: ore(oggi), importo: cifra(1_600...2_200), registrato: oggi)) }
            if oggi.giorno == 2 { _ = fatto(Fatto(genere: .affitto, dove: .corrente, quando: ore(oggi), importo: -mensili[0], registrato: oggi.aggiungendo(giorni: tra(0...2)))) }
            if oggi.giorno == 8 { _ = fatto(Fatto(genere: .abbonamento, dove: .oro, quando: ore(oggi), importo: -mensili[1], registrato: oggi.aggiungendo(giorni: 1))) }
            if oggi.giorno == 10 { _ = fatto(Fatto(genere: .piano, dove: .corrente, quando: ore(oggi), importo: -mensili[2], registrato: oggi.aggiungendo(giorni: tra(0...1)))) }

            guard oggi >= m.installata else { continue }
            if capita(0.5) { passo(ore(oggi, 7...23), capita(0.15) ? .aggiorna : .apri(guasto: capita(0.08) ? Dove.collegati.randomElement(using: &caso)! : nil)) }
            if capita(0.05) { passo(ore(oggi, 0...23), .automatismi) }
            if capita(0.03) { passo(ore(oggi), .riapri) }
            if capita(0.03) { passo(ore(oggi), .chiusa(tra(0...8))) }
            if capita(0.03) { passo(ore(oggi), .conta(Double(tra(0...300)))) }
            if capita(0.02) { passo(ore(oggi), .copia) }
            if capita(0.012) { passo(ore(oggi), .ripristina) }
            if capita(0.012) { passo(ore(oggi), .rinnova) }
            if capita(0.01) { passo(ore(oggi), .provaValuta) }
            if capita(0.004) { passo(ore(oggi), .eliminaCategoria(["Salute", "Abbigliamento", "Svago e cultura"].randomElement(using: &caso)!)) }
            if capita(0.002) { passo(ore(oggi), .eliminaStrumento) }
            if capita(0.002) { passo(ore(oggi), capita(0.5) ? .archivia(.oro) : .eliminaConto(.oro)) }
            if capita(0.002) { passo(ore(oggi), capita(0.5) ? .archivia(.svizzero) : .eliminaConto(.svizzero)) }
            if capita(0.001) { let d = capita(0.5) ? Dove.corrente : .blu; passo(ore(oggi), capita(0.5) ? .archivia(d) : .eliminaConto(d)) }
            if capita(oggi < m.collegata ? 0.15 : 0.03) { let n = 1_000 + g; passo(ore(oggi), .lista(n, giorni: tra(5...60))); if capita(0.3) { passo(ore(oggi.aggiungendo(giorni: tra(0...15))), .annulla(n)) } }
            if capita(0.004) { passo(ore(oggi), capita(0.5) ? .eliminaCollegamento : .mentreLegge([.eliminaCollegamento, .eliminaConto(.oro), .eliminaConto(.svizzero), .archivia(.oro)].randomElement(using: &caso)!)) }
            if capita(0.02) { passo(ore(oggi), .dueInsieme) }
            if capita(0.3), let i = m.fatti.indices.randomElement(using: &caso) {
                let a = tocco(i)
                if case .correggi(let i, let che) = a, capita(0.2) { passo(ore(oggi), .conEditorAperto(i, che)) } else { passo(ore(oggi), capita(0.15) ? .mentreLegge(a) : a) }
            }
            if capita(0.06), let i = m.fatti.indices.last(where: { m.fatti[$0].genere == .acquisto }) { passo(ore(oggi), .conEditorAperto(i, [.nota, .nome(perTutti: false)].randomElement(using: &caso)!)) }   // appena successo: la banca lo conferma proprio adesso
        }
        // gli estratti: l'utente li importa con comodo, qualche volta due volte, a pezzi o sulla carta sbagliata
        for n in 0..<chiusure(m).count {
            let c = chiusure(m)[n].al, quando = ore(c.aggiungendo(giorni: tra(3...25)))
            if capita(0.2) { passo(ore(c.aggiungendo(giorni: -tra(1...12))), .ultimiGiorni(n)); if capita(0.3) { passo(quando.addingTimeInterval(Double(tra(-100...100)) * 3_600), .annulla(-n - 1)) } }
            if capita(0.2) { passo(quando.addingTimeInterval(-3_600), .estrattoSbagliato(n, su: [.oro, .corrente, .blu].randomElement(using: &caso)!)) }
            if capita(0.8) { passo(quando, .estratto(n)) } else if let i = chiusure(m)[n].fatti.randomElement(using: &caso) { passo(quando, .conAnteprimaAperta(n, foto: i)) }
            if capita(0.2) { passo(quando.addingTimeInterval(Double(tra(1...200)) * 3_600), .estratto(n)) }
            if capita(0.15) { passo(quando.addingTimeInterval(Double(tra(1...200)) * 3_600), .annulla(n)) }
            if capita(0.15) { passo(quando.addingTimeInterval(Double(tra(-200...200)) * 3_600), .aZero) }
        }
        m.passi = m.passi.filter { $0.quando < m.fine }.enumerated().sorted { ($0.element.quando, $0.offset) < ($1.element.quando, $1.offset) }.map(\.element)
        return m

        /// Le altre strade da cui l'app viene a sapere di un pagamento con la carta.
        func fonti(_ i: Int) {
            let f = m.fatti[i], blu = f.dove == .blu
            if f.allaCassa != nil, !f.inViaggio { passo(f.quando, .wallet(i)); return }   // qui conta solo che cosa succede tra Wallet e l'addebito
            let tocco = f.dove != .svizzero && f.importo < 0 && capita(blu ? 0.6 : 0.3), foto = capita(0.3)
            if tocco { passo(f.quando, .wallet(i)) }
            if blu, f.importo < 0, capita(0.15) { passo(f.quando.addingTimeInterval(60), .notifica(i)) } else if !tocco, !foto, f.genere == .acquisto, !f.inViaggio, capita(0.1) { passo(f.quando.addingTimeInterval(Double(tra(1...10) * 3_600)), .aMano(i)) }
            if foto {
                passo(f.quando.addingTimeInterval([0.1, 1, 30, 80, 200, 400].randomElement(using: &caso)! * 3_600), .scontrino(i, leggibile: capita(0.85)))
                passo(f.quando.addingTimeInterval(Double(tra(20...500)) * 3_600), capita(0.4) ? .conRevisioneAperta(i) : .rivedi(i))
                if capita(0.1) { passo(f.quando.addingTimeInterval(Double(tra(2...600)) * 3_600), .eliminaScontrino(i, conSpesa: capita(0.5))) }
                if capita(0.1) { passo(f.quando.addingTimeInterval(Double(tra(2...600)) * 3_600), .rifoto(i)) }
            }
        }
        func tocco(_ i: Int) -> Azione {
            switch tra(0...9) {
            case 0, 1: .correggi(i, .nome(perTutti: capita(0.5)))
            case 2: .correggi(i, .giroconto)
            case 3: .correggi(i, .giorni(tra(-40...10)))
            case 4: .correggi(i, .importo(cifra(5...200)))
            case 5: .correggi(i, .conto([.corrente, .oro, .blu].randomElement(using: &caso)!))
            case 6: .correggi(i, .nota)
            default: .elimina(i)
            }
        }
    }

    /// Due volte nello stesso posto in pochi giorni, e Wallet dice un'altra cifra (la cauzione, il conto senza la mancia), o l'altra è poco più alta (può
    /// essere il conto con la mancia): di quale sia l'addebito che arriva prima non si sa.
    static func confuso(_ f: Fatto, _ fatti: [Fatto]) -> Bool {
        fatti.contains {
            $0.quando != f.quando && [.acquisto, .cena, .reso].contains($0.genere) && confondibili[f.chi].contains($0.chi) && $0.dove == f.dove
                && abs(Abbinamento.giorni(da: $0.quando, a: f.quando)) <= 5 && (f.allaCassa != nil || (abs(f.importo)...abs(f.importo) * 1.25).contains(abs($0.importo)) && $0.importo != f.importo)
        }
    }

    /// Le stesse notizie senza niente dell'utente, in un altro ordine: ogni scontrino, pagamento ed estratto arriva quando capita.
    static func rimescola(_ mondo: Mondo, _ seme: UInt64, senzaPassi: Set<Int>) -> Mondo {
        var caso = Caso(stato: seme), m = mondo
        let installata = m.installata
        func dopo(_ d: Date, _ ore: Int) -> Date { max(d, installata).addingTimeInterval(Double(Int.random(in: 1...ore * 60, using: &caso) * 60)) }
        let chiuse = chiusure(m)
        m.passi = mondo.passi.enumerated().compactMap { n, p in
            let passo: Passo? = switch p.azione {
            case .apri, .aggiorna: Passo(quando: dopo(m.installata, Int(m.fine.timeIntervalSince(m.installata) / 3_600)), azione: .apri(guasto: nil))
            case .wallet(let i): m.fatti[i].genere == .rifiutato || confuso(m.fatti[i], m.fatti) ? nil : p   // lo dice subito: l'app lo legge quando si apre
            // di due acquisti uguali vicini lo scontrino può prendere l'addebito dell'altro, secondo chi arriva prima
            case .scontrino(let i, _): m.fatti.indices.contains { $0 != i && m.fatti[$0].importo == m.fatti[i].importo && abs(Abbinamento.giorni(da: m.fatti[$0].quando, a: m.fatti[i].quando)) <= 5 } ? nil
                : Passo(quando: dopo(m.fatti[i].quando, 400), azione: .scontrino(i, leggibile: true))
            case .estratto(let n): Passo(quando: dopo(chiuse[n].al.aggiungendo(giorni: 2), 600), azione: p.azione)
            default: nil
            }
            return senzaPassi.contains(n) ? nil : passo
        }.sorted { $0.quando < $1.quando }
        return m
    }

    /// La carta blu chiude il 21: quando, e quali acquisti ci sono dentro (senza quelli tolti).
    static func chiusure(_ m: Mondo, tolti: Set<Int> = []) -> [(dal: Date, al: Date, fatti: [Int])] {
        var r: [(dal: Date, al: Date, fatti: [Int])] = [], dal = m.inizio, presi: Set<Int> = []
        var al = Ricorrenti.data(21, delMese: m.inizio)
        if al < m.inizio.aggiungendo(giorni: 5) { al = al.aggiungendo(mesi: 1) }
        while al < m.fine.aggiungendo(giorni: 40) {
            let suoi = m.fatti.indices.filter { !tolti.contains($0) && m.fatti[$0].dove == .blu && m.fatti[$0].registrato <= al && !presi.contains($0) }
            presi.formUnion(suoi)
            r.append((dal, al, suoi))
            (dal, al) = (al.aggiungendo(giorni: 1), al.aggiungendo(mesi: 1))
        }
        return r
    }
}

// MARK: - Internet

extension ProvaCaos {
    /// Risponde al posto di ogni server tranne le banche (`EnableBanking.finta`): cambi, prezzi, indirizzo del telefono. Nessuna richiesta esce dal Mac.
    nonisolated final class Rete: URLProtocol {
        /// Euro per un franco: ogni giorno un po' diverso.
        static func cambio(_ d: Date) -> Double { Double(10_700 + (Int(d.timeIntervalSince1970 / 86_400) * 7 % 13 - 6) * 10) / 10_000 }

        private static func rispondi(_ u: URLComponents) -> (Int, String) {
            let formato = formatoData("yyyy-MM-dd")
            switch u.host {
            case "1.1.1.1": return (200, "ip=203.0.113.7\n")
            case "api.frankfurter.dev" where u.path.contains(".."):
                let estremi = u.path.split(separator: "/").last!.components(separatedBy: "..").compactMap(formato.date)
                var g = estremi[0], righe: [String] = []
                let recenti = estremi[1].aggiungendo(giorni: -200)   // di cinque anni bastano le fini dei mesi
                while g <= min(estremi[1], Date()) {   // il sabato e la domenica la BCE non pubblica
                    if ![1, 7].contains(calendario.component(.weekday, from: g)), g > recenti || g.giorno > 25 { righe.append("\"\(formato.string(from: g))\":{\"EUR\":\(cambio(g))}") }
                    g = g.aggiungendo(giorni: 1)
                }
                return (200, "{\"rates\":{\(righe.joined(separator: ","))}}")
            case "query1.finance.yahoo.com":
                func numero(_ n: String) -> Double? { u.queryItems?.first { $0.name == n }?.value.flatMap(Double.init) }
                func prezzo(_ secondi: Double) -> Double { u.path.contains("CHFEUR") ? cambio(Date(timeIntervalSince1970: secondi)) : 50 }
                let ora = Date().timeIntervalSince1970, da = numero("period1") ?? ora - 86_400 * 400, giorni = Array(stride(from: da + 50_400, to: min(numero("period2") ?? ora, ora), by: 86_400))
                return (200, "{\"chart\":{\"result\":[{\"meta\":{\"currency\":\"EUR\",\"regularMarketPrice\":\(prezzo(ora)),\"regularMarketTime\":\(ora)},\"timestamp\":\(giorni),\"indicators\":{\"quote\":[{\"close\":\(giorni.map(prezzo))}]}}]}}")
            default: return (404, "")
            }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let (stato, testo) = Self.rispondi(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: stato, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(testo.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }
}

// MARK: - La vita

extension ProvaCaos {
    /// L'orologio finto che verifica.sh inserisce nel processo: per l'app «oggi» è il giorno del passo.
    enum Orologio {
        private static let scarto: @convention(c) (Double) -> Void = {
            guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "orologio_scarto") else { fatalError("manca l'orologio finto: si lancia con strumenti/verifica.sh") }
            return unsafeBitCast(f, to: (@convention(c) (Double) -> Void).self)
        }()
        static func vai(_ d: Date) { scarto(0); scarto(d.timeIntervalSince(Date()).rounded(.up)) }   // mai un attimo prima: a mezzanotte sarebbe ancora ieri
        static func torna() { scarto(0) }
    }

    /// Una riga su un conto: di uno spostamento ce ne sono due.
    struct Gamba {
        let fatto: Int, arrivo: Bool, dove: Dove, importo: Double, quando, registrata: Date
        var id: Int { fatto * 2 + (arrivo ? 1 : 0) }
    }

    /// Così si riconosce di chi è un movimento.
    struct Cifra: Hashable {
        let valuta: String, centesimi: Int
        init(_ importo: Double, _ valuta: String) { self.valuta = valuta; centesimi = Int((importo * 100).rounded()) }
        init(_ m: Movimento) { self.init(Abbinamento.nelConto(m), m.valutaOriginale ?? "EUR") }
    }

    /// Ciò che è arrivato all'app e ciò che l'utente ha deciso: da qui si sa che cosa deve mostrare. Una copia dei dati ne porta con sé una sua.
    struct Saputo {
        struct Importato { let numero: Int, codice: String, gambe: Set<Int> }
        /// `Gamba.id` date dalla banca, e quelle che l'utente ha eliminato: non devono tornare. Se poi ha annullato l'estratto da cui venivano, importarlo di
        /// nuovo può riportarle: l'anteprima gliele fa vedere.
        var banca: Set<Int> = [], eliminate: Set<Int> = [], rifatte: Set<Int> = []
        var importati: [Importato] = []
        /// Fatti detti da Wallet o da una notifica, fotografati, il cui scontrino è stato eliminato tenendo la spesa, o scritti a mano.
        var wallet: Set<Int> = [], fotografati: Set<Int> = [], tenuti: Set<Int> = [], aMano: Set<Int> = []
        /// `Gamba.id` dei cambi segnati dall'utente.
        var cambiati: Set<Int> = []
        /// Correzioni, per fatto.
        var importi: [Int: Double] = [:], giorni: [Int: Date] = [:], conti: [Int: Dove] = [:], note: [Int: String] = [:], giroconti: Set<Int> = []
        var nomi: [Int: (titolo: String, categoria: String)] = [:]
        /// Righe della lista di un conto di cui l'utente ha corretto giorno o cifra prima che le desse anche la banca: di com'erano l'app non ricorda niente, e
        /// quando la banca le manda sembrano altre. Lo stesso per uno scontrino fotografato dopo aver cambiato giorno al suo movimento.
        var irriconoscibili: Set<Int> = []
        /// Per negozio: vale per tutti i suoi movimenti, e chi l'ha avuta da una correzione «per tutti» la segue.
        var regole: [Int: (titolo: String, categoria: String)] = [:], perTutti: Set<Int> = []
        var divise: Set<Int> = [], scollegati: Set<Int> = []
        var contati = (quanti: 0.0, quando: Date.distantPast)
        var saldi: [Dove: Double] = [:], chiusi: Set<Dove> = [], categorieTolte: Set<String> = []

        /// Il movimento non c'è più, o torna com'era arrivato: ciò che l'utente ci aveva scritto se n'è andato con lui.
        mutating func dimentica(_ i: Int) {
            (importi[i], giorni[i], conti[i], note[i], nomi[i]) = (nil, nil, nil, nil, nil)
            giroconti.remove(i); perTutti.remove(i); divise.remove(i); scollegati.remove(i); irriconoscibili.remove(i)
        }
    }

    final class Vita {
        private let mondo: Mondo, tolti: Set<Int>, chiusure: [(dal: Date, al: Date, fatti: [Int])], racconta: Bool
        /// Dopo quelli del mondo, i pagamenti mensili delle due carte.
        private var fatti: [Fatto], gambe: [Gamba] = []
        /// Dopo ogni chiusura della carta blu: quanto si deve (col meno), o il credito di un reso, che scala dal mese dopo; e l'addebito che lo paga.
        private var blu: [(saldo: Double, addebito: Int?)] = []
        private var container: ModelContainer, ctx: ModelContext
        private var sa = Saputo(), copia: (dati: Data, sa: Saputo)?
        /// Quello che vale adesso per la banca: dopo un ripristino l'app può averne uno vecchio.
        private var consenso = 0
        private var inCasella: Set<Int> = [], consegnate: [Dove: Set<Int>] = [:], dati: [Dove: Double] = [:]
        private var guasto: Dove?, mentre: Azione?, errore: Error?
        private var siChiude: Int?, salvato: (dati: Data, sa: Saputo)?

        init(_ mondo: Mondo, tolti: Set<Int>, racconta: Bool) {
            (self.mondo, self.tolti, self.racconta) = (mondo, tolti, racconta)
            chiusure = ProvaCaos.chiusure(mondo, tolti: tolti)
            fatti = mondo.fatti
            container = Self.vuoto()
            ctx = ModelContext(container)
            // la carta oro si paga il 5 del mese dopo, la blu due settimane dopo la chiusura
            func paga(_ g: Fatto.Genere, _ giorno: Date, _ suoi: [Int], credito: Double = 0, _ su: Dove) -> (saldo: Double, addebito: Int?) {
                let totale = suoi.reduce(credito) { $0 + fatti[$1].importo }.centesimi
                guard totale < 0 else { return (totale, nil) }
                fatti.append(Fatto(genere: g, dove: .corrente, quando: giorno, importo: totale, registrato: giorno, arrivo: su, importoArrivo: -totale, registratoArrivo: giorno.aggiungendo(giorni: g == .saldoOro ? 1 : 0)))
                return (totale, fatti.count - 1)
            }
            for mese in 0...12 {
                let m = mondo.inizio.inizioMese.aggiungendo(mesi: mese)
                _ = paga(.saldoOro, m.aggiungendo(mesi: 1).aggiungendo(giorni: 4), mondo.fatti.indices.filter { !tolti.contains($0) && fatti[$0].dove == .oro && fatti[$0].registrato >= m && fatti[$0].registrato < m.inizioMeseSuccessivo }, .oro)
            }
            for c in chiusure { blu.append(paga(.saldoBlu, calendario.startOfDay(for: c.al).aggiungendo(giorni: 14), c.fatti, credito: max(0, blu.last?.saldo ?? 0), .blu)) }
            for (i, f) in fatti.enumerated() where !tolti.contains(i) {
                // la banca lavora a tutte le ore: una riga può comparire a metà giornata
                func alle(_ d: Date, _ k: Int) -> Date { calendario.startOfDay(for: d).addingTimeInterval(Double((i + k) * 7 % 20) * 3_600) }
                gambe.append(Gamba(fatto: i, arrivo: false, dove: f.dove, importo: f.importo, quando: f.quando, registrata: f.registrato == .distantFuture ? .distantFuture : max(alle(f.registrato, 0), f.quando)))
                if let a = f.arrivo { gambe.append(Gamba(fatto: i, arrivo: true, dove: a, importo: f.importoArrivo, quando: f.quando, registrata: max(alle(f.registratoArrivo, 3), f.quando))) }
            }
        }

        private static func vuoto() -> ModelContainer { try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)) }
        private func tutti<T: PersistentModel>(_: T.Type) -> [T] { (try? ctx.fetch(FetchDescriptor<T>())) ?? [] }
        /// Durante un controllo niente cambia: conti e scontrini si cercano una volta sola.
        private var fermi: (conti: [Dove: Conto], conSpesa: Set<Int>)?
        private func conto(_ d: Dove) -> Conto? {
            if let fermi { return fermi.conti[d] }
            return switch d {
            case .contanti: DatiIniziali.contoContanti(in: ctx)
            case .blu: tutti(Conto.self).first { $0.nome == "Diners Club" }
            default: tutti(Conto.self).first { $0.ebImpronta == "h-\(d)" } ?? (d == .corrente ? tutti(Conto.self).first { $0.nome == "Banca Verde" && $0.ebImpronta == nil } : nil)
            }
        }

        // MARK: Giorno per giorno

        func vivi(senzaPassi: Set<Int>) async throws {
            Orologio.vai(mondo.installata)
            try await installa()
            raccontaCambi()
            for (n, p) in mondo.passi.enumerated() where !senzaPassi.contains(n) {
                if consenso == 0, p.quando >= mondo.collegata {
                    Orologio.vai(mondo.collegata)
                    if racconta { print("—  \(Date().breve)  collega la banca") }
                    try collega()
                    await aggiorna()
                    raccontaCambi()
                    try controlla()
                }
                Orologio.vai(p.quando)
                if racconta { print("\(n)  \(p.quando.formatted(date: .numeric, time: .shortened))  \(descrivi(p.azione))") }
                try await esegui(p.azione)
                raccontaCambi()
                try controlla()
            }
            try await concludi()
        }

        private var visti: Set<String> = []
        private func raccontaCambi() {
            guard racconta else { return }
            let ora = Set(tutti(Movimento.self).map(descrivi))
            for (segno, righe) in [("−", visti.subtracting(ora)), ("+", ora.subtracting(visti))] { for r in righe.sorted() { print("      \(segno) \(r)") } }
            visti = ora
        }

        private func installa() async throws {
            for k in ["budget.mese", "consigli.chiusi", "cambio.CHF", Contanti.chiaveAutomatici, "banche.problemi", Prezzi.chiaveUltimoAggiornamento] { UserDefaults.standard.removeObject(forKey: k) }
            Portachiavi.finto = [:]
            (CredenzialiEnableBanking.applicationId, CredenzialiEnableBanking.chiavePrivata) = ("prova", "prova")
            try? FileManager.default.removeItem(at: Casella.cartella)
            _ = try Casella.chiave()
            Sincronizzazione.eliminati = []
            EnableBanking.pausa = .zero
            EnableBanking.finta = { [unowned self] in rispondi($0, $1) }

            DatiIniziali.inserisciSeVuoto(ctx)
            try conta(mondo.contanti)
            ctx.insert(Conto(nome: "Diners Club", tipo: .carta, istituto: "Diners Club", ordine: 9))
            if mondo.collegata > mondo.installata { ctx.insert(Conto(nome: "Banca Verde", tipo: .corrente, istituto: "Banca Verde")) } else { try collega() }
            let s = Strumento(nome: "ETF Mondo", isin: "", tipo: .etf, piattaforma: "Degiro"), p = PianoPAC(nome: "Degiro", piattaforma: "Degiro", importoMensile: -(mondo.fatti.first { $0.genere == .piano }?.importo ?? -200), giorno: 10), a = AllocazionePAC(percentuale: 100, validaDal: Date())
            s.ticker = "PROVA"
            ctx.insert(s); ctx.insert(p); ctx.insert(a)
            (p.conto, p.ultimaGenerazione, a.piano, a.strumento) = (conto(.corrente), Date().inizioMese, p, s)
            try ctx.save()
            // la prima volta l'app chiede di quale conto è ogni carta: finché non lo sa, due caffè uguali con due carte possono sembrarle uno (vedi `Pagamenti.autoverifica`)
            for (nome, d) in carte { if let c = conto(d) { Pagamenti.assegna(nome, a: c, in: ctx) } }
            await aggiorna()
            try controlla()
        }
        private let carte = ["Banca Verde Debit": Dove.corrente, "Carta Oro": .oro, "Carta Blu": .blu]

        /// Come `CollegaBancaView`: la prima volta nascono i conti, al rinnovo l'app deve riconoscerli da sola.
        private func collega() throws {
            let vecchia = tutti(ConnessioneBanca.self).first
            consenso += 1
            let s = Collegamento.finta("s\(consenso)", [("corrente-\(consenso)", "IT60X0542811101000000123456", "EUR", "CACC", ["h-corrente"]), ("svizzero-\(consenso)", "IT28W8000000292100645211151", "CHF", "CACC", ["h-svizzero"]),
                                                        ("oro-\(consenso)", nil, "EUR", "CARD", ["h-oro"])])
            let p = Collegamento.proponi(s, banca: "Banca Verde", rinnovata: vecchia, conti: tutti(Conto.self))
            var scelte = p.scelte
            for d in sa.chiusi { scelte["\(d)-\(consenso)"] = .nonImportare }   // l'ha tolto l'utente
            try esigi(vecchia == nil || p.certa || !sa.chiusi.isEmpty, "rinnovo", "conti non riconosciuti")
            _ = Collegamento.salva(s, banca: "Banca Verde", paese: "IT", scadenza: Date().aggiungendo(giorni: 180), scelte: scelte, rinnovata: vecchia, in: ctx)
        }

        /// «Aggiorna adesso».
        private func aggiorna() async {
            await Sincronizzazione.sincronizzaOra(in: ctx)
            letto()
        }

        private func leggi() async {
            await Pagamenti.leggi(in: ctx)
            for x in Pagamenti.carteDaAssegnare(in: ctx) {
                guard let d = carte[x.nome], !sa.chiusi.contains(d), let c = conto(d) else { continue }
                Pagamenti.assegna(x.nome, a: c, in: ctx)
            }
            sa.wallet.formUnion(inCasella)
            inCasella = []
        }

        /// Come `Avvio.lavori`.
        private func apri() async {
            await leggi()
            GeneratoreRicorrenze.genera(in: ctx)
            await Prezzi.scaricaCambiMancanti(in: ctx)
            await Sincronizzazione.sincronizzaSeServe(in: ctx)
            letto()
            await Contabilita.applicaCambiStorici(in: ctx)
            await PAC.generaSeServe(in: ctx)
            await Prezzi.aggiornaSeVecchi(in: ctx)
            Contabilita.aggiornaSnapshot(in: ctx)
        }

        /// Quando è arrivato tutto.
        private func concludi() async throws {
            for (giorni, finale) in [(9, false), (60, false), (90, true)] {
                Orologio.vai(mondo.fine.aggiungendo(giorni: giorni))
                if racconta { print("—  \(Date().breve)  arriva il resto") }
                if tutti(ConnessioneBanca.self).first?.sessionId != "s\(consenso)" { try collega() }   // ripristinata una copia col consenso di prima
                await apri()
                try controlla()
                for n in chiusure.indices { try await esegui(.estratto(n)) }
                await apri()
                raccontaCambi()
                try controlla(finale: finale)
            }
        }

        private func esegui(_ a: Azione) async throws {
            switch a {
            case .wallet, .notifica, .aggiorna, .automatismi: break
            default: await leggi()   // per fare qualunque cosa si apre l'app, e per prima cosa legge ciò che hanno detto Wallet e le notifiche
            }
            switch a {
            case .apri(let g):
                guasto = g
                await apri()
                guasto = nil
            case .aggiorna: await aggiorna()
            case .mentreLegge(let b):
                mentre = b
                await aggiorna()
                mentre = nil
                if let e = errore { errore = nil; throw e }
            case .automatismi:
                await Automatismi.esegui(in: ctx)
                try await uguale("ripetere", "Automatismi.esegui una seconda volta") { await Automatismi.esegui(in: self.ctx) }
                if tutti(ConnessioneBanca.self).first?.sessionId == "s\(consenso)" {
                    await aggiorna()
                    try await uguale("ripetere", "la stessa lettura della banca una seconda volta") { await self.aggiorna() }
                }
            case .wallet(let i): try deposita(i, .wallet)
            case .notifica(let i): try deposita(i, .notifica)
            case .scontrino(let i, let leggibile): await fotografa(i, leggibile)
            case .rivedi(let i): if let salva = rivedi(i) { salva() }
            case .conRevisioneAperta(let i):
                let salva = rivedi(i)
                await apri()
                salva?()
            case .conEditorAperto(let i, let che):
                let salva = correggi(i, che)
                await apri()
                salva?()
            case .conAnteprimaAperta(let n, let i): try await importa(n, su: .blu) { await self.apri(); await self.fotografa(i, true) }
            case .dueInsieme:
                async let uno: Void = apri()
                async let due: Void = aggiorna()
                async let tre: Void = Automatismi.esegui(in: ctx)
                _ = await (uno, due, tre)
            case .estratto(let n): try await importa(n, su: .blu)
            case .ultimiGiorni(let n): try await importa(n, su: .blu, parziale: true)
            case .estrattoSbagliato(let n, let d):
                guard !sa.importati.contains(where: { $0.numero == n || $0.numero == -n - 1 }), !sa.chiusi.contains(d) else { return }
                await Automatismi.esegui(in: ctx)
                let quanti = sa.importati.count
                try await uguale("annullare", "importare un estratto (\(d)) e annullarlo", conRegole: false) {
                    try await self.importa(n, su: d)
                    if self.sa.importati.count > quanti { try await self.annulla(self.sa.importati.last!) }
                }
            case .lista(let n, let giorni): try await lista(n, giorni: giorni)
            case .aMano(let i):
                // «Trattoria Rossi» scritto a mano può essere il bonifico al proprietario: se ce n'è uno uguale non si può sapere
                guard !fatti.contains(where: { $0.genere == .bonifico && $0.importo == fatti[i].importo }), !tolti.contains(i), !sa.chiusi.contains(fatti[i].dove), conto(fatti[i].dove) != nil, !gambe.contains(where: { $0.fatto == i && (vista($0) || sa.eliminate.contains($0.id)) }) else { return }
                // come `MovimentoEditorView`: un movimento nuovo
                let f = fatti[i], m = Movimento(data: f.quando, importo: f.importo, tipo: .spesa, titolo: negozi[f.chi].nome, origine: .manuale, stato: .confermato)
                Contabilita.imposta(m, importoInValuta: f.importo, valuta: f.dove.valuta)
                ctx.insert(m)
                (m.conto, m.categoria) = (conto(f.dove), Classificatore.categoria(nome: "Altro", in: ctx))
                sa.aMano.insert(i)
            case .rifoto(let i):
                guard let prima = scontrino(i), prima.statoRaw == "" else { return }   // di uno ancora da controllare non si sa abbastanza per dire che è lo stesso
                await Automatismi.esegui(in: ctx)
                try await uguale("due foto", "lo stesso scontrino fotografato due volte, e la seconda foto eliminata") {
                    let s = await self.leggi(prima.testoOCR)
                    try self.esigi(s.statoRaw == Scontrino.daControllare && s.movimento == nil, "due foto", "la seconda conta già: \(s.statoRaw) \(s.movimento.map(self.descrivi) ?? "")")
                    SalvataggioScansione.elimina(s, conSpesa: true, in: self.ctx)
                    await Automatismi.esegui(in: self.ctx)
                }
            case .annulla(let n): if let i = sa.importati.first(where: { $0.numero == n }) { try await annulla(i) }
            case .rinnova:
                guard consenso > 0 else { return }
                try collega()
                await aggiorna()
            case .copia:
                try ctx.save()
                copia = (try BackupAperto.codifica(BackupAperto.archivio(container) { _, _ in }), sa)
                let qui = (container, ctx)
                try await uguale("copia", "una copia ripristinata subito", conRegole: true, tutto: true) { try self.ripristina() }
                (container, ctx) = qui
            case .ripristina: if copia != nil { try ripristina() }
            case .riapri: ctx = ModelContext(container)   // ciò che non era salvato è perso
            case .chiusa(let n):
                siChiude = n
                await apri()
                siChiude = nil
                guard let s = salvato else { return }
                salvato = nil
                try riparti(s.dati, s.sa)
                Orologio.vai(Date().addingTimeInterval(300))   // e poi la riapre
                await apri()
            default: try utente(a)
            }
            try ctx.save()
        }

        private func ripristina() throws { try riparti(copia!.dati, copia!.sa) }
        private func riparti(_ dati: Data, _ saputo: Saputo) throws {
            let nuovo = Self.vuoto(), archivio = try BackupAperto.decodifica(dati)
            try BackupAperto.ricostruisci(archivio, in: ModelContext(nuovo)) { _ in nil }
            Sincronizzazione.eliminati = Set(archivio.idEliminati ?? [])
            (container, ctx, sa) = (nuovo, ModelContext(nuovo), saputo)
        }

        // MARK: Le strade da cui arriva un fatto

        private func deposita(_ i: Int, _ fonte: PagamentoGrezzo.Fonte) throws {
            let f = fatti[i]
            guard !tolti.contains(i) else { return }
            let nome = f.anonimo ? nil : negozi[f.chi].nome, (importo, valuta) = f.cassa, carta = carte.first { $0.value == f.dove }?.key
            try Casella.deposita(fonte == .wallet ? PagamentoGrezzo(ricevutoIl: f.quando, fonte: .wallet, importo: importo, valuta: valuta, esercente: nome, carta: carta)
                                 : PagamentoGrezzo(ricevutoIl: f.quando.addingTimeInterval(60), fonte: .notifica, carta: carta, testo: "Hai speso \(importo.formatted(.number.precision(.fractionLength(2)).locale(localeIT))) \(valuta == "EUR" ? "€" : valuta) presso \(negozi[f.chi].nome.uppercased())"))
            inCasella.insert(i)
        }

        private func testo(_ i: Int, leggibile: Bool) -> String {
            let f = fatti[i], n = negozi[f.chi], t = f.cassa.importo.formatted(.number.precision(.fractionLength(2)).locale(localeIT).grouping(.never))
            let franchi = f.cassa.valuta == "CHF" ? "CHF " : ""
            let parti = [n.scontrino, "DOCUMENTO COMMERCIALE", f.genere == .reso ? "emesso per RESO MERCE" : "di vendita o prestazione", "\(n.riga) \(t)", leggibile ? "TOTALE COMPLESSIVO \(franchi)\(t)" : "TDTALC \(franchi)",
                         "PAGAMENTO \(f.dove == .contanti ? "CONTANTE" : "ELETTRONICO") \(franchi)\(t)", formatoData("dd-MM-yyyy HH:mm").string(from: f.quando)]
            return parti.joined(separator: "\n")
        }

        private func scontrino(_ i: Int) -> Scontrino? { sa.fotografati.contains(i) ? tutti(Scontrino.self).first { $0.testoOCR == testo(i, leggibile: true) || $0.testoOCR == testo(i, leggibile: false) } : nil }

        private func fotografa(_ i: Int, _ leggibile: Bool) async {
            guard !tolti.contains(i), !sa.fotografati.contains(i), Date() >= fatti[i].quando, fatti[i].allaCassa == nil || fatti[i].inViaggio else { return }
            _ = await leggi(testo(i, leggibile: leggibile))
            sa.fotografati.insert(i)
            if sa.giorni[i] != nil { sa.irriconoscibili.insert(i) }   // l'utente ha detto che era un altro giorno, lo scontrino dice quello vero
        }
        /// Il testo è già riconosciuto.
        private func leggi(_ testo: String) async -> Scontrino {
            let s = Scontrino(negozio: "", data: Date(), totale: 0)
            s.statoRaw = Scontrino.daLeggere
            ctx.insert(s)
            await CodaScontrini.chiudi([s], testo.components(separatedBy: "\n"), in: ctx)
            return s
        }

        /// Come `RevisioneScontrinoView`: l'utente scrive il totale stampato e la pagina cerca da sola l'addebito. Restituisce «Salva».
        private func rivedi(_ i: Int) -> (() -> Void)? {
            guard let s = scontrino(i), s.statoRaw == Scontrino.daControllare else { return nil }
            var r = ScontrinoInRevisione.rivedi(s, in: ctx)
            (r.totale, r.valuta, r.data, r.inContanti) = (fatti[i].cassa.importo, fatti[i].cassa.valuta, fatti[i].quando, fatti[i].dove == .contanti)
            if s.movimento?.idEsterno == nil {
                let p = r.pagamentoTrovato(in: ctx)
                (r.proposto, r.pagamento) = (p?.movimento, p.flatMap { $0.nome || $0.unico ? $0.movimento : nil })
            }
            if r.inContanti { r.pagamento = nil }
            return { [unowned self] in
                guard s.esiste else { return }
                SalvataggioScansione.salva(r, in: s, daUtente: true, context: ctx)
                Contanti.aggiorna(in: ctx)
            }
        }

        /// Come `ImportaEstrattoView`. `parziale`: il file degli ultimi giorni, senza saldi, prima che il mese si chiuda.
        private func importa(_ n: Int, su d: Dove, parziale: Bool = false, intanto: () async throws -> Void = {}) async throws {
            let c = chiusure[n], ora = Date(), dal = parziale ? max(c.dal, calendario.startOfDay(for: ora).aggiungendo(giorni: -8)) : c.dal
            guard parziale || ora > c.al.aggiungendo(giorni: 1), !sa.chiusi.contains(d), let conto = conto(d) else { return }
            let suoi = !parziale ? c.fatti : mondo.fatti.indices.filter { !tolti.contains($0) && fatti[$0].dove == .blu && max(fatti[$0].registrato, fatti[$0].quando) <= ora && fatti[$0].quando >= dal }
            var gambe = Set(suoi.map { $0 * 2 })
            var e = ParserEstratto.Estratto(righe: suoi.map { .init(data: calendario.startOfDay(for: fatti[$0].quando), descrizione: negozi[fatti[$0].chi].estratto, importo: fatti[$0].importo) },
                                            emittente: "Diners Club", cifre: "11001", dal: dal, al: parziale ? ora : c.al)
            if !parziale {
                let prima: (saldo: Double, addebito: Int?) = n == 0 ? (0, nil) : blu[n - 1]
                if let a = prima.addebito { e.righe.append(.init(data: fatti[a].quando, descrizione: "ADDEBITO IN C/C SALVO BUON FINE", importo: -fatti[a].importo)); gambe.insert(a * 2 + 1) }
                (e.saldoIniziale, e.saldoFinale) = (prima.saldo, blu[n].saldo)
            }
            guard !e.righe.isEmpty else { return }
            let letto = EstrattoLetto(nomeFile: "estratto \(n)\(parziale ? " parziale" : "")", estratto: e, firma: ImportEstratto.firma(e)), voci = ImportEstratto.voci(letto, su: conto, in: ctx)
            // anche se non c'è niente di nuovo l'app lo dice, e il pulsante è spento
            guard voci.contains(where: \.inclusa) else { return }
            try await intanto()
            let i = ImportEstratto.importa(letto, voci, su: conto, in: ctx)
            sa.importati.append(.init(numero: parziale ? -n - 1 : n, codice: i.codice, gambe: gambe))
            await poi()
        }

        /// Le righe che la banca ha già contabilizzato, come le scrive il suo sito: nessun saldo, nessun riferimento.
        private func lista(_ n: Int, giorni: Int) async throws {
            let ora = Date(), dal = calendario.startOfDay(for: ora).aggiungendo(giorni: -giorni), stile = mondo.stili[.corrente]!
            guard !sa.chiusi.contains(.corrente), let c = conto(.corrente), !sa.importati.contains(where: { $0.numero == n }) else { return }
            let sue = gambe.filter { $0.dove == .corrente && $0.registrata <= ora && $0.registrata >= dal }
            var e = ParserEstratto.Estratto()
            e.righe = sue.map { .init(data: calendario.startOfDay(for: $0.registrata), descrizione: testoBanca($0, 0, stile), importo: $0.importo) }
            let letto = EstrattoLetto(nomeFile: "lista \(n)", estratto: e, firma: ImportEstratto.firma(e, colonne: "data|testo|importo"), colonne: .init()), voci = ImportEstratto.voci(letto, su: c, in: ctx)
            guard voci.contains(where: \.inclusa) else { return }
            let i = ImportEstratto.importa(letto, voci, su: c, in: ctx)
            sa.importati.append(.init(numero: n, codice: i.codice, gambe: Set(sue.map(\.id))))
            await poi()
        }

        private func poi() async {
            await Contabilita.applicaCambiStorici(in: ctx)
            await Automatismi.esegui(in: ctx)
            Contabilita.aggiornaSnapshot(in: ctx)
        }

        private func annulla(_ x: Saputo.Importato) async throws {
            guard let i = tutti(Importazione.self).first(where: { $0.codice == x.codice }) else { throw Rotta(regola: "importazione", dettaglio: "\(x.numero) non c'è più") }
            ImportEstratto.annulla(i, in: ctx)
            sa.importati.removeAll { $0.codice == x.codice }
            if x.numero < 1_000 { let tolte = sa.eliminate.intersection(x.gambe); sa.eliminate.subtract(tolte); sa.rifatte.formUnion(tolte) }
            for g in x.gambe where !sa.importati.contains(where: { $0.gambe.contains(g) }) {
                let i = g / 2, resta = sa.banca.contains(g) || sa.wallet.contains(i) || sa.fotografati.contains(i) || sa.tenuti.contains(i) || sa.aMano.contains(i)
                if !resta || sa.irriconoscibili.contains(i) { sa.dimentica(i) }   // con la riga corretta dall'utente se ne vanno le correzioni; se la banca l'aveva mandata, resta la sua
                else if sa.importi[i] != nil { sa.irriconoscibili.insert(i) }   // aspetta di nuovo l'addebito, ma con la cifra dell'utente
            }
            await poi()
        }

        // MARK: L'utente

        private func utente(_ a: Azione) throws {
            switch a {
            case .correggi(let i, let che): correggi(i, che)?()
            case .dividi(let i):
                guard sa.importi[i] == nil, !sa.divise.contains(i), let m = bersaglio(i), m.tipo == .spesa, let r = fatti.first(where: { $0.cena == i }) else { return }
                Rimborsi.dividi(m, quotaAltri: r.importo * Double(fatti[i].altri))
                if i % 2 == 0 { Rimborsi.imposta(m, persone: persone.prefix(fatti[i].altri).map { $0.capitalized }.joined(separator: ", ")) }
                try ctx.save()
                Rimborsi.abbina(in: ctx, dal: m.data)
                sa.divise.insert(i)
                sa.note[i] = nil   // la nota porta i nomi
            case .scollega(let i):
                guard let m = bersaglio(i), m.rimborsoDi != nil else { return }
                Rimborsi.scollega(m)
                Consigli.nascondi(Rimborsi.idProposta(m))
                sa.scollegati.insert(i)
            case .elimina(let i):
                guard let m = bersaglio(i) else { return }
                if m.idEsterno != nil, !sa.irriconoscibili.contains(i) { sa.eliminate.insert(i * 2) }   // di quelle resta la riga della banca
                sa.wallet.remove(i); sa.tenuti.remove(i); sa.aMano.remove(i); sa.cambiati.remove(i * 2); sa.dimentica(i)
                Contabilita.elimina(m, in: ctx)
                Contanti.aggiorna(in: ctx)
            case .eliminaScontrino(let i, let conSpesa):
                guard let s = scontrino(i) else { return }
                let mia = gambe.first { $0.fatto == i }!, altra = conWallet(mia) || confermata(mia) || sa.aMano.contains(i)   // resta il movimento di Wallet o della banca, con ciò che l'utente ci ha scritto
                if SalvataggioScansione.spesaNata(da: s) != nil { if !conSpesa { sa.tenuti.insert(i) } else if !altra { sa.dimentica(i) } }
                sa.fotografati.remove(i)
                SalvataggioScansione.elimina(s, conSpesa: conSpesa, in: ctx)
                Contanti.aggiorna(in: ctx)
            case .conta(let v): try conta(v)
            case .eliminaCategoria(let nome):
                guard let c = tutti(Categoria.self).first(where: { $0.nome == nome }), let altro = tutti(Categoria.self).first(where: { $0.chiave.hasPrefix("Altro") }) else { return }
                Categorie.elimina(c, spostandoIn: altro, in: ctx)
                sa.categorieTolte.insert(nome)
            case .archivia(let d), .eliminaConto(let d):
                guard !sa.chiusi.contains(d), let c = conto(d) else { return }
                if case .archivia = a { Conti.archivia(c, in: ctx) } else {
                    Conti.elimina(c, in: ctx)
                    if d == .blu || d == .corrente { sa.importati.removeAll { ($0.numero < 1_000) == (d == .blu) } }
                    for (i, suo) in sa.conti where suo == d { sa.dimentica(i); sa.rifatte.insert(i * 2) }   // l'aveva spostato qui l'utente: la banca lo rimanda dov'era, se è recente
                    for i in fatti.indices where fatti[i].dove == d { sa.dimentica(i) }   // se ne arriva poi lo scontrino è una spesa nuova, con la sua cifra
                }
                sa.chiusi.insert(d)
                sa.saldi[d] = nil
            case .eliminaCollegamento:
                for c in tutti(ConnessioneBanca.self) { Collegamento.elimina(c, in: ctx) }
                sa.saldi = [:]   // da qui il saldo segue i movimenti
            case .eliminaStrumento: for s in tutti(Strumento.self) { ctx.delete(s) }
            case .cambioAMano(let i):
                let f = fatti[i]
                guard !tolti.contains(i), let a = f.arrivo, sa.chiusi.isDisjoint(with: [f.dove, a]), sa.eliminate.isDisjoint(with: [i * 2, i * 2 + 1]), sa.importi[i] == nil, sa.giorni[i] == nil, sa.conti[i] == nil, let da = conto(f.dove), let verso = conto(a) else { return }
                Conti.cambia(-f.importo, da: da, f.importoArrivo, a: verso, il: f.quando, in: ctx)
                sa.cambiati.formUnion([i * 2, i * 2 + 1])
            case .aZero:
                guard !sa.chiusi.contains(.blu), let c = conto(.blu) else { return }
                for m in ImportEstratto.mancanti(in: ctx, oggi: Date()) where m.conto === c && m.noti == 0 { ImportEstratto.segnaAZero(m, in: ctx) }
            case .provaValuta:
                guard let c = conto(.blu), !c.movimenti.contains(where: { $0.valutaOriginale != nil }) else { return }   // andata e ritorno, un pagamento in franchi non si distingue più
                let prima = c.movimenti.map(Cifra.init), rimborsato = c.movimenti.map(\.rimborsato), importi = c.movimenti.map(\.importo)
                Conti.cambiaValuta(di: c, in: "CHF")
                Conti.cambiaValuta(di: c, in: "EUR")
                try esigi(c.movimenti.map(Cifra.init) == prima && c.movimenti.map(\.rimborsato) == rimborsato && c.movimenti.map(\.importo) == importi, "valuta", "cambiata e rimessa com'era: \(c.movimenti.map(\.importo)) invece di \(importi)")
            default: break
            }
            try ctx.save()
        }

        private func conta(_ v: Double) throws {
            Contanti.conta(v, alle: Date(), in: ctx)
            try ctx.save()
            sa.contati = (v, Date())
        }

        /// Come `MovimentoEditorView`: si apre sul movimento, l'utente cambia una cosa. Restituisce «Salva».
        private func correggi(_ i: Int, _ che: Modifica) -> (() -> Void)? {
            guard let m = bersaglio(i), !m.scontrinoInSospeso else { return nil }
            let f = fatti[i], arrivato = m.idEsterno != nil, aperto = Correzioni.Modifica(m), soloFile = f.dove != .blu && !sa.banca.contains(i * 2)
            var x = aperto, tutti = !Classificatore.correzioneSoloQui(m)
            /// Ciò che da qui in poi si deve vedere.
            var segna: (inout Saputo) -> Void
            switch che {
            case .nome(let perTutti):
                guard f.genere == .acquisto || f.genere == .cena, m.tipo == .spesa else { return nil }
                let nuovo = (titolo: "\(perTutti ? "Il mio" : "Solo") \(negozi[f.chi].nome) \(i)", categoria: ["Regali", "Istruzione", "Viaggi"][i % 3])
                (x.scelta.titolo, x.scelta.categoria, x.scelta.sottocategoria, tutti) = (nuovo.titolo, Classificatore.categoria(nome: nuovo.categoria, in: ctx), "", perTutti)
                segna = { if perTutti { $0.regole[f.chi] = nuovo; $0.perTutti.insert(i); $0.nomi[i] = nil } else { $0.nomi[i] = nuovo; $0.perTutti.remove(i) } }
            case .giroconto:
                guard f.genere == .acquisto, m.tipo == .spesa else { return nil }
                (x.scelta.tipo, x.scelta.categoria, x.scelta.sottocategoria, tutti) = (.giroconto, nil, "", false)
                segna = { $0.giroconti.insert(i); $0.nomi[i] = nil; $0.perTutti.remove(i) }
            case .giorni(let k):
                // prima che arrivi la banca il giorno serve a riconoscere l'addebito: se l'utente lo sbaglia, l'app non può più capire che è lo stesso acquisto
                guard arrivato, m.data.aggiungendo(giorni: k) <= Date() else { return nil }
                x.data = m.data.aggiungendo(giorni: k)
                segna = { [x] in $0.giorni[i] = x.data; if soloFile { $0.irriconoscibili.insert(i) } }
            case .importo(let v):
                // una cifra diversa da quella che la banca deve ancora dare: l'app non può sapere che è la stessa spesa
                guard arrivato, f.arrivo == nil else { return nil }
                x.importo = x.importo < 0 ? -v : v
                segna = { [x] in $0.importi[i] = x.importo; if soloFile { $0.irriconoscibili.insert(i) } }
            case .conto(let d):
                guard arrivato, f.genere == .acquisto, f.dove != .svizzero, !sa.chiusi.contains(d), let c = conto(d), c !== m.conto else { return nil }
                (x.conto, x.valuta) = (c, c.valuta)
                segna = { $0.conti[i] = d }
            case .nota:
                x.nota = "promemoria \(i)"
                segna = { [x] in $0.note[i] = x.nota }
            }
            return { [unowned self, x, tutti] in
                let vivo = m.esiste
                Correzioni.salva(x, aperto: aperto, perTutti: tutti, in: m, context: ctx)
                Contanti.aggiorna(in: ctx)
                if vivo { segna(&sa) }
            }
        }

        // MARK: La banca

        private func saldo(_ d: Dove) -> Double {
            let ora = Date()
            return gambe.reduce([.corrente: 1_000, .svizzero: 500][d] ?? 0) { $1.dove == d && $1.registrata <= ora ? $0 + $1.importo : $0 }.centesimi
        }

        /// Ciò che la banca ha dato in questa lettura è arrivato, se il conto è ancora dell'app.
        private func letto() {
            sa = finora()
            (consegnate, dati) = ([:], [:])
        }
        private func finora() -> Saputo {
            var s = sa
            for (d, ids) in consegnate where conto(d)?.ebAccountUid != nil { s.banca.formUnion(ids) }
            for (d, v) in dati where conto(d)?.ebAccountUid != nil { s.saldi[d] = v }
            return s
        }

        private func rispondi(_ percorso: String, _ q: [String: String]) -> (Int, String) {
            if let n = siChiude {
                // ciò che le richieste di prima hanno portato è già salvato
                if n == 0, let d = try? BackupAperto.codifica(BackupAperto.archivio(container) { _, _ in }) { salvato = (d, finora()) }
                siChiude = n == 0 ? nil : n - 1
            }
            let p = percorso.split(separator: "/").map(String.init)
            guard p.count == 3, p[0] == "accounts" else { return (200, #"{"status":"AUTHORIZED"}"#) }
            let nome = p[1].split(separator: "-"), d = Dove.collegati.first { "\($0)" == nome[0] }!
            guard Int(nome[1]) == consenso else { return (401, #"{"error":"EXPIRED_SESSION"}"#) }
            if p[2] == "balances" {
                dati[d] = d == .oro ? -abs(saldo(d)) : saldo(d)   // di una carta la banca può scrivere il debito col più o col meno: l'app non può sapere se è un credito
                return (200, "{\"balances\":[{\"balance_type\":\"CLBD\",\"balance_amount\":{\"currency\":\"\(d.valuta)\",\"amount\":\"\(saldo(d))\"}}]}")
            }
            if let a = mentre {
                mentre = nil
                do { try utente(a) } catch { errore = error }
            }
            if guasto == d { return (500, #"{"error":"ASPSP_ERROR"}"#) }
            let tutte = righe(d, dal: q["date_from"]!), da = Int(q["continuation_key"] ?? "0")!, a = min(da + 50, tutte.count)
            if a == tutte.count { consegnate[d] = Set(tutte.compactMap(\.gamba)) }
            return (200, "{\"transactions\":[\(tutte[da..<a].map(\.json).joined(separator: ","))],\"continuation_key\":\(a < tutte.count ? "\"\(a)\"" : "null")}")
        }

        /// Le righe di un conto come le dà adesso la banca, dalla più recente. `gamba` nil: non è ancora contabilizzata, o è una gemella.
        private func righe(_ d: Dove, dal: String) -> [(json: String, gamba: Int?)] {
            let ora = Date(), oggi = calendario.startOfDay(for: ora), stile = mondo.stili[d]!, iso = EnableBanking.giornoISO
            var r: [(json: String, gamba: Int?)] = [], posto: [Date: Int] = [:]
            for g in gambe.filter({ $0.dove == d && $0.quando <= ora }).sorted(by: { ($0.registrata, $0.id) > ($1.registrata, $1.id) }) {
                let f = fatti[g.fatto], fatta = g.registrata <= ora
                var giorno = calendario.startOfDay(for: g.registrata), rif: String?
                if f.slitta, stile.riferimenti == .fissi, giorno < oggi { giorno = giorno.aggiungendo(giorni: 1) }
                if fatta { posto[giorno, default: 0] += 1 }
                switch stile.riferimenti {
                case .fissi: rif = !f.slitta && g.id % 5 == 0 && giorno == oggi ? nil : "R\(g.id)"   // qualche volta arriva dopo
                case .assenti: rif = nil
                case .posizione: rif = "\(iso(giorno))-\(posto[giorno] ?? 0)"   // una riga in più fa slittare le altre
                case .nuoviColConsenso: rif = "C\(consenso)-\(g.id)"
                }
                guard !fatta || iso(giorno) >= dal else { continue }
                let variante = stile.testoCambia && Abbinamento.giorni(da: giorno, a: oggi) >= 3 ? 1 : 0, carta = f.genere == .acquisto || f.genere == .cena
                func riga(_ testo: String, _ codice: String?, _ rif: String?) -> String {
                    """
                    {"transaction_amount":{"currency":"\(d.valuta)","amount":"\(abs(g.importo))"},"credit_debit_indicator":"\(g.importo < 0 ? "DBIT" : "CRDT")","status":"\(fatta ? "BOOK" : "PDNG")",\
                    "booking_date":\(fatta ? "\"\(iso(giorno))\"" : "null"),"entry_reference":\(rif.map { "\"\($0)\"" } ?? "null"),"remittance_information":["\(testo)"],"bank_transaction_code":{"code":\(codice.map { "\"\($0)\"" } ?? "null")}}
                    """
                }
                r.append((riga(testoBanca(g, variante, stile), stile.gemelle && carta ? "PMNT-CCRD-POSD" : nil, rif), fatta ? g.id : nil))
                if stile.gemelle, carta { r.append((riga(negozi[f.chi].banca[variante], "PMNT-MCRD-UPCT", rif.map { $0 + "b" }), nil)) }
            }
            return r
        }

        private func testoBanca(_ g: Gamba, _ v: Int, _ stile: Stile) -> String {
            let f = fatti[g.fatto]
            return switch f.genere {
            case .acquisto, .cena: "PAGAMENTO POS " + (stile.giornoNelTesto ? formatoData("dd/MM/yyyy").string(from: f.quando) + " " : "") + negozi[f.chi].banca[v]
            case .reso: "RIMBORSO " + negozi[f.chi].banca[v]
            case .stipendio: "ACCREDITO STIPENDIO ACME SPA"
            case .affitto: "BONIFICO A LUIGI BIANCHI AFFITTO"
            case .abbonamento: "NETFLIX.COM"
            case .rimborso: "BONIFICO DA " + persone[f.chi]
            case .bonifico: "BONIFICO A " + persone[f.chi]
            case .piano: "BONIFICO A DEGIRO"
            case .cambio: f.dichiarato ? "CAMBIO VALUTA EUR CHF" : g.arrivo ? "GUTSCHRIFT" : "BONIFICO SEPA SWISS"
            case .prelievo: "PRELIEVO BANCOMAT"
            case .saldoOro: g.arrivo ? "PAGAMENTO RICEVUTO" : "ADDEBITO CARTA DI CREDITO"
            case .saldoBlu: "ADDEBITO SDD DINERS CLUB ITALIA"
            case .contanti, .rifiutato: ""
            }
        }

        // MARK: Di chi è un movimento

        private func cifra(_ g: Gamba) -> Cifra {
            if !g.arrivo, fatti[g.fatto].allaCassa != nil, conWallet(g) || conScontrino(g), !confermata(g) { return Cifra(-fatti[g.fatto].cassa.importo, fatti[g.fatto].cassa.valuta) }
            return Cifra(g.arrivo ? g.importo : sa.importi[g.fatto] ?? g.importo, g.dove.valuta)
        }
        private func daFile(_ g: Gamba) -> Bool { sa.importati.contains { $0.gambe.contains(g.id) } }
        /// È arrivata dalla banca o da un estratto, e l'utente non l'ha tolta.
        private func confermata(_ g: Gamba) -> Bool { !sa.eliminate.contains(g.id) && (sa.banca.contains(g.id) || daFile(g)) }
        private func conScontrino(_ g: Gamba) -> Bool { !g.arrivo && (sa.tenuti.contains(g.fatto) || (fermi?.conSpesa.contains(g.fatto) ?? (scontrino(g.fatto)?.movimento != nil))) }
        private func conWallet(_ g: Gamba) -> Bool { !g.arrivo && sa.wallet.contains(g.fatto) }
        private func conAMano(_ g: Gamba) -> Bool { !g.arrivo && sa.aMano.contains(g.fatto) }
        private func vista(_ g: Gamba) -> Bool { confermata(g) || conWallet(g) || conScontrino(g) || conAMano(g) || sa.cambiati.contains(g.id) }

        private static let dedotti = ["senza-scontrino:", "conta-contanti:"]
        private static func dedotto(_ m: Movimento) -> Bool { dedotti.contains { (m.idEsterno ?? "").hasPrefix($0) } }
        private static func costo(_ m: Movimento) -> Bool { (m.idEsterno ?? "").hasPrefix(Abbinamento.prefissoCambio) }
        /// Non scritto dall'app per far tornare i conti.
        private static func vero(_ m: Movimento) -> Bool { !dedotto(m) && !costo(m) && !Abbinamento.creataDallApp(m) && !(m.origine == .pac && m.idEsterno == nil) }

        /// Il movimento di un fatto, se non può essere di nessun altro.
        private func bersaglio(_ i: Int) -> Movimento? {
            guard !tolti.contains(i), !sa.chiusi.contains(fatti[i].dove), let mia = gambe.first(where: { $0.fatto == i && !$0.arrivo }), vista(mia) else { return nil }
            let c = cifra(mia), trovati = tutti(Movimento.self).filter { Self.vero($0) && Cifra($0) == c }
            if fatti[i].allaCassa != nil, !fatti[i].inViaggio || !confermata(mia) { return nil }
            if fatti[i].genere == .rimborso { return trovati.first { $0.titolo.uppercased() == persone[fatti[i].chi] } }
            return gambe.filter { cifra($0) == c && vista($0) }.count == 1 && trovati.count == 1 ? trovati[0] : nil
        }

        // MARK: Le regole

        private func esigi(_ vero: Bool, _ regola: String, _ dettaglio: @autoclosure () -> String) throws { if !vero { throw Rotta(regola: regola, dettaglio: dettaglio()) } }
        private func descrivi(_ m: Movimento) -> String {
            "[\(m.data.formatted(date: .numeric, time: .shortened)) \(m.conto?.nome ?? "senza conto") \(Abbinamento.nelConto(m))\(m.valutaOriginale ?? "") \(m.tipoRaw) «\(m.titolo)» \(m.categoria?.nome ?? "—") \(m.origineRaw) \(m.statoRaw) \(m.fonteRaw) \(m.idEsterno ?? "")\(m.scontrino == nil ? "" : " scontrino")]"
        }
        private func descrivi(_ g: Gamba) -> String {
            let f = fatti[g.fatto]
            return "\(g.fatto)\(g.arrivo ? "'" : "") \(f.genere) \(f.quando.formatted(date: .numeric, time: .shortened)) \(g.dove) \(g.importo) \([.rimborso, .bonifico].contains(f.genere) ? persone[f.chi] : [.acquisto, .cena, .reso, .contanti].contains(f.genere) ? negozi[f.chi].nome : "") registrato \(g.registrata == .distantFuture ? "mai" : g.registrata.breve) (\([sa.banca.contains(g.id) ? "banca" : nil, daFile(g) ? "estratto" : nil, conWallet(g) ? "wallet" : nil, conScontrino(g) ? "scontrino" : nil, conAMano(g) ? "a mano" : nil, sa.eliminate.contains(g.id) ? "eliminato" : nil].compactMap { $0 }.joined(separator: " ")))"
        }

        /// Ciò che deve valere sempre. Dove l'app non può saperlo è scritto perché, e si accetta più di una risposta.
        private func controlla(finale: Bool = false) throws {
            let tutti = tutti(Movimento.self)
            fermi = (Dictionary(uniqueKeysWithValues: Dove.allCases.compactMap { d in conto(d).map { (d, $0) } }), sa.fotografati.filter { scontrino($0)?.movimento != nil })
            defer { fermi = nil }
            try struttura(tutti)
            var liberi = Dictionary(grouping: tutti.filter(Self.vero), by: Cifra.init)
            // la cifra della cassa resta accanto all'addebito finché l'app non è sicura che siano la stessa spesa: al più tardi quando la banca è andata oltre
            var fantasmi: [Cifra: Int] = [:]
            // corretta dall'utente la cifra di una riga di un estratto, l'app non ricorda quella di prima: Wallet o lo scontrino che arrivano dopo con quella sembrano un'altra spesa
            for g in gambe where !g.arrivo && (sa.irriconoscibili.contains(g.fatto) || (sa.importi[g.fatto] != nil && !sa.banca.contains(g.id) && (conWallet(g) || conScontrino(g)))) { fantasmi[Cifra(g.importo, g.dove.valuta), default: 0] += 1 }
            if !finale { for g in gambe where !g.arrivo && fatti[g.fatto].allaCassa != nil && !fatti[g.fatto].inViaggio && conWallet(g) && confermata(g) { fantasmi[Cifra(-fatti[g.fatto].cassa.importo, "EUR"), default: 0] += 1 } }
            for (c, g) in Dictionary(grouping: gambe, by: cifra) {
                let trovati = liberi.removeValue(forKey: c) ?? []
                if g.contains(where: { sa.chiusi.contains($0.dove) }) { continue }   // un conto archiviato o eliminato: contano solo le regole di struttura
                let confermate = g.count { confermata($0) && !sa.rifatte.contains($0.id) }, viste = g.filter(vista)
                // due acquisti della stessa cifra detti da strade diverse (uno da Wallet, l'altro dalla banca) sembrano lo stesso finché non arriva la terza notizia
                // un bonifico invece non si confonde con niente, se non con ciò che l'utente ha scritto a mano: «Trattoria Rossi» può essere il proprietario
                let bonifici = g.contains(where: conAMano) ? 0 : g.count { fatti[$0.fatto].genere == .bonifico && confermata($0) }
                // la stessa carta, lo stesso negozio, pochi giorni dopo e poco più: può essere il conto con la mancia
                func mancia(_ a: Gamba) -> Bool {
                    !confermata(a) && gambe.contains { b in b.id != a.id && b.dove == a.dove && [.acquisto, .cena, .reso].contains(fatti[b.fatto].genere) && confondibili[fatti[a.fatto].chi].contains(fatti[b.fatto].chi)
                        && abs(Abbinamento.giorni(da: a.quando, a: b.registrata == .distantFuture ? b.quando : b.registrata)) <= 5 && confermata(b) }
                }
                var minimo = max(confermate, bonifici + max(g.count { conWallet($0) && !mancia($0) }, g.count(where: conScontrino), g.count(where: conAMano))), massimo = viste.count + (fantasmi[c] ?? 0)
                // l'app lo toglie quando la banca, o un estratto, è andata oltre: se dopo quel giorno non c'è più niente non lo può sapere
                if g.contains(where: { fatti[$0.fatto].genere == .rifiutato }) { (minimo, massimo) = (0, finale && gambe.contains { b in b.dove == g[0].dove && b.registrata > g[0].quando.aggiungendo(giorni: 15) && confermata(b) } ? g.count { confermata($0) || sa.note[$0.fatto] != nil } : massimo) }   // ciò che l'utente ha annotato non si butta
                // lo stesso negozio e la stessa cifra in due o tre giorni, con carte diverse, o nella stessa ora con Wallet che non dice dove:
                // lo scontrino di uno può prendere l'addebito dell'altro, e il suo restare solo
                if g.contains(where: { a in conScontrino(a) && g.contains { b in b.id != a.id && confondibili[fatti[a.fatto].chi].contains(fatti[b.fatto].chi) && abs(Abbinamento.giorni(da: a.quando, a: b.quando)) <= 3
                    || fatti[b.fatto].anonimo && abs(a.quando.timeIntervalSince(b.quando)) < 3 * 3_600 } }) { massimo += 1 }
                if g.contains(where: { sa.giroconti.contains($0.fatto) && conScontrino($0) }) { massimo += 1 }   // l'utente ha detto che è uno spostamento, e ne fotografa lo scontrino
                let chi = { g.map(self.descrivi).joined(separator: "\n    ") + "\n    nell'app: " + trovati.map(self.descrivi).joined(separator: "\n              ") }
                if !g.contains(where: { sa.nomi[$0.fatto] != nil }) { try esigi(trovati.count { persone.contains($0.titolo.uppercased()) } >= bonifici, "scambio", "\(bonifici) bonifici:\n    \(chi())") }
                try esigi(trovati.count >= minimo, "sparito", "\(trovati.count) movimenti, almeno \(minimo):\n    \(chi())")
                try esigi(trovati.count <= massimo, viste.isEmpty && !g.contains(where: { sa.eliminate.contains($0.id) }) ? "inventato" : g.contains { sa.eliminate.contains($0.id) } ? "tornato" : "doppio", "\(trovati.count) movimenti, al massimo \(massimo):\n    \(chi())")
                if g.count == 1, trovati.count == 1, fantasmi[c] == nil { try uno(g[0], trovati[0], chi) }
                if fantasmi[c] == nil { for m in trovati { try tipo(viste.map { fatti[$0.fatto].genere }, m, chi) } }
            }
            for (c, n) in fantasmi { liberi[c] = liberi[c].map { Array($0.dropFirst(n)) } }
            if let m = liberi.values.first(where: { !$0.isEmpty })?.first { throw Rotta(regola: "inventato", dettaglio: descrivi(m)) }
            try contanti(tutti)
            for (d, s) in sa.saldi { if let c = conto(d) { try esigi(abs(Contabilita.saldoInValuta(c) - s) < 0.005, "saldo", "\(d): \(Contabilita.saldoInValuta(c)) invece di \(s)") } }
            if finale {
                try esigi(sa.chiusi.contains(.corrente) || !tutti.contains { $0.origine == .pac && $0.idEsterno == nil && $0.data < mondo.fine }, "doppio", "il calendario del piano e la banca: \(tutti.filter { $0.origine == .pac && $0.idEsterno == nil }.map(descrivi))")
                try esigi(sa.chiusi.contains(.blu) || !tutti.contains(where: Pagamenti.giàContata), "già contati", "resta una riga \(tutti.filter(Pagamenti.giàContata).map(descrivi))")
                // l'ultimo «addebito carta di credito» di una carta che l'utente ha tolto dall'app: ne resta una sola, e l'app non può sapere che non è lei
                let toccati = !sa.chiusi.isDisjoint(with: [.oro, .corrente]) || gambe.contains { $0.dove == .blu && !$0.arrivo && (sa.eliminate.contains($0.id) || sa.importi[$0.fatto] != nil || sa.conti[$0.fatto] != nil) } || gambe.contains { sa.conti[$0.fatto] == .blu || (fatti[$0.fatto].genere == .saldoBlu && sa.eliminate.contains($0.id)) }
                let resta = max(0, blu.last?.saldo ?? 0)
                if !toccati, let c = conto(.blu) { try esigi(abs(Contabilita.saldo(c) - resta) < 0.005, "debito", "la carta blu è tutta pagata, ma il saldo è \(Contabilita.saldo(c)) invece di \(resta)") }
            }
        }

        private func tipo(_ generi: [Fatto.Genere], _ m: Movimento, _ chi: () -> String) throws {
            let ammessi: Set<TipoMovimento> = Set(generi.flatMap { g -> [TipoMovimento] in
                switch g {
                case .acquisto, .cena, .reso, .affitto, .abbonamento, .contanti, .rifiutato, .bonifico: [.spesa]
                case .stipendio: [.entrata]
                case .rimborso: [m.rimborsoDi == nil ? .entrata : .giroconto]
                case .piano: [.investimento]
                case .cambio, .saldoOro, .saldoBlu: [.spesa, .entrata, .giroconto]   // finché manca l'altra metà, o l'estratto, sono soldi usciti: si guarda in `uno`
                case .prelievo: [.giroconto]
                }
            })
            let suo = gambe.contains { sa.giroconti.contains($0.fatto) && cifra($0) == Cifra(m) }
            try esigi(suo ? m.tipo == .giroconto || generi.count > 1 || m.scontrino != nil : ammessi.contains(m.tipo), suo ? "correzione" : "tipo", "\(m.tipoRaw):\n    \(chi())")
        }

        /// Un movimento che può essere solo di quel fatto: giorno, conto, correzioni, divisione, altra metà.
        private func uno(_ g: Gamba, _ m: Movimento, _ chi: () -> String) throws {
            let f = fatti[g.fatto], i = g.fatto, stile = mondo.stili[g.dove]
            if !g.arrivo {
                if let d = sa.giorni[i] { try esigi(m.data == d, "correzione", "il giorno era \(d.breve):\n    \(chi())") } else {
                    // detto da chi c'era (Wallet, lo scontrino, l'estratto) il giorno è quello; la banca da sola può sapere solo quando l'ha registrato
                    let certo = conWallet(g) || conScontrino(g) || conAMano(g) || (daFile(g) && g.dove == .blu) || (stile?.giornoNelTesto == true && sa.banca.contains(g.id) && (f.genere == .acquisto || f.genere == .cena))
                    let giorni = certo ? [g.quando] : [g.quando, g.registrata, g.registrata.aggiungendo(giorni: 1)]
                    try esigi(confuso(f, fatti) || giorni.contains { $0.inizioMese == m.data.inizioMese }, "mese", "successo il \(g.quando.breve):\n    \(chi())")
                }
                if let d = sa.conti[i] { try esigi(m.conto === conto(d), "correzione", "il conto era \(d):\n    \(chi())") }
                else if confermata(g), !sa.chiusi.contains(g.dove), !sa.irriconoscibili.contains(i) { try esigi(m.conto === conto(g.dove), "conto", "è di \(g.dove):\n    \(chi())") }
                if let n = sa.note[i] { try esigi(m.nota == n, "correzione", "la nota era «\(n)» invece di «\(m.nota)»:\n    \(chi())") }
                if let n = sa.nomi[i] ?? (sa.perTutti.contains(i) ? sa.regole[f.chi] : nil), !sa.giroconti.contains(i) {
                    let titoli = [n.titolo] + (sa.nomi[i] == nil ? [] : [sa.regole[f.chi]?.titolo].compactMap { $0 })   // il nome del negozio cambia anche dove la categoria è stata scelta da sola
                    try esigi(titoli.contains(m.titolo) && (m.categoria?.nome == n.categoria || sa.categorieTolte.contains(n.categoria)), "correzione", "era «\(n.titolo)» in \(n.categoria):\n    \(chi())")
                }
            }
            if f.genere == .cena, sa.divise.contains(i) {
                let quota = (fatti.first { $0.cena == i }!.importo * Double(f.altri) * (sa.importi[i] ?? f.importo) / f.importo).centesimi
                try esigi(abs((m.quotaAltri ?? 0) - quota) < 0.015, "divisa", "gli altri devono \(m.quotaAltri ?? 0) invece di \(quota):\n    \(chi())")
            }
            if let a = f.arrivo, !g.arrivo, f.genere != .saldoBlu, !sa.chiusi.contains(a), sa.giorni[i] == nil {
                let altra = gambe.first { $0.fatto == i && $0.arrivo }!
                // due cambi quasi uguali in pochi giorni possono scambiarsi le metà: i totali non cambiano
                let simili = gambe.filter { $0.arrivo && $0.dove == a && abs($0.importo - altra.importo) <= altra.importo * 0.04 && abs(Abbinamento.giorni(da: $0.quando, a: altra.quando)) <= 7 }.map(cifra)
                if confermata(g), confermata(altra) { try esigi(m.tipo == .giroconto && Abbinamento.altraMeta(di: m, in: ctx).map { simili.contains(Cifra($0)) } == true, "metà", "ci sono tutte e due:\n    \(chi())") }
            }
            if f.genere == .saldoBlu, !g.arrivo {
                if sa.importati.contains(where: { blu.indices.contains($0.numero) && blu[$0.numero].addebito == i }) { try esigi(m.tipo == .giroconto, "metà", "l'estratto c'è, l'addebito non è una spesa:\n    \(chi())") }
                // con l'elenco di qualche giorno l'app crede di sapere già che cosa paga
                else if sa.chiusi.contains(.blu), !sa.importati.contains(where: { $0.numero < 0 }), Abbinamento.giorni(da: m.data, a: Date()) > 40 { try esigi(m.tipo == .spesa, "metà", "di quella carta non si saprà altro, la spesa è questa:\n    \(chi())") }
            }
            if f.genere == .prelievo { try esigi(abs((Abbinamento.altraMeta(di: m, in: ctx)?.importo ?? 0) + m.importo) < 0.005, "metà", "i contanti prelevati:\n    \(chi())") }
            if g.dove == .svizzero, m.cambioStorico, sa.giorni[i] == nil, [2, 3, 4, 5, 6].contains(calendario.component(.weekday, from: m.data)) {
                try esigi(abs(m.importo - ((m.importoOriginale ?? 0) * Rete.cambio(calendario.startOfDay(for: m.data))).centesimi) < 0.005, "cambio", "\(m.importo) euro:\n    \(chi())")
            }
        }

        private func struttura(_ tutti: [Movimento]) throws {
            for (id, m) in Dictionary(grouping: tutti.filter { $0.idEsterno != nil }, by: { $0.idEsterno! }) { try esigi(m.count == 1, "id ripetuto", "\(id): \(m.map(descrivi))") }
            for (_, m) in Dictionary(grouping: tutti.filter { !$0.coppia.isEmpty }, by: \.coppia) {
                try esigi(m.count == 2 && (m[0].importo < 0) != (m[1].importo < 0) && m[0].conto !== m[1].conto && m.allSatisfy { $0.tipo == .giroconto }, "coppia", "\(m.map(descrivi))")
                if m.contains(where: Abbinamento.creataDallApp) { try esigi(abs(m[0].importo + m[1].importo) < 0.005, "coppia", "importi diversi: \(m.map(descrivi))") }
            }
            for m in tutti {
                let id = m.idEsterno ?? ""
                if id.hasPrefix(Abbinamento.prefissoContanti) && !id.contains("scontrino-") || id.hasPrefix(Abbinamento.prefissoSaldoCarta) { try esigi(!m.coppia.isEmpty, "coppia", "metà senza l'altra: \(descrivi(m))") }
                if Self.costo(m) { try esigi(tutti.contains { Abbinamento.prefissoCambio + $0.coppia == id && !$0.coppia.isEmpty }, "coppia", "costo di un cambio che non c'è: \(descrivi(m))") }
                if m.importo > 0, m.rimborsoDi != nil { try esigi(m.tipo == .giroconto, "rimborso", descrivi(m)) }
                try esigi(m.rimborsoDi?.rimborsoDi == nil, "rimborso", "un gruppo dentro un altro: \(descrivi(m))")
                let ridati = m.rimborsi.filter { $0.importo > 0 }.reduce(0) { $0 + $1.importo }
                if !m.rimborsi.contains(where: { $0.importo < 0 }) { try esigi(abs(m.rimborsato - ridati) < 0.005, "rimborso", "rimborsato \(m.rimborsato), arrivati \(ridati): \(descrivi(m))") }
                try esigi(m.conto.map { !$0.isDeleted } ?? true, "conto", descrivi(m))
            }
            for c in self.tutti(Conto.self) {   // il saldo si calcola da qui
                let suoi = Set(tutti.filter { $0.conto === c }.map(\.persistentModelID)), diLui = Set(c.movimenti.map(\.persistentModelID))
                try esigi(suoi == diLui, "relazione", "\(c.nome): \(diLui.count) movimenti invece di \(suoi.count): \(tutti.filter { suoi.symmetricDifference(diLui).contains($0.persistentModelID) }.map(descrivi))")
            }
            for (_, m) in Dictionary(grouping: tutti, by: { $0.data.inizioMese }) {
                let somma = Contabilita.spesePerCategoria(m).reduce(0) { $0 + $1.importo }, totale = Contabilita.totali(m).spese
                try esigi(abs(somma - totale) < 0.02, "categorie", "le categorie di \(m[0].data.meseAnno) fanno \(somma), le spese \(totale)")   // sotto mezzo centesimo una categoria non si mostra
            }
        }

        /// Dall'ultima volta che li ha contati: quelli, più ciò che è entrato e uscito, meno ciò che l'app considera speso.
        private func contanti(_ tutti: [Movimento]) throws {
            let c = conto(.contanti)!, mese = "senza-scontrino:" + EnableBanking.giornoISO(sa.contati.quando).prefix(7)
            let attesi = tutti.filter { $0.conto === c && !((($0.idEsterno ?? "").hasPrefix("conta-contanti:"))) && (($0.idEsterno ?? "").hasPrefix("senza-scontrino:") ? $0.idEsterno! >= mese : $0.data > sa.contati.quando) }.reduce(sa.contati.quanti) { $0 + $1.importo }
            try esigi(abs(Contabilita.saldo(c) - attesi) < 0.015, "contanti", "\(Contabilita.saldo(c)) invece di \(attesi), contati \(sa.contati)")
        }

        // MARK: Prima e dopo

        /// Tutto ciò che c'è nel database, senza identificativi né l'ora delle letture: due fotografie uguali sono dati uguali, campo per campo.
        private func fotografia(conRegole: Bool, tutto: Bool) throws -> [String] {
            try ctx.save()
            let o = try JSONSerialization.jsonObject(with: BackupAperto.codifica(BackupAperto.archivio(container) { _, _ in })) as! [String: Any]
            let liste = o.compactMapValues { $0 as? [[String: Any]] }
            // un riferimento vale ciò che indica: "conto-3" → "Contanti"
            var nomi: [String: String] = [:], coppie: [String: [String]] = [:], importazioni: [String: String] = [:]
            for x in liste.values.joined() { nomi[x["id"] as! String] = ["nome", "titolo", "negozio", "testo", "data", "importo", "idEsterno"].compactMap { x[$0].map { "\($0)" } }.joined(separator: " ") }
            for m in liste["movimenti"] ?? [] { if let c = m["coppia"] as? String, !c.isEmpty { coppie[c, default: []].append(nomi[m["id"] as! String]!) } }
            for i in liste["importazioni"] ?? [] { importazioni[i["codice"] as! String] = "\(i["nomeFile"]!)" }
            // annullata un'importazione restano i nomi imparati: li ha detti l'estratto, e la regola dice da dove vengono. I budget si rifanno quando arrivano
            // dati, e un pagamento fisso già riconosciuto resta tale finché non salta
            let fuori: Set<String> = tutto ? ["id"] : !conRegole ? ["id", "creatoIl", "fonte", "ultimaSync", "saldoBancaData", "codice", "budgetMensile", "ricorrenza"] : ["id", "creatoIl", "aggiornataIl", "aggiornatoIl", "utilizzi", "ultimaSync", "saldoBancaData", "codice"], legami: Set<String> = ["conto", "categoria", "ricorrenza", "rimborsoDi", "scontrino", "prodotto", "strumento", "movimento", "piano"]
            return liste.flatMap { nome, lista in
                lista.compactMap { x -> String? in
                    if !conRegole, ["regoleApprese", "profiliImport", "snapshotPatrimonio", "ricorrenze"].contains(nome) { return nil }
                    var via = fuori
                    if nome == "importazioni" { via.insert("data") }
                    if !conRegole, x["chiave"] as? String == "rossimario" { via.formUnion(["titolo", "categoria", "sottocategoria"]) }   // il bar che la banca non nomina
                    if !conRegole, x["origine"] as? String == "scontrino" { via.formUnion(["chiave", "descrizioneOriginale"]) }   // resta il nome che gli ha dato l'utente
                    return nome + ": " + x.filter { !via.contains($0.key) }.sorted { $0.key < $1.key }.map { k, v in
                        if legami.contains(k) { return "\(k)=\(nomi["\(v)"] ?? "?")" }
                        if k == "coppia" { return "coppia=\((coppie["\(v)"] ?? []).sorted())" }
                        if k == "importazione" { return "importazione=\("\(v)".split(separator: " ").map { importazioni[String($0)] ?? String($0) })" }
                        if let n = v as? Double { return "\(k)=\((n * 1e6).rounded() / 1e6)" }
                        return "\(k)=\(v)"
                    }.joined(separator: "; ")
                }
            }.sorted()
        }

        private func uguale(_ regola: String, _ cosa: String, conRegole: Bool = true, tutto: Bool = false, _ f: () async throws -> Void) async throws {
            let prima = try fotografia(conRegole: conRegole, tutto: tutto), eliminati = Sincronizzazione.eliminati
            try await f()
            let dopo = try fotografia(conRegole: conRegole, tutto: tutto), cambi = dopo.difference(from: prima)
            try esigi(cambi.isEmpty && Sincronizzazione.eliminati == eliminati, regola, cosa + " cambia qualcosa:" + cambi.prefix(8).map { c in
                switch c { case .remove(_, let t, _): "\n  prima \(t)"; case .insert(_, let t, _): "\n  dopo  \(t)" }
            }.joined())
        }

        func descrivi(_ a: Azione) -> String {
            var fatto: Int?
            func di(_ a: Azione) { switch a { case .wallet(let i), .notifica(let i), .aMano(let i), .rifoto(let i), .scontrino(let i, _), .rivedi(let i), .conRevisioneAperta(let i), .correggi(let i, _), .conEditorAperto(let i, _), .conAnteprimaAperta(_, let i), .dividi(let i), .scollega(let i), .elimina(let i), .eliminaScontrino(let i, _): fatto = i; case .mentreLegge(let b): di(b); default: break } }
            di(a)
            return "\(a)" + (fatto.map { i in tolti.contains(i) ? "  (tolto)" : "  → " + descrivi(gambe.first { $0.fatto == i }!) } ?? "")
        }
        /// Entrate, spese e investito di ogni mese.
        var mesi: [String] {
            Dictionary(grouping: tutti(Movimento.self).filter { $0.data < mondo.fine }) { $0.data.inizioMese }.sorted { $0.key < $1.key }.map { mese, m in
                let t = Contabilita.totali(m)
                return "\(mese.meseAnno): entrate \(t.entrate.centesimi), spese \(t.spese.centesimi), investito \(t.investito.centesimi)"
            }
        }
        /// I fatti di questa vita, per il racconto.
        var elenco: String { gambe.map(descrivi).joined(separator: "\n") }
    }
}

private extension Movimento {
    /// Uno scontrino da controllare si corregge dalla sua pagina.
    var scontrinoInSospeso: Bool { scontrino.map { $0.statoRaw != "" } ?? false }
}

// MARK: - Molte vite

extension ProvaCaos {
    /// Una vita. nil = tutto torna.
    static func vivi(_ seme: UInt64, giorni: Int, senzaPassi: Set<Int> = [], senzaFatti: Set<Int> = [], racconta: Bool = false) async -> Rotta? {
        let pausa = EnableBanking.pausa, problemi = Sincronizzazione.problemi, portachiavi = Portachiavi.finto
        defer { Orologio.torna(); EnableBanking.finta = nil; EnableBanking.pausa = pausa; Sincronizzazione.problemi = problemi; Portachiavi.finto = portachiavi; Sincronizzazione.eliminati = [] }
        let mondo = inventa(seme, giorni: giorni), v = Vita(mondo, tolti: senzaFatti, racconta: racconta)
        if racconta { print(v.elenco) }
        do {
            try await v.vivi(senzaPassi: senzaPassi)
            guard seme % 3 == 0 else { return nil }
            var mesi: [[String]] = []
            for altro in [seme, ~seme] {
                if racconta { print("le stesse notizie in un altro ordine") }
                let v = Vita(rimescola(mondo, altro, senzaPassi: senzaPassi), tolti: senzaFatti, racconta: racconta)
                try await v.vivi(senzaPassi: [])
                mesi.append(v.mesi)
            }
            let diversi = zip(mesi[0], mesi[1]).filter { $0 != $1 }
            return diversi.isEmpty && mesi[0].count == mesi[1].count ? nil : Rotta(regola: "ordine", dettaglio: "in un altro ordine i mesi cambiano: \(diversi)")
        } catch { return error as? Rotta ?? Rotta(regola: "errore", dettaglio: "\(error)") }
    }

    static let lunga = 120

    /// Pochi secondi: due vite brevi. Quelle lunghe si lanciano a mano, dopo aver toccato la logica dei soldi.
    static func autoverifica() async {
        // il primo scontrino in franchi, pagato con la carta in euro e già addebitato: nessun conto in franchi ne ha fatto scaricare il cambio
        let b = BancoDiProva(), oggi = calendario.startOfDay(for: Date()), prima = UserDefaults.standard.object(forKey: "cambio.CHF")
        UserDefaults.standard.removeObject(forKey: "cambio.CHF")
        let addebito = b.arriva(oggi, -(20 * Rete.cambio(oggi) * 1.01).centesimi, "PAGAMENTO POS KIOSK MUSTER BASEL", b.conto("Corrente")), foto = Scontrino(negozio: "", data: oggi, totale: 0)
        foto.statoRaw = Scontrino.daLeggere
        b.ctx.insert(foto)
        await CodaScontrini.chiudi([foto], ["KIOSK MUSTER", "DOCUMENTO COMMERCIALE", "SANDWICH 20,00", "TOTALE COMPLESSIVO CHF 20,00", "PAGAMENTO ELETTRONICO CHF 20,00", formatoData("dd-MM-yyyy").string(from: oggi) + " 00:01"], in: b.ctx)
        precondition(foto.valuta == "CHF" && foto.movimento === addebito && b.movimenti.count == 1, "\(foto.valuta) \(foto.totale) \(foto.statoRaw) \(b.elenco)")
        UserDefaults.standard.removeObject(forKey: "cambio.CHF")
        precondition(Prezzi.cambiMancanti(in: b.ctx) == ["CHF"])   // e finché manca lo si richiede
        UserDefaults.standard.set(prima, forKey: "cambio.CHF")

        for (seme, giorni) in [(2, 20), (3, 10)] as [(UInt64, Int)] {
            if let r = await vivi(seme, giorni: giorni) { fatalError("vita \(seme): \(r.regola): \(r.dettaglio)\n(strumenti/verifica.sh -caos \(seme) -giorni \(giorni) la accorcia)") }
        }
        print("ProvaCaos: due vite inventate OK")
    }

    /// Dalla riga di comando. Le vite girano in un processo a parte: se l'app si chiude si sa a quale, e si va avanti.
    static func conArgomenti(_ a: [String]) async {
        func dopo(_ nome: String) -> [UInt64]? { a.firstIndex(of: nome).map { a[$0 + 1].split(whereSeparator: { ",-".contains($0) }).compactMap { UInt64($0) } } }
        let semi = dopo("-caos")!, giorni = dopo("-giorni").map { Int($0[0]) } ?? lunga
        let senzaPassi = Set((dopo("-senzaPassi") ?? []).map(Int.init)), senzaFatti = Set((dopo("-senzaFatti") ?? []).map(Int.init))
        if let i = a.firstIndex(of: "-accorcia") { return await accorcia(semi[0], giorni: giorni, a[i + 1]) { await vivi(semi[0], giorni: giorni, senzaPassi: $0, senzaFatti: $1)?.regola } }
        if a.contains("-figlio") || !senzaPassi.isEmpty || !senzaFatti.isEmpty {
            for seme in semi[0]...semi[semi.count - 1] {
                print("vita \(seme)")
                if let r = await vivi(seme, giorni: giorni, senzaPassi: senzaPassi, senzaFatti: senzaFatti, racconta: a.contains("-racconta") || !a.contains("-figlio")) { print("ROTTA \(r.regola): \(r.dettaglio)"); exit(1) }
            }
            return print("TUTTE A POSTO")
        }
        var seme = semi[0], rotte: [(UInt64, String)] = []
        while seme <= semi[semi.count - 1] {
            let fine = min(seme + 19, semi[semi.count - 1]), r = figlio(["-caos", "\(seme)-\(fine)", "-giorni", "\(giorni)"])
            guard let regola = r.regola else { print("vite \(seme)-\(fine) a posto"); seme = fine + 1; continue }
            print("vita \(r.vita): \(r.testo)")
            rotte.append((r.vita, regola))
            if a.contains("-inFretta") {} else if regola != "chiusa" { print(figlio(argomenti(r.vita, giorni, [], []) + ["-accorcia", regola]).testo) }
            else { await accorcia(r.vita, giorni: giorni, regola) { figlio(argomenti(r.vita, giorni, $0, $1)).regola } }   // un processo per tentativo: l'app si chiude ogni volta
            seme = r.vita + 1
        }
        print(rotte.isEmpty ? "TUTTO OK: \(semi[semi.count - 1] - semi[0] + 1) vite di \(giorni) giorni" : "ROTTE \(rotte.count): \(rotte)")
        if !rotte.isEmpty { exit(1) }
    }

    /// `regola` nil = tutto bene; "chiusa" = il programma si è chiuso.
    private static func figlio(_ argomenti: [String]) -> (vita: UInt64, regola: String?, testo: String) {
        let p = Process(), uscita = FileManager.default.temporaryDirectory.appending(path: "caos-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: uscita.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: uscita) }
        let f = try! FileHandle(forWritingTo: uscita)
        (p.executableURL, p.arguments, p.standardOutput, p.standardError) = (URL(fileURLWithPath: CommandLine.arguments[0]), argomenti + ["-figlio"], f, f)
        if !CommandLine.arguments.contains("-mescola") { p.environment = ProcessInfo.processInfo.environment.merging(["SWIFT_DETERMINISTIC_HASHING": "1"]) { $1 } }
        try! p.run()
        p.waitUntilExit()
        let testo = (try? String(contentsOf: uscita, encoding: .utf8)) ?? "", righe = testo.components(separatedBy: "\n")
        let vita = righe.last { $0.hasPrefix("vita ") }.flatMap { UInt64($0.dropFirst(5)) } ?? 0
        if p.terminationStatus == 0, p.terminationReason == .exit { return (vita, nil, testo) }
        if let r = testo.range(of: "\nROTTA ") { let t = String(testo[r.upperBound...]); return (vita, String(t.prefix { $0 != ":" }), argomenti.contains("-racconta") ? testo : t) }
        return (vita, "chiusa", righe.filter { !$0.hasPrefix("vita ") }.suffix(12).joined(separator: "\n"))
    }

    private static func argomenti(_ seme: UInt64, _ giorni: Int, _ passi: Set<Int>, _ fatti: Set<Int>) -> [String] {
        func elenco(_ s: Set<Int>) -> String { s.sorted().map(String.init).joined(separator: ",") }
        return ["-caos", "\(seme)", "-giorni", "\(giorni)"] + (passi.isEmpty ? [] : ["-senzaPassi", elenco(passi)]) + (fatti.isEmpty ? [] : ["-senzaFatti", elenco(fatti)])
    }

    /// Toglie blocchi sempre più piccoli di passi, poi di fatti, finché fallisce ancora allo stesso modo; poi racconta ciò che resta. `prova`: la regola che
    /// non vale senza quei passi e quei fatti.
    private static func accorcia(_ seme: UInt64, giorni: Int, _ regola: String, _ prova: (Set<Int>, Set<Int>) async -> String?) async {
        let m = inventa(seme, giorni: giorni)
        var passi: Set<Int> = [], fatti: Set<Int> = []
        func togli(_ n: Int, _ tolti: inout Set<Int>, _ fallisce: (Set<Int>) async -> Bool) async {
            var passo = max(1, n / 2)
            while true {
                var qualcosa = false
                for da in stride(from: 0, to: n, by: passo) {
                    let senza = tolti.union(da..<min(da + passo, n))
                    if senza != tolti, await fallisce(senza) { (tolti, qualcosa) = (senza, true) }
                }
                if passo == 1 { if !qualcosa { return } } else { passo = max(1, passo / 3) }
            }
        }
        await togli(m.passi.count, &passi) { [fatti] in await prova($0, fatti) == regola }
        await togli(m.fatti.count, &fatti) { [passi] in await prova(passi, $0) == regola }
        await togli(m.passi.count, &passi) { [fatti] in await prova($0, fatti) == regola }
        print("  la sequenza più corta (\(m.passi.count - passi.count) passi, \(m.fatti.count - fatti.count) fatti):")
        print(figlio(argomenti(seme, giorni, passi, fatti) + ["-racconta"]).testo.components(separatedBy: "\n").map { "    " + $0 }.joined(separator: "\n"))
        print("  " + argomenti(seme, giorni, passi, fatti).joined(separator: " "))
    }
}
