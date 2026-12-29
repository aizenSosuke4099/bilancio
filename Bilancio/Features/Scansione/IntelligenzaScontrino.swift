import Foundation
import FoundationModels
import SwiftData

/// Apple Intelligence sugli scontrini: sul telefono, dopo il salvataggio, e solo per ciò che regole e tabella non hanno capito. Vale finché
/// l'utente non corregge, e solo se nomi e numeri sono scritti sullo scontrino: il modello inventa marche e aggiusta i prezzi per far
/// tornare i conti.
enum IntelligenzaScontrino {
    private static var inCorso = false
    /// Mentre lavorava sono arrivati altri scontrini: appena finisce ricomincia.
    private static var ancora = false
    /// Scontrini già provati da quando l'app è aperta: ogni tentativo dura decine di secondi.
    private static var provati: Set<PersistentIdentifier> = []

    static func completa(in context: ModelContext) async {
        guard !inCorso, case .available = SystemLanguageModel.default.availability else { ancora = inCorso; return }
        inCorso = true
        defer { inCorso = false }
        repeat {
            ancora = false
            await leggiRighe(in: context)
            await riconosciProdotti(in: context)
        } while ancora
    }

    // MARK: Righe che le regole non leggono

    /// Uno scontrino impaginato in modo strano, dove i prodotti non fanno il totale: il modello estrae le righe, ma valgono solo se la
    /// somma torna al centesimo con importi scritti davvero.
    private static func leggiRighe(in context: ModelContext) async {
        let stato = Scontrino.daControllare, dal = Date().aggiungendo(giorni: -2)
        for s in (try? context.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.statoRaw == stato && $0.creatoIl > dal }))) ?? [] where provati.insert(s.persistentModelID).inserted {
            var b = ParserScontrino.analizza(s.testoOCR)
            guard let totale = b.totale, abs(b.sommaRighe - totale) >= 0.005, let righe = await estrai(s.testoOCR),
                  abs(righe.reduce(0) { $0 + $1.totale } - totale) < 0.005, Persistenza.leggibile(), !s.isDeleted, s.statoRaw == stato else { continue }
            b.righe = righe
            SalvataggioScansione.salva(ScontrinoInRevisione(b, di: s, in: context), in: s, daUtente: false, context: context)
            try? context.save()
        }
    }

    static func estrai(_ testo: String) async -> [BozzaScontrino.Riga]? {
        guard let r = try? await sessione(istruzioniRighe).respond(to: "Testo dello scontrino:\n" + testo, generating: RigheGenerate.self, options: GenerationOptions(samplingMode: .greedy)).content.righe else { return nil }
        let scritti = ParserScontrino.importiScritti(in: testo)
        guard r.allSatisfy({ x in Int(exactly: (abs(x.totale) * 100).rounded()).map(scritti.contains) ?? false }) else { return nil }
        return ParserScontrino.applicaSconti(r.map { ParserScontrino.riga(testo: $0.testo, quantita: $0.quantita, prezzo: $0.prezzoUnitario, totale: $0.totale.centesimi) }).filter { $0.totale > 0 }
    }

    // MARK: Prodotti che la tabella non conosce

    /// Le righe rimaste senza categoria dei negozi che vendono di tutto, negli ultimi due mesi. Ogni testo si chiede una volta sola: la
    /// risposta resta come regola proposta.
    private static func riconosciProdotti(in context: ModelContext) async {
        let ambito = AmbitoRegola.rigaScontrino.rawValue, dal = Date().aggiungendo(mesi: -2)
        var note = Set(((try? context.fetch(FetchDescriptor<RegolaAppresa>(predicate: #Predicate { $0.ambitoRaw == ambito }))) ?? []).map(\.chiave))
        var testi: [String] = []
        for s in (try? context.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.creatoIl >= dal }))) ?? []
        where SalvataggioScansione.vendeDiTutto(s.movimento?.categoria) {
            for r in s.righe where r.categoria == nil && !ParserScontrino.generica(r.testo) && note.insert(Classificatore.chiaveRiga(r.testo)).inserted { testi.append(r.testo) }
        }
        for inizio in stride(from: 0, to: testi.count, by: 15) {
            let blocco = Array(testi[inizio..<min(inizio + 15, testi.count)])
            guard let risposte = await classifica(blocco), Persistenza.leggibile() else { return }   // modello occupato, o telefono bloccato: si riprova alla prossima lettura
            var prodotti = SalvataggioScansione.indiceProdotti(in: context)
            for (testo, r) in zip(blocco, risposte) { applica(r, a: testo, prodotti: &prodotti, in: context) }
            try? context.save()
        }
    }

    struct Risposta { var nome: String?; var voce: RepartiScontrino.Voce? }

    /// Una risposta per riga, nello stesso ordine. nil se il modello adesso non può rispondere.
    static func classifica(_ testi: [String]) async -> [Risposta]? {
        do {
            let elenco = testi.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            let voci = try await sessione(istruzioniProdotti).respond(to: "Righe dello scontrino:\n" + elenco, generating: VociGenerate.self, options: GenerationOptions(samplingMode: .greedy)).content.voci
            return testi.enumerated().map { i, testo in
                guard let v = voci.first(where: { $0.numero == i + 1 }) else { return Risposta() }
                let nome = v.nomeProdotto.trimmingCharacters(in: .whitespaces)
                // se ricopia la riga il nome che c'è già è scritto meglio
                let utile = nasce(nome, da: testo) && Classificatore.normalizza(nome) != Classificatore.normalizza(testo)
                return Risposta(nome: utile ? nome : nil, voce: reparti[v.tipo])
            }
        } catch {
            guard colpaDelTesto(error) else { return nil }
            guard testi.count > 1 else { return [Risposta()] }
            guard let prima = await classifica(Array(testi[..<(testi.count / 2)])), let dopo = await classifica(Array(testi[(testi.count / 2)...])) else { return nil }
            return prima + dopo
        }
    }

    private static func applica(_ r: Risposta, a testo: String, prodotti: inout [String: Prodotto], in context: ModelContext) {
        let categoria = r.voce.flatMap { Classificatore.categoria(nome: $0.categoria, in: context) }
        let reparto = categoria == nil ? "" : r.voce?.reparto ?? ""
        Classificatore.impara(rigaScontrino: testo, categoria: categoria, sottocategoria: reparto, nomeProdotto: r.nome, proposta: true, in: context)
        let chiave = r.nome.map(SalvataggioScansione.chiaveProdotto), esistente = chiave.flatMap { prodotti[$0] }
        // solo dove si vende di tutto: lo stesso "CAFFE" al bar resta del bar
        for riga in (try? context.fetch(FetchDescriptor<RigaScontrino>(predicate: #Predicate { $0.testo == testo }))) ?? [] where SalvataggioScansione.vendeDiTutto(riga.scontrino?.movimento?.categoria) {
            if riga.categoria == nil, let categoria { riga.categoria = categoria; riga.sottocategoria = reparto }
            if let p = riga.prodotto, p.categoria == nil { p.categoria = riga.categoria; p.sottocategoria = riga.sottocategoria }
            if let p = riga.prodotto, p !== esistente, let nome = r.nome, let chiave {
                if let esistente { riga.prodotto = esistente; SalvataggioScansione.eliminaSenzaAcquisti([p], in: context) }
                // un prodotto che ha anche righe scritte in un altro modo l'ha messo insieme l'utente: il nome è suo
                else if p.righe.allSatisfy({ $0.testo == testo }) { p.nome = nome; prodotti[chiave] = p }
            }
            // il negozio non diceva che spesa è, i suoi prodotti sì
            if let m = riga.scontrino?.movimento, m.daRiconoscere, let categoria { m.categoria = categoria; m.fonte = .ia }
        }
    }

    /// Ogni parola del nome proposto deve venire dallo scontrino ("Spaghetti" da "SPAGH"), e così i numeri.
    static func nasce(_ nome: String, da testo: String) -> Bool {
        let scritte = Classificatore.normalizza(testo).split(separator: " ").map(String.init), cifre = testo.filter(\.isNumber)
        let parole = Classificatore.normalizza(nome).split(separator: " ").map(String.init)
        return !parole.isEmpty && parole.allSatisfy { p in
            let numeri = p.filter(\.isNumber)
            if !numeri.isEmpty { return cifre.contains(numeri) }
            // "Spaghetti" da "SPAGH", "Banana" da "BANANE"
            return p.count < 4 || scritte.contains { ($0.count >= 2 && p.hasPrefix($0)) || (abs($0.count - p.count) <= 1 && $0.hasPrefix(p.dropLast())) }
        }
    }

    /// L'errore dipende da queste righe: dividendole si salvano le altre. Se no il modello è occupato o non è pronto.
    static func colpaDelTesto(_ errore: Error) -> Bool {
        if #available(iOS 27.0, macOS 27.0, *) {
            if errore is GeneratedContent.ParsingError { return true }
            if let e = errore as? LanguageModelError {
                switch e {
                case .contextSizeExceeded, .guardrailViolation, .refusal, .unsupportedLanguageOrLocale: return true
                default: return false
                }
            }
        }
        switch errore as? LanguageModelSession.GenerationError {
        case .exceededContextWindowSize, .guardrailViolation, .refusal, .unsupportedLanguageOrLocale, .decodingFailure: return true
        default: return false
        }
    }

    // MARK: Istruzioni

    private static func sessione(_ istruzioni: String) -> LanguageModelSession { LanguageModelSession(instructions: istruzioni) }

    private static let istruzioniProdotti = """
        Classifichi i prodotti di scontrini italiani. Ricevi righe numerate con la descrizione abbreviata stampata sullo scontrino. \
        Per ogni riga restituisci una voce con lo stesso numero.
        - tipo: che cos'è il prodotto. Se non si capisce, "Altro".
        - nomeProdotto: le stesse parole con le abbreviazioni sciolte, senza aggiungere marche o dettagli che non ci sono, per esempio \
        "SPAGH BARILLA N5 500G" → "Spaghetti Barilla n.5 500 g".
        """

    private static let istruzioniRighe = """
        Leggi scontrini italiani. Ricevi il testo di uno scontrino, una riga per ogni riga stampata (descrizione a sinistra, prezzo a destra). \
        Estrai i prodotti acquistati, solo ciò che è scritto, senza inventare.
        - Una riga come "2 x 1,29" indica quantità e prezzo unitario del prodotto il cui prezzo è 2 × 1,29.
        - Le righe di sconto restano righe a sé, con totale negativo: non sottrarle tu.
        - Ignora totali, subtotali, IVA, pagamenti, resto, numero documento, cassa, tessera punti.
        - I numeri usano la virgola per i decimali: "1,29" vale 1.29.
        - testo: la descrizione senza il prezzo.
        """

    /// Tipo da scegliere → dove finisce la spesa. Solo la categoria e non il reparto del cibo: nelle prove il modello indovinava la prima
    /// e sbagliava il secondo ("CUSCUS" tra le carni). "Altro" non dice niente.
    private static let reparti: [String: RepartiScontrino.Voce] = [
        "Cibo e bevande": .init(categoria: "Spesa alimentare", reparto: ""),
        "Detersivi e prodotti per la casa": .init(categoria: "Casa e pulizia", reparto: "Prodotti per la casa"),
        "Attrezzi e giardino": .init(categoria: "Casa e pulizia", reparto: "Fai da te e giardino"),
        "Igiene personale": .init(categoria: "Cura personale", reparto: "Igiene personale"),
        "Cosmetici e profumi": .init(categoria: "Cura personale", reparto: "Profumeria e cosmetici"),
        "Farmaci e integratori": .init(categoria: "Salute", reparto: "Farmacia"),
        "Prodotti per animali": .init(categoria: "Animali domestici", reparto: "Cibo e accessori"),
        "Vestiti e scarpe": .init(categoria: "Abbigliamento", reparto: "Vestiti"),
        "Elettronica": .init(categoria: "Tecnologia", reparto: "Elettronica"),
        "Cancelleria e libri": .init(categoria: "Istruzione", reparto: "Libri e materiale"),
        "Giochi": .init(categoria: "Svago e cultura", reparto: "Hobby"),
    ]
    nonisolated fileprivate static let etichette = ["Cibo e bevande", "Detersivi e prodotti per la casa", "Attrezzi e giardino", "Igiene personale", "Cosmetici e profumi", "Farmaci e integratori",
                                                    "Prodotti per animali", "Vestiti e scarpe", "Elettronica", "Cancelleria e libri", "Giochi", "Altro"]

    #if DEBUG
    static func autoverifica() {
        // il modello risponde solo con le etichette che portano da qualche parte
        assert(Set(reparti.keys).union(["Altro"]) == Set(etichette) && reparti.values.allSatisfy { $0.reparto.isEmpty || Tassonomia.sottocategorie[$0.categoria]?.contains($0.reparto) == true })
        for (testo, nome, vale) in [
            ("SPAGH BARILLA N5 500G", "Spaghetti Barilla n.5 500 g", true), ("CARTA IG REGINA 4R", "Carta igienica Regina 4r", true), ("DET PIATTI NELSEN 900ML", "Detersivo piatti Nelsen 900 ml", true),
            ("BANANE CHIQUITA", "Banana Chiquita", true), ("MOZZ SANTA LUCIA 125G", "Mozzarella di bufala San Marco 125 g", false), ("DET PIATTI NELSEN 900ML", "Detersivo per piatti Hansa Nielsen 900 ml", false),
            ("PARMIGIANO", "Formaggio grattugiato Parmigiano", false), ("PHILADEL. LIGHT", "Philae Light", false), ("TONNO 3X80G", "Tonno 3x160 g", false), ("XK 45", "", false),
        ] { assert(nasce(nome, da: testo) == vale, "«\(testo)» → «\(nome)»") }
        print("IntelligenzaScontrino.autoverifica OK")
    }
    #endif
}

// MARK: - Generazione guidata

@Generable(description: "Classificazione dei prodotti di uno scontrino")
fileprivate struct VociGenerate {
    @Guide(description: "Una voce per ogni riga ricevuta, nello stesso ordine")
    var voci: [VoceGenerata]
}

@Generable(description: "Classificazione di una riga")
fileprivate struct VoceGenerata {
    @Guide(description: "Numero della riga ricevuta")
    var numero: Int
    @Guide(description: "Nome del prodotto con le abbreviazioni sciolte")
    var nomeProdotto: String
    @Guide(description: "Che cos'è il prodotto", .anyOf(IntelligenzaScontrino.etichette))
    var tipo: String
}

@Generable(description: "Prodotti di uno scontrino italiano")
fileprivate struct RigheGenerate {
    @Guide(description: "Prodotti acquistati, nell'ordine dello scontrino")
    var righe: [RigaGenerata]
}

@Generable(description: "Un prodotto dello scontrino")
fileprivate struct RigaGenerata {
    @Guide(description: "Descrizione così come stampata")
    var testo: String
    @Guide(description: "Quantità (pezzi, o kg per i prodotti a peso), 1 se non indicata")
    var quantita: Double
    @Guide(description: "Prezzo unitario in euro")
    var prezzoUnitario: Double
    @Guide(description: "Totale della riga in euro, negativo per le righe di sconto")
    var totale: Double
}
