import Foundation
import SwiftData

/// Consigli ricavati dai movimenti: ognuno ha un numero, una spiegazione breve e un posto dove andare. Una regola parla solo se i
/// dati bastano e i periodi si possono confrontare. Riguardano spese, commissioni, abbonamenti e scadenze: mai cosa comprare o vendere.
enum Consigli {

    /// Ciò che serve alle regole, letto dal database una volta sola.
    private struct Dati {
        let context: ModelContext
        let oggi: Date
        /// Ultimi 13 mesi, fino a oggi compreso, dal più recente. `perMese`: gli stessi, per primo giorno del mese.
        let movimenti: [Movimento]
        private let perMese: [Date: [Movimento]]
        private let coperture: [PersistentIdentifier: Contabilita.Copertura]
        /// Ultimo mese concluso con i dati di tutti i conti.
        private let ultimo: Date
        /// Pagamenti fissi in corso.
        let fissi: [Ricorrenza]
        /// Categoria → nome italiano iniziale: le regole la riconoscono anche rinominata.
        let nomi: [PersistentIdentifier: String]

        init(_ context: ModelContext, oggi: Date) {
            self.context = context
            self.oggi = oggi
            movimenti = Contabilita.movimenti(da: oggi.inizioMese.aggiungendo(mesi: -13), a: calendario.startOfDay(for: oggi).aggiungendo(giorni: 1), in: context)
            perMese = Dictionary(grouping: movimenti) { $0.data.inizioMese }
            coperture = Contabilita.coperture(in: context, oggi: oggi)
            ultimo = Obiettivi.ultimoMeseCompleto(in: context, oggi: oggi, coperture: coperture)
            fissi = ((try? context.fetch(FetchDescriptor<Ricorrenza>(predicate: #Predicate { $0.attiva && !$0.ignorata }))) ?? []).filter { $0.tipo == .spesa }
            let iniziali = DatiIniziali.categorieSpesa.map(\.0)
            nomi = Dictionary(((try? context.fetch(FetchDescriptor<Categoria>())) ?? []).compactMap { c in
                iniziali.first { DatiIniziali.è(c, $0) }.map { (c.persistentModelID, $0) }
            }, uniquingKeysWith: { a, _ in a })
        }

        func categoria(_ c: Categoria?) -> String { c.flatMap { nomi[$0.persistentModelID] } ?? "" }
        /// Movimenti di un mese su certi conti, più quelli senza conto.
        func mese(_ m: Date, conti: Set<PersistentIdentifier>) -> [Movimento] {
            (perMese[m] ?? []).filter { $0.conto.map { conti.contains($0.persistentModelID) } ?? true }
        }
        /// Mesi interi prima di `mese` con cui confrontarlo, e i conti che li coprono. Se una carta aspetta ancora l'estratto si va più
        /// indietro, a quando c'era anche lei: senza, una spesa passata dalla carta al conto sembrerebbe un aumento.
        func base(prima mese: Date, minimo: Int = 3) -> (mesi: [Date], conti: Set<PersistentIdentifier>) {
            CalcoliDashboard.confrontabili(prima: min(mese, ultimo.inizioMeseSuccessivo), coperture, minimo: minimo)
        }
        /// Spese degli ultimi `giorni`, senza rimborsi dei negozi.
        func spese(giorni: Int) -> [Movimento] {
            let da = calendario.startOfDay(for: oggi).aggiungendo(giorni: -giorni)
            return movimenti.filter { $0.data >= da && $0.tipo == .spesa && $0.impatto < 0 }
        }
    }

    /// I consigli di oggi, dagli euro all'anno in gioco più alti; in fondo quelli senza una cifra. Senza quelli chiusi dall'utente.
    static func attuali(in context: ModelContext, oggi: Date = Date()) -> [Consiglio] {
        tutti(in: context, oggi: oggi).filter { !èNascosto($0.id, oggi: oggi) }
    }

    /// Anche quelli chiusi.
    static func tutti(in context: ModelContext, oggi: Date = Date()) -> [Consiglio] { inOrdine(gruppi.flatMap { $0(context, oggi) }) }

    /// Il primo, per la Panoramica: lì si rifanno a ogni salvataggio, e tra un gruppo e l'altro lo schermo respira.
    static func primo(in context: ModelContext, oggi: Date = Date()) async -> Consiglio? {
        var trovati: [Consiglio] = []
        for g in gruppi where !Task.isCancelled {
            trovati += g(context, oggi)
            await Task.yield()
        }
        return inOrdine(trovati).first { !èNascosto($0.id, oggi: oggi) }
    }

    /// Ogni gruppo rilegge ciò che gli serve: un movimento eliminato tra l'uno e l'altro, letto di nuovo, farebbe chiudere l'app.
    private static let gruppi: [(ModelContext, Date) -> [Consiglio]] = [
        { context, oggi in
            let d = Dati(context, oggi: oggi)
            return sovrapposti(d) + rincari(d) + abitudini(d) + banca(d) + categorieSalite(d) + bollette(d) + inArrivo(d) + scorta(d)
        },
        { doveCostaMeno(in: $0, oggi: $1) },
        { Fisco.consigli(in: $0, oggi: $1) },
    ]

    private static func inOrdine(_ consigli: [Consiglio]) -> [Consiglio] {
        var visti: Set<String> = []   // due SIM rincarate allo stesso modo sono un consiglio solo
        return consigli.sorted { ($0.euroAnno ?? -1) > ($1.euroAnno ?? -1) }.filter { visti.insert($0.id).inserted }
    }

    // MARK: Nascosti

    /// Impronta → giorno in cui è stato chiuso. Non l'id: sta fuori dal database cifrato, e negli id ci sono nomi di negozi.
    private static var chiusi: [String: Date] {
        get { UserDefaults.standard.dictionary(forKey: "consigli.chiusi") as? [String: Date] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "consigli.chiusi") }
    }

    /// Chiuso dall'utente: non torna per 60 giorni.
    static func nascondi(_ id: String, oggi: Date = Date()) {
        chiusi = chiusi.filter { Abbinamento.giorni(da: $0.value, a: oggi) < 60 }.merging([ParserEstratto.impronta(id): oggi]) { $1 }
    }

    static func èNascosto(_ id: String, oggi: Date = Date()) -> Bool {
        chiusi[ParserEstratto.impronta(id)].map { Abbinamento.giorni(da: $0, a: oggi) < 60 } ?? false
    }

    static func mostraDiNuovo(_ id: String) { chiusi[ParserEstratto.impronta(id)] = nil }

    // MARK: Pagamenti fissi

    /// Quelli scritti a mano possono non avere ancora una chiave.
    private static func chiave(_ r: Ricorrenza) -> String { r.chiave.isEmpty ? r.nome : r.chiave }

    /// Quanto conta di un pagamento fisso: tutto, o la sola parte propria se l'ultimo è diviso con altri.
    private static func partePropria(_ r: Ricorrenza) -> Double {
        guard let u = r.movimenti.max(by: { $0.data < $1.data }), u.importo < 0 else { return 1 }
        return u.impatto / u.importo
    }

    /// Due servizi dello stesso tipo: di solito se ne guarda uno alla volta.
    private static func sovrapposti(_ d: Dati) -> [Consiglio] {
        ["Video in streaming", "Musica e audio"].compactMap { tipo in
            let servizi = d.fissi.filter { r in (r.sottocategoria.isEmpty ? r.movimenti.first?.sottocategoria : r.sottocategoria) == tipo }
                .map { (nome: $0.nome, chiave: chiave($0), anno: $0.importoAnnuo * partePropria($0)) }.sorted { $0.anno > $1.anno }
            guard Set(servizi.map(\.chiave)).count >= 2, servizi[1].anno > 0 else { return nil }
            let totale = servizi.reduce(0) { $0 + $1.anno }, risparmio = totale - servizi[0].anno
            let nomi = servizi.map(\.nome).formatted(.list(type: .and).locale(.current))
            return Consiglio(id: "sovrapposti-" + servizi.map(\.chiave).sorted().joined(separator: "+"), icona: tipo == "Musica e audio" ? "music.note" : "play.tv",
                             testo: tipo == "Musica e audio" ? String(localized: "\(servizi.count) servizi di musica: \(nomi)")
                                                             : String(localized: "\(servizi.count) servizi di video in streaming: \(nomi)"),
                             dettaglio: String(localized: "Insieme costano \(totale.euroTondo) l'anno. Tenendone uno alla volta risparmi almeno \(risparmio.euroTondo)."),
                             euroAnno: risparmio, destinazione: .ricorrenti)
        }
    }

    private static func rincari(_ d: Dati) -> [Consiglio] {
        d.fissi.compactMap { r in
            // una donazione più alta l'ha decisa l'utente
            guard r.sottocategoria != "Donazioni", let a = Ricorrenti.rincaro(r, entro: 90, oggi: d.oggi) else { return nil }
            let anno = a.aumentoAnnuo * partePropria(r)
            guard anno >= 1 else { return nil }
            return Consiglio(id: "rincaro-\(chiave(r))-\(a.dopo)", icona: "arrow.up.right",
                             testo: String(localized: "\(r.nome) è passato da \(a.prima.euro) a \(a.dopo.euro)"),
                             dettaglio: String(localized: "Sono \(anno.euroTondo) in più in un anno, \(CalcoliConsigli.conArticolo(a.dal.giornoMese, normale: "dal ", eliso: "dall'"))."),
                             euroAnno: anno, destinazione: .ricorrenza(r.persistentModelID))
        }
    }

    /// Una bolletta si confronta con lo stesso periodo di un anno prima: quella del gas a gennaio è sempre più alta di quella di agosto.
    /// I pedaggi cambiano ogni mese anche loro, ma dipendono dai viaggi.
    private static func bollette(_ d: Dati) -> [Consiglio] {
        d.fissi.filter { $0.importoVariabile && d.categoria($0.categoria) == "Casa e bollette" }.compactMap { r in
            let pagate = r.movimenti.filter { $0.impatto < 0 }.sorted { $0.data < $1.data }
            guard let ultima = pagate.last, Abbinamento.giorni(da: ultima.data, a: d.oggi) <= 45 else { return nil }
            // la bolletta più vicina a un anno prima: una vera, che si ritrova nell'elenco
            func scarto(_ m: Movimento) -> Int { abs(Abbinamento.giorni(da: m.data, a: ultima.data) - 365) }
            guard let unAnnoFa = pagate.min(by: { scarto($0) < scarto($1) }), scarto(unAnnoFa) <= 20 else { return nil }
            let prima = -unAnnoFa.impatto, ora = -ultima.impatto
            guard ora - prima >= 10, ora >= prima * 1.2 else { return nil }
            return Consiglio(id: "bolletta-\(chiave(r))-\(ultima.data.meseAnno)", icona: "bolt",
                             testo: String(localized: "\(r.nome): \(ora.euroTondo), un anno fa \(prima.euroTondo)"),
                             dettaglio: String(localized: "È \((ora - prima).euroTondo) sopra lo stesso periodo dell'anno scorso. Guarda in bolletta se sono saliti i consumi o il prezzo."),
                             euroAnno: ora - prima, destinazione: .ricorrenza(r.persistentModelID))
        }
    }

    /// Pagamenti annuali o semestrali nei prossimi 60 giorni: è il momento di confrontare o di disdire.
    private static func inArrivo(_ d: Dati) -> [Consiglio] {
        var visti: Set<PersistentIdentifier> = []
        return Ricorrenti.attesi(fino: d.oggi.aggiungendo(giorni: 60), in: d.context, oggi: d.oggi).compactMap { a in
            let r = a.ricorrenza
            let importo = Contabilita.inEuro(abs(r.importo), valuta: r.conto?.valuta ?? "EUR"), giorni = Abbinamento.giorni(da: d.oggi, a: a.data)
            guard r.ogniMesi >= 6, r.tipo == .spesa, importo >= 20, visti.insert(r.persistentModelID).inserted else { return nil }
            let dettaglio = r.sottocategoria.hasPrefix("Assicurazione") ? String(localized: "Prima che si rinnovi puoi confrontare altri preventivi.")
                : d.categoria(r.categoria) == "Abbonamenti" ? String(localized: "Se non ti serve più, disdici prima di allora.")
                : String(localized: "Torna di rado: tieni da parte i soldi.")
            return Consiglio(id: "arrivo-\(chiave(r))-\(a.data.anno)", icona: "calendar",
                             testo: giorni > 1 ? String(localized: "\(r.nome): \(importo.euroTondo) tra \(giorni) giorni") : String(localized: "\(r.nome): \(importo.euroTondo) in arrivo"),
                             dettaglio: dettaglio, euroAnno: nil, destinazione: .ricorrenza(r.persistentModelID))
        }
    }

    // MARK: Abitudini

    /// Tipi di posto che contano insieme, con la loro icona: un caffè è un caffè in qualunque bar. Gli altri si guardano uno per uno.
    private static let perTipo = ["Bar e caffè": "cup.and.saucer", "Ristoranti": "fork.knife", "Fast food": "takeoutbag.and.cup.and.straw", "Consegna a domicilio": "bicycle",
                                  "Gelaterie e pasticcerie": "birthday.cake", "Locali e pub": "wineglass", "Mensa e distributori": "fork.knife", "Tabaccheria": "storefront",
                                  "Giochi e scommesse": "dice", "Taxi e noleggio": "car"]
    /// Dove tornare spesso è una scelta e non una necessità.
    private static let facoltative: Set<String> = ["Ristoranti e bar", "Acquisti vari", "Svago e cultura", "Abbigliamento", "Tecnologia"]

    /// Visite × spesa media negli ultimi tre mesi: quanto vale farne una in meno.
    private static func abitudini(_ d: Dati) -> [Consiglio] {
        let giorni = 91, da = calendario.startOfDay(for: d.oggi).aggiungendo(giorni: -giorni)
        guard let primo = d.movimenti.last?.data, primo <= da.aggiungendo(giorni: 5) else { return [] }
        let visite = d.spese(giorni: giorni).filter { m in
            m.ricorrenza == nil && (facoltative.contains(d.categoria(m.categoria)) || m.sottocategoria == "Taxi e noleggio")
        }
        let gruppi = Dictionary(grouping: visite) { perTipo[$0.sottocategoria] != nil ? "tipo:" + $0.sottocategoria : $0.titolo }
        func speso(_ v: [Movimento]?) -> Double { -(v ?? []).reduce(0) { $0 + $1.impatto } }
        let consigli = gruppi.compactMap { chiave, v -> Consiglio? in
            let media = speso(v) / Double(v.count), aSettimana = v.count >= 26
            guard aSettimana || (v.count >= 9 && media >= 5) else { return nil }
            let simbolo = perTipo[v[0].sottocategoria], tipo = simbolo == nil ? nil : v[0].sottocategoria
            let anno = media * (aSettimana ? 52 : 12)
            var dettaglio = aSettimana ? String(localized: "Una volta in meno a settimana sono \(anno.euroTondo) in un anno.")
                                       : String(localized: "Una volta in meno al mese sono \(anno.euroTondo) in un anno.")
            let ristorante = speso(gruppi["tipo:Ristoranti"])
            if tipo == "Consegna a domicilio", speso(v) > ristorante, ristorante > 0 {
                dettaglio += " " + String(localized: "In consegne spendi più che al ristorante: \(speso(v).euroTondo) contro \(ristorante.euroTondo).")
            }
            let categorie = Set(v.map { $0.categoria?.persistentModelID })   // lo stesso negozio può stare in più categorie: la pagina le mostra tutte
            return Consiglio(id: "abitudine-" + chiave, icona: simbolo ?? v[0].categoria?.icona ?? "repeat",
                             testo: String(localized: "\(tipo.map(Tassonomia.mostra) ?? v[0].titolo): \(v.count) volte in 3 mesi, \(media.euro) l'una"),
                             dettaglio: dettaglio, euroAnno: anno,
                             destinazione: .spese(AmbitoSpese(da: da, a: calendario.startOfDay(for: d.oggi).aggiungendo(giorni: 1), categoria: categorie.count == 1 ? categorie.first! : nil,
                                                              sottocategoria: tipo, esercente: tipo == nil ? v[0].titolo : nil)))
        }
        return Array(consigli.sorted { ($0.euroAnno ?? 0) > ($1.euroAnno ?? 0) }.prefix(3))
    }

    /// Categorie che hanno la loro regola, o in cui spendere di più non è una scelta.
    private static let senzaConfronto: Set<String> = ["Casa e bollette", "Abbonamenti", "Salute", "Viaggi", "Regali", "Istruzione", "Tasse e imposte", "Commissioni bancarie"]

    /// Categorie sopra ognuno degli ultimi mesi: quelle di questo mese e, finché è appena cominciato, del mese scorso. I pagamenti fissi
    /// di ogni mese contano, così la cifra è quella della pagina della categoria; la polizza annuale no, sembrerebbe un aumento.
    private static func categorieSalite(_ d: Dati) -> [Consiglio] {
        var risultato: [Consiglio] = [], viste: Set<PersistentIdentifier> = []
        for mese in [d.oggi.inizioMese, d.oggi.inizioMese.aggiungendo(mesi: -1)].prefix(d.oggi.giorno <= 15 ? 2 : 1) {
            let base = d.base(prima: mese)
            guard !base.mesi.isEmpty else { continue }
            func raro(_ m: Movimento) -> Bool { (m.ricorrenza?.ogniMesi ?? 1) > 1 }
            func quote(_ m: Date) -> [PersistentIdentifier?: [Contabilita.Quota]] {
                Dictionary(grouping: Contabilita.quote(d.mese(m, conti: base.conti).filter { !raro($0) })) { $0.categoria?.persistentModelID }
            }
            func somma(_ q: [Contabilita.Quota]?) -> Double { (q ?? []).reduce(0) { $0 + $1.importo } }
            let prima = base.mesi.map(quote)
            for (id, voci) in quote(mese) {
                guard let id, let categoria = voci[0].categoria, !senzaConfronto.contains(d.categoria(categoria)), !viste.contains(id) else { continue }
                let ora = somma(voci), mesi = prima.map { somma($0[id]) }, solito = mediana(mesi), delta = ora - solito
                guard solito > 0, delta >= 30, ora >= solito * 1.25, ora > mesi.max() ?? 0 else { continue }
                // un solo acquisto grosso (il frigorifero) non è un'abitudine, e chi l'ha fatto lo sa già
                let perAcquisto = Dictionary(grouping: voci.filter { $0.movimento.ricorrenza == nil }) { $0.movimento.persistentModelID }.mapValues { somma($0) }
                func perEsercente(_ q: [Contabilita.Quota]?) -> [String: Double] { Dictionary(grouping: q ?? [], by: \.esercente).mapValues { somma($0) } }
                let soliti = prima.map { perEsercente($0[id]) }
                func inPiu(_ e: (key: String, value: Double)) -> Double { e.value - mediana(soliti.map { $0[e.key] ?? 0 }) }
                guard let primo = perEsercente(voci).max(by: { inPiu($0) < inPiu($1) }), (perAcquisto.values.max() ?? 0) < delta * 0.7 else { continue }
                viste.insert(id)
                // la pagina della categoria mostra anche ciò che qui resta fuori: la polizza annuale, un conto aggiunto da poco
                let fuori = Set(d.movimenti.filter { m in
                    m.tipo == .spesa && m.data.inizioMese == mese && m.categoria?.persistentModelID == id && (raro(m) || m.conto.map { !base.conti.contains($0.persistentModelID) } ?? false)
                }.map { raro($0) ? $0.titolo : $0.conto?.nome ?? "" }).sorted()
                let dettaglio = String(localized: "Di solito sono \(solito.euroTondo) al mese. L'aumento viene soprattutto da \(primo.key): \(primo.value.euroTondo).")
                    + (fuori.isEmpty ? "" : " " + String(localized: "Senza contare \(fuori.formatted(.list(type: .and)))."))
                risultato.append(Consiglio(id: "salita-\(categoria.nome)", icona: categoria.icona,
                    testo: mese == d.oggi.inizioMese ? String(localized: "\(categoria.nome): già \(ora.euroTondo) questo mese, \(delta.euroTondo) più del solito")
                                                     : String(localized: "\(categoria.nome): \(ora.euroTondo) il mese scorso, \(delta.euroTondo) più del solito"),
                    dettaglio: dettaglio, euroAnno: delta, destinazione: .spese(AmbitoSpese(da: mese, a: mese.inizioMeseSuccessivo, categoria: id))))
            }
        }
        return Array(risultato.sorted { ($0.euroAnno ?? 0) > ($1.euroAnno ?? 0) }.prefix(2))
    }

    // MARK: Banca

    /// Canoni, commissioni, cambio e interessi passivi degli ultimi 12 mesi.
    private static func banca(_ d: Dati) -> [Consiglio] {
        guard let primo = d.movimenti.last?.data else { return [] }
        let da = calendario.startOfDay(for: max(d.oggi.aggiungendo(mesi: -12), primo))
        let mesi = Int((Double(Abbinamento.giorni(da: da, a: d.oggi)) / 30.4).rounded())
        let costi = d.movimenti.filter { $0.data >= da && $0.tipo == .spesa && d.categoria($0.categoria) == "Commissioni bancarie" }
        let totale = -costi.reduce(0) { $0 + $1.impatto }
        guard mesi >= 2, totale >= 10, let id = costi[0].categoria?.persistentModelID else { return [] }
        let voci = Dictionary(grouping: costi, by: \.sottocategoria).mapValues { -$0.reduce(0) { $0 + $1.impatto } }.filter { $0.value > 0.005 }.sorted { $0.value > $1.value }
        let elenco = voci.prefix(3).map { ($0.key.isEmpty ? DatiIniziali.localizzato("Altro") : Tassonomia.mostra($0.key)) + " " + $0.value.euroTondo }.formatted(.list(type: .and))
        return [Consiglio(id: "banca", icona: "building.columns",
                          testo: String(localized: "La banca ti è costata \(totale.euroTondo) in \(mesi) mesi"),
                          dettaglio: elenco + "." + (voci.contains { $0.key == "Canone" } ? " " + String(localized: "Esistono conti e carte senza canone.") : ""),
                          euroAnno: totale,   // non riportato a 12 mesi: il canone annuo di una carta, nei primi mesi, varrebbe quattro volte tanto
                          destinazione: .spese(AmbitoSpese(da: da, a: calendario.startOfDay(for: d.oggi).aggiungendo(giorni: 1), categoria: id)))]
    }

    /// Gli stessi prodotti, dove li si compra già più a buon mercato. Legge gli stessi mesi della pagina Inflazione: la cifra è la stessa.
    private static func doveCostaMeno(in context: ModelContext, oggi: Date) -> [Consiglio] {
        let lettura = CalcoloInflazione.Lettura(context, dal: CalcoloInflazione.inizioLettura(oggi), oggi: oggi)
        let c = CalcoloInflazione.convenienze(CalcoloInflazione.storie(lettura, in: context), oggi: oggi), totale = c.reduce(0) { $0 + $1.euroAnno }
        guard let primo = c.first, totale >= 10 else { return [] }
        return [Consiglio(id: "dove-costa-meno", icona: "cart",
                          testo: c.count == 1 ? String(localized: "\(primo.nome) costa meno in un altro negozio dove vai già") : String(localized: "\(c.count) prodotti costano meno in un altro negozio dove vai già"),
                          dettaglio: String(localized: "\(primo.nome): \(primo.prezzo.euro) da \(primo.negozio), \(primo.prezzoAltro.euro) da \(primo.altro)."),
                          euroAnno: totale, destinazione: .inflazione)]
    }

    // MARK: Scorta

    /// Quanti mesi di spese coprono i soldi sui conti, se sono meno di tre.
    private static func scorta(_ d: Dati) -> [Consiglio] {
        let base = d.base(prima: d.oggi.inizioMese, minimo: 2)
        let tipica = mediana(base.mesi.map { Contabilita.totali(d.mese($0, conti: base.conti)).spese })
        let soldi = Contabilita.liquidita(in: d.context)
        guard tipica > 0, soldi > 0, soldi < tipica * 3 else { return [] }
        return [Consiglio(id: "scorta", icona: "lifepreserver",
                          testo: String(localized: "I soldi sui conti bastano per \((soldi / tipica).formatted(.number.precision(.fractionLength(1)))) mesi di spese"),
                          dettaglio: String(localized: "In un mese tipico spendi \(tipica.euroTondo). Per averne tre da parte mancano \((tipica * 3 - soldi).euroTondo)."),
                          euroAnno: nil, destinazione: .obiettivi)]
    }
}

#if DEBUG
extension Consigli {
    @MainActor static func autoverifica() {
        let chiusiPrima = chiusi
        defer { chiusi = chiusiPrima }
        chiusi = [:]
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }

        /// Una vita finta su un conto collegato: ogni prova aggiunge i suoi movimenti.
        final class Vita {
            let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
            let conto = Conto(nome: "Corrente", tipo: .corrente), banca = ConnessioneBanca(banca: "Prova", sessionId: "s", scadenza: .distantFuture)
            init(saldo: Double = 50_000) {
                DatiIniziali.inserisciSeVuoto(ctx)
                conto.ebAccountUid = "u"; conto.saldoBanca = saldo; banca.accountUids = ["u"]
                ctx.insert(conto); ctx.insert(banca)
            }
            @discardableResult func paga(_ nome: String, _ importo: Double, _ data: Date, _ categoria: String, _ sotto: String = "", contanti: Bool = false) -> Movimento {
                let m = Movimento(data: data, importo: importo, tipo: importo > 0 && categoria == "Stipendio" ? .entrata : .spesa, titolo: nome, origine: .banca, stato: .confermato)
                ctx.insert(m)
                m.conto = contanti ? DatiIniziali.contoContanti(in: ctx) : conto
                m.categoria = Classificatore.categoria(nome: categoria, in: ctx)
                m.sottocategoria = sotto; m.chiave = Classificatore.chiave(nome); m.idEsterno = UUID().uuidString
                return m
            }
            /// Affitto il 1°, stipendio il 27, 15 € al giorno: 1.200 € al mese, sempre uguali.
            func giorni(da: Date, a: Date) {
                var d = da
                while d <= a {
                    if d.giorno == 1 { paga("Affitto", -750, d, "Casa e bollette", "Affitto") }
                    if d.giorno == 27 { paga("Acme", 1800, d, "Stipendio") }
                    if d.giorno <= 30 { paga("Alimentari", -15, d, "Spesa alimentare") }
                    d = d.aggiungendo(giorni: 1)
                }
            }
            func consigli(_ oggi: Date) -> [String: Consiglio] {
                banca.ultimaSync = oggi
                Ricorrenti.aggiorna(in: ctx, oggi: oggi)
                return Dictionary(uniqueKeysWithValues: Consigli.attuali(in: ctx, oggi: oggi).map { ($0.id, $0) })
            }
        }
        func vicino(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.01 } ?? false }

        do {   // collegato il 1° gennaio con 90 giorni di storico e spese sempre uguali: nessun allarme, né subito né dopo un anno
            let v = Vita(saldo: 6000)
            v.giorni(da: g(2026, 10, 3), a: g(2027, 1, 2))
            v.paga("Interessi", 12, g(2027, 1, 2), "Stipendio")
            precondition(v.consigli(g(2027, 1, 2)).isEmpty, "\(v.consigli(g(2027, 1, 2)).values.map(\.testo))")   // 6.000 € sono 5 mesi di spese
            v.giorni(da: g(2027, 1, 3), a: g(2027, 11, 15))
            precondition(v.consigli(g(2027, 11, 15)).isEmpty, "\(v.consigli(g(2027, 11, 15)).values.map(\.testo))")
            v.conto.saldoBanca = 1800
            let scorta = v.consigli(g(2027, 11, 14))["scorta"]
            precondition(scorta?.testo.contains((1.5).formatted(.number.precision(.fractionLength(1)))) == true && scorta?.euroAnno == nil, scorta?.testo ?? "nessuna scorta")
        }
        do {   // due video in streaming, uno rincarato; polizza annuale in arrivo; bolletta sopra la stessa di un anno fa
            let v = Vita(), oggi = g(2027, 1, 25)
            v.giorni(da: g(2025, 12, 1), a: oggi)
            for m in 0..<13 {
                v.paga("Netflix", m >= 11 ? -14.99 : -12.99, g(2026, 1, 12).aggiungendo(mesi: m), "Abbonamenti", "Video in streaming")
                v.paga("Disney+", -8.99, g(2026, 1, 20).aggiungendo(mesi: m), "Abbonamenti", "Video in streaming")
                v.paga("Gas Srl", [-71, -65, -40, -22, -20, -18, -19, -21, -30, -52, -68, -74, -96][m], g(2026, 1, 22).aggiungendo(mesi: m), "Casa e bollette", "Luce e gas")
                v.paga("Pedaggi Spa", [-13, -21, -12, -36, -29, -26, -20, -32, -24, -27, -24, -18, -36][m], g(2026, 1, 18).aggiungendo(mesi: m), "Trasporti", "Pedaggi")
                v.paga("Onlus", m >= 11 ? -35 : -30, g(2026, 1, 15).aggiungendo(mesi: m), "Regali", "Donazioni")
            }
            for a in [2025, 2026] { v.paga("Polizza", -430, g(a, 3, 3), "Trasporti", "Assicurazione auto") }
            let c = v.consigli(oggi)
            let sopra = c.values.first { $0.id.hasPrefix("sovrapposti") }, rincaro = c.values.first { $0.id.hasPrefix("rincaro") }
            precondition(vicino(sopra?.euroAnno, 8.99 * 12) && sopra!.testo.contains("Netflix") && vicino(rincaro?.euroAnno, 24), "\(c.values.map(\.testo))")
            precondition(vicino(c.values.first { $0.id.hasPrefix("bolletta") }?.euroAnno, 25), "\(c.values.map(\.testo))")
            // i pedaggi non sono una bolletta e una donazione più alta non è un rincaro
            precondition(c.values.filter { $0.id.hasPrefix("bolletta") || $0.id.hasPrefix("rincaro") }.count == 2, "\(c.values.map(\.testo))")
            precondition(c["arrivo-polizza-2027"]?.testo.contains("37") == true, "\(c.values.map(\.testo))")
            // chiuso: non torna per 60 giorni
            nascondi(rincaro!.id, oggi: oggi)
            precondition(v.consigli(oggi)[rincaro!.id] == nil && !èNascosto(rincaro!.id, oggi: oggi.aggiungendo(giorni: 60)))
            precondition(chiusi.keys.allSatisfy { !$0.contains("netflix") })
        }
        do {   // abitudini, consegne contro ristorante, costi della banca
            let v = Vita(), oggi = g(2027, 3, 20)
            v.giorni(da: g(2026, 3, 1), a: oggi)
            for i in 0..<30 { v.paga(["Bar Uno", "Bar Due"][i % 2], i % 3 == 0 ? -2 : -3.5, oggi.aggiungendo(giorni: -i * 3), "Ristoranti e bar", "Bar e caffè") }
            for i in 0..<10 { v.paga("Deliveroo", -20, oggi.aggiungendo(giorni: -i * 9), "Ristoranti e bar", "Consegna a domicilio") }
            for i in 0..<2 { v.paga("Trattoria", -30, oggi.aggiungendo(giorni: -i * 30), "Ristoranti e bar", "Ristoranti") }
            for i in 0..<12 { v.paga("Canone", -2.5, g(2027, 3, 1).aggiungendo(mesi: -i), "Commissioni bancarie", "Canone") }
            v.paga("Cambio", -27.5, g(2026, 8, 3), "Commissioni bancarie", "Cambio valuta")
            for i in 0..<12 { v.paga("Amazon", -30, oggi.aggiungendo(giorni: -i * 7 - 1), i % 2 == 0 ? "Acquisti vari" : "Tecnologia") }
            let c = v.consigli(oggi)
            precondition(vicino(c["abitudine-tipo:Bar e caffè"]?.euroAnno, 3 * 52) && c["abitudine-tipo:Bar e caffè"]!.testo.contains("30"), "\(c.values.map(\.testo))")
            precondition(vicino(c["abitudine-tipo:Consegna a domicilio"]?.euroAnno, 240) && c["abitudine-tipo:Consegna a domicilio"]!.dettaglio.contains((60.0).euroTondo))
            precondition(vicino(c["banca"]?.euroAnno, 57.5), "\(c["banca"]?.testo ?? "")")
            // stesso negozio in due categorie: la pagina che si apre deve mostrare tutte e dodici le visite
            guard case .spese(let pagina)? = c["abitudine-Amazon"]?.destinazione else { preconditionFailure("\(c.values.map(\.testo))") }
            precondition(pagina.categoria == nil && pagina.esercente == "Amazon" && c["abitudine-Amazon"]!.testo.contains("12"))
            let ordine = attuali(in: v.ctx, oggi: oggi).map { $0.euroAnno ?? -1 }
            precondition(ordine == ordine.sorted(by: >))
        }
        do {   // categoria sopra ognuno degli ultimi mesi: l'abitudine sì, il frigorifero no. Una spesa divisa pesa per la parte propria
            let v = Vita(), oggi = g(2027, 6, 18)
            v.giorni(da: g(2026, 12, 1), a: oggi)
            for m in 1...5 { for d in [4, 11, 18, 25] { v.paga("Osteria", -25, g(2027, m, d), "Ristoranti e bar", "Ristoranti") }; v.paga("Ferramenta", -20, g(2027, m, 9), "Casa e pulizia") }
            for d in [2, 5, 9, 12, 16] { v.paga("Osteria", -40, g(2027, 6, d), "Ristoranti e bar", "Ristoranti") }
            Rimborsi.dividi(v.paga("Osteria", -60, g(2027, 6, 17), "Ristoranti e bar", "Ristoranti"), quotaAltri: 46)
            v.paga("Elettrodomestici", -900, g(2027, 6, 8), "Casa e pulizia")
            let salite = v.consigli(oggi).values.filter { $0.id.hasPrefix("salita") }
            precondition(salite.count == 1 && vicino(salite.first!.euroAnno, 114), "\(salite.map(\.testo))")   // 214 € contro 100
            let giugno = Contabilita.movimenti(mese: oggi, in: v.ctx)
            precondition(vicino(CalcoliDashboard.spesaCumulata(giugno, mese: oggi, giorni: 30).last, Contabilita.totali(giugno).spese), "curva e totale del mese diversi")
        }
        do {   // pagamenti fissi: quello di ogni mese conta come nella pagina della categoria, la polizza annuale no e si dice
            let v = Vita(), oggi = g(2027, 6, 18)
            v.giorni(da: g(2026, 12, 1), a: oggi)
            for m in 0...6 { v.paga("Metro", -39, g(2026, 12, 3).aggiungendo(mesi: m), "Trasporti", "Mezzi pubblici") }
            for m in 0..<6 { for d in [8, 20] { v.paga("Benzina", -20, g(2026, 12, d).aggiungendo(mesi: m), "Trasporti", "Carburante") } }
            for d in [4, 9, 15] { v.paga("Benzina", -40, g(2027, 6, d), "Trasporti", "Carburante") }
            for a in [2026, 2027] { v.paga("Polizza", -430, g(a, 6, 5), "Trasporti", "Assicurazione auto") }
            let salita = v.consigli(oggi).values.first { $0.id.hasPrefix("salita") }
            precondition(vicino(salita?.euroAnno, 80) && salita!.testo.contains((159.0).euroTondo) && salita!.dettaglio.contains("Benzina") && salita!.dettaglio.contains("Polizza"), "\(salita?.testo ?? "") \(salita?.dettaglio ?? "")")
        }
        do {   // carta ferma all'estratto di febbraio: il confronto usa i mesi in cui c'era anche lei
            let v = Vita(saldo: 3000), carta = Conto(nome: "Carta", tipo: .carta), oggi = g(2027, 4, 14)
            v.ctx.insert(carta)
            v.ctx.insert(Importazione(nomeFile: "x", dal: g(2026, 10, 1), al: g(2027, 2, 28), righe: 1, totale: 0, conto: carta))
            v.giorni(da: g(2026, 10, 1), a: oggi)
            for m in 0...6 { for d in [2, 6, 10, 12] {
                v.paga("Trattoria", -10, g(2026, 10, d).aggiungendo(mesi: m), "Ristoranti e bar", "Ristoranti")
                let altra = v.paga("Osteria", -50, g(2026, 10, d).aggiungendo(mesi: m), "Ristoranti e bar", "Ristoranti")
                if m < 5 { altra.conto = carta }   // da marzo le stesse cene escono dal conto: non è un aumento
            } }
            let c = v.consigli(oggi)
            precondition(!c.keys.contains { $0.hasPrefix("salita") }, "\(c.values.map(\.testo))")
            precondition(c["scorta"]?.dettaglio.contains((1440.0).euroTondo) == true, c["scorta"]?.dettaglio ?? "nessuna scorta")
            // un aumento vero si vede lo stesso; un conto aggiunto da poco resta fuori e lo si dice
            let nuovo = Conto(nome: "Conto Nuovo", tipo: .corrente)
            v.ctx.insert(nuovo)
            for d in [3, 5, 8, 11] { v.paga("Trattoria", -30, g(2027, 4, d), "Ristoranti e bar", "Ristoranti"); v.paga("Bistrot", -20, g(2027, 4, d), "Ristoranti e bar", "Ristoranti").conto = nuovo }
            let salita = v.consigli(oggi).values.first { $0.id.hasPrefix("salita") }
            precondition(vicino(salita?.euroAnno, 120) && salita!.dettaglio.contains("Trattoria: \((160.0).euroTondo)") && salita!.dettaglio.contains("Conto Nuovo"), "\(salita?.testo ?? "") \(salita?.dettaglio ?? "")")
        }
        do {   // pochi mesi di dati: il canone annuo di una carta non si moltiplica, la bolletta di un altro mese non è «un anno fa»
            let v = Vita(), oggi = g(2027, 1, 25)
            v.giorni(da: g(2026, 2, 1), a: oggi)
            for (k, i) in [-60.0, -45, -30, -20, -18, -18, -19, -25, -45, -70, -88, -95].enumerated() { v.paga("Gas Srl", i, g(2026, 2, 22).aggiungendo(mesi: k), "Casa e bollette", "Luce e gas") }
            precondition(!v.consigli(oggi).keys.contains { $0.hasPrefix("bolletta") }, "\(v.consigli(oggi).values.map(\.testo))")
            let nuova = Vita()
            nuova.giorni(da: g(2026, 10, 3), a: oggi)
            nuova.paga("Canone annuo", -48, g(2026, 12, 5), "Commissioni bancarie", "Canone")
            precondition(vicino(nuova.consigli(oggi)["banca"]?.euroAnno, 48))
        }
        print("Consigli.autoverifica OK")
    }
}
#endif
