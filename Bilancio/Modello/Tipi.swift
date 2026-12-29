import Foundation

// Enum del dominio. Nei modelli SwiftData vengono salvati come String (campo *Raw)
// perché i #Predicate sugli enum sono fragili.

enum TipoMovimento: String, CaseIterable, Codable, Identifiable {
    case spesa, entrata, giroconto, investimento
    var id: String { rawValue }
    var etichetta: String {
        switch self {
        case .spesa: String(localized: "Spesa")
        case .entrata: String(localized: "Entrata")
        case .giroconto: String(localized: "Giroconto")
        case .investimento: String(localized: "Investimento")
        }
    }
    var icona: String {
        switch self {
        case .spesa: "arrow.down.circle"
        case .entrata: "arrow.up.circle"
        case .giroconto: "arrow.left.arrow.right.circle"
        case .investimento: "chart.line.uptrend.xyaxis.circle"
        }
    }
}

enum StatoMovimento: String, Codable {
    case daConfermare, confermato
}

/// Chi ha deciso tipo e categoria di un movimento della banca, dal più affidabile al meno affidabile.
enum FonteClassificazione: String, Codable {
    /// Scelto dall'utente su quel movimento, o regola imparata da una sua correzione.
    case utente, regola
    /// La controparte è un conto proprio (IBAN).
    case iban
    /// Archivio degli esercenti, codice dell'operazione, codice merceologico, parole di mestiere.
    case archivio, banca, mcc, parole
    /// Apple Intelligence, sul telefono.
    case ia
    /// Nessuno l'ha riconosciuto: resta solo il segno dell'importo.
    case segno
}

/// Da dove arriva un movimento.
enum Origine: String, Codable {
    case manuale, scontrino, banca, estratto, ricorrente, pac, applePay
    var etichetta: String {
        switch self {
        case .manuale: String(localized: "Inserito a mano")
        case .scontrino: String(localized: "Scontrino")
        case .banca: String(localized: "Banca collegata")
        case .estratto: String(localized: "Estratto conto importato")
        case .ricorrente: String(localized: "Pagamento fisso")
        case .pac: String(localized: "Piano di accumulo")
        case .applePay: String(localized: "Apple Pay")
        }
    }
}

enum TipoConto: String, CaseIterable, Codable, Identifiable {
    case corrente, carta, contanti, remunerato
    var id: String { rawValue }
    var etichetta: String {
        switch self {
        case .corrente: String(localized: "Conto corrente")
        case .carta: String(localized: "Carta di credito")
        case .contanti: String(localized: "Contanti")
        case .remunerato: String(localized: "Conto remunerato")
        }
    }
    var icona: String {
        switch self {
        case .corrente: "building.columns"
        case .carta: "creditcard"
        case .contanti: "banknote"
        case .remunerato: "percent"
        }
    }
}

enum TipoStrumento: String, CaseIterable, Codable, Identifiable {
    case etf, azione, obbligazione, fondo, fondoPensione, gestione, cripto
    var id: String { rawValue }
    var etichetta: String {
        switch self {
        case .etf: String(localized: "ETF")
        case .azione: String(localized: "Azione")
        case .obbligazione: String(localized: "Obbligazione")
        case .fondo: String(localized: "Fondo")
        case .fondoPensione: String(localized: "Fondo pensione")
        case .gestione: String(localized: "Gestione (robo-advisor)")
        case .cripto: String(localized: "Criptovaluta")
        }
    }
    /// Ha un prezzo di mercato: si trova dall'ISIN, di una criptovaluta dalla sigla ("BTC-EUR").
    var quotato: Bool { [.etf, .azione, .obbligazione, .cripto].contains(self) }
}

enum TipoOperazione: String, CaseIterable, Codable, Identifiable {
    case acquisto, vendita, versamento, prelievo, dividendo, cedola, commissione
    var id: String { rawValue }
    var etichetta: String {
        switch self {
        case .acquisto: String(localized: "Acquisto")
        case .vendita: String(localized: "Vendita")
        case .versamento: String(localized: "Versamento")
        case .prelievo: String(localized: "Prelievo")
        case .dividendo: String(localized: "Dividendo")
        case .cedola: String(localized: "Cedola")
        case .commissione: String(localized: "Commissione")
        }
    }
    /// Operazioni che aumentano il capitale versato.
    var entraCapitale: Bool { self == .acquisto || self == .versamento }
    /// Operazioni che riducono il capitale versato.
    var esceCapitale: Bool { self == .vendita || self == .prelievo }
}

enum AmbitoRegola: String, Codable {
    case rigaScontrino, descrizioneBanca
}
