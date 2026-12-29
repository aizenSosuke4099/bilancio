import Foundation
import SwiftData

/// Scontrini inventati e difficili, con la verità accanto: fanno il giro vero (lettura, categorie, dubbi) e nessuno deve finire tra le spese da
/// solo con un importo sbagliato. `strumenti/verifica.sh -scontrini` li rovina anche uno sbaglio alla volta, come farebbe il riconoscimento
/// del testo (cifre scambiate, righe perse, spezzate o unite), e dice quali passerebbero in silenzio: circa un minuto e mezzo.
enum ProvaScontrini {
    private struct Vero {
        let nome: String, totale, carta, contanti: Double, valuta: String, righe: Int, reso, daGuardare: Bool, testo: String
    }
    private struct Letto { let totale, carta, contanti, somma: Double, valuta: String, righe: Int, reso: Bool, dubbi: [Dubbio] }

    static func autoverifica() {
        let ctx = archivio()
        for v in veri {
            let l = leggi(v.testo, in: ctx)
            assert(giusto(l, v) && l.righe == v.righe && (v.righe == 0 || v.daGuardare || abs(l.somma - v.totale) < 0.005) && l.dubbi.isEmpty != v.daGuardare, "«\(v.nome)»: \(l)")
            // la cifra del totale o del pagamento letta male: se ne accorge sempre
            for (che, testo) in rovina(v.testo, tutto: false) {
                let l = leggi(testo, in: ctx)
                assert(giusto(l, v) || !l.dubbi.isEmpty, "«\(v.nome)», \(che): \(l)")
            }
        }
        print("ProvaScontrini.autoverifica OK: \(veri.count) scontrini")
    }

    static func esegui() {
        let ctx = archivio()
        var prove = 0, detti = 0, zitti: [String] = []
        for v in veri {
            for (che, testo) in rovina(v.testo, tutto: true) {
                let l = leggi(testo, in: ctx)
                prove += 1
                if giusto(l, v) { continue }
                if l.dubbi.isEmpty { zitti.append("«\(v.nome)», \(che): totale \(l.totale) \(l.valuta), carta \(l.carta), contanti \(l.contanti)") } else { detti += 1 }
            }
        }
        zitti.forEach { print("✗ " + $0) }
        print("\(prove) scontrini rovinati: \(detti) sbagliati ma da controllare, \(zitti.count) sbagliati e salvati in silenzio")
    }

    private static func archivio() -> ModelContext {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        DatiIniziali.inserisciSeVuoto(ctx)
        return ctx
    }

    private static func leggi(_ testo: String, in ctx: ModelContext) -> Letto {
        let s = Scontrino(negozio: "", data: ieri, totale: 0)
        s.statoRaw = Scontrino.daLeggere
        s.testoOCR = testo
        let r = ScontrinoInRevisione(ParserScontrino.analizza(testo), di: s, in: ctx)
        return Letto(totale: r.totale, carta: r.conCarta, contanti: r.inContanti ? r.speso : r.parteInContanti, somma: r.sommaRighe, valuta: r.valuta, righe: r.righe.count, reso: r.reso, dubbi: r.dubbi)
    }

    private static func giusto(_ l: Letto, _ v: Vero) -> Bool {
        abs(l.totale - v.totale) < 0.005 && abs(l.carta - v.carta) < 0.005 && abs(l.contanti - v.contanti) < 0.005 && l.valuta == v.valuta && l.reso == v.reso
    }

    /// Lo stesso testo con uno sbaglio solo. `tutto: false`: soltanto la prima cifra degli importi dal totale in giù, persa o letta male.
    private static func rovina(_ testo: String, tutto: Bool) -> [(String, String)] {
        let simili: [Character: String] = ["0": "68", "1": "74", "2": "7", "3": "85", "4": "19", "5": "36", "6": "058", "7": "12", "8": "3069", "9": "48"]
        let righe = testo.components(separatedBy: "\n"), totale = righe.firstIndex { $0.hasPrefix("TOTAL") } ?? 0
        var esito: [(String, String)] = []
        func prova(_ che: String, _ nuove: [String]) { esito.append((che, nuove.joined(separator: "\n"))) }
        for (i, r) in righe.enumerated() {
            func con(_ nuova: String?, _ che: String) { var x = righe; if let nuova { x[i] = nuova } else { x.remove(at: i) }; prova(nuova.map { "«\(r)» letta «\($0)»" } ?? "«\(r)» \(che)", x) }
            let c = Array(r)
            guard tutto else {
                if i >= totale, let k = r.range(of: #"\d{1,4}[.,]\d{2}$"#, options: .regularExpression).map({ r.distance(from: r.startIndex, to: $0.lowerBound) }) {
                    con(String(c[..<k] + c[(k + 1)...]), "")
                    con(String(c[..<k]) + String(simili[c[k]]!.first!) + String(c[(k + 1)...]), "")
                }
                continue
            }
            con(nil, "persa")
            for k in c.indices {
                func cambia(_ nuovo: String) { con(String(c[..<k]) + nuovo + String(c[(k + 1)...]), "") }
                for a in simili[c[k]] ?? "" { cambia(String(a)) }
                if c[k].isNumber || ",.-'".contains(c[k]) { cambia("") }
                if c[k] == "0" { cambia("O") }
                if c[k] == "," || c[k] == "." { cambia(" "); cambia(c[k] == "," ? "." : ",") }
            }
            if let prezzo = r.range(of: #"\d[\d.,']*$"#, options: .regularExpression) {
                con(r[..<prezzo.lowerBound] + "\n" + r[prezzo], "")
                con(r[..<prezzo.lowerBound] + "-" + r[prezzo], "")
            }
            if r.hasPrefix("TOTAL") { con(r.replacingOccurrences(of: "TOTAL", with: "TDTAI"), "") }
            guard i + 1 < righe.count else { continue }
            var unite = righe, scambiate = righe
            unite[i] += "  " + unite.remove(at: i + 1)
            scambiate.swapAt(i, i + 1)
            prova("«\(r)» unita a «\(righe[i + 1])»", unite)
            prova("«\(r)» scambiata con «\(righe[i + 1])»", scambiate)
        }
        return esito
    }

    private static let ieri = Date().aggiungendo(giorni: -1)
    /// "# nome | totale | carta | contanti | valuta | righe lette | reso, guardare" e sotto lo scontrino: "§" sta per l'intestazione di legge.
    private static let veri: [Vero] = testi.components(separatedBy: "\n# ").map { t in
        let righe = t.components(separatedBy: "\n").filter { !$0.isEmpty }
        let c = righe[0].replacingOccurrences(of: "# ", with: "").components(separatedBy: " | "), note = c.count > 6 ? c[6] : ""
        let testo = (righe.dropFirst() + [formatoData("dd-MM-yyyy").string(from: ieri) + " 18:32"]).joined(separator: "\n")
            .replacingOccurrences(of: "§", with: "P.IVA 00865220156\nDOCUMENTO COMMERCIALE\ndi vendita o prestazione")
        return Vero(nome: c[0], totale: Double(c[1])!, carta: Double(c[2])!, contanti: Double(c[3])!, valuta: c[4], righe: Int(c[5])!, reso: note.contains("reso"), daGuardare: note.contains("guardare"), testo: testo)
    }

    private static let testi = """
        # sconti di riga, sconto soci, subtotale e buono | 21.65 | 21.65 | 0 | EUR | 8
        SUPERMERCATI ALFA S.P.A.
        §
        DESCRIZIONE  IVA  Prezzo(€)
        LATTE INT 1L  4%  1,39
        PANE CASERECCIO  4%  2,45
        2 X 1,99
        PASTA SEMOLA 500G  4%  3,98
        SCONTO 30%  -1,19
        PROSC COTTO 120G  10%  3,29
        DET LAVATRICE 2L  22%  7,90
        SCONTO SOCI  -2,00
        VINO BIANCO 0,75L  22%  5,50
        BIRRA 3X33CL  22%  3,15
        MELE GOLDEN  4%  2,18
        0,876 kg x 2,49
        SUBTOTALE  26,65
        BUONO SCONTO SPESA  -5,00
        TOTALE COMPLESSIVO  21,65
        di cui IVA  2,31
        Pagamento contante  0,00
        Pagamento elettronico  21,65
        Non riscosso  0,00
        Resto  0,00
        Importo pagato  21,65
        # peso su due righe, lettere dell'IVA, sconto dell'app | 12.84 | 12.84 | 0 | EUR | 6
        DISCOUNT BETA ITALIA S.R.L.
        §
        Banane Bio  1,43 B
        0,846 kg x 1,69 EUR/kg
        Latte fresco 1L  1,90 A
        2 x 0,95
        Pane integrale  1,19 A
        Sconto Plus  -0,30
        Vino rosso  3,49 C
        Pizza surgelata  3,98 B
        2 x 1,99
        Sconto 2+1  -0,60
        Yogurt greco  1,75 B
        TOTALE COMPLESSIVO  12,84
        Pagamento elettronico  12,84
        # tre per due, contanti col resto, punti | 8.10 | 0 | 8.10 | EUR | 5
        MARKET UNO
        §
        BISCOTTI  10%  1,80
        BISCOTTI  10%  1,80
        BISCOTTI  10%  1,80
        3X2  -1,80
        CARTA IGIENICA 4R  22%  2,50
        CASSA ACQUA 6X1,5  22%  2,00
        TOTALE COMPLESSIVO  8,10
        HAI RISPARMIATO  1,80
        Pagamento contante  10,00
        Resto  1,90
        PUNTI TESSERA 1.250
        # buoni pasto e carta | 25.43 | 9.43 | 0 | EUR | 4
        MARKET UNO
        §
        CARNE MACINATA  10%  7,45
        FORMAGGIO GRANA 0,312KG  4%  6,86
        CAFFE 250G  22%  4,12
        VINO DOC  22%  7,00
        TOTALE COMPLESSIVO  25,43
        Pagamento elettronico  9,43
        TICKET RESTAURANT 2 X 8,00  16,00
        Importo pagato  25,43
        # due buoni pasto su due righe | 25.43 | 9.43 | 0 | EUR | 2
        MARKET UNO
        §
        CARNE  15,43
        VINO  10,00
        TOTALE COMPLESSIVO  25,43
        TICKET  8,00
        TICKET  8,00
        PAGAMENTO ELETTRONICO  9,43
        # buoni pasto e contanti col resto | 17.30 | 0 | 1.30 | EUR | 2
        GASTRONOMIA GAMMA
        §
        LASAGNE 1 PORZ  10%  9,30
        ARROSTO  10%  8,00
        TOTALE COMPLESSIVO  17,30
        BUONI PASTO  16,00
        Pagamento contante  5,00
        Resto  3,70
        # buoni pasto, contanti e carta | 40 | 14 | 10 | EUR | 2
        MARKET UNO
        §
        CARNE  25,00
        PESCE  15,00
        TOTALE COMPLESSIVO  40,00
        BUONI PASTO  16,00
        PAGAMENTO CONTANTE  10,00
        PAGAMENTO ELETTRONICO  14,00
        # tre modi di pagare, coi centesimi | 52.30 | 20 | 12.30 | EUR | 3
        MARKET UNO
        §
        CARNE  30,00
        VINO  20,00
        PANE  5,30
        SCONTO COUPON  -3,00
        TOTALE COMPLESSIVO  52,30
        Pagamento contante  12,30
        Pagamento elettronico  20,00
        Pagamento ticket  20,00
        Importo pagato  52,30
        # tutto in buoni pasto | 12.50 | 0 | 0 | EUR | 2
        TAVOLA CALDA DELTA
        §
        1 PRIMO  10%  7,50
        1 SECONDO  10%  5,00
        TOTALE COMPLESSIVO  12,50
        BUONI PASTO ELETTRONICI  12,50
        # solo reparti, più aliquote | 9.70 | 9.70 | 0 | EUR | 3
        CARTOLERIA EPSILON
        §
        REPARTO 1  22%  5,00
        REPARTO 2  4%  3,50
        REPARTO 1  22%  1,20
        TOTALE COMPLESSIVO  9,70
        IMPONIBILE 22%  5,08
        IVA 22%  1,12
        Pagamento elettronico  9,70
        # contanti arrotondati | 10.02 | 0 | 10.02 | EUR | 2
        FERRAMENTA ZETA
        §
        VITI 4X40  22%  3,52
        COLLA RAPIDA  22%  6,50
        TOTALE COMPLESSIVO  10,02
        Sconto a pagare  0,02
        Pagamento contante  20,00
        Resto  10,00
        # arrotondamento stampato prima del totale | 10 | 0 | 10 | EUR | 2
        FERRAMENTA ZETA
        §
        VITI 4X40  22%  3,52
        COLLA RAPIDA  22%  6,50
        ARROTONDAMENTO  -0,02
        TOTALE COMPLESSIVO  10,00
        Pagamento contante  10,00
        # farmacia col ticket del Servizio sanitario | 26.40 | 22.40 | 0 | EUR | 4
        FARMACIA CENTRALE
        §
        C.F. CLIENTE RSSMRA85T10A562S
        TACHIPIRINA 1000 16CPR
        FARMACO  10%  5,50
        AIC 012745182
        TERMOMETRO DIGITALE  22%  9,90
        DISPOSITIVO MEDICO CE
        CREMA MANI  22%  7,00
        PARAFARMACO COD. 938847193
        TICKET SSN  4,00
        TOTALE COMPLESSIVO  26,40
        NON RISCOSSO DCR SSN  4,00
        Pagamento elettronico  22,40
        # reso di due capi | 59.90 | 59.90 | 0 | EUR | 2 | reso
        ABBIGLIAMENTO ETA
        P.IVA 00865220156
        DOCUMENTO COMMERCIALE
        emesso per RESO MERCE
        MAGLIONE  22%  -39,90
        CAMICIA  22%  -20,00
        TOTALE COMPLESSIVO  -59,90
        Pagamento elettronico  -59,90
        # cambio: un capo reso e uno comprato | 10 | 10 | 0 | EUR | 1
        ABBIGLIAMENTO ETA
        §
        CAMICIA LINO  22%  49,90
        RESO MAGLIONE  22%  -39,90
        TOTALE COMPLESSIVO  10,00
        Pagamento elettronico  10,00
        # cambio che comincia col capo reso | 10 | 10 | 0 | EUR | 1
        ABBIGLIAMENTO ETA
        §
        RESO MERCE  -39,90
        CAMICIA LINO  49,90
        TOTALE COMPLESSIVO  10,00
        Pagamento elettronico  10,00
        # reso scritto su due righe, importi positivi | 39.90 | 39.90 | 0 | EUR | 1 | reso
        ABBIGLIAMENTO ETA
        P.IVA 00865220156
        DOCUMENTO COMMERCIALE
        emesso per
        RESO MERCE
        MAGLIONE  39,90
        TOTALE COMPLESSIVO  39,90
        Pagamento elettronico  39,90
        # il reso supera l'acquisto | 19.90 | 19.90 | 0 | EUR | 1 | reso, guardare
        ABBIGLIAMENTO ETA
        §
        CAMICIA  20,00
        RESO MAGLIONE  -39,90
        TOTALE COMPLESSIVO  -19,90
        PAGAMENTO ELETTRONICO  -19,90
        # ristorante con coperto, quantità e sconto | 58.50 | 58.50 | 0 | EUR | 6
        TRATTORIA DA GINO SNC
        §
        2 COPERTO  2,50  5,00
        2 TAGLIATELLE RAGU  11,00  22,00
        1 COTOLETTA  14,00  14,00
        1 TAGLIATA  18,00  18,00
        1 ACQUA  2,00  2,00
        2 CAFFE'  2,00  4,00
        SUBTOTALE  65,00
        SCONTO 10%  -6,50
        TOTALE COMPLESSIVO  58,50
        Pagamento elettronico  58,50
        # carburante | 45.28 | 45.28 | 0 | EUR | 1
        STAZIONE DI SERVIZIO THETA
        §
        GASOLIO SELF  22%  45,28
        LT 25,31 X 1,789
        TOTALE COMPLESSIVO  45,28
        Pagamento elettronico  45,28
        # franchi, in italiano | 23.45 | 23.45 | 0 | CHF | 5
        GROSSMARKT LUGANO
        CHE-123.456.789 IVA
        LATTE INTERO 1L  1.80
        PANE BIGIO  3.20
        2 x 2.10
        YOGURT NATURALE  4.20
        FORMAGGIO ALPE  9.75
        CIOCCOLATO  4.50
        TOTALE CHF  23.45
        MAESTRO CHF  23.45
        IVA 2.6%  0.59
        # franchi, in tedesco | 23.45 | 23.45 | 0 | CHF | 3
        BAECKEREI MUSTER AG
        BROT  5.20
        KAESE  12.75
        KUCHEN  5.50
        TOTAL FR.  23.45
        VISA CHF  23.45
        MWST 2.6%  0.59
        # franchi in contanti, in tedesco | 23.45 | 0 | 23.45 | CHF | 2
        BAECKEREI MUSTER AG
        BROT  5.20
        KAESE  18.25
        TOTAL CHF  23.45
        BAR CHF  50.00
        RUECKGELD CHF  26.55
        # franchi oltre mille, con l'apostrofo | 1249 | 1249 | 0 | CHF | 1
        MOEBELHAUS MUSTER
        DIVANO TRE POSTI  1'249.00
        TOTALE CHF  1'249.00
        MASTERCARD CHF  1'249.00
        # franchi col controvalore in euro | 45.20 | 45.20 | 0 | CHF | 2
        SOUVENIR LUGANO
        COLTELLINO  28.90
        CARTOLINE  16.30
        TOTALE CHF  45.20
        CONTROVALORE EUR  48.36
        MASTERCARD  45.20
        # euro col controvalore in franchi | 45 | 45 | 0 | EUR | 2
        SOUVENIR DI CONFINE
        GUIDA TURISTICA  25,00
        MAGNETE  20,00
        TOTALE EUR  45,00
        TOTALE CHF  42.50
        BANCOMAT  45,00
        # svizzero che non scrive la valuta | 12.40 | 12.40 | 0 | CHF | 2
        BAR ALLA STAZIONE
        CHE-123.456.789 IVA
        CAPPUCCINO  4.90
        PANINO  7.50
        TOTAL  12.40
        CARTA  12.40
        # dollari: la valuta non si capisce | 23.45 | 23.45 | 0 | EUR | 2 | guardare
        DINER USA
        BURGER  15.00
        FRIES  8.45
        TOTAL $23.45
        VISA $23.45
        # righe spezzate, nome sopra e prezzo sotto | 9.40 | 0 | 9.40 | EUR | 3
        PANIFICIO IOTA
        §
        PANE COMUNE
        2,40
        FOCACCIA GENOVESE
        3,50
        PIZZA AL TAGLIO
        3,50
        TOTALE COMPLESSIVO
        9,40
        Pagamento contante
        9,40
        # nomi lunghi su due righe | 11.47 | 11.47 | 0 | EUR | 3
        MARKET UNO
        §
        MOZZARELLA DI BUFALA CAMPANA
        DOP 250G  4%  3,49
        OLIO EXTRAVERGINE DI OLIVA
        ITALIANO 1L  4%  6,99
        SALE FINO  22%  0,99
        TOTALE COMPLESSIVO  11,47
        Pagamento elettronico  11,47
        # totale illeggibile, ma il pagamento è la somma | 5.29 | 5.29 | 0 | EUR | 3
        MARKET UNO
        §
        LATTE  4%  1,29
        PANE  4%  2,10
        ACQUA  22%  1,90
        TDTALE CDMPLESS1VD  5,2B
        Pagamento elettronico  5,29
        # totale illeggibile e un prodotto perso | 3.39 | 3.39 | 0 | EUR | 2 | guardare
        MARKET UNO
        §
        LATTE  4%  1,29
        PANE  4%  2,10
        TDTALE CDMPLESS1VD  5,2B
        Pagamento elettronico  5,29
        # mobili oltre mille euro | 2595 | 2595 | 0 | EUR | 3
        MOBILIFICIO KAPPA
        CAP. SOC. EURO 10.000,00
        §
        DIVANO 3 POSTI  22%  1.290,00
        TAVOLO ROVERE  22%  1.115,00
        TRASPORTO  22%  190,00
        TOTALE COMPLESSIVO  2.595,00
        Pagamento elettronico  2.595,00
        # albergo con tassa di soggiorno | 246 | 246 | 0 | EUR | 3
        ALBERGO LAMBDA
        §
        2 X 110,00
        CAMERA DOPPIA  10%  220,00
        MINIBAR  10%  14,00
        TASSA DI SOGGIORNO 4 X 3,00  12,00
        TOTALE COMPLESSIVO  246,00
        Pagamento elettronico  246,00
        # acconto dopo il totale | 250 | 150 | 0 | EUR | 1
        OTTICA MU
        §
        OCCHIALI DA VISTA  4%  250,00
        TOTALE COMPLESSIVO  250,00
        ACCONTO  100,00
        Pagamento elettronico  150,00
        # storni e correzioni | 6.39 | 6.39 | 0 | EUR | 3
        MARKET UNO
        §
        LATTE  4%  1,29
        PANE  4%  2,10
        BIRRA  22%  3,00
        VINO ROSSO  22%  5,50
        STORNO VINO ROSSO  22%  -5,50
        CHEWING GUM  22%  1,00
        CORREZIONE  -1,00
        TOTALE COMPLESSIVO  6,39
        Pagamento elettronico  6,39
        # codici e quantità sotto | 44.93 | 0 | 44.93 | EUR | 3
        CASA E ARREDO XI
        §
        TAVOLINO 90449908
        2 x 9,99  19,98
        CANDELA PROFUMATA  4,95
        MENSOLA 80279887
        4 x 5,00  20,00
        TOTALE COMPLESSIVO  44,93
        Pagamento contante  50,00
        Resto  5,07
        # percentuale di sconto e importo sotto | 16 | 16 | 0 | EUR | 1
        ABBIGLIAMENTO RHO
        §
        SCIARPA LANA  22%  20,00
        SCONTO 20%
        -4,00
        TOTALE COMPLESSIVO  16,00
        Pagamento elettronico  16,00
        # due carte diverse | 35 | 35 | 0 | EUR | 2
        RISTORANTE SIGMA
        §
        CENA MENU FISSO  10%  30,00
        VINO CASA  10%  5,00
        TOTALE COMPLESSIVO  35,00
        BANCOMAT  20,00
        VISA  15,00
        # metà contanti e metà carta | 26 | 16 | 10 | EUR | 2
        MARKET UNO
        §
        PANE  4%  5,00
        VINO  22%  21,00
        TOTALE COMPLESSIVO  26,00
        Pagamento contante  10,00
        Pagamento elettronico  16,00
        # i punti pagano una parte | 22 | 17 | 0 | EUR | 2
        MARKET UNO
        §
        CARNE  10%  12,00
        PESCE  10%  10,00
        TOTALE COMPLESSIVO  22,00
        PUNTI FRAGOLA 500  5,00
        Pagamento elettronico  17,00
        # TOTALE, sconto alla cassa e nuovo TOTALE | 45 | 45 | 0 | EUR | 2
        CASALINGHI CHI
        PADELLA 28CM  30,00
        COPERCHIO  20,00
        TOTALE  50,00
        SCONTO CASSA 10%  -5,00
        TOTALE  45,00
        BANCOMAT  45,00
        # yogurt che si chiama Total | 4.47 | 4.47 | 0 | EUR | 3
        MARKET UNO
        §
        YOGURT TOTAL 0% 170G  1,49
        TOTAL 5% 170G  1,49
        LATTE FR  1,49
        TOTALE COMPLESSIVO  4,47
        PAGAMENTO ELETTRONICO  4,47
        # trattino prima del totale | 21.65 | 21.65 | 0 | EUR | 2
        MARKET UNO
        §
        CARNE  12,00
        PESCE  9,65
        TOTALE COMPLESSIVO -- 21,65
        PAGAMENTO ELETTRONICO  21,65
        # tessera col numero lungo, contanti | 7.50 | 0 | 7.50 | EUR | 1
        MARKET UNO
        §
        TORTA  7,50
        TOTALE COMPLESSIVO  7,50
        CARTA INSIEME 04123456789
        PAGAMENTO CONTANTE  7,50
        # bolletta pagata in tabaccheria | 89.40 | 0 | 89.40 | EUR | 2
        TABACCHERIA N. 12
        §
        PAGAMENTO BOLLETTINO  87,40
        COMMISSIONE  2,00
        TOTALE COMPLESSIVO  89,40
        PAGAMENTO CONTANTE  100,00
        RESTO  10,60
        # pedaggio, senza prodotti | 15.60 | 15.60 | 0 | EUR | 0
        AUTOSTRADE IOTA
        CLASSE A
        TOTALE EURO  15,60
        CARTA  15,60
        """
}
