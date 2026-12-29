import Foundation
import SwiftData

extension Date {
    /// "Mercoledì 23 dicembre", o "23 dicembre 2025" se l'anno non è quello in corso.
    var titoloGiorno: String {
        let testo = formatted(anno == Date().anno ? Date.stile.weekday(.wide).day().month(.wide) : Date.stile.day().month(.wide).year())
        return testo.prefix(1).uppercased() + testo.dropFirst()
    }
}

/// Ciò che si mostra di un movimento in un elenco, copiato dal database: la riga resta valida anche se il movimento viene eliminato
/// mentre la pagina è aperta.
struct VoceMovimento: Identifiable {
    let id: PersistentIdentifier
    let data: Date
    let titolo: String
    /// Sottocategoria, altrimenti categoria, altrimenti il tipo; se il conto è in franchi o dollari anche la cifra che dice la banca.
    private(set) var dettaglio: String
    let icona: String
    let coloreHex: String
    let tipo: TipoMovimento
    /// Soldi usciti (negativo) o entrati, come li vede la banca.
    let intero: Double
    /// Quanto conta qui, con lo stesso segno: la parte propria di una spesa divisa, o la parte di uno scontrino in una categoria.
    var importo: Double
    let conScontrino: Bool
    let inContanti: Bool
    /// Pagato con carta, l'addebito della banca non è ancora arrivato.
    let attendeBanca: Bool

    /// `quota`: solo la parte che interessa, positiva come le spese.
    init(_ m: Movimento, quota: Double? = nil) {
        id = m.persistentModelID
        data = m.data
        tipo = m.tipo
        titolo = m.titolo.isEmpty ? m.tipo.etichetta : m.titolo
        let categoria = m.categoria
        switch m.tipo {
        case .giroconto:
            dettaglio = m.rimborsoDi == nil ? m.tipo.etichetta : String(localized: "Rimborso spesa divisa")
            icona = "arrow.left.arrow.right"
        case .investimento:
            dettaglio = m.tipo.etichetta
            icona = "chart.line.uptrend.xyaxis"
        case .spesa, .entrata:
            dettaglio = m.sottocategoria.isEmpty ? (categoria?.nome ?? String(localized: "Senza categoria")) : Tassonomia.mostra(m.sottocategoria)
            icona = categoria?.icona ?? "questionmark"
        }
        if let o = m.importoOriginale, let v = m.valutaOriginale { dettaglio += ", " + abs(o).valuta(v) }
        coloreHex = categoria?.coloreHex ?? "#8E8E93"
        intero = m.importo
        importo = quota.map { -$0 } ?? (m.tipo == .spesa ? m.impatto : m.importo)
        conScontrino = m.scontrino != nil
        inContanti = m.conto?.tipo == .contanti
        attendeBanca = m.daConfermare && (m.origine == .applePay || Abbinamento.attendeBanca(m))
    }

    /// La riga mostra solo una parte del movimento ("5,20 € di 85,00 €").
    var parziale: Bool { abs(importo - intero) >= 0.005 }
}

/// Un movimento di un elenco con ciò che serve a filtrarlo: filtri e ricerca lavorano su queste copie, senza tornare al database.
struct RigaElenco {
    let voce: VoceMovimento
    /// Il movimento intero visto come una spesa (le entrate hanno il segno meno): così `AmbitoSpese.comprende` vale anche qui.
    let intero: Spesa
    /// Testo in cui cercare, già normalizzato.
    let testo: String

    init(_ m: Movimento) {
        voce = VoceMovimento(m)
        intero = Spesa(movimento: voce.id, data: m.data, importo: -m.importo, esercente: m.titolo, categoria: m.categoria?.persistentModelID, sottocategoria: m.sottocategoria, conto: m.conto?.persistentModelID)
        testo = Classificatore.normalizza("\(m.titolo) \(m.descrizioneOriginale) \(m.nota) \(m.categoria?.nome ?? "") \(voce.dettaglio) \(abs(m.importo).euro)")
    }
}

/// Un elenco filtrato e diviso per giorno, coi totali di ciò che si vede.
struct ElencoPerGiorno {
    struct Giorno: Identifiable {
        let id: Date
        var voci: [VoceMovimento]
    }
    private(set) var giorni: [Giorno] = []
    private(set) var numero = 0
    private(set) var totali = Contabilita.Totali()

    init() {}

    /// Quanto conta ogni movimento in una categoria (o sottocategoria, o esercente): di uno scontrino diviso solo la sua parte.
    /// nil se non c'è nessuno di questi filtri. Le entrate non si dividono: contano intere, se si chiedono.
    static func quote(_ ambito: AmbitoSpese, spese: [Spesa], righe: [RigaElenco], conEntrate: Bool) -> [PersistentIdentifier: Double]? {
        guard ambito.categoria != nil || ambito.senzaCategoria || ambito.sottocategoria != nil || ambito.esercente != nil else { return nil }
        var quote: [PersistentIdentifier: Double] = [:]
        for s in spese where ambito.comprende(s) { quote[s.movimento, default: 0] += s.importo }
        if conEntrate { for r in righe where r.voce.tipo == .entrata && ambito.comprende(r.intero) { quote[r.voce.id] = r.intero.importo } }
        return quote
    }

    /// `quote`: con un filtro di categoria restano solo i movimenti che ne hanno una parte, e conta quella.
    init(_ righe: [RigaElenco], tipo: TipoMovimento? = nil, conto: PersistentIdentifier? = nil, quote: [PersistentIdentifier: Double]? = nil, ricerca: String = "") {
        let parole = ricerca.split(separator: " ").map { Classificatore.normalizza(String($0)) }   // "bar 5,20": tutte, in qualunque ordine
        for r in righe {
            guard tipo == nil || r.voce.tipo == tipo, conto == nil || r.intero.conto == conto, parole.allSatisfy({ $0.isEmpty || r.testo.contains($0) }) else { continue }
            var v = r.voce
            if let quote {
                guard let q = quote[v.id] else { continue }
                v.importo = -q
            }
            let giorno = calendario.startOfDay(for: v.data)
            if giorni.last?.id == giorno { giorni[giorni.count - 1].voci.append(v) } else { giorni.append(Giorno(id: giorno, voci: [v])) }
            numero += 1
            // le stesse regole di `Contabilita.totali`
            switch v.tipo {
            case .spesa: totali.spese -= v.importo
            case .entrata: totali.entrate += v.intero
            case .investimento: totali.investito -= v.intero
            case .giroconto: break
            }
        }
    }
}

/// Ciò che a fine mese vale la pena guardare.
enum ControlloMese {
    /// Conti senza dati fino a fine mese (a oggi, se è in corso), a cui manca un estratto in mezzo, o mai importati: con uno di questi il mese non
    /// è in ordine.
    static func mancanti(_ mese: Date, in context: ModelContext, oggi: Date = Date()) -> [DatiMancanti] {
        let fermi = StatoConti(in: context, oggi: oggi).mancanti(in: .mese(mese))
        let conti = (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { !$0.archiviato }))) ?? []
        // i pagamenti visti dal conto e gli scontrini non dicono cos'altro c'è in quella carta
        let mai = conti.filter { c in
            guard c.tipo == .carta, c.ebAccountUid == nil, c.importazioni.isEmpty, c.movimenti.allSatisfy({ $0.tipo == .giroconto || $0.scontrino != nil }),
                  let prima = c.movimenti.map(\.data).min(), let ultima = c.movimenti.map(\.data).max() else { return false }
            return prima < mese.inizioMeseSuccessivo && ultima > mese.inizioMese.aggiungendo(giorni: -StatoConti.giorniChiuso)
        }
        return fermi + mai.map { DatiMancanti(conto: $0.nome, al: nil, collegato: false) } + conti.compactMap { c in
            // manca dal giorno dopo la fine di un estratto al giorno prima dell'inizio dell'altro
            guard let b = ImportEstratto.buchi(c).last(where: { $0.dal.aggiungendo(giorni: 1).inizioMese <= mese.inizioMese && $0.al.aggiungendo(giorni: -1).inizioMese >= mese.inizioMese }),
                  !fermi.contains(where: { $0.conto == c.nome }) else { return nil }
            return DatiMancanti(conto: c.nome, al: b.dal, collegato: false)
        }
    }

    /// Scontrini pagati con carta senza addebito, quando ormai doveva esserci: sono passati più di `giorniAddebito` giorni e i conti
    /// da cui poteva arrivare hanno già i dati di quei giorni (una carta senza l'ultimo estratto no).
    static func senzaAddebito(in context: ModelContext, oggi: Date = Date()) -> [Movimento] {
        let stato = StatoMovimento.daConfermare.rawValue, da = oggi.aggiungendo(giorni: -90)
        let fermi = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.statoRaw == stato && $0.data >= da }, sortBy: [SortDescriptor(\.data, order: .reverse)]))) ?? [])
            .filter { Abbinamento.attendeBanca($0) && Abbinamento.giorni(da: $0.data, a: oggi) > Abbinamento.giorniAddebito }
        guard !fermi.isEmpty else { return [] }
        let contanti = DatiIniziali.contoContanti(in: context).persistentModelID
        let coperture = Contabilita.coperture(in: context, oggi: oggi).filter { $0.key != contanti }
        return fermi.filter { m in
            let possibili = m.conto.map { c in coperture[c.persistentModelID].map { [$0] } ?? [] } ?? Array(coperture.values)
            return !possibili.isEmpty && possibili.allSatisfy { $0.al >= calendario.startOfDay(for: m.data).aggiungendo(giorni: Abbinamento.giorniAddebito) }
        }
    }

    /// Pagamenti senza scontrino nei negozi in cui di solito lo fotografi: almeno due volte, e almeno una visita su due.
    static func senzaScontrino(_ mese: Date, in context: ModelContext) -> [Movimento] {
        let movimenti = Contabilita.movimenti(da: mese.inizioMese.aggiungendo(mesi: -3), a: mese.inizioMeseSuccessivo, in: context)
            .filter { $0.tipo == .spesa && $0.importo < 0 && !$0.titolo.isEmpty }
        let visite = Dictionary(grouping: movimenti, by: \.titolo).mapValues { ($0.count, $0.filter { $0.scontrino != nil }.count) }
        return movimenti.filter { m in
            guard m.data >= mese.inizioMese, m.idEsterno != nil, m.scontrino == nil, let (tutte, fotografate) = visite[m.titolo] else { return false }
            return fotografate >= 2 && fotografate * 2 >= tutte
        }
    }
}

#if DEBUG
extension ControlloMese {
    @MainActor static func autoverifica() {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiIniziali.inserisciSeVuoto(ctx)
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
        let conto = Conto(nome: "Conto", tipo: .corrente), carta = Conto(nome: "Carta", tipo: .carta)
        ctx.insert(conto); ctx.insert(carta)
        conto.ebAccountUid = "uid"
        let banca = ConnessioneBanca(banca: "Banca", sessionId: "s", scadenza: g(2027, 9, 1)), oggi = g(2027, 3, 25)
        ctx.insert(banca)
        banca.accountUids = ["uid"]
        banca.ultimaSync = oggi
        var n = 0
        func paga(_ nome: String, _ importo: Double, _ data: Date, _ c: Conto?, tipo: TipoMovimento = .spesa, scontrino: Bool = false, banca: Bool = true) -> Movimento {
            let m = Movimento(data: data, importo: importo, tipo: tipo, titolo: nome, origine: banca ? .banca : .scontrino, stato: banca ? .confermato : .daConfermare)
            ctx.insert(m)
            m.conto = c
            n += 1
            if banca { m.idEsterno = "x\(n)" }
            if scontrino { let s = Scontrino(negozio: nome, data: data, totale: -importo); ctx.insert(s); s.movimento = m }
            return m
        }
        _ = paga("Prima", -1, g(2027, 1, 2), conto)
        _ = paga("Ultimo estratto", -1, g(2027, 2, 27), carta)
        // senza addebito: vecchio sul conto collegato sì; di pochi giorni fa no; sulla carta senza l'ultimo estratto no; carta non detta no (può essere quella)
        let vecchio = paga("Bar", -5, g(2027, 3, 2), conto, scontrino: true, banca: false)
        _ = paga("Bar", -6, g(2027, 3, 20), conto, scontrino: true, banca: false)
        _ = paga("Bar", -7, g(2027, 3, 3), carta, scontrino: true, banca: false)
        _ = paga("Bar", -8, g(2027, 3, 3), nil, scontrino: true, banca: false)
        precondition(senzaAddebito(in: ctx, oggi: oggi).map(\.importo) == [vecchio.importo], "\(senzaAddebito(in: ctx, oggi: oggi).map(\.importo))")
        // in ordine solo con i dati di tutti: la carta aspetta l'estratto di marzo, quello di febbraio c'è
        func mancano(_ mese: Int, _ oggi: Date) -> [String] { mancanti(g(2027, mese, 1), in: ctx, oggi: oggi).map(\.testo) }
        precondition(mancanti(oggi, in: ctx, oggi: oggi).map(\.conto) == ["Carta"] && mancano(2, oggi).isEmpty && mancano(1, oggi).isEmpty, "\(mancano(3, oggi)) \(mancano(2, oggi))")
        // banca ferma, o estratto mai arrivato: si dice anche dopo mesi, finché il conto non si archivia
        precondition(mancanti(oggi, in: ctx, oggi: g(2027, 4, 20)).map(\.collegato) == [false, true] && mancanti(g(2027, 7, 1), in: ctx, oggi: g(2027, 7, 20)).map(\.conto) == ["Carta", "Conto"])
        carta.archiviato = true
        precondition(mancanti(g(2027, 7, 1), in: ctx, oggi: g(2027, 7, 20)).map(\.conto) == ["Conto"])
        carta.archiviato = false
        // saltato l'estratto di gennaio: il saldo da cui parte quello dopo non è quello con cui si era chiuso il primo
        for (dal, al, totale, saldo) in [(g(2026, 12, 1), g(2026, 12, 31), -50.0, -50.0), (g(2027, 2, 1), g(2027, 2, 28), -10, -200)] {
            let i = Importazione(nomeFile: "", dal: dal, al: al, righe: 1, totale: totale, saldoFinale: saldo, conto: nil)
            ctx.insert(i)
            i.conto = carta
        }
        precondition(mancanti(g(2027, 1, 1), in: ctx, oggi: oggi).map(\.conto) == ["Carta"] && mancano(2, oggi).isEmpty && mancanti(g(2026, 12, 1), in: ctx, oggi: oggi).isEmpty, "\(mancano(1, oggi)) \(mancano(2, oggi))")
        // una carta di cui si è visto solo uno scontrino: l'estratto non è mai arrivato
        let nuova = Conto(nome: "Nuova", tipo: .carta)
        ctx.insert(nuova)
        let solo = paga("Bar", -9, g(2027, 3, 24), nuova, scontrino: true, banca: false)
        let manca3 = mancanti(oggi, in: ctx, oggi: oggi).filter { $0.conto == "Nuova" }
        precondition(manca3.map(\.al) == [nil] && mancano(2, oggi).isEmpty && !mancanti(g(2027, 8, 1), in: ctx, oggi: g(2027, 8, 20)).contains { $0.conto == "Nuova" }, "\(manca3) \(mancano(2, oggi))")
        ctx.delete(solo)
        ctx.delete(nuova)
        // senza scontrino: solo dove di solito c'è
        for d in [4, 11, 18] { _ = paga("Super", -40, g(2027, 2, d), conto, scontrino: true) }
        let manca = paga("Super", -40, g(2027, 3, 6), conto)
        for d in [5, 12, 19] { _ = paga("Edicola", -2, g(2027, 3, d), conto) }
        precondition(senzaScontrino(oggi, in: ctx).map(\.persistentModelID) == [manca.persistentModelID])

        // elenco: gli stessi totali di Contabilita; con le quote conta solo la parte della categoria
        _ = paga("Acme", 1800, g(2027, 3, 10), conto, tipo: .entrata)
        _ = paga("Verso Deposito", -300, g(2027, 3, 11), conto, tipo: .giroconto)
        _ = paga("Fondo", -100, g(2027, 3, 12), conto, tipo: .investimento)
        paga("Cena", -96, g(2027, 3, 13), conto).quotaAltri = 72
        try! ctx.save()
        let marzo = Contabilita.movimenti(mese: oggi, in: ctx), righe = marzo.map(RigaElenco.init), t = Contabilita.totali(marzo)
        let tutto = ElencoPerGiorno(righe)
        precondition(tutto.totali.spese == t.spese && tutto.totali.entrate == t.entrate && tutto.totali.investito == t.investito && tutto.numero == marzo.count)
        precondition(tutto.giorni.map(\.id) == tutto.giorni.map(\.id).sorted(by: >) && tutto.giorni.count == Set(marzo.map { calendario.startOfDay(for: $0.data) }).count)
        precondition(ElencoPerGiorno(righe, tipo: .entrata).numero == 1 && ElencoPerGiorno(righe, ricerca: "cena 96,00").numero == 1 && ElencoPerGiorno(righe, conto: carta.persistentModelID).numero == 1)
        var acme = AmbitoSpese.mese(oggi)
        precondition(ElencoPerGiorno.quote(acme, spese: [], righe: righe, conEntrate: true) == nil)
        acme.esercente = "Acme"
        precondition(ElencoPerGiorno.quote(acme, spese: righe.map(\.intero).filter { $0.importo == 24 }, righe: righe, conEntrate: true)?.values.map { $0 } == [-1800])
        precondition(ElencoPerGiorno(righe, quote: ElencoPerGiorno.quote(acme, spese: [], righe: righe, conEntrate: true)).totali.entrate == 1800)
        precondition(ElencoPerGiorno.quote(acme, spese: [], righe: righe, conEntrate: false)?.isEmpty == true)
        let parte = ElencoPerGiorno(righe, quote: [manca.persistentModelID: 5.2])
        precondition(parte.numero == 1 && parte.totali.spese == 5.2 && parte.giorni[0].voci[0].parziale && parte.giorni[0].voci[0].intero == -40)
        print("ControlloMese.autoverifica OK")
    }
}
#endif
