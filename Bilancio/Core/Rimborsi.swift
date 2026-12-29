import Foundation
import SwiftData

/// Spese divise con altri e soldi che tornano indietro. La spesa pesa solo per la parte propria (`Movimento.impatto`);
/// il rimborso collegato diventa un giroconto, così non gonfia le entrate. Vale anche per ciò che si anticipa per il lavoro.
enum Rimborsi {

    // MARK: Dividere

    /// Imposta quanto devono ridare gli altri (nil = la spesa non è più divisa).
    static func dividi(_ spesa: Movimento, quotaAltri: Double?) {
        spesa.quotaAltri = quotaAltri.map { $0.centesimi }.flatMap { $0 > 0 ? $0 : nil }
        if let capofila = spesa.rimborsoDi { ricalcola(capofila) }
    }

    /// Rinuncia al resto: ciò che non è tornato diventa spesa propria.
    static func chiudi(_ spesa: Movimento) {
        // il bonifico non copre nemmeno le altre: ognuna per conto suo, e si rinuncia a tutte
        if spesa.rimborsato < 0 {
            let altre = spesa.rimborsi.filter { $0.importo < 0 }
            altre.forEach { $0.rimborsoDi = nil }
            ricalcola(spesa)
            altre.forEach(chiudi)
        }
        dividi(spesa, quotaAltri: spesa.rimborsato)
    }

    /// Ciò che gli altri devono ancora ridare, prima di guardare se se ne occupa un'altra spesa del gruppo.
    private static func mancante(_ spesa: Movimento) -> Double { (spesa.quotaAltri ?? 0) - spesa.rimborsato }

    /// Quanto manca ancora da ricevere per una spesa divisa.
    static func daRicevere(_ spesa: Movimento) -> Double { spesa.rimborsoDi == nil ? max(0, mancante(spesa)).centesimi : 0 }

    /// Tutta da riavere: anticipata per il lavoro o per un'altra persona.
    static func èAnticipata(_ spesa: Movimento) -> Bool { spesa.importo < 0 && (spesa.quotaAltri ?? 0) >= -spesa.importo - 0.005 }

    /// Spese divise che aspettano ancora soldi, dalla più vecchia.
    static func aperte(in context: ModelContext) -> [Movimento] {
        divise(in: context).filter { daRicevere($0) > 0 }
    }

    /// Tutte le spese divise, dalla più vecchia. Quelle raccolte da un'altra (`collega(_:a:)`) si vedono dentro la capofila.
    static func divise(in context: ModelContext) -> [Movimento] {
        let d = FetchDescriptor<Movimento>(predicate: #Predicate { $0.quotaAltri != nil || $0.rimborsato != 0 }, sortBy: [SortDescriptor(\.data)])
        return ((try? context.fetch(d)) ?? []).filter { $0.tipo == .spesa && $0.rimborsoDi == nil }
    }

    // MARK: Chi deve ridare

    /// Le persone stanno in una riga della nota: "Con Luca, Anna e Marco".
    private static let prefissi = ["con ", "with "]

    private static func rigaPersone(_ riga: Substring) -> Bool { prefissi.contains { riga.lowercased().hasPrefix($0) } }

    static func persone(_ spesa: Movimento) -> [String] {
        guard let riga = spesa.nota.split(separator: "\n").first(where: rigaPersone), let spazio = riga.firstIndex(of: " ") else { return [] }
        return nomi(String(riga[spazio...]))
    }

    /// "Luca, Anna e Marco" → tre nomi.
    static func nomi(_ testo: String) -> [String] {
        testo.replacing(" e ", with: ",").replacing(" and ", with: ",").split { ",;&+".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Scrive con chi è divisa la spesa, senza toccare il resto della nota.
    static func imposta(_ spesa: Movimento, persone testo: String) {
        let nomi = nomi(testo)
        var righe = spesa.nota.isEmpty ? [] : spesa.nota.split(separator: "\n", omittingEmptySubsequences: false)
        let posto = righe.firstIndex(where: rigaPersone)
        if let posto { righe.remove(at: posto) }
        if !nomi.isEmpty { righe.insert(Substring(String(localized: "Con \(nomi.joined(separator: ", "))")), at: posto ?? 0) }   // `persone` legge la prima riga che comincia per "con"
        spesa.nota = righe.joined(separator: "\n")
    }

    /// Chi non ha ancora ridato la sua parte, o ne ha ridata solo un pezzo.
    static func mancano(_ spesa: Movimento) -> [String] {
        let arrivati = spesa.rimborsi.filter { $0.importo > 0 }, quota = aTesta(spesa) ?? 0
        return persone(spesa).filter { p in
            let suoi = arrivati.filter { èDi($0, p) }
            return suoi.isEmpty || suoi.reduce(0) { $0 + $1.importo } < quota - 0.02
        }
    }

    /// "Luca R." è Rossi Luca: le iniziali non contano. Un nome senza lettere non vale per nessuno.
    private static func èDi(_ entrata: Movimento, _ persona: String) -> Bool {
        let parole = Classificatore.parole(persona).filter { $0.count > 1 }
        return !parole.isEmpty && parole.isSubset(of: Classificatore.parole(entrata.titolo + " " + entrata.descrizioneOriginale))
    }

    /// Quota di ognuno degli altri, se la spesa è in parti uguali: con i nomi si divide per loro, senza si guarda la parte propria.
    static func aTesta(_ spesa: Movimento) -> Double? {
        guard let altri = spesa.quotaAltri, altri > 0 else { return nil }
        let mia = -spesa.importo - altri, nomi = persone(spesa).count
        let quanti = nomi > 0 ? Double(nomi) : (mia > 0.005 ? altri / mia : 0)
        return quanti >= 1 && quanti <= 30 && abs(quanti - quanti.rounded()) < 0.02 ? (altri / quanti.rounded()).centesimi : nil
    }

    /// Chi manca, in poche parole: "Luca e Anna, 24 € a testa", "2 persone, 24 € a testa". Vuoto se non si sa.
    static func chiManca(_ spesa: Movimento) -> String {
        let nomi = mancano(spesa), manca = daRicevere(spesa), quota = aTesta(spesa) ?? 0
        let quanti = !nomi.isEmpty ? nomi.count : quota > 0 ? Int((manca / quota).rounded()) : 0
        // "a testa" solo se manca proprio una quota intera a ognuno
        guard quanti > 1, abs(quota * Double(quanti) - manca) < 0.05 * Double(quanti) else { return nomi.formatted(.list(type: .and)) }
        return String(localized: "\(nomi.isEmpty ? String(localized: "\(quanti) persone") : nomi.formatted(.list(type: .and))), \(quota.euro) a testa")
    }

    /// Da quanto si aspetta: "da oggi", "da ieri", "da 9 giorni".
    static func daQuanto(_ spesa: Movimento, oggi: Date = Date()) -> String {
        let giorni = Abbinamento.giorni(da: spesa.data, a: oggi)
        return giorni <= 0 ? String(localized: "da oggi") : giorni == 1 ? String(localized: "da ieri") : String(localized: "da \(giorni) giorni")
    }

    struct Riepilogo {
        let totale, mia, arrivati, mancano: Double
    }

    /// Le parti di una spesa divisa, comprese quelle raccolte dallo stesso bonifico.
    static func riepilogo(_ spesa: Movimento) -> Riepilogo {
        let gruppo = [spesa] + spesa.rimborsi.filter { $0.importo < 0 }
        return Riepilogo(totale: -gruppo.reduce(0) { $0 + $1.importo }.centesimi, mia: -gruppo.reduce(0) { $0 + $1.impatto }.centesimi,
                         arrivati: gruppo.flatMap(\.rimborsi).filter { $0.importo > 0 }.reduce(0) { $0 + $1.importo }.centesimi, mancano: daRicevere(spesa))
    }

    // MARK: Collegare

    /// Collega un'entrata alla spesa che rimborsa.
    static func collega(_ rimborso: Movimento, a spesa: Movimento) {
        scollega(rimborso)   // se era già di un'altra spesa
        rimborso.tipo = .giroconto
        rimborso.categoria = nil
        rimborso.sottocategoria = ""
        rimborso.fonte = .utente
        rimborso.rimborsoDi = spesa
        ricalcola(spesa)
    }

    /// Un bonifico solo per più spese (una trasferta, due cene). La più cara fa da capofila; le altre le si appoggiano con
    /// `rimborsoDi`, restano spese nella loro categoria, e ciò che a loro manca lo aspetta la capofila.
    static func collega(_ rimborso: Movimento, a spese: [Movimento]) {
        guard let prima = spese.min(by: { $0.importo < $1.importo }) else { return }
        scollega(rimborso)
        for s in spese where spese.count > 1 && s.quotaAltri == nil { s.quotaAltri = -s.importo }   // mai segnate: le copre tutte il bonifico
        for s in spese where s !== prima {
            for legato in Array(s.rimborsi) { legato.rimborsoDi = prima }   // era già la capofila di altre: tutto passa a quella nuova
            s.rimborsoDi = prima
            ricalcola(s)
        }
        collega(rimborso, a: prima)
    }

    /// L'entrata torna quella che era: si rilegge la descrizione della banca. Una spesa raccolta da un'altra invece resta dov'è,
    /// finché c'è un bonifico che le tiene insieme.
    static func scollega(_ m: Movimento) {
        guard let spesa = m.rimborsoDi, m.importo > 0 else { return }
        m.rimborsoDi = nil
        let s = m.modelContext.map { Classificatore.suggerisci(DatiMovimento(descrizione: m.descrizioneOriginale.isEmpty ? m.titolo : m.descrizioneOriginale, importo: m.importo,
                                                                            mcc: m.mcc, iban: m.ibanControparte, codiceOperazione: m.codiceOperazione), con: Schedario($0)) }
        m.tipo = .entrata
        m.categoria = s?.tipo == .entrata ? s?.categoria : nil
        m.sottocategoria = s?.tipo == .entrata ? s?.sottocategoria ?? "" : ""
        m.fonte = s?.tipo == .entrata ? s?.fonte : .segno
        ricalcola(spesa, senza: m)
    }

    /// Somma di ciò che è arrivato, meno ciò che manca alle spese raccolte. Se non c'è più nessun bonifico a tenerle insieme
    /// (scollegato o eliminato) ogni spesa torna per conto suo.
    static func ricalcola(_ spesa: Movimento, senza escluso: Movimento? = nil) {
        var legati = spesa.rimborsi.filter { $0 !== escluso && $0.rimborsoDi === spesa }
        if !legati.contains(where: { $0.importo > 0 }) {
            legati.forEach { $0.rimborsoDi = nil }
            legati = []
        }
        spesa.rimborsato = legati.reduce(0) { $0 + ($1.importo > 0 ? $1.importo : -mancante($1)) }.centesimi
    }

    /// L'importo di un movimento è cambiato (corretto a mano, cambio del giorno): la quota degli altri lo segue in proporzione, e se
    /// è un rimborso si rifanno i conti della sua spesa.
    static func importoCambiato(_ m: Movimento, da vecchio: Double) {
        if vecchio != 0, let quota = m.quotaAltri { dividi(m, quotaAltri: quota * m.importo / vecchio) }
        if let spesa = m.rimborsoDi { ricalcola(spesa) }
    }

    /// Entrate da collegare a mano a una spesa: prima chi è nella nota, poi le cifre più vicine a ciò che manca, in fondo gli stipendi.
    static func entrate(per spesa: Movimento, in context: ModelContext) -> [Movimento] {
        let attesa = aTesta(spesa) ?? daRicevere(spesa), nomi = persone(spesa)
        func punti(_ m: Movimento) -> Double { abs(m.importo - attesa) + (nomi.contains { èDi(m, $0) } ? 0 : puòEssereRimborso(m) ? 1e6 : 2e6) }
        return Contabilita.movimenti(da: spesa.data.aggiungendo(giorni: -30), a: Date().aggiungendo(giorni: 1), in: context)
            .filter { $0.tipo == .entrata && $0.importo > 0 }.sorted { punti($0) < punti($1) }
    }

    /// Spese che si possono dividere o che un rimborso può coprire: quelle dei tre mesi prima, in cima chi aspetta già dei soldi.
    static func spese(prima data: Date, in context: ModelContext) -> [Movimento] {
        let lista = Contabilita.movimenti(da: data.aggiungendo(giorni: -90), a: data.aggiungendo(giorni: 4), in: context).filter { $0.tipo == .spesa && $0.importo < 0 && $0.rimborsoDi == nil }
            .filter { daRicevere($0) > 0 || $0.rimborsato == 0 }
        return lista.filter { daRicevere($0) > 0 } + lista.filter { daRicevere($0) == 0 }
    }

    // MARK: Abbinamento automatico

    /// Un rimborso arriva entro due mesi dalla spesa (o qualche giorno prima: "ti mando i soldi del biglietto").
    private static let finestra = -3...60

    /// Entrate degli ultimi 60 giorni (o da `dal`) da una persona o dal lavoro, non decise dall'utente. Non possono essere un rimborso
    /// lo stipendio, gli interessi, il cashback, i rimborsi dei negozi e delle tasse.
    private static func candidate(in context: ModelContext, oggi: Date, dal: Date? = nil) -> [Movimento] {
        let inizio = min(oggi.aggiungendo(giorni: -finestra.upperBound), (dal ?? oggi).aggiungendo(giorni: finestra.lowerBound))
        return Contabilita.movimenti(da: inizio, a: oggi.aggiungendo(giorni: 1), in: context).filter {
            puòEssereRimborso($0) && $0.fonte != .utente && !Consigli.èNascosto(idProposta($0), oggi: oggi)
        }
    }

    private static func puòEssereRimborso(_ m: Movimento) -> Bool {
        m.tipo == .entrata && m.importo > 0 && ["", "Rimborsi da persone", "Rimborsi dal lavoro"].contains(m.sottocategoria)
            && (m.categoria == nil || DatiIniziali.è(m.categoria, "Altre entrate") || DatiIniziali.è(m.categoria, "Rimborsi"))
    }

    private static func nellaFinestra(_ entrata: Movimento, _ spesa: Movimento) -> Bool { finestra.contains(Abbinamento.giorni(da: spesa.data, a: entrata.data)) }

    /// L'importo è proprio quello che manca, o la quota di uno. Se nella nota ci sono dei nomi, dev'essere uno di loro.
    private static func torna(_ entrata: Movimento, _ spesa: Movimento) -> Bool {
        guard nellaFinestra(entrata, spesa) else { return false }
        let manca = daRicevere(spesa), nomi = mancano(spesa)
        guard persone(spesa).isEmpty || nomi.contains(where: { èDi(entrata, $0) }) else { return false }
        return abs(entrata.importo - manca) < 0.02 || (aTesta(spesa).map { abs(entrata.importo - $0) < 0.02 && $0 <= manca + 0.02 } ?? false)
    }

    /// Ogni modo di spiegare un'entrata: una spesa sola, o tutte quelle anticipate per intero messe insieme.
    private static func spiegazioni(_ entrata: Movimento, _ aperte: [Movimento]) -> [[Movimento]] {
        let singole = aperte.filter { torna(entrata, $0) }.map { [$0] }
        let anticipate = aperte.filter { èAnticipata($0) && nellaFinestra(entrata, $0) }
        let insieme = anticipate.count > 1 && abs(anticipate.reduce(0) { $0 + daRicevere($1) } - entrata.importo) < 0.02
        return singole + (insieme ? [anticipate] : [])
    }

    /// Collega da solo le entrate che coprono ciò che manca a una spesa divisa, solo se la spiegazione è una sola: un'altra spesa a
    /// cui l'importo torna, o più entrate di quante ne servono, e la scelta resta all'utente (`proposte`).
    /// `dal`: giorno di una spesa appena divisa, anche di mesi fa: i suoi bonifici possono essere già in archivio.
    static func abbina(in context: ModelContext, oggi: Date = Date(), dal: Date? = nil) {
        let aperte = aperte(in: context)
        guard !aperte.isEmpty else { return }
        let coppie = candidate(in: context, oggi: oggi, dal: dal).map { (entrata: $0, modi: spiegazioni($0, aperte)) }.filter { !$0.modi.isEmpty }
        let sicure = coppie.filter { c in
            guard c.modi.count == 1 else { return false }
            let spese = c.modi[0], manca = spese.reduce(0) { $0 + daRicevere($1) }
            let rivali = coppie.filter { $0.modi.contains { $0.contains { s in spese.contains { $0 === s } } } }
            return rivali.reduce(0) { $0 + $1.entrata.importo } <= manca + 0.05
        }
        for c in sicure { collega(c.entrata, a: c.modi[0]) }
        if !sicure.isEmpty { try? context.save() }
    }

    /// Un'entrata che forse è un rimborso, con le spese più probabili (nessuna se la causale dice "rimborso" e non si sa di cosa).
    struct Proposta: Identifiable {
        let entrata: Movimento
        let spese: [Movimento]
        var id: PersistentIdentifier { entrata.persistentModelID }
        /// Un movimento appena eliminato da un'altra pagina non si può più leggere.
        var esiste: Bool { ([entrata] + spese).allSatisfy { !$0.isDeleted && $0.modelContext != nil } }
    }

    /// Id con cui si nasconde una proposta rifiutata, o un'entrata scollegata: `Consigli.nascondi`.
    static func idProposta(_ entrata: Movimento) -> String { "rimborso-" + (entrata.idEsterno ?? "\(entrata.data.timeIntervalSince1970) \(entrata.importo)") }

    static func proposte(in context: ModelContext, oggi: Date = Date()) -> [Proposta] {
        let aperte = aperte(in: context)
        return candidate(in: context, oggi: oggi).compactMap { e in
            if let modo = spiegazioni(e, aperte).last { return Proposta(entrata: e, spese: modo) }
            // non torna al centesimo: prima chi ha il nome giusto, poi una cifra vicina alla quota di una spesa senza nomi
            let possibili = aperte.filter { nellaFinestra(e, $0) && e.importo <= daRicevere($0) * 1.1 }
            let vicina = possibili.last { mancano($0).contains { èDi(e, $0) } }
                ?? possibili.last { persone($0).isEmpty && e.ricorrenza == nil && e.importo >= (aTesta($0) ?? daRicevere($0)) * 0.7 }
            if let vicina { return Proposta(entrata: e, spese: [vicina]) }
            return e.sottocategoria.hasPrefix("Rimborsi") ? Proposta(entrata: e, spese: []) : nil   // lo dice la causale: non è un guadagno
        }
    }

    // MARK: Avvisi

    static func avvisi(in context: ModelContext) -> [Avviso] {
        var avvisi: [Avviso] = []
        let vecchie = aperte(in: context).filter { Abbinamento.giorni(da: $0.data, a: Date()) > 30 }
        if !vecchie.isEmpty {
            avvisi.append(Avviso(id: "rimborsi-attesi", gravita: .daGuardare, icona: "person.2",
                                 testo: String(localized: "Aspetti \(vecchie.reduce(0) { $0 + daRicevere($1) }.euro) da più di un mese"), destinazione: .speseDivise))
        }
        let proposte = proposte(in: context).count
        if proposte > 0 {
            avvisi.append(Avviso(id: "rimborsi-possibili", gravita: .daGuardare, icona: "arrow.uturn.backward",
                                 testo: proposte == 1 ? String(localized: "1 entrata potrebbe essere un rimborso") : String(localized: "\(proposte) entrate potrebbero essere rimborsi"),
                                 destinazione: .speseDivise))
        }
        return avvisi
    }
}

#if DEBUG
extension Rimborsi {
    @MainActor static func autoverifica() {
        let chiusiPrima = UserDefaults.standard.dictionary(forKey: "consigli.chiusi")
        defer { UserDefaults.standard.set(chiusiPrima, forKey: "consigli.chiusi") }
        let oggi = calendario.date(from: DateComponents(year: 2027, month: 5, day: 20, hour: 12))!
        func nuovo() -> ModelContext {
            let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
            DatiIniziali.inserisciSeVuoto(ctx)
            return ctx
        }
        func muovi(_ ctx: ModelContext, _ titolo: String, _ importo: Double, giorni: Int, _ categoria: String, _ sotto: String = "", quota: Double? = nil, con: String = "") -> Movimento {
            let m = Movimento(data: oggi.aggiungendo(giorni: -giorni), importo: importo, tipo: importo > 0 ? .entrata : .spesa, titolo: titolo, origine: .banca, stato: .confermato)
            ctx.insert(m)
            m.categoria = Classificatore.categoria(nome: categoria, in: ctx); m.sottocategoria = sotto; m.idEsterno = UUID().uuidString
            m.descrizioneOriginale = importo > 0 ? "BONIFICO DA \(titolo.uppercased())" : titolo; m.fonte = .segno
            if let quota { dividi(m, quotaAltri: quota) }
            if !con.isEmpty { imposta(m, persone: con) }
            return m
        }
        func totali(_ ctx: ModelContext) -> Contabilita.Totali { Contabilita.totali(try! ctx.fetch(FetchDescriptor<Movimento>())) }

        do {   // cena in quattro: due ridanno la loro parte e si collegano da soli; stipendio e rimborso di un negozio con la stessa cifra no
            let ctx = nuovo()
            let cena = muovi(ctx, "Trattoria", -96, giorni: 10, "Ristoranti e bar", quota: 72)
            let luca = muovi(ctx, "Luca Verdi", 24, giorni: 8, "Altre entrate"), anna = muovi(ctx, "Anna Neri", 24, giorni: 5, "Altre entrate")
            let stipendio = muovi(ctx, "Acme", 24, giorni: 4, "Stipendio"), negozio = muovi(ctx, "Zara", 24, giorni: 4, "Rimborsi", "Rimborsi da negozi")
            precondition(chiManca(cena).hasPrefix("3 ") && chiManca(cena).contains((24.0).euro) && daQuanto(cena, oggi: oggi).contains("10"), chiManca(cena))
            abbina(in: ctx, oggi: oggi)
            precondition(luca.rimborsoDi === cena && anna.rimborsoDi === cena && stipendio.tipo == .entrata && negozio.tipo == .entrata)
            precondition(cena.rimborsato == 48 && daRicevere(cena) == 24 && aTesta(cena) == 24 && cena.impatto == -24, "\(cena.rimborsato)")
            precondition(totali(ctx).spese == 24 && totali(ctx).entrate == 48)   // la parte propria; stipendio e negozio
            // scollegata: torna l'entrata di prima, e chiusa la proposta non si ricollega da sola
            scollega(anna)
            Consigli.nascondi(idProposta(anna), oggi: oggi)
            precondition(anna.tipo == .entrata && DatiIniziali.è(anna.categoria, "Altre entrate") && cena.rimborsato == 24)
            abbina(in: ctx, oggi: oggi)
            precondition(anna.rimborsoDi == nil && proposte(in: ctx, oggi: oggi).isEmpty)
            // rinunciando al resto, ciò che manca diventa spesa propria
            chiudi(cena)
            precondition(cena.quotaAltri == 24 && cena.impatto == -72 && aperte(in: ctx).isEmpty && divise(in: ctx).count == 1)
            Contabilita.elimina(cena, in: ctx)
            precondition(luca.tipo == .entrata && luca.rimborsoDi == nil)
        }
        do {   // due spese a cui l'importo torna, o due entrate per un posto solo: non si sceglie, si propone
            let ctx = nuovo()
            let concerto = muovi(ctx, "Concerto", -60, giorni: 20, "Svago e cultura", quota: 30), cena = muovi(ctx, "Osteria", -60, giorni: 9, "Ristoranti e bar", quota: 30)
            let a = muovi(ctx, "Luca Verdi", 30, giorni: 3, "Altre entrate")
            abbina(in: ctx, oggi: oggi)
            precondition(a.rimborsoDi == nil && proposte(in: ctx, oggi: oggi).first?.spese.first === cena)
            // col nome la spiegazione è una sola
            imposta(concerto, persone: "Luca")
            imposta(cena, persone: "Marta e Paolo")
            precondition(persone(cena) == ["Marta", "Paolo"] && aTesta(cena) == 15 && cena.nota == "Con Marta, Paolo", cena.nota)
            abbina(in: ctx, oggi: oggi)
            precondition(a.rimborsoDi === concerto && mancano(concerto).isEmpty && mancano(cena) == ["Marta", "Paolo"])
            precondition(chiManca(cena).contains("Marta") && chiManca(cena).contains((15.0).euro), chiManca(cena))
            // cifra diversa da quella attesa: il nome vale più di una cifra vicina su un'altra spesa
            let regalo = muovi(ctx, "Regalo", -40, giorni: 5, "Regali", quota: 20), paolo = muovi(ctx, "Paolo Blu", 18, giorni: 1, "Altre entrate")
            precondition(proposte(in: ctx, oggi: oggi).first?.spese.first === cena, proposte(in: ctx, oggi: oggi).first?.spese.first?.titolo ?? "nessuna")
            ctx.delete(regalo); ctx.delete(paolo)
            // cifra vicina ma non giusta: proposta; un regalo più grande di ciò che manca no
            _ = muovi(ctx, "Paolo Blu", 14, giorni: 1, "Altre entrate"); _ = muovi(ctx, "Nonna", 200, giorni: 1, "Altre entrate")
            abbina(in: ctx, oggi: oggi)
            precondition(proposte(in: ctx, oggi: oggi).map(\.entrata.titolo) == ["Paolo Blu"], "\(proposte(in: ctx, oggi: oggi).map(\.entrata.titolo))")
        }
        do {   // due entrate uguali, un posto solo
            let ctx = nuovo()
            let cena = muovi(ctx, "Osteria", -60, giorni: 9, "Ristoranti e bar", quota: 30)
            for n in ["Luca Verdi", "Sara Rosa"] { _ = muovi(ctx, n, 30, giorni: 3, "Altre entrate") }
            abbina(in: ctx, oggi: oggi)
            precondition(cena.rimborsato == 0 && proposte(in: ctx, oggi: oggi).count == 2)
        }
        do {   // trasferta: tre spese anticipate e un bonifico solo. Stipendio 1.800, spese proprie 1.200: il risparmio è il 33%, non il 26%
            let ctx = nuovo()
            _ = muovi(ctx, "Acme", 1800, giorni: 30, "Stipendio"); _ = muovi(ctx, "Vita", -1200, giorni: 25, "Altro")
            let hotel = muovi(ctx, "Hotel", -300, giorni: 20, "Viaggi", quota: 300), treno = muovi(ctx, "Treno", -150, giorni: 21, "Trasporti", quota: 150), pasto = muovi(ctx, "Mensa", -50, giorni: 20, "Ristoranti e bar", quota: 50)
            let lavoro = muovi(ctx, "Acme", 500, giorni: 2, "Rimborsi", "Rimborsi dal lavoro")
            abbina(in: ctx, oggi: oggi)
            precondition(lavoro.rimborsoDi === hotel && treno.rimborsoDi === hotel && treno.tipo == .spesa && treno.categoria != nil)
            precondition(aperte(in: ctx).isEmpty && [hotel, treno, pasto].allSatisfy { $0.impatto == 0 })
            let t = totali(ctx)
            precondition(t.entrate == 1800 && t.spese == 1200 && abs(t.tassoRisparmio - 1.0 / 3) < 0.001, "\(t)")
            precondition(Contabilita.quote(try! ctx.fetch(FetchDescriptor<Movimento>())).reduce(0) { $0 + $1.importo } == 1200)
            // correggendo una spesa raccolta cambia lei, e il gruppo resta com'è
            scollega(treno)
            treno.chiave = "treno"
            Classificatore.impara(chiave: "treno", tipo: .spesa, categoria: hotel.categoria, sottocategoria: "", titolo: "Treno", in: ctx)
            precondition(treno.rimborsoDi === hotel && hotel.impatto == 0 && DatiIniziali.è(treno.categoria, "Viaggi"))
            // il lavoro rimborsa meno: manca la differenza sulla capofila; scollegando il bonifico ognuna torna per conto suo
            lavoro.importo = 450
            ricalcola(hotel)
            precondition(daRicevere(hotel) == 50 && daRicevere(treno) == 0)
            scollega(lavoro)
            precondition(treno.rimborsoDi == nil && [hotel, treno, pasto].map(daRicevere) == [300, 150, 50] && DatiIniziali.è(lavoro.categoria, "Altre entrate"))
            // mai segnate come anticipate: scegliendole tutte insieme il conto torna lo stesso
            for s in [hotel, treno, pasto] { dividi(s, quotaAltri: nil) }
            precondition(totali(ctx).spese == 1700)
            collega(lavoro, a: [pasto, hotel, treno])
            precondition(totali(ctx).spese == 1200 && totali(ctx).entrate == 1800 && daRicevere(hotel) == 50)
            chiudi(hotel)
            precondition(totali(ctx).spese == 1250 && aperte(in: ctx).isEmpty)
            // eliminata la capofila, il bonifico torna un'entrata e le altre aspettano di nuovo
            Contabilita.elimina(hotel, in: ctx)
            precondition(lavoro.tipo == .entrata && treno.rimborsoDi == nil && daRicevere(treno) == 150 && daRicevere(pasto) == 50)
        }
        do {   // una capofila finisce sotto un'altra: resta un gruppo solo e le parti fanno il totale
            let ctx = nuovo()
            let cena = muovi(ctx, "Cena", -60, giorni: 10, "Ristoranti e bar", quota: 30), casa = muovi(ctx, "Casa al mare", -100, giorni: 12, "Viaggi", quota: 50), hotel = muovi(ctx, "Hotel", -300, giorni: 8, "Viaggi", quota: 300)
            let primo = muovi(ctx, "Luca Verdi", 70, giorni: 5, "Altre entrate"), secondo = muovi(ctx, "Acme", 310, giorni: 2, "Rimborsi", "Rimborsi dal lavoro")
            collega(primo, a: [cena, casa])
            collega(secondo, a: [casa, hotel])
            let r = riepilogo(hotel)
            precondition(cena.rimborsoDi === hotel && primo.rimborsoDi === hotel && [r.totale, r.mia, r.arrivati, r.mancano] == [460, 80, 380, 0] && totali(ctx).spese == 80, "\(r)")
            dividi(cena, quotaAltri: 40)
            precondition(daRicevere(hotel) == 10 && totali(ctx).spese == 70)
            // eliminati i bonifici, ognuna torna per conto suo
            Contabilita.elimina(primo, in: ctx); Contabilita.elimina(secondo, in: ctx)
            precondition([cena, casa, hotel].map(daRicevere) == [40, 50, 300] && casa.rimborsoDi == nil, "\([cena, casa, hotel].map(daRicevere))")
        }
        do {   // bonifico più piccolo delle altre spese: rinunciando non resta nulla in sospeso e nessuna categoria va sotto zero
            let ctx = nuovo()
            let hotel = muovi(ctx, "Hotel", -300, giorni: 20, "Viaggi", quota: 300), treno = muovi(ctx, "Treno", -150, giorni: 21, "Trasporti", quota: 150)
            collega(muovi(ctx, "Acme", 100, giorni: 2, "Rimborsi", "Rimborsi dal lavoro"), a: [hotel, treno])
            precondition(daRicevere(hotel) == 350 && totali(ctx).spese == 0)
            chiudi(hotel)
            precondition(totali(ctx).spese == 350 && aperte(in: ctx).isEmpty && treno.impatto == -150)
        }
        do {   // l'importo cambia dopo la divisione: la quota lo segue, e un rimborso corretto aggiorna la sua spesa
            let ctx = nuovo()
            let hotel = muovi(ctx, "Hotel", -100, giorni: 3, "Viaggi", quota: 100), cena = muovi(ctx, "Cena", -96, giorni: 3, "Ristoranti e bar", quota: 72), luca = muovi(ctx, "Luca Verdi", 24, giorni: 1, "Altre entrate")
            hotel.conferma(nuovoImporto: -101.3); cena.conferma(nuovoImporto: -60)
            precondition(èAnticipata(hotel) && daRicevere(hotel) == 101.3 && cena.impatto == -15, "\(hotel.impatto) \(cena.impatto)")
            collega(luca, a: cena)
            luca.conferma(nuovoImporto: 45)
            precondition(cena.rimborsato == 45 && daRicevere(cena) == 0)
        }
        do {   // nomi come li scrive una persona, il resto della nota intatto, bonifici arrivati prima che l'utente dividesse
            let ctx = nuovo()
            let cena = muovi(ctx, "Osteria", -90, giorni: 80, "Ristoranti e bar", quota: 60)
            cena.nota = "Compleanno\nCon Marta\n\nCon tavolo grande"
            imposta(cena, persone: "Luca R. & Anna")
            precondition(cena.nota == "Compleanno\nCon Luca R., Anna\n\nCon tavolo grande" && persone(cena) == ["Luca R.", "Anna"], cena.nota)
            let luca = muovi(ctx, "Rossi Luca", 30, giorni: 79, "Altre entrate"), anna = muovi(ctx, "Anna Neri", 10, giorni: 78, "Altre entrate")
            abbina(in: ctx, oggi: oggi, dal: cena.data)
            precondition(luca.rimborsoDi === cena && anna.rimborsoDi == nil)
            collega(anna, a: cena)   // ne ha dati 10 su 30: manca ancora lei
            precondition(mancano(cena) == ["Anna"] && chiManca(cena) == "Anna" && daRicevere(cena) == 20, chiManca(cena))
            let gita = muovi(ctx, "Gita", -40, giorni: 6, "Viaggi", quota: 20, con: "?"), marco = muovi(ctx, "Marco Blu", 20, giorni: 4, "Altre entrate")
            abbina(in: ctx, oggi: oggi)
            precondition(marco.rimborsoDi == nil && gita.rimborsato == 0, "un nome senza lettere non vale per tutti")
        }
        do {   // operazioni a caso: dopo ognuna, entrate meno spese sono i soldi mossi davvero più quelli che si aspettano ancora
            var seme: UInt64 = 7
            func caso(_ n: Int) -> Int { seme = seme &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((seme >> 33) % UInt64(n)) }
            for _ in 0..<20 {
                let ctx = nuovo()
                let spese = (0..<5).map { muovi(ctx, "Spesa \($0)", -Double(10 + caso(200)), giorni: 5 + caso(30), "Viaggi") }
                let entrate = (0..<4).map { muovi(ctx, "Persona \($0)", Double(5 + caso(250)), giorni: caso(5), "Altre entrate") }
                let mossi = (spese + entrate).reduce(0) { $0 + $1.importo }
                for _ in 0..<14 {
                    let s = spese[caso(5)], e = entrate[caso(4)]
                    switch caso(5) {
                    case 0: dividi(s, quotaAltri: caso(3) == 0 ? nil : Double(caso(Int(-s.importo) + 1)))
                    case 1: if e.tipo == .entrata { collega(e, a: s.rimborsoDi ?? s) }
                    case 2: if e.tipo == .entrata { collega(e, a: spese.filter { $0.rimborsoDi == nil && caso(2) == 0 }) }
                    case 3: scollega(e)
                    default: chiudi(s.rimborsoDi ?? s)
                    }
                    let t = totali(ctx), attesi = aperte(in: ctx).reduce(0) { $0 + daRicevere($1) }
                    precondition(abs(t.entrate - t.spese - mossi - attesi) < 0.02, "entrate \(t.entrate), spese \(t.spese), mossi \(mossi), attesi \(attesi)")
                    precondition(spese.allSatisfy { $0.rimborsoDi?.rimborsoDi == nil }, "un gruppo dentro un altro")
                }
            }
        }
        do {   // rimborso del lavoro senza spese segnate: si propone comunque, perché non è un guadagno
            let ctx = nuovo()
            _ = muovi(ctx, "Acme", 180, giorni: 2, "Rimborsi", "Rimborsi dal lavoro")
            abbina(in: ctx, oggi: oggi)
            _ = muovi(ctx, "Luca Verdi", 30, giorni: 1, "Rimborsi", "Rimborsi da persone")   // la causale dice "rimborso"
            precondition(proposte(in: ctx, oggi: oggi).map(\.spese.count) == [0, 0])
        }
        print("Rimborsi.autoverifica OK")
    }
}
#endif
