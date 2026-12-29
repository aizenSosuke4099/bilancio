import Foundation
import SwiftData

/// Una spesa che conta per il 730: un pagamento dell'app, un documento del Sistema TS, o tutti e due insieme.
struct SpesaFiscale: Identifiable {
    enum Prova {
        /// Scontrino o fattura fotografati.
        case scontrino
        /// È nel file del Sistema TS, che per i controlli vale come gli scontrini.
        case fileTS
        /// Spesa medica senza scontrino: basterà il file del Sistema TS, che non è ancora stato importato.
        case attesaFile
        /// Contratto, certificazione della banca o del fondo: si tengono a parte.
        case certificazione
        case manca
        /// Non c'è, ma con le altre spese si arriva già al massimo: inutile cercarlo.
        case nonServe
    }
    let id: String
    let voce: String
    let data: Date
    let nome: String
    let importo: Decimal
    var persona = ""
    var movimento: Movimento?
    var documento: DocumentoTS?
    var prova: Prova
}

/// Il 730 di un anno, messo insieme da movimenti, file del Sistema TS, Certificazione Unica e risposte dell'utente. Si ricalcola ogni
/// volta: non si salva nulla che possa restare indietro.
struct Prospetto {
    struct Gruppo: Identifiable {
        let voce: String
        let spese: [SpesaFiscale]
        /// Somma delle spese, prima di massimi e franchigia. Zero per l'affitto: conta il contratto, non quanto si è pagato.
        let totale: Decimal
        /// Quanto fa risparmiare al massimo: la detrazione, oppure la parte che si toglie dal reddito.
        var vale: Decimal = 0
        var deduzione = false
        var id: String { voce }
    }

    /// Cosa non torna tra l'app e il file del Sistema TS.
    enum Differenza: Identifiable {
        /// L'app ha visto la carta, il file dice contanti: la precompilata la lascia fuori.
        case contanti(DocumentoTS, Movimento)
        /// Spesa medica segnata che il file non ha: va aggiunta a mano.
        case assente(Movimento)
        /// L'utente ha risposto no, ma chi ha incassato l'ha comunicata come spesa medica.
        case esclusa(DocumentoTS, Movimento)
        var id: String {
            switch self {
            case .contanti(let d, _): "contanti|" + d.id
            case .assente(let m): "assente|" + m.identitaFiscale
            case .esclusa(let d, _): "esclusa|" + d.id
            }
        }
    }

    struct Risultato {
        /// Positivo = da pagare, negativo = torna indietro, come nel prospetto 730-3.
        let irpef, regionale, comunale, primoAcconto, secondoAcconto: Decimal
        /// Per l'utente: positivo = rimborso.
        var totale: Decimal { -(irpef + regionale + comunale + primoAcconto) }
    }

    let anno: Int
    let regole: Regole730
    let legge: Regole730.Anno
    let dati: DatiFiscali
    var gruppi: [Gruppo] = []
    var domande: [DomandaFiscale] = []
    /// Acquisti in farmacia senza scontrino: li chiarisce da solo il file del Sistema TS, quindi non si chiede nulla.
    var farmacie: [DomandaFiscale] = []
    /// Documenti del file pagati in contanti a una struttura che può essere convenzionata.
    var documentiDaChiedere: [DocumentoTS] = []
    /// Versamenti di cui non si sa se sono passati dalla busta paga, insieme per ogni fondo pensione.
    var versamentiDaChiedere: [[Operazione]] = []
    /// Voci con una franchigia che le spese non superano: non valgono nulla, quindi non si fanno domande.
    var sottoFranchigia: [String: Decimal] = [:]
    var differenze: [Differenza] = []
    var statoCU = CertificazioneUnica.Esito.manca
    /// Ciò che il calcolo non comprende: se c'è, niente totale.
    var nonCoperto: [String] = []
    var ingresso = Motore730.Ingresso()
    var esito: Motore730.Esito
    var risultato: Risultato?
    /// Quanto cambia il risultato grazie alle spese raccolte.
    var valoreSpese: Decimal = 0
    /// Detrazioni che non trovano imposta da cui essere tolte.
    var perse: Decimal = 0
    /// Con più CU separate le addizionali di regione e comune non si possono ricalcolare.
    var addizionaliIncerte = false
    /// Senza CU: il massimo che le detrazioni possono valere, e quanto si toglie dal reddito.
    var finoA: Decimal = 0
    var deduzioni: Decimal = 0
    var affitto: (codice: Int, canone: Decimal, giorni: Int, percentuale: Decimal)?
    var estero: [EsteroFiscale.Rapporto] = []
    /// Contributi al fondo pensione passati dalla busta paga: già dedotti, ma consumano il limite.
    var bustaPaga: Decimal = 0
    /// Somma dei `versamentiDaChiedere`.
    var versamentiIncerti: Decimal = 0
    /// Primo movimento dell'anno che l'app conosce. nil = non ne ha nessuno.
    var movimentiDal: Date?

    var fileCompleto: Bool { Fisco.fileCompleto(dati, anno: anno, regole: regole) }
    var provvisorio: Bool { regole.provvisorio(anno) }
    /// "730/2027": prende il nome dall'anno in cui si presenta.
    var modello: String { "730/\(anno + 1)" }
    var segnato: Decimal { gruppi.reduce(0) { $0 + $1.totale } }
    var documentiMancanti: [SpesaFiscale] { gruppi.flatMap(\.spese).filter { $0.prova == .manca } }
    /// Polizze di cui si detrae solo una parte, che l'utente deve ancora scrivere.
    var polizzeDaCompletare: [SpesaFiscale] { gruppi.flatMap(\.spese).filter { DomandaFiscale.Tipo.parziali.contains($0.voce) && $0.movimento?.importoFiscale == 0 } }
    /// Ha detto che è la sua casa in affitto, o il suo mutuo, ma manca ciò che serve a calcolare.
    var contrattoDaCompletare: Bool { gruppo(VoceSpeciale.affitto) != nil && dati.situazione.affitto?.dal == nil }
    var mutuoDaCompletare: Bool { gruppo(VoceSpeciale.mutuo) != nil && (dati.situazione.mutuo?.interessi ?? 0) == 0 }
    /// Con più datori i giorni in comune contano una volta sola: finché non si sa se ce ne sono, la stima può essere troppo ottimista.
    var giorniDaChiarire: [CU] { CertificazioneUnica.usate(dati.cu).dropFirst().filter { $0.insieme == nil || $0.insieme == true && $0.giorniInsieme == nil } }
    var numeroDomande: Int {
        domande.count + documentiDaChiedere.count + versamentiDaChiedere.count + estero.filter { $0.esito == .daChiedere }.count
            + polizzeDaCompletare.count + (contrattoDaCompletare ? 1 : 0) + (mutuoDaCompletare ? 1 : 0) + (giorniDaChiarire.isEmpty ? 0 : 1)
    }
    func gruppo(_ voce: String) -> Gruppo? { gruppi.first { $0.voce == voce } }
}

extension Prospetto {

    init(anno: Int, in context: ModelContext, oggi: Date = Date(), regole: Regole730 = .attuali) {
        self.anno = anno
        self.regole = regole
        legge = regole.anno(anno)
        dati = ArchivioFiscale.dati(anno, in: context)
        esito = Motore730.calcola(.init(), anno: legge, regole: regole)

        // I pagamenti dell'anno. A cavallo di capodanno decide lo scontrino o il file del Sistema TS, non il giorno della banca.
        let coda = Abbinamento.giorniAddebito + 1, capodanno = inizioAnno(anno)
        let vicini = Contabilita.movimenti(da: capodanno.aggiungendo(giorni: -2), a: inizioAnno(anno + 1).aggiungendo(giorni: coda), in: context)
        let abbinati = FileTS.abbina(dati.ts, vicini)
        let annoPrima = FileTS.abbina(ArchivioFiscale.dati(anno - 1, in: context).ts, vicini.filter { $0.data < capodanno.aggiungendo(giorni: coda) })
        let giaContati = Set(annoPrima.values.map { ObjectIdentifier($0) })
        let documentoDi = Dictionary(dati.ts.compactMap { d in abbinati[d.id].map { (ObjectIdentifier($0), d) } }, uniquingKeysWith: { a, _ in a })
        let movimenti = vicini.filter { documentoDi[ObjectIdentifier($0)] != nil || ($0.giornoFiscale.anno == anno && !giaContati.contains(ObjectIdentifier($0))) }
        movimentiDal = movimenti.map(\.data).min()

        let situazione = dati.situazione, conFile = fileCompleto
        var spese: [SpesaFiscale] = []
        for m in movimenti where !m.voceFiscale.isEmpty && m.voceFiscale != VoceSpeciale.no {
            let d = documentoDi[ObjectIdentifier(m)], sanitaria = ["sanitarie", "veterinarie"].contains(m.voceFiscale)
            // affitto e mutuo si calcolano dal contratto: i pagamenti servono solo a vederli
            let prova: SpesaFiscale.Prova = d != nil ? .fileTS : m.scontrino != nil ? .scontrino : [VoceSpeciale.affitto, VoceSpeciale.mutuo].contains(m.voceFiscale) ? .certificazione
                : sanitaria && !conFile ? .attesaFile : .manca
            // in contanti restano solo le voci che lo ammettono, qualunque cosa sia stata segnata a mano
            guard !m.inContanti || sanitaria || regole.spesa(m.voceFiscale)?.pagamento == "libero" || prova == .certificazione else { continue }
            spese.append(SpesaFiscale(id: "m|" + m.identitaFiscale + "|\(m.persistentModelID.hashValue)", voce: m.voceFiscale, data: m.giornoFiscale, nome: m.titolo,
                                      importo: m.quotaFiscale(polizza: dati.rimborsiDaPolizza.contains(m.identitaFiscale)), persona: m.personaFiscale, movimento: m, documento: d, prova: prova))
        }
        // i documenti che l'app non ha visto pagare (contanti, un altro conto, un anno senza movimenti) entrano da soli
        for d in dati.ts {
            if let m = abbinati[d.id] {
                let quota = d.quota(voce: d.voce, conCarta: !m.inContanti)
                if m.voceFiscale == VoceSpeciale.no, quota > 0 { differenze.append(.esclusa(d, m)) }
                else if d.tracciato == false, !m.inContanti, d.quota(voce: d.voce, conCarta: false) < quota { differenze.append(.contanti(d, m)) }
                continue
            }
            for voce in ["sanitarie", "veterinarie"] {
                let q = d.quota(voce: voce, conCarta: false)
                if q > 0 { spese.append(SpesaFiscale(id: "d|\(d.id)|\(voce)", voce: voce, data: d.pagamento, nome: d.nome, importo: q, documento: d, prova: .fileTS)) }
            }
            if d.daChiedere(conCarta: false) > 0 { documentiDaChiedere.append(d) }
        }
        if conFile { differenze += spese.filter { $0.voce == "sanitarie" && $0.documento == nil }.compactMap { $0.movimento.map { .assente($0) } } }

        // fondi pensione italiani, dell'Unione europea o dello Spazio economico europeo
        let abitudini = ArchivioFiscale.dati(ArchivioFiscale.sempre, in: context).regole
        for s in (try? context.fetch(FetchDescriptor<Strumento>())) ?? [] where s.fondoPensioneItaliano || (s.tipo == .fondoPensione && s.paese != "IT" && regole.estero.statiSEE.contains(s.paese)) {
            let abitudine = abitudini.last { $0.chiave == RegolaFiscale.fondo(s.nome) }?.voce
            var daChiedere: [Operazione] = []
            for o in s.operazioni where o.tipo.entraCapitale && o.data.anno == anno && !Portafoglio.èSituazioneIniziale(o) {
                let euro = Decimal(centesimi: (o.importo + o.commissioni) * o.cambioEUR)
                // un bonifico dal proprio conto l'ha fatto lui; senza bonifico può essere passato dalla busta paga
                switch o.natura.isEmpty && o.movimento == nil ? abitudine : o.natura {
                case nil: daChiedere.append(o); versamentiIncerti += euro; continue
                case "tfr": continue
                case "bustaPaga": bustaPaga += euro; continue
                default: break
                }
                spese.append(SpesaFiscale(id: "o|\(o.persistentModelID.hashValue)", voce: "previdenzaComplementare", data: o.data, nome: s.piattaforma.isEmpty ? s.nome : s.piattaforma,
                                          importo: euro, movimento: o.movimento, prova: .certificazione))
            }
            if !daChiedere.isEmpty { versamentiDaChiedere.append(daChiedere.sorted { $0.data < $1.data }) }
        }

        // domande, tranne quelle che non cambierebbero nulla: sotto la franchigia le spese non valgono
        let lavori = ((try? context.fetchCount(FetchDescriptor<Movimento>(predicate: #Predicate { $0.voceFiscale == "ristrutturazione" }))) ?? 0) > 0
        let aperte = SpeseFiscali.domande(movimenti, familiari: situazione.familiariACarico == true, ristrutturazione: lavori)
        let contati = Dictionary(grouping: spese, by: \.voce).mapValues { $0.reduce(0) { $0 + $1.importo } }
        for (voce, tipi) in [("sanitarie", [.farmacia, .scontrinoSenzaCodice, .dispositivo, .cura, .curaInContanti, .ottica]), ("veterinarie", [.veterinario, .veterinarioInContanti])] as [(String, [DomandaFiscale.Tipo])] {
            let possibili = (contati[voce] ?? 0) + aperte.filter { tipi.contains($0.tipo) }.reduce(0) { $0 + Decimal(centesimi: $1.totale) }
                + documentiDaChiedere.filter { $0.voce == voce }.reduce(0) { $0 + $1.daChiedere(conCarta: false) }
            guard possibili > 0, possibili <= regole.spesa(voce)?.franchigia ?? 0 else { continue }
            sottoFranchigia[voce] = possibili
            documentiDaChiedere.removeAll { $0.voce == voce }
        }
        let utili = aperte.filter { d in !d.tipo.risposte.contains { sottoFranchigia[$0.voce ?? ""] != nil } }
        domande = utili.filter { $0.tipo != .farmacia }
        farmacie = utili.filter { $0.tipo == .farmacia }

        calcola(Self.soloDocumentiUtili(spese, regole), situazione)
        // chi cambia la precompilata può ricevere un controllo: si propone solo ciò che vale più di pochi euro
        differenze = differenze.filter { recupera($0) >= 5 }
        estero = EsteroFiscale.rapporti(anno: anno, in: context, oggi: oggi, regole: regole)
    }

    /// Quanto può far tornare al massimo correggere una differenza: niente, se le spese non superano la franchigia.
    func recupera(_ d: Differenza) -> Decimal {
        let (voce, importo): (String, Decimal) = switch d {
        case .contanti(let doc, _), .esclusa(let doc, _): (doc.voce, doc.quota(voce: doc.voce, conCarta: true))
        case .assente(let m): (m.voceFiscale, m.quotaFiscale(polizza: dati.rimborsiDaPolizza.contains(m.identitaFiscale)))
        }
        let vale = importo * (regole.spesa(voce)?.percentuale ?? 0) / 100
        if case .esclusa = d { return vale.tondo() }   // non è ancora tra le spese contate
        return min(vale, gruppo(voce)?.vale ?? 0).tondo()
    }

    /// Oltre il massimo una spesa non aggiunge nulla: si chiedono solo i documenti che bastano a raggiungerlo, dai più grandi.
    private static func soloDocumentiUtili(_ spese: [SpesaFiscale], _ regole: Regole730) -> [SpesaFiscale] {
        var spese = spese, coperto: [String: Decimal] = [:]
        func tetto(_ s: SpesaFiscale) -> (chiave: String, massimo: Decimal)? {
            guard let v = regole.spesa(s.voce), let m = v.massimo else { return nil }
            return (v.massimoPer == "totale" ? s.voce : s.voce + "|" + s.persona, m)
        }
        for s in spese where s.prova != .manca { if let t = tetto(s) { coperto[t.chiave, default: 0] += s.importo } }
        for i in spese.indices.filter({ spese[$0].prova == .manca }).sorted(by: { spese[$0].importo > spese[$1].importo }) {
            guard let t = tetto(spese[i]) else { continue }
            if coperto[t.chiave, default: 0] >= t.massimo { spese[i].prova = .nonServe } else { coperto[t.chiave, default: 0] += spese[i].importo }
        }
        return spese
    }

    // MARK: Conti

    private mutating func calcola(_ spese: [SpesaFiscale], _ situazione: DatiFiscali.Situazione) {
        statoCU = CertificazioneUnica.controlla(dati.cu, anno: legge, regole: regole)
        nonCoperto = CertificazioneUnica.nonCoperti(dati.cu, regole)
        if situazione.familiariACarico == true, !dati.cu.contains(where: { $0[362] > 0 }) { nonCoperto.append(String(localized: "familiari a carico")) }
        if situazione.altriRedditi == true { nonCoperto.append(String(localized: "case, terreni o altri redditi")) }

        let cu = CertificazioneUnica.usate(dati.cu)
        let soloCU = CertificazioneUnica.ingresso(dati.cu, anno: legge, regole: regole)
        // somma per voce e per persona: nel modello ogni importo si arrotonda all'euro prima di fare i conti
        var persone: [String: Int] = ["": 0], somme: [String: [Int: Decimal]] = [:]
        for s in spese {
            if persone[s.persona] == nil { persone[s.persona] = persone.count }
            somme[s.voce, default: [:]][persone[s.persona]!, default: 0] += s.importo
        }
        for (voce, tolto) in CertificazioneUnica.rimborsi(cu, regole) {
            var resta = tolto
            for (p, x) in somme[voce] ?? [:] { let t = min(x, resta); somme[voce]![p] = x - t; resta -= t }
        }
        // il datore può aver già contato le stesse spese: vale la cifra più alta, mai la somma
        for (voce, importo) in Dictionary(grouping: CertificazioneUnica.oneri(cu, regole), by: \.voce).mapValues({ $0.reduce(0) { $0 + $1.importo } }) {
            if importo > (somme[voce] ?? [:]).values.reduce(0, +) { somme[voce] = [0: importo] }
        }
        // interessi del mutuo: li dice la certificazione della banca, la data del contratto sceglie il codice
        if let m = situazione.mutuo, let interessi = m.interessi, interessi > 0, let quando = m.annoContratto, let voce = regole.spesa(prefisso: "mutuo", contratto: quando)?.id {
            somme[voce, default: [:]][0] = interessi
        }
        let nellaBusta = cu.reduce(0) { $0 + $1[413] }   // versati tramite il datore ma non dedotti
        if nellaBusta > 0 { somme["previdenzaComplementare", default: [:]][0, default: 0] += nellaBusta }
        for voce in ["ristrutturazione", "mobili", "risparmioEnergetico"] where (somme[voce] ?? [:]).values.reduce(0, +) > 0 {
            nonCoperto.append(String(localized: "lavori in casa o mobili, che si detraggono in dieci anni"))
            break
        }
        let massimoUniversita = Self.massimo(situazione.universita, regole)
        if somme["universitaNonStatale"] != nil, massimoUniversita == nil { nonCoperto.append(String(localized: "l'università privata: dimmi area e zona del corso, il massimo dipende da quelle")) }

        ingresso = soloCU
        ingresso.giaDedottiPrevidenza = max(soloCU.giaDedottiPrevidenza, bustaPaga.tondo())
        ingresso.spese = somme.sorted { $0.key < $1.key }.flatMap { voce, persone -> [Motore730.Ingresso.Voce] in
            guard let s = regole.spesa(voce), s.tipo != "detrazioneARate" else { return [] }
            return persone.sorted { $0.key < $1.key }.map { .init(id: voce, importo: $1.tondo(), persona: $0, massimo: voce == "universitaNonStatale" ? massimoUniversita : nil) }.filter { $0.importo > 0 }
        }
        let pagato = spese.filter { $0.voce == VoceSpeciale.affitto }.reduce(0) { $0 + $1.importo }
        scegliAffitto(situazione, pagato: pagato)
        esito = Motore730.calcola(ingresso, anno: legge, regole: regole)

        if statoCU == .torna, nonCoperto.isEmpty {
            let senza = Motore730.calcola(soloCU, anno: legge, regole: regole)
            let r = saldi(esito, cu, situazione, imponibileCU: senza[14]), prima = saldi(senza, cu, situazione, imponibileCU: senza[14])
            risultato = r
            valoreSpese = r.totale - prima.totale
            perse = max(0, min(esito[28], esito[48] - esito[16] - esito[58]))
            addizionaliIncerte = cu.count > 1 && (situazione.aliquotaRegionale == nil || situazione.aliquotaComunale == nil)
        }

        // senza la CU: quanto valgono al massimo, come se il reddito non riducesse nulla e l'imposta bastasse
        var teorico = Motore730.Ingresso()
        teorico.spese = ingresso.spese
        teorico.affitto = ingresso.affitto
        teorico.giaDedottiPrevidenza = ingresso.giaDedottiPrevidenza
        let e = Motore730.calcola(teorico, anno: legge, regole: regole)
        finoA = e[28] + e[37]
        func base(_ v: Motore730.VoceContata) -> Decimal { v.spesa.id == "etsDeduzione" ? v.importo : v.base }   // il 10% del reddito, che non si conosce
        deduzioni = e.voci.filter { $0.spesa.tipo == "deduzione" }.reduce(0) { $0 + base($1) }

        // i tre codici del mutuo sono la stessa cosa per chi legge: rate pagate e interessi stanno insieme
        func famiglia(_ voce: String) -> String { voce.hasPrefix("mutuo") && voce != "mutuoSoccorso" ? VoceSpeciale.mutuo : voce }
        let perVoce = Dictionary(grouping: spese) { famiglia($0.voce) }
        let totali = somme.reduce(into: [String: Decimal]()) { t, x in if regole.spesa(x.key) != nil { t[famiglia(x.key), default: 0] += x.value.values.reduce(0, +) } }
        gruppi = Set(perVoce.keys).union(totali.filter { $0.value != 0 }.keys).map { voce in
            var g = Gruppo(voce: voce, spese: (perVoce[voce] ?? []).sorted { $0.data > $1.data }, totale: totali[voce] ?? 0)
            let vere = risultato == nil ? e : esito, contate = vere.voci.filter { famiglia($0.spesa.id) == voce }   // con la CU si conosce il reddito
            g.deduzione = regole.spesa(voce)?.tipo == "deduzione"
            g.vale = voce == VoceSpeciale.affitto ? vere[37] : contate.reduce(0) { $0 + (g.deduzione ? base($1) : $1.base * ($1.spesa.percentuale ?? 0) / 100) }.tondo()
            return g
        }.sorted { ($0.vale, $0.totale, $0.voce) > ($1.vale, $1.totale, $1.voce) }
    }

    /// Saldo dell'IRPEF e delle addizionali di regione e comune.
    private func saldi(_ e: Motore730.Esito, _ cu: [CU], _ s: DatiFiscali.Situazione, imponibileCU: Decimal) -> Risultato {
        func somma(_ punti: Int...) -> Decimal { cu.reduce(0) { t, c in punti.reduce(t) { $0 + c[$1] } } }
        let regionale = somma(22), comunale = somma(26, 27)
        func differenza(_ trattenuta: Decimal, _ aliquota: Decimal?) -> Decimal {
            // senza IRPEF da pagare non sono dovute: torna indietro tutto ciò che è stato trattenuto
            guard e.addizionaliDovute else { return soglia(-trattenuta) }
            let tolto = max(0, imponibileCU - e[14])
            guard tolto > 0 else { return 0 }
            return soglia(-min(trattenuta, tolto * (aliquota ?? (imponibileCU > 0 ? trattenuta / imponibileCU * 100 : 0)) / 100))
        }
        func soglia(_ x: Decimal) -> Decimal { abs(x.tondo()) <= legge.importoMinimo ? 0 : x.tondo() }
        return Risultato(irpef: e[91], regionale: differenza(regionale, s.aliquotaRegionale), comunale: differenza(comunale, s.aliquotaComunale), primoAcconto: e[94], secondoAcconto: e[95])
    }

    private static func massimo(_ u: DatiFiscali.Universita?, _ regole: Regole730) -> Decimal? {
        guard let area = u?.area, let zona = u?.zona, let i = regole.universitaNonStataliMassimi.ordineZone.firstIndex(of: zona),
              let massimi = regole.universitaNonStataliMassimi.aree[area], massimi.indices.contains(i) else { return nil }
        return massimi[i]
    }

    // MARK: Affitto

    /// Tipi di detrazione a cui il contratto dà diritto quest'anno (codici del rigo E71; 0 = rigo E72).
    static func affittiPossibili(_ a: DatiFiscali.Affitto, annoNascita: Int?, anno: Int, regole: Regole730) -> [Int] {
        // il canone concordato vale di più: se non si sa, si prende il contratto libero
        [a.concordato == true ? 2 : 1] + regole.affitto.compactMap { tipo in
            guard let c = tipo.condizioni else { return nil }
            // giovani: contratto firmato prima dell'età massima, primi anni di contratto, casa diversa da quella dei genitori; vale anche l'anno del compleanno
            if let minima = c.etaMinima, let massima = c.etaMassima {
                guard let nascita = annoNascita, let firma = a.dal?.anno, a.casaDeiGenitori == false, a.canone ?? 0 > 0, firma - nascita < (a.primaDelCompleanno == true ? massima + 1 : massima),
                      (minima...massima).contains(anno - nascita), (firma..<(firma + c.primiAnni)).contains(anno) else { return nil }
                return tipo.codice
            }
            // chi ha spostato la residenza per lavoro
            return a.trasferito.map { ($0..<($0 + c.primiAnni)).contains(anno) } == true ? tipo.codice : nil
        }
    }

    private mutating func scegliAffitto(_ s: DatiFiscali.Situazione, pagato: Decimal) {
        guard s.inAffitto != false, let a = s.affitto, let dal = a.dal else { return }
        let inizio = max(dal, inizioAnno(anno)), fine = min(a.al.map { $0.aggiungendo(giorni: 1) } ?? .distantFuture, inizioAnno(anno + 1))
        guard inizio < fine else { return }
        let giorni = min(Abbinamento.giorni(da: inizio, a: fine), NSDecimalNumber(decimal: legge.giorniAnno).intValue)
        var contratto = a
        if a.canone == nil, pagato > 0, giorni > 0 { contratto.canone = (pagato * legge.giorniAnno / Decimal(giorni)).tondo() }
        let percentuale = 100 / Decimal(max(1, a.firmatari ?? 1))
        // tra quelle a cui ha diritto si prende la più alta: non si sommano
        let provate = Self.affittiPossibili(contratto, annoNascita: s.annoNascita, anno: anno, regole: regole).map { codice in
            var i = ingresso
            i.affitto = .init(codice: codice, canone: contratto.canone ?? 0, giorni: Decimal(giorni), percentuale: percentuale)
            return (codice, i, Motore730.calcola(i, anno: legge, regole: regole)[37])
        }
        guard let migliore = provate.max(by: { $0.2 < $1.2 }) else { return }
        ingresso = migliore.1
        affitto = (migliore.0, contratto.canone ?? 0, giorni, percentuale)
    }
}
