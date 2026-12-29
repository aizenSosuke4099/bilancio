import Foundation

/// Le parole dei cedolini (`archivio-cedolini.txt`): in quale casella sta un numero, e che cosa vuol dire una voce. Ogni programma paghe ha le sue; ciò che
/// corregge l'utente vale prima.
enum ArchivioCedolini {
    enum Campo: String, CaseIterable, Codable { case netto, lordo, trattenute, contributi, imposte, imponibileAnno, lordaAnno, detrazioniAnno, pagataAnno, giorni, ferie, permessi, più, meno, righeContributi, righeImposte }

    private static let righe = ArchivioEsercenti.righe("archivio-cedolini").filter { $0.count == 3 }
    /// `attaccata`: "TOTALETRATTENUTE".
    private static let campi: [Campo: [(parole: [String], attaccata: String)]] = righe.filter { $0[0] == "campo" }.reduce(into: [:]) { r, c in
        if let campo = Campo(rawValue: c[1]) { r[campo] = c[2].split(separator: ",").map { (parole(String($0)), radice(utili(String($0)).joined())) } }
    }
    private static let voci = righe.filter { $0[0] == "voce" }.flatMap { r in r[1].split(separator: ",").map { (parole: parole(String($0)), spiegazione: r[2]) } }
    private static let vuote: Set<String> = ["di", "del", "della", "dell", "dei", "delle", "a", "al", "alla", "in", "da", "per", "e", "ed", "su", "la", "il", "i", "le", "lo", "l", "d", "c", "euro", "eur"]

    /// "C O M P E T E N Z E" è una parola sola, e così "T.F.R.".
    private static func utili(_ s: String) -> [String] {
        let p = Classificatore.normalizza(s.replacing(#/\b(?:\p{L}\.){2,}\p{L}?/#) { $0.output.replacing(".", with: "") }).split(separator: " ").map(String.init)
        return p.count > 3 && p.allSatisfy { $0.count == 1 } ? [p.joined()] : p.filter { !vuote.contains($0) }
    }
    /// "fiscale" e "fiscali" sono la stessa parola.
    private static func radice(_ p: String) -> String { p.count > 4 && "aeio".contains(p.last!) ? String(p.dropLast()) : p }
    static func parole(_ s: String) -> [String] { utili(s).map(radice) }

    /// "tratt" sta per "trattenute", "tot" per "totale".
    private static func stessa(_ a: String, _ b: String) -> Bool { a == b || (min(a.count, b.count) > 1 && (a.hasPrefix(b) || b.hasPrefix(a))) }

    /// Quanto è precisa l'etichetta per quel campo: 0 la migliore, nil se non c'entra. Davanti può esserci altro ("FISCALE TOTALE TRATTENUTE"); una parola
    /// sola deve essere proprio quella, se no «TRATTENUTE SUL NETTO» sarebbe il netto.
    static func posto(_ etichetta: [String], _ campo: Campo, imparate: [String: Campo] = [:]) -> Int? {
        if let i = imparate[etichetta.joined()] { return i == campo ? -1 : nil }
        return campi[campo]?.firstIndex { v in
            if etichetta == v.parole || etichetta == [v.attaccata] { return true }
            guard v.parole.count > 1, etichetta.count >= v.parole.count, etichetta.count <= v.parole.count + 2 else { return false }
            // «IMPONIBILE IRPEF LORDA» non è l'IRPEF lorda
            return !etichetta.dropLast(v.parole.count).contains { stessa($0, "imponibile") } && zip(etichetta.suffix(v.parole.count), v.parole).allSatisfy(stessa)
        }
    }

    /// Una riga del corpo ("Contributo IVS", "Add. regionale") di quelle elencate nel campo.
    static func riga(_ voce: String, _ campo: Campo) -> Bool { campi[campo]?.contains { comprende(parole(voce), $0.parole) } == true }
    private static func comprende(_ p: [String], _ v: [String]) -> Bool { p.indices.contains { i in i + v.count <= p.count && zip(p[i...], v).allSatisfy(stessa) } }

    /// Che cosa vuol dire una riga del cedolino, in parole semplici.
    static func spiega(_ voce: String) -> String? {
        let p = parole(voce), trovate = voci.filter { comprende(p, $0.parole) }
        return trovate.max { ($0.parole.count, $0.parole.joined().count) < ($1.parole.count, $1.parole.joined().count) }.map { Regole730.tradotto($0.spiegazione) }
    }

    #if DEBUG
    static func autoverifica() {
        precondition(campi.count == Campo.allCases.count && campi.values.allSatisfy { $0.allSatisfy { !$0.parole.isEmpty } } && voci.count > 80, "\(campi.count) \(voci.count)")
        for (etichetta, campo) in [("TOTALE TRATT.SOCIALI", Campo.contributi), ("TOTALETRATTENUTE", .trattenute), ("TOT. COMPETENZE", .lordo), ("C O M P E T E N Z E", .più), ("Netto a Pagare", .netto), ("NETTO", .netto),
                                   ("PROGR. IMPON. FISCALE", .imponibileAnno), ("IMP.LE IRPEF ANNUO", .imponibileAnno), ("TOTALE TRATT.FISCALE", .imposte), ("GG.DETRAZIONI", .giorni), ("Netto del mese €", .netto)] {
            precondition(posto(parole(etichetta), campo) != nil, etichetta)
        }
        for (etichetta, campo) in [("TRATTENUTE SUL NETTO", Campo.netto), ("IMPONIBILE NETTO", .netto), ("TOT TRATTENUTE PREV./FISC.", .trattenute), ("IRPEF NETTA ANNUA", .imposte)] {
            precondition(posto(parole(etichetta), campo) == nil, etichetta)
        }
        precondition(posto(["paga"], .netto, imparate: ["paga": .netto]) == -1 && posto(parole("netto"), .netto, imparate: [parole("netto").joined(): .lordo]) == nil)
        for (voce, parola) in [("LAVORO STRAORDINARIO 25%", "oltre l'orario"), ("FESTIVITA' NON GODUTE 01/11", "di domenica"), ("730: IRPEF A CREDITO DICH", "rimborso del 730"), ("Storno T.F.R. a F.P.C.", "fondo pensione"),
                               ("Contr. FPC ditta", "datore aggiunge"), ("Contr. FPC dipendente", "La tua parte"), ("TRATTENUTA M.T.", "non pagate"), ("RETRIBUZIONE ORDINARIA", "La paga")] {
            precondition(spiega(voce)?.contains(parola) == true, "\(voce): \(spiega(voce) ?? "niente")")
        }
        precondition(spiega("XYZ 123") == nil)
        print("ArchivioCedolini.autoverifica OK: \(voci.count) voci")
    }
    #endif
}
