import Foundation

// Parser a regole per scontrini italiani: righe, quantità, sconti, totale, pagamento, data, P.IVA, diciture fiscali. In più la
// ricostruzione delle righe visive dall'OCR e la divisione delle foto di una sessione in scontrini. Entra testo, escono dati.

/// Dati letti da uno scontrino.
struct BozzaScontrino {
    struct Riga: Equatable {
        var testo: String
        var quantita: Double = 1
        /// Prezzo pieno di un pezzo (o al kg, al litro).
        var prezzoUnitario: Double
        /// Quanto è stato pagato, già scontato.
        var totale: Double
        var nomeProdotto: String = ""
        /// "pz", "kg" o "l".
        var unita: String = "pz"
        /// Quantità per confezione nell'unità (0,5 per 500 g). nil = sconosciuta.
        var formato: Double? = nil
        /// Come `RigaScontrino.tipoFiscale`.
        var tipoFiscale: String = ""
    }

    /// Righe dell'intestazione che possono essere il nome del negozio: sopra l'insegna c'è spesso la ragione sociale.
    var nomi: [String] = []
    var partitaIva = ""
    var indirizzo = ""
    var data: Date?
    var totale: Double?
    var valuta = "EUR"
    var righe: [Riga] = []
    /// Reso o annullo: i soldi tornano indietro. Qui gli importi restano positivi.
    var reso = false
    /// Riporta il codice fiscale di chi compra (scontrino "parlante").
    var conCodiceFiscale = false
    /// Quanto è stato pagato con la carta, in contanti e con altro (buoni pasto, buoni regalo, SSN). Tutti a 0: non si legge.
    var carta = 0.0, contanti = 0.0, altro = 0.0
    /// Gli importi pagati che si leggono fanno il totale; oppure no, e allora uno è letto male o manca. Nessuno dei due: non se ne leggono.
    var totaleConfermato = false, pagamentoIncerto = false
    /// Nella stessa foto ce n'è un altro, sotto: qui c'è solo il primo.
    var piùDiUno = false

    var negozio: String { nomi.first ?? "" }
    var sommaRighe: Double { righe.reduce(0) { $0 + $1.totale }.centesimi }
}

enum ParserScontrino {

    // MARK: Righe visive dall'OCR

    /// Pezzo di testo riconosciuto, in coordinate normalizzate 0…1 con origine in basso a sinistra (come Vision).
    struct Frammento {
        var testo: String
        /// Bordo sinistro.
        var x: Double
        var yCentro: Double
        var altezza: Double
        var larghezza = 0.0
        /// Di quanto sale il testo andando verso destra (Δy/Δx): dice se la foto è storta.
        var pendenza = 0.0
    }

    /// Raggruppa i frammenti che stanno sulla stessa riga (descrizione a sinistra, prezzo a destra),
    /// dall'alto in basso e da sinistra a destra. Le colonne sono separate da due spazi. Uno scontrino ha righe di una cinquantina di
    /// caratteri: quelle lunghissime di un file strano si tagliano, se no analizzarle terrebbe fermo il telefono.
    static func ricostruisciRighe(_ frammenti: [Frammento]) -> [String] {
        // una foto della libreria storta di un grado e mezzo darebbe a ogni prodotto il prezzo di un altro: si toglie la pendenza
        // mediana dei pezzi lunghi (quelli corti la misurano male)
        let pendenze = frammenti.filter { $0.larghezza > 0.1 }.map(\.pendenza).sorted()
        let pendenza = pendenze.isEmpty ? 0 : pendenze[pendenze.count / 2]
        let dritti = frammenti.map { f in
            var f = f
            f.yCentro -= pendenza * (f.x + f.larghezza / 2)
            return f
        }
        var righe: [(y: Double, h: Double, pezzi: [Frammento])] = []
        for f in dritti.sorted(by: { $0.yCentro > $1.yCentro }) where !f.testo.trimmingCharacters(in: .whitespaces).isEmpty {
            // stessa riga se i centri distano meno di metà altezza
            if let i = righe.indices.last(where: { abs(righe[$0].y - f.yCentro) < 0.5 * min(righe[$0].h, f.altezza) + 0.002 }) {
                righe[i].pezzi.append(f)
                let n = Double(righe[i].pezzi.count)
                righe[i].y += (f.yCentro - righe[i].y) / n
                righe[i].h += (f.altezza - righe[i].h) / n
            } else {
                righe.append((f.yCentro, f.altezza, [f]))
            }
        }
        return righe.sorted { $0.y > $1.y }.map { r in
            pulisciOCR(String(r.pezzi.sorted { $0.x < $1.x }.map { $0.testo.trimmingCharacters(in: .whitespaces) }.joined(separator: "  ").prefix(200)))
        }
    }

    /// Errori tipici dell'OCR sui numeri: "1, 5L" → "1,5L", "2 ,10" → "2,10", "16,O0" → "16,00".
    static func pulisciOCR(_ riga: String) -> String {
        riga.replacingOccurrences(of: #"(\d)([,.]) (\d{1,3})(?!\d)"#, with: "$1$2$3", options: .regularExpression)
            .replacingOccurrences(of: #"(\d) ([,.]\d{2})(?!\d)"#, with: "$1$2", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\d[.,])O(?=[\dO](?!\w))|(?<=\d[.,][\dO])O(?!\w)"#, with: "0", options: .regularExpression)
    }

    // MARK: Più foto nella stessa sessione

    /// Il testo dello scontrino in corso con la foto accodata, o nil se la foto è di un altro scontrino. Nel dubbio sono due: uno in più
    /// si vede e si elimina, uno finito dentro un altro sparisce senza che nessuno se ne accorga.
    static func continua(_ righe: [String], con nuove: [String]) -> [String]? {
        guard !righe.isEmpty, !nuove.isEmpty else { return nil }   // una foto senza testo può essere qualunque cosa
        let prima = Intestazione(righe), dopo = Intestazione(nuove)
        // la ricevuta del POS spillata sotto
        if dopo.pos, !dopo.documento { return righe + nuove }
        // un'intestazione in mezzo apre uno scontrino nuovo; una partita IVA da sola no: certi la stampano in fondo
        if dopo.documento, prima.documento || prima.totale != nil || prima.prodotti > 0 { return nil }
        if let a = prima.partitaIva, let b = dopo.partitaIva, a != b { return nil }
        // due caffè nello stesso bar hanno quasi tutte le righe uguali: li distinguono il momento e il totale
        if let a = prima.data, let b = dopo.data, a != b { return nil }
        if let a = prima.totale, let b = dopo.totale, a != b || dopo.partitaIva != nil { return nil }
        if let unite = unisciSovrapposte(righe, nuove) { return torna(righe + nuove) && !torna(unite) ? righe + nuove : unite }
        // dopo il totale non ci sono altri prodotti
        if prima.totale != nil, dopo.totale != nil || dopo.prodotti >= 2 { return nil }
        return righe + nuove
    }

    /// Ciò che distingue uno scontrino da un altro, letto in una foto.
    private struct Intestazione {
        let documento, pos: Bool
        let partitaIva: String?
        let data: Date?
        let totale: Double?
        let prodotti: Int

        init(_ righe: [String]) {
            let norme = righe.map(normalizza)
            documento = norme.contains { $0.contains(ParserScontrino.documento) }
            pos = norme.contains { contiene($0, ["TML", "TERMINALE", "ACQUIRER", "PAN", "STAN"]) }
            let iva = ParserScontrino.partitaIva(in: righe.filter { contiene(normalizza($0), ["IVA", "PIVA", "P I", "PI"]) })
            partitaIva = iva.isEmpty ? nil : iva
            data = dataConOra(in: righe)
            totale = rigaDelTotale(righe, norme).flatMap { importo(righe, $0) }
            prodotti = righe.filter { (prezzoFinale($0).map { lettere($0.descrizione) >= 2 } ?? false) && !daIgnorare(normalizza($0)) && !isTotale(normalizza($0)) }.count
        }
    }

    /// La somma delle righe fa il totale.
    private static func torna(_ righe: [String]) -> Bool {
        let b = analizza(righe.joined(separator: "\n"))
        return b.totale.map { abs($0 - b.sommaRighe) < 0.005 } ?? false
    }

    /// Per non perdere righe le foto di uno scontrino lungo si sovrappongono: le righe fotografate due volte si tengono una volta sola.
    /// nil se la seconda foto non ripete la fine della prima. Il bordo può tagliare una riga e l'OCR leggerne una in due modi: basta che
    /// ne coincidano almeno due, e metà di quelle affiancate.
    static func unisciSovrapposte(_ prima: [String], _ dopo: [String]) -> [String]? {
        func impronta(_ s: String) -> [Character] { s.uppercased().filter { $0.isLetter || $0.isNumber } }
        // stesso prezzo in fondo e al massimo una lettera diversa
        func uguali(_ a: [Character], _ b: [Character]) -> Bool { a == b ? a.count > 2 : a.count > 5 && a.suffix(3) == b.suffix(3) && a.difference(from: b).count <= 2 }
        let a = prima.map(impronta), b = dopo.map(impronta)
        var migliore: (inizio: Int, uguali: Int, ultima: Int)?
        for inizio in a.indices {
            let affiancate = min(a.count - inizio, b.count)
            let trovate = (0..<affiancate).filter { uguali(a[inizio + $0], b[$0]) }
            guard trovate.count >= 2, trovate.count * 2 >= affiancate, trovate.count > (migliore?.uguali ?? 0) else { continue }
            migliore = (inizio, trovate.count, trovate.last!)
        }
        // la seconda foto deve continuare la prima, non starci dentro da un'altra parte
        guard let m = migliore, a.count - (m.inizio + m.ultima) <= 3 else { return nil }
        return Array(prima.prefix(m.inizio + m.ultima + 1) + dopo.dropFirst(m.ultima + 1))
    }

    // MARK: Analisi del testo

    static func analizza(_ testo: String) -> BozzaScontrino {
        let righe = testo.components(separatedBy: .newlines)
            // "–", "—" e "−" (meno tipografico) valgono come il segno meno
            .map { pulisciOCR($0.replacingOccurrences(of: "[\u{2013}\u{2014}\u{2212}]", with: "-", options: .regularExpression)).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let norme = righe.map(normalizza)
        let iTotale = rigaDelTotale(righe, norme)
        // i prodotti finiscono dove c'è scritto "TOTALE", anche se la cifra è illeggibile, o dove comincia il pagamento
        let iPagamento = righe.indices.first { i in
            (norme[i].hasPrefix("DI CUI IVA") || (norme[i].hasPrefix("PAGAMENTO") && contiene(norme[i], paroleCarta + ["CONTANTE", "CONTANTI"]))) && importo(righe, i) != nil
        }
        let fine = min(iTotale ?? norme.firstIndex(where: isTotale) ?? righe.count, iPagamento ?? righe.count)
        let iDocumento = norme.firstIndex { $0.contains(documento) }
        let primoPrezzo = righe.indices.first { prezzoFinale(righe[$0]) != nil && leggiData(righe[$0]) == nil } ?? righe.count

        var b = BozzaScontrino()
        b.nomi = nomi(in: Array(righe.prefix(min(iDocumento ?? 10, primoPrezzo, 10))))
        b.indirizzo = indirizzo(in: righe)
        b.partitaIva = partitaIva(in: righe)
        b.data = data(in: righe)
        b.totale = iTotale.flatMap { importo(righe, $0) }
        if let i = iTotale, let altro = norme[i...].firstIndex(where: { $0.contains(documento) }) { b.piùDiUno = rigaDelTotale(Array(righe[altro...]), Array(norme[altro...])) != nil }
        // sopra "DOCUMENTO COMMERCIALE" c'è il codice fiscale del negoziante, sotto quello di chi compra
        b.conCodiceFiscale = codiceFiscale(in: Array(righe.dropFirst(iDocumento ?? min(primoPrezzo, righe.count))))
        let sanitario = norme.contains { contiene($0, ["FARMACIA", "PARAFARMACIA", "FARMACO", "FARMACI", "MEDICINALE", "MEDICINALI", "AIC", "MINSAN", "SSN", "ASL", "OSPEDALE", "OSPEDALIERA"]) }
        var voci = leggiVoci(righe[..<fine], sanitario: sanitario)
        let dopo = Array(righe[min(fine, righe.count)...])

        // "emesso per RESO MERCE" sta subito sotto "DOCUMENTO COMMERCIALE"; "per reso o cambio entro 30 giorni" in fondo è solo un avviso, e
        // "RESO MERCE -39,90" è un prodotto restituito dentro un acquisto
        let intestazione = iDocumento.map { i in (i..<min(i + 4, righe.count)).filter { prezzoFinale(righe[$0]) == nil }.map { norme[$0] }.joined(separator: " ") } ?? ""
        b.reso = contiene(intestazione, ["RESO MERCE", "PER RESO", "PER ANNULLO", "PER ANNULLAMENTO", "PER RIMBORSO"])
        if let t = b.totale, t < 0 {
            // senza prodotti resi non è un rimborso: "TOTALE - 21,65" ha un trattino
            if !b.reso, voci.isEmpty || voci.contains(where: { $0.totale > 0 }) { b.totale = nil } else {
                b.reso = true
                b.totale = -t
                voci = voci.map { var r = $0; r.totale = abs(r.totale); r.prezzoUnitario = abs(r.prezzoUnitario); return r }
            }
        }
        if b.totale == nil {
            // illeggibile, ma ripetuto nel pagamento: vale solo se è anche la somma delle righe
            let somma = voci.reduce(0) { $0 + $1.totale }.centesimi, scritti = dopo.compactMap { prezzoFinale($0)?.valore }
            func scritto(_ x: Double) -> Bool { x > 0 && scritti.contains { abs($0 - x) < 0.005 } }
            if scritto(somma) { b.totale = somma }
            // si legge la cifra ma non la parola "TOTALE": sembra un prodotto che costa quanto tutti gli altri insieme
            else if iTotale == nil, let u = voci.last, abs(somma - 2 * u.totale) < 0.005, scritto(u.totale) { b.totale = u.totale; voci.removeLast() }
        }
        b.righe = voci
        // se la valuta non si capisce la cifra da sola non basta
        if let v = valuta(righe, norme, totale: b.totale, scrittoIn: fine) { b.valuta = v } else { b.totale = nil }
        // se il totale non è stato letto resta nil: usare la somma delle righe spegnerebbe il controllo «somma = totale»
        leggiPagamento(Array(dopo.dropFirst(fine == iTotale ? 1 : 0)), in: &b)
        return b
    }

    /// Righe dei prodotti, con quantità, sconti e storni già applicati.
    private static func leggiVoci(_ righe: ArraySlice<String>, sanitario: Bool) -> [BozzaScontrino.Riga] {
        var voci: [BozzaScontrino.Riga] = []
        var quantitaInAttesa: Quantita?           // "2 x 0,89" stampato prima del prodotto
        var nomeInAttesa: String?                 // nome stampato sopra il prezzo
        var sezione = ""                          // "FARMACO" stampato sopra i prodotti
        // uno sconto stampato dopo il subtotale vale per tutta la spesa
        var dopoSubtotale = false, scontoSuTutto = 0.0

        // "2 CAFFE'  2,40": il numero in testa è la quantità se c'è la colonna, o se tutte le righe cominciano così e il prezzo si divide in
        // centesimi interi ("7 UP 1,50" no). "04 PANE" è il codice del reparto
        let conPrezzo = righe.filter { r in
            let n = normalizza(r)
            return (prezzoFinale(r).map { lettere($0.descrizione) >= 2 && $0.valore > 0 } ?? false) && rigaQuantita(r) == nil && !daIgnorare(n) && !isSconto(n) && !isTotale(n) && leggiData(r) == nil
        }
        let quantitaInTesta = righe.contains { contiene(normalizza($0), ["QTA", "Q TA", "QUANTITA"]) }
            || (!conPrezzo.isEmpty && conPrezzo.allSatisfy { r in
                guard let p = prezzoFinale(r), let g = gruppi(reTesta, p.descrizione), let n = Double(g[1]!), !g[1]!.hasPrefix("0"), g[2]!.contains(#/\p{L}{3}/#) else { return false }
                return abs((p.valore / n).centesimi * n - p.valore) < 0.005
            })

        for riga in righe {
            let norm = normalizza(riga)
            if contiene(norm, ["SUBTOTALE", "SUBTOT", "SUB TOTALE", "SUB TOT", "TOTALE PARZIALE"]) || isTotale(norm) { dopoSubtotale = !voci.isEmpty; continue }

            if let q = rigaQuantita(riga) {
                if let tot = q.totale, let d = nomeInAttesa {
                    // "2 x 0,89  1,78" sotto una descrizione senza prezzo
                    voci.append(voce(d, q, totale: tot))
                    if sanitario { voci[voci.count - 1].tipoFiscale = tipoFiscale(normalizza(d)) ?? sezione }
                    nomeInAttesa = nil
                } else if let u = voci.indices.last, voci[u].quantita == 1, abs(q.pezzi * q.prezzo - voci[u].totale) < 0.02 {
                    // quantità stampata sotto la riga
                    voci[u].quantita = q.pezzi
                    voci[u].prezzoUnitario = q.prezzo
                    if q.unita != "pz" { voci[u].unita = q.unita; voci[u].formato = 1 }
                } else {
                    quantitaInAttesa = q
                }
                continue
            }
            // "13-11-26 ORE 18.45" non è un prodotto da 18,45
            if daIgnorare(norm) || leggiData(riga) != nil || codiceFiscale(in: [riga]) { continue }

            guard let p = prezzoFinale(riga) else {
                if sanitario, let t = tipoFiscale(norm), soloDicitura(norm) {
                    // la dicitura sta sotto il prodotto, oppure sopra e vale per quelli che seguono
                    if let u = voci.indices.last, voci[u].tipoFiscale.isEmpty { voci[u].tipoFiscale = t } else if voci.last?.tipoFiscale != t { sezione = t }
                } else if lettere(riga) >= 2, !(sanitario && soloDicitura(norm)) {
                    // descrizione senza prezzo ("BANANE" e sotto il peso): si usa solo se la riga dopo è un prezzo
                    nomeInAttesa = riga
                }
                continue
            }

            var descrizione = p.descrizione
            if lettere(descrizione) < 2 {
                if let n = nomeInAttesa { descrizione = n }
                else if p.valore < 0 { descrizione = "Sconto" }   // "3X2 -1,80" o un importo negativo da solo
                else { continue }
            } else if let n = nomeInAttesa, lettere(sostituisci(rePeso, descrizione)) < 2 {
                descrizione = n + " " + descrizione   // "BANANE" e sotto "KG 0,735  1,83"
            } else if sanitario, let n = nomeInAttesa, soloDicitura(normalizza(descrizione)) {
                descrizione = n   // "TACHIPIRINA 1000" e sotto "FARMACO  5,50"
            }
            nomeInAttesa = nil

            var valore = p.valore
            if valore > 0, isSconto(norm) { valore = -valore }
            // "BUONO SCONTO SPESA -5,00", o qualunque sconto dopo il subtotale; "SCONTO VINO" riguarda solo il vino
            if valore < 0, dopoSubtotale || contiene(norm, ["SPESA", "CARRELLO", "BUONO"]), !isStorno(norm), nominata(norm, in: voci, valore) == nil {
                scontoSuTutto -= valore
                quantitaInAttesa = nil
                continue
            }

            if let q = quantitaInAttesa, abs(q.pezzi * q.prezzo - valore) < 0.02 {
                voci.append(voce(descrizione, q, totale: valore))
            } else if valore > 0, let s = scomponi(descrizione, totale: valore, quantitaInTesta: quantitaInTesta) {
                voci.append(voce(s.testo, s.quantita, totale: valore))
            } else {
                voci.append(voce(descrizione, Quantita(pezzi: 1, prezzo: valore), totale: valore))
            }
            if sanitario { voci[voci.count - 1].tipoFiscale = tipoFiscale(norm) ?? tipoFiscale(normalizza(descrizione)) ?? sezione }
            quantitaInAttesa = nil
        }
        // le righe a 0,00 (busta in omaggio, componenti del menu) non sono spese
        return ripartisci(scontoSuTutto, su: applicaSconti(voci.filter { $0.totale != 0 }))
    }

    /// Le righe di sconto (importo negativo) spariscono. "STORNO LATTE", "SCONTO VINO" o "LATTE -1,29" valgono per la riga che nominano;
    /// "STORNO -1,29" annulla l'ultima con quell'importo. Le altre si tolgono dalla riga più vicina sopra che le può assorbire, di solito
    /// quella subito sopra; in un menu è il menu (l'aggiunta da 0,40 stampata in mezzo resta intera). Se nessuna riga basta da sola si
    /// toglie risalendo dalle ultime. Il prezzo unitario resta quello pieno: il totale della riga è quello pagato.
    static func applicaSconti(_ righe: [BozzaScontrino.Riga]) -> [BozzaScontrino.Riga] {
        guard let prima = righe.firstIndex(where: { $0.totale > 0 }) else { return righe }   // tutte negative: è un reso, non sconti
        // stampato prima dei prodotti ("VUOTI RESI -1,20"): vale per tutta la spesa
        if prima > 0 { return ripartisci(-righe[..<prima].reduce(0) { $0 + $1.totale }, su: applicaSconti(Array(righe[prima...]))) }
        var esito: [BozzaScontrino.Riga] = []
        for r in righe {
            guard r.totale < 0 else { esito.append(r); continue }
            let norm = normalizza(r.testo)
            var ordine = Array(esito.indices.reversed())
            if let i = nominata(norm, in: esito, r.totale) ?? (isStorno(norm) ? esito.lastIndex { abs($0.totale + r.totale) < 0.005 } : nil) {
                // la riga annullata per intero non c'è più
                if abs(esito[i].totale + r.totale) < 0.005 { esito.remove(at: i); continue }
                ordine = [i]
            } else if let i = esito.lastIndex(where: { $0.totale >= -r.totale - 0.005 }) {
                ordine = [i]
            }
            var resto = -r.totale
            for i in ordine where resto > 0.005 {
                let tolto = max(0, min(esito[i].totale, resto))
                esito[i].totale = (esito[i].totale - tolto).centesimi
                resto -= tolto
            }
        }
        return esito
    }

    /// L'ultima riga che contiene tutte le parole di uno sconto o di uno storno, tolte quelle che dicono solo che è uno sconto.
    private static func nominata(_ norm: String, in righe: [BozzaScontrino.Riga], _ importo: Double) -> Int? {
        let nome = Set(norm.split(separator: " ").map(String.init).filter { $0.count >= 4 && !$0.contains(where: \.isNumber) && !paroleSconto.contains($0) })
        guard !nome.isEmpty else { return nil }
        return righe.lastIndex { $0.totale + importo > -0.005 && nome.isSubset(of: normalizza($0.testo).split(separator: " ").map(String.init)) }
    }
    private static let paroleSconto: Set<String> = storni.union(["SCONTO", "SCONTI", "RIBASSO", "COUPON", "RIDUZIONE", "PROMO", "OFFERTA", "BUONO", "SPESA", "CARRELLO", "TOTALE", "SOCI", "SOCIO", "COOP",
                                                                 "CARTA", "CARD", "CLUB", "CLIENTE", "FEDELTA"])

    /// Lo sconto sulla spesa intera si divide in proporzione agli importi; il centesimo che avanza va sulla riga più alta.
    static func ripartisci(_ sconto: Double, su righe: [BozzaScontrino.Riga]) -> [BozzaScontrino.Riga] {
        let somma = righe.reduce(0) { $0 + max(0, $1.totale) }
        guard sconto > 0.005, somma > 0, let alta = righe.indices.max(by: { righe[$0].totale < righe[$1].totale }) else { return righe }
        var esito = righe
        for i in esito.indices where esito[i].totale > 0 { esito[i].totale = (esito[i].totale * (1 - min(1, sconto / somma))).centesimi }
        esito[alta].totale = (esito[alta].totale + (somma - min(sconto, somma) - esito.reduce(0) { $0 + max(0, $1.totale) })).centesimi
        return esito
    }

    // MARK: Quantità

    private struct Quantita {
        var pezzi: Double
        var prezzo: Double
        var unita = "pz"
        /// Totale stampato sulla stessa riga.
        var totale: Double?
    }

    private static let reQuantita = re(#"^(?:PESO\s*(?:NETTO)?\s*)?(?:N\.?\s*)?(?:(KG|LT|L|PZ)\.?\s*)?(\d{1,4}(?:[.,]\d{1,3})?)\s*(?:(?:€|EURO?)\s*/\s*)?(PZ|KG|LT|L|N)?\.?\s*(?:[X×*]|(?=(?:€|EURO?)\s*/\s*(?:KG|LT|L)))\s*(?:(?:€|EURO?)\s*)?(?:/\s*(?:KG|LT|L|PZ)\s*)?(\d{1,4}(?:[.,]\d{1,3})?)\s*(?:€|EURO?)?\s*(?:/?\s*(KG|LT|L|PZ)\b)?(?:\s+(\d{1,4}[.,]\d{2}))?\s*(?:€|EURO?|[A-Z]{1,2})?\s*$"#)

    /// "2 x 1,29", "N.2 X 0,89  1,78", "0,735 kg x 2,49 €/kg  1,83", "KG 0,735 X 2,49", "1,29 x 2", "LT 25,31 X 1,789".
    private static func rigaQuantita(_ riga: String) -> Quantita? {
        guard let g = gruppi(reQuantita, riga), let a = g[2], let b = g[4], a.contains(where: { ",.".contains($0) }) || b.contains(where: { ",.".contains($0) }) else { return nil }
        let unite = [g[1], g[3], g[5]].compactMap { $0?.uppercased() }.joined() + (riga.uppercased().contains("/KG") ? "KG" : "")
        guard var q = quantita(a, b, unita: unite.contains("L") ? "l" : unite.contains("KG") ? "kg" : nil) else { return nil }
        q.totale = g[6].flatMap(leggiNumero)
        return q
    }

    /// Quale dei due numeri è la quantità: quella con l'unità di misura o con tre decimali (un peso), altrimenti l'intero.
    private static func quantita(_ a: String, _ b: String, unita: String?) -> Quantita? {
        guard let x = leggiNumero(a), let y = leggiNumero(b), x > 0, y > 0 else { return nil }
        func decimali(_ s: String) -> Int { s.split(whereSeparator: { ",.".contains($0) }).dropFirst().first?.count ?? 0 }
        // il prezzo del carburante ha tre decimali, quello al chilo due
        if unita == "l" { return Quantita(pezzi: x, prezzo: y, unita: "l") }
        if unita != "kg" {
            // certe casse scrivono "2,000 X 1,29"
            if x == x.rounded(), decimali(a) != 2 { return Quantita(pezzi: x, prezzo: y) }
            if y == y.rounded(), decimali(b) != 2 { return Quantita(pezzi: y, prezzo: x) }
        }
        return decimali(b) == 3 && decimali(a) != 3 ? Quantita(pezzi: y, prezzo: x, unita: "kg") : Quantita(pezzi: x, prezzo: y, unita: "kg")
    }

    private static let reNellaRiga = re(#"^(.*?\p{L}.*?)\s*\b(\d{1,4}(?:[.,]\d{1,3})?)\s*(KG|LT|L|PZ)?\s*[X×*]\s*(\d{1,4}(?:[.,]\d{1,3})?)$"#)
    private static let reColonne = re(#"^(.*\p{L}.*?)\s+(\d{1,3}(?:[.,]\d{1,3})?)\s+(\d{1,4}[.,]\d{2})$"#)
    private static let reTestaECoda = re(#"^(\d{1,2})\s+(.*\p{L}.*?)\s+(\d{1,4}[.,]\d{2})$"#)
    private static let reSoloPrezzo = re(#"^(.*\p{L}.*?)\s+(\d{1,4}[.,]\d{2})$"#)
    private static let reTesta = re(#"^(\d{1,2})\s+(.*\p{L}.*)$"#)

    /// Quantità e prezzo unitario stampati insieme al nome ("LATTE 2 X 1,29  2,58", "2 MARGHERITA 6,00  12,00"). Valgono solo se il
    /// conto torna col totale della riga: "ACQUA 6X1,5L  2,50" resta un nome.
    private static func scomponi(_ d: String, totale: Double, quantitaInTesta: Bool) -> (testo: String, quantita: Quantita)? {
        func torna(_ q: Quantita) -> Bool { abs(q.pezzi * q.prezzo - totale) < 0.02 }
        if let g = gruppi(reNellaRiga, d), let nome = g[1], let q = quantita(g[2]!, g[4]!, unita: g[3].map { $0.uppercased().hasPrefix("L") ? "l" : $0.uppercased() == "KG" ? "kg" : "pz" }), torna(q) { return (senzaIVA(nome), q) }
        if let g = gruppi(reColonne, d), let n = leggiNumero(g[2]!), let p = leggiNumero(g[3]!), n > 0, torna(Quantita(pezzi: n, prezzo: p)) { return (senzaIVA(g[1]!), Quantita(pezzi: n, prezzo: p)) }
        if let g = gruppi(reTestaECoda, d), let n = Double(g[1]!), let p = leggiNumero(g[3]!), n > 0, torna(Quantita(pezzi: n, prezzo: p)) { return (senzaIVA(g[2]!), Quantita(pezzi: n, prezzo: p)) }
        if let g = gruppi(reSoloPrezzo, d), let p = leggiNumero(g[2]!), abs(p - totale) < 0.005 { return (senzaIVA(g[1]!), Quantita(pezzi: 1, prezzo: p)) }
        if quantitaInTesta, let g = gruppi(reTesta, d), let n = Double(g[1]!), n >= 1 { return (g[2]!, Quantita(pezzi: n, prezzo: (totale / n).centesimi)) }
        return nil
    }

    private static let rePeso = re(#"\s*\b(?:KG\.?\s*(\d{1,2}[.,]\d{3})|(\d{1,2}[.,]\d{3})\s*KG)\b"#)

    private static func voce(_ descrizione: String, _ q: Quantita, totale: Double) -> BozzaScontrino.Riga {
        // peso variabile dentro la descrizione ("PARMIGIANO 0,312KG"): è la quantità, non il nome. Se no ogni acquisto sarebbe un prodotto nuovo
        if q.unita == "pz", q.pezzi == 1, totale > 0, let g = gruppi(rePeso, descrizione, anche: true), let peso = (g[1] ?? g[2]).flatMap(leggiNumero), peso > 0 {
            return voce(sostituisci(rePeso, descrizione), Quantita(pezzi: peso, prezzo: (totale / peso).centesimi, unita: "kg"), totale: totale)
        }
        var r = BozzaScontrino.Riga(testo: descrizione, quantita: q.pezzi, prezzoUnitario: q.prezzo, totale: totale)
        r.nomeProdotto = nomeLeggibile(descrizione)
        if q.unita != "pz" {
            r.unita = q.unita
            r.formato = 1
        } else if let f = CalcoloInflazione.formatoDaTesto(descrizione), f.quantita <= 50 {   // "312KG" letto male non è una confezione
            r.unita = f.unita
            r.formato = f.quantita
        }
        return r
    }

    /// Una riga letta da Apple Intelligence, trattata come le altre. La quantità vale solo se il conto torna.
    static func riga(testo: String, quantita: Double, prezzo: Double, totale: Double) -> BozzaScontrino.Riga {
        let torna = quantita > 0 && abs(quantita * prezzo - totale) < 0.02
        return voce(testo.replacing(#/\s*(?:€|EURO?)\s*$/#, with: "").trimmingCharacters(in: .whitespaces), Quantita(pezzi: torna ? quantita : 1, prezzo: torna ? prezzo : totale, unita: torna && quantita != quantita.rounded() ? "kg" : "pz"), totale: totale)
    }

    /// "CAFFE' MACINATO 250G" → "Caffè macinato 250 g": le casse non hanno le accentate.
    private static func nomeLeggibile(_ s: String) -> String {
        let accentate: [Substring: String] = ["a": "à", "e": "è", "i": "ì", "o": "ò", "u": "ù"]
        let minuscolo = s.lowercased(with: localeIT).split(separator: " ").joined(separator: " ")
            .replacing(#/(\w+)([aeiou])['’](?=\s|$)/#) { $0.output.0 == "po'" ? "po'" : $0.output.1 + accentate[$0.output.2]! }
            .replacing(#/(\d)(kg|gr?|lt?|ml|cl)\b/#) { $0.output.1 + " " + $0.output.2 }
        return minuscolo.prefix(1).uppercased(with: localeIT) + minuscolo.dropFirst()
    }

    // MARK: Prezzi

    /// Un importo coi centesimi. Le migliaia hanno il punto, la virgola o l'apostrofo ("1'234.50" in Svizzera); attaccato ad altre cifre è un
    /// numero letto a metà e non vale: 1'249.00 non è 249.
    private static let cifre = #"(?<!\d)(?<!\d[.,'’‘`´])(\d{1,3}(?:[.,'’‘`´]\d{3})+[.,]\d{2}|\d{1,4}[.,]\d{2})"#
    private static let rePrezzo = re(#"^(.*?)\s*(?:€\s*)?(-?)\s?\#(cifre)(-?)\s*(?:€|EUR|CHF)?\s*(?:\*|[A-Z]{1,2}|\d{1,2}(?:[.,]\d{1,2})?\s?%)?\s*$"#, maiuscole: true)
    private static let reIVA = re(#"\s*(\d{1,2}(?:[.,]\d{1,2})?\s?%|€|\*)\s*$"#)

    /// Prezzo in fondo alla riga, con eventuale € e lettera/aliquota IVA ("PANE 4% 2,10", "LATTE 1,29 B", "SCONTO -0,50", "0,50-").
    private static func prezzoFinale(_ riga: String) -> (descrizione: String, valore: Double)? {
        // sopra i centomila euro è una cifra letta male, non un prezzo
        guard let g = gruppi(rePrezzo, riga), let centesimi = Double(g[3]!.filter(\.isNumber)), centesimi < 10_000_000 else { return nil }
        return (senzaIVA(g[1]!), g[2]! + g[4]! == "" ? centesimi / 100 : -centesimi / 100)
    }

    /// Toglie l'aliquota IVA e i simboli rimasti tra la descrizione e il prezzo.
    private static func senzaIVA(_ s: String) -> String { sostituisci(reIVA, s) }

    /// Riga che contiene solo un importo.
    private static func numeroSolo(_ riga: String) -> Double? {
        guard let p = prezzoFinale(riga), lettere(p.descrizione) == 0, p.descrizione.allSatisfy({ !$0.isNumber }) else { return nil }
        return p.valore
    }

    /// Tutti gli importi scritti nel testo, in centesimi: un numero di Apple Intelligence vale solo se è tra questi.
    static func importiScritti(in testo: String) -> Set<Int> {
        let t = pulisciOCR(testo)
        return Set(reImporto.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap { Range($0.range, in: t).flatMap { Int(t[$0].filter(\.isNumber)) } })
    }
    private static let reImporto = re(cifre + #"(?!\d)"#)

    /// Il testo di un file è uno scontrino, e non un estratto conto o una fattura.
    static func èScontrino(_ righe: [String]) -> Bool {
        let norme = righe.map(normalizza)
        func c(_ parole: [String]) -> Bool { norme.contains { contiene($0, parole) } }
        // anche un estratto conto o una fattura possono avere un "TOTALE COMPLESSIVO"
        if c(["ESTRATTO CONTO", "LISTA MOVIMENTI", "SALDO INIZIALE", "SALDO FINALE", "SALDO CONTABILE"]) { return false }
        return c([documento]) || (!c(["IBAN", "FATTURA"]) && (c(["TOTALE COMPLESSIVO"]) || (c(["SCONTRINO"]) && norme.contains(where: isTotale))))
    }

    // MARK: Totale e pagamento

    private static let documento = "DOCUMENTO COMMERCIALE"

    /// Quella scritta accanto al totale o a un importo uguale: nei negozi di confine c'è anche il controvalore. Di solito non è scritta, e
    /// sono euro. nil = non si capisce: franchi ed euro insieme, o un totale straniero ("TOTAL $23.45").
    private static func valuta(_ righe: [String], _ norme: [String], totale: Double?, scrittoIn i: Int) -> String? {
        func una(_ r: Int) -> String? {
            // "TOTAL FR. 23.45" sì, "LATTE FR 1,29" no
            let franchi = contiene(norme[r], ["CHF"]) || norme[r].contains(#/^(TOTALE? )?S?FR( \d+)*$/#), euro = righe[r].contains("€") || contiene(norme[r], ["EUR", "EURO"])
            return franchi == euro ? nil : franchi ? "CHF" : "EUR"
        }
        if norme.indices.contains(i), let v = una(i) { return v }
        if let totale, let v = righe.indices.lazy.compactMap({ r in prezzoFinale(righe[r])?.valore == totale ? una(r) : nil }).first { return v }
        // il numero d'identificazione delle imprese svizzere
        if norme.contains(where: { $0.contains(#/(^| )CHE \d{3} \d{3} \d{3}( |$)/#) }) { return "CHF" }
        let scritte = Set(righe.indices.compactMap(una))
        guard scritte.isEmpty else { return scritte.count == 1 ? scritte.first : nil }
        let straniero = (norme.indices.contains(i) && norme[i].contains(#/^TOTAL( |$)/#)) || righe.contains { $0.contains(#/[$£]/#) }
        return straniero ? nil : "EUR"
    }

    /// Importo sulla riga, o da solo su quella dopo. Sono righe senza quantità: "1 290,00" ha perso il punto delle migliaia.
    private static func importo(_ righe: [String], _ i: Int) -> Double? {
        prezzoFinale(righe[i].replacing(#/(\d) (\d{3}[.,]\d{2})(?!\d)/#) { $0.output.1 + "." + $0.output.2 })?.valore ?? (i + 1 < righe.count ? numeroSolo(righe[i + 1]) : nil)
    }

    /// Riga del totale da pagare. L'etichetta di legge è "TOTALE COMPLESSIVO"; se manca vale il primo "TOTALE", a meno che dopo ci
    /// siano uno sconto o un buono e un altro totale.
    private static func rigaDelTotale(_ righe: [String], _ norme: [String]) -> Int? {
        let totali = righe.indices.filter { isTotale(norme[$0]) && importo(righe, $0) != nil }
        if let i = totali.first(where: { norme[$0].contains("TOTALE COMPL") }) { return i }
        guard var scelto = totali.first else { return nil }
        for j in totali.dropFirst() where righe[(scelto + 1)..<j].contains(where: { isSconto(normalizza($0)) || (prezzoFinale($0)?.valore ?? 0) < 0 }) { scelto = j }
        return scelto
    }

    /// "TOTALE EURO IVA INCLUSA 3,00", "TOTALE 5 ARTICOLI 3,80" e, in Svizzera, "TOTAL CHF 3.80" sono il totale; "SUB TOTALE", "TOTALE SCONTI",
    /// "DI CUI IVA" e lo yogurt "TOTAL 0% 170G" no.
    private static func isTotale(_ norm: String) -> Bool {
        if norm.contains(#/^TOTAL( CHF| SFR| FR| EUR| EURO| EFT)*( \d+)*$/#) { return true }
        var t = " \(norm) "
        guard t.contains(" TOTALE ") || t.contains(" TOT ") || t.contains(" IMPORTO PAGATO ") else { return false }
        for frase in [" IVA INCLUSA ", " IVA COMPRESA ", " IVA INCL "] { t = t.replacingOccurrences(of: frase, with: " ") }
        return !contiene(t, ["SUBTOTALE", "SUBTOT", "SUB TOTALE", "SUB TOT", "PARZIALE", "IVA", "SCONTI", "SCONTO", "PUNTI", "RISPARMIO", "RISPARMIATO", "IMPONIBILE", "IMPOSTA"])
    }

    private static let paroleCarta = ["ELETTRONICO", "CARTA", "BANCOMAT", "POS", "CREDITO", "DEBITO", "CONTACTLESS", "SATISPAY", "VISA", "MASTERCARD", "MAESTRO", "AMEX", "APPLE PAY", "GOOGLE PAY", "EC KARTE", "TWINT"]
    /// Soldi che non escono da un conto: buoni pasto, buoni regalo, la parte che paga il Servizio sanitario.
    private static let paroleAltro = ["TICKET", "BUONO PASTO", "BUONI PASTO", "BUONI", "BUONO", "EDENRED", "PELLEGRINI", "PLUXEE", "SODEXO", "NON RISCOSSO", "NON RISC", "SSN", "GIFT", "GIFT CARD", "CARTA REGALO", "ACCONTO", "CAPARRA"]
    /// Tra questi, quelli che anche senza un importo leggibile dicono che una parte è stata pagata così.
    private static let paroleBuoni = ["BUONO PASTO", "BUONI PASTO", "TICKET RESTAURANT", "EDENRED", "PELLEGRINI", "PLUXEE", "SODEXO", "NON RISCOSSO", "NON RISC", "GIFT CARD", "CARTA REGALO"]

    private enum Modo { case carta, contanti, altro }

    /// Come è stato pagato, dalle righe dopo il totale (prima, "CARTA IGIENICA" non è una carta). Gli importi letti valgono se insieme fanno
    /// il totale: se no una cifra è letta male o manca un buono, e aspettando un addebito sbagliato la spesa conterebbe due volte.
    private static func leggiPagamento(_ righe: [String], in b: inout BozzaScontrino) {
        let totale = b.totale ?? b.sommaRighe
        guard totale > 0 else { return }
        var importi: [Modo: [Double]] = [:], resto = 0.0, altri: [Double] = [], giàLetta = -1
        /// Modi scritti senza un importo leggibile; punti che possono averne pagata una parte; importi a 0,00.
        var nominati: Set<Modo> = [], punti = false, zeri = false
        for (i, r) in righe.enumerated() where i != giàLetta {
            let n = normalizza(r), letto = importo(righe, i), v = letto.map(abs)
            if v != nil, prezzoFinale(r) == nil { giàLetta = i + 1 }
            // "BUONO SCONTO DA 5,00 VALIDO SULLA PROSSIMA SPESA" non paga questa
            if contiene(n, ["IVA", "PROSSIMA", "PROSSIMO", "VINTO", "VALIDO", "VALIDA", "MINIMA"]) { continue }
            // "CARTA INSIEME 04123456789" è la tessera: di quella che paga si stampano solo le ultime cifre
            let tessera = contiene(n, ["PUNTI", "SOCIO", "SOCI", "FEDELTA", "SALDO"]) || n.contains(#/CARTA.* \d{8,}/#)
            // in Svizzera "BAR CHF 50.00" sono i contanti e "RÜCKGELD" il resto
            let contanti = contiene(n, ["CONTANTE", "CONTANTI", "BARGELD"]) || (b.valuta == "CHF" && n.contains(#/^BAR( CHF)?( \d+)+$/#))
            let modo: Modo? = contiene(n, paroleAltro) ? .altro : tessera ? nil : contiene(n, paroleCarta) ? .carta : contanti ? .contanti : nil
            if contiene(n, ["RESTO", "RUCKGELD", "RUECKGELD"]) { resto = max(resto, v ?? 0) }   // lo danno solo a chi paga in contanti
            else if let modo {
                if let v, v > 0 { importi[modo, default: []].append(v) } else if v != nil { zeri = true }
                else if modo != .altro || contiene(n, paroleBuoni) { nominati.insert(modo) }
            } else if let letto, letto > 0, !isSconto(n) {
                altri.append(letto)
                if tessera, letto < totale { punti = true }
            }
        }
        func pagato(contanti: Double, altro: Double) {
            b.contanti = contanti.centesimi
            b.altro = altro.centesimi
            b.carta = (totale - b.contanti - b.altro).centesimi
        }
        let contante = importi[.contanti]?.max() ?? 0, conContanti = contante > 0 || resto > 0
        guard !importi.isEmpty || conContanti else {
            // solo le parole ("CARTA DI CREDITO"). "PAGAMENTO CONTANTE 0,00" da solo non dice che era con la carta: può essere un 10,00 letto male
            if nominati == [.carta], !punti { pagato(contanti: 0, altro: 0) } else if nominati == [.contanti], !punti { pagato(contanti: totale, altro: 0) }
            else if punti || zeri || !nominati.isEmpty { b.pagamentoIncerto = b.totale != nil }
            return
        }
        // "PAGAMENTO ELETTRONICO 9,00" e sotto "BANCOMAT 9,00" sono lo stesso pagamento, "BANCOMAT 20,00" e "VISA 15,00" due carte. Un buono
        // che avanza è una promozione
        func possibili(_ m: Modo) -> [Double] { importi[m].map { [$0.max()!, $0.reduce(0, +)] } ?? [] }
        let carte = importi[.carta] == nil ? [0] : possibili(.carta), buoni = possibili(.altro) + [0]
        let scarto = 0.055   // l'arrotondamento dei contanti, "SCONTO A PAGARE 0,02"
        for (carta, altro) in carte.flatMap({ c in buoni.map { (c, $0) } }) {
            let manca = totale - carta - altro, soloContanti = carta == 0 && importi[.altro] == nil && !nominati.contains(.altro)
            if !conContanti {
                if abs(manca) < scarto { b.totaleConfermato = true; return pagato(contanti: 0, altro: carta == 0 ? totale : altro) }
            } else if manca > scarto, contante == 0 || (resto == 0 && contante > manca + scarto) ? soloContanti : abs(contante - resto - manca) < scarto {
                b.totaleConfermato = contante > 0
                return pagato(contanti: manca, altro: altro)   // il contante consegnato comprende il resto
            }
        }
        // "PUNTI 5,00": che cosa sia non si sa, ma con quello il conto torna
        if !conContanti, let carta = carte.first(where: { c in c > 0 && altri.contains { abs(totale - c - $0) < 0.005 } }) { return pagato(contanti: 0, altro: totale - carta) }
        // si propone ciò che si legge; ciò che manca è dei buoni nominati senza importo, se no della carta, se no dei contanti
        b.pagamentoIncerto = b.totale != nil
        let netto = max(0, contante - resto), soloContanti = conContanti && importi[.carta] == nil && !nominati.contains(.carta)
        let altro = importi[.altro] == nil && nominati.contains(.altro) ? max(0, totale - carte[0] - netto) : buoni.first { $0 < totale }!
        pagato(contanti: soloContanti ? totale - altro : min(netto, totale - altro), altro: altro)
    }

    // MARK: Data

    /// Data e ora dello scontrino. Prima quelle con l'ora accanto: la data di emissione della tessera e la fine di una promozione non
    /// l'hanno. Poi la più recente non futura.
    private static func data(in righe: [String]) -> Date? {
        dataConOra(in: righe) ?? righe.compactMap(leggiData).filter { $0 <= Date().addingTimeInterval(86_400) }.max()
    }

    private static func dataConOra(in righe: [String]) -> Date? {
        righe.compactMap(leggiDataOra).filter { $0.conOra && $0.data <= Date().addingTimeInterval(86_400) }.map(\.data).max()
    }

    /// dd/mm/yyyy, dd-mm-yy, dd.mm.yyyy, yyyy-mm-dd. Prima data valida della riga.
    static func leggiData(_ s: String) -> Date? { leggiDataOra(s)?.data }

    private static let reISO = re(#"(?<![0-9])(20[0-9]{2})-([0-9]{2})-([0-9]{2})(?![0-9])"#)
    // spazi attorno ai separatori, e l'ora attaccata all'anno ("14-11-202618:32")
    private static let reData = re(#"(?<![0-9])([0-9]{1,2})\s?[/.\-]\s?([0-9]{1,2})\s?[/.\-]\s?(20[0-9]{2}(?=[0-9]{2}[:.][0-9]{2})|[0-9]{4}(?![0-9])|[0-9]{2}(?![0-9]))"#)
    private static let reOra = re(#"(?<!\d)([01]?\d|2[0-3])[:.]([0-5]\d)(?![\d,])"#)

    private static func leggiDataOra(_ s: String) -> (data: Date, conOra: Bool)? {
        for (espressione, ordine) in [(reISO, [3, 2, 1]), (reData, [1, 2, 3])] {
            for m in espressione.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                let g = ordine.compactMap { Range(m.range(at: $0), in: s).flatMap { Int(s[$0]) } }
                guard g.count == 3 else { continue }
                let anno = g[2] < 100 ? 2000 + g[2] : g[2]
                guard (1...31).contains(g[0]), (1...12).contains(g[1]), (2000...2100).contains(anno), let intera = Range(m.range, in: s) else { continue }
                // l'ora si cerca fuori dalla data: in "14.11.2026 18:32" sono le 18:32, non le 14:11
                let ora = [String(s[intera.upperBound...]), String(s[..<intera.lowerBound])].lazy.compactMap { gruppi(reOra, $0, anche: true) }.first
                let c = DateComponents(year: anno, month: g[1], day: g[0], hour: ora.flatMap { Int($0[1]!) } ?? 12, minute: ora.flatMap { Int($0[2]!) } ?? 0)
                if let d = calendario.date(from: c), calendario.component(.day, from: d) == g[0] { return (d, ora != nil) }
            }
        }
        return nil
    }

    // MARK: Riconoscimento delle righe

    private static let storni: Set<String> = ["STORNO", "ANNULLO", "ANNULLATO", "ANNULLAMENTO", "RESO", "CORREZIONE"]
    private static func isStorno(_ norm: String) -> Bool { norm.split(separator: " ").first.map { storni.contains(String($0)) } ?? false }

    /// SC, PROMO, OFFERTA e BUONO valgono solo come prima parola: "PANE BUONO" e "CAFFE SC" sono prodotti.
    private static func isSconto(_ norm: String) -> Bool {
        let prima = norm.split(separator: " ").first.map(String.init) ?? ""
        return contiene(norm, ["SCONTO", "SCONTI", "RIBASSO", "COUPON", "RIDUZIONE"]) || ["SC", "PROMO", "OFFERTA", "BUONO"].contains(prima)
    }

    /// Righe che non sono prodotti.
    private static func daIgnorare(_ norm: String) -> Bool {
        let parole = norm.split(separator: " ").map(String.init)
        // parole che stanno anche nei nomi dei prodotti ("CASSA ACQUA 6X1,5", "VINO ROSSO DOC", "PEZZI DI POLLO"):
        // la riga si scarta solo se, tolte quelle e i numeri, non resta altro ("CASSA 3 12.33")
        let ambigue = ["CASSA", "PEZZI", "SALDO", "CREDITO", "NUMERO", "DOC", "CF", "RESO", "TAVOLO", "PAGAMENTO"]
        if parole.contains(where: ambigue.contains), parole.allSatisfy({ ambigue.contains($0) || $0.contains(where: \.isNumber) }) { return true }
        // righe di servizio riconoscibili dalla prima parola ("ORE 18.45", "HAI RISPARMIATO 0,50", "TOTALE SCONTI 0,50")
        if let prima = parole.first, ["ORA", "ORE", "DATA", "RISPARMIO", "RISPARMIATO", "HAI", "TOTALE", "OPERAT"].contains(prima) { return true }
        return contiene(norm, ["SUBTOTALE", "SUBTOT", "SUB TOTALE", "SUB TOT", "IVA", "IMPONIBILE", "IMPOSTA", "ALIQUOTA", "RESTO", "CONTANTE", "CONTANTI",
                               "PAGATO", "ELETTRONICO", "BANCOMAT", "POS", "CARTA DI CREDITO", "CARTA CREDITO", "DEBITO",
                               "DOCUMENTO", "SCONTRINO", "CASSIERE", "OPERATORE", "TRANSAZIONE", "AUTORIZZAZIONE",
                               "MATRICOLA", "RT", "TESSERA", "PUNTI", "ARTICOLI", "TOT",
                               "TELEFONO", "TEL", "GRAZIE", "ARRIVEDERCI", "PREZZO", "DESCRIZIONE", "DI VENDITA O PRESTAZIONE", "CAPITALE SOCIALE", "CAP SOC"])
    }

    /// Riga che dice solo il reparto ("REPARTO 1", "GENERI VARI", "FARMACO"): non è un prodotto, il suo prezzo non si segue nel tempo.
    static func generica(_ testo: String) -> Bool {
        normalizza(testo).split(separator: " ").allSatisfy { $0.contains(where: \.isNumber) || $0.count == 1 || paroleGeneriche.contains(String($0)) }
    }
    private static let paroleGeneriche: Set<String> = Set("""
        REPARTO REP REPARTI GENERI GENERE VARI VARIE VARIO ARTICOLO ARTICOLI ART MERCE MERCI PRODOTTO PRODOTTI VENDITA VENDITE BENI SERVIZIO SERVIZI
        DI DEL DELLA AL E IVA ALIMENTARI ALIMENTARE ALIMENTI NON GASTRONOMIA ORTOFRUTTA FRUTTA VERDURA MACELLERIA SALUMERIA PANETTERIA PANIFICIO
        PESCHERIA BAR BEVANDE CONSUMAZIONE CONSUMAZIONI RISTORANTE RISTORAZIONE PASTO PASTI PRANZO CENA CUCINA BAZAR CASALINGHI FERRAMENTA CARTOLERIA
        PROFUMERIA ABBIGLIAMENTO CALZATURE LIBRI GIORNALI TABACCHI FIORI PIANTE FARMACO FARMACI MEDICINALE MEDICINALI PARAFARMACO PARAFARMACI TICKET SSN
        DISPOSITIVO DISPOSITIVI MEDICO MEDICI CE AIC MINSAN COD CODICE SCONTO TOTALE VENDUTO IMPORTO CASSA GENERICO GENERICI
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    // MARK: Diciture fiscali (730)

    /// Che cos'è una riga di farmacia, come `RigaScontrino.tipoFiscale`. Valgono anche i codici del Sistema Tessera Sanitaria (FC, TK, AD, PI),
    /// ma solo in testa o in coda alla riga: in mezzo "AD" è una parola qualunque.
    static func tipoFiscale(_ norm: String) -> String? {
        let parole = norm.split(separator: " ").map(String.init)
        let bordi = [parole.first, parole.last].compactMap { $0 }
        if contiene(norm, ["VETERINARIO", "VETERINARI"]) || bordi.contains("FV") { return nil }   // è di un altro rigo del 730
        if contiene(norm, ["PARAFARMACO", "PARAFARMACI", "PARAF", "PARAFARM", "INTEGRATORE", "INTEGRATORI", "INTEGR", "COSMETICO", "COSMETICI", "COSM"]) || norm.contains(#/(MINSAN|PARAF)[A-Z ]*9\d{8}( |$)/#) { return "parafarmaco" }
        if contiene(norm, ["DISPOSITIVO", "DISPOSITIVI", "DISP MEDICO", "DISP MED", "DM CE", "DISPMED"]) || bordi.contains("AD") || bordi.contains("PI") { return "dispositivo" }
        if contiene(norm, ["TICKET", "QUOTA RICETTA", "QUOTA FISSA"]) || bordi.contains("TK") { return "ticket" }
        if contiene(norm, ["FARMACO", "FARMACI", "MEDICINALE", "MEDICINALI", "F CO", "OTC", "SOP", "AIC", "A I C", "OMEOPATICO"]) || bordi.contains("FC") || bordi.contains("MED") || norm.contains(#/MINSAN[A-Z ]*0\d{8}( |$)/#) { return "farmaco" }
        return nil
    }

    /// La riga contiene solo la dicitura e i codici ("FARMACO AIC 012745093"), non il nome del prodotto.
    private static func soloDicitura(_ norm: String) -> Bool {
        let sigle: Set<String> = ["FC", "TK", "AD", "PI", "OTC", "SOP", "MED", "CO", "DISP", "PARAF", "PARAFARM", "CLASSE", "FASCIA", "DA", "BANCO", "QTA", "QUOTA", "RICETTA", "FISSA", "INTEGRATORE", "COSMETICO", "OMEOPATICO"]
        return norm.split(separator: " ").allSatisfy { $0.contains(where: \.isNumber) || $0.count == 1 || paroleGeneriche.contains(String($0)) || sigle.contains(String($0)) }
    }

    private static let reCF = re(#"(?<![A-Z0-9])[A-Z]{6}[0-9LMNPQRSTUV]{2}[ABCDEHLMPRST][0-9LMNPQRSTUV]{2}[A-Z][0-9LMNPQRSTUV]{3}[A-Z](?![A-Z0-9])"#)
    /// Letto male in qualche carattere: basta la forma, se accanto c'è scritto che è un codice fiscale.
    private static let reCFincerto = re(#"(?<![A-Z0-9])(?=[A-Z0-9]*[A-Z][A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9][A-Z0-9]*[0-9])[A-Z0-9]{16}(?![A-Z0-9])"#)

    /// Codice fiscale di una persona (16 caratteri): quello di 11 cifre è di un'azienda.
    private static func codiceFiscale(in righe: [String]) -> Bool {
        righe.indices.contains { i in
            let r = righe[i].uppercased()
            if gruppi(reCF, r, anche: true) != nil { return true }
            let vicine = [i > 0 ? righe[i - 1] : "", righe[i]].map(normalizza)
            return vicine.contains { contiene($0, ["CODICE FISCALE", "COD FISCALE", "COD FISC", "CF", "C F"]) } && gruppi(reCFincerto, r, anche: true) != nil
        }
    }

    // MARK: Intestazione

    /// "VIA ROMA" è sempre un indirizzo; "PIAZZA ITALIA" senza numero può essere un'insegna.
    private static func isVia(_ norm: String) -> Bool {
        guard let prima = norm.split(separator: " ").first.map(String.init) else { return false }
        return ["VIA", "VIALE", "VLE"].contains(prima) || (vie.contains(prima) && norm.contains(where: \.isNumber))
    }
    private static let vie: Set<String> = ["VIA", "V", "VIALE", "VLE", "PIAZZA", "PZA", "P", "PZZA", "CORSO", "CSO", "LARGO", "STRADA", "LOC", "LOCALITA", "VICOLO", "PIAZZALE", "PLE", "SS", "SP"]
    private static let reForma = re(#"[\s,]+(S\.?\s?P\.?\s?A\.?|S\.?\s?R\.?\s?L\.?\s?S?\.?|S\.?\s?N\.?\s?C\.?|S\.?\s?A\.?\s?S\.?|SOC\.?\s*COOP.*|SOCIETA'?\s.*|&\s*C\.?|S\.?R\.?L\.?\s+UNIPERSONALE)\s*$"#)

    /// Possibili nomi del negozio, dal più probabile: mai una via, un telefono, una partita IVA, un CAP o una città.
    private static func nomi(in righe: [String]) -> [String] {
        let scarta = ["DOCUMENTO", "COMMERCIALE", "BENVENUTO", "BENVENUTI", "WELCOME", "SCONTRINO", "FISCALE", "COPIA", "CORTESIA", "VENDITA", "PRESTAZIONE", "PRECONTO", "GESTIONALE",
                      "IVA", "PIVA", "TEL", "TELEFONO", "CELL", "FAX", "WWW", "HTTP", "HTTPS", "EMAIL", "REA", "CF", "CAP", "SEDE", "LEGALE", "NUMERO", "ORARIO", "APERTO",
                      "DESCRIZIONE", "QTA", "PREZZO", "TAVOLO", "OPERATORE", "CASSA", "GRAZIE"]
        return righe.compactMap { r -> String? in
            let n = normalizza(r)
            guard lettere(r) >= 3, !contiene(n, scarta), !r.contains("@"), prezzoFinale(r) == nil, leggiData(r) == nil,
                  !isVia(n), !r.contains(#/^\d{5}\s/#), !codiceFiscale(in: [r]),
                  Rumore.ripulisci("negozio " + r) != ["negozio"] else { return nil }   // "MILANO (MI)": solo il luogo
            // senza forma societaria: è il nome con cui l'archivio raggruppa
            let nome = sostituisci(reForma, r).trimmingCharacters(in: CharacterSet(charactersIn: " *-.,=_#"))
            // MAIUSCOLO → Iniziali maiuscole
            guard nome == nome.uppercased() else { return nome }
            return nome.capitalized(with: localeIT).replacing(#/ (Di|Da|Del|Della|Dei|Delle|E|Al|Alla|Il|La|In)(?= )/#) { " " + $0.output.1.lowercased() }
        }.prefix(4).map { $0 }
    }

    private static func indirizzo(in righe: [String]) -> String {
        guard let i = righe.prefix(10).firstIndex(where: { r in
            let n = normalizza(r)
            return !contiene(n, ["IVA", "P I"]) && isVia(n)
        }) else { return "" }
        var esito = righe[i]
        // "20124 MILANO (MI)"
        if i + 1 < righe.count, righe[i + 1].contains(#/^\d{5}\s+\D/#) { esito += ", " + righe[i + 1] }
        return esito.capitalized(with: localeIT)
    }

    private static func partitaIva(in righe: [String]) -> String {
        let trovate = righe.compactMap { r -> String? in
            guard contiene(normalizza(r), ["IVA", "PI", "PIVA", "P", "CF"]) || r.uppercased().contains("IT"),
                  let m = r.range(of: #"(?<!\d)\d{11}(?!\d)"#, options: .regularExpression) else { return nil }
            return String(r[m])
        }
        return trovate.first(where: partitaIvaValida) ?? trovate.first ?? ""
    }

    /// Cifra di controllo della partita IVA: distingue quella giusta da un altro numero di 11 cifre o da una letta male.
    static func partitaIvaValida(_ s: String) -> Bool {
        let c = s.compactMap(\.wholeNumberValue)
        guard c.count == 11, c.contains(where: { $0 != 0 }) else { return false }
        let somma = c.enumerated().reduce(0) { $0 + ($1.offset % 2 == 0 ? $1.element : ($1.element * 2 > 9 ? $1.element * 2 - 9 : $1.element * 2)) }
        return somma % 10 == 0
    }

    // MARK: Utilità

    private static func re(_ modello: String, maiuscole: Bool = false) -> NSRegularExpression { try! NSRegularExpression(pattern: modello, options: maiuscole ? [] : .caseInsensitive) }

    /// I gruppi della prima corrispondenza (0 = tutta). `anche`: può stare in qualunque punto del testo; le altre espressioni sono ancorate.
    private static func gruppi(_ re: NSRegularExpression, _ s: String, anche: Bool = false) -> [String?]? {
        guard let m = re.firstMatch(in: s, options: anche ? [] : .anchored, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }

    private static func sostituisci(_ re: NSRegularExpression, _ s: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "").trimmingCharacters(in: .whitespaces)
    }

    /// MAIUSCOLO, senza accenti né punteggiatura, spazi singoli. "T0TALE" → "TOTALE": lo zero dentro una parola è una O letta male.
    private static func normalizza(_ s: String) -> String {
        Classificatore.normalizza(s).uppercased().split(separator: " ")
            .map { $0.contains("0") && $0.filter(\.isLetter).count >= 4 ? $0.replacingOccurrences(of: "0", with: "O") : String($0) }.joined(separator: " ")
    }

    /// true se il testo normalizzato contiene una delle parole/frasi intere.
    private static func contiene(_ norm: String, _ parole: [String]) -> Bool { Classificatore.contiene(norm, parole) }

    private static func lettere(_ s: String) -> Int { s.filter(\.isLetter).count }
}

#if DEBUG
// MARK: - Autoverifica

extension ParserScontrino {

    /// Scontrini di esempio, tutti inventati. Si ferma con un messaggio se una regola si rompe.
    static func autoverifica() {
        func vicino(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.005 } ?? false }
        let testa = "MARKET UNO\nVIA ROMA 1\n20100 MILANO (MI)\nP.IVA 01234567897\nDOCUMENTO COMMERCIALE\ndi vendita o prestazione\n"
        let coda = "\n14-11-2026 18:32"
        /// Righe attese: testo, quantità, prezzo unitario, totale, unità.
        func atteso(_ nome: String, _ testo: String, totale: Double?, _ righe: [(String, Double, Double, Double, String)], altro: (BozzaScontrino) -> Bool = { _ in true }) {
            let b = analizza(testo)
            let ok = (totale.map { vicino(b.totale, $0) } ?? (b.totale == nil)) && b.righe.count == righe.count
                && zip(b.righe, righe).allSatisfy { r, a in r.testo == a.0 && abs(r.quantita - a.1) < 0.001 && abs(r.prezzoUnitario - a.2) < 0.011 && vicino(r.totale, a.3) && r.unita == a.4 } && altro(b)
            assert(ok, "\(nome): \(b)")
        }

        // documento commerciale con IVA in colonna, quantità prima della riga, sconto, pagamento elettronico
        let a = analizza("""
        ESSELUNGA S.P.A.
        VIA VITTOR PISANI 20
        20124 MILANO (MI)
        P.IVA 01255720169
        DOCUMENTO COMMERCIALE
        di vendita o prestazione
        DESCRIZIONE  IVA  Prezzo(€)
        LATTE INTERO GRANAROLO 1L  4%  1,29
        2 x 0,89
        BANANE CHIQUITA  10%  1,78
        PANE COMUNE  4%  2,10
        SCONTO FIDATY  -0,50
        TOTALE COMPLESSIVO  4,67
        DI CUI IVA  0,25
        PAGAMENTO ELETTRONICO  4,67
        IMPORTO PAGATO  4,67
        14-11-2026 18:32
        DOCUMENTO N. 0123-0456
        """)
        assert(a.negozio == "Esselunga" && a.partitaIva == "01255720169" && a.indirizzo.hasPrefix("Via Vittor Pisani"), "intestazione: \(a)")
        assert(vicino(a.totale, 4.67) && a.righe.count == 3 && a.righe[0].unita == "l" && a.righe[0].formato == 1, "\(a)")
        assert(a.righe[1].quantita == 2 && vicino(a.righe[1].prezzoUnitario, 0.89) && vicino(a.righe[2].totale, 1.6), "quantità e sconto: \(a.righe)")
        assert(a.carta == 4.67 && a.contanti == 0 && a.altro == 0 && !a.reso && !a.conCodiceFiscale && a.valuta == "EUR")
        let c = calendario.dateComponents([.year, .month, .day, .hour, .minute], from: a.data!)
        assert(c.year == 2026 && c.month == 11 && c.day == 14 && c.hour == 18 && c.minute == 32, "data: \(c)")

        // lettera IVA in coda, quantità dopo la riga, peso al kg, TOTALE EURO, contanti col resto, anno a 2 cifre
        let b = analizza("""
        *** BENVENUTI ***
        COOP LOMBARDIA SOC. COOP.
        V.LE FAMAGOSTA 75 MILANO
        P.I. 00865220156
        LATTE PS 1L  1,15 B
        YOGURT BIANCO X4  2,49 A
           2 X 1,25
        ACQUA NAT 6X1,5L  2,50 B
        0,735 kg x 2,49 €/kg
        MELE GOLDEN  1,83 A
        SUBTOTALE  7,97
        TOTALE EURO  7,97
        CONTANTI  10,00
        RESTO  2,03
        13/11/26 12:33 CASSA 3
        """)
        assert(b.negozio == "Coop Lombardia" && b.partitaIva == "00865220156" && vicino(b.totale, 7.97) && b.righe.count == 4, "\(b)")
        assert(b.righe[1].quantita == 2 && vicino(b.righe[1].prezzoUnitario, 1.25) && b.righe[2].unita == "l" && vicino(b.righe[2].formato, 9), "\(b.righe)")
        assert(b.righe[3].unita == "kg" && vicino(b.righe[3].quantita, 0.735) && vicino(b.righe[3].prezzoUnitario, 2.49), "peso: \(b.righe[3])")
        assert(b.contanti == 7.97 && b.carta == 0 && b.altro == 0 && b.data?.anno == 2026 && b.data?.giorno == 13)

        // bar senza P.IVA leggibile, descrizione e prezzo su righe diverse
        let d = analizza("Bar Centrale di Rossi Mario\nPiazza Duomo 1\nCAFFE'  1,20\nCORNETTO CREMA\n1,50\nTOTALE  2,70\nPAGAMENTO CONTANTE  2,70\n05.03.2026")
        assert(d.negozio == "Bar Centrale di Rossi Mario" && d.righe.map(\.testo) == ["CAFFE'", "CORNETTO CREMA"] && vicino(d.totale, 2.7) && d.contanti == 2.7, "\(d)")

        // fast food: lo sconto dopo un menu con aggiunta va sul menu, righe a 0,00, "OUT Totale EURO"
        let e = analizza("""
        BURGER POINT
        VIA ROMA 1
        20100 MILANO (MI)
        DOCUMENTO COMMERCIALE
        Qta Prodotti  IVA  TOTALE
        1 Menu Pollo Grande  10%  8.60
        1 Panino Pollo  10%
        1 Te Pesca 0,5L  22%
        1 Salsa Senape  10%  0.30
        Sconto:  -1.10
        1 Patatine Medie  10%  3.40
        1 Ketchup  10%
        Sconto:  -1.50
        1 Insalata Mista  10%  6.20
        2 Acqua  10%  3.00
        1 Busta  10%  0.00
        OUT Totale EURO  18.90
        Pagamento Contanti  20.00
        Resto  1.10
        """)
        assert(vicino(e.totale, 18.9) && e.contanti == 18.9 && e.righe.map(\.totale) == [7.5, 0.3, 1.9, 6.2, 3], "menu: \(e)")
        assert(vicino(e.righe[0].prezzoUnitario, 8.6) && e.righe[0].testo == "Menu Pollo Grande" && e.righe[4].quantita == 2 && vicino(e.righe[4].prezzoUnitario, 1.5), "\(e.righe)")

        // prima voce su due righe, «3X2», meno tipografico, parole chiave dentro i nomi, righe di servizio, data della tessera
        let f = analizza("""
        MARKET UNO
        TESSERA EMESSA IL 01/01/2020
        BANANE
        0,735 kg x 2,49 EUR/kg  1,83
        CASSA ACQUA 6X1,5  3,50
        VINO ROSSO DOC  4,50
        PANE BUONO  2,00
        FIDATY \u{2212}0,50
        CARTA IGIENICA  3,00
        BISCOTTI  1,80
        BISCOTTI  1,80
        BISCOTTI  1,80
        3X2 -1,80
        HAI RISPARMIATO 2,30
        13-11-26 ORE 18.45
        TOTALE 9 ARTICOLI  17,93
        CONTANTI  20,00
        RESTO  2,07
        """)
        assert(f.righe.map(\.testo) == ["BANANE", "CASSA ACQUA 6X1,5", "VINO ROSSO DOC", "PANE BUONO", "CARTA IGIENICA", "BISCOTTI", "BISCOTTI", "BISCOTTI"], "casi limite: \(f.righe)")
        assert(f.righe.map(\.totale) == [1.83, 3.5, 4.5, 1.5, 3, 1.8, 1.8, 0] && f.righe[0].unita == "kg", "sconti: \(f.righe)")
        assert(vicino(f.totale, 17.93) && f.contanti == 17.93 && f.data?.anno == 2026 && f.data?.giorno == 13, "\(f)")
        // totale illeggibile: resta nil invece di diventare la somma delle righe (che spegnerebbe il controllo)
        assert(analizza("NEGOZIO\nPANE 2,00\nLATTE 1,20\nTDTALC 3,20").totale == nil)
        assert(vicino(analizza("NEGOZIO\nPANE 2,00\nLATTE 1,20\nT0TALE 3,20").totale, 3.2), "zero al posto della O")
        // il totale non si legge ma il pagamento ripete la somma delle righe
        assert(vicino(analizza(testa + "PANE 2,00\nLATTE 1,20\nTOTALE COMPLESSIVO\nPAGAMENTO ELETTRONICO 3,20").totale, 3.2) && analizza(testa + "PANE 2,00\nTOTALE COMPLESSIVO\nPAGAMENTO ELETTRONICO 3,20").totale == nil)
        assert(leggiData("\u{FF11}\u{FF12}/\u{FF10}\u{FF13}/\u{FF12}\u{FF10}\u{FF12}\u{FF16}") == nil)   // cifre a larghezza piena: prima l'app si chiudeva

        // subtotali, buoni e sconti sulla spesa intera
        let pv = [("PANE", 1.0, 5.0, 4.0, "pz"), ("VINO", 1.0, 20.0, 16.0, "pz")]
        atteso("SUB TOTALE", testa + "PANE 5,00\nVINO 20,00\nSUB TOTALE 25,00\nSCONTO SOCI -5,00\nTOTALE COMPLESSIVO 20,00" + coda, totale: 20, pv)
        atteso("SUBTOTALE", testa + "PANE 5,00\nVINO 20,00\nSUBTOTALE 25,00\nSCONTO SOCI -5,00\nTOTALE COMPLESSIVO 20,00" + coda, totale: 20, pv)
        atteso("TOTALE PARZIALE", testa + "PANE 5,00\nVINO 20,00\nTOTALE PARZIALE 25,00\nBUONO SCONTO -5,00\nTOTALE EURO 20,00" + coda, totale: 20, pv)
        atteso("TOTALE, buono, TOTALE COMPLESSIVO", testa + "PANE 5,00\nVINO 20,00\nTOTALE 25,00\nBUONO SCONTO -5,00\nTOTALE COMPLESSIVO 20,00" + coda, totale: 20, pv)
        atteso("TOTALE, buono, TOTALE", "MARKET UNO\nPANE 5,00\nVINO 20,00\nTOTALE 25,00\nBUONO SCONTO -5,00\nTOTALE 20,00" + coda, totale: 20, pv)
        atteso("storno col nome", testa + "LATTE 1,29\nPANE 2,10\nBIRRA 3,00\nSTORNO LATTE -1,29\nTOTALE COMPLESSIVO 5,10" + coda, totale: 5.1, [("PANE", 1, 2.1, 2.1, "pz"), ("BIRRA", 1, 3, 3, "pz")])
        atteso("storno di una di due righe uguali", testa + "LATTE 1,29\nLATTE 1,29\nPANE 2,10\nSTORNO LATTE -1,29\nTOTALE COMPLESSIVO 3,39" + coda, totale: 3.39, [("LATTE", 1, 1.29, 1.29, "pz"), ("PANE", 1, 2.1, 2.1, "pz")])
        atteso("buono sulla spesa senza subtotale", testa + "CARNE 30,00\nVERDURA 12,00\nSHAMPOO 5,00\nBUONO SCONTO SPESA -5,00\nTOTALE COMPLESSIVO 42,00" + coda, totale: 42, [("CARNE", 1, 30, 26.81, "pz"), ("VERDURA", 1, 12, 10.72, "pz"), ("SHAMPOO", 1, 5, 4.47, "pz")])
        atteso("sconto col nome dopo il subtotale", testa + "PANE 2,00\nVINO ROSSO 8,00\nSUBTOTALE 10,00\nSCONTO VINO -1,00\nTOTALE COMPLESSIVO 9,00" + coda, totale: 9, [("PANE", 1, 2, 2, "pz"), ("VINO ROSSO", 1, 8, 7, "pz")])
        atteso("sconto soci: sulla riga sopra, non sul latte Coop", testa + "LATTE COOP 1L 1,29\nBIRRA 3,00\nSCONTO SOCI COOP -0,50\nTOTALE COMPLESSIVO 3,79" + coda, totale: 3.79, [("LATTE COOP 1L", 1, 1.29, 1.29, "l"), ("BIRRA", 1, 3, 2.5, "pz")])
        atteso("TOTALE COMPLESSIVO illeggibile: vale il TOTALE sopra", testa + "PANE 2,00\nTOTALE 2,00\nTOTALE COMPLESSIVO 2,OO\nPAGAMENTO ELETTRONICO 2,00" + coda, totale: 2, [("PANE", 1, 2, 2, "pz")])
        atteso("SUB è anche un panino", testa + "SUB POLLO 15CM 6,90\nBIBITA 2,50\nTOTALE COMPLESSIVO 9,40" + coda, totale: 9.4, [("SUB POLLO 15CM", 1, 6.9, 6.9, "pz"), ("BIBITA", 1, 2.5, 2.5, "pz")])
        atteso("riga battuta e annullata", testa + "LATTE 1,29\nPANE 2,10\nLATTE -1,29\nTOTALE COMPLESSIVO 2,10" + coda, totale: 2.1, [("PANE", 1, 2.1, 2.1, "pz")])

        // quantità sulla riga
        atteso("2 X 1,29", testa + "LATTE INTERO 2 X 1,29 2,58\nPANE 2,10\nTOTALE COMPLESSIVO 4,68" + coda, totale: 4.68, [("LATTE INTERO", 2, 1.29, 2.58, "pz"), ("PANE", 1, 2.1, 2.1, "pz")])
        atteso("0,19 x 6", testa + "ACQUA NATURALE 0,19 x 6 1,14 B\nTOTALE COMPLESSIVO 1,14" + coda, totale: 1.14, [("ACQUA NATURALE", 6, 0.19, 1.14, "pz")])
        atteso("colonne quantità e prezzo", testa + "LATTE INTERO  2  1,29  2,58\nPANE  1  2,10  2,10\nTOTALE COMPLESSIVO 4,68" + coda, totale: 4.68, [("LATTE INTERO", 2, 1.29, 2.58, "pz"), ("PANE", 1, 2.1, 2.1, "pz")])
        atteso("conto del ristorante", testa + "2 COPERTO  2,00  4,00\n2 MARGHERITA  6,00  12,00\nTOTALE COMPLESSIVO 16,00" + coda, totale: 16, [("COPERTO", 2, 2, 4, "pz"), ("MARGHERITA", 2, 6, 12, "pz")])
        atteso("bar senza colonna", testa + "2 CAFFE' 2,40\n1 BRIOCHE 1,50\nTOTALE COMPLESSIVO 3,90" + coda, totale: 3.9, [("CAFFE'", 2, 1.2, 2.4, "pz"), ("BRIOCHE", 1, 1.5, 1.5, "pz")])
        atteso("bar, una riga sola", testa + "2 CAFFE' 2,40\nTOTALE COMPLESSIVO 2,40" + coda, totale: 2.4, [("CAFFE'", 2, 1.2, 2.4, "pz")])
        atteso("7 UP è un prodotto", testa + "7 UP 1,50\nTOTALE COMPLESSIVO 1,50" + coda, totale: 1.5, [("7 UP", 1, 1.5, 1.5, "pz")])
        atteso("codice del reparto davanti", testa + "04 PANE 2,10\n04 LATTE 1,29\n22 SAPONE 1,95\nTOTALE COMPLESSIVO 5,34" + coda, totale: 5.34, [("04 PANE", 1, 2.1, 2.1, "pz"), ("04 LATTE", 1, 1.29, 1.29, "pz"), ("22 SAPONE", 1, 1.95, 1.95, "pz")])
        atteso("pezzi con tre decimali", testa + "2,000 X 1,29\nLATTE 2,58\nTOTALE COMPLESSIVO 2,58" + coda, totale: 2.58, [("LATTE", 2, 1.29, 2.58, "pz")])
        // peso in tutte le forme che stampano le casse
        for v in ["KG 0,735 X 2,49", "Kg. 0,735 x 2,49", "0,735 Kg x Euro 2,49", "0,735 KG X 2,49 EURO/KG", "0,735kg x 2,49 EUR/kg", "PESO NETTO KG 0,735 EURO/KG 2,49", "0,735 x 2,49/kg", "0,735 kg x 2,49 €/kg", "2,49 €/KG X 0,735 KG", "0,735 x 2,49"] {
            atteso("peso sotto: \(v)", testa + "BANANE 1,83\n\(v)\nTOTALE COMPLESSIVO 1,83" + coda, totale: 1.83, [("BANANE", 0.735, 2.49, 1.83, "kg")])
        }
        atteso("peso col totale", testa + "BANANE\nKG 0,735 X 2,49  1,83\nTOTALE COMPLESSIVO 1,83" + coda, totale: 1.83, [("BANANE", 0.735, 2.49, 1.83, "kg")])
        atteso("peso sotto il nome, col prezzo", testa + "BANANE\nKG 0,735  1,83\nTOTALE COMPLESSIVO 1,83" + coda, totale: 1.83, [("BANANE", 0.735, 2.49, 1.83, "kg")])
        atteso("peso sulla riga", testa + "BANANE 0,735 KG X 2,49  1,83\nTOTALE COMPLESSIVO 1,83" + coda, totale: 1.83, [("BANANE", 0.735, 2.49, 1.83, "kg")])
        atteso("peso nel nome", testa + "PARMIGIANO 0,312KG 6,86\nBANANE KG 0,735 1,83\nTOTALE COMPLESSIVO 8,69" + coda, totale: 8.69, [("PARMIGIANO", 0.312, 21.99, 6.86, "kg"), ("BANANE", 0.735, 2.49, 1.83, "kg")])
        atteso("carburante in litri", testa + "GASOLIO SELF 45,28\nLT 25,31 X 1,789\nTOTALE COMPLESSIVO 45,28" + coda, totale: 45.28, [("GASOLIO SELF", 25.31, 1.789, 45.28, "l")])

        // resi: gli importi restano positivi, lo dice `reso`. Un avviso in fondo allo scontrino non è un reso
        let reso = testa.replacingOccurrences(of: "di vendita o prestazione", with: "emesso per RESO MERCE")
        for segno in ["", "-"] { atteso("reso \(segno)", reso + "MAGLIONE \(segno)39,90\nTOTALE COMPLESSIVO \(segno)39,90" + coda, totale: 39.9, [("MAGLIONE", 1, 39.9, 39.9, "pz")]) { $0.reso } }
        atteso("annullamento", testa.replacingOccurrences(of: "di vendita o prestazione", with: "Emesso per ANNULLAMENTO") + "MAGLIONE 39,90\nTOTALE COMPLESSIVO 39,90" + coda, totale: 39.9, [("MAGLIONE", 1, 39.9, 39.9, "pz")]) { $0.reso }
        atteso("avviso sui resi", testa + "MAGLIONE 39,90\nTOTALE COMPLESSIVO 39,90" + coda + "\nCONSERVARE LO SCONTRINO PER RESO O CAMBIO\nRESO MERCE ENTRO 30 GIORNI", totale: 39.9, [("MAGLIONE", 1, 39.9, 39.9, "pz")]) { !$0.reso }

        atteso("reso di due capi", reso + "MAGLIONE -39,90\nCAMICIA -20,00\nTOTALE COMPLESSIVO -59,90" + coda, totale: 59.9, [("MAGLIONE", 1, 39.9, 39.9, "pz"), ("CAMICIA", 1, 20, 20, "pz")]) { $0.reso }
        atteso("vuoti resi prima dei prodotti", testa + "VUOTI RESI -1,00\nACQUA 2,00\nBIRRA 6,00\nTOTALE COMPLESSIVO 7,00" + coda, totale: 7, [("ACQUA", 1, 2, 1.75, "pz"), ("BIRRA", 1, 6, 5.25, "pz")])
        // cifre senza senso: non si leggono, e soprattutto non fanno chiudere l'app
        atteso("cifre assurde", testa + "PANE 2,00\nLATTE 99999999999999999999 L 1,00\nTOTALE COMPLESSIVO 9.999.999.999.999.999.999,00" + coda, totale: nil, [("PANE", 1, 2, 2, "pz"), ("LATTE 99999999999999999999 L", 1, 1, 1, "pz")])
        assert(importiScritti(in: "9.223.372.036.854.775.807,99 PANE 1'234.50 LATTE 16,O0") == [123450, 1600])

        // pagamento: buoni pasto, misto, Servizio sanitario, solo le parole, franchi
        func pagato(_ p: String, _ carta: Double, _ contanti: Double, _ altro: Double) {
            let x = analizza(testa + "SPESA VARIA 25,00\nTOTALE COMPLESSIVO 25,00\nDI CUI IVA 1,20\n" + p + coda)
            assert(vicino(x.carta, carta) && vicino(x.contanti, contanti) && vicino(x.altro, altro), "pagamento «\(p)»: \(x.carta) \(x.contanti) \(x.altro)")
        }
        pagato("TICKET 16,00\nPAGAMENTO ELETTRONICO 9,00", 9, 0, 16)
        pagato("NON RISCOSSO TICKET 16,00\nTICKET N.2 16,00\nPAGAMENTO CONTANTE 10,00\nRESTO 1,00", 0, 9, 16)
        pagato("PAGAMENTO CONTANTE 10,00\nPAGAMENTO ELETTRONICO 15,00\nBANCOMAT 15,00", 15, 10, 0)
        pagato("PAGAMENTO CONTANTE 0,00\nPAGAMENTO ELETTRONICO 25,00\nNON RISCOSSO 0,00\nIMPORTO PAGATO 25,00", 25, 0, 0)
        pagato("NON RISCOSSO DCR SSN 21,00\nPAGAMENTO CONTANTE 4,00", 0, 4, 21)
        pagato("BUONI PASTO 24,00\nCONTANTI 1,00", 0, 1, 24)
        pagato("CARTA DI CREDITO\nPUNTI CARTA SOCIO 120", 25, 0, 0)
        pagato("ARRIVEDERCI E GRAZIE", 0, 0, 0)
        pagato("CONTANTI 50,00 RESTO 25,00", 0, 25, 0)
        pagato("RESTO 5,00\nCARTA INSIEME 04123456789", 0, 25, 0)
        pagato("HAI UN BUONO SCONTO DA 5,00 VALIDO SULLA PROSSIMA SPESA", 0, 0, 0)
        pagato("BUONO SCONTO 5,00\nCONTANTI 20,00", 0, 20, 5)
        assert(analizza("PANETTERIA\nPANE 3.50\nTOTALE CHF 3.50\nCONTROVALORE EUR 3.70").valuta == "CHF" && analizza("MARKET\nPANE 3,50\nTOTALE € 3,50").valuta == "EUR")

        // negozio: mai una via, un telefono, una partita IVA o una città; prima la ragione sociale, poi l'insegna
        atteso("via e telefono saltati", "VIA ROMA 1\nTEL. 02 1234567\nP.IVA 01234567897\nBAR SPORT\nCAFFE 1,20\nTOTALE COMPLESSIVO 1,20" + coda, totale: 1.2, [("CAFFE", 1, 1.2, 1.2, "pz")]) { $0.negozio == "Bar Sport" && $0.indirizzo == "Via Roma 1" }
        assert(analizza("VIA ROMA 1\n20100 MILANO\nTEL. 02 1234567\nP.IVA 01234567897\nCAFFE 1,20\nTOTALE 1,20").negozio == "")
        assert(analizza("ALFA DISTRIBUZIONE S.R.L.\nCONAD CITY\nVIA ROMA 1\nPANE 1,20\nTOTALE 1,20").nomi == ["Alfa Distribuzione", "Conad City"])
        assert(analizza("PIAZZA ITALIA S.P.A.\nVIA ROMA 1\nMAGLIA 12,95\nTOTALE 12,95").negozio == "Piazza Italia" && analizza("PIAZZA DUOMO 1\nBAR SPORT\nCAFFE 1,20\nTOTALE 1,20").negozio == "Bar Sport")
        // tra due numeri di 11 cifre vince quello con la cifra di controllo giusta
        assert(analizza("BAR\nC.F. 12345678901\nP.IVA IT01255720169\nCAFFE 1,20\nTOTALE 1,20").partitaIva == "01255720169" && partitaIvaValida("01234567897") && !partitaIvaValida("01234567890"))

        for (testo, ora) in [("14 / 11 / 2026 18:32", 18), ("14-11-202618:32", 18), ("2026-11-14 18:32", 18), ("14/11/26 18:32", 18), ("14.11.2026", 12), ("14.11.2026 18:32", 18), ("ORE 18.32 DEL 14.11.2026", 18), ("14/11/26 ORE 18.45", 18), ("2026-11-14T18:05", 18)] {
            let x = leggiData(testo)
            assert(x?.giorno == 14 && x?.mese == 11 && x?.anno == 2026 && x.map { calendario.component(.hour, from: $0) } == ora, "data «\(testo)»: \(String(describing: x))")
        }
        // la fine di una promozione non è la data dello scontrino
        assert(analizza("BAR\nCAFFE 1,20\nTOTALE 1,20\n14-11-2026 18:32\nPROMO VALIDA FINO AL 30/11/2026").data?.giorno == 14)

        // farmacia: dicitura sulla riga, sotto, sopra; codice fiscale di chi compra e non del negoziante
        let farmacia = analizza("""
        FARMACIA CENTRALE DI BIANCHI ANNA
        C.F. BNCNNA70A41F205X
        P.IVA 01234567897
        DOCUMENTO COMMERCIALE
        di vendita o prestazione
        C.F. CLIENTE RSSMRA85T10A562S
        TACHIPIRINA 1000 16CPR
        FARMACO  10%  5,50
        AIC 012745182
        TERMOMETRO DIGITALE  22%  9,90
        DISPOSITIVO MEDICO CE
        CREMA MANI  22%  7,00
        PARAFARMACO COD. 938847193
        TICKET SSN  4,00
        TOTALE COMPLESSIVO  26,40
        NON RISCOSSO DCR SSN  4,00
        PAGAMENTO ELETTRONICO  22,40
        14-11-2026 18:32
        """)
        assert(farmacia.righe.map(\.testo) == ["TACHIPIRINA 1000 16CPR", "TERMOMETRO DIGITALE", "CREMA MANI", "TICKET SSN"], "farmacia: \(farmacia.righe)")
        assert(farmacia.righe.map(\.tipoFiscale) == ["farmaco", "dispositivo", "parafarmaco", "ticket"] && farmacia.conCodiceFiscale && vicino(farmacia.carta, 22.4), "farmacia: \(farmacia)")
        assert(analizza("FARMACIA\nDOCUMENTO COMMERCIALE\n** FARMACI **\nPRODOTTO A 5,00\nPRODOTTO B 6,00\n** PARAFARMACI **\nPRODOTTO C 7,00\nTOTALE 18,00").righe.map(\.tipoFiscale) == ["farmaco", "farmaco", "parafarmaco"], "sezioni")
        assert(!analizza("BAR DI ROSSI MARIO\nC.F. RSSMRA85T10A562S\nDOCUMENTO COMMERCIALE\nCAFFE 1,20\nTOTALE 1,20").conCodiceFiscale && analizza("PARCHEGGIO\nTICKET 3,00\nTOTALE 3,00").righe[0].tipoFiscale == "")

        assert(èScontrino(["DOCUMENTO COMMERCIALE", "PANE 1,00"]) && èScontrino(["TOTALE COMPLESSIVO 1,00"]) && !èScontrino(["ESTRATTO CONTO CARTA", "TOTALE COMPLESSIVO 812,40"])
            && !èScontrino(["FATTURA N. 12", "TOTALE COMPLESSIVO 100,00"]) && èScontrino(["DOCUMENTO COMMERCIALE", "PER LA FATTURA RIVOLGERSI ALLA CASSA"]) && !èScontrino(["Data;Descrizione;Importo"]))
        assert(generica("REPARTO 1") && generica("GENERI VARI") && generica("REP.02 ALIMENTARI") && generica("FARMACO") && !generica("PANE REPARTO 1") && !generica("7 UP"))
        func r(_ t: Double) -> BozzaScontrino.Riga { .init(testo: "", prezzoUnitario: t, totale: t) }
        assert(applicaSconti([r(2), r(-0.5)]).map(\.totale) == [1.5] && applicaSconti([r(1), r(1), r(-1.5)]).map(\.totale) == [0.5, 0], "sconto sul totale")
        assert(ripartisci(0.1, su: [r(1), r(1), r(1)]).reduce(0) { $0 + $1.totale }.centesimi == 2.9, "sconto diviso")
        assert(importiScritti(in: "PANE 1.234,56 LATTE 1, 29 PESO 0,312") == [123456, 129], "\(importiScritti(in: "PANE 1.234,56 LATTE 1, 29 PESO 0,312"))")
        for (stampato, nome) in [("CAFFE' MACINATO 250G", "Caffè macinato 250 g"), ("TE'  FREDDO 1,5L", "Tè freddo 1,5 l"), ("OLIO D'OLIVA", "Olio d'oliva"), ("UN PO' DI TUTTO", "Un po' di tutto"), ("PASTA N5 GLUTEN", "Pasta n5 gluten")] {
            assert(nomeLeggibile(stampato) == nome, "\(nomeLeggibile(stampato))")
        }

        autoverificaFoto(testa: testa, coda: coda)
        print("ParserScontrino: autoverifica superata")
    }

    /// Righe ricostruite dall'OCR e foto divise in scontrini.
    private static func autoverificaFoto(testa: String, coda: String) {
        /// Come fa la coda: gli indici delle foto di ogni scontrino e il testo senza le righe ripetute.
        func raggruppa(_ foto: [[String]]) -> [(foto: [Int], righe: [String])] {
            var gruppi: [(foto: [Int], righe: [String])] = []
            for (i, nuove) in foto.enumerated() {
                if let u = gruppi.last, let unite = continua(u.righe, con: nuove) { gruppi[gruppi.count - 1] = (u.foto + [i], unite) } else { gruppi.append(([i], nuove)) }
            }
            return gruppi
        }
        // prezzo a destra leggermente più in basso
        let frammenti = [
            Frammento(testo: "1,29", x: 0.8, yCentro: 0.795, altezza: 0.02), Frammento(testo: "LATTE", x: 0.1, yCentro: 0.80, altezza: 0.02),
            Frammento(testo: "PANE", x: 0.1, yCentro: 0.76, altezza: 0.02), Frammento(testo: "2,10", x: 0.8, yCentro: 0.756, altezza: 0.02),
            Frammento(testo: "ESSELUNGA", x: 0.3, yCentro: 0.95, altezza: 0.03),
        ]
        assert(ricostruisciRighe(frammenti) == ["ESSELUNGA", "LATTE  1,29", "PANE  2,10"], "\(ricostruisciRighe(frammenti))")
        assert(ricostruisciRighe([Frammento(testo: String(repeating: "2 x 1,29 ", count: 2_000), x: 0, yCentro: 0.5, altezza: 0.02)]).map(\.count) == [200])
        assert(pulisciOCR("ACQUA 6X1, 5L  2,50") == "ACQUA 6X1,5L  2,50" && pulisciOCR("PANE 2 ,10") == "PANE 2,10" && pulisciOCR("VIA ROMA 1, 20100 MILANO") == "VIA ROMA 1, 20100 MILANO")
        // foto storta: 20 prodotti su 20 col prezzo giusto fino a 6 gradi (scontrino di 8 × 14 cm)
        for gradi in [-6.0, -1.5, 0, 1.5, 6] {
            let w = 80.0, h = 140.0, seno = sin(gradi * .pi / 180), coseno = cos(gradi * .pi / 180)
            func pezzo(_ t: String, _ x: Double, _ largo: Double, _ y: Double) -> Frammento {
                // ruotato attorno al centro, poi in coordinate 0…1 come fa Vision
                func punto(_ px: Double) -> (x: Double, y: Double) { ((w / 2 + (px - w / 2) * coseno - (y - h / 2) * seno) / w, (h / 2 + (px - w / 2) * seno + (y - h / 2) * coseno) / h) }
                let a = punto(x), b = punto(x + largo)
                return Frammento(testo: t, x: a.x, yCentro: (a.y + b.y) / 2, altezza: 3 / h, larghezza: b.x - a.x, pendenza: (b.y - a.y) / (b.x - a.x))
            }
            let storta = (0..<20).flatMap { i in [pezzo("PRODOTTO \(i)", 5, 35, h - 10 - Double(i) * 6), pezzo("\(i),50", 66, 9, h - 10 - Double(i) * 6)] }
            assert(ricostruisciRighe(storta) == (0..<20).map { "PRODOTTO \($0)  \($0),50" }, "foto storta di \(gradi)°: \(ricostruisciRighe(storta))")
        }

        func righe(_ s: String) -> [String] { s.components(separatedBy: "\n") }
        func gruppi(_ foto: [String]) -> [[Int]] { raggruppa(foto.map(righe)).map(\.foto) }
        let bar = "BAR SPORT\nP.IVA 01255720169\nDOCUMENTO COMMERCIALE\nCAFFE 1,20\nCORNETTO 1,50\nTOTALE COMPLESSIVO 2,70\nPAGAMENTO CONTANTE 2,70\n10-11-2026 08:01"
        let spesa = testa + "LATTE 1,29\nPANE 2,10\nMELE 2,00\nACQUA 1,90\nVINO 3,00\nTOTALE COMPLESSIVO 10,29\nPAGAMENTO ELETTRONICO 10,29" + coda
        let farmacia = "FARMACIA CENTRALE\nP.IVA 00865220156\nDOCUMENTO COMMERCIALE\nFARMACO 5,60\nTOTALE COMPLESSIVO 5,60\n15-11-2026 10:00"
        assert(gruppi([bar, spesa, farmacia]) == [[0], [1], [2]], "tre foto, tre scontrini")
        let tre = raggruppa([bar, spesa, farmacia].map(righe)).map { analizza($0.righe.joined(separator: "\n")) }
        assert(tre.map(\.totale) == [2.7, 10.29, 5.6] && tre.map(\.negozio) == ["Bar Sport", "Market Uno", "Farmacia Centrale"])
        // due scontrini nella stessa foto: si legge il primo, e lo si dice. Il numero del documento in fondo non è un altro scontrino
        assert(analizza(bar + "\n" + spesa).piùDiUno && !tre.contains(where: \.piùDiUno) && !analizza(spesa + "\nDOCUMENTO COMMERCIALE N. 0012-0003").piùDiUno)
        // due caffè nello stesso bar: quasi tutte le righe uguali, ma sono due spese
        assert(gruppi([bar, bar.replacingOccurrences(of: "10-11-2026 08:01", with: "11-11-2026 08:03")]) == [[0], [1]])
        // senza un'intestazione leggibile bastano il totale, la data diversa o altri prodotti dopo il totale
        assert(gruppi([bar, "MARKET UNO\nLATTE 10,29\nTOTALE COMPLESSIVO 10,29\n14-11-2026 18:32"]) == [[0], [1]] && gruppi([bar, "PANE 3,00\nLATTE 1,20\nTDTALC 4,2O"]) == [[0], [1]])
        assert(gruppi([bar, "CAFFE 1,20\nCORNETTO 1,50\nTOTALE COMPLESSIVO 2,70\nPAGAMENTO CONTANTE 2,70\n11-11-2026 08:03"]) == [[0], [1]])
        // totale del primo illeggibile, partita IVA diversa, foto senza testo: nessuno finisce dentro un altro
        assert(gruppi([bar.replacingOccurrences(of: "TOTALE COMPLESSIVO 2,70", with: "TDTALE CDMPLESSIVD 2,7O"), spesa]) == [[0], [1]])
        assert(gruppi(["BAR\nP.IVA 01255720169\nCAFFE 1,20", "BAR\nP.IVA 00865220156\nCAFFE 1,20"]) == [[0], [1]] && raggruppa([righe(bar), [], righe(farmacia)]).map(\.foto) == [[0], [1], [2]])

        // scontrino lungo in più foto: resta uno, e le righe fotografate due volte contano una volta sola
        func unito(_ nome: String, _ foto: [String], righe n: Int, somma: Double) {
            let g = raggruppa(foto.map(righe)), b = analizza(g[0].righe.joined(separator: "\n"))
            assert(g.count == 1 && b.righe.count == n && b.sommaRighe == somma && b.totale == somma, "\(nome): \(g.map(\.foto)) \(b.righe.map(\.testo)) \(b.sommaRighe)")
        }
        let su = "MARKET UNO\nPASTA 1,00\nRISO 2,00\nLATTE 1,29\nPANE 2,10\nBIRRA 1,75", giu = "\nACQUA 2,34\nTOTALE COMPLESSIVO 10,48"
        unito("accostate", [testa + "LATTE 1,29\nPANE 2,10", "ACQUA 1,90\nTOTALE COMPLESSIVO 5,29" + coda], righe: 3, somma: 5.29)
        unito("sovrapposte", [su, "LATTE 1,29\nPANE 2,10\nBIRRA 1,75" + giu], righe: 6, somma: 10.48)
        unito("una lettera letta diversa", [su, "LATTE 1,29\nPAME 2,10\nBIRRA 1,75" + giu], righe: 6, somma: 10.48)
        unito("prima riga tagliata a metà", [su, "I ATTF\nLATTE 1,29\nPANE 2,10\nBIRRA 1,75" + giu], righe: 6, somma: 10.48)
        unito("ultima riga tagliata a metà", [su + "\nACOU", "PANE 2,10\nBIRRA 1,75" + giu], righe: 6, somma: 10.48)
        unito("quattro biscotti veri, non sovrapposti", ["MARKET UNO\nBISCOTTI 1,80\nBISCOTTI 1,80", "BISCOTTI 1,80\nBISCOTTI 1,80\nTOTALE COMPLESSIVO 7,20"], righe: 4, somma: 7.2)
        assert(unisciSovrapposte(righe(su), ["BIRRA 1,75", "ACQUA 2,34"]) == nil, "una riga sola in comune non basta")
        // il totale si vede in tutte e due, la coda con la partita IVA in fondo, la ricevuta del POS, l'insegna da sola
        assert(gruppi([testa + "LATTE 10,29\nTOTALE COMPLESSIVO 10,29", "LATTE 10,29\nTOTALE COMPLESSIVO 10,29\nPAGAMENTO ELETTRONICO 10,29" + coda]) == [[0, 1]])
        assert(gruppi(["MARKET UNO\nLATTE 10,29\nTOTALE COMPLESSIVO 10,29", "PAGAMENTO ELETTRONICO 10,29\n14-11-2026 18:32\nP.IVA 01255720169"]) == [[0, 1]])
        assert(gruppi([testa + "PANE 2,10\nTOTALE COMPLESSIVO 2,10", "DI CUI IVA 0,10\nPAGAMENTO ELETTRONICO 2,10" + coda, "BANCOMAT\nTML 12345678\nPAN ****1234\nIMPORTO 2,10"]) == [[0, 1, 2]])
        assert(gruppi(["MARKET UNO\nVIA ROMA 1\nP.IVA 01234567897", "DOCUMENTO COMMERCIALE\nPANE 2,10\nTOTALE COMPLESSIVO 2,10"]) == [[0, 1]])
    }
}
#endif
