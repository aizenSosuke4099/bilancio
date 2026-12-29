import Foundation
import SwiftData

// Dalla lettura al database: che cosa controllare, categorie, prodotti, pagamento. La lettura automatica, la revisione e la modifica
// passano tutte da `SalvataggioScansione.salva`.

extension Scontrino {
    /// Valori di `statoRaw`; "" = a posto. "tentata" = la lettura è cominciata: se si ritrova così alla riapertura, l'app si è chiusa lì.
    static let daLeggere = "daLeggere", tentata = "tentata", daControllare = "daControllare"
    /// Non ancora letti.
    static let inCoda = [daLeggere, tentata]

    /// Totale in euro, per sommare scontrini in valute diverse.
    var totaleInEuro: Double { Contabilita.inEuro(totale, valuta: valuta) }
}

/// Perché uno scontrino va guardato. Senza dubbi si salva da solo.
enum Dubbio: Hashable {
    /// Nella foto non c'è testo.
    case testo
    case totale
    /// Nessun prodotto letto.
    case righe
    /// I prodotti non fanno il totale: ecco quanto fanno.
    case somma(Double)
    case data
    /// Il nome non si legge e la partita IVA è nuova.
    case negozio
    /// Ce n'è già uno uguale, dello stesso momento.
    case doppione
    /// Quanto è stato pagato con la carta, in contanti e coi buoni non fa il totale: non si sa che addebito aspettare.
    case pagato
    /// Nella foto c'è più di uno scontrino, e si è letto solo il primo.
    case altri
    /// C'è un addebito (o un altro) della stessa cifra, e dal nome non si capisce quale sia di questo negozio.
    case pagamento(String)
}

// MARK: - Riga

struct RigaInRevisione: Identifiable {
    let id = UUID()
    var testo = ""
    var quantita = 1.0
    var prezzoUnitario = 0.0
    var totale = 0.0
    /// nil = come tutto lo scontrino.
    var categoria: Categoria?
    var sottocategoria = ""
    var nomeProdotto = ""
    var unita = "pz"
    var formato: Double?
    var tipoFiscale = ""
    /// Categoria e prodotto vengono da una correzione passata dell'utente.
    var imparata = false

    init() {}
    init(_ r: BozzaScontrino.Riga) {
        (testo, quantita, prezzoUnitario, totale) = (r.testo, r.quantita, r.prezzoUnitario, r.totale)
        (nomeProdotto, unita, formato, tipoFiscale) = (r.nomeProdotto, r.unita, r.formato, r.tipoFiscale)
    }
    init(_ r: RigaScontrino) {
        self.init(BozzaScontrino.Riga(r))
        (categoria, sottocategoria) = (r.categoria, r.sottocategoria)
    }

    private struct Scelte: Equatable {
        var categoria: PersistentIdentifier?
        var sottocategoria, nome, unita: String
        var formato: Double?
    }
    private var scelte: Scelte { Scelte(categoria: categoria?.persistentModelID, sottocategoria: sottocategoria, nome: nomeProdotto, unita: unita, formato: formato) }
    /// Com'era prima che l'utente la toccasse; nil per una riga aggiunta da lui.
    private var proposte: Scelte?
    /// La proposta è completa: da qui in poi ogni differenza è una correzione.
    func proposta() -> RigaInRevisione { var r = self; r.proposte = scelte; return r }
    var corretta: Bool { proposte != scelte }
    /// Nome del prodotto prima della correzione.
    var nomeProposto: String { proposte?.nome ?? "" }
    var categoriaCorretta: Bool { proposte.map { $0.categoria != scelte.categoria || $0.sottocategoria != sottocategoria } ?? true }
    var misuraCorretta: Bool { proposte.map { $0.unita != unita || $0.formato != formato } ?? true }
}

// MARK: - Scontrino

/// Uno scontrino letto o da correggere, prima di salvarlo.
struct ScontrinoInRevisione {
    /// Nome come stampato: è la chiave con cui si impara quello giusto.
    var negozioLetto = ""
    var negozio = "" { didSet { if negozio != oldValue { negozioCorretto = true } } }
    var partitaIva = ""
    var indirizzo = ""
    var data = Date()
    /// Sempre positivo: se è un reso lo dice `reso`.
    var totale = 0.0
    var reso = false
    var valuta = "EUR"
    var conCodiceFiscale = false
    var righe: [RigaInRevisione] = []
    /// Categoria della spesa: vale per le righe che non ne hanno una loro. Cambiandola la seguono quelle che erano nella vecchia, se no nei
    /// totali non si sposterebbe niente; per i prossimi scontrini quei prodotti restano com'erano.
    var categoria: Categoria? {
        didSet {
            guard categoria?.persistentModelID != oldValue?.persistentModelID else { return }
            sottocategoria = ""
            negozioCorretto = true
            for i in righe.indices where righe[i].categoria != nil && righe[i].categoria?.persistentModelID == oldValue?.persistentModelID {
                let corretta = righe[i].corretta
                (righe[i].categoria, righe[i].sottocategoria) = (nil, "")
                if !corretta { righe[i] = righe[i].proposta() }
            }
        }
    }
    var sottocategoria = "" { didSet { if sottocategoria != oldValue { negozioCorretto = true } } }

    /// In contanti; se no con la carta, e quale lo dice la banca.
    var inContanti = false
    /// Pagamento misto: la parte in contanti, e quella che non è uscita da un conto (buoni pasto, buoni regalo, Servizio sanitario).
    var parteInContanti = 0.0
    var altro = 0.0
    /// Addebito già arrivato dalla banca, da collegare.
    var pagamento: Movimento?
    /// Quello che l'utente ha davanti agli occhi, collegato o no: se lo lascia staccato è una sua scelta.
    var proposto: Movimento?
    /// false = è solo la prova di una spesa che nei movimenti non c'è (l'utente l'ha eliminata, o era tutta in buoni pasto).
    var registraSpesa = true

    var dubbi: [Dubbio] = []

    /// Identità dell'esercente (`Classificatore.chiave`) e chi l'ha riconosciuto.
    fileprivate(set) var chiave = ""
    fileprivate(set) var fonte: FonteClassificazione?
    fileprivate(set) var negozioNoto = false
    /// L'utente ha cambiato nome o categoria del negozio.
    fileprivate(set) var negozioCorretto = false

    /// Con l'importo o il giorno sbagliato l'addebito della banca non si abbinerebbe e conterebbe due volte: la spesa si registra solo
    /// dopo la revisione. Negli altri casi conta subito.
    var spesaInSospeso: Bool {
        dubbi.contains { d in
            switch d {
            case .righe, .somma, .negozio, .altri: false
            case .testo, .totale, .data, .doppione, .pagato: true
            case .pagamento: pagamento == nil
            }
        }
    }

    /// Quanto è uscito davvero dalle tasche.
    var speso: Double { max(0, totale - altro).centesimi }
    var conCarta: Double { inContanti ? 0 : max(0, speso - parteInContanti).centesimi }
    var sommaRighe: Double { righe.reduce(0) { $0 + $1.totale }.centesimi }

    /// Lo scontrino pronto per essere rivisto: se è già a posto com'è salvato, se no come lo si legge adesso (l'app intanto può aver
    /// imparato il negozio).
    static func rivedi(_ s: Scontrino, in context: ModelContext) -> ScontrinoInRevisione {
        guard s.statoRaw != "" else { return ScontrinoInRevisione(salvato: s, in: context) }
        var letta = ParserScontrino.analizza(s.testoOCR)
        // Apple Intelligence può aver trovato le righe che le regole non leggono
        let salvate = s.righeOrdinate.map(BozzaScontrino.Riga.init)
        if let t = letta.totale, abs(letta.sommaRighe - t) >= 0.005, abs(salvate.reduce(0) { $0 + $1.totale } - t) < 0.005 { letta.righe = salvate }
        return ScontrinoInRevisione(letta, di: s, in: context)
    }

    /// Da una lettura. Categorie: prima le correzioni dell'utente, poi quella del negozio se ne ha una sola, poi il prodotto già visto e
    /// la tabella dei reparti; ciò che resta segue la categoria dello scontrino finché Apple Intelligence non propone qualcosa.
    init(_ b: BozzaScontrino, di s: Scontrino, in context: ModelContext) {
        let schedario = Schedario(context)
        riconosci(b, con: schedario, in: context)
        partitaIva = b.partitaIva
        indirizzo = b.indirizzo
        data = b.data ?? s.creatoIl
        totale = b.totale ?? b.sommaRighe
        reso = b.reso
        valuta = b.valuta
        conCodiceFiscale = b.conCodiceFiscale
        let diTutto = SalvataggioScansione.vendeDiTutto(categoria), prodotti = SalvataggioScansione.indiceProdotti(in: context)
        righe = b.righe.map { r in
            let generica = ParserScontrino.generica(r.testo)
            var x = RigaInRevisione(r)
            x.nomeProdotto = generica ? "" : (sottocategoria == "Carburante" ? Carburante.nome(di: r.testo) : nil) ?? RepartiScontrino.esteso(r.nomeProdotto)
            // una proposta di Apple Intelligence nasce al supermercato: al bar "CAFFE" non è un pacco di caffè
            if !generica, let regola = Classificatore.regola(chiave: Classificatore.chiaveRiga(r.testo), ambito: .rigaScontrino, in: context), diTutto || !regola.proposta {
                x.categoria = regola.categoria
                x.sottocategoria = regola.sottocategoria
                if let n = regola.nomeProdotto, !n.isEmpty { x.nomeProdotto = n }
                x.imparata = !regola.proposta
            } else {
                // stesso testo, stesso prodotto: anche se intanto è stato rinominato o unito a un altro
                let visto = generica ? nil : SalvataggioScansione.prodotto(giàLettoCome: r.testo, in: context)
                if let visto { x.nomeProdotto = visto.nome }
                if diTutto {
                    let v = RepartiScontrino.trova(r.testo), daTabella = v.flatMap { schedario.categoria($0.categoria) }
                    x.categoria = visto?.categoria ?? daTabella
                    x.sottocategoria = visto?.sottocategoria ?? ""
                    if x.sottocategoria.isEmpty, let v, x.categoria === daTabella { x.sottocategoria = v.reparto }
                }
            }
            // il formato non è scritto sulla riga, ma il prodotto si conosce già
            if x.formato == nil, let p = prodotti[SalvataggioScansione.chiaveProdotto(x.nomeProdotto)], !SalvataggioScansione.sfuso(p) {
                x.unita = p.unita
                x.formato = p.formato
            }
            return x.proposta()
        }
        if categoria == nil { categoria = SalvataggioScansione.prevalente(righe) }
        inContanti = b.contanti > 0 && b.carta == 0
        parteInContanti = inContanti ? 0 : b.contanti
        altro = b.altro
        negozioCorretto = false

        let doppione = SalvataggioScansione.doppione(di: self, escluso: s, in: context) != nil
        registraSpesa = s.statoRaw != "" || s.movimento != nil   // rileggendo uno scontrino che è solo una prova la spesa non ricompare
        dubbi = s.testoOCR.filter(\.isLetter).count < 5 ? [.testo] : SalvataggioScansione.dubbi(b, negozioLetto: !negozio.isEmpty, doppione: doppione, oggi: s.creatoIl)
        if let m = s.movimento, m.idEsterno != nil {
            (pagamento, proposto) = (m, m)   // già collegato, o arrivato mentre lo scontrino era in sospeso
            if m.titolo == negozio, let p = pagamentoTrovato(in: context), !p.nome, Abbinamento.distanzaNomi(m.descrizioneOriginale, negozio) != 0 { dubbi.append(.pagamento(p.movimento.titolo)) }
        } else if b.totale != nil, b.data != nil, let p = pagamentoTrovato(in: context) {
            // si sa che era una carta: l'addebito di quella cifra è questo, anche se il nome non dice niente ("SUMUP *ROSSI MARIO").
            // Se il pagamento non si legge può essere stato in contanti
            proposto = p.movimento
            if p.nome || b.carta > 0 { pagamento = p.movimento }
            if !p.nome, !p.unico || b.carta == 0 { dubbi.append(.pagamento(p.movimento.titolo)) }
            if p.nome { dubbi.removeAll { $0 == .pagato } }   // stesso negozio e stessa cifra: lo conferma la banca
        }
    }

    /// Uno scontrino già a posto, per correggerlo.
    private init(salvato s: Scontrino, in context: ModelContext) {
        negozioLetto = s.negozio
        negozio = s.negozio
        partitaIva = s.partitaIva
        indirizzo = s.indirizzo
        data = s.data
        reso = s.totale < 0
        totale = abs(s.totale)
        valuta = s.valuta
        conCodiceFiscale = s.conCodiceFiscale
        righe = s.righeOrdinate.map { RigaInRevisione($0).proposta() }
        let nota = Classificatore.suggerisciBanca(descrizione: s.negozio, importo: -1, in: context)
        chiave = nota.chiave
        if let m = s.movimento {
            if !m.chiave.isEmpty { chiave = m.chiave }
            fonte = m.fonte
            categoria = m.categoria
            sottocategoria = m.sottocategoria
            inContanti = m.conto?.tipo == .contanti
            pagamento = m.idEsterno == nil ? nil : m
            parteInContanti = abs(SalvataggioScansione.parteInContanti(di: s, in: context)?.importo ?? 0)
            // in un'altra valuta la differenza è il cambio, non un buono
            if (m.valutaOriginale ?? "EUR") == valuta { altro = max(0, totale - parteInContanti - abs(Abbinamento.nelConto(m))).centesimi }
        } else {
            categoria = nota.categoria ?? SalvataggioScansione.prevalente(righe)
            registraSpesa = false
        }
        negozioNoto = true
        negozioCorretto = false
        proposto = pagamento ?? pagamentoTrovato(in: context)?.movimento   // l'aveva già staccato
    }

    /// Chi ha emesso lo scontrino. Sopra l'insegna c'è spesso la ragione sociale: vince il nome che l'app conosce.
    private mutating func riconosci(_ b: BozzaScontrino, con schedario: Schedario, in context: ModelContext) {
        func suggerimento(_ nome: String) -> Suggerimento { Classificatore.suggerisci(DatiMovimento(descrizione: nome, importo: -1), con: schedario) }
        let letti = b.nomi.map { (nome: $0, s: suggerimento($0)) }.filter { $0.s.tipo == .spesa }
        func usa(_ nome: String, letto: String, _ s: Suggerimento, noto: Bool) {
            negozioLetto = letto
            negozio = nome
            chiave = s.chiave
            fonte = s.fonte == .segno ? nil : s.fonte
            negozioNoto = noto
            if s.fonte != .segno { categoria = s.categoria; sottocategoria = s.sottocategoria }
        }
        if let n = letti.first(where: { $0.s.fonte == .regola || $0.s.fonte == .archivio }) { return usa(n.s.titolo, letto: n.nome, n.s, noto: true) }
        // stessa partita IVA, stessa azienda, qualunque nome si legga: vale l'ultimo scontrino a posto
        if let p = SalvataggioScansione.ultimo(conPartitaIva: b.partitaIva, in: context), !p.negozio.isEmpty {
            usa(p.negozio, letto: letti.first?.nome ?? p.negozio, suggerimento(p.negozio), noto: true)
            if let m = p.movimento, !m.daRiconoscere, let c = m.categoria { categoria = c; sottocategoria = m.sottocategoria }
            return
        }
        // "Panificio Rossi": basta il mestiere. Il nome è quello pulito, lo stesso che ha quando arriva dalla banca
        if let n = letti.first(where: { $0.s.fonte != .segno }) { return usa(n.s.titolo, letto: n.nome, n.s, noto: true) }
        if let n = letti.first { usa(n.s.titolo, letto: n.nome, n.s, noto: false) }
    }

    /// Addebito già arrivato dalla banca per la parte pagata con la carta.
    func pagamentoTrovato(in context: ModelContext) -> (movimento: Movimento, nome: Bool, unico: Bool)? {
        guard conCarta > 0 else { return nil }
        return Abbinamento.movimentoBancaPer(totale: reso ? -conCarta : conCarta, valuta: valuta, data: data, negozio: negozio, in: context)
    }
}

private extension BozzaScontrino.Riga {
    /// Una riga già salvata, com'era alla lettura: di un reso gli importi sono positivi.
    init(_ r: RigaScontrino) {
        self.init(testo: r.testo, quantita: r.quantita, prezzoUnitario: r.prezzoUnitario, totale: (r.scontrino?.totale ?? 0) < 0 ? -r.totale : r.totale, nomeProdotto: r.prodotto?.nome ?? "",
                  unita: r.prodotto?.unita ?? "pz", formato: r.prodotto?.formato, tipoFiscale: r.tipoFiscale)
    }
}

// MARK: - Salvataggio

enum SalvataggioScansione {

    /// Che cosa non torna in una lettura. Vuoto = si salva da sola, senza chiedere niente.
    static func dubbi(_ b: BozzaScontrino, negozioLetto: Bool, doppione: Bool, oggi: Date) -> [Dubbio] {
        var d: [Dubbio] = []
        if b.totale == nil { d.append(.totale) }
        // un pedaggio o un parcheggio non hanno prodotti: basta che il pagamento ripeta il totale
        if b.righe.isEmpty { if !b.totaleConfermato { d.append(.righe) } } else if let t = b.totale, abs(b.sommaRighe - t) >= 0.005 { d.append(.somma(b.sommaRighe)) }
        // più vecchio di un anno: di solito è l'anno letto male
        if b.data.map({ $0 < oggi.aggiungendo(mesi: -12) }) ?? true { d.append(.data) }
        if !negozioLetto { d.append(.negozio) }
        if doppione { d.append(.doppione) }
        if b.pagamentoIncerto { d.append(.pagato) }
        if b.piùDiUno { d.append(.altri) }
        return d
    }

    /// Scrive uno scontrino. `daUtente`: l'ha guardato lui, quindi è a posto e ciò che ha cambiato si impara.
    static func salva(_ letto: ScontrinoInRevisione, in s: Scontrino, daUtente: Bool, context: ModelContext) {
        var r = letto
        if daUtente, r.registraSpesa, !r.inContanti, r.pagamento?.esiste != true {
            // mentre l'utente lo guardava può essere arrivato l'addebito, e l'app può averlo già collegato: ciò che lui non ha visto non l'ha scartato
            let arrivato = s.movimento.flatMap { $0.idEsterno == nil ? nil : $0 } ?? r.pagamentoTrovato(in: context).flatMap { $0.nome || $0.unico ? $0.movimento : nil }
            r.pagamento = arrivato === r.proposto ? nil : arrivato
        }
        let segno = r.reso ? -1.0 : 1.0
        let nome = r.negozio.trimmingCharacters(in: .whitespaces)
        if daUtente, r.negozioCorretto { rinomina(partitaIva: s.partitaIva, da: s.negozio, a: nome, in: context) }
        s.negozio = nome
        s.indirizzo = r.indirizzo
        s.partitaIva = r.partitaIva
        s.data = r.data
        s.totale = (segno * r.totale).centesimi
        s.valuta = r.valuta
        s.conCodiceFiscale = r.conCodiceFiscale
        s.statoRaw = daUtente || r.dubbi.isEmpty ? "" : Scontrino.daControllare
        let prodotti = scriviRighe(r.righe, in: s, segno: segno, daUtente: daUtente, context: context)

        // un negozio che l'app non conosceva, o corretto: vale anche per gli altri movimenti, passati e futuri
        let categoria = r.categoria ?? prevalente(r.righe)
        if daUtente, categoria != nil, !nome.isEmpty, r.negozioCorretto || !r.negozioNoto {
            Classificatore.impara(chiave: r.chiave.isEmpty ? Classificatore.chiave(nome) : r.chiave, tipo: .spesa, categoria: categoria, sottocategoria: r.sottocategoria, titolo: nome, in: context)
        }
        if r.registraSpesa, daUtente || !r.spesaInSospeso { registraSpesa(r, categoria: categoria, di: s, in: context) }
        eliminaSenzaAcquisti(prodotti, in: context)
        if daUtente { ricontrolla(in: context) }
    }

    /// Dopo una correzione gli scontrini in sospeso possono non avere più dubbi (lo stesso negozio, il doppione eliminato).
    static func ricontrolla(in context: ModelContext) {
        let stato = Scontrino.daControllare
        for s in (try? context.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.statoRaw == stato }))) ?? [] where !s.isDeleted {
            let r = ScontrinoInRevisione.rivedi(s, in: context)
            if r.dubbi.isEmpty { salva(r, in: s, daUtente: false, context: context) }
        }
    }

    // MARK: Spesa

    private static func registraSpesa(_ r: ScontrinoInRevisione, categoria: Categoria?, di s: Scontrino, in context: ModelContext) {
        let segno = r.reso ? 1.0 : -1.0   // un reso è una spesa col segno più: riduce quella categoria
        let altra = categoria ?? Classificatore.categoria(nome: "Altro", in: context)
        if let banca = r.pagamento {
            // tra due addebiti uguali si prende il più vicino, ma non si impara niente
            let certo = !r.dubbi.contains { if case .pagamento = $0 { true } else { false } }
            collega(s, a: banca, categoria: categoria, sottocategoria: r.sottocategoria, impara: certo, in: context)
            if r.negozioCorretto { banca.titolo = s.negozio; banca.categoria = altra; banca.sottocategoria = r.sottocategoria }
        } else {
            // era collegato a un addebito e l'utente l'ha staccato: quello resta com'è
            if s.movimento?.idEsterno != nil { s.movimento = nil }
            let importo = r.inContanti ? r.speso : r.conCarta
            if importo < 0.005 {
                // tutto coi buoni pasto: dai conti non è uscito niente
                if let m = s.movimento { s.movimento = nil; Contabilita.elimina(m, in: context) }
            } else if s.movimento == nil, let mia = Abbinamento.scrittaAMano(segno * importo, valuta: s.valuta, data: r.data, negozio: s.negozio, inContanti: r.inContanti, in: context) {
                s.movimento = mia   // resta come l'ha scritta l'utente
            } else {
                let contanti = r.inContanti ? DatiIniziali.contoContanti(in: context) : nil
                let nuovo = s.movimento == nil
                let m = s.movimento ?? Movimento(data: r.data, importo: 0, tipo: .spesa, titolo: "", origine: .scontrino)
                if nuovo { context.insert(m); s.movimento = m }
                // con la carta il conto non si indovina: lo dice la banca quando arriva l'addebito, e intanto la spesa conta
                if let contanti { m.conto = contanti; m.stato = .confermato }
                else if nuovo || m.conto?.tipo == .contanti { m.conto = nil; m.stato = .daConfermare }
                m.data = r.data
                m.titolo = s.negozio
                m.categoria = altra
                m.sottocategoria = r.sottocategoria
                m.descrizioneOriginale = r.negozioLetto
                m.chiave = r.chiave
                m.fonte = r.fonte ?? (categoria == nil ? .segno : nil)   // né il negozio né i prodotti dicono che spesa è: "da riconoscere"
                // contanti in franchi: dal portafoglio in euro esce il controvalore
                let valuta = m.conto?.valuta ?? s.valuta
                Contabilita.imposta(m, importoInValuta: segno * (valuta == s.valuta ? importo : Contabilita.inEuro(importo, valuta: s.valuta)), valuta: valuta)
            }
        }
        // pagamento misto: la parte in contanti è un movimento a sé, perché esce da un altro conto
        let parte = parteInContanti(di: s, in: context)
        if r.inContanti || r.parteInContanti < 0.005 {
            if let parte { context.delete(parte) }
        } else {
            let m = parte ?? Movimento(data: r.data, importo: 0, tipo: .spesa, titolo: "", origine: .scontrino, stato: .confermato)
            if parte == nil { context.insert(m); m.idEsterno = idParteInContanti(s); m.conto = DatiIniziali.contoContanti(in: context) }
            m.data = r.data
            m.importo = segno * Contabilita.inEuro(r.parteInContanti, valuta: s.valuta)
            m.titolo = s.negozio
            m.categoria = altra
            m.sottocategoria = r.sottocategoria
            m.nota = String(localized: "Parte in contanti dello scontrino")
        }
    }

    /// Il prefisso è quello dei movimenti sui Contanti creati dall'app: eliminarli non lascia tracce tra quelli della banca.
    private static func idParteInContanti(_ s: Scontrino) -> String { "contanti:scontrino-\(Int(s.creatoIl.timeIntervalSince1970))" }

    static func parteInContanti(di s: Scontrino, in context: ModelContext) -> Movimento? {
        let id: String? = idParteInContanti(s)
        return try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno == id })).first
    }

    /// Lo scontrino è la prova di un addebito già arrivato: resta un movimento solo, con i dati della banca. Se la descrizione della banca
    /// non diceva chi è ("SUMUP *ROSSI MARIO"), da qui in poi l'app lo sa.
    static func collega(_ s: Scontrino, a banca: Movimento, categoria: Categoria?, sottocategoria: String, impara: Bool = true, in context: ModelContext) {
        if let mio = s.movimento, mio !== banca {
            s.movimento = nil
            if mio.idEsterno == nil { Abbinamento.eredita(banca, da: mio); Contabilita.elimina(mio, in: context) }
        }
        s.movimento = banca
        Abbinamento.giornoVero(di: banca, s.data)
        // stessa cifra, stessa valuta; se no la carta è in euro e lo scontrino in franchi
        if abs(abs(Abbinamento.nelConto(banca)) - abs(s.totale)) < 0.011 { s.valuta = banca.valutaOriginale ?? "EUR" }   // non quella del conto: Wallet può dire i franchi
        // il riaccredito di un reso non è un guadagno: riduce quella spesa
        let riaccredito = banca.tipo == .entrata
        banca.tipo = .spesa
        if !s.negozio.isEmpty, riaccredito || [.segno, .ia, .mcc, .parole].contains(banca.fonte) {
            banca.titolo = s.negozio
            banca.categoria = categoria ?? (riaccredito ? nil : banca.categoria)
            banca.sottocategoria = categoria == nil ? banca.sottocategoria : sottocategoria
            if categoria != nil || riaccredito { banca.fonte = .regola }   // il nome da solo non dice che spesa è: resta da riconoscere
            if impara, !riaccredito { Abbinamento.ricordaNegozio(banca, in: context) }
        }
        if banca.idEsterno != nil { banca.conferma() }   // un pagamento di Wallet aspetta ancora l'addebito
    }

    /// La spesa nata da questo scontrino. Un addebito della banca o un pagamento Apple Pay c'erano già: quei soldi sono usciti davvero.
    static func spesaNata(da s: Scontrino) -> Movimento? { s.movimento.flatMap { $0.idEsterno == nil && $0.origine == .scontrino ? $0 : nil } }

    /// Elimina lo scontrino con le sue righe; con `conSpesa` anche la spesa nata da lui.
    static func elimina(_ s: Scontrino, conSpesa: Bool, in context: ModelContext) {
        let prodotti = Set(s.righe.compactMap(\.prodotto))
        let movimento = spesaNata(da: s), parte = parteInContanti(di: s, in: context)
        s.movimento = nil
        if conSpesa { [movimento, parte].compactMap { $0 }.forEach { Contabilita.elimina($0, in: context) } }
        for r in s.righe { context.delete(r) }
        context.delete(s)
        eliminaSenzaAcquisti(prodotti, in: context)
        ricontrolla(in: context)
    }

    /// Lo stesso scontrino già salvato: stesso negozio (o partita IVA), stesso totale, stesso momento. Due caffè uguali a ore diverse
    /// sono due spese; se l'ora non si legge (12:00) basta il giorno.
    static func doppione(di r: ScontrinoInRevisione, escluso: Scontrino, in context: ModelContext) -> Scontrino? {
        let da = calendario.startOfDay(for: r.data), a = da.aggiungendo(giorni: 1), inCoda = Scontrino.inCoda
        func senzaOra(_ d: Date) -> Bool { calendario.component(.hour, from: d) == 12 && calendario.component(.minute, from: d) == 0 }
        return ((try? context.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.data >= da && $0.data < a && !inCoda.contains($0.statoRaw) }))) ?? []).first {
            let ignota = senzaOra($0.data) || senzaOra(r.data), stessoMinuto = !ignota && abs($0.data.timeIntervalSince(r.data)) < 60
            // la stessa cifra nello stesso minuto è lui, anche se l'utente ha cambiato nome al negozio
            return $0 !== escluso && !$0.isDeleted && abs(abs($0.totale) - r.totale) < 0.01
                && (stessoMinuto || ignota && ((!r.partitaIva.isEmpty && $0.partitaIva == r.partitaIva) || Classificatore.chiave($0.negozio) == Classificatore.chiave(r.negozio)))
        }
    }

    // MARK: Negozi

    /// Ultimo scontrino a posto della stessa azienda.
    static func ultimo(conPartitaIva iva: String, in context: ModelContext) -> Scontrino? {
        guard !iva.isEmpty else { return nil }
        var d = FetchDescriptor<Scontrino>(predicate: #Predicate { $0.partitaIva == iva && $0.statoRaw == "" }, sortBy: [SortDescriptor(\.creatoIl, order: .reverse)])
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    /// Gli altri scontrini della stessa azienda col nome sbagliato.
    private static func rinomina(partitaIva iva: String, da vecchio: String, a nuovo: String, in context: ModelContext) {
        guard !nuovo.isEmpty, vecchio != nuovo, !(iva.isEmpty && vecchio.isEmpty) else { return }
        for s in (try? context.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.partitaIva == iva && $0.negozio == vecchio }))) ?? [] { s.negozio = nuovo }
    }

    /// Cambia nome a un negozio ovunque: scontrini, movimenti anche senza scontrino, regole. Se il nome nuovo esiste già i due si uniscono.
    static func rinomina(negozio vecchio: String, in nuovo: String, context: ModelContext) {
        let nuovo = nuovo.trimmingCharacters(in: .whitespaces)
        guard !nuovo.isEmpty, nuovo != vecchio else { return }
        for s in (try? context.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.negozio == vecchio }))) ?? [] { s.negozio = nuovo }
        let movimenti = vecchio.isEmpty ? [] : (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.titolo == vecchio }))) ?? []
        for (chiave, gruppo) in Dictionary(grouping: movimenti, by: \.chiave) where !chiave.isEmpty {
            Classificatore.impara(chiave: chiave, tipo: gruppo[0].tipo, categoria: gruppo[0].categoria, sottocategoria: gruppo[0].sottocategoria, titolo: nuovo, in: context)
        }
        for m in movimenti { m.titolo = nuovo }
    }

    /// Negozi che vendono di tutto: la categoria si decide riga per riga. Per un bar, una farmacia o un benzinaio basta quella del negozio.
    static func vendeDiTutto(_ c: Categoria?) -> Bool {
        c == nil || ["Spesa alimentare", "Casa e pulizia", "Cura personale", "Acquisti vari", "Altro"].contains { DatiIniziali.è(c, $0) }
    }

    /// Categoria con l'importo maggiore tra le righe che ne hanno una.
    static func prevalente(_ righe: [RigaInRevisione]) -> Categoria? {
        var somme: [PersistentIdentifier: (Categoria, Double)] = [:]
        for r in righe { if let c = r.categoria { somme[c.persistentModelID, default: (c, 0)].1 += r.totale } }
        return somme.values.max { $0.1 < $1.1 }?.0
    }

    // MARK: Righe e prodotti

    /// Lo stesso prodotto scritto in modi diversi: "Caffè Lavazza 250 g", "Lavazza caffe 0,25kg". Non contano maiuscole, accenti, ordine
    /// delle parole, preposizioni e come è scritta la misura; la misura sì, "1 l" e "500 ml" sono due prodotti.
    static func chiaveProdotto(_ nome: String) -> String {
        var resto = nome, misura = ""
        if let f = CalcoloInflazione.formatoDaTesto(nome) {
            misura = " \(f.unita)\((f.quantita * 1000).rounded())"   // non un Int: "99999999999999999999 L" letto male farebbe chiudere l'app
            resto = reMisura.stringByReplacingMatches(in: nome, range: NSRange(nome.startIndex..., in: nome), withTemplate: " ")
        }
        let parole = Classificatore.normalizza(resto)
        return reNumero.stringByReplacingMatches(in: parole, range: NSRange(parole.startIndex..., in: parole), withTemplate: "n$1")
            .split(separator: " ").filter { !["di", "a", "da", "d", "al", "alla", "allo", "ai", "alle", "con", "e", "in", "il", "la", "lo", "i", "gli", "le", "per", "su", "del", "della", "dei", "delle"].contains($0) }
            .sorted().joined(separator: " ") + misura
    }

    // una volta sola: la chiave si calcola per ogni prodotto a ogni scontrino
    private static let reMisura = try! NSRegularExpression(pattern: #"(?:\d+\s*[x×*]\s*)?\d+(?:[.,]\d+)?\s*(?:kg|gr|g|lt|l|ml|cl)\b"#, options: .caseInsensitive)
    private static let reNumero = try! NSRegularExpression(pattern: #"\bn (\d+)\b"#)

    /// Il prodotto a cui portava l'ultima volta la stessa riga.
    static func prodotto(giàLettoCome testo: String, in context: ModelContext) -> Prodotto? {
        var d = FetchDescriptor<RigaScontrino>(predicate: #Predicate { $0.testo == testo && $0.prodotto != nil })
        d.fetchLimit = 1
        return try? context.fetch(d).first?.prodotto
    }

    /// Prodotti esistenti per `chiaveProdotto`.
    static func indiceProdotti(in context: ModelContext) -> [String: Prodotto] {
        Dictionary(((try? context.fetch(FetchDescriptor<Prodotto>())) ?? []).map { (chiaveProdotto($0.nome), $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Sostituisce le righe dello scontrino. Le correzioni dell'utente si imparano, arrivano al prodotto e agli acquisti passati scritti
    /// allo stesso modo. Restituisce i prodotti che possono essere rimasti senza acquisti.
    private static func scriviRighe(_ righe: [RigaInRevisione], in s: Scontrino, segno: Double, daUtente: Bool, context: ModelContext) -> Set<Prodotto> {
        var toccati = Set(s.righe.compactMap(\.prodotto))
        for r in s.righe { context.delete(r) }
        s.righe = []
        var prodotti = indiceProdotti(in: context)
        for (i, r) in righe.enumerated() {
            let riga = RigaScontrino(testo: r.testo, quantita: r.quantita, prezzoUnitario: r.prezzoUnitario, totale: (segno * r.totale).centesimi, ordine: i)
            context.insert(riga)
            riga.scontrino = s
            riga.categoria = r.categoria
            riga.sottocategoria = r.sottocategoria
            riga.tipoFiscale = r.tipoFiscale
            let corretta = daUtente && r.corretta, nome = r.nomeProdotto.trimmingCharacters(in: .whitespacesAndNewlines)
            var prodotto: Prodotto?
            if !nome.isEmpty {
                let chiave = chiaveProdotto(nome)
                // un nome nuovo rinomina il prodotto, con tutti i suoi acquisti; uno che esiste già porta la riga in quello
                let p = prodotti[chiave] ?? (corretta ? prodotti[chiaveProdotto(r.nomeProposto)] : nil) ?? {
                    let nuovo = Prodotto(nome: nome, unita: r.unita, formato: r.formato)
                    context.insert(nuovo)
                    return nuovo
                }()
                prodotti[chiave] = p
                if corretta {
                    p.nome = nome
                    if r.categoriaCorretta { p.categoria = r.categoria; p.sottocategoria = r.sottocategoria }
                    if r.misuraCorretta { p.unita = r.unita; p.formato = r.formato }
                }
                if p.categoria == nil { p.categoria = r.categoria; p.sottocategoria = r.sottocategoria }
                if p.formato == nil, r.formato != nil {
                    // adesso si sa che è a peso: gli acquisti letti senza peso non si confrontano (1,83 € al pezzo e 2,49 € al chilo)
                    if p.unita != r.unita { for vecchia in Array(p.righe) where vecchia.quantita == vecchia.quantita.rounded() { vecchia.prodotto = nil } }
                    p.unita = r.unita
                    p.formato = r.formato
                }
                prodotto = p
                // un prodotto a peso letto senza il peso resta una spesa, ma non entra nello storico dei prezzi
                riga.prodotto = sfuso(p) && r.unita == "pz" ? nil : p
            }
            if corretta, !ParserScontrino.generica(r.testo) {
                Classificatore.impara(rigaScontrino: r.testo, categoria: r.categoria, sottocategoria: r.sottocategoria, nomeProdotto: nome.isEmpty ? nil : nome, in: context)
                let testo = r.testo
                for vecchia in (try? context.fetch(FetchDescriptor<RigaScontrino>(predicate: #Predicate { $0.testo == testo }))) ?? [] where vecchia !== riga && !vecchia.isDeleted {
                    if r.categoriaCorretta { vecchia.categoria = r.categoria; vecchia.sottocategoria = r.sottocategoria }
                    if let p = vecchia.prodotto, p !== prodotto { toccati.insert(p); vecchia.prodotto = prodotto }
                }
            }
        }
        return toccati
    }

    /// Venduto a peso o alla pompa: il prezzo è al chilo o al litro e non c'è una confezione ("Banane", non "Latte 1 l").
    static func sfuso(_ p: Prodotto) -> Bool { p.unita != "pz" && p.formato == 1 && CalcoloInflazione.formatoDaTesto(p.nome) == nil }

    /// Un prodotto senza acquisti non serve a niente e non si potrebbe eliminare da nessuna parte.
    static func eliminaSenzaAcquisti(_ prodotti: Set<Prodotto>, in context: ModelContext) {
        for p in prodotti where !p.isDeleted && p.righe.allSatisfy(\.isDeleted) && p.rifornimenti.allSatisfy(\.isDeleted) { context.delete(p) }
    }

    /// Nomi dei negozi già in archivio, dal più usato.
    static func negoziEsistenti(in context: ModelContext) -> [String] {
        let conteggi = Dictionary(grouping: ((try? context.fetch(FetchDescriptor<Scontrino>())) ?? []).map(\.negozio).filter { !$0.isEmpty }, by: { $0 }).mapValues(\.count)
        return conteggi.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.map(\.key)
    }

    #if DEBUG
    /// Il giro completo su un database in memoria, con testi di scontrini inventati.
    static func autoverifica() {
        let eliminatiPrima = Sincronizzazione.eliminati
        defer { Sincronizzazione.eliminati = eliminatiPrima }
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiIniziali.inserisciSeVuoto(ctx)
        let corrente = Conto(nome: "Corrente", tipo: .corrente), svizzero = Conto(nome: "Svizzero", tipo: .corrente)
        svizzero.valuta = "CHF"
        [corrente, svizzero].forEach(ctx.insert)
        let contanti = DatiIniziali.contoContanti(in: ctx)
        let giorno = calendario.startOfDay(for: Date()).aggiungendo(giorni: -20)
        contanti.saldoInizialeData = giorno.aggiungendo(giorni: -1)   // il portafoglio parte prima degli scontrini
        var minuto = 0
        /// Legge un testo come farebbe la coda: niente revisione. `quando`: giorni dopo il primo.
        func leggi(_ negozio: String, _ righe: String, totale: String?, _ pagamento: String = "", iva: String = "", quando: Int = 0, ora: String? = nil) -> Scontrino {
            minuto += 1
            let d = giorno.aggiungendo(giorni: quando), momento = "\(formatoData("dd-MM-yyyy").string(from: d)) \(ora ?? String(format: "%02d:%02d", 8 + minuto / 60, minuto % 60))"
            let s = Scontrino(negozio: "", data: d, totale: 0)
            s.statoRaw = Scontrino.daLeggere
            s.creatoIl = d.addingTimeInterval(20 * 3600 + Double(minuto))
            s.testoOCR = [negozio, iva.isEmpty ? "" : "P.IVA " + iva, "DOCUMENTO COMMERCIALE", "di vendita o prestazione", righe, totale.map { "TOTALE COMPLESSIVO " + $0 } ?? "TDTALC", pagamento, momento].joined(separator: "\n")
            ctx.insert(s)
            salva(ScontrinoInRevisione(ParserScontrino.analizza(s.testoOCR), di: s, in: ctx), in: s, daUtente: false, context: ctx)
            try! ctx.save()
            return s
        }
        func banca(_ importo: Double, _ descrizione: String, quando: Int = 1, conto: Conto? = nil) -> Movimento {
            let id: String? = UUID().uuidString
            Sincronizzazione.registra(DatiMovimento(descrizione: descrizione, importo: importo), data: giorno.aggiungendo(giorni: quando), idEsterno: id!, conto: conto ?? corrente, origine: .banca, con: Schedario(ctx), in: ctx)
            try! ctx.save()
            return try! ctx.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno == id })).first!
        }
        func movimenti() -> [Movimento] { try! ctx.fetch(FetchDescriptor<Movimento>()) }
        func prodotti() -> [String] { try! ctx.fetch(FetchDescriptor<Prodotto>()).map(\.nome).sorted() }
        func regole(_ a: AmbitoRegola) -> Int { let r = a.rawValue; return try! ctx.fetchCount(FetchDescriptor<RegolaAppresa>(predicate: #Predicate { $0.ambitoRaw == r })) }
        func dubbi(_ s: Scontrino) -> [Dubbio] { ScontrinoInRevisione.rivedi(s, in: ctx).dubbi }
        func svuota() {
            for s in try! ctx.fetch(FetchDescriptor<Scontrino>()) { elimina(s, conSpesa: true, in: ctx) }
            for m in movimenti() { ctx.delete(m) }
            for r in try! ctx.fetch(FetchDescriptor<RegolaAppresa>()) { ctx.delete(r) }
            try! ctx.save()
            assert(prodotti().isEmpty && movimenti().isEmpty && (try! ctx.fetchCount(FetchDescriptor<RigaScontrino>())) == 0, "resta qualcosa: \(prodotti()) \(movimenti().map(\.titolo))")
        }
        let carta = "PAGAMENTO ELETTRONICO ", contante = "PAGAMENTO CONTANTE "

        // lettura affidabile: si salva da sola, conta subito, e quando arriva l'addebito resta un movimento solo sul conto giusto
        let a = leggi("ESSELUNGA S.P.A.", "LATTE INT GRANAROLO 1L 1,29\nMOZZ S.LUCIA 125G 1,15\nDET PIATTI 1,95\nREPARTO 1 2,00", totale: "6,39", carta + "6,39", iva: "01255720169")
        let ma = a.movimento!
        assert(a.statoRaw == "" && a.negozio == "Esselunga" && ma.importo == -6.39 && ma.conto == nil && ma.daConfermare && Abbinamento.attendeBanca(ma), "\(a.statoRaw) \(a.negozio)")
        assert(DatiIniziali.è(ma.categoria, "Spesa alimentare") && ma.sottocategoria == "Supermercato" && !ma.daRiconoscere)
        assert(a.righeOrdinate.map(\.sottocategoria) == ["Latticini e uova", "Latticini e uova", "Prodotti per la casa", ""] && DatiIniziali.è(a.righeOrdinate[2].categoria, "Casa e pulizia") && a.righeOrdinate[3].categoria == nil)
        assert(prodotti() == ["Detersivo piatti", "Latte intero granarolo 1 l", "Mozzarella s.lucia 125 g"] && regole(.rigaScontrino) == 0 && regole(.descrizioneBanca) == 0, "\(prodotti())")
        assert(banca(-6.39, "PAGAMENTO POS ESSELUNGA MILANO", quando: 2) === ma && ma.conto === corrente && !ma.daConfermare && movimenti().count == 1, "addebito non unito")

        // contanti: sul conto Contanti, già confermato, e un addebito uguale di un altro negozio non c'entra
        let tabacchi = banca(-10, "TABACCHI ROSSI", quando: 1)
        let b = leggi("PANIFICIO BIANCHI", "PANE 10,00", totale: "10,00", contante + "10,00")
        assert(b.statoRaw == "" && b.movimento !== tabacchi && b.movimento?.conto === contanti && b.movimento?.daConfermare == false && b.movimento?.importo == -10)

        // un negozio mai visto, col nome leggibile, non chiede niente; se nemmeno i prodotti dicono che spesa è, resta "da riconoscere"
        let c = leggi("ZORBAX", "XK 4501 12,30", totale: "12,30", carta + "12,30")
        assert(c.statoRaw == "" && c.negozio == "Zorbax" && c.movimento?.daRiconoscere == true)
        assert(leggi("ZORBAX DUE", "PANE COMUNE 2,10", totale: "2,10", carta + "2,10").movimento?.daRiconoscere == false)

        // dubbi: la somma non torna ma la spesa conta; senza totale, senza data o senza nome si aspetta la revisione
        let d = leggi("LIDL", "PANE 2,10\nVINO 3,00", totale: "9,10", carta + "9,10")
        assert(d.statoRaw == Scontrino.daControllare && dubbi(d) == [.somma(5.1)] && d.movimento?.importo == -9.1, "\(dubbi(d))")
        let e = leggi("LIDL", "PANE 2,10", totale: nil, carta + "7,77")
        assert(e.statoRaw == Scontrino.daControllare && dubbi(e) == [.totale] && e.movimento == nil && e.totale == 2.1, "\(dubbi(e))")
        let f = leggi("VIA ROMA 1", "PANE 2,20", totale: "2,20", carta + "2,20", iva: "00865220156")
        assert(dubbi(f) == [.negozio] && f.movimento?.importo == -2.2, "\(dubbi(f))")
        // l'utente scrive il nome: l'altro scontrino della stessa azienda, in sospeso per lo stesso motivo, si sistema da solo
        let g = leggi("TEL. 02 1234567", "PANE 2,30", totale: "2,30", carta + "2,30", iva: "00865220156")
        assert(g.statoRaw == Scontrino.daControllare)
        var rf = ScontrinoInRevisione.rivedi(f, in: ctx)
        rf.negozio = "Forno Verdi"
        salva(rf, in: f, daUtente: true, context: ctx)
        assert(f.statoRaw == "" && f.movimento?.titolo == "Forno Verdi" && g.statoRaw == "" && g.negozio == "Forno Verdi" && g.movimento?.titolo == "Forno Verdi", "\(g.statoRaw) \(g.negozio)")
        assert(movimenti().filter { $0.scontrino === f || $0.scontrino === g }.count == 2)
        // lo stesso scontrino fotografato due volte; due caffè uguali a ore diverse invece sono due spese
        let h = leggi("BAR SPORT", "CAFFE 1,20", totale: "1,20", contante + "1,20", ora: "08:01")
        let doppio = leggi("BAR SPORT", "CAFFE 1,20", totale: "1,20", contante + "1,20", ora: "08:01")
        assert(h.statoRaw == "" && dubbi(doppio) == [.doppione] && doppio.movimento == nil && leggi("BAR SPORT", "CAFFE 1,20", totale: "1,20", contante + "1,20", ora: "15:30").statoRaw == "")
        h.negozio = "Il mio bar"
        let terzo = leggi("BAR SPORT", "CAFFE 1,20", totale: "1,20", contante + "1,20", ora: "08:01")
        assert(dubbi(terzo) == [.doppione], "fotografato di nuovo dopo avergli cambiato nome")
        elimina(terzo, conSpesa: true, in: ctx)
        elimina(h, conSpesa: true, in: ctx)
        assert(doppio.statoRaw == "" && doppio.movimento != nil, "eliminato il primo, il secondo non è più un doppione")
        svuota()

        // il pagamento letto male (21,05 per 21,65) aspetterebbe un addebito che non arriva: resta in sospeso finché la banca non lo conferma
        let incerto = leggi("MARKET UNO", "CARNE 11,65\nPESCE 10,00", totale: "21,65", carta + "21,05")
        assert(dubbi(incerto) == [.pagato] && incerto.movimento == nil && ScontrinoInRevisione.rivedi(incerto, in: ctx).conCarta == 21.65)
        let conferma = banca(-21.65, "POS MARKET UNO")
        ricontrolla(in: ctx)
        assert(incerto.statoRaw == "" && incerto.movimento === conferma && movimenti().count == 1 && Contabilita.totali(movimenti()).spese == 21.65)
        // l'aveva già scritta a mano, con la carta o in contanti: lo scontrino si attacca a quella, che resta come l'ha scritta
        for contanti in [false, true] {
            let mia = Movimento(data: giorno.addingTimeInterval(18 * 3_600), importo: -17.35, tipo: .spesa, titolo: "Market Due", origine: .manuale, stato: .confermato)
            ctx.insert(mia)
            mia.conto = contanti ? DatiIniziali.contoContanti(in: ctx) : nil
            mia.categoria = Classificatore.categoria(nome: "Regali", in: ctx)
            let s = leggi("MARKET DUE", "VINO 17,35", totale: "17,35", (contanti ? contante : carta) + "17,35")
            assert(s.movimento === mia && mia.categoria?.nome == "Regali", "\(contanti) \(s.movimento?.titolo ?? "nessuno")")
            elimina(s, conSpesa: true, in: ctx)
            if mia.esiste { ctx.delete(mia) }
            try! ctx.save()
        }
        // l'utente ne ha uno in mano e intanto arriva l'addebito: resta una spesa sola. Se poi lo stacca lui, è una sua scelta
        let guardato = leggi("MARKET DUE", "VINO 31,65", totale: nil, carta + "31,65")
        var inMano = ScontrinoInRevisione.rivedi(guardato, in: ctx)
        inMano.totale = 31.65
        let intanto = banca(-31.65, "POS MARKET DUE")
        salva(inMano, in: guardato, daUtente: true, context: ctx)
        assert(guardato.movimento === intanto && movimenti().count == 2)
        inMano = .rivedi(guardato, in: ctx)
        inMano.pagamento = nil
        salva(inMano, in: guardato, daUtente: true, context: ctx)
        assert(guardato.movimento !== intanto && movimenti().count == 3)
        elimina(guardato, conSpesa: true, in: ctx)
        ctx.delete(intanto)
        try! ctx.save()
        // cambiando la categoria di tutto lo scontrino cambiano anche le righe che erano in quella vecchia; il prodotto no
        var regalo = ScontrinoInRevisione.rivedi(incerto, in: ctx)
        regalo.categoria = Classificatore.categoria(nome: "Regali", in: ctx)
        salva(regalo, in: incerto, daUtente: true, context: ctx)
        assert(Contabilita.spesePerCategoria(movimenti()).map(\.nome) == ["Regali"] && regole(.rigaScontrino) == 0 && prodotti() == ["Carne", "Pesce"])
        assert(try! ctx.fetch(FetchDescriptor<Prodotto>()).allSatisfy { DatiIniziali.è($0.categoria, "Spesa alimentare") })
        svuota()

        // lo scontrino di soli detersivi non cambia la categoria del supermercato
        _ = leggi("ESSELUNGA S.P.A.", "DET PIATTI 1,95\nCANDEGGINA 2,05", totale: "4,00", carta + "4,00")
        assert(regole(.descrizioneBanca) == 0 && DatiIniziali.è(banca(-31, "ESSELUNGA", quando: 3).categoria, "Spesa alimentare"))
        // un pedaggio non ha prodotti: il pagamento ripete il totale e basta. Senza data invece si chiede
        assert(leggi("AUTOSTRADE UNO", "CLASSE A", totale: "15,60", carta + "15,60").statoRaw == "" && dubbi(leggi("PARCHEGGIO DUE", "SOSTA", totale: "3,00")) == [.righe])
        assert(SalvataggioScansione.dubbi(ParserScontrino.analizza("BAR SPORT\nCAFFE 1,20\nTOTALE 1,20"), negozioLetto: true, doppione: false, oggi: Date()) == [.data])
        svuota()

        // buoni pasto: dal conto esce solo la parte pagata con la carta, ed è quella che la banca addebita
        let k = leggi("COOP", "PANE 5,00\nVINO 20,00", totale: "25,00", "TICKET 16,00\n" + carta + "9,00")
        assert(k.statoRaw == "" && k.totale == 25 && k.movimento?.importo == -9 && banca(-9, "POS COOP") === k.movimento && Contabilita.totali(movimenti()).spese == 9)
        assert(leggi("COOP", "PANE 5,00", totale: "5,00", "BUONI PASTO 5,00").movimento == nil && movimenti().count == 1)
        // metà in contanti: due movimenti da due conti, che fanno il totale
        let l = leggi("COOP", "PANE 5,00\nVINO 21,00", totale: "26,00", contante + "10,00\n" + carta + "16,00", quando: 3)
        assert(l.movimento?.importo == -16 && parteInContanti(di: l, in: ctx)?.importo == -10 && Contabilita.saldo(contanti) == -10 && Contabilita.totali(movimenti()).spese == 35)
        let rl = ScontrinoInRevisione.rivedi(l, in: ctx)
        assert(rl.parteInContanti == 10 && rl.altro == 0 && !rl.inContanti && rl.conCarta == 16, "\(rl.parteInContanti) \(rl.altro)")
        salva(rl, in: l, daUtente: true, context: ctx)
        assert(movimenti().count == 3 && Contabilita.totali(movimenti()).spese == 35, "salvare senza cambiare niente non cambia niente")
        svuota()

        // resi: riducono le spese, in qualunque ordine arrivi il riaccredito
        func reso(_ importo: String, quando: Int = 0) -> Scontrino { leggi("ZARA\nDOCUMENTO COMMERCIALE\nemesso per RESO MERCE", "MAGLIONE " + importo, totale: importo, carta + importo, quando: quando) }
        let m = reso("39,90")
        assert(m.totale == -39.9 && m.movimento?.importo == 39.9 && Contabilita.totali(movimenti()).spese == -39.9, "\(m.totale)")
        assert(banca(39.9, "ZARA RIMBORSO") === m.movimento && Contabilita.totali(movimenti()).spese == -39.9)
        assert(ScontrinoInRevisione.rivedi(m, in: ctx).reso && ScontrinoInRevisione.rivedi(m, in: ctx).totale == 39.9)
        let riaccredito = banca(25, "ACCREDITO XYZW", quando: 6)
        assert(riaccredito.tipo == .entrata && reso("25,00", quando: 5).movimento === riaccredito && riaccredito.tipo == .spesa && Contabilita.totali(movimenti()).entrate == 0, "riaccredito arrivato prima")
        svuota()

        // la banca è arrivata prima: con la carta l'addebito di quella cifra è quello, e l'app impara chi è
        let sumup = banca(-12.5, "SUMUP *ROSSI MARIO")
        assert(leggi("TRATTORIA DA GINO", "PRANZO 12,50", totale: "12,50", carta + "12,50").movimento === sumup && sumup.titolo == "Trattoria da Gino" && DatiIniziali.è(sumup.categoria, "Ristoranti e bar"), sumup.titolo)
        assert(banca(-3, "SUMUP *ROSSI MARIO", quando: 4).titolo == "Trattoria da Gino")
        // pagato con Apple Pay: il movimento c'è già dal momento del pagamento, lo scontrino gli si aggiunge e la banca lo conferma dopo
        let applePay = Movimento(data: giorno.aggiungendo(giorni: 9), importo: -14.3, tipo: .spesa, titolo: "Sushi Uno", origine: .applePay)
        ctx.insert(applePay)
        assert(leggi("SUSHI UNO", "MENU PRANZO 14,30", totale: "14,30", carta + "14,30", quando: 9).movimento === applePay && banca(-14.3, "POS SUSHI UNO", quando: 11) === applePay)
        Contabilita.elimina(applePay, in: ctx)
        // due addebiti uguali che non dicono niente: si collega il più vicino, ma si dice
        let uno = banca(-20, "SUMUP *VERDI", quando: 5), due = banca(-20, "SUMUP *NERI", quando: 8)
        let n = leggi("OSTERIA NUOVA", "CENA 20,00", totale: "20,00", carta + "20,00", quando: 5)
        assert(n.movimento === uno && n.statoRaw == Scontrino.daControllare && dubbi(n) == [.pagamento(due.titolo)] && due.scontrino == nil && Contabilita.totali(movimenti()).spese == 55.5, "\(dubbi(n))")
        // il pagamento non si legge: può essere stato in contanti, quindi non si collega e non si conta due volte
        let ignoto = banca(-33, "SUMUP *GIALLI", quando: 5), o = leggi("OSTERIA VECCHIA", "CENA 33,00", totale: "33,00", quando: 5)
        assert(o.movimento == nil && ignoto.scontrino == nil && dubbi(o) == [.pagamento(ignoto.titolo)], "\(dubbi(o))")
        svuota()

        // due scontrini uguali in attesa: l'addebito muto va al più vicino, ma non si impara di chi è
        let primo = leggi("OSTERIA NUOVA", "CENA 20,00", totale: "20,00", carta + "20,00"), secondo = leggi("PIZZERIA UNO", "CENA 20,00", totale: "20,00", carta + "20,00", quando: 1)
        assert(banca(-20, "SUMUP *VERDI", quando: 1) === secondo.movimento && regole(.descrizioneBanca) == 0 && banca(-20, "SUMUP *NERI", quando: 2) === primo.movimento && regole(.descrizioneBanca) == 1)
        svuota()

        // eliminando uno scontrino resta ciò che non è nato da lui: l'addebito della banca, il pagamento Apple Pay
        let vero = banca(-9.1, "PAGAMENTO POS LIDL"), storto = leggi("LIDL", "PANE 2,10\nVINO 3,00", totale: "9,10", carta + "9,10")
        assert(storto.movimento === vero && storto.statoRaw == Scontrino.daControllare)
        elimina(storto, conSpesa: true, in: ctx)
        assert(movimenti().count == 1 && Contabilita.totali(movimenti()).spese == 9.1, "eliminato un addebito vero")
        svuota()

        // la spesa eliminata dall'utente non torna rileggendo lo scontrino; una riga negativa resta negativa anche dopo averlo riaperto
        let prova = leggi("LIDL", "PANE 2,10", totale: "2,10", carta + "2,10")
        Contabilita.elimina(prova.movimento!, in: ctx)
        try! ctx.save()
        salva(ScontrinoInRevisione(ParserScontrino.analizza(prova.testoOCR), di: prova, in: ctx), in: prova, daUtente: true, context: ctx)
        assert(movimenti().isEmpty && prova.movimento == nil && prova.statoRaw == "")
        let conSegno = RigaScontrino(testo: "ACCONTO", quantita: 1, prezzoUnitario: -1, totale: -1, ordine: 1)
        ctx.insert(conSegno)
        conSegno.scontrino = prova
        prova.totale = 1.1
        salva(.rivedi(prova, in: ctx), in: prova, daUtente: true, context: ctx)
        assert(prova.righeOrdinate.map(\.totale) == [2.1, -1], "\(prova.righeOrdinate.map(\.totale))")
        svuota()

        // franchi: la valuta è quella dello scontrino, e si unisce all'addebito in franchi
        let ch = leggi("PANETTERIA", "PANE 8.50", totale: "CHF 8.50", carta + "8.50")
        assert(ch.valuta == "CHF" && ch.movimento?.importoOriginale == -8.5 && banca(-8.5, "KARTE PANETTERIA", conto: svizzero) === ch.movimento && ch.valuta == "CHF")
        svuota()
        // 9,50 € e 9,50 franchi sono due spese, anche se l'addebito è arrivato prima
        let franchi = banca(-9.5, "KARTE XYZW", conto: svizzero)
        assert(leggi("OSTERIA NUOVA", "CENA 9,50", totale: "9,50", carta + "9,50").movimento !== franchi && franchi.scontrino == nil)
        svuota()
        // pagato in franchi con la carta in euro: la cifra è un'altra ma il negozio è quello, in qualunque ordine arrivino
        let cambioPrima = UserDefaults.standard.double(forKey: "cambio.CHF")
        defer { UserDefaults.standard.set(cambioPrima, forKey: "cambio.CHF") }
        Portafoglio.salvaCambio("CHF", 1.07)
        let estero = leggi("PANETTERIA MUSTER", "BROT 9.50", totale: "CHF 9.50", carta + "9.50")
        assert(banca(-10.3, "PANETTERIA MUSTER BASEL", quando: 2) === estero.movimento && estero.valuta == "CHF" && estero.totale == 9.5 && Contabilita.totali(movimenti()).spese == 10.3)
        let arrivato = banca(-21.6, "GASTHOF KRONE", quando: 4)
        assert(leggi("GASTHOF KRONE", "ESSEN 20.00", totale: "CHF 20.00", carta + "20.00", quando: 3).movimento === arrivato && arrivato.scontrino?.valuta == "CHF" && Contabilita.totali(movimenti()).spese.centesimi == 31.9)
        svuota()

        // prodotti: a peso, scritti in modi diversi, corretti dall'utente
        let p1 = leggi("COOP", "BANANE 1,83\n0,735 kg x 2,49\nCAFFE LAVAZZA 250 G 3,49", totale: "5,32", carta + "5,32"), p2 = leggi("LIDL", "BANANE 1,99\nLAVAZZA CAFFE 0,25KG 3,59", totale: "5,58", carta + "5,58")
        assert(prodotti().count == 2 && p1.righeOrdinate[1].prodotto === p2.righeOrdinate[1].prodotto, "\(prodotti())")
        assert(p1.righeOrdinate[0].prodotto?.unita == "kg" && p2.righeOrdinate[0].prodotto == nil, "senza il peso non si confronta col prezzo al chilo")
        var r1 = ScontrinoInRevisione.rivedi(p1, in: ctx)
        assert(!r1.righe.contains(where: \.corretta))
        r1.righe[1].nomeProdotto = "Caffè Lavazza Oro 250 g"
        r1.righe[1].sottocategoria = "Bevande"
        salva(r1, in: p1, daUtente: true, context: ctx)
        try! ctx.save()
        assert(prodotti() == ["Banane", "Caffè Lavazza Oro 250 g"] && regole(.rigaScontrino) == 1 && p2.righeOrdinate[1].prodotto?.nome == "Caffè Lavazza Oro 250 g", "si impara solo la riga cambiata: \(prodotti()) \(regole(.rigaScontrino))")
        // un nome che esiste già unisce i due prodotti, e quello rimasto vuoto sparisce
        var r2 = ScontrinoInRevisione.rivedi(p2, in: ctx)
        r2.righe[0].nomeProdotto = "Banane mature"
        salva(r2, in: p2, daUtente: true, context: ctx)
        r2 = ScontrinoInRevisione.rivedi(p2, in: ctx)
        r2.righe[0].nomeProdotto = "Banane"
        salva(r2, in: p2, daUtente: true, context: ctx)
        try! ctx.save()
        assert(prodotti() == ["Banane", "Caffè Lavazza Oro 250 g"], "prodotti uniti: \(prodotti())")
        let p3 = leggi("COOP", "CAFFE LAVAZZA 250 G 3,69\nBANANE 1,83\n0,735 kg x 2,49", totale: "5,52", carta + "5,52", quando: 4)
        assert(p3.righeOrdinate[0].prodotto === p1.righeOrdinate[1].prodotto && p3.righeOrdinate[0].sottocategoria == "Bevande" && ScontrinoInRevisione(ParserScontrino.analizza(p3.testoOCR), di: p3, in: ctx).righe[0].imparata)
        elimina(p2, conSpesa: true, in: ctx)
        try! ctx.save()
        assert(prodotti() == ["Banane", "Caffè Lavazza Oro 250 g"], "prodotto rimasto senza acquisti: \(prodotti())")
        // uno scontrino da controllare non entra nella storia dei prezzi
        func acquisti() -> Int? { CalcoloInflazione.storia(di: p1.righeOrdinate[1].prodotto!.persistentModelID, in: ctx)?.acquisti.count }
        assert(acquisti() == 2)
        p3.statoRaw = Scontrino.daControllare
        assert(acquisti() == 1)
        // ciò che Apple Intelligence ha proposto al supermercato non vale al bar, dove la categoria è una sola
        Classificatore.impara(rigaScontrino: "CORNETTO XK", categoria: Classificatore.categoria(nome: "Spesa alimentare", in: ctx), nomeProdotto: nil, proposta: true, in: ctx)
        assert(leggi("BAR SPORT", "CORNETTO XK 1,50", totale: "1,50", contante + "1,50").righe[0].categoria == nil && DatiIniziali.è(leggi("COOP", "CORNETTO XK 1,80", totale: "1,80", carta + "1,80").righe[0].categoria, "Spesa alimentare"))
        svuota()
        for (a, b, uguali) in [("LATTE 99999999999999999999 L", "LATTE", false), ("Latte intero 1 l", "Latte intero 500 ml", false), ("Vino 0,75 l", "Vino 75 cl", true), ("Acqua 1,5 l", "Acqua 5 l", false), ("Spaghetti n.5 500 g", "SPAGHETTI N5 500G", true), ("Succo di pera 1 l", "Succo di mela 1 l", false),
                               ("Yogurt 2x125 g", "Yogurt 125 g", false), ("Pizza al tonno", "Tonno per pizza", true)] {
            assert((chiaveProdotto(a) == chiaveProdotto(b)) == uguali, "«\(a)» e «\(b)»: \(chiaveProdotto(a)) \(chiaveProdotto(b))")
        }
        print("SalvataggioScansione.autoverifica OK")
    }
    #endif
}
