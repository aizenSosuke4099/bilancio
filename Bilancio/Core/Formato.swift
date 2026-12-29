import Foundation

/// Solo per leggere testi italiani (scontrini, estratti conto, parole chiave). Numeri e date si mostrano nella lingua del telefono.
let localeIT = Locale(identifier: "it_IT")

/// Fuso orario dei conti: quello del telefono al primo avvio, poi non cambia più. In viaggio la mezzanotte del 1° gennaio
/// diventerebbe il 31 dicembre: i mesi si sposterebbero e i pagamenti ricorrenti si rigenererebbero.
nonisolated let fusoConti: TimeZone = {
    let memoria = UserDefaults.standard
    if let nome = memoria.string(forKey: "fusoConti"), let fuso = TimeZone(identifier: nome) { return fuso }
    memoria.set(TimeZone.current.identifier, forKey: "fusoConti")
    return .current
}()

nonisolated let calendario: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.locale = .current
    c.timeZone = fusoConti
    c.firstWeekday = 2
    return c
}()

/// `DateFormatter` a formato fisso nel fuso dei conti: per leggere e scrivere date di banche, estratti e scontrini.
/// Crearne uno costa più che leggere cento date: si riusa. Va solo usato, mai modificato.
nonisolated func formatoData(_ formato: String, locale: Locale = Locale(identifier: "en_US_POSIX")) -> DateFormatter {
    let chiave = (formato + "|" + locale.identifier) as NSString
    if let pronto = formattatori.object(forKey: chiave) { return pronto }
    let f = DateFormatter()
    f.locale = locale
    f.calendar = Calendar(identifier: .gregorian)
    f.timeZone = fusoConti
    f.dateFormat = formato
    formattatori.setObject(f, forKey: chiave)
    return f
}
private nonisolated(unsafe) let formattatori = NSCache<NSString, DateFormatter>()   // si può usare da più thread

extension Double {
    /// "1.234,56 €"
    var euro: String { (centesimi + 0).formatted(.currency(code: "EUR")) }   // + 0: un residuo come -0,001 non diventa "-0,00 €"
    /// "1.235 €"
    var euroTondo: String { (rounded() + 0).formatted(.currency(code: "EUR").precision(.fractionLength(0))) }
    /// Importo in una valuta qualsiasi ("CHF 1.234,56").
    func valuta(_ codice: String) -> String { (centesimi + 0).formatted(.currency(code: codice)) }
    /// 0.331 → "33,1%"
    var percento: String { formatted(.percent.precision(.fractionLength(1))) }
    /// 0.331 → "+33,1%"
    var percentoConSegno: String { (self >= 0 ? "+" : "") + percento }
    /// Numero con max 4 decimali (quote).
    var quote: String { formatted(.number.precision(.fractionLength(0...4))) }
    /// Arrotondamento al centesimo.
    var centesimi: Double { (self * 100).rounded() / 100 }
}

extension Date {
    var inizioMese: Date { calendario.date(from: calendario.dateComponents([.year, .month], from: self))! }
    var inizioMeseSuccessivo: Date { calendario.date(byAdding: .month, value: 1, to: inizioMese)! }
    var anno: Int { calendario.component(.year, from: self) }
    var mese: Int { calendario.component(.month, from: self) }
    var giorno: Int { calendario.component(.day, from: self) }
    func aggiungendo(mesi: Int) -> Date { calendario.date(byAdding: .month, value: mesi, to: self)! }
    func aggiungendo(giorni: Int) -> Date { calendario.date(byAdding: .day, value: giorni, to: self)! }
    /// L'ultimo istante del giorno.
    var fineGiorno: Date { calendario.startOfDay(for: self).aggiungendo(giorni: 1).addingTimeInterval(-1) }

    /// Come `.dateTime`, ma nel fuso dei conti.
    static var stile: Date.FormatStyle { Date.FormatStyle(timeZone: fusoConti) }

    /// "novembre 2026"
    var meseAnno: String { formatted(Date.stile.month(.wide).year()) }
    /// "Novembre"
    var nomeMese: String { formatted(Date.stile.month(.wide)).capitalized(with: .current) }
    /// "novembre" (minuscolo in italiano, "November" in inglese): per il mese dentro una frase.
    var meseInFrase: String { formatted(Date.stile.month(.wide)) }
    /// "nov"
    var meseBreve: String { formatted(Date.stile.month(.abbreviated)) }
    /// "13 nov"
    var giornoMese: String { formatted(Date.stile.day().month(.abbreviated)) }
    /// "13/11/2026"
    var breve: String { formatted(Date.stile.day(.twoDigits).month(.twoDigits).year()) }
}

/// Data di inizio di un anno.
func inizioAnno(_ anno: Int) -> Date {
    calendario.date(from: DateComponents(year: anno, month: 1, day: 1))!
}

/// Primo giorno di un mese.
func inizioMese(anno: Int, mese: Int) -> Date {
    calendario.date(from: DateComponents(year: anno, month: mese, day: 1))!
}

/// Legge numeri scritti all'italiana o all'inglese ("1.234,56", "1234.56", "-12,30 €").
func leggiNumero(_ testo: String) -> Double? {
    var s = testo.trimmingCharacters(in: .whitespaces)
        .replacingOccurrences(of: "\u{2212}", with: "-")   // meno tipografico
        .replacingOccurrences(of: "€", with: "")
        .replacingOccurrences(of: "EUR", with: "")
        .replacingOccurrences(of: " ", with: "")
        .replacingOccurrences(of: "\u{00A0}", with: "")
    guard !s.isEmpty else { return nil }
    let ultimaVirgola = s.lastIndex(of: ",")
    let ultimoPunto = s.lastIndex(of: ".")
    switch (ultimaVirgola, ultimoPunto) {
    case let (v?, p?):
        // il separatore decimale è quello più a destra
        if v > p { s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        else { s = s.replacingOccurrences(of: ",", with: "") }
    case (_?, nil):
        s = s.replacingOccurrences(of: ",", with: ".")
    default:
        break
    }
    // "inf", "nan", "1e400": niente valori non finiti nei conti (il backup in JSON non li accetterebbe)
    guard let v = Double(s), v.isFinite else { return nil }
    return v
}
