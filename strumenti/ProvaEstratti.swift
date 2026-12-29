import Foundation
import PDFKit
import SwiftData

/// Estratti veri letti come fa l'app: strumenti/verifica.sh -estratti <file>… [-righe]
/// Senza -righe stampa solo quante righe ha letto e se i saldi tornano: niente negozi, importi o numeri di conto nel Terminale.
/// Con -insieme li importa tutti in un database vuoto, come farebbe l'utente, e controlla che pagare una carta non conti due volte.
enum ProvaEstratti {
    static func esegui(_ argomenti: [String]) async {
        let righe = argomenti.contains("-righe")
        if argomenti.contains("-insieme") { return await insieme(argomenti.filter { !$0.hasPrefix("-") }, righe: righe) }
        for f in argomenti where !f.hasPrefix("-") {
            let url = URL(fileURLWithPath: f)
            guard let (letto, pagine) = leggi(url) else { print("\(f): non si legge, o ha una password"); continue }
            let e = letto.estratto, b = BancoDiProva()
            let classificate = e.righe.map { ImportEstratto.dati($0, carta: e.carta || !e.emittente.isEmpty) }.map { Classificatore.suggerisci($0, con: Schedario(b.ctx)) }
            print("""
            \n\(url.lastPathComponent): \(pagine > 0 ? "\(pagine) pagine" : "tabella")
              di chi: \(e.emittente.isEmpty ? "una banca" : "una carta conosciuta")\(e.carta ? ", carta di credito" : "")\(letto.colonne?.invertiSegno == true ? ", segno al contrario" : ""), valuta \(Set(e.righe.compactMap(\.valuta)).sorted().joined(separator: " ")), cifre \(e.cifre.isEmpty ? "no" : "sì"), IBAN \(e.iban == nil ? "no" : "sì")
              periodo: \(e.dal.map(EnableBanking.giornoISO) ?? "?") – \(e.al.map(EnableBanking.giornoISO) ?? "?"), righe dal \(e.righe.map(\.data).min().map(EnableBanking.giornoISO) ?? "?") al \(e.righe.map(\.data).max().map(EnableBanking.giornoISO) ?? "?")
              righe: \(e.righe.count) (\(e.righe.count { $0.importo > 0 }) in entrata), da guardare \(e.sospette.count), non lette \(letto.nonLette)
              saldi: iniziale \(e.saldoIniziale == nil ? "no" : "sì"), finale \(e.saldoFinale == nil ? "no" : "sì"), \(e.quadra.map { $0 ? "TORNANO" : "NON tornano" } ?? "non si possono controllare")
              riconosciute: \(classificate.count { $0.fonte != .segno }) su \(classificate.count)
            """)
            if righe {
                print("  saldi \(e.saldoIniziale ?? .nan) → \(e.saldoFinale ?? .nan), manca \(e.differenza(e.righe.map(\.importo)) ?? .nan)")
                for (r, s) in zip(e.righe, classificate) { print("  \(EnableBanking.giornoISO(r.data)) \(r.importo) «\(r.descrizione)» [\(r.dettaglio)] → \(s.titolo) · \(s.categoria?.nome ?? s.tipo.rawValue) · \(s.sottocategoria) [\(s.fonte.rawValue)]") }
                for s in e.sospette { print("  ? \(s)") }
            }
        }
    }

    /// Come `ImportaEstrattoView`.
    private static func leggi(_ url: URL) -> (EstrattoLetto, pagine: Int)? {
        guard let dati = try? Data(contentsOf: url) else { return nil }
        let nome = url.deletingPathExtension().lastPathComponent
        if let pdf = PDFDocument(data: dati) {
            guard !pdf.isLocked else { return nil }
            var letto = EstrattoLetto(nomeFile: nome)
            letto.estratto = ParserEstratto.leggi((0..<pdf.pageCount).compactMap { pdf.page(at: $0).map(ParserEstratto.righeVisive) }.joined(separator: "\n"))
            letto.firma = ImportEstratto.firma(letto.estratto)
            return (letto, pdf.pageCount)
        }
        var letto = ImportEstratto.leggi(testo: ParserEstratto.decodifica(dati), nomeFile: nome, in: BancoDiProva().ctx).letto
        if letto.firma.isEmpty { letto.firma = ImportEstratto.firma(letto.estratto) }
        return (letto, 0)
    }

    /// Tutti i file nello stesso database, nell'ordine dato.
    private static func insieme(_ file: [String], righe: Bool) async {
        let b = BancoDiProva()
        for f in file {
            guard let (letto, _) = leggi(URL(fileURLWithPath: f)) else { print("\(f): non si legge"); continue }
            let (conto, sicuro) = ImportEstratto.conto(per: letto, in: b.ctx), voci = ImportEstratto.voci(letto, su: conto, in: b.ctx)
            let i = ImportEstratto.importa(letto, voci, su: conto, in: b.ctx)
            await Automatismi.esegui(in: b.ctx)
            print("\(letto.nomeFile): \(i.righe) movimenti su \(sicuro ? "un conto già noto" : "un conto nuovo") (\(conto.tipo.etichetta))")
        }
        let pagamenti = b.movimenti.filter { $0.tipo == .giroconto && $0.importo < 0 && Abbinamento.altraMeta(di: $0, in: b.ctx)?.conto?.tipo == .carta }
        let doppi = b.movimenti.filter { m in m.tipo == .spesa && m.conto?.tipo != .carta && ArchivioEsercenti.marchio(nome: LetturaMovimento(DatiMovimento(m)).parole, testo: LetturaMovimento(DatiMovimento(m)).base, bonifico: true)?.emittente == true }
        print("pagamenti di carte diventati spostamenti: \(pagamenti.count)" + (righe ? " \(pagamenti.map { "\(EnableBanking.giornoISO($0.data)) \($0.importo) → \(Abbinamento.altraMeta(di: $0, in: b.ctx)?.conto?.nome ?? "")" })" : ""))
        print("pagamenti di carte che contano ancora come spese: \(doppi.count)" + (righe ? " \(doppi.map { "\(EnableBanking.giornoISO($0.data)) \($0.importo) \($0.titolo)" })" : ""))
        for (mese, suoi) in Dictionary(grouping: b.movimenti, by: { $0.data.inizioMese }).sorted(by: { $0.key < $1.key }) {
            let t = Contabilita.totali(suoi), carte = Contabilita.totali(suoi.filter { $0.conto?.tipo == .carta }).spese
            print("\(mese.meseAnno): spese \(righe ? "\(t.spese.centesimi), di cui con le carte \(carte.centesimi)" : "ok"), entrate \(righe ? "\(t.entrate.centesimi)" : "ok"), spostamenti \(suoi.count { $0.tipo == .giroconto })")
        }
        if righe { for c in (try? b.ctx.fetch(FetchDescriptor<Conto>())) ?? [] where c.tipo != .contanti { print("saldo \(c.nome): \(Contabilita.saldoInValuta(c).centesimi) \(c.valuta)") } }
    }
}
