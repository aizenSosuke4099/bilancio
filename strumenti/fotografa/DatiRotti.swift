import Foundation
import SwiftData

/// Guasti finti, come li lascia l'app quando succedono davvero (`ROTTO` in strumenti/fotografa.sh, più d'uno separati da virgole): servono a
/// vedere se il problema si legge in Panoramica, si capisce e porta dove si risolve.
enum DatiRotti {
    static func rompi(_ quali: String, in ctx: ModelContext) {
        let memoria = UserDefaults.standard, oggi = Date()
        let conti = (try? ctx.fetch(FetchDescriptor<Conto>())) ?? [], corrente = conti.first { $0.tipo == .corrente }!, carta = conti.first { $0.tipo == .carta }!
        let banca = (try! ctx.fetch(FetchDescriptor<ConnessioneBanca>()))[0]
        /// La banca di esempio non dà avvisi: qui diventa una vera, con o senza chiave.
        func vera(chiave: Bool = true) {
            banca.sessionId = "vera"
            guard chiave else { return }
            CredenzialiEnableBanking.applicationId = UUID().uuidString
            CredenzialiEnableBanking.chiavePrivata = "finta"
        }
        func problema(_ codice: String, _ azione: EnableBanking.Azione, da giorni: Int) {
            vera()
            let dal = oggi.aggiungendo(giorni: -giorni)
            Sincronizzazione.problemi = [Sincronizzazione.chiave(banca, corrente.ebAccountUid!): .init(codice: codice, azione: azione, dal: dal, tentativi: 9)]
            corrente.ultimaSync = dal
        }
        /// La copia accesa, con l'ultima di `giorni` fa.
        func copia(da giorni: Int, _ errore: CopiaCifrata.Errore?) {
            memoria.set("iCloud Drive › Bilancio", forKey: "copia.nomeCartella")
            memoria.set(oggi.aggiungendo(giorni: -giorni), forKey: "copia.ultima")
            memoria.set(errore?.localizedDescription, forKey: "copia.errore")
            if case .codiceMancante? = errore { return }
            try? CodiceRecupero().salva()
        }
        for guasto in quali.split(separator: ",") {
            switch guasto {
            case "scaduta": vera(); banca.scadenza = oggi.aggiungendo(giorni: -2)
            case "scade": vera(); banca.scadenza = oggi.aggiungendo(giorni: 1)
            case "chiave": vera(chiave: false)
            case "muta": problema("ASPSP_ERROR", .riprova, da: 5)
            case "chiede": problema("ACTION_REQUIRED", .appBanca, da: 1)
            case "estratto":
                let i = Importazione(nomeFile: "", dal: oggi.aggiungendo(giorni: -75), al: oggi.aggiungendo(giorni: -45), righe: 12, totale: -300, conto: nil)
                ctx.insert(i)
                i.conto = carta
            case "valute":   // un conto in franchi che non si collega: due cambi, e un estratto che manca
                let svizzero = Conto(nome: "Conto svizzero", tipo: .corrente)
                svizzero.valuta = "CHF"
                svizzero.saldoIniziale = 1_200
                ctx.insert(svizzero)
                Conti.cambia(1_080, da: corrente, 988.4, a: svizzero, il: oggi.aggiungendo(giorni: -40), in: ctx)
                Conti.cambia(215, da: svizzero, 231.9, a: corrente, il: oggi.aggiungendo(giorni: -5), in: ctx)
                let i = Importazione(nomeFile: "", dal: oggi.aggiungendo(giorni: -75), al: oggi.aggiungendo(giorni: -45), righe: 8, totale: 0, conto: nil)
                ctx.insert(i)
                i.conto = svizzero
            case "copia": copia(da: 3, .cartellaSparita)
            case "codice": copia(da: 3, .codiceMancante)
            case "vecchia": copia(da: 10, nil)
            case "copiaBuona": copia(da: 0, nil)
            case "prezzi": for s in (try? ctx.fetch(FetchDescriptor<Strumento>())) ?? [] where s.ticker != nil { s.ultimoPrezzoData = oggi.aggiungendo(giorni: -20) }
            case "cambio": ctx.insert({ let c = Conto(nome: "Conto in dollari", tipo: .corrente); c.valuta = "USD"; c.saldoIniziale = 500; return c }())
            case "istat":
                // valgono più di quelli veri senza cancellarli: servono anche la prossima volta
                let tutta = memoria.dictionary(forKey: "istat.serie") as? ISTAT.Serie ?? [:], limite = ISTAT.chiaveMese(oggi.aggiungendo(mesi: -5))
                var argomenti = memoria.volatileDomain(forName: UserDefaults.argumentDomain)
                argomenti["istat.serie"] = tutta.mapValues { $0.filter { $0.key <= limite } }
                argomenti["istat.controllo"] = oggi
                memoria.setVolatileDomain(argomenti, forName: UserDefaults.argumentDomain)
            case "carta": _ = AutomazioniView.schermata("domanda", in: ctx)
            case "wallet": Automazione.senzaImporto = oggi; Automazione.wallet.ultima = oggi
            case "sottozero":   // una spesa grossa, e sui conti resta poco: il mese chiude in rosso e i soldi finiscono prima dell'affitto
                ctx.insert(Movimento(data: oggi, importo: -3200, tipo: .spesa, titolo: "Dentista", origine: .banca, stato: .confermato, conto: corrente))
                for c in conti where [.corrente, .remunerato].contains(c.tipo) { c.saldoIniziale -= Contabilita.saldo(c) - 90 }
            default: print("guasto sconosciuto: \(guasto)")
            }
        }
        try? ctx.save()
    }
}
