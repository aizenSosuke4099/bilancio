import Foundation
import SwiftData

/// Conti e investimenti all'estero: cosa va nel quadro W (l'elenco di ciò che si possiede fuori dall'Italia) e quanto si paga.
/// Il quadro W non serve se un intermediario residente in Italia ha già trattenuto le imposte: questo lo sa solo l'utente.
enum EsteroFiscale {

    // MARK: Paese

    /// Broker e banche online stranieri che si usano dall'Italia: anche con un IBAN italiano può non essere un sostituto d'imposta.
    private static let stranieri: [(nome: String, paese: String)] = [
        ("revolut", "LT"), ("n26", "DE"), ("wise", "BE"), ("bunq", "NL"), ("trade republic", "DE"), ("scalable", "DE"), ("degiro", "NL"), ("interactive brokers", "IE"),
        ("etoro", "CY"), ("xtb", "PL"), ("finpension", "CH"), ("viac", "CH"), ("swissquote", "CH"), ("postfinance", "CH"), ("vivid", "DE"), ("saxo", "DK"),
    ]
    private static let italiani = ["directa", "fineco", "moneyfarm", "sella", "intesa", "unicredit", "poste", "banco", "bper", "credem", "mediolanum", "illimity", "webank", "widiba", "ing", "banca"]

    private static func noto(_ nome: String) -> String? {
        let n = Classificatore.normalizza(nome)
        return stranieri.first { Classificatore.contiene(n, [$0.nome]) || n.hasPrefix($0.nome) }?.paese
    }

    /// Paese di un conto: prima l'IBAN, poi la banca collegata, poi il nome, poi la valuta. L'IBAN da solo non basta a dire che è tutto a posto.
    static func paeseProposto(_ c: Conto, connessioni: [ConnessioneBanca]) -> String {
        if let i = c.iban.map({ Classificatore.ibanPulito($0) }), i.count >= 15, i.prefix(2).allSatisfy(\.isLetter), i.dropFirst(2).prefix(2).allSatisfy(\.isNumber), !i.hasPrefix("IT") { return String(i.prefix(2)) }
        if let uid = c.ebAccountUid, let p = connessioni.first(where: { $0.accountUids.contains(uid) })?.paese, p.count == 2, p != "IT" { return p }
        if let p = noto(c.istituto + " " + c.nome) { return p }
        return c.valuta == "CHF" && c.iban == nil ? "CH" : "IT"
    }

    static func nomePaese(_ codice: String) -> String { Locale.current.localizedString(forRegionCode: codice) ?? codice }

    // MARK: Cosa si possiede

    /// Un conto, o tutto ciò che si tiene su una piattaforma di investimento.
    struct Rapporto: Identifiable {
        enum Esito: Equatable {
            /// Le imposte le trattiene l'intermediario: niente quadro W.
            case nonServe
            /// Va dichiarato. `ivafe` è la tassa stimata, zero se si dichiara soltanto.
            case serve(ivafe: Decimal)
            /// Sotto le soglie, con tutta la storia dell'anno sotto gli occhi.
            case perOraNo(vicino: Bool)
            /// Manca un pezzo di storia dei saldi.
            case nonEscluso
            case daChiedere
        }
        let id: String
        let nome: String
        /// "" = non si sa.
        let paese: String
        /// "si", "no", "" = l'utente non lo sa.
        let sostituto: String
        let risposto: Bool
        let conto: Conto?
        let strumenti: [Strumento]
        var esito: Esito
        /// Codice della colonna 3 del quadro W.
        let codice: Int
        let quota: Double
        var saldi: Saldi?
        /// Valore in euro degli investimenti, l'ultimo conosciuto.
        var valore: Double = 0
        /// Interessi, dividendi e cedole dell'anno, al lordo: lettera del rigo M31 → euro.
        var redditi: [String: Double] = [:]
        /// Ha venduto nell'anno: guadagni e perdite vanno presi dal rendiconto.
        var vendite = false
    }

    /// Saldi di un conto giorno per giorno, in euro.
    struct Saldi: Equatable {
        var iniziale = 0.0, finale = 0.0, massimo = 0.0, media = 0.0
        var giorni = 0
        /// L'app conosce tutto il periodo. Se no il massimo vero può essere più alto.
        var completo = false
    }

    /// Ricostruisce il saldo di ogni giorno dell'anno partendo da un saldo certo (quello della banca o quello iniziale) e dai movimenti.
    static func saldi(_ c: Conto, anno: Int, oggi: Date = Date(), al: Date? = nil) -> Saldi? {
        let inizio = inizioAnno(anno), fine = min(inizioAnno(anno + 1), calendario.startOfDay(for: oggi).aggiungendo(giorni: 1))
        guard inizio < fine else { return nil }
        let movimenti = c.movimenti.sorted { $0.data < $1.data }
        let importi = movimenti.map { (calendario.startOfDay(for: $0.data), $0.importoOriginale ?? $0.importo) }
        // saldo prima del primo movimento conosciuto
        let base: Double
        if let b = c.saldoBanca { base = b - importi.reduce(0) { $0 + $1.1 } }
        else { base = c.saldoIniziale - (c.saldoInizialeData.map { d in zip(movimenti, importi).filter { $0.0.data <= d }.reduce(0) { $0 + $1.1.1 } } ?? 0) }
        // un conto che prima del primo movimento era a zero è stato aperto allora: prima non c'era niente da dichiarare
        let aperto = abs(base) < 0.01 && !importi.isEmpty ? max(inizio, importi[0].0) : inizio
        guard aperto < fine else { return nil }
        let cambio = Portafoglio.cambio(c.valuta)
        var saldo = base, k = 0
        while k < importi.count, importi[k].0 < aperto { saldo += importi[k].1; k += 1 }
        var r = Saldi(), somma = 0.0, giorno = aperto
        r.iniziale = max(0, saldo) * cambio
        let nuovo = abs(base) < 0.01 && importi.first.map { $0.0 >= inizio } == true
        while giorno < fine {
            while k < importi.count, importi[k].0 <= giorno { saldo += importi[k].1; k += 1 }
            let v = max(0, saldo) * cambio
            somma += v
            r.massimo = max(r.massimo, v)
            if nuovo, r.giorni == 0 { r.iniziale = v }   // aperto durante l'anno: il modello vuole il valore del primo giorno
            r.finale = v
            r.giorni += 1
            giorno = giorno.aggiungendo(giorni: 1)
        }
        r.media = somma / Double(r.giorni)
        let conosciutoDa = importi.first.map { $0.0 <= inizio.aggiungendo(giorni: 3) } ?? false
        // una carta o un estratto importato si ferma all'ultimo movimento: se è vecchio manca la fine dell'anno
        r.completo = (conosciutoDa || abs(base) < 0.01) && (al ?? oggi) >= fine.aggiungendo(giorni: -10)
        return r
    }

    /// Tutto ciò che può riguardare il quadro W in un anno, con l'esito e le domande ancora aperte.
    static func rapporti(anno: Int, in context: ModelContext, oggi: Date = Date(), regole: Regole730 = .attuali) -> [Rapporto] {
        let e = regole.estero, connessioni = (try? context.fetch(FetchDescriptor<ConnessioneBanca>())) ?? []
        let coperture = Contabilita.coperture(in: context, oggi: oggi)
        var r: [Rapporto] = []
        for c in ((try? context.fetch(FetchDescriptor<Conto>(sortBy: [SortDescriptor(\.ordine)]))) ?? []) where c.tipo == .corrente || c.tipo == .remunerato {
            let risposto = !c.sostitutoImposta.isEmpty || c.paese != "IT"
            let paese = risposto ? c.paese : paeseProposto(c, connessioni: connessioni)
            // un conto archiviato è chiuso: la sua storia finisce lì
            guard paese != "IT" || c.sostitutoImposta == "no", let s = saldi(c, anno: anno, oggi: oggi, al: c.archiviato ? oggi : coperture[c.persistentModelID]?.al) else { continue }
            let interessi = c.movimenti.filter { $0.tipo == .entrata && $0.data.anno == anno && DatiIniziali.è($0.categoria, "Interessi e dividendi") }.reduce(0) { $0 + $1.importo }
            r.append(Rapporto(id: "conto|\(c.persistentModelID.hashValue)", nome: c.nome, paese: paese, sostituto: c.sostitutoImposta, risposto: risposto, conto: c, strumenti: [], esito: .daChiedere,
                              codice: e.codiciQuadroW["conti"] ?? 1, quota: c.quota, saldi: s, redditi: interessi > 0 ? [e.letterePerM31["interessiConti"] ?? "G": interessi * c.quota] : [:]))   // di un conto in due ognuno dichiara i suoi
        }
        // gli investimenti si dichiarano per piattaforma: una risposta sola vale per tutti gli strumenti che ci stanno
        let strumenti = ((try? context.fetch(FetchDescriptor<Strumento>())) ?? []).filter { s in
            !s.fondoPensioneItaliano && s.operazioni.contains { $0.data < inizioAnno(anno + 1) } && (Portafoglio.valoreEUR(s) > 0 || s.operazioni.contains { $0.data.anno == anno })
        }
        for (nome, lista) in Dictionary(grouping: strumenti, by: { $0.piattaforma.isEmpty ? $0.nome : $0.piattaforma }) {
            let previdenza = lista.allSatisfy { $0.tipo == .fondoPensione }
            let proposto = noto(nome) ?? (lista.allSatisfy { $0.valuta == "CHF" } ? "CH" : nil)
            let detto = lista.first { !$0.sostitutoImposta.isEmpty || $0.paese != "IT" }
            if detto == nil, proposto == nil, Classificatore.parole(nome).contains(where: italiani.contains) { continue }
            var redditi: [String: Double] = [:]
            for o in lista.flatMap(\.operazioni) where o.data.anno == anno && (o.tipo == .dividendo || o.tipo == .cedola) {
                // ciò che distribuisce un ETF o un fondo non è un dividendo, anche se le piattaforme lo chiamano così
                let che = o.tipo == .cedola ? "obbligazioni" : o.strumento?.tipo == .etf || o.strumento?.tipo == .fondo ? "proventiOicrEtf" : "dividendi"
                redditi[e.letterePerM31[che] ?? "H", default: 0] += o.importo * o.cambioEUR
            }
            r.append(Rapporto(id: "piattaforma|" + nome, nome: nome, paese: detto?.paese ?? proposto ?? "", sostituto: detto?.sostitutoImposta ?? "", risposto: detto != nil, conto: nil, strumenti: lista, esito: .daChiedere,
                              codice: e.codiciQuadroW[previdenza ? "previdenza" : lista.contains { $0.tipo == .gestione } ? "altre" : "contoTitoli"] ?? 14, quota: 1,
                              valore: lista.reduce(0) { $0 + Portafoglio.valoreEUR($1) }, redditi: redditi, vendite: lista.flatMap(\.operazioni).contains { $0.tipo == .vendita && $0.data.anno == anno }))
        }
        return valuta(r, legge: regole.anno(anno), e).sorted { ($0.conto == nil ? 1 : 0, $0.nome) < ($1.conto == nil ? 1 : 0, $1.nome) }
    }

    /// Le soglie: 5.000 € di giacenza media presso lo stesso intermediario fanno pagare l'IVAFE, 15.000 € in tutto fanno dichiarare.
    static func valuta(_ rapporti: [Rapporto], legge: Regole730.Anno, _ e: Regole730.Estero) -> [Rapporto] {
        var r = rapporti
        let conti = r.indices.filter { r[$0].conto != nil && r[$0].sostituto != "si" }
        // somma dei massimi di ogni conto: le istruzioni dicono solo "valore massimo complessivo", questa è la lettura prudente
        let massimo = Decimal(centesimi: conti.reduce(0) { $0 + (r[$1].saldi?.massimo ?? 0) })
        let completi = conti.allSatisfy { r[$0].saldi?.completo == true }
        for (_, gruppo) in Dictionary(grouping: conti, by: { Classificatore.chiave(r[$0].conto!.istituto.isEmpty ? r[$0].nome : r[$0].conto!.istituto) }) {
            let ivafe = Motore730.ivafe(gruppo.map { .init(giacenza: Decimal(centesimi: r[$0].saldi!.media), giorni: Decimal(r[$0].saldi!.giorni), quota: Decimal(centesimi: r[$0].quota * 100)) },
                                        e, giorniAnno: legge.giorniAnno)
            for (i, dovuta) in zip(gruppo, ivafe) {
                if r[i].sostituto != "no" { r[i].esito = r[i].risposto ? .nonEscluso : .daChiedere; continue }
                if dovuta > 0 || massimo > e.monitoraggioContiOltre { r[i].esito = .serve(ivafe: dovuta) }
                else if !completi { r[i].esito = .nonEscluso }
                else { r[i].esito = .perOraNo(vicino: massimo > e.monitoraggioContiOltre * 9 / 10) }
            }
        }
        for i in r.indices {
            if r[i].sostituto == "si" { r[i].esito = .nonServe; continue }
            guard r[i].conto == nil else { continue }
            guard r[i].sostituto == "no" else { r[i].esito = r[i].risposto ? .nonEscluso : .daChiedere; continue }
            // gli investimenti si dichiarano sempre; la previdenza privata non paga l'IVAFE
            let perMille = e.paesiPrivilegiati.contains(r[i].paese) ? e.ivafeAltriProdottiPerMillePaesiPrivilegiati : e.ivafeAltriProdottiPerMille
            r[i].esito = .serve(ivafe: e.codiciSenzaIvafe.contains(r[i].codice) ? 0 : (Decimal(centesimi: r[i].valore) * perMille / 1_000).tondo())
        }
        return r
    }

    /// Imposta sui redditi incassati senza che nessuno abbia trattenuto nulla.
    static func imposta(_ r: Rapporto, _ e: Regole730.Estero) -> Decimal {
        guard r.sostituto == "no" else { return 0 }
        return r.redditi.values.reduce(0) { $0 + (Decimal(centesimi: $1) * e.aliquotaRedditiCapitale / 100).tondo() }
    }

    /// "Non so" si salva come sostituto vuoto e paese diverso dall'Italia: così la domanda non torna, ma resta il dubbio.
    @discardableResult
    static func rispondi(_ r: Rapporto, sostituto: String, paese: String? = nil, quota: Double? = nil, in context: ModelContext) -> () -> Void {
        let p = paese ?? r.paese, conto = r.conto.map { ($0, $0.sostitutoImposta, $0.paese, $0.quota) }, strumenti = r.strumenti.map { ($0, $0.sostitutoImposta, $0.paese) }
        if let c = r.conto { c.sostitutoImposta = sostituto; c.paese = p; if let quota { c.quota = quota } }
        for s in r.strumenti { s.sostitutoImposta = sostituto; s.paese = p }
        try? context.save()
        return {
            if let (c, sostituto, paese, quota) = conto, Fisco.esiste(c) { (c.sostitutoImposta, c.paese, c.quota) = (sostituto, paese, quota) }
            for (s, sostituto, paese) in strumenti where Fisco.esiste(s) { (s.sostitutoImposta, s.paese) = (sostituto, paese) }
            try? context.save()
        }
    }
}
