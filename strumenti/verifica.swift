import Foundation

/// Esegue tutti i controlli della logica (vedi strumenti/verifica.sh). Un controllo che non torna ferma il programma.
@main struct Verifica {
    static func main() async throws {
        setvbuf(stdout, nil, _IONBF, 0)   // se un controllo si ferma, si vede dove si era arrivati
        let argomenti = CommandLine.arguments.dropFirst()
        URLSession.serverFinto = ProvaCaos.Rete.self   // nessuna prova esce dal Mac; `ProvaVita` ha i suoi server
        if argomenti.contains("-caos") { return await ProvaCaos.conArgomenti(Array(argomenti)) }
        if let i = argomenti.firstIndex(of: "-classificatore") { return ProvaClassificatore.esegui(cartella: argomenti[i + 1]) }
        if let i = argomenti.firstIndex(of: "-vita") { return try await ProvaVita.esegui(cartella: argomenti[i + 1]) }
        if let i = argomenti.firstIndex(of: "-documenti") { return await ProvaDocumenti.esegui(Array(argomenti[(i + 1)...])) }
        if let i = argomenti.firstIndex(of: "-dati") { return try ProvaDati.esegui(cartella: argomenti[i + 1], file: Array(argomenti[(i + 2)...])) }
        if let i = argomenti.firstIndex(of: "-solo") {   // una prova sola, mentre ci si lavora
            switch argomenti[i + 1] {
            case "broker": return FileBroker.autoverifica()
            case "estratto": return ImportEstratto.autoverifica()
            case "parser": return ParserEstratto.autoverifica()
            case "classificatore": return Classificatore.autoverifica()
            case "pac": return await PAC.autoverifica()
            case "arrivi": return try Arrivi.autoverifica()
            case "abbinamento": return Abbinamento.autoverifica()
            case "notifiche": return LetturaNotifica.autoverifica()
            case "rate": return ContrattoRate.autoverifica()
            case "cedolino": ArchivioCedolini.autoverifica(); return Cedolino.autoverifica()
            case "pensione": return ResocontoPensione.autoverifica()
            case "ricorrenti": return Ricorrenti.autoverifica()
            case "inflazione": return CalcoloInflazione.autoverifica()
            case "pagamenti":
                UserDefaults.standard.set(1.07, forKey: "cambio.CHF")   // nel giro intero c'è già
                return Pagamenti.autoverifica()
            case let altra: fatalError("prova sconosciuta: \(altra)")
            }
        }
        if argomenti.contains("-scontrini") { return ProvaScontrini.esegui() }
        if let i = argomenti.firstIndex(of: "-estratti") { return await ProvaEstratti.esegui(Array(argomenti[(i + 1)...])) }
        if argomenti.contains("-bloccoFaceID") { return ProveSicurezza.conArgomenti() }
        if let i = argomenti.firstIndex(of: "-pagamenti") {
            let semi = argomenti[i + 1].split(separator: "-").compactMap { UInt64($0) }
            return ProvaPagamenti.esegui(semi: semi[0]...semi[semi.count - 1], giorni: 365)
        }
        ParserScontrino.autoverifica()
        RepartiScontrino.autoverifica()
        await FotoScontrino.autoverifica()
        ProvaScontrini.autoverifica()
        SalvataggioScansione.autoverifica()
        await CodaScontrini.autoverifica()
        IntelligenzaScontrino.autoverifica()
        ParserEstratto.autoverifica()
        try VerificaJWT.autoverifica()
        CalcoliConsigli.autoverifica()
        CalcoliInvestimenti.autoverifica()
        CalcoloInflazione.autoverifica()
        ISTAT.autoverifica()
        Portafoglio.autoverifica()
        await PAC.autoverifica()
        RiepilogoInvestimenti.autoverifica()
        FileBroker.autoverifica()
        ResocontoPensione.autoverifica()
        ArchivioCedolini.autoverifica()
        Cedolino.autoverifica()
        ContrattoRate.autoverifica()
        GeneratoreRicorrenze.autoverifica()
        Ricorrenti.autoverifica()
        Previsione.autoverifica()
        Categorie.autoverifica()
        Obiettivi.autoverifica()
        Classificatore.autoverifica()
        await RiepilogoMese.autoverifica()
        Correzioni.autoverifica()
        RiepilogoPanoramica.autoverifica()
        ControlloMese.autoverifica()
        await Avvisi.autoverifica()
        Rimborsi.autoverifica()
        Consigli.autoverifica()
        await ProvaNumeri.autoverifica()
        Abbinamento.autoverifica()
        Riconoscimento.autoverifica()
        try await EnableBanking.autoverifica()
        await Sincronizzazione.autoverifica()
        await Collegamento.autoverifica()
        await ProvaBanche.esegui()
        try FileDaFuori.autoverifica()
        try Arrivi.autoverifica()
        ImportEstratto.autoverifica()
        Conti.autoverifica()
        Valute.autoverifica()
        Contanti.autoverifica()
        try ProvaCasella.autoverifica()
        LetturaNotifica.autoverifica()
        Pagamenti.autoverifica()
        ProvaPagamenti.esegui()
        await ProvaCaos.autoverifica()
        await EsercentiIA.autoverifica()
        try await ProveSicurezza.esegui()
        Motore730.autoverifica()
        ArchivioFiscale.autoverifica()
        ProvaFogli.autoverifica()
        ProvaCU.autoverifica()
        ProvaFisco.autoverifica()
        ArchivioEsercenti.autoverifica()
        print("TUTTO OK")
    }
}
