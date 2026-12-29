import Foundation

/// Un rigo del 730 come va copiato: le sue colonne, e perché.
struct RigaModello: Identifiable {
    struct Campo {
        /// nil = il rigo ha una colonna sola.
        let colonna: Int?
        let nome: String
        let valore: String
    }
    /// Dove porta un tocco.
    enum Origine { case cu, spese(String), affitto, estero, calcolo }

    /// "C", "E", "F", "W", "M", oppure "730-3" per il calcolo.
    let quadro: String
    let rigo: String
    let nome: String
    let campi: [Campo]
    let perche: String
    let origine: Origine
    var id: String { quadro + rigo }
    /// La cifra che conta, scritta per leggerla; nil se il rigo è fatto di codici.
    var cifra: String? {
        let colonna: Int? = quadro == "W" ? 8 : quadro == "M" ? 3 : rigo == "E71" && campi.last?.colonna != 4 ? 2 : campi.last?.colonna
        guard rigo != "C14", rigo != "C20", rigo != "E72", !rigo.hasPrefix("C4"), let v = campi.first(where: { $0.colonna == colonna })?.valore, let n = Decimal(string: v) else { return nil }
        // nel prospetto dell'Agenzia i saldi non hanno segno: stanno nella colonna del credito o in quella del debito
        if quadro == "730-3", ["60", "91", "92", "93"].contains(rigo), n != 0 { return n < 0 ? String(localized: "\((-n).euroInteri) a credito") : String(localized: "\(n.euroInteri) a debito") }
        return rigo == "C5" || (rigo == "E71" && colonna == 2) ? String(localized: "\(v) giorni") : n.euroInteri
    }
}

extension Regole730 {
    /// Un testo del file delle regole nella lingua del telefono.
    static func tradotto(_ s: String) -> String { Bundle.main.localizedString(forKey: s, value: s, table: nil) }
}

extension Prospetto {
    static func nomeQuadro(_ q: String) -> String {
        switch q {
        case "C": String(localized: "Quadro C: il lavoro")
        case "E": String(localized: "Quadro E: le spese")
        case "F": String(localized: "Quadro F: gli acconti già pagati")
        case "W": String(localized: "Quadro W: conti e investimenti all'estero")
        case "M": String(localized: "Quadro M: redditi esteri a imposta fissa")
        default: String(localized: "Il calcolo (prospetto 730-3)")
        }
    }

    /// Tutti i righi compilati, nell'ordine del modello.
    var righe: [RigaModello] { righeC + righeE + righeF + righeW + (risultato == nil ? [] : righeCalcolo) }

    // MARK: Quadro C e F, dalla CU

    private func somma(_ punto: Int) -> Decimal { CertificazioneUnica.usate(dati.cu).reduce(0) { $0 + $1[punto] } }

    /// Un campo per ogni punto compilato della CU.
    private func campi(_ punti: [(Int, Int?)], codici: Set<Int> = []) -> [RigaModello.Campo] {
        punti.compactMap { punto, colonna in
            // con più CU un codice vale 1 se almeno una dice 1; i giorni sono quelli del calcolo, contati una volta sola
            let v = codici.contains(punto) ? CertificazioneUnica.usate(dati.cu).map { $0[punto] }.filter { $0 > 0 }.min() ?? 0 : punto == 721 ? ingresso.giorniArt49 ?? 0 : somma(punto).tondo()
            guard v > 0 else { return nil }
            return .init(colonna: colonna, nome: Regole730.tradotto(regole.punto(punto)?.nome ?? "") + String(localized: " (punto \(punto))"), valore: "\(v)")
        }
    }

    private func dallaCU(_ quadro: String, _ rigo: String, _ nome: String, _ punti: [(Int, Int?)], codici: Set<Int> = [], _ perche: String) -> RigaModello? {
        let c = campi(punti, codici: codici)
        return c.isEmpty ? nil : RigaModello(quadro: quadro, rigo: rigo, nome: nome, campi: c, perche: perche, origine: .cu)
    }

    private var righeC: [RigaModello] {
        let cu = CertificazioneUnica.usate(dati.cu)
        guard !cu.isEmpty else { return [] }
        var r: [RigaModello] = []
        // tre righi per foglio: dal quarto si aggiunge un modulo e si riparte da C1
        func modulo(_ n: Int) -> String { n > 0 ? String(localized: " (modulo \(n + 1))") : "" }
        for c in cu {
            for (punto, contratto) in [(1, 1), (2, 2)] where c[punto] > 0 {
                r.append(RigaModello(quadro: "C", rigo: "C\(r.count % 3 + 1)" + modulo(r.count / 3), nome: String(localized: "Reddito da lavoro dipendente"), campi: [
                    .init(colonna: 1, nome: String(localized: "Tipo: lavoro dipendente"), valore: "2"),
                    .init(colonna: 2, nome: contratto == 1 ? String(localized: "Contratto a tempo indeterminato") : String(localized: "Contratto a tempo determinato"), valore: "\(contratto)"),
                    .init(colonna: 3, nome: String(localized: "Reddito (punto \(punto))"), valore: "\(c[punto].tondo())"),
                ], perche: String(localized: "Il reddito lordo dell'anno, già tolti i contributi. Un rigo per ogni datore."), origine: .cu))
            }
        }
        let preso = String(localized: "Si copia dalla CU.")
        // premi di risultato: due blocchi uguali nella CU, un rigo C4 per ciascuno
        var premi = 0
        for c in cu {
            for p in [571, 591] where c[p] > 0 && [p + 1, p + 2, p + 5, p + 7, p + 8].contains(where: { c[$0] > 0 }) {
                let valori: [(Int, Int, String)] = [(1, p, String(localized: "Tipo di limite")), (2, p + 7, String(localized: "Somme a tassazione ordinaria")), (3, p + 1, String(localized: "Somme a imposta sostitutiva")),
                                                    (4, p + 5, String(localized: "Imposta sostitutiva trattenuta")), (5, p + 2, String(localized: "Benefit")), (6, p + 8, String(localized: "Benefit a tassazione ordinaria"))]
                var campi = valori.filter { c[$0.1] > 0 }.map { RigaModello.Campo(colonna: $0.0, nome: $0.2 + String(localized: " (punto \($0.1))"), valore: "\(c[$0.1].tondo())") }
                if c[p + 7] > 0 { campi.append(.init(colonna: 7, nome: String(localized: "Confermi la tassazione ordinaria"), valore: "X")) }
                else if c[p + 1] > 0 { campi.append(.init(colonna: 8, nome: String(localized: "Confermi l'imposta sostitutiva"), valore: "X")) }
                r.append(RigaModello(quadro: "C", rigo: "C4" + modulo(premi), nome: String(localized: "Premi di risultato"), campi: campi,
                                     perche: String(localized: "Le tasse sono già state trattenute, ma vanno indicati lo stesso: contano per il bonus del rigo C14."), origine: .cu))
                premi += 1
            }
        }
        return r + [
            RigaModello(quadro: "C", rigo: "C5", nome: String(localized: "Giorni di lavoro"), campi: [.init(colonna: 1, nome: String(localized: "Lavoro dipendente (punto 6)"), valore: "\(ingresso.giorni)")],
                        perche: String(localized: "Le detrazioni si calcolano sui giorni lavorati: \(legge.giorniAnno.double.quote) per un anno intero."), origine: .cu),
            dallaCU("C", "C9", String(localized: "Ritenute IRPEF"), [(21, nil)], String(localized: "Le tasse che il datore ha già trattenuto dallo stipendio: è ciò che può tornare indietro.")),
            dallaCU("C", "C10", String(localized: "Addizionale regionale trattenuta"), [(22, nil)], preso),
            dallaCU("C", "C11", String(localized: "Addizionale comunale, acconto"), [(26, nil)], preso),
            dallaCU("C", "C12", String(localized: "Addizionale comunale, saldo"), [(27, nil)], preso),
            dallaCU("C", "C13", String(localized: "Addizionale comunale, acconto dell'anno dopo"), [(29, nil)], preso),
            dallaCU("C", "C14", String(localized: "Bonus in busta paga e taglio del cuneo"), [(390, 1), (391, 2), (718, 5), (719, 6), (721, 8), (724, 9), (725, 10)], codici: [390, 718, 724],
                    String(localized: "Dice quanto hai già ricevuto in busta: il 730 lo confronta con quanto ti spetta.")),
            dallaCU("C", "C20", String(localized: "Aumenti e turni a imposta ridotta"), [(665, 1), (669, 2), (666, 3), (667, 4)], codici: [665], preso),
        ].compactMap { $0 }
    }

    private var righeF: [RigaModello] {
        [dallaCU("F", "F1", String(localized: "Acconti trattenuti con il 730 dell'anno scorso"), [(121, 1), (122, 2), (124, 3)], String(localized: "Li hai già pagati: si tolgono da ciò che devi.")),
         somma(371) > 0 ? RigaModello(quadro: "F", rigo: "F11", nome: String(localized: "Detrazione per l'affitto già pagata dal datore"), campi: [
            .init(colonna: 1, nome: String(localized: "Codice"), valore: "2"), .init(colonna: 2, nome: String(localized: "Importo (punto 371)"), valore: "\(somma(371).tondo())"),
         ], perche: String(localized: "L'hai già avuta in busta paga: senza questo rigo verrebbe contata due volte."), origine: .cu) : nil].compactMap { $0 }
    }

    // MARK: Quadro E

    private var righeE: [RigaModello] {
        var r: [RigaModello] = [], liberi = 8
        func riga(_ rigo: String, _ v: Motore730.VoceContata, _ campi: [RigaModello.Campo], _ perche: String) {
            r.append(RigaModello(quadro: "E", rigo: rigo, nome: SpeseFiscali.nome(v.spesa.id, regole), campi: campi, perche: perche, origine: .spese(v.spesa.id.hasPrefix("mutuo") && v.spesa.id != "mutuoSoccorso" ? VoceSpeciale.mutuo : v.spesa.id)))
        }
        // senza la CU il motore non conosce il reddito, ma ciò che si scrive nel quadro E non cambia
        for v in esito.voci.sorted(by: { ($0.spesa.rigo, $0.spesa.codice ?? 0) < ($1.spesa.rigo, $1.spesa.codice ?? 0) }) where v.ammesso.tondo() > 0 || v.spesa.id == "etsDeduzione" {
            let s = v.spesa, cifra = (s.id == "etsDeduzione" ? v.importo : v.ammesso).tondo(), importo = "\(cifra)"
            let codice = RigaModello.Campo(colonna: 1, nome: String(localized: "Codice della spesa"), valore: "\(s.codice ?? 0)")
            var perche = v.importo > v.ammesso && s.id != "etsDeduzione" ? String(localized: "Hai speso \(v.importo.euroInteri), ma il massimo è \(cifra.euroInteri).") + " " : ""
            if s.tipo == "deduzione" { perche += String(localized: "Si toglie dal reddito: fa risparmiare l'aliquota più alta che paghi.") }
            else if s.franchigia > 0 { perche += String(localized: "Si scrive tutto l'importo. Il calcolo poi toglie \(s.franchigia.euroInteri) di franchigia e ti riconosce il \((s.percentuale ?? 0).double.quote)% del resto.") }
            else { perche += String(localized: "Ti spetta il \((s.percentuale ?? 0).double.quote)% di questa cifra.") }
            switch s.rigo {
            case "E1": riga("E1", v, [.init(colonna: 2, nome: String(localized: "Spese sanitarie"), valore: importo)], perche)
            case "E7": riga("E7", v, [codice, .init(colonna: 2, nome: String(localized: "Interessi pagati"), valore: importo)], perche)
            case "E8-E10":
                // tre righi per modulo: dal quarto codice si aggiunge un modulo e si riparte da E8
                let modulo = (liberi - 8) / 3
                riga("E\(8 + (liberi - 8) % 3)" + (modulo > 0 ? String(localized: " (modulo \(modulo + 1))") : ""), v, [codice, .init(colonna: 2, nome: String(localized: "Spesa"), valore: importo)], perche)
                liberi += 1
            case "E26": riga("E26", v, [codice, .init(colonna: 2, nome: String(localized: "Importo"), valore: importo)], perche)
            case "E27":
                // il tipo di fondo scritto nella CU sceglie il rigo; chi ha iniziato a lavorare dopo il 2006 può avere un limite più alto
                let tipo = CertificazioneUnica.usate(dati.cu).map { $0[411] }.max() ?? 0
                if tipo == 3 { perche += " " + String(localized: "Hai iniziato a lavorare dopo il 2006: il tuo limite può essere più alto di quello che uso io.") }
                var campi: [RigaModello.Campo] = [.init(colonna: 2, nome: String(localized: "Versati da te, da dedurre adesso"), valore: importo)]
                if ingresso.giaDedottiPrevidenza > 0 { campi.insert(.init(colonna: 1, nome: String(localized: "Già dedotti dal datore (punto 412)"), valore: "\(ingresso.giaDedottiPrevidenza)"), at: 0) }
                riga(tipo == 3 ? "E28" : "E27", v, campi, perche)
            case "E36": riga("E36", v, [.init(colonna: 1, nome: String(localized: "Importo"), valore: importo)], perche)
            default: riga(s.rigo, v, [.init(colonna: nil, nome: String(localized: "Importo"), valore: importo)], perche)
            }
        }
        if let a = affitto {
            let giorni = RigaModello.Campo(colonna: a.codice == 0 ? 1 : 2, nome: String(localized: "Giorni in cui hai abitato lì"), valore: "\(a.giorni)")
            let quota = RigaModello.Campo(colonna: a.codice == 0 ? 2 : 3, nome: String(localized: "Percentuale"), valore: "\(a.percentuale.tondo(2))")
            r.append(a.codice == 0
                ? RigaModello(quadro: "E", rigo: "E72", nome: String(localized: "Affitto di chi si è trasferito per lavoro"), campi: [giorni, quota], perche: motivoAffitto, origine: .affitto)
                : RigaModello(quadro: "E", rigo: "E71", nome: String(localized: "Affitto della casa dove abiti"),
                              campi: [.init(colonna: 1, nome: String(localized: "Tipo di contratto"), valore: "\(a.codice)"), giorni, quota] + (a.codice == 4 ? [.init(colonna: 4, nome: dati.situazione.affitto?.canone == nil ? String(localized: "Canone dell'anno (stimato dai pagamenti: copialo dal contratto)") : String(localized: "Canone dell'anno"), valore: "\(a.canone)")] : []),
                              perche: motivoAffitto, origine: .affitto))
        }
        return r
    }

    /// Perché proprio questa detrazione per l'affitto, tra quelle possibili.
    var motivoAffitto: String {
        let condizioni = regole.affitto.first { $0.codice == affitto?.codice }?.condizioni, anni = condizioni?.primiAnni ?? 0
        let tipo = switch affitto?.codice {
        case 4: String(localized: "Hai firmato prima dei \(condizioni?.etaMassima ?? 0) anni e il contratto è nei primi \(anni) anni: vale la detrazione per i giovani, la più alta.")
        case 2: String(localized: "Il canone è concordato: la detrazione è una cifra fissa.")
        case 0: String(localized: "Ti sei trasferito per lavoro: la detrazione è una cifra fissa per i primi \(anni) anni.")
        default: String(localized: "Contratto a canone libero: la detrazione è una cifra fissa.")
        }
        guard risultato != nil else { return tipo + " " + String(localized: "Dipende dal reddito: sopra una certa soglia si dimezza o si perde.") }
        return tipo + " " + (esito[37] > 0 ? String(localized: "Con il tuo reddito vale \(esito[37].euroInteri).") : String(localized: "Con il tuo reddito però non spetta."))
    }

    // MARK: Quadro W e M

    private var righeW: [RigaModello] {
        var r: [RigaModello] = [], redditi: [RigaModello] = []
        for x in estero {
            guard case .serve(let ivafe) = x.esito else { continue }
            var campi: [RigaModello.Campo] = [
                .init(colonna: 1, nome: String(localized: "Titolo: proprietà"), valore: "1"),
                .init(colonna: 3, nome: String(localized: "Che cosa possiedi"), valore: "\(x.codice)"),
                .init(colonna: 4, nome: String(localized: "Stato"), valore: x.paese.isEmpty ? "?" : EsteroFiscale.nomePaese(x.paese)),
                .init(colonna: 5, nome: String(localized: "La tua quota, in percentuale"), valore: (x.quota * 100).quote),
            ]
            if let s = x.saldi {
                campi += [.init(colonna: 7, nome: String(localized: "Valore iniziale"), valore: "\(Decimal(centesimi: s.iniziale).tondo())"),
                          .init(colonna: 8, nome: String(localized: "Giacenza media"), valore: "\(Decimal(centesimi: s.media).tondo())")]
                if ivafe > 0 { campi.append(.init(colonna: 10, nome: String(localized: "Giorni"), valore: "\(s.giorni)")) }
            } else {
                campi.append(.init(colonna: 6, nome: String(localized: "Come si calcola: valore di mercato"), valore: "1"))
                campi.append(.init(colonna: 8, nome: String(localized: "Valore a fine anno (circa: copialo dal rendiconto)"), valore: "\(Decimal(centesimi: x.valore).tondo())"))
            }
            if !x.redditi.isEmpty { campi.append(.init(colonna: 14, nome: String(localized: "Redditi nel quadro M"), valore: "2")) }
            if ivafe == 0 { campi.append(.init(colonna: 16, nome: String(localized: "Solo monitoraggio: nessuna tassa"), valore: "X")) }
            let perche = x.conto == nil ? String(localized: "Gli investimenti tenuti all'estero si dichiarano sempre, qualunque sia il valore.")
                : ivafe > 0 ? String(localized: "La giacenza media supera \(regole.estero.ivafeGiacenzaMediaOltre.euroInteri): oltre a dichiararlo si paga una tassa fissa.")
                : String(localized: "Nell'anno i conti esteri hanno superato \(regole.estero.monitoraggioContiOltre.euroInteri): si dichiarano, senza tassa.")
            r.append(RigaModello(quadro: "W", rigo: "W\(r.count + 1)", nome: x.nome, campi: campi,
                                 perche: perche + (ivafe > 0 ? " " + String(localized: "Tassa stimata (IVAFE): \(ivafe.euroInteri).") : "") + " " + String(localized: "In valuta estera serve il cambio medio pubblicato dall'Agenzia."), origine: .estero))
            for (lettera, importo) in x.redditi.sorted(by: { $0.key < $1.key }) {
                redditi.append(RigaModello(quadro: "M", rigo: "M31" + (redditi.isEmpty ? "" : String(localized: " (modulo \(redditi.count + 1))")), nome: x.nome, campi: [
                    .init(colonna: 1, nome: String(localized: "Tipo di reddito"), valore: lettera), .init(colonna: 2, nome: String(localized: "Stato"), valore: x.paese.isEmpty ? "?" : EsteroFiscale.nomePaese(x.paese)),
                    .init(colonna: 3, nome: String(localized: "Importo lordo"), valore: "\(Decimal(centesimi: importo).tondo())"), .init(colonna: 4, nome: String(localized: "Aliquota"), valore: "\(regole.estero.aliquotaRedditiCapitale)"),
                ], perche: String(localized: "Nessuno ha trattenuto le tasse su questi soldi: si pagano con il modello F24, non in busta paga."), origine: .estero))
            }
        }
        return r + redditi
    }

    // MARK: Calcolo

    private var righeCalcolo: [RigaModello] {
        guard let x = risultato else { return [] }
        func riga(_ n: Int, _ nome: String, _ valore: Decimal, _ perche: String, sempre: Bool = false) -> RigaModello? {
            valore != 0 || sempre ? RigaModello(quadro: "730-3", rigo: "\(n)", nome: nome, campi: [.init(colonna: nil, nome: nome, valore: "\(valore)")], perche: perche, origine: .calcolo) : nil
        }
        let scaglioni = legge.scaglioni.map { s in
            s.fino.map { String(localized: "\(s.percentuale.double.quote)% fino a \($0.euroInteri)") } ?? String(localized: "\(s.percentuale.double.quote)% oltre")
        }.formatted(.list(type: .and))
        let u = legge.ulterioreDetrazione, minimo = legge.importoMinimo.euroInteri
        func saldo(_ v: Decimal) -> String { v == 0 ? String(localized: "Fino a \(minimo) non si paga e non si riceve.") : v > 0 ? String(localized: "Da pagare.") : String(localized: "Torna indietro.") }
        return [
            riga(11, String(localized: "Reddito complessivo"), esito[11], String(localized: "La somma dei tuoi redditi. Le deduzioni non lo abbassano."), sempre: true),
            riga(13, String(localized: "Oneri deducibili"), esito[13], String(localized: "Ciò che si toglie dal reddito prima di calcolare le tasse, come i versamenti al fondo pensione.")),
            riga(14, String(localized: "Reddito imponibile"), esito[14], String(localized: "Su questa cifra si calcolano le tasse: \(esito[11].euroInteri) meno \(esito[13].euroInteri)."), sempre: true),
            riga(16, String(localized: "Imposta lorda"), esito[16], String(localized: "A scaglioni: \(scaglioni)."), sempre: true),
            riga(25, String(localized: "Detrazione per lavoro dipendente"), esito[25], String(localized: "Spetta a chi è dipendente. Scende quando il reddito sale, e si riduce se hai lavorato solo una parte dell'anno.")),
            riga(28, String(localized: "Detrazione per le spese"), esito[28], String(localized: "Quanto ti riconoscono le spese del quadro E.")),
            riga(34, String(localized: "Ulteriore detrazione"), esito[34], String(localized: "Il taglio del cuneo: \(u.importo.euroInteri) fino a \(u.pienaFino.euroInteri) di reddito, poi scende fino a zero a \(u.fino.euroInteri).")),
            riga(37, String(localized: "Detrazione per l'affitto"), esito[37], motivoAffitto),
            riga(48, String(localized: "Totale detrazioni"), esito[48], String(localized: "La somma delle detrazioni qui sopra."), sempre: true),
            riga(50, String(localized: "Imposta netta"), esito[50], esito[48] > esito[16] ? String(localized: "Le detrazioni superano l'imposta: non devi nulla, ma la parte in più non torna indietro.") : String(localized: "\(esito[16].euroInteri) meno \(esito[48].euroInteri)."), sempre: true),
            riga(58, String(localized: "Affitto che non trova imposta"), esito[58], String(localized: "È l'unica detrazione che ti viene pagata anche se non hai abbastanza imposta.")),
            riga(59, String(localized: "Ritenute"), esito[59], String(localized: "Ciò che il datore ha già trattenuto (rigo C9)."), sempre: true),
            riga(60, String(localized: "Differenza"), esito[60], String(localized: "Imposta netta, meno l'affitto del rigo 58, meno le ritenute."), sempre: true),
            riga(62, String(localized: "Acconti già versati"), (somma(121) + somma(122)).tondo(), String(localized: "Dal quadro F.")),
            riga(64, String(localized: "Affitto già pagato dal datore"), somma(371).tondo(), String(localized: "Dal quadro F: l'hai già avuto in busta paga.")),
            riga(65, String(localized: "Somma esente che ti spetta"), esito[65], String(localized: "Il taglio del cuneo per chi guadagna meno: soldi in più in busta, senza tasse.")),
            riga(66, String(localized: "Somma esente da ricevere"), esito[66], String(localized: "Il datore te ne ha data meno di quanta ti spetta.")),
            riga(67, String(localized: "Somma esente da restituire"), esito[67], String(localized: "Il datore te ne ha data più di quanta ti spetta.")),
            riga(68, String(localized: "Trattamento integrativo che ti spetta"), esito[68], String(localized: "Il bonus fino a \(legge.trattamentoIntegrativo.importo.euroInteri) l'anno per chi guadagna meno.")),
            riga(69, String(localized: "Trattamento integrativo da ricevere"), esito[69], String(localized: "Il datore te ne ha dato meno di quanto ti spetta.")),
            riga(70, String(localized: "Trattamento integrativo da restituire"), esito[70], String(localized: "Il datore te ne ha dato più di quanto ti spetta.")),
            riga(91, String(localized: "Saldo IRPEF"), x.irpef, saldo(x.irpef), sempre: true),
            riga(92, String(localized: "Saldo addizionale regionale"), x.regionale, saldo(x.regionale)),
            riga(93, String(localized: "Saldo addizionale comunale"), x.comunale, saldo(x.comunale)),
            riga(94, String(localized: "Prima rata dell'acconto"), x.primoAcconto, String(localized: "Un anticipo sulle tasse dell'anno dopo, trattenuto insieme al saldo.")),
            riga(95, String(localized: "Seconda o unica rata dell'acconto"), x.secondoAcconto, String(localized: "L'anticipo che si paga a novembre.")),
        ].compactMap { $0 }
    }
}
