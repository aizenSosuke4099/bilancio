import Foundation
import SwiftData

// Riconosce la stessa transazione da una lettura all'altra. Le banche a volte cambiano, tolgono o ripetono i riferimenti: giorno
// contabile, segno e importo invece non cambiano mai. Per questo non si guarda un movimento alla volta: si confronta tutta la lettura
// con tutti quelli già salvati degli stessi giorni, e ogni salvato vale una volta sola (due caffè uguali restano due).

/// Un movimento come serve per riconoscerlo.
struct Impronta: Hashable, Codable {
    var riferimento: String?
    /// Giorno contabile, contato dal 1° gennaio 2000.
    var giorno: Int
    /// Con segno.
    var centesimi: Int
    var testo: String
    var data: Date { Self.inizio.aggiungendo(giorni: giorno) }

    init(riferimento: String?, giorno: Date, importo: Double, testo: String) {
        self.riferimento = riferimento.flatMap { $0.isEmpty ? nil : $0 }
        self.giorno = Abbinamento.giorni(da: Self.inizio, a: giorno)
        centesimi = Int(exactly: (importo * 100).rounded()) ?? 0   // un numero assurdo non deve chiudere l'app
        self.testo = Classificatore.normalizza(testo)
    }

    init(_ t: EnableBanking.Transazione) {
        self.init(riferimento: t.entry_reference, giorno: t.contabile ?? .distantPast, importo: t.importoConSegno, testo: t.descrizione)
    }

    /// Dai dati originali della banca, o dalla riga del file, se ci sono: l'utente può aver corretto giorno, importo e nome.
    init(_ m: Movimento) {
        if let t = m.datiBanca.flatMap({ try? EnableBanking.Transazione($0) }) { self.init(t) }
        else { self.init(riferimento: Riconoscimento.dellaPrimaVersione(m) ? m.idEsterno : nil, giorno: ImportEstratto.giorno(di: m) ?? m.data, importo: Abbinamento.nelConto(m), testo: m.descrizioneOriginale) }
    }

    private static let inizio = inizioAnno(2000)
}

enum Riconoscimento {

    /// Per ogni movimento letto, l'indice di quello già salvato (nil = nuovo). L'importo è sempre lo stesso, poi:
    /// 1. stesso giorno e testo, prima se anche il riferimento è uguale: un riferimento che è solo una posizione nel giorno, slittando, può
    ///    finire su un altro negozio con la stessa cifra;
    /// 2. stesso riferimento, a non più di 5 giorni: la banca può correggere il giorno, e un affitto può ripetere ogni mese lo stesso riferimento;
    /// 3. tra i rimasti stesso giorno (testo e riferimento nuovi: un altro consenso), a cominciare da chi nomina lo stesso negozio.
    static func abbina(letti: [Impronta], salvati: [Impronta]) -> [Int?] {
        let perImporto = Dictionary(grouping: salvati.indices) { salvati[$0].centesimi }
        var esito = [Int?](repeating: nil, count: letti.count), usati: Set<Int> = []
        func passa(_ uguali: (Impronta, Impronta) -> Bool) {
            for (i, l) in letti.enumerated() where esito[i] == nil {
                guard let j = perImporto[l.centesimi]?.first(where: { !usati.contains($0) && uguali(l, salvati[$0]) }) else { continue }
                esito[i] = j
                usati.insert(j)
            }
        }
        passa { $0.riferimento != nil && $0.riferimento == $1.riferimento && $0.giorno == $1.giorno && $0.testo == $1.testo }
        passa { $0.giorno == $1.giorno && $0.testo == $1.testo }
        passa { $0.riferimento != nil && $0.riferimento == $1.riferimento && $0.giorno == $1.giorno }
        passa { $0.riferimento != nil && $0.riferimento == $1.riferimento && abs($0.giorno - $1.giorno) <= 5 }
        func parole(_ i: Impronta) -> Set<Substring> { Set(i.testo.split(separator: " ").filter { $0.count > 2 && !$0.allSatisfy(\.isNumber) }) }
        var coppie: [(letto: Int, salvato: Int, comuni: Int)] = []
        for (i, l) in letti.enumerated() where esito[i] == nil {
            for j in perImporto[l.centesimi] ?? [] where !usati.contains(j) && salvati[j].giorno == l.giorno { coppie.append((i, j, parole(l).intersection(parole(salvati[j])).count)) }
        }
        for c in coppie.sorted(by: { (-$0.comuni, $0.letto, $0.salvato) < (-$1.comuni, $1.letto, $1.salvato) }) where esito[c.letto] == nil && !usati.contains(c.salvato) {
            esito[c.letto] = c.salvato
            usati.insert(c.salvato)
        }
        return esito
    }

    /// Le transazioni da registrare: contabilizzate, con un importo, senza le righe doppie della stessa operazione. Dalla più vecchia, contando quando è
    /// successa: di due caffè uguali registrati insieme il primo addebito è del primo pagamento.
    static func daRegistrare(_ lette: [EnableBanking.Transazione]) -> [EnableBanking.Transazione] {
        struct Giorno: Hashable { let giorno: String?; let importo: Double }
        func chiave(_ t: EnableBanking.Transazione) -> Giorno { Giorno(giorno: t.booking_date, importo: t.importoConSegno) }
        let buone = lette.filter { ($0.status == nil || $0.status == "BOOK") && $0.contabile != nil && $0.importoConSegno.centesimi != 0 }
        // qualche banca manda due righe per ogni acquisto: quella della carta (CCRD) e la gemella dell'esercente (MCRD)
        var gemelle = Dictionary(buone.filter { ($0.codiceOperazione ?? "").contains("CCRD") }.map { (chiave($0), 1) }, uniquingKeysWith: +)
        return buone.filter { t in
            guard (t.codiceOperazione ?? "").contains("MCRD"), let n = gemelle[chiave(t)], n > 0 else { return true }
            gemelle[chiave(t)] = n - 1
            return false
        }
        .map { (quando: $0.data ?? .distantPast, giorno: $0.contabile ?? .distantPast, t: $0) }.sorted { ($0.quando, $0.giorno) < ($1.quando, $1.giorno) }.map(\.t)
    }

    // MARK: Da quale conto arriva un movimento

    /// Gli id dei movimenti della banca cominciano così: riferimento e giorno valgono solo dentro un conto. Solo un'impronta: l'IBAN non
    /// deve comparire negli id.
    private static func prefisso(_ chiave: String) -> String { "eb:" + ParserEstratto.impronta(chiave) + ":" }

    /// Tutti i modi in cui la banca ha indicato questo conto nel tempo (cambiando nome può cambiare l'impronta principale).
    static func prefissi(_ conto: Conto) -> [String] {
        let chiavi = [conto.ebImpronta, conto.iban].compactMap { $0 } + conto.ebImpronte
        return (chiavi.isEmpty ? [conto.nome] : chiavi).map(prefisso)
    }

    /// Senza numero né impronta un conto si riconosce dal nome. Prima che si chiami in un altro modo, o che la banca gli dia i suoi, il nome diventa
    /// un'impronta: se no ciò che l'utente ne ha eliminato tornerebbe.
    static func ricordaNome(_ c: Conto) {
        if !c.nome.isEmpty, c.ebImpronta == nil, c.iban == nil, c.ebImpronte.isEmpty { c.ebImpronte = [c.nome] }
    }

    static func idEsterno(_ i: Impronta, conto: Conto) -> String {
        prefissi(conto)[0] + (i.riferimento ?? ParserEstratto.impronta(i.testo + "|\(i.centesimi)")) + "@\(i.giorno)"
    }

    /// I movimenti già arrivati da questo conto della banca nei giorni di una lettura. Conta da dove sono arrivati, non dove l'utente li ha
    /// spostati poi.
    static func salvati(_ conto: Conto, da: Date, a: Date, in context: ModelContext) -> [Movimento] {
        // `data` è il giorno dell'acquisto, fino a 15 giorni prima di quello contabile
        arrivati(da: conto, tra: Contabilita.movimenti(da: da.aggiungendo(giorni: -21), a: a.aggiungendo(giorni: 7), in: context))
    }

    /// Quelli a cui l'utente ha cambiato data, finiti fuori da quei giorni: sono nati da allora in poi, e si riconoscono da ciò che aveva detto la
    /// banca. Si cercano solo se la lettura porta qualcosa di nuovo.
    static func spostati(_ conto: Conto, da: Date, a: Date, in context: ModelContext) -> [Movimento] {
        let inizio = da.aggiungendo(giorni: -21), fine = a.aggiungendo(giorni: 7)
        return arrivati(da: conto, tra: (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.creatoIl >= inizio && ($0.data < inizio || $0.data >= fine) && $0.idEsterno != nil }))) ?? [])
    }

    private static func arrivati(da conto: Conto, tra movimenti: [Movimento]) -> [Movimento] {
        let prefissi = prefissi(conto)
        return movimenti.filter { m in (m.datiBanca != nil && prefissi.contains { (m.idEsterno ?? "").hasPrefix($0) }) || (m.conto === conto && dellaPrimaVersione(m)) }
    }

    /// Arrivato dalla banca con la prima versione dell'app, che ne salvava solo un id: quello della banca, senza dire di quale conto. Senza
    /// riconoscerli, la prima lettura dopo l'aggiornamento li riscriverebbe tutti.
    static func dellaPrimaVersione(_ m: Movimento) -> Bool {
        guard let id = m.idEsterno, m.datiBanca == nil, !Abbinamento.creataDallApp(m) else { return false }
        return !["file:", Abbinamento.prefissoCambio].contains { id.hasPrefix($0) }
    }
}

// MARK: - Movimenti eliminati

/// Un movimento della banca o di un estratto che l'utente ha eliminato: la banca lo rimanda a ogni lettura e non deve ricomparire,
/// nemmeno se gli cambia il riferimento.
struct Eliminato: Hashable, Codable {
    /// Uno dei `Riconoscimento.prefissi` del conto.
    var conto: String
    var impronta: Impronta
}

enum Eliminati {
    /// La prima versione dell'app ricordava solo gli id, e tra le preferenze, che si leggono anche a telefono bloccato.
    static func spostaVecchi() {
        let memoria = UserDefaults.standard, chiave = "banche.idEliminati"
        guard let vecchi = memoria.stringArray(forKey: chiave), (try? Sincronizzazione.salvaEliminati(Sincronizzazione.eliminati.union(vecchi), in: Persistenza.cartella)) != nil else { return }
        memoria.removeObject(forKey: chiave)
    }

    /// Un id di allora (anche da una copia di allora) diventa un `Eliminato` appena la banca rimanda quel movimento.
    static func riconosciVecchi(_ lette: [EnableBanking.Transazione], di conto: Conto) {
        let vecchi = Sincronizzazione.eliminati.filter { !$0.hasPrefix("{") }
        guard !vecchi.isEmpty else { return }
        for t in lette {
            let j = (try? JSONSerialization.jsonObject(with: t.originale)) as? [String: Any]
            let suoi = [j?["transaction_id"] as? String, t.entry_reference, t.contabile.map { "eb:" + ParserEstratto.impronta(data: $0, importo: t.importoConSegno, descrizione: t.descrizione) }]
            guard let id = suoi.compactMap({ $0 }).first(where: vecchi.contains) else { continue }
            Sincronizzazione.eliminati.remove(id)
            ricorda(Impronta(t), da: Riconoscimento.prefissi(conto)[0])
        }
    }

    static func aggiungi(_ m: Movimento) {
        guard let conto = m.conto, let id = m.idEsterno else { return }
        // un movimento della banca, o di un estratto, spostato a mano su un altro conto resta di quello da cui è arrivato
        let da = id.hasPrefix("eb:") ? id.split(separator: ":").prefix(2).joined(separator: ":") + ":" : Riconoscimento.prefissi(ImportEstratto.conto(da: m) ?? conto)[0]
        var impronta = Impronta(m)
        // della riga di un estratto resta l'identificativo: l'utente può averne corretto data e importo prima di eliminarla
        if m.datiBanca == nil || id.hasPrefix("file:") { impronta.riferimento = ImportEstratto.identificativo(id) }
        ricorda(impronta, da: da)
    }

    private static func ricorda(_ impronta: Impronta, da conto: String) {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        guard let d = try? e.encode(Eliminato(conto: conto, impronta: impronta)) else { return }
        Sincronizzazione.eliminati.insert(String(decoding: d, as: UTF8.self))
    }

    static func di(_ conto: Conto) -> [Impronta] {
        let prefissi = Set(Riconoscimento.prefissi(conto))
        return Sincronizzazione.eliminati.compactMap { try? JSONDecoder().decode(Eliminato.self, from: Data($0.utf8)) }.filter { prefissi.contains($0.conto) }.map(\.impronta)
    }
}

#if DEBUG
extension Riconoscimento {
    static func autoverifica() {
        func m(_ r: String?, _ c: Int, _ t: String = "bar", _ g: Int = 100) -> Impronta {
            Impronta(riferimento: r, giorno: inizioAnno(2000).aggiungendo(giorni: g), importo: Double(c) / 100, testo: t)
        }
        func nuovi(_ nome: String, salvati: [Impronta], letti: [Impronta], _ attesi: Int) {
            let e = abbina(letti: letti, salvati: salvati), usati = e.compactMap { $0 }
            precondition(e.filter { $0 == nil }.count == attesi && Set(usati).count == usati.count, "\(nome): \(e)")
        }
        nuovi("stessa lettura ripetuta", salvati: [m("a", -120), m("b", -900, "enel")], letti: [m("a", -120), m("b", -900, "enel")], 0)
        nuovi("riferimenti cambiati a ogni lettura", salvati: [m("a", -120), m("b", -900, "enel")], letti: [m("x", -120), m("y", -900, "enel")], 0)
        nuovi("riferimento arrivato il giorno dopo", salvati: [m(nil, -120)], letti: [m("2026-12-04.5", -120)], 0)
        nuovi("riferimento sparito", salvati: [m("2026-12-04.5", -120)], letti: [m(nil, -120)], 0)
        nuovi("due caffè uguali, il secondo arriva dopo", salvati: [m("a", -120)], letti: [m("a", -120), m("b", -120)], 1)
        nuovi("due caffè uguali senza riferimenti", salvati: [], letti: [m(nil, -120), m(nil, -120)], 2)
        nuovi("gli stessi due caffè riletti", salvati: [m(nil, -120), m(nil, -120)], letti: [m(nil, -120), m(nil, -120)], 0)
        nuovi("riferimento a posizione che slitta", salvati: [m("d-0", -120), m("d-1", -900, "enel")], letti: [m("d-0", -500, "q8"), m("d-1", -120), m("d-2", -900, "enel")], 1)
        nuovi("stesso riferimento, importo diverso", salvati: [m("a", -120)], letti: [m("a", -777, "altro")], 1)
        nuovi("la banca corregge il giorno", salvati: [m("a", -120, "bar", 100)], letti: [m("a", -120, "bar", 102)], 0)
        nuovi("affitto di due mesi con lo stesso riferimento", salvati: [m("affitto", -70_000, "affitto", 70)], letti: [m("affitto", -70_000, "affitto", 70), m("affitto", -70_000, "affitto", 100)], 1)
        // stessa cifra e stesso giorno in due negozi: ognuno ritrova il suo, anche coi riferimenti slittati o i testi riscritti
        let cartoleria = m("d-3", -1250, "pos cartoleria arcobaleno"), farmacia = m("d-4", -1250, "pos farmacia ponte")
        precondition(abbina(letti: [m("d-4", -1250, "pos cartoleria arcobaleno"), m("d-5", -1250, "pos farmacia ponte")], salvati: [cartoleria, farmacia]) == [0, 1], "riferimenti slittati incrociati")
        precondition(abbina(letti: [m("x", -1250, "farmacia ponte srl carta n 12"), m("y", -1250, "cartoleria arcobaleno snc carta n 12")], salvati: [cartoleria, farmacia]) == [1, 0], "testi riscritti incrociati")
        nuovi("testo ritoccato dalla banca", salvati: [m("a", -120, "pagamento bar")], letti: [m("z", -120, "bar roma")], 0)
        print("Riconoscimento.autoverifica OK")
    }
}
#endif
