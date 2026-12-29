import Foundation
import SwiftData

extension Movimento {
    /// Cambia categoria. Quando c'è uno scontrino con le righe contano quelle: cambiano le righe che avevano la categoria vecchia,
    /// mentre quelle già assegnate ad altro (i detersivi nella spesa) restano dove sono.
    func assegna(_ nuova: Categoria?, sottocategoria dettaglio: String) {
        if nuova?.persistentModelID != categoria?.persistentModelID {
            for r in scontrino?.righe ?? [] where r.categoria == nil || r.categoria?.persistentModelID == categoria?.persistentModelID {
                if r.categoria != nil { r.categoria = nuova }
                r.sottocategoria = ""   // il reparto era della categoria vecchia
            }
        }
        categoria = nuova
        sottocategoria = dettaglio
    }

    /// La categoria in cui il movimento conta davvero. Di solito è la sua; uno scontrino di soli detersivi al supermercato conta
    /// tutto in quella delle righe.
    var categoriaCheConta: Categoria? {
        let voci = Contabilita.spesePerCategoria([self])
        return voci.contains { $0.categoria?.persistentModelID == categoria?.persistentModelID } ? categoria : voci.first?.categoria ?? categoria
    }
}

extension Correzioni.Modifica {
    init(_ m: Movimento) {
        self.init(scelta: .init(titolo: m.titolo, tipo: m.tipo, categoria: m.categoria, sottocategoria: m.sottocategoria), importo: m.importoOriginale ?? m.importo, valuta: m.valutaOriginale ?? "EUR",
                  data: m.data, conto: m.conto, nota: m.nota)
    }
}

/// Correzioni dell'utente. Nome, categoria e sottocategoria di un esercente valgono per i movimenti già arrivati e per quelli che
/// arriveranno; una correzione su un movimento solo resta su quello.
enum Correzioni {
    struct Scelta {
        var titolo: String
        var tipo: TipoMovimento
        var categoria: Categoria?
        var sottocategoria: String
    }

    /// I movimenti di un esercente: quelli col suo nome e quelli che la banca descrive allo stesso modo.
    static func movimenti(di titolo: String, in context: ModelContext) -> [Movimento] {
        guard !titolo.isEmpty else { return [] }
        let colNome = (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.titolo == titolo }))) ?? []
        var tutti = Dictionary(colNome.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { a, _ in a })
        for chiave in Set(colNome.map(\.chiave)) where !chiave.isEmpty {
            for m in (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.chiave == chiave }))) ?? [] { tutti[m.persistentModelID] = m }
        }
        return Array(tutti.values)
    }

    /// Quelli che cambierebbero davvero. Un movimento classificato a mano, da solo, prende al massimo il nome nuovo.
    static func cambierebbero(_ movimenti: [Movimento], con s: Scelta) -> [Movimento] {
        movimenti.filter { m in
            guard m.rimborsoDi == nil, !(s.tipo == .entrata && m.importo < 0) else { return false }
            if m.titolo != s.titolo { return true }
            return m.fonte != .utente && (m.tipo != s.tipo || m.categoria?.persistentModelID != s.categoria?.persistentModelID || m.sottocategoria != s.sottocategoria)
        }
    }

    /// Vale per tutti i movimenti dell'esercente, anche futuri. Restituisce quanti ne ha cambiati.
    @discardableResult
    static func applica(_ s: Scelta, a movimenti: [Movimento], in context: ModelContext) -> Int {
        // "Caffe del Corso", come lo scrive la banca, e il "Caffè del Corso" scritto dall'utente sono lo stesso negozio
        let chiave = Classificatore.chiave(s.titolo)
        for altro in Set(((try? context.fetch(FetchDescriptor<Movimento>())) ?? []).map(\.titolo)) where altro != s.titolo && Classificatore.chiave(altro) == chiave {
            SalvataggioScansione.rinomina(negozio: altro, in: s.titolo, context: context)
        }
        let daCambiare = cambierebbero(movimenti, con: s)
        for m in daCambiare {
            rinomina(m, s.titolo)
            guard m.fonte != .utente else { continue }
            m.tipo = s.tipo
            m.assegna(s.categoria, sottocategoria: s.sottocategoria)
            if !m.chiave.isEmpty { m.fonte = .regola }
            Abbinamento.sistema(m, in: context)   // se era o diventa un giroconto, l'altra metà lo segue
        }
        // la regola per i prossimi
        for chiave in Set(movimenti.map(\.chiave)) where !chiave.isEmpty {
            Classificatore.impara(chiave: chiave, tipo: s.tipo, categoria: s.categoria, sottocategoria: s.sottocategoria, titolo: s.titolo, in: context)
        }
        // lasciare un esercente in "Altro" è una scelta: esce da "Da riconoscere"
        for m in movimenti where m.fonte == .segno { m.fonte = .regola }
        return daCambiare.count
    }

    /// Vale solo per questo movimento: le correzioni future sull'esercente non lo toccheranno.
    static func applica(_ s: Scelta, soloA m: Movimento) {
        rinomina(m, s.titolo)
        // sono quelle righe che l'utente vuole spostare: senza, la correzione non cambierebbe nessun totale
        if s.categoria?.persistentModelID != m.categoria?.persistentModelID { m.categoria = m.categoriaCheConta }
        m.tipo = s.tipo
        m.assegna(s.categoria, sottocategoria: s.sottocategoria)
        if !m.chiave.isEmpty || m.fonte != nil { m.fonte = .utente }   // Wallet può non dire il negozio: senza chiave la correzione vale lo stesso
    }

    static func rinomina(_ m: Movimento, _ titolo: String) {
        if let s = m.scontrino, s.negozio == m.titolo { s.negozio = titolo }
        m.titolo = titolo
    }

    // MARK: L'editor di un movimento

    /// I valori di un movimento nell'editor.
    struct Modifica {
        var scelta: Scelta
        /// Con segno.
        var importo: Double
        /// Quella del conto; di uno scontrino in franchi che aspetta ancora la banca, la sua.
        var valuta: String
        var data: Date
        var conto: Conto?
        var nota: String
    }

    /// L'utente ha corretto chi è o di che spesa si tratta.
    static func corretto(_ m: Movimento, _ s: Scelta) -> Bool {
        m.tipo != s.tipo || m.titolo != s.titolo || m.categoria?.persistentModelID != s.categoria?.persistentModelID || m.sottocategoria != s.sottocategoria
    }

    static func importoCambiato(_ m: Movimento, _ importo: Double, valuta: String) -> Bool {
        valuta != (m.valutaOriginale ?? "EUR") || abs(importo - (m.importoOriginale ?? m.importo)) >= 0.005
    }

    /// Salva l'editor. `aperto`: com'era il movimento quando si è aperto. Intanto la banca può averlo confermato, col suo conto e la sua cifra: si
    /// scrive solo ciò che l'utente ha cambiato. `perTutti`: la correzione vale per tutto l'esercente, passato e futuro.
    static func salva(_ scritto: Modifica, aperto: Modifica, perTutti: Bool, in m: Movimento, context: ModelContext) {
        let adesso = Modifica(m)
        var x = scritto
        if abs(x.importo - aperto.importo) < 0.005, x.valuta == aperto.valuta { (x.importo, x.valuta) = (adesso.importo, adesso.valuta) }
        if x.conto === aperto.conto { x.conto = adesso.conto }
        if x.data == aperto.data { x.data = adesso.data }
        if x.nota == aperto.nota { x.nota = adesso.nota }
        if x.scelta.titolo == aperto.scelta.titolo { x.scelta.titolo = adesso.scelta.titolo }
        if x.scelta.tipo == aperto.scelta.tipo { x.scelta.tipo = adesso.scelta.tipo }
        if x.scelta.categoria === aperto.scelta.categoria, x.scelta.sottocategoria == aperto.scelta.sottocategoria { (x.scelta.categoria, x.scelta.sottocategoria) = (adesso.scelta.categoria, adesso.scelta.sottocategoria) }

        // un rimborso collegato a una spesa divisa che torna entrata non deve più ridurre quella spesa
        if m.rimborsoDi != nil, x.scelta.tipo != .giroconto { Rimborsi.scollega(m) }
        if importoCambiato(m, x.importo, valuta: x.valuta) { Contabilita.correggi(m, importoInValuta: x.importo, valuta: x.valuta) }
        if corretto(m, x.scelta) {
            let stessi = m.titolo.isEmpty ? [m] : movimenti(di: m.titolo, in: context)
            applica(x.scelta, soloA: m)
            if perTutti, stessi.count > 1 || !m.chiave.isEmpty {
                if m.fonte == .utente { m.fonte = .regola }   // non è un'eccezione: segue gli altri
                applica(x.scelta, a: stessi, in: context)
            }
        }
        if m.data != x.data { (m.data, m.cambioStorico) = (x.data, false) }   // in un'altra valuta vale il cambio di quel giorno
        m.conto = x.conto
        m.nota = x.nota
        if x.conto?.tipo == .contanti { m.stato = .confermato }
        // diventato un giroconto, non più, o corretto nell'importo: l'altra metà lo segue
        Abbinamento.sistema(m, in: context)
    }

    // MARK: Da riconoscere

    /// Un esercente che nessuno ha riconosciuto: i suoi movimenti contano già nei totali, in "Altro".
    struct Sconosciuto: Identifiable {
        let id: String
        let movimenti: [Movimento]
        /// In valore assoluto.
        let totale: Double
        var titolo: String { movimenti[0].titolo }
        var tipo: TipoMovimento { movimenti[0].tipo }
    }

    /// I movimenti che nessuno ha riconosciuto negli ultimi 12 mesi.
    static func nonRiconosciuti(oggi: Date = Date()) -> Predicate<Movimento> {
        let segno = FonteClassificazione.segno.rawValue, da = AmbitoSpese.ultimi12(oggi: oggi).da
        return #Predicate { $0.fonteRaw == segno && $0.data >= da }
    }

    /// Esercenti non riconosciuti, da quello che pesa di più.
    static func sconosciuti(in context: ModelContext, oggi: Date = Date()) -> [Sconosciuto] {
        sconosciuti(tra: (try? context.fetch(FetchDescriptor<Movimento>(predicate: nonRiconosciuti(oggi: oggi)))) ?? [])
    }

    static func sconosciuti(tra movimenti: [Movimento]) -> [Sconosciuto] {
        Dictionary(grouping: movimenti.filter(\.daRiconoscere)) { ($0.chiave.isEmpty ? $0.titolo : $0.chiave) + ($0.importo > 0 ? "+" : "-") }.map { id, m in
            Sconosciuto(id: id, movimenti: m, totale: abs(m.reduce(0) { $0 + $1.importo }))
        }.sorted { ($0.totale, $1.id) > ($1.totale, $0.id) }
    }

    /// Le categorie che l'utente usa di più negli ultimi 12 mesi ("Altro" esclusa): da proporre per prime.
    static func piùUsate(_ tipo: TipoMovimento, in context: ModelContext, quante: Int = 4, oggi: Date = Date()) -> [Categoria] {
        let da = AmbitoSpese.ultimi12(oggi: oggi).da, raw = tipo.rawValue
        return ((try? context.fetch(FetchDescriptor<Categoria>(predicate: #Predicate { $0.tipoRaw == raw }, sortBy: [SortDescriptor(\.ordine)]))) ?? [])
            .filter { !DatiIniziali.è($0, tipo == .entrata ? "Altre entrate" : "Altro") }
            .map { c in
                let id = c.persistentModelID
                return (c, (try? context.fetchCount(FetchDescriptor<Movimento>(predicate: #Predicate { $0.categoria?.persistentModelID == id && $0.data >= da }))) ?? 0)
            }
            .enumerated().sorted { ($0.element.1, $1.offset) > ($1.element.1, $0.offset) }.prefix(quante).map(\.element.0)
    }
}

#if DEBUG
extension Correzioni {
    @MainActor static func autoverifica() {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiIniziali.inserisciSeVuoto(ctx)
        func categoria(_ nome: String) -> Categoria { Classificatore.categoria(nome: nome, in: ctx)! }
        let conto = Conto(nome: "Conto", tipo: .corrente)
        ctx.insert(conto)
        func arriva(_ importo: Double, _ descrizione: String, _ id: String) -> Movimento {
            Sincronizzazione.registra(DatiMovimento(descrizione: descrizione, importo: importo), data: Date(), idEsterno: id, conto: conto, origine: .banca, con: Schedario(ctx), in: ctx)
            let opzionale: String? = id
            return try! ctx.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno == opzionale })).first!
        }
        func quote(_ m: Movimento) -> [String: Double] {
            Dictionary(Contabilita.quote([m]).map { ($0.categoria?.chiave ?? "", $0.importo.centesimi) }, uniquingKeysWith: +)
        }

        // la spesa da 85 € con lo scontrino: cambiare categoria sposta le righe che avevano quella vecchia, non i detersivi
        let spesa = arriva(-85, "PAGAMENTO POS ZZEMPORIO", "a")
        spesa.categoria = categoria("Spesa alimentare")
        let s = Scontrino(negozio: spesa.titolo, data: spesa.data, totale: 85)
        ctx.insert(s)
        s.movimento = spesa
        for (i, (totale, cat)) in [(50.0, "Spesa alimentare"), (29.8, nil), (5.2, "Casa e pulizia")].enumerated() {
            let r = RigaScontrino(testo: "R\(i)", quantita: 1, prezzoUnitario: totale, totale: totale, ordine: i)
            ctx.insert(r)
            r.scontrino = s
            r.categoria = cat.map(categoria)
            r.sottocategoria = i == 0 ? "Pane e cereali" : ""
        }
        precondition(quote(spesa) == ["Spesa alimentare": 79.8, "Casa e pulizia": 5.2])
        spesa.assegna(categoria("Regali"), sottocategoria: "Regali")
        precondition(quote(spesa) == ["Regali": 79.8, "Casa e pulizia": 5.2] && s.righe.allSatisfy { $0.sottocategoria.isEmpty }, "\(quote(spesa))")

        // solo detersivi al supermercato: corretto lui le righe lo seguono, corretto l'esercente restano dove sono
        let detersivi = arriva(-12, "PAGAMENTO POS ZZEMPORIO", "a2")
        detersivi.categoria = categoria("Spesa alimentare")
        let s2 = Scontrino(negozio: detersivi.titolo, data: detersivi.data, totale: 12)
        ctx.insert(s2)
        s2.movimento = detersivi
        let sapone = RigaScontrino(testo: "SAPONE", quantita: 1, prezzoUnitario: 12, totale: 12, ordine: 0)
        ctx.insert(sapone)
        sapone.scontrino = s2
        sapone.categoria = categoria("Casa e pulizia")
        func emporio(_ cat: String) -> Scelta { Scelta(titolo: detersivi.titolo, tipo: .spesa, categoria: categoria(cat), sottocategoria: "") }
        applica(emporio("Regali"), a: [detersivi], in: ctx)
        precondition(quote(detersivi) == ["Casa e pulizia": 12] && detersivi.categoriaCheConta?.chiave == "Casa e pulizia")
        applica(emporio("Salute"), soloA: detersivi)
        precondition(quote(detersivi) == ["Salute": 12], "\(quote(detersivi))")

        // un bar che incassa col nome del titolare: la correzione vale per tutti, passati e futuri, tranne quello deciso da solo
        let caffe = (1...3).map { arriva(-1.3 * Double($0), "SUMUP *ZZVERDI ANNA", "b\($0)") }
        precondition(caffe.allSatisfy(\.daRiconoscere) && sconosciuti(in: ctx).contains { $0.movimenti.count == 3 && abs($0.totale - 7.8) < 0.005 })
        var scelta = Scelta(titolo: caffe[0].titolo, tipo: .spesa, categoria: categoria("Regali"), sottocategoria: "")
        applica(scelta, soloA: caffe[2])
        scelta = Scelta(titolo: "Bar da Anna", tipo: .spesa, categoria: categoria("Ristoranti e bar"), sottocategoria: "Bar e caffè")
        let suoi = movimenti(di: caffe[0].titolo, in: ctx)
        precondition(suoi.count == 3 && cambierebbero(suoi, con: scelta).count == 3 && applica(scelta, a: suoi, in: ctx) == 3)
        precondition(caffe.allSatisfy { $0.titolo == "Bar da Anna" } && caffe.map { $0.categoria?.chiave } == ["Ristoranti e bar", "Ristoranti e bar", "Regali"])
        let nuovo = arriva(-2, "SUMUP *ZZVERDI ANNA", "b4")
        precondition(nuovo.titolo == "Bar da Anna" && nuovo.sottocategoria == "Bar e caffè" && !nuovo.daRiconoscere)
        precondition(cambierebbero(movimenti(di: "Bar da Anna", in: ctx), con: scelta).isEmpty && !sconosciuti(in: ctx).contains { $0.titolo == "Bar da Anna" })

        // il nome scritto dall'utente è quello di un negozio che la banca scrive senza accento: diventano uno solo, ognuno con la sua categoria
        let corso = arriva(-1.4, "PAGAMENTO POS ZZCAFE DEL CORSO", "e1"), insegna = arriva(-1.5, "PAGAMENTO POS ZZMOKA", "e2")
        precondition(corso.titolo == "Zzcafe del Corso")
        applica(Scelta(titolo: "Zzcafè del Corso", tipo: .spesa, categoria: categoria("Ristoranti e bar"), sottocategoria: "Bar e caffè"), a: [insegna], in: ctx)
        precondition(corso.titolo == "Zzcafè del Corso" && insegna.titolo == corso.titolo && arriva(-1.6, "PAGAMENTO POS ZZCAFE DEL CORSO", "e3").titolo == corso.titolo)
        // lasciato in "Altro" apposta: non torna tra i da riconoscere, nemmeno col prossimo pagamento
        let ignoto = arriva(-9, "PAGAMENTO POS ZZQUIQUO", "c1")
        precondition(ignoto.daRiconoscere)
        applica(Scelta(titolo: ignoto.titolo, tipo: .spesa, categoria: ignoto.categoria, sottocategoria: ""), a: [ignoto], in: ctx)
        precondition(!ignoto.daRiconoscere && !arriva(-9, "PAGAMENTO POS ZZQUIQUO", "c2").daRiconoscere)
        precondition(piùUsate(.spesa, in: ctx).first?.chiave == "Ristoranti e bar")

        // l'editor è aperto e intanto arriva la banca: si scrive solo ciò che l'utente ha cambiato
        let b = BancoDiProva(), corrente = b.conto("Corrente"), giorno = BancoDiProva.giorno(2027, 1, 5)
        func modifica(_ m: Movimento, intanto: () -> Void = {}, _ f: (inout Modifica) -> Void) {
            let aperto = Modifica(m)
            var x = aperto
            f(&x)
            intanto()
            salva(x, aperto: aperto, perTutti: !Classificatore.correzioneSoloQui(m), in: m, context: b.ctx)
        }
        func daWallet(_ importo: Double, _ negozio: String) -> Movimento {
            let m = Movimento(data: giorno, importo: importo, tipo: .spesa, titolo: negozio.isEmpty ? "Pagamento con carta" : negozio, origine: .applePay)
            b.ctx.insert(m)
            (m.conto, m.descrizioneOriginale, m.chiave, m.fonte) = (corrente, negozio, Classificatore.chiave(negozio), .segno)
            return m
        }
        let foto = b.scontrino("Kromax", giorno, 12.34, nil)
        modifica(foto, intanto: { b.arriva(giorno, -12.34, "PAGAMENTO POS KROMAX TORINO", corrente) }) { $0.nota = "regalo" }
        precondition(foto.conto === corrente && foto.idEsterno != nil && foto.nota == "regalo", b.elenco)
        let cauzione = daWallet(-101, "Q8")
        (cauzione.nota, cauzione.sottocategoria) = ("gita", "Carburante")
        corrente.ebAccountUid = "u"
        modifica(cauzione, intanto: { b.arriva(giorno, -45.3, "PAGAMENTO POS Q8 SELF 4521", corrente); Pagamenti.aggiorna(in: b.ctx) }) { $0.nota = "gita al lago" }
        precondition(cauzione.importo == -45.3 && cauzione.nota == "gita al lago" && b.movimenti.count == 2, b.elenco)
        // la parte degli altri segue la cifra una volta sola
        let cena = b.arriva(giorno, -96, "PAGAMENTO POS TRATTORIA ROSSI", corrente)
        Rimborsi.dividi(cena, quotaAltri: 72)
        modifica(cena) { $0.importo = -60 }
        precondition(cena.importo == -60 && cena.quotaAltri == 45, "\(cena.quotaAltri ?? 0)")
        // uno scontrino in franchi che aspetta la banca non diventa in euro
        let pane = b.scontrino("Panetteria", giorno, 0, nil)
        Contabilita.imposta(pane, importoInValuta: -8.5, valuta: "CHF")
        modifica(pane) { $0.nota = "colazione" }
        precondition(pane.valutaOriginale == "CHF" && pane.importoOriginale == -8.5)
        // Wallet non aveva detto il negozio: la scelta dell'utente vale solo lì, e la banca non la cambia
        let ignoti = [daWallet(-25, ""), daWallet(-26, "")]
        modifica(ignoti[0]) { ($0.scelta.titolo, $0.scelta.categoria) = ("Parrucchiere", Classificatore.categoria(nome: "Cura personale", in: b.ctx)) }
        precondition(b.arriva(giorno.aggiungendo(giorni: 1), -25, "SUMUP *ROSSI MARIO", corrente) === ignoti[0] && ignoti[0].titolo == "Parrucchiere" && ignoti[1].titolo == "Pagamento con carta", b.elenco)
        print("Correzioni.autoverifica OK")
    }
}
#endif
