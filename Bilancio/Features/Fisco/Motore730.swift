import Foundation

/// Le regole del 730 lette da `Archivio/730-parametri.json`: aliquote, soglie, voci di spesa, punti della CU, scadenze.
/// Nel codice non c'è nessuna cifra fiscale: quando cambia la legge si cambia il file.
struct Regole730: Decodable {
    struct Anno: Decodable {
        struct Scaglione: Decodable { let oltre: Decimal; let fino: Decimal?; let percentuale: Decimal }
        struct Fino15: Decodable { let soglia, importo, minimo, minimoTempoDeterminato: Decimal }
        struct Fino28: Decodable { let soglia, fisso, variabile, divisore: Decimal }
        struct Fino50: Decodable { let soglia, importo, divisore: Decimal }
        struct Aumento: Decodable { let importo, oltre, fino: Decimal }
        struct Lavoro: Decodable { let fino15000: Fino15; let fino28000: Fino28; let fino50000: Fino50; let aumento: Aumento; let cifreDecimaliQuoziente: Int }
        struct Trattamento: Decodable { let importo, sogliaPiena, sogliaMassima, riduzioneCapienza: Decimal }
        struct Fascia: Decodable { let fino: Decimal?; let percentuale: Decimal }
        struct Somma: Decodable { let redditoMassimo: Decimal; let fasce: [Fascia] }
        struct Ulteriore: Decodable { let importo, oltre, pienaFino, fino, divisore: Decimal }
        struct Tetto: Decodable { let oltre, base, oltreBaseRidotta, baseRidotta: Decimal; let coefficientiPercentoPerFigli: [Decimal] }
        struct Riduzione: Decodable { let oltre, azzeramento: Decimal }
        struct Taglio: Decodable { let oltre, importo: Decimal }
        struct Previdenza: Decodable { let limite, limiteModello: Decimal }
        struct Acconto: Decodable { let minimo, sogliaDueRate, percentualePrimaRata: Decimal }

        let id: String
        /// Anno d'imposta, cioè dei redditi: il modello si presenta l'anno dopo.
        let anno: Int
        /// "legge", oppure "da confermare" per una proposta che non è ancora legge.
        let stato: String
        /// "definitive", "bozza" o "assenti".
        let istruzioni: String
        let modello: String
        let scaglioni: [Scaglione]
        let detrazioneLavoro: Lavoro
        let trattamentoIntegrativo: Trattamento
        let sommaEsente: Somma
        let ulterioreDetrazione: Ulteriore
        let tettoOneri: Tetto
        let riduzioneOneri: Riduzione
        let taglioOneriRedditiAlti: Taglio
        let previdenzaComplementare: Previdenza
        let acconto: Acconto
        let importoMinimo, addizionaliDovuteSeIrpefOltre, giorniAnno: Decimal
    }

    /// Una voce del quadro E. `id` è ciò che si salva in `Movimento.voceFiscale`.
    struct Spesa: Decodable {
        let id, nome, rigo: String
        let codice: Int?
        /// "detrazione", "deduzione" o "detrazioneARate" (lavori in casa: fuori dal calcolo).
        let tipo: String
        /// Voci dello stesso gruppo dividono massimo e franchigia.
        let gruppo: String
        /// "totale", oppure per chi vale il massimo ("studente", "ragazzo", "figlio"…).
        let massimoPer: String
        let percentuale, minimo, massimo, massimoPercentualeReddito, redditoMassimo: Decimal?
        let franchigia: Decimal
        let inTettoOltre75000, ridottaOltre120000: Bool
        /// "tracciabile", "tracciabileConEccezioni" (farmaci e strutture pubbliche anche in contanti), "libero", "bonificoParlante"…
        let pagamento: String
        let codiceCU: Int?
        let documento: String
        /// Mutui e polizze: il codice dipende dall'anno in cui si è firmato il contratto.
        let contrattoDal, contrattoAl: Int?
    }

    struct Affitto: Decodable {
        struct Importo: Decodable { let redditoFino, importo: Decimal }
        /// Età alla firma e anni di contratto in cui spetta.
        struct Condizioni: Decodable { let etaMinima, etaMassima: Int?; let primiAnni: Int }
        let rigo: String
        /// 0 per il rigo E72, che non ha codice.
        let codice: Int
        let importi: [Importo]
        let percentualeCanone, massimo: Decimal?
        let condizioni: Condizioni?
    }

    struct PuntoCU: Decodable { let punto: Int; let nome, rigo, uso: String }

    struct Universita: Decodable { let anno: Int; let aree: [String: [Decimal]]; let ordineZone: [String] }

    struct Estero: Decodable {
        let monitoraggioContiOltre, ivafeContoFisso, ivafeGiacenzaMediaOltre: Decimal
        let ivafeAltriProdottiPerMille, ivafeAltriProdottiPerMillePaesiPrivilegiati: Decimal
        let importoMinimo, aliquotaRedditiCapitale: Decimal
        let paesiPrivilegiati, statiSEE: [String]
        let codiciQuadroW: [String: Int]
        let codiciSenzaIvafe: [Int]
        let letterePerM31: [String: String]
    }

    struct Scadenza: Decodable { let data: String; let cosa, stato: String }
    struct Avvertenza: Decodable { let titolo, testo, breve: String }
    struct Fonte: Decodable { let titolo, stato: String; let url: URL }

    let aggiornatoAl: String
    let anni: [Anno]
    let spese: [Spesa]
    let affitto: [Affitto]
    let cu: [PuntoCU]
    let universitaNonStataliMassimi: Universita
    let estero: Estero
    let scadenze: [Scadenza]
    let avvertenza: Avvertenza
    let fonti: [String: Fonte]

    /// Il file sta nel bundle; `BILANCIO_ARCHIVIO` serve alle prove da riga di comando (come per gli esercenti).
    static func datiDelFile() -> Data {
        #if DEBUG
        if let cartella = ProcessInfo.processInfo.environment["BILANCIO_ARCHIVIO"] { return (try? Data(contentsOf: URL(fileURLWithPath: cartella + "/730-parametri.json"))) ?? Data() }
        #endif
        return Bundle.main.url(forResource: "730-parametri", withExtension: "json").flatMap { try? Data(contentsOf: $0) } ?? Data()
    }

    // senza le regole non c'è nulla da calcolare: il file è dentro l'app e `autoverifica` controlla che si legga
    static let attuali = try! JSONDecoder().decode(Regole730.self, from: datiDelFile())

    /// Regole di un anno d'imposta. Finché non escono si usano le ultime in vigore: il risultato è provvisorio.
    func anno(_ n: Int) -> Anno {
        let inVigore = anni.filter { $0.stato == "legge" }.sorted { $0.anno < $1.anno }
        return inVigore.last { $0.anno <= n } ?? inVigore[0]
    }

    /// Vero finché le istruzioni ufficiali di quell'anno non sono definitive.
    func provvisorio(_ n: Int) -> Bool { anno(n).anno != n || anno(n).istruzioni != "definitive" }

    func spesa(_ id: String) -> Spesa? { spese.first { $0.id == id } }
    /// La voce giusta tra quelle di un gruppo ("mutuo", "vitaInfortuni") per l'anno in cui è stato firmato il contratto.
    func spesa(prefisso: String, contratto anno: Int) -> Spesa? {
        spese.first { $0.id.hasPrefix(prefisso) && ($0.contrattoDal != nil || $0.contrattoAl != nil) && anno >= $0.contrattoDal ?? 0 && anno <= $0.contrattoAl ?? .max }
    }
    func punto(_ n: Int) -> PuntoCU? { cu.first { $0.punto == n } }
}

extension Decimal {
    /// Arrotonda alle cifre indicate; mezzo euro sale. Le divisioni lasciano 374,4999…9 al posto di 374,5: prima si ripulisce.
    func tondo(_ cifre: Int = 0, _ modo: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var v = self, r = Decimal()
        if modo == .plain { NSDecimalRound(&r, &v, 20, .plain); v = r }
        NSDecimalRound(&r, &v, cifre, modo)
        return r
    }
    /// Un importo dell'app, al centesimo. Un numero assurdo (letto male da un file) vale zero invece di far cadere l'app.
    init(centesimi x: Double) { self = Decimal(Int(exactly: (x * 100).rounded()) ?? 0) / 100 }
    var double: Double { NSDecimalNumber(decimal: self).doubleValue }
    /// "1.250 €": nel 730 gli importi sono in euro interi.
    var euroInteri: String { double.euroTondo }
}

/// Calcolo del 730 di un dipendente, rigo per rigo come nella circolare di liquidazione dell'Agenzia delle Entrate.
/// Un importo si arrotonda all'euro solo alla fine del suo rigo.
enum Motore730 {

    struct Ingresso: Decodable {
        struct Voce: Decodable {
            let id: String
            let importo: Decimal
            /// Chi ha sostenuto la spesa: alcuni massimi valgono per persona.
            var persona: Int? = nil
            /// Solo per le università non statali: il massimo dipende da area e zona.
            var massimo: Decimal? = nil
        }
        struct Canone: Decodable { let codice: Int; let canone, giorni, percentuale: Decimal }

        var redditoLavoro: Decimal = 0
        var giorni: Decimal = 0
        var tempoDeterminato = false
        /// Redditi esenti di ricercatori e impatriati: contano solo per il taglio del cuneo.
        var quotaEsente: Decimal = 0
        /// Premi e aumenti a imposta sostitutiva: contano solo per il diritto al trattamento integrativo.
        var sostitutiva: Decimal = 0
        var figliACarico = 0
        var spese: [Voce] = []
        var affitto: Canone? = nil
        /// Fondo pensione già tolto dal reddito dal datore di lavoro (CU 412).
        var giaDedottiPrevidenza: Decimal = 0
        var ritenute: Decimal = 0
        var trattamentoErogato: Decimal = 0
        var sommaErogata: Decimal = 0
        /// Acconti versati + credito dell'anno prima − affitto già pagato dal datore (righi 62 + 61 − 64).
        var acconti: Decimal = 0
        /// CU 719 e 721; se mancano valgono il reddito e i giorni della CU.
        var redditoArt49: Decimal? = nil
        var giorniArt49: Decimal? = nil
    }

    /// Cosa resta di una voce di spesa dopo massimo, franchigia e tetti.
    struct VoceContata {
        let spesa: Regole730.Spesa
        let importo: Decimal
        /// Dopo il massimo, prima della franchigia: è ciò che si scrive nel modello.
        let ammesso: Decimal
        /// Su questo si calcola la percentuale (per le deduzioni è ciò che si toglie dal reddito).
        var base: Decimal
    }

    struct Esito {
        /// Righi del prospetto 730-3. Il 91 è positivo se c'è da pagare, negativo se torna indietro.
        let righi: [String: Decimal]
        let voci: [VoceContata]
        subscript(rigo: Int) -> Decimal { righi[String(rigo)] ?? 0 }
        /// Le addizionali di regione e comune si pagano solo se resta dell'IRPEF da pagare.
        var addizionaliDovute: Bool { righi["addizionaliDovute"] == 1 }
    }

    static func imposta(_ imponibile: Decimal, _ a: Regole730.Anno) -> Decimal {
        a.scaglioni.reduce(0) { $0 + max(0, min(imponibile, $1.fino ?? imponibile) - $1.oltre) * $1.percentuale / 100 }
    }

    /// Percentuale dell'ultimo scaglione toccato: quanto fa risparmiare un euro dedotto.
    static func aliquota(_ imponibile: Decimal, _ a: Regole730.Anno) -> Decimal {
        a.scaglioni.last { imponibile > $0.oltre }?.percentuale ?? a.scaglioni[0].percentuale
    }

    /// Detrazione per lavoro dipendente, non arrotondata. `minimoAGiorni`: il datore riduce anche il minimo in base ai giorni, il 730 no.
    static func detrazioneLavoro(_ r: Decimal, giorni: Decimal, tempoDeterminato: Bool, minimoAGiorni: Bool = false, _ a: Regole730.Anno) -> Decimal {
        let d = a.detrazioneLavoro, quota = giorni / a.giorniAnno
        let aumento = r > d.aumento.oltre && r <= d.aumento.fino ? d.aumento.importo : 0
        if r <= d.fino15000.soglia {
            let minimo = tempoDeterminato ? d.fino15000.minimoTempoDeterminato : d.fino15000.minimo
            return max(d.fino15000.importo * quota, minimoAGiorni ? minimo * quota : minimo)
        }
        if r <= d.fino28000.soglia {
            let q = ((d.fino28000.soglia - r) / d.fino28000.divisore).tondo(d.cifreDecimaliQuoziente, .down)
            return (d.fino28000.fisso + d.fino28000.variabile * q) * quota + aumento
        }
        if r <= d.fino50000.soglia {
            return d.fino50000.importo * ((d.fino50000.soglia - r) / d.fino50000.divisore).tondo(d.cifreDecimaliQuoziente, .down) * quota + aumento
        }
        return 0
    }

    // ponytail: un solo contribuente, senza familiari a carico, immobili, altri redditi e rate edilizie: chi chiama lo dice
    // all'utente e non mostra il totale (`Fisco.nonCoperto`). Per aggiungerne uno basta un addendo al rigo 48 o al rigo 11.
    static func calcola(_ i: Ingresso, anno a: Regole730.Anno, regole: Regole730 = .attuali, minimoAGiorni: Bool = false) -> Esito {
        let r = i.redditoLavoro, quota = i.giorni / a.giorniAnno, reddito49 = i.redditoArt49 ?? r, giorni49 = i.giorniArt49 ?? i.giorni

        // Spese: prima si sommano i pagamenti della stessa voce, poi minimo, massimo e franchigia, nell'ordine della tabella.
        var voci: [VoceContata] = [], resto: [String: Decimal] = [:], franchigia: [String: Decimal] = [:]
        for s in regole.spese where r <= s.redditoMassimo ?? r {
            // Il massimo vale per persona solo se la voce lo dice (scuola, sport, nido…): abbonamenti e veterinario ne hanno uno solo.
            let gruppi = Dictionary(grouping: i.spese.filter { $0.id == s.id }) { s.massimoPer == "totale" ? s.gruppo : "\(s.gruppo)#\($0.persona ?? 0)" }
            for (chiave, pagamenti) in gruppi.sorted(by: { $0.key < $1.key }) {
                let importo = pagamenti.reduce(0) { $0 + $1.importo }
                var x = importo < s.minimo ?? 0 ? 0 : importo
                if s.id == "previdenzaComplementare" { x = min(x, max(0, a.previdenzaComplementare.limiteModello - i.giaDedottiPrevidenza)) }
                if let p = s.massimoPercentualeReddito { x = min(x, r * p / 100) }
                if let m = pagamenti.compactMap(\.massimo).max() ?? s.massimo {
                    x = min(x, resto[chiave] ?? m)
                    resto[chiave] = (resto[chiave] ?? m) - x
                }
                let libera = franchigia[s.gruppo] ?? regole.spese.first { $0.gruppo == s.gruppo }!.franchigia, f = min(x, libera)
                franchigia[s.gruppo] = libera - f
                voci.append(VoceContata(spesa: s, importo: importo, ammesso: x, base: x - f))
            }
        }
        // Redditi alti: tetto alle spese che si possono detrarre, riempito partendo dalla percentuale più alta.
        if r > a.tettoOneri.oltre {
            let t = a.tettoOneri
            var spazio = ((r > t.oltreBaseRidotta ? t.baseRidotta : t.base) * t.coefficientiPercentoPerFigli[min(i.figliACarico, 3)] / 100).tondo()
            let ordine = voci.indices.filter { voci[$0].spesa.tipo == "detrazione" && voci[$0].spesa.inTettoOltre75000 }.sorted {
                let x = voci[$0].spesa, y = voci[$1].spesa
                return x.percentuale! != y.percentuale! ? x.percentuale! > y.percentuale! : !x.ridottaOltre120000 && y.ridottaOltre120000
            }
            for k in ordine { voci[k].base = min(voci[k].base, spazio); spazio -= voci[k].base }
        }
        let z = a.riduzioneOneri, taglio = a.taglioOneriRedditiAlti
        let coefficiente = r <= z.oltre ? 1 : max(0, (z.azzeramento - r) / (z.azzeramento - z.oltre))
        var perAliquota: [Decimal: Decimal] = [:], tagliabile: Decimal = 0
        for v in voci where v.spesa.tipo == "detrazione" {
            let s = v.spesa, d = v.base * s.percentuale! / 100 * (s.ridottaOltre120000 ? coefficiente : 1)
            if taglio.importo > 0 && r > taglio.oltre && (s.percentuale == 19 && s.gruppo != "sanitarie" || s.id == "partiti") { tagliabile += d }
            else { perAliquota[s.percentuale!, default: 0] += d }
        }
        let r28 = perAliquota.values.reduce(0) { $0 + $1.tondo() } + max(0, tagliabile - taglio.importo).tondo()

        // Imposta e detrazioni.
        let deduzioni = voci.filter { $0.spesa.tipo == "deduzione" }.reduce(0) { $0 + $1.base }
        let r13 = min(deduzioni, r).tondo(), r14 = r - r13, r16 = imposta(r14, a).tondo()
        let r25 = i.giorni > 0 && r > 0 ? detrazioneLavoro(r, giorni: i.giorni, tempoDeterminato: i.tempoDeterminato, minimoAGiorni: minimoAGiorni, a).tondo() : 0
        let rCuneo = r + i.quotaEsente, u = a.ulterioreDetrazione
        var r34: Decimal = 0
        if rCuneo > u.oltre && rCuneo <= u.fino { r34 = (u.importo * (rCuneo <= u.pienaFino ? 1 : (u.fino - rCuneo) / u.divisore) * giorni49 / a.giorniAnno).tondo() }
        var r37: Decimal = 0
        if let c = i.affitto, let t = regole.affitto.first(where: { $0.codice == c.codice }), let fascia = t.importi.first(where: { r <= $0.redditoFino }) {
            let dalCanone = min(c.canone * (t.percentualeCanone ?? 0) / 100, t.massimo ?? 0)
            r37 = (max(fascia.importo, dalCanone) * c.giorni / a.giorniAnno * c.percentuale / 100).tondo()
        }
        let r48 = r25 + r28 + r34 + r37, r50 = max(0, r16 - r48)
        let r58 = r == 0 ? 0 : r37 - min(r37, max(0, r16 - r25))      // la parte dell'affitto che non trova imposta si riceve lo stesso

        // Trattamento integrativo e somma esente.
        let ti = a.trattamentoIntegrativo, baseTI = r + i.sostitutiva
        let sconto = rCuneo <= ti.sogliaPiena ? ti.riduzioneCapienza * quota : 0
        let capiente = imposta(baseTI, a) > max(0, detrazioneLavoro(baseTI, giorni: i.giorni, tempoDeterminato: i.tempoDeterminato, minimoAGiorni: minimoAGiorni, a) - sconto)
        var r68: Decimal = 0
        if r > 0 && capiente {
            if rCuneo <= ti.sogliaPiena { r68 = (ti.importo * quota).tondo() }
            else if rCuneo <= ti.sogliaMassima {
                let vecchiMutui = voci.filter { $0.spesa.id == "mutuoFino2021" }.reduce(0) { $0 + $1.base * $1.spesa.percentuale! / 100 }
                r68 = (min(max(0, r25 + vecchiMutui - r16), ti.importo) * quota).tondo()
            }
        }
        var r65: Decimal = 0
        if reddito49 > 0 && giorni49 > 0 && rCuneo <= a.sommaEsente.redditoMassimo {
            let annuo = (reddito49 + i.quotaEsente) * a.giorniAnno / giorni49
            r65 = (reddito49 * a.sommaEsente.fasce.first { annuo <= $0.fino ?? annuo }!.percentuale / 100).tondo()
        }

        // Saldo.
        let r60 = r50 - r58 - i.ritenute
        let saldo = r60 - i.acconti - (r68 - i.trattamentoErogato) - (r65 - i.sommaErogata)
        let c = a.acconto, prima = r60 >= c.sogliaDueRate ? (r60 * c.percentualePrimaRata / 100).tondo() : 0
        return Esito(righi: [
            "11": r, "13": r13, "14": r14, "16": r16, "25": r25, "28": r28, "34": r34, "37": r37, "48": r48, "50": r50, "58": r58, "59": i.ritenute, "60": r60,
            "65": r65, "66": max(0, r65 - i.sommaErogata), "67": max(0, i.sommaErogata - r65),
            "68": r68, "69": max(0, r68 - i.trattamentoErogato), "70": max(0, i.trattamentoErogato - r68),
            "91": abs(saldo) <= a.importoMinimo ? 0 : saldo, "94": prima, "95": r60 >= c.minimo ? r60 - prima : 0,
            "addizionaliDovute": r16 - r48 > a.addizionaliDovuteSeIrpefOltre ? 1 : 0,
        ], voci: voci)
    }

    struct GiacenzaEstera: Decodable { let giacenza, giorni, quota: Decimal }

    /// IVAFE (la tassa annua sui conti all'estero) dei conti tenuti presso lo stesso intermediario: la soglia si verifica sulla somma, per la propria quota.
    static func ivafe(_ conti: [GiacenzaEstera], _ e: Regole730.Estero, giorniAnno: Decimal) -> [Decimal] {
        let media = conti.reduce(0) { $0 + $1.giacenza * $1.quota / 100 }
        return conti.map { media > e.ivafeGiacenzaMediaOltre ? (e.ivafeContoFisso * $0.quota / 100 * $0.giorni / giorniAnno).tondo() : 0 }
    }

    #if DEBUG
    private struct Prove: Decodable {
        struct Prova: Decodable { let nome, parametri: String; let ingresso: Ingresso; let atteso: [String: Decimal] }
        struct Conti: Decodable { let nome: String; let conti: [GiacenzaEstera]; let dovute: [Decimal]; let daVersare: Decimal }
        struct Estero: Decodable { let prove: [Conti] }
        let prove: [Prova]
        let estero: Estero
    }

    /// Tutte le prove del file, comprese quelle pubblicate dall'Agenzia.
    static func autoverifica() {
        let regole = Regole730.attuali
        precondition(regole.anni[0].sommaEsente.fasce[0].percentuale == Decimal(string: "7.1")!, "i decimali del JSON devono restare esatti")
        let prove = try! JSONDecoder().decode(Prove.self, from: Regole730.datiDelFile())
        var confronti = 0
        for p in prove.prove {
            for v in p.ingresso.spese { precondition(regole.spesa(v.id) != nil, "spesa sconosciuta: \(v.id)") }
            let e = calcola(p.ingresso, anno: regole.anni.first { $0.id == p.parametri }!)
            for (rigo, atteso) in p.atteso {
                confronti += 1
                precondition(e.righi[rigo] == atteso, "730 «\(p.nome)»: rigo \(rigo) atteso \(atteso), calcolato \(e.righi[rigo].map { "\($0)" } ?? "assente")")
            }
        }
        for p in prove.estero.prove {
            confronti += 2
            let dovute = ivafe(p.conti, regole.estero, giorniAnno: regole.anni[0].giorniAnno), totale = dovute.reduce(0, +)
            precondition(dovute == p.dovute && (totale <= regole.estero.importoMinimo ? 0 : totale) == p.daVersare, "IVAFE «\(p.nome)»: \(dovute)")
        }
        // un anno senza regole usa le ultime in vigore e lo dice; una proposta di legge non si usa mai
        precondition(regole.anno(2031).stato == "legge" && regole.provvisorio(2031) && !regole.provvisorio(2025))
        // condizioni scritte solo a parole nella ricerca e aggiunte al file dell'app: se qualcuno lo ricopia senza, qui si vede
        precondition(regole.spesa(prefisso: "mutuo", contratto: 2021)?.id == "mutuoFino2021" && regole.spesa(prefisso: "mutuo", contratto: 2023)?.id == "mutuo2022_2024"
                     && regole.spesa(prefisso: "mutuo", contratto: 2027)?.id == "mutuoDal2025" && regole.affitto.filter { $0.condizioni != nil }.map(\.codice).sorted() == [0, 4])
        print("Motore730.autoverifica OK: \(prove.prove.count + prove.estero.prove.count) prove, \(confronti) confronti")
    }
    #endif
}
