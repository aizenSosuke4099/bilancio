import SwiftUI
import SwiftData

/// Dove porta un tocco: ogni numero, barra, consiglio o avviso apre la sua spiegazione (vedi `VistaDestinazione`).
enum Destinazione: Hashable {
    case spese(AmbitoSpese)
    case movimenti(FiltroMovimenti)
    case movimento(PersistentIdentifier)
    case conto(PersistentIdentifier)
    case scontrino(PersistentIdentifier)
    /// Storico dei prezzi di un prodotto.
    case prodotto(PersistentIdentifier)
    case daRiconoscere
    case controlloMese(Date)
    case previsione, budget, consigli
    case ricorrenti, ricorrenza(PersistentIdentifier)
    case conti, banche, importa, automazioni
    case inflazione, archivio, obiettivi, speseDivise, investimenti
    /// Conti, contanti e investimenti insieme, mese per mese.
    case patrimonio
    /// Quanto si ha in una valuta, e quanto vale in euro.
    case valuta(String)
    /// 730 di un anno d'imposta.
    case fisco(Int)
    case backup, impostazioni
    /// La copia cifrata, dove si accende e si sistema.
    case copia
    /// Una pagina che si raggiunge solo da quella prima (vedi `Apri`).
    case pagina(Pagina)
}

final class Pagina: Hashable {
    let vista: () -> AnyView
    init(_ vista: @escaping () -> AnyView) { self.vista = vista }
    static func == (a: Pagina, b: Pagina) -> Bool { a === b }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}

/// Spese di un periodo [da, a), scendendo da categoria a sottocategoria a singolo esercente. nil = tutte.
struct AmbitoSpese: Hashable {
    var da: Date
    var a: Date
    var categoria: PersistentIdentifier? = nil
    /// Nome italiano della `Tassonomia`; "" = le spese della categoria senza dettaglio.
    var sottocategoria: String? = nil
    /// `Movimento.titolo`.
    var esercente: String? = nil
    /// Solo le spese che nessuno ha messo in una categoria (con `categoria` nil).
    var senzaCategoria = false

    static func mese(_ m: Date) -> AmbitoSpese { AmbitoSpese(da: m.inizioMese, a: m.inizioMeseSuccessivo) }
    static func anno(_ n: Int) -> AmbitoSpese { AmbitoSpese(da: inizioAnno(n), a: inizioAnno(n + 1)) }
}

/// Elenco di movimenti di un periodo [da, a), eventualmente di un solo tipo o conto.
struct FiltroMovimenti: Hashable {
    var titolo: String
    var da: Date
    var a: Date
    var tipo: TipoMovimento? = nil
    var conto: PersistentIdentifier? = nil
    /// Solo le spese di questo ambito (il periodo resta `da`-`a`): di uno scontrino con più categorie conta la parte giusta.
    var spese: AmbitoSpese? = nil
}

/// Un consiglio con un numero concreto e un posto dove andare. Riguarda spese, commissioni, abbonamenti, scadenze: mai cosa comprare o vendere.
struct Consiglio: Identifiable, Hashable {
    /// Stabile: un consiglio chiuso dall'utente non torna per 60 giorni.
    let id: String
    let icona: String
    let testo: String
    /// Da dove viene il numero e cosa si può fare: si legge nell'elenco dei consigli.
    var dettaglio: String = ""
    /// Euro all'anno in gioco: ordina i consigli. nil = informazione utile senza una cifra.
    let euroAnno: Double?
    let destinazione: Destinazione?
}
