import Foundation

/// Il 730 a parole: a che punto sei, quanto può valere, cosa fare adesso. Per chi non ne ha mai fatto uno.
extension Prospetto {

    // MARK: In testa alla pagina

    struct Testata: Equatable {
        let sopra: String
        /// nil = non c'è ancora un numero da mostrare.
        var cifra: String?
        var rimborso: Bool?
        /// Ciò che serve sapere per leggere la cifra, dal più importante.
        var note: [String] = []
    }

    func testata(oggi: Date = Date()) -> Testata {
        var t = numero(oggi)
        // chi ha iniziato a usare l'app durante l'anno: le spese di prima non ci sono, e va detto
        if let dal = movimentiDal, dal >= inizioAnno(anno).aggiungendo(giorni: 31) { t.note.append(String(localized: "Conosco i tuoi pagamenti solo \(CalcoliConsigli.conArticolo(dal.giornoMese, normale: "dal ", eliso: "dall'")): per quelli di prima guarda la precompilata.")) }
        return t
    }

    private func numero(_ oggi: Date) -> Testata {
        if let r = risultato {
            var note: [String] = []
            let t = r.totale
            if t < 0 { note.append(String(localized: "Li trattiene il datore dalla busta paga, da luglio. Se non hai un datore si pagano con il modello F24, entro \(data(.f24)).")) }
            if t < 0, CertificazioneUnica.usate(dati.cu).count > 1 { note.append(String(localized: "Hai avuto più datori: ognuno ha fatto i conti come se fosse l'unico.")) }
            if t > 0, valoreSpese > 0 { note.append(valoreSpese == t ? String(localized: "Viene tutto dalle spese raccolte.") : String(localized: "\(valoreSpese.euroInteri) vengono dalle spese raccolte.")) }
            if r.primoAcconto > 0 { note.append(String(localized: "Comprende \(r.primoAcconto.euroInteri) di anticipo sull'anno dopo. A novembre altri \(r.secondoAcconto.euroInteri).")) }
            else if r.secondoAcconto > 0 { note.append(String(localized: "A novembre ci sarà anche un anticipo di \(r.secondoAcconto.euroInteri) sull'anno dopo.")) }
            if perse > 0 { note.append(String(localized: "\(perse.euroInteri) di detrazioni non cambiano nulla: non hai abbastanza imposta da cui toglierle.")) }
            if addizionaliIncerte { note.append(String(localized: "Mancano le addizionali di regione e comune: con più CU non riesco a stimarle.")) }
            return t == 0 ? Testata(sopra: String(localized: "Né rimborso né tasse da pagare"), cifra: t.euroInteri, note: note)
                : Testata(sopra: t > 0 ? String(localized: "Rimborso stimato") : String(localized: "Da pagare, stima"), cifra: abs(t).euroInteri, rimborso: t > 0, note: note)
        }
        var note: [String] = []
        if let primo = nonCoperto.first {
            note.append(nonCoperto.count == 1 ? String(localized: "Non posso darti il risultato: il calcolo non comprende \(primo).")
                        : String(localized: "Non posso darti il risultato: il calcolo non comprende \(nonCoperto.formatted(.list(type: .and)))."))
        }
        if finoA > 0 {
            if deduzioni > 0 { note.append(String(localized: "In più \(deduzioni.euroInteri) si tolgono dal reddito.")) }
            let condizione = dati.cu.isEmpty ? String(localized: "Se hai abbastanza imposta da cui toglierle: lo dirà la Certificazione Unica.")
                : statoCU == .torna ? String(localized: "Se hai abbastanza imposta da cui toglierle.")
                : String(localized: "Se hai abbastanza imposta da cui toglierle. Il risultato te lo do quando i conti della CU tornano.")
            return Testata(sopra: String(localized: "Le tue spese possono valere fino a"), cifra: finoA.euroInteri, note: [condizione] + note)
        }
        if deduzioni > 0 { return Testata(sopra: String(localized: "Si toglie dal reddito"), cifra: deduzioni.euroInteri, note: note) }
        if scaduto(oggi) { return Testata(sopra: String(localized: "Il \(modello) è chiuso"), note: note) }
        let titolo = oggi.anno <= anno ? String(localized: "Ci penso io durante l'anno") : statoCU == .torna ? String(localized: "Questo conto non lo posso fare io")
            : !dati.cu.isEmpty ? String(localized: "La CU è da controllare") : fileCompleto ? String(localized: "Manca solo la CU") : String(localized: "Bastano due documenti")
        return Testata(sopra: titolo,
                       note: [String(localized: "Il 730 è la dichiarazione dei redditi di chi lavora da dipendente: può farti tornare una parte delle tasse.")] + note)
    }

    /// "Per il 730/2027 hai segnato 1.250 €; mancano la CU e 2 documenti."
    func frase(oggi: Date = Date()) -> String {
        if let inviata = dati.inviataIl {
            return String(localized: "Hai inviato il \(modello) il \(inviata.breve). Tieni scontrini e fatture fino al \(giorno(.documenti).breve): l'Agenzia può chiederli.")
        }
        if scaduto(oggi) { return String(localized: "Il termine per inviare il \(modello) è passato il \(giorno(.ultimoGiorno).breve). Qui restano i numeri.") }
        guard oggi.anno > anno else {
            return segnato > 0 ? String(localized: "Finora hai segnato \(segnato.euroInteri) per il \(modello). Continuo a raccogliere da solo: tu fotografa gli scontrini di farmacia, visite e abbonamenti, servono come prova.")
                : String(localized: "Raccolgo da solo le spese che si possono detrarre, cioè togliere in parte dalle tasse. Tu fotografa gli scontrini di farmacia, visite e abbonamenti: servono come prova.")
        }
        // tra una tappa e l'altra si aspetta: senza dirlo, un elenco di cose che mancano sembra da sbrigare subito
        let documenti = documentiMancanti.count, passi = passi(oggi: oggi)
        var attesa = ""
        if !passi.contains(where: { $0.stato == .adesso }), let p = passi.first(where: { $0.stato == .dopo }) {
            attesa = " " + (documenti + numeroDomande == 0 ? String(localized: "Adesso non devi fare nulla: il prossimo passo è «\(p.titolo)», \(p.quando).")
                            : String(localized: "C'è tempo: il prossimo passo è «\(p.titolo)», \(p.quando)."))
        }
        if movimentiDal == nil, dati.ts.isEmpty, dati.cu.isEmpty {
            return String(localized: "Non ho i tuoi movimenti del \(String(anno)), ma non servono: per il \(modello) bastano il file delle spese mediche e la Certificazione Unica.") + attesa
        }
        var mancano: [String] = [], plurale = false
        if statoCU != .torna { mancano.append(dati.cu.isEmpty ? String(localized: "la CU") : String(localized: "i numeri giusti della CU")); plurale = !dati.cu.isEmpty }
        if !fileCompleto { mancano.append(String(localized: "il file delle spese mediche")) }
        if documenti > 0 { mancano.append(documenti == 1 ? String(localized: "un documento") : String(localized: "\(documenti) documenti")); plurale = plurale || documenti > 1 }
        let inizio = segnato > 0 ? String(localized: "Per il \(modello) hai segnato \(segnato.euroInteri)")
            : numeroDomande > 0 ? String(localized: "Per il \(modello) c'è qualcosa da chiarire") : String(localized: "Per il \(modello) non ho ancora trovato spese da segnare")
        guard !mancano.isEmpty else {
            return inizio + (numeroDomande == 0 ? String(localized: " e non mi serve altro.") : segnato == 0 ? "." : numeroDomande == 1 ? String(localized: "; resta una domanda.")
                             : String(localized: "; restano \(numeroDomande) domande.")) + attesa
        }
        let elenco = mancano.formatted(.list(type: .and))
        return inizio + (mancano.count > 1 || plurale ? String(localized: "; mancano \(elenco).") : String(localized: "; manca \(elenco).")) + attesa
    }

    private func data(_ s: Fisco.Scadenza) -> String { Fisco.daConfermare(s, regole: regole) ? giorno(s).meseInFrase : giorno(s).giornoMese }
    private func giorno(_ s: Fisco.Scadenza) -> Date { Fisco.giorno(s, anno: anno, regole: regole) ?? .distantFuture }
    private func scaduto(_ oggi: Date) -> Bool { oggi >= giorno(.ultimoGiorno).aggiungendo(giorni: 1) }

    // MARK: I passi

    struct Passo: Identifiable, Equatable {
        enum Stato { case fatto, adesso, dopo }
        enum Azione { case importaFile, cu, precompilata, inviata }
        enum Tipo: String { case raccolta, file, cu, precompilata, invio }
        let tipo: Tipo
        let titolo: String
        let quando: String
        let testo: String
        var stato: Stato
        var azione: Azione?
        var id: Tipo { tipo }
    }

    /// Le cose da fare in ordine, con una sola "adesso": la prima possibile oggi e non ancora fatta.
    func passi(oggi: Date = Date()) -> [Passo] {
        let inviata = dati.inviataIl != nil, chiuso = oggi.anno > anno
        let raccolta = Passo(tipo: .raccolta, titolo: String(localized: "Spese del \(String(anno))"), quando: String(localized: "tutto l'anno"),
                             testo: String(localized: "Le raccolgo io da banche e scontrini. In farmacia dai la tessera sanitaria: lo scontrino con il tuo codice fiscale, fotografato, si segna da solo."), stato: chiuso ? .fatto : .adesso)
        var altri: [(Passo, Date, Bool)] = [
            (Passo(tipo: .file, titolo: String(localized: "File delle spese mediche"), quando: String(localized: "dal \(data(.fileTS))"),
                   testo: String(localized: "Medici e farmacie comunicano le tue spese al Sistema Tessera Sanitaria (Sistema TS). Scarichi un file dal suo sito e io lo confronto con i tuoi pagamenti."), stato: .dopo, azione: .importaFile),
             giorno(.fileTS), fileCompleto),
            (Passo(tipo: .cu, titolo: String(localized: "Certificazione Unica (CU)"), quando: dati.cu.isEmpty ? String(localized: "a \(giorno(.cu).meseInFrase)") : String(localized: "da controllare"),
                   testo: dati.cu.isEmpty ? String(localized: "Te la dà il datore di lavoro entro il \(data(.cu)). Dice quanto hai guadagnato e quante tasse hai già pagato: da lì calcolo il risultato.")
                       : String(localized: "I numeri che ho non tornano con i conti del datore: controlla le caselle arancioni."), stato: .dopo, azione: .cu),
             dati.cu.isEmpty ? giorno(.cu) : .distantPast, statoCU == .torna),   // se c'è già ma non torna, si guarda adesso
            (Passo(tipo: .precompilata, titolo: String(localized: "Dichiarazione precompilata"), quando: String(localized: "dal \(data(.precompilata))"),
                   testo: String(localized: "L'Agenzia delle Entrate la mette sul suo sito, già compilata. Confrontala con la pagina «Rigo per rigo» e correggi solo ciò che manca."), stato: .dopo, azione: .precompilata),
             giorno(.precompilata), inviata),
            (Passo(tipo: .invio, titolo: String(localized: "Invio"), quando: String(localized: "\(data(.invio)) - \(data(.ultimoGiorno))"),
                   testo: String(localized: "Si fa sul sito dell'Agenzia, con SPID, CIE o CNS: io non posso farlo per te. Con una sola CU di norma non è obbligatorio, ma senza inviarlo non torna nulla. Se invii presto, di solito il rimborso arriva in busta paga da luglio."), stato: .dopo, azione: .inviata),
             giorno(.invio), inviata),
        ]
        var trovato = !chiuso || scaduto(oggi)
        for i in altri.indices {
            if altri[i].2 { altri[i].0.stato = .fatto }
            else if !trovato, altri[i].1 <= oggi { altri[i].0.stato = .adesso; trovato = true }
        }
        // di un anno senza movimenti non c'è nulla che l'app abbia raccolto
        return (chiuso && movimentiDal == nil ? [] : [raccolta]) + altri.map(\.0)
    }

    /// "Stima con le regole 2026, aggiornate al 28/12/2026…": la versione breve dell'avvertenza.
    var avvertenzaBreve: String {
        let data = formatoData("yyyy-MM-dd").date(from: regole.aggiornatoAl)?.breve ?? regole.aggiornatoAl
        return Regole730.tradotto(regole.avvertenza.breve).replacingOccurrences(of: "%ANNO%", with: String(legge.anno)).replacingOccurrences(of: "%DATA%", with: data)
    }

    /// Perché il risultato può ancora cambiare, anche con i dati giusti.
    var motivoProvvisorio: String? {
        guard provvisorio else { return nil }
        return legge.anno == anno ? String(localized: "Le istruzioni ufficiali del \(modello) non sono ancora definitive: regole e date possono cambiare di poco.")
            : String(localized: "Le regole del \(String(anno)) non sono ancora uscite: uso quelle del \(String(legge.anno)).")
    }
}
