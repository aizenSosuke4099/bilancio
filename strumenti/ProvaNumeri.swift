import Foundation
import SwiftData

/// Lo stesso numero deve essere uguale in ogni pagina: qui si leggono i riepiloghi veri di tutte, sugli stessi dati di esempio, e si confrontano.
enum ProvaNumeri {
    static func autoverifica() async {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiDemo.carica(in: ctx)
        let oggi = Date(), mese = oggi.inizioMese
        func uguali(_ cosa: String, _ valori: [(pagina: String, valore: Double)]) {
            precondition(valori.allSatisfy { abs($0.valore - valori[0].valore) < 0.005 }, "\(cosa): " + valori.map { "\($0.pagina) \($0.valore)" }.joined(separator: ", "))
        }
        let panoramica = await RiepilogoPanoramica(in: ctx, oggi: oggi), pagina = await RiepilogoMese(mese, in: ctx, oggi: oggi), previsione = Previsione.calcola(in: ctx, oggi: oggi)
        let anno = await RiepilogoAnno(.ultimi12(oggi: oggi), in: ctx, oggi: oggi), ultimo = anno.mesi.last!, dettaglio = await RiepilogoDettaglio(.mese(oggi), in: ctx, oggi: oggi)
        let elenco = ElencoPerGiorno(Contabilita.movimenti(da: mese, a: calendario.startOfDay(for: oggi).aggiungendo(giorni: 1), in: ctx).map(RigaElenco.init)).totali

        uguali("spese del mese", [("Panoramica", panoramica.totali.spese), ("Mese", pagina.totali.spese), ("Anno", ultimo.totali.spese), ("Previsione", previsione.speso), ("Movimenti", elenco.spese),
                                  ("Tutte le spese", dettaglio.parte(.mese(oggi), oggi: oggi).totale), ("somma delle categorie", pagina.categorie.reduce(0) { $0 + $1.importo }),
                                  ("somma dei negozi", pagina.esercenti.reduce(0) { $0 + $1.importo }), ("curva della Panoramica", panoramica.curva.speso.last ?? 0), ("curva del mese", pagina.curva.speso.last ?? 0)])
        uguali("entrate del mese", [("Panoramica", panoramica.totali.entrate), ("Mese", pagina.totali.entrate), ("Anno", ultimo.totali.entrate), ("Previsione", previsione.entrate), ("Movimenti", elenco.entrate)])
        uguali("investito nel mese", [("Panoramica", panoramica.totali.investito), ("Mese", pagina.totali.investito), ("Anno", ultimo.totali.investito), ("Movimenti", elenco.investito)])
        uguali("totale dell'anno", [("Anno", anno.totali.spese), ("somma dei mesi", anno.mesi.reduce(0) { $0 + $1.totali.spese }), ("somma delle categorie", anno.categorie.reduce(0) { $0 + $1.importo }), ("Tutte le spese", dettaglio.importi.reduce(0, +))])
        for v in pagina.categorie { uguali(v.nome, [("Mese", v.importo), ("la sua pagina", await RiepilogoDettaglio(v.ambito, in: ctx, oggi: oggi).parte(v.ambito, oggi: oggi).totale)]) }

        let conti = ((try? ctx.fetch(FetchDescriptor<Conto>())) ?? []).filter { !$0.archiviato }.reduce(0) { $0 + Contabilita.saldo($1) }
        let punto = CalcoliDashboard.patrimonio(mesi: [mese], in: ctx, oggi: oggi)[0], investimenti = RiepilogoInvestimenti(in: ctx, oggi: oggi).valore
        uguali("conti e contanti", [("Conti", conti), ("Patrimonio", punto.liquidita)])
        uguali("investimenti", [("Investimenti", investimenti), ("Patrimonio", punto.investimenti)])
        uguali("patrimonio", [("Panoramica", panoramica.patrimonio), ("Patrimonio", punto.totale), ("somma", conti + investimenti)])

        // un consiglio e la pagina che lo spiega
        let inflazione = await CalcoloInflazione.riepilogo(in: ctx)
        uguali("dove costa meno", [("Consigli", Consigli.tutti(in: ctx, oggi: oggi).first { $0.id == "dove-costa-meno" }?.euroAnno ?? 0), ("Inflazione", inflazione.convenienze.reduce(0) { $0 + $1.euroAnno })])
        let primo = await Consigli.primo(in: ctx, oggi: oggi)
        precondition(primo != nil && primo?.id == Consigli.attuali(in: ctx, oggi: oggi).first?.id, "la Panoramica mostra il primo della pagina dei consigli: \(primo?.id ?? "nessuno")")
        print("ProvaNumeri.autoverifica OK: lo stesso numero in tutte le pagine")
    }
}
