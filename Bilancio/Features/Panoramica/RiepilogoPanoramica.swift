import Foundation
import SwiftData

/// Tutto ciò che la panoramica mostra, calcolato una volta fuori da `body`.
struct RiepilogoPanoramica {
    /// Un pagamento fisso in arrivo.
    struct Pagamento: Identifiable {
        let id: String
        let ricorrenza: PersistentIdentifier
        let nome: String
        /// "oggi", "domani", "13 nov"; "in ritardo" se doveva già essere passato.
        let quando: String
        let importo: Double
        /// L'importo cambia ogni volta: quello scritto è il tipico.
        let circa: Bool
    }
    /// Un passo per cominciare, con il suo stato.
    struct Passo: Identifiable {
        let id: String
        let icona: String
        let titolo: String
        let testo: String
        let fatto: Bool
        /// nil = la scheda Scansiona.
        let destinazione: Destinazione?
    }

    /// Nessun movimento: si mostra solo come cominciare.
    let vuoto: Bool
    let passi: [Passo]
    /// Ultima volta che sono arrivati dati nuovi.
    let aggiornato: Date?
    let mese: AmbitoSpese
    let totali: Contabilita.Totali
    /// nil se nel mese non c'è nessuna entrata, né arrivata né attesa.
    let spendibile: Double?
    let alGiorno: Double?
    let curva: CurvaMese
    /// Conti di cui mancano gli ultimi giorni, e quanto si stima di averci già speso.
    let stimati: (conti: [String], importo: Double)
    let categorie: [VoceSpesa]
    let pagamenti: [Pagamento]
    let patrimonio: Double

    init(in context: ModelContext, oggi: Date = Date(), previsione: Previsione.Esito? = nil) async {
        func esiste<T: PersistentModel>(_ d: FetchDescriptor<T>) -> Bool { ((try? context.fetchCount(d)) ?? 0) > 0 }
        let sincronizzazioni = ((try? context.fetch(FetchDescriptor<ConnessioneBanca>())) ?? []).map(\.ultimaSync)
        let estratto = Origine.estratto.rawValue
        vuoto = !esiste(FetchDescriptor<Movimento>())
        passi = [
            Passo(id: "banca", icona: "building.columns", titolo: String(localized: "Collega la banca"),
                  testo: String(localized: "I movimenti arrivano da soli ogni volta che apri l'app."), fatto: !sincronizzazioni.isEmpty, destinazione: .banche),
            Passo(id: "carte", icona: "creditcard", titolo: String(localized: "Importa l'estratto delle carte"),
                  testo: String(localized: "Una volta al mese, per le carte che non si possono collegare."),
                  fatto: esiste(FetchDescriptor<Movimento>(predicate: #Predicate { $0.origineRaw == estratto })), destinazione: .importa),
            Passo(id: "automazioni", icona: "wand.and.stars", titolo: String(localized: "Prepara le automazioni"),
                  testo: String(localized: "Una volta sola: la spesa si vede appena paghi e lo scontrino è a un tasto."),
                  fatto: [Automazione.wallet, .notifica, .aggiorna].contains { $0.ultima != nil }, destinazione: .automazioni),
            Passo(id: "copia", icona: "lock.icloud", titolo: String(localized: "Attiva la copia su iCloud Drive"),
                  testo: String(localized: "Ogni giorno, da sola. La apre solo il codice che tieni tu."), fatto: CopiaAutomatica.unica.attiva, destinazione: .copia),
            Passo(id: "scontrino", icona: "doc.viewfinder", titolo: String(localized: "Fotografa il primo scontrino"),
                  testo: String(localized: "Così vedi cosa compri e quanto aumentano i prezzi."), fatto: esiste(FetchDescriptor<Scontrino>()), destinazione: nil),
        ]
        mese = .mese(oggi)

        let esito = previsione ?? Previsione.calcola(in: context, oggi: oggi)
        var t = Contabilita.Totali()
        t.entrate = esito.entrate
        t.spese = esito.speso
        t.investito = esito.investito
        totali = t
        spendibile = esito.spendibile
        alGiorno = esito.alGiorno
        curva = CurvaMese(esito)
        stimati = (esito.nonVisti.map(\.conto.nome), esito.stimaNonVista)
        await Task.yield()

        let letto = await MesiLetti.leggi(da: mese.da, a: mese.a, in: context, oggi: oggi).last
        categorie = Array(mese.voci(per: .categoria, letto?.spese ?? [], AspettoCategorie(in: context)).prefix(4))
        pagamenti = Self.inArrivo(Ricorrenti.attesi(fino: oggi.aggiungendo(mesi: 2), in: context, oggi: oggi), oggi: oggi)
        patrimonio = Contabilita.liquidita(in: context) + Contabilita.investimenti(in: context)
        var ultimo = FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.creatoIl, order: .reverse)])
        ultimo.fetchLimit = 1
        aggiornato = sincronizzazioni.compactMap { $0 }.max() ?? (try? context.fetch(ultimo))?.first?.creatoIl
    }

    /// I prossimi tre, con gli importi della previsione. Quelli su una carta che aspetta l'estratto no: sono già passati, solo che non si vedono.
    static func inArrivo(_ attesi: [Ricorrenti.Atteso], oggi: Date) -> [Pagamento] {
        attesi.filter { $0.importo < 0 && !$0.nonVisto }.prefix(3).map { a in
            let quando = switch Abbinamento.giorni(da: oggi, a: a.prevista) {
            case ..<0: String(localized: "in ritardo")
            case 0: String(localized: "oggi")
            case 1: String(localized: "domani")
            default: a.prevista.giornoMese
            }
            return Pagamento(id: a.id, ricorrenza: a.ricorrenza.persistentModelID, nome: a.ricorrenza.nome, quando: quando, importo: -a.importo, circa: a.ricorrenza.importoVariabile)
        }
    }
}

#if DEBUG
extension RiepilogoPanoramica {
    @MainActor static func autoverifica() {
        func g(_ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: 2027, month: m, day: d, hour: 12))! }
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        let luce = Ricorrenza(nome: "Luce", importo: -60, tipo: .spesa, giorno: 9), oggi = g(3, 9)
        ctx.insert(luce)
        luce.importoVariabile = true
        func atteso(_ prevista: Date, _ importo: Double, nonVisto: Bool = false) -> Ricorrenti.Atteso { .init(ricorrenza: luce, data: max(prevista, oggi), prevista: prevista, importo: importo, nonVisto: nonVisto) }
        // la bolletta vale quanto un anno prima (85), non quanto l'ultima (60): lo stesso numero di Pagamenti fissi e Previsione
        let p = inArrivo([atteso(g(3, 1), -9, nonVisto: true), atteso(g(3, 7), -5), atteso(oggi, -85), atteso(g(3, 10), 1_800), atteso(g(3, 10), -7), atteso(g(3, 20), -8)], oggi: oggi)
        precondition(p.map(\.importo) == [5, 85, 7] && p.map(\.quando) == ["in ritardo", "oggi", "domani"], "\(p)")
        precondition(inArrivo([atteso(g(3, 20), -8)], oggi: oggi)[0].quando == g(3, 20).giornoMese)
        print("RiepilogoPanoramica.autoverifica OK")
    }
}
#endif
