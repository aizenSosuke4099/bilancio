import Foundation

/// Sottocategorie proposte per ogni categoria iniziale. Le chiavi sono i nomi italiani (come in `DatiIniziali`):
/// nei movimenti si salva il nome italiano, a schermo si mostra tradotto. L'utente può scriverne altre a mano.
enum Tassonomia {

    /// I reparti (righe di scontrino) stanno insieme alle sottocategorie degli esercenti: "Supermercato" è la spesa
    /// senza dettaglio, "Frutta e verdura" quella letta da uno scontrino.
    static let sottocategorie: [String: [String]] = [
        "Spesa alimentare": ["Supermercato", "Negozi alimentari", "Spesa a domicilio"] + reparti,
        "Casa e bollette": ["Affitto", "Mutuo", "Condominio", "Luce e gas", "Acqua", "Internet e telefono", "Rifiuti", "Assicurazione casa", "Manutenzione"],
        "Trasporti": ["Carburante", "Ricarica elettrica", "Pedaggi", "Parcheggi", "Mezzi pubblici", "Treni e pullman", "Taxi e noleggio",
                      "Assicurazione auto", "Bollo auto", "Manutenzione auto", "Bici e monopattini"],
        "Ristoranti e bar": ["Bar e caffè", "Ristoranti", "Fast food", "Consegna a domicilio", "Gelaterie e pasticcerie", "Locali e pub", "Mensa e distributori"],
        "Abbonamenti": ["Video in streaming", "Musica e audio", "Software e cloud", "Giornali e riviste", "Altri abbonamenti"],
        "Salute": ["Farmacia", "Visite ed esami", "Dentista", "Ottica", "Psicologo", "Assicurazione sanitaria"],
        "Cura personale": ["Parrucchiere e barbiere", "Estetica e benessere", "Profumeria e cosmetici", "Igiene personale"],
        "Casa e pulizia": ["Arredamento", "Elettrodomestici", "Fai da te e giardino", "Prodotti per la casa", "Lavanderia"],
        "Abbigliamento": ["Vestiti", "Scarpe", "Accessori e gioielli", "Abbigliamento sportivo"],
        "Svago e cultura": ["Cinema e teatro", "Concerti ed eventi", "Musei e mostre", "Libri", "Videogiochi", "Sport e palestra", "Giochi e scommesse", "Hobby"],
        "Viaggi": ["Voli", "Alloggi", "Traghetti e crociere", "Agenzie e pacchetti", "Noleggio auto", "Attività e visite", "Assicurazione viaggio"],
        "Tecnologia": ["Elettronica", "Telefoni e accessori", "App e servizi digitali", "Riparazioni"],
        "Regali": ["Regali", "Donazioni"],
        "Istruzione": ["Scuola e università", "Corsi e formazione", "Libri e materiale"],
        "Tasse e imposte": ["Imposte", "Bolli", "Multe", "Pratiche e certificati"],
        "Commissioni bancarie": ["Canone", "Commissioni", "Cambio valuta", "Interessi passivi"],
        "Acquisti vari": ["Acquisti online", "Grandi magazzini", "Tabaccheria", "Usato", "Altri negozi"],
        "Animali domestici": ["Veterinario", "Cibo e accessori"],
        "Altro": ["Prestiti e rate", "Assicurazione vita"],
        "Rimborsi": ["Rimborsi da persone", "Rimborsi da negozi", "Rimborsi dal lavoro", "Rimborsi fiscali"],
        "Interessi e dividendi": ["Interessi", "Dividendi e cedole"],
        "Altre entrate": ["Cashback e premi", "Vendite", "Regali ricevuti", "Pensioni e sussidi"],
    ]

    static let reparti = ["Frutta e verdura", "Carne e pesce", "Latticini e uova", "Pane e cereali", "Dispensa",
                          "Surgelati e pronti", "Dolci e snack", "Bevande", "Alcolici"]

    /// Sottocategorie da proporre per una categoria (vuoto se l'ha creata l'utente).
    static func voci(per categoria: Categoria?) -> [String] {
        (DatiIniziali.categorieSpesa.map(\.0) + DatiIniziali.categorieEntrata.map(\.0)).filter { DatiIniziali.è(categoria, $0) }.flatMap { sottocategorie[$0] ?? [] }
    }

    /// Nome da mostrare: tradotto se è una voce della tassonomia, com'è se l'ha scritta l'utente.
    static func mostra(_ sottocategoria: String) -> String { DatiIniziali.localizzato(sottocategoria) }
}
