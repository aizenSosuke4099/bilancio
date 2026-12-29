import Foundation
import Security
import SwiftData

/// Quattordici mesi di vita inventata, vissuti dall'app un passo alla volta col suo codice vero: a ogni controllo ogni numero si confronta con
/// la verità scritta a parte. Uso: strumenti/verifica.sh -vita <cartella>. Il formato dei file è nel LEGGIMI.md della cartella.
///
/// L'ora la dà l'orologio finto che verifica.sh inserisce nel processo; i server li fa tutti `ServerFinto`: nessuna richiesta esce dal Mac.
enum ProvaVita {
    static func esegui(cartella: String) async throws {
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "orologio_scarto") else { fatalError("manca l'orologio finto: si lancia con strumenti/verifica.sh -vita") }
        try await Vita(URL(fileURLWithPath: cartella, isDirectory: true), orologio: unsafeBitCast(f, to: Vita.Orologio.self)).vivi()
    }
}

// MARK: - I file della cartella

private nonisolated struct Passo: Decodable {
    nonisolated struct ContoVero: Decodable { let id, nome: String; let nomi_wallet: [String]? }
    /// In «installa» l'elenco dei conti, nei collegamenti a quale corrisponde ogni uid.
    nonisolated enum Conti: Decodable {
        case elenco([ContoVero]), uid([String: String])
        init(from d: Decoder) throws { if let e = try? [ContoVero](from: d) { self = .elenco(e) } else { self = .uid(try [String: String](from: d)) } }
    }
    nonisolated struct Risposta: Decodable { let percorso: String; let http: Int; let file: String; let date_from, continuation_key: String? }
    nonisolated struct Riferimento: Decodable { let conto, data: String; let importo: Double }
    let n: Int, quando, tipo: String
    let contanti, quota_altri: Double?, conti: Conti?, risposte: [Risposta]?, movimento: Riferimento?, attesi: Int?
    let banca, sessione, conto, file, nome, categoria, sottocategoria, testo: String?
    /// Di Wallet: esercente, importo, carta.
    let campi: [String: String]?
}

private nonisolated struct Fatto: Decodable {
    nonisolated struct Traccia: Decodable { let conto, operazione: String; let contabile, letta: String?; let importo: Double }
    nonisolated struct Riga: Decodable { let testo, categoria, sottocategoria: String }
    let id, data, tipo, conto, mezzo, difficolta, valuta: String
    let importo, importo_valuta, quota_altri: Double
    let categoria, sottocategoria, esercente, nome_in_banca, insegna, divisa_il, rimborso_di, derivato_da, visto_il: String?
    let alternative: [[String?]]?, alias: [String]?, righe: [Riga]?
    let tracce: [Traccia], fonti: [String]
    var mese: String { String(data.prefix(7)) }
    /// Nessun negozio dietro: il titolo può essere il nome dell'operazione.
    var senzaNegozio: Bool { tipo == "giroconto" || ["banca", "carta-banca", "implicito", "pagopa", "f24"].contains(mezzo) }
}

private nonisolated struct Attesi: Decodable {
    nonisolated struct Valore: Decodable { let valore, tolleranza: Double }
    nonisolated struct Saldo: Decodable { let valore: Double; let verificabile: Bool? }
    nonisolated struct Mese: Decodable { let entrate, spese, investito: Valore; let completo: Bool }
    nonisolated struct Patrimonio: Decodable { let valore, in_viaggio, tolleranza: Double; let verificabile: Bool }
    nonisolated struct Fisso: Decodable { let nome, stato, conto: String; let ogni_mesi: Int; let importo: Double; let variabile: Bool; let prossimo: String?; let fatti: [String] }
    nonisolated struct Previsione: Decodable {
        nonisolated struct Metro: Decodable { let con_i_dati_visti: Double }
        let giorno: Int, spesa_finale_vera: Double, mese_eccezionale: Bool, metro_di_paragone: Metro
    }
    /// Tra il valore per data contabile e quello per data dell'operazione.
    nonisolated struct MeseScorso: Decodable { let giorno: String; let per_data_operazione, per_data_contabile, in_viaggio, tolleranza: Double; let verificabile: Bool }
    nonisolated struct Controllo: Decodable {
        let quando: String, saldi: [String: Saldo], patrimonio_liquido: Patrimonio, mesi: [String: Mese], pagamenti_fissi: [Fisso], da_riconoscere: [String], previsione: Previsione?
        let patrimonio_a_fine_mese_scorso: MeseScorso?
    }
    let controlli: [Controllo]
}

private nonisolated struct Cambi: Decodable {
    /// Franchi per un euro.
    nonisolated struct Giorno: Decodable { let giorno: String; let cambio: Double }
    let cambi: [Giorno]
}

private nonisolated struct Stampato: Decodable { let negozio, data, ora: String; let totale: Double; let testo: String }

// MARK: - Tutti i server

nonisolated final class ServerFinto: URLProtocol {
    nonisolated(unsafe) static var cartella = URL(fileURLWithPath: "/")
    /// Percorso e chiave della pagina → risposta della banca in questo passo.
    nonisolated(unsafe) fileprivate static var risposte: [String: Passo.Risposta] = [:]
    /// Il file della risposta a POST /sessions.
    nonisolated(unsafe) static var sessione = ""
    nonisolated(unsafe) fileprivate static var cambi: [Cambi.Giorno] = []
    nonisolated(unsafe) static var oggi = ""
    /// Richieste di movimenti di questo passo, e quelle a cui la banca vera non avrebbe saputo rispondere.
    nonisolated(unsafe) static var movimenti = 0
    nonisolated(unsafe) static var impreviste: [String] = []

    fileprivate static func prepara(_ r: [Passo.Risposta]) {
        risposte = Dictionary(r.map { ($0.percorso + "#" + ($0.continuation_key ?? ""), $0) }) { a, _ in a }
        movimenti = 0
    }

    private static func rispondi(_ r: URLRequest) -> (Int, Data) {
        let c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!, q = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
        func file(_ nome: String) -> Data { try! Data(contentsOf: cartella.appending(path: nome)) }
        switch c.host {
        case "1.1.1.1": return (200, Data("ip=203.0.113.7\n".utf8))
        case "api.frankfurter.dev":
            let giorni = c.path.split(separator: "/").last!.components(separatedBy: "..")
            // un franco in euro con quattro decimali, come il servizio vero; di domani non si sa niente
            let righe = cambi.filter { $0.giorno >= giorni[0] && $0.giorno <= min(giorni[1], oggi) }.map { "\"\($0.giorno)\":{\"EUR\":\((10_000 / $0.cambio).rounded() / 10_000)}" }
            return q["base"] == "CHF" ? (200, Data("{\"rates\":{\(righe.joined(separator: ","))}}".utf8)) : (404, Data())
        case "api.enablebanking.com":
            if c.path == "/sessions" { return (200, file(sessione)) }
            if c.path.hasPrefix("/sessions/") { return (200, Data("{\"status\":\"\(risposte.values.contains { $0.http == 401 } ? "EXPIRED" : "AUTHORIZED")\"}".utf8)) }
            if c.path.hasSuffix("transactions") { movimenti += 1 }
            guard let v = risposte[c.path + "#" + (q["continuation_key"] ?? "")] else {
                impreviste.append("\(oggi) \(c.path) \(q)")
                return (503, Data("{\"error\":\"ASPSP_ERROR\"}".utf8))
            }
            let dati = file(v.file)
            guard v.http == 200, let dal = q["date_from"], dal > v.date_from ?? dal, var o = try! JSONSerialization.jsonObject(with: dati) as? [String: Any] else { return (v.http, dati) }
            // l'app chiede meno giorni di quanti ne copre la risposta: i più vecchi una banca non li manderebbe
            o["transactions"] = (o["transactions"] as! [[String: Any]]).filter { ($0["booking_date"] as? String ?? dal) >= dal }
            return (200, try! JSONSerialization.data(withJSONObject: o))
        default: return (404, Data())
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (stato, dati) = Self.rispondi(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: stato, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: dati)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

// MARK: - La vita

private final class Vita {
    typealias Orologio = @convention(c) (Double) -> Void
    /// false: i passi «notifica» si saltano, e ciò che dicono solo loro si toglie dai numeri attesi.
    static let conNotifiche = true

    private let orologio: Orologio, cartella: URL
    private let passi: [Passo], fatti: [Fatto], perId: [String: Fatto], controlli: [Attesi.Controllo]
    /// Quando l'utente fotografa lo scontrino di un fatto, e con che cosa dice di aver pagato.
    private var fotografato: [String: (quando: String, conto: String?)] = [:]
    private var ctx: ModelContext!
    /// "alfa" → il conto dell'app.
    private var conti: [String: Conto] = [:]
    private var nomi: [String: String] = [:], carteWallet: [String: String] = [:]
    /// Spese divise dall'utente che nell'app non ci sono ancora (le direbbe solo una notifica): si dividono appena arrivano.
    private var daDividere: [Passo] = []

    init(_ cartella: URL, orologio: @escaping Orologio) throws {
        nonisolated struct Passi: Decodable { let passi: [Passo] }
        nonisolated struct Verita: Decodable { let fatti: [Fatto] }
        func leggi<T: Decodable>(_ nome: String, _ tipo: T.Type) throws -> T { try JSONDecoder().decode(tipo, from: Data(contentsOf: cartella.appending(path: nome))) }
        self.cartella = cartella
        self.orologio = orologio
        passi = try leggi("passi.json", Passi.self).passi
        fatti = try leggi("verita.json", Verita.self).fatti
        controlli = try leggi("attesi.json", Attesi.self).controlli
        perId = Dictionary(uniqueKeysWithValues: fatti.map { ($0.id, $0) })
        ServerFinto.cartella = cartella
        ServerFinto.cambi = try leggi("cambi.json", Cambi.self).cambi
        let foto = Dictionary(passi.filter { $0.tipo == "scontrino" }.map { ("scontrino:" + $0.file!, ($0.quando, $0.conto)) }) { a, _ in a }
        for f in fatti { fotografato[f.id] = f.fonti.lazy.compactMap { foto[$0] }.first }
    }

    func vivi() async throws {
        UserDefaults.standard.set("Europe/Rome", forKey: "fusoConti")   // le ore dei passi sono italiane
        URLSession.serverFinto = ServerFinto.self
        Portachiavi.finto = [:]
        CredenzialiEnableBanking.applicationId = UUID().uuidString
        CredenzialiEnableBanking.chiavePrivata = Self.chiaveFinta()
        EnableBanking.pausa = .zero
        ctx = try Persistenza.apri().mainContext
        verificaIlMetro()

        for (i, p) in passi.enumerated() {
            orologio(0)
            orologio(Self.istante(p.quando).timeIntervalSince(Date()))
            ServerFinto.oggi = String(p.quando.prefix(10))
            switch p.tipo {
            case "installa":
                await Avvio.esegui()
                if case .elenco(let e)? = p.conti {
                    nomi = Dictionary(uniqueKeysWithValues: e.map { ($0.id, $0.nome) })
                    carteWallet = Dictionary(uniqueKeysWithValues: e.flatMap { c in (c.nomi_wallet ?? []).map { ($0, c.id) } })
                }
                conti["contanti"] = DatiIniziali.contoContanti(in: ctx)
                Contanti.conta(p.contanti!, in: ctx)
            case "collega_banca", "rinnova_consenso":
                ServerFinto.prepara(passi[i...].first { $0.tipo == "sincronizza" }!.risposte!)   // se manca la valuta di un conto l'app chiede subito il saldo
                try await collega(p)
            case "sincronizza": await sincronizza(p, appenaCollegata: passi[i - 1].banca != nil)
            case "importa_estratto": await importa(p)
            case "scontrino": try scontrino(p)
            case "correggi": correggi(p)
            case "divisa": daDividere.append(p); dividi()
            case "notifica": if Self.conNotifiche { try await notifica(p) } else { saltate += 1 }
            case "controlla": await controlla(controlli[p.attesi!])
            default: fatalError("passo sconosciuto: \(p.tipo)")
            }
        }
        await concludi()
    }

    private static func istante(_ s: String) -> Date { formatoData("yyyy-MM-dd'T'HH:mm:ss").date(from: s)! }

    private static func chiaveFinta() -> String {
        let chiave = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2_048] as CFDictionary, nil)!
        return "-----BEGIN RSA PRIVATE KEY-----\n" + (SecKeyCopyExternalRepresentation(chiave, nil)! as Data).base64EncodedString() + "\n-----END RSA PRIVATE KEY-----"
    }

    private func tutti<T: PersistentModel>(_ tipo: T.Type) -> [T] { try! ctx.fetch(FetchDescriptor<T>()) }

    // MARK: I passi

    /// Come `BancheView`: al primo collegamento i conti nascono e l'utente dà loro un nome, al rinnovo l'app deve riconoscerli da sola.
    private func collega(_ p: Passo) async throws {
        guard case .uid(let giusti)? = p.conti else { return }
        ServerFinto.sessione = p.sessione!
        let rinnovata = p.tipo == "rinnova_consenso" ? tutti(ConnessioneBanca.self).first { $0.banca == p.banca } : nil
        let sessione = try await EnableBanking.creaSessione(codice: "finto"), valute = await Collegamento.valuteMancanti(sessione)
        let proposta = Collegamento.proponi(sessione, banca: p.banca!, rinnovata: rinnovata, conti: tutti(Conto.self))
        if rinnovata != nil {
            let trovati = proposta.certa && giusti.allSatisfy { uid, id in proposta.scelte[uid] == .conto(conti[id]!.persistentModelID) }
            conta("rinnovi in cui l'app riconosce i conti da sola", trovati)
            if !trovati { nota("rinnovo di \(p.banca!): conti non riconosciuti") }
        }
        let chiuse = Collegamento.salva(sessione, banca: p.banca!, paese: "IT", scadenza: sessione.access!.valid_until.flatMap(EnableBanking.dataOra(da:))!, scelte: proposta.scelte,
                                        valute: valute, rinnovata: rinnovata, in: ctx)
        for id in chiuse { try await EnableBanking.eliminaSessione(id) }
        for c in tutti(Conto.self) {
            guard let id = c.ebAccountUid.flatMap({ giusti[$0] }), conti[id] == nil else { continue }
            conti[id] = c
            Conti.rinomina(c, nomi[id]!)
        }
    }

    private func sincronizza(_ p: Passo, appenaCollegata: Bool) async {
        ServerFinto.prepara(p.risposte!)
        let durata = await ContinuousClock().measure {
            if !appenaCollegata { await Avvio.esegui() }
            // subito dopo un collegamento, o "Aggiorna adesso" se l'ultima lettura è di pochi minuti prima
            if ServerFinto.movimenti == 0 { await Sincronizzazione.sincronizzaOra(in: ctx) }
        }
        tempi.append(durata)
        dividi()
    }

    /// Come `ImportaEstrattoView`: la prima volta l'utente dice che è una carta e le dà un nome, poi l'app la riconosce.
    private func importa(_ p: Passo) async {
        let url = cartella.appending(path: p.file!), nome = url.deletingPathExtension().lastPathComponent
        let testo = ParserEstratto.decodifica(try! Data(contentsOf: url)), separatore = ParserEstratto.separatore(di: testo), tabella = ParserEstratto.righeCSV(testo, separatore: separatore)
        var letto = ImportEstratto.leggi(tabella, colonne: ParserEstratto.proponiMappatura(righe: tabella, separatore: separatore), nomeFile: nome)
        if let profilo = ImportEstratto.profilo(letto.firma, in: ctx), profilo.ultimaImportazione != nil { letto = ImportEstratto.leggi(tabella, colonne: .init(profilo), nomeFile: nome) }
        let proposto = ImportEstratto.conto(per: letto, in: ctx)
        conta(conti["carta"] == nil ? "estratti: capisce che è una carta" : "estratti: riconosce la carta", conti["carta"].map { $0 === proposto.conto } ?? (proposto.conto.tipo == .carta))
        let carta = conti["carta"] ?? proposto.conto
        if conti["carta"] == nil { (carta.nome, carta.tipo, conti["carta"]) = (nomi["carta"]!, .carta, carta) }
        let voci = ImportEstratto.voci(letto, su: carta, in: ctx)
        conta("estratti: i saldi stampati tornano", ImportEstratto.differenza(letto, voci) == 0)
        guard voci.contains(where: \.inclusa) else { return }   // il pulsante è spento
        ImportEstratto.importa(letto, voci, su: carta, in: ctx)
        await Contabilita.applicaCambiStorici(in: ctx)
        await Automatismi.esegui(in: ctx)
        Contabilita.aggiornaSnapshot(in: ctx)
        try! ctx.save()
        dividi()
    }

    /// Da `CodaScontrini.chiudi` in poi: il testo c'è già. Se l'app ha un dubbio l'utente controlla e salva ciò che c'è stampato.
    private func scontrino(_ p: Passo) throws {
        let vero = try JSONDecoder().decode(Stampato.self, from: Data(contentsOf: cartella.appending(path: p.file!)))
        let s = Scontrino(negozio: "", data: Date(), totale: 0)
        (s.testoOCR, s.statoRaw) = (vero.testo, Scontrino.daLeggere)
        ctx.insert(s)
        SalvataggioScansione.salva(ScontrinoInRevisione(ParserScontrino.analizza(s.testoOCR), di: s, in: ctx), in: s, daUtente: false, context: ctx)
        conta("scontrini salvati senza chiedere niente", s.statoRaw == "")
        if s.statoRaw != "" {
            var r = ScontrinoInRevisione.rivedi(s, in: ctx)
            nota("scontrino di \(vero.negozio) \(vero.data): l'app chiede \(r.dubbi)")
            (r.totale, r.data, r.inContanti) = (vero.totale, Self.istante("\(vero.data)T\(vero.ora):00"), p.conto == "contanti")
            if r.negozio.isEmpty { r.negozio = vero.negozio }
            SalvataggioScansione.salva(r, in: s, daUtente: true, context: ctx)
        }
        // la carta usata, dal dettaglio del movimento: l'utente può sbagliarsi, o non dirlo. Se l'ha già detta Wallet non tocca niente
        if let m = s.movimento, m.idEsterno == nil, m.origine != .applePay, let c = p.conto, c != "contanti" { m.conto = conti[c] }
        try ctx.save()
    }

    /// Come `RegistraPagamento` e `RegistraNotifica`: la busta si chiude anche a telefono bloccato e si legge aprendo l'app. Nel comando per la
    /// notifica l'utente ha scritto di che carta è; se l'app non sa di quale conto sia una carta lo chiede.
    private func notifica(_ p: Passo) async throws {
        let c = p.campi ?? [:]
        try Casella.deposita(PagamentoGrezzo(fonte: p.testo == nil ? .wallet : .notifica, importo: c["importo"].flatMap(leggiNumero), valuta: p.testo == nil ? "EUR" : nil,
                                             esercente: c["esercente"], carta: c["carta"] ?? (p.testo!.hasPrefix("Gamma") ? "Gamma Card" : "Banca Alfa Debit"), testo: p.testo))
        await Pagamenti.leggi(in: ctx)
        for x in Pagamenti.carteDaAssegnare(in: ctx) {
            nota("chiede di quale conto è la carta \(x.nome)")
            if let mio = carteWallet[x.nome].flatMap({ conti[$0] }) { Pagamenti.assegna(x.nome, a: mio, in: ctx) }
        }
        try ctx.save()
        dividi()
    }

    private func trova(_ r: Passo.Riferimento) -> Movimento? {
        let giorno = EnableBanking.giorno(da: r.data)!
        func distanza(_ m: Movimento) -> Int { abs(Abbinamento.giorni(da: m.data, a: giorno)) }
        return conti[r.conto]?.movimenti.filter { Impronta($0).centesimi == Int((r.importo * 100).rounded()) && distanza($0) <= 3 }.min { distanza($0) < distanza($1) }
    }

    /// Come `MovimentoEditorView`, con la correzione che vale per tutto l'esercente.
    private func correggi(_ p: Passo) {
        guard let m = trova(p.movimento!) else { return nota("correzione \(p.nome!): il movimento non c'è") }
        let scelta = Correzioni.Scelta(titolo: p.nome!, tipo: .spesa, categoria: Classificatore.categoria(nome: p.categoria!, in: ctx), sottocategoria: p.sottocategoria!)
        let stessi = Correzioni.movimenti(di: m.titolo, in: ctx)
        Correzioni.applica(scelta, soloA: m)
        if m.fonte == .utente { m.fonte = .regola }
        Correzioni.applica(scelta, a: stessi, in: ctx)
        Abbinamento.sistema(m, in: ctx)
        try! ctx.save()
    }

    /// Come `DividiSpesaView`.
    private func dividi() {
        daDividere.removeAll { p in
            guard let m = trova(p.movimento!) else { return false }
            Rimborsi.dividi(m, quotaAltri: p.quota_altri)
            try! ctx.save()
            Rimborsi.abbina(in: ctx, dal: m.data)
            return true
        }
    }

    // MARK: Che cosa può sapere l'app

    private struct Somme {
        var entrate = 0.0, spese = 0.0, investito = 0.0
        static func += (a: inout Somme, b: Somme) { a.entrate += b.entrate; a.spese += b.spese; a.investito += b.investito }
        static func - (a: Somme, b: Somme) -> Somme { Somme(entrate: a.entrate - b.entrate, spese: a.spese - b.spese, investito: a.investito - b.investito) }
        var voci: [(nome: String, valore: Double)] { [("entrate", entrate), ("spese", spese), ("investito", investito)] }
    }

    /// Le righe della banca o dell'estratto arrivate fin qui.
    private func arrivate(_ f: Fatto, _ t: String) -> [Fatto.Traccia] { f.tracce.filter { ($0.letta ?? "~") <= t } }
    private func detto(_ f: Fatto, _ t: String) -> Bool { !arrivate(f, t).isEmpty || (fotografato[f.id]?.quando ?? "~") <= t || (f.derivato_da != nil && f.visto_il! <= t) }
    private func visibile(_ f: Fatto, _ t: String, conNotifiche: Bool = Vita.conNotifiche) -> Bool { conNotifiche ? (f.visto_il ?? "~") <= t : detto(f, t) }

    /// Quanto deve pesare un fatto nel suo mese. Di una cena divisa conta la propria parte, e chi la ridà non è un'entrata.
    private func giusto(_ f: Fatto, _ t: String, conNotifiche: Bool = Vita.conNotifiche) -> Somme {
        func divisa(_ x: Fatto) -> Bool { (x.divisa_il ?? "~") <= t && visibile(x, t, conNotifiche: conNotifiche) }
        return switch f.tipo {
        case "spesa": Somme(spese: -f.importo - (divisa(f) ? f.quota_altri : 0))
        case "entrata": Somme(entrate: f.rimborso_di.map { divisa(perId[$0]!) } == true ? 0 : f.importo)
        case "investimento": Somme(investito: -f.importo)
        default: Somme()
        }
    }

    /// Prima di giudicare l'app: contando anche le notifiche, i fatti danno proprio i numeri di `attesi.json`.
    private func verificaIlMetro() {
        for c in controlli {
            for (mese, a) in c.mesi {
                var s = Somme()
                for f in fatti where f.mese == mese && visibile(f, c.quando, conNotifiche: true) { s += giusto(f, c.quando, conNotifiche: true) }
                precondition(abs(s.entrate - a.entrate.valore) < 0.005 && abs(s.spese - a.spese.valore) < 0.005 && abs(s.investito - a.investito.valore) < 0.005, "\(c.quando) \(mese): \(s) invece di \(a)")
            }
        }
    }

    // MARK: A ogni fatto il suo movimento

    private static let deduzioni = ["senza-scontrino:", "conta-contanti:"]
    /// Contanti che l'app suppone spesi perché manca lo scontrino: la verità del banco non li conosce, si guardano a parte.
    private func dedotto(_ m: Movimento) -> Bool { Self.deduzioni.contains { (m.idEsterno ?? "").hasPrefix($0) } }

    private struct Abbinati {
        var di: [String: [Movimento]] = [:]
        var fatto: [PersistentIdentifier: Fatto] = [:]
        var persi: [Fatto] = [], inPiu: [Movimento] = []
    }

    private func parole(_ f: Fatto) -> Set<String> { Classificatore.parole(([f.esercente, f.nome_in_banca, f.insegna].compactMap { $0 } + (f.alias ?? [])).joined(separator: " ")) }

    private func abbina(_ movimenti: [Movimento], _ t: String) -> Abbinati {
        struct Chiave: Hashable { var conto: String, giorno, centesimi: Int }
        let nomeConto = Dictionary(uniqueKeysWithValues: conti.map { ($0.value.persistentModelID, $0.key) })
        func giorno(_ s: String) -> Date { EnableBanking.giorno(da: s)! }
        func chiave(_ conto: String, _ g: String, _ importo: Double) -> Chiave { let i = Impronta(riferimento: nil, giorno: giorno(g), importo: importo, testo: ""); return Chiave(conto: conto, giorno: i.giorno, centesimi: i.centesimi) }
        var a = Abbinati(), liberi: [Chiave: [Movimento]] = [:], cercati: [Chiave: [Fatto]] = [:]
        for m in movimenti where !dedotto(m) && !Abbinamento.creataDallApp(m) {
            let i = Impronta(m), id = m.idEsterno ?? ""
            // uno scontrino che nessuna banca ha ancora confermato può stare su un conto sbagliato
            liberi[Chiave(conto: id.isEmpty ? "scontrino" : id.hasPrefix(Abbinamento.prefissoCambio) ? "cambio" : m.conto.flatMap { nomeConto[$0.persistentModelID] } ?? "", giorno: i.giorno, centesimi: i.centesimi), default: []].append(m)
        }
        for f in fatti where visibile(f, t) {
            let righe = arrivate(f, t)
            for r in righe { cercati[chiave(r.conto, r.contabile ?? r.operazione, r.importo), default: []].append(f) }
            if f.derivato_da != nil { cercati[chiave("cambio", f.data, f.importo), default: []].append(f) }
            else if righe.isEmpty { cercati[chiave("scontrino", f.data, f.importo_valuta), default: []].append(f) }
        }
        func unisci(_ f: Fatto, _ m: Movimento) { a.di[f.id, default: []].append(m); a.fatto[m.persistentModelID] = f }
        for (k, veri) in cercati {
            // due caffè uguali: conta il numero; se i negozi sono due, il nome
            var restano = veri, candidati = liberi[k] ?? []
            while !restano.isEmpty, !candidati.isEmpty {
                let punti = restano.indices.flatMap { i in candidati.indices.map { j in (i, j, parole(restano[i]).intersection(Classificatore.parole(candidati[j].titolo + " " + candidati[j].descrizioneOriginale)).count) } }
                let (i, j, _) = punti.max { $0.2 < $1.2 }!
                unisci(restano.remove(at: i), candidati.remove(at: j))
            }
            (cercati[k], liberi[k]) = (restano, candidati)
        }
        // un giorno o due di differenza, o pochi centesimi per il cambio
        for (k, veri) in cercati {
            for f in veri {
                let vicino = liberi.filter { v in !v.value.isEmpty && v.key.conto == k.conto && abs(v.key.giorno - k.giorno) <= 3 && abs(v.key.centesimi - k.centesimi) <= (k.conto == "cambio" ? 200 : 0) }
                    .min { abs($0.key.giorno - k.giorno) < abs($1.key.giorno - k.giorno) }?.key
                if let vicino { unisci(f, liberi[vicino]!.removeFirst()) } else { a.persi.append(f) }
            }
        }
        a.inPiu = liberi.values.flatMap { $0 }.sorted { $0.data < $1.data }
        a.persi.sort { $0.id < $1.id }
        return a
    }

    // MARK: Il controllo

    private func controlla(_ c: Attesi.Controllo) async {
        let t = c.quando
        titolo = Self.istante(t).formatted(Date.stile.day().month(.wide).year())
        rispondiAlleProposte(t)
        let movimenti = tutti(Movimento.self), a = abbina(movimenti, t)
        func mese(_ m: Movimento) -> String { String(EnableBanking.giornoISO(m.data).prefix(7)) }
        func pesa(_ m: [Movimento]) -> Somme { let x = Contabilita.totali(m); return Somme(entrate: x.entrate, spese: x.spese, investito: x.investito) }

        // doppioni e movimenti persi
        for f in a.persi { errore("movimenti persi", "manca \(descrivi(f))", f.id) }
        for m in a.inPiu { errore("doppioni o inventati", "in più: \(descrivi(m))", m.idEsterno ?? descrivi(m)) }
        // un giroconto non conta mai come entrata o spesa, e ciò che conta non è un giroconto
        for f in fatti {
            let pesa = giusto(f, t).voci.contains { $0.valore != 0 }
            for m in a.di[f.id] ?? [] where pesa != (m.tipo != .giroconto) {
                errore(pesa ? "spese o entrate credute giroconti" : "giroconti contati come spese o entrate", "\(descrivi(f)) → \(descrivi(m))", f.id)
            }
        }

        // entrate, spese, investito di ogni mese
        for (chiave, atteso) in c.mesi.sorted(by: { $0.key < $1.key }) {
            let suoi = movimenti.filter { mese($0) == chiave && !dedotto($0) }
            var vero = Somme()
            for f in fatti where f.mese == chiave && visibile(f, t) { vero += giusto(f, t) }
            let app = pesa(suoi), scarto = app - vero
            for ((nome, d), tolleranza) in zip(scarto.voci, [0, atteso.spese.tolleranza, 0]) { conta("\(nome) del mese", abs(d) < tolleranza + 0.005) }
            guard abs(scarto.entrate) > 0.005 || abs(scarto.spese) > atteso.spese.tolleranza + 0.005 || abs(scarto.investito) > 0.005 else { continue }
            nota("\(chiave): " + zip(app.voci, vero.voci).map { "\($0.nome) \($0.valore.centesimi)" + (abs($0.valore - $1.valore) > 0.005 ? " invece di \($1.valore.centesimi)" : "") }.joined(separator: ", "))
            // chi spiega la differenza: ogni fatto con ciò che l'app ne ha fatto, in quel mese
            let coinvolti = Set(suoi.compactMap { a.fatto[$0.persistentModelID]?.id }).union(fatti.filter { $0.mese == chiave && visibile($0, t) }.map(\.id))
            let righe = coinvolti.map { id -> (Double, String) in
                let f = perId[id]!, suoi = (a.di[id] ?? []).filter { mese($0) == chiave }
                let d = pesa(suoi) - (f.mese == chiave ? giusto(f, t) : Somme()), peso = abs(d.entrate) + abs(d.spese) + abs(d.investito)
                return (f.valuta == "CHF" && peso < abs(f.importo) * 0.02 ? 0 : peso, "\(descrivi(f)) → \(suoi.isEmpty ? "niente in questo mese" : suoi.map(descrivi).joined(separator: " + "))")
            } + suoi.filter { a.fatto[$0.persistentModelID] == nil && !Abbinamento.creataDallApp($0) }.map { (abs($0.impatto), "in più: " + descrivi($0)) }
            for (d, r) in righe.filter({ $0.0 > 0.005 }).sorted(by: { $0.0 > $1.0 }).prefix(12) { nota("     \(d.centesimi)  \(r)") }
        }

        // saldi. Dalla carta si toglie ciò che solo una notifica direbbe: l'acquisto, o che lo scontrino era stato pagato con la carta
        let daNotifiche = Self.conNotifiche ? [] : fatti.filter { f in
            f.conto == "carta" && (f.visto_il ?? "~") <= t && arrivate(f, t).isEmpty && f.fonti.contains { $0.hasPrefix("notifica") } && !(detto(f, t) && fotografato[f.id]!.conto == "carta")
        }
        let soloNotificati = daNotifiche.reduce(0) { $0 + $1.importo }
        let supposti = movimenti.filter(dedotto).reduce(0) { $0 + $1.importo }
        for (id, s) in c.saldi.sorted(by: { $0.key < $1.key }) where s.verificabile != false {
            let giusto = s.valore - (id == "carta" ? soloNotificati : 0), app = Contabilita.saldoInValuta(conti[id]!) - (id == "contanti" ? supposti : 0)
            conta("saldo \(id)", abs(app - giusto) < 0.005)
            if abs(app - giusto) >= 0.005 { nota("saldo \(nomi[id]!): \(app.centesimi) invece di \(giusto.centesimi) (\((app - giusto).centesimi))") }
        }
        if c.patrimonio_liquido.verificabile {
            let p = c.patrimonio_liquido, app = Contabilita.liquidita(in: ctx) - supposti, giusto = p.valore - soloNotificati
            let ok = [0, p.in_viaggio].contains { abs(app - giusto - $0) <= p.tolleranza + 0.005 }
            conta("patrimonio", ok)
            if !ok { nota("patrimonio: \(app.centesimi) invece di \(giusto.centesimi)") }
        }
        if let p = c.patrimonio_a_fine_mese_scorso, p.verificabile {
            let mese = EnableBanking.giorno(da: p.giorno)!.inizioMese, dedotti = movimenti.filter { dedotto($0) && $0.data < mese.inizioMeseSuccessivo }.reduce(0) { $0 + $1.importo }
            let app = Contabilita.liquidita(aFine: [mese], in: ctx)[0] - dedotti + daNotifiche.filter { $0.data <= p.giorno }.reduce(0) { $0 + $1.importo }, estremi = [p.per_data_contabile, p.per_data_operazione].sorted()
            let ok = [0, p.in_viaggio].contains { app - $0 >= estremi[0] - p.tolleranza && app - $0 <= estremi[1] + p.tolleranza }
            conta("patrimonio alla fine del mese scorso", ok)
            if !ok { nota("patrimonio al \(p.giorno): \(app.centesimi) invece di \(estremi)") }
        }
        for a in await Avvisi.attuali(in: ctx) where gia.insert("avviso" + a.id).inserted { nota("avviso: \(a.testo)") }
        // l'app sa quando un mese non è ancora completo?
        for (chiave, atteso) in c.mesi {
            let r = await RiepilogoMese(EnableBanking.giorno(da: chiave + "-01")!, in: ctx)
            conta("dice se il mese è completo", r.mancanti.isEmpty == atteso.completo)
            if r.mancanti.isEmpty != atteso.completo { nota("\(chiave): \(atteso.completo ? "è completo, ma l'app dice che manca \(r.mancanti.map(\.testo))" : "non è completo e l'app non lo dice")") }
        }
        fissi(c, a)
        prevedi(c)
        nomiECategorie(c, a, ultimo: c.quando == controlli.last!.quando)
        if stampato != titolo { nota("tutto torna") }
    }

    /// L'utente dice sì alle proposte giuste e no alle altre; ciò che l'app non ha né collegato né proposto lo collega a mano.
    private func rispondiAlleProposte(_ t: String) {
        let a = abbina(tutti(Movimento.self), t)
        let proposte = Rimborsi.proposte(in: ctx)
        for f in fatti {
            guard let entrata = a.di[f.id]?.first, entrata.importo > 0 else { continue }
            let spesa = f.rimborso_di.flatMap { id in (perId[id]!.divisa_il ?? "~") <= t ? a.di[id]?.first : nil }
            if let gia = entrata.rimborsoDi {
                if gia !== spesa { errore("rimborsi collegati alla spesa sbagliata", "\(descrivi(f)) → \(descrivi(gia))", f.id); Rimborsi.scollega(entrata) }
                else if collegati.insert(f.id).inserted { conta("rimborsi collegati da soli", true) }
            }
            let proposta = proposte.first { $0.entrata === entrata }
            if let spesa, entrata.rimborsoDi !== spesa {
                collegati.insert(f.id)
                conta("rimborsi collegati da soli", false)
                conta("rimborsi da confermare: proposta giusta", proposta?.spese.contains { $0 === spesa } == true)
                nota("rimborso \(descrivi(f)): \(proposta == nil ? "non proposto" : proposta!.spese.contains { $0 === spesa } ? "proposto" : "proposto per un'altra spesa")")
                Rimborsi.collega(entrata, a: spesa)
            } else if proposta != nil, f.rimborso_di == nil {
                nota("chiede se è un rimborso: \(descrivi(f))")
                Consigli.nascondi(Rimborsi.idProposta(entrata))
            }
        }
        try! ctx.save()
    }
    private var collegati: Set<String> = []

    // MARK: Pagamenti fissi e previsione

    private func fissi(_ c: Attesi.Controllo, _ a: Abbinati) {
        let attive = tutti(Ricorrenza.self).filter { $0.attiva && !$0.ignorata }
        func di(_ r: Ricorrenza) -> Set<String> { Set(r.movimenti.compactMap { a.fatto[$0.persistentModelID]?.id }) }
        let insiemi = attive.map(di), coperture = Contabilita.coperture(in: ctx)
        for f in c.pagamenti_fissi where f.stato != "può esserci" {
            let suoi = attive.indices.filter { !insiemi[$0].isDisjoint(with: f.fatti) }.map { attive[$0] }
            if f.stato != "deve esserci" {
                // un mese può saltare: finito lo è dopo due e la tolleranza (`Ricorrenti.attesa`), e fino ad allora può restare nell'elenco
                let suoi = suoi.filter { r in Abbinamento.giorni(da: r.movimenti.map(\.data).max() ?? .distantPast, a: Date()) > max(r.ogniMesi, 1) * 31 * 2 + 14 }
                conta("pagamenti finiti tolti", suoi.isEmpty)
                if !suoi.isEmpty { nota("pagamento fisso finito e ancora nell'elenco: \(f.nome)") }
                continue
            }
            conta("pagamenti fissi trovati", !suoi.isEmpty)
            guard let r = suoi.max(by: { di($0).intersection(f.fatti).count < di($1).intersection(f.fatti).count }) else {
                nota("pagamento fisso non trovato: \(f.nome) \(f.importo) ogni \(f.ogni_mesi) mesi, visti \(f.fatti.count)")
                continue
            }
            let importo = f.variabile || abs(abs(r.importo) - f.importo) < 0.005, cadenza = r.ogniMesi == f.ogni_mesi
            conta("importo e cadenza dei pagamenti fissi", importo && cadenza)
            if !importo || !cadenza { nota("pagamento fisso \(f.nome): \(r.importo) ogni \(r.ogniMesi) mesi invece di \(f.importo) ogni \(f.ogni_mesi)") }
            // vale anche la scadenza passata che i dati di quel conto non coprono ancora
            let prossimo = Ricorrenti.prossimaData(r), vero = EnableBanking.giorno(da: f.prossimo!)!
            let ok = (0...2).contains { n in abs(Abbinamento.giorni(da: prossimo, a: vero.aggiungendo(mesi: -n * f.ogni_mesi))) <= 4 && (n == 0 || r.conto.flatMap { coperture[$0.persistentModelID]?.al }.map { $0 < prossimo.aggiungendo(giorni: 4) } ?? false) }
            conta("data del prossimo pagamento", ok)
            if !ok { nota("pagamento fisso \(f.nome): prossimo \(prossimo.breve) invece di \(vero.breve)") }
        }
        let previsti = Set(c.pagamenti_fissi.filter { $0.stato != "non deve più esserci" }.flatMap(\.fatti))
        // un negozio di tutti i giorni non è un contratto; una donazione ogni dicembre, tutto ciò che si paga lì, può esserlo
        for (r, suoi) in zip(attive, insiemi) where suoi.isDisjoint(with: previsti) && fatti.contains(where: { f in !suoi.contains(f.id) && suoi.contains { perId[$0]!.esercente == f.esercente } }) {
            errore("pagamenti fissi inventati", "\(r.nome) \(r.importo) ogni \(r.ogniMesi) mesi, \(r.categoria?.nome ?? "—") › \(r.sottocategoria) (\(suoi.sorted().joined(separator: ", ")))", r.nome)
        }
    }

    private func prevedi(_ c: Attesi.Controllo) {
        guard let p = c.previsione else { return }
        let e = Previsione.calcola(in: ctx), errore = e.spesePreviste / p.spesa_finale_vera - 1, metro = p.metro_di_paragone.con_i_dati_visti / p.spesa_finale_vera - 1
        nota("previsione: \(e.spesePreviste.euroTondo) contro \(p.spesa_finale_vera.euroTondo) (\(errore.percentoConSegno); la formula semplice \(metro.percentoConSegno))\(p.mese_eccezionale ? ", mese eccezionale" : "")"
             + ", cioè \(e.speso.euroTondo) spesi, \(e.stimaNonVista.euroTondo) non ancora visti, \(e.fisseAttese.euroTondo) di pagamenti fissi, \(e.variabile.euroTondo) di tutti i giorni")
        if !p.mese_eccezionale { previsioni[p.giorno, default: []].append((abs(errore), abs(metro))) }
    }
    private var previsioni: [Int: [(app: Double, metro: Double)]] = [:]

    // MARK: Nomi e categorie

    private static let forme: Set<String> = ["srl", "srls", "spa", "snc", "sas", "sa", "di", "c", "e", "s", "r", "l", "p", "a"]

    private func nomiECategorie(_ c: Attesi.Controllo, _ a: Abbinati, ultimo: Bool) {
        func pulite(_ s: String) -> Set<String> { Classificatore.parole(s).subtracting(Self.forme) }
        let ignoti = Set(c.da_riconoscere)
        /// Il negozio che ha cambiato insegna è un altro finché l'utente non dice che è lo stesso.
        func negozio(_ f: Fatto) -> String { f.insegna.map { i in passi.contains { $0.tipo == "correggi" && $0.nome == f.esercente && $0.quando <= c.quando } ? f.esercente! : i } ?? f.esercente! }
        var perTitolo: [String: [String: Int]] = [:], perNegozio: [String: [String: Int]] = [:]
        var visti: [(f: Fatto, m: Movimento)] = []
        for f in fatti where f.tipo != "giroconto" {
            guard let m = a.di[f.id]?.first else { continue }
            visti.append((f, m))
            guard !f.senzaNegozio else { continue }
            perTitolo[m.titolo, default: [:]][negozio(f), default: 0] += 1
            perNegozio[negozio(f), default: [:]][m.titolo, default: 0] += 1
        }
        var sbagliati: [String: (volte: Int, id: String)] = [:]
        var inPiu = 0
        for (f, m) in visti {
            let ignoto = ignoti.contains(f.id)
            if m.daRiconoscere, !ignoto { inPiu += 1; errore("da riconoscere, e si poteva capire", "\(descrivi(f)) → \(descrivi(m))", m.titolo) }
            // per chi nessuno capirebbe va bene «Altro»
            let buone = [[f.categoria, f.sottocategoria]] + (f.alternative ?? [])
            let categoria = f.tipo == "investimento" ? m.tipo == .investimento : m.rimborsoDi != nil || (ignoto && m.daRiconoscere) || buone.contains { DatiIniziali.è(m.categoria, $0[0] ?? "") }
            let sotto = f.tipo == "investimento" || m.rimborsoDi != nil || (ignoto && m.daRiconoscere) || buone.contains { DatiIniziali.è(m.categoria, $0[0] ?? "") && ($0.count < 2 || ($0[1] ?? "") == m.sottocategoria) }
            func voto(_ nome: String, _ ok: Bool) { if ultimo { conta(nome, ok) } }
            conta("categorie giuste (tutti i controlli)", categoria)
            voto("categorie giuste alla fine", categoria)
            voto("  di cui \(f.difficolta)", categoria)
            voto("sottocategorie giuste alla fine", sotto)
            var nome = true, gruppo = true
            if !f.senzaNegozio, let e = f.esercente {
                let mio = pulite(m.titolo)
                nome = ([e, f.insegna].compactMap { $0 } + (f.alias ?? []) + (ignoto ? [f.nome_in_banca].compactMap { $0 } : [])).contains { let p = pulite($0); return !p.isEmpty && !mio.isEmpty && (p.isSubset(of: mio) || mio.isSubset(of: p)) }
                let suo = negozio(f)
                gruppo = perTitolo[m.titolo]!.max { $0.value < $1.value }!.key == suo && perNegozio[suo]!.max { $0.value < $1.value }!.key == m.titolo
                conta("esercenti giusti (tutti i controlli)", nome && gruppo)
                voto("esercenti giusti alla fine", nome && gruppo)
            }
            if ultimo, !(categoria && sotto && nome && gruppo) {
                let testo = m.descrizioneOriginale.replacing(#/(?i)\s*(?:carta n?\W*\d+ )?(?:del|data operazione|ins:|al) \d\d\/\d\d\/\d+(?: ore \d\d\.\d\d)?|\s*TRN \w+/#, with: "")   // uguale per tutti gli acquisti
                let k = "«\(testo)»\n        l'app: \(m.titolo) · \(m.categoria?.nome ?? "—") › \(m.sottocategoria) [\(m.fonteRaw)]   giusto: \(f.esercente ?? "—") · \(f.categoria ?? f.tipo) › \(f.sottocategoria ?? "")"
                sbagliati[k] = ((sbagliati[k]?.volte ?? 0) + 1, f.id)
            }
        }
        if ultimo { reparti(visti) }
        conta("da riconoscere: non più di quelli giusti (2%)", Double(inPiu) <= 0.02 * Double(visti.count))
        if ultimo { for (k, v) in sbagliati.sorted(by: { ($0.value.volte, $1.key) > ($1.value.volte, $0.key) }) { nomiSbagliati.append("\(v.volte)×  \(k)  (\(v.id))") } }
    }
    private var nomiSbagliati: [String] = []

    /// Ogni riga degli scontrini nel suo reparto.
    private func reparti(_ visti: [(f: Fatto, m: Movimento)]) {
        for (f, m) in visti where m.scontrino != nil {
            guard let righe = f.righe else { continue }   // "REPARTO 1", "PASTO COMPLETO": non sono prodotti
            let quote = Contabilita.quote([m]).filter { $0.riga != nil }.sorted { $0.riga!.ordine < $1.riga!.ordine }
            conta("scontrini con tutte le righe", quote.count == righe.count)
            guard quote.count == righe.count else { nota("scontrino di \(descrivi(f)): \(quote.count) righe invece di \(righe.count)"); continue }
            for (q, r) in zip(quote, righe) {
                let ok = DatiIniziali.è(q.categoria, r.categoria) && q.sottocategoria == r.sottocategoria
                conta("reparti delle righe", ok)
                if !ok { errore("reparti sbagliati", "«\(r.testo)» da \(m.titolo): \(q.categoria?.nome ?? "—") › \(q.sottocategoria), giusto \(r.categoria) › \(r.sottocategoria)", r.testo) }
            }
        }
    }

    // MARK: Il rapporto

    /// Quante volte su cento deve riuscire (le tolleranze del LEGGIMI). Ciò che non è qui deve riuscire sempre.
    private static let soglie = ["categorie giuste alla fine": 0.95, "categorie giuste (tutti i controlli)": 0.95, "  di cui facile": 0.99, "  di cui media": 0.93, "  di cui difficile": 0.8,
                                 "sottocategorie giuste alla fine": 0.92, "esercenti giusti alla fine": 0.95, "esercenti giusti (tutti i controlli)": 0.95, "reparti delle righe": 0.85]

    private var titolo = "Prima del primo controllo", stampato = "", saltate = 0
    private var gia: Set<String> = [], errori: [String: Int] = [:]
    private var conteggi: [(nome: String, giusti: Int, tutti: Int)] = []
    private var tempi: [Duration] = []

    private func nota(_ s: String) {
        if stampato != titolo { print("\n── \(titolo)"); stampato = titolo }
        print("   " + s)
    }
    private func conta(_ nome: String, _ giusto: Bool) {
        let i = conteggi.firstIndex { $0.nome == nome } ?? { conteggi.append((nome, 0, 0)); return conteggi.count - 1 }()
        conteggi[i].tutti += 1
        if giusto { conteggi[i].giusti += 1 }
    }
    /// Uno sbaglio si racconta la prima volta che si vede.
    private func errore(_ genere: String, _ testo: String, _ id: String) {
        guard gia.insert(genere + id).inserted else { return }
        errori[genere, default: 0] += 1
        nota("\(genere): \(testo)")
    }
    private func descrivi(_ f: Fatto) -> String { "\(f.id) \(f.data) \(f.conto) \(f.importo) \(f.tipo) \(f.esercente ?? f.mezzo)" }
    private func descrivi(_ m: Movimento) -> String {
        "[\(EnableBanking.giornoISO(m.data)) \(m.conto?.nome ?? "senza conto") \(m.importo) \(m.tipo.rawValue) «\(m.titolo)» \(m.fonteRaw)\(m.quotaAltri.map { " altri \($0)" } ?? "")\(m.rimborsoDi == nil ? "" : " rimborso") \(m.origineRaw)]"
    }

    private func concludi() async {
        titolo = "Alla fine"
        let orologio = ContinuousClock()
        var riepilogo: RiepilogoPanoramica?
        let panoramica = await orologio.measure { riepilogo = await RiepilogoPanoramica(in: ctx) }
        let avvisi = await orologio.measure { _ = await Avvisi.attuali(in: ctx) }, consigli = orologio.measure { _ = Consigli.attuali(in: ctx) }
        let movimenti = tutti(Movimento.self)
        for m in movimenti.filter(dedotto).sorted(by: { $0.data < $1.data }) {
            let mese = String(EnableBanking.giornoISO(m.data).prefix(7)), veri = -fatti.filter { $0.conto == "contanti" && $0.fonti.isEmpty && $0.mese == mese }.reduce(0) { $0 + $1.importo }
            nota("contanti senza scontrino \(mese): l'app ne suppone \(-m.importo.centesimi), erano \(veri.centesimi)")
        }
        // nello stesso supermercato ogni prodotto costa uguale tutto l'anno: il carrello non è rincarato
        let inflazione = await CalcoloInflazione.riepilogo(in: ctx)
        conta("carrello senza rincari", inflazione.carrello.map { abs($0) < 0.0005 } ?? false)
        nota("inflazione: carrello \(inflazione.carrello?.percentoConSegno ?? "nessuno"), \(inflazione.scontrini?.variazioni.count ?? 0) prodotti ricomprati, rincari \(inflazione.rincari.map { "\($0.nome) \($0.prima.centesimi) → \($0.dopo.centesimi) \($0.negozio ?? "")" })")
        for (id, v) in inflazione.scontrini?.variazioni ?? [:] { for x in v where abs(x.valore) > 0.0005 { nota("prezzo cambiato: \(inflazione.storie.first { $0.id == id }?.nome ?? "?") da \(x.negozio) \(x.prima) → \(x.dopo)") } }
        print("\n── Nomi e categorie da correggere nell'archivio (\(nomiSbagliati.count))")
        for r in nomiSbagliati { print("   " + r) }
        print("\n── Riassunto: \(movimenti.count) movimenti, \(riepilogo?.pagamenti.count ?? 0) pagamenti in arrivo in Panoramica" + (saltate > 0 ? ", \(saltate) notifiche di pagamento saltate" : ""))
        var guardare = ServerFinto.impreviste.count
        func voce(_ ok: Bool, _ testo: String) { print("   \(ok ? "✓" : "✗") \(testo)"); if !ok { guardare += 1 } }
        for r in ServerFinto.impreviste { print("   ✗ richiesta imprevista: \(r)") }
        for e in errori.sorted(by: { $0.key < $1.key }) { voce(false, "\(e.key): \(e.value)") }
        for c in conteggi {
            let quota = Double(c.giusti) / Double(c.tutti)
            voce(quota >= Self.soglie[c.nome] ?? 1, "\(c.nome): \(c.giusti) su \(c.tutti)" + (c.tutti > 60 ? " (\(quota.percento))" : ""))
        }
        for (g, e) in previsioni.sorted(by: { $0.key < $1.key }) {
            func media(_ v: [Double]) -> Double { v.reduce(0, +) / Double(v.count) }
            voce(media(e.map(\.app)) <= (g == 5 ? 0.15 : 0.16), "previsione del giorno \(g): errore medio \(media(e.map(\.app)).percento), la formula semplice con gli stessi dati \(media(e.map(\.metro)).percento)")
        }
        print(guardare == 0 ? "   VITA SIMULATA: TUTTO TORNA" : "   VITA SIMULATA: \(guardare) voci da guardare")
        let normali = tempi.dropFirst().suffix(30).sorted()
        print("   tempi: prima lettura \(tempi[0]), aggiornamento normale \(normali[normali.count / 2]) (il più lento \(normali.last!)), Panoramica \(panoramica) + avvisi \(avvisi) + consigli \(consigli)")
        if let c = ProcessInfo.processInfo.environment["ANNI"] { try! await conAnniDiDati(URL(fileURLWithPath: c, isDirectory: true)) }
    }

    /// ANNI=<cartella vuota>: gli stessi quattordici mesi ripetuti cinque volte, uno prima dell'altro. Quanto lavora il thread principale a ogni
    /// apertura e in ogni pagina dopo quasi sei anni di uso. Il database resta nella cartella.
    private func conAnniDiDati(_ cartella: URL) async throws {
        var foto: [String: Data] = [:]
        var a = try BackupAperto.archivio(ctx.container) { foto[$1] = $0 }
        let (movimenti, scontrini, righe) = (a.movimenti, a.scontrini, a.righeScontrino)
        for n in 1...4 {
            func id(_ s: String) -> String { "\(s)-prima\(n)" }
            func prima(_ d: Date) -> Date { d.aggiungendo(mesi: -14 * n) }
            a.movimenti += movimenti.map { var m = $0; (m.id, m.data, m.creatoIl, m.idEsterno, m.rimborsoDi) = (id(m.id), prima(m.data), prima(m.creatoIl), m.idEsterno.map(id), m.rimborsoDi.map(id)); m.coppia = m.coppia.map { $0.isEmpty ? "" : id($0) }; return m }
            a.scontrini += scontrini.map { var s = $0; (s.id, s.data, s.creatoIl, s.movimento) = (id(s.id), prima(s.data), prima(s.creatoIl), s.movimento.map(id)); return s }
            a.righeScontrino += righe.map { var r = $0; (r.id, r.scontrino) = (id(r.id), r.scontrino.map(id)); return r }
        }
        func riempi() throws { try BackupAperto.ricostruisci(a, in: ModelContext(try Persistenza.apri(cartella))) { foto[$0] } }
        try riempi()
        let contenitore = try Persistenza.apri(cartella), grande = contenitore.mainContext, orologio = ContinuousClock()   // riaperto: nulla è già in memoria
        print("   con \(try grande.fetchCount(FetchDescriptor<Movimento>())) movimenti e \(try grande.fetchCount(FetchDescriptor<Scontrino>())) scontrini:")
        for giro in ["la prima volta", "la seconda"] {
            var voci: [String] = []
            func misura(_ nome: String, _ lavoro: () async -> Void) async { voci.append("\(nome) \(await orologio.measure(lavoro).formatted(.units(allowed: [.milliseconds], width: .narrow)))") }
            await misura("Panoramica") { _ = await RiepilogoPanoramica(in: grande) }
            await misura("avvisi") { _ = await Avvisi.attuali(in: grande) }
            await misura("consigli") { _ = Consigli.attuali(in: grande) }
            await misura("automatismi") { await Automatismi.esegui(in: grande) }
            await misura("fotografia") { Contabilita.aggiornaSnapshot(in: grande); try? grande.save() }
            print("     \(giro): " + voci.joined(separator: ", "))
        }
    }
}
