import Foundation
import PDFKit
import SwiftData

/// Il CSV dei movimenti di un broker. Oltre ai soldi dice che cosa è stato comprato, quante quote e a quale prezzo: serve con chi, collegato, manda solo data
/// e importo (Trade Republic), e con chi non si può collegare (Scalable Capital). Il formato si riconosce dai nomi delle colonne.
enum FileBroker {

    /// L'acquisto, la vendita o il provento di uno strumento, com'è scritto in una riga.
    nonisolated struct Titoli: Hashable {
        var isin: String
        var nome: String
        var tipo: TipoStrumento
        var operazione: TipoOperazione
        /// Sempre positive.
        var quote = 0.0
        /// Senza commissioni né tasse. Positivo; sotto zero solo un dividendo stornato, o una vendita che ha reso meno della commissione.
        var lordo = 0.0
    }

    // MARK: Lettura

    private enum Colonna { case data, tipo, verso, isin, nome, classe, quote, lordo, netto, commissione, tasse, valuta, stato, controparte, iban, mcc }

    /// Come le chiamano Trade Republic, Scalable Capital, Trading 212 e chi ne ricopia le pagine, dopo `Classificatore.normalizza`. Vale il primo nome che c'è.
    private static let nomi: [Colonna: [String]] = [
        .data: ["date", "data", "datum", "time"], .tipo: ["type", "tipo", "typ", "action"], .verso: ["direzione", "direction", "side"], .isin: ["isin", "symbol"],
        .nome: ["name", "nome", "description", "descrizione"], .classe: ["asset class", "assettype", "tipo strumento", "asset type"],
        .quote: ["shares", "quantita", "quote", "quantity", "anzahl", "stuck", "no of shares"], .lordo: ["amount", "controvalore", "importo lordo", "importo", "total"], .netto: ["importo netto", "net amount", "netto"],
        .commissione: ["fee", "commissione", "commissioni", "fees", "gebuhr"], .tasse: ["tax", "imposte", "tasse", "taxes", "steuer"], .valuta: ["currency", "valuta", "wahrung", "currency total"],
        .stato: ["status", "stato"], .controparte: ["counterparty name"], .iban: ["counterparty iban"], .mcc: ["mcc code"],
    ]

    /// nil se le colonne non sono quelle di un elenco di operazioni su titoli.
    static func leggi(_ tabella: [[String]], nomeFile: String) -> EstrattoLetto? {
        guard let testa = tabella.first?.map(Classificatore.normalizza) else { return nil }
        let dove = nomi.compactMapValues { nomi in nomi.lazy.compactMap(testa.firstIndex(of:)).first }
        guard [.data, .tipo, .isin, .quote].allSatisfy({ dove[$0] != nil }), dove[.lordo] != nil || dove[.netto] != nil else { return nil }
        let republic = testa.contains("account type") && testa.contains("category"), descrizione = testa.firstIndex(of: "description")

        var letto = EstrattoLetto(nomeFile: nomeFile)
        letto.estratto.emittente = republic ? "Trade Republic" : piattaforma(tabella, nomeFile) ?? (testa.contains("assettype") ? "Scalable Capital" : testa.contains("no of shares") ? "Trading 212" : "")
        letto.estratto.broker = true
        letto.firma = "broker:" + letto.estratto.emittente
        letto.colonne = .init()   // le conosce l'app: non c'è niente da chiedere
        let soldi = [dove[.netto], dove[.lordo]].compactMap { $0 }, virgola = tabella.dropFirst().contains { r in soldi.contains { r.indices.contains($0) && r[$0].contains(",") } }
        for r in tabella.dropFirst() {
            func cella(_ c: Colonna) -> String { dove[c].flatMap { r.indices.contains($0) ? r[$0].trimmingCharacters(in: .whitespaces) : nil } ?? "" }
            func numero(_ c: Colonna) -> Double? { ParserEstratto.leggiImporto(cella(c), virgolaDecimale: virgola) }
            let stato = Classificatore.normalizza(cella(.stato))
            guard stato.isEmpty || ["executed", "ausgefuhrt", "eseguit", "regolat", "ejecutad", "settled", "completed", "filled"].contains(where: stato.hasPrefix) else { continue }
            guard let data = ParserEstratto.formatiData.lazy.compactMap({ ParserEstratto.leggiData(cella(.data), formato: $0) }).first else { letto.nonLette += 1; continue }
            let quote = abs(numero(.quote) ?? 0)
            guard let importo = numero(.netto) ?? numero(.lordo) else {
                if quote > 0 { letto.senzaSoldi += 1 } else if !cella(.netto).isEmpty || !cella(.lordo).isEmpty { letto.nonLette += 1 }
                continue
            }
            if importo == 0 { continue }

            let scritto = cella(.isin).uppercased(), isin = cella(.classe).uppercased() == "CRYPTO" ? isinCripto(scritto) ?? scritto : scritto, titolo = CalcoliInvestimenti.isinValido(isin), nome = cella(.nome), testo = descrizione.flatMap { r.indices.contains($0) ? r[$0].nilSeVuota : nil }
            let tipo = Classificatore.normalizza(cella(.verso).isEmpty ? cella(.tipo) : cella(.verso)), costi = abs(numero(.commissione) ?? 0) + abs(numero(.tasse) ?? 0)
            func è(_ parole: String...) -> Bool { parole.contains(where: tipo.contains) }
            let operazione: TipoOperazione? = !titolo ? nil : è("sell", "verkauf", "vendita", "venta", "tilg", "redemption", "maturity", "rimborso") ? .vendita
                : è("buy", "savings plan", "kauf", "sparplan", "acquisto", "accumulo", "compra") ? .acquisto : è("distribu", "dividend", "ausschuttung") ? .dividendo
                : è("interest", "interess", "coupon", "cedola", "zins") ? .cedola : nil
            // Trade Republic scrive tre colonne col loro segno, e sul conto si muove la somma. Altrove commissioni e tasse sono costi, comunque sia scritto il segno,
            // e il verso lo dice il tipo
            let netto: Double = if let n = numero(.netto) { n } else if republic { importo + (numero(.commissione) ?? 0) + (numero(.tasse) ?? 0) }
                else if operazione == .acquisto { -abs(importo) - costi } else if operazione != nil { abs(importo) - costi }
                else if è("withdraw", "prelievo", "auszahlung", "payout", "fee", "gebuhr", "commission", "steuer") { -abs(importo) } else { importo - (è("deposit", "versamento", "einzahlung") ? 0 : costi) }
            // Le parole in testa sono quelle che `Classificatore` conosce: riletto fra un anno, il movimento dice ancora che cos'era
            let senzaTitolo = è("deposit", "versamento", "einzahlung", "withdraw", "prelievo", "auszahlung", "payout") ? "Giroconto: " : è("interest", "interess", "zins") ? "Interessi: "
                : è("tax", "steuer", "impost", "tass") ? "Imposta sostitutiva: " : è("fee", "gebuhr", "commission", "abbonamento") ? "Commissione: " : ""
            var riga = republic && operazione == nil ? rigaTR(cella(.tipo).replacing("_", with: " "), testo ?? nome, netto.centesimi, data)
                : ParserEstratto.Riga(data: data, descrizione: republic ? testo ?? [cella(.tipo), nome, isin].joined(separator: " ") : titolo ? [cella(.tipo), nome, isin].joined(separator: " ")
                    : senzaTitolo + (nome.nilSeVuota ?? testo ?? cella(.tipo)), importo: netto.centesimi)
            guard riga.importo != 0 else { continue }
            riga.valuta = cella(.valuta).uppercased().wholeMatch(of: #/[A-Z]{3}/#).map { String($0.output) }
            if republic {
                riga.mcc = cella(.mcc).nilSeVuota
                (riga.controparte, riga.iban) = (riga.controparte ?? cella(.controparte).nilSeVuota, riga.iban ?? cella(.iban).nilSeVuota)
            }
            if let operazione {
                // il controvalore, se c'è; se no quello che si ricava da ciò che si è mosso
                let lordo = numero(.lordo).map { operazione.provento && republic ? $0 : abs($0) } ?? (operazione == .acquisto ? abs(netto) - costi : abs(netto) + costi)
                riga.titoli = Titoli(isin: isin, nome: nome.nilSeVuota ?? isin, tipo: classe(cella(.classe), nome, isin), operazione: operazione, quote: quote, lordo: lordo)
            }
            letto.estratto.righe.append(riga)
        }
        letto.estratto = ParserEstratto.conValuta(letto.estratto)
        completaNomi(&letto.estratto.righe)
        return letto
    }

    /// Trade Republic dà un ISIN finto alle criptovalute: "XF000BTC0017" nel PDF, solo "BTC" nel CSV.
    private static let prefissoCripto = "XF000"
    private static func isinCripto(_ sigla: String) -> String? { (0...9).lazy.map { prefissoCripto + sigla + "001\($0)" }.first(where: CalcoliInvestimenti.isinValido) }

    /// Il broker nominato nelle righe ("Scalable Capital Broker deposito") o nel nome del file ("transazioni_scalable").
    private static func piattaforma(_ tabella: [[String]], _ nomeFile: String) -> String? {
        let testi = Set(tabella.dropFirst().joined()).map(Classificatore.normalizza), file = Classificatore.parole(nomeFile)
        return Portafoglio.piattaformeNote.first { p in testi.contains { $0.contains(Classificatore.normalizza(p)) } }
            ?? Portafoglio.piattaformeNote.first { p in Classificatore.normalizza(p).split(separator: " ").first.map { $0.count > 3 && file.contains(String($0)) } == true }
    }

    /// "ETF", "FUND", "Azione", "Bond". Dove c'è scritto solo "Security" lo dice il nome, e poi lo conferma Yahoo (`Prezzi.trovaListini`).
    private static func classe(_ scritta: String, _ nome: String, _ isin: String) -> TipoStrumento {
        if isin.hasPrefix(prefissoCripto) { return .cripto }
        let classe = Classificatore.parole(scritta), parole = Classificatore.parole(nome)
        if !classe.isDisjoint(with: ["etf", "etp", "etc", "fund", "fonds"]) { return .etf }
        if !classe.isDisjoint(with: ["stock", "azione", "azioni", "equity", "aktie", "share"]) { return .azione }
        if !classe.isDisjoint(with: ["bond", "obbligazione", "obbligazioni", "anleihe"]) { return .obbligazione }
        if !parole.isDisjoint(with: ["etf", "ucits", "ishares", "xtrackers", "vanguard", "spdr", "amundi", "lyxor", "wisdomtree", "invesco", "vaneck", "etc"]) { return .etf }
        return nome.contains(#/\d ?%|\b\d\d\/\d\d\b/#) || !parole.isDisjoint(with: ["btp", "bund", "treasury", "oat", "bonos"]) ? .obbligazione : .azione
    }

    // MARK: Il PDF di Trade Republic

    private typealias Parola = ParserEstratto.Parola

    /// L'estratto conto di Trade Republic. La data sta su due o tre righe ("16 / mag / 2027") e il resto della riga è centrato lì: ogni parola è del
    /// movimento col centro più vicino. L'ultimo importo è il saldo, che dice anche se l'altro è entrato o uscito.
    static func leggi(_ documento: PDFDocument, nomeFile: String) -> EstrattoLetto? {
        guard documento.page(at: 0)?.string?.contains("TRADE REPUBLIC") == true else { return nil }
        var letto = EstrattoLetto(nomeFile: nomeFile), saldo: Double?, finita = false
        letto.estratto.emittente = "Trade Republic"
        letto.estratto.broker = true
        letto.firma = "broker:Trade Republic"
        letto.colonne = .init()
        for i in 0..<documento.pageCount {
            guard let pagina = documento.page(at: i) else { continue }
            var parole = ParserEstratto.parole(pagina)
            // dopo i movimenti ci sono il riepilogo e i fondi monetari in cui la banca tiene i soldi: un'altra tabella
            let fine = parole.first { ["PANORAMICA", "SALDENÜBERSICHT", "BALANCE"].contains($0.testo) }?.r.midY
            if let fine { parole.removeAll { $0.r.midY < fine } }
            defer { finita = finita || fine != nil }
            if finita { break }
            if saldo == nil, let testo = pagina.string, let m = testo.firstMatch(of: #/([\d.]+,\d{2}) €\s+([\d.]+,\d{2}) €\s+([\d.]+,\d{2}) €\s+(-?[\d.]+,\d{2}) €/#) {   // iniziale, entrate, uscite, finale
                saldo = ParserEstratto.leggiImporto(String(m.output.1), virgolaDecimale: true)
                (letto.estratto.saldoIniziale, letto.estratto.saldoFinale) = (saldo, ParserEstratto.leggiImporto(String(m.output.4), virgolaDecimale: true))
                letto.estratto.iban = testo.firstMatch(of: #/IBAN\s+([A-Z]{2}\d{2}[A-Z0-9]{11,30})/#).map { String($0.output.1) }
            }
            // «DATA» c'è anche in testa alla prima pagina: vale quella accanto a «TIPO» e «DESCRIZIONE»
            guard let testa = parole.first(where: { $0.testo.hasPrefix("DESCRI") || $0.testo.hasPrefix("BESCHR") })?.r else { continue }
            func colonna(_ nomi: String...) -> CGFloat? { parole.first { nomi.contains($0.testo) && abs($0.r.midY - testa.midY) < 2 && $0.r.minX < testa.minX }?.r.minX }
            guard let sinistra = colonna("DATA", "DATUM", "DATE"), let tipi = colonna("TIPO", "TYP", "TYPE") else { continue }
            parole.removeAll { $0.r.midY >= testa.midY - 4 }
            let testi = testa.minX
            // nella colonna delle date, dall'alto: giorno, mese e anno, uno sotto l'altro o i primi due affiancati
            let date = linee(parole.filter { $0.r.minX > sinistra - 3 && $0.r.minX < tipi - 3 }).joined().map { $0 }
            let righe = date.indices.dropLast(2).compactMap { k -> (centro: CGFloat, data: Date)? in
                guard date[k].testo.wholeMatch(of: #/\d{2}/#) != nil, date[k + 2].testo.wholeMatch(of: #/20\d{2}/#) != nil,
                      let data = ParserEstratto.leggiData(date[k...(k + 2)].map(\.testo).joined(separator: " "), formato: "dd/MM/yyyy") else { return nil }
                return ((date[k].r.midY + date[k + 2].r.midY) / 2, data)
            }
            var celle = righe.map { _ in [Parola]() }
            for p in parole where p.r.minX > sinistra + 20 {
                guard let j = righe.indices.min(by: { abs(righe[$0].centro - p.r.midY) < abs(righe[$1].centro - p.r.midY) }), abs(righe[j].centro - p.r.midY) < 24 else { continue }
                celle[j].append(p)
            }
            for (riga, sue) in zip(righe, celle).sorted(by: { $0.0.centro > $1.0.centro }) {
                let importi = sue.filter { $0.testo.wholeMatch(of: #/-?[\d.]+,\d{2}/#) != nil }.sorted { $0.r.minX < $1.r.minX }.suffix(2).compactMap { p in ParserEstratto.leggiImporto(p.testo, virgolaDecimale: true).map { (p, $0) } }
                guard importi.count == 2, let prima = saldo else { letto.nonLette += 1; continue }
                saldo = importi[1].1
                let importo = (importi[1].1 - prima).centesimi
                if abs(abs(importo) - abs(importi[0].1)) > 0.005 { letto.nonLette += 1 }
                // dentro una casella l'ordine di PDFKit è quello giusto: due righe di testo vicine per altezza si mescolerebbero
                func testo(_ da: CGFloat, _ a: CGFloat) -> String { sue.filter { $0.r.minX > da - 3 && $0.r.minX < a - 3 }.map(\.testo).joined(separator: " ") }
                if importo != 0 { letto.estratto.righe.append(rigaTR(testo(tipi, testi), testo(testi, importi[0].0.r.minX), importo, riga.data)) }
            }
        }
        completaNomi(&letto.estratto.righe)
        return letto.estratto.righe.isEmpty ? nil : letto
    }

    /// Una riga di Trade Republic, dal PDF ("Commercio", "Transazione con carta") o dal CSV ("TRADING BUY", "CARD_TRANSACTION"): stessi testi, così lo stesso
    /// movimento preso dai due file si riconosce. "Savings plan execution IE00… iShares …, quantity: 0.123456" porta l'ISIN e le quote; prima del 2025 le quote no.
    private static func rigaTR(_ tipo: String, _ testo: String, _ importo: Double, _ data: Date) -> ParserEstratto.Riga {
        let t = Classificatore.normalizza(tipo.replacing(#/([a-zà-ú])([A-Z])/#) { "\($0.output.1) \($0.output.2)" })
        func è(_ nomi: String...) -> Bool { nomi.contains(where: t.contains) }
        func riga(_ s: String) -> ParserEstratto.Riga { .init(data: data, descrizione: s.trimmingCharacters(in: .whitespaces), importo: importo) }
        let provento = è("rendimento", "ertrag", "earning", "dividend")
        if provento || è("commercio", "trad", "handel"), let m = testo.firstMatch(of: #/\b([A-Z]{2}[A-Z0-9]{9}\d)\b/#), CalcoliInvestimenti.isinValido(String(m.output.1)) {
            let isin = String(m.output.1), dopo = testo[m.range.upperBound...], quote = dopo.firstMatch(of: #/,?\s*(?:quantity|quantità|menge|stück):\s*([\d.]+)/#)
            let nome = nomeBreve(String(quote.map { dopo[..<$0.range.lowerBound] } ?? dopo))
            // ciò che c'è scritto prima dell'ISIN e non il segno: venderne per meno della commissione costa
            let verbi = Classificatore.normalizza(String(testo[..<m.range.lowerBound]))
            let vende = ["sell", "vendita", "verkauf"].contains(where: verbi.contains) || (importo > 0 && !["buy", "acquisto", "savings plan", "sparplan"].contains(where: verbi.contains))
            let operazione: TipoOperazione = provento ? .dividendo : vende ? .vendita : .acquisto
            var r = riga(testo)
            r.titoli = Titoli(isin: isin, nome: nome.nilSeVuota ?? isin, tipo: classe("", nome, isin), operazione: operazione, quote: quote.flatMap { Double($0.output.1) } ?? 0, lordo: operazione == .acquisto ? abs(importo) : importo)
            return r
        }
        if è("carta", "card", "karte") {
            let negozio = testo.replacing(#/,? *ATM fee:.*$|null$/#, with: "")
            // allo sportello: con la commissione scritta, o una cifra tonda presa in una banca
            let sportello = negozio.count < testo.count && testo.contains("ATM fee")
                || (importo.truncatingRemainder(dividingBy: 10) == 0 && !Classificatore.parole(negozio).isDisjoint(with: ["banca", "banco", "bank", "bper", "credito", "cassa", "unicredit", "intesa", "sparkasse", "atm", "bancomat"]))
            var r = riga(sportello ? "Prelievo ATM " + negozio : negozio)
            if !sportello { r.codice = "CARD_PAYMENT" }
            return r
        }
        if è("bonifico", "transfer", "berweisung", "inpayment", "outbound", "inbound") {
            if let m = testo.firstMatch(of: #/(?i)(?:incoming|outgoing) transfer (?:from|for|to) (.+?)(?: \(([A-Z]{2}\d{2}[A-Z0-9]{8,30})\))?$/#) {
                var r = riga("Transfer \(importo > 0 ? "from" : "to") \(m.output.1)")
                (r.controparte, r.iban) = (String(m.output.1), m.output.2.map(String.init))
                return r
            }
            // "Apple Pay Top up", "Customer … inpayed", "PayOut to transit": vengono dal conto dell'utente, e ci tornano
            return riga((importo > 0 ? "Ricarica: " : "Giroconto: ") + testo.replacing(#/\S*\d\S*-\S+ ?|net: .*$/#, with: ""))
        }
        if è("interess", "interest", "zins") { return riga("Interessi: " + testo) }
        if è("impost", "tax", "steuer") { return riga((importo < 0 ? "Imposta sostitutiva: " : "Rimborso imposte: ") + testo) }
        if è("commission", "fee", "gebuhr") { return riga("Commissione: " + testo) }
        if è("amico", "premi", "bonus", "benefit", "referral", "gift", "saveback") { return riga("Cashback: " + testo) }
        return riga(tipo + " " + testo)
    }

    /// "iShares II plc - iShares Core MSCI World" dice due volte chi lo fa; "MICROSOFT DL-, 00000625 1234567890123456 KW" finisce con dei codici.
    private static func nomeBreve(_ s: String) -> String {
        let nome = s.replacing("- ", with: "-").replacing(" -", with: " - ").replacing(#/\s+(?:DL|EO|LS)-?,.*$|,?\s\d{8,}.*$/#, with: "").trimmingCharacters(in: .whitespaces)
        guard let r = nome.range(of: " - ") else { return nome }
        return String(nome[r.upperBound...]).trimmingCharacters(in: .whitespaces).nilSeVuota ?? nome
    }

    /// Righe di testo dall'alto, ognuna da sinistra.
    private static func linee(_ parole: [Parola]) -> [[Parola]] {
        var linee: [[Parola]] = []
        for p in parole.sorted(by: { $0.r.midY > $1.r.midY }) {
            if let u = linee.last?.first, abs(u.r.midY - p.r.midY) < 2 { linee[linee.count - 1].append(p) } else { linee.append([p]) }
        }
        return linee.map { $0.sorted { $0.r.minX < $1.r.minX } }
    }

    /// "Cash Dividend for ISIN IE00…": il nome è quello delle altre righe con lo stesso ISIN.
    private static func completaNomi(_ righe: inout [ParserEstratto.Riga]) {
        let noti = Dictionary(righe.compactMap(\.titoli).filter { $0.nome != $0.isin }.map { ($0.isin, $0) }, uniquingKeysWith: { a, b in a.nome.count >= b.nome.count ? a : b })
        for i in righe.indices { if let t = righe[i].titoli, let n = noti[t.isin] { (righe[i].titoli!.nome, righe[i].titoli!.tipo) = (n.nome, n.tipo) } }
    }

    // MARK: Dal file agli strumenti

    /// Certi file calcolano gli importi da quote arrotondate: delle vendite fatte per svuotare il conto può mancare un centesimo. Il conto di un broker non
    /// va sotto zero: se dopo un prelievo ne mancano uno o due, stavano nell'ultima vendita.
    static func pareggia(in context: ModelContext) {
        for c in (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { $0.ebAccountUid == nil }))) ?? [] where Portafoglio.èBroker(c) && c.saldoInizialeData == nil {
            func prelievo(_ m: Movimento) -> Bool { m.tipo == .giroconto && m.importo < 0 }
            let movimenti = c.movimenti.sorted { (calendario.startOfDay(for: $0.data), prelievo($0) ? 1 : 0) < (calendario.startOfDay(for: $1.data), prelievo($1) ? 1 : 0) }
            var saldo = c.saldoIniziale
            for (i, m) in movimenti.enumerated() {
                saldo = (saldo + Abbinamento.nelConto(m)).centesimi
                guard prelievo(m), saldo < 0, saldo > -0.025, let v = movimenti[..<i].last(where: { $0.importo > 0 && $0.tipo == .investimento && ($0.idEsterno ?? "").hasPrefix("file:") && $0.fonte != .utente }) else { continue }
                Contabilita.imposta(v, importoInValuta: (Abbinamento.nelConto(v) - saldo).centesimi, valuta: c.valuta)
                if let op = v.operazioni.first { op.importo = (op.importo - saldo).centesimi }
                saldo = 0
            }
        }
    }

    static func suggerimento(_ t: Titoli, con s: Schedario) -> Suggerimento {
        let provento = t.operazione.provento
        return Suggerimento(tipo: provento ? .entrata : .investimento, categoria: provento ? s.categoria("Interessi e dividendi") : nil, sottocategoria: provento ? "Dividendi e cedole" : "",
                            titolo: t.nome, chiave: Classificatore.chiave(t.nome), fonte: .banca)
    }

    /// L'operazione esatta, su uno strumento che nasce se non c'è. Prende il posto di quella stimata dal solo importo, o scelta a mano.
    static func registra(_ t: Titoli, di m: Movimento, piattaforma: String, in context: ModelContext) {
        guard m.tipo == (t.operazione.provento ? .entrata : .investimento) else { return }   // l'utente ha detto che è un'altra cosa
        let s = strumento(t, piattaforma, in: context)
        for op in Array(m.operazioni) { context.delete(op) }
        if PAC.compreso(m, in: s) { return t.operazione.provento ? () : PAC.registra(m, [(s, 1)], in: context) }   // c'era già nella «Situazione iniziale»
        // scritta a mano, o dal calendario di un piano: vale quella vera
        for op in s.operazioni where op.movimento == nil && op.tipo == t.operazione && op.natura.isEmpty && !Portafoglio.èSituazioneIniziale(op)
            && abs(Abbinamento.giorni(da: m.data, a: op.data)) <= Abbinamento.giorniAddebito && abs(op.importo - t.lordo) <= max(1, abs(t.lordo) * 0.005) { context.delete(op) }
        let soldi = abs(Abbinamento.nelConto(m))
        let op = Operazione(data: m.data, tipo: t.operazione, quote: t.operazione.provento ? 0 : t.quote, prezzo: t.quote > 0 ? t.lordo / t.quote * (s.tipo == .obbligazione ? 100 : 1) : 0, importo: t.lordo,
                            commissioni: t.lordo < 0 ? 0 : (t.operazione == .acquisto ? soldi - t.lordo : t.lordo - soldi).centesimi, cambioEUR: soldi > 0 ? abs(m.importo) / soldi : 1)
        context.insert(op)
        op.strumento = s
        op.movimento = m
        if !t.operazione.provento, op.prezzo > 0, m.data > s.ultimoPrezzoData ?? .distantPast { (s.ultimoPrezzo, s.ultimoPrezzoData) = (op.prezzo, m.data) }
    }

    /// Chi è stato venduto tutto va tra gli archiviati, col guadagno che ha fatto; ricomprato, torna.
    static func archiviaVenduti(_ righe: [ParserEstratto.Riga], piattaforma: String, in context: ModelContext) {
        for isin in Set(righe.compactMap(\.titoli?.isin)) {
            for s in (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { $0.isin == isin }))) ?? [] where è(s, di: piattaforma) {
                s.aggiorna(\.archiviato, a: s.operazioni.contains { $0.tipo == .vendita } && abs(Portafoglio.quote(s)) < 1e-6)
            }
        }
    }

    /// Annullata l'importazione, gli strumenti nati da quel file e rimasti senza niente non servono.
    static func togliVuoti(in context: ModelContext) {
        for s in (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { $0.isin != "" && $0.operazioni.isEmpty && $0.valutazioni.isEmpty && $0.allocazioni.isEmpty }))) ?? [] where Portafoglio.piattaformeNote.contains(s.piattaforma) { context.delete(s) }
    }

    private static func è(_ s: Strumento, di piattaforma: String) -> Bool { Classificatore.chiave(s.piattaforma).contains(Classificatore.chiave(piattaforma)) }

    private static func strumento(_ t: Titoli, _ piattaforma: String, in context: ModelContext) -> Strumento {
        let isin = t.isin, stessi = (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { $0.isin == isin }))) ?? []
        if let s = stessi.first(where: { è($0, di: piattaforma) }) { return s }
        let s = Strumento(nome: t.nome, isin: isin, tipo: t.tipo, piattaforma: piattaforma)
        s.valoreManuale = false   // il prezzo dell'ultimo acquisto, finché non se ne trova uno di borsa
        if t.tipo == .cripto { s.ticker = isin.dropFirst(prefissoCripto.count).prefix(3) + "-EUR" }
        context.insert(s)
        return s
    }
}

extension TipoOperazione {
    /// Soldi che lo strumento rende senza che cambi quanto se ne possiede.
    nonisolated var provento: Bool { self == .dividendo || self == .cedola }
}

extension String {
    var nilSeVuota: String? { trimmingCharacters(in: .whitespaces).isEmpty ? nil : self }
}

#if DEBUG
extension FileBroker {
    /// I tre formati, con righe inventate: le colonne sono quelle vere.
    static func autoverifica() {
        func g(_ m: Int, _ d: Int) -> Date { BancoDiProva.giorno(2027, m, d) }
        func porta(_ testo: String, nomeFile: String = "file", _ b: BancoDiProva) -> (letto: EstrattoLetto, conto: Conto, voci: [ImportEstratto.Voce], i: Importazione) {
            let letto = ImportEstratto.leggi(testo: testo, nomeFile: nomeFile, in: b.ctx).letto, conto = ImportEstratto.conto(per: letto, in: b.ctx).conto, voci = ImportEstratto.voci(letto, su: conto, in: b.ctx)
            let i = ImportEstratto.importa(letto, voci, su: conto, in: b.ctx)
            Classificatore.rileggiIncerti(in: b.ctx)
            PAC.assegna(in: b.ctx)
            try! b.ctx.save()
            return (letto, conto, voci, i)
        }
        func strumenti(_ b: BancoDiProva) -> [Strumento] { (try? b.ctx.fetch(FetchDescriptor<Strumento>(sortBy: [SortDescriptor(\.nome)]))) ?? [] }
        precondition(leggi([["Data", "Descrizione", "Importo"], ["01/02/2027", "BAR SPORT", "-3,50"]], nomeFile: "movimenti") == nil)

        do {   // Trade Republic: collegata manda solo data e importo, il suo file dice che cos'erano
            let b = BancoDiProva(), corrente = b.conto("Banca Blu"), tr = b.conto("Trade Republic", istituto: "Trade Republic")
            let uscita = b.arriva(g(1, 4), -1_000, "BONIFICO A TRADE REPUBLIC BANK", corrente), entrata = b.arriva(g(1, 5), 1_000, "", tr)
            let azioni = b.arriva(g(1, 6), -501, "", tr), fondo = b.arriva(g(1, 15), -100, "", tr), interessi = b.arriva(g(2, 1), 0.35, "", tr)
            precondition(uscita.coppia == entrata.coppia && !entrata.coppia.isEmpty && azioni.daRiconoscere && fondo.daRiconoscere && b.totali.spese == 601, b.elenco)
            precondition(interessi.sottocategoria == "Interessi" && !interessi.daRiconoscere, b.elenco)
            func riga(_ data: String, _ categoria: String, _ tipo: String, _ classe: String = "", _ nome: String = "", _ isin: String = "", _ quote: String = "", _ importo: String = "", _ costo: String = "", _ tassa: String = "", _ testo: String, mcc: String = "") -> String {
                ["\(data)T10:00:00.000000Z", data, "DEFAULT", categoria, tipo, classe, nome, isin, quote, "", importo, costo, tassa, "EUR", "", "", "", testo, "", "", "", "", mcc].map { "\"\($0)\"" }.joined(separator: ",")
            }
            let testa = "\"datetime\",\"date\",\"account_type\",\"category\",\"type\",\"asset_class\",\"name\",\"symbol\",\"shares\",\"price\",\"amount\",\"fee\",\"tax\",\"currency\",\"original_amount\",\"original_currency\",\"fx_rate\",\"description\",\"transaction_id\",\"counterparty_name\",\"counterparty_iban\",\"payment_reference\",\"mcc_code\""
            let file = [testa, riga("2027-01-05", "CASH", "TRANSFER_INSTANT_INBOUND", "", "", "", "", "1000.000000", "", "", "Incoming transfer from Mario Rossi"),
                        riga("2027-01-06", "TRADING", "BUY", "STOCK", "Apple", "US0378331005", "10.0000000000", "-500.00", "-1.00", "", "Buy trade US0378331005 APPLE INC, quantity: 10"),
                        riga("2027-01-15", "TRADING", "BUY", "FUND", "Core MSCI World (Acc)", "IE00B4L5Y983", "1.2345670000", "-100.00", "", "", "Savings plan execution IE00B4L5Y983 iShares Core MSCI World, quantity: 1.234567"),
                        riga("2027-02-01", "CASH", "INTEREST_PAYMENT", "", "", "", "", "0.500000", "", "-0.15", "Interest payment"), riga("2027-02-10", "CORPORATE_ACTION", "SPLIT", "STOCK", "Apple", "US0378331005", "10.0000000000", "", "", "", "Split"),
                        riga("2027-03-15", "CASH", "DIVIDEND", "STOCK", "Apple", "US0378331005", "10.0000000000", "12.000000", "", "-3.17", "Cash Dividend for ISIN US0378331005"),
                        riga("2027-04-01", "CASH", "CARD_TRANSACTION", "", "", "", "", "-25.500000", "", "", "Esselunga", mcc: "5411"),
                        riga("2027-05-05", "TRADING", "SELL", "STOCK", "Apple", "US0378331005", "-4.0000000000", "240.00", "-1.00", "-2.37", "Sell trade US0378331005 APPLE INC, quantity: 4")].joined(separator: "\n")
            let r = porta(file, b), s = strumenti(b)
            precondition(r.conto === tr && r.letto.senzaSoldi == 1 && r.letto.nonLette == 0 && r.voci.count { if case .completa = $0.stato { true } else { false } } == 4 && b.movimenti.filter { $0.conto === tr }.count == 7, "\(r.voci.map(\.stato)) \(b.elenco)")
            precondition(s.map(\.nome) == ["Apple", "Core MSCI World (Acc)"] && s.map(\.tipo) == [.azione, .etf] && s.allSatisfy { $0.piattaforma == "Trade Republic" && !$0.archiviato }, "\(s.map(\.nome))")
            precondition(Portafoglio.quote(s[0]) == 6 && abs(Portafoglio.quote(s[1]) - 1.234567) < 1e-9 && Portafoglio.versatoEUR(s[0].operazioni).centesimi == 264.37 && s[0].ultimoPrezzo == 60, "\(Portafoglio.versatoEUR(s[0].operazioni))")
            precondition(Portafoglio.Storia(s[0]).incassato.centesimi == 8.83 && b.movimenti.contains { $0.importo == 8.83 && $0.sottocategoria == "Dividendi e cedole" && $0.tipo == .entrata }, b.elenco)
            precondition(PAC.daAssegnare(in: b.ctx).isEmpty && azioni.titolo == "Apple" && !entrata.coppia.isEmpty && b.totali.spese == 25.5 && entrata.descrizioneOriginale == "Transfer from Mario Rossi", b.elenco)
            // la seconda volta non c'è niente di nuovo; annullata, i movimenti della banca restano e gli strumenti spariscono
            precondition(ImportEstratto.voci(r.letto, su: tr, in: b.ctx).allSatisfy { $0.stato == .presente })
            ImportEstratto.annulla(r.i, in: b.ctx)
            precondition(strumenti(b).isEmpty && b.movimenti.filter { $0.conto === tr }.count == 4 && azioni.muto && azioni.daRiconoscere && !entrata.coppia.isEmpty && PAC.daAssegnare(in: b.ctx).isEmpty, b.elenco)
        }
        do {   // le quote del file sono arrotondate: svuotando il conto manca un centesimo, che era nell'ultima vendita
            let b = BancoDiProva(), testo = """
                Data;Ora;Tipo;Direzione;Nome;Descrizione originale;ISIN;Tipo strumento;Quantità;Prezzo;Controvalore;Commissione;Imposte;Importo netto;Valuta;Stato
                2027-01-10;;Deposito;;Scalable Capital Broker deposito;Scalable Capital Broker deposito;;;;;;;;100;EUR;Regolata
                2027-01-11;08:36:42;Acquisto;Acquisto;iShares Core MSCI World (Acc);iShares Core MSCI World;IE00B4L5Y983;ETF;1;80;80;;;-80;EUR;Regolata
                2027-02-10;13:00:00;Vendita;Vendita;iShares Core MSCI World (Acc);iShares Core MSCI World;IE00B4L5Y983;ETF;1;90,3344;90,3344;0,99;;89,3444;EUR;Regolata
                2027-02-12;;Prelievo;;Scalable Capital Broker prelievo;Scalable Capital Broker prelievo;;;;;;;;-109,35;EUR;Regolata
                2027-03-01;;Deposito;;Scalable Capital Broker deposito;Scalable Capital Broker deposito;;;;;;;;50;EUR;Regolata
                """, r = porta(testo, b)
            precondition(Contabilita.saldo(r.conto).centesimi == 49.99, "\(Contabilita.saldo(r.conto))")
            for _ in 1...2 { pareggia(in: b.ctx) }   // la seconda volta non c'è più niente da pareggiare
            try! b.ctx.save()
            let vendita = b.movimenti.first { $0.importo > 80 && $0.tipo == .investimento }!
            precondition(Contabilita.saldo(r.conto).centesimi == 50 && vendita.importo == 89.35 && strumenti(b).count == 1, "\(Contabilita.saldo(r.conto)) \(b.elenco)")
            // lo stesso file di nuovo: la riga si riconosce anche se adesso vale un centesimo in più
            precondition(ImportEstratto.voci(r.letto, su: r.conto, in: b.ctx).allSatisfy { $0.stato == .presente })
        }
        do {   // Scalable non si collega: il conto nasce dal file, e i versamenti verso di lei diventano spostamenti
            let b = BancoDiProva(), corrente = b.conto("Banca Blu")
            let addebito = b.arriva(g(1, 21), -50, "ADDEBITO DIRETTO SDD - SDD CORE: 5AB12345C6DEF Scalable Capital Bank GmbH", corrente)
            precondition(addebito.tipo == .investimento && PAC.daAssegnare(in: b.ctx).count == 1, b.elenco)
            let r = porta("""
                date;time;status;reference;description;assetType;type;isin;shares;price;amount;fee;tax;currency
                2027-01-22;09:00:00;Executed;"A1";"Deposit";Cash;Deposit;;;;50,00;0,00;0,00;EUR
                2027-01-22;12:56:05;Executed;"A2";"iShares Core MSCI World (Acc)";Security;Savings plan;IE00B4L5Y983;0,5;80,00;-39,99999898;0,00;0,00;EUR
                2027-02-10;13:10:35;Cancelled;"A3";"Apple Inc";Security;Buy;US0378331005;1;50,00;-50,00;0,00;0,00;EUR
                2027-03-10;13:10:35;Executed;"A4";"iShares Core MSCI World (Acc)";Security;Sell;IE00B4L5Y983;0,5;90,00;45,00;0,99;1,01;EUR
                2027-03-31;23:59:00;Executed;"A5";"Conto";Cash;Interest;;;;0,20;0,00;0,05;EUR
                """, b), s = strumenti(b)
            precondition(r.conto.nome == "Scalable Capital" && r.conto.tipo == .corrente && r.voci.count == 4 && Contabilita.saldo(r.conto).centesimi == 53.15, "\(Contabilita.saldo(r.conto)) \(b.elenco)")
            precondition(addebito.tipo == .giroconto && !addebito.coppia.isEmpty && PAC.daAssegnare(in: b.ctx).isEmpty && b.totali.spese == 0 && b.movimenti.contains { $0.sottocategoria == "Interessi" && $0.importo == 0.15 }, b.elenco)
            precondition(s.count == 1 && s[0].archiviato && s[0].tipo == .etf && Portafoglio.Storia(s[0]).guadagno.centesimi == 3, "\(s.map { ($0.nome, $0.archiviato, Portafoglio.Storia($0).guadagno) })")
            // ricomprato, torna. Le stesse colonne con altri nomi, come le scrive chi copia la pagina dei movimenti
            let poi = porta("""
                Data;Ora;Tipo;Direzione;Nome;Descrizione originale;ISIN;Tipo strumento;Quantità;Prezzo;Controvalore;Commissione;Imposte;Importo netto;Valuta;Stato
                2027-04-22;08:36:42;Piano di accumulo;Acquisto;iShares Core MSCI World (Acc);iShares Core MSCI World;IE00B4L5Y983;ETF;0,25;80;20;;;-20,08;EUR;Regolata
                2027-04-20;;Deposito;;Scalable Capital Broker deposito;Scalable Capital Broker deposito;;;;;;;;50;EUR;Regolata
                2027-04-28;;Distribuzione;;iShares Core MSCI World (Acc);iShares Core MSCI World;IE00B4L5Y983;ETF;;;;;;0,03;EUR;Regolata
                """, b)
            precondition(poi.conto === r.conto && poi.voci.count == 3 && !s[0].archiviato && Portafoglio.quote(s[0]).centesimi == 0.25 && s[0].operazioni.contains { $0.tipo == .acquisto && $0.commissioni == 0.08 }
                && s[0].operazioni.contains { $0.tipo == .dividendo && $0.importo == 0.03 }, "\(poi.voci.map(\.riga)) \(b.elenco)")
        }
        do {   // Trading 212: il totale è già al netto, e senza segno
            let b = BancoDiProva(), r = porta("""
                Action,Time,ISIN,Ticker,Name,Notes,ID,No. of shares,Price / share,Currency (Price / share),Exchange rate,Result,Currency (Result),Total,Currency (Total)
                Deposit,2027-01-11 09:00:00,,,,"Transaction ID: 1",A1,,,,,,,100.00,"EUR"
                Market buy,2027-01-12 10:11:12.345,US0378331005,AAPL,"Apple",,A2,0.5000000000,180.00,USD,1.08,,,83.50,"EUR"
                Dividend (Dividend),2027-02-12 10:00:00,US0378331005,AAPL,"Apple",,A3,0.5000000000,0.24,USD,Not available,,,0.10,"EUR"
                """, b), s = strumenti(b)
            precondition(r.conto.nome == "Trading 212" && r.voci.map(\.riga.importo) == [100, -83.5, 0.1] && s.map(\.nome) == ["Apple"] && Portafoglio.quote(s[0]) == 0.5 && b.totali.spese == 0 && Contabilita.saldo(r.conto).centesimi == 16.6, "\(r.voci.map(\.riga)) \(b.elenco)")
        }
        print("FileBroker.autoverifica OK")
    }
}
#endif
