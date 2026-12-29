import Foundation
import SwiftData

/// Dati inventati per fotografare le pagine del 730 (vedi `FISCO` in strumenti/fotografa.sh): "completo" = CU, file del Sistema TS, affitto, estero;
/// "debito" = due datori, "insieme" = anche negli stessi giorni; altrimenti restano solo i movimenti di esempio.
enum DemoFisco {
    static func carica(_ quale: String, in ctx: ModelContext) {
        let anno = Fisco.annoDaPreparare()
        func g(_ m: Int, _ d: Int) -> Date { calendario.date(from: DateComponents(year: anno, month: m, day: d, hour: 12))! }
        func paga(_ data: Date, _ importo: Double, _ nome: String, _ categoria: String, _ sotto: String, _ conto: Conto?) -> Movimento {
            let m = Movimento(data: data, importo: -importo, tipo: .spesa, titolo: nome, origine: .banca, stato: .confermato)
            ctx.insert(m)
            (m.conto, m.categoria, m.sottocategoria, m.chiave) = (conto, Classificatore.categoria(nome: categoria, in: ctx), sotto, Classificatore.chiave(nome))
            return m
        }
        let conti = (try? ctx.fetch(FetchDescriptor<Conto>())) ?? [], corrente = conti.first { $0.tipo == .corrente }, contanti = conti.first { $0.tipo == .contanti }
        _ = paga(g(2, 11), 420, "Studio Dentistico Verdi", "Salute", "Dentista", corrente)
        _ = paga(g(9, 23), 180, "Studio Dentistico Verdi", "Salute", "Dentista", corrente)
        _ = paga(g(10, 5), 70, "Psicologa Neri", "Salute", "Psicologo", contanti)
        _ = paga(g(5, 9), 95, "Ambulatorio Veterinario", "Animali domestici", "Veterinario", corrente)
        _ = paga(g(6, 2), 60, "Emergency", "Regali", "Donazioni", corrente)
        let ottica = paga(g(3, 8), 230, "Ottica Rossi", "Salute", "Ottica", corrente)
        guard !quale.isEmpty else { return }

        for d in SpeseFiscali.domande(Contabilita.movimenti(anno: anno, in: ctx), familiari: false) where [.cura, .abbonamento, .affitto, .veterinario].contains(d.tipo) {
            SpeseFiscali.rispondi(d, voce: d.tipo.risposte[0].voce ?? "no", in: ctx)
        }
        ottica.voceFiscale = "sanitarie"
        func documento(_ m: Int, _ d: Int, _ chi: String, _ totale: Decimal, _ voci: [(String, Decimal)], tracciato: Bool = true) -> DocumentoTS {
            DocumentoTS(id: "\(m)-\(d)-\(chi)", pagamento: calendario.startOfDay(for: g(m, d)), numero: "\(m)\(d)", erogatore: chi, partitaIva: "01234567890", tracciato: tracciato, totale: totale, voci: voci.map { .init(tipo: $0.0, importo: $0.1) })
        }
        Fisco.importa([documento(2, 11, "STUDIO DENTISTICO VERDI", 420, [("SR - Visita o intervento di specialistica", 420)]), documento(9, 22, "STUDIO DENTISTICO VERDI", 180, [("SR - Visita o intervento di specialistica", 180)], tracciato: false),
                       documento(4, 14, "FARMACIA DEL CORSO", Decimal(string: "31.4")!, [("FC - Farmaco", Decimal(string: "22.9")!), ("AA - Altre spese", Decimal(string: "8.5")!)]), documento(7, 3, "ASL CITTA DI ESEMPIO", 36, [("TK - Ticket", 36)], tracciato: false)], in: ctx)
        var d = ArchivioFiscale.dati(anno, in: ctx)
        if ["debito", "insieme"].contains(quale) {
            func meta(_ giorni: Decimal, _ ritenute: String, _ lavoro: String, _ cuneo: String) -> CU {
                let r = Decimal(string: ritenute)!, l = Decimal(string: lavoro)!, c = Decimal(string: cuneo)!
                return CU(punti: [1: 30_000, 6: giorni, 21: r, 361: 7_100, 367: l, 368: c, 374: l + c, 375: r, 390: 2, 718: 1, 719: 30_000, 721: giorni, 724: 2])
            }
            d.cu = [meta(182, "5670.59", "930.78", "498.63"), meta(183, "5662.98", "935.65", "501.37")]
            if quale == "insieme" { d.cu[1].insieme = true }
        } else {
            d.cu = [CU(punti: [1: 24_000, 6: 365, 14: 24_000, 21: 2_244, 22: 350, 26: 60, 27: 130, 29: 57, 361: 5_520, 367: Decimal(string: "2276.05")!, 368: 1_000, 374: Decimal(string: "3276.05")!, 375: Decimal(string: "2243.95")!, 390: 2, 718: 1, 719: 24_000, 721: 365, 724: 2])]
            if quale == "sbagliata" { d.cu[0][1] = 42_000 }
        }
        d.situazione.inAffitto = true
        d.situazione.annoNascita = anno - 27
        d.situazione.affitto = .init(dal: calendario.date(from: DateComponents(year: anno - 1, month: 9, day: 1)), canone: 9_000, casaDeiGenitori: false)
        ArchivioFiscale.salva(d, anno: anno, in: ctx)
        // un conto estero sopra la soglia e una previdenza svizzera
        let estero = Conto(nome: "Conto Baltico", tipo: .corrente, istituto: "Banca Baltica", saldoIniziale: 7_200, ordine: 9)
        ctx.insert(estero)
        (estero.iban, estero.paese, estero.sostitutoImposta) = ("LT121000011101001000", "LT", "no")
        for m in 1...12 where g(m, 2) < Date() {
            let x = Movimento(data: g(m, 2), importo: 25, tipo: .giroconto, titolo: "Ricarica", origine: .manuale, stato: .confermato)
            ctx.insert(x)
            x.conto = estero
        }
        try? ctx.save()
    }
}
