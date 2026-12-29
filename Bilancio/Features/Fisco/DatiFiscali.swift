import Foundation
import SwiftData

/// Ciò che serve al 730 di un anno e non sta nei movimenti: è il JSON di `Dichiarazione.dati`. Un campo nuovo, mancante o
/// illeggibile prende il valore predefinito, così un'app più vecchia o più nuova non perde il resto.
struct DatiFiscali: Codable, Equatable {
    var cu: [CU] = []
    var situazione = Situazione()
    /// Documenti del file scaricato dal Sistema Tessera Sanitaria.
    var ts: [DocumentoTS] = []
    var tsImportatoIl: Date?
    /// Quando l'utente ha detto di aver inviato la dichiarazione: da lì in poi niente più promemoria.
    var inviataIl: Date?
    /// Spese rimborsate da una polizza pagata di tasca propria: restano detraibili per intero (`Movimento.identitaFiscale`).
    var rimborsiDaPolizza: [String] = []
    /// Risposte che valgono per tutti i pagamenti di un esercente. Stanno solo nell'anno 0, che vale per sempre.
    var regole: [RegolaFiscale] = []

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        cu = c.valore(.cu, [])
        situazione = c.valore(.situazione, Situazione())
        ts = c.valore(.ts, [])
        tsImportatoIl = c.valore(.tsImportatoIl, nil)
        inviataIl = c.valore(.inviataIl, nil)
        rimborsiDaPolizza = c.valore(.rimborsiDaPolizza, [])
        regole = c.valore(.regole, [])
    }

    /// Le poche cose che l'app non può sapere. nil = non ancora detto: ogni risposta è facoltativa.
    struct Situazione: Codable, Equatable {
        var annoNascita: Int?
        var inAffitto: Bool?
        var affitto: Affitto?
        var familiariACarico: Bool?
        /// Case, terreni, lavoro autonomo, affitti incassati: il calcolo non li comprende.
        var altriRedditi: Bool?
        var mutuo: Mutuo?
        var universita: Universita?
        /// In percentuale, se conosciute; altrimenti si stimano dalla CU.
        var aliquotaRegionale: Decimal?
        var aliquotaComunale: Decimal?
    }

    struct Affitto: Codable, Equatable {
        var dal: Date?
        var al: Date?
        /// Canone di un anno intero.
        var canone: Decimal?
        /// Canone concordato, cioè fissato dagli accordi del comune: la detrazione è più alta.
        var concordato: Bool?
        /// Quanti hanno firmato il contratto: la detrazione si divide.
        var firmatari: Int?
        var casaDeiGenitori: Bool?
        /// Si chiede solo a chi ha firmato nell'anno in cui arrivava all'età massima: dell'età si conosce solo l'anno.
        var primaDelCompleanno: Bool?
        /// Anno in cui ha spostato la residenza per lavoro in un'altra regione, ad almeno 100 km.
        var trasferito: Int?
    }

    struct Mutuo: Codable, Equatable {
        var annoContratto: Int?
        /// Solo gli interessi, dalla certificazione della banca.
        var interessi: Decimal?
    }

    struct Universita: Codable, Equatable {
        /// Chiavi di `universitaNonStataliMassimi`.
        var area: String?
        var zona: String?
    }
}

/// Una Certificazione Unica: i numeri stampati accanto ai punti del modello.
struct CU: Codable, Equatable, Identifiable {
    var id = UUID()
    var punti: [Int: Decimal] = [:]
    /// Detto dall'utente; nil = si guarda se sono compilati i punti 531 e 532.
    var comprendeAltre: Bool?
    /// Negli stessi giorni lavorava anche per il datore di un'altra CU. nil = non detto.
    var insieme: Bool?
    var giorniInsieme: Decimal?
    /// Giorni già contati con un altro datore. Se non si sa quanti sono, tutti: meglio una stima bassa che una troppo alta.
    var giorniDoppi: Decimal { insieme == true ? min(self[6], giorniInsieme ?? self[6]) : 0 }

    subscript(punto: Int) -> Decimal {
        get { punti[punto] ?? 0 }
        set { punti[punto] = newValue == 0 ? nil : newValue }
    }
}

/// "Il dentista è sempre una spesa sanitaria": una risposta che vale per i pagamenti passati e futuri di un esercente.
struct RegolaFiscale: Codable, Equatable {
    /// `Movimento.esercenteFiscale`, oppure `fondo(_:)`.
    var chiave: String
    /// Voce del 730, oppure "no". Per un fondo pensione è la `natura` dei versamenti: "" = li fa l'utente.
    var voce: String
    var persona: String?
    /// La stessa cura pagata in contanti può non valere: la risposta riguarda solo quel modo di pagare.
    var contanti: Bool?
    /// Solo per pagamenti simili a questo: lo stesso esercente vende biglietti e abbonamenti.
    var importo: Double?

    /// Chiave dei versamenti a un fondo pensione.
    static func fondo(_ nome: String) -> String { "fondo|" + nome }
}

extension Notification {
    /// Per `ModelContext.didSave`: il salvataggio ha tolto qualcosa dal database.
    var haEliminato: Bool { (userInfo?[ModelContext.NotificationKey.deletedIdentifiers.rawValue] as? any Collection)?.isEmpty == false }
}

extension KeyedDecodingContainer {
    /// Il valore salvato, o quello predefinito se manca o non si legge.
    func valore<T: Decodable>(_ chiave: Key, _ predefinito: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: chiave)) ?? nil) ?? predefinito
    }
}

/// Legge e scrive i `DatiFiscali` nel database.
enum ArchivioFiscale {
    /// Le regole per esercente valgono per tutti gli anni.
    static let sempre = 0

    private static func dichiarazione(_ anno: Int, in context: ModelContext) -> Dichiarazione? {
        try? context.fetch(FetchDescriptor<Dichiarazione>(predicate: #Predicate { $0.anno == anno }, sortBy: [SortDescriptor(\.aggiornataIl, order: .reverse)])).first
    }

    /// Dati di un anno. Un anno nuovo parte dalle risposte dell'ultimo prima di lui: le domande si fanno una volta sola.
    static func dati(_ anno: Int, in context: ModelContext) -> DatiFiscali {
        if let d = dichiarazione(anno, in: context) { return leggi(d.dati) }
        var nuovi = DatiFiscali()
        let zero = sempre
        let prima = FetchDescriptor<Dichiarazione>(predicate: #Predicate { $0.anno < anno && $0.anno > zero }, sortBy: [SortDescriptor(\.anno, order: .reverse)])
        if anno != sempre, let d = try? context.fetch(prima).first {
            nuovi.situazione = leggi(d.dati).situazione
            nuovi.situazione.mutuo?.interessi = nil   // gli interessi cambiano ogni anno
        }
        return nuovi
    }

    static func salva(_ dati: DatiFiscali, anno: Int, in context: ModelContext) {
        let codice = JSONEncoder()
        codice.outputFormatting = .sortedKeys
        guard let json = try? codice.encode(dati) else { return }
        let d = dichiarazione(anno, in: context) ?? {
            let nuova = Dichiarazione(anno: anno)
            context.insert(nuova)
            return nuova
        }()
        d.dati = json
        d.aggiornataIl = Date()
        try? context.save()
    }

    static func leggi(_ json: Data) -> DatiFiscali { (try? JSONDecoder().decode(DatiFiscali.self, from: json)) ?? DatiFiscali() }

    #if DEBUG
    static func autoverifica() {
        let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        var d = DatiFiscali()
        d.cu = [CU(punti: [1: 24_000.55, 21: Decimal(string: "2244.10")!])]
        d.situazione.annoNascita = 1998
        d.situazione.affitto = .init(canone: 6_000, concordato: true)
        d.situazione.mutuo = .init(annoContratto: 2023, interessi: 800)
        salva(d, anno: 2026, in: ctx)
        precondition(dati(2026, in: ctx) == d, "giro completo dei dati fiscali")
        precondition(dati(2026, in: ctx).cu[0][21] == Decimal(string: "2244.1")!, "i centesimi della CU restano esatti")
        // l'anno dopo riparte dalle risposte, non dai numeri; l'anno prima non eredita dal futuro
        let dopo = dati(2027, in: ctx)
        precondition(dopo.situazione.affitto?.canone == 6_000 && dopo.cu.isEmpty && dopo.situazione.mutuo?.interessi == nil && dopo.situazione.mutuo?.annoContratto == 2023)
        precondition(dati(2025, in: ctx) == DatiFiscali())
        // un campo sconosciuto, uno mancante e uno di tipo sbagliato non fanno perdere gli altri
        let altro = leggi(Data(#"{"cu":"rotto","situazione":{"annoNascita":1990,"futuro":true},"nuovo":[1,2]}"#.utf8))
        precondition(altro.situazione.annoNascita == 1990 && altro.cu.isEmpty && altro.ts.isEmpty)
        precondition(leggi(Data("non è JSON".utf8)) == DatiFiscali())
        print("ArchivioFiscale.autoverifica OK")
    }
    #endif
}
