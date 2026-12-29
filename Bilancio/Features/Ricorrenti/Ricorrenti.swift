import Foundation
import SwiftData

/// Trova da solo i pagamenti fissi (abbonamenti, bollette, stipendio) nei movimenti e li tiene aggiornati.
/// Le ricorrenze scritte a mano dall'utente non si toccano: ci si collegano solo i movimenti.
enum Ricorrenti {

    /// Un contratto: pagamenti allo stesso esercente che tornano a intervalli regolari, dal più vecchio.
    struct Serie {
        let movimenti: [Movimento]
        let ogniMesi: Int
        /// L'importo cambia ogni volta (bollette).
        let variabile: Bool
        var ultimo: Movimento { movimenti.last! }

        /// Nella valuta del conto. Fisso: l'ultimo pagato. Variabile: la media dell'ultimo anno, così il costo annuo torna.
        /// Un'entrata si conta con prudenza: lo straordinario di un mese non si dà per scontato.
        var importo: Double {
            let v = movimenti.map(Abbinamento.nelConto)
            if ultimo.importo > 0 { return min(v.last!, mediana(Array(v.suffix(4)))) }
            guard variabile else { return v.last! }
            let anno = zip(movimenti, v).filter { giorniDa($0.0.data, a: ultimo.data) < 355 }.map(\.1)
            return anno.reduce(0, +) / Double(anno.count)
        }

        /// Quando è atteso il prossimo e in che giorno del mese cade (31 = l'ultimo). Chi è puntuale torna lo stesso giorno anche se un
        /// festivo ogni tanto lo sposta; chi va a cicli (ricariche ogni 28 giorni, bollette senza una data) segue l'intervallo.
        var prossimo: (data: Date, giorno: Int) {
            let date = movimenti.suffix(6).map { calendario.startOfDay(for: $0.data) }
            let giorno = giornoAbituale(date)
            // il mese a cui appartiene un pagamento: lo stipendio del 1° arrivato il 31 è già quello del mese dopo
            func nominale(_ d: Date) -> Date {
                [-1, 0, 1].map { Ricorrenti.data(giorno, delMese: d.inizioMese.aggiungendo(mesi: $0)) }.min { abs(giorniDa($0, a: d)) < abs(giorniDa($1, a: d)) }!
            }
            if date.count >= 5 {
                let intervalli = zip(date, date.dropFirst()).map { giorniDa($0, a: $1) }, passo = mediana(intervalli)
                let errorePasso = intervalli.filter { $0 < passo * 1.5 }.reduce(0) { $0 + abs($1 - passo) }
                let erroreGiorno = date.dropFirst().reduce(0) { $0 + abs(giorniDa(nominale($1), a: $1)) }
                if errorePasso * 1.5 < erroreGiorno {
                    let d = date.last!.aggiungendo(giorni: Int(passo.rounded()))
                    return (d, d.giorno)
                }
            }
            return (Ricorrenti.data(giorno, delMese: nominale(date.last!).inizioMese.aggiungendo(mesi: ogniMesi)), giorno)
        }
    }

    /// Mesi tra un pagamento e l'altro → quanti giorni può ballare (fine settimana, bollette emesse in ritardo).
    private static let periodi: [(mesi: Int, tolleranza: Double)] = [(1, 7), (2, 13), (3, 16), (4, 18), (6, 22), (12, 25)]
    private static func tolleranza(_ mesi: Int) -> Int { Int(periodi.last { $0.mesi <= max(mesi, 1) }!.tolleranza) }

    /// Categorie in cui un importo che torna è un contratto, non un'abitudine: bastano due pagamenti per riconoscerlo.
    private static let contratti: Set<String> = ["Casa e bollette", "Abbonamenti", "Istruzione", "Commissioni bancarie", "Tasse e imposte", "Stipendio"]
    private static let sottoContratti: Set<String> = ["Assicurazione auto", "Pedaggi", "Assicurazione sanitaria", "Mezzi pubblici", "Bollo auto", "Sport e palestra", "Assicurazione vita", "Donazioni"]
    /// Dentro quelle categorie, ciò che si paga ogni tanto.
    private static let occasionali: Set<String> = ["Manutenzione", "Commissioni", "Cambio valuta", "Interessi passivi", "Multe", "Pratiche e certificati", "Libri e materiale"]
    /// Contratti in cui l'importo cambia ogni volta.
    private static let bollette: Set<String> = ["Luce e gas", "Acqua", "Rifiuti", "Condominio", "Internet e telefono", "Pedaggi", "Canone"]
    /// Posti dove si torna per abitudine: la stessa cifra dopo un mese è un caso, non un contratto.
    private static let abitudini: Set<String> = ["Spesa alimentare", "Ristoranti e bar", "Acquisti vari", "Abbigliamento"]
    private static let sottoAbitudini: Set<String> = ["Carburante", "Parcheggi", "Tabaccheria", "Taxi e noleggio", "Parrucchiere e barbiere", "Estetica e benessere", "Farmacia", "Lavanderia"]

    // MARK: Aggiornamento

    static func aggiorna(in context: ModelContext, oggi: Date = Date()) {
        let inizio = oggi.aggiungendo(mesi: -26), movimenti = Contabilita.movimenti(da: inizio, a: oggi.aggiungendo(giorni: 1), in: context)
        let esistenti = (try? context.fetch(FetchDescriptor<Ricorrenza>())) ?? []
        let coperture = Contabilita.coperture(in: context, oggi: oggi)
        var usate: Set<PersistentIdentifier> = []

        let tutte = serie(in: movimenti), inSerie = Set(tutte.flatMap(\.movimenti).map(\.persistentModelID))
        let trovate = tutte.map { trovata in
            // la carta da estratto resta indietro: un pagamento che non si può ancora vedere non è un pagamento saltato
            let visto = min(oggi, max(trovata.ultimo.conto.flatMap { coperture[$0.persistentModelID]?.al } ?? oggi, oggi.aggiungendo(giorni: -60)))
            let s = attesa(trovata, saltata: nil, visto: visto).viva ? trovata : ripresa(trovata, tra: movimenti, esclusi: inSerie)
            let viva = attesa(s, saltata: nil, visto: visto).viva
            // prima le serie vive, così una ripresa dopo una pausa ritrova la sua ricorrenza; poi quelle che ne hanno già una, così una
            // nuova dello stesso esercente non gliela prende
            return (serie: s, visto: visto, posto: (viva ? 1000 : 0) + s.movimenti.filter { $0.ricorrenza != nil }.count)
        }
        for (serie, visto, _) in trovate.sorted(by: { $0.posto > $1.posto }) {
            // per una che non c'era ancora non si concede un mese vuoto: forse era già finita
            let recente = visto <= serie.prossimo.data.aggiungendo(giorni: max(20, tolleranza(serie.ogniMesi)))
            guard let r = trova(serie, tra: esistenti.filter { !usate.contains($0.persistentModelID) }) ?? (recente ? nuova(serie, in: context) : nil) else { continue }
            usate.insert(r.persistentModelID)
            if r.ignorata { continue }
            let prossimo = attesa(serie, saltata: r.saltata, visto: visto), viva = prossimo.viva
            let nuovoPagamento = serie.ultimo.ricorrenza !== r
            r.aggiorna(\.chiave, a: serie.ultimo.chiave)
            for m in serie.movimenti where m.ricorrenza !== r { m.ricorrenza = r }
            let mese = prossimo.data.inizioMese.aggiungendo(mesi: -serie.ogniMesi)
            guard r.automatica else {
                r.aggiorna(\.ultimaGenerazione, a: max(r.ultimaGenerazione ?? .distantPast, mese))
                continue
            }
            // un pagamento che sembrava della serie e non lo è più (la tredicesima scambiata per lo stipendio) torna libero
            for m in Array(r.movimenti) where m.data >= inizio && !serie.movimenti.contains(where: { $0 === m }) { m.ricorrenza = nil }
            r.aggiorna(\.ultimaGenerazione, a: mese)
            r.aggiorna(\.giorno, a: prossimo.giorno)
            // un nome scritto dall'utente per questo contratto ("iCloud" invece di "Apple") resta
            if serie.movimenti.contains(where: { $0.titolo == r.nome }) || Classificatore.chiave(r.nome) == r.chiave { r.aggiorna(\.nome, a: serie.ultimo.titolo) }
            r.aggiorna(\.importo, a: serie.importo.centesimi)
            r.aggiorna(\.importoVariabile, a: serie.variabile)
            r.aggiorna(\.ogniMesi, a: serie.ogniMesi)
            r.aggiorna(\.tipo, a: serie.ultimo.tipo)
            r.aggiorna(\.categoria, a: serie.ultimo.categoria)
            r.aggiorna(\.sottocategoria, a: serie.ultimo.sottocategoria)
            r.aggiorna(\.conto, a: serie.ultimo.conto)
            // in pausa ci resta finché non arriva un altro pagamento: allora non era stata disdetta
            r.aggiorna(\.attiva, a: viva && (r.attiva || nuovoPagamento))
        }
        // una serie automatica che non si riconosce più (disdetta da anni, pagamenti eliminati) si mette in pausa da sola
        for r in esistenti where r.automatica && r.attiva && !usate.contains(r.persistentModelID) {
            if giorniDa(r.movimenti.map(\.data).max() ?? .distantPast, a: oggi) > Double(max(r.ogniMesi, 1)) * 30.4 + 80 { r.attiva = false }
        }
        try? context.save()
    }

    /// Quando si aspetta il prossimo pagamento, e se la serie è ancora viva. Un mese può saltare, perché l'ha detto l'utente o perché sono passati venti
    /// giorni e non si è visto: si aspetta quello dopo, e se manca anche lui è finita.
    private static func attesa(_ s: Serie, saltata: Date?, visto: Date) -> (data: Date, giorno: Int, viva: Bool) {
        let p = s.prossimo, limite = p.data.aggiungendo(giorni: max(20, tolleranza(s.ogniMesi))), detto = saltata.map { $0 >= p.data.inizioMese } ?? false
        guard detto || (s.ogniMesi == 1 && visto > limite) else { return (p.data, p.giorno, visto <= limite) }
        let dopo = data(p.giorno, delMese: p.data.inizioMese.aggiungendo(mesi: s.ogniMesi))
        return (dopo, p.giorno, visto <= dopo.aggiungendo(giorni: tolleranza(s.ogniMesi)))
    }

    /// Un contratto finito che riparte: un pagamento solo non fa ancora una serie, ma con lo stesso nome e lo stesso importo è lui.
    private static func ripresa(_ s: Serie, tra movimenti: [Movimento], esclusi: Set<PersistentIdentifier>) -> Serie {
        let ultimo = s.ultimo, chiave = ultimo.chiave, importo = s.importo
        guard let m = movimenti.last(where: { $0.chiave == chiave && $0.data > ultimo.data.aggiungendo(giorni: 35) && $0.tipo == ultimo.tipo && !esclusi.contains($0.persistentModelID)
            && ($0.importo > 0) == (ultimo.importo > 0) && abs(Abbinamento.nelConto($0) - importo) <= abs(importo) * (s.variabile ? 0.35 : 0.05) }) else { return s }
        return Serie(movimenti: s.movimenti + [m], ogniMesi: s.ogniMesi, variabile: s.variabile)
    }

    /// «Questo mese no»: non manca, si aspetta il prossimo. Se era già il secondo di fila, è finito.
    static func salta(_ r: Ricorrenza, in context: ModelContext, oggi: Date = Date()) {
        let prevista = prossimaData(r, oggi: oggi), ultimo = r.movimenti.map(\.data).max()
        r.saltata = prevista.inizioMese
        r.ultimaGenerazione = prevista.inizioMese
        if let ultimo, giorniDa(ultimo, a: prevista) > Double(max(r.ogniMesi, 1)) * 30.44 * 1.5 { r.attiva = false }
        aggiorna(in: context, oggi: oggi)
    }

    /// La ricorrenza già salvata di una serie: quella che ha già i suoi pagamenti, altrimenti quella dello stesso esercente con un
    /// importo vicino, o una scritta a mano con un altro nome ma stesso importo e stesso giorno.
    private static func trova(_ s: Serie, tra libere: [Ricorrenza]) -> Ricorrenza? {
        let legami = Dictionary(grouping: s.movimenti.compactMap(\.ricorrenza), by: \.persistentModelID).mapValues(\.count)
        if let r = libere.filter({ legami[$0.persistentModelID] != nil }).max(by: { legami[$0.persistentModelID]! < legami[$1.persistentModelID]! }) { return r }
        let importo = s.importo, chiave = s.ultimo.chiave, giorno = s.prossimo.giorno
        func vicino(_ r: Ricorrenza, _ scarto: Double) -> Bool { abs(r.importo - importo) <= abs(importo) * scarto }
        return libere.filter { r in
            guard (r.importo > 0) == (importo > 0) else { return false }
            if r.chiave == chiave || (r.chiave.isEmpty && Classificatore.chiave(r.nome) == chiave) { return r.importoVariabile || s.variabile || vicino(r, 0.35) }
            return !r.automatica && r.movimenti.isEmpty && vicino(r, 0.02) && distanza(r.giorno, giorno) <= 5
        }.min { abs($0.importo - importo) < abs($1.importo - importo) }
    }

    private static func nuova(_ s: Serie, in context: ModelContext) -> Ricorrenza {
        let r = Ricorrenza(nome: s.ultimo.titolo, importo: s.importo, tipo: s.ultimo.tipo, giorno: 1)
        r.automatica = true
        context.insert(r)
        return r
    }

    /// Elimina una ricorrenza; se i pagamenti arrivano dalla banca resta nascosta, così l'app non la ripropone.
    static func elimina(_ r: Ricorrenza, in context: ModelContext) {
        if r.automatica || !r.chiave.isEmpty {
            r.ignorata = true
            r.attiva = false
            for m in Array(r.movimenti) { m.ricorrenza = nil }
        } else { context.delete(r) }
        try? context.save()
    }

    // MARK: Riconoscimento

    /// Un pagamento con ciò che serve a confrontarlo, letto una volta sola: con migliaia di movimenti rileggerlo dal database a ogni
    /// confronto costa mezzo secondo.
    private struct Voce {
        let chiave: String
        /// In giorni.
        let data: Double
        /// Nella valuta del conto.
        let importo: Double
        let movimento: Movimento
    }

    static func serie(in movimenti: [Movimento]) -> [Serie] {
        let candidati = movimenti.compactMap { m -> Voce? in
            let chiave = m.chiave, importo = m.importo, tipo = m.tipo
            guard !chiave.isEmpty, tipo != .giroconto, !(tipo == .spesa && importo > 0) else { return nil }
            return Voce(chiave: chiave + (importo > 0 ? "+" : "-"), data: giorniDa(.distantPast, a: m.data), importo: Abbinamento.nelConto(m), movimento: m)
        }
        return Dictionary(grouping: candidati, by: \.chiave).values
            .flatMap { $0.count < 2 ? [] : serie(diUnEsercente: $0.sorted { ($0.data, $0.importo) < ($1.data, $1.importo) }) }
    }

    /// Con lo stesso esercente i contratti possono essere più d'uno (due abbonamenti, luce e gas, due SIM uguali), anche in mezzo ad
    /// acquisti sparsi: si segue ciascuno da un pagamento al successivo.
    private static func serie(diUnEsercente ordinati: [Voce]) -> [Serie] {
        // la classificazione vale per tutto l'esercente: bastano gli ultimi pagamenti
        let ultimi = ordinati.suffix(6).map(\.movimento), contratto = ultimi.contains(where: èContratto)
        guard contratto || !èAbitudine(ultimi.last!) else { return [] }
        let alMese = Double(ordinati.count) / Double(Set(ordinati.map { Int($0.data / 30.44) }).count), solo = alMese <= 1.3
        // se è l'unica cosa che si paga lì l'importo può ballare un po' (abbonamenti in valuta estera) e un contratto può anche raddoppiare
        // (cambio di piano); in mezzo ad altri pagamenti deve coincidere, salvo un rincaro ragionevole
        let scarto = solo ? 0.05 : 0.01, rincaroMassimo = contratto && solo ? 1 : 0.35
        let libero = contratto && alMese <= 2.5 && ultimi.contains(where: èBolletta)
        func stesso(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(0.02, abs(a) * scarto) }

        var resto = ordinati, trovate: [Serie] = []
        for (mesi, tolleranza) in periodi {
            // un addebito che slitta a cavallo di febbraio può tornare dopo 26 giorni: sotto i cinque di margine la serie si spezzerebbe
            let intervallo = Double(mesi) * 30.44, margine = contratto && solo ? tolleranza : (contratto || solo ? max(tolleranza / 2, 5) : tolleranza / 2)

            func catena(da inizio: Int) -> [Voce] {
                var c = [resto[inizio]], i = inizio + 1
                while true {
                    let ultimo = c.last!, prezzi = c.suffix(6).map(\.importo)
                    /// Tra i pagamenti che arrivano quando è atteso, il più simile per importo e data. Finita una promozione torna il prezzo di prima.
                    func migliore(_ atteso: Double, prezzoNuovo: Bool) -> Int? {
                        var scelto: Int?, minimo = Double.infinity
                        for k in i..<resto.count where resto[k].data - ultimo.data >= atteso - margine {
                            let giorni = resto[k].data - ultimo.data, a = ultimo.importo, b = resto[k].importo
                            if giorni > atteso + margine { break }
                            var costo = abs(giorni - atteso) / margine
                            if !prezzi.contains(where: { stesso($0, b) }) {
                                guard libero || (prezzoNuovo && abs(b / a - 1) <= rincaroMassimo && (contratto || c.count >= 3)) else { continue }
                                costo += 1 + 2 * abs(log(b / a))
                            }
                            if costo < minimo { (scelto, minimo) = (k, costo) }
                        }
                        return scelto
                    }
                    // uno può saltare; un corso o una palestra d'estate si fermano per due o tre mesi, e a settembre è lo stesso contratto
                    let pausa = mesi == 1 && contratto && c.count >= 3
                    guard let k = migliore(intervallo, prezzoNuovo: true) ?? migliore(intervallo * 2, prezzoNuovo: false)
                        ?? (pausa ? migliore(intervallo * 3, prezzoNuovo: false) ?? migliore(intervallo * 4, prezzoNuovo: false) : nil) else { return c }
                    c.append(resto[k])
                    i = k + 1
                }
            }
            func èSerie(_ c: [Voce]) -> Bool {
                let passi = c.count - 1, saltati = zip(c, c.dropFirst()).filter { $1.data - $0.data > intervallo + margine }.count
                if passi < 1 { return false }
                if passi == 1 {
                    // a sei mesi o un anno devono somigliarsi: un'assicurazione rincarata sì, la tredicesima e il premio di giugno no
                    let simili = mesi >= 6 ? abs(c[1].importo / c[0].importo - 1) <= 0.35 : stesso(c[0].importo, c[1].importo) || DatiIniziali.è(c[1].movimento.categoria, "Stipendio")
                    return contratto && saltati == 0 && simili
                }
                guard saltati * 4 <= passi || (saltati == 1 && !libero) else { return false }
                // la stessa cifra pagata di continuo (un biglietto, un caffè) non è un contratto anche se una volta al mese cade giusta
                let uguali = resto.filter { v in v.data >= c[0].data && v.data <= c.last!.data && c.contains { stesso($0.importo, v.importo) } }.count
                return libero || Double(uguali) <= Double(c.count) * (contratto ? 2.6 : 1.3)
            }

            var i = 0
            while i < resto.count {
                let c = catena(da: i)
                guard èSerie(c) else { i += 1; continue }
                let coppie = zip(c, c.dropFirst()).suffix(5), uguali = coppie.filter { abs($1.importo / $0.importo - 1) <= 0.05 }.count
                // luce, gas e acqua cambiano sempre, anche se due bollette di fila si somigliano; le altre se cambiano più spesso di quanto tornino uguali
                let utenza = uguali < coppie.count && ["Luce e gas", "Acqua"].contains(c.last!.movimento.sottocategoria)
                trovate.append(Serie(movimenti: c.map(\.movimento), ogniMesi: mesi, variabile: utenza || (mesi < 6 && uguali * 2 < coppie.count)))
                resto.removeAll { v in c.contains { $0.movimento === v.movimento } }
            }
        }
        // di due pagamenti soli, o di importi sempre diversi, ci si fida se spiegano quasi tutto ciò che si paga lì
        if !resto.isEmpty { trovate.removeAll { $0.movimenti.count == 2 } }
        if resto.count * 3 > ordinati.count { trovate.removeAll(where: \.variabile) }
        return trovate
    }

    private static func èAbitudine(_ m: Movimento) -> Bool {
        sottoAbitudini.contains(m.sottocategoria) || èBiglietto(m) || abitudini.contains { DatiIniziali.è(m.categoria, $0) }
    }

    /// Un biglietto del tram o del treno, non un abbonamento ai mezzi.
    private static func èBiglietto(_ m: Movimento) -> Bool { ["Mezzi pubblici", "Treni e pullman"].contains(m.sottocategoria) && abs(m.importo) < 15 }

    private static func èContratto(_ m: Movimento) -> Bool {
        (sottoContratti.contains(m.sottocategoria) && !èBiglietto(m)) || m.tipo == .investimento || èAddebitoDiretto(m)
            || (!occasionali.contains(m.sottocategoria) && contratti.contains { DatiIniziali.è(m.categoria, $0) })
    }

    private static func èBolletta(_ m: Movimento) -> Bool {
        bollette.contains(m.sottocategoria) || èAddebitoDiretto(m) || DatiIniziali.è(m.categoria, "Stipendio")
            || (m.sottocategoria.isEmpty && DatiIniziali.è(m.categoria, "Casa e bollette"))
    }

    private static func èAddebitoDiretto(_ m: Movimento) -> Bool {
        (m.codiceOperazione ?? "").contains("RDDT") || Classificatore.contiene(Classificatore.normalizza(m.descrizioneOriginale), ["sdd", "addebito diretto"])
    }

    private static func giorniDa(_ a: Date, a b: Date) -> Double { b.timeIntervalSince(a) / 86_400 }

    // MARK: Giorni del mese

    /// Il giorno `giorno` di un mese; l'ultimo se il mese è più corto (31 → 28 febbraio).
    static func data(_ giorno: Int, delMese mese: Date) -> Date {
        mese.inizioMese.aggiungendo(giorni: min(max(giorno, 1), CalcoliDashboard.giorniNelMese(mese)) - 1)
    }

    /// Distanza tra due giorni del mese: tra il 30 e il 2 ci sono due giorni, non ventotto.
    private static func distanza(_ a: Int, _ b: Int) -> Int { min(abs(a - b), 31 - abs(a - b)) }

    /// Il giorno del mese in cui cade di solito un pagamento: quello più vicino a tutti gli altri. L'ultimo del mese vale 31.
    static func giornoAbituale(_ date: [Date]) -> Int {
        let giorni = date.map { $0.aggiungendo(giorni: 1).giorno == 1 ? 31 : $0.giorno }
        func scarto(_ g: Int) -> Double { giorni.reduce(0) { $0 + Double(distanza(g, $1)) } - Double(giorni.filter { $0 == g }.count) / 10 }
        return giorni.reversed().min { scarto($0) < scarto($1) } ?? 1
    }

    // MARK: Prossimi pagamenti

    struct Atteso: Identifiable {
        let ricorrenza: Ricorrenza
        /// Quando conta nella previsione: mai prima di oggi.
        let data: Date
        /// Il giorno in cui cade: prima di `data` se è in ritardo.
        let prevista: Date
        /// In euro, con segno. Una bolletta che cambia con le stagioni vale quanto un anno prima.
        let importo: Double
        /// Dovrebbe essere già passato, ma i dati del conto si fermano prima (la carta aspetta l'estratto).
        let nonVisto: Bool
        var id: String { "\(ricorrenza.persistentModelID.hashValue)-\(prevista.timeIntervalSince1970)" }
        /// Perché non conta nel suo giorno.
        var nota: String? {
            guard prevista < data else { return nil }
            return nonVisto ? String(localized: "atteso \(prevista.giornoCorto), manca l'estratto") : String(localized: "in ritardo, atteso \(prevista.giornoCorto)")
        }
    }

    /// Quando cade il prossimo pagamento, anche se quel giorno è già passato.
    static func prossimaData(_ r: Ricorrenza, oggi: Date = Date()) -> Date {
        data(r.giorno, delMese: r.ultimaGenerazione?.aggiungendo(mesi: max(r.ogniMesi, 1)) ?? oggi)
    }

    private static func attive(in context: ModelContext) -> [Ricorrenza] {
        (try? context.fetch(FetchDescriptor<Ricorrenza>(predicate: #Predicate { $0.attiva && !$0.ignorata }))) ?? []
    }

    /// Pagamenti fissi attesi da oggi a `fine` (esclusa), dal più vicino. Uno in ritardo di pochi giorni resta atteso per oggi, e così
    /// uno già passato questo mese su una carta di cui non è ancora arrivato l'estratto.
    static func attesi(fino fine: Date, in context: ModelContext, oggi: Date = Date()) -> [Atteso] {
        let giorno = calendario.startOfDay(for: oggi), attive = attive(in: context)
        guard !attive.isEmpty else { return [] }
        let coperture = Contabilita.coperture(in: context, oggi: oggi)
        var risultato: [Atteso] = []
        for r in attive {
            let passo = max(r.ogniMesi, 1), visto = r.conto.flatMap { coperture[$0.persistentModelID]?.al } ?? oggi
            let limite = giorno.aggiungendo(giorni: -max(10, tolleranza(passo)))
            var mese = prossimaData(r, oggi: oggi).inizioMese
            while mese < fine {
                let prevista = data(r.giorno, delMese: mese), nonVisto = prevista < giorno && prevista > visto
                // non ancora visto ma del mese scorso: conterà lì, quando arriva l'estratto
                if prevista < fine, prevista >= (nonVisto ? giorno.inizioMese : limite) {
                    risultato.append(Atteso(ricorrenza: r, data: max(prevista, giorno), prevista: prevista, importo: importoAtteso(r, il: prevista), nonVisto: nonVisto))
                }
                mese = mese.aggiungendo(mesi: passo)
            }
        }
        return risultato.sorted { ($0.data, $0.prevista, $0.ricorrenza.nome) < ($1.data, $1.prevista, $1.ricorrenza.nome) }   // lo stesso giorno sempre nello stesso ordine
    }

    private static func inEuro(_ importo: Double, _ r: Ricorrenza) -> Double { Contabilita.inEuro(importo, valuta: r.conto?.valuta ?? "EUR") }

    /// Bolletta: quella dello stesso periodo dell'anno prima, se c'è; altrimenti la media delle ultime due.
    private static func importoAtteso(_ r: Ricorrenza, il data: Date) -> Double {
        guard r.importoVariabile, r.importo < 0 else { return inEuro(r.importo, r) }
        let pagati = r.movimenti.sorted { $0.data < $1.data }, unAnnoPrima = data.aggiungendo(mesi: -12)
        if let m = pagati.min(by: { abs(giorniDa($0.data, a: unAnnoPrima)) < abs(giorniDa($1.data, a: unAnnoPrima)) }),
           abs(giorniDa(m.data, a: unAnnoPrima)) <= Double(r.ogniMesi) * 16 { return inEuro(Abbinamento.nelConto(m), r) }
        let ultime = pagati.suffix(2).map(Abbinamento.nelConto)
        return inEuro(ultime.isEmpty ? r.importo : ultime.reduce(0, +) / Double(ultime.count), r)
    }

    // MARK: Cambi di prezzo

    /// Un prezzo che cambia, in euro e senza segno.
    struct Rincaro {
        let ricorrenza: Ricorrenza
        let prima: Double
        let dopo: Double
        let dal: Date
        var aumentoAnnuo: Double { (dopo - prima) * 12 / Double(max(ricorrenza.ogniMesi, 1)) }
        var percentuale: Double { dopo / prima - 1 }
    }

    /// Cambi di prezzo di un pagamento a importo fisso, dal più recente. Un mese in promozione non conta, e nemmeno un abbonamento in
    /// valuta estera che balla col cambio: lì l'importo è diverso ogni volta.
    static func variazioni(_ r: Ricorrenza) -> [Rincaro] {
        guard !r.importoVariabile else { return [] }
        let pagati = r.movimenti.filter { ($0.importo > 0) == (r.importo > 0) }.sorted { $0.data < $1.data }
        var livelli: [(importo: Double, dal: Date, quanti: Int)] = []
        func aggiungi(_ l: (importo: Double, dal: Date, quanti: Int)) {
            if let u = livelli.last, abs(u.importo - l.importo) < 0.011 { livelli[livelli.count - 1].quanti += l.quanti } else { livelli.append(l) }
        }
        for m in pagati { aggiungi((abs(Abbinamento.nelConto(m)), m.data, 1)) }
        if r.ogniMesi < 6 {
            guard livelli.count * 2 <= pagati.count + 1 else { return [] }
            let stabili = livelli.enumerated().filter { $0.element.quanti > 1 || $0.offset == livelli.count - 1 }.map(\.element)
            livelli = []
            stabili.forEach(aggiungi)
        }
        return zip(livelli, livelli.dropFirst()).filter { abs($1.importo - $0.importo) >= max(0.10, $0.importo * 0.01) }
            .map { Rincaro(ricorrenza: r, prima: inEuro($0.importo, r), dopo: inEuro($1.importo, r), dal: $1.dal) }.reversed()
    }

    /// Ultimo cambio di prezzo, se è un aumento di `entro` giorni fa o meno.
    static func rincaro(_ r: Ricorrenza, entro: Int = 60, oggi: Date = Date()) -> Rincaro? {
        guard r.importo < 0, let v = variazioni(r).first, v.dopo > v.prima, giorniDa(v.dal, a: oggi) <= Double(entro) else { return nil }
        return v
    }

    /// Gli aumenti recenti di tutti i pagamenti attivi.
    static func rincari(in context: ModelContext, oggi: Date = Date()) -> [Rincaro] { attive(in: context).compactMap { rincaro($0, oggi: oggi) } }

    // MARK: Avvisi

    static func avvisi(in context: ModelContext, oggi: Date = Date()) -> [Avviso] {
        let coperture = Contabilita.coperture(in: context, oggi: oggi)
        // i rincari stanno tra i consigli, con quanto costano in più: qui solo ciò che forse è un errore
        return attive(in: context).compactMap { mancante($0, visto: $0.conto.flatMap { coperture[$0.persistentModelID]?.al } ?? oggi, oggi: oggi) }
            + doppiAddebiti(in: context, oggi: oggi)
    }

    /// Un pagamento fisso che manca da più giorni di quanti ne balli di solito, se i dati del conto arrivano fin lì.
    private static func mancante(_ r: Ricorrenza, visto: Date, oggi: Date) -> Avviso? {
        let prevista = prossimaData(r, oggi: oggi), pazienza = r.importoVariabile || r.ogniMesi > 1 ? tolleranza(r.ogniMesi) : 5
        // dopo un mese e mezzo non è un ritardo: quelle trovate dall'app sono già in pausa, una scritta a mano forse non arriva da lì
        guard r.ultimaGenerazione != nil, prevista.aggiungendo(giorni: pazienza) <= min(visto, oggi), giorniDa(prevista, a: oggi) < 45 else { return nil }
        return Avviso(id: "mancante-\(r.chiave.isEmpty ? r.nome : r.chiave)-\(prevista.breve)", gravita: .daGuardare, icona: "calendar.badge.exclamationmark",
                      testo: r.importo > 0 ? String(localized: "Manca un'entrata: \(r.nome), attesa \(prevista.giornoEsteso).") : String(localized: "Manca un pagamento: \(r.nome), atteso \(prevista.giornoEsteso)."),
                      destinazione: .ricorrenza(r.persistentModelID), saltabile: r.persistentModelID)
    }

    /// Stesso esercente, stesso importo, stesso giorno, su un conto collegato. Sotto i 5 € sono due biglietti o due caffè.
    /// Se i soldi sono già tornati, o di tutti e due c'è lo scontrino, è a posto.
    private static func doppiAddebiti(in context: ModelContext, oggi: Date) -> [Avviso] {
        struct Impronta: Hashable { let chiave: String, giorno: Date, importo: Double, conto: PersistentIdentifier? }
        func gruppi(_ m: [Movimento]) -> [[Movimento]] {
            Array(Dictionary(grouping: m) { Impronta(chiave: $0.chiave, giorno: calendario.startOfDay(for: $0.data), importo: $0.importo, conto: $0.conto?.persistentModelID) }.values.filter { $0.count > 1 })
        }
        let recenti = Contabilita.movimenti(da: oggi.aggiungendo(giorni: -30), a: oggi.aggiungendo(giorni: 1), in: context)
            .filter { $0.tipo == .spesa && $0.importo <= -5 && !$0.chiave.isEmpty && $0.idEsterno != nil && $0.conto?.ebAccountUid != nil }
        return gruppi(recenti).compactMap { gruppo in
            let m = gruppo[0], chiave = m.chiave, giorno = calendario.startOfDay(for: m.data)
            let tornati = Contabilita.movimenti(da: giorno, a: oggi.aggiungendo(giorni: 1), in: context).contains { $0.chiave == chiave && abs($0.importo + m.importo) < 0.005 }
            // due SIM uguali sono due contratti; e dove capita di continuo (due ingressi, due biglietti) non è un errore
            guard !tornati, gruppo.contains(where: { $0.scontrino == nil }), Set(gruppo.compactMap { $0.ricorrenza?.persistentModelID }).count < 2,
                  gruppi((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.chiave == chiave }))) ?? []).count == 1 else { return nil }
            return Avviso(id: "doppio-\(chiave)-\(giorno.breve)", gravita: .daGuardare, icona: "square.on.square",
                          testo: String(localized: "Due addebiti uguali \(giorno.giornoEsteso): \(m.titolo), \((-m.importo).euro) ciascuno."),
                          destinazione: .movimenti(FiltroMovimenti(titolo: m.titolo, da: giorno, a: giorno.aggiungendo(giorni: 1), tipo: .spesa, conto: m.conto?.persistentModelID)))
        }
    }
}

extension Date {
    /// "venerdì 8 gennaio": col giorno della settimana davanti non serve l'articolo, che in italiano cambia col numero ("l'8", "il 9").
    var giornoEsteso: String { formatted(Date.stile.weekday(.wide).day().month(.wide)) }
    /// "ven 8 gen"
    var giornoCorto: String { formatted(Date.stile.weekday(.abbreviated).day().month(.abbreviated)) }
}

/// Mediana (0 se vuoto): a differenza della media, un mese strano non la sposta.
func mediana(_ v: [Double]) -> Double {
    guard !v.isEmpty else { return 0 }
    let o = v.sorted(), n = o.count
    return n % 2 == 1 ? o[n / 2] : (o[n / 2 - 1] + o[n / 2]) / 2
}

#if DEBUG
/// Database in memoria per provare pagamenti fissi, previsione e budget.
@MainActor final class BancoProva {
    let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    init() { DatiIniziali.inserisciSeVuoto(ctx) }

    static func g(_ anno: Int, _ mese: Int, _ giorno: Int) -> Date { calendario.date(from: DateComponents(year: anno, month: mese, day: giorno))! }

    @discardableResult
    func paga(_ nome: String, _ importo: Double, _ date: [Date], _ categoria: String? = nil, _ sotto: String = "", tipo: TipoMovimento? = nil, conto: Conto? = nil) -> [Movimento] {
        date.enumerated().map { i, data in
            let m = Movimento(data: data, importo: Contabilita.inEuro(importo, valuta: conto?.valuta ?? "EUR"), tipo: tipo ?? (importo > 0 ? .entrata : .spesa), titolo: nome, origine: .banca, stato: .confermato)
            ctx.insert(m)
            if let v = conto?.valuta, v != "EUR" { (m.importoOriginale, m.valutaOriginale) = (importo, v); m.importo += Double(i) / 100 }   // il cambio balla
            m.categoria = categoria.flatMap { Classificatore.categoria(nome: $0, in: ctx) }
            m.sottocategoria = sotto
            m.conto = conto
            m.chiave = Classificatore.chiave(nome)
            m.idEsterno = (conto?.tipo == .carta ? "file:" : "") + UUID().uuidString
            return m
        }
    }
    /// Stesso giorno per `volte` mesi.
    static func ogniMese(dal data: Date, _ volte: Int) -> [Date] { (0..<volte).map { data.aggiungendo(mesi: $0) } }

    func conto(_ nome: String, _ tipo: TipoConto = .corrente, sync: Date? = nil, saldo: Double? = nil, valuta: String = "EUR") -> Conto {
        let c = Conto(nome: nome, tipo: tipo)
        ctx.insert(c)
        c.valuta = valuta
        guard let sync else { return c }
        c.ebAccountUid = nome
        c.saldoBanca = saldo
        let b = ConnessioneBanca(banca: nome, sessionId: nome, scadenza: .distantFuture)
        b.accountUids = [nome]
        b.ultimaSync = sync
        ctx.insert(b)
        return c
    }
    func aggiorna(_ oggi: Date) { try! ctx.save(); Ricorrenti.aggiorna(in: ctx, oggi: oggi) }
    var ricorrenze: [Ricorrenza] { try! ctx.fetch(FetchDescriptor<Ricorrenza>(sortBy: [SortDescriptor(\.nome), SortDescriptor(\.importo)])) }
    /// "Acme 27/1, Affitto 1/2"
    func attesi(fino fine: Date, oggi: Date) -> String {
        Ricorrenti.attesi(fino: fine, in: ctx, oggi: oggi).map { "\($0.ricorrenza.nome) \($0.data.giorno)/\($0.data.mese)" }.joined(separator: ", ")
    }
}

extension Ricorrenti {
    @MainActor static func autoverifica() {
        typealias B = BancoProva
        let g = B.g
        func uguale<T: Equatable>(_ a: T, _ b: T, _ cosa: String) { precondition(a == b, "\(cosa): \(a) invece di \(b)") }
        /// Un solo esercente, pagamenti alle date e agli importi dati: cosa si trova e cosa si aspetta.
        func caso(_ pagamenti: [(Date, Double)], _ categoria: String, _ sotto: String = "", oggi: Date, fino: Date) -> (b: BancoProva, r: [Ricorrenza], attesi: String) {
            let b = BancoProva()
            for (d, i) in pagamenti { b.paga("X", i, [d], categoria, sotto) }
            b.aggiorna(oggi)
            b.aggiorna(oggi)   // la seconda volta non cambia nulla
            return (b, b.ricorrenze.filter(\.attiva), b.attesi(fino: fino, oggi: oggi))
        }

        // — date —
        let gennaio = g(2027, 1, 5), febbraio = g(2027, 2, 1), marzo = g(2027, 3, 1)
        uguale(caso([(g(2026, 8, 27), 1800), (g(2026, 9, 25), 1800), (g(2026, 10, 27), 1800), (g(2026, 11, 27), 1800), (g(2026, 12, 23), 1800)], "Stipendio", oggi: gennaio, fino: febbraio).attesi,
               "X 27/1", "stipendio il 27, a volte anticipato")
        uguale(caso([(g(2026, 9, 30), 1800), (g(2026, 10, 30), 1800), (g(2026, 11, 30), 1800), (g(2026, 12, 31), 1800), (g(2027, 1, 29), 1800)], "Stipendio", oggi: g(2027, 2, 2), fino: g(2027, 4, 1)).attesi,
               "X 28/2, X 31/3", "stipendio l'ultimo del mese")
        uguale(caso([(g(2026, 9, 1), 1800), (g(2026, 10, 1), 1800), (g(2026, 10, 30), 1800), (g(2026, 12, 1), 1800), (g(2026, 12, 31), 1800)], "Stipendio", oggi: gennaio, fino: marzo).attesi,
               "X 1/2", "stipendio del 1° già arrivato il 31 dicembre")
        uguale(caso([(g(2026, 7, 31), -120), (g(2026, 8, 31), -120), (g(2026, 9, 30), -120), (g(2026, 11, 2), -120)], "Istruzione", oggi: g(2026, 11, 10), fino: g(2026, 12, 1)).attesi,
               "X 30/11", "rata del 31 scivolata al 2")
        uguale(caso([(g(2026, 7, 8), -10.99), (g(2026, 8, 8), -10.99), (g(2026, 9, 8), -10.99), (g(2026, 11, 9), -10.99), (g(2026, 12, 8), -10.99)], "Abbonamenti", oggi: gennaio, fino: febbraio).attesi,
               "X 8/1", "un mese senza dati in mezzo")
        uguale(caso((0..<8).map { (g(2026, 5, 30).aggiungendo(giorni: 28 * $0), -10) }, "Casa e bollette", "Internet e telefono", oggi: g(2026, 12, 20), fino: g(2027, 1, 20)).attesi,
               "X 9/1", "ricarica ogni 28 giorni")
        let bimestrale = caso([(g(2026, 1, 28), -61), (g(2026, 4, 2), -48), (g(2026, 5, 29), -90), (g(2026, 8, 5), -102), (g(2026, 9, 30), -88)], "Casa e bollette", "Luce e gas", oggi: g(2026, 10, 10), fino: g(2027, 1, 1))
        uguale(bimestrale.r.map(\.ogniMesi), [2], "bolletta bimestrale irregolare")
        precondition(bimestrale.r[0].importoVariabile && bimestrale.attesi == "X 30/11", bimestrale.attesi)

        // — più contratti, o nessuno, con lo stesso esercente —
        let due = BancoProva()
        due.paga("Mela", -10.99, B.ogniMese(dal: g(2026, 7, 5), 6), "Abbonamenti")
        due.paga("Mela", -2.99, B.ogniMese(dal: g(2026, 7, 5), 5), "Abbonamenti")
        due.paga("Mela", -9.99, [g(2026, 10, 18)], "Abbonamenti")   // un acquisto
        due.aggiorna(g(2026, 11, 20))
        due.paga("Mela", -3.99, [g(2026, 12, 5)], "Abbonamenti")
        due.aggiorna(g(2026, 12, 10))
        uguale(due.ricorrenze.map(\.importo), [-10.99, -3.99], "due abbonamenti, uno rincarato")
        uguale(due.ricorrenze.map(\.movimenti.count), [6, 6], "ognuno coi suoi pagamenti")
        uguale(rincaro(due.ricorrenze[1], oggi: g(2026, 12, 10)).map { $0.aumentoAnnuo.centesimi }, 12, "rincaro di 1 € al mese")
        precondition(rincaro(due.ricorrenze[1], oggi: g(2027, 3, 1)) == nil && variazioni(due.ricorrenze[1]).count == 1, "rincaro vecchio")
        due.ricorrenze[1].nome = "Nuvola"
        due.aggiorna(g(2026, 12, 11))
        uguale(due.ricorrenze.map(\.nome), ["Mela", "Nuvola"], "il nome dato a un contratto resta")
        let sim = caso(B.ogniMese(dal: g(2026, 8, 12), 5).flatMap { [($0, -9.99), ($0, -9.99)] }, "Casa e bollette", "Internet e telefono", oggi: g(2026, 12, 20), fino: febbraio)
        uguale(sim.attesi, "X 12/1, X 12/1", "due SIM uguali")
        let luceGas = caso(zip(B.ogniMese(dal: g(2026, 8, 5), 5), [(61.0, 30.0), (48, 25), (52, 41), (77, 90), (69, 110)]).flatMap { [($0, -$1.0), ($0.aggiungendo(giorni: 15), -$1.1)] },
                           "Casa e bollette", "Luce e gas", oggi: g(2026, 12, 28), fino: febbraio)
        uguale(luceGas.attesi, "X 5/1, X 20/1", "luce e gas dallo stesso fornitore")
        uguale(caso((0..<36).map { (g(2026, 1, 1).aggiungendo(giorni: $0 * 10 + ($0 * 7) % 9), -(1.3 + Double(($0 * 5) % 11) * 0.4)) }, "Altro", oggi: g(2026, 12, 30), fino: febbraio).r.count, 0, "un bar sconosciuto")
        uguale(caso([(g(2026, 9, 4), -5), (g(2027, 3, 3), -5)], "Altro", oggi: g(2027, 3, 4), fino: g(2027, 4, 1)).r.count, 0, "due caffè a sei mesi di distanza")
        uguale(caso([(g(2026, 12, 18), 2214.8), (g(2027, 6, 11), 1086.5)], "Stipendio", oggi: g(2027, 6, 20), fino: g(2028, 1, 1)).r.count, 0, "tredicesima e premio di giugno")
        for (sotto, categoria, importo) in [("Mezzi pubblici", "Trasporti", -2.2), ("Treni e pullman", "Trasporti", -10.4), ("Vestiti", "Abbigliamento", -34.49)] {
            uguale(caso(B.ogniMese(dal: g(2026, 11, 18), 4).map { ($0, importo) }, categoria, sotto, oggi: g(2027, 2, 20), fino: g(2027, 4, 1)).r.count, 0, "biglietti e vestiti che costano sempre uguale")
        }
        uguale(caso(B.ogniMese(dal: g(2026, 11, 18), 4).map { ($0, -39) }, "Trasporti", "Mezzi pubblici", oggi: g(2027, 2, 20), fino: g(2027, 4, 1)).r.count, 1, "abbonamento ai mezzi")
        uguale(caso((B.ogniMese(dal: g(2026, 11, 20), 8) + [g(2027, 9, 20)]).map { ($0, -60) }, "Istruzione", oggi: g(2027, 9, 30), fino: g(2027, 11, 1)).attesi, "X 20/10", "un corso che riprende a settembre")
        uguale(caso([(g(2026, 12, 1), -750), (g(2027, 1, 2), -750)], "Casa e bollette", "Affitto", oggi: gennaio, fino: marzo).attesi, "X 2/2", "primo mese d'uso: a un contratto bastano due pagamenti")

        // — importi —
        let stipendio = caso([(g(2026, 7, 27), 2650), (g(2026, 8, 27), 2735), (g(2026, 9, 25), 2650), (g(2026, 10, 27), 2650), (g(2026, 11, 27), 2650), (g(2026, 12, 18), 2420), (g(2026, 12, 23), 2790)], "Stipendio", oggi: gennaio, fino: febbraio)
        uguale(stipendio.attesi, "X 27/1", "stipendio con tredicesima")
        uguale(stipendio.r.map(\.importo), [2650], "lo straordinario di dicembre non si dà per scontato")
        let polizza = caso([(g(2026, 2, 3), -412), (g(2027, 2, 5), -500)], "Trasporti", "Assicurazione auto", oggi: g(2027, 2, 20), fino: marzo)
        uguale(polizza.r.map { [$0.ogniMesi, Int($0.importo)] }, [[12, -500]], "assicurazione annuale")
        uguale(rincaro(polizza.r[0], oggi: g(2027, 2, 20))?.aumentoAnnuo, 88, "rincaro dell'assicurazione")
        let gas = caso(zip(B.ogniMese(dal: g(2026, 1, 22), 12), [95.0, 88, 60, 30, 20, 18, 18, 19, 22, 45, 80, 92]).map { ($0, -$1) }, "Casa e bollette", "Luce e gas", oggi: gennaio, fino: febbraio)
        uguale(Ricorrenti.attesi(fino: febbraio, in: gas.b.ctx, oggi: gennaio).map(\.importo), [-95], "il gas di gennaio vale quello di un anno prima")
        uguale(gas.r.map { $0.importoAnnuo.rounded() }, [587], "costo annuo del gas")
        for (nome, importi) in [("in dollari", [10.21, 10.35, 10.08, 10.08, 10.44, 10.31, 10.62]), ("con un mese in promozione", [4.99, 4.99, 4.99, 4.99, 4.99, 0.99, 4.99])] {
            let c = caso(zip(B.ogniMese(dal: g(2026, 6, 8), 7), importi).map { ($0, -$1) }, "Abbonamenti", oggi: g(2026, 12, 10), fino: febbraio)
            precondition(c.r.count == 1 && !c.r[0].importoVariabile && rincaro(c.r[0], oggi: g(2026, 12, 10)) == nil, "abbonamento \(nome)")
        }
        let cambioPrima = UserDefaults.standard.double(forKey: "cambio.CHF")
        defer { UserDefaults.standard.set(cambioPrima, forKey: "cambio.CHF") }
        Portafoglio.salvaCambio("CHF", 1.07)
        let svizzera = BancoProva()
        svizzera.paga("Abo", -20, B.ogniMese(dal: g(2026, 8, 8), 5), "Abbonamenti", conto: svizzera.conto("Franchi", valuta: "CHF"))
        svizzera.aggiorna(gennaio)
        uguale(svizzera.ricorrenze.map { [$0.importo, $0.importoAnnuo.centesimi] }, [[-20, 256.8]], "importo in franchi, costo annuo in euro")
        uguale(Ricorrenti.attesi(fino: febbraio, in: svizzera.ctx, oggi: gennaio).map(\.importo), [-21.4], "atteso in euro")

        // — serie che cambiano —
        func piu(_ importo: Double, _ date: [Date], _ categoria: String, giri: [Date], altro: (Double, [Date])? = nil) -> (b: BancoProva, r: [Ricorrenza]) {
            let b = BancoProva()
            b.paga("X", importo, date, categoria)
            if let altro { b.paga("X", altro.0, altro.1, categoria) }
            giri.forEach(b.aggiorna)
            return (b, b.ricorrenze)
        }
        let slittato = piu(-2.99, [g(2026, 10, 6), g(2026, 11, 6), g(2026, 12, 7), g(2027, 1, 6), g(2027, 2, 8), g(2027, 3, 6), g(2027, 4, 6)], "Abbonamenti",
                           giri: [g(2027, 2, 10), g(2027, 3, 10), g(2027, 4, 22)], altro: (-10.99, B.ogniMese(dal: g(2026, 10, 20), 7)))
        uguale(slittato.r.map(\.attiva), [true, true], "addebito slittato a febbraio, accanto a un altro abbonamento")
        let ripresa = piu(-40, B.ogniMese(dal: g(2026, 6, 10), 4), "Svago e cultura", giri: [g(2026, 9, 20), g(2026, 11, 20)])
        uguale(ripresa.r.map(\.attiva), [false], "sospesa: in pausa da sola")
        ripresa.b.paga("X", -40, B.ogniMese(dal: g(2027, 1, 10), 3), "Svago e cultura")
        ripresa.b.aggiorna(g(2027, 3, 12))
        uguale(ripresa.b.ricorrenze.map(\.attiva), [true], "ripresa mesi dopo: è la stessa, non un doppione")
        let piano = piu(-9.99, B.ogniMese(dal: g(2026, 5, 12), 6), "Abbonamenti", giri: [g(2026, 10, 20), g(2026, 11, 20), g(2026, 12, 20)], altro: (-17.99, B.ogniMese(dal: g(2026, 11, 12), 2)))
        uguale(piano.r.map { rincaro($0, oggi: g(2026, 12, 20))?.aumentoAnnuo.rounded() }, [96], "cambio di piano: un contratto solo, 96 € in più all'anno")
        uguale(caso(zip(B.ogniMese(dal: g(2026, 8, 3), 5), [21.4, 26.1, 18.9, 30.2, 24.7]).map { ($0, -$1) }, "Abbonamenti", oggi: g(2026, 12, 20), fino: febbraio).r.map(\.importoVariabile), [true], "servizio a consumo")
        let tredicesima = piu(1800, B.ogniMese(dal: g(2026, 8, 27), 4), "Stipendio", giri: [g(2026, 12, 23)], altro: (1650, [g(2026, 12, 22)]))
        tredicesima.b.paga("X", 1800, [g(2026, 12, 27)], "Stipendio")
        tredicesima.b.aggiorna(g(2026, 12, 28))
        uguale(tredicesima.b.ricorrenze.map(\.movimenti.count), [5], "tredicesima scambiata per lo stipendio finché non arriva quello vero")

        // — pausa, eliminazione, scritte a mano —
        let musica = BancoProva()
        musica.paga("Musica", -10.99, B.ogniMese(dal: g(2026, 8, 8), 5), "Abbonamenti")
        musica.aggiorna(g(2026, 12, 10))
        musica.ricorrenze[0].attiva = false
        musica.aggiorna(g(2026, 12, 12))
        precondition(!musica.ricorrenze[0].attiva, "la pausa decisa dall'utente resta")
        musica.paga("Musica", -10.99, [g(2027, 1, 8)], "Abbonamenti")
        musica.aggiorna(g(2027, 1, 9))
        precondition(musica.ricorrenze.map(\.attiva) == [true], "se arriva un altro pagamento non era stata disdetta")
        musica.aggiorna(g(2027, 3, 1))
        precondition(musica.ricorrenze[0].attiva && musica.attesi(fino: g(2027, 3, 31), oggi: g(2027, 3, 1)) == "Musica 8/3", "un mese può saltare: si aspetta quello dopo")
        musica.aggiorna(g(2027, 3, 17))
        precondition(!musica.ricorrenze[0].attiva, "due mesi di fila: è finita")
        musica.paga("Musica", -10.99, [g(2027, 6, 8)], "Abbonamenti")
        musica.aggiorna(g(2027, 6, 9))
        precondition(musica.ricorrenze.map(\.attiva) == [true] && musica.ricorrenze[0].movimenti.count == 7 && musica.attesi(fino: g(2027, 7, 31), oggi: g(2027, 6, 9)) == "Musica 8/7", "riparte: è lei, dal primo pagamento")
        // detto dall'utente: il mese sparisce, il prossimo si aspetta; detto due volte di fila è finito
        precondition(avvisi(in: musica.ctx, oggi: g(2027, 7, 15)).contains { $0.saltabile == musica.ricorrenze[0].persistentModelID })
        salta(musica.ricorrenze[0], in: musica.ctx, oggi: g(2027, 7, 15))
        precondition(musica.ricorrenze[0].attiva && avvisi(in: musica.ctx, oggi: g(2027, 7, 15)).isEmpty && musica.attesi(fino: g(2027, 8, 31), oggi: g(2027, 7, 15)) == "Musica 8/8", "\(musica.attesi(fino: g(2027, 8, 31), oggi: g(2027, 7, 15)))")
        precondition(avvisi(in: musica.ctx, oggi: g(2027, 8, 14)).count == 1, "il mese dopo si ripresenta")
        salta(musica.ricorrenze[0], in: musica.ctx, oggi: g(2027, 8, 14))
        precondition(!musica.ricorrenze[0].attiva && avvisi(in: musica.ctx, oggi: g(2027, 8, 14)).isEmpty, "due di fila")
        elimina(musica.ricorrenze[0], in: musica.ctx)
        musica.paga("Musica", -16.95, B.ogniMese(dal: g(2026, 11, 20), 4), "Abbonamenti")
        musica.aggiorna(marzo)
        uguale(musica.ricorrenze.map(\.ignorata), [false, true], "eliminata non torna, un altro contratto dello stesso esercente sì")
        let aMano = BancoProva()
        aMano.ctx.insert(Ricorrenza(nome: "Affitto", importo: -750, tipo: .spesa, giorno: 1))
        aMano.paga("Bianchi Giovanna", -750, B.ogniMese(dal: g(2026, 9, 1), 4), "Casa e bollette", "Affitto")
        aMano.aggiorna(g(2026, 12, 5))
        uguale(aMano.ricorrenze.map(\.nome), ["Affitto"], "scritta a mano con un altro nome")
        uguale(aMano.attesi(fino: febbraio, oggi: g(2026, 12, 5)), "Affitto 1/1", "e non si aspetta due volte")

        // — carta: i dati si fermano all'ultimo estratto —
        let carta = BancoProva(), c = carta.conto("Carta", .carta)
        carta.paga("Video", -8.99, B.ogniMese(dal: g(2026, 8, 20), 5), "Abbonamenti", conto: c)
        carta.paga("Negozio", -25, [g(2026, 12, 30)], "Acquisti vari", conto: c)
        carta.aggiorna(g(2027, 2, 22))
        uguale(carta.attesi(fino: marzo, oggi: g(2027, 2, 22)), "Video 22/2", "già passato ma non ancora visto")
        precondition(avvisi(in: carta.ctx, oggi: g(2027, 2, 22)).isEmpty, "senza estratto non manca nulla")
        carta.aggiorna(g(2027, 5, 1))
        precondition(!carta.ricorrenze[0].attiva, "carta abbandonata")

        let ferma = BancoProva(), c2 = ferma.conto("Carta", .carta)
        ferma.paga("Video", -8.99, B.ogniMese(dal: g(2026, 8, 28), 4), "Abbonamenti", conto: c2)
        ferma.paga("Negozio", -25, [g(2026, 12, 20)], "Acquisti vari", conto: c2)
        ferma.aggiorna(g(2027, 1, 3))
        uguale(ferma.attesi(fino: febbraio, oggi: g(2027, 1, 3)), "Video 28/1", "quello del 28 dicembre conterà a dicembre, quando arriva l'estratto")

        // — avvisi —
        let banca = BancoProva(), conto = banca.conto("Banca", sync: g(2027, 1, 20), saldo: 900)
        banca.paga("Affitto Casa", -750, B.ogniMese(dal: g(2026, 9, 5), 4), "Casa e bollette", "Affitto", conto: conto)
        banca.paga("Trattoria", -45, [g(2027, 1, 12), g(2027, 1, 12)], "Ristoranti e bar", conto: conto)
        banca.paga("Mobili", -80, [g(2027, 1, 10), g(2027, 1, 10)], "Casa e pulizia", conto: conto)
        banca.paga("Mobili", 80, [g(2027, 1, 14)], "Casa e pulizia", conto: conto)   // uno dei due è già tornato indietro
        banca.paga("Autobus", -6, [g(2027, 1, 12), g(2027, 1, 12), g(2026, 12, 3), g(2026, 12, 3)], "Trasporti", conto: conto)   // due biglietti: capita
        banca.paga("Telefonia", -9.99, B.ogniMese(dal: g(2026, 9, 15), 5).flatMap { [$0, $0] }, "Casa e bollette", conto: conto)   // due contratti
        banca.aggiorna(g(2027, 1, 8))
        precondition(!avvisi(in: banca.ctx, oggi: g(2027, 1, 8)).contains { $0.id.hasPrefix("mancante") }, "tre giorni di ritardo sono normali")
        banca.aggiorna(g(2027, 1, 20))
        uguale(avvisi(in: banca.ctx, oggi: g(2027, 1, 20)).map { $0.id.prefix { $0 != "-" } }.sorted(), ["doppio", "mancante"], "affitto che manca e doppio addebito")
        print("Ricorrenti.autoverifica OK")
    }
}
#endif
