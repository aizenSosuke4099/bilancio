import Foundation
import SwiftData

/// Quanto si possiede in ogni valuta, tra conti e investimenti, e quanto vale adesso in euro.
enum Valute {
    /// Quelle con un cambio ufficiale BCE, le più usate per prime. Dalla banca ne può arrivare qualunque altra.
    static let conosciute = ["EUR", "CHF", "USD", "GBP", "AUD", "BRL", "CAD", "CNY", "CZK", "DKK", "HKD", "HUF", "IDR", "ILS", "INR", "ISK", "JPY", "KRW", "MXN", "MYR", "NOK", "NZD", "PHP", "PLN", "RON",
                             "SEK", "SGD", "THB", "TRY", "ZAR"]

    /// "Franco svizzero".
    static func nome(_ valuta: String) -> String {
        let n = Locale.current.localizedString(forCurrencyCode: valuta) ?? valuta
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    /// "1 CHF = 1,0702 €"
    static func scritto(_ cambio: Double, di valuta: String, in altra: String = "EUR") -> String {
        "1 \(valuta) = \(cambio.formatted(.currency(code: altra).precision(.significantDigits(5))))"
    }

    // MARK: Quanto ce n'è

    struct Saldo: Identifiable {
        let valuta: String
        /// Nella valuta: i conti, col debito delle carte in meno.
        var conti = 0.0
        /// Nella valuta: ciò che è quotato o si valuta in quella.
        var investimenti = 0.0
        var id: String { valuta }
        var totale: Double { conti + investimenti }
        /// nil finché il cambio non è mai arrivato: un numero inventato è peggio di nessuno.
        var euro: Double? { Portafoglio.cambioNoto(valuta).map { totale * $0 } }
    }

    /// Prima gli euro, poi da chi vale di più. Insieme fanno il patrimonio di oggi.
    static func saldi(in context: ModelContext) -> [Saldo] {
        var s: [String: Saldo] = [:]
        for c in (try? context.fetch(FetchDescriptor<Conto>(predicate: #Predicate { !$0.archiviato }))) ?? [] { s[c.valuta, default: Saldo(valuta: c.valuta)].conti += Contabilita.saldoInValuta(c) }
        for i in (try? context.fetch(FetchDescriptor<Strumento>(predicate: #Predicate { !$0.archiviato }))) ?? [] { s[i.valuta, default: Saldo(valuta: i.valuta)].investimenti += Portafoglio.valore(i) }
        s["EUR", default: Saldo(valuta: "EUR")].investimenti += PAC.daAssegnare(in: context).reduce(0) { $0 + $1.importo() }   // versati, e non ancora su uno strumento
        return s.values.filter { $0.conti.centesimi != 0 || $0.investimenti.centesimi != 0 }.sorted { ($0.valuta == "EUR" ? 0 : 1, -($0.euro ?? 0), $0.valuta) < ($1.valuta == "EUR" ? 0 : 1, -($1.euro ?? 0), $1.valuta) }
    }

    // MARK: Cambi fatti

    /// Soldi passati tra due conti propri in valute diverse.
    struct Cambio: Identifiable {
        let uscita, entrata: Movimento
        /// In euro, rispetto al cambio ufficiale di quel giorno.
        let costo: Double
        var id: PersistentIdentifier { uscita.persistentModelID }

        /// Quanto è costata, o quanto ha reso, un'unità di `valuta`: ciò che si è ottenuto davvero, commissioni comprese.
        func ottenuto(_ valuta: String) -> (cambio: Double, altra: String) {
            let (sua, altra) = uscita.conto?.valuta == valuta ? (uscita, entrata) : (entrata, uscita)
            return (abs(Abbinamento.nelConto(altra) / Abbinamento.nelConto(sua)), altra.conto?.valuta ?? "EUR")
        }
    }

    /// I cambi da o verso `valuta`, dal più recente.
    static func cambi(_ valuta: String, in context: ModelContext) -> [Cambio] {
        let giroconto = TipoMovimento.giroconto.rawValue
        let meta = (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.tipoRaw == giroconto && $0.coppia != "" }))) ?? []
        let prefisso = Abbinamento.prefissoCambio   // non dalla categoria: l'utente può cambiarla
        let costi = Dictionary(((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno?.starts(with: prefisso) == true }))) ?? []).map { ($0.idEsterno!, -$0.importo) },
                               uniquingKeysWith: +)
        return Dictionary(grouping: meta, by: \.coppia).compactMap { coppia, due in
            guard due.count == 2, let u = due.first(where: { $0.importo < 0 }), let e = due.first(where: { $0.importo > 0 }), let da = u.conto?.valuta, let a = e.conto?.valuta, da != a, da == valuta || a == valuta else { return nil }
            return Cambio(uscita: u, entrata: e, costo: costi[Abbinamento.prefissoCambio + coppia] ?? 0)
        }.sorted { $0.uscita.data > $1.uscita.data }
    }
}

#if DEBUG
extension Valute {
    static func autoverifica() {
        let prima = UserDefaults.standard.object(forKey: "cambio.CHF")
        defer { UserDefaults.standard.set(prima, forKey: "cambio.CHF") }
        Portafoglio.salvaCambio("CHF", 1.08)
        let b = BancoDiProva(), corrente = b.conto("Corrente"), franchi = b.conto("Svizzero", valuta: "CHF"), dollari = b.conto("Dollari", valuta: "XXA"), carta = b.conto("Carta", .carta)
        (corrente.saldoBanca, franchi.saldoBanca, dollari.saldoBanca, carta.saldoBanca) = (1000, 500, 20, -150)
        let previdenza = Strumento(nome: "Previdenza", isin: "", tipo: .fondo, piattaforma: "Svizzera", valuta: "CHF")
        b.ctx.insert(previdenza)
        let valore = Valutazione(data: BancoDiProva.giorno(2027, 1, 1), valore: 7000)
        b.ctx.insert(valore)
        valore.strumento = previdenza
        let s = saldi(in: b.ctx)
        // le carte pesano in meno; di una valuta senza cambio si dice quanto ce n'è, non quanto vale
        precondition(s.map(\.valuta) == ["EUR", "CHF", "XXA"] && s[0].totale == 850 && s[1].conti == 500 && s[1].investimenti == 7000 && s[1].euro?.centesimi == 8100 && s[2].totale == 20 && s[2].euro == nil, "\(s)")
        dollari.saldoBanca = 0
        precondition(saldi(in: b.ctx).reduce(0) { $0 + ($1.euro ?? 0) }.centesimi == (Contabilita.liquidita(in: b.ctx) + Contabilita.investimenti(in: b.ctx)).centesimi, "la somma è il patrimonio")

        // un cambio segnato a mano sposta i saldi, non è una spesa, e dice quanto è costato: 108 € per 98 franchi, che valgono 105,84 €
        (corrente.saldoBanca, franchi.saldoBanca) = (nil, nil)
        let g = { BancoDiProva.giorno(2027, 2, $0) }
        Conti.cambia(108, da: corrente, 98, a: franchi, il: g(10), in: b.ctx)
        try! b.ctx.save()
        func controlla(_ quando: String) {
            let c = cambi("CHF", in: b.ctx)
            precondition(c.count == 1 && c[0].costo == 2.16 && c[0].ottenuto("CHF").cambio.centesimi == 1.1 && c[0].ottenuto("CHF").altra == "EUR" && cambi("USD", in: b.ctx).isEmpty, "\(quando): \(c.map(\.costo)) \(b.elenco)")
            precondition(Contabilita.saldoInValuta(corrente) == -108 && Contabilita.saldoInValuta(franchi) == 98 && b.totali.spese == 2.16 && b.totali.entrate == 0 && b.movimenti.count == 3, "\(quando): \(b.elenco)")
        }
        controlla("a mano")
        // poi lo porta l'estratto di un conto, e la banca dell'altro: ognuno riconosce la sua metà
        b.arriva(g(11), 98, "GUTSCHRIFT DEVISENGESCHAEFT", franchi, origine: .estratto)
        b.arriva(g(12), -108, "BONIFICO A SVIZZERO", corrente)
        controlla("arrivato dopo")
        // segnato quando c'è già, tutto o a metà: niente si ripete
        Conti.cambia(108, da: corrente, 98, a: franchi, il: g(12), in: b.ctx)
        controlla("segnato due volte")
        let b2 = BancoDiProva(), euro = b2.conto("Corrente"), chf = b2.conto("Svizzero", valuta: "CHF")
        b2.arriva(g(11), -108, "BONIFICO A FAVORE DI ROSSI MARIO", euro)
        precondition(b2.totali.spese == 108)
        Conti.cambia(108, da: euro, 98, a: chf, il: g(10), in: b2.ctx)
        try! b2.ctx.save()
        precondition(b2.movimenti.count == 3 && b2.totali.spese == 2.16 && Contabilita.saldoInValuta(euro) == -108 && Contabilita.saldoInValuta(chf) == 98, b2.elenco)
        // eliminata una metà, l'altra, che ha portato l'estratto, resta e torna ciò che era; il costo sparisce
        Contabilita.elimina(b.movimenti.first { $0.conto === corrente }!, in: b.ctx)
        try! b.ctx.save()
        precondition(cambi("CHF", in: b.ctx).isEmpty && b.movimenti.map(\.tipo) == [.entrata], b.elenco)

        func nuovo() -> (b: BancoDiProva, euro: Conto, chf: Conto) { let b = BancoDiProva(); return (b, b.conto("Corrente"), b.conto("Svizzero", valuta: "CHF")) }
        do {   // corretta una metà, il costo la segue, qualunque categoria gli abbia dato l'utente. Eliminata prima che la porti una banca, sparisce anche l'altra
            let (b, euro, chf) = nuovo()
            Conti.cambia(108, da: euro, 98, a: chf, il: g(10), in: b.ctx)
            let uscita = b.movimenti.first { $0.conto === euro }!, aperto = Correzioni.Modifica(uscita)
            var x = aperto
            (x.importo, x.data) = (-110, g(11))
            Correzioni.salva(x, aperto: aperto, perTutti: false, in: uscita, context: b.ctx)
            let costo = b.movimenti.first { $0.conto == nil }!
            costo.sottocategoria = ""
            precondition(costo.importo == -4.16 && costo.data == g(11) && cambi("CHF", in: b.ctx).map(\.costo) == [4.16] && b.totali.spese == 4.16, b.elenco)
            Contabilita.elimina(uscita, in: b.ctx)
            try! b.ctx.save()
            precondition(b.movimenti.isEmpty, b.elenco)
            // eliminato il conto svizzero: l'uscita che la banca aveva portato torna una spesa, quella solo segnata sparisce
            Conti.cambia(108, da: euro, 98, a: chf, il: g(10), in: b.ctx)
            b.arriva(g(11), -108, "BONIFICO A FAVORE DI ROSSI MARIO", euro)
            Conti.cambia(54, da: euro, 49, a: chf, il: g(20), in: b.ctx)
            Conti.elimina(chf, in: b.ctx)
            try! b.ctx.save()
            precondition(b.movimenti.map(\.importo) == [-108] && b.totali.spese == 108, b.elenco)
        }
        do {   // la banca e l'estratto portano cifre un po' diverse, con la commissione o col loro cambio: valgono quelle, e non sono un'altra spesa né un'entrata
            let (b, euro, chf) = nuovo()
            Conti.cambia(1_000, da: euro, 936.5, a: chf, il: g(10), in: b.ctx)
            b.movimenti.first { $0.conto === chf }!.nota = "vacanza"
            b.arriva(g(11), -990, "PAGAMENTO POS KROMAX", euro)
            b.arriva(g(11), 921.2, "GUTSCHRIFT ROSSI MARIO", chf, origine: .estratto)
            b.arriva(g(12), -1_001, "BONIFICO A FAVORE DI ROSSI MARIO", euro)
            try! b.ctx.save()
            precondition(b.movimenti.count == 4 && b.totali.entrate == 0 && b.totali.spese.centesimi == 996.1 && cambi("CHF", in: b.ctx).map(\.costo) == [6.1], b.elenco)
            precondition(Contabilita.saldoInValuta(euro) == -1_991 && Contabilita.saldoInValuta(chf) == 921.2 && b.movimenti.contains { $0.importoOriginale == 921.2 && $0.nota == "vacanza" }, b.elenco)
        }
        do {   // la banca era arrivata prima, con una cifra un po' diversa: può essere di un altro, e resta una spesa. Se l'utente dice che è un giroconto, è quello
            let (b, euro, chf) = nuovo(), prima = b.arriva(g(10), -109, "BONIFICO A FAVORE DI ROSSI MARIO", euro)
            Conti.cambia(108, da: euro, 98, a: chf, il: g(11), in: b.ctx)
            precondition(prima.tipo == .spesa && b.movimenti.count == 4, b.elenco)
            prima.tipo = .giroconto
            Abbinamento.sistema(prima, in: b.ctx)
            try! b.ctx.save()
            precondition(b.movimenti.count == 3 && b.totali.spese.centesimi == 3.16 && cambi("CHF", in: b.ctx).map(\.costo) == [3.16], b.elenco)
        }
        do {   // fatto la sera della vigilia, registrato il 30, e segnato solo dopo: è lo stesso
            let (b, euro, chf) = nuovo(), sera = BancoDiProva.giorno(2026, 12, 24).addingTimeInterval(64_800)
            b.arriva(BancoDiProva.giorno(2026, 12, 30), -108, "BONIFICO A FAVORE DI ROSSI MARIO", euro)
            Conti.cambia(108, da: euro, 98, a: chf, il: sera, in: b.ctx)
            precondition(b.movimenti.count == 3 && b.totali.spese == 2.16 && Contabilita.saldoInValuta(euro) == -108, b.elenco)
            // segnato il 29 lasciando la data di oggi, e poi l'estratto dice il 24
            b.arriva(BancoDiProva.giorno(2026, 12, 24), 98, "GUTSCHRIFT", chf, origine: .estratto)
            Conti.cambia(54, da: euro, 49, a: chf, il: BancoDiProva.giorno(2026, 12, 29), in: b.ctx)
            b.arriva(BancoDiProva.giorno(2026, 12, 24), 49, "GUTSCHRIFT", chf, origine: .estratto)
            try! b.ctx.save()
            precondition(b.totali.entrate == 0 && Contabilita.saldoInValuta(chf) == 147 && cambi("CHF", in: b.ctx).count == 2, b.elenco)
        }
        print("Valute.autoverifica OK")
    }
}
#endif
