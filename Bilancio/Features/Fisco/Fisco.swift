import Foundation
import SwiftData
import UserNotifications

/// Il 730 visto dal resto dell'app: ciò che si fa da solo, le scadenze, gli avvisi, i consigli.
enum Fisco {

    /// Falso dopo che è stato eliminato: leggerne i dati farebbe cadere l'app.
    static func esiste(_ m: any PersistentModel) -> Bool { m.modelContext != nil && !m.isDeleted }

    // MARK: Anni e scadenze

    /// Una data del calendario del 730. I giorni stanno nel file delle regole; qui si riconosce quale scadenza è.
    enum Scadenza: String, CaseIterable {
        case fileTS, cu, precompilata, invio, f24, ultimoGiorno, accontoMinore, acconto, fondo, documenti

        fileprivate var parole: String {
            switch self {
            case .fileTS: "sistema TS"
            case .cu: "la CU"
            case .precompilata: "precompilata consultabile"
            case .invio: "invio possibile"
            case .f24: "F24"
            case .ultimoGiorno: "ultimo giorno per inviare"
            case .accontoMinore: "acconto più basso"
            case .acconto: "secondo o unico acconto"
            case .fondo: "fondo pensione"
            case .documenti: "conservare"
            }
        }
    }

    /// Giorno di una scadenza per i redditi di `anno`. Il file ha le date di una dichiarazione: per le altre valgono gli stessi giorni.
    static func giorno(_ s: Scadenza, anno: Int, regole: Regole730 = .attuali) -> Date? {
        let letta = formatoData("yyyy-MM-dd")
        guard let riga = riga(s, regole), let d = letta.date(from: riga.data),
              let base = regole.scadenze.compactMap({ letta.date(from: $0.data)?.anno }).min() else { return nil }
        return calendario.date(byAdding: .year, value: anno + 1 - base, to: d)
    }

    private static func riga(_ s: Scadenza, _ regole: Regole730) -> Regole730.Scadenza? { regole.scadenze.first { $0.cosa.localizedCaseInsensitiveContains(s.parole) } }

    /// L'Agenzia non ha ancora fissato il giorno: quello del file è l'ultimo conosciuto, e a schermo si dice solo il mese.
    static func daConfermare(_ s: Scadenza, regole: Regole730 = .attuali) -> Bool { riga(s, regole)?.stato == "da confermare" }

    /// L'anno d'imposta a cui pensare oggi: fino all'ultimo giorno per l'invio quello passato, poi quello in corso.
    static func annoDaPreparare(oggi: Date = Date()) -> Int {
        guard let ultimo = giorno(.ultimoGiorno, anno: oggi.anno - 1) else { return oggi.anno }
        return oggi < ultimo.aggiungendo(giorni: 1) ? oggi.anno - 1 : oggi.anno
    }

    /// Il file del Sistema TS è completo solo da febbraio dell'anno dopo: uno scaricato prima aiuta, ma non dice ancora cosa manca.
    static func fileCompleto(_ dati: DatiFiscali, anno: Int, regole: Regole730 = .attuali) -> Bool {
        dati.tsImportatoIl.map { $0 >= giorno(.fileTS, anno: anno, regole: regole) ?? .distantFuture } ?? false
    }

    // MARK: Da solo

    /// Dopo ogni sincronizzazione o importazione: segna ciò che è certo, senza chiedere nulla.
    static func aggiorna(in context: ModelContext, oggi: Date = Date()) {
        let dal = inizioAnno(oggi.anno - 1), spesa = TipoMovimento.spesa.rawValue, regole = ArchivioFiscale.dati(ArchivioFiscale.sempre, in: context).regole
        // farmaci e ticket stanno su pochi scontrini: si parte dalle loro righe. Aprirli tutti, a ogni apertura e con anni di uso, è un terzo di secondo
        let conDiciture = Set(((try? context.fetch(FetchDescriptor<RigaScontrino>(predicate: #Predicate { $0.tipoFiscale != "" }))) ?? []).compactMap { $0.scontrino?.movimento })
        let aperti = regole.isEmpty ? Array(conDiciture.filter { $0.data >= dal })
            : (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.voceFiscale == "" && $0.tipoRaw == spesa && $0.data >= dal }))) ?? []
        SpeseFiscali.segnaDaSole(aperti, conDiciture: conDiciture, regole: regole, familiari: true)
        for anno in [oggi.anno - 1, oggi.anno] { applicaFile(anno, in: context) }
        // i versamenti nuovi a un fondo pensione seguono la risposta già data per quel fondo
        for r in regole where !r.voce.isEmpty {
            for s in ((try? context.fetch(FetchDescriptor<Strumento>())) ?? []) where RegolaFiscale.fondo(s.nome) == r.chiave {
                for o in s.operazioni where o.natura.isEmpty && o.movimento == nil && o.tipo.entraCapitale { o.natura = r.voce }
            }
        }
        try? context.save()
    }

    /// Il file del Sistema TS dice con certezza cosa c'era in uno scontrino: vale più di una domanda.
    private static func applicaFile(_ anno: Int, in context: ModelContext) {
        let documenti = ArchivioFiscale.dati(anno, in: context).ts
        guard !documenti.isEmpty else { return }
        let vicini = Contabilita.movimenti(da: inizioAnno(anno).aggiungendo(giorni: -2), a: inizioAnno(anno + 1).aggiungendo(giorni: Abbinamento.giorniAddebito + 1), in: context)
        let abbinati = FileTS.abbina(documenti, vicini)
        for d in documenti {
            guard let m = abbinati[d.id] else { continue }
            let quota = d.quota(voce: d.voce, conCarta: !m.inContanti), parte = quota < d.totale ? quota.double : nil
            if m.voceFiscale.isEmpty {
                if quota > 0 { m.voceFiscale = d.voce; m.importoFiscale = parte }
                else if d.esclusi == d.totale { m.voceFiscale = VoceSpeciale.no }
            } else if let parte, m.voceFiscale == d.voce, m.importoFiscale == nil, quota > 0 {
                m.importoFiscale = parte   // "sì, farmaci" era tutto lo scontrino: il file dice quanto era davvero
            }
        }
    }

    /// Mette i documenti letti nei rispettivi anni, tenendo le risposte già date. Restituisce quante spese ci sono per ogni anno.
    @discardableResult
    static func importa(_ documenti: [DocumentoTS], in context: ModelContext, oggi: Date = Date()) -> [Int: Int] {
        let perAnno = Dictionary(grouping: documenti) { $0.pagamento.anno }
        // il sito dà un anno alla volta: un documento fuori posto si aggiunge al suo anno, non prende il posto del file di quell'anno
        let delFile = perAnno.max { $0.value.count < $1.value.count }?.key
        for (anno, nuovi) in perAnno {
            var dati = ArchivioFiscale.dati(anno, in: context)
            let risposte = Dictionary(dati.ts.map { ($0.id, $0.convenzionata) }, uniquingKeysWith: { a, _ in a }), arrivati = Set(nuovi.map(\.id))
            let restano = anno == delFile ? [] : dati.ts.filter { !arrivati.contains($0.id) }
            dati.ts = (restano + nuovi.map { d in var d = d; d.convenzionata = risposte[d.id] ?? nil; return d }).sorted { $0.pagamento > $1.pagamento }
            if anno == delFile { dati.tsImportatoIl = oggi }
            ArchivioFiscale.salva(dati, anno: anno, in: context)
            applicaFile(anno, in: context)
        }
        try? context.save()
        return perAnno.mapValues(\.count)
    }

    // MARK: Numeri per le altre schermate

    /// Massimo che si può togliere dal reddito versando a un fondo pensione, nell'anno.
    static func limiteFondoPensione(anno: Int) -> Double { Regole730.attuali.anno(anno).previdenzaComplementare.limite.double }

    /// Quanto del limite è già usato: versamenti propri, del datore (anche dalla CU) e quelli di cui non si sa ancora chi li ha fatti,
    /// perché è meglio dire meno spazio che troppo. Il TFR non conta.
    private static func contatoFondoPensione(_ p: Prospetto) -> Decimal {
        (p.gruppo("previdenzaComplementare")?.totale ?? 0) + p.ingresso.giaDedottiPrevidenza + p.versamentiIncerti
    }

    /// Quanto si può ancora versare restando deducibili.
    static func spazioFondoPensione(_ p: Prospetto) -> Double { max(0, (p.legge.previdenzaComplementare.limite - contatoFondoPensione(p)).double) }

    /// Percentuale di imposta sull'ultima parte del reddito, dalla CU dell'anno o da quella dell'anno prima. nil = nessuna CU.
    static func aliquota(anno: Int, in context: ModelContext) -> Decimal? {
        for a in [anno, anno - 1] {
            let legge = Regole730.attuali.anno(a), cu = ArchivioFiscale.dati(a, in: context).cu
            guard CertificazioneUnica.controlla(cu, anno: legge) == .torna else { continue }
            let e = Motore730.calcola(CertificazioneUnica.ingresso(cu, anno: legge), anno: legge)
            // con le detrazioni che già azzerano l'imposta, togliere reddito non fa risparmiare nulla
            return e[50] > 0 ? Motore730.aliquota(e[14], Regole730.attuali.anno(anno)) : 0
        }
        return nil
    }

    // MARK: Avvisi e consigli

    /// Solo quando c'è qualcosa da fare adesso. Mai importi, nomi o parole che parlino di salute.
    static func avvisi(in context: ModelContext) -> [Avviso] { avvisi(in: context, oggi: Date()) }

    static func avvisi(in context: ModelContext, oggi: Date) -> [Avviso] {
        let anno = annoDaPreparare(oggi: oggi)
        guard anno < oggi.anno else { return [] }   // l'anno in corso può aspettare: le domande stanno nella pagina del 730
        let dati = ArchivioFiscale.dati(anno, in: context)
        guard dati.inviataIl == nil else { return [] }
        let p = Prospetto(anno: anno, in: context, oggi: oggi)
        // chi non ha mai usato questa parte dell'app non viene disturbato
        guard !dati.cu.isEmpty || !dati.ts.isEmpty || !p.gruppi.isEmpty || !p.domande.isEmpty else { return [] }
        func avviso(_ id: String, _ icona: String, _ testo: String) -> Avviso { Avviso(id: "fisco.\(anno).\(id)", gravita: .daGuardare, icona: icona, testo: testo, destinazione: .fisco(anno)) }
        func passato(_ s: Scadenza) -> Bool { giorno(s, anno: anno).map { $0 <= oggi } ?? false }
        var r: [Avviso] = []
        if let ultimo = giorno(.ultimoGiorno, anno: anno), ultimo.aggiungendo(giorni: -30) <= oggi {
            r.append(avviso("ultimo", "calendar.badge.exclamationmark", String(localized: "Il \(p.modello) si invia entro il \(ultimo.giornoMese).")))
        }
        // se la CU c'è ma i conti non tornano lo dice la sua pagina: ripeterlo ogni giorno non aiuta
        if passato(.cu), dati.cu.isEmpty { r.append(avviso("cu", "doc.text", String(localized: "Per il \(p.modello) manca la Certificazione Unica."))) }
        else if passato(.fileTS), !p.fileCompleto { r.append(avviso("file", "square.and.arrow.down", String(localized: "Per il \(p.modello) c'è un file da scaricare."))) }
        else if p.estero.contains(where: { if case .serve = $0.esito { true } else { false } }) { r.append(avviso("estero", "globe", String(localized: "Qualcosa che tieni all'estero va nel \(p.modello)."))) }
        else if p.numeroDomande > 0 { r.append(avviso("domande", "questionmark.circle", p.numeroDomande == 1 ? String(localized: "Per il \(p.modello) c'è una domanda.") : String(localized: "Per il \(p.modello) ci sono \(p.numeroDomande) domande."))) }
        return r
    }

    /// Consigli con numeri suoi. Il fondo pensione è un'informazione sulle tasse, non un invito a versare.
    static func consigli(in context: ModelContext, oggi: Date) -> [Consiglio] {
        let anno = oggi.anno, regole = Regole730.attuali, movimenti = Contabilita.movimenti(anno: anno, in: context)
        lazy var p = Prospetto(anno: anno, in: context, oggi: oggi)   // un decimo di secondo: solo se serve a dire qualcosa
        var r: [Consiglio] = []
        func consiglio(_ id: String, _ icona: String, _ testo: String, _ dettaglio: String, _ euro: Double? = nil) {
            r.append(Consiglio(id: "fisco-\(id)-\(anno)", icona: icona, testo: testo, dettaglio: dettaglio, euroAnno: euro, destinazione: .fisco(anno)))
        }
        // fondo pensione: solo a chi ne ha già uno, e a fine anno, quando il numero è quasi definitivo
        if oggi.mese >= 11, spazioFondoPensione(p) >= 50, contatoFondoPensione(p) > 0 {
            let versato = contatoFondoPensione(p), spazio = spazioFondoPensione(p)
            let stato = String(localized: "Finora risultano \(versato.euroInteri) su \(p.legge.previdenzaComplementare.limite.euroInteri), TFR escluso. Conta ciò che arriva al fondo entro il 31 dicembre.")
            let vale = aliquota(anno: anno, in: context).map { a in
                a > 0 ? String(localized: "Con la tua imposta, al \(a.double.quote)%, nel 730 tornerebbero al massimo \((spazio * a.double / 100).euroTondo).")
                    : String(localized: "L'anno scorso non hai pagato IRPEF: se è così anche quest'anno, nel 730 non torna nulla.")
            } ?? String(localized: "Nel 730 torna dal \((p.legge.scaglioni.first?.percentuale ?? 0).double.quote)% al \((p.legge.scaglioni.last?.percentuale ?? 0).double.quote)% di ciò che si versa, secondo il reddito.")
            consiglio("fondo", "leaf", String(localized: "Fondo pensione: per il \(String(anno)) puoi ancora dedurre \(spazio.euroTondo)"), vale + " " + stato)
        }
        // cure pagate in contanti a un privato: quanto si perde, tolta la franchigia
        let contanti = movimenti.filter { $0.inContanti && ["", VoceSpeciale.no].contains($0.voceFiscale) && SpeseFiscali.domanda($0, familiari: false) == .curaInContanti }
        if !contanti.isEmpty || oggi.mese >= 9, let s = regole.spesa("sanitarie"), let percentuale = s.percentuale {
            let totale = Decimal(centesimi: contanti.reduce(0) { $0 - $1.impatto }), segnate = p.gruppo("sanitarie")?.totale ?? 0
            func detrazione(_ x: Decimal) -> Decimal { max(0, x - s.franchigia) * percentuale / 100 }
            let persa = detrazione(segnate + totale) - detrazione(segnate)
            if persa >= 5 {
                consiglio("contanti", "banknote", String(localized: "\(totale.euroInteri) di cure in contanti: di norma non si detraggono"),
                          String(localized: "In contanti valgono solo farmaci, dispositivi medici e strutture pubbliche o convenzionate. Con carta, bonifico o app può tornare il \(percentuale.double.quote)% di ciò che supera \(s.franchigia.euroInteri) l'anno."), persa.double)
            }
            if segnate >= s.franchigia / 2, segnate < s.franchigia, oggi.mese >= 9 {
                consiglio("franchigia", "cross.case", String(localized: "Spese mediche: \((s.franchigia - segnate).euroInteri) per superare la franchigia"),
                          String(localized: "Il 730 conta solo ciò che supera \(s.franchigia.euroInteri) nell'anno. Una visita o un paio di occhiali da fare comunque conviene pagarli entro dicembre."))
            }
        }
        // chi paga tanti biglietti
        let biglietti = movimenti.filter { $0.tipo == .spesa && $0.importo < 0 && $0.sottocategoria == "Mezzi pubblici" }
        if biglietti.count >= 40, let voce = regole.spesa("abbonamentoTrasporti"), p.gruppo(voce.id) == nil, let massimo = voce.massimo, let percentuale = voce.percentuale {
            let totale = biglietti.reduce(0) { $0 - $1.impatto }
            consiglio("abbonamento", "tram", String(localized: "\(biglietti.count) biglietti dei mezzi pubblici quest'anno, \(totale.euroTondo) in tutto"),
                      String(localized: "L'abbonamento si detrae, i biglietti no: nel 730 torna fino a \((massimo * percentuale / 100).tondo().euroInteri) l'anno. Guarda se per te costa meno."), (min(Decimal(centesimi: totale), massimo) * percentuale / 100).double)
        }
        // almeno due stipendi ciascuno: una causale scritta in modo diverso un mese non è un altro datore
        let datori = Dictionary(grouping: movimenti.filter { $0.tipo == .entrata && $0.importo > 300 && DatiIniziali.è($0.categoria, "Stipendio") }, by: \.esercenteFiscale).filter { $0.value.count > 1 }
        if datori.count > 1 {
            consiglio("datori", "person.2", String(localized: "Stipendi da \(datori.count) datori: chiedi il conguaglio"),
                      String(localized: "Ognuno trattiene le tasse come se il suo stipendio fosse l'unico, e con il 730 ci sarebbe da pagare. Se dai all'ultimo datore la CU degli altri, sistema tutto lui a fine anno."))
        }
        // acconto di novembre, dall'ultima dichiarazione; senza la CU non c'è un risultato
        if let minore = giorno(.accontoMinore, anno: anno - 1), oggi <= minore, !ArchivioFiscale.dati(anno - 1, in: context).cu.isEmpty, let acconto = Prospetto(anno: anno - 1, in: context, oggi: oggi).risultato?.secondoAcconto, acconto > 0 {
            consiglio("acconto", "calendar", String(localized: "A novembre un acconto di circa \(acconto.euroInteri) in busta paga"),
                      String(localized: "È un anticipo sulle tasse di quest'anno. Se guadagni meno dell'anno scorso puoi chiedere al datore di trattenerne uno più basso, entro il \(minore.giornoMese)."))
        }
        return r
    }

    // MARK: Notifiche

    struct Promemoria: Equatable {
        let id: String
        let quando: Date
        let testo: String
    }

    /// Promemoria generici dell'anno da preparare: chi guarda lo schermo bloccato non deve capire nulla di chi lo possiede.
    static func promemoria(_ dati: DatiFiscali, anno: Int, oggi: Date) -> [Promemoria] {
        guard dati.inviataIl == nil else { return [] }
        let modello = "730/\(anno + 1)"
        func alle10(_ d: Date?, giorni: Int = 0) -> Date? { d.flatMap { calendario.date(bySettingHour: 10, minute: 0, second: 0, of: $0.aggiungendo(giorni: giorni)) } }
        var r: [(Scadenza, Date?, String)] = []
        if !fileCompleto(dati, anno: anno) { r.append((.fileTS, alle10(giorno(.fileTS, anno: anno)), String(localized: "Per il \(modello) c'è un file da scaricare: apri Bilancio per i dettagli."))) }
        if dati.cu.isEmpty { r.append((.cu, alle10(giorno(.cu, anno: anno)), String(localized: "La Certificazione Unica dovrebbe essere arrivata: aggiungila al \(modello)."))) }
        r.append((.precompilata, alle10(giorno(.precompilata, anno: anno)), String(localized: "La dichiarazione precompilata è sul sito dell'Agenzia delle Entrate.")))
        r.append((.ultimoGiorno, alle10(giorno(.ultimoGiorno, anno: anno), giorni: -15), String(localized: "Mancano 15 giorni all'ultimo giorno per inviare il \(modello).")))
        return r.compactMap { s, d, testo in d.flatMap { $0 > oggi ? Promemoria(id: "bilancio.fisco.\(anno).\(s.rawValue)", quando: $0, testo: testo) : nil } }
    }

    /// Rimette in coda i promemoria, solo se le notifiche sono già permesse: non è il 730 a chiedere il permesso.
    static func programmaPromemoria(in context: ModelContext) async {
        guard let centro = UNUserNotificationCenter.mio else { return }
        guard await centro.notificationSettings().authorizationStatus == .authorized else { return }
        let vecchi = await centro.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("bilancio.fisco.") }
        centro.removePendingNotificationRequests(withIdentifiers: vecchi)
        let anno = annoDaPreparare()
        for p in promemoria(ArchivioFiscale.dati(anno, in: context), anno: anno, oggi: Date()) {
            let c = UNMutableNotificationContent()
            c.title = String(localized: "Promemoria 730")
            c.body = p.testo
            c.sound = .default
            let quando = UNCalendarNotificationTrigger(dateMatching: calendario.dateComponents([.year, .month, .day, .hour, .minute], from: p.quando), repeats: false)
            try? await centro.add(UNNotificationRequest(identifier: p.id, content: c, trigger: quando))
        }
    }
}
