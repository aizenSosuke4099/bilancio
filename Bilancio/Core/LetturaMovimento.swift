import Foundation

/// Ciò che la banca dice di un movimento, prima di classificarlo.
struct DatiMovimento {
    var descrizione: String
    var importo: Double
    /// Nome della controparte dato dalla banca (creditore o debitore), se c'è.
    var controparte: String? = nil
    var mcc: String? = nil
    var iban: String? = nil
    /// Codice dell'operazione: ISO 20022 ("PMNT-CCRD-POSD"), causale ABI ("W43-Pagamento Visa Debit") o parole ("CARD_PAYMENT").
    var codiceOperazione: String? = nil
    /// Tipo di esercente stampato sull'estratto di alcune carte ("Supermercato").
    var mestiere: String? = nil
    var data: Date? = nil
    /// La transazione com'è arrivata dalla banca (JSON), da conservare con il movimento.
    var originale: Data? = nil
}

extension DatiMovimento {
    /// Da un movimento già salvato, per classificarlo di nuovo.
    init(_ m: Movimento) {
        let t = m.datiBanca.flatMap { try? EnableBanking.Transazione($0) }
        // l'estratto di una carta diceva dove finisce il negozio e comincia la città: salvato resta solo il nome
        let negozio = m.origine == .estratto && m.conto?.tipo == .carta && !m.titolo.isEmpty && Classificatore.normalizza(m.descrizioneOriginale).hasPrefix(Classificatore.normalizza(m.titolo) + " ")
        self.init(descrizione: m.descrizioneOriginale, importo: Abbinamento.nelConto(m), controparte: t?.controparte ?? (negozio ? m.titolo : nil), mcc: m.mcc ?? Self.mcc(in: m.descrizioneOriginale), iban: m.ibanControparte,
                  codiceOperazione: m.codiceOperazione, data: m.data)
    }

    /// Solo data e importo.
    var muto: Bool { controparte == nil && codiceOperazione == nil && !descrizione.contains(where: \.isLetter) }

    /// C'è chi scrive il codice merceologico in fondo al testo ("PFM:MCC:<5499>"), e non nel suo campo.
    static func mcc(in testo: String) -> String? { testo.firstMatch(of: #/MCC:\s?<?(\d{4})\b/#).map { String($0.output.1) } }
}

/// Legge la descrizione di un movimento e ne ricava il nome pulito della controparte.
/// "PAGAMENTO POS 12/11 18:30 CARTA *1234 SUMUP *BAR DA GINO BOLOGNA ITA" → "Bar da Gino".
/// Le regole stanno in `Archivio/archivio-rumore.txt`; qui c'è solo l'ordine in cui si applicano (scritto in testa a quel file).
struct LetturaMovimento {
    /// Parole del nome ripulito, senza servizio, indirizzo, città, paese e forma societaria.
    let parole: [String]
    /// Parole della parte che contiene il nome, prima di ripulirla: qui si cercano i marchi.
    let base: [String]
    /// Parole di tutta la descrizione, senza date, codici e importi: qui si cercano le frasi della banca.
    let testo: [String]
    let bonifico: Bool
    /// Da quale campo viene il nome: il formato, e se prima c'era un intermediario ("SUMUP *"). Due nomi dello stesso campo sono tagliati alla stessa
    /// lunghezza: se uno è più lungo, l'altro è intero.
    let campo: String
    /// Soldi passati tra due persone con un'app: "Payment from Anna Bianchi", "BANCOMAT PAY DA …".
    let app: Bool
    /// Nel nome c'è un nome proprio ("Anna Bianchi"): è una persona, anche se il cognome è un marchio ("Zara Silvia").
    let nomeProprio: Bool

    /// Chi manda o riceve sembra una persona: 2-4 parole senza cifre, mestieri né forma societaria.
    var persona: Bool {
        nomeProprio || ((bonifico || app) && (2...4).contains(parole.count) && parole.allSatisfy { !$0.contains(where: \.isNumber) }
                        && !Rumore.haForma(base) && ArchivioEsercenti.mestiere(nome: parole, testo: parole) == nil)
    }

    private static let piccole: Set<String> = ["di", "da", "del", "della", "dei", "delle", "degli", "dello", "dal", "dalla", "d", "dell", "e", "il", "la", "le", "lo", "i", "gli", "l", "al", "alla", "ai", "agli", "all", "in", "nel", "sul", "per",
                                               "the", "of", "and", "und", "de"]
    private static let elise: Set<String> = ["l", "d", "dell", "all", "nell", "sull", "dall", "sant", "un"]
    private static let scritte = ["caffe": "caffè", "universita": "università", "citta": "città", "liberta": "libertà", "dottssa": "dott.ssa", "dr": "dr", "st": "st"]

    /// Nome da mostrare ("Bar da Gino", "Osteria dell'Angolo"), "" se non resta nulla.
    var nome: String {
        var s = "", prima = "", mostrate = parole.prefix(5)
        while mostrate.count > 1, parole.count > 5, Self.piccole.contains(mostrate.last!) { mostrate.removeLast() }   // non finisce con "e" o "di"
        for (i, p) in mostrate.enumerated() {
            if !s.isEmpty { s += Self.elise.contains(prima) && "aeiouh".contains(p.prefix(1)) ? "'" : " " }
            let scritta = Self.scritte[p] ?? (p.count > 1 && !p.contains(where: "aeiouy0123456789".contains) ? p.uppercased() : p)   // "PVH", "B&B" sono sigle
            s += i > 0 && i < mostrate.count - 1 && Self.piccole.contains(p) ? scritta : scritta.prefix(1).uppercased() + scritta.dropFirst()
            prima = p
        }
        return s
    }

    /// Nessuna banca scrive testi più lunghi: un file fatto apposta non deve bloccare l'app. In scalari, perché una lettera sola può portarsi
    /// dietro migliaia di accenti.
    private static func corto(_ s: String, _ n: Int) -> String { String(String.UnicodeScalarView(s.unicodeScalars.prefix(n))) }

    init(_ d: DatiMovimento) {
        let descrizione = Self.corto(d.descrizione, 400), controparte = d.controparte.map { Rumore.separaCifre(Self.corto($0, 200)) }
        let normale = Classificatore.normalizza(descrizione), codice = (d.codiceOperazione ?? "").uppercased()
        var pezzo = Rumore.estrai(Rumore.senzaDebitore(descrizione, normale: normale), uscita: d.importo < 0)
        if ["pag del", "storno del", "pagamento pos carta", "pagamento con carta carta", "pagamento internet carta"].contains(where: normale.hasPrefix) { pezzo.testo = Rumore.ricuci(pezzo.testo) }
        campo = "\(pezzo.formato)" + (descrizione.utf8.contains(UInt8(ascii: "*")) && descrizione.contains(#/[A-Za-z]\s*\*+\s*[A-Za-z]{2}/#) ? "*" : "")
        testo = Rumore.compatta(Classificatore.normalizza(Rumore.senzaCodici(descrizione)))
        func parti(_ s: String) -> [String] { Rumore.compatta(Classificatore.normalizza(s)) }
        let tenuto = parti(pezzo.testo)
        bonifico = ["CDT", "CRCT", "TRANSFER"].contains(where: codice.contains)
            || (testo + tenuto).contains { ["bonifico", "bonif", "bonifici", "postagiro", "disposizione", "ueberweisung", "uberweisung", "virement", "transferencia"].contains($0) }
            || ["beneficiario ", "ben ", "ordinante ", "ord ", "bon da ", "vs disp "].contains(where: normale.hasPrefix)
        // "Da Michele Napoli" è una pizzeria: "da" e "from" contano solo quando i soldi arrivano, "to" quando escono
        app = zip(testo, testo.dropFirst()).contains { $0 == "bancomat" && $1 == "pay" }
            || (["payment from ", "payment to ", "denaro ricevuto ", "denaro inviato "] + (d.importo > 0 ? ["da ", "from ", "transfer from ", "pagamento da ", "ricevuto da "] : ["to ", "transfer to "])).contains(where: normale.hasPrefix)
        // il nome dato dalla banca vale più della descrizione, se dice qualcosa
        let trasferimento = bonifico || app, daBanca = controparte.map { Rumore.ripulisci($0, trasferimento: trasferimento) } ?? []
        base = daBanca.isEmpty ? tenuto : parti(controparte!)
        parole = daBanca.isEmpty ? Rumore.ripulisci(pezzo.testo, citta: pezzo.citta, trasferimento: trasferimento) : daBanca
        nomeProprio = trasferimento && Rumore.persona(parole)?.count == parole.count && !Rumore.haForma(base)
    }
}

/// Le regole di `archivio-rumore.txt`: cosa togliere da una descrizione bancaria per arrivare al nome.
enum Rumore {
    /// Frasi di più parole, trovate a parole intere partendo dalla prima o dall'ultima.
    struct Frasi {
        private var perPrima: [String: [[String]]] = [:]
        private var perUltima: [String: [[String]]] = [:]

        init(_ frasi: [String]) {
            for f in Set(frasi) {
                let p = f.split(separator: " ").map(String.init)
                guard let prima = p.first, let ultima = p.last else { continue }
                perPrima[prima, default: []].append(p)
                perUltima[ultima, default: []].append(p)
            }
            for k in perPrima.keys { perPrima[k]!.sort { $0.count > $1.count } }
            for k in perUltima.keys { perUltima[k]!.sort { $0.count > $1.count } }
        }
        /// Quante parole occupa la frase più lunga che comincia in `i` (0 = nessuna).
        func lunghezza(_ t: [String], da i: Int) -> Int {
            guard i < t.count else { return 0 }
            return perPrima[t[i]]?.first { f in i + f.count <= t.count && Array(t[i..<(i + f.count)]) == f }?.count ?? 0
        }
        func inCoda(_ t: [String]) -> Int {
            guard let u = t.last else { return 0 }
            return perUltima[u]?.first { f in f.count < t.count && Array(t.suffix(f.count)) == f }?.count ?? 0
        }
        func senza(_ t: [String]) -> [String] {
            var r: [String] = [], i = 0
            while i < t.count {
                let n = lunghezza(t, da: i)
                if n > 0 { i += n } else { r.append(t[i]); i += 1 }
            }
            return r
        }
    }

    /// Tipo e contenuto di ogni riga, nell'ordine del file.
    private static let voci: [(tipo: String, testo: String)] = ArchivioEsercenti.righeSemplici("archivio-rumore").compactMap { riga in
        let campi = riga.components(separatedBy: " | ")
        return campi.count >= 2 ? (campi[0], campi[1]) : nil
    }
    private static func lista(_ tipo: String) -> [String] {
        voci.filter { $0.tipo == tipo }.flatMap { $0.testo.split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) } }
    }
    private static func espressione(_ s: String) -> NSRegularExpression { try! NSRegularExpression(pattern: s, options: .caseInsensitive) }

    /// Dove sta la città nel pezzo che contiene il nome: forse in fondo, di sicuro in fondo, o già tolta perché il formato la scrive a parte.
    enum Citta { case forse, inFondo, aParte }

    /// I formati noti: vale il primo che corrisponde. Nelle colonne gli spazi sono più d'uno.
    private static let formati = voci.filter { $0.tipo.hasPrefix("ESTRAI") }.map { ($0.tipo, espressione($0.testo.replacingOccurrences(of: " ", with: "\\s+"))) }
    /// "Deb: MARIO ROSSI" negli addebiti diretti: è chi paga, non un negozio.
    private static let debitore = espressione("\\b(?:DEBITORE|DEB|INTESTATARIO)\\b\\s*[.:]?\\s*.+?(?=\\s+(?:CREDITORE|CRED|CID|MANDATO|MAND|ID|RIF|CAUSALE|IMPORTO|DATA)\\b|$)")
    private static let daTogliere = voci.filter { $0.tipo == "TOGLI" }.map { espressione($0.testo) }
    /// "ENI08214", "03714ZOLA": un codice attaccato al nome. "Q8", "A2A" e "N26" restano interi.
    private static let cifreAttaccate = espressione("(?<=[A-Z]{2})(?=\\d{3,6}\\b)|(?<=\\d{3})(?=[A-Z]{3,})")
    private static let colonne = espressione("\\s{2,}")
    /// "s p a" → "spa", per prima parola.
    private static let unioni: [String: [([String], [String])]] = Dictionary(grouping: lista("COMPATTA").compactMap { u in
        let p = u.components(separatedBy: " = ").map { $0.split(separator: " ").map(String.init) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }.sorted { $0.0.count > $1.0.count }, by: { $0.0[0] })
    private static let servizio = Frasi(lista("SERVIZIO"))
    private static let testa = Set(lista("BORDO_TESTA")), coda = Set(lista("BORDO_CODA")).subtracting(["it", "com"])
    private static let forme = Frasi(lista("FORMA")), formeForti = Frasi(lista("FORMA_FORTE")), formeInTesta = Frasi(lista("FORMA_TESTA")), paesi = Frasi(lista("PAESE")), indirizzi = Frasi(lista("INDIRIZZO"))
    private static let province = Set(lista("PROVINCIA"))
    private static let citta = Frasi(lista("CITTA")), cittaAmbigue = Frasi(lista("CITTA_AMBIGUA")), comuni = (lista("CITTA") + lista("CITTA_AMBIGUA")).sorted()
    private static let sospese = Set(lista("SOSPESA")), generiche = Set(lista("GENERICA")), nonTitolari = Set(lista("NON_TITOLARE")), nomiPropri = Set(lista("NOME"))
    /// Troppo corti o comuni per toglierli senza l'asterisco: "Viva" e "Alma" possono essere negozi.
    private static let prefissiSoloConAsterisco: Set<String> = ["nyx", "curve", "sella", "sp", "st", "bt", "fs", "six", "sq", "iz", "wl", "wp", "alma", "viva", "clover", "toast", "polar", "mooney", "ideal", "eps", "amz", "pp"]
    private static let prefissi = Frasi(lista("PREFISSO").filter { !prefissiSoloConAsterisco.contains($0) })
    private static let asterisco: NSRegularExpression? = {
        let p = lista("PREFISSO").sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: " ", with: "[ ._]*") }
        return try? NSRegularExpression(pattern: "^\\s*(?:" + p.joined(separator: "|") + ")[ _-]*\\*+\\s*(?=.*[A-Za-z]{3})", options: .caseInsensitive)
    }()

    private static func togli(_ e: NSRegularExpression, da s: String, con r: String = " ", soloPrima: Bool = false) -> String {
        let tutto = NSRange(s.startIndex..., in: s)
        guard let m = e.firstMatch(in: s, range: tutto) else { return s }
        if soloPrima { return Range(m.range, in: s).map { s.replacingCharacters(in: $0, with: "") } ?? s }
        return e.stringByReplacingMatches(in: s, range: tutto, withTemplate: r)
    }

    static func senzaDebitore(_ s: String, normale: String) -> String {
        (normale.contains("deb") || normale.contains("intestatario")) && Classificatore.contiene(normale, ["sdd", "sepa dd", "addebito diretto", "rid"]) ? togli(debitore, da: s) : s
    }

    /// Nei formati noti il nome sta in un punto preciso: si tiene solo quello.
    static func estrai(_ s: String, uscita: Bool) -> (testo: String, citta: Citta, formato: Int) {
        for (i, (tipo, e)) in formati.enumerated() where uscita || tipo != "ESTRAI_USCITA" {
            guard let m = e.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { continue }
            let t = s[r].trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if m.numberOfRanges > 2, m.range(at: 2).location != NSNotFound { return (separaCifre(t), .aParte, i) }
            let (nome, citta) = tipo == "ESTRAI_ATTACCATA" ? staccaCitta(t) : primaColonna(t, tipo == "ESTRAI_CITTA" ? .inFondo : .forse)
            return (nome, citta, i)
        }
        let (nome, citta) = primaColonna(s, .forse)
        return (nome, citta, -1)
    }

    static func separaCifre(_ s: String) -> String { togli(cifreAttaccate, da: s) }

    /// Dove il testo è a colonne due o più spazi separano il nome dalla città: "LA PIADINERIA  MILANO". L'intermediario non è un nome ("PAYPAL  ROSSI").
    private static func primaColonna(_ s: String, _ citta: Citta) -> (testo: String, citta: Citta) {
        let pezzi = s.range(of: "  ") == nil ? [] : togli(colonne, da: senzaIntermediario(s), con: "\t").split(separator: "\t").map(String.init)
        // "BAR DA GINO SAN GIOVANNI  IT": lo spazio largo è dentro il campo della città, e separa solo il paese
        guard pezzi.count > 2 || (pezzi.count == 2 && pezzi[1].count > 3), let i = pezzi.firstIndex(where: { p in
            let t = servizio.senza(compatta(Classificatore.normalizza(p))).filter { !testa.contains($0) }
            return t.contains { $0.count > 1 && $0.contains(where: \.isLetter) } && prefissi.lunghezza(t, da: 0) < t.count
        }) else { return (separaCifre(s), citta) }
        return (separaCifre(pezzi[i]), i < pezzi.count - 1 ? .aParte : citta)
    }

    /// "BAR DEI PORTICI SNCBOLOGNA": la città (al massimo 13 caratteri) è attaccata all'ultima parola del nome.
    private static func staccaCitta(_ s: String) -> (testo: String, citta: Citta) {
        for n in stride(from: min(14, s.count - 3), through: 4, by: -1) {
            let c = Classificatore.normalizza(String(s.suffix(n)))
            if c.count > 3, s.suffix(n).first!.isLetter, è(città: c) || (n > 11 && cominciaUnaCitta(c)) { return (separaCifre(String(s.dropLast(n))), .aParte) }
        }
        return (separaCifre(s), .forse)
    }

    private static func è(città c: String) -> Bool {
        let p = c.split(separator: " ").map(String.init)
        return citta.lunghezza(p, da: 0) == p.count || cittaAmbigue.lunghezza(p, da: 0) == p.count
    }

    /// Il primo che comincia così, in un elenco in ordine alfabetico.
    static func primo(di elenco: [String], da s: String) -> String? {
        var a = 0, b = elenco.count
        while a < b { let m = (a + b) / 2; if elenco[m] < s { a = m + 1 } else { b = m } }
        return a < elenco.count && elenco[a].hasPrefix(s) ? elenco[a] : nil
    }
    /// Un nome tagliato ("sesto san gio", "casalecchio d") è l'inizio di quello di una città.
    private static func cominciaUnaCitta(_ s: String) -> Bool { primo(di: comuni, da: s) != nil }

    /// Accanto a un marchio non dice un altro negozio: "point", "self", una città, un numero, una forma societaria.
    static func generica(_ p: String) -> Bool {
        p.count < 3 || p.contains(where: \.isNumber) || generiche.contains(p) || testa.contains(p) || coda.contains(p) || paesi.lunghezza([p], da: 0) > 0 || forme.lunghezza([p], da: 0) > 0 || è(città: p)
    }
    /// Si trova attaccata a un marchio: "JUSTEATITALY", "VODAFONECARD".
    static func codaDiMarchio(_ p: String) -> Bool { generiche.contains(p) }

    /// Uno dei due nomi è l'altro tagliato a metà parola: "Osteria del Gatto Ne" (20 caratteri, il campo di una banca) e "Osteria del Gatto Nero".
    /// Il pezzo che resta deve essere corto e non essere una parola: "Bar Pasticceria Roma" e "Bar Pasticceria Romana" sono due posti.
    static func tagliato(_ a: LetturaMovimento, _ b: LetturaMovimento) -> Bool {
        let (corto, lungo) = a.nome.count < b.nome.count ? (a, b) : (b, a), n = corto.parole.count
        guard a.campo != b.campo, corto.campo.hasSuffix("*") || [20, 22, 25].contains(corto.nome.count), corto.nome.count > 17,
              let fine = corto.parole.last, fine.count < 6, lungo.parole.count >= n, lungo.parole.prefix(n - 1) == corto.parole.prefix(n - 1) else { return false }
        return lungo.parole[n - 1] != fine && lungo.parole[n - 1].hasPrefix(fine) && !fine.contains(where: \.isNumber)
            && (fine.count < 4 || !(ArchivioEsercenti.conosce(fine) || è(città: fine) || sospese.contains(fine) || nomiPropri.contains(fine)))
    }

    /// Solo parole della banca ("Bonifico istantaneo da voi disposto"): chi riceve non c'è.
    static func soloServizio(_ t: [String]) -> Bool { !t.isEmpty && servizio.senza(t).isEmpty }

    /// "ATB SPA BERGAMO" → "atb bergamo".
    static func senzaForme(_ t: [String]) -> [String] { formeForti.senza(t) }
    /// Una forma societaria nel testo: chi manda o riceve non è una persona.
    static func haForma(_ t: [String]) -> Bool { t.indices.contains { formeForti.lunghezza(t, da: $0) > 0 } }

    /// Toglie le code fisse che confondono le frasi ("COMM 0,74 SPESE 0,00" in ogni bonifico).
    static func senzaCodici(_ s: String) -> String { daTogliere.prefix(4).reduce(s) { togli($1, da: $0) } }

    /// "s p a" → "spa", "f cia" → "farmacia".
    static func compatta(_ normalizzata: String) -> [String] {
        var t = normalizzata.split(separator: " ").map(String.init), i = 0
        while i < t.count {
            if let u = unioni[t[i]]?.first(where: { t[i...].starts(with: $0.0) }) { t.replaceSubrange(i..<(i + u.0.count), with: u.1) }
            i += 1
        }
        return t
    }

    /// "FARM ACIA" → "FARMACIA": una banca va a capo a colonna fissa e spezza le parole. Si uniscono solo se insieme ne fanno una nota.
    static func ricuci(_ s: String) -> String {
        func nota(_ p: String) -> Bool { let p = Classificatore.normalizza(p); return ArchivioEsercenti.conosce(p) || generiche.contains(p) || è(città: p) || (p.count > 7 && cominciaUnaCitta(p)) }
        return s.split(separator: " ").map(String.init).reduce(into: [String]()) { r, p in
            if let u = r.last, u.count + p.count > 4, nota(u + p), !nota(u) || !nota(p) { r[r.count - 1] = u + p } else { r.append(p) }
        }.joined(separator: " ")
    }

    /// Le parole che all'inizio di `t` sono il nome di una persona, nell'ordine "Mario Rossi": "ROSSI MARIO affitto gennaio" → "mario rossi".
    /// Vale solo se c'è un nome proprio, e se la prima parola non è un mestiere ("IDRAULICO MARIO").
    static func persona(_ t: [String]) -> [String]? {
        guard t.count > 1, ArchivioEsercenti.mestiere(nome: [t[0]], testo: [t[0]]) == nil || nomiPropri.contains(t[0]) else { return nil }
        let particelle: Set<String> = ["de", "di", "del", "della", "dello", "dal", "dalla", "dall", "la", "lo", "li", "d", "van", "von", "el", "ben"]
        var i = 0
        func nomi() { while i < t.count, nomiPropri.contains(t[i]) { i += 1 } }
        func cognome() { while i < t.count - 1, particelle.contains(t[i]) { i += 1 }; i = min(i + 1, t.count) }
        nomi()
        if i > 0 {
            if i < t.count { cognome() }
            return i > 1 ? (i == 2 && nomiPropri.contains(t[1]) ? t.prefix(2).sorted() : Array(t.prefix(i))) : nil
        }
        cognome()
        let fine = i
        nomi()
        return i > fine && !["san", "santa", "santo", "sant"].contains(t[0]) ? Array(t[fine..<i] + t[..<fine]) : nil
    }

    private static let mesi: Set<String> = ["gennaio", "febbraio", "marzo", "aprile", "maggio", "giugno", "luglio", "agosto", "settembre", "ottobre", "novembre", "dicembre"]
    /// "S. Carlo" e "San Carlo" sono la stessa farmacia. Un nome che finisce in "a" di solito è di una santa.
    private static let santiInA: Set<String> = ["andrea", "luca", "nicola", "mattia", "elia", "barnaba", "battista"]

    private static func senzaIntermediario(_ s: String) -> String {
        guard let asterisco, s.utf8.contains(UInt8(ascii: "*")) else { return s }
        return (0..<3).reduce(s) { s, _ in togli(asterisco, da: s, con: "", soloPrima: true) }
    }

    /// `trasferimento`: da o verso una persona o un'azienda, non un acquisto con la carta.
    static func ripulisci(_ descrizione: String, citta dove: Citta = .forse, trasferimento: Bool = false) -> [String] {
        var s = senzaIntermediario(descrizione)
        for e in daTogliere {
            let n = togli(e, da: s)
            if n != s, n.range(of: "[A-Za-z]{2}", options: .regularExpression) != nil { s = n }   // meglio un nome sporco che nessun nome
        }
        // "TIM'S BURGER" non è di un santo
        var t = compatta(Classificatore.normalizza(s.contains("'") ? s.replacing(#/(?i)(\p{L})'s\b/#) { "\($0.output.1)s" } : s))
        // una preposizione con cui comincia tutto il testo è del nome: "DEL CORSO", "CON MOLLICA O SENZA"
        let iniziale = ["del", "con", "su", "per"].first { $0 == t.first }
        let senza = servizio.senza(t)
        if !senza.isEmpty { t = senza }
        func bordi() {
            while t.count > 1, dove != .aParte, testa.contains(t[0]), t[0] != iniziale { t.removeFirst() }
            while t.count > 1, coda.contains(t[t.count - 1]) { t.removeLast() }
        }
        bordi()
        if !t.isEmpty {
            let n = prefissi.lunghezza(t, da: 0)
            // "PAYPAL SARL ET CIE" è PayPal stesso: dopo l'intermediario deve restare un nome, non una forma societaria
            if n > 0, t.dropFirst(n).contains(where: { $0.count >= 3 && $0.contains(where: \.isLetter) && forme.lunghezza([$0], da: 0) == 0 }) { t.removeFirst(n) }
        }
        bordi()
        if trasferimento {
            while t.count > 1, ["da", "a", "ad", "di", "to", "from", "von", "an"].contains(t[0]) || titoli.contains(t[0]) { t.removeFirst() }
            // dopo il nome c'è la causale, che cambia ogni volta: "MARIO ROSSI cena di sabato"
            if let p = persona(t), p.count == t.count || formeForti.lunghezza(t, da: p.count) == 0 { return p }
        }
        let inTesta = formeInTesta.lunghezza(t, da: 0)
        if inTesta > 0, inTesta < t.count { t.removeFirst(inTesta) }
        // il nome finisce alla forma societaria ("BAR SPORT SNC DI ROSSI & C") o a quello del farmacista ("FARMACIA BONETTI DR. L")
        var conSoci = false, numeroSuo = false
        for i in t.indices.dropFirst().reversed() {
            let n = formeForti.lunghezza(t, da: i), nome = Array(t[..<i])
            guard n > 0 || titoli.contains(t[i]), nome.contains(where: { $0.count > 2 && !sospese.contains($0) }) else { continue }
            conSoci = conSoci || ["snc", "sas"].contains(t[i])
            numeroSuo = numeroSuo || (n > 0 && nome.last!.allSatisfy(\.isNumber))   // "MGR 2000 SRL" si chiama così, "PENNY SRL 412" è il negozio 412
            // "CASEIFICIO SOC COOP RIO TORTO": il nome vero viene dopo; "METANO AUTO SRL FERRARA" invece è già intero
            if !ArchivioEsercenti.èSoloMestiere(nome) || (nome.count > 1 && è(città: t[(i + n)...].joined(separator: " "))) { t = nome } else { t.removeSubrange(i..<(i + n)) }
        }
        // si taglia dall'indirizzo in poi, se prima resta un nome che non sia solo un mestiere ("BAR VIA VENETO" resta intero)
        for i in t.indices.dropFirst() {
            let n = indirizzi.lunghezza(t, da: i)
            guard n > 0, i + n < t.count else { continue }
            var nome = Array(t[..<i])
            while nome.count > 1, coda.contains(nome[nome.count - 1]) { nome.removeLast() }   // "CAFFE DEL | CORSO MILANO"
            if !ArchivioEsercenti.èSoloMestiere(nome), !nome.allSatisfy(coda.contains) { t = nome; break }   // "DEL CORSO VIA ROMA" non si chiama "Del"
        }
        // "TRE S SNC" e "BOSCHI S REGGIO" (parola troncata) non sono santi
        for i in t.indices.dropLast() where t[i] == "s" && t[i + 1].count > 2 && forme.lunghezza(t, da: i + 1) == 0
            && (nomiPropri.contains(t[i + 1]) || (citta.lunghezza(t, da: i + 1) == 0 && cittaAmbigue.lunghezza(t, da: i + 1) == 0)) { t[i] = santo(t[i + 1]) }
        // la città c'è di sicuro, perché lo dice il formato o perché dopo c'è la sigla del paese: "TRATTORIA DA PIERO DI BOLOGNA ITA" è un nome tagliato
        var certa = dove == .inFondo
        /// Tolte le ultime `n` parole resta un nome. "BAR ROMA FIRENZE" è il Bar Roma, a Firenze: un nome che dice solo "Bar" non dice quale.
        /// "Comune di Ancona" e "Bella Napoli" sono interi, e in un bonifico "Luca Messina" è una persona.
        func resta(senza n: Int, città: Bool = false) -> Bool {
            var nome = Array(t.dropLast(n))
            if città, certa { while let u = nome.last, coda.contains(u) { nome.removeLast() } }
            guard let ultima = nome.last else { return false }
            return !ArchivioEsercenti.èSoloMestiere(nome) && ((città && certa) || !sospese.contains(ultima)) && !(trasferimento && nome.count < 2)
        }
        /// Quante parole in fondo sono una città: la più lunga che lascia un nome ("BAR LA ROCCA SAN GIOVANNI" non è a Rocca San Giovanni). Se il formato
        /// dice che c'è, vale anche una parola comune ("CHIARI", "CENTO") o un nome tagliato.
        func cittaInFondo(_ sicura: Bool) -> Int {
            (1..<max(1, min(7, t.count))).last { k in
                let i = t.count - k
                func tagliata() -> Bool { let c = t[i...].joined(separator: " "); return k < 5 && c.count > 8 && cominciaUnaCitta(c) }
                return (citta.lunghezza(t, da: i) == k || (sicura && (cittaAmbigue.lunghezza(t, da: i) == k || tagliata()))) && resta(senza: k, città: true)
            } ?? 0
        }
        var sicura = dove == .inFondo, tolta: [String] = []
        for _ in 0..<12 {
            let prima = t
            var n = paesi.inCoda(t)
            let sigla = n > 0 && t[t.count - 1].count < 4
            if n > 0, sigla ? dove != .aParte && tolta.isEmpty : resta(senza: n) { t.removeLast(n); certa = certa || sigla; sicura = sicura || dove != .aParte }   // "BAR ITALIA" non è un bar in Italia
            if sicura, tolta.isEmpty, t.count > 1, province.contains(t[t.count - 1]) { t.removeLast() }
            n = dove == .aParte ? 0 : cittaInFondo(sicura)
            if n > 0, tolta.isEmpty || tolta == Array(t.suffix(n)) { tolta = Array(t.suffix(n)); t.removeLast(n) }   // una sola, o la stessa due volte
            n = forme.inCoda(t)
            if n > 0 { conSoci = conSoci || !Set(t.suffix(n)).isDisjoint(with: ["snc", "sas", "c"]); t.removeLast(n) }
            // numero del negozio, o parola troncata ("FRATELLI BOSCHI S"); "Pizzeria Vesuvio 2", "H&M", "Farmacia comunale 112" e "Condominio via Verdi 108"
            // restano interi
            if t.count > 1, t[t.count - 1].allSatisfy(\.isNumber) ? t[t.count - 1].count > 2 && !numeroSuo && resta(senza: 1) && t[0] != "condominio"
                : t[t.count - 1].count == 1 && t[t.count - 2].count > 2 && t.joined(separator: " ").count > 16 { t.removeLast() }   // "TRE B" è troppo corto per essere tagliato
            // "affitto gennaio" e "affitto febbraio" sono la stessa spesa; "8 marzo" e "XX settembre" sono nomi
            if t.count > 1, mesi.contains(t[t.count - 1]), t[t.count - 2].wholeMatch(of: #/\d+|[ivx]+/#) == nil { t.removeLast() }
            bordi()
            if t == prima { break }
        }
        // "BAR CENTRALE DI NERI P", "KROMAX DI ROSSI MARIO SNC": dopo il nome c'è il titolare, che non tutte le banche scrivono
        if let i = t.lastIndex(of: "di"), (1...3).contains(t.count - i - 1), !ArchivioEsercenti.èSoloMestiere(t), !sospese.contains(t[max(i - 1, 0)]), !nonTitolari.contains(t[i + 1]) {
            let nome = Array(t[..<i])
            if !ArchivioEsercenti.èSoloMestiere(nome), conSoci || ArchivioEsercenti.mestiere(nome: nome, testo: nome) != nil { t = nome }
        }
        if t.first == "www", t.count > 1 { t.removeFirst() }
        if t.count > 1, ["it", "com", "net", "eu", "org"].contains(t[t.count - 1]) { t.removeLast() }
        return t
    }

    private static let titoli: Set<String> = ["dr", "dott", "dottssa", "dottor", "dottoressa", "prof"]

    /// Come si legge "S." davanti a un nome: "S. Carlo" e "San Carlo", "S. Anna" e "Sant'Anna" sono la stessa farmacia.
    private static func santo(_ nome: String) -> String {
        if "aeiou".contains(nome.prefix(1)) { return "sant" }
        if nome.hasPrefix("st") || nome.hasPrefix("sp") { return "santo" }
        return nome == "croce" || (nome.hasSuffix("a") && !santiInA.contains(nome)) ? "santa" : "san"
    }

    #if DEBUG
    /// Ogni formato dell'archivio ha accanto un esempio: lo deve leggere lui, non uno scritto prima.
    static func autoverifica() {
        for vuota in ["", " ", "*", "SPA", "S", "DI", "***  ***", "ASD", "POS-", "🍕", "IT", "di di di"] { _ = LetturaMovimento(DatiMovimento(descrizione: vuota, importo: -1, controparte: vuota)).nome }
        // tempo di processore, non dell'orologio: il Mac può essere occupato con altro
        for enorme in ["PAGAMENTO POS " + String(repeating: "A ", count: 50_000) + String(repeating: " ", count: 100_000) + "ITA", "BAR A" + String(repeating: "\u{301}", count: 200_000)] {
            let inizio = clock()
            _ = LetturaMovimento(DatiMovimento(descrizione: enorme, importo: -1, controparte: enorme)).nome
            precondition(Double(clock() - inizio) / Double(CLOCKS_PER_SEC) < 0.5, "un testo enorme blocca la lettura")
        }
        let righe = ArchivioEsercenti.righeSemplici("archivio-rumore").filter { $0.hasPrefix("ESTRAI") }.map { $0.components(separatedBy: " | ") }
        precondition(righe.count == formati.count && righe.count > 50, "formati: \(righe.count)")
        for (i, r) in righe.enumerated() {
            guard r.count > 2 else { preconditionFailure("formato senza esempio: \(r)") }
            for esempio in r[2].components(separatedBy: "; ") {
                let preso = formati.firstIndex { ($0.0 != "ESTRAI_USCITA" || r[0] == "ESTRAI_USCITA") && $0.1.firstMatch(in: esempio, range: NSRange(esempio.startIndex..., in: esempio)) != nil }
                precondition(preso == i, "\(esempio): lo legge il formato \(preso.map { righe[$0][1] } ?? "—") invece di \(r[1])")
                // una descrizione può arrivare tagliata in qualunque punto
                for n in stride(from: 0, to: esempio.count, by: 3) { _ = LetturaMovimento(DatiMovimento(descrizione: String(esempio.prefix(n)), importo: n % 2 == 0 ? 1 : -1)) }
            }
        }
        // pezzi messi insieme a caso, sempre gli stessi: qualunque cosa scriva una banca non deve far chiudere l'app
        let pezzi = ["BAR", "PASTICCERIA", "FARMACIA", "OSTERIA", "SNC", "SRL", "S.P.A.", "SOC COOP", "& C.", "DI", "DEL", "PRESSO", "*", "***", "SUMUP *", "PAYPAL", "ROMA", "SESTO SAN GIO", "PRATO", "ITA", "IT", "MI", "1234", "2",
                     "12/11 18:30", "CARTA *1234", "PAGAMENTO POS", "BONIFICO A FAVORE DI", "DA", "ROSSI", "MARIO", "DR.", "S.", "S", "  ", "🍕", "È", "e\u{301}\u{301}", "ß", "İ", "\u{200B}", "\t", "'", "-", "N.", "WWW.", ".IT", "VIA", "GENNAIO"]
        var stato: UInt64 = 1
        func caso(_ n: Int) -> Int { stato = stato &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(stato >> 33) % n }
        func testo() -> String { (0...caso(7)).map { _ in pezzi[caso(pezzi.count)] }.joined(separator: caso(4) == 0 ? "" : " ") }
        for _ in 0..<1_500 { _ = LetturaMovimento(DatiMovimento(descrizione: testo(), importo: caso(2) == 0 ? 1 : -1, controparte: caso(3) == 0 ? testo() : nil)).nome }
    }
    #endif
}
