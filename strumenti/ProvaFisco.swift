import Combine
import Foundation
import PDFKit
import SwiftData

/// Prove del 730 dall'inizio alla fine: movimenti, domande, file del Sistema TS, CU, estero, avvisi. I risultati attesi sono gli esempi
/// della ricerca (sezione 5.3) o conti fatti a mano, scritti accanto.
enum ProvaFisco {

    private static func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
    private static func eur(_ s: String) -> Decimal { Decimal(string: s)! }

    /// Un database vuoto con un conto, una carta e i contanti.
    @MainActor private final class Vita {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        let conto = Conto(nome: "Corrente", tipo: .corrente)
        let contanti: Conto
        init() {
            DatiIniziali.inserisciSeVuoto(ctx)
            ctx.insert(conto)
            contanti = DatiIniziali.contoContanti(in: ctx)
        }
        @discardableResult func paga(_ data: Date, _ importo: Double, _ nome: String, _ categoria: String, _ sotto: String = "", contanti inContanti: Bool = false, tipo: TipoMovimento = .spesa) -> Movimento {
            let m = Movimento(data: data, importo: tipo == .entrata ? importo : -importo, tipo: tipo, titolo: nome, origine: .banca, stato: .confermato)
            ctx.insert(m)
            m.conto = inContanti ? contanti : conto
            m.categoria = Classificatore.categoria(nome: categoria, in: ctx)
            m.sottocategoria = sotto
            m.chiave = Classificatore.chiave(nome)
            return m
        }
        func scontrino(_ m: Movimento, _ righe: [(String, Double, String)], codice: Bool = true, ocr: String = "") {
            let s = Scontrino(negozio: m.titolo, data: m.data, totale: -m.importo)
            ctx.insert(s)
            s.conCodiceFiscale = codice
            s.testoOCR = ocr
            for (i, r) in righe.enumerated() {
                let x = RigaScontrino(testo: r.0, quantita: 1, prezzoUnitario: r.1, totale: r.1, ordine: i)
                ctx.insert(x)
                x.tipoFiscale = r.2
                x.scontrino = s
            }
            s.movimento = m
        }
        func prospetto(_ anno: Int, oggi: Date = ProvaFisco.g(2028, 1, 10)) -> Prospetto { try? ctx.save(); return Prospetto(anno: anno, in: ctx, oggi: oggi) }
        func dati(_ anno: Int, _ cambia: (inout DatiFiscali) -> Void) { var d = ArchivioFiscale.dati(anno, in: ctx); cambia(&d); ArchivioFiscale.salva(d, anno: anno, in: ctx) }
    }

    static func autoverifica() {
        spese()
        file()
        conti()
        dichiarazioni()
        estero()
        calendarioEAvvisi()
        parole()
        riepilogo()
        eliminati()
        print("ProvaFisco.autoverifica OK: domande, scontrini, file TS, CU, affitto, fondo pensione, estero, avvisi")
    }

    // MARK: Spese e domande

    private static func spese() {
        let v = Vita(), oggi = g(2027, 6, 20)
        // scontrino parlante: si segna da solo, con la sola parte dei farmaci (12 + 5 di ticket su 25)
        let farmacia = v.paga(g(2027, 2, 3), 25, "Farmacia Centrale", "Salute", "Farmacia")
        v.scontrino(farmacia, [("ASPIRINA", 12, "farmaco"), ("TICKET", 5, "ticket"), ("CREMA MANI", 8, "parafarmaco")])
        // sconto in fondo allo scontrino: 20 di farmaci su 40, pagati 36 → 18
        let scontata = v.paga(g(2027, 2, 4), 36, "Farmacia Centrale", "Salute", "Farmacia")
        v.scontrino(scontata, [("A", 20, "farmaco"), ("B", 20, "parafarmaco")])
        let senza = v.paga(g(2027, 2, 5), 30, "Farmacia Verdi", "Salute", "Farmacia")
        v.scontrino(senza, [("A", 30, "farmaco")], codice: false)
        let creme = v.paga(g(2027, 2, 6), 40, "Farmacia Verdi", "Salute", "Farmacia")
        v.scontrino(creme, [("CREMA", 40, "parafarmaco")])
        let cerotti = v.paga(g(2027, 2, 7), 9, "Farmacia Verdi", "Salute", "Farmacia"), misuratore = v.paga(g(2027, 2, 8), 60, "Farmacia Verdi", "Salute", "Farmacia")
        v.scontrino(cerotti, [("CEROTTI DM CE", 9, "dispositivo")])
        v.scontrino(misuratore, [("MISURATORE", 60, "dispositivo")])
        // stesso dentista in tre anni diversi, una volta in contanti
        let d25 = v.paga(g(2026, 5, 3), 90, "Studio Bianchi", "Salute", "Dentista"), d1 = v.paga(g(2027, 3, 1), 500, "Studio Bianchi", "Salute", "Dentista")
        let d2 = v.paga(g(2027, 4, 1), 100, "Studio Bianchi", "Salute", "Dentista"), dc = v.paga(g(2027, 5, 1), 80, "Studio Bianchi", "Salute", "Dentista", contanti: true)
        for m in 1...6 { v.paga(g(2027, m, 3), 39, "ATM Milano", "Trasporti", "Mezzi pubblici") }
        for giorno in 1...5 { v.paga(g(2027, 3, giorno), 2.2, "ATM Milano", "Trasporti", "Mezzi pubblici") }
        v.paga(g(2027, 3, 9), 45, "Palestra", "Svago e cultura", "Sport e palestra")
        v.paga(g(2027, 3, 9), 70, "Esselunga", "Spesa alimentare", "Supermercato")
        try! v.ctx.save()
        Fisco.aggiorna(in: v.ctx, oggi: oggi)
        precondition(farmacia.voceFiscale == "sanitarie" && farmacia.quotaFiscale() == 17 && scontata.quotaFiscale() == 18, "\(farmacia.quotaFiscale()) \(scontata.quotaFiscale())")
        precondition(senza.voceFiscale.isEmpty && creme.voceFiscale == "no" && cerotti.quotaFiscale() == 9 && cerotti.voceFiscale == "sanitarie" && misuratore.voceFiscale.isEmpty)

        var p = v.prospetto(2027, oggi: oggi)
        func domanda(_ t: DomandaFiscale.Tipo) -> DomandaFiscale? { p.domande.first { $0.tipo == t } }
        // una domanda per esercente: niente per i biglietti, la palestra di un adulto e il supermercato
        precondition(Set(p.domande.map(\.tipo)) == [.scontrinoSenzaCodice, .dispositivo, .cura, .curaInContanti, .abbonamento], "\(p.domande.map { ($0.tipo, $0.esercente, $0.movimenti.count) })")
        precondition(domanda(.cura)?.movimenti.count == 2 && domanda(.abbonamento)?.movimenti.count == 6 && domanda(.cura)?.totale == 600)
        // la risposta vale per il passato, si ricorda per il futuro, non tocca i contanti; e si può annullare
        let annulla = SpeseFiscali.rispondi(domanda(.cura)!, voce: "sanitarie", in: v.ctx)
        precondition([d25, d1, d2].allSatisfy { $0.voceFiscale == "sanitarie" } && dc.voceFiscale.isEmpty)
        annulla()
        precondition([d25, d1, d2].allSatisfy { $0.voceFiscale.isEmpty } && ArchivioFiscale.dati(0, in: v.ctx).regole.isEmpty)
        SpeseFiscali.rispondi(domanda(.cura)!, voce: "sanitarie", in: v.ctx)
        SpeseFiscali.rispondi(domanda(.abbonamento)!, voce: "abbonamentoTrasporti", in: v.ctx)
        SpeseFiscali.rispondi(domanda(.dispositivo)!, voce: "sanitarie", in: v.ctx)
        let nuovo = v.paga(g(2027, 6, 10), 120, "Studio Bianchi", "Salute", "Dentista"), rincaro = v.paga(g(2027, 6, 11), 42, "ATM Milano", "Trasporti", "Mezzi pubblici")
        let annuale = v.paga(g(2027, 6, 12), 330, "ATM Milano", "Trasporti", "Mezzi pubblici")
        try! v.ctx.save()
        Fisco.aggiorna(in: v.ctx, oggi: oggi)
        precondition(nuovo.voceFiscale == "sanitarie" && rincaro.voceFiscale == "abbonamentoTrasporti" && annuale.voceFiscale.isEmpty && misuratore.quotaFiscale() == 60)

        // spesa divisa e rimborsi: conta solo ciò che resta a proprio carico, ma una polizza pagata da sé non toglie nulla
        d1.quotaAltri = 200
        d2.rimborsato = 100
        precondition(d1.quotaFiscale() == 300 && d2.quotaFiscale() == 0 && d2.quotaFiscale(polizza: true) == 100)
        farmacia.rimborsato = 20   // resta a carico 5, meno dei 17 di farmaci
        precondition(farmacia.quotaFiscale() == 5)
        farmacia.rimborsato = 0
        p = v.prospetto(2027, oggi: oggi)
        // 17 + 18 + 9 + 60 + 300 + 0 + 120 = 524; abbonamenti 6 × 39 + 42 = 276
        precondition(p.gruppo("sanitarie")?.totale == 524 && p.gruppo("abbonamentoTrasporti")?.totale == 276 && p.segnato == 800, "\(p.gruppi.map { ($0.voce, $0.totale) })")
        // senza CU: (524 − 129) × 19% + 250 × 19% = 122,55 → 123
        precondition(p.finoA == 123 && p.risultato == nil && p.gruppo("sanitarie")?.vale == 75, "\(p.finoA) \(String(describing: p.gruppo("sanitarie")?.vale))")
        // il file del Sistema TS non c'è ancora: per le spese mediche non manca nessun documento, per l'abbonamento sì
        precondition(p.documentiMancanti.count == 7 && p.documentiMancanti.allSatisfy { $0.voce == "abbonamentoTrasporti" })
        // oltre il massimo di 250 € gli altri documenti non servono: bastano i più grandi
        v.paga(g(2027, 7, 11), 60, "ATM Milano", "Trasporti", "Mezzi pubblici").voceFiscale = "abbonamentoTrasporti"
        precondition(v.prospetto(2027, oggi: oggi).documentiMancanti.count == 6 && v.prospetto(2027, oggi: oggi).gruppo("abbonamentoTrasporti")!.spese.filter { $0.prova == .nonServe }.count == 2)

        // sotto la franchigia non si fanno domande inutili
        let poche = Vita()
        poche.paga(g(2027, 2, 3), 60, "Farmacia", "Salute", "Farmacia")
        precondition(poche.prospetto(2027).domande.isEmpty && poche.prospetto(2027).sottoFranchigia == ["sanitarie": 60])
        poche.paga(g(2027, 2, 4), 70, "Farmacia", "Salute", "Farmacia")
        // sopra la franchigia le farmacie non fanno domande: le chiarisce il file del Sistema TS
        precondition(poche.prospetto(2027).domande.isEmpty && poche.prospetto(2027).farmacie.first?.movimenti.count == 2 && poche.prospetto(2027).sottoFranchigia.isEmpty)
        // treni: i biglietti cambiano prezzo e non si chiede; un importo che torna ogni mese sì; un "no" vale anche per le cifre più basse
        for (m, x) in [(1, 23.0), (2, 31), (3, 45), (4, 58)] { poche.paga(g(2027, m, 9), x, "Trenitalia", "Trasporti", "Treni e pullman") }
        precondition(poche.prospetto(2027).domande.isEmpty)
        for m in 1...3 { poche.paga(g(2027, m, 1), 64.5, "Trenitalia", "Trasporti", "Treni e pullman") }
        let treno = poche.prospetto(2027).domande
        precondition(treno.count == 1 && treno[0].movimenti.count == 3)
        SpeseFiscali.rispondi(treno[0], voce: "no", in: poche.ctx)
        precondition(Contabilita.movimenti(anno: 2027, in: poche.ctx).filter { $0.titolo == "Trenitalia" }.allSatisfy { $0.voceFiscale == "no" })
        // un sì in treno vale solo per la stessa cifra: gli altri viaggi restano biglietti
        for m in 1...3 { poche.paga(g(2027, m, 2), 88.4, "Trenord", "Trasporti", "Treni e pullman") }
        let viaggio = poche.paga(g(2027, 2, 20), 90, "Trenord", "Trasporti", "Treni e pullman")
        SpeseFiscali.rispondi(poche.prospetto(2027).domande[0], voce: "abbonamentoTrasporti", in: poche.ctx)
        let rinnovo = poche.paga(g(2027, 4, 2), 88.4, "Trenord", "Trasporti", "Treni e pullman")
        Fisco.aggiorna(in: poche.ctx, oggi: g(2027, 5, 1))
        precondition(viaggio.voceFiscale.isEmpty && rinnovo.voceFiscale == "abbonamentoTrasporti" && poche.prospetto(2027).gruppo("abbonamentoTrasporti")?.totale == Decimal(string: "353.6"))
        // una polizza vale solo per la parte di rischio: zero finché l'utente non la scrive
        let polizza = poche.paga(g(2027, 3, 4), 400, "Compagnia", "Altro", "Assicurazione vita")
        SpeseFiscali.rispondi(poche.prospetto(2027).domande.first { $0.tipo == .polizzaVita }!, voce: "vitaInfortuniDal2025", in: poche.ctx)
        precondition(polizza.quotaFiscale() == 0)
        polizza.importoFiscale = 150
        precondition(poche.prospetto(2027).gruppo("vitaInfortuniDal2025")?.vale == 29)   // 150 × 19% = 28,5
    }

    // MARK: File del Sistema TS

    private static func file() {
        let v = Vita(), oggi = g(2027, 3, 1)
        // comprata senza dare il codice fiscale: nel file non c'è, e non si chiede nulla
        v.paga(g(2026, 4, 20), 200, "Farmacia Senza Codice", "Salute", "Farmacia")
        func doc(_ id: String, _ giorno: Date, _ chi: String, _ totale: Decimal, _ voci: [(String, Decimal)], tracciato: Bool? = true) -> DocumentoTS {
            DocumentoTS(id: id, pagamento: calendario.startOfDay(for: giorno), numero: id, erogatore: chi, partitaIva: "", tracciato: tracciato, totale: totale, voci: voci.map { .init(tipo: $0.0, importo: $0.1) })
        }
        let farmacia = v.paga(g(2026, 4, 4), 30, "Farmacia Centrale", "Salute", "Farmacia"), integratori = v.paga(g(2026, 4, 9), 50, "Farmacia Centrale", "Salute", "Farmacia")
        let visita = v.paga(g(2026, 5, 6), 120, "Dott Neri", "Salute", "Visite ed esami"), detto = v.paga(g(2026, 6, 6), 40, "Farmacia Verdi", "Salute", "Farmacia")
        let fuori = v.paga(g(2026, 7, 7), 200, "Studio Bianchi", "Salute", "Dentista")
        // pagato il 30 dicembre 2026, registrato dalla banca il 2 gennaio 2027
        let cavallo = v.paga(g(2027, 1, 2), 77, "Studio Gialli", "Salute", "Visite ed esami")
        detto.voceFiscale = "sanitarie"
        fuori.voceFiscale = "sanitarie"
        let documenti = [
            doc("1", g(2026, 4, 4), "FARMACIA CENTRALE SNC", 30, [("FC - Farmaco", 22), ("AA - Altre spese", 8)]),
            doc("2", g(2026, 4, 9), "FARMACIA CENTRALE SNC", 50, [("AA - Altre spese", 50)]),
            doc("3", g(2026, 5, 5), "NERI MARIO DOTT", 120, [("SR - Visita", 120)], tracciato: false),
            doc("4", g(2026, 6, 6), "FARMACIA VERDI", 40, [("FC - Farmaco", 25), ("AA - Altre spese", 15)]),
            doc("5", g(2026, 8, 8), "ASL", 36, [("TK - Ticket", 36)], tracciato: false),
            doc("6", g(2026, 9, 9), "DOTT VIOLA", 90, [("SP - Prestazioni sanitarie", 90)], tracciato: false),
            doc("7", g(2026, 12, 30), "STUDIO GIALLI", 77, [("SR - Visita", 77)]),
        ]
        precondition(Fisco.importa(documenti, in: v.ctx, oggi: oggi) == [2026: 7])
        // il file risponde da solo: farmaci sì con la parte giusta, integratori no, visita sì perché l'app ha visto la carta
        precondition(farmacia.quotaFiscale() == 22 && integratori.voceFiscale == "no" && visita.voceFiscale == "sanitarie" && detto.quotaFiscale() == 25, "\(detto.quotaFiscale())")
        var p = v.prospetto(2026, oggi: oggi)
        // 22 + 120 + 25 + 200 + 36 (ticket senza movimento) + 77 (a cavallo) = 480
        precondition(p.gruppo("sanitarie")?.totale == 480, "\(p.gruppi.flatMap(\.spese).map { ($0.nome, $0.importo) })")
        precondition(v.prospetto(2027, oggi: oggi).gruppo("sanitarie") == nil && cavallo.voceFiscale == "sanitarie", "la spesa a cavallo d'anno è contata due volte")
        precondition(p.documentiDaChiedere.map(\.id) == ["6"] && p.domande.isEmpty && p.fileCompleto && p.farmacie.map(\.esercente) == ["Farmacia Senza Codice"])
        // un file scaricato durante l'anno non dice ancora cosa manca
        v.dati(2026) { $0.tsImportatoIl = g(2026, 10, 1) }
        precondition(!v.prospetto(2026, oggi: oggi).fileCompleto && !v.prospetto(2026, oggi: oggi).differenze.contains { $0.id.hasPrefix("assente") } && v.prospetto(2026, oggi: oggi).documentiMancanti.isEmpty)
        v.dati(2026) { $0.tsImportatoIl = oggi }
        // il medico ha scritto contanti ma l'app ha visto la carta; il dentista manca dal file
        precondition(Set(p.differenze.map(\.id.first)) == ["c", "a"] && p.differenze.count == 2, "\(p.differenze.map(\.id))")
        precondition(p.documentiMancanti.count == 1 && p.documentiMancanti[0].movimento === fuori)
        // struttura convenzionata: la risposta resta anche riscaricando il file
        v.dati(2026) { d in d.ts[d.ts.firstIndex { $0.id == "6" }!].convenzionata = "si" }
        Fisco.importa(documenti, in: v.ctx, oggi: oggi)
        p = v.prospetto(2026, oggi: oggi)
        precondition(p.gruppo("sanitarie")?.totale == 570 && p.documentiDaChiedere.isEmpty)
        // l'utente aveva detto no a una farmacia che invece ha comunicato farmaci: si segnala, non si decide per lui
        farmacia.voceFiscale = "no"
        p = v.prospetto(2026, oggi: oggi)
        precondition(p.gruppo("sanitarie")?.totale == 548 && !p.differenze.contains { $0.id.hasPrefix("esclusa") }, "4 € di detrazione non valgono una segnalazione")
        visita.voceFiscale = "no"
        p = v.prospetto(2026, oggi: oggi)
        precondition(p.differenze.first { $0.id.hasPrefix("esclusa") }.map(p.recupera) == 23)   // 120 × 19%
        // un documento di un altro anno finito nel file si aggiunge al suo anno, senza buttare ciò che c'era né farlo sembrare completo
        let altroAnno = Vita(), vecchi = [doc("a", g(2025, 3, 3), "DOTT ROSA", 80, [("SR - Visita", 80)]), doc("b", g(2025, 4, 4), "DOTT ROSA", 90, [("SR - Visita", 90)])]
        Fisco.importa(vecchi, in: altroAnno.ctx, oggi: g(2026, 3, 1))
        precondition(Fisco.importa(documenti + [vecchi[1], doc("c", g(2025, 12, 30), "DOTT ROSA", 70, [("SR - Visita", 70)])], in: altroAnno.ctx, oggi: oggi) == [2026: 7, 2025: 2])
        let prima = ArchivioFiscale.dati(2025, in: altroAnno.ctx)
        precondition(prima.ts.map(\.id) == ["c", "b", "a"] && prima.tsImportatoIl == g(2026, 3, 1) && ArchivioFiscale.dati(2026, in: altroAnno.ctx).tsImportatoIl == oggi)
        // a gennaio 2027 chi inizia non ha movimenti del 2026: bastano i documenti
        let nuovo = Vita()
        Fisco.importa(documenti, in: nuovo.ctx, oggi: oggi)
        p = nuovo.prospetto(2026, oggi: oggi)
        precondition(p.movimentiDal == nil && p.gruppo("sanitarie")?.totale == 22 + 25 + 36 + 77 && p.documentiDaChiedere.count == 2, "\(String(describing: p.gruppo("sanitarie")?.totale))")
        // una visita sola in contanti, sotto la franchigia: qualunque risposta non cambierebbe nulla
        let poco = Vita()
        Fisco.importa([documenti[5]], in: poco.ctx, oggi: oggi)
        p = poco.prospetto(2026, oggi: oggi)
        precondition(p.documentiDaChiedere.isEmpty && p.numeroDomande == 0 && p.sottoFranchigia == ["sanitarie": 90])
        // il veterinario in contanti non vale; se il file sbaglia e l'utente aveva usato la carta, sì
        Fisco.importa([doc("8", g(2026, 3, 3), "AMBULATORIO VETERINARIO", 300, [("SV - Spese veterinarie", 300)], tracciato: false)], in: poco.ctx, oggi: oggi)
        precondition(poco.prospetto(2026, oggi: oggi).gruppo("veterinarie") == nil && poco.prospetto(2026, oggi: oggi).documentiDaChiedere.count == 1)
        poco.dati(2026) { $0.ts[0].convenzionata = "si" }
        precondition(poco.prospetto(2026, oggi: oggi).gruppo("veterinarie")?.totale == 300)
    }

    // MARK: Conti con la CU

    private static func conti() {
        // esempio 2 della ricerca: 24.000 €, mediche 629, abbonamento oltre il massimo, veterinario 600 → rimborso 222
        let v = Vita()
        v.paga(g(2026, 2, 2), 629, "Dentista", "Salute", "Dentista").voceFiscale = "sanitarie"
        for m in 1...12 { v.paga(g(2026, m, 3), 39, "ATM", "Trasporti", "Mezzi pubblici").voceFiscale = "abbonamentoTrasporti" }
        v.paga(g(2026, 5, 5), 600, "Veterinario", "Animali domestici", "Veterinario").voceFiscale = "veterinarie"
        v.dati(2026) { $0.cu = [ProvaCU.semplice] }
        var p = v.prospetto(2026)
        precondition(p.statoCU == .torna && p.risultato?.totale == 222 && p.valoreSpese == 222 && p.perse == 0 && p.risultato?.regionale == 0, "\(String(describing: p.risultato))")
        func campo(_ rigo: String, _ colonna: Int?) -> String? { p.righe.first { $0.rigo == rigo }?.campi.first { $0.colonna == colonna }?.valore }
        // nel modello si scrivono gli importi prima della franchigia, tagliati al massimo
        precondition(campo("E1", 2) == "629" && campo("E8", 1) == "29" && campo("E8", 2) == "550" && campo("E9", 1) == "40" && campo("E9", 2) == "250")
        precondition(p.righe.first { $0.rigo == "C1" }?.cifra == Decimal(24_000).euroInteri && p.righe.first { $0.rigo == "C14" }?.cifra == nil && p.righe.first { $0.rigo == "E8" }?.cifra == Decimal(550).euroInteri)
        precondition(campo("C1", 3) == "24000" && campo("C9", nil) == "2244" && campo("C5", 1) == "365" && campo("28", nil) == "222" && campo("91", nil) == "-222")
        // una CU con un numero sbagliato, o qualcosa che il calcolo non comprende: niente stima
        v.dati(2026) { $0.cu[0][21] = 0 }
        p = v.prospetto(2026)
        precondition(p.risultato == nil && p.finoA == 222 && !p.righe.contains { $0.quadro == "730-3" })
        v.dati(2026) { $0.cu[0][21] = 2_244; $0.situazione.familiariACarico = true }
        precondition(v.prospetto(2026).risultato == nil && v.prospetto(2026).nonCoperto.count == 1)
        // il datore aveva già detratto 500 € di mediche: vale la cifra più alta, non la somma
        v.dati(2026) { d in d.situazione.familiariACarico = false; for (k, x) in [341: 1, 342: 500, 374: 0, 375: 2_173, 21: 2_173] as [Int: Decimal] { d.cu[0][k] = x } }
        p = v.prospetto(2026)
        precondition(p.statoCU == .torna && campo("E1", 2) == "629" && p.risultato?.totale == 151, "\(p.statoCU) \(String(describing: p.risultato?.totale))")   // 222 − 71 già avuti

        // esempio 1: 12.000 €, 28 anni, affitto 6.000, mediche 629 → 1.200 più le addizionali trattenute, e i 95 € delle mediche si perdono
        let giovane = Vita()
        giovane.paga(g(2026, 2, 2), 629, "Dentista", "Salute", "Dentista").voceFiscale = "sanitarie"
        for m in 1...12 { giovane.paga(g(2026, m, 1), 500, "Bianchi", "Casa e bollette", "Affitto").voceFiscale = VoceSpeciale.affitto }
        giovane.dati(2026) { d in
            d.cu = [CU(punti: [1: 12_000, 6: 365, 21: 805, 22: 148, 26: 18, 27: 42, 361: 2_760, 367: 1_955, 374: 1_955, 375: 805, 390: 1, 391: 1_200, 718: 1, 719: 12_000, 721: 365, 724: 1, 725: 636])]
            d.situazione.annoNascita = 1998
            d.situazione.inAffitto = true
            d.situazione.affitto = .init(dal: g(2025, 3, 1), casaDeiGenitori: false)
        }
        p = giovane.prospetto(2026)
        precondition(p.affitto?.codice == 4 && p.affitto?.canone == 6_000 && p.affitto?.giorni == 365 && p.risultato?.irpef == -1_200, "\(String(describing: p.affitto)) \(String(describing: p.risultato))")
        precondition(p.risultato?.totale == 1_200 + 148 + 60 && p.perse == 95 && p.segnato == 629 && p.finoA == 1_295, "\(String(describing: p.risultato)) \(p.perse) \(p.finoA)")
        precondition(campo("E71", 1) == "4" && campo("E71", 2) == "365" && campo("E71", 4) == "6000" && campo("58", nil) == "395")
        // le condizioni: età, anni di contratto, casa dei genitori, trasferimento
        func tipi(_ a: DatiFiscali.Affitto, _ nascita: Int?, _ anno: Int) -> [Int] { Prospetto.affittiPossibili(a, annoNascita: nascita, anno: anno, regole: .attuali) }
        let casa = DatiFiscali.Affitto(dal: g(2025, 3, 1), canone: 6_000, casaDeiGenitori: false)
        precondition(tipi(casa, 1998, 2028) == [1, 4] && tipi(casa, 1998, 2029) == [1] && tipi(casa, 1995, 2026) == [1, 4] && tipi(casa, 1995, 2027) == [1] && tipi(casa, nil, 2026) == [1])
        // chi compiva 31 anni nell'anno della firma: dipende dal giorno, e si chiede
        precondition(tipi(casa, 1994, 2025) == [1] && tipi(.init(dal: g(2025, 3, 1), canone: 6_000, casaDeiGenitori: false, primaDelCompleanno: true), 1994, 2025) == [1, 4]
                     && tipi(.init(dal: g(2025, 3, 1), canone: 6_000, casaDeiGenitori: false, primaDelCompleanno: true), 1994, 2026) == [1])
        precondition(tipi(.init(dal: g(2025, 3, 1), canone: 6_000, concordato: true, casaDeiGenitori: true, trasferito: 2025), 1998, 2027) == [2, 0])

        // esempio 3: 35.000 € e 2.000 € versati al fondo → 660, più 2.000 × 500/35.000 = 29 di addizionale regionale; la comunale (11) resta sotto i 12 €
        let fondo = Vita(), strumento = Strumento(nome: "Fondo", isin: "", tipo: .fondoPensione, piattaforma: "Fondo pensione")
        fondo.ctx.insert(strumento)
        strumento.fondoPensioneItaliano = true
        for (importo, natura, conMovimento) in [(2_000.0, "", true), (300, "bustaPaga", false), (900, "tfr", false), (400, "", false)] {
            let o = Operazione(data: g(2026, 6, 6), tipo: .versamento, quote: 0, prezzo: 0, importo: importo)
            fondo.ctx.insert(o)
            o.strumento = strumento
            o.natura = natura
            if conMovimento { o.movimento = fondo.paga(g(2026, 6, 6), importo, "Fondo", "Altro", tipo: .investimento) }
        }
        fondo.dati(2026) { $0.cu = [CU(punti: [1: 35_000, 6: 365, 21: 6_758, 22: 500, 26: 60, 27: 140, 361: 8_750, 367: eur("1367.24"), 368: 625, 374: eur("1992.24"), 375: eur("6757.76"), 390: 2, 412: 300, 718: 1, 719: 35_000, 721: 365, 724: 2])] }
        p = fondo.prospetto(2026)
        precondition(p.risultato?.irpef == -660 && p.risultato?.regionale == -29 && p.risultato?.comunale == 0 && p.versamentiDaChiedere.count == 1, "\(p.statoCU) \(String(describing: p.risultato))")
        // una risposta sola per tutti i versamenti del fondo, anche per quelli che arriveranno; si può annullare
        let indietro = SpeseFiscali.rispondi(versamenti: p.versamentiDaChiedere[0], natura: "bustaPaga", in: fondo.ctx)
        let nuovo = Operazione(data: g(2026, 9, 6), tipo: .versamento, quote: 0, prezzo: 0, importo: 100)
        fondo.ctx.insert(nuovo)
        nuovo.strumento = strumento
        precondition(fondo.prospetto(2026).bustaPaga == 800 && fondo.prospetto(2026).versamentiDaChiedere.isEmpty)
        Fisco.aggiorna(in: fondo.ctx, oggi: g(2026, 12, 1))
        precondition(nuovo.natura == "bustaPaga")
        fondo.ctx.delete(nuovo)
        indietro()
        precondition(fondo.prospetto(2026).versamentiDaChiedere.first?.count == 1 && fondo.prospetto(2026).bustaPaga == 300)
        // spazio rimasto: 5.300 − 2.000 − 300 dalla busta paga − 400 da chiarire; il TFR non conta
        precondition(Fisco.spazioFondoPensione(p) == 2_600 && Fisco.limiteFondoPensione(anno: 2025) == 5_164.57 && Fisco.limiteFondoPensione(anno: 2027) == 5_300)
        precondition(Fisco.aliquota(anno: 2027, in: fondo.ctx) == 33 && campo("E27", 1) == "300" && campo("E27", 2) == "2000")
        // un'aliquota scritta a mano vale più della stima
        fondo.dati(2026) { $0.situazione.aliquotaRegionale = 2 }
        precondition(fondo.prospetto(2026).risultato?.regionale == -40)

        // esempio 4: due datori che non si sono parlati → 6.666 da pagare, più 2.666 di primo acconto; a novembre altri 4.000
        let due = Vita()
        func meta(_ giorni: Decimal, _ ritenute: Decimal, _ lavoro: Decimal, _ cuneo: Decimal) -> CU {
            CU(punti: [1: 30_000, 6: giorni, 21: ritenute, 361: 7_100, 367: lavoro, 368: cuneo, 374: lavoro + cuneo, 375: ritenute, 390: 2, 718: 1, 719: 30_000, 721: giorni, 724: 2])
        }
        due.dati(2026) { $0.cu = [meta(182, eur("5670.59"), eur("930.78"), eur("498.63")), meta(183, eur("5662.98"), eur("935.65"), eur("501.37"))] }
        p = due.prospetto(2026)
        precondition(p.risultato?.totale == -9_332 && p.risultato?.secondoAcconto == 4_000 && p.addizionaliIncerte && p.righe.filter { $0.rigo.hasPrefix("C") }.prefix(2).map(\.rigo) == ["C1", "C2"], "\(String(describing: p.risultato))")
        // premi di risultato: rigo C4 anche se l'imposta è già stata trattenuta; il quarto reddito va in un secondo modulo
        var quattro = (0..<4).map { _ in CU(punti: [1: 6_000, 6: 90, 361: 1_380]) }
        quattro[0].punti.merge([411: 3, 413: 100]) { $1 }
        quattro[1].punti.merge([571: 3, 572: 900, 576: 9]) { $1 }
        due.dati(2026) { $0.cu = quattro }
        p = due.prospetto(2026)
        precondition(p.righe.filter { $0.quadro == "C" }.prefix(5).map(\.rigo) == ["C1", "C2", "C3", "C1 (modulo 2)", "C4"], "\(p.righe.map(\.rigo))")
        precondition(campo("C4", 1) == "3" && campo("C4", 3) == "900" && campo("C4", 4) == "9" && campo("C4", 8) == "X" && campo("C4", 7) == nil && campo("E28", 2) == "100")
        // università privata: senza area e zona il massimo non si conosce
        let studente = Vita()
        studente.paga(g(2026, 9, 9), 5_000, "Ateneo", "Istruzione", "Scuola e università").voceFiscale = "universitaNonStatale"
        studente.dati(2026) { $0.cu = [ProvaCU.semplice] }
        precondition(studente.prospetto(2026).risultato == nil)
        studente.dati(2026) { $0.situazione.universita = .init(area: "umanisticoSociale", zona: "nord") }
        precondition(studente.prospetto(2026).risultato?.totale == 608)   // 3.200 × 19%
        // mutuo: contano gli interessi della certificazione, non le rate
        let casaMia = Vita()
        for m in 1...12 { casaMia.paga(g(2026, m, 1), 700, "Banca", "Casa e bollette", "Mutuo").voceFiscale = VoceSpeciale.mutuo }
        casaMia.dati(2026) { $0.cu = [ProvaCU.semplice]; $0.situazione.mutuo = .init(annoContratto: 2023, interessi: 1_000) }
        p = casaMia.prospetto(2026)
        precondition(p.risultato?.totale == 190 && p.segnato == 1_000 && campo("E7", 1) == "48" && p.gruppo("mutuo")?.spese.count == 12, "\(p.gruppi)")
    }

    // MARK: Otto dichiarazioni rifatte a mano

    /// Calcolate in Python dalla specifica, senza guardare né il motore né il file delle regole. Qui passano da tutta l'app: movimenti,
    /// domande, CU con i risultati che scriverebbe il datore, righi e parole.
    private static func dichiarazioni() {
        /// `netta` è anche ciò che il datore ha trattenuto; `bonus` è il trattamento integrativo, `somma` la somma esente già in busta.
        func cu(_ reddito: Decimal, _ giorni: Decimal, lorda: Decimal, lavoro: String, cuneo: Decimal = 0, detrazioni: String, netta: String, bonus: String = "0", somma: Decimal = 0, _ altri: [Int: Decimal] = [:]) -> CU {
            CU(punti: [1: reddito, 6: giorni, 21: eur(netta), 361: lorda, 367: eur(lavoro), 368: cuneo, 374: eur(detrazioni), 375: eur(netta), 390: bonus == "0" ? 2 : 1, 391: eur(bonus),
                       718: 1, 719: reddito, 721: giorni, 724: somma > 0 ? 1 : 2, 725: somma].merging(altri) { $1 }.filter { $0.value != 0 })
        }
        func rispondi(_ v: Vita, _ tipo: DomandaFiscale.Tipo, _ voce: String) {
            let p = v.prospetto(2026)
            SpeseFiscali.rispondi((p.domande + p.farmacie).first { $0.tipo == tipo }!, voce: voce, in: v.ctx)
        }
        func righi(_ p: Prospetto, _ attesi: [Int: Decimal]) { for (r, x) in attesi { precondition(p.esito[r] == x, "rigo \(r): \(p.esito[r]), atteso \(x)") } }

        // 1. apprendista assunto a settembre: nel 730 la detrazione minima di 690 € è intera (37 €), più 32 € per una visita di 300 €
        var v = Vita()
        v.paga(g(2026, 10, 7), 300, "Studio Medico", "Salute", "Visite ed esami")
        rispondi(v, .cura, "sanitarie")
        v.dati(2026) { $0.cu = [cu(5_500, 122, lorda: 1_265, lavoro: "653.45", detrazioni: "653.45", netta: "611.55", bonus: "401.10", somma: 264, [22: 68, 27: 30])] }
        var p = v.prospetto(2026)
        righi(p, [16: 1_265, 25: 690, 28: 32, 50: 543, 60: -69, 65: 264, 68: 401])
        precondition(p.risultato?.totale == 69 && p.valoreSpese == 32, "\(p.statoCU) \(String(describing: p.risultato))")

        // 2. due lavori uno dopo l'altro (151 e 214 giorni): di IRPEF tornano 585 €, ma i bonus erano per redditi più bassi e si restituiscono
        v = Vita()
        v.dati(2026) { $0.cu = [cu(10_000, 151, lorda: 2_300, lavoro: "808.78", detrazioni: "808.78", netta: "1491.22", bonus: "496.44", somma: 480),
                                cu(16_000, 214, lorda: 3_680, lavoro: "1763.81", detrazioni: "1763.81", netta: "1916.19", somma: 768)] }
        p = v.prospetto(2026)
        righi(p, [16: 5_980, 25: 2_158, 34: 1_000, 50: 2_822, 60: -585, 67: 1_248, 70: 496, 91: 1_159])
        precondition(p.risultato?.totale == -1_159 && p.testata().note.contains { $0.contains("più datori") } && p.giorniDaChiarire.count == 1 && p.numeroDomande == 1)
        func campo(_ rigo: String, _ colonna: Int?) -> String? { p.righe.first { $0.rigo == rigo }?.campi.first { $0.colonna == colonna }?.valore }
        // nel rigo C14 un codice vale 1 se almeno una CU dice 1, qualunque sia la prima
        v.dati(2026) { $0.cu.reverse() }
        p = v.prospetto(2026)
        precondition(campo("C14", 1) == "1" && campo("C14", 2) == "496" && campo("C14", 9) == "1" && campo("C5", 1) == "365" && p.risultato?.totale == -1_159)
        // se per 100 giorni li aveva tutti e due, i giorni sono 265: detrazione 2.093,02 × 265/365 + 65 = 1.584,61, taglio del cuneo 726,03
        v.dati(2026) { $0.cu[1].insieme = true; $0.cu[1].giorniInsieme = 100 }
        p = v.prospetto(2026)
        righi(p, [25: 1_585, 34: 726, 50: 3_669])
        precondition(p.statoCU == .torna && campo("C5", 1) == "265" && campo("C14", 8) == "265" && p.numeroDomande == 0)
        v.dati(2026) { $0.cu[1].giorniInsieme = nil }
        precondition(v.prospetto(2026).ingresso.giorni == 214, "senza sapere quanti giorni, la stima più bassa")

        // 3. stipendio basso: non c'è imposta da cui togliere i 165 € del dentista, e l'app lo dice
        v = Vita()
        v.paga(g(2026, 5, 7), 1_000, "Studio Bianchi", "Salute", "Dentista")
        rispondi(v, .cura, "sanitarie")
        v.dati(2026) { $0.cu = [cu(8_000, 365, lorda: 1_840, lavoro: "1955", detrazioni: "1840", netta: "0", somma: 568)] }
        p = v.prospetto(2026)
        righi(p, [16: 1_840, 25: 1_955, 28: 165, 50: 0, 68: 0, 65: 568])
        precondition(p.risultato?.totale == 0 && p.perse == 165 && p.valoreSpese == 0 && p.testata().rimborso == nil && p.testata().note.contains { $0.contains("non cambiano nulla") }, "\(p.statoCU) \(p.testata())")

        // 4. affitto da giovane: 27 anni, contratto da luglio firmato in due, 8.400 € l'anno → 1.680 × 184/365 × 50% = 423
        v = Vita()
        v.dati(2026) { d in
            d.cu = [cu(14_000, 365, lorda: 3_220, lavoro: "1955", detrazioni: "1955", netta: "1265", bonus: "1200", somma: 742, [22: 180, 27: 90])]
            (d.situazione.inAffitto, d.situazione.annoNascita) = (true, 1999)
            d.situazione.affitto = .init(dal: g(2026, 7, 1), canone: 8_400, firmatari: 2, casaDeiGenitori: false)
        }
        p = v.prospetto(2026)
        righi(p, [37: 423, 50: 842, 58: 0])
        precondition(p.risultato?.totale == 423 && campo("E71", 1) == "4" && campo("E71", 2) == "184" && campo("E71", 3) == "50" && campo("E71", 4) == "8400")
        // con 22.000 € la detrazione dei giovani non spetta: resta quella del canone libero, 150 × 184/365 × 50% = 38
        v.dati(2026) { $0.cu = [cu(22_000, 365, lorda: 5_060, lavoro: "2459.19", cuneo: 1_000, detrazioni: "3459.19", netta: "1600.81")] }
        p = v.prospetto(2026)
        precondition(p.risultato?.totale == 38 && campo("E71", 1) == "1", "\(String(describing: p.risultato)) \(String(describing: p.affitto))")

        // 5. fondo pensione oltre il limite: 1.500 già dedotti in busta e 4.500 versati da sé → ne contano 3.800
        v = Vita()
        let fondo = Strumento(nome: "Fondo", isin: "", tipo: .fondoPensione, piattaforma: "Fondo")
        v.ctx.insert(fondo)
        fondo.fondoPensioneItaliano = true
        for m in 1...9 {
            let o = Operazione(data: g(2026, m, 15), tipo: .versamento, quote: 0, prezzo: 0, importo: 500)
            v.ctx.insert(o)
            (o.strumento, o.movimento) = (fondo, v.paga(g(2026, m, 15), 500, "Fondo", "Altro", tipo: .investimento))
        }
        v.dati(2026) { $0.cu = [cu(32_000, 365, lorda: 7_760, lavoro: "1627.57", cuneo: 1_000, detrazioni: "2627.57", netta: "5132.43", [22: 640, 26: 80, 27: 176, 412: 1_500])] }
        p = v.prospetto(2026)
        righi(p, [13: 3_800, 14: 28_200, 16: 6_506, 50: 3_878, 91: -1_254])
        precondition(p.risultato?.totale == 1_360 && p.risultato?.regionale == -76 && p.risultato?.comunale == -30 && Fisco.spazioFondoPensione(p) == 0, "\(String(describing: p.risultato))")

        // 6. contanti: valgono i farmaci (200) e la ASL (150), non il fisioterapista, il veterinario e l'abbonamento
        v = Vita()
        v.paga(g(2026, 2, 3), 200, "Farmacia Centrale", "Salute", contanti: true)   // scritta a mano, senza dettaglio
        v.paga(g(2026, 3, 3), 500, "Fisioterapista", "Salute", "Visite ed esami", contanti: true)
        v.paga(g(2026, 4, 3), 150, "Ospedale", "Salute", "Visite ed esami", contanti: true)
        v.paga(g(2026, 5, 3), 300, "Clinica", "Salute", "Visite ed esami")
        v.paga(g(2026, 6, 3), 180, "Ambulatorio", "Animali domestici", "Veterinario", contanti: true)
        v.paga(g(2026, 7, 3), 240, "ATM", "Trasporti", "Mezzi pubblici", contanti: true).voceFiscale = "abbonamentoTrasporti"
        for (tipo, voce) in [(.farmacia, "sanitarie"), (.curaInContanti, "no"), (.curaInContanti, "sanitarie"), (.cura, "sanitarie"), (.veterinarioInContanti, "no")] as [(DomandaFiscale.Tipo, String)] { rispondi(v, tipo, voce) }
        v.dati(2026) { $0.cu = [cu(18_000, 365, lorda: 4_140, lavoro: "2825.35", detrazioni: "2825.35", netta: "1314.65", somma: 864)] }
        p = v.prospetto(2026)
        precondition(p.risultato?.totale == 99 && p.segnato == 650 && p.gruppi.map(\.voce) == ["sanitarie"] && p.numeroDomande == 0, "\(p.gruppi.map { ($0.voce, $0.totale) }) \(String(describing: p.risultato))")

        // 7. dentista diviso a metà (600), fisioterapia rimborsata da una polizza propria (resta tutta: 400), visita rimborsata dal lavoro (0)
        v = Vita()
        v.paga(g(2026, 2, 3), 1_200, "Dentista", "Salute", "Dentista").quotaAltri = 600
        let fisio = v.paga(g(2026, 3, 3), 400, "Fisioterapista", "Salute", "Visite ed esami")
        fisio.rimborsato = 250
        v.paga(g(2026, 4, 3), 90, "Clinica", "Salute", "Visite ed esami").rimborsato = 90
        for _ in 1...3 { rispondi(v, .cura, "sanitarie") }
        v.dati(2026) { $0.rimborsiDaPolizza = [fisio.identitaFiscale]; $0.cu = [cu(29_000, 365, lorda: 6_770, lavoro: "1888.10", cuneo: 1_000, detrazioni: "2888.10", netta: "3881.90")] }
        p = v.prospetto(2026)
        precondition(p.risultato?.totale == 165 && p.segnato == 1_000, "\(p.segnato) \(String(describing: p.risultato))")

        // 8. conto estero: media 7.570,11 €, massimo 17.000 → tassa di 34 €; di un conto in due la media propria è sotto i 5.000, ma si dichiara lo stesso
        v = Vita()
        let lontano = Conto(nome: "Lontano", tipo: .corrente, istituto: "Lontano")
        v.ctx.insert(lontano)
        (lontano.paese, lontano.sostitutoImposta) = ("LT", "no")
        for (d, x, tipo, categoria) in [(g(2026, 1, 1), 4_000, .giroconto, ""), (g(2026, 3, 1), 13_000, .giroconto, ""), (g(2026, 6, 1), -12_500, .giroconto, ""),
                                        (g(2026, 12, 31), 90, .entrata, "Interessi e dividendi"), (g(2027, 1, 9), -1, .giroconto, "")] as [(Date, Double, TipoMovimento, String)] {
            let m = Movimento(data: d, importo: x, tipo: tipo, titolo: "x", origine: .manuale, stato: .confermato)
            v.ctx.insert(m)
            m.conto = lontano
            m.categoria = Classificatore.categoria(nome: categoria, in: v.ctx)
        }
        var r = v.prospetto(2026, oggi: g(2027, 1, 10)).estero[0]
        precondition(abs(r.saldi!.media - 7_570.11) < 0.01 && r.saldi!.massimo == 17_000 && r.saldi!.iniziale == 4_000 && r.esito == .serve(ivafe: 34) && EsteroFiscale.imposta(r, Regole730.attuali.estero) == 23, "\(r)")
        lontano.quota = 0.5
        r = v.prospetto(2026, oggi: g(2027, 1, 10)).estero[0]
        precondition(r.esito == .serve(ivafe: 0) && r.redditi == ["G": 45] && EsteroFiscale.imposta(r, Regole730.attuali.estero) == 12, "\(r)")   // 45 × 26% = 11,70
    }

    // MARK: Estero

    private static func estero() {
        let v = Vita(), oggi = g(2027, 2, 1)
        func conto(_ nome: String, _ movimenti: [(Date, Double)], iniziale: Double = 0, sostituto: String = "no", paese: String = "LT", istituto: String? = nil) -> Conto {
            let c = Conto(nome: nome, tipo: .corrente, istituto: istituto ?? nome, saldoIniziale: iniziale)
            v.ctx.insert(c)
            (c.sostitutoImposta, c.paese) = (sostituto, paese)
            for (d, x) in movimenti {
                let m = Movimento(data: d, importo: x, tipo: .giroconto, titolo: "x", origine: .manuale, stato: .confermato)
                v.ctx.insert(m)
                m.conto = c
            }
            // un movimento recente dice che l'app conosce il conto fino a oggi
            let m = Movimento(data: g(2027, 1, 30), importo: 0.01, tipo: .giroconto, titolo: "x", origine: .manuale, stato: .confermato)
            v.ctx.insert(m)
            m.conto = c
            return c
        }
        // 1.000 € fino al 30 giugno, poi 9.000: (1.000 × 181 + 9.000 × 184) / 365 = 5.032,88
        let salito = conto("Salito", [(g(2025, 12, 1), 1_000), (g(2026, 7, 1), 8_000)])
        let s = EsteroFiscale.saldi(salito, anno: 2026, oggi: oggi)!
        precondition(abs(s.media - 5_032.88) < 0.01 && s.massimo == 9_000 && s.iniziale == 1_000 && s.finale == 9_000 && s.giorni == 365 && s.completo, "\(s)")
        let aperto = conto("Aperto", [(g(2026, 7, 5), 6_000)])   // 180 giorni: 34,20 × 180/365 = 16,87
        let picco = conto("Picco", [(g(2025, 12, 1), 500), (g(2026, 3, 1), 9_000), (g(2026, 3, 2), -9_000)])
        let ignoto = conto("Ignoto", [(g(2026, 6, 1), -10)], iniziale: 900)   // a giugno c'era già qualcosa: manca la storia prima
        let trattiene = conto("Trattiene", [(g(2025, 12, 1), 20_000)], sostituto: "si")
        let nuovo = conto("N26", [(g(2025, 12, 1), 10)], sostituto: "", paese: "IT")
        try! v.ctx.save()
        func esito(_ c: Conto, _ anno: Int = 2026) -> EsteroFiscale.Rapporto.Esito? { EsteroFiscale.rapporti(anno: anno, in: v.ctx, oggi: oggi).first { $0.conto === c }?.esito }
        precondition(esito(salito) == .serve(ivafe: 34) && esito(aperto) == .serve(ivafe: 17), "\(String(describing: esito(aperto)))")
        // 9.000 + 6.000 + 9.500 + … supera 15.000 in tutto: si dichiarano anche i conti senza tassa
        precondition(esito(picco) == .serve(ivafe: 0) && esito(trattiene) == .nonServe && esito(nuovo) == .daChiedere && esito(v.conto) == nil)
        for c in [salito, aperto, picco] { c.sostitutoImposta = "si" }
        precondition(esito(ignoto) == .nonEscluso, "con un pezzo di storia mancante non si può dire che non serve")
        let r = EsteroFiscale.rapporti(anno: 2026, in: v.ctx, oggi: oggi).first { $0.conto === nuovo }!
        precondition(r.paese == "DE")
        EsteroFiscale.rispondi(r, sostituto: "", in: v.ctx)
        precondition(esito(nuovo) == .nonEscluso, "«non so» non torna a chiedere e non tranquillizza")
        // il paese dall'IBAN, dalla banca, dalla valuta
        let c = Conto(nome: "Conto", tipo: .corrente, istituto: "Banca Rossi")
        c.iban = "CH93 0076 2011 6238 5295 7"
        precondition(EsteroFiscale.paeseProposto(c, connessioni: []) == "CH")
        c.iban = "IT60X0542811101000000123456"
        precondition(EsteroFiscale.paeseProposto(c, connessioni: []) == "IT")
        c.iban = "123456789012345678"   // alcune banche danno un numero di conto, non un IBAN
        precondition(EsteroFiscale.paeseProposto(c, connessioni: []) == "IT")
        // vicino alla soglia: tra 13.500 e 15.000 di massimo, con la media bassa e tutta la storia
        let w = Vita(), quasi = Conto(nome: "Quasi", tipo: .corrente)
        w.ctx.insert(quasi)
        (quasi.sostitutoImposta, quasi.paese) = ("no", "DE")
        for (d, x) in [(g(2026, 1, 1), 100.0), (g(2026, 5, 1), 13_600), (g(2026, 5, 3), -13_600), (g(2027, 1, 30), 1)] {
            let m = Movimento(data: d, importo: x, tipo: .giroconto, titolo: "x", origine: .manuale, stato: .confermato)
            w.ctx.insert(m)
            m.conto = quasi
        }
        try! w.ctx.save()
        precondition(EsteroFiscale.rapporti(anno: 2026, in: w.ctx, oggi: oggi).first?.esito == .perOraNo(vicino: true))

        // investimenti: sempre nel quadro W; previdenza svizzera senza tassa; una piattaforma italiana non fa domande
        func strumento(_ nome: String, _ tipo: TipoStrumento, _ piattaforma: String, _ valore: Double, valuta: String = "EUR") -> Strumento {
            let s = Strumento(nome: nome, isin: "", tipo: tipo, piattaforma: piattaforma, valuta: valuta)
            w.ctx.insert(s)
            let o = Operazione(data: g(2025, 6, 1), tipo: tipo.quotato ? .acquisto : .versamento, quote: tipo.quotato ? 10 : 0, prezzo: valore / 10, importo: valore)
            w.ctx.insert(o)
            o.strumento = s
            s.ultimoPrezzo = tipo.quotato ? valore / 10 : nil
            return s
        }
        let etf = strumento("ETF", .etf, "Interactive Brokers", 10_000), azione = strumento("Azione", .azione, "Interactive Brokers", 5_000)
        _ = strumento("ETF2", .etf, "Fineco", 3_000)
        let terzo = strumento("3a", .fondoPensione, "Previdenza", 8_000)
        let dividendo = Operazione(data: g(2026, 6, 1), tipo: .dividendo, quote: 0, prezzo: 0, importo: 100)
        w.ctx.insert(dividendo)
        dividendo.strumento = azione
        try! w.ctx.save()
        var tutti = EsteroFiscale.rapporti(anno: 2026, in: w.ctx, oggi: oggi).filter { $0.conto == nil }
        precondition(Set(tutti.map(\.nome)) == ["Interactive Brokers", "Previdenza"] && tutti.allSatisfy { $0.esito == .daChiedere } && tutti.first { $0.nome == "Interactive Brokers" }?.paese == "IE")
        EsteroFiscale.rispondi(tutti.first { $0.nome == "Interactive Brokers" }!, sostituto: "no", in: w.ctx)
        EsteroFiscale.rispondi(tutti.first { $0.nome == "Previdenza" }!, sostituto: "no", paese: "CH", in: w.ctx)
        precondition(etf.paese == "IE" && azione.sostitutoImposta == "no" && terzo.paese == "CH")
        tutti = EsteroFiscale.rapporti(anno: 2026, in: w.ctx, oggi: oggi).filter { $0.conto == nil }
        let broker = tutti.first { $0.nome == "Interactive Brokers" }!, previdenza = tutti.first { $0.nome == "Previdenza" }!
        precondition(broker.esito == .serve(ivafe: 30) && broker.codice == 20 && previdenza.esito == .serve(ivafe: 0) && previdenza.codice == 12, "\(broker.esito) \(previdenza.esito)")
        precondition(EsteroFiscale.imposta(broker, Regole730.attuali.estero) == 26)   // 100 € di dividendi al 26%
        let p = w.prospetto(2026, oggi: oggi), righe = p.righe.filter { $0.quadro == "W" || $0.quadro == "M" }
        precondition(righe.map(\.rigo) == ["W1", "W2", "M31"] && righe[1].campi.contains { $0.colonna == 16 } && righe[2].campi.first?.valore == "H", "\(righe.map { ($0.rigo, $0.campi.map(\.valore)) })")
        let provento = Operazione(data: g(2026, 7, 1), tipo: .dividendo, quote: 0, prezzo: 0, importo: 50)
        w.ctx.insert(provento)
        provento.strumento = etf
        precondition(EsteroFiscale.rapporti(anno: 2026, in: w.ctx, oggi: oggi).first { $0.nome == "Interactive Brokers" }?.redditi == ["H": 100, "B": 50])
    }

    // MARK: Calendario, avvisi, consigli

    private static func calendarioEAvvisi() {
        for s in Fisco.Scadenza.allCases { precondition(Fisco.giorno(s, anno: 2026) != nil, "scadenza non riconosciuta nel file: \(s)") }
        precondition(Fisco.giorno(.cu, anno: 2026)?.breve == g(2027, 3, 16).breve && Fisco.giorno(.ultimoGiorno, anno: 2027)?.breve == g(2028, 9, 30).breve && Fisco.giorno(.documenti, anno: 2026)?.anno == 2032)
        precondition(Fisco.annoDaPreparare(oggi: g(2027, 1, 1)) == 2026 && Fisco.annoDaPreparare(oggi: g(2027, 9, 30)) == 2026 && Fisco.annoDaPreparare(oggi: g(2027, 10, 1)) == 2027)

        let v = Vita()
        precondition(Fisco.avvisi(in: v.ctx, oggi: g(2027, 3, 20)).isEmpty, "chi non usa il 730 non viene disturbato")
        v.paga(g(2026, 5, 5), 300, "Clinica Segreta", "Salute", "Visite ed esami")
        try! v.ctx.save()
        func testi(_ d: Date) -> [String] { Fisco.avvisi(in: v.ctx, oggi: d).map(\.testo) }
        precondition(testi(g(2026, 12, 1)).isEmpty && testi(g(2027, 1, 10)).count == 1 && testi(g(2027, 9, 10)).count == 2)
        // mai nomi, importi o parole che parlino di salute, né negli avvisi né nei promemoria
        let promemoria = Fisco.promemoria(ArchivioFiscale.dati(2026, in: v.ctx), anno: 2026, oggi: g(2027, 1, 10))
        precondition(promemoria.count == 4 && promemoria[0].quando == calendario.date(from: DateComponents(year: 2027, month: 2, day: 9, hour: 10)) && Fisco.promemoria(DatiFiscali(), anno: 2026, oggi: g(2027, 5, 1)).count == 1)
        for t in promemoria.map(\.testo) + [g(2027, 1, 10), g(2027, 2, 10), g(2027, 3, 20), g(2027, 9, 10)].flatMap(testi) {
            precondition(!t.contains("€") && !t.contains("Segreta") && !Classificatore.contiene(Classificatore.normalizza(t), ["sanitarie", "sanitaria", "mediche", "medico", "salute", "cure", "farmaci"]), t)
        }
        v.dati(2026) { $0.inviataIl = g(2027, 6, 1) }
        precondition(testi(g(2027, 9, 10)).isEmpty && Fisco.promemoria(ArchivioFiscale.dati(2026, in: v.ctx), anno: 2026, oggi: g(2027, 1, 10)).isEmpty)

        // consigli: contanti (300 + 200 di cui 200 in contanti: si perdono 200 × 19%), due datori
        let c = Vita(), oggi = g(2027, 11, 20)
        c.paga(g(2027, 5, 5), 300, "Clinica", "Salute", "Visite ed esami").voceFiscale = "sanitarie"
        c.paga(g(2027, 6, 5), 200, "Psicologo", "Salute", "Psicologo", contanti: true)
        // due stipendi da ciascuno; una causale scritta diversa una volta sola non è un terzo datore
        for (d, chi) in [(g(2027, 1, 27), "Acme"), (g(2027, 2, 27), "Acme"), (g(2027, 3, 27), "Acme Emolumenti"), (g(2027, 9, 27), "Beta"), (g(2027, 10, 27), "Beta")] { c.paga(d, 1_800, chi, "Stipendio", tipo: .entrata) }
        try! c.ctx.save()
        let consigli = Fisco.consigli(in: c.ctx, oggi: oggi)
        precondition(consigli.map(\.id) == ["fisco-contanti-2027", "fisco-datori-2027"] && consigli[0].euroAnno == 38 && consigli[1].testo.contains("2 datori"), "\(consigli)")
        // fondo pensione: 5.000 € di cui non si sa chi li ha versati, 164,57 in busta e 2.000 di TFR → ne restano 135,43, e se ne parla a fine anno
        let fondo = Strumento(nome: "Fondo", isin: "", tipo: .fondoPensione, piattaforma: "Fondo")
        c.ctx.insert(fondo)
        fondo.fondoPensioneItaliano = true
        for (importo, natura) in [(5_000.0, ""), (164.57, "bustaPaga"), (2_000, "tfr")] {
            let o = Operazione(data: g(2027, 6, 1), tipo: .versamento, quote: 0, prezzo: 0, importo: importo)
            c.ctx.insert(o)
            (o.natura, o.strumento) = (natura, fondo)
        }
        precondition(Fisco.consigli(in: c.ctx, oggi: oggi).first { $0.id == "fisco-fondo-2027" }?.testo.contains(135.43.euroTondo) == true && !Fisco.consigli(in: c.ctx, oggi: g(2027, 10, 20)).contains { $0.id == "fisco-fondo-2027" })
        // chi l'anno prima non ha pagato IRPEF può non recuperare nulla: lo si dice
        c.dati(2026) { $0.cu = [CU(punti: [1: 8_000, 6: 365, 361: 1_840, 367: 1_955, 374: 1_840, 390: 2, 718: 1, 719: 8_000, 721: 365, 724: 1, 725: 568])] }
        precondition(Fisco.consigli(in: c.ctx, oggi: oggi).first { $0.id == "fisco-fondo-2027" }?.dettaglio.contains("non torna nulla") == true)

        // velocità: un anno di movimenti veri
        let tanti = Vita()
        for i in 0..<1_500 { tanti.paga(g(2027, 1, 1).aggiungendo(giorni: i / 5), Double(i % 90) + 0.5, "Negozio \(i % 120)", i % 15 == 0 ? "Salute" : "Spesa alimentare", i % 15 == 0 ? "Farmacia" : "Supermercato") }
        try! tanti.ctx.save()
        let inizio = Date()
        Fisco.aggiorna(in: tanti.ctx, oggi: g(2027, 12, 1))
        let dopo = Date()
        _ = Prospetto(anno: 2027, in: tanti.ctx, oggi: g(2027, 12, 1))
        let fine = Date()
        precondition(fine.timeIntervalSince(inizio) < 10, "lento: \(dopo.timeIntervalSince(inizio)) e \(fine.timeIntervalSince(dopo)) secondi")
        print("730 su 1.500 movimenti: segna da solo in \(Int(dopo.timeIntervalSince(inizio) * 1_000)) ms, prospetto in \(Int(fine.timeIntervalSince(dopo) * 1_000)) ms (senza ottimizzazioni)")
    }

    // MARK: Parole

    private static func parole() {
        let v = Vita(), marzo = g(2027, 3, 20)
        var p = v.prospetto(2026, oggi: g(2027, 1, 5))
        // a gennaio 2027 l'app è nuova: niente movimenti del 2026, e lo dice
        precondition(p.frase(oggi: g(2027, 1, 5)) == "Non ho i tuoi movimenti del 2026, ma non servono: per il 730/2027 bastano il file delle spese mediche e la Certificazione Unica. Adesso non devi fare nulla: il prossimo passo è «File delle spese mediche», dal 9 feb.", p.frase(oggi: g(2027, 1, 5)))
        precondition(p.testata(oggi: g(2027, 1, 5)).cifra == nil && p.provvisorio && p.motivoProvvisorio != nil)
        func stati(_ d: Date) -> [Prospetto.Passo.Stato] { p.passi(oggi: d).map(\.stato) }
        precondition(stati(g(2027, 1, 5)) == [.dopo, .dopo, .dopo, .dopo] && stati(g(2027, 2, 9)) == [.adesso, .dopo, .dopo, .dopo] && stati(g(2026, 6, 1)) == [.adesso, .dopo, .dopo, .dopo, .dopo])
        // passato l'ultimo giorno non c'è più nulla da fare; una volta inviato resta solo da tenere i documenti
        precondition(stati(g(2027, 10, 1)) == [.dopo, .dopo, .dopo, .dopo] && p.frase(oggi: g(2027, 10, 1)).contains("30/09/2027") && p.testata(oggi: g(2027, 10, 1)).sopra == "Il 730/2027 è chiuso")
        v.paga(g(2026, 2, 2), 1_010, "Dentista", "Salute", "Dentista").voceFiscale = "sanitarie"
        for m in 1...2 { v.paga(g(2026, m, 3), 120, "ATM", "Trasporti", "Mezzi pubblici").voceFiscale = "abbonamentoTrasporti" }
        p = v.prospetto(2026, oggi: marzo)
        precondition(p.frase(oggi: marzo) == "Per il 730/2027 hai segnato \(Decimal(1_250).euroInteri); mancano la CU, il file delle spese mediche e 2 documenti.", p.frase(oggi: marzo))
        // senza CU mai "rimborso": solo "fino a", con la condizione
        precondition(p.testata(oggi: marzo) == .init(sopra: "Le tue spese possono valere fino a", cifra: Decimal(213).euroInteri, note: ["Se hai abbastanza imposta da cui toglierle: lo dirà la Certificazione Unica."]), "\(p.testata(oggi: marzo))")
        v.dati(2026) { $0.cu = [ProvaCU.semplice]; $0.tsImportatoIl = marzo }
        p = v.prospetto(2026, oggi: marzo)
        precondition(p.testata().cifra == Decimal(213).euroInteri && p.testata().sopra == "Rimborso stimato" && p.testata().rimborso == true, "\(p.testata())")
        precondition(stati(marzo) == [.fatto, .fatto, .fatto, .dopo, .dopo] && stati(g(2027, 5, 20)) == [.fatto, .fatto, .fatto, .adesso, .dopo])
        // il dentista non è nel file: con i due abbonamenti fanno tre documenti; cercarli si può, ma non c'è fretta
        precondition(p.frase(oggi: g(2027, 5, 20)).hasSuffix("; mancano 3 documenti.") && p.frase(oggi: marzo).hasSuffix("mancano 3 documenti. C'è tempo: il prossimo passo è «Dichiarazione precompilata», dal 30 apr."), p.frase(oggi: marzo))
        // una CU che non torna: niente risultato, e si dice che è da controllare
        v.dati(2026) { $0.cu[0][1] = 42_000 }
        p = v.prospetto(2026, oggi: marzo)
        precondition(p.testata().sopra == "Le tue spese possono valere fino a" && p.testata().note[0].contains("quando i conti della CU tornano") && p.passi(oggi: marzo)[2].quando == "da controllare" && stati(marzo)[2] == .adesso)
        precondition(p.passi(oggi: g(2027, 3, 2))[2].stato == .adesso, "arrivata prima del 16 marzo, ma da controllare subito")
        v.dati(2026) { $0.cu = [ProvaCU.semplice] }
        // ciò che il calcolo non comprende si dice, e il rimborso sparisce
        v.dati(2026) { $0.situazione.altriRedditi = true }
        p = v.prospetto(2026, oggi: marzo)
        precondition(p.testata().sopra == "Le tue spese possono valere fino a" && p.testata().note.last?.contains("case, terreni o altri redditi") == true)
        // nessuna promessa: le parole della sezione 7 della ricerca
        precondition(p.passi(oggi: marzo).last?.quando == "maggio - 30 set", "il giorno di inizio dell'invio non è ancora confermato")
        for t in [p.testata().sopra] + p.testata().note + p.passi(oggi: marzo).map(\.testo) + [p.frase(oggi: marzo), p.avvertenzaBreve] {
            precondition(!t.contains("hai diritto") && !t.contains("riceverai") && !t.contains("è pronto") && !t.contains("%"), t)
        }
        precondition(p.avvertenzaBreve.contains("2026"))
        // chi inizia a usare l'app a metà anno sa che le spese di prima mancano
        let tardi = Vita()
        tardi.paga(g(2026, 6, 3), 200, "Dentista", "Salute", "Dentista").voceFiscale = "sanitarie"
        precondition(tardi.prospetto(2026).testata(oggi: g(2026, 7, 1)).note.last?.contains("3 giu: per quelli di prima guarda la precompilata.") == true)   // l'articolo c'è solo con l'app in italiano
        v.dati(2026) { $0.inviataIl = g(2027, 5, 20) }
        p = v.prospetto(2026, oggi: g(2027, 6, 1))
        precondition(p.frase(oggi: g(2027, 6, 1)) == "Hai inviato il 730/2027 il 20/05/2027. Tieni scontrini e fatture fino al 31/12/2032: l'Agenzia può chiederli." && stati(g(2027, 6, 1)).allSatisfy { $0 == .fatto })
    }

    // MARK: Riepilogo da salvare

    private static func riepilogo() {
        let v = Vita()
        for i in 0..<70 { v.paga(g(2026, 1 + i % 12, 1 + i % 28), 20 + Double(i), i == 0 ? "=2+3 \"Studio\"\r\nRossi; C." : "Studio medico dal nome piuttosto lungo che va a capo \(i)", "Salute", "Visite ed esami").voceFiscale = "sanitarie" }
        v.paga(g(2026, 3, 3), 250, "ATM", "Trasporti", "Mezzi pubblici").voceFiscale = "abbonamentoTrasporti"
        v.dati(2026) { $0.cu = [ProvaCU.semplice] }
        let p = v.prospetto(2026), pdf = PDFDocument(data: Promemoria730.pdf(p, oggi: g(2027, 5, 1)))!, testo = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        precondition(pdf.pageCount >= 4 && testo.contains("Promemoria 730/2027") && testo.contains("salute") && testo.contains(p.regole.avvertenza.titolo) && testo.contains("Quadro C") && testo.contains("730-3"), "pagine: \(pdf.pageCount)")
        // ogni spesa compare una volta sola, anche a cavallo di due pagine, e la testata della tabella si ripete
        for i in 1..<70 { precondition(testo.components(separatedBy: "capo \(i)\n").count + testo.components(separatedBy: "capo \(i) ").count == 3, "spesa \(i) nel PDF") }
        precondition(testo.components(separatedBy: "Per chi").count > 3)
        if let dove = ProcessInfo.processInfo.environment["FISCO_PDF"] { try! Promemoria730.pdf(p, oggi: g(2027, 5, 1)).write(to: URL(fileURLWithPath: dove)) }

        let csv = String(decoding: Promemoria730.csv(p), as: UTF8.self), righe = ParserEstratto.righeCSV(String(csv.dropFirst()), separatore: ";")
        precondition(csv.first == "\u{FEFF}" && righe.allSatisfy { $0.count == 9 } && righe.filter { $0[0] == "spesa" }.count == 71, "\(righe.first ?? [])")
        // un nome che sembra una formula resta un testo, su una riga sola
        precondition(righe.contains { $0[4] == "Spese mediche: =2+3 \"Studio\" Rossi; C." && $0[5] == "20,00" })
        precondition(righe.contains { $0[2] == "91" && $0[5].hasPrefix("-") })
    }

    // MARK: Pagamenti eliminati

    /// Le pagine restano aperte sotto le altre: di un pagamento eliminato nel frattempo non si deve più leggere nulla.
    private static func eliminati() {
        let v = Vita(), m = v.paga(g(2026, 2, 2), 500, "Dentista", "Salute", "Dentista")
        try! v.ctx.save()
        var avvisati = 0
        let ascolto = NotificationCenter.default.publisher(for: ModelContext.didSave, object: v.ctx).sink { if $0.haEliminato { avvisati += 1 } }
        precondition(Fisco.esiste(m))
        m.voceFiscale = "sanitarie"
        try! v.ctx.save()
        precondition(avvisati == 0, "un salvataggio qualunque non deve rifare i conti due volte")
        v.ctx.delete(m)
        precondition(!Fisco.esiste(m))
        try! v.ctx.save()
        precondition(!Fisco.esiste(m) && avvisati == 1, "eliminazione non vista")
        withExtendedLifetime(ascolto) {}
    }
}
