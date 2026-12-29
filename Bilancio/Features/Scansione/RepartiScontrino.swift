import Foundation

/// Che cos'è un prodotto dalle parole stampate sullo scontrino, abbreviate come capita ("MOZZ S.LUCIA", "DET PIATTI", "CARTA IG").
/// Risponde subito e sempre uguale: Apple Intelligence serve solo per ciò che non è qui.
enum RepartiScontrino {

    struct Voce: Equatable {
        /// Nomi italiani iniziali, come in `Tassonomia`.
        let categoria: String
        let reparto: String
    }

    /// Vince la prima parola riconosciuta della riga ("YOGURT FRAGOLA" è uno yogurt, "SUCCO PERA" un succo), tranne quelle per
    /// animali e i surgelati, che contano ovunque siano. nil se nessuna dice niente, o se un'abbreviazione può essere due cose diverse.
    static func trova(_ testo: String) -> Voce? {
        let parole = senzaPreposizioni(Classificatore.normalizza(testo).split(separator: " ").map(String.init))
        for i in parole.indices { if let c = cerca(parole, i, in: ovunque, abbreviate: false) { return c.voce } }
        for i in parole.indices { if let c = cerca(parole, i, in: indice) { return c.voce } }
        return nil
    }

    /// Nome da mostrare: la parola riconosciuta scritta per intero ("Mozz s.lucia 125 g" → "Mozzarella s.lucia 125 g").
    static func esteso(_ nome: String) -> String {
        var pezzi = nome.split(separator: " ").map(String.init)
        var prima = ""
        for i in pezzi.indices {
            let p = Classificatore.normalizza(pezzi[i])
            // "int" è intero nel latte e integrale nel riso: per alcune conta anche la parola prima
            let intera = abbreviazioni[prima + " " + p] ?? abbreviazioni[p]
            prima = intera ?? p
            if let intera { pezzi[i] = i == 0 ? intera.prefix(1).uppercased() + intera.dropFirst() : intera }
        }
        return pezzi.joined(separator: " ")
    }

    // MARK: Ricerca

    private struct Chiave {
        let parole: [String]
        /// Deve essere proprio quella parola ("=te"), non una che comincia così.
        let esatta: Bool
        let voce: Voce
    }

    /// Una parola dello scontrino corrisponde se comincia come quella dell'elenco ("pomodorini", "pomodor") o se ne è l'inizio
    /// ("mozz", "mozzarell"): sotto le quattro lettere un'abbreviazione può essere qualunque cosa.
    private static func corrisponde(_ scritta: String, _ k: String, minimo: Int) -> Bool {
        scritta.hasPrefix(k) || (scritta.count >= minimo && k.hasPrefix(scritta))
    }

    private static func senzaPreposizioni(_ parole: [String]) -> [String] {
        parole.filter { !["di", "da", "d", "al", "alla", "allo", "ai", "alle", "all", "con", "c", "e", "in", "il", "la", "per", "del", "della", "dei"].contains($0) }
    }

    private static func cerca(_ parole: [String], _ i: Int, in indice: [String: [Chiave]], abbreviate: Bool = true) -> Chiave? {
        let p = parole[i]
        let trovate = (indice[String(p.prefix(3))] ?? []).filter { k in
            guard i + k.parole.count <= parole.count else { return false }
            if k.esatta { return Array(parole[i..<(i + k.parole.count)]) == k.parole }
            return zip(parole[i...], k.parole).enumerated().allSatisfy { corrisponde($1.0, $1.1, minimo: !abbreviate ? .max : $0 == 0 ? 4 : 2) }
        }
        // la frase più lunga, poi la parola esatta, poi l'inizio uguale più lungo
        func punti(_ k: Chiave) -> Int { k.parole.count * 100 + (k.esatta ? 50 : 0) + (p.hasPrefix(k.parole[0]) ? k.parole[0].count : 0) }
        guard let massimo = trovate.map(punti).max() else { return nil }
        let migliori = trovate.filter { punti($0) == massimo }
        return migliori.allSatisfy { $0.voce == migliori[0].voce } ? migliori[0] : nil
    }

    private static func costruisci(_ elenco: [(String, String, String)]) -> [String: [Chiave]] {
        var indice: [String: [Chiave]] = [:]
        for (categoria, reparto, parole) in elenco {
            for grezza in parole.split(whereSeparator: { $0 == "," || $0.isNewline }) {
                let t = grezza.trimmingCharacters(in: .whitespaces), esatta = t.hasPrefix("=")
                let k = senzaPreposizioni((esatta ? String(t.dropFirst()) : t).split(separator: " ").map(String.init))
                guard let prima = k.first else { continue }
                indice[String(prima.prefix(3)), default: []].append(Chiave(parole: k, esatta: esatta, voce: Voce(categoria: categoria, reparto: reparto)))
            }
        }
        return indice
    }

    // MARK: Elenchi

    // Le parole sono l'inizio di quella intera ("insalat" vale per insalata, insalatina, insalate). "=parola" è solo quella.
    // Le parole corte e quelle che sono l'inizio di altre ("latte" e "latterie", "pane" e "panettone") vanno scritte con "=".

    private static let ovunque = costruisci([
        ("Animali domestici", "Cibo e accessori", """
            =gatto, =gatti, =cane, =cani, micio, cucciol, crocchette gatt, crocchette can, crocc gatt, crocc can, lettier, whiskas, friskies, sheba, felix, pedigree,
            purina, gourmet gold, kitekat, almo nature, royal canin, monge, =lechat, stuzzy, mangim, becchim, =acquario
            """),
        ("Spesa alimentare", "Surgelati e pronti", "surgel, =surg, =surgel, =congel, congelat, findus, orogel, =frosta, buitoni bella napoli, 4 salti, quattro salti, saltinpadella, hot dog"),
    ])

    private static let indice = costruisci([
        ("Spesa alimentare", "Frutta e verdura", """
            =mela, =mele, =pera, =pere, =uva, =kiwi, =fico, =fichi, =noci, =noce, =aglio, =agli, =porri, =porro, =bieta, =bietole, =erbe, =rapa, =rape, =mais dolce, =ceci freschi, =insal, =pom,
            golden delic, granny, =fuji, =gala, =stark, banan, aranc, limon, mandarin, clementin, pompelm, fragol, ciliegi, albicocc, pesche, pesca, nettarin, susin, prugn, melon, =meloni, anguri, cocomer, ananas, mango, avocado, papay, melagran,
            cachi, castagn, mirtill, lampon, more fresche, ribes, frutti di bosco, frutta, macedoni, mandorl, nocciol, arachid, pistacch, anacard,
            pomodor, insalat, lattug, rucol, radicch, valerian, songino, iceberg, spinac, carot, patat, zucchin, zucca, melanzan, peperon, cetriol, cipoll, scalogn, finocch, sedano, asparag, carciof,
            broccol, cavol, verza, cicori, scarol, indivi, funghi, champignon, fagiolin, pisell freschi, ravanell, barbabiet, prezzemol, basilic, rosmarin, salvia, zenzero, ortagg, verdur, ortofrutt, minestrone fresco, germogl, peperoncino fresco
            """),
        ("Spesa alimentare", "Carne e pesce", """
            =pollo, =tonno fresco, =polpo, =pesce, =orata, =orate, =alici fresche, =trota, =trote, =cozze, =lonza, =coppa, =speck, =manzo, =maiale, =suino, =bovino, =vitello, =macinato, =trita, =salame, =salami, =wurst,
            petto poll, petto tacch, fesa, tacchin, cosce poll, coscia poll, sovracosc, hamburger, burger, polpett, spiedin, arrost, bistecc, scottona, vitellon, bovin, suin, agnell, conigl, cotolett, scaloppin, costin, braciol, ossobuc, spezzatin, ragu fresco,
            salsicc, luganeg, prosciutt, =prosc, =pr crudo, =pr cotto, mortadell, bresaol, pancett, guancial, salam, wurstel, wustel, capocoll, culatell, porchett, affettat, salum, cotechin, zampon, ndui,
            salmon, merluzz, branzin, tranci, gamber, calamar, seppi, vongol, sogliol, platess, spigola, baccala, stoccafiss, surimi, pescher, macelleri, carne, acciugh fresch
            """),
        ("Spesa alimentare", "Latticini e uova", """
            =latte, =lat int, =latt, =burro, =panna, =grana, =uova, =uovo, =brie, =feta, =fior di latte, =emmental, =asiago, =fontina, =parmig, =pecorino,
            latte intero, latte ps, latte parz, latte uht, latte fresco, latte scremat, latte zymil, latte alta dig, yogurt, =yog, yoghurt, kefir, skyr, mozzarell, bocconcin, burrat, stracciatell, stracchin, crescenz, ricott, mascarpon, philadelphia, robiol, caprin, provol, scamorz, gorgonzol, taleggi,
            parmigian, grana padan, reggian, pecorin, formagg, fontin, emmenthal, sottilett, galban, certosa, primo sale, cacio, caciott, edam, gouda, camembert, latticin, panna fresca, panna cucina, besciamell, budin, actimel, activia, uova fresche, danon
            """),
        // con pasta, riso e farina, come nel paniere ISTAT (01.1.1): se no il confronto dei prezzi sarebbe con l'indice sbagliato
        ("Spesa alimentare", "Pane e cereali", """
            =pane, =pan bauletto, =pan carre, =pancarre, =farro soffiato, =baguette, =toast, =rosette, =rosetta, =michetta, =filone, =avena,
            =pasta, =riso, =orzo, =farro, =penne, =fusilli, =farfalle, =ditalini, =orecchiette, =gnocchi, =farina,
            spaghett, linguin, rigaton, maccheron, bucatin, tagliatell, lasagne secche, pasta barill, semol, cous cous, couscous, cuscus, polenta, pangrattat, pane gratt, pan gratt, pane grattug,
            risott, barilla, de cecco, garofalo, rummo, divella, scotti,
            panin, piadin, focacc, grissin, cracker, crackers, fette biscott, tarall, crostin, schiacciat, ciabatt, bauletto, gallett, wasa, cereal, corn flakes, cornflakes, fiocchi avena, fiocchi d avena, muesli, granola, panettier, tortill, frise, =pita, bruschett
            """),
        ("Spesa alimentare", "Dispensa", """
            =olio, =sale, =pepe, =the, =te, =tea, =caffe, =miele, =ceci, =dadi, =dado, =sugo, =sughi, =pesto, =mais, =brodo, =tonno, =alici, =capperi, =olive, =lievito, =curry,
            =zucchero, =aceto, amido, vanillin, lievit,
            olio evo, olio extr, olio ev, olio oliv, olio sem, olio giras, aceto balsam, passat, polpa pom, pelati, pomodori pel, pomodoro pel, concentrat, salsa, ketchup, maiones, senape, tabasco, soia salsa, ragu,
            fagiol, lenticch, legum, borlott, cannellin, piselli scat, zupp, minestr, vellutat, sottacet, sottoli, sottaceti, giardinier, carciofini, funghetti, acciugh, filetti acc, sgombr, simmenthal, carne scat, omogeneizz,
            zucchero, dolcificant, marmellat, confettur, =marm, miele acac, caffe macin, caffe lavaz, lavazza, =illy, kimbo, =cialde, capsule caff, nespresso, dolce gusto, camomill, tisan, the verde, infus, orzo solub, latte cond, latte cocc,
            origan, spezie, paprik, noce mosc, cannella, zafferan, preparat, mutti, cirio, =star, knorr, pisell
            """),
        ("Spesa alimentare", "Surgelati e pronti", """
            =pizza, =pizze, trancio pizz, =sushi, =arancini, =arancino, =lasagna, =lasagne, =poke, =wrap, =toast farcito, =gastron,
            bastoncin, sofficin, =crocchette di patate, =crocchette pollo, patatine frit surg, tortellin, tortellon, ravioli, raviol, cappellett, agnolott, pasta fresca, pasta sfogli, pasta froll, sfoglia, piatto pronto, insalata di riso, insalata russa, gastronom, tramezzin, sandwich, suppli, parmigiana di mel, cannellon, minestrone, spinaci cub, =hummus, polpettone, nuggets, cordon bleu
            """),
        ("Spesa alimentare", "Dolci e snack", """
            =tuc, =mars, =twix, =bounty, =ringo, =oreo, =gelati, =gelato, =torta, =torte, =paste, =mousse, =crostata, =baci, =tic tac, =haribo, =pop corn, =popcorn, =pan di stelle, =kinder, =wafer, =chips,
            biscott, =bisc, cioccolat, =ciocc, merendin, merend, crostat, brioche, brios, croissant, cornett, plumcake, muffin, caramell, liquiriz, chewing, gomme mast, patatine, patatin, san carlo, pringles, fonzies, cipster, nachos, salatin, snack, barrett,
            nutella, crema spalm, crema nocc, crema cacao, cacao, panetton, pandor, colomb, uovo pasq, uova pasq, torron, savoiard, amarett, pavesin, gocciole, macine, abbracci, digestive, galatine, ferrero, rocher, lindt, milka, =novi, ritter, loacker, mulino bianco, sammontana, algida, coppa nonno, coppa gelat, magnum, ghiacciol, tiramis, pasticc, bigne, cannol, donut, pancake, dolc
            """),
        ("Spesa alimentare", "Bevande", """
            =acqua, =cola, =coca, =pepsi, =fanta, =sprite, =succo, =succhi, =chinotto, =gassosa, =sciroppo, =7 up, =7up, =bibita, =bibite, =energy, =red bull,
            acqua nat, acqua friz, acqua eff, acqua min, acqua leg, acqua gas, levissima, sant anna, san benedett, ferrarell, lete, uliveto, rocchetta, panna acqua, coca cola, coca zero, cocacola, succo arancia, aranciat, limonat, cedrat, schwepp, tonica, the fredd, the pesc, the limon, te fredd, te pesc, te limon, estathe, este the, lipton,
            crodin, sanbitter, bitter rosso, birra analc, analcolic, gatorad, powerad, redbull, monster, bevand, bibit, latte mandorl, latte soia, latte aven, latte riso, bevanda soia, alpro, nettar, centrifug, spremut, smoothie, frullat, sciropp
            """),
        ("Spesa alimentare", "Alcolici", """
            =vino, =vini, =birra, =birre, =rum, =gin, =amaro, =ipa, =lager, =ichnusa, =peroni, =campari, =grappa,
            vino ross, vino bianc, vino ros, chianti, barbera, montepulcian, nero d avola, primitiv, pinot, chardonn, vermentin, falanghin, lambrusc, prosecc, spumant, champagn, franciacort, moscato, brachett, merlot, cabernet, sangioves, nebbiol, tavernello,
            birra morett, morett, heinek, beck, nastro azz, tennent, menabre, whisky, whiskey, vodka, limoncell, aperol, martini, vermouth, montenegro, jagermeist, averna, baileys, brandy, cognac, sambuca, liquor, spritz, tequil, superalc, alcolic, enotec
            """),
        ("Casa e pulizia", "Prodotti per la casa", """
            =det, =dash, =omino, =sacchi, =sacchetti gelo, =pile, =pila, =lampada, =piatti, =bicchieri, =ace, =viakal, =cif, =ajax, =vim, =shopper, =busta, =buste, =shop, =sacchetto, =borsa, =borsa spesa, =sporta, =sacc, =sacco,
            deters, detersiv, det piatt, det lav, det lavat, det pavim, detergente pav, detergente vetri, detergente sup, piatti concentr, sapone piatt, nelsen, svelto, fairy, finish, pastiglie lav, brillantant, sale lavast, sale lav, curalavast, cura lavast,
            dixan, dixi, perlana, coccolino, ammorbident, =ammorb, vernel, candeggin, =candeg, amuchina, smacchiat, vanish, anticalcar, sgrassat, chanteclair, mastro lindo, lysoform, napisan, disinfettant sup, alcool etil, alcol etil, ammoniac, acido citr, bicarbonat,
            carta igien, carta ig, carta cuc, carta casa, scottex, rotolon, asciugaton, tovagliol, tovagliett, fazzolett, kleenex, regina, tempo fazz, carta forn, pellicol, alluminio, carta all, foglio all, sacchi immond, sacchi spazz, sacchetti, sacchi umid, sacchi nett, sacchett, borsa bio, shopper bio, busta bio, sacc bio, bs ecol, borsa ecol,
            spugn, panno, panni, swiffer, scopa, scope, mocio, moci, guanti lat, guanti gomm, strofinacc, secchi, stendin, mollett, piatti cart, piatti plast, bicchieri plast, bicchieri cart, posate plast, stuzzicadent, candel, accendin, fiammifer, lampadin, batteri, insettic, zanzar, antitarm, deodorante amb, profumatore, ambi pur, glade, airwick, febreze, wc net, anitra wc, duck, sturalavand, sapone marsigl
            """),
        ("Casa e pulizia", "Arredamento", "tendaggi, cuscin, copert pile, lenzuol, tovagli, tappet, cornic, asciugaman, accappato, materass"),
        ("Casa e pulizia", "Elettrodomestici", "tostapan, frullator, aspirapolv, bollitor, ferro da stiro, asciugacapell, microond"),
        ("Casa e pulizia", "Fai da te e giardino", "=viti, =vite, =colla, =terriccio, =concime, bullon, chiod, cacciavit, martell, trapan, silicon, vernic, pennell, nastro ades, nastro isol, fertilizz, sement, annaffiatoi, terricc, concim, prolung, tassell"),
        ("Cura personale", "Igiene personale", """
            =sapone, =phon, =rasoio, =rasoi, =lamette, =talco, =lines, =nuvenia, =tampax, =axe, =dove, =nivea, =felce, =az,
            shamp, =sciamp, balsamo, balsamo cap, bagnoschium, bagno schium, bagnosch, bagnodocc, docciaschium, doccia, docciashamp, gel docc, sapone liq, sapone man, saponett, sapone int, detergente int, intimo det,
            dentifric, =dentif, spazzolin, colluttor, filo interd, scovolin, colgate, mentadent, sensodyn, listerin, oral b, deodorant, =deod, deod, borotalc, neutro robert, felce azz, palmolive, garnier, pantene, head shoul, elvive, fructis, sunsilk, johnson,
            assorbent, salvaslip, proteggi slip, tampon, pannolin, pampers, huggies, salviett umid, salviettin, salviette, cotton, cotone idr, dischetti, bastoncini cot, gillette, wilkinson, schiuma barb, schiuma da barb, gel barb, dopobarb, dopo barb, crema dep, strisce dep, ceretta, preservativ, durex
            """),
        ("Cura personale", "Profumeria e cosmetici", """
            =trucco, =smalto, =rossetto, =rimmel, =profumo, =edt, =edp, =lacca, =crema corpo, =crema viso, =crema mani, =olio corpo, =latte corpo, =latte detergente, =latte solare, =crema solare, =gel capelli, =cipria,
            crema visc, crema vis, crema man, crema corp, crema idrat, crema pied, crema sol, crema antir, lat corp, latte corp, latte det, latte sol, olio corp, olio mand, olio argan, burrocacao, burro cacao, burro corpo, acqua micell, acqua prof, struccant, tonico, siero viso, mascar, fondotint, correttor, rossett, smalt, profum, eau de, solar, doposol, dopo sol, tinta cap, colorazione cap, gel cap, lacca, schiuma cap, spray cap, labell, matita occh, matita labb
            """),
        ("Salute", "Farmacia", """
            =oki, =moment, =aulin, =be total, =supradyn, =farmaco, =garza, =garze,
            tachipirin, aspirin, ibuprof, paracetam, nurofen, brufen, enterogerm, fermenti latt, cerott, garze ster, disinfettant, acqua ossig, betadin, integrator, vitamin, multivitamin, termometr, siringh, collir, fisiolog, mascherin, medicinal, medicaz, magnesio, potassio, melatonin, propoli
            """),
        ("Animali domestici", "Cibo e accessori", "=cesar"),
        ("Istruzione", "Libri e materiale", "=penna bic, quadern, evidenziat, =biro, astucc, raccoglitor, matite, pennarell, risma, zaino"),
        ("Svago e cultura", "Hobby", "=giocattolo, =lego, giocattol, puzzle, carte da gioco, palloncin"),
        ("Tecnologia", "Telefoni e accessori", "=cavo, cavo usb, caricabatt, cuffi, auricolar, pendrive, chiavetta usb, adattator"),
        ("Regali", "Regali", "carta regal, biglietto aug, fiocco regal, nastro regal"),
        ("Acquisti vari", "Altri negozi", "=rivista, =riviste, =sigarette, =gratta e vinci, quotidian, tabacc"),
        ("Tasse e imposte", "Bolli", "marca da bollo, marca bollo, valori bollati"),
    ])

    /// Le abbreviazioni più comuni sugli scontrini, per mostrare un nome leggibile e riconoscere lo stesso prodotto in negozi diversi.
    private static let abbreviazioni: [String: String] = Dictionary("""
        mozz=mozzarella, mozzar=mozzarella, moz=mozzarella, parm=parmigiano, parmig=parmigiano, yog=yogurt, formag=formaggio, prosc=prosciutto, prosciut=prosciutto, mortad=mortadella, salsic=salsiccia,
        pom=pomodori, pomod=pomodoro, insal=insalata, insalat=insalata, melanz=melanzane, patat=patate, banan=banane, aranc=arance, clem=clementine, finocc=finocchi,
        bisc=biscotti, biscot=biscotti, ciocc=cioccolato, cioccol=cioccolato, spagh=spaghetti, spaghet=spaghetti, marm=marmellata, confett=confettura, farin=farina, passat=passata,
        crack=cracker, surg=surgelati, surgel=surgelati, gelat=gelato, latte int=intero, latte parz=parzialmente, latte scr=scremato, latte ps=parzialmente scremato, parzialmente scr=scremato, parzialmente screm=scremato,
        acqua nat=naturale, acqua friz=frizzante, acqua frizz=frizzante, acqua eff=effervescente, acqua min=minerale, minerale nat=naturale, minerale friz=frizzante, minerale frizz=frizzante,
        riso int=integrale, pane int=integrale, pasta int=integrale, integr=integrale, olio ev=extravergine, olio evo=extravergine, extrav=extravergine, extrave=extravergine, grat=grattugiato, gratt=grattugiato, affum=affumicato, macin=macinato,
        det=detersivo, deters=detersivo, deterg=detergente, lavast=lavastoviglie, lavat=lavatrice, lavatr=lavatrice, pavim=pavimenti, ammorb=ammorbidente, candeg=candeggina, candegg=candeggina, carta ig=igienica, carta igien=igienica, fazz=fazzoletti,
        shamp=shampoo, bagnosch=bagnoschiuma, dentif=dentifricio, dentifr=dentifricio, deod=deodorante, assorb=assorbenti, collut=collutorio
        """.split(whereSeparator: { $0 == "," || $0.isNewline }).compactMap { v in
            let p = v.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            return p.count == 2 ? (p[0], p[1]) : nil
        }, uniquingKeysWith: { a, _ in a })

    #if DEBUG
    static func autoverifica() {
        var errori: [String] = []
        func prova(_ testo: String, _ categoria: String, _ reparto: String) {
            if trova(testo) != Voce(categoria: categoria, reparto: reparto) { errori.append("«\(testo)» → \(trova(testo).map { $0.categoria + " › " + $0.reparto } ?? "niente")") }
        }
        let cibo = "Spesa alimentare", casa = "Casa e pulizia", cura = "Cura personale"
        for (reparto, testi) in [
            ("Frutta e verdura", ["BANANE CHIQUITA", "MELE GOLDEN", "POM. CILIEGINO", "INSALATA MISTA 200G", "ZUCCHINE VERDI", "PATATE KG 2", "AGLIO TRECCIA", "REPARTO ORTOFRUTTA", "BIO CAROTE"]),
            ("Carne e pesce", ["PETTO DI POLLO", "PROSC COTTO", "PROSCIUTTO CRUDO SAN DANIELE", "SALAME MILANO", "SALMONE AFFUM.", "MACINATO BOVINO", "FESA TACCHINO"]),
            ("Latticini e uova", ["LATTE INT GRANAROLO 1L", "LATTE PS 1L", "YOG FRAGOLA MULLER", "MOZZ S.LUCIA 125G", "PARMIGIANO REGG.", "BURRO 250G", "UOVA FRESCHE X6", "PARMIG. GRATT", "RICOTTA"]),
            ("Pane e cereali", ["PANE COMUNE", "FETTE BISCOTTATE", "GRISSINI", "CORN FLAKES", "PIADINA ROMAGNOLA", "PANINI AL LATTE", "SPAGH BARILLA N5 500G", "PENNE RIGATE", "RISO ARBORIO", "PANE GRATTUGIATO", "FARINA 00"]),
            ("Dispensa", ["OLIO EXTRAV. OLIVA 1L", "PASSATA POMODORO", "POMODORI PELATI 400G", "TONNO RIO MARE 3X80G", "CAFFE LAVAZZA QR 250G", "ZUCCHERO 1KG", "SALE FINO", "LATTE DI COCCO", "THE VERDE", "FAGIOLI BORLOTTI"]),
            ("Surgelati e pronti", ["HOT DOG", "PISELLI SURGELATI", "SPINACI SURG 450G", "PIZZA MARGHERITA", "BASTONCINI PESCE", "TORTELLINI PROSC.", "PASTA SFOGLIA"]),
            ("Dolci e snack", ["BISC. PAN DI STELLE", "BISCOTTI FROLLINI 350G", "CIOCC. FONDENTE", "PATATINE CLASSICHE", "NUTELLA 750G", "GELATO VANIGLIA", "TORTA DI MELE", "PANETTONE"]),
            ("Bevande", ["ACQUA NAT 6X1,5L", "COCA COLA 1,5L", "SUCCO PERA", "ARANCIATA", "THE LIMONE 1,5L", "BIRRA ANALCOLICA", "7 UP"]),
            ("Alcolici", ["VINO ROSSO DOC", "BIRRA MORETTI 66CL", "PROSECCO", "APEROL 70CL"]),
        ] { for t in testi { prova(t, cibo, reparto) } }
        for t in ["DET PIATTI NELSEN 900ML", "DETERSIVO LAVATRICE", "CARTA IG REGINA 4R", "CARTA IGIENICA", "SCOTTEX CASA", "AMMORB. COCCOLINO", "CANDEGGINA", "SACCHI IMMONDIZIA", "SHOPPER BIO", "SALE LAVASTOVIGLIE", "CARTA FORNO", "SPUGNE X3", "SAPONE PIATTI"] { prova(t, casa, "Prodotti per la casa") }
        for t in ["SHAMPOO GARNIER 250ML", "DENTIFRICIO 75ML", "BAGNOSCHIUMA", "BAGNOSCH. NIVEA", "ASSORBENTI LINES", "DEODORANTE", "SAPONE LIQUIDO", "PANNOLINI"] { prova(t, cura, "Igiene personale") }
        prova("LATTE DETERGENTE", cura, "Profumeria e cosmetici")
        prova("CREMA MANI", cura, "Profumeria e cosmetici")
        prova("ACQUA MICELLARE", cura, "Profumeria e cosmetici")
        prova("TACHIPIRINA 1000", "Salute", "Farmacia")
        prova("BOCCONCINI GATTO MANZO", "Animali domestici", "Cibo e accessori")
        prova("CROCC. CANE POLLO", "Animali domestici", "Cibo e accessori")
        prova("CAVO HDMI 2M", "Tecnologia", "Telefoni e accessori")   // non un cavolo
        // meglio niente che una categoria a caso
        for t in ["REPARTO 1", "ARTICOLO VARIO", "XK 4501", "CREMA", "ZUCCH", "OFFERTA 3", ""] { if trova(t) != nil { errori.append("«\(t)» non dice niente") } }
        assert(errori.isEmpty, errori.joined(separator: "\n"))
        assert(esteso("Mozz s.lucia 125g") == "Mozzarella s.lucia 125g" && esteso("Latte int granarolo 1l") == "Latte intero granarolo 1l"
               && esteso("Latte ps 1l") == "Latte parzialmente scremato 1l" && esteso("Pane comune") == "Pane comune" && esteso("Sapone int") == "Sapone int")
        // ogni voce esiste nella tassonomia
        for v in (ovunque.values.flatMap { $0 } + indice.values.flatMap { $0 }).map(\.voce) {
            assert(Tassonomia.sottocategorie[v.categoria]?.contains(v.reparto) == true, "manca nella tassonomia: \(v)")
        }
        print("RepartiScontrino.autoverifica OK")
    }
    #endif
}
