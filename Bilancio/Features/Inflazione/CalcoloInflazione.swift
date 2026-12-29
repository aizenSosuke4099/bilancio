import Foundation
import SwiftData

/// L'inflazione in pochi numeri, uguali in tutta l'app (`InflazioneView` e consigli). Si ottiene da `CalcoloInflazione.riepilogo`.
struct RiepilogoInflazione {
    /// Ultimo mese pubblicato dall'ISTAT: tutti i confronti finiscono lì.
    var mese: Date?
    /// Variazione annua dell'indice generale ISTAT.
    var istat: Double?
    /// La stessa inflazione pesata su come spende l'utente: la somma dei `contributo` delle `voci`.
    /// nil con meno di `CalcoloInflazione.giorniMinimi` di spese.
    var personale: Double?
    /// Prezzi dei prodotti ricomprati nello stesso negozio (scontrini), sullo stesso periodo del carrello ISTAT.
    var carrello: Double? { scontrini?.tu }

    /// Da cosa dipende `personale`, dalla voce che pesa di più.
    var voci: [CalcoloInflazione.Voce] = []
    /// Spese senza un prezzo da confrontare (tasse, mutuo, non riconosciute), dalla più alta.
    var fuori: [CalcoloInflazione.Voce] = []
    /// Spesa media al mese delle `voci`.
    var spesaMensile = 0.0
    /// Giorni di spese che l'app conosce, al massimo un anno.
    var giorni = 0
    /// Prezzi in Italia nei 13 mesi che finiscono in `mese`: 1 = un anno prima.
    var livelliISTAT: [Double] = []
    /// Cosa c'è dietro `carrello`: nil con meno di `CalcoloInflazione.prodottiMinimi` ricomprati nello stesso negozio.
    var scontrini: CalcoloInflazione.Carrello?
    /// Pagamenti, bollette, prodotti e confezioni che costano più di prima, dal più pesante.
    var rincari: [CalcoloInflazione.Rincaro] = []
    /// Prodotti che si trovano a meno in un altro negozio dove l'utente va già, dal risparmio più alto.
    var convenienze: [CalcoloInflazione.Convenienza] = []
    /// Tutti i prodotti degli ultimi scontrini, in ordine alfabetico.
    var storie: [StoriaPrezzi] = []

    /// Euro in più al mese per comprare le stesse cose di un anno prima: tutte (`personale`) o una voce (il suo `contributo`).
    func euroAlMese(_ contributo: Double) -> Double { spesaMensile * contributo / (1 + (personale ?? 0)) }

    /// Quanto sono cambiati i prezzi da un anno prima di `mese`, mese per mese: gli ultimi valori sono `personale` e `istat`.
    var curva: [(mese: Date, tu: Double?, italia: Double)] {
        guard let mese else { return [] }
        return livelliISTAT.enumerated().map { k, italia in
            (mese.aggiungendo(mesi: k - 12), personale == nil ? nil : voci.reduce(0) { $0 + $1.quota * ($1.livelli[k] - 1) }, italia - 1)
        }
    }
}

/// Quanto è aumentato il costo della vita dell'utente. Qui la parte che viene dai movimenti; quella degli scontrini è in `PrezziScontrini`.
enum CalcoloInflazione {

    /// Con meno spese le quote non dicono nulla: un affitto e due caffè non sono un mese tipico.
    static let giorniMinimi = 28

    /// Voce ISTAT (classificazione ECOICOP 2) di ogni categoria o "categoria/sottocategoria"; "a+b" = media delle due.
    /// "" o assente = l'ISTAT non ne misura il prezzo: conta solo se è un pagamento fisso, perché allora il prezzo si sa.
    nonisolated static let codici: [String: String] = [
        "Spesa alimentare": ISTAT.carrello, "Spesa alimentare/Negozi alimentari": "011", "Spesa alimentare/Frutta e verdura": "0116+0117",
        "Spesa alimentare/Carne e pesce": "0112+0113", "Spesa alimentare/Latticini e uova": "0114", "Spesa alimentare/Pane e cereali": "0111",
        "Spesa alimentare/Dispensa": "011", "Spesa alimentare/Surgelati e pronti": "0119", "Spesa alimentare/Dolci e snack": "0118",
        "Spesa alimentare/Bevande": "012", "Spesa alimentare/Alcolici": "021",
        "Casa e bollette": "04", "Casa e bollette/Affitto": "041", "Casa e bollette/Mutuo": "", "Casa e bollette/Condominio": "044",
        "Casa e bollette/Luce e gas": "045", "Casa e bollette/Acqua": "044", "Casa e bollette/Rifiuti": "044",
        "Casa e bollette/Internet e telefono": "083", "Casa e bollette/Assicurazione casa": "121", "Casa e bollette/Manutenzione": "043",
        "Trasporti": "07", "Trasporti/Carburante": "0722", "Trasporti/Ricarica elettrica": "045", "Trasporti/Pedaggi": "0724",
        "Trasporti/Parcheggi": "0724", "Trasporti/Mezzi pubblici": "073", "Trasporti/Treni e pullman": "073", "Trasporti/Taxi e noleggio": "073",
        "Trasporti/Assicurazione auto": "121", "Trasporti/Bollo auto": "", "Trasporti/Manutenzione auto": "0723",
        "Ristoranti e bar": "111",
        "Abbonamenti": "0839", "Abbonamenti/Software e cloud": "083", "Abbonamenti/Giornali e riviste": "097",
        "Salute": "06", "Salute/Farmacia": "061", "Salute/Visite ed esami": "062", "Salute/Dentista": "062", "Salute/Psicologo": "062",
        "Salute/Assicurazione sanitaria": "121",
        "Cura personale": "131", "Cura personale/Parrucchiere e barbiere": "1313", "Cura personale/Estetica e benessere": "1313",
        "Cura personale/Profumeria e cosmetici": "1312", "Cura personale/Igiene personale": "1312",
        "Casa e pulizia": "05", "Casa e pulizia/Arredamento": "051", "Casa e pulizia/Elettrodomestici": "053", "Casa e pulizia/Prodotti per la casa": "0561",
        "Abbigliamento": "03", "Abbigliamento/Accessori e gioielli": "132",
        "Svago e cultura": "09", "Svago e cultura/Cinema e teatro": "096", "Svago e cultura/Concerti ed eventi": "096",
        "Svago e cultura/Musei e mostre": "096", "Svago e cultura/Libri": "097", "Svago e cultura/Sport e palestra": "0946", "Svago e cultura/Giochi e scommesse": "",
        "Viaggi": "098", "Viaggi/Voli": "0733", "Viaggi/Alloggi": "112", "Viaggi/Assicurazione viaggio": "121",
        "Tecnologia": "081", "Regali": "IGOODSXE", "Regali/Donazioni": "",
        "Acquisti vari": "IGOODSXE", "Acquisti vari/Tabaccheria": "023",
        "Istruzione": "10", "Istruzione/Libri e materiale": "097", "Commissioni bancarie": "122",
        "Animali domestici": "0932", "Animali domestici/Veterinario": "0945",
    ]

    /// Qui si paga quanto si consuma: due importi uguali non vogliono dire prezzi uguali, quindi vale sempre l'ISTAT.
    nonisolated static let aConsumo: Set<String> = ["Luce e gas", "Acqua", "Carburante", "Ricarica elettrica", "Pedaggi"]

    /// Un prezzo che cambia con le stagioni: le fragole di aprile contro quelle di giugno non dicono niente di un anno.
    private static let stagionali: Set<String> = ["Spesa alimentare/Frutta e verdura"]

    /// Dove va una spesa: la sottocategoria se l'ISTAT ne misura il prezzo, altrimenti la categoria intera.
    nonisolated static func voce(_ chiave: String, _ nome: String, _ sottocategoria: String) -> String {
        codici["\(chiave)/\(sottocategoria)"] == nil ? nome : "\(chiave)/\(sottocategoria)"
    }

    /// Una parte della spesa e quanto è cambiato il suo prezzo in un anno.
    struct Voce: Identifiable {
        /// "Casa e bollette/Luce e gas", o la categoria intera se la sottocategoria non ha una voce ISTAT sua.
        let id: String
        let nome: String
        let categoria: PersistentIdentifier?
        let sottocategoria: String?
        let codice: String
        /// Speso negli ultimi 12 mesi.
        let spesa: Double
        /// Prezzi nei 13 mesi che finiscono nell'ultimo pubblicato: 1 = un anno prima.
        var livelli: [Double] = []
        /// Pagamenti fissi di cui si usa il prezzo vero, dal più caro.
        var pagamenti: [PersistentIdentifier] = []
        /// Prodotti di cui si usa il prezzo vero (il carburante, la spesa con lo scontrino), da quello per cui si spende di più.
        var prodotti: [StoriaPrezzi] = []
        /// Parte della spesa delle `voci`: tutte insieme fanno 1.
        var quota = 0.0
        var variazione: Double { (livelli.last ?? 1) - 1 }
        /// Quanta parte dell'inflazione personale viene da qui.
        var contributo: Double { quota * variazione }
    }

    // MARK: Riepilogo

    /// Tutto ciò che l'app sa dell'inflazione dell'utente. Con migliaia di movimenti la lettura richiede qualche decimo di secondo: il
    /// database si legge fuori dal thread principale.
    static func riepilogo(in context: ModelContext) async -> RiepilogoInflazione {
        let contenitore = context.container, oggi = Date(), dal = inizioLettura(oggi)
        let lettura = await Task.detached(priority: .userInitiated) { Lettura(ModelContext(contenitore), dal: dal, oggi: oggi) }.value
        return riepilogo(lettura, in: context, oggi: oggi, serie: ISTAT.serie)
    }

    /// 14 mesi: ne servono 12 che finiscono nell'ultimo pubblicato dall'ISTAT, che può essere di due mesi fa.
    static func inizioLettura(_ oggi: Date) -> Date { oggi.inizioMese.aggiungendo(mesi: -14) }

    private static func riepilogo(_ lettura: Lettura, in context: ModelContext, oggi: Date, serie: ISTAT.Serie) -> RiepilogoInflazione {
        var r = RiepilogoInflazione()
        let storie = storie(lettura, in: context)
        r.storie = storie.filter { $0.voce != Carburante.voce }   // non è un prodotto del carrello
        r.scontrini = carrello(r.storie, serie: serie, oggi: oggi)
        r.rincari = rincari(storie, in: context, oggi: oggi)
        r.convenienze = convenienze(storie, oggi: oggi)

        // le quote di spesa sono quelle degli ultimi 12 mesi fino a oggi, i prezzi quelli dell'ultimo mese pubblicato
        r.giorni = lettura.prima.map { min(365, Int(oggi.timeIntervalSince($0) / 86_400) + 1) } ?? 0
        guard let ufficiale = ISTAT.ultimaVariazioneAnnua(serie) else { return r }
        let mesi = (0...12).map { ufficiale.mese.aggiungendo(mesi: $0 - 12) }
        r.mese = ufficiale.mese
        r.istat = ufficiale.valore
        r.livelliISTAT = livelli(ISTAT.generale, mesi: mesi, serie: serie) ?? []
        guard r.giorni >= giorniMinimi else { return r }
        (r.voci, r.fuori) = voci(lettura, storie, mesi: mesi, serie: serie)
        guard !r.voci.isEmpty else { return r }
        r.personale = r.voci.reduce(0) { $0 + $1.contributo }
        r.spesaMensile = r.voci.reduce(0) { $0 + $1.spesa } / (Double(r.giorni) / 365 * 12)
        return r
    }

    /// Divide le spese per voce ISTAT e dà a ognuna il suo andamento: i pagamenti fissi e i prodotti ricomprati nello stesso negozio con il
    /// prezzo che paga l'utente (un affitto fermo non è aumentato, anche se gli affitti in Italia sì), tutto il resto con quello misurato dall'ISTAT.
    private static func voci(_ lettura: Lettura, _ storie: [StoriaPrezzi], mesi: [Date], serie: ISTAT.Serie) -> (voci: [Voce], fuori: [Voce]) {
        let gruppi = Dictionary(grouping: lettura.fette) { voce($0.chiave, $0.nome, $0.sottocategoria) }
        let comprati = Dictionary(grouping: storie.filter { !stagionali.contains($0.voce) }, by: \.voce)
        var dentro: [Voce] = [], fuori: [Voce] = []
        for (id, fette) in gruppi {
            let prima = fette[0], propria = codici["\(prima.chiave)/\(prima.sottocategoria)"]
            let codice = propria ?? codici[prima.chiave] ?? ""
            func voce(_ spesa: Double) -> Voce {
                let nome = propria != nil ? Tassonomia.mostra(prima.sottocategoria) : (prima.nome.isEmpty ? String(localized: "Senza categoria") : prima.nome)
                return Voce(id: id, nome: nome, categoria: prima.categoria, sottocategoria: propria == nil ? nil : prima.sottocategoria, codice: codice, spesa: spesa)
            }
            let istat = livelli(codice, mesi: mesi, serie: serie)
            var parti: [(spesa: Double, livelli: [Double])] = [], pagamenti: [PersistentIdentifier] = [], altro = 0.0
            for f in fette.sorted(by: { $0.spesa > $1.spesa }) {
                guard let r = f.fissa, let l = livelli(lettura.pagamenti[r] ?? [], mesi: mesi, aumento: (istat?.last ?? 1) - 1) else { altro += f.spesa; continue }
                parti.append((f.spesa, l))
                pagamenti.append(r)
            }
            var prodotti: [(storia: StoriaPrezzi, spesa: Double)] = []
            if let istat {
                for s in comprati[id] ?? [] {
                    var suoi = 0.0
                    for n in s.negozi {
                        let spesa = min(altro, n.acquisti.reduce(0) { $0 + ($1.data >= lettura.inizio ? $1.confezione * $1.quantita : 0) })
                        guard spesa > 0.005, let l = livelli(n.acquisti, mesi: mesi, istat: istat) else { continue }
                        parti.append((spesa, l))
                        altro -= spesa
                        suoi += spesa
                    }
                    if suoi > 0 { prodotti.append((s, suoi)) }
                }
                parti.append((altro, istat))
            } else if altro > 0.005 { fuori.append(voce(altro)) }
            let spesa = parti.reduce(0) { $0 + $1.spesa }
            guard spesa > 0.005 else { continue }   // solo rimborsi, o niente di confrontabile
            var v = voce(spesa)
            v.livelli = mesi.indices.map { k in parti.reduce(0) { $0 + $1.spesa * $1.livelli[k] } / spesa }
            v.pagamenti = pagamenti
            v.prodotti = prodotti.sorted { $0.spesa > $1.spesa }.map(\.storia)
            dentro.append(v)
        }
        let totale = dentro.reduce(0) { $0 + $1.spesa }
        for i in dentro.indices { dentro[i].quota = dentro[i].spesa / totale }
        return (dentro.sorted { ($0.contributo, $0.spesa) > ($1.contributo, $1.spesa) }, fuori.sorted { $0.spesa > $1.spesa })
    }

    /// Andamento di una voce ISTAT nei `mesi`, 1 = nel primo. nil se manca anche un solo mese.
    private static func livelli(_ codice: String, mesi: [Date], serie: ISTAT.Serie) -> [Double]? {
        let valori = mesi.compactMap { ISTAT.indice(codice, $0, in: serie) }
        guard valori.count == mesi.count, let primo = valori.first else { return nil }
        return valori.map { $0 / primo }
    }

    /// Andamento di un pagamento fisso: il prezzo in vigore in ogni mese. Chi usa l'app da due mesi non ha un anno di storia
    /// dell'affitto: per i mesi prima del primo pagamento conosciuto vale la loro parte dell'`aumento` annuo ISTAT della voce.
    /// nil se non è ancora stato pagato entro l'ultimo mese, o se l'importo cambia di continuo (una bolletta segnata a mano).
    private static func livelli(_ pagati: [Lettura.Pagamento], mesi: [Date], aumento: Double) -> [Double]? {
        let cambi = zip(pagati, pagati.dropFirst()).filter { abs($1.importo / $0.importo - 1) > 0.05 }.count
        let prezzi = mesi.map(\.inizioMeseSuccessivo).map { fine in pagati.last { $0.data < fine }?.importo }
        guard cambi <= max(1, pagati.count / 4), let primo = prezzi.firstIndex(where: { $0 != nil }), let base = prezzi[primo] else { return nil }
        func prima(_ k: Int) -> Double { 1 + aumento * Double(k) / Double(mesi.count - 1) }
        return mesi.indices.map { k in prezzi[k].map { $0 / base * prima(primo) } ?? prima(k) }
    }

    /// Andamento di un prodotto in un negozio: da un mese all'altro in cui lo si è comprato vale il prezzo pagato; prima, in mezzo e dopo quello
    /// dell'`istat`. nil se non lo si è comprato in almeno due mesi: un prezzo solo non dice se è salito.
    private static func livelli(_ acquisti: [StoriaPrezzi.Acquisto], mesi: [Date], istat: [Double]) -> [Double]? {
        let pagati = Dictionary(grouping: acquisti) { $0.data.inizioMese }.mapValues { mediana($0.map(\.prezzo)) }
        guard mesi.filter({ pagati[$0] != nil }).count > 1 else { return nil }
        var l = istat, ultimo: (mese: Int, prezzo: Double)?
        for k in mesi.indices {
            if k > 0 { l[k] = l[k - 1] * istat[k] / istat[k - 1] }
            guard let p = pagati[mesi[k]] else { continue }
            if let u = ultimo { l[k] = l[u.mese] * p / u.prezzo }
            ultimo = (k, p)
        }
        return l
    }
}

// MARK: - Lettura

extension CalcoloInflazione {
    /// Ciò che serve ai calcoli, letto una volta sola e senza riferimenti agli oggetti del database: si può leggere fuori dal thread principale.
    nonisolated struct Lettura: Sendable {
        /// Una riga di scontrino con un prodotto.
        struct Riga: Sendable {
            let id: PersistentIdentifier
            /// Da dove viene il prezzo: uno scontrino, o il pagamento di un rifornimento.
            let prova: PersistentIdentifier
            let prodotto: PersistentIdentifier
            let data: Date
            let negozio: String
            let valuta: String
            let testo: String
            let quantita: Double
            let prezzoUnitario: Double
            let totale: Double
            /// Dove conta la spesa (`CalcoloInflazione.voce`).
            let voce: String
        }
        struct Articolo: Sendable {
            let nome: String
            let unita: String
            let formato: Double?
            let categoria: PersistentIdentifier?
        }
        /// Spese degli ultimi 12 mesi con la stessa categoria, sottocategoria e pagamento fisso (nil = nessuno).
        struct Fetta: Sendable {
            let categoria: PersistentIdentifier?
            /// Nome italiano iniziale della categoria, "" se l'ha creata l'utente.
            let chiave: String
            let nome: String
            let sottocategoria: String
            let fissa: PersistentIdentifier?
            var spesa: Double
        }
        struct Pagamento: Sendable {
            let data: Date
            /// Positivo.
            let importo: Double
        }

        /// Dalla più vecchia.
        var righe: [Riga] = []
        var prodotti: [PersistentIdentifier: Articolo] = [:]
        var fette: [Fetta] = []
        /// Ricorrenza a importo fisso → i suoi pagamenti, dal più vecchio.
        var pagamenti: [PersistentIdentifier: [Pagamento]] = [:]
        /// La spesa più vecchia degli ultimi 12 mesi.
        var prima: Date?
        /// Dodici mesi fa: da qui contano le `fette`.
        let inizio: Date

        /// `soli`: solo gli scontrini di quei prodotti, di qualunque data. Altrimenti gli scontrini da `dal` e le spese di un anno.
        init(_ context: ModelContext, dal: Date, oggi: Date, soli: [PersistentIdentifier]? = nil) {
            inizio = calendario.date(byAdding: .month, value: -12, to: oggi)!
            func aggiungi(_ p: Prodotto, _ id: PersistentIdentifier, prova: PersistentIdentifier, _ data: Date, _ negozio: String, _ valuta: String, _ testo: String, quantita: Double, prezzo: Double, totale: Double,
                          _ categoria: Categoria?, _ sottocategoria: String) {
                let prodotto = p.persistentModelID
                if let soli, !soli.contains(prodotto) { return }
                if prodotti[prodotto] == nil { prodotti[prodotto] = Articolo(nome: p.nome, unita: p.unita, formato: p.formato.flatMap { $0 > 0 ? $0 : nil }, categoria: p.categoria?.persistentModelID) }
                righe.append(Riga(id: id, prova: prova, prodotto: prodotto, data: data, negozio: negozio, valuta: valuta, testo: testo, quantita: quantita, prezzoUnitario: prezzo, totale: totale,
                                  voce: CalcoloInflazione.voce(categoria?.chiave ?? "", categoria?.nome ?? "", sottocategoria)))
            }
            var scontrini: [Scontrino] = []
            if let soli {
                let prodotti = (try? context.fetch(FetchDescriptor<Prodotto>(predicate: #Predicate { soli.contains($0.persistentModelID) }))) ?? []
                scontrini = Array(Set(prodotti.flatMap { $0.righe.compactMap(\.scontrino) }))
            } else {
                var d = FetchDescriptor<Scontrino>(predicate: #Predicate { $0.data >= dal })
                d.relationshipKeyPathsForPrefetching = [\.righe, \.movimento]   // tutto insieme: uno alla volta sarebbero migliaia di letture
                scontrini = (try? context.fetch(d)) ?? []
            }
            // quelli da controllare possono avere un prezzo o una data sbagliati, o essere copie
            for s in scontrini where s.statoRaw == "" {
                let id = s.persistentModelID, data = s.data, negozio = s.negozio, valuta = s.valuta   // della carta con cui si è pagato non importa
                let categoria = s.movimento?.categoria, sottocategoria = s.movimento?.sottocategoria ?? ""
                for r in s.righe {
                    guard let p = r.prodotto else { continue }
                    let sua = !r.sottocategoria.isEmpty ? r.sottocategoria : (r.categoria == nil || r.categoria === categoria ? sottocategoria : "")
                    aggiungi(p, r.persistentModelID, prova: id, data, negozio, valuta, r.testo, quantita: r.quantita, prezzo: r.prezzoUnitario, totale: r.totale, r.categoria ?? categoria, sua)
                }
            }
            // i rifornimenti segnati a mano, se non c'è già lo scontrino
            let rifornimenti = (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.prezzoUnitario != nil && $0.data >= dal }))) ?? []
            for m in rifornimenti where m.tipoRaw == TipoMovimento.spesa.rawValue {
                guard let p = m.carburante, let prezzo = m.prezzoUnitario, prezzo > 0, m.scontrino?.righe.contains(where: { $0.prodotto === p }) != true else { continue }
                let totale = abs(m.importoOriginale ?? m.importo)
                aggiungi(p, m.persistentModelID, prova: m.persistentModelID, m.data, m.titolo, m.valutaOriginale ?? "EUR", "1 \(p.unita)", quantita: totale / prezzo, prezzo: prezzo, totale: totale, m.categoria, m.sottocategoria)
            }
            righe.sort { $0.data < $1.data }
            guard soli == nil else { return }

            let inizio = inizio, fine = calendario.startOfDay(for: oggi).addingTimeInterval(86_400), spesa = TipoMovimento.spesa.rawValue
            let movimenti = (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.data >= inizio && $0.data < fine && $0.tipoRaw == spesa }))) ?? []
            prima = movimenti.map(\.data).min()
            struct Chiave: Hashable { let categoria: PersistentIdentifier?, sottocategoria: String, fissa: PersistentIdentifier? }
            var somme: [Chiave: Fetta] = [:]
            for q in Contabilita.quote(movimenti) {
                let fissa = q.movimento.ricorrenza.flatMap { $0.importoVariabile || aConsumo.contains(q.sottocategoria) ? nil : $0 }
                let k = Chiave(categoria: q.categoria?.persistentModelID, sottocategoria: q.sottocategoria, fissa: fissa?.persistentModelID)
                somme[k, default: Fetta(categoria: k.categoria, chiave: q.categoria?.chiave ?? "", nome: q.categoria?.nome ?? "", sottocategoria: k.sottocategoria, fissa: k.fissa, spesa: 0)].spesa += q.importo
                if let fissa, let id = k.fissa, pagamenti[id] == nil {
                    pagamenti[id] = fissa.movimenti.filter { $0.importo < 0 }.map { Pagamento(data: $0.data, importo: -$0.importo) }.sorted { $0.data < $1.data }
                }
            }
            fette = Array(somme.values)
        }
    }
}

#if DEBUG
extension CalcoloInflazione {
    /// Come nella pagina, ma con un giorno e dei prezzi ISTAT inventati.
    private static func riepilogo(in context: ModelContext, oggi: Date, serie: ISTAT.Serie) -> RiepilogoInflazione {
        riepilogo(Lettura(context, dal: inizioLettura(oggi), oggi: oggi), in: context, oggi: oggi, serie: serie)
    }

    /// Dati costruiti a mano, di cui si conosce la risposta.
    static func autoverifica() {
        func g(_ a: Int, _ m: Int, _ d: Int = 10) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d, hour: 12))! }
        func vicino(_ a: Double?, _ b: Double, _ tolleranza: Double = 1e-6) -> Bool { a.map { abs($0 - b) < tolleranza } ?? false }
        func database() -> ModelContext {
            let c = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
            DatiIniziali.inserisciSeVuoto(c)
            return c
        }

        // ogni voce della tabella esiste davvero tra le categorie: se una cambia nome, qui si vede
        let note = Set(DatiIniziali.categorieSpesa.map(\.0))
        for voce in codici.keys {
            let parti = voce.split(separator: "/", maxSplits: 1).map(String.init)
            precondition(note.contains(parti[0]) && (parti.count == 1 || Tassonomia.sottocategorie[parti[0]]!.contains(parti[1])), "voce sconosciuta: \(voce)")
        }

        // MARK: formato
        func formato(_ testo: String) -> String? { formatoDaTesto(testo).map { "\(($0.quantita * 10_000).rounded() / 10_000) \($0.unita)" } }
        precondition(["ACQUA NATURALE 6X1,5L", "PANE COMUNE 500G", "SPAGHETTI N.5 500G", "Dentifricio 75 ml", "BIRRA 3 x 33CL", "PETTO DI POLLO KG 0,452", "ACQUA LT.1,5"].map(formato)
                     == ["9.0 l", "0.5 kg", "0.5 kg", "0.075 l", "0.99 l", "0.452 kg", "1.5 l"], "formato")
        precondition(["UOVA FRESCHE X6", "7 UP", "KG", "GRANA PADANO", "0 KG"].allSatisfy { formatoDaTesto($0) == nil })

        // MARK: la tua inflazione

        // indici inventati: fermi fino a novembre 2025, poi salgono in linea retta fino all'aumento dato a novembre 2026
        func serie(_ aumenti: [String: Double]) -> ISTAT.Serie {
            aumenti.mapValues { aumento in
                Dictionary(uniqueKeysWithValues: (0...22).map { k in (ISTAT.chiaveMese(g(2025, 1).aggiungendo(mesi: k)), 100 * (1 + aumento * Double(max(0, k - 10)) / 12)) })
            }
        }
        let istat = serie([ISTAT.generale: 0.05, "0722": 0.20, "041": 0.12, "111": 0.04, "083": 0.02])
        let oggi = g(2026, 12, 20)
        @discardableResult func paga(_ c: ModelContext, _ nome: String, _ importo: Double, _ data: Date, _ categoria: String, _ sotto: String, _ r: Ricorrenza? = nil) -> Movimento {
            let m = Movimento(data: data, importo: -importo, tipo: .spesa, titolo: nome, origine: .banca, stato: .confermato, categoria: Classificatore.categoria(nome: categoria, in: c))
            m.sottocategoria = sotto
            c.insert(m)
            m.ricorrenza = r
            return m
        }
        func fissa(_ c: ModelContext, _ nome: String, _ importo: Double) -> Ricorrenza {
            let r = Ricorrenza(nome: nome, importo: -importo, tipo: .spesa, giorno: 5)
            c.insert(r)
            return r
        }
        var c = database()
        // 12 mesi: affitto fermo a 600 €, carburante 200 €, telefono da 20 a 25 € a settembre, tasse 100 €
        let affitto = fissa(c, "Affitto", 600), telefono = fissa(c, "Telefono", 25)
        for k in 0..<14 {
            let d = g(2025, 11, 5).aggiungendo(mesi: k)
            paga(c, "Affitto", 600, d, "Casa e bollette", "Affitto", affitto)
            paga(c, "Telefono", d < g(2026, 9, 1) ? 20 : 25, d, "Casa e bollette", "Internet e telefono", telefono)
            paga(c, "Benzina", 200, d, "Trasporti", "Carburante")
            paga(c, "F24", 100, d, "Tasse e imposte", "Imposte")
        }
        var r = riepilogo(in: c, oggi: oggi, serie: istat)
        let telefonoAnno = 8.0 * 20 + 4 * 25, totale = 7200 + 2400 + telefonoAnno   // da gennaio a dicembre
        precondition(vicino(r.istat, 0.05) && r.mese == g(2026, 11).inizioMese && r.giorni > 340)
        precondition(vicino(r.personale, (2400 * 0.20 + telefonoAnno * 0.25) / totale), "personale \(r.personale ?? .nan)")
        precondition(r.voci.map(\.nome) == ["Carburante", "Internet e telefono", "Affitto"] && r.voci[2].variazione == 0 && r.voci[1].pagamenti == [telefono.persistentModelID])
        precondition(vicino(r.voci.reduce(0) { $0 + $1.contributo }, r.personale!) && vicino(r.voci.reduce(0) { $0 + $1.quota }, 1))
        precondition(r.fuori.map(\.nome) == ["Tasse e imposte"] && vicino(r.fuori[0].spesa, 1200))
        precondition(r.curva.count == 13 && r.curva[0].tu == 0 && vicino(r.curva[12].tu, r.personale!) && vicino(r.curva[12].italia, 0.05))
        // ciò che oggi costa S un anno fa costava S / (1 + inflazione)
        precondition(vicino(r.euroAlMese(r.personale!), r.spesaMensile - r.spesaMensile / (1 + r.personale!)))

        // una bolletta sempre uguale (rata media) resta un consumo: il prezzo dell'energia lo dice l'ISTAT
        let luce = fissa(c, "Luce", 50)
        for k in 0..<12 { paga(c, "Luce", 50, g(2026, 1, 8).aggiungendo(mesi: k), "Casa e bollette", "Luce e gas", luce) }
        r = riepilogo(in: c, oggi: oggi, serie: istat.merging(serie(["045": 0.30])) { a, _ in a })
        precondition(vicino(r.voci.first { $0.nome == "Luce e gas" }?.variazione, 0.30) && r.voci.first { $0.nome == "Luce e gas" }!.pagamenti.isEmpty)

        // affitto conosciuto solo da agosto: per i mesi prima vale l'andamento ISTAT degli affitti (9 mesi su 12 del +12%)
        c = database()
        let nuovo = fissa(c, "Affitto", 600)
        for k in 0..<5 { paga(c, "Affitto", 600, g(2026, 8, 5).aggiungendo(mesi: k), "Casa e bollette", "Affitto", nuovo) }
        r = riepilogo(in: c, oggi: oggi, serie: istat)
        precondition(vicino(r.personale, 0.09), "\(r.personale ?? .nan)")
        // la prima rata è dopo l'ultimo mese ISTAT: vale solo l'ISTAT. Con poche settimane di spese, o senza ISTAT, nessun numero
        c = database()
        paga(c, "Affitto", 600, g(2026, 12, 5), "Casa e bollette", "Affitto", fissa(c, "Affitto", 600))
        precondition(riepilogo(in: c, oggi: oggi, serie: istat).personale == nil && riepilogo(in: c, oggi: oggi, serie: istat).istat != nil)
        precondition(vicino(riepilogo(in: c, oggi: g(2027, 1, 5), serie: istat).personale, 0.12) && riepilogo(in: c, oggi: g(2027, 1, 5), serie: [:]).personale == nil)

        // il carburante col prezzo al litro scritto: fermo al solito distributore, anche se in Italia è salito. Di quello visto una volta sola in
        // autostrada non si sa se è salito: vale l'ISTAT
        c = database()
        let pieni = (0..<14).map { paga(c, "Q8", 90, g(2025, 11, 5).aggiungendo(mesi: $0), "Trasporti", "Carburante") }
        for m in pieni { Carburante.segna("Benzina", prezzo: 1.8, su: m, in: c) }   // 50 litri esatti: il prezzo si sa lo stesso
        Carburante.segna("Benzina", prezzo: 2.3, su: paga(c, "Autogrill Nord", 60, g(2026, 11, 20), "Trasporti", "Carburante"), in: c)
        r = riepilogo(in: c, oggi: oggi, serie: istat)
        precondition(r.voci.count == 1 && vicino(r.personale, 60 * 0.20 / (12 * 90 + 60)) && r.voci[0].prodotti.map(\.nome) == ["Benzina"] && r.storie.isEmpty && Carburante.ultimo(in: c) == "Benzina", "\(r.voci)")
        // dal 5 settembre costa il 10% in più: lo dice anche tra i rincari, al litro
        for m in pieni where m.data > g(2026, 9, 1) { Carburante.segna("Benzina", prezzo: 1.98, su: m, in: c) }
        r = riepilogo(in: c, oggi: oggi, serie: istat)
        precondition(vicino(r.personale, (12 * 90 * 0.10 + 60 * 0.20) / (12 * 90 + 60)), "\(r.personale ?? .nan)")
        precondition(r.rincari.count == 1 && r.rincari[0].unita == "l" && vicino(r.rincari[0].dopo, 1.98) && vicino(r.rincari[0].variazione, 0.1), "\(r.rincari)")
        // cambiato in diesel e poi tolto: del prodotto sbagliato non resta traccia
        Carburante.segna("Diesel", prezzo: 1.7, su: pieni[0], in: c)
        Carburante.segna("Diesel", prezzo: nil, su: pieni[0], in: c)
        precondition(((try? c.fetch(FetchDescriptor<Prodotto>())) ?? []).map(\.nome) == ["Benzina"] && pieni[0].prezzoUnitario == nil && pieni[0].carburante == nil)
        precondition(["1,789", "1.789", "1789", "€ 1,79", "179"].map { Carburante.prezzo($0).map { ($0 * 1000).rounded() } } == [1789, 1789, 1789, 1790, 1790] && Carburante.prezzo("0,649") == 0.649 && Carburante.prezzo("") == nil)
        precondition(["GASOLIO SELF", "SENZA PIOMBO 95", "BLUE DIESEL PLUS", "CAFFE"].map(Carburante.nome) == ["Diesel", "Benzina", nil, nil])

        // la spesa con lo scontrino: il latte, sempre nello stesso negozio, è salito del 5% mentre l'ISTAT dice 20%; per il resto dello scaffale vale l'ISTAT
        c = database()
        let latte = Prodotto(nome: "Latte", unita: "l", formato: 1)
        c.insert(latte)
        for k in 0..<14 {
            let m = paga(c, "Esselunga", 10, g(2025, 11, 5).aggiungendo(mesi: k), "Spesa alimentare", "Latticini e uova"), prezzo = k < 10 ? 2.0 : 2.1
            let s = Scontrino(negozio: "Esselunga", data: m.data, totale: 10)
            c.insert(s); s.movimento = m
            for (i, v) in [prezzo, 10 - prezzo].enumerated() {
                let riga = RigaScontrino(testo: i == 0 ? "LATTE" : "FORMAGGIO", quantita: 1, prezzoUnitario: v, totale: v, ordine: i)
                c.insert(riga); riga.scontrino = s; riga.prodotto = i == 0 ? latte : nil
            }
        }
        r = riepilogo(in: c, oggi: oggi, serie: istat.merging(serie(["0114": 0.20])) { a, _ in a })
        let speso = 8 * 2.0 + 4 * 2.1
        precondition(vicino(r.personale, (speso * 0.05 + (120 - speso) * 0.20) / 120) && r.voci[0].prodotti.map(\.nome) == ["Latte"] && r.storie.count == 1, "\(r.personale ?? .nan)")

        autoverificaScontrini(g: g, vicino: vicino, database: database)
        print("CalcoloInflazione.autoverifica OK")
    }

    private static func autoverificaScontrini(g: (Int, Int, Int) -> Date, vicino: (Double?, Double, Double) -> Bool, database: () -> ModelContext) {
        // FOODHPC inventato: +1% al mese composto da gennaio 2026
        let istat: ISTAT.Serie = [ISTAT.generale: ["2025-11": 100, "2026-11": 105],
                                  ISTAT.carrello: Dictionary(uniqueKeysWithValues: (1...11).map { (String(format: "2026-%02d", $0), 100 * pow(1.01, Double($0 - 1))) })]
        let oggi = g(2026, 12, 20)
        var c = database(), prodotti: [String: Prodotto] = [:]
        func ricomincia() { c = database(); prodotti = [:] }
        func compra(_ nome: String, _ prezzo: Double, _ data: Date, da negozio: String = "Esselunga", unita: String = "pz", formato: Double? = 1, quantita: Double = 1, testo: String? = nil, valuta: String = "EUR") {
            let s = Scontrino(negozio: negozio, data: data, totale: prezzo * quantita)
            s.valuta = valuta
            c.insert(s)
            let r = RigaScontrino(testo: testo ?? nome.uppercased(), quantita: quantita, prezzoUnitario: prezzo, totale: prezzo * quantita, ordine: 0)
            c.insert(r)
            r.scontrino = s
            let p = prodotti[nome] ?? { let p = Prodotto(nome: nome, unita: unita, formato: formato); c.insert(p); prodotti[nome] = p; return p }()
            r.prodotto = p
        }
        func calcola(_ serie: ISTAT.Serie = istat) -> RiepilogoInflazione { riepilogo(in: c, oggi: oggi, serie: serie) }
        func carrello() -> Carrello? { calcola().scontrini }
        func confronti(_ c: Carrello?) -> Int? { c?.variazioni.values.reduce(0) { $0 + $1.count } }
        let cinque = ["Latte", "Pane", "Riso", "Caffè", "Miele"]

        // prezzi che salgono e tornano uguali, ognuno per conto suo → 0%
        for (i, n) in cinque.enumerated() { for m in 1...11 { compra(n, m > 1 + i && m < 11 ? 2.6 : 2, g(2026, m, 10)) } }
        precondition(vicino(carrello()?.tu, 0, 1e-9), "andata e ritorno: \(carrello()?.tu ?? .nan)")
        precondition(calcola().rincari.isEmpty)

        // stessi prezzi, ma da aprile si va nel negozio più caro → 0%, nessun rincaro, e si dice dove costa meno
        ricomincia()
        for n in cinque { for m in 1...12 { compra(n, m < 4 ? 1.7 : 2.1, g(2026, m, 10), da: m < 4 ? "LIDL ITALIA" : "Esselunga"); if m > 7 { compra(n, 1.7, g(2026, m, 12), da: "Lidl") } } }
        precondition(vicino(carrello()?.tu, 0, 1e-9) && confronti(carrello()) == 10, "cambio di negozio: \(carrello()?.tu ?? .nan)")
        precondition(calcola().rincari.isEmpty)
        let meno = calcola().convenienze
        precondition(meno.count == 5 && meno[0].negozio == "Lidl" && meno[0].altro == "Esselunga" && vicino(meno[0].prezzo, 1.7, 1e-9) && meno[0].euroAnno > 3, "\(meno)")

        // tutto +5% a settembre, negozio scritto in due modi → +5%; l'ISTAT sugli stessi mesi (gennaio-novembre) → 1,01^10
        ricomincia()
        for n in cinque { for m in 1...12 { compra(n, m < 9 ? 2 : 2.1, g(2026, m, 10), da: m % 2 == 0 ? "ESSELUNGA SPA" : "Esselunga") } }
        var x = carrello()
        precondition(vicino(x?.tu, 0.05, 1e-9) && vicino(x?.istat, pow(1.01, 10) - 1, 1e-9) && x?.margine ?? 1 < 1e-9 && confronti(x) == 5, "uniforme: \(String(describing: x))")
        precondition(x?.al == g(2026, 11, 1).inizioMese, "i prezzi di dicembre aspettano l'ISTAT")
        // il 5% esatto non è ancora un rincaro; con pochi prodotti, o mesi che l'ISTAT non ha, il confronto manca
        precondition(calcola().rincari.isEmpty && Self.carrello(calcola().storie.dropLast().map { $0 }, serie: istat, oggi: oggi) == nil)
        x = calcola([ISTAT.generale: ["2025-11": 100]]).scontrini
        precondition(vicino(x?.tu, 0.05, 1e-9) && x?.istat == nil)
        // prezzi fermi e ultimo acquisto in offerta → 0%, non −20%
        ricomincia()
        for n in cinque { for m in 1...11 { compra(n, m < 11 ? 2 : 1.6, g(2026, m, 10)) } }
        precondition(vicino(carrello()?.tu, 0, 1e-9) && calcola().storie[0].acquisti.last?.escluso == .offerta, "offerta: \(carrello()?.tu ?? .nan)")
        // pesi: +10% su 210 € di spesa e −10% su 855 € → media geometrica pesata
        ricomincia()
        for (n, dopo, q) in [("Olio", 11.0, 5.0), ("Vino", 9, 15), ("Riso", 11, 5), ("Miele", 9, 15), ("Tè", 9, 15)] { compra(n, 10, g(2026, 3, 1), quantita: q); compra(n, dopo, g(2026, 9, 1), quantita: q) }
        let spese = [105.0, 285, 105, 285, 285]
        precondition(vicino(carrello()?.tu, exp((210 * log(1.1) + 855 * log(0.9)) / spese.reduce(0, +)) - 1, 1e-9))

        // fuori dai calcoli: valuta estera, banco senza peso, peso non letto, cifra letta male
        ricomincia()
        for m in 1...11 { compra("Latte", 1.29, g(2026, m, 10)) }
        compra("Latte", 1.8, g(2026, 11, 20), valuta: "CHF")
        compra("Latte", 12.9, g(2026, 11, 22))
        for (m, p) in [4.12, 2.9, 3.6, 5.1, 4.4, 5.6].enumerated() { compra("Prosciutto crudo", p, g(2026, m + 5, 3), formato: nil) }
        for m in 1...6 { compra("Banane", 1.99, g(2026, m, 5), unita: "kg", quantita: 0.65 + Double(m) / 10) }
        compra("Banane", 1.99, g(2026, 7, 4), unita: "kg", quantita: 0.735, testo: "BANANE 0,735KG")   // il peso è già la quantità
        compra("Banane", 1.83, g(2026, 7, 5), unita: "kg")
        for m in 1...6 { compra("Spugne", m < 4 ? 1.5 : 1.9, g(2026, m, 5), formato: nil) }   // senza formato ma col prezzo fisso: vale
        let s = Dictionary(uniqueKeysWithValues: calcola().storie.map { ($0.nome, $0) })
        precondition(s["Latte"]!.validi.count == 11 && s["Latte"]!.acquisti.suffix(2).map(\.escluso) == [.valuta, .anomalo])
        precondition(s["Prosciutto crudo"]!.validi.isEmpty && s["Banane"]!.validi.count == 7 && s["Banane"]!.validi.allSatisfy { $0.prezzo == 1.99 } && s["Banane"]!.acquisti.last!.escluso == .peso && s["Banane"]!.sfuso)
        precondition(s["Spugne"]!.validi.count == 6 && vicino(s["Spugne"]!.variazioni(da: .distantPast, a: .distantFuture)[0].valore, 1.9 / 1.5 - 1, 1e-9))

        // rincari: due prezzi di fila sopra il 5% sì; un'offerta che finisce, un solo prezzo alto o un altro negozio no
        ricomincia()
        for (m, p) in [2.0, 2, 1.6, 2, 2.3, 2.4].enumerated() { compra("Caffè", p, g(2026, m + 6, 5)) }
        for (m, p) in [2.0, 2, 1.6, 2, 2, 2.4].enumerated() { compra("Pane", p, g(2026, m + 6, 5)) }
        for (m, p) in [2.0, 1.5, 2, 2].enumerated() { compra("Riso", p, g(2026, m + 6, 5)) }
        for m in 6...11 { compra("Latte", m < 10 ? 1.2 : 1.6, g(2026, m, 5), da: m < 10 ? "Lidl" : "Esselunga") }
        // confezione rimpicciolita: per l'app sono due prodotti, il nome cambia col formato
        for m in 6...8 { compra("Biscotti 350 g", 2.29, g(2026, m, 7), unita: "kg", formato: 0.35) }
        for m in 9...11 { compra("Biscotti 320 g", 2.29, g(2026, m, 7), unita: "kg", formato: 0.32) }
        // due formati comprati insieme restano due prodotti, anche se sono simili
        for m in 6...11 { compra("Acqua 1,5 l", 0.4, g(2026, m, 7), unita: "l", formato: 1.5); compra("Acqua 0,5 l", 0.3, g(2026, m, 7), unita: "l", formato: 0.5) }
        for m in 6...11 { compra("Tonno 160 g", 1.9, g(2026, m, 7), unita: "kg", formato: 0.16); compra("Tonno 200 g", 2.6, g(2026, m, 8), unita: "kg", formato: 0.2) }
        let tutte = calcola().storie
        precondition(tutte.count == 9 && tutte.first { $0.nome == "Biscotti 320 g" }?.prodotti.count == 2, "\(tutte.map(\.nome))")
        // aprendo un prodotto da un vecchio scontrino si vede tutta la storia, anche quella del formato nuovo
        precondition(storia(di: prodotti["Biscotti 350 g"]!.persistentModelID, in: c)?.acquisti.count == 6 && storia(di: prodotti["Acqua 0,5 l"]!.persistentModelID, in: c)?.acquisti.count == 6)
        // Netflix da 12,99 a 14,99 a ottobre; la luce costa 30 € in più dello stesso bimestre di un anno prima
        let netflix = Ricorrenza(nome: "Netflix", importo: -14.99, tipo: .spesa, giorno: 5), luce = Ricorrenza(nome: "Luce", importo: -90, tipo: .spesa, giorno: 12, ogniMesi: 2)
        luce.importoVariabile = true
        c.insert(netflix); c.insert(luce)
        for m in 1...12 { let x = Movimento(data: g(2026, m, 5), importo: m < 10 ? -12.99 : -14.99, tipo: .spesa, titolo: "Netflix", origine: .banca); c.insert(x); x.ricorrenza = netflix }
        for (a, m, i) in [(2025, 9, 70.0), (2025, 11, 80), (2026, 1, 95), (2026, 9, 85), (2026, 11, 95)] { let x = Movimento(data: g(a, m, 12), importo: -i, tipo: .spesa, titolo: "Luce", origine: .banca); c.insert(x); x.ricorrenza = luce }
        let su = calcola().rincari
        precondition(Set(su.map(\.nome)) == ["Caffè", "Biscotti 320 g", "Netflix", "Luce"], "\(su.map(\.nome))")
        let perNome = Dictionary(uniqueKeysWithValues: su.map { ($0.nome, $0) })
        precondition(vicino(perNome["Netflix"]!.euroAnno, 24, 1e-6) && perNome["Netflix"]!.dal == g(2026, 10, 5))
        precondition(vicino(perNome["Luce"]!.euroAnno, 30, 1e-6) && perNome["Luce"]!.tipo == .bolletta)
        precondition(vicino(perNome["Caffè"]!.variazione, 0.2, 1e-9) && perNome["Caffè"]!.dal == g(2026, 10, 5))
        precondition(perNome["Biscotti 320 g"]!.tipo == .confezione && vicino(perNome["Biscotti 320 g"]!.variazione, 0.09375, 1e-9) && perNome["Biscotti 320 g"]!.dal == g(2026, 9, 7))
    }
}
#endif
