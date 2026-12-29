import Foundation
import SwiftData

/// Segna da solo i pagamenti fissi scritti a mano che nessuna banca porterà: quelli in contanti. Gira all'apertura dell'app.
enum GeneratoreRicorrenze {

    static func genera(in context: ModelContext, oggi: Date = Date()) {
        let ricorrenze = (try? context.fetch(FetchDescriptor<Ricorrenza>(predicate: #Predicate { $0.attiva && !$0.automatica && !$0.ignorata }))) ?? []
        for r in ricorrenze {
            guard let conto = r.conto, segna(conto, in: context) else { continue }
            for data in dateDovute(ultimaGenerazione: r.ultimaGenerazione, ogniMesi: r.ogniMesi, giorno: r.giorno, oggi: oggi) {
                r.ultimaGenerazione = data.inizioMese
                // l'utente l'ha già segnato a mano: lo collego invece di contarlo due volte
                let giaSegnato = Contabilita.movimenti(da: data.aggiungendo(giorni: -Abbinamento.giorniTolleranza),
                                                       a: data.aggiungendo(giorni: Abbinamento.giorniTolleranza + 1), in: context).first { m in
                    m.ricorrenza == nil && m.conto?.persistentModelID == conto.persistentModelID && abs(Abbinamento.nelConto(m) - r.importo) < 0.011
                }
                if let giaSegnato {
                    giaSegnato.ricorrenza = r
                    continue
                }
                let m = Movimento(data: data, importo: r.importo, tipo: r.tipo, titolo: r.nome, origine: .ricorrente,
                                  stato: .confermato, conto: conto, categoria: r.categoria)
                Contabilita.imposta(m, importoInValuta: r.importo, valuta: conto.valuta)   // l'importo è nella valuta del conto
                m.sottocategoria = r.sottocategoria
                m.ricorrenza = r
                context.insert(m)
            }
        }
        try? context.save()
    }

    /// Conti che si tengono a mano. Su quelli collegati, sulle carte e su quelli con un estratto il pagamento lo porta la banca.
    static func segna(_ conto: Conto, in context: ModelContext) -> Bool {
        if conto.tipo == .contanti { return true }
        guard conto.ebAccountUid == nil, conto.tipo != .carta, conto.profiliImport.isEmpty else { return false }
        let id = conto.persistentModelID
        return ((try? context.fetchCount(FetchDescriptor<Movimento>(predicate: #Predicate { $0.conto?.persistentModelID == id && $0.idEsterno != nil }))) ?? 0) == 0
    }

    /// Giorni in cui la ricorrenza va segnata: dal mese dopo l'ultima volta (ogni `ogniMesi`), oppure dal mese corrente se è la prima,
    /// fino a oggi. Il giorno si ferma all'ultimo del mese (31 → 28 febbraio).
    static func dateDovute(ultimaGenerazione: Date?, ogniMesi: Int, giorno: Int, oggi: Date) -> [Date] {
        let passo = max(ogniMesi, 1), fine = calendario.startOfDay(for: oggi)
        var mese = ultimaGenerazione.map { $0.inizioMese.aggiungendo(mesi: passo) } ?? oggi.inizioMese
        var date: [Date] = []
        while mese <= fine {
            let data = Ricorrenti.data(giorno, delMese: mese)
            guard data <= fine else { break }
            date.append(data)
            mese = mese.aggiungendo(mesi: passo)
        }
        return date
    }
}

// MARK: - Self-check (avvio con `-verifica`)
#if DEBUG
extension GeneratoreRicorrenze {
    private static func g(_ a: Int, _ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: d))! }

    @MainActor static func autoverifica() {
        do { try verifica() } catch { fatalError("Ricorrenze: \(error)") }
    }

    private static func verifica() throws {
        // date dovute
        precondition(GeneratoreRicorrenze.dateDovute(ultimaGenerazione: g(2026, 1, 1), ogniMesi: 1, giorno: 31, oggi: g(2026, 4, 15)) == [g(2026, 2, 28), g(2026, 3, 31)])
        precondition(GeneratoreRicorrenze.dateDovute(ultimaGenerazione: nil, ogniMesi: 1, giorno: 10, oggi: g(2026, 4, 15)) == [g(2026, 4, 10)])
        precondition(GeneratoreRicorrenze.dateDovute(ultimaGenerazione: nil, ogniMesi: 1, giorno: 20, oggi: g(2026, 4, 15)).isEmpty)
        precondition(GeneratoreRicorrenze.dateDovute(ultimaGenerazione: g(2026, 1, 1), ogniMesi: 3, giorno: 1, oggi: g(2026, 7, 5)) == [g(2026, 4, 1), g(2026, 7, 1)])
        precondition(GeneratoreRicorrenze.dateDovute(ultimaGenerazione: g(2026, 4, 1), ogniMesi: 1, giorno: 15, oggi: g(2026, 4, 30)).isEmpty)

        let b = BancoProva(), contanti = DatiIniziali.contoContanti(in: b.ctx), banca = b.conto("Banca", sync: g(2026, 4, 15), saldo: 100), carta = b.conto("Carta", .carta)
        func ricorrenza(_ nome: String, _ importo: Double, giorno: Int, conto: Conto?) -> Ricorrenza {
            let r = Ricorrenza(nome: nome, importo: importo, tipo: .spesa, giorno: giorno)
            b.ctx.insert(r)
            r.ultimaGenerazione = g(2026, 1, 1)
            r.conto = conto
            return r
        }
        let nuoto = ricorrenza("Corso di nuoto", -45, giorno: 31, conto: contanti), pulizie = ricorrenza("Pulizie", -60, giorno: 10, conto: contanti)
        ricorrenza("In pausa", -40, giorno: 1, conto: contanti).attiva = false
        ricorrenza("Trovata dall'app", -12.99, giorno: 5, conto: contanti).automatica = true
        _ = [ricorrenza("Sul conto collegato", -20, giorno: 5, conto: banca), ricorrenza("Sulla carta", -20, giorno: 5, conto: carta), ricorrenza("Senza conto", -20, giorno: 5, conto: nil)]
        // le pulizie di marzo l'utente le ha già segnate: si collegano, non si raddoppiano
        let segnato = Movimento(data: g(2026, 3, 9), importo: -60, tipo: .spesa, titolo: "Signora delle pulizie", origine: .manuale, stato: .confermato)
        b.ctx.insert(segnato)
        segnato.conto = contanti

        genera(in: b.ctx, oggi: g(2026, 4, 15))
        genera(in: b.ctx, oggi: g(2026, 4, 15)) // seconda volta: niente di nuovo
        let generati = try b.ctx.fetch(FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])).filter { $0.origine == .ricorrente }
        precondition(generati.map(\.data) == [g(2026, 2, 10), g(2026, 2, 28), g(2026, 3, 31), g(2026, 4, 10)], "\(generati.map(\.data))")
        precondition(generati.allSatisfy { !$0.daConfermare && $0.conto === contanti && ($0.ricorrenza === nuoto || $0.ricorrenza === pulizie) })
        precondition(segnato.ricorrenza === pulizie && nuoto.ultimaGenerazione == g(2026, 3, 1))
        print("GeneratoreRicorrenze.autoverifica OK")
    }
}

#endif
