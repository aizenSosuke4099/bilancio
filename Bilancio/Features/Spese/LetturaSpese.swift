import Foundation
import SwiftData

// Letture e confronti alla base delle pagine Panoramica, Spese e Dettaglio (i riepiloghi stanno in `Riepiloghi`).
// Ogni spesa viene da `Contabilita.quote`, così lo stesso numero è uguale ovunque.

/// Una spesa, o la parte di uno scontrino, copiata dal database: i riepiloghi restano validi anche se il movimento viene eliminato
/// mentre la pagina è aperta, e cambiare mese o scendere di livello non rilegge nulla.
struct Spesa {
    let movimento: PersistentIdentifier
    let data: Date
    let importo: Double
    let esercente: String
    let categoria: PersistentIdentifier?
    let sottocategoria: String
    let conto: PersistentIdentifier?
}

/// I mesi già letti. Un anno di movimenti costa centinaia di millisecondi: si legge un mese alla volta, lasciando respirare lo
/// schermo, e si dimentica tutto al primo salvataggio.
enum MesiLetti {
    struct Mese {
        let mese: Date
        let totali: Contabilita.Totali
        let spese: [Spesa]
    }

    private static var letti: [Date: Mese] = [:]
    private static var contenitore: ModelContainer?
    private static var ascolto: NSObjectProtocol?

    /// I mesi di [da, a), dal più vecchio; quello in corso fino a oggi.
    static func leggi(da: Date, a: Date, in context: ModelContext, oggi: Date = Date()) async -> [Mese] {
        if ascolto == nil {
            ascolto = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { letti = [:] }
            }
        }
        if contenitore !== context.container {
            contenitore = context.container
            letti = [:]
        }
        let domani = calendario.startOfDay(for: oggi).aggiungendo(giorni: 1)
        var risultato: [Mese] = []
        var m = da.inizioMese
        while m < min(a, domani) {
            if let pronto = letti[m] { risultato.append(pronto) } else {
                let movimenti = Contabilita.movimenti(da: m, a: min(m.inizioMeseSuccessivo, domani), in: context)
                let nuovo = Mese(mese: m, totali: Contabilita.totali(movimenti), spese: Contabilita.quote(movimenti).map { q in
                    Spesa(movimento: q.movimento.persistentModelID, data: q.movimento.data, importo: q.importo, esercente: q.esercente,
                          categoria: q.categoria?.persistentModelID, sottocategoria: q.sottocategoria, conto: q.movimento.conto?.persistentModelID)
                })
                letti[m] = nuovo
                risultato.append(nuovo)
                await Task.yield()
                if Task.isCancelled { break }
            }
            m = m.inizioMeseSuccessivo
        }
        return risultato
    }
}

// MARK: - Periodi

extension AmbitoSpese {
    /// Il mese in corso e gli undici prima.
    static func ultimi12(oggi: Date = Date()) -> AmbitoSpese { AmbitoSpese(da: oggi.inizioMese.aggiungendo(mesi: -11), a: oggi.inizioMeseSuccessivo) }

    /// Mesi di calendario del periodo (1 = un mese solo).
    var mesi: Int { max(1, calendario.dateComponents([.month], from: da, to: a).month ?? 1) }

    /// "Dicembre 2026", "2026", "Ultimi 12 mesi".
    func nomePeriodo(oggi: Date = Date()) -> String {
        if mesi == 1 { return da.nomeMese + " " + String(da.anno) }
        if mesi == 12, da.mese == 1 { return String(da.anno) }
        if mesi == 12, a == oggi.inizioMeseSuccessivo { return String(localized: "Ultimi 12 mesi") }
        return "\(da.meseBreve) \(da.anno) – \(a.aggiungendo(giorni: -1).meseBreve) \(a.aggiungendo(giorni: -1).anno)"
    }

    /// Lo stesso ambito in un altro periodo.
    func nel(_ periodo: AmbitoSpese) -> AmbitoSpese {
        var x = self
        x.da = periodo.da
        x.a = periodo.a
        return x
    }

    /// Il periodo prima, a parità di giorni: 1-28 dicembre si confronta con 1-28 novembre, non con novembre intero.
    func precedente(oggi: Date = Date()) -> AmbitoSpese {
        var p = self
        p.da = da.aggiungendo(mesi: -mesi)
        p.a = da
        let domani = calendario.startOfDay(for: oggi).aggiungendo(giorni: 1)
        if a > domani { p.a = min(da, p.da.aggiungendo(giorni: calendario.dateComponents([.day], from: da, to: domani).day ?? 0)) }
        return p
    }

    func nelPeriodo(_ s: Spesa) -> Bool { s.data >= da && s.data < a }

    /// La spesa è di questa categoria, sottocategoria ed esercente (il periodo si guarda a parte).
    func comprende(_ s: Spesa) -> Bool {
        (categoria == nil || s.categoria == categoria) && (!senzaCategoria || s.categoria == nil)
            && (sottocategoria == nil || s.sottocategoria == sottocategoria) && (esercente == nil || s.esercente == esercente)
    }
}

// MARK: - Dati che mancano

/// Un conto i cui dati si fermano prima della fine del periodo: va detto, altrimenti ciò che manca sembra un risparmio.
struct DatiMancanti: Identifiable, Hashable {
    let conto: String
    /// nil = una carta di cui non è mai arrivato un estratto.
    let al: Date?
    let collegato: Bool
    var id: String { conto }
    var testo: String {
        guard let al else { return String(localized: "Manca l'estratto di \(conto).") }
        let fino = CalcoliConsigli.conArticolo(al.giornoMese, normale: "al ", eliso: "all'")
        return collegato ? String(localized: "\(conto) non si aggiorna: dati fino \(fino).") : String(localized: "Manca l'estratto di \(conto): dati fino \(fino).")
    }
    var destinazione: Destinazione { collegato ? .banche : .importa }
}

/// Differenza di spesa con un altro periodo, sui soli conti di cui ci sono i dati in entrambi.
struct Confronto: Equatable {
    /// Positiva = speso di più.
    let differenza: Double
    /// Conti lasciati fuori.
    let esclusi: [String]
}

/// Di quali conti ci sono i dati, e per quali giorni. I contanti non hanno estratti: valgono da quando ci sono dati nell'app.
struct StatoConti {
    /// Dopo tanti giorni senza dati un conto si considera chiuso: non si segnala più che manca qualcosa.
    static let giorniChiuso = 100

    private var conti: [PersistentIdentifier: (nome: String, collegato: Bool, copertura: Contabilita.Copertura)] = [:]
    /// Primo mese intero di cui l'app ha dati (come `Previsione.mesiConclusi`).
    let primoMese: Date
    private let oggi: Date

    init(in context: ModelContext, oggi: Date = Date()) {
        self.oggi = calendario.startOfDay(for: oggi)
        let coperture = Contabilita.coperture(in: context, oggi: oggi)
        for c in (try? context.fetch(FetchDescriptor<Conto>())) ?? [] where c.tipo != .contanti {
            if let k = coperture[c.persistentModelID] { conti[c.persistentModelID] = (c.nome, c.ebAccountUid != nil, k) }
        }
        var primo = FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])
        primo.fetchLimit = 1
        let inizio = (try? context.fetch(primo))?.first?.data ?? oggi
        primoMese = inizio.giorno <= 3 ? inizio.inizioMese : inizio.inizioMeseSuccessivo
    }

    /// Ci sono i dati del conto per tutto il periodo (fino a oggi, se è in corso).
    func copre(_ conto: PersistentIdentifier?, _ p: AmbitoSpese) -> Bool {
        guard let conto, let c = conti[conto] else { return p.da >= primoMese }
        return c.copertura.copre(da: p.da, a: min(p.a.aggiungendo(giorni: -1), oggi))
    }

    /// Conti i cui dati si fermano prima della fine del periodo: quelli usati per queste spese, o tutti. Si dice finché non arrivano, o finché il
    /// conto non si archivia.
    func mancanti(_ spese: [Spesa]? = nil, in p: AmbitoSpese) -> [DatiMancanti] {
        let fine = min(p.a.aggiungendo(giorni: -1), oggi)
        return (spese.map { Set($0.compactMap(\.conto)) } ?? Set(conti.keys)).compactMap { id in
            guard let c = conti[id], c.copertura.al < fine else { return nil }
            return DatiMancanti(conto: c.nome, al: c.copertura.al, collegato: c.collegato)
        }.sorted { $0.conto < $1.conto }
    }

    /// nil se i dati non bastano: i conti coperti in entrambi i periodi devono pesare almeno metà della spesa.
    func confronta(_ ora: [Spesa], _ p: AmbitoSpese, con prima: [Spesa], _ q: AmbitoSpese) -> Confronto? {
        let usati = Set((ora + prima).map(\.conto))
        let validi = usati.filter { copre($0, p) && copre($0, q) }
        func somma(_ s: [Spesa]) -> Double { s.reduce(0) { $0 + $1.importo } }
        let oraValide = ora.filter { validi.contains($0.conto) }, primaValide = prima.filter { validi.contains($0.conto) }
        guard !validi.isEmpty, somma(oraValide + primaValide) >= somma(ora + prima) / 2 else { return nil }
        return Confronto(differenza: (somma(oraValide) - somma(primaValide)).centesimi,
                         esclusi: usati.subtracting(validi).compactMap { $0.flatMap { conti[$0]?.nome } }.sorted())
    }
}

// MARK: - Voci di una classifica

/// Quanto si è speso in una categoria, in una sottocategoria o da un esercente, e dove porta toccandola.
struct VoceSpesa: Identifiable {
    let ambito: AmbitoSpese
    let nome: String
    let icona: String
    let coloreHex: String
    let importo: Double
    /// Movimenti diversi (uno scontrino con dieci righe è una volta sola).
    let volte: Int
    /// Budget della categoria: solo quando il periodo è un mese.
    let budget: Double?
    var id: AmbitoSpese { ambito }
}

/// Nome e aspetto delle categorie, letti una volta.
struct AspettoCategorie {
    private var note: [PersistentIdentifier: (nome: String, icona: String, coloreHex: String, budget: Double?)] = [:]

    init(in context: ModelContext) {
        for c in (try? context.fetch(FetchDescriptor<Categoria>())) ?? [] { note[c.persistentModelID] = (c.nome, c.icona, c.coloreHex, c.budgetMensile) }
    }
    func nome(_ c: PersistentIdentifier?) -> String { c.flatMap { note[$0]?.nome } ?? String(localized: "Senza categoria") }
    func icona(_ c: PersistentIdentifier?) -> String { c.flatMap { note[$0]?.icona } ?? "questionmark" }
    func colore(_ c: PersistentIdentifier?) -> String { c.flatMap { note[$0]?.coloreHex } ?? "#9CA3AF" }
    func budget(_ c: PersistentIdentifier?) -> Double? { c.flatMap { note[$0]?.budget }.flatMap { $0 > 0 ? $0 : nil } }
}

enum LivelloSpese {
    case categoria, sottocategoria, esercente
}

extension AmbitoSpese {
    /// Le spese divise per il livello indicato, dalla più alta. Ogni voce porta allo stesso ambito, un livello più in basso.
    func voci(per livello: LivelloSpese, _ spese: [Spesa], _ aspetto: AspettoCategorie) -> [VoceSpesa] {
        var gruppi: [AmbitoSpese: (importo: Double, movimenti: Set<PersistentIdentifier>, categoria: PersistentIdentifier?)] = [:]
        for s in spese {
            var x = self
            switch livello {
            case .categoria: x.categoria = s.categoria; x.senzaCategoria = s.categoria == nil
            case .sottocategoria: x.sottocategoria = s.sottocategoria
            case .esercente: x.esercente = s.esercente
            }
            gruppi[x, default: (0, [], s.categoria)].importo += s.importo
            gruppi[x]?.movimenti.insert(s.movimento)
        }
        return gruppi.filter { abs($0.value.importo) >= 0.005 }.map { x, g in
            let nome = switch livello {
            case .categoria: aspetto.nome(g.categoria)
            case .sottocategoria: x.sottocategoria == "" ? String(localized: "Senza dettaglio") : Tassonomia.mostra(x.sottocategoria ?? "")
            case .esercente: x.esercente == "" ? String(localized: "Senza nome") : (x.esercente ?? "")
            }
            return VoceSpesa(ambito: x, nome: nome, icona: aspetto.icona(g.categoria), coloreHex: aspetto.colore(g.categoria), importo: g.importo,
                             volte: g.movimenti.count, budget: livello == .categoria && mesi == 1 ? aspetto.budget(g.categoria) : nil)
        }.sorted { ($0.importo, $1.nome) > ($1.importo, $0.nome) }
    }
}
