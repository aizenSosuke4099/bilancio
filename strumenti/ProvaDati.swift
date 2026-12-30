import Foundation
import PDFKit
import SwiftData

/// Che cosa cambierebbe nei dati veri con il codice di adesso: `strumenti/verifica.sh -dati <cartella>`, dove la cartella è «Bilancio» copiata dal
/// telefono (Library/Application Support), seguita dai file da importare per vedere che cosa farebbero. Lavora su una copia e non scrive niente lì. I dati e
/// ciò che stampa sono privati: mai nel progetto.
enum ProvaDati {
    static func esegui(cartella: String, file: [String] = []) throws {
        let copia = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: cartella), to: copia)
        defer { try? FileManager.default.removeItem(at: copia) }
        let ctx = ModelContext(try Persistenza.apri(copia))
        func tutti() -> [Movimento] { (try? ctx.fetch(FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)]))) ?? [] }
        func com(_ m: Movimento) -> String { "\(m.tipo) · \([m.categoria?.nome ?? "—", m.sottocategoria].filter { !$0.isEmpty }.joined(separator: "/")) · «\(m.titolo)»\(m.coppia.isEmpty ? "" : " ⇄")" }
        func mesi() -> [(Date, Contabilita.Totali)] { Dictionary(grouping: tutti()) { $0.data.inizioMese }.mapValues { Contabilita.totali($0) }.sorted { $0.key < $1.key } }
        func incerti() -> Int { tutti().count(where: \.daRiconoscere) }
        func soli() -> Int { tutti().count { $0.tipo == .giroconto && $0.coppia.isEmpty } }

        let prima = Dictionary(uniqueKeysWithValues: tutti().map { ($0.persistentModelID, com($0)) }), mesiPrima = mesi(), incertiPrima = incerti(), soliPrima = soli()
        let cambiati = Classificatore.rileggiIncerti(in: ctx, versione: UUID().uuidString)
        let diversi = Dictionary(grouping: tutti().compactMap { m in prima[m.persistentModelID].flatMap { $0 == com(m) ? nil : $0 + "\n      → " + com(m) } }) { $0 }.mapValues(\.count)
        for (riga, n) in diversi.sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) { print("\(n)× \(riga)") }
        print("\nriletti: \(cambiati) cambiati; da riconoscere \(incertiPrima) → \(incerti()); spostamenti senza l'altra metà \(soliPrima) → \(soli()); movimenti \(prima.count) → \(tutti().count)")
        for (a, b) in zip(mesiPrima, mesi()) where a.1.spese != b.1.spese || a.1.entrate != b.1.entrate {
            print("\(a.0.meseAnno): spese \(a.1.spese.centesimi) → \(b.1.spese.centesimi), entrate \(a.1.entrate.centesimi) → \(b.1.entrate.centesimi)")
        }
        let broker = ((try? ctx.fetch(FetchDescriptor<Conto>())) ?? []).filter(Portafoglio.èBroker), saldi = broker.map { Contabilita.saldo($0).centesimi }
        FileBroker.pareggia(in: ctx)
        for (c, s) in zip(broker, saldi) { print("«\(c.nome)»: saldo \(s) → \(Contabilita.saldo(c).centesimi)") }
        let primaPayPal = Contabilita.totali(tutti())
        for _ in 1...2 { Abbinamento.pareggiaPayPal(in: ctx) }
        let dopoPayPal = Contabilita.totali(tutti())
        print("PayPal: spese \(primaPayPal.spese.centesimi) → \(dopoPayPal.spese.centesimi), entrate \(primaPayPal.entrate.centesimi) → \(dopoPayPal.entrate.centesimi)")
        for f in file where f != "-righe" {
            let pdf = f.hasSuffix(".pdf") ? PDFDocument(url: URL(fileURLWithPath: f)).flatMap { FileBroker.leggi($0, nomeFile: "estratto") } : nil
            let letto = try pdf ?? ImportEstratto.leggi(testo: ParserEstratto.decodifica(try Data(contentsOf: URL(fileURLWithPath: f))), nomeFile: URL(fileURLWithPath: f).deletingPathExtension().lastPathComponent, in: ctx).letto
            let (conto, sicuro) = ImportEstratto.conto(per: letto, in: ctx), voci = ImportEstratto.voci(letto, su: conto, in: ctx)
            print("\n\(f.split(separator: "/").last ?? ""): \(letto.estratto.righe.count) righe, \(letto.nonLette) non lette, \(letto.senzaSoldi) senza soldi → \(conto.nome) (\(conto.modelContext == nil ? "nuovo" : sicuro ? "riconosciuto" : "forse"))")
            print("  dal \(letto.dal.breve) al \(letto.al.breve), saldi: \(letto.estratto.quadra.map { $0 ? "tornano" : "NON tornano" } ?? "non ci sono")")
            for (stato, n) in Dictionary(grouping: voci) { "\($0.stato)".prefix(9) }.mapValues(\.count).sorted(by: { $0.value > $1.value }) { print("  \(n)× \(stato)") }
            for (tipo, v) in Dictionary(grouping: voci) { "\($0.suggerimento.tipo) · \($0.suggerimento.sottocategoria.isEmpty ? $0.suggerimento.categoria?.nome ?? "—" : $0.suggerimento.sottocategoria)" }.sorted(by: { $0.key < $1.key }) {
                print("  \(tipo): \(v.count) righe, \(v.reduce(0) { $0 + $1.riga.importo }.centesimi)")
            }
            if CommandLine.arguments.contains("-righe") { for v in voci { print("  \(EnableBanking.giornoISO(v.riga.data)) \(v.riga.importo) \(v.suggerimento.tipo)/\(v.suggerimento.categoria?.nome ?? "—")/\(v.suggerimento.sottocategoria) «\(v.suggerimento.titolo)» \(v.riga.titoli.map { "\($0.operazione) \($0.quote)" } ?? "") | \(v.riga.descrizione)") } }
            ImportEstratto.importa(letto, voci, su: conto, in: ctx)
            Classificatore.rileggiIncerti(in: ctx)
            PAC.assegna(in: ctx)
            try ctx.save()
            print("  saldo \(Contabilita.saldo(conto).centesimi); spostamenti senza l'altra metà \(soli())")
        }
        PAC.creaProdotti(in: ctx)
        PAC.assegna(in: ctx)
        for s in try ctx.fetch(FetchDescriptor<Strumento>(sortBy: [SortDescriptor(\.nome)])).sorted(by: { !$0.archiviato && $1.archiviato }) {
            let storia = Portafoglio.Storia(s)
            print("  \(s.archiviato ? "archiviato " : "")\(s.tipo) «\(s.nome)» \(s.piattaforma): quote \(Portafoglio.quote(s).quote), vale \(storia.valoreOggi.centesimi), versato \(storia.versato.centesimi), guadagno \(storia.guadagno.centesimi)")
        }
        for d in PAC.daAssegnare(in: ctx) { print("  da assegnare «\(d.titolo)»: \(d.movimenti.count), \(d.importo().centesimi)") }
    }
}
