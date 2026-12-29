import Foundation
import SwiftData
import UserNotifications

/// Un estratto letto da un file, pronto da confrontare con ciò che è già nell'app.
struct EstrattoLetto {
    var nomeFile = ""
    var estratto = ParserEstratto.Estratto()
    /// Riconosce lo stesso tipo di file la prossima volta (`firma(…)`).
    var firma = ""
    /// Come leggere le colonne, se è un CSV.
    var colonne: ParserEstratto.Mappatura?
    /// Righe del file con una data o un importo che non si leggono.
    var nonLette = 0
    /// Righe di un broker che spostano titoli e non soldi (un frazionamento, un trasferimento da un'altra banca): le quote vanno controllate.
    var senzaSoldi = 0
    /// Un broker conta anche i decimi di centesimo: ciò che si perde arrotondando ogni riga.
    var resto = 0.0

    /// L'ultimo giorno coperto: quello stampato, altrimenti quello dell'ultima riga.
    var al: Date { estratto.al ?? estratto.righe.map(\.data).max() ?? Date() }
    var dal: Date { [estratto.dal, estratto.righe.map(\.data).min()].compactMap { $0 }.min() ?? al }

    /// Un elenco chiesto per tutto il mese e scaricato a metà arriva fino a oggi: il resto manca ancora.
    mutating func ferma(a oggi: Date = Date()) { if let al = estratto.al, al > oggi { estratto.al = calendario.startOfDay(for: oggi) } }
}

extension Importazione {
    /// Un periodo che l'utente ha detto a zero: non c'è un file, quindi non prova che un acquisto o un addebito di quei giorni sia sbagliato.
    var aZero: Bool { righe == 0 && saldoFinale == nil && nomeFile.isEmpty }
}

/// Dalle righe di un estratto ai movimenti: su quale conto, quali ci sono già, cosa si scrive, come si torna indietro. Fuori dalla schermata,
/// così si prova.
enum ImportEstratto {

    enum Stato: Equatable {
        case nuova
        /// Completa un movimento che c'è già: uno scontrino, un pagamento previsto, il saldo della carta visto dal conto.
        case completa(Movimento)
        /// Già arrivata dalla banca o da un altro file.
        case presente
        case eliminata
        /// Il file mescola più valute: questa riga è di un altro conto.
        case altraValuta
    }

    struct Voce: Identifiable {
        /// Posizione nel file.
        let id: Int
        /// Com'è nel file: da qui viene l'identificativo, anche se poi l'utente corregge la data o l'importo.
        let originale: ParserEstratto.Riga
        var riga: ParserEstratto.Riga
        var suggerimento: Suggerimento
        var stato: Stato
        /// L'utente ha detto se importarla; nil = decide l'app, che può cambiare idea se cambia il conto.
        var scelta: Bool?
        /// L'utente ha corretto nome, tipo o categoria.
        var corretta = false
        /// Quello che c'è già, se è `.presente`.
        var movimento: Movimento?

        var inclusa: Bool {
            if let scelta { return scelta }
            if case .completa = stato { return true }
            return stato == .nuova
        }
    }

    // MARK: Riconoscere il file e il conto

    /// Il contenuto di un file che non è un PDF: un CSV, o righe di testo (la tabella torna vuota). Una tabella di cui non si capiscono le colonne resta
    /// una tabella, e si chiede: come testo perderebbe gli importi senza decimali, e i segni sarebbero tirati a indovinare.
    static func leggi(testo: String, nomeFile: String, in context: ModelContext) -> (letto: EstrattoLetto, tabella: [[String]], colonne: ParserEstratto.Mappatura) {
        let separatore = ParserEstratto.separatore(di: testo), tabella = ParserEstratto.righeCSV(testo, separatore: separatore)
        if let broker = FileBroker.leggi(tabella, nomeFile: nomeFile) { return (broker, [], .init()) }
        var colonne = ParserEstratto.proponiMappatura(righe: tabella, separatore: separatore), letto = leggi(tabella, colonne: colonne, nomeFile: nomeFile)
        // lo stesso formato è già stato importato: vale come l'utente aveva sistemato le colonne
        let formato = letto.firma.prefix { $0 != ":" } + ":"
        for p in (try? context.fetch(FetchDescriptor<ProfiloImport>())) ?? [] where p.ultimaImportazione != nil && p.firmaIntestazione.hasPrefix(formato) {
            let sue = ParserEstratto.Mappatura(p), prova = leggi(tabella, colonne: sue, nomeFile: nomeFile)
            if prova.firma == p.firmaIntestazione { (colonne, letto) = (sue, prova); break }
        }
        guard letto.estratto.righe.isEmpty else { return (letto, tabella, colonne) }
        if testo.first == "<" { return (EstrattoLetto(nomeFile: nomeFile), [], colonne) }   // un XML (camt.053) non ha colonne da scegliere
        let larghezza = tabella.map(\.count).max() ?? 0, èTabella = separatore != "," && larghezza >= 3 && tabella.count { $0.count == larghezza } > 1
        let e = èTabella ? ParserEstratto.Estratto() : ParserEstratto.leggi(testo)
        return e.righe.isEmpty && larghezza >= 3 ? (letto, tabella, colonne) : (EstrattoLetto(nomeFile: nomeFile, estratto: e), [], colonne)
    }

    /// Una tabella CSV letta con quelle colonne. Periodo e numero della carta, se ci sono, stanno nelle righe prima dell'intestazione.
    static func leggi(_ tabella: [[String]], colonne m: ParserEstratto.Mappatura, nomeFile: String) -> EstrattoLetto {
        var e = ParserEstratto.leggi(tabella.prefix(m.righeDaSaltare).map { $0.joined(separator: " ") }.joined(separator: "\n"), formato: m.formatoData)
        e.sospette = []
        e.righe = ParserEstratto.applica(m, righe: tabella)
        let saldi = ParserEstratto.saldi(m, righe: tabella, movimenti: e.righe)
        (e.saldoIniziale, e.saldoFinale) = (saldi?.iniziale, saldi?.finale)
        let intestazione = tabella.indices.contains(m.righeDaSaltare) ? tabella[m.righeDaSaltare] : []
        // c'è chi scrive l'IBAN del conto in testa a ogni riga
        let primaColonna = Set(tabella.dropFirst(m.righeDaSaltare + 1).compactMap(\.first).filter { !$0.isEmpty }.map(Classificatore.ibanPulito))
        if e.iban == nil, intestazione.first.map(ParserEstratto.normalizza) == "iban", primaColonna.count == 1, let suo = primaColonna.first, Classificatore.ibanValido(suo) { e.iban = suo }
        e.valuta = ParserEstratto.valuta(tabella.prefix(m.righeDaSaltare + 1).map { $0.joined(separator: " ") }.joined(separator: "\n"))
        e = ParserEstratto.conValuta(e)
        return EstrattoLetto(nomeFile: nomeFile, estratto: e, firma: firma(e, colonne: ParserEstratto.firma(intestazione: intestazione)), colonne: m, nonLette: ParserEstratto.righeNonLette(m, righe: tabella))
    }

    /// "pdf:nomeemittente:11001", o le colonne del CSV con la valuta e le cifre: la stessa banca dà un file uguale per ogni conto.
    static func firma(_ e: ParserEstratto.Estratto, colonne: String? = nil) -> String {
        let valute = Set(e.righe.compactMap(\.valuta)), valuta = valute.isEmpty ? e.valuta : valute.count == 1 ? valute.first : nil
        return [colonne ?? "pdf:" + Classificatore.chiave(e.emittente), valuta ?? "", e.iban ?? e.cifre].joined(separator: ":")
    }

    /// Il conto di questo estratto. `sicuro`: riconosciuto senza dubbi. Se non c'è, una bozza non ancora salvata col nome dell'emittente.
    /// `partenza`: il conto dalla cui pagina si importa. Vale se il file non dice chiaramente che è di un altro.
    static func conto(per e: EstrattoLetto, da partenza: Conto? = nil, in context: ModelContext) -> (conto: Conto, sicuro: Bool) {
        let conti = ((try? context.fetch(FetchDescriptor<Conto>(sortBy: [SortDescriptor(\.ordine)]))) ?? []).filter { !$0.archiviato && $0.tipo != .contanti }
        let profili = (try? context.fetch(FetchDescriptor<ProfiloImport>())) ?? []
        let profilo = profili.first { $0.firmaIntestazione == e.firma }, annullato = profilo != nil && profilo?.conto == nil
        if let c = profilo?.conto, !c.archiviato { return (c, true) }
        if e.estratto.broker, let c = conti.first(where: { Classificatore.chiave($0.nome + " " + $0.istituto).contains(Classificatore.chiave(e.estratto.emittente)) }) { return (c, true) }
        func finisce(_ c: Conto, _ cifre: String) -> Bool { !cifre.isEmpty && c.iban.map(Classificatore.ibanPulito)?.hasSuffix(cifre) == true }
        if let c = conti.first(where: { finisce($0, e.estratto.iban ?? e.estratto.cifre) }) { return (c, true) }
        // la stessa carta, o lo stesso numero di conto, in un file di un altro formato: la banca l'ha cambiato, o prima era un PDF
        let cifre = e.estratto.cifre
        if !cifre.isEmpty, let c = profili.first(where: { ($0.conto?.tipo == .carta || cifre.count > 5) && $0.conto?.archiviato == false && $0.firmaIntestazione.hasSuffix(":" + cifre) })?.conto { return (c, true) }
        let daWallet = Pagamenti.carta(di: e.estratto.righe, in: context)
        if let w = daWallet, w.acquisti >= 2 { return (w.conto, !annullato) }   // uno solo può essere un caso

        let emittente = Classificatore.chiave(e.estratto.emittente)
        let sue = emittente.isEmpty ? [] : conti.filter { $0.tipo == .carta && Classificatore.chiave($0.nome + " " + $0.istituto).contains(emittente) }
        if let c = partenza, sue.contains(where: { $0 === c }) { return (c, true) }
        // una carta creata a mano e mai usata per un estratto; quelle che ne hanno già uno hanno altre cifre
        if let c = sue.first(where: { c in !profili.contains { $0.conto === c } }) { return (c, !annullato) }
        let nuovo = bozza(e, ordine: (conti.map(\.ordine).max() ?? 0) + 1)
        if let c = partenza { return (c, emittente.isEmpty && c.valuta == nuovo.valuta) }
        if let w = daWallet { return (w.conto, false) }
        if !sue.isEmpty { nuovo.nome += " " + cifre }
        return (nuovo, false)
    }

    /// Un conto nuovo, non ancora salvato, come lo dice l'estratto.
    static func bozza(_ e: EstrattoLetto, ordine: Int) -> Conto {
        let emittente = e.estratto.emittente, carta = !e.estratto.broker && (!emittente.isEmpty || e.estratto.carta || e.colonne?.invertiSegno == true)
        let c = Conto(nome: !emittente.isEmpty ? emittente : carta ? String(localized: "Carta") : String(localized: "Conto"), tipo: carta ? .carta : .corrente, istituto: emittente, ordine: ordine)
        let righe = Dictionary(grouping: e.estratto.righe.compactMap(\.valuta)) { $0 }   // di un file con più valute, quella di più righe
        c.valuta = righe.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key ?? e.estratto.valutaProbabile
        c.iban = e.estratto.iban   // così i bonifici da e verso questo conto si riconoscono
        return c
    }

    /// Prima di questo estratto ne manca uno: il saldo da cui parte non è quello con cui si era chiuso l'ultimo importato. Una carta che
    /// parte da zero non dice niente: c'è chi non scrive il pagamento del mese prima.
    static func mancaIlPrecedente(_ e: EstrattoLetto, su conto: Conto) -> Bool {
        guard let parte = e.estratto.saldoIniziale, parte != 0 || conto.tipo != .carta, let chiuso = conto.importazioni.filter({ $0.al < e.al && !$0.aZero }).max(by: { $0.al < $1.al })?.saldoFinale else { return false }
        return abs(parte - chiuso) >= 0.005
    }

    // MARK: Confronto con ciò che c'è già

    /// Cosa sa l'app di una riga. Le carte lasciano un vuoto largo tra il negozio e la città.
    static func dati(_ r: ParserEstratto.Riga, carta: Bool) -> DatiMovimento {
        let parti = r.descrizione.components(separatedBy: "  ").filter { !$0.isEmpty }
        return DatiMovimento(descrizione: r.descrizione.split(separator: " ").joined(separator: " "), importo: r.importo, controparte: r.controparte ?? (carta && parti.count > 1 ? parti[0] : nil),
                             mcc: r.mcc, iban: r.iban, codiceOperazione: r.codice, mestiere: r.dettaglio.isEmpty ? nil : r.dettaglio)
    }

    /// I due file raccontano gli stessi giorni. Due estratti di fila si toccano per un giorno o due: ne devono avere in comune almeno metà del più
    /// corto. Un elenco di movimenti senza saldi, scaricato quando capita, non comincia dove finisce un estratto: basta che si sovrappongano.
    private static func stessiGiorni(_ i: Importazione, _ dal: Date, _ al: Date, saldo: Double?) -> Bool {
        func giorni(_ da: Date, _ a: Date) -> Int { Abbinamento.giorni(da: da, a: a) + 1 }
        let comuni = giorni(max(i.dal, dal), min(i.al, al))
        return comuni > 0 && (i.saldoFinale == nil || saldo == nil || comuni * 2 >= min(giorni(i.dal, i.al), giorni(dal, al)))
    }

    static func identificativo(_ r: ParserEstratto.Riga) -> String { "file:" + ParserEstratto.impronta(data: r.data, importo: r.importo, descrizione: r.descrizione) }
    /// Il giorno scritto nella riga del file da cui viene un movimento, o che l'ha completato: Wallet e gli scontrini hanno quello dell'acquisto, qualche
    /// giorno prima. Lo conferma l'identificativo; nil se l'utente ne ha cambiato la cifra, o il giorno di molto.
    static func giorno(di m: Movimento) -> Date? {
        guard let id = m.idEsterno, id.hasPrefix("file:") else { return nil }
        let suo = identificativo(id), descrizione = m.descrizioneOriginale, importo = Abbinamento.nelConto(m)
        return (0...2 * Abbinamento.giorniAddebito).lazy.map { m.data.aggiungendo(giorni: $0 % 2 == 0 ? -$0 / 2 : ($0 + 1) / 2) }
            .first { identificativo(ParserEstratto.Riga(data: $0, descrizione: descrizione, importo: importo)) == suo }
    }
    /// Quello della riga da cui viene un movimento, senza ciò che lo distingue da una uguale. Gli altri id restano come sono.
    static func identificativo(_ id: String) -> String { id.hasPrefix("file:") ? String(id.prefix { $0 != "#" && $0 != "+" }) : id }

    /// Classifica le righe e dice quali ci sono già. `precedenti`: le voci mostrate finora, di cui restano le correzioni e le scelte dell'utente.
    /// Un movimento salvato vale per una riga sola: due caffè uguali restano due.
    static func voci(_ e: EstrattoLetto, su conto: Conto, precedenti: [Voce] = [], in context: ModelContext) -> [Voce] {
        let righe = e.estratto.righe, schedario = Schedario(context), carta = conto.tipo == .carta, nuovoConto = conto.modelContext == nil
        var stati = righe.map { $0.valuta ?? conto.valuta == conto.valuta ? Stato.nuova : .altraValuta }
        var usati: Set<PersistentIdentifier> = [], trovati: [Int: Movimento] = [:]
        func assegna(_ i: Int, _ m: Movimento) { stati[i] = .presente; trovati[i] = m; usati.insert(m.persistentModelID) }

        if !nuovoConto, let primo = righe.map(\.data).min(), let ultimo = righe.map(\.data).max() {
            let impronte = righe.map { Impronta(riferimento: nil, giorno: $0.data, importo: $0.importo, testo: $0.descrizione) }
            var eliminati = Eliminati.di(conto)
            // L'estratto di una carta ha solo movimenti che nessun altro ha: due acquisti uguali a cavallo di due mesi sono due. Se invece quei
            // giorni erano già coperti (lo stesso estratto, il CSV dell'ultima settimana) le righe vanno riconosciute
            if e.estratto.emittente.isEmpty || e.estratto.broker || conto.importazioni.contains(where: { !$0.aZero && stessiGiorni($0, e.dal, e.al, saldo: e.estratto.saldoFinale) }) {
                // conta da quale estratto vengono, non dove l'utente li ha spostati poi
                let spostati = Set(conto.importazioni.flatMap { movimenti(di: $0.codice, in: context) }.filter { $0.conto !== conto })
                let daFile = (conto.movimenti + spostati).filter { ($0.idEsterno ?? "").hasPrefix("file:") }
                // prima l'identificativo: l'utente può aver corretto data e importo, anche di uno che poi ha eliminato
                var perId = Dictionary(grouping: daFile) { identificativo($0.idEsterno ?? "") }
                for i in righe.indices where stati[i] == .nuova {
                    let id: String = identificativo(righe[i])
                    if let m = perId[id]?.popLast() { assegna(i, m) } else if let j = eliminati.firstIndex(where: { $0.riferimento == id }) { eliminati.remove(at: j); stati[i] = .eliminata }
                }
                let liberi = daFile.filter { !usati.contains($0.persistentModelID) }, restanti = righe.indices.filter { stati[$0] == .nuova }
                var restano = eliminati.map(Optional.some)
                for (i, j) in zip(restanti, Riconoscimento.abbina(letti: restanti.map { impronte[$0] }, salvati: liberi.map(Impronta.init) + eliminati)) {
                    if let j { if j < liberi.count { assegna(i, liberi[j]) } else { stati[i] = .eliminata; restano[j - liberi.count] = nil } }
                }
                eliminati = restano.compactMap { $0 }
            }
            // arrivati dalla banca collegata: vale ciò che ha detto lei, non ciò che l'utente ha corretto, spostato o eliminato poi. Uno dei due può avere il
            // giorno dell'acquisto e l'altro quello in cui è stato registrato: prima lo stesso giorno, poi i più vicini
            let fine = ultimo.aggiungendo(giorni: Abbinamento.giorniAddebito)
            var banca: [(m: Movimento?, impronta: Impronta)] = (Riconoscimento.salvati(conto, da: primo, a: fine, in: context) + Riconoscimento.spostati(conto, da: primo, a: fine, in: context)).map { ($0, Impronta($0)) }
            banca += eliminati.filter { !($0.riferimento ?? "").hasPrefix("file:") }.map { (nil, $0) }
            for distanza in 0...Abbinamento.giorniAddebito {
                for i in righe.indices where stati[i] == .nuova {
                    guard let j = banca.firstIndex(where: { $0.impronta.centesimi == impronte[i].centesimi && abs($0.impronta.giorno - impronte[i].giorno) == distanza
                        && (Abbinamento.registrato(righe[i].data, $0.impronta.data) || Abbinamento.registrato($0.impronta.data, righe[i].data)) }) else { continue }
                    guard let m = banca.remove(at: j).m else { stati[i] = .eliminata; continue }
                    // di quel movimento la banca aveva detto solo data e importo: il file dice che cos'era
                    if m.muto, righe[i].descrizione.contains(where: \.isLetter) { stati[i] = .completa(m); usati.insert(m.persistentModelID) } else { assegna(i, m) }
                }
            }
        }
        // dalla più vecchia, come per la banca: di due caffè uguali lo scontrino è del primo, anche se il file comincia dall'ultimo. Prima le righe col nome
        // del negozio: «SUMUP *ROSSI MARIO» può essere chiunque, e prende ciò che resta
        for colNome in [true, false] {
            for i in righe.indices.sorted(by: { (righe[$0].data, $0) < (righe[$1].data, $1) }) where stati[i] == .nuova {
                let r = righe[i], d = dati(r, carta: carta), nome = d.controparte ?? d.descrizione
                guard let m = Abbinamento.movimentoEsistentePer(importo: r.importo, data: r.data, certa: carta, conto: nuovoConto ? nil : conto, descrizione: nome,
                                                                acquisto: Abbinamento.daCassa(d), escludendo: usati, in: context),
                      !nuovoConto || m.conto == nil,   // un conto appena nato non ha niente in sospeso: vale solo ciò che non ha ancora un conto
                      !colNome || Abbinamento.distanzaNomi(m.titolo + " " + m.descrizioneOriginale, nome) == 0 else { continue }
                stati[i] = .completa(m)
                usati.insert(m.persistentModelID)
            }
        }
        return righe.indices.map { i in
            let r = righe[i], d = dati(r, carta: carta)
            if precedenti.indices.contains(i), precedenti[i].originale == r, precedenti[i].corretta || precedenti[i].riga != r {
                var v = precedenti[i]
                (v.stato, v.movimento) = (stati[i], trovati[i])
                return v
            }
            return Voce(id: i, originale: r, riga: r, suggerimento: r.titoli.map { FileBroker.suggerimento($0, con: schedario) } ?? Classificatore.suggerisci(d, con: schedario, su: conto), stato: stati[i], scelta: precedenti.indices.contains(i) ? precedenti[i].scelta : nil, movimento: trovati[i])
        }
    }

    // MARK: Correzioni

    /// Il segno era sbagliato (un PDF senza Dare e Avere): se l'utente non ha ancora scelto cos'è si classifica di nuovo.
    static func inverti(_ v: inout Voce, su conto: Conto, in context: ModelContext) {
        v.riga.importo = -v.riga.importo
        if !v.corretta { v.suggerimento = Classificatore.suggerisci(dati(v.riga, carta: conto.tipo == .carta), con: Schedario(context), su: conto) }
        else if v.suggerimento.tipo == .entrata, v.riga.importo < 0 { v.suggerimento.tipo = .spesa; v.suggerimento.categoria = nil; v.suggerimento.sottocategoria = "" }
    }

    /// Cambia il tipo. Un'entrata è sempre positiva; una spesa col segno più resta tale, perché è il rimborso di un negozio.
    static func imposta(_ tipo: TipoMovimento, in v: inout Voce) {
        v.suggerimento.tipo = tipo
        if tipo == .entrata { v.riga.importo = abs(v.riga.importo) }
        if v.suggerimento.categoria?.tipo != (tipo == .entrata ? .entrata : .spesa) || tipo == .giroconto || tipo == .investimento { v.suggerimento.categoria = nil; v.suggerimento.sottocategoria = "" }
        v.suggerimento.conContanti = v.suggerimento.conContanti && tipo == .giroconto
        v.corretta = true
    }

    /// La correzione di una riga vale per quelle dello stesso esercente non ancora toccate, tranne dove dietro un nome c'è di tutto. Se è
    /// un'entrata che il file aveva scritto col meno, lo sono anche le altre.
    static func estendi(_ v: Voce, a voci: inout [Voce]) {
        guard v.corretta, !v.suggerimento.chiave.isEmpty, !ArchivioEsercenti.contenitori.contains(v.suggerimento.chiave) else { return }
        let entrata = v.suggerimento.tipo == .entrata, positiva = (entrata ? v.originale : v.riga).importo > 0
        for i in voci.indices where voci[i].id != v.id && !voci[i].corretta && voci[i].suggerimento.chiave == v.suggerimento.chiave && (voci[i].riga.importo > 0) == positiva {
            voci[i].suggerimento = v.suggerimento
            if entrata { voci[i].riga.importo = abs(voci[i].riga.importo) }
            voci[i].corretta = true
        }
    }

    /// Quanto manca perché i saldi stampati tornino con le voci: conta tutto ciò che l'estratto dice, anche se c'è già.
    static func differenza(_ e: EstrattoLetto, _ voci: [Voce]) -> Double? { e.estratto.differenza(voci.filter { $0.scelta != false }.map(\.riga.importo)) }

    /// Righe da guardare quando i saldi non tornano: quella con metà della differenza ha il segno al contrario, quella con tutta la differenza
    /// forse non è un movimento.
    static func daGuardare(_ e: EstrattoLetto, _ voci: [Voce]) -> (segno: [Voce], inPiu: [Voce]) {
        guard let d = differenza(e, voci), d != 0 else { return ([], []) }
        let contate = voci.filter { $0.scelta != false }
        return (contate.filter { ($0.riga.importo * 2 + d).centesimi == 0 }, contate.filter { ($0.riga.importo + d).centesimi == 0 })
    }

    // MARK: Importazione

    /// Il conto dell'estratto da cui viene un movimento, anche se poi l'utente l'ha spostato.
    static func conto(da m: Movimento) -> Conto? {
        guard let codice = m.importazione.split(separator: " ").first.map(String.init) else { return nil }
        return (try? m.modelContext?.fetch(FetchDescriptor<Importazione>(predicate: #Predicate { $0.codice == codice })))?.first?.conto
    }

    /// Quelli che vengono da un'importazione. Una riga che c'è in due file ne ha i due codici, uno dopo l'altro: annullato uno, resta dell'altro.
    private static func movimenti(di codice: String, in context: ModelContext) -> [Movimento] {
        codice.isEmpty ? [] : ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.importazione.contains(codice) }))) ?? []).filter { !$0.isDeleted }
    }

    /// In coda all'identificativo di un movimento che c'era già e che l'estratto ha solo completato.
    static let completata = "+"

    /// Scrive le voci incluse. Se il conto è una bozza nasce adesso.
    @discardableResult
    static func importa(_ e: EstrattoLetto, _ viste: [Voce], su conto: Conto, in context: ModelContext) -> Importazione {
        // mentre l'anteprima era aperta possono essere arrivati la banca o uno scontrino: si riguarda che cosa c'è già
        let voci = voci(e, su: conto, precedenti: viste, in: context)
        if conto.modelContext == nil {
            context.insert(conto)
            if e.estratto.broker { conto.saldoIniziale = e.resto.centesimi }
        }
        let incluse = voci.filter(\.inclusa), contate = voci.filter { $0.scelta != false }
        let i = Importazione(nomeFile: e.nomeFile, dal: e.dal, al: e.al, righe: incluse.count, totale: contate.reduce(0) { $0 + $1.riga.importo }.centesimi, saldoFinale: e.estratto.saldoFinale, conto: nil)
        context.insert(i)
        // il saldo scritto a mano, che quello stampato sostituisce: il codice se lo ricorda, così annullando torna
        if let giorno = conto.saldoInizialeData, !conto.importazioni.contains(where: { $0.al.fineGiorno == giorno }) { i.codice += "=\(conto.saldoIniziale)=\(giorno.timeIntervalSinceReferenceDate)" }
        // quel periodo era stato detto a zero: invece l'estratto c'era
        for z in Array(conto.importazioni) where z.aZero && Abbinamento.giorni(da: max(z.dal, e.dal), a: min(z.al, e.al)) * 2 >= Abbinamento.giorni(da: z.dal, a: z.al) { z.conto = nil; context.delete(z) }
        i.conto = conto

        let schedario = Schedario(context), carta = conto.tipo == .carta
        var presi: Set<String> = []
        /// Due righe uguali sono due movimenti: "file:abc", "file:abc#1".
        func libero(_ base: String) -> String {
            for n in 0... {
                let id = n == 0 ? base : base + "#\(n)", cercato: String? = id, completato: String? = id + completata
                if presi.contains(id) || ((try? context.fetchCount(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno == cercato || $0.idEsterno == completato }))) ?? 0) > 0 { continue }
                presi.insert(id)
                return id
            }
            return base
        }
        for v in incluse {
            let d = dati(v.riga, carta: carta), id = libero(identificativo(v.originale))
            var s = v.suggerimento
            if v.corretta, v.originale.titoli == nil {
                // imparare solo ciò che l'app avrebbe sbagliato con la riga giusta: aver corretto un segno o una data non è una regola
                let suo = Classificatore.suggerisci(d, con: schedario, su: conto)
                if s.tipo != suo.tipo || s.categoria !== suo.categoria || s.sottocategoria != suo.sottocategoria || s.titolo != suo.titolo {
                    if !ArchivioEsercenti.contenitori.contains(suo.chiave) {
                        Classificatore.impara(chiave: suo.chiave, tipo: s.tipo, categoria: s.categoria, sottocategoria: s.sottocategoria, titolo: s.titolo, in: context)
                        schedario.ricorda(Classificatore.regola(chiave: suo.chiave, ambito: .descrizioneBanca, in: context))
                    }
                    s.fonte = .utente
                } else { s.fonte = suo.fonte }   // corretta insieme a un'altra dello stesso negozio: la regola c'è già
                s.chiave = suo.chiave
            }
            func titoli(_ m: Movimento) { if let t = v.originale.titoli { FileBroker.registra(t, di: m, piattaforma: e.estratto.emittente, in: context) } }
            if case .completa(let m) = v.stato, m.esiste, m.muto {
                Abbinamento.spiega(m, d, s, con: schedario, in: context)
                m.importazione = i.codice
                titoli(m)
                continue
            }
            if case .completa(let m) = v.stato, m.esiste {
                let unica = e.estratto.righe.count { $0.importo == v.riga.importo } == 1 || Abbinamento.giorni(da: m.data, a: v.riga.data) == 0
                Abbinamento.unisci(m, d, idEsterno: id + completata, conto: conto, impara: unica, con: schedario, in: context)
                m.importazione = i.codice
                // senza scontrino c'era solo il nome detto da Wallet: vale ciò che l'utente ha appena corretto
                if v.corretta, m.scontrino == nil { (m.tipo, m.categoria, m.sottocategoria, m.titolo, m.fonte) = (s.tipo, s.categoria, s.sottocategoria, s.titolo, s.fonte) }
                continue
            }
            let m = Sincronizzazione.creaMovimento(d, data: v.riga.data, idEsterno: id, conto: conto, origine: .estratto, suggerimento: s, con: schedario, in: context)
            m.importazione = i.codice
            titoli(m)
        }

        for m in voci.filter({ !$0.inclusa }).compactMap(\.movimento) where !m.importazione.isEmpty { m.importazione += " " + i.codice }
        if e.estratto.broker { FileBroker.archiviaVenduti(e.estratto.righe, piattaforma: e.estratto.emittente, in: context) }

        let p = profilo(e.firma, in: context) ?? {
            let nuovo = ProfiloImport(nome: e.nomeFile)
            nuovo.firmaIntestazione = e.firma
            context.insert(nuovo)
            return nuovo
        }()
        p.conto = conto
        p.ultimaImportazione = e.al
        if let c = e.colonne { c.scrivi(in: p) }

        // il saldo stampato vale più della somma dei movimenti: da lì in poi nessuno scarto si accumula. Il debito di una carta non è il saldo di un conto,
        // nemmeno se l'utente ha scelto quello
        if conto.ebAccountUid == nil, carta || e.estratto.emittente.isEmpty, let finale = e.estratto.saldoFinale, differenza(e, voci) == 0, e.al.fineGiorno > conto.saldoInizialeData ?? .distantPast {
            conto.saldoIniziale = finale
            conto.saldoInizialeData = e.al.fineGiorno
        }
        if carta { Abbinamento.sistemaPagamenti(dal: e.dal, in: context) }
        try? context.save()
        return i
    }

    static func profilo(_ firma: String, in context: ModelContext) -> ProfiloImport? {
        try? context.fetch(FetchDescriptor<ProfiloImport>(predicate: #Predicate { $0.firmaIntestazione == firma })).first
    }

    /// Come se quell'estratto non fosse mai stato importato: i suoi movimenti spariscono senza finire tra gli eliminati (si può importare di
    /// nuovo, magari sul conto giusto), quelli che ha solo completato tornano ad aspettare, gli addebiti della carta tornano spese.
    static func annulla(_ i: Importazione, in context: ModelContext) {
        let codice = i.codice, conto = i.conto, dal = i.dal, al = i.al, saldo = i.saldoFinale
        for m in movimenti(di: codice, in: context) {
            m.importazione = m.importazione.split(separator: " ").filter { $0 != codice }.joined(separator: " ")
            // resta se ce l'ha un altro file, o se intanto l'ha confermato la banca: quello di un mese fa non lo rimanderebbe più
            if m.importazione.isEmpty, Abbinamento.dimentica(m, in: context) { continue }   // di nuovo solo data e importo, come l'aveva mandato la banca
            guard m.importazione.isEmpty, (m.idEsterno ?? "").hasPrefix("file:") else { continue }
            guard (m.idEsterno ?? "").hasSuffix(completata) else { Contabilita.elimina(m, ricorda: false, in: context); continue }
            let corretta = giorno(di: m) == nil
            (m.descrizioneOriginale, m.chiave, m.mcc, m.ibanControparte, m.codiceOperazione) = ("", "", nil, nil, nil)
            // l'entrata sulla carta l'aveva creata il pagamento visto dal conto; uno scontrino aspetta di nuovo l'addebito, su qualunque conto
            m.idEsterno = conto?.tipo == .carta && m.scontrino == nil && m.origine != .applePay ? Abbinamento.altraMeta(di: m, in: context)?.idEsterno.map { Abbinamento.prefissoSaldoCarta + $0 } : nil
            if m.scontrino != nil || m.origine == .applePay || m.origine == .scontrino { Pagamenti.riapri(m, corretta: corretta, in: context) }
        }
        i.conto = nil
        context.delete(i)
        if conto.map(Portafoglio.èBroker) == true { try? context.save(); FileBroker.togliVuoti(in: context) }
        guard let conto else { try? context.save(); return }
        if saldo != nil, conto.saldoInizialeData == al.fineGiorno {
            // quello dell'estratto prima, o quello scritto a mano, o la somma dei movimenti: il debito con cui cominciava questo può essere di un'altra carta
            let prima = conto.importazioni.filter { $0.saldoFinale != nil }.max { $0.al < $1.al }, aMano = codice.split(separator: "=").dropFirst().compactMap { Double($0) }
            conto.saldoIniziale = prima?.saldoFinale ?? aMano.first ?? 0
            conto.saldoInizialeData = prima?.al.fineGiorno ?? aMano.dropFirst().first.map(Date.init(timeIntervalSinceReferenceDate:))
        }
        // il file era su un conto sbagliato, o era letto male: la prossima volta si chiede
        if conto.importazioni.isEmpty { conto.profiliImport.forEach { $0.conto = nil } }
        if conto.tipo == .carta { Abbinamento.riapriPagamenti(di: conto, dal: dal, in: context) }
        try? context.save()
    }

    // MARK: Estratti che mancano

    /// Un periodo di cui nessuno ha ancora portato il file.
    struct Mancante: Identifiable {
        let conto: Conto
        let dal: Date, al: Date
        /// Saltato tra due estratti che ci sono; se no è quello nuovo.
        let inMezzo: Bool
        /// Lo dicono i saldi: in quei giorni qualcosa è successo.
        var daiSaldi = false
        /// Acquisti ed entrate di quei giorni che l'app conosce già, da Apple Pay o dagli scontrini: non è un periodo a zero.
        var noti: Int { conto.movimenti.filter { $0.tipo != .giroconto && $0.data >= dal && $0.data <= al.fineGiorno }.count }
        var id: String { "\(conto.persistentModelID.hashValue)-\(dal.timeIntervalSince1970)" }
    }

    /// I conti e le carte che si aggiornano solo coi file, e il loro ultimo estratto. Continuano a mancare finché l'utente non importa, non dice che
    /// quel periodo è a zero o non archivia il conto: un silenzio sembrerebbe un mese senza spese.
    private static func daFile(in context: ModelContext) -> [(conto: Conto, ultimo: Importazione)] {
        let contanti = TipoConto.contanti.rawValue
        return ((try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { $0.tipoRaw != contanti && !$0.archiviato && $0.ebAccountUid == nil }, sortBy: [SortDescriptor(\.ordine)]))) ?? [])
            .compactMap { c in c.importazioni.max { $0.al < $1.al }.map { (c, $0) } }
    }

    /// Quando si chiude l'estratto dopo questo: un mese dopo, o tre se copriva un trimestre. L'elenco degli ultimi tre mesi in CSV non è un estratto
    /// trimestrale: si scarica quando si vuole. Chi chiude l'ultimo giorno del mese lo fa sempre. Se intanto il conto l'ha letto la banca, è il primo
    /// che si chiude dopo l'ultima lettura.
    static func prossimaChiusura(dopo i: Importazione) -> Date {
        let trimestre = (80...100).contains(Abbinamento.giorni(da: i.dal, a: i.al)) && i.conto?.profiliImport.contains { $0.firmaIntestazione.hasPrefix("pdf:") } == true, mesi = trimestre ? 3 : 1
        var al = i.al
        repeat {
            let domani = al.aggiungendo(giorni: 1)
            al = domani.giorno == 1 ? domani.aggiungendo(mesi: mesi).aggiungendo(giorni: -1) : al.aggiungendo(mesi: mesi)
        } while al <= i.conto?.ultimaSync ?? .distantPast
        return al
    }

    /// Quando ricordarlo: l'estratto nuovo esce un paio di giorni dopo la chiusura. Poi una volta al mese, finché manca.
    static func promemoria(dopo i: Importazione) -> [Date] {
        let chiusura = calendario.startOfDay(for: prossimaChiusura(dopo: i))
        return ([3, 10] + (1...60).map { 10 + $0 * 30 }).map { chiusura.aggiungendo(giorni: $0).addingTimeInterval(10 * 3_600) }
    }

    /// Tra due estratti ne è stato saltato uno. Se scrivono i saldi: i giorni non si toccano, il secondo non parte da dove si era chiuso il primo, e
    /// ciò che l'app sa di quei giorni non lo spiega. Vale anche se quel periodo era stato detto a zero e il saldo arrivato dopo lo smentisce; ridetto a
    /// zero sapendolo, non si chiede più. Senza saldi parlano i giorni: quando il secondo comincia, un altro si era già chiuso.
    static func buchi(_ c: Conto) -> [(dal: Date, al: Date, daiSaldi: Bool)] {
        guard c.tipo != .contanti, let context = c.modelContext else { return [] }   // lì ogni importazione è un conteggio
        let tutte = c.importazioni, estratti = tutte.filter { !$0.aZero }.sorted { $0.al < $1.al }
        return estratti.compactMap { dopo in
            guard let finale = dopo.saldoFinale, let prima = estratti.last(where: { $0.al < dopo.al && $0.saldoFinale != nil }) else {
                guard let ultimo = tutte.filter({ $0.dal < dopo.dal }).max(by: { $0.al < $1.al }) else { return nil }
                // un estratto può cominciare con qualche acquisto di prima, registrato in ritardo; un elenco di pochi giorni comincia dal suo primo movimento
                let interi = [ultimo, dopo].allSatisfy { Abbinamento.giorni(da: $0.dal, a: $0.al) >= 25 }
                return dopo.dal > prossimaChiusura(dopo: ultimo).aggiungendo(giorni: interi ? -7 : 0) ? (ultimo.al, dopo.dal, false) : nil
            }
            let parte = finale - dopo.totale, daZero = c.tipo == .carta && abs(parte) < 0.005   // c'è chi non scrive il pagamento del mese prima
            guard Abbinamento.giorni(da: prima.al, a: dopo.dal) > 7, abs(parte - prima.saldoFinale!) >= 0.005 else { return nil }
            let noti = Contabilita.movimenti(da: calendario.startOfDay(for: prima.al).aggiungendo(giorni: 1), a: calendario.startOfDay(for: dopo.dal), in: context).filter { $0.conto === c }
            if !daZero, abs(noti.reduce(prima.saldoFinale!) { $0 + Abbinamento.nelConto($1) } - parte) < 0.005 { return nil }
            // detta a zero, una carta che riparte da zero è stata solo pagata
            if let detto = tutte.filter({ $0.aZero && $0.dal > prima.al && $0.al < dopo.dal }).map(\.data).max(), daZero || detto >= dopo.data { return nil }
            return (prima.al, dopo.dal, true)
        }
    }

    /// Di un conto l'ultimo saltato: sistemato quello, si dice quello prima.
    static func mancanti(in context: ModelContext, oggi: Date = Date()) -> [Mancante] {
        daFile(in: context).flatMap { c, ultimo in
            (buchi(c).last.map { [Mancante(conto: c, dal: $0.dal.aggiungendo(giorni: 1), al: $0.al.aggiungendo(giorni: -1), inMezzo: true, daiSaldi: $0.daiSaldi)] } ?? [])
                + (promemoria(dopo: ultimo)[0] <= oggi ? [Mancante(conto: c, dal: calendario.startOfDay(for: max(ultimo.al, c.ultimaSync ?? .distantPast)).aggiungendo(giorni: 1), al: prossimaChiusura(dopo: ultimo), inMezzo: false)] : [])
        }
    }

    /// In quel periodo non è successo niente: vale come un estratto vuoto, e si annulla come gli altri.
    static func segnaAZero(_ m: Mancante, in context: ModelContext) {
        context.insert(Importazione(nomeFile: "", dal: calendario.startOfDay(for: m.dal), al: calendario.startOfDay(for: m.al), righe: 0, totale: 0, conto: m.conto))
        try? context.save()
    }

    /// Gli estratti che mancano, e gli addebiti di carte di cui l'app non ha il dettaglio.
    static func avvisi(in context: ModelContext, oggi: Date = Date()) -> [Avviso] {
        let mancanti = mancanti(in: context, oggi: oggi)
        let estratti = mancanti.map { m in
            Avviso(id: "\(m.inMezzo ? "buco" : "estratto")-\(m.conto.nome)-\(EnableBanking.giornoISO(m.dal.aggiungendo(giorni: -1)))", gravita: .daGuardare, icona: m.conto.tipo.icona,
                   testo: m.inMezzo ? String(localized: "\(m.conto.nome): manca l'estratto tra il \(m.dal.aggiungendo(giorni: -1).giornoMese) e il \(m.al.aggiungendo(giorni: 1).giornoMese).")
                                    : String(localized: "\(m.conto.nome): dovrebbe essere uscito l'estratto nuovo. Importalo."), destinazione: .importa)
        }
        let spesa = TipoMovimento.spesa.rawValue, da = oggi.aggiungendo(giorni: -60), schedario = Schedario(context)
        let addebiti = ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.data >= da && $0.tipoRaw == spesa && $0.importo < 0 }, sortBy: [SortDescriptor(\.data, order: .reverse)]))) ?? []).filter { m in
            guard m.daRiconoscere, m.conto?.tipo != .carta, ArchivioEsercenti.emittenti.contains(m.chiave) else { return false }
            let l = LetturaMovimento(DatiMovimento(m)), carta = schedario.carta(pagataDa: l, emittente: ArchivioEsercenti.marchio(nome: l.parole, testo: l.base), diversaDa: m.conto)
            return !mancanti.contains { $0.conto === carta }   // già detto
        }
        return estratti + addebiti.prefix(1).map { m in
            Avviso(id: "carta-\(m.chiave)-\(EnableBanking.giornoISO(m.data))", gravita: .daGuardare, icona: "creditcard",
                   testo: String(localized: "\(abs(m.importo).euro) per una carta di credito: importa il suo estratto per vedere le spese."), destinazione: .importa)
        }
    }

    /// Senza nomi: si legge anche a telefono bloccato.
    static func programmaPromemoria(in context: ModelContext) async {
        let ora = Date()
        let quando = Set(daFile(in: context).flatMap { promemoria(dopo: $0.ultimo).filter { $0 > ora }.prefix(4) })   // iOS ne tiene 64 in tutto
        await Sincronizzazione.sostituisciNotifiche("bilancio.estratto.", con: quando.map {
            Sincronizzazione.notifica("bilancio.estratto." + EnableBanking.giornoISO($0), titolo: String(localized: "Estratto da importare"),
                                      testo: String(localized: "Dovrebbe essere uscito quello nuovo. Se il mese è a zero, segnalo e non te lo chiedo più."), quando: $0)
        })
    }
}

extension ParserEstratto.Mappatura {
    init(_ p: ProfiloImport) {
        self.init(separatore: p.separatore.first ?? ";", righeDaSaltare: p.righeDaSaltare, colData: p.colData, colDescrizione: p.colDescrizione, colImporto: p.colImporto,
                  colAddebito: p.colAddebito, colAccredito: p.colAccredito, formatoData: p.formatoData, virgolaDecimale: p.virgolaDecimale, invertiSegno: p.invertiSegno)
    }

    func scrivi(in p: ProfiloImport) {
        p.separatore = String(separatore)
        (p.righeDaSaltare, p.colData, p.colDescrizione) = (righeDaSaltare, colData, colDescrizione)
        (p.colImporto, p.colAddebito, p.colAccredito) = (colImporto, colAddebito, colAccredito)
        (p.formatoData, p.virgolaDecimale, p.invertiSegno) = (formatoData, virgolaDecimale, invertiSegno)
    }
}

#if DEBUG
extension ImportEstratto {
    static func autoverifica() {
        func g(_ m: Int, _ d: Int) -> Date { BancoDiProva.giorno(2027, m, d) }
        typealias Riga = ParserEstratto.Riga
        /// L'estratto di una carta, coi saldi che tornano.
        func estratto(_ dal: Date, _ al: Date, da debito: Double, _ righe: [(Date, Double, String)], cifre: String = "11001") -> EstrattoLetto {
            var e = ParserEstratto.Estratto(righe: righe.map { Riga(data: $0.0, descrizione: $0.2, importo: $0.1) }, emittente: "Nexi", cifre: cifre, dal: dal, al: al)
            e.saldoIniziale = -debito
            e.saldoFinale = (righe.reduce(-debito) { $0 + $1.1 }).centesimi
            return EstrattoLetto(nomeFile: "estratto", estratto: e, firma: firma(e))
        }
        func csv(_ righe: [Riga]) -> EstrattoLetto {
            var e = ParserEstratto.Estratto()
            e.righe = righe
            return EstrattoLetto(nomeFile: "movimenti", estratto: e, firma: firma(e, colonne: "data|testo|importo"), colonne: .init())
        }
        @discardableResult func porta(_ e: EstrattoLetto, su c: Conto? = nil, _ b: BancoDiProva) -> Importazione {
            let conto = c ?? conto(per: e, in: b.ctx).conto
            return importa(e, voci(e, su: conto, in: b.ctx), su: conto, in: b.ctx)
        }
        func quante(_ v: [Voce], _ s: Stato) -> Int { v.filter { $0.stato == s }.count }

        do {   // due mesi di carta: la prima volta il conto nasce da solo, la seconda è già noto
            let b = BancoDiProva()
            let gennaio = estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 5), -30, "LA PIADINERIA  MILANO"), (g(1, 21), -1.2, "BAR SPORT  ROMA"), (g(1, 21), -2, "IMPOSTA DI BOLLO")])
            let prima = conto(per: gennaio, in: b.ctx)
            precondition(!prima.sicuro && prima.conto.nome == "Nexi" && prima.conto.tipo == .carta && prima.conto.modelContext == nil)
            // l'addebito arriva sul conto prima dell'estratto: finché manca il dettaglio è lui la spesa
            let corrente = b.conto("Corrente"), addebito = b.arriva(g(2, 4), -33.2, "ADDEBITO SDD NEXI PAYMENTS SPA", corrente)
            precondition(b.totali.spese == 33.2 && avvisi(in: b.ctx, oggi: g(2, 5)).count == 1, b.elenco)
            let i = porta(gennaio, su: prima.conto, b), carta = prima.conto
            precondition(i.righe == 3 && i.totale == -33.2 && carta.saldoIniziale == -33.2 && carta.importazioni.count == 1 && avvisi(in: b.ctx, oggi: g(2, 5)).isEmpty)
            precondition(addebito.tipo == .giroconto && b.totali.spese == 33.2 && Contabilita.saldo(carta) == 0 && b.movimenti.contains { $0.titolo == "La Piadineria" }, b.elenco)

            // un caffè uguale nello stesso giorno, ma nell'estratto dopo: è un altro caffè. La riga del pagamento completa quella già creata
            let febbraio = estratto(g(1, 22), g(2, 21), da: 33.2, [(g(2, 6), 33.2, "ADDEBITO IN C/C SALVO BUON FINE"), (g(1, 21), -1.2, "BAR SPORT  ROMA"), (g(2, 10), -50, "KROMAX  TORINO")])
            let poi = conto(per: febbraio, in: b.ctx)
            precondition(poi.sicuro && poi.conto === carta && !mancaIlPrecedente(febbraio, su: carta) && mancaIlPrecedente(estratto(g(3, 22), g(4, 21), da: 9, []), su: carta))
            porta(febbraio, b)
            precondition(b.movimenti.filter { $0.importo == -1.2 }.count == 2 && b.movimenti.filter { $0.importo == 33.2 }.count == 1 && Contabilita.saldo(carta) == -51.2, b.elenco)
            precondition(Set(b.movimenti.compactMap(\.idEsterno)).count == b.movimenti.count)

            // lo stesso file un'altra volta: ci sono già tutte, anche quella con la data corretta a mano; quella eliminata non torna
            let kromax = b.movimenti.first { $0.importo == -50 }!, caffe = b.movimenti.last { $0.importo == -1.2 }!
            caffe.data = g(3, 1)
            Contabilita.elimina(kromax, in: b.ctx)
            try! b.ctx.save()
            let ancora = voci(febbraio, su: carta, in: b.ctx)
            precondition(quante(ancora, .presente) == 2 && quante(ancora, .eliminata) == 1 && !ancora.contains(where: \.inclusa), "\(ancora.map(\.stato))")

            // il CSV degli ultimi giorni, e poi l'estratto intero: quei giorni non raddoppiano
            let settimana = estratto(g(3, 16), g(3, 21), da: 0, [(g(3, 17), -7, "BAR SPORT  ROMA"), (g(3, 19), -8, "BAR SPORT  ROMA")])
            let provvisoria = porta(settimana, b)
            precondition(quante(voci(estratto(g(2, 22), g(3, 21), da: 0, [(g(3, 1), -7, "BAR SPORT  ROMA"), (g(3, 17), -7, "BAR SPORT ROMA IT"), (g(3, 19), -8, "BAR SPORT  ROMA")]), su: carta, in: b.ctx), .nuova) == 1)
            annulla(provvisoria, in: b.ctx)

            // annullato: la carta torna com'era a gennaio, e il file si può importare di nuovo
            annulla(carta.importazioni.first { $0.al == g(2, 21) }!, in: b.ctx)
            precondition(carta.saldoIniziale == -33.2 && Contabilita.saldo(carta) == 0 && carta.importazioni.count == 1 && b.totali.spese == 33.2, b.elenco)
            precondition(quante(voci(febbraio, su: carta, in: b.ctx), .nuova) == 2)
            annulla(carta.importazioni[0], in: b.ctx)
            precondition(b.movimenti.count == 1 && addebito.tipo == .spesa && b.totali.spese == 33.2 && Contabilita.saldo(carta) == 0 && !conto(per: gennaio, in: b.ctx).sicuro, b.elenco)
            // un'altra carta dello stesso emittente non si confonde con questa
            porta(gennaio, b)
            let altra = estratto(g(1, 1), g(1, 21), da: 0, [], cifre: "22002")
            precondition(conto(per: altra, in: b.ctx).conto.nome == "Nexi 22002")
            // aperto dalla pagina di un conto è il suo, salvo che il file dica un altro emittente
            let sparsi = csv([Riga(data: g(6, 1), descrizione: "BAR SPORT", importo: -3)])
            precondition(conto(per: altra, da: carta, in: b.ctx) == (carta, true) && conto(per: altra, da: corrente, in: b.ctx) == (corrente, false))
            precondition(conto(per: sparsi, da: corrente, in: b.ctx) == (corrente, true) && conto(per: gennaio, da: corrente, in: b.ctx) == (carta, true))
            let oro = b.conto("Nexi Oro", .carta)
            precondition(conto(per: altra, da: corrente, in: b.ctx) == (oro, true) && conto(per: altra, da: carta, in: b.ctx) == (carta, true))
        }
        do {   // il file dell'ultima settimana e poi quello del mese: annullato uno, le righe che ha anche l'altro restano
            let b = BancoDiProva(), carta = b.conto("Nexi", .carta)
            let settimana = estratto(g(1, 14), g(1, 21), da: 0, [(g(1, 15), -7, "KROMAX  TORINO"), (g(1, 18), -8, "ZELTRA  ROMA")])
            let mese = estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 3), -5, "KROMAX  TORINO"), (g(1, 15), -7, "KROMAX  TORINO"), (g(1, 18), -8, "ZELTRA  ROMA")])
            for (prima, poi) in [(settimana, mese), (mese, settimana)] {
                let i = porta(prima, su: carta, b), altra = importa(poi, voci(poi, su: carta, in: b.ctx), su: carta, in: b.ctx)
                precondition(b.totali.spese == 20, b.elenco)
                annulla(i, in: b.ctx)
                precondition(b.totali.spese == (poi.dal == mese.dal ? 20 : 15) && b.movimenti.allSatisfy { $0.importazione == altra.codice }, b.elenco)
                annulla(altra, in: b.ctx)
                precondition(b.movimenti.isEmpty, b.elenco)
            }
            // l'elenco degli ultimi giorni, scaricato a cavallo della chiusura, e poi l'estratto: hanno in comune due giorni soli
            var ultimi = estratto(g(1, 20), g(1, 28), da: 0, [(g(1, 20), -9, "KROMAX  TORINO"), (g(1, 21), -2, "BAR SPORT  ROMA"), (g(1, 25), -6, "ZELTRA  ROMA")])
            (ultimi.estratto.saldoIniziale, ultimi.estratto.saldoFinale) = (nil, nil)
            let prima = porta(ultimi, su: carta, b), poi = porta(estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 3), -5, "KROMAX  TORINO"), (g(1, 20), -9, "KROMAX  TORINO")]), su: carta, b)
            precondition(b.totali.spese == 22, b.elenco)
            annulla(prima, in: b.ctx)
            precondition(b.totali.spese == 14, "il caffè del 21 non è nell'estratto: arriverà col prossimo \(b.elenco)")
            annulla(poi, in: b.ctx)
            // eliminata dopo averne corretto giorno, importo e conto: lo stesso file non la riporta
            porta(mese, su: carta, b)
            let zeltra = b.movimenti.first { $0.importo == -8 }!
            (zeltra.data, zeltra.importo, zeltra.conto) = (g(1, 9), -80, b.conto("Un'altra"))
            Contabilita.elimina(zeltra, in: b.ctx)
            b.movimenti.first { $0.importo == -7 }!.conto = b.conto("Altra")   // e quella spostata su un altro conto non raddoppia
            try! b.ctx.save()
            precondition(voci(mese, su: carta, in: b.ctx).map(\.stato) == [.presente, .presente, .eliminata])
            // mentre l'anteprima è aperta arrivano la banca e uno scontrino: non raddoppiano
            let corrente = b.conto("Corrente"), file = csv([Riga(data: g(2, 5), descrizione: "KROMAX", importo: -12), Riga(data: g(2, 6), descrizione: "ZELTRA", importo: -13), Riga(data: g(2, 7), descrizione: "BAR SPORT", importo: -1.5)]), aperta = voci(file, su: corrente, in: b.ctx)
            b.arriva(g(2, 5), -12, "PAGAMENTO POS KROMAX", corrente)
            _ = b.scontrino("Zeltra", g(2, 6), 13, nil)
            importa(file, aperta, su: corrente, in: b.ctx)
            precondition(Contabilita.totali(Contabilita.movimenti(mese: g(2, 1), in: b.ctx)).spese == 26.5, b.elenco)
            // poi la banca conferma anche il caffè: annullato il file, ciò che ha dato lei resta
            let caffè = b.arriva(g(2, 8), -1.5, "PAGAMENTO POS BAR SPORT", corrente), lista = corrente.importazioni[0]
            precondition(caffè.importazione == lista.codice)
            annulla(lista, in: b.ctx)
            precondition(b.movimenti.filter { $0.data >= g(2, 1) }.map(\.importo).sorted() == [-13, -12, -1.5], b.elenco)
            // la lista scaricata dal sito della banca ha il giorno in cui ha registrato; lei anche quello dell'acquisto, il venerdì sera. L'utente ne ha corretto uno,
            // spostato un altro su un altro conto, eliminato un terzo: nessuno torna. E se arriva prima la lista, è la banca a riconoscerli
            let venerdì = [(-61.0, "KROMAX"), (-62, "ZELTRA"), (-63, "ZARA"), (-64, "ESSELUNGA")]
            let registrati = venerdì.map { v, nome in b.arriva(g(3, 10), v, "PAGAMENTO POS 05/03/2027 \(nome)", corrente) }
            (registrati[0].importo, registrati[1].conto) = (-6, b.conto("Altra"))
            Contabilita.elimina(registrati[2], in: b.ctx)
            try! b.ctx.save()
            let elencoMarzo = csv(venerdì.map { Riga(data: g(3, 10), descrizione: $0.1, importo: $0.0) } + [Riga(data: g(3, 24), descrizione: "KROMAX", importo: -65)])
            precondition(registrati[3].data == g(3, 5) && voci(elencoMarzo, su: corrente, in: b.ctx).map(\.stato) == [.presente, .presente, .eliminata, .presente, .nuova])
            porta(elencoMarzo, su: corrente, b)
            let quanti = b.movimenti.count
            precondition(b.arriva(g(3, 24), -65, "PAGAMENTO POS 19/03/2027 KROMAX", corrente).idEsterno?.hasPrefix("eb:") == true && b.movimenti.count == quanti, b.elenco)
        }
        do {   // l'estratto di un'altra carta, che cominciava con un debito: annullato, qui non ne resta niente
            let b = BancoDiProva(), carta = b.conto("Carta A", .carta)
            b.arriva(g(1, 3), -5, "KROMAX  TORINO", carta, origine: .estratto)
            annulla(porta(estratto(g(1, 22), g(2, 21), da: 500, [(g(2, 5), 500, "ADDEBITO IN C/C SALVO BUON FINE"), (g(2, 9), -30, "ZELTRA  ROMA")]), su: carta, b), in: b.ctx)
            precondition(Contabilita.saldo(carta) == -5 && carta.saldoInizialeData == nil && b.movimenti.count == 1, "\(Contabilita.saldo(carta)) \(b.elenco)")
            // il debito che l'utente aveva scritto a mano invece torna
            Conti.imposta(saldo: -300.5, al: g(1, 10), di: carta)
            let scritto = carta.saldoInizialeData
            annulla(porta(estratto(g(1, 22), g(2, 21), da: 500, [(g(2, 5), 500, "ADDEBITO IN C/C SALVO BUON FINE"), (g(2, 9), -30, "ZELTRA  ROMA")]), su: carta, b), in: b.ctx)
            precondition(carta.saldoIniziale == -300.5 && carta.saldoInizialeData == scritto, "\(Contabilita.saldo(carta))")
            // e l'addebito del mese prima, che il file dice pagato, torna la spesa che era
            let corrente = b.conto("Corrente"), addebito = b.arriva(g(2, 5), -500, "ADDEBITO SDD NEXI PAYMENTS SPA", corrente)
            annulla(porta(estratto(g(1, 22), g(2, 21), da: 500, [(g(2, 5), 500, "ADDEBITO IN C/C SALVO BUON FINE"), (g(2, 9), -30, "ZELTRA  ROMA")]), su: carta, b), in: b.ctx)
            precondition(addebito.tipo == .spesa && addebito.categoria != nil && addebito.coppia.isEmpty, b.elenco)
            b.ctx.delete(addebito)
            Conti.imposta(saldo: 1_000, al: g(1, 1), di: corrente)
            annulla(porta(estratto(g(1, 22), g(2, 21), da: 0, [(g(2, 9), -30, "ZELTRA  ROMA")]), su: corrente, b), in: b.ctx)
            precondition(Contabilita.saldo(corrente) == 1_000, "\(Contabilita.saldo(corrente))")
        }
        do {   // finito per sbaglio su una carta collegata, che ha chi ne manda l'altra metà, e poi annullato: l'addebito torna la spesa del mese
            let b = BancoDiProva(), collegata = b.conto("Carta Oro", .carta), giusta = b.conto("Nexi", .carta)
            collegata.ebAccountUid = "u"
            let addebito = b.arriva(g(2, 4), -70, "ADDEBITO SDD NEXI PAYMENTS SPA", b.conto("Corrente"))
            precondition(addebito.tipo == .spesa && giusta.movimenti.isEmpty, b.elenco)
            let i = porta(estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 8), -70, "KROMAX  TORINO")]), su: collegata, b)
            precondition(addebito.tipo == .giroconto && b.totali.spese == 70, b.elenco)
            annulla(i, in: b.ctx)
            precondition(addebito.tipo == .spesa && addebito.categoria != nil && b.totali.spese == 70, b.elenco)
        }
        do {   // tutte le righe hanno già il loro scontrino: si importa lo stesso, e annullando gli scontrini tornano ad aspettare
            let b = BancoDiProva(), giusta = b.conto("Carta A", .carta), sbagliata = b.conto("Carta B", .carta)
            let cena = b.scontrino("Trattoria Rossi", g(1, 8), 45, nil), pane = b.scontrino("Panetteria", g(1, 9), 3.5, nil)
            let e = estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 8), -45, "TRATTORIA ROSSI  ROMA"), (g(1, 9), -3.5, "PANETTERIA  ROMA")])
            let v = voci(e, su: sbagliata, in: b.ctx)
            precondition(v.map(\.stato) == [.completa(cena), .completa(pane)] && v.allSatisfy(\.inclusa))
            let i = importa(e, v, su: sbagliata, in: b.ctx)
            precondition(b.movimenti.count == 2 && cena.conto === sbagliata && !cena.daConfermare && Contabilita.saldo(sbagliata) == -48.5, b.elenco)
            annulla(i, in: b.ctx)
            precondition(b.movimenti.count == 2 && cena.conto == nil && cena.idEsterno == nil && cena.daConfermare && Abbinamento.attendeBanca(pane), b.elenco)
            // il file comincia dall'ultimo acquisto: lo scontrino del 12 completa la riga del 12, non quella del 15
            let caffe = b.scontrino("Bar Sport", g(1, 12), 2.7, nil), due = estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 15), -2.7, "BAR SPORT  ROMA"), (g(1, 12), -2.7, "BAR SPORT  ROMA")])
            precondition(voci(due, su: giusta, in: b.ctx).map(\.stato) == [.nuova, .completa(caffe)])
            Contabilita.elimina(caffe, in: b.ctx)
            // le stesse righe su un'altra carta sono altri acquisti, anche dopo averle eliminate dalla prima
            porta(e, su: giusta, b)
            precondition(voci(e, su: sbagliata, in: b.ctx).allSatisfy { $0.stato == .nuova })
            precondition(b.movimenti.count == 2 && cena.conto === giusta && Contabilita.saldo(giusta) == -48.5 && Contabilita.saldo(sbagliata) == 0, b.elenco)
        }
        do {   // conto collegato, poi il CSV per avere lo storico: la banca contabilizza fino a tre giorni dopo, e un caffè uguale ogni giorno
            let b = BancoDiProva(), corrente = b.conto("Corrente"), altro = b.conto("Altro")
            for d in 8...15 { b.arriva(g(1, d), -1.2, "PAGAMENTO POS BAR SPORT", corrente) }
            b.arriva(g(1, 18), -70, "PAGAMENTO POS KROMAX", corrente)
            let e = csv((1...15).map { Riga(data: g(1, $0), descrizione: "BAR SPORT", importo: -1.2) } + [Riga(data: g(1, 15), descrizione: "KROMAX", importo: -70)])
            let v = voci(e, su: corrente, in: b.ctx)
            precondition(quante(v, .presente) == 9 && quante(v, .nuova) == 7, "\(v.map(\.stato))")
            // scelto il conto sbagliato e poi quello giusto: ciò che aveva escluso l'app torna, ciò che ha escluso l'utente no
            var prime = v
            prime[2].scelta = false
            let dopo = voci(e, su: altro, precedenti: prime, in: b.ctx)
            precondition(dopo.filter(\.inclusa).count == 15 && !dopo[2].inclusa)
            // lo stesso periodo da un altro file, con testi diversi: nessun doppione
            porta(e, su: altro, b)
            let diverso = csv(e.estratto.righe.map { Riga(data: $0.data, descrizione: "Pagamento " + $0.descrizione + " Roma", importo: $0.importo) })
            precondition(quante(voci(diverso, su: altro, in: b.ctx), .presente) == 16)
            // righe in un'altra valuta: sono di un altro conto
            precondition(voci(csv([Riga(data: g(3, 1), descrizione: "SHOP", importo: -50, valuta: "CHF"), Riga(data: g(3, 1), descrizione: "SHOP", importo: -20, valuta: "EUR")]), su: corrente, in: b.ctx).map(\.stato) == [.altraValuta, .nuova])
        }
        do {   // correzioni: un segno non è una regola, un nome sì, ma non dietro un marketplace; i saldi dicono quale segno è sbagliato
            let b = BancoDiProva(), carta = b.conto("Carta", .carta)
            func regole() -> [String] { ((try? b.ctx.fetch(FetchDescriptor<RegolaAppresa>())) ?? []).map(\.chiave) }
            var e = estratto(g(1, 1), g(1, 21), da: 0, [(g(1, 3), 12, "KROMAX  TORINO"), (g(1, 4), -8, "ZELTRA SRL  ROMA"), (g(1, 5), -8, "ZELTRA SRL  ROMA"), (g(1, 6), -20, "AMAZON.IT  LUXEMBOURG")])
            e.estratto.saldoFinale = -48
            var v = voci(e, su: carta, in: b.ctx)
            precondition(differenza(e, v) == -24 && daGuardare(e, v).segno.map(\.id) == [0] && daGuardare(e, v).inPiu.isEmpty)
            inverti(&v[0], su: carta, in: b.ctx)
            precondition(differenza(e, v) == 0 && v[0].suggerimento.tipo == .spesa && !v[0].corretta)
            v[1].suggerimento.titolo = "Zeltra Fiori"
            v[1].suggerimento.categoria = Classificatore.categoria(nome: "Regali", in: b.ctx)
            v[1].corretta = true
            estendi(v[1], a: &v)
            v[3].suggerimento.categoria = Classificatore.categoria(nome: "Regali", in: b.ctx)
            v[3].corretta = true
            importa(e, v, su: carta, in: b.ctx)
            precondition(regole() == ["zeltra"] && b.movimenti.filter { $0.titolo == "Zeltra Fiori" }.count == 2 && b.movimenti.first { $0.importo == -20 }?.fonte == .utente, "\(regole()) \(b.elenco)")
            // la riga corretta insieme a un'altra segue la regola; riletta, il paese scritto a parte nel file non finisce nel nome
            var gemelle = voci(csv([Riga(data: g(3, 1), descrizione: "VERTIGO BLU  BORGOFINTO", importo: -6), Riga(data: g(3, 1), descrizione: "VERTIGO BLU  BORGOFINTO", importo: -7)]), su: carta, in: b.ctx)
            (gemelle[0].suggerimento.categoria, gemelle[0].corretta) = (Classificatore.categoria(nome: "Regali", in: b.ctx), true)
            estendi(gemelle[0], a: &gemelle)
            importa(csv([gemelle[0].originale, gemelle[1].originale]), gemelle, su: carta, in: b.ctx)
            let loro = b.movimenti.filter { $0.titolo == "Vertigo Blu" }
            precondition(loro.count == 2 && loro.allSatisfy { !$0.daRiconoscere && Classificatore.suggerisci(DatiMovimento($0), con: Schedario(b.ctx), su: carta).chiave == "vertigoblu" }, b.elenco)
            // un'entrata è sempre positiva; la stessa riga scritta due volte si toglie e i saldi tornano
            var stipendio = v[0]
            imposta(.entrata, in: &stipendio)
            precondition(stipendio.riga.importo == 12 && stipendio.suggerimento.categoria == nil)
            e.estratto.saldoFinale = -28
            precondition(daGuardare(e, v).inPiu.map(\.id) == [3])
            // due stipendi scritti col meno: corretto uno, anche l'altro è un'entrata
            var due = voci(csv([Riga(data: g(1, 27), descrizione: "ZELTRA PAGHE", importo: -1_850), Riga(data: g(2, 27), descrizione: "ZELTRA PAGHE", importo: -1_900)]), su: b.conto("Conto"), in: b.ctx)
            imposta(.entrata, in: &due[0])
            estendi(due[0], a: &due)
            precondition(due.map(\.riga.importo) == [1_850, 1_900] && due.allSatisfy { $0.suggerimento.tipo == .entrata })
        }
        do {   // CSV di una carta: periodo e cifre nel preambolo; valuta e cifre distinguono i file con le stesse colonne
            let testo = "Dettagli transazione,\"Blu American Express / 22 Nov, 2026 a 21 Dic, 2026\",\nXXXX-XXXXXX-11001,,\nData,Descrizione,Importo\n12/21/2026,IMPOSTA DI BOLLO,2.00\n12/05/2026,NEGOZIO,-19.98\n11/20/2026,ADDEBITO IN C/C SALVO BUON FINE,-822.69\n"
            let r = ParserEstratto.righeCSV(testo, separatore: ","), e = leggi(r, colonne: ParserEstratto.proponiMappatura(righe: r, separatore: ","), nomeFile: "attivita")
            precondition(e.estratto.righe.map(\.importo) == [-2, 19.98, 822.69] && e.al == BancoDiProva.giorno(2026, 12, 21) && e.dal == BancoDiProva.giorno(2026, 11, 20) && e.nonLette == 0, "\(e)")
            precondition(e.firma == "data|descrizione|importo::11001" && e.estratto.emittente == "American Express" && e.estratto.quadra == nil, "\(e.firma) \(e.estratto)")
            // periodo con le date all'americana, saldi in testa; il mese dopo la banca cambia formato e la carta resta quella
            let b = BancoDiProva()
            func file(_ testo: String) -> EstrattoLetto { let r = ParserEstratto.righeCSV(testo, separatore: ParserEstratto.separatore(di: testo)); return leggi(r, colonne: ParserEstratto.proponiMappatura(righe: r, separatore: ParserEstratto.separatore(di: testo)), nomeFile: "f") }
            let primo = file("Estratto conto carta di credito;;\nNumero carta;**** **** **** 4417;\nPeriodo;dal 05/06/2027 al 04/07/2027;\nSaldo iniziale;0,00;\nData operazione;Descrizione;Importo EUR\n06/06/2027;KROMAX;-20,00\nSaldo finale;;-20,00\n")
            let nuovo = conto(per: primo, in: b.ctx).conto
            precondition(nuovo.tipo == .carta && primo.estratto.quadra == true && primo.al == BancoDiProva.giorno(2027, 7, 4), "\(primo)")
            porta(primo, su: nuovo, b)
            let secondo = file("Numero carta,XXXX-XXXXXX-X4417,\nPeriodo,07/05/2027 - 08/04/2027,\nSaldo precedente,20.00,\nSaldo attuale,34.00,\nData,Descrizione,Importo\n07/13/2027,KROMAX,30.00\n07/14/2027,BAR SPORT,4.00\n07/20/2027,ADDEBITO IN C/C SALVO BUON FINE,-20.00\n")
            precondition(secondo.dal == BancoDiProva.giorno(2027, 7, 5) && secondo.al == BancoDiProva.giorno(2027, 8, 4) && conto(per: secondo, in: b.ctx) == (nuovo, true), "\(secondo)")
            porta(secondo, su: nuovo, b)
            precondition(Contabilita.saldo(nuovo) == -34 && nuovo.saldoIniziale == -34 && !mancaIlPrecedente(primo, su: nuovo), b.elenco)
            precondition(csv([Riga(data: g(1, 1), descrizione: "A", importo: 1, valuta: "CHF")]).firma != csv([Riga(data: g(1, 1), descrizione: "A", importo: 1, valuta: "EUR")]).firma)
        }
        do {   // CSV svizzero: la valuta e l'ultimo giorno sono solo in testa. Il conto nasce in franchi, e il mese dopo è già noto
            let b = BancoDiProva()
            func file(_ giorno: String, _ righe: String) -> EstrattoLetto { leggi(testo: "Kontoauszug bis: \(giorno) ;;;\nKontonummer: 123.456-7 890;;;\nBezeichnung: Privatkonto;;;\nSaldo: CHF 5200.00;;;\nMax Muster;;;\nDatum;Buchungstext;Betrag;Valuta\n" + righe, nomeFile: "f", in: b.ctx).letto }
            let gennaio = file("31.01.27", "29.01.27;Debit-Einkauf Kromax;-92.5;28.01.27\n25.01.27;Gutschrift ACME AG;5850;25.01.27\n"), nuovo = conto(per: gennaio, in: b.ctx).conto
            precondition(nuovo.valuta == "CHF" && nuovo.tipo == .corrente && gennaio.al == g(1, 31) && gennaio.estratto.righe.map(\.importo) == [-92.5, 5_850], "\(gennaio)")
            porta(gennaio, su: nuovo, b)
            precondition(conto(per: file("28.02.27", "02.02.27;Bar Sport;-3;01.02.27\n"), in: b.ctx) == (nuovo, true))
            // un altro conto della stessa banca ha un file con le stesse colonne: non finisce sul primo
            let secondo = leggi(testo: "Kontoauszug bis: 31.01.27 ;;;\nKontonummer: 123.456-7 891;;;\nSaldo: CHF 10.00;;;\nDatum;Buchungstext;Betrag;Valuta\n30.01.27;Zins;10;30.01.27\n", nomeFile: "f", in: b.ctx).letto
            precondition(!conto(per: secondo, in: b.ctx).sicuro && conto(per: secondo, in: b.ctx).conto !== nuovo && secondo.estratto.righe[0].importo == 10)
            let conIBAN = leggi(testo: "IBAN;Booked At;Text;Credit/Debit Amount;Balance;Valuta Date\nCH9300762011623852957;2027-01-04 00:00:00.0;Bar Sport;-50.40;949.60;2027-01-03 00:00:00.0\n;;Musterstadt;;;\n", nomeFile: "f", in: b.ctx).letto
            precondition(conIBAN.estratto.iban == "CH9300762011623852957" && conto(per: conIBAN, in: b.ctx).conto.valuta == "CHF" && conIBAN.estratto.righe.map(\.importo) == [-50.4], "\(conIBAN)")
            // solo l'IBAN dice che è svizzero: si propongono i franchi, e la valuta si può ancora cambiare
            var e = ParserEstratto.Estratto(righe: [Riga(data: g(1, 5), descrizione: "KROMAX", importo: -1)])
            e.iban = "CH9300762011623852957"
            precondition(conto(per: EstrattoLetto(estratto: e), in: b.ctx).conto.valuta == "CHF")

            // colonne mai viste: è una tabella e si chiede. Letta come testo perderebbe la riga senza decimali. Sistemata una volta, la prossima si legge da sola
            let ignoto = "Tag;Was;Hinweis;Raus oder rein;Valuta\n25.01.2027;Kromax;;-92.50;CHF\n21.01.2027;ACME;;5850;CHF\n"
            let prima = leggi(testo: ignoto, nomeFile: "f", in: b.ctx)
            precondition(prima.letto.estratto.righe.isEmpty && prima.tabella.count == 3)
            var colonne = prima.colonne
            colonne.colImporto = 3
            porta(leggi(prima.tabella, colonne: colonne, nomeFile: "f"), su: b.conto("Altro", valuta: "CHF"), b)
            let poi = leggi(testo: ignoto.replacing(".01.", with: ".02."), nomeFile: "f", in: b.ctx)
            precondition(poi.letto.estratto.righe.map(\.importo) == [-92.5, 5_850] && conto(per: poi.letto, in: b.ctx).conto.nome == "Altro", "\(poi)")
            precondition(leggi(testo: "<?xml version=\"1.0\"?>\n<Ntry>a, b, c</Ntry>\n<Ntry>d, e, f</Ntry>", nomeFile: "f", in: b.ctx).tabella.isEmpty)
            // righe di testo senza colonne
            let righe = leggi(testo: "ESTRATTO CONTO\n03/11/2026 PAGAMENTO, MILANO, ITA 45,20 1.254,80\n", nomeFile: "f", in: b.ctx)
            precondition(righe.tabella.isEmpty && righe.letto.estratto.righe.map(\.importo) == [-45.20], "\(righe)")
        }
        do {   // promemoria: un mese e tre giorni dopo l'ultima chiusura, finché non arriva
            let b = BancoDiProva(), carta = b.conto("Carta", .carta)
            precondition(avvisi(in: b.ctx, oggi: g(3, 1)).isEmpty)
            b.chiudi(carta, g(1, 1), g(1, 21), saldo: 0)
            precondition(promemoria(dopo: carta.importazioni[0]).prefix(5).map(\.giornoMese) == [g(2, 24), g(3, 3), g(4, 2), g(5, 2), g(6, 1)].map(\.giornoMese))
            precondition([g(2, 23), g(2, 25), g(9, 20)].map { avvisi(in: b.ctx, oggi: $0).count } == [0, 1, 1])
            // saltato febbraio: si dice, finché quello dopo è recente; importato, non manca più niente
            let marzo = estratto(g(2, 22), g(3, 21), da: 60, [(g(3, 1), -10, "KROMAX  TORINO")])
            porta(marzo, su: carta, b)
            precondition(avvisi(in: b.ctx, oggi: g(3, 25)).map(\.testo) == [String(localized: "\("Carta"): manca l'estratto tra il \(g(1, 21).giornoMese) e il \(g(2, 22).giornoMese).")], "\(avvisi(in: b.ctx, oggi: g(3, 25)))")
            porta(estratto(g(1, 22), g(2, 21), da: 0, [(g(2, 1), -60, "KROMAX  TORINO")]), su: carta, b)
            precondition(avvisi(in: b.ctx, oggi: g(3, 25)).isEmpty && Contabilita.saldo(carta) == -70)
        }
        do {   // carta pagata a rate: dal conto esce solo una parte, che riduce il debito. Gli acquisti contano una volta sola, gli interessi sono una spesa
            let b = BancoDiProva(), corrente = b.conto("Corrente"), carta = b.conto("Nexi", .carta)
            porta(estratto(g(1, 1), g(1, 31), da: 0, [(g(1, 10), -300, "KROMAX  TORINO"), (g(1, 20), -152.4, "ZELTRA  ROMA")]), su: carta, b)
            let rata = b.arriva(g(2, 15), -50, "ADDEBITO SDD NEXI PAYMENTS SPA", corrente)
            precondition(rata.tipo == .giroconto && b.totali.spese.centesimi == 452.4 && Contabilita.saldo(carta).centesimi == -402.4, b.elenco)
            porta(estratto(g(2, 1), g(2, 28), da: 452.4, [(g(2, 15), 50, "ADDEBITO IN C/C SALVO BUON FINE"), (g(2, 18), -100, "KROMAX  TORINO"), (g(2, 28), -6.2, "INTERESSI DI PERIODO")]), su: carta, b)
            precondition(b.totali.spese.centesimi == 558.6 && b.totali.entrate == 0 && Contabilita.saldo(carta).centesimi == -508.6 && Contabilita.saldo(corrente) == -50 && b.movimenti.count == 6, b.elenco)
        }
        do {   // anche un conto che non si collega; ognuno con la sua cadenza; un periodo a zero, o un conto archiviato, non si chiedono più
            let b = BancoDiProva(), svizzero = b.conto("Svizzero", valuta: "CHF"), trimestrale = b.conto("Trimestrale"), elenco = b.conto("Elenco"), pdf = ProfiloImport(nome: "estratto")
            b.chiudi(svizzero, g(1, 1), g(1, 31), saldo: 500)
            for c in [trimestrale, elenco] { b.chiudi(c, g(1, 1), g(3, 31), saldo: 100) }
            b.ctx.insert(pdf)
            (pdf.firmaIntestazione, pdf.conto) = ("pdf:banca::", trimestrale)
            precondition([svizzero, trimestrale, elenco].map { prossimaChiusura(dopo: $0.importazioni[0]) } == [g(2, 28), g(6, 30), g(4, 30)])   // l'ultimo è un CSV degli ultimi tre mesi
            elenco.archiviato = true
            func mancano(_ oggi: Date) -> [String] { mancanti(in: b.ctx, oggi: oggi).map { "\($0.conto.nome) \(EnableBanking.giornoISO($0.dal)) \(EnableBanking.giornoISO($0.al))" } }
            precondition(mancano(g(3, 2)).isEmpty && mancano(g(3, 5)) == ["Svizzero 2027-02-01 2027-02-28"], "\(mancano(g(3, 5)))")
            segnaAZero(mancanti(in: b.ctx, oggi: g(3, 5))[0], in: b.ctx)
            precondition(mancano(g(3, 5)).isEmpty && mancano(g(4, 5)) == ["Svizzero 2027-03-01 2027-03-31"] && ControlloMese.mancanti(g(2, 1), in: b.ctx, oggi: g(3, 5)).isEmpty, "\(mancano(g(4, 5)))")
            // il saldo di marzo lo smentisce: torna a mancare, finché non lo si ridice sapendolo
            b.chiudi(svizzero, g(3, 1), g(3, 31), saldo: 700)
            precondition(mancano(g(4, 2)) == ["Svizzero 2027-02-01 2027-02-28"], "\(mancano(g(4, 2)))")
            segnaAZero(mancanti(in: b.ctx, oggi: g(4, 2))[0], in: b.ctx)
            precondition(mancano(g(4, 2)).isEmpty && mancano(g(7, 5)).count == 2)
            // ci si ripensa, e un acquisto già visto dice che a zero non è
            for i in svizzero.importazioni where i.saldoFinale == nil { annulla(i, in: b.ctx) }
            b.arriva(g(2, 10), -12, "KROMAX", svizzero, origine: .applePay)
            precondition(mancano(g(4, 2)).count == 1 && mancanti(in: b.ctx, oggi: g(4, 2))[0].noti == 1)
            Conti.archivia(svizzero, in: b.ctx)
            precondition(mancano(g(7, 5)) == ["Trimestrale 2027-04-01 2027-06-30"], "\(mancano(g(7, 5)))")
        }
        do {   // detto a zero, e invece l'estratto c'era: ne prende il posto, e annullarlo non lascia niente
            let b = BancoDiProva(), carta = b.conto("Nexi", .carta)
            b.chiudi(carta, g(1, 1), g(1, 31), saldo: 0)
            segnaAZero(mancanti(in: b.ctx, oggi: g(3, 5))[0], in: b.ctx)
            // la banca dice che per quel mese si è pagato: è una spesa di cui manca il dettaglio, non uno spostamento
            let addebito = b.arriva(g(4, 5), -70, "ADDEBITO SDD NEXI PAYMENTS SPA", b.conto("Corrente"))
            precondition(addebito.tipo == .spesa, b.elenco)
            Contabilita.elimina(addebito, in: b.ctx)
            let i = porta(estratto(g(2, 1), g(2, 28), da: 0, [(g(2, 8), -70, "KROMAX  TORINO")]), su: carta, b)
            precondition(carta.importazioni.count == 2 && b.totali.spese == 70, b.elenco)
            annulla(i, in: b.ctx)
            precondition(b.movimenti.isEmpty && mancanti(in: b.ctx, oggi: g(3, 5)).count == 1, b.elenco)
        }
        do {   // file che non scrivono i saldi: parlano i giorni. Di due saltati il controllo di ogni mese dice il suo; detto a zero, non si chiede più
            let b = BancoDiProva(), carta = b.conto("Nexi", .carta)
            for m in [1, 2, 4, 6] { b.chiudi(carta, g(m, 1), g(m, 1).inizioMeseSuccessivo.aggiungendo(giorni: -1), saldo: nil) }
            func mancano() -> [String] { mancanti(in: b.ctx, oggi: g(7, 1)).map { "\(EnableBanking.giornoISO($0.dal)) \(EnableBanking.giornoISO($0.al)) \($0.daiSaldi)" } }
            precondition(mancano() == ["2027-05-01 2027-05-31 false"] && ControlloMese.mancanti(g(3, 1), in: b.ctx, oggi: g(7, 1)).map(\.conto) == ["Nexi"] && ControlloMese.mancanti(g(4, 1), in: b.ctx, oggi: g(7, 1)).isEmpty, "\(mancano())")
            for _ in 1...2 { segnaAZero(mancanti(in: b.ctx, oggi: g(7, 1))[0], in: b.ctx) }
            precondition(mancano().isEmpty && ControlloMese.mancanti(g(3, 1), in: b.ctx, oggi: g(7, 1)).isEmpty, "\(mancano())")
            // comincia con un acquisto registrato in ritardo, e quello prima manca lo stesso. Un conto con un movimento al mese non ha buchi
            let (blu, fermo) = (b.conto("Blu", .carta), b.conto("Fermo"))
            for (dal, al) in [(g(1, 22), g(2, 21)), (g(2, 19), g(3, 21)), (g(4, 18), g(5, 21))] { b.chiudi(blu, dal, al, saldo: nil) }
            for d in [g(1, 31), g(2, 28), g(3, 31), g(4, 30)] { b.chiudi(fermo, d, d, saldo: nil) }
            precondition(buchi(blu).map(\.dal) == [g(3, 21)] && buchi(fermo).isEmpty, "\(buchi(blu)) \(buchi(fermo))")
            (blu.archiviato, fermo.archiviato) = (true, true)
            // i conteggi dei contanti non sono estratti
            Contanti.conta(80, alle: g(1, 4), in: b.ctx)
            Contanti.conta(45, alle: g(2, 20), in: b.ctx)
            precondition(ControlloMese.mancanti(g(1, 1), in: b.ctx, oggi: g(7, 1)).isEmpty, "\(ControlloMese.mancanti(g(1, 1), in: b.ctx, oggi: g(7, 1)))")
            // l'elenco di tutto agosto scaricato il 15 arriva al 15
            var agosto = estratto(g(8, 1), g(8, 31), da: 0, [(g(8, 5), -5, "KROMAX  TORINO")])
            agosto.ferma(a: g(8, 15).addingTimeInterval(50_000))
            precondition(agosto.al == g(8, 15) && agosto.dal == g(8, 1))
        }
        do {   // un conto coi file, poi letto dalla banca fino al 20 agosto e scollegato: manca da lì, e ciò che la banca ha portato spiega il saldo dopo
            let b = BancoDiProva(), conto = b.conto("Conto")
            b.chiudi(conto, g(1, 1), g(1, 31), saldo: 100)
            conto.ebAccountUid = "u"
            for m in 2...8 { b.arriva(g(m, 10), -5, "PAGAMENTO POS KROMAX", conto) }
            (conto.saldoBanca, conto.saldoBancaData, conto.ultimaSync) = (65, g(8, 20), g(8, 20))
            precondition(mancanti(in: b.ctx, oggi: g(9, 5)).isEmpty)
            Sincronizzazione.scollega(conto)
            let manca = mancanti(in: b.ctx, oggi: g(9, 5))
            precondition(manca.map(\.dal) == [g(8, 21)] && manca[0].al == g(8, 31) && Contabilita.coperture(in: b.ctx, oggi: g(9, 5))[conto.persistentModelID]?.al == g(8, 20))
            b.chiudi(conto, g(9, 1), g(9, 30), saldo: 65)
            precondition(mancanti(in: b.ctx, oggi: g(10, 1)).isEmpty, "\(mancanti(in: b.ctx, oggi: g(10, 1)).map(\.dal))")
            // un cambio segnato a mano in un mese detto a zero spiega il saldo dopo; se non lo spiega, il mese torna a mancare
            let svizzero = b.conto("Svizzero", valuta: "CHF")
            b.chiudi(svizzero, g(1, 1), g(1, 31), saldo: 500)
            Conti.cambia(108, da: conto, 98, a: svizzero, il: g(2, 10), in: b.ctx)
            segnaAZero(mancanti(in: b.ctx, oggi: g(3, 5)).first { $0.conto === svizzero }!, in: b.ctx)
            b.chiudi(svizzero, g(3, 1), g(3, 31), saldo: 598)
            precondition(buchi(svizzero).isEmpty)
            b.chiudi(svizzero, g(5, 1), g(5, 31), saldo: 700)
            precondition(buchi(svizzero).map(\.dal) == [g(3, 31)] && buchi(svizzero)[0].daiSaldi)
        }
        do {   // annullato l'estratto che l'aveva completata, la metà di un cambio torna ad aspettare: non diventa il pagamento di una carta
            let b = BancoDiProva(), corrente = b.conto("Corrente"), svizzero = b.conto("Svizzero", valuta: "CHF")
            Conti.cambia(108, da: corrente, 98, a: svizzero, il: g(2, 10), in: b.ctx)
            b.arriva(g(2, 11), -108, "BONIFICO A SVIZZERO", corrente)
            let i = porta(csv([Riga(data: g(2, 11), descrizione: "GUTSCHRIFT", importo: 98)]), su: svizzero, b), meta = b.movimenti.first { $0.conto === svizzero }!
            precondition(meta.idEsterno != nil)
            annulla(i, in: b.ctx)
            precondition(meta.idEsterno == nil && b.movimenti.filter { $0.tipo == .giroconto }.count == 2, b.elenco)
        }
        print("ImportEstratto.autoverifica OK")
    }
}
#endif
