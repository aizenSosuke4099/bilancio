import CoreText
import Foundation
import PDFKit

/// Dai numeri della Certificazione Unica (CU) al calcolo, con la prova che li si è capiti: nella CU ci sono anche i risultati del
/// datore di lavoro, e il motore deve ritrovarli.
enum CertificazioneUnica {

    /// Reddito da lavoro dipendente, a tempo indeterminato e determinato.
    static func reddito(_ c: CU) -> Decimal { c[1] + c[2] }

    /// Un datore che ha fatto il conguaglio ha già sommato gli stipendi degli altri: le loro CU non si contano di nuovo.
    static func usate(_ tutte: [CU]) -> [CU] {
        var restano = tutte.filter { !$0.punti.isEmpty }
        for c in restano where c.comprendeAltre ?? (c[531] + c[532] > 0) {
            var compresi = c[531] + c[532]
            restano.removeAll { altra in
                guard altra.id != c.id else { return false }
                if compresi == 0 { return true }   // l'ha detto l'utente, senza dire quanto
                guard reddito(altra) <= compresi + 1 else { return false }
                compresi = max(1, compresi - reddito(altra))
                return true
            }
        }
        return restano
    }

    /// Ciò che il motore può ricavare dalle CU. Le spese già detratte dal datore (punti 341-352) rientrano: il 730 rifà il conto da capo.
    static func ingresso(_ tutte: [CU], anno a: Regole730.Anno, regole: Regole730 = .attuali) -> Motore730.Ingresso {
        let cu = usate(tutte)
        func somma(_ punti: Int...) -> Decimal { cu.reduce(0) { t, c in punti.reduce(t) { $0 + c[$1] } } }
        var i = Motore730.Ingresso()
        // ogni CU ha il suo rigo (C1-C3), arrotondato da solo
        i.redditoLavoro = cu.reduce(0) { $0 + $1[1].tondo() + $1[2].tondo() }
        // un giorno lavorato per due datori si conta una volta sola
        let doppi = cu.dropFirst().reduce(0) { $0 + $1.giorniDoppi }
        i.giorni = min(a.giorniAnno, somma(6) - doppi)
        i.tempoDeterminato = cu.contains { $0[2] > 0 }
        i.quotaEsente = somma(463).tondo()
        i.sostitutiva = somma(572, 592, 666).tondo()
        i.giaDedottiPrevidenza = somma(412).tondo()
        i.ritenute = somma(21).tondo()
        i.trattamentoErogato = somma(391).tondo()
        i.sommaErogata = somma(725).tondo()
        i.acconti = (somma(121) + somma(122) - somma(371)).tondo()
        // per il taglio del cuneo contano solo i rapporti da dipendente (718 = 2: qui non ce ne sono, per esempio uno stage)
        i.redditoArt49 = cu.reduce(0) { $0 + ($1[718] == 2 ? 0 : $1[719] > 0 ? $1[719] : reddito($1)).tondo() }
        i.giorniArt49 = max(0, min(a.giorniAnno, cu.reduce(0) { $0 + ($1[718] == 2 ? 0 : $1[721] > 0 ? $1[721] : $1[6]) } - doppi))
        i.spese = oneri(cu, regole).map { .init(id: $0.voce, importo: $0.importo) }
        return i
    }

    /// Spese che il datore ha già detratto: codice e importo a coppie.
    static func oneri(_ cu: [CU], _ regole: Regole730 = .attuali) -> [(voce: String, importo: Decimal)] {
        cu.flatMap { c in stride(from: 341, through: 351, by: 2).compactMap { p in
            regole.spese.first { $0.codiceCU != nil && $0.codiceCU == NSDecimalNumber(decimal: c[p]).intValue }.map { ($0.id, c[p + 1]) }
        } }.filter { $0.1 > 0 }
    }

    /// Spese rimborsate dal datore senza tassarle (punti 701-704): vanno tolte da quelle dell'app.
    static func rimborsi(_ cu: [CU], _ regole: Regole730 = .attuali) -> [String: Decimal] {
        var r: [String: Decimal] = [:]
        for c in cu where c[704] > 0 {
            if let s = regole.spese.first(where: { $0.codiceCU != nil && $0.codiceCU == NSDecimalNumber(decimal: c[702]).intValue }) { r[s.id, default: 0] += c[704] }
        }
        return r
    }

    /// Punti compilati che il calcolo non comprende: con uno di questi l'app non dà il totale.
    static func nonCoperti(_ tutte: [CU], _ regole: Regole730 = .attuali) -> [String] {
        let cu = usate(tutte)
        func ce(_ punti: Int...) -> Bool { cu.contains { c in punti.contains { c[$0] > 0 } } }
        var r: [String] = []
        if ce(3) { r.append(String(localized: "una pensione (punto 3 della CU)")) }
        if ce(4, 5, 12, 13) { r.append(String(localized: "redditi diversi dallo stipendio (punti 4, 5, 12 o 13 della CU)")) }
        if ce(362) { r.append(String(localized: "familiari a carico (punto 362 della CU)")) }
        if ce(376) { r.append(String(localized: "imposte pagate all'estero (punto 376 della CU)")) }
        if ce(383, 384, 385) { r.append(String(localized: "la detrazione per sicurezza e difesa (punti 383-385 della CU)")) }
        if cu.contains(where: { $0[411] == 2 }) { r.append(String(localized: "un fondo pensione senza limite di deduzione (punto 411 della CU)")) }
        if ce(456, 457) { r.append(String(localized: "un lavoro da frontaliere (punti 456 e 457 della CU)")) }
        if ce(652) { r.append(String(localized: "mance tassate a parte (punto 652 della CU)")) }
        let sconosciuti = cu.flatMap { c in stride(from: 341, through: 351, by: 2).filter { c[$0 + 1] > 0 }.map { c[$0] } }
            .filter { k in !regole.spese.contains { $0.codiceCU.map { Decimal($0) } == k } }
        if let k = sconosciuti.first { r.append(String(localized: "una spesa con il codice \(k.double.quote), già detratta dal datore")) }
        return r
    }

    // MARK: Controllo

    /// Un risultato scritto dal datore accanto a quello ricalcolato.
    struct Riscontro: Identifiable {
        let punto: Int
        let scritto, calcolato: Decimal
        /// I totali sommano più importi arrotondati: hanno un euro di margine in più.
        var torna: Bool { abs(scritto - calcolato) <= (punto == 374 || punto == 375 ? 2 : 1) }
        var id: Int { punto }
    }

    static func riscontri(_ c: CU, anno a: Regole730.Anno, regole: Regole730 = .attuali) -> [Riscontro] {
        func confronta(minimoAGiorni: Bool) -> [Riscontro] {
            let e = Motore730.calcola(ingresso([c], anno: a, regole: regole), anno: a, regole: regole, minimoAGiorni: minimoAGiorni)
            // l'affitto riconosciuto dal datore (punto 370) non passa dal motore: qui si controlla il resto
            let detrazioni = min(e[16], e[48] + c[370])
            var r = [
                Riscontro(punto: 361, scritto: c[361], calcolato: e[16]), Riscontro(punto: 367, scritto: c[367], calcolato: e[25]),
                Riscontro(punto: 368, scritto: c[368], calcolato: e[34]), Riscontro(punto: 374, scritto: c[374], calcolato: detrazioni),
                // spettante = pagato + riconosciuto ma non pagato
                Riscontro(punto: 391, scritto: c[391] + c[392], calcolato: e[68]), Riscontro(punto: 725, scritto: c[725] + c[726], calcolato: e[65]),
            ].filter { $0.scritto > 0 }
            // un'imposta netta di zero resta in bianco: se ci sono le detrazioni si controlla lo stesso
            if c[374] > 0 || c[375] > 0 { r.append(Riscontro(punto: 375, scritto: c[375], calcolato: e[16] - detrazioni)) }
            return r
        }
        // chi lavora meno di un anno con un reddito basso: il datore riduce la detrazione minima in base ai giorni, il 730 no
        let esatto = confronta(minimoAGiorni: false)
        guard esatto.contains(where: { !$0.torna }) else { return esatto }
        let conGiorni = confronta(minimoAGiorni: true)
        return conGiorni.contains { !$0.torna } ? esatto : conGiorni
    }

    enum Esito: Equatable {
        case manca
        /// Ci sono i numeri ma non quelli per controllare: quali punti mancano.
        case daCompletare([Int])
        /// Il motore non ritrova i risultati del datore.
        case nonTorna([Int])
        case torna
    }

    static func controlla(_ tutte: [CU], anno a: Regole730.Anno, regole: Regole730 = .attuali) -> Esito {
        let cu = usate(tutte)
        guard !cu.isEmpty else { return .manca }
        // i punti che ogni CU di un dipendente ha per forza: se uno manca è sfuggito, e il risultato sarebbe sbagliato in silenzio
        var mancano: Set<Int> = []
        for c in cu {
            if reddito(c) == 0 { mancano.insert(1) }
            for p in [6, 361, 390] where c[p] == 0 { mancano.insert(p) }
            if c[374] == 0 && c[375] == 0 { mancano.insert(375) }
            if c[375] > 0 && c[21] == 0 { mancano.insert(21) }
            if c[390] == 1 && c[391] == 0 { mancano.insert(391) }
            if c[718] != 2 && c[724] == 0 { mancano.insert(724) }
            if c[724] == 1 && c[725] == 0 { mancano.insert(725) }
        }
        guard mancano.isEmpty else { return .daCompletare(mancano.sorted()) }
        let sbagliati = cu.flatMap { riscontri($0, anno: a, regole: regole) }.filter { !$0.torna }.map(\.punto)
        return sbagliati.isEmpty ? .torna : .nonTorna(Array(Set(sbagliati)).sorted())
    }

    // MARK: Lettura del PDF

    /// Le CU che c'erano con i numeri appena riletti, se sono le stesse (stessi redditi e stessi giorni). nil = ce n'è una nuova.
    static func rilette(_ prima: [CU], con lette: [CU]) -> [CU]? {
        var r = prima.filter { !$0.punti.isEmpty }
        guard !r.isEmpty else { return lette }
        for nuova in lette {
            guard let i = r.firstIndex(where: { vecchia in [1, 2, 6].allSatisfy { vecchia[$0] == nuova[$0] } }) else { return nil }
            var n = nuova   // identità nuova: la pagina ridisegna le caselle, anche quelle che prima non servivano
            (n.comprendeAltre, n.insieme, n.giorniInsieme) = (r[i].comprendeAltre, r[i].insieme, r[i].giorniInsieme)
            r[i] = n
        }
        return r
    }

    /// Punti che interessano, oltre a quelli elencati nelle regole.
    private static let altri = [3, 5, 12, 13, 342, 343, 344, 345, 346, 347, 348, 349, 350, 351, 352, 370, 375, 376, 383, 384, 385, 456, 457, 463, 531, 532, 572, 573, 576, 578, 579, 591, 592, 593, 596, 598, 599, 652, 702, 704]

    struct Lettura {
        let cu: [CU]
        /// Anno d'imposta: quello stampato sul modello meno uno.
        let anno: Int?
    }

    private struct Parola {
        let testo: String
        /// Alta quanto la riga in cui l'ha messa PDFKit, che cambia con ciò che il programma ha disegnato subito prima.
        let area: CGRect
        /// Misura del carattere: è sempre la sua.
        let corpo: CGFloat
    }

    /// Legge i numeri da un PDF della CU. Il modello ufficiale stampa il numero di ogni punto, piccolo, nell'angolo in alto a sinistra
    /// della sua casella: si cercano quei numeri e si prende ciò che sta nella casella. Così non importa se il programma del datore usa
    /// margini o scale diverse, scrive in un altro ordine, o usa la versione breve del modello. Nomi e codici fiscali non si leggono.
    static func leggi(_ pdf: PDFDocument, regole: Regole730 = .attuali) -> Lettura {
        let cercati = Set(regole.cu.map(\.punto) + altri)
        var cu: [CU] = [], anno: Int?
        for n in 0..<min(pdf.pageCount, 60) {   // una CU ne ha una quindicina
            guard let pagina = pdf.page(at: n) else { continue }
            let parole = parole(pagina)
            if anno == nil { anno = parole.map(\.testo).joined(separator: " ").firstMatch(of: #/UNICA\s*(20\d\d)/#).flatMap { Int($0.output.1) }.map { $0 - 1 } }
            let caselle = caselle(parole)
            // i punti da 1 a 40 si ripetono nelle pagine dei contributi, degli autonomi e delle note: valgono solo in quella dei dati fiscali
            let testo = Classificatore.normalizza(pagina.string ?? "")
            let datiFiscali = testo.contains("tempo indeterminato") && testo.contains("ritenute irpef") && [6, 14, 21, 22, 26, 27, 29].filter { caselle[$0] != nil }.count >= 5
            var letti: [Int: Decimal] = [:]
            for (p, testo) in caselle where cercati.contains(p) && (p > 100 || datiFiscali) { if let v = importo(testo), v != 0 { letti[p] = v } }
            guard datiFiscali || (!cu.isEmpty && !letti.isEmpty) else { continue }
            if datiFiscali, cu.isEmpty || letti[1] ?? letti[2] != nil { cu.append(CU()) }   // un'altra CU nello stesso file
            cu[cu.count - 1].punti.merge(letti) { prima, _ in prima }
        }
        return Lettura(cu: cu.filter { !$0.punti.isEmpty }, anno: anno)
    }

    private static func parole(_ pagina: PDFPage) -> [Parola] {
        let scritto = pagina.attributedString ?? NSAttributedString(), testo = scritto.string as NSString
        var r: [Parola] = []
        for m in (try? NSRegularExpression(pattern: "\\S+"))?.matches(in: scritto.string, range: NSRange(location: 0, length: testo.length)) ?? [] {
            // due scritte che si toccano diventano una parola sola: dove cambia il carattere ne comincia un'altra
            scritto.enumerateAttribute(.font, in: m.range) { carattere, pezzo, _ in
                guard let area = pagina.selection(for: pezzo)?.bounds(for: pagina) else { return }
                r.append(Parola(testo: testo.substring(with: pezzo), area: area, corpo: carattere.map { CTFontGetSize($0 as! CTFont) } ?? area.height))
            }
        }
        // un PDF compilabile tiene i valori nei campi del modulo, non nel testo della pagina
        for a in pagina.annotations { if let v = a.widgetStringValue, !v.isEmpty { r.append(Parola(testo: v, area: a.bounds, corpo: a.bounds.height)) } }
        return r
    }

    /// Numero del punto → testo dentro la sua casella.
    private static func caselle(_ parole: [Parola]) -> [Int: String] {
        let numeri = parole.compactMap { p in p.testo.wholeMatch(of: #/[1-9]\d{0,2}/#).flatMap { _ in Int(p.testo) }.map { (n: $0, area: p.area, corpo: p.corpo) } }
        // i numeri dei punti sono tanti e tutti dello stesso carattere, più piccolo di quello dei valori
        let caratteri = Dictionary(grouping: numeri) { ($0.corpo * 2).rounded() / 2 }
        guard let corpo = caratteri.max(by: { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) }).map({ mediana($0.value.map { Double($0.corpo) }) }) else { return [:] }
        let etichette = numeri.filter { abs($0.corpo - corpo) < corpo * 0.03 }
        let misura = mediana(etichette.map { Double($0.area.height) })
        func stessaRiga(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.maxY - b.maxY) < misura * 0.6 }
        // sulla stessa riga i numeri dei punti crescono da sinistra a destra: tra due copie dice qual è il punto e quale una nota
        func vicini(_ x: (n: Int, area: CGRect, corpo: CGFloat)) -> Int {
            etichette.filter { $0.n != x.n && abs($0.n - x.n) <= 12 && stessaRiga($0.area, x.area) && ($0.n > x.n) == ($0.area.minX > x.area.minX) }.count
        }
        let scelte = Dictionary(grouping: etichette, by: \.n).mapValues { copie in copie.max { (vicini($0), $0.area.maxY) < (vicini($1), $1.area.maxY) }!.area }
        let resto = parole.filter { p in !scelte.values.contains { $0 == p.area } }
        let scritte = resto.filter { $0.testo.contains { $0.isLetter } && $0.testo != "EUR" }
        return scelte.mapValues { a in
            let destra = scelte.values.filter { stessaRiga($0, a) && $0.minX > a.minX + 1 }.map(\.minX).min() ?? a.minX + misura * 32
            return resto.filter { p in
                p.area.midX >= a.minX - 1 && p.area.midX < destra - 1 && p.area.midY < a.maxY + misura * 0.3 && p.area.midY > a.maxY - misura * 2.7
                    // "già compresi nel punto 13": un numero attaccato a una parola è la descrizione della casella sotto
                    && !scritte.contains { abs($0.area.midY - p.area.midY) < misura * 0.5 && $0.area.minX - p.area.maxX < misura * 0.9 && p.area.minX - $0.area.maxX < misura * 0.9 }
            }.sorted { $0.area.minX < $1.area.minX }.map(\.testo).joined(separator: " ")
        }
    }

    /// "24.000,00", "24000,00", "24.000 00", "24.000 ,00", "365", "€ 12,50". Le parole ("giorno", "mese") si ignorano.
    static func importo(_ testo: String) -> Decimal? {
        let pezzi = testo.replacingOccurrences(of: " ,", with: ",").split(separator: " ").map(String.init).filter { $0.wholeMatch(of: #/-?[\d.,]*\d[\d.,]*/#) != nil }
        guard var s = pezzi.first(where: { $0.contains(",") }) ?? pezzi.first else { return nil }
        if !s.contains(","), pezzi.count == 2, pezzi[0] == s, pezzi[1].count == 2 { s += "," + pezzi[1] }   // centesimi in una casella a parte
        s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        guard let v = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")), v >= 0, v < 100_000_000 else { return nil }
        return v
    }

    /// Una cifra scritta a mano: sulle tastiere inglesi il punto separa i decimali ("2276.05"), sulla carta le migliaia ("24.000").
    static func scritto(_ testo: String) -> Decimal? {
        guard let punto = testo.lastIndex(of: "."), testo.lastIndex(of: ",").map({ $0 < punto }) ?? (testo[punto...].count < 4) else { return importo(testo) }
        return importo(testo.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: ".", with: ","))
    }
}
