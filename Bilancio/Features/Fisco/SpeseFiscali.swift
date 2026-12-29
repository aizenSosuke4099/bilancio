import Foundation
import SwiftData

// Quali pagamenti entrano nel 730. La banca dice data, importo e negozio, non che cosa è stato comprato: l'app segna da sola solo ciò
// che è provato (uno scontrino di farmacia col codice fiscale, il file del Sistema TS, una risposta già data per quell'esercente) e per
// il resto fa una domanda alla volta, con risposta in un tocco.

extension Movimento {
    /// Chi ha incassato, per ricordare una risposta.
    var esercenteFiscale: String { chiave.isEmpty ? Classificatore.chiave(titolo) : chiave }
    /// Riconosce il movimento anche dopo il ripristino di un backup.
    var identitaFiscale: String { ParserEstratto.impronta(data: data, importo: importo, descrizione: titolo) }
    /// Conta il giorno in cui si è pagato: la banca può registrare a gennaio una spesa di dicembre, lo scontrino no.
    var giornoFiscale: Date { scontrino?.data ?? data }
    var inContanti: Bool { conto?.tipo == .contanti }

    /// Quanto vale per il 730: mai più di quanto è rimasto a proprio carico, tolte le quote degli altri e i rimborsi.
    /// `polizza`: il rimborso viene da un'assicurazione pagata di tasca propria, quindi la spesa resta tutta detraibile.
    func quotaFiscale(polizza: Bool = false) -> Decimal {
        let propria = polizza ? -importo : -impatto
        if importo > 0 { return Decimal(centesimi: propria) }   // il negozio ha reso i soldi: si toglie
        return Decimal(centesimi: max(0, min(importoFiscale ?? propria, propria)))
    }
}

/// Voci che non stanno nell'elenco delle spese ma nei dati dell'anno: i pagamenti si segnano così, il conto lo fanno contratto e certificazione.
enum VoceSpeciale {
    static let affitto = "affitto", mutuo = "mutuo", no = "no"
}

/// Una domanda su uno o più pagamenti dello stesso esercente.
struct DomandaFiscale: Identifiable {
    enum Tipo: String, CaseIterable {
        case farmacia, scontrinoSenzaCodice, dispositivo, cura, curaInContanti, ottica, polizzaSanitaria, veterinario, veterinarioInContanti
        case abbonamento, scuola, corso, affitto, mutuo, polizzaCasa, polizzaVita, donazione, sport, lavori, mobili
    }
    struct Risposta: Identifiable {
        let testo: String
        /// Voce del 730, "no", oppure nil = apre il dettaglio per scegliere a mano.
        let voce: String?
        var id: String { testo }
    }

    let tipo: Tipo
    let esercente: String
    let movimenti: [Movimento]
    var id: String { tipo.rawValue + "|" + (movimenti.first?.esercenteFiscale ?? "") + "|" + (movimenti.first.map { "\($0.importo)" } ?? "") }
    var totale: Double { movimenti.reduce(0) { $0 - $1.impatto } }
}

extension DomandaFiscale.Tipo {
    /// La risposta vale anche per gli altri pagamenti allo stesso esercente, passati e futuri. No dove la stessa cassa vende cose diverse.
    var ricorda: Bool {
        switch self {
        case .farmacia, .scontrinoSenzaCodice, .dispositivo, .ottica, .lavori, .mobili, .veterinarioInContanti: false
        default: true
        }
    }

    func testo(conFamiliari: Bool) -> String {
        switch self {
        case .farmacia: String(localized: "Farmaci, ticket o dispositivi medici?")
        case .scontrinoSenzaCodice: String(localized: "Sullo scontrino c'è il tuo codice fiscale?")
        case .dispositivo: String(localized: "Sulla confezione del dispositivo medico c'è il marchio CE?")
        case .cura: conFamiliari ? String(localized: "Una cura per te o per un familiare a carico, che nessuno ha rimborsato?") : String(localized: "Una cura per te, che nessuno ti ha rimborsato?")
        case .curaInContanti: String(localized: "Pagata in contanti. Era un ospedale, una ASL o un centro convenzionato?")
        case .ottica: String(localized: "Occhiali da vista o lenti a contatto?")
        case .polizzaSanitaria: String(localized: "È una società di mutuo soccorso?")
        case .veterinario: String(localized: "Visite, cure o farmaci per il tuo animale?")
        case .veterinarioInContanti: String(localized: "Pagati in contanti. Erano farmaci per il tuo animale?")
        case .abbonamento: String(localized: "È un abbonamento?")
        case .scuola: String(localized: "Che cosa hai pagato?")
        case .corso: String(localized: "È un corso universitario o un master?")
        case .affitto: String(localized: "È la casa dove abiti, con un contratto registrato a tuo nome?")
        case .mutuo: String(localized: "È il mutuo della casa dove abiti?")
        case .polizzaCasa: String(localized: "La polizza copre terremoti o alluvioni?")
        case .polizzaVita: String(localized: "La polizza copre la morte o l'invalidità permanente?")
        case .donazione: String(localized: "A chi hai donato?")
        case .sport: String(localized: "È lo sport di un ragazzo a tuo carico, tra 5 e 18 anni?")
        case .lavori: String(localized: "Lavori in casa pagati con un bonifico parlante?")
        case .mobili: String(localized: "Comprati per una casa in ristrutturazione?")
        }
    }

    var nota: String? {
        switch self {
        case .farmacia: String(localized: "Integratori, creme e cosmetici non valgono. Se fotografi lo scontrino lo capisco da solo.")
        case .scontrinoSenzaCodice: String(localized: "Senza codice fiscale la spesa non si detrae.")
        case .curaInContanti: String(localized: "Le visite da un privato si detraggono solo se pagate con carta, bonifico o app.")
        case .ottica: String(localized: "Gli occhiali da sole non valgono.")
        case .polizzaSanitaria: String(localized: "Le polizze sanitarie delle compagnie di assicurazione non si detraggono.")
        case .veterinario: String(localized: "Cibo e accessori non valgono.")
        case .veterinarioInContanti: String(localized: "Le visite valgono solo se pagate con carta o bonifico.")
        case .abbonamento: String(localized: "I biglietti singoli non valgono.")
        case .polizzaCasa: String(localized: "Vale solo la parte di premio per le calamità: dopo ti chiedo quanto è.")
        case .polizzaVita: String(localized: "Vale solo la parte di premio per questi rischi: dopo ti chiedo quanto è.")
        case .donazione: String(localized: "Di solito è scritto sulla ricevuta.")
        case .lavori: String(localized: "È il bonifico per ristrutturazioni o risparmio energetico, con il tuo codice fiscale e la partita IVA dell'impresa.")
        default: nil
        }
    }

    var risposte: [DomandaFiscale.Risposta] {
        typealias R = DomandaFiscale.Risposta
        let si = String(localized: "Sì"), no = R(testo: String(localized: "No"), voce: VoceSpeciale.no)
        switch self {
        case .farmacia, .scontrinoSenzaCodice, .dispositivo, .cura, .curaInContanti, .ottica: return [R(testo: si, voce: "sanitarie"), no]
        case .polizzaSanitaria: return [R(testo: si, voce: "mutuoSoccorso"), no]
        case .veterinario, .veterinarioInContanti: return [R(testo: si, voce: "veterinarie"), no]
        case .abbonamento: return [R(testo: si, voce: "abbonamentoTrasporti"), no]
        case .scuola: return [R(testo: String(localized: "Scuola"), voce: "scuola"), R(testo: String(localized: "Università statale"), voce: "universitaStatale"),
                              R(testo: String(localized: "Università privata"), voce: "universitaNonStatale"), R(testo: String(localized: "Altro"), voce: VoceSpeciale.no)]
        case .corso: return [R(testo: String(localized: "Sì, statale"), voce: "universitaStatale"), R(testo: String(localized: "Sì, privato"), voce: "universitaNonStatale"), no]
        case .affitto: return [R(testo: si, voce: VoceSpeciale.affitto), R(testo: String(localized: "Sono studente fuori sede"), voce: "affittoStudenti"), no]
        case .mutuo: return [R(testo: si, voce: VoceSpeciale.mutuo), no]
        case .polizzaCasa: return [R(testo: String(localized: "Sì, firmata dal 2025"), voce: "calamitaDal2025"), R(testo: String(localized: "Sì, firmata prima"), voce: "calamitaFino2024"), no]
        case .polizzaVita: return [R(testo: String(localized: "Sì, firmata dal 2025"), voce: "vitaInfortuniDal2025"), R(testo: String(localized: "Sì, firmata prima"), voce: "vitaInfortuniFino2024"), no]
        case .donazione: return [R(testo: String(localized: "Ente del Terzo settore"), voce: "ets"), R(testo: String(localized: "Associazione di volontariato"), voce: "volontariato"),
                                 R(testo: String(localized: "ONLUS o aiuti umanitari"), voce: "erogazioniUmanitarie"), R(testo: String(localized: "Altro…"), voce: nil)]
        case .sport: return [R(testo: si, voce: "sportRagazzi"), no]
        case .lavori: return [R(testo: si, voce: "ristrutturazione"), no]
        case .mobili: return [R(testo: si, voce: "mobili"), no]
        }
    }

    /// Vale solo una parte dell'importo, che l'app non può sapere: resta zero finché l'utente non la scrive.
    static let parziali: Set<String> = ["calamitaDal2025", "calamitaFino2024", "vitaInfortuniDal2025", "vitaInfortuniFino2024"]
}

enum SpeseFiscali {
    typealias Tipo = DomandaFiscale.Tipo

    // MARK: Riconoscimento

    /// Le diciture fiscali di uno scontrino di farmacia.
    struct Diciture {
        /// Farmaci e ticket (e dispositivi con la marcatura CE): valgono di sicuro.
        let sicuri: Double
        /// Dispositivi medici senza la marcatura CE leggibile: serve la confezione.
        let dubbi: Double
        let conCodiceFiscale: Bool
    }

    /// nil = lo scontrino non c'è o non ha diciture fiscali.
    static func diciture(_ m: Movimento) -> Diciture? {
        guard let s = m.scontrino, s.righe.contains(where: { !$0.tipoFiscale.isEmpty }) else { return nil }
        let somma = s.righe.reduce(0) { $0 + $1.totale }
        guard somma > 0, m.importo < 0 else { return nil }
        // uno sconto in fondo allo scontrino vale in proporzione per tutte le righe; in valuta estera il rapporto è anche il cambio
        let scala = s.valuta == "EUR" ? min(1, -m.importo / somma) : -m.importo / somma
        func totale(_ vale: (RigaScontrino) -> Bool) -> Double { (s.righe.filter(vale).reduce(0) { $0 + $1.totale } * scala).centesimi }
        // "AD" è il codice del Sistema TS per i dispositivi con la marcatura CE; la sola scritta "dispositivo medico" non basta
        let detto = Classificatore.contiene(Classificatore.normalizza(s.testoOCR), ["dm ce", "dispositivo medico ce", "dispositivi medici ce", "disp medico ce", "disp med ce", "marcatura ce"])
        func marcatoCE(_ r: RigaScontrino) -> Bool { r.tipoFiscale == "dispositivo" && (detto || !Classificatore.parole(r.testo).isDisjoint(with: ["ce", "ad"])) }
        return Diciture(sicuri: totale { ["farmaco", "ticket"].contains($0.tipoFiscale) || marcatoCE($0) },
                         dubbi: totale { $0.tipoFiscale == "dispositivo" && !marcatoCE($0) }, conCodiceFiscale: s.conCodiceFiscale)
    }

    /// Sotto questa cifra un mezzo pubblico è un biglietto, non un abbonamento.
    private static let abbonamentoMinimo = 10.0

    /// I biglietti del treno cambiano prezzo ogni volta: un abbonamento torna uguale in mesi diversi, o costa tanto una volta sola.
    private static func sembraAbbonamento(_ lista: [Movimento]) -> Bool {
        lista.contains { -$0.importo >= 150 } || Set(lista.map { $0.data.inizioMese }).count >= 2
    }

    /// Che cosa chiedere di un pagamento. nil = di solito non c'entra col 730.
    /// `ristrutturazione`: quest'anno o l'anno prima ci sono lavori in casa segnati (serve per i mobili).
    static func domanda(_ m: Movimento, familiari: Bool, ristrutturazione: Bool = false) -> Tipo? {
        guard m.tipo == .spesa, m.importo < 0, let categoria = m.categoria else { return nil }
        if DatiIniziali.è(categoria, "Salute"), let s = diciture(m) {   // in quest'ordine: aprire lo scontrino di ogni spesa dell'anno è lento
            if s.sicuri > 0 { return .scontrinoSenzaCodice }   // con il codice fiscale si segna da solo: qui arriva solo senza
            if s.dubbi > 0 { return .dispositivo }
        }
        let chiave = categoria.chiave.isEmpty ? categoria.nome : categoria.chiave, contanti = m.inContanti
        // scritta a mano senza dettaglio: farmacie e ottici valgono anche in contanti, una visita da un privato no
        let nome = m.sottocategoria.isEmpty && chiave == "Salute" ? Classificatore.normalizza(m.titolo) : ""
        let sotto = Classificatore.contiene(nome, ["farmacia", "parafarmacia"]) ? "Farmacia" : Classificatore.contiene(nome, ["ottica"]) ? "Ottica" : m.sottocategoria
        switch (chiave, sotto) {
        case ("Salute", "Farmacia"): return .farmacia
        case ("Salute", "Ottica"): return .ottica
        case ("Salute", "Assicurazione sanitaria"): return contanti ? nil : .polizzaSanitaria
        case ("Salute", _): return contanti ? .curaInContanti : .cura
        case ("Animali domestici", "Veterinario"): return contanti ? .veterinarioInContanti : .veterinario
        // tutto ciò che segue in contanti non si detrae: inutile chiedere
        case _ where contanti: return nil
        case ("Trasporti", "Mezzi pubblici"), ("Trasporti", "Treni e pullman"): return -m.importo >= abbonamentoMinimo ? .abbonamento : nil
        case ("Istruzione", "Scuola e università"), ("Istruzione", ""): return .scuola
        case ("Istruzione", "Corsi e formazione"): return .corso
        case ("Casa e bollette", "Affitto"): return .affitto
        case ("Casa e bollette", "Mutuo"): return .mutuo
        case ("Casa e bollette", "Assicurazione casa"): return .polizzaCasa
        case ("Casa e bollette", "Manutenzione"): return .lavori
        case ("Altro", "Assicurazione vita"): return .polizzaVita
        case ("Regali", "Donazioni"): return .donazione
        case ("Svago e cultura", "Sport e palestra"): return familiari ? .sport : nil   // la palestra di un adulto non si detrae mai
        case ("Casa e pulizia", "Arredamento"), ("Casa e pulizia", "Elettrodomestici"): return ristrutturazione ? .mobili : nil
        default: return nil
        }
    }

    /// Le domande ancora aperte, una per esercente, dalla spesa più grande.
    static func domande(_ movimenti: [Movimento], familiari: Bool, ristrutturazione: Bool = false) -> [DomandaFiscale] {
        var gruppi: [String: (Tipo, [Movimento])] = [:]
        for m in movimenti where m.voceFiscale.isEmpty {
            guard let t = domanda(m, familiari: familiari, ristrutturazione: ristrutturazione) else { continue }
            // biglietti e abbonamenti dello stesso esercente si distinguono dall'importo; in treno al centesimo, perché ogni viaggio ha il suo prezzo
            let k = t.rawValue + "|" + m.esercenteFiscale + (t == .abbonamento ? "|\(m.sottocategoria == "Mezzi pubblici" ? m.importo.rounded() : m.importo)" : "")
            gruppi[k, default: (t, [])].1.append(m)
        }
        return gruppi.values.filter { t, lista in t != .abbonamento || lista[0].sottocategoria == "Mezzi pubblici" || sembraAbbonamento(lista) }.map { t, lista in DomandaFiscale(tipo: t, esercente: lista[0].titolo, movimenti: lista.sorted { $0.data > $1.data }) }
            .sorted { ($0.totale, $0.id) > ($1.totale, $1.id) }
    }

    // MARK: Risposte

    /// Da dove arrivano i versamenti a un fondo pensione: "" = li ha fatti l'utente, "bustaPaga" o "tfr". Vale anche per i prossimi.
    @discardableResult
    static func rispondi(versamenti: [Operazione], natura: String, in context: ModelContext) -> () -> Void {
        guard let fondo = versamenti.first?.strumento?.nome else { return {} }
        let generali = ArchivioFiscale.dati(ArchivioFiscale.sempre, in: context), prima = versamenti.map { ($0, $0.natura) }
        var nuovi = generali
        nuovi.regole.removeAll { $0.chiave == RegolaFiscale.fondo(fondo) }
        nuovi.regole.append(RegolaFiscale(chiave: RegolaFiscale.fondo(fondo), voce: natura))
        for o in versamenti { o.natura = natura }
        ArchivioFiscale.salva(nuovi, anno: ArchivioFiscale.sempre, in: context)
        return {
            for (o, n) in prima where Fisco.esiste(o) { o.natura = n }
            ArchivioFiscale.salva(generali, anno: ArchivioFiscale.sempre, in: context)
        }
    }

    /// Segna i pagamenti e, se ha senso, ricorda la risposta per l'esercente e la dà anche ai suoi pagamenti degli altri anni.
    /// Restituisce come tornare indietro.
    @discardableResult
    static func rispondi(_ d: DomandaFiscale, voce: String, in context: ModelContext) -> () -> Void {
        let generali = ArchivioFiscale.dati(ArchivioFiscale.sempre, in: context)
        var movimenti = d.movimenti
        if d.tipo.ricorda, let m = d.movimenti.first {
            let regola = RegolaFiscale(chiave: m.esercenteFiscale, voce: voce, contanti: m.inContanti, importo: d.tipo == .abbonamento ? -m.importo : nil)
            var nuovi = generali
            nuovi.regole.removeAll { vale($0, per: m) }
            nuovi.regole.append(regola)
            ArchivioFiscale.salva(nuovi, anno: ArchivioFiscale.sempre, in: context)
            let aperti = (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.voceFiscale == "" }))) ?? []
            movimenti += aperti.filter { a in vale(regola, per: a) && domanda(a, familiari: true) == d.tipo && !d.movimenti.contains { $0 === a } }
        }
        let prima = movimenti.map { ($0, $0.voceFiscale, $0.importoFiscale) }
        for m in movimenti { segna(m, voce: voce, tipo: d.tipo) }
        try? context.save()
        return {
            for (m, v, i) in prima where Fisco.esiste(m) { m.voceFiscale = v; m.importoFiscale = i }
            if d.tipo.ricorda { ArchivioFiscale.salva(generali, anno: ArchivioFiscale.sempre, in: context) }
            try? context.save()
        }
    }

    private static func segna(_ m: Movimento, voce: String, tipo: Tipo) {
        m.voceFiscale = voce
        m.importoFiscale = nil
        guard voce != VoceSpeciale.no else { return }
        if Tipo.parziali.contains(voce) { m.importoFiscale = 0 }
        if let s = diciture(m), voce == "sanitarie" {
            let quota = tipo == .dispositivo ? s.sicuri + s.dubbi : s.sicuri
            if quota < -m.importo - 0.005 { m.importoFiscale = quota.centesimi }
        }
    }

    /// Lo stesso esercente, pagato allo stesso modo. Per gli abbonamenti conta anche l'importo: in città può rincarare un po', perché un
    /// biglietto costa molto meno; in treno vale solo la stessa cifra. Se una cifra è un biglietto lo sono anche quelle più basse.
    private static func vale(_ r: RegolaFiscale, per m: Movimento) -> Bool {
        guard r.chiave == m.esercenteFiscale, (r.contanti ?? false) == m.inContanti else { return false }
        guard let x = r.importo else { return true }
        let citta = m.sottocategoria == "Mezzi pubblici", rapporto = -m.importo / x
        return rapporto <= (citta ? 1.33 : 1.001) && (r.voce == VoceSpeciale.no || rapporto >= (citta ? 0.75 : 0.999))
    }

    /// Ciò che si può segnare senza chiedere: scontrini parlanti ed esercenti per cui l'utente ha già risposto.
    static func segnaDaSole(_ movimenti: [Movimento], conDiciture: Set<Movimento>, regole: [RegolaFiscale], familiari: Bool) {
        for m in movimenti where m.voceFiscale.isEmpty && m.tipo == .spesa {
            if conDiciture.contains(m), let s = diciture(m) {
                if s.conCodiceFiscale, s.sicuri > 0 { segna(m, voce: "sanitarie", tipo: .farmacia) }
                else if s.sicuri == 0, s.dubbi == 0 { m.voceFiscale = VoceSpeciale.no }   // solo parafarmaci
                continue
            }
            guard let t = domanda(m, familiari: familiari), t.ricorda, let r = regole.last(where: { vale($0, per: m) }) else { continue }
            segna(m, voce: r.voce, tipo: t)
            m.personaFiscale = r.persona ?? ""
        }
    }

    /// Perché un movimento è segnato, a parole.
    static func perche(_ m: Movimento, conFile: Bool) -> String {
        if conFile { return String(localized: "È nel file del Sistema Tessera Sanitaria.") }
        if let s = diciture(m), s.conCodiceFiscale, s.sicuri > 0 { return String(localized: "Sullo scontrino ci sono farmaci o ticket e il tuo codice fiscale.") }
        return String(localized: "L'hai detto tu, per questo pagamento o per questo esercente.")
    }

    // MARK: Nomi

    /// Nome breve e simbolo di una voce; quelle rare usano il nome ufficiale.
    static func nome(_ voce: String, _ regole: Regole730 = .attuali) -> String {
        switch voce {
        case "sanitarie": String(localized: "Spese mediche")
        case "veterinarie": String(localized: "Veterinario")
        case "abbonamentoTrasporti": String(localized: "Abbonamenti ai trasporti")
        case "scuola": String(localized: "Scuola")
        case "universitaStatale": String(localized: "Università statale")
        case "universitaNonStatale": String(localized: "Università privata")
        case "sportRagazzi": String(localized: "Sport dei ragazzi")
        case "mutuoFino2021", "mutuo2022_2024", "mutuoDal2025", VoceSpeciale.mutuo: String(localized: "Interessi del mutuo")
        case VoceSpeciale.affitto: String(localized: "Affitto")
        case "affittoStudenti": String(localized: "Affitto da studente fuori sede")
        case "vitaInfortuniFino2024", "vitaInfortuniDal2025": String(localized: "Polizza vita o infortuni")
        case "calamitaFino2024", "calamitaDal2025": String(localized: "Polizza casa contro le calamità")
        case "mutuoSoccorso": String(localized: "Società di mutuo soccorso")
        case "ets": String(localized: "Donazioni al Terzo settore")
        case "volontariato": String(localized: "Donazioni al volontariato")
        case "erogazioniUmanitarie": String(localized: "Donazioni a ONLUS e aiuti")
        case "previdenzaComplementare": String(localized: "Fondo pensione")
        case "ristrutturazione": String(localized: "Lavori in casa")
        case "mobili": String(localized: "Mobili ed elettrodomestici")
        default: regole.spesa(voce)?.nome ?? voce
        }
    }

    /// Il documento da tenere, a parole semplici.
    static func documento(_ voce: String, _ regole: Regole730 = .attuali) -> String? {
        if voce == "sanitarie" { return String(localized: "fattura o ricevuta; per la farmacia lo scontrino con il tuo codice fiscale") }
        // va in mezzo a una frase; le sigle restano maiuscole ("F24 o ricevute INPS")
        return regole.spesa(voce).map { let d = Regole730.tradotto($0.documento); return d.dropFirst().first?.isLowercase == true ? d.prefix(1).lowercased() + d.dropFirst() : d }
    }

    static func icona(_ voce: String) -> String {
        switch voce {
        case "sanitarie", "sanitarieNonACarico", "mutuoSoccorso", "fondiSanitariIntegrativi": "cross.case"
        case "veterinarie": "pawprint"
        case "abbonamentoTrasporti": "tram"
        case "scuola", "universitaStatale", "universitaNonStatale", "asiloNido", "dsa", "musica", "scuoleErogazioni": "graduationcap"
        case "sportRagazzi", "societaSportive": "figure.run"
        case "mutuoFino2021", "mutuo2022_2024", "mutuoDal2025", VoceSpeciale.mutuo, VoceSpeciale.affitto, "affittoStudenti", "calamitaFino2024", "calamitaDal2025", "agenziaImmobiliare",
             "ristrutturazione", "risparmioEnergetico": "house"
        case "mobili": "sofa"
        case "vitaInfortuniFino2024", "vitaInfortuniDal2025": "umbrella"
        case "previdenzaComplementare": "leaf"
        case "ets", "volontariato", "erogazioniUmanitarie", "partiti", "istituzioniReligiose", "etsDeduzione": "heart"
        default: "doc.text"
        }
    }
}
