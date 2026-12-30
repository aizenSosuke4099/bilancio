import Foundation
import SwiftData

/// Lavori che l'app fa da sola dopo ogni sincronizzazione o importazione, senza chiedere nulla.
enum Automatismi {
    static func esegui(in context: ModelContext) async {
        await Prezzi.scaricaCambiMancanti(in: context)   // una banca in franchi appena collegata non deve valere 1 a 1
        await Contabilita.applicaCambiStorici(in: context)
        let passi: [() -> Void] = [
            { Classificatore.rileggiIncerti(in: context) },   // un conto nuovo spiega le ricariche che prima sembravano spese
            { FileBroker.pareggia(in: context) },
            { Abbinamento.pareggiaPayPal(in: context) },
            { for c in (try? context.fetch(FetchDescriptor<Conto>())) ?? [] where c.tipo == .carta { Abbinamento.riapriPagamenti(di: c, in: context) } },   // un estratto mai arrivato
            { SalvataggioScansione.ricontrolla(in: context) },   // un addebito appena arrivato può togliere il dubbio a uno scontrino
            { Pagamenti.aggiorna(in: context) },   // prima dei calcoli: un pagamento rifiutato non è una spesa, e quello di un estratto non conta due volte
            { Rimborsi.abbina(in: context) },   // per primo: un rimborso collegato non è un'entrata che torna ogni mese
            { Contanti.aggiorna(in: context) },
            { Ricorrenti.aggiorna(in: context) },
            { Budget.aggiorna(in: context) },
            { Fisco.aggiorna(in: context) },
        ]
        for passo in passi {
            await Task.yield()   // con anni di dati fanno mezzo secondo, e qui l'utente sta guardando la Panoramica
            guard Persistenza.leggibile() else { return }   // l'app può essere rimasta sospesa in mezzo, col telefono bloccato
            passo()
        }
        try? context.save()
        await NotifichePagamenti.programma(in: context)
        await ImportEstratto.programmaPromemoria(in: context)
        await Fisco.programmaPromemoria(in: context)
        await PAC.generaSeServe(in: context)   // per ultimo: può aspettare un prezzo dalla rete
    }
}
