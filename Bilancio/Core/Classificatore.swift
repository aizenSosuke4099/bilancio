import Foundation
import SwiftData

/// Proposta di classificazione per un movimento bancario.
struct Suggerimento {
    var tipo: TipoMovimento
    var categoria: Categoria?
    var sottocategoria: String = ""
    /// Nome pulito del negozio o della controparte.
    var titolo: String
    /// Identità dell'esercente (`Classificatore.chiave`): le correzioni dell'utente valgono per tutti i movimenti con questa chiave.
    var chiave: String = ""
    var fonte: FonteClassificazione
    /// L'altra metà sono i Contanti: un prelievo, o un versamento allo sportello.
    var conContanti: Bool = false
    /// Il saldo mensile di una carta che è tra i conti dell'app: giroconto solo se c'è il suo estratto (`Abbinamento.pagaCarta`).
    var pagamentoCarta: Bool = false
    /// Scelto dall'utente o certo (IBAN di un conto proprio): l'abbinamento dei giroconti non lo cambia.
    var certo: Bool { fonte == .utente || fonte == .regola || fonte == .iban }
}

/// Ciò che serve per classificare, letto dal database una volta sola: con migliaia di movimenti una ricerca per ciascuno
/// bloccherebbe l'app.
final class Schedario {
    private var categorie: [String: Categoria] = [:]
    private(set) var regole: [String: RegolaAppresa] = [:]
    /// IBAN dei conti propri → conto.
    private var contiPropri: [String: Conto] = [:]
    /// Parole dei nomi degli intestatari ("mario", "rossi"), un insieme per conto.
    private var intestatari: [Set<String>] = []
    /// Conti attivi con ciò che li distingue in una descrizione: marchi dell'archivio ("Hype") e parole del nome ("oro").
    private var nominabili: [(conto: Conto, marchi: [ArchivioEsercenti.Voce], parole: Set<String>)] = []
    var carte: [Conto] { nominabili.map(\.conto).filter { $0.tipo == .carta } }
    /// Una carta estinta può avere ancora l'addebito dell'ultimo estratto.
    private var chiuse: [(conto: Conto, marchi: [ArchivioEsercenti.Voce])] = []
    var carteArchiviate: [Conto] { chiuse.map(\.conto) }
    func carteArchiviate(di e: ArchivioEsercenti.Voce) -> [Conto] { chiuse.filter { $0.marchi.contains { $0.nome == e.nome } }.map(\.conto) }
    /// Parole che nel nome di un conto non distinguono niente.
    private static let generiche: Set<String> = ["conto", "corrente", "carta", "carte", "credito", "debito", "banca", "bank", "card", "online", "digitale", "spa", "italia",
                                                 "mastercard", "visa", "deposito", "risparmio", "risparmi", "account", "del", "della", "per"]

    private let context: ModelContext
    /// Una descrizione di ogni negozio già visto, per chiave, divisi per come cominciano: due nomi dello stesso negozio cominciano uguali.
    /// Si leggono solo quando ne arriva uno nuovo col nome lungo: tutti insieme, con qualche anno di movimenti, costano mezzo secondo.
    private var negozi: [String: [String: String]] = [:]
    private var riconosciuti: [String: Movimento]?

    init(_ context: ModelContext) {
        self.context = context
        leggiCategorie()
        let ambito = AmbitoRegola.descrizioneBanca.rawValue
        for r in (try? context.fetch(FetchDescriptor<RegolaAppresa>(predicate: #Predicate { $0.ambitoRaw == ambito }))) ?? [] { regole[r.chiave] = r }
        for c in (try? context.fetch(FetchDescriptor<Conto>())) ?? [] {
            if let i = c.iban.map(Classificatore.ibanPulito), Classificatore.èIBAN(i) { contiPropri[i] = c }
            let nome = Classificatore.parole(c.intestatario).filter { $0.count > 1 }
            if nome.count >= 2 { intestatari.append(nome) }
            guard c.tipo != .contanti else { continue }
            let testi = [c.nome, c.istituto].map { Classificatore.normalizza($0).split(separator: " ").map(String.init) }.filter { !$0.isEmpty }, marchi = testi.compactMap { ArchivioEsercenti.marchio(nome: $0, testo: $0) }
            if c.archiviato { if c.tipo == .carta { chiuse.append((c, marchi)) }; continue }
            nominabili.append((c, marchi, Set(testi.joined()).subtracting(Self.generiche).filter { $0.count >= 3 }))
        }
    }

    /// Il conto proprio dall'altra parte, se lo dice l'IBAN dato dalla banca. Uno scritto nella causale non vale: lo può scrivere chiunque;
    /// se è vero, sull'altro conto arriva la metà opposta e l'abbinamento la trova.
    func contoProprio(_ d: DatiMovimento, diversoDa mio: Conto?) -> Conto? {
        guard let c = d.iban.flatMap({ contiPropri[Classificatore.ibanPulito($0)] }), c !== mio else { return nil }
        return c
    }

    /// Il conto dell'app di cui parla una descrizione che da sola non prova nulla ("RICARICA HYPE", "TRASFERIMENTO CONTO DEPOSITO").
    func conto(nominatoIn l: LetturaMovimento, marchio: ArchivioEsercenti.Voce?, diversoDa mio: Conto?) -> Conto? {
        let altri = nominabili.filter { $0.conto !== mio }
        if let m = marchio, m.tipo == .giroconto, let c = altri.first(where: { $0.marchi.contains { $0.nome == m.nome } }) { return c.conto }
        let testo = Set(l.testo + l.base)
        return altri.first { !$0.parole.isDisjoint(with: testo) }?.conto
            ?? (testo.isDisjoint(with: ["deposito", "risparmio", "risparmi", "savings", "sparkonto"]) ? nil : altri.first { $0.conto.tipo == .remunerato }?.conto)
    }

    /// Di quale conto può essere una carta di Wallet, dal suo nome: stessa banca, o una parola in comune. `certo`: ce n'è uno solo, e il nome
    /// non fa pensare a un'altra carta della stessa banca.
    func conti(dellaCarta nome: String) -> (conti: [Conto], certo: Bool) {
        let tutte = Classificatore.normalizza(nome).split(separator: " ").map(String.init), sue = Set(tutte).subtracting(Self.generiche).subtracting(["debit", "credit"])
        let marchio = ArchivioEsercenti.marchio(nome: tutte, testo: tutte)?.nome
        let trovati = nominabili.filter { n in !n.parole.isDisjoint(with: sue) || (marchio != nil && n.marchi.contains { $0.nome == marchio }) }
        let certo = trovati.count == 1 && (trovati[0].conto.tipo == .carta || (sue.isSubset(of: trovati[0].parole) && Set(tutte).isDisjoint(with: ["credit", "credito"])))
        return (trovati.map(\.conto), certo)
    }

    /// Il marchio è quello di un altro conto dell'app: con un broker, i soldi sono passati di là e non sono ancora investiti.
    func èUnMioConto(_ m: ArchivioEsercenti.Voce, diversoDa mio: Conto?) -> Bool { nominabili.contains { $0.conto !== mio && $0.marchi.contains { $0.nome == m.nome } } }

    func haAltriConti(oltre mio: Conto?) -> Bool { nominabili.contains { $0.conto !== mio } }

    /// La carta di cui un addebito è il saldo mensile: quella dell'emittente nominato; se la descrizione dice solo "carta di credito",
    /// o un emittente che l'app non sa abbinare, quando ce n'è una sola possibile.
    func carta(pagataDa l: LetturaMovimento, emittente: ArchivioEsercenti.Voce?, diversaDa mio: Conto?) -> Conto? {
        let carte = nominabili.filter { $0.conto.tipo == .carta && $0.conto !== mio }
        if let e = emittente, let c = carte.first(where: { $0.marchi.contains { $0.nome == e.nome } }) { return c.conto }
        let testo = Set(l.testo + l.base)
        if let c = carte.first(where: { !$0.parole.isDisjoint(with: testo) }) { return c.conto }
        // quella archiviata non è un'altra
        if let e = emittente, !carteArchiviate(di: e).isEmpty { return nil }
        let possibili = emittente == nil ? carte : carte.filter { !$0.marchi.contains(where: \.emittente) }
        return possibili.count == 1 ? possibili[0].conto : nil
    }

    /// La controparte ha lo stesso nome e cognome dell'intestatario di uno dei conti, in qualunque ordine e senza altre parole.
    /// Un nome non è una prova come l'IBAN: per questo vale solo dopo le regole dell'utente.
    func èIntestatario(_ controparte: String) -> Bool {
        let parole = Classificatore.parole(controparte).filter { $0.count > 1 }
        return intestatari.contains(parole)
    }

    /// Il bonifico è verso (o da) una banca in cui l'utente ha un conto: è la ricarica di quel conto.
    func èUnaMiaBanca(_ controparte: [String], diversaDa mio: Conto?) -> Bool {
        let parole = Set(controparte).subtracting(Self.generiche)
        return !parole.isEmpty && nominabili.contains { $0.conto !== mio && parole.isSubset(of: $0.parole) }
    }

    func ricorda(_ r: RegolaAppresa?) { if let r { regole[r.chiave] = r } }

    /// "Osteria del Gatto Ne" e "Osteria del Gatto Nero" sono lo stesso posto: ogni banca ha un campo lungo diverso e taglia a metà parola.
    /// Vale l'identità di quello già visto, col nome più lungo dei due.
    func stessoNegozio(_ l: LetturaMovimento, _ descrizione: String) -> (chiave: String, titolo: String) {
        let nome = l.nome, k = Classificatore.chiave(nome), inizio = String(k.prefix(15))
        guard nome.count > 17 else { return (k, nome) }
        let visti = negozi[inizio] ?? {
            var d = FetchDescriptor<Movimento>(predicate: #Predicate { $0.chiave.starts(with: inizio) })
            d.propertiesToFetch = [\.chiave, \.descrizioneOriginale]
            return Dictionary(((try? context.fetch(d)) ?? []).map { ($0.chiave, $0.descrizioneOriginale) }, uniquingKeysWith: { a, _ in a })
        }()
        negozi[inizio] = visti
        guard visti[k] == nil else { return (k, nome) }
        let simili = visti.filter { $0.key.count > 14 && ($0.key.hasPrefix(k) || k.hasPrefix($0.key)) }.compactMap { k, d in
            let altro = LetturaMovimento(DatiMovimento(descrizione: d, importo: -1))
            return Rumore.tagliato(altro, l) ? (chiave: k, titolo: altro.nome) : nil
        }
        guard simili.count == 1 else { negozi[inizio]![k] = descrizione; return (k, nome) }
        return (simili[0].chiave, simili[0].titolo.count > nome.count ? simili[0].titolo : nome)
    }

    /// Una spesa in quel negozio di cui la banca aveva detto il codice merceologico.
    func giàRiconosciuto(_ chiave: String) -> Movimento? {
        let mcc = FonteClassificazione.mcc.rawValue
        let noti = riconosciuti ?? Dictionary(((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.fonteRaw == mcc && $0.chiave != "" }))) ?? []).filter { $0.tipo == .spesa }.map { ($0.chiave, $0) }, uniquingKeysWith: { a, _ in a })
        riconosciuti = noti
        return noti[chiave].flatMap { $0.esiste ? $0 : nil }
    }

    private func leggiCategorie() {
        let tutte = (try? context.fetch(FetchDescriptor<Categoria>())) ?? []
        for nome in DatiIniziali.categorieSpesa.map(\.0) + DatiIniziali.categorieEntrata.map(\.0) { categorie[nome] = tutte.first { DatiIniziali.è($0, nome) } }
    }

    /// Categoria dal nome italiano delle tabelle.
    func categoria(_ nome: String?) -> Categoria? {
        guard let nome, let c = categorie[nome] else { return nil }
        if !c.esiste { leggiCategorie() }   // eliminata mentre arrivava lo storico: vale quella che ne ha preso il posto
        return categorie[nome]
    }
}

/// Classifica movimenti e righe di scontrino. Prima ciò che ha deciso l'utente, poi l'archivio degli esercenti.
enum Classificatore {

    // MARK: Normalizzazione

    /// minuscolo, senza accenti né punteggiatura, spazi singoli.
    static func normalizza(_ s: String) -> String {
        // quasi tutto ciò che scrive una banca è ASCII, e lì basta guardare i byte: è la funzione più chiamata quando arrivano migliaia di movimenti
        if s.utf8.allSatisfy({ $0 < 128 }) {
            var r: [UInt8] = []
            r.reserveCapacity(s.utf8.count)
            for b in s.utf8 {
                if (48...57).contains(b) || (97...122).contains(b) { r.append(b) } else if (65...90).contains(b) { r.append(b + 32) } else if let u = r.last, u != 32 { r.append(32) }
            }
            if r.last == 32 { r.removeLast() }
            return String(decoding: r, as: UTF8.self)
        }
        let base = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: localeIT).lowercased()
        let pulito = base.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(pulito).split(separator: " ").joined(separator: " ")
    }

    /// Identità di un esercente: il nome senza spazi, perché le banche lo scrivono attaccato o staccato.
    static func chiave(_ nome: String) -> String { normalizza(nome).replacingOccurrences(of: " ", with: "") }

    static func parole(_ s: String?) -> Set<String> { Set(normalizza(s ?? "").split(separator: " ").map(String.init)) }

    static func ibanPulito(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }

    /// Un IBAN, non il numero mascherato di una carta ("XXXXXXXXXXXX1234"), che compare in ogni suo acquisto.
    static func èIBAN(_ pulito: String) -> Bool { pulito.wholeMatch(of: #/[A-Z]{2}\d{2}[A-Z0-9]{11,30}/#) != nil }

    /// Con le cifre di controllo giuste (ISO 7064): un numero letto male, o un codice qualunque, non passa.
    static func ibanValido(_ pulito: String) -> Bool {
        let cifre = (pulito.dropFirst(4) + pulito.prefix(4)).compactMap { Int(String($0), radix: 36) }
        return èIBAN(pulito) && cifre.count == pulito.count && cifre.reduce(0) { ($0 * ($1 > 9 ? 100 : 10) + $1) % 97 } == 1
    }

    /// Chiave per una riga di scontrino: tiene le cifre (formati come "1l", "500g").
    static func chiaveRiga(_ s: String) -> String { normalizza(s) }

    // MARK: Regole imparate

    static func regola(chiave: String, ambito: AmbitoRegola, in context: ModelContext) -> RegolaAppresa? {
        guard !chiave.isEmpty else { return nil }
        let a = ambito.rawValue
        var d = FetchDescriptor<RegolaAppresa>(predicate: #Predicate { $0.chiave == chiave && $0.ambitoRaw == a })
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    /// Categoria iniziale dal nome italiano (anche rinominata), o qualunque categoria dal suo nome.
    static func categoria(nome: String, in context: ModelContext) -> Categoria? {
        let tradotto = DatiIniziali.localizzato(nome)
        var d = FetchDescriptor<Categoria>(predicate: #Predicate { $0.chiave == nome || $0.nome == nome || $0.nome == tradotto })
        d.fetchLimit = 1
        if let c = try? context.fetch(d).first { return c }
        return (try? context.fetch(FetchDescriptor<Categoria>()))?.first { DatiIniziali.è($0, nome) }   // eliminata: quella che ne ha preso il posto
    }

    /// Ricorda la scelta dell'utente per un esercente e la applica ai suoi movimenti già presenti, tranne quelli che
    /// l'utente ha classificato uno per uno. Restituisce quanti ne ha cambiati.
    /// `proposta`: viene da Apple Intelligence, non dall'utente.
    @discardableResult
    static func impara(chiave: String, tipo: TipoMovimento, categoria: Categoria?, sottocategoria: String, titolo: String,
                       proposta: Bool = false, in context: ModelContext) -> Int {
        guard !chiave.isEmpty else { return 0 }
        let r = regola(chiave: chiave, ambito: .descrizioneBanca, in: context) ?? {
            let nuova = RegolaAppresa(chiave: chiave, ambito: .descrizioneBanca)
            context.insert(nuova)
            return nuova
        }()
        r.tipoRaw = tipo.rawValue
        r.categoria = categoria
        r.sottocategoria = sottocategoria
        r.titolo = titolo
        r.proposta = proposta
        r.utilizzi += 1
        r.aggiornataIl = Date()

        var cambiati = 0
        for m in (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.chiave == chiave }))) ?? []
        // un rimborso collegato resta com'è; una spesa coperta dallo stesso bonifico di altre (`rimborsoDi` anche lei) si corregge
        where m.fonte != .utente && m.fonte != .iban && (m.rimborsoDi == nil || m.importo < 0) && valeIlSegno(tipo, m.importo) {
            guard m.tipo != tipo || m.categoria?.persistentModelID != categoria?.persistentModelID
                    || m.sottocategoria != sottocategoria || m.titolo != titolo else { continue }
            m.tipo = tipo
            m.categoria = categoria
            m.sottocategoria = sottocategoria
            m.titolo = titolo
            m.fonte = proposta ? .ia : .regola
            Abbinamento.sistema(m, in: context)
            cambiati += 1
        }
        return cambiati
    }

    /// "Bonifico da Mario" imparato come entrata non vale per "Bonifico a Mario".
    private static func valeIlSegno(_ tipo: TipoMovimento, _ importo: Double) -> Bool { !(tipo == .entrata && importo < 0) }

    /// Ricorda la scelta dell'utente per una riga di scontrino. `proposta`: viene da Apple Intelligence, e non tocca le scelte dell'utente.
    static func impara(rigaScontrino: String, categoria: Categoria?, sottocategoria: String = "", nomeProdotto: String?, proposta: Bool = false, in context: ModelContext) {
        let chiave = chiaveRiga(rigaScontrino)
        guard !chiave.isEmpty else { return }
        let r = regola(chiave: chiave, ambito: .rigaScontrino, in: context) ?? {
            let nuova = RegolaAppresa(chiave: chiave, ambito: .rigaScontrino)
            context.insert(nuova)
            return nuova
        }()
        if proposta, !r.proposta, r.utilizzi > 0 { return }
        r.categoria = categoria
        r.sottocategoria = sottocategoria
        r.nomeProdotto = nomeProdotto
        r.proposta = proposta
        r.utilizzi += 1
        r.aggiornataIl = Date()
    }

    // MARK: Movimenti

    /// Per un movimento solo. Per molti di fila usare `suggerisci(_:con:su:)` con lo stesso `Schedario`.
    static func suggerisciBanca(descrizione: String, importo: Double, in context: ModelContext) -> Suggerimento {
        suggerisci(DatiMovimento(descrizione: descrizione, importo: importo), con: Schedario(context))
    }

    /// Nell'ordine: conto proprio, regola dell'utente, operazione detta dalla banca ("stipendio", "canone", prelievo), marchio, tipo di
    /// esercente (MCC o dicitura dell'estratto), parola di mestiere, indizi della banca. Se nessuno lo riconosce resta il segno.
    /// `mio`: il conto su cui è il movimento.
    static func suggerisci(_ d: DatiMovimento, con s: Schedario, su mio: Conto? = nil) -> Suggerimento {
        let l = LetturaMovimento(d)
        let entra = d.importo > 0
        // un broker che manda solo data e importo paga gli interessi il primo del mese. Che cosa sono gli altri movimenti lo dice il suo file (`FileBroker`)
        if entra, d.muto, let mio, Portafoglio.èBroker(mio), let g = d.data, g.giorno == 1, d.importo < max(1, Contabilita.saldo(mio) * 0.005) {
            return Suggerimento(tipo: .entrata, categoria: s.categoria("Interessi e dividendi"), sottocategoria: "Interessi", titolo: DatiIniziali.localizzato("Interessi"), fonte: .banca)
        }
        // "RIMBORSO ZARA", "STORNO POS KROMAX": il negozio è quello dell'acquisto, e i soldi riducono quella spesa
        let senzaRimborso = entra ? Array(l.parole.drop { ["rimborso", "storno", "refund", "reso", "riaccredito", "annullamento"].contains($0) }) : l.parole
        let operazione = ArchivioEsercenti.operazione(codice: d.codiceOperazione, nome: l.parole, testo: l.testo, importo: d.importo, decisive: true)
        // chi si chiama come un marchio resta una persona, e il dividendo di Enel non è la bolletta di Enel
        let marchio = l.nomeProprio || operazione?.voce?.categoria == "Interessi e dividendi" ? nil
            : ArchivioEsercenti.marchio(nome: senzaRimborso.isEmpty ? l.parole : senzaRimborso, testo: l.base, bonifico: l.bonifico)
        let nome = marchio.flatMap { $0.nome.isEmpty ? nil : $0.nome } ?? l.nome
        // la banca non dice niente, o di un bonifico solo i suoi codici
        let muto = l.bonifico ? String(localized: "Bonifico") : d.descrizione.contains(where: \.isLetter) ? d.descrizione.trimmingCharacters(in: .whitespaces) : entra ? String(localized: "Accredito") : String(localized: "Addebito")
        let (suaChiave, titolo) = nome.isEmpty || (l.bonifico && marchio == nil && Rumore.soloServizio(l.parole)) ? (chiave(d.descrizione), muto)
            : marchio?.nome == nome || l.bonifico || l.app ? (chiave(nome), nome) : s.stessoNegozio(l, d.descrizione)

        func esito(_ tipo: TipoMovimento, _ categoria: String?, _ sotto: String, _ fonte: FonteClassificazione, titolo t: String? = nil) -> Suggerimento {
            Suggerimento(tipo: tipo, categoria: s.categoria(categoria), sottocategoria: categoria == nil ? "" : sotto, titolo: t ?? titolo, chiave: t.map(chiave) ?? suaChiave, fonte: fonte)
        }
        func esito(_ v: ArchivioEsercenti.Voce, _ fonte: FonteClassificazione, titolo: String? = nil) -> Suggerimento { esito(v.tipo, v.categoria, v.sottocategoria, fonte, titolo: titolo) }

        if let proprio = s.contoProprio(d, diversoDa: mio) {
            return esito(.giroconto, nil, "", .iban, titolo: entra ? String(localized: "Da \(proprio.nome)") : String(localized: "Verso \(proprio.nome)"))
        }
        let contanti = operazione?.voce?.tipo == .giroconto && (operazione!.nome.hasPrefix("Prelievo") || operazione!.nome.hasPrefix("Versamento di contanti"))
        // un'operazione della banca ha per nome sé stessa ("Prelievo di contanti", "Canone", la commissione su un acquisto); uno stipendio tiene
        // il nome di chi paga
        let conNome = operazione?.voce.map { v in
            !contanti && v.categoria != "Commissioni bancarie" && (marchio != nil || (v.tipo == .investimento ? !ArchivioEsercenti.èSoloFrase(l.parole) : (v.tipo == .entrata || l.bonifico) && !èFrase(l.parole)) && !l.parole.isEmpty)
        } ?? true
        let acquisto = chiave(senzaRimborso.joined(separator: " "))
        let identita = senzaRimborso.count < l.parole.count && s.regole[acquisto] != nil ? acquisto : conNome ? suaChiave : chiave(operazione!.nome)
        if let r = s.regole[identita], let tipo = r.tipoRaw.flatMap(TipoMovimento.init(rawValue:)), valeIlSegno(tipo, d.importo) {
            return Suggerimento(tipo: tipo, categoria: r.categoria, sottocategoria: r.sottocategoria, titolo: r.titolo ?? titolo, chiave: identita, fonte: r.proposta ? .ia : .regola,
                                conContanti: tipo == .giroconto && contanti)
        }

        // Il saldo mensile di una carta: lo dice la frase della banca o il nome di chi la emette. Se la carta non è nell'app quei soldi sono
        // spesi davvero, e senza il suo estratto è l'unica traccia: resta una spesa.
        if entra || mio?.tipo != .carta, operazione?.saldoCarta == true || (operazione == nil && marchio?.emittente == true) {
            let nome = conNome ? titolo : DatiIniziali.localizzato(operazione!.nome)
            if entra { return mio == nil || mio?.tipo == .carta ? esito(.giroconto, nil, "", .banca, titolo: nome) : esito(.entrata, "Altre entrate", "", .segno, titolo: nome) }
            var e = s.carta(pagataDa: l, emittente: marchio?.emittente == true ? marchio : nil, diversaDa: mio) != nil
                ? esito(.giroconto, nil, "", .banca, titolo: nome) : esito(.spesa, "Altro", "", .segno, titolo: nome)
            e.chiave = identita
            e.pagamentoCarta = e.tipo == .giroconto
            return e
        }
        /// Una frase o un nome di banca non provano un giroconto: serve che l'altro conto sia nell'app. Una ricarica che arriva ("Top-Up by
        /// *4471") l'ha pagata una carta dell'utente, ma non dice di che banca: basta che un altro conto ci sia.
        func trovato(_ o: ArchivioEsercenti.Operazione? = nil) -> Bool {
            s.conto(nominatoIn: l, marchio: marchio, diversoDa: mio) != nil || (entra && o?.nome == "Ricarica" && s.haAltriConti(oltre: mio))
        }
        if let o = operazione, let v = o.voce, !o.verifica || trovato(o) {
            var e = esito(v, .banca, titolo: conNome ? nil : DatiIniziali.localizzato(o.nome))
            e.chiave = identita
            e.conContanti = contanti
            return e
        }
        if l.bonifico || l.app, s.èIntestatario(d.controparte ?? l.parole.joined(separator: " ")) || s.èUnaMiaBanca(l.parole, diversaDa: mio) { return esito(.giroconto, nil, "", .banca) }
        // un bonifico in entrata da un'azienda è un guadagno, a meno che dica di essere un rimborso: allora riduce quella spesa
        let testo = l.testo.joined(separator: " ")
        let rimborso = contiene(testo, ["rimborso", "rimborsi", "storno", "conguaglio", "refund", "nota di credito", "riaccredito"])
        // su una carta di credito entrano solo il pagamento del debito e i resi dei negozi
        if entra, mio?.tipo == .carta, marchio == nil, !rimborso, !contiene(testo, ["pos", "presso"]), contiene(testo, ["pagamento", "versamento", "addebito", "bonifico", "einzahlung", "zahlung", "lastschrift", "payment"]) {
            return esito(.giroconto, nil, "", .banca, titolo: DatiIniziali.localizzato("Saldo della carta di credito"))
        }
        func vale(_ v: ArchivioEsercenti.Voce) -> Bool {
            if v.tipo == .giroconto { return trovato() }
            return !(l.bonifico && entra && v.tipo == .spesa && !(rimborso && !v.nome.isEmpty)) && !(v.tipo == .entrata && !entra)
        }
        // i soldi di una persona non sono mai il reso di un negozio: "rimborso", un mestiere nella causale ("pizza") o un'app dicono che paga la sua parte
        if entra, l.persona, marchio == nil {
            if let v = ArchivioEsercenti.operazione(codice: nil, nome: l.parole, testo: l.testo, importo: d.importo, decisive: false)?.voce, v.tipo == .entrata, v.categoria != nil, v.sottocategoria != "Rimborsi da negozi" { return esito(v, .banca) }
            if rimborso || l.app || ArchivioEsercenti.mestiere(nome: [], testo: l.testo) != nil { return esito(.entrata, "Rimborsi", "Rimborsi da persone", .banca) }
        }
        if let m = marchio, m.tipo == .investimento, s.èUnMioConto(m, diversoDa: mio) { return esito(.giroconto, nil, "", .banca) }
        if entra, marchio?.sottocategoria == "Usato" { return esito(.entrata, "Altre entrate", "Vendite", .archivio) }
        if entra, marchio?.categoria == "Tasse e imposte" { return esito(.entrata, "Rimborsi", "Rimborsi fiscali", .archivio) }
        if let v = marchio, vale(v), v.categoria != "Altro" || !v.sottocategoria.isEmpty {
            // "GENERALI … POLIZZA CASA": lo stesso marchio fa più cose, l'espressione precisa dice quale
            if v.tipo == .spesa, let m = ArchivioEsercenti.mestierePreciso(l.testo), m.categoria == v.categoria || v.sottocategoria.hasPrefix("Assicurazione") || m.sottocategoria == "Ricarica elettrica" {
                return esito(m, .archivio)
            }
            return esito(v, .archivio)
        }
        if let v = ArchivioEsercenti.perMCC(d.mcc) ?? d.mestiere.flatMap({ m in
            let p = normalizza(m).split(separator: " ").map(String.init)
            return ArchivioEsercenti.mestiere(nome: p, testo: p)
        }), vale(v) {
            // il codice dice "locale" o "alimentari", il nome comincia con "bar" o "pasticceria": è più preciso. Non per chi fa più cose: in albergo si
            // può anche solo mangiare, un garage può essere un'officina, "dott." non dice che dottore
            if let m = ArchivioEsercenti.mestiereInTesta(l.parole), !["Viaggi", "Trasporti", "Salute", "Tasse e imposte"].contains(m.categoria), v.categoria != "Viaggi" { return esito(m, .mcc) }
            if let m = ArchivioEsercenti.mestiere(nome: l.parole, testo: l.parole), m.categoria == v.categoria, !m.sottocategoria.isEmpty { return esito(m, .mcc) }
            return esito(v, .mcc)
        }
        if marchio?.tipo != .giroconto, let v = ArchivioEsercenti.mestiere(nome: l.bonifico ? l.base : l.parole, testo: l.bonifico ? l.testo : l.base, causale: l.bonifico), vale(v) { return esito(v, .parole) }
        if let o = ArchivioEsercenti.operazione(codice: d.codiceOperazione, nome: l.parole, testo: l.testo, importo: d.importo, decisive: false), let v = o.voce,
           v.categoria != nil || v.tipo == .investimento || (v.tipo == .giroconto && (!o.verifica || trovato(o))) { return esito(v, .banca) }
        if marchio?.categoria == "Altro" { return esito(.spesa, "Altro", "", .archivio) }   // esercente noto, categoria no (rate, prestiti)
        if !entra, !l.bonifico, !l.app, let gemello = s.giàRiconosciuto(suaChiave) {   // un'altra banca di quel negozio dava il codice merceologico
            return Suggerimento(tipo: .spesa, categoria: gemello.categoria, sottocategoria: gemello.sottocategoria, titolo: titolo, chiave: suaChiave, fonte: .mcc)
        }
        return entra && mio?.tipo != .carta ? esito(.entrata, "Altre entrate", "", .segno) : esito(.spesa, "Altro", "", .segno)
    }

    /// Classifica di nuovo un movimento salvato, come se arrivasse adesso: la banca ha aggiunto dati, o non è più metà di un giroconto.
    @discardableResult
    static func riclassifica(_ m: Movimento, con s: Schedario) -> Suggerimento {
        let r = suggerisci(DatiMovimento(m), con: s, su: m.conto)
        m.tipo = r.tipo
        m.categoria = r.categoria
        m.sottocategoria = r.sottocategoria
        m.titolo = r.titolo
        m.chiave = r.chiave
        m.fonte = r.fonte
        return r
    }

    /// I movimenti che nessuno aveva riconosciuto, riletti quando l'app ne sa di più: c'è un conto nuovo (il pagamento «presso» quella banca era una
    /// ricarica), o una versione nuova con archivi più completi. Ciò che era riconosciuto, corretto o già collegato ad altro resta com'è.
    @discardableResult
    static func rileggiIncerti(in context: ModelContext, versione: String = Bundle.main.infoDictionary?["BilancioCommit"] as? String ?? "") -> Int {
        let conti = ((try? context.fetch(FetchDescriptor<Conto>())) ?? []).filter { !$0.archiviato }.map { [$0.nome, $0.istituto, $0.iban ?? "", $0.tipoRaw].joined(separator: "|") }.sorted()
        let firma = ParserEstratto.impronta(([versione] + conti).joined(separator: "\n")), segno = FonteClassificazione.segno.rawValue
        guard firma != UserDefaults.standard.string(forKey: "rilettura.firma") else { return 0 }
        let incerti = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.fonteRaw == segno && $0.idEsterno != nil && $0.coppia == "" }, sortBy: [SortDescriptor(\.data)]))) ?? [])
            .filter { $0.daRiconoscere && $0.scontrino == nil && $0.rimborsoDi == nil && $0.rimborsi.isEmpty && $0.quotaAltri == nil && $0.voceFiscale.isEmpty }
        var s = Schedario(context), cambiati = 0
        // al secondo giro i negozi che al primo ha riconosciuto un'altra banca
        for giro in 1...2 {
            if giro == 2 { s = Schedario(context) }
            for m in incerti where m.coppia.isEmpty && m.daRiconoscere {   // può averlo appena preso l'altra metà
                let prima = [m.tipoRaw, m.titolo, m.categoria?.nome ?? "", m.sottocategoria]
                Abbinamento.cercaMeta(di: m, riclassifica(m, con: s), con: s, in: context)
                if prima != [m.tipoRaw, m.titolo, m.categoria?.nome ?? "", m.sottocategoria] { cambiati += 1 }
            }
        }
        // il broker a cui andavano quei soldi adesso è un conto dell'app: non sono investiti finché lui non dice che cosa ha comprato
        let investimento = TipoMovimento.investimento.rawValue, archivio = FonteClassificazione.archivio.rawValue
        for m in (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.tipoRaw == investimento && $0.fonteRaw == archivio && $0.idEsterno != nil && $0.coppia == "" }, sortBy: [SortDescriptor(\.data)]))) ?? []
        where suggerisci(DatiMovimento(m), con: s, su: m.conto).tipo == .giroconto {
            for op in Array(m.operazioni) { context.delete(op) }
            Abbinamento.cercaMeta(di: m, riclassifica(m, con: s), con: s, in: context)
            cambiati += 1
        }
        UserDefaults.standard.set(firma, forKey: "rilettura.firma")
        return cambiati
    }

    /// La prima versione dell'app salvava il testo della banca, un nome grezzo ("Bar Centrale Lodi") e regole legate alle prime parole di quel testo:
    /// senza rileggerli lo stesso bar avrebbe un nome prima dell'aggiornamento e uno dopo. Ciò che l'utente aveva corretto resta, e vale anche per i
    /// prossimi; il tipo non cambia mai, perché sposterebbe totali già visti. Vale anche per una copia di allora ripristinata oggi; poi non trova più niente.
    static func rileggiVecchi(in context: ModelContext) {
        let vecchi = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.chiave == "" && $0.fonteRaw == "" && $0.descrizioneOriginale != "" }))) ?? [])
            .filter { $0.idEsterno != nil || $0.scontrino != nil }   // l'altra metà di un prelievo ha il testo della banca, ma non è un negozio
        guard !vecchi.isEmpty else { return }
        let schedario = Schedario(context), regole = schedario.regole
        let letti = vecchi.map { m in (m: m, regola: m.scontrino == nil ? regole[paroleDiPrima(m.descrizioneOriginale).joined(separator: " ")] : nil) }
        /// Il nome l'ha scritto l'utente: non è quello che la prima versione ricavava dal testo, né lo stesso negozio scritto in un altro modo.
        func suo(_ titolo: String, _ m: Movimento, _ chiave: String) -> Bool {
            titolo != paroleDiPrima(m.descrizioneOriginale).prefix(3).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
                && suggerisci(DatiMovimento(descrizione: titolo, importo: m.importo), con: schedario).chiave != chiave
        }
        // le regole passano dalle parole al negozio; dove erano più d'una vale l'ultima. Dietro un marketplace c'è di tutto: lì la scelta resta sul suo movimento
        for (m, regola) in letti.sorted(by: { ($0.regola?.aggiornataIl ?? .distantPast) < ($1.regola?.aggiornataIl ?? .distantPast) }) {
            guard let r = regola else { continue }
            let s = suggerisci(DatiMovimento(m), con: schedario, su: m.conto)
            guard !ArchivioEsercenti.contenitori.contains(s.chiave) else { continue }
            let nuova = schedario.regole[s.chiave] ?? {
                let n = RegolaAppresa(chiave: s.chiave, ambito: .descrizioneBanca)
                context.insert(n)
                return n
            }()
            if let t = r.titolo, suo(t, m, s.chiave) { nuova.titolo = t }
            nuova.tipoRaw = r.tipoRaw
            nuova.categoria = r.categoria
            nuova.sottocategoria = s.categoria === r.categoria ? s.sottocategoria : ""
            nuova.aggiornataIl = r.aggiornataIl
            schedario.ricorda(nuova)
        }
        for (m, regola) in letti {
            let s = suggerisci(DatiMovimento(m), con: schedario, su: m.conto)
            let decisa = regola.map { $0.tipoRaw == m.tipoRaw && $0.categoria === m.categoria } ?? false, soloQui = decisa && ArchivioEsercenti.contenitori.contains(s.chiave)
            let generica = m.categoria == nil || DatiIniziali.è(m.categoria, "Altro") || DatiIniziali.è(m.categoria, "Altre entrate")
            if s.fonte == .regola || !suo(m.titolo, m, s.chiave) { Correzioni.rinomina(m, s.titolo) }
            m.chiave = s.chiave
            m.fonte = soloQui ? .utente : s.fonte == .segno && !generica ? .parole : s.fonte
            // con uno scontrino la categoria viene dai prodotti; una categoria eliminata non toglie quella che c'è
            if !soloQui, m.tipo == s.tipo, s.categoria === m.categoria || (s.categoria != nil && !decisa && m.scontrino == nil && (generica || s.fonte != .segno)) {
                m.categoria = s.categoria
                m.sottocategoria = s.sottocategoria
            }
        }
        try? context.save()
    }

    /// Le parole con cui la prima versione distingueva un esercente: le prime quattro, tolti i numeri e quelle di servizio.
    private static func paroleDiPrima(_ descrizione: String) -> [String] {
        let rumore: Set<String> = ["pagamento", "pagam", "pos", "carta", "presso", "del", "ore", "op", "operazione", "acquisto", "pag", "debit", "card", "payment", "to", "da", "a", "di", "il", "in", "su", "eur",
                                   "addebito", "sdd", "favore", "con", "bancomat", "contactless", "apple", "pay", "nfc", "kauf", "einkauf", "dienstleistung", "vom", "karten", "karte", "nr", "zahlung", "debitkarte",
                                   "belastung", "gutschrift", "twint", "bezug"]
        return Array(normalizza(descrizione).split(separator: " ").map(String.init).filter { !$0.contains(where: \.isNumber) && !rumore.contains($0) }.prefix(4))
    }

    /// Dietro il nome di questo movimento ci sono acquisti di ogni tipo (grandi marketplace, portafogli elettronici, punti di pagamento):
    /// una correzione di categoria va proposta «solo per questo», non per tutti. Così se Wallet non ha detto il negozio. Per l'editor dei movimenti.
    static func correzioneSoloQui(_ m: Movimento) -> Bool { ArchivioEsercenti.contenitori.contains(m.chiave) || (m.chiave.isEmpty && m.fonte != nil) }

    /// Le parole rimaste sono la frase stessa della banca ("canone mensile"), non un nome.
    private static func èFrase(_ parole: [String]) -> Bool {
        ArchivioEsercenti.operazione(codice: nil, nome: parole, testo: parole, importo: 1, decisive: true) != nil
    }

    /// true se `testo` (normalizzato) contiene una delle parole/frasi intere.
    static func contiene(_ testo: String, _ parole: [String]) -> Bool {
        let t = " \(testo) "
        return parole.contains { t.contains(" \($0) ") }
    }
}

#if DEBUG
extension Classificatore {
    /// I modi in cui le banche scrivono le cose. Le percentuali su centinaia di descrizioni le misura strumenti/ProvaClassificatore.swift.
    static func autoverifica() {
        Rumore.autoverifica()
        precondition(normalizza("  Caffè  \"DA GINO\" n°12-b ") == "caffe da gino n 12 b" && normalizza("  BAR \"DA GINO\" N.12-b ") == "bar da gino n 12 b" && normalizza("*** ").isEmpty)
        let b = BancoDiProva(), corrente = b.conto("Corrente", iban: "IT60X0542811101000000123456"), carta = b.conto("Carta", .carta)
        func leggi(_ d: String, _ importo: Double = -10, mcc: String? = nil, mestiere: String? = nil, su c: Conto? = nil) -> Suggerimento {
            suggerisci(DatiMovimento(descrizione: d, importo: importo, mcc: mcc, mestiere: mestiere), con: Schedario(b.ctx), su: c ?? corrente)
        }
        /// Descrizione, importo → nome mostrato.
        let nomi: [(String, Double, String)] = [
            // una città alla volta, e mai fino a lasciare solo "Bar"
            ("BAR ROMA FIRENZE", -1, "Bar Roma"), ("PAGAMENTO POS BAR MILANO", -1, "Bar Milano"), ("PAGAMENTO POS BAR SPORT MILANO", -1, "Bar Sport"), ("BAR ITALIA PARMA ITA", -1, "Bar Italia"),
            ("CAFFE DEL CORSO MILANO", -1, "Caffè del Corso"), ("LOUNGE 55 MILANO", -1, "Lounge 55"), ("FARMACIA COMUNALE 12 PARMA", -1, "Farmacia Comunale 12"), ("ESSELUNGA 1234 MILANO", -1, "Esselunga"),
            // forma societaria e titolare: li scrive una banca sì e una no
            ("BAR DA GINO DI VERDI LUIGI & C. SAS", -1, "Bar da Gino"), ("BAR CENTRALE DI NERI P. ANCONA", -1, "Bar Centrale"), ("PIZZERIA DA CIRO DI ESPOSITO", -1, "Pizzeria da Ciro"),
            ("PALESTRA OLIMPIA SSD ARL", -1, "Palestra Olimpia"), ("TRATTORIA DI MARIO", -1, "Trattoria di Mario"), ("KROMAX DI ROSSI MARIO SNC", -1, "Kromax"), ("FARMACIA S.CARLO RIMINI ITA", -1, "Farmacia San Carlo"),
            ("MACELLERIA F.LLI BOSCHI S REGGIO EMILIA ITA", -1, "Macelleria Fratelli Boschi"), ("BONIFICO A Cond. Via Verdi 8 per spese condominiali", -1, "Condominio Via Verdi 8"),
            // chi paga non è il negozio
            ("ADDEBITO SDD CORE DEBITORE ROSSI MARIO CREDITORE LUCE ESEMPIO SPA MANDATO 123456", -1, "Luce Esempio"), ("ADDEBITO SDD PALESTRA OLIMPIA SSD ARL Deb: MARIO ROSSI", -1, "Palestra Olimpia"),
            ("BONIFICO o/c: MARIO ROSSI ABI-CAB: 03015-03200 a favore di LUCA VERDI Num. Bon.Sepa 252531000195141 Note cena", -1, "Luca Verdi"),
            ("BONIFICO o/c: ACME SRL ABI-CAB: 03015-03200 a favore di MARIO ROSSI Num. Bon.Sepa 252531000195141 Note fattura", 1, "Acme"),
            // codici, mesi e preposizioni non fanno parte del nome
            ("BONIFICO TRN ABCDITMM 1101263140012345IT DA MARIO ROSSI PER cena", 1, "Mario Rossi"), ("BONIFICO A VOSTRO FAVORE DA MARIO ROSSI", 1, "Mario Rossi"), ("Trasferimento a Mario Rossi", -1, "Mario Rossi"),
            ("BONIFICO AFFITTO GENNAIO", -1, "Affitto"), ("BONIFICO DA LUCA MESSINA", 1, "Luca Messina"), ("HOTEL MIRAMARE COMMISSIONE 0,80", -1, "Hotel Miramare"),
            ("FONTE FONDO PENSIONE", -1, "Fon.Te."), ("SOTTOSCRIZIONE FONDI", -1, "Investimento"),
            // ogni banca mette il nome in un posto suo: importo attaccato, colonne, città attaccata o tagliata, nome del titolare della carta
            ("PAGAMENTO Contactless del 08/06/2026 CARTA *3471 DI EUR 1.234,11KROMAX 0718 NOVARA", -1, "Kromax"), ("LA QUERCIA ROSSA  PRATO", -1, "La Quercia Rossa"),
            ("PAGAMENTO POS 27/02/2026 20.51 OSTERIA BELLA NAPOLI   SESTO SAN GIO ITA OPERAZIONE 600000 CARTA 90000000", -1, "Osteria Bella Napoli"), ("POS-BAR DEI PORTICI SNCBOLOGNA", -1, "Bar dei Portici"),
            ("PIZZERIA VESUVIO 2 DI  CINISELLO BAL IT Carta N. ***** 318 Data operazione 25/01/2026", -1, "Pizzeria Vesuvio 2"), ("KROMAX SESTO SAN GIO ITA", -1, "Kromax"), ("KROMAX SAN GIOVANNI  IT Carta N. ***** 318 Data operazione 12/12/2026", -1, "Kromax"), ("BAR DEL CORSO VIA ROMA 4 LODI LO ITA", -1, "Bar del Corso"), ("BIRRERIA LA ROCCA SAN GIOVANNI  IT Carta N. ***** 318 Data operazione 12/12/2026", -1, "Birreria la Rocca"),
            ("PAGAMENTO POS CON MOLLICA O SENZA    08/03/2026 13.11 MILANO        Op.600000 carta ****0000", -1, "Con Mollica O Senza"), ("Storno del 14/11/26 ora 17:42 presso: FARM ACIA ALL ANGELO VIA PO 1 PAR MA PR ITA Ca rta N ***** 447", 1, "Farmacia all'Angelo"),
            // la città resta se il nome senza non è finito; il numero se dice quale
            ("PIZZERIA BELLA NAPOLI BOLOGNA", -1, "Pizzeria Bella Napoli"), ("BAR AURORA COMO", -1, "Bar Aurora"), ("SUMUP *GHEZZI L COMO ITA", -1, "Ghezzi L"), ("TRE B SNC COMO ITA", -1, "Tre B"), ("NON SOLO CARTA", -1, "Non Solo Carta"), ("MGR 2000 SRL COMO ITA", -1, "MGR 2000"), ("LA TAVERNETTA DI MARIO", -1, "La Tavernetta di Mario"), ("GELATERIA FIOR DI LATTE", -1, "Gelateria Fior di Latte"), ("FARMACIA COMUNALE N. 17 BOLOGNA", -1, "Farmacia Comunale 17"),
            // abbreviazioni, santi, soci e dottori
            ("F.CIA S. ANNA DOTT.SSA GRECO", -1, "Farmacia Sant'Anna"), ("FARMACIA SANT'ANNA", -1, "Farmacia Sant'Anna"), ("FARMACIA BONETTI DR. L BOLOGNA IT", -1, "Farmacia Bonetti"), ("CASEIFICIO SOC COOP RIO TORTO", -1, "Caseificio Rio Torto"),
            ("MACELL. ZAMBONI & FIGLI", -1, "Macelleria Zamboni"), ("KROMAX SRL CUNEO", -1, "Kromax"), ("AZ. AGR. COLLE ALTO", -1, "Azienda Agricola Colle Alto"),
            // una persona ha un nome solo, in qualunque ordine e con qualunque causale; se si chiama come un marchio resta una persona
            ("BONIFICO A ROSSI MARIO", -1, "Mario Rossi"), ("Disposizione - RIF:174200318BEN. ROSSI MARIO Affitto gennaio 2026", -1, "Mario Rossi"), ("To Mario Rossi calcetto", -1, "Mario Rossi"), ("BONIFICO DA ZARA SILVIA RIMBORSO CENA", 1, "Silvia Zara"),
            ("Da Michele Napoli", -1, "Da Michele"),
            // marchi: attaccati, spezzati, tagliati, cortissimi
            ("JUSTEATITALY", -1, "Just Eat"), ("RICARICA TRAMITE INTERNET:VODAFONECARD", -1, "Vodafone"), ("AUTO GRILL 7714 PIACENZA", -1, "Autogrill"), ("CENTRO MEDICO SANTAGOSTIN", -1, "Santagostino"), ("ENI08214 BOLOGNA", -1, "Eni"), ("BNZ-ENI 03714REGGIO EMILIA", -1, "Eni"), ("ENILIVE STATION 5521", -1, "Eni"),
            ("RYANAIR11 111ABCDE DUBLIN", -1, "Ryanair"), ("EASYJETAB ABCDEFG", -1, "easyJet"), ("PAYMOB-*KROMAX MILANO", -1, "Kromax"),
            ("MD SPA PV 381 SALERNO IT", -1, "MD"), ("MD MOTO DI DONATI", -1, "MD Moto"), ("TIM'S BURGER BOLOGNA", -1, "Tims Burger"), ("CERVECERIA ALHAMBRA GRANADA", -1, "Cerveceria Alhambra"), ("PIADINERIA DA GINO", -1, "Piadineria da Gino"),
        ]
        for (d, v, atteso) in nomi { precondition(leggi(d, v).titolo == atteso, "\(d): «\(leggi(d, v).titolo)» invece di «\(atteso)»") }
        precondition(leggi("BONIFICO AFFITTO FEBBRAIO").chiave == leggi("BONIFICO AFFITTO GENNAIO").chiave && leggi("KROMAX 8 MARZO").titolo == "Kromax 8 Marzo")

        // lo stesso negozio scritto da otto banche, in due paesi difficili (una parola comune, un nome che non ci sta), ha un nome solo; negozi diversi mai
        var chiavi: Set<String> = []
        let mestieri = ["BAR ", "PIZZERIA ", "FARMACIA ", ""], insegne = ["DA GINO", "ROMA 2", "AL PONTE", "S. LUCIA", "BELLA NAPOLI", "LA ROCCA", "DEL CORSO", "CON MOLLICA", "KROMAX", "FIOR DI LOTO"]
        for n in mestieri.flatMap({ m in insegne.map { m + $0 } }) {
            let largo = n.padding(toLength: 22, withPad: " ", startingAt: 0)
            let scritte = Set(["PRATO", "SESTO SAN GIOVANNI"].flatMap { città in
                let c = String(città.prefix(13)), larga = c.padding(toLength: 13, withPad: " ", startingAt: 0)
                return ["\(n) \(c) IT Carta N. ***** 318 Data operazione 12/12/2026", "PAGAMENTO POS 05/12/2026 13.02 \(largo) \(larga) ITA OPERAZIONE 600111 CARTA 90000000",
                        "PAGAMENTO POS \(largo) 05/12/2026 13.02 \(larga) Op.600111 carta ****0000", "PAGAMENTO Contactless del 05/12/2026 CARTA *3471 DI EUR 2,80\(n) \(c)",
                        "Pag. del 06/11/26 ora 12:34 presso: \(n) VIA ROMA 4 \(città) FE ITA Carta N ***** 123", "POS CARTA EASYPLUS N. ****6604 DEL 05/12/26 ORE 12:31 C/O \(n) - \(c) ITA", "\(n)  \(città)", n.capitalized]
            }.map { leggi($0).chiave })
            precondition(scritte.count == 1 && chiavi.insert(scritte.first!).inserted, "\(n): \(scritte.sorted())")
        }

        func sono(_ s: Suggerimento, _ tipo: TipoMovimento, _ categoria: String? = nil, _ sotto: String = "") -> Bool {
            s.tipo == tipo && (categoria == nil ? s.categoria == nil : DatiIniziali.è(s.categoria, categoria!)) && s.sottocategoria == sotto
        }
        precondition(sono(leggi("BAR SPORT ROMA", mcc: "5813"), .spesa, "Ristoranti e bar", "Bar e caffè") && sono(leggi("KROMAX", mcc: "5813"), .spesa, "Ristoranti e bar", "Locali e pub"))
        // i soldi che tornano da un negozio riducono quella spesa, anche se l'ha riconosciuto l'utente
        precondition(sono(leggi("RIMBORSO ZARA", 39.95), .spesa, "Abbigliamento", "Vestiti") && sono(leggi("RIMBORSO KROMAX", 20), .entrata, "Rimborsi", "Rimborsi da negozi"))
        impara(chiave: "kromax", tipo: .spesa, categoria: categoria(nome: "Regali", in: b.ctx), sottocategoria: "Regali", titolo: "Kromax", in: b.ctx)
        precondition(sono(leggi("STORNO PAGAMENTO POS KROMAX MILANO", 20), .spesa, "Regali", "Regali") && leggi("RIMBORSO KROMAX", 20).chiave == "kromax")
        // quelli che tornano dagli investimenti non sono un'entrata
        for d in ["RIMBORSO TITOLI BTP", "RIMBORSO OBBLIGAZIONI", "DISINVESTIMENTO GESTIONE", "RISCATTO FONDI"] { precondition(leggi(d, 1_000).tipo == .investimento, d) }
        // un IBAN scritto nella causale lo può scrivere chiunque: vale solo quello dato dalla banca
        let altro = b.conto("Altro", iban: "IT28W8000000292100645211151")
        precondition(leggi("BONIFICO A LUCA VERDI IT28W8000000292100645211151").tipo == .spesa)
        precondition(suggerisci(DatiMovimento(descrizione: "BONIFICO", importo: -10, iban: altro.iban), con: Schedario(b.ctx), su: corrente).fonte == .iban)

        // parole che dicono due cose: il segno, il negozio e la frase intera contano più della parola da sola. Descrizione, importo, categoria, dettaglio
        for (d, v, categoria, sotto) in [("RATA MUTUO N. 12 CAPITALE 400,00 INTERESSI 212,40", -612.4, "Casa e bollette", "Mutuo"), ("MARIO ROSSI BONIFICO RIMBORSO CENA", -25, nil, nil), ("BONIFICO A ANNA BIANCHI STIPENDIO COLF", -400, nil, nil),
                                         ("BONIFICO A MARIO VERDI CANONE LOCAZIONE GENNAIO", -750, "Casa e bollette", "Affitto"), ("CARREFOUR CENTRO COMM.LE LE TORRI", -40, "Spesa alimentare", "Supermercato"),
                                         ("RISTORANTE KROMAX C.COMM. LE TORRI", -20, "Ristoranti e bar", "Ristoranti"), ("TAXIBLU SOC. COOP. MILANO", -15, "Trasporti", "Taxi e noleggio"), ("POLIAMBULATORIO SANTA CHIARA SOC COOP", -90, "Salute", nil),
                                         ("BAR LUCE MILANO", -2, "Ristoranti e bar", "Bar e caffè"), ("HOTEL ALPI COMMISSIONE 0,80", -120, "Viaggi", "Alloggi"), ("Commissione: Esselunga", -1.5, "Commissioni bancarie", nil),
                                         ("INTERESSI PASSIVI", -3, "Commissioni bancarie", "Interessi passivi")] as [(String, Double, String?, String?)] {
            let s = leggi(d, v)
            precondition(s.tipo == .spesa && (categoria == nil || DatiIniziali.è(s.categoria, categoria!)) && (sotto == nil || s.sottocategoria == sotto), "\(d): \(s.tipo) \(s.categoria?.nome ?? "—") \(s.sottocategoria)")
        }
        precondition(!DatiIniziali.è(leggi("CANONE RAI", -90).categoria, "Commissioni bancarie"))
        // i soldi di una persona sono la sua parte, mai una spesa né il reso di un negozio
        for d in ["Ord: BIANCHI ANNA Ben: ROSSI MARIO Dt-ord: 18/11/2026 Info-Cli: rimborso", "Payment from Anna Bianchi", "Da Anna B. pizza", "BONIFICO DA ZARA SILVIA RIMBORSO HOTEL",
                  "BONIFICO A VOSTRO FAVORE PER TRASFERIMENTO BANCOMAT PAY DA ANNA BIANCHI COMM: 0,00 SPESE: 0,00 COMM SERV: 0,00"] { precondition(sono(leggi(d, 25), .entrata, "Rimborsi", "Rimborsi da persone"), "\(d): \(leggi(d, 25))") }
        precondition(sono(leggi("BONIFICO DA ANNA BIANCHI BUON COMPLEANNO", 25), .entrata, "Altre entrate", "Regali ricevuti") && leggi("BONIFICO DA ANNA BIANCHI", 25).fonte == .segno)
        // cedole e dividendi non sono bollette; una commissione non prende l'identità del negozio; i contanti versati sono un giroconto
        precondition(sono(leggi("Div.su 25,000 ENEL", 5), .entrata, "Interessi e dividendi", "Dividendi e cedole") && sono(leggi("Ced.su 2.000,000 BTP-15NV31 3,15%", 31), .entrata, "Interessi e dividendi", "Dividendi e cedole"))
        let sulCambio = leggi("COMMISSIONI - PROVVIGIONI - SPESE PAGAMENTO E-Commerce del 12/05/2026 CARTA *3471 DI USD 24,00 ZARA NEW YORK COMMISSIONE PER OPERAZIONE IN VALUTA EXTRA EURO", -0.42)
        precondition(sono(sulCambio, .spesa, "Commissioni bancarie", "Cambio valuta") && sulCambio.chiave != "zara")
        precondition(leggi("VERSAMENTO SU SPORTELLO AUTOMATICO ATM NUM. 04417 CARTA 90000000 VERSAMENTO DEL 04.01.2026", 200).conContanti && sono(leggi("BONIFICO DA NEBULA SRL PER RETRIB. 09/2026", 1_540), .entrata, "Stipendio"))
        // il nome tagliato da una banca e quello intero di un'altra sono lo stesso posto, anche se l'utente l'ha rinominato
        let intero = b.arriva(BancoDiProva.giorno(2027, 1, 3), -20, "SUMUP *OSTERIA DEL GATTO NERO", corrente)
        let tagliato = "Pagam. POS - PAGAMENTO POS 44,00 EUR DEL 17.05.2026 A (ITA) OSTERIA DEL GATTO NE CARTA 90000000 CAU 98105"
        precondition(leggi(tagliato).chiave == intero.chiave && leggi(tagliato).titolo == "Osteria del Gatto Nero")
        impara(chiave: intero.chiave, tipo: .spesa, categoria: intero.categoria, sottocategoria: "Ristoranti", titolo: "Gatto Nero", in: b.ctx)
        precondition(leggi(tagliato).titolo == "Gatto Nero")
        // un nome che finisce con una parola intera non è tagliato
        for (uno, altro) in [("STUDIO DENTISTICO FERRARI", "STUDIO DENTISTICO FERRARIO"), ("BAR PASTICCERIA ROMA", "BAR PASTICCERIA ROMANA")] {
            b.arriva(BancoDiProva.giorno(2027, 1, 3), -70, "SUMUP *" + altro, corrente)
            precondition(leggi(uno).chiave == chiave(uno), uno)
        }
        // un bonifico è di chi lo manda: correggerne uno non tocca lo stipendio, che comincia con le stesse parole
        let daMario = leggi("BONIFICO SEPA ISTANTANEO A VOSTRO FAVORE DA MARIO BIANCHI", 1_800), daAcme = leggi("BONIFICO SEPA ISTANTANEO A VOSTRO FAVORE DA ACME SPA STIPENDIO", 1_800)
        impara(chiave: daMario.chiave, tipo: .giroconto, categoria: nil, sottocategoria: "", titolo: "Mario Bianchi", in: b.ctx)
        precondition(daMario.chiave != daAcme.chiave && leggi("BONIFICO SEPA ISTANTANEO A VOSTRO FAVORE DA MARIO BIANCHI", 50).tipo == .giroconto && leggi("BONIFICO SEPA ISTANTANEO A VOSTRO FAVORE DA ACME SPA STIPENDIO", 1_800).tipo == .entrata)
        // rinominare una categoria non spegne niente
        let mangiare = categoria(nome: "Ristoranti e bar", in: b.ctx)!, nomePrima = mangiare.nome
        mangiare.nome = "Mangiare fuori"
        precondition(leggi("PIZZERIA NAPOLI").categoria === mangiare && !leggi("PIZZERIA NAPOLI").fonte.rawValue.contains("segno"))
        mangiare.nome = nomePrima

        // il tipo di esercente stampato sull'estratto di una carta
        for (scritto, categoria, sotto) in [("Supermercato", "Spesa alimentare", "Supermercato"), ("Alimentari vari", "Spesa alimentare", "Negozi alimentari"), ("Ristoranti", "Ristoranti e bar", "Ristoranti"),
                                            ("Fast Food", "Ristoranti e bar", "Fast food"), ("Bar, Tavola Calda, Pub", "Ristoranti e bar", "Bar e caffè"), ("Stazioni di servizio", "Trasporti", "Carburante"),
                                            ("Autorimesse, Parcheggi, Garage", "Trasporti", "Parcheggi"), ("Ferrovie servizio passeggeri", "Trasporti", "Treni e pullman"), ("Alberghi", "Viaggi", "Alloggi"),
                                            ("Abbigliamento", "Abbigliamento", "Vestiti"), ("Abbigliamento Sportivo", "Abbigliamento", "Abbigliamento sportivo"), ("Grandi magazzini", "Acquisti vari", "Grandi magazzini"),
                                            ("Farmacia", "Salute", "Farmacia"), ("Biglietteria eventi sportivi e teatrali", "Svago e cultura", "Concerti ed eventi"), ("Vendita prodotti via Internet", "Acquisti vari", "Acquisti online")] {
            precondition(sono(leggi("ZELTRA MILANO", mestiere: scritto, su: carta), .spesa, categoria, sotto), "\(scritto): \(leggi("ZELTRA MILANO", mestiere: scritto, su: carta))")
        }
        precondition(leggi("ZELTRA MILANO", mestiere: "Vendita servizi via Internet", su: carta).fonte == .segno)
        // le righe di una carta che non sono acquisti
        precondition(sono(leggi("INTERESSI", su: carta), .spesa, "Commissioni bancarie", "Interessi passivi") && sono(leggi("COMMISSIONE PRELIEVO CONTANTE", su: carta), .spesa, "Commissioni bancarie", "Commissioni"))
        precondition(sono(leggi("QUOTA ASSOCIATIVA", su: carta), .spesa, "Commissioni bancarie", "Canone") && sono(leggi("Shop with Points", 15, su: carta), .entrata, "Altre entrate", "Cashback e premi"))
        precondition(sono(leggi("IMPOSTA DI BOLLO", su: carta), .spesa, "Tasse e imposte", "Bolli") && leggi("PAGAMENTO", 200, su: carta).tipo == .giroconto && leggi("ADDEBITO IN C/C SALVO BUON FINE", 200, su: carta).tipo == .giroconto)
        for pagamento in ["ADDEBITO DIRETTO", "SEPA DIRECT DEBIT OUT"] { precondition(leggi(pagamento, 200, su: carta).tipo == .giroconto, pagamento) }
        // dietro un marketplace c'è di tutto: la correzione di un movimento non vale per gli altri
        let m = b.arriva(BancoDiProva.giorno(2027, 1, 4), -20, "AMAZON.IT LUXEMBOURG", carta, origine: .estratto)
        precondition(correzioneSoloQui(m) && !correzioneSoloQui(b.arriva(BancoDiProva.giorno(2027, 1, 5), -20, "ESSELUNGA MILANO", carta, origine: .estratto)))
        autoverificaVecchi()
        autoverificaIncerti()
        print("Classificatore.autoverifica OK")
    }

    /// Un database della prima versione: categorie senza chiave, movimenti col solo testo della banca, regole legate alle prime parole.
    /// Testi di banche vere, con nomi e numeri inventati; poi un conto collegato dopo, che spiega le ricariche fatte prima.
    private static func autoverificaIncerti() {
        func g(_ d: Int) -> Date { BancoDiProva.giorno(2027, 1, d) }
        let b = BancoDiProva(), corrente = b.conto("Banca Blu")
        corrente.intestatario = "ROSSI MARIO"
        for (testo, importo, titolo, tipo, categoria) in [
            ("ADDEBITO DIRETTO SDD - SDD CORE: 5AB12345C6DEF PayPal Europe S.a.r.l. et Cie S.C.A", -18.4, "PayPal", TipoMovimento.spesa, "Acquisti vari"),
            ("BON.DA PayPal Europe S.a.r.l. et Cie S.C.A YY W1234567890123/PAYPAL NR. BONIFICO SEPA: AB0C12345678 RIF. BANCA ORDINANTE: YYW1234567890123 E", 21.6, "Paypal", .entrata, "Altre entrate"),
            ("BONIFICO ISTANTANEO DA VOI DISPOSTO 3527010412345678 02INTER20270104HSRT1234567890 012345678901234567891199999IT Bonifico da Voi disposto a", -50, "Bonifico", .spesa, "Altro"),
            ("DISPOSIZIONE DI BONIFICO 3527010412345678 NOTPROVIDED BY01234567890123S1234567RIW Bonifico da Voi disposto a favore di: Mario Rossi Mas", -40, "Mario Rossi", .giroconto, ""),
            ("INT. E COMP. - COMPETENZE", -4.2, "Commissioni bancarie", .spesa, "Commissioni bancarie"), ("Cash at Via Roma 8", -300, "Prelievo di contanti", .giroconto, ""),
            ("PAGAMENTO CON CARTA - CARTA*1234 MC DEBIT-10:30-ZELTRA BOR GOMANERO ITA", -4, "Zeltra", .spesa, "Altro"), ("", 5, "Accredito", .entrata, "Altre entrate"),
            ("PAGAMENTO TRAMITE POS KROMAX VIALE ROMA 1 20/02-17:22 - Carta n.5300 XXXX XXXX XX12ABI : 01234 COD.1234567/000012   PFM:MCC:<5499>", -6.1, "Kromax", .spesa, "Spesa alimentare")
        ] {
            let r = suggerisci(DatiMovimento(descrizione: testo, importo: importo, mcc: DatiMovimento.mcc(in: testo)), con: Schedario(b.ctx), su: corrente)
            precondition(r.titolo == titolo && r.tipo == tipo && (categoria.isEmpty ? r.categoria == nil : DatiIniziali.è(r.categoria, categoria)), "\(testo): \(r.titolo) \(r.tipo) \(r.categoria?.nome ?? "—")")
        }

        // «presso Revolut» è un negozio finché Revolut non è un conto dell'utente
        let pagata = b.arriva(g(13), -20, "PAGAMENTO POS EFFETTUATO IL 13/01/2027 ALLE ORE 21:00 MEDIANTE LA CARTA 5300 XXXX XXXX XX12 PRESSO Revolut**1234", corrente)
        let sua = b.arriva(g(14), -21, "PAGAMENTO POS EFFETTUATO IL 14/01/2027 ALLE ORE 21:00 MEDIANTE LA CARTA 5300 XXXX XXXX XX12 PRESSO Revolut**1234", corrente)
        (sua.categoria, sua.fonte) = (self.categoria(nome: "Regali", in: b.ctx), .utente)
        let muta = b.arriva(g(15), -6.1, "PAGAMENTO CON CARTA - CARTA*1234 MC DEBIT-10:30-KROMAX MILANO ITA", corrente)
        rileggiIncerti(in: b.ctx, versione: "1")
        precondition(pagata.tipo == .spesa && muta.daRiconoscere, b.elenco)
        let revolut = b.conto("Revolut", istituto: "Revolut"), arrivata = b.arriva(g(13), 20, "Apple Pay Top-Up by *4471", revolut, codice: "TOPUP")
        let detta = b.arriva(g(16), -7, "PAGAMENTO TRAMITE POS KROMAX VIALE ROMA 1 16/01-17:22 - Carta n.5300 XXXX XXXX XX12ABI : 01234 COD.1234567/000012   PFM:MCC:<5499>", revolut)
        try! b.ctx.save()
        rileggiIncerti(in: b.ctx, versione: "1")
        precondition(pagata.tipo == .giroconto && !pagata.coppia.isEmpty && pagata.coppia == arrivata.coppia && sua.tipo == .spesa && b.totali.spese.centesimi == 34.1, b.elenco)
        precondition(DatiIniziali.è(detta.categoria, "Spesa alimentare") && muta.categoria === detta.categoria, b.elenco)
        precondition(rileggiIncerti(in: b.ctx, versione: "1") == 0)
        UserDefaults.standard.removeObject(forKey: "rilettura.firma")
    }

    private static func autoverificaVecchi() {
        let b = BancoDiProva(), conto = b.conto("Corrente"), nate = ["Acquisti vari", "Animali domestici"]
        for c in try! b.ctx.fetch(FetchDescriptor<Categoria>()) { if nate.contains(c.chiave) { b.ctx.delete(c) } else { c.chiave = "" } }
        try! b.ctx.save()
        DatiIniziali.inserisciSeVuoto(b.ctx)
        precondition(nate.allSatisfy { categoria(nome: $0, in: b.ctx)?.chiave == $0 } && categoria(nome: "Salute", in: b.ctx)?.chiave == "Salute")
        b.ctx.delete(categoria(nome: nate[1], in: b.ctx)!)
        try! b.ctx.save()
        DatiIniziali.inserisciSeVuoto(b.ctx)
        precondition(categoria(nome: nate[1], in: b.ctx) == nil, "una categoria eliminata non torna")

        func grezzo(_ d: String) -> String { paroleDiPrima(d).prefix(3).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") }
        func vecchio(_ d: String, _ importo: Double, _ c: String?, _ tipo: TipoMovimento = .spesa, titolo: String? = nil) -> Movimento {
            let m = Movimento(data: BancoDiProva.giorno(2026, 11, 20), importo: importo, tipo: tipo, titolo: titolo ?? grezzo(d), origine: .banca, stato: .confermato, conto: conto)
            b.ctx.insert(m)
            m.categoria = c.flatMap { categoria(nome: $0, in: b.ctx) }
            m.descrizioneOriginale = d
            m.idEsterno = UUID().uuidString
            return m
        }
        func regola(_ d: String, _ c: String, titolo: String? = nil) {
            let r = RegolaAppresa(chiave: paroleDiPrima(d).joined(separator: " "), ambito: .descrizioneBanca)
            b.ctx.insert(r)
            (r.tipoRaw, r.titolo, r.categoria) = (TipoMovimento.spesa.rawValue, titolo ?? grezzo(d), categoria(nome: c, in: b.ctx))
        }
        func nuovo(_ d: String) -> Suggerimento { suggerisciBanca(descrizione: d, importo: -5, in: b.ctx) }
        // lo stesso bar scritto da due banche, uno senza categoria
        let bar = [vecchio("PAGAMENTO POS BAR CENTRALE LODI 12/11 18:30", -2, "Ristoranti e bar"), vecchio("Pag. del 06/11/26 ora 12:34 presso: BAR CENTRALE VIA ROMA 4 LODI LO ITA Carta N ***** 123", -3, "Altro")]
        // corretto dall'utente: nome e categoria sono suoi, anche su quello arrivato prima della correzione
        let suoi = [vecchio("PAGAMENTO POS KROMAX LODI 12/11 18:30", -20, "Altro"), vecchio("PAGAMENTO POS KROMAX LODI 13/11 18:30", -20, "Regali", titolo: "Giochi di Gino")]
        regola("PAGAMENTO POS KROMAX LODI 13/11 18:30", "Regali", titolo: "Giochi di Gino")
        // corretta solo la categoria: il nome grezzo non diventa quello scelto
        let palestra = vecchio("ADDEBITO SDD PALESTRA OLIMPIA SSD ARL", -40, "Salute")
        regola("ADDEBITO SDD PALESTRA OLIMPIA SSD ARL", "Salute")
        // dietro un marketplace la scelta era per quell'acquisto
        let dono = vecchio("AMAZON.IT LUXEMBOURG", -30, "Regali", titolo: "Regalo di Anna"), altro = vecchio("AMZN Mktp IT*AB1CD2EF3", -12, "Altro")
        regola("AMAZON.IT LUXEMBOURG", "Regali", titolo: "Regalo di Anna")
        let giro = vecchio("BONIFICO A MARIO ROSSI", -500, nil, .giroconto), scritto = b.scontrino("BAR CENTRALE S.N.C.", BancoDiProva.giorno(2026, 11, 21), 4, nil)
        scritto.descrizioneOriginale = "BAR CENTRALE S.N.C."
        scritto.categoria = categoria(nome: "Spesa alimentare", in: b.ctx)
        try! b.ctx.save()

        for giro in 1...2 {   // la seconda volta non c'è più niente da fare
            rileggiVecchi(in: b.ctx)
            precondition((bar + [scritto]).allSatisfy { $0.titolo == "Bar Centrale" && $0.chiave == nuovo("SUMUP *BAR CENTRALE").chiave } && bar.allSatisfy { $0.sottocategoria == "Bar e caffè" }, "\(giro): \(bar.map(\.titolo)) \(scritto.titolo)")
            precondition(scritto.scontrino?.negozio == "Bar Centrale" && DatiIniziali.è(scritto.categoria, "Spesa alimentare"))
            precondition(suoi.allSatisfy { $0.titolo == "Giochi di Gino" && DatiIniziali.è($0.categoria, "Regali") && $0.fonte == .regola } && nuovo("SUMUP *KROMAX").titolo == "Giochi di Gino")
            precondition(palestra.titolo == "Palestra Olimpia" && DatiIniziali.è(palestra.categoria, "Salute") && DatiIniziali.è(nuovo("SDD PALESTRA OLIMPIA").categoria, "Salute"), palestra.titolo)
            precondition(dono.titolo == "Regalo di Anna" && dono.fonte == .utente && altro.titolo == "Amazon" && DatiIniziali.è(altro.categoria, "Acquisti vari") && nuovo("AMAZON.IT").titolo == "Amazon")
        }
        precondition(giro.tipo == .giroconto && giro.titolo == "Mario Rossi" && giro.chiave == "mariorossi")
    }
}
#endif
