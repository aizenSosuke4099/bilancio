import Foundation
import FoundationModels
import SwiftData

/// Apple Intelligence sugli esercenti che nessun archivio conosce: sul telefono, una volta per nome, pochi alla volta. Da sola sbaglia con
/// sicurezza un nome su tre: per questo riceve due domande diverse, e vale solo una risposta uguale (allora ne sbaglia uno su venti). Resta
/// una proposta: la correzione dell'utente vince sempre.
enum EsercentiIA {
    enum Risposta: Equatable {
        case voce(categoria: String, sottocategoria: String)
        case nonLoSa
        /// Il modello adesso non può rispondere: si riprova alla prossima apertura.
        case occupato
    }

    private static var inCorso = false

    /// Ad app aperta: in sottofondo iOS concede poche domande.
    static func riconosci(in context: ModelContext, quanti: Int = 3) async {
        guard !inCorso, case .available = SystemLanguageModel.default.availability else { return }
        inCorso = true
        defer { inCorso = false }
        await riconosci(in: context, quanti: quanti, chiedi: chiedi)
    }

    static func riconosci(in context: ModelContext, quanti: Int, chiedi: (String) async -> Risposta) async {
        for (chiave, titolo, testo) in daChiedere(in: context).prefix(quanti) {
            let risposta = await chiedi(testo)
            // mentre il modello pensava l'utente può averlo corretto
            guard risposta != .occupato, Persistenza.leggibile(), Classificatore.regola(chiave: chiave, ambito: .descrizioneBanca, in: context) == nil else { continue }
            if case .voce(let categoria, let sottocategoria) = risposta {
                Classificatore.impara(chiave: chiave, tipo: .spesa, categoria: Classificatore.categoria(nome: categoria, in: context), sottocategoria: sottocategoria, titolo: titolo, proposta: true, in: context)
                // il nome non l'ha detto lei: uno scontrino può ancora insegnarlo
                Classificatore.regola(chiave: chiave, ambito: .descrizioneBanca, in: context)?.titolo = nil
            } else {
                // una regola vuota: non classifica niente, ricorda solo che è già stato chiesto
                let r = RegolaAppresa(chiave: chiave, ambito: .descrizioneBanca)
                r.proposta = true
                context.insert(r)
            }
            try? context.save()
        }
    }

    /// Le spese in "Altro" perché nessuno sa chi sia l'esercente, da quello che pesa di più.
    static func daChiedere(in context: ModelContext) -> [(chiave: String, titolo: String, testo: String)] {
        Correzioni.sconosciuti(in: context).compactMap { x in
            guard x.tipo == .spesa, let m = x.movimenti.max(by: { $0.data < $1.data }), !m.chiave.isEmpty, !ArchivioEsercenti.contenitori.contains(m.chiave), !ArchivioEsercenti.emittenti.contains(m.chiave),
                  Classificatore.regola(chiave: m.chiave, ambito: .descrizioneBanca, in: context) == nil else { return nil }
            return (m.chiave, m.titolo, m.descrizioneOriginale.isEmpty ? m.titolo : m.descrizioneOriginale)
        }
    }

    // MARK: Le due domande

    private static let ignoto = "Non lo so", separatore = " › "
    /// Le voci della tassonomia, senza i reparti degli scontrini. Il modello può rispondere solo con una di queste, o "Non lo so".
    static let voci: [String] = DatiIniziali.categorieSpesa.map(\.0).filter { $0 != "Altro" }.flatMap { c in
        (Tassonomia.sottocategorie[c] ?? []).filter { !Tassonomia.reparti.contains($0) }.map { c + separatore + $0 }
    }

    /// Un nome solo si chiede due volte in modi diversi; una sessione nuova ogni volta, così le risposte non si influenzano.
    static func chiedi(_ testo: String) async -> Risposta {
        guard let una = try? schema(conNome: true, attivita: "Che cosa vende, in due o tre parole"), let altra = try? schema(conNome: false, attivita: "What this merchant sells, in 3 words") else { return .occupato }
        let prima = await chiedi(testo, una, istruzioni)
        guard case .voce = prima else { return prima }
        let seconda = await chiedi(testo, altra, istruzioniConEsempi)
        return seconda == .occupato || seconda == prima ? seconda : .nonLoSa
    }

    private static func chiedi(_ testo: String, _ schema: GenerationSchema, _ istruzioni: String) async -> Risposta {
        do {
            let r = try await LanguageModelSession(instructions: istruzioni).respond(to: String(testo.prefix(200)), schema: schema, options: GenerationOptions(samplingMode: .greedy))
            let parti = try r.content.value(String.self, forProperty: "voce").components(separatedBy: separatore)
            return parti.count == 2 ? .voce(categoria: parti[0], sottocategoria: parti[1]) : .nonLoSa
        } catch { return IntelligenzaScontrino.colpaDelTesto(error) ? .nonLoSa : .occupato }
    }

    private static func schema(conNome: Bool, attivita: String) throws -> GenerationSchema {
        try GenerationSchema(root: DynamicGenerationSchema(name: "Esercente", properties: [
            .init(name: "nome", description: conNome ? "Nome del negozio come sull'insegna, senza città, codici e forma societaria" : nil, schema: .init(type: String.self)),
            .init(name: "attivita", description: attivita, schema: .init(type: String.self)),   // prima che cosa fa, poi la voce: sbaglia meno
            .init(name: "voce", schema: .init(referenceTo: "Voce")),
        ]), dependencies: [DynamicGenerationSchema(name: "Voce", anyOf: voci + [ignoto])])
    }

    private static let istruzioni = """
        Classifichi le spese di un estratto conto italiano. Ricevi la descrizione della banca. \
        Se dal nome non si capisce che cosa vende l'esercente, scegli "\(ignoto)": non tirare a indovinare.
        """

    private static let istruzioniConEsempi = """
        You classify card payments from an Italian bank statement. Input: the raw merchant text (Italian shop names or international brands). \
        First name the line of business, then pick the matching Italian label. If the text does not reveal what the merchant sells, pick "\(ignoto)".
        Examples:
        OSTERIA DEL PONTE → Ristoranti e bar › Ristoranti
        FORNO ANTICO → Spesa alimentare › Negozi alimentari
        EASYJET → Viaggi › Voli
        B&B IL GLICINE → Viaggi › Alloggi
        DISNEY PLUS → Abbonamenti › Video in streaming
        UNIEURO → Tecnologia › Elettronica
        ESSO 1234 → Trasporti › Carburante
        CARTOLERIA BLU → Istruzione › Libri e materiale
        XKJ 88 LTD → \(ignoto)
        """
}

#if DEBUG
extension EsercentiIA {
    /// Senza il modello: che cosa si chiede, e che cosa si fa della risposta.
    static func autoverifica() async {
        precondition(voci.count > 80 && voci.count < 110 && voci.allSatisfy { v in let p = v.components(separatedBy: " › "); return p.count == 2 && Tassonomia.sottocategorie[p[0]]?.contains(p[1]) == true })
        let b = BancoDiProva(), conto = b.conto("Conto"), oggi = Date()
        func paga(_ d: String, _ v: Double, _ fa: Int) -> Movimento { b.arriva(oggi.aggiungendo(giorni: -fa), v, d, conto) }
        let zeltra = [paga("PAGAMENTO POS ZELTRA MILANO", -40, 9), paga("PAGAMENTO POS ZELTRA MILANO", -30, 5)], kromax = paga("PAGAMENTO POS KROMAX TORINO", -20, 4), noto = paga("PAGAMENTO POS ESSELUNGA MILANO", -90, 3)
        _ = paga("BONIFICO DA XYZW", 900, 2); _ = paga("PAGAMENTO POS QWERTZ ROMA", -5, 1)
        var chieste: [String] = []
        func giro(_ quanti: Int, _ r: Risposta) async { await riconosci(in: b.ctx, quanti: quanti) { chieste.append($0); return r } }
        // il modello è occupato: non è una risposta, si richiederà
        await giro(2, .occupato)
        precondition(chieste == ["PAGAMENTO POS ZELTRA MILANO", "PAGAMENTO POS KROMAX TORINO"] && zeltra[0].fonte == .segno && daChiedere(in: b.ctx).count == 3, "\(chieste)")
        chieste = []
        await giro(1, .voce(categoria: "Animali domestici", sottocategoria: "Veterinario"))
        precondition(zeltra.allSatisfy { $0.fonte == .ia && DatiIniziali.è($0.categoria, "Animali domestici") && $0.titolo == "Zeltra" } && noto.fonte == .archivio && kromax.fonte == .segno, b.elenco)
        // «Non lo so»: resta da riconoscere e non si chiede più, nemmeno se ne arriva un altro
        await giro(1, .nonLoSa)
        _ = paga("PAGAMENTO POS KROMAX TORINO", -21, 0); _ = paga("PAGAMENTO POS ZELTRA MILANO", -31, 0)
        precondition(chieste.count == 2 && kromax.daRiconoscere && daChiedere(in: b.ctx).map(\.titolo) == ["Qwertz"], "\(daChiedere(in: b.ctx))")
        precondition(paga("PAGAMENTO POS ZELTRA MILANO", -32, 0).fonte == .ia)
        // la correzione dell'utente vince su tutti, e uno scontrino insegna il nome anche dopo un «Non lo so»
        Classificatore.impara(chiave: zeltra[0].chiave, tipo: .spesa, categoria: Classificatore.categoria(nome: "Regali", in: b.ctx), sottocategoria: "Regali", titolo: "Zeltra Fiori", in: b.ctx)
        precondition(zeltra.allSatisfy { $0.fonte == .regola && $0.titolo == "Zeltra Fiori" } && paga("PAGAMENTO POS ZELTRA MILANO", -33, 0).titolo == "Zeltra Fiori", b.elenco)
        let scontrino = b.scontrino("Ferramenta Kromax", oggi, 44.4, nil)
        scontrino.categoria = Classificatore.categoria(nome: "Casa e pulizia", in: b.ctx)
        precondition(paga("PAGAMENTO POS KROMAX TORINO", -44.4, 0) === scontrino && paga("PAGAMENTO POS KROMAX TORINO", -45.5, 0).titolo == "Ferramenta Kromax", b.elenco)
        print("EsercentiIA.autoverifica OK")
    }
}
#endif
