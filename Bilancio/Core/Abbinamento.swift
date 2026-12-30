import Foundation
import SwiftData

/// Collega i movimenti che raccontano la stessa cosa: scontrino e addebito, le due metà di uno spostamento tra conti propri, l'addebito
/// mensile di una carta e i suoi acquisti. Così nulla viene contato due volte.
enum Abbinamento {

    /// Tra un movimento previsto (ricorrenza, inserito a mano) e l'addebito, in giorni.
    static let giorniTolleranza = 3
    /// Lo stesso, se in mezzo le banche sono chiuse: ciò che si paga il venerdì sera può essere registrato il mercoledì.
    static func registrato(_ fatto: Date, _ banca: Date) -> Bool {
        let dopo = giorni(da: fatto, a: banca)
        return dopo >= 0 && (dopo <= giorniTolleranza || (dopo <= giorniAddebito && giorniLavorativi(fatto, banca) <= giorniTolleranza))
    }
    /// Tra uno scontrino e il suo addebito: la banca contabilizza dopo l'acquisto, mai prima (carta usata il venerdì
    /// sera, ponte, carta di credito).
    static let giorniAddebito = 10

    /// Lo scontrino può essere di quell'addebito? `certo`: la banca dice il giorno dell'acquisto, non solo quello in cui l'ha registrato. Allora
    /// dev'essere lo stesso giorno (o quello dopo, se il negozio era lontano); se il nome è lo stesso si perdona qualche giorno. Un giorno prima
    /// solo se lo scontrino è uscito dopo mezzanotte.
    private static func stessoAcquisto(scontrino: Date, addebito: Date, certo: Bool, stessoNome: () -> Bool) -> Bool {
        let dopo = giorni(da: scontrino, a: addebito), ora = calendario.dateComponents([.hour, .minute], from: scontrino)
        let notte = ora.hour! < 5 || (ora.hour == 12 && ora.minute == 0)   // mezzogiorno in punto: l'ora non si legge
        return dopo >= (notte ? -1 : 0) && dopo <= giorniAddebito && (!certo || dopo <= 1 || (dopo <= giorniTolleranza && stessoNome()))
    }
    /// Lo scontrino e il pagamento con Apple Pay sanno tutti e due l'ora: il caffè uguale del giorno dopo è un altro caffè. Quella stampata può essere letta
    /// male, o mancare: allora basta il giorno, se il negozio è quello.
    static func stessoMomento(scontrino: Date, wallet: Date, stessoNome: Bool) -> Bool {
        let ora = calendario.dateComponents([.hour, .minute], from: scontrino)
        return abs(scontrino.timeIntervalSince(wallet)) < 3 * 3_600 || (giorni(da: scontrino, a: wallet) == 0 && (stessoNome || (ora.hour == 12 && ora.minute == 0)))
    }
    /// «Collega a un pagamento» lo decide l'utente: finestra larga e importo anche un po' diverso (mancia, valuta estera).
    static let giorniCollegamento = 45
    static let scartoCollegamento = 0.20
    /// Tra le due metà di un giroconto: giorni in cui le banche lavorano. Un bonifico ne prende uno, due se parte la sera o il sabato.
    static let giorniGiroconto = 3
    /// Tra l'addebito di una carta sul conto e la riga del pagamento sul suo estratto. La cifra al centesimo non si ripete per caso.
    static let giorniSaldoCarta = 10

    /// Giorni di calendario da `a` a `b` (positivo se `b` viene dopo): le ore non contano.
    static func giorni(da a: Date, a b: Date) -> Int {
        calendario.dateComponents([.day], from: calendario.startOfDay(for: a), to: calendario.startOfDay(for: b)).day ?? 0
    }

    /// Le banche italiane sono chiuse: fine settimana, feste nazionali, e il Venerdì santo si ferma il sistema dei pagamenti europeo.
    static func festivo(_ d: Date) -> Bool {
        if [1, 7].contains(calendario.component(.weekday, from: d)) { return true }
        // il 4 ottobre è festa nazionale dal 2026
        if [101, 106, 425, 501, 602, 815, 1004, 1101, 1208, 1225, 1226].contains(d.mese * 100 + d.giorno) { return true }
        return [-2, 1].contains(giorni(da: pasqua(d.anno), a: d))
    }

    /// Domenica di Pasqua (algoritmo di Meeus per il calendario gregoriano).
    static func pasqua(_ anno: Int) -> Date {
        let a = anno % 19, b = anno / 100, c = anno % 100
        let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7
        let n = h + l - 7 * ((a + 11 * h + 22 * l) / 451) + 114
        return inizioMese(anno: anno, mese: n / 31).aggiungendo(giorni: n % 31)
    }

    /// Quanti giorni di banca aperta passano tra due date, in qualunque ordine: da giovedì 31 dicembre a lunedì 4 gennaio è uno.
    static func giorniLavorativi(_ a: Date, _ b: Date) -> Int {
        let prima = min(a, b), n = giorni(da: prima, a: max(a, b))
        return n == 0 ? 0 : (1...n).filter { !festivo(prima.aggiungendo(giorni: $0)) }.count
    }

    /// Importo nella valuta in cui è arrivato: gli abbinamenti confrontano quello (il controvalore in euro cambia col cambio del giorno).
    static func nelConto(_ m: Movimento) -> Double { m.valutaOriginale != nil ? (m.importoOriginale ?? m.importo) : m.importo }

    // MARK: Scontrini e pagamenti previsti

    /// Lo stesso importo, al centesimo e nella stessa valuta: 8,50 € non sono 8,50 franchi. Se le valute sono diverse decide il nome del negozio:
    /// deve essere lo stesso, e allora vale anche la cifra convertita (pagando in franchi con una carta in euro la banca usa il suo cambio).
    static func stessaCifra(_ a: Double, _ valutaA: String, _ b: Double, _ valutaB: String, stessoNome: () -> Bool) -> Bool {
        if valutaA == valutaB { return abs(a - b) < 0.005 }
        let euro = Contabilita.inEuro(a, valuta: valutaA)
        return (abs(a - b) < 0.011 || abs(euro - Contabilita.inEuro(b, valuta: valutaB)) <= abs(euro) * scartoCambio) && stessoNome()
    }
    private static let scartoCambio = 0.05

    /// Un addebito ha quella cifra, o l'aveva prima che l'utente la correggesse.
    private static func haCifra(_ m: Movimento, _ importo: Double, _ valuta: String, stessoNome: () -> Bool) -> Bool {
        stessaCifra(nelConto(m), m.valutaOriginale ?? "EUR", importo, valuta, stessoNome: stessoNome)
            || ((m.valutaOriginale ?? "EUR") == valuta && m.datiBanca.flatMap { try? EnableBanking.Transazione($0) }.map { abs($0.importoConSegno - importo) < 0.005 } ?? false)
    }

    /// Pagamento arrivato dalla banca o da un estratto, ancora senza scontrino (non un giroconto né un prelievo).
    private static func pagamentoLibero(_ m: Movimento) -> Bool {
        m.idEsterno != nil && m.scontrino == nil && m.tipo == .spesa && m.conto != nil && m.conto?.tipo != .contanti
    }

    /// Quanto due nomi parlano dello stesso negozio: 0 = hanno una parola in comune, 1 = non si sa ("SUMUP *ROSSI MARIO"),
    /// nil = sono due esercenti riconosciuti e diversi, per marchio o per mestiere (una trattoria e una farmacia). Con gli importi
    /// tondi (5, 10, 20 €) l'importo da solo non basta.
    static func distanzaNomi(_ a: String, _ b: String) -> Int? {
        let comuni = Classificatore.parole(a).intersection(Classificatore.parole(b)).subtracting(senzaNome).filter { $0.count >= 3 && !$0.allSatisfy(\.isNumber) }
        if !comuni.isSubset(of: diTutti) || Classificatore.chiave(a) == Classificatore.chiave(b) { return 0 }
        func riconosciuto(_ s: String) -> ArchivioEsercenti.Voce? {
            let l = LetturaMovimento(DatiMovimento(descrizione: s, importo: -1))
            return ArchivioEsercenti.marchio(nome: l.parole, testo: l.base) ?? ArchivioEsercenti.mestiere(nome: l.parole, testo: l.base)
        }
        let vicini = comuni.isEmpty ? 1 : 0
        guard let ma = riconosciuto(a), let mb = riconosciuto(b) else { return vicini }
        if !ma.nome.isEmpty, !mb.nome.isEmpty { return ma.nome == mb.nome ? 0 : nil }
        return ma.categoria == mb.categoria ? vicini : nil
    }
    /// Parole che non sono il nome di nessuno.
    private static let senzaNome: Set<String> = ["card", "credito", "bar", "pub", "pos", "srl", "srls", "spa", "snc", "sas", "via", "del", "dei", "dal", "dai", "per", "con", "san", "ita", "sud", "est", "carta", "pagamento"]
    /// Il bar, la farmacia e il parcheggio "Centrale" della stessa piazza sono tre negozi: contano solo se fanno lo stesso mestiere.
    private static let diTutti: Set<String> = ["centrale", "centro", "nuova", "nuovo", "antica", "antico", "vecchia", "vecchio", "stazione", "piazza", "porta", "ponte", "corso", "italia", "italiana", "italiano"]

    /// Uno scontrino (o un movimento previsto) e la voce della banca sono lo stesso pagamento: resta un movimento solo, col nome
    /// del negozio e i dati della banca. È l'unico momento in cui l'app sa con certezza a chi corrisponde una descrizione
    /// illeggibile: se il negozio non era conosciuto, se la ricorda. `impara`: false se ci sono altri addebiti della stessa cifra e il giorno
    /// non dice quale sia questo.
    static func unisci(_ m: Movimento, _ d: DatiMovimento, idEsterno: String, conto: Conto?, impara: Bool = true, con s: Schedario, in context: ModelContext) {
        let banca = Classificatore.suggerisci(d, con: s, su: conto)
        m.idEsterno = idEsterno
        m.descrizioneOriginale = d.descrizione
        m.mcc = d.mcc
        m.ibanControparte = d.iban.map(Classificatore.ibanPulito)
        m.codiceOperazione = d.codiceOperazione
        if let o = d.originale { m.datiBanca = o }   // un estratto non ne ha: resta ciò che ha detto Wallet
        let stessa = abs(nelConto(m) - d.importo) < 0.005
        if let conto, m.conto !== conto || !stessa || (m.valutaOriginale ?? "EUR") != conto.valuta {   // conto, cifra e valuta li sa la banca
            if stessa { m.scontrino?.valuta = conto.valuta }   // se no lo scontrino è in franchi e la carta in euro
            m.conto = conto
            Contabilita.imposta(m, importoInValuta: d.importo, valuta: conto.valuta)
        }
        m.chiave = banca.chiave
        // Wallet dà solo un nome: se la banca riconosce l'esercente decide lei, come per ogni suo movimento. Senza fonte l'ha scritto l'utente
        let soloWallet = m.origine == .applePay && m.scontrino == nil && m.fonte != .utente && m.fonte != nil
        if soloWallet, banca.fonte != .segno || m.fonte == .segno {
            (m.tipo, m.categoria, m.sottocategoria, m.titolo, m.fonte) = (banca.tipo, banca.categoria, banca.sottocategoria, banca.titolo, banca.fonte)
        } else if impara, m.scontrino != nil || soloWallet, !m.titolo.isEmpty, [.segno, .ia, .mcc, .parole].contains(banca.fonte),
           // con un altro scontrino della stessa cifra in attesa non è sicuro di chi sia questo addebito: non si impara niente
           movimentoEsistentePer(importo: d.importo, data: m.data.aggiungendo(giorni: 1), conto: conto, descrizione: d.descrizione, in: context) == nil {
            ricordaNegozio(m, in: context)
            s.ricorda(Classificatore.regola(chiave: banca.chiave, ambito: .descrizioneBanca, in: context))
        }
        m.conferma()
        if soloWallet { cercaMeta(di: m, banca, con: s, in: context) }   // con Apple Pay si preleva anche: i contanti entrano nel portafoglio
    }

    /// La banca aveva mandato solo data e importo, e un file dice che cos'era quel movimento. L'identificativo resta il suo, così la prossima lettura lo
    /// riconosce. Ciò che ha scelto l'utente e le metà di un giroconto non cambiano.
    static func spiega(_ m: Movimento, _ d: DatiMovimento, _ s: Suggerimento, con schedario: Schedario, in context: ModelContext) {
        (m.descrizioneOriginale, m.mcc, m.ibanControparte, m.codiceOperazione) = (d.descrizione, d.mcc, d.iban.map(Classificatore.ibanPulito), d.codiceOperazione)
        guard m.fonte != .utente, m.coppia.isEmpty, m.rimborsoDi == nil else { return }
        (m.tipo, m.categoria, m.sottocategoria, m.titolo, m.chiave, m.fonte) = (s.tipo, s.categoria, s.sottocategoria, s.titolo, s.chiave, s.fonte)
        cercaMeta(di: m, s, con: schedario, in: context)
    }

    /// Il contrario di `spiega`, se quel file si annulla. false = la banca aveva detto da sé che cos'era.
    static func dimentica(_ m: Movimento, in context: ModelContext) -> Bool {
        guard !m.muto, let t = m.datiBanca.flatMap({ try? EnableBanking.Transazione($0) }), t.descrizione.isEmpty, t.codiceOperazione == nil else { return false }
        (m.descrizioneOriginale, m.chiave, m.mcc, m.ibanControparte, m.codiceOperazione) = ("", "", nil, nil, nil)
        for op in Array(m.operazioni) { context.delete(op) }
        if m.fonte != .utente, m.coppia.isEmpty { Classificatore.riclassifica(m, con: Schedario(context)) }
        return true
    }

    /// Scontrino e addebito insieme dicono chi c'è dietro una descrizione che non lo dice ("SUMUP *ROSSI MARIO"). È una deduzione: non
    /// tocca le correzioni dell'utente, e se la stessa descrizione porta a due negozi ("POS NEXI") l'app smette di fidarsene. Se nemmeno lo
    /// scontrino dice che negozio è non s'impara niente: «Altro» sembrerebbe una scelta, e uscirebbe da «Da riconoscere». Né se per l'utente non è una spesa:
    /// le prossime resterebbero senza categoria.
    static func ricordaNegozio(_ m: Movimento, in context: ModelContext) {
        guard m.tipo == .spesa, !ArchivioEsercenti.contenitori.contains(m.chiave), !m.daRiconoscere else { return }
        // una regola senza titolo è una supposizione di Apple Intelligence: lo scontrino ne sa di più
        if let r = Classificatore.regola(chiave: m.chiave, ambito: .descrizioneBanca, in: context), r.titolo != nil {
            // senza tipo la regola non si applica più, ma resta a ricordare che è ambigua
            if r.proposta, r.titolo != m.titolo { r.tipoRaw = nil }
        } else {
            Classificatore.impara(chiave: m.chiave, tipo: .spesa, categoria: m.categoria, sottocategoria: m.sottocategoria, titolo: m.titolo, proposta: true, in: context)
        }
    }

    /// Movimento arrivato dalla banca/estratto, senza scontrino, compatibile con uno scontrino appena scansionato (`totale` negativo per
    /// un reso). Prima quelli col nome del negozio, poi i più vicini. `nome`: il nome coincide; `unico`: non ce n'è un altro possibile.
    static func movimentoBancaPer(totale: Double, valuta: String = "EUR", data: Date, negozio: String, in context: ModelContext) -> (movimento: Movimento, nome: Bool, unico: Bool)? {
        let giorno = calendario.startOfDay(for: data)
        let candidati = Contabilita.movimenti(da: giorno.aggiungendo(giorni: -1), a: giorno.aggiungendo(giorni: giorniAddebito + 1), in: context).filter { m in
            // anche un pagamento Apple Pay registrato alla cassa, che la banca deve ancora confermare; il riaccredito di un reso arriva come entrata
            guard pagamentoLibero(m) || (m.origine == .applePay && m.tipo == .spesa && m.scontrino == nil)
                || (totale < 0 && m.tipo == .entrata && m.idEsterno != nil && m.scontrino == nil && m.rimborsoDi == nil) else { return false }
            func distanza() -> Int? { distanzaNomi(m.titolo + " " + m.descrizioneOriginale, negozio) }
            return haCifra(m, -totale, valuta) { distanza() == 0 } && distanza() != nil
                && (m.origine == .applePay ? stessoMomento(scontrino: data, wallet: m.data, stessoNome: distanza() == 0) : stessoAcquisto(scontrino: data, addebito: m.data, certo: giornoCerto(m)) { distanza() == 0 } && daCassa(DatiMovimento(m)))
        }
        // la stessa cifra nello stesso momento: è lui anche se Wallet non ha detto il negozio, e un altro addebito uguale sì
        if let m = candidati.first(where: { $0.origine == .applePay && abs($0.data.timeIntervalSince(data)) < 900 }) { return (m, true, true) }
        return migliore(candidati, nome: negozio, data: data).map { ($0.movimento, $0.distanza == 0, candidati.count == 1) }
    }

    /// La spesa di uno scontrino che l'utente aveva già scritto a mano: stesso giorno, stessa cifra, stesso negozio.
    static func scrittaAMano(_ importo: Double, valuta: String, data: Date, negozio: String, inContanti: Bool, in context: ModelContext) -> Movimento? {
        Contabilita.movimenti(da: calendario.startOfDay(for: data), a: calendario.startOfDay(for: data).aggiungendo(giorni: 1), in: context).first { m in
            m.origine == .manuale && m.idEsterno == nil && m.tipo == .spesa && m.scontrino == nil && (m.conto?.tipo == .contanti) == inContanti
                && (m.valutaOriginale ?? "EUR") == valuta && abs(nelConto(m) - importo) < 0.005 && distanzaNomi(m.titolo, negozio) == 0
        }
    }

    /// L'addebito di un pagamento registrato da Wallet, se la banca o un estratto l'avevano già portato. `esatta` = false: stesso negozio,
    /// stessi giorni e una cifra diversa, perché quella vera si sa dopo (la mancia, la cauzione della pompa di benzina).
    static func addebito(di m: Movimento, esatta: Bool, in context: ModelContext) -> Movimento? {
        let giorno = calendario.startOfDay(for: m.data), nome = m.descrizioneOriginale, importo = nelConto(m), valuta = m.valutaOriginale ?? "EUR"
        let candidati = Contabilita.movimenti(da: giorno.aggiungendo(giorni: -1), a: giorno.aggiungendo(giorni: giorniAddebito + 1), in: context).filter { b in
            guard b.idEsterno != nil, !creataDallApp(b), b.origine != .applePay, (b.importo < 0) == (m.importo < 0), let conto = b.conto, conto.tipo != .contanti, m.conto == nil || m.conto === conto,
                  let distanza = distanzaNomi(b.titolo + " " + b.descrizioneOriginale, nome),
                  b.scontrino.map({ stessoMomento(scontrino: $0.data, wallet: m.data, stessoNome: distanza == 0) }) ?? true else { return false }   // ha già lo scontrino di un altro giorno
            let suo = nelConto(b), suaValuta = b.valutaOriginale ?? "EUR", dopo = giorni(da: m.data, a: b.data)
            // di quale conto sia la carta non si sa, o l'addebito è del giorno prima (qui è passata la mezzanotte, in America no): serve almeno il nome
            if esatta {
                return (distanza == 0 || m.conto != nil) && haCifra(b, importo, valuta) { distanza == 0 }
                    && (dopo == -1 ? distanza == 0 && calendario.component(.hour, from: m.data) < 9 : stessoAcquisto(scontrino: m.data, addebito: b.data, certo: giornoCerto(b)) { distanza == 0 }) && daCassa(DatiMovimento(b))
            }
            // se si sa quando è successo, il conto più alto di due giorni dopo non è la mancia: è un altro acquisto
            return distanza == 0 && m.conto != nil && (giornoCerto(b) ? (0...1).contains(dopo) : registrato(m.data, b.data)) && valuta == suaValuta && abs(suo) <= abs(importo) * mancia && daCassa(DatiMovimento(b))
        }
        if esatta { return migliore(candidati, nome: nome, conto: m.conto, data: m.data)?.movimento }
        // di due cifre diverse è più facile che sia quella vicina (il conto con la mancia, non il caffè del giorno dopo da un altro Rossi), poi il giorno
        func posto(_ b: Movimento) -> (Double, Double) { (abs(nelConto(b) - importo).centesimi, lontananza(b.data, m.data)) }
        return candidati.min { posto($0) < posto($1) }
    }
    private static let mancia = 1.25

    /// Lo scontrino, o Wallet, dice quando è stato fatto un acquisto di cui la banca sapeva solo quando l'ha registrato: può essere il mese prima. Una
    /// data scritta dall'utente resta.
    static func giornoVero(di banca: Movimento, _ giorno: Date) {
        let detto = banca.datiBanca.flatMap { try? EnableBanking.Transazione($0) }.map { $0.giornoAcquisto == nil && $0.data == banca.data }
        guard detto ?? (banca.conto?.tipo != .carta && ImportEstratto.giorno(di: banca) == banca.data) else { return }   // la lista di un conto, senza la banca; l'estratto di una carta lo sa
        banca.data = giorno
        banca.cambioStorico = false   // in un'altra valuta vale il cambio di quel giorno
    }

    /// Due movimenti erano lo stesso pagamento e resta `m`: ciò che l'utente aveva scritto sull'altro (con chi l'ha diviso, i rimborsi arrivati, la nota,
    /// il 730, il prezzo al litro) passa a lui. Da chiamare prima di eliminare l'altro.
    static func eredita(_ m: Movimento, da altro: Movimento) {
        if m.nota.isEmpty { m.nota = altro.nota }
        if m.prezzoUnitario == nil { (m.carburante, m.prezzoUnitario) = (altro.carburante, altro.prezzoUnitario) }
        if m.voceFiscale.isEmpty { (m.voceFiscale, m.importoFiscale, m.personaFiscale) = (altro.voceFiscale, altro.importoFiscale, altro.personaFiscale) }
        guard m.quotaAltri == nil, m.rimborsi.isEmpty, m.rimborsoDi == nil else { return }
        m.quotaAltri = altro.quotaAltri
        for r in Array(altro.rimborsi) { r.rimborsoDi = m }
        if let capofila = altro.rimborsoDi {
            (m.rimborsoDi, altro.rimborsoDi) = (capofila, nil)
            Rimborsi.ricalcola(capofila, senza: altro)
        }
        Rimborsi.ricalcola(m)
    }

    /// La banca ha detto quando è stato fatto l'acquisto, l'ha registrato il telefono alla cassa, o è la riga di una carta sul suo estratto.
    private static func giornoCerto(_ m: Movimento) -> Bool {
        m.origine == .applePay || (m.origine == .estratto && m.conto?.tipo == .carta) || m.datiBanca.flatMap { try? EnableBanking.Transazione($0) }?.giornoAcquisto != nil
    }

    /// Prima i giorni, poi le ore: la banca dice solo il giorno, e mezzanotte di domani è più vicina a stasera di quella di oggi.
    private static func lontananza(_ a: Date, _ b: Date) -> Double { Double(abs(giorni(da: a, a: b))) * 1e8 + abs(a.timeIntervalSince(b)) }

    /// Il candidato col nome più vicino, poi quello sullo stesso conto, poi con la data più vicina; mai uno di un altro esercente conosciuto. Se `data` è
    /// proprio il giorno dell'acquisto (`certa`) viene prima chi è di quel giorno: di uno scontrino il conto non si sa, il giorno sì.
    private static func migliore(_ candidati: [Movimento], nome: String, conto: Conto? = nil, data: Date, certa: Bool = false) -> (movimento: Movimento, distanza: Int)? {
        func posto(_ m: Movimento, _ distanza: Int) -> (Int, Int, Int, Double) {
            (distanza, certa && giorni(da: m.data, a: data) == 0 ? 0 : 1, m.conto === conto ? 0 : 1, lontananza(m.data, data))
        }
        return candidati.compactMap { m in distanzaNomi(m.titolo + " " + m.descrizioneOriginale, nome).map { (movimento: m, distanza: $0) } }
            .min { posto($0.movimento, $0.distanza) < posto($1.movimento, $1.distanza) }
    }

    /// Movimento creato a mano/da scontrino/da ricorrenza/da PAC che corrisponde a un movimento bancario in arrivo
    /// (`importo` nella valuta del conto). Se lo trova, la sincronizzazione lo completa invece di crearne uno nuovo.
    /// Scontrini, pagamenti Apple Pay e piani di accumulo possono precedere l'addebito fino a `giorniAddebito` giorni (se `data` è proprio il
    /// giorno dell'acquisto, `certa`, uno con un altro nome dev'essere di quel giorno); gli altri stanno entro ±`giorniTolleranza`.
    /// `acquisto`: chi arriva può essere stato pagato alla cassa (`daCassa`); se no non è di nessuno scontrino.
    static func movimentoEsistentePer(importo: Double, data: Date, certa: Bool = false, conto: Conto?, descrizione: String, acquisto: @autoclosure () -> Bool = true,
                                      escludendo usati: Set<PersistentIdentifier> = [], in context: ModelContext) -> Movimento? {
        let giorno = calendario.startOfDay(for: data)
        /// Ha il nome del negozio: si può riconoscere da quello. Anche la spesa di uno scontrino che l'utente ha eliminato tenendola.
        func conNome(_ m: Movimento) -> Bool { m.scontrino != nil || m.origine == .applePay || m.origine == .scontrino }
        let candidati = Contabilita.movimenti(da: giorno.aggiungendo(giorni: -giorniAddebito), a: giorno.aggiungendo(giorni: giorniSaldoCarta + 1), in: context).filter { m in
            let dopo = giorni(da: m.data, a: data)   // quanti giorni dopo il movimento arriva la banca
            let saldoCarta = (m.idEsterno ?? "").hasPrefix(prefissoSaldoCarta)
            guard m.idEsterno == nil || saldoCarta, !usati.contains(m.persistentModelID), m.conto?.tipo != .contanti else { return false }
            func stessoNome() -> Bool { distanzaNomi(m.titolo, descrizione) == 0 }
            guard conNome(m) ? stessaCifra(nelConto(m), m.valutaOriginale ?? "EUR", importo, conto?.valuta ?? "EUR", stessoNome: stessoNome) : abs(nelConto(m) - importo) < 0.011 else { return false }
            // il conto di uno scontrino lo si sceglie a mano e si può sbagliare: ha ragione la banca. La carta detta da Wallet invece è quella: due
            // biglietti uguali pagati con due carte sono due
            guard m.conto == nil || conto == nil || m.conto === conto || (m.origine != .applePay && (m.scontrino != nil || (conNome(m) && stessoNome()))) else { return false }
            if saldoCarta { return abs(dopo) <= giorniSaldoCarta }
            if conNome(m) { return stessoAcquisto(scontrino: m.data, addebito: data, certo: certa, stessoNome: stessoNome) && acquisto() }
            return m.origine == .pac ? (-giorniTolleranza...giorniAddebito).contains(dopo) : abs(dopo) <= giorniTolleranza || registrato(m.data, data)
        }
        // un piano di accumulo o una ricorrenza hanno il nome dato dall'utente: per quelli conta solo l'importo. Se è proprio quello del negozio vale come uno scontrino
        return migliore(candidati.filter { conNome($0) || ($0.origine == .manuale && distanzaNomi($0.titolo, descrizione) == 0) }, nome: descrizione, conto: conto, data: data, certa: certa)?.movimento
            ?? candidati.filter { !conNome($0) }.min { lontananza($0.data, data) < lontananza($1.data, data) }
    }

    /// La stessa transazione già importata da un estratto conto (`idEsterno` "file:…") sullo stesso conto: quando arriva
    /// anche dalla banca collegata prende l'id della banca, invece di diventare un doppione. Dei due giorni uno può essere quello dell'acquisto e
    /// l'altro quello in cui è stato registrato.
    static func movimentoDaEstratto(importo: Double, data: Date, descrizione: String, conto: Conto?, in context: ModelContext) -> Movimento? {
        guard let conto else { return nil }
        let giorno = calendario.startOfDay(for: data), codici = Set(conto.importazioni.map(\.codice))   // conta da quale file viene, non dove l'utente l'ha spostato poi
        return Contabilita.movimenti(da: giorno.aggiungendo(giorni: -giorniAddebito), a: giorno.aggiungendo(giorni: giorniAddebito + 1), in: context)
            .filter { ($0.idEsterno ?? "").hasPrefix("file:") && ($0.conto === conto || codici.contains(where: $0.importazione.contains)) && abs(nelConto($0) - importo) < 0.005 }
            .map { (m: $0, nelFile: ImportEstratto.giorno(di: $0) ?? $0.data) }
            .filter { registrato($0.nelFile, data) || registrato(data, $0.nelFile) }
            // lo stesso giorno, un acquisto e un bonifico uguali: decide il nome
            .min { (abs(giorni(da: $0.nelFile, a: data)), distanzaNomi($0.m.descrizioneOriginale, descrizione) ?? 2) < (abs(giorni(da: $1.nelFile, a: data)), distanzaNomi($1.m.descrizioneOriginale, descrizione) ?? 2) }?.m
    }

    /// Pagamenti della banca che l'utente può collegare a mano allo scontrino di `m`: senza scontrino, da pochi giorni prima
    /// a `giorniCollegamento` dopo, con importo uguale o vicino. Prima quelli con l'importo più simile.
    static func pagamentiCollegabili(a m: Movimento, in context: ModelContext) -> [Movimento] {
        pagamentiCollegabili(data: m.data, importo: nelConto(m), escluso: m, in: context)
    }

    /// Lo stesso, per uno scontrino che non ha un movimento.
    static func pagamentiCollegabili(data: Date, importo: Double, escluso m: Movimento? = nil, in context: ModelContext) -> [Movimento] {
        let giorno = calendario.startOfDay(for: data)
        let atteso = abs(importo)
        func scarto(_ b: Movimento) -> Double { abs(abs(nelConto(b)) - atteso) }
        return Contabilita.movimenti(da: giorno.aggiungendo(giorni: -giorniTolleranza), a: giorno.aggiungendo(giorni: giorniCollegamento + 1), in: context)
            .filter { pagamentoLibero($0) && ($0.importo < 0) == (importo < 0) && $0.persistentModelID != m?.persistentModelID
                && scarto($0) <= max(0.011, atteso * scartoCollegamento) }
            .sorted { scarto($0) < scarto($1) }
    }

    /// Scontrino pagato con carta o conto che la banca non ha ancora confermato (nessun addebito abbinato).
    static func attendeBanca(_ m: Movimento) -> Bool {
        m.scontrino != nil && m.idEsterno == nil && m.conto?.tipo != .contanti
    }

    // MARK: Le due metà di uno spostamento (`Movimento.coppia`)

    static let prefissoContanti = "contanti:", prefissoSaldoCarta = "saldo-carta:", prefissoPayPal = "paypal:"

    /// Metà che nessuna banca manda, creata dall'app: i contanti di un prelievo, il pagamento ricevuto da una carta non collegata, ciò che di
    /// un addebito si conosceva già, i soldi che PayPal ha preso altrove.
    static func creataDallApp(_ m: Movimento) -> Bool { [prefissoContanti, prefissoSaldoCarta, prefissoPayPal, Pagamenti.prefissoGiàContati].contains { (m.idEsterno ?? "").hasPrefix($0) } }

    static func lega(_ a: Movimento, _ b: Movimento) {
        a.coppia = UUID().uuidString
        b.coppia = a.coppia
    }

    static func altraMeta(di m: Movimento, in context: ModelContext) -> Movimento? {
        let coppia = m.coppia
        guard !coppia.isEmpty else { return nil }
        return ((try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.coppia == coppia }))) ?? []).first { $0 !== m && !$0.isDeleted }
    }

    /// Dopo una correzione dell'utente (tipo, importo, data): chi è diventato un giroconto cerca la sua metà, chi non lo è più la lascia.
    /// Da chiamare dopo aver cambiato il movimento.
    static func sistema(_ m: Movimento, in context: ModelContext) {
        guard m.rimborsoDi == nil else { return }
        if m.tipo != .giroconto { sciogli(m, in: context) } else if let altra = altraMeta(di: m, in: context) {
            guard creataDallApp(altra) else { return registraCostoCambio(m, altra, in: context) }   // corretta la metà di un cambio, è costato un'altra cifra
            altra.importo = -m.importo
            altra.data = m.data
            if altra.valutaOriginale != nil { (altra.importoOriginale, altra.cambioStorico) = (m.importoOriginale.map { -$0 }, false) }
        } else if !pagaCarta(m, con: Schedario(context), in: context) { segnaGiroconto(m, in: context) }
    }

    /// Metà di un cambio segnato dall'utente (`Conti.cambia`) che nessuna banca, né un estratto, ha ancora portato. Un giroconto scritto nell'editor non
    /// ha una fonte.
    private static func soloSegnata(_ m: Movimento) -> Bool { m.origine == .manuale && m.fonte != nil && m.idEsterno == nil }

    /// `m` non è più metà di uno spostamento, o sta per essere eliminato: la metà creata dall'app sparisce, quella arrivata da una banca
    /// torna a essere ciò che era. Le due metà di un cambio l'utente le ha segnate insieme: quella mai arrivata se ne va con l'altra.
    static func sciogli(_ m: Movimento, in context: ModelContext) {
        let altra = altraMeta(di: m, in: context)
        m.coppia = ""
        if let altra {
            let cambio: String? = prefissoCambio + altra.coppia
            for c in (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno == cambio }))) ?? [] { context.delete(c) }
        }
        guard let altra else { return }
        altra.coppia = ""
        let cambio = m.conto?.valuta != altra.conto?.valuta
        if creataDallApp(altra) || (cambio && soloSegnata(altra)) { context.delete(altra) }
        else if altra.fonte != .utente || cambio { Classificatore.riclassifica(altra, con: Schedario(context)) }
    }

    /// L'altra metà di un movimento appena arrivato, se è uno spostamento tra conti propri: nei contanti, su una carta, su un altro conto.
    static func cercaMeta(di m: Movimento, _ s: Suggerimento, con schedario: Schedario, in context: ModelContext) {
        if s.conContanti, !èPayPal(m.conto) { return spostaContanti(m, in: context) }   // «Card Withdrawal» su PayPal: tornano sulla carta
        if conPayPal(m, in: context) { return }
        guard m.tipo == .giroconto || m.daRiconoscere || cambiaValuta(m), !pagaCarta(m, con: schedario, in: context) else { return }
        // gli acquisti di quella carta non sono ancora nell'app: finché non arriva l'estratto la spesa è questa
        if s.pagamentoCarta { segnaComeSpesa(m, con: schedario) }
        segnaGiroconto(m, in: context)
    }

    private static func èPayPal(_ c: Conto?) -> Bool { c.map { Classificatore.parole($0.nome + " " + $0.istituto).contains("paypal") } ?? false }

    /// PayPal quasi sempre paga prendendo i soldi dal conto o da una carta: la stessa spesa si vede due volte. Se è un conto dell'app vale quella su PayPal,
    /// che sa il nome del negozio, e l'addebito («fondi») è uno spostamento; un rimborso fa la strada al contrario. Ciò che su PayPal non si trova resta
    /// com'era: era di prima che si collegasse. true = `m` era questo.
    /// Da PayPal alla propria banca: un'uscita che non dice a chi.
    private static func versoLaBanca(_ m: Movimento) -> Bool { èPayPal(m.conto) && m.importo < 0 && m.descrizioneOriginale.isEmpty && (m.codiceOperazione ?? "").contains("MONEY_TRANSFER") }

    /// Ciò che `conPayPal` non può capire da un movimento solo. Un'uscita senza destinatario è denaro che torna in banca. E PayPal non va sotto zero: quanto manca a un
    /// acquisto pagato in parte col saldo è ciò che ha chiesto alla banca, e quell'addebito non è un'altra spesa. Un addebito di cui PayPal non ha mandato l'acquisto
    /// resta una spesa.
    static func pareggiaPayPal(in context: ModelContext) {
        for conto in (try? context.fetch(FetchDescriptor<Conto>())) ?? [] where èPayPal(conto) {
            let suoi = conto.movimenti.sorted { (calendario.startOfDay(for: $0.data), -nelConto($0)) < (calendario.startOfDay(for: $1.data), -nelConto($1)) }
            guard let primo = suoi.first?.data else { continue }
            var fuori = Contabilita.movimenti(da: primo, a: .distantFuture, in: context).filter { m in
                m.coppia.isEmpty && m.conto.map { $0.valuta == conto.valuta && $0.tipo != .contanti && !èPayPal($0) } == true && Classificatore.parole(m.descrizioneOriginale + " " + m.titolo).contains("paypal")
            }
            func prendi(_ importo: Double, dopo giorno: Date) -> Movimento? {
                fuori.indices.filter { abs(nelConto(fuori[$0]) - importo) < 0.005 && (-1...giorniAddebito).contains(giorni(da: giorno, a: fuori[$0].data)) }
                    .min { lontananza(fuori[$0].data, giorno) < lontananza(fuori[$1].data, giorno) }.map { fuori.remove(at: $0) }
            }
            func gira(_ m: Movimento) { if m.tipo != .giroconto { segnaComeGiroconto(m); m.fonte = .banca } }
            for m in suoi where versoLaBanca(m) && m.coppia.isEmpty && m.fonte != .utente {
                gira(m)
                if let arrivo = prendi(-nelConto(m), dopo: m.data) { gira(arrivo); lega(m, arrivo) }
            }
            var saldo = 0.0
            for m in suoi {
                saldo = (saldo + nelConto(m)).centesimi
                guard saldo < 0 else { continue }
                if let addebito = prendi(saldo, dopo: m.data) {
                    let metà = Movimento(data: m.data, importo: -addebito.importo, tipo: .giroconto, titolo: addebito.conto.map { String(localized: "Da \($0.nome)") } ?? "PayPal", origine: m.origine, stato: .confermato, conto: conto)
                    Contabilita.imposta(metà, importoInValuta: -saldo, valuta: conto.valuta)
                    metà.idEsterno = prefissoPayPal + (addebito.idEsterno ?? UUID().uuidString)
                    context.insert(metà)
                    eredita(m, da: addebito)
                    (addebito.voceFiscale, addebito.nota) = ("", "")
                    gira(addebito)
                    lega(addebito, metà)
                }
                saldo = 0
            }
        }
    }

    private static func conPayPal(_ m: Movimento, in context: ModelContext) -> Bool {
        let suo = èPayPal
        guard let conto = m.conto, conto.tipo != .contanti, m.importo != 0, m.coppia.isEmpty else { return false }
        let qui = suo(conto)
        guard qui || Classificatore.parole(m.descrizioneOriginale + " " + m.titolo).contains("paypal") else { return false }
        let x = nelConto(m), vicini = Contabilita.movimenti(da: m.data.aggiungendo(giorni: -giorniAddebito), a: m.data.aggiungendo(giorni: giorniAddebito + 1), in: context)
            .filter { $0 !== m && $0.valutaOriginale == m.valutaOriginale && abs(abs(nelConto($0)) - abs(x)) < 0.005 }
        // i soldi che tornano in banca non pagano niente: ci pensa `pareggiaPayPal`
        if versoLaBanca(m) || (!qui && x > 0 && vicini.contains(where: versoLaBanca)) { return false }
        /// Su PayPal: l'acquisto (o il rimborso) ha il segno dell'addebito, i soldi presi per pagarlo quello opposto, nello stesso momento.
        func acquisti(_ segno: Double) -> [Movimento] { (vicini + [m]).filter { suo($0.conto) && !versoLaBanca($0) && $0.coppia.isEmpty && nelConto($0) * segno > 0 && $0.tipo != .giroconto } }
        func fondi(_ segno: Double, il giorno: Date) -> [Movimento] { (vicini + [m]).filter { suo($0.conto) && nelConto($0) * segno < 0 && abs(giorni(da: giorno, a: $0.data)) <= 1 } }
        func gira(_ f: Movimento) { if f.tipo != .giroconto, f.fonte != .utente || !suo(f.conto) { segnaComeGiroconto(f); f.fonte = .banca } }
        /// L'addebito fuori da PayPal e il suo acquisto diventano uno spostamento e una spesa. Ciò che l'utente aveva scritto passa alla spesa.
        func unisci(_ addebito: Movimento, _ acquisto: Movimento) {
            let metà = fondi(nelConto(acquisto), il: acquisto.data).first { $0.coppia.isEmpty } ?? {
                let nuova = Movimento(data: acquisto.data, importo: -acquisto.importo, tipo: .giroconto, titolo: addebito.conto.map { String(localized: "Da \($0.nome)") } ?? "PayPal", origine: acquisto.origine, stato: .confermato, conto: acquisto.conto)
                Contabilita.imposta(nuova, importoInValuta: -nelConto(acquisto), valuta: acquisto.valutaOriginale ?? "EUR")
                nuova.idEsterno = prefissoPayPal + (addebito.idEsterno ?? UUID().uuidString)
                context.insert(nuova)
                return nuova
            }()
            if addebito.fonte == .utente, addebito.tipo == acquisto.tipo { (acquisto.categoria, acquisto.sottocategoria, acquisto.fonte) = (addebito.categoria, addebito.sottocategoria, .utente) }
            eredita(acquisto, da: addebito)
            if acquisto.scontrino == nil, let s = addebito.scontrino { (addebito.scontrino, acquisto.scontrino) = (nil, s) }
            (addebito.voceFiscale, addebito.nota) = ("", "")
            gira(addebito); gira(metà)
            lega(addebito, metà)
        }
        /// Quanti acquisti così hanno già trovato chi li ha pagati.
        func libero(_ a: Movimento) -> Bool { acquisti(nelConto(a)).filter { giorni(da: $0.data, a: a.data) == 0 }.count > fondi(nelConto(a), il: a.data).filter { !$0.coppia.isEmpty && giorni(da: $0.data, a: a.data) == 0 }.count }

        guard qui else {
            // l'addebito arriva dopo l'acquisto, anche di una settimana se passa dal conto
            guard let a = acquisti(x).filter({ (-1...giorniAddebito).contains(giorni(da: $0.data, a: m.data)) && libero($0) }).min(by: { lontananza($0.data, m.data) < lontananza($1.data, m.data) }) else { return false }
            unisci(m, a)
            return true
        }
        // i soldi veri prendono il posto della metà creata dall'app
        if let creata = fondi(-x, il: m.data).first(where: { $0 !== m && ($0.idEsterno ?? "").hasPrefix(prefissoPayPal) }), let addebito = altraMeta(di: creata, in: context) {
            context.delete(creata)
            gira(m)
            lega(addebito, m)
            return true
        }
        let addebiti = vicini.filter { a in !suo(a.conto) && a.conto != nil && a.coppia.isEmpty && a.tipo != .giroconto && Classificatore.parole(a.descrizioneOriginale + " " + a.titolo).contains("paypal") }
        for acquisto in [m] + acquisti(-x) where acquisto === m || abs(giorni(da: acquisto.data, a: m.data)) <= 1 {
            let suoi = addebiti.filter { nelConto($0) * nelConto(acquisto) > 0 && (-1...giorniAddebito).contains(giorni(da: acquisto.data, a: $0.data)) }
            if acquisto.tipo != .giroconto, libero(acquisto), let a = suoi.min(by: { lontananza($0.data, acquisto.data) < lontananza($1.data, acquisto.data) }) { unisci(a, acquisto); return true }
        }
        // l'addebito non si vede ancora (la carta aspetta l'estratto): quelli presi per pagare non sono comunque un guadagno
        if x > 0, acquisti(-1).contains(where: { abs(giorni(da: $0.data, a: m.data)) <= 1 }) { gira(m); return true }
        if x < 0 { for f in fondi(x, il: m.data) where f.coppia.isEmpty && generico(f) { gira(f); break } }
        return false
    }

    private static func segnaComeSpesa(_ m: Movimento, con s: Schedario) {
        m.tipo = .spesa
        m.categoria = s.categoria("Altro")
        m.fonte = .segno
    }

    /// Un prelievo alimenta i contanti, un versamento allo sportello li consuma. Se l'app non sapeva di quei contanti (un regalo) sono
    /// soldi nuovi per il conto: togliere una metà che non c'è mai stata li farebbe sparire.
    private static func spostaContanti(_ m: Movimento, in context: ModelContext) {
        let conto = DatiIniziali.contoContanti(in: context)
        guard m.importo < 0 || Contabilita.saldo(conto) >= m.importo else { return }
        let contanti = Movimento(data: m.data, importo: -m.importo, tipo: .giroconto, titolo: m.importo < 0 ? String(localized: "Prelievo") : String(localized: "Versamento sul conto"),
                                 origine: m.origine, stato: .confermato, conto: conto)
        contanti.descrizioneOriginale = m.descrizioneOriginale
        contanti.idEsterno = prefissoContanti + (m.idEsterno ?? UUID().uuidString)
        context.insert(contanti)
        lega(m, contanti)
    }

    /// Nessuno l'ha riconosciuto davvero (solo il segno, o una supposizione di Apple Intelligence): l'unico caso in cui
    /// un'entrata o una spesa può diventare giroconto perché sull'altro conto c'è la cifra opposta. Uno stipendio e un affitto uguali no.
    static func generico(_ m: Movimento) -> Bool {
        (m.tipo == .spesa || m.tipo == .entrata) && (m.fonte == .segno || m.fonte == .ia || cambiaValuta(m))
    }

    /// "Cambio valuta EUR CHF": da solo sembra una commissione, ma se sull'altro conto c'è il controvalore sono soldi rimasti all'utente.
    private static func cambiaValuta(_ m: Movimento) -> Bool { m.sottocategoria == "Cambio valuta" && m.fonte != .utente && m.fonte != .regola }

    private enum Mezzo { case carta, addebitoDiretto, altro }

    /// Con che cosa è stato pagato, dal codice dell'operazione o dalle parole della banca.
    private static func mezzo(_ m: Movimento) -> Mezzo {
        m.origine == .applePay || (m.conto?.tipo == .carta && m.importo < 0) ? .carta : mezzo(m.codiceOperazione, m.descrizioneOriginale)
    }

    private static func mezzo(_ codice: String?, _ descrizione: String) -> Mezzo {
        let codice = (codice ?? "").uppercased(), testo = Classificatore.normalizza(descrizione)
        if ["RDDT", "DIRECT DEBIT"].contains(where: codice.contains) || Classificatore.contiene(testo, ["sdd", "rid", "addebito diretto", "addebito sepa", "sepa dd", "lastschrift", "direct debit"]) { return .addebitoDiretto }
        if ["CCRD", "MCRD", "CARD", "VISA", "MASTERCARD"].contains(where: codice.contains) || codice.wholeMatch(of: #/(?:0|[A-Z])?4[13](?:-.*)?/#) != nil
            || Classificatore.contiene(testo, ["pos", "postamat", "pagobancomat", "carta n", "pagamento carta", "carta di debito", "visa", "mastercard", "maestro", "contactless", "kartenzahlung", "karten nr"]) { return .carta }
        return .altro
    }

    /// Può essere l'addebito di un acquisto fatto alla cassa. Un bonifico, un addebito diretto, una commissione, il saldo mensile di una carta no, nemmeno
    /// se la cifra è la stessa; un prelievo sì, si fa anche con Apple Pay.
    static func daCassa(_ d: DatiMovimento) -> Bool {
        let mezzo = mezzo(d.codiceOperazione, d.descrizione)
        guard mezzo == .altro, d.importo < 0 else { return mezzo != .addebitoDiretto }
        let l = LetturaMovimento(d), o = ArchivioEsercenti.operazione(codice: d.codiceOperazione, nome: l.parole, testo: l.testo, importo: d.importo, decisive: true)
        return !l.bonifico && o?.nome.hasPrefix("Prelievo") != false && ArchivioEsercenti.marchio(nome: l.parole, testo: l.base)?.emittente != true
    }

    /// Può essere metà di uno spostamento: lo è già, oppure nessuno l'ha riconosciuta e non è un acquisto. Una carta o un addebito diretto
    /// pagano qualcuno anche se altrove c'è la cifra opposta; un addebito diretto può però saldare una carta propria.
    private static func puòEssereMeta(_ m: Movimento, dallAltraParte conto: Conto) -> Bool {
        if m.tipo == .giroconto { return true }
        guard generico(m) else { return false }
        return switch mezzo(m) {
        case .carta: false
        case .addebitoDiretto: conto.tipo == .carta
        case .altro: true
        }
    }

    /// Metà di un cambio che la banca, o un estratto, ha già portato: quella cifra su quel conto in quei giorni.
    static func giàArrivata(_ importo: Double, su conto: Conto, dallAltraParte altro: Conto, il giorno: Date, in context: ModelContext) -> Movimento? {
        let g = calendario.startOfDay(for: giorno)
        func lontananza(_ m: Movimento) -> Double { (m.coppia.isEmpty ? 0 : 1e7) + abs(m.data.timeIntervalSince(giorno)) }
        return Contabilita.movimenti(da: g.aggiungendo(giorni: -giorniAddebito), a: g.aggiungendo(giorni: giorniAddebito + 1), in: context)
            .filter { $0.conto === conto && $0.rimborsoDi == nil && abs(nelConto($0) - importo) < 0.005 && (registrato(g, $0.data) || registrato($0.data, g)) && puòEssereMeta($0, dallAltraParte: altro) }
            .min { lontananza($0) < lontananza($1) }
    }

    /// Due IBAN noti e diversi: quei soldi sono andati a qualcun altro.
    private static func smentisce(_ controparte: String?, _ conto: Conto) -> Bool {
        guard let a = controparte.map(Classificatore.ibanPulito), let b = conto.iban.map(Classificatore.ibanPulito), Classificatore.èIBAN(a), Classificatore.èIBAN(b) else { return false }
        return a != b
    }

    /// L'altra metà di un possibile giroconto: la cifra opposta (in euro) su un ALTRO conto, entro `giorniGiroconto`, non ancora presa da
    /// nessuno. Di un cambio l'utente può aver segnato una cifra un po' diversa, senza la commissione: ciò che arriva prende il posto della
    /// sua metà. Le scelte dell'utente e gli esercenti riconosciuti non si toccano.
    static func controparte(di m: Movimento, in context: ModelContext) -> Movimento? {
        guard let conto = m.conto, conto.tipo != .contanti, m.importo != 0, m.rimborsoDi == nil else { return nil }
        // nel caso peggiore, Natale e Capodanno, tre giorni di banca aperta stanno in dieci di calendario
        let vicini = Contabilita.movimenti(da: m.data.aggiungendo(giorni: -giorniSaldoCarta), a: m.data.aggiungendo(giorni: giorniSaldoCarta + 1), in: context)
        let segnati = Set(vicini.filter { $0 !== m && $0.conto === conto && soloSegnata($0) && abs(nelConto($0) - nelConto(m)) <= abs(nelConto(m)) * 0.02 }.map(\.coppia)).subtracting([""])
        let candidati = vicini.filter { c in
            guard c !== m, let altro = c.conto, altro !== conto, altro.tipo != .contanti, c.coppia.isEmpty || segnati.contains(c.coppia), c.rimborsoDi == nil else { return false }
            // tra valute diverse (es. EUR → CHF) il cambio della banca non coincide col nostro: 3% di margine. Nella stessa contano i franchi, non
            // gli euro di due giorni diversi
            let torna = !c.coppia.isEmpty || (m.valutaOriginale == c.valutaOriginale ? abs(nelConto(c) + nelConto(m)) < 0.011 : abs(c.importo + m.importo) < max(0.011, abs(m.importo) * 0.03))
            // un addebito diretto è sempre in euro: non è la metà di un cambio che gli somiglia
            guard m.valutaOriginale == c.valutaOriginale || ![m, c].contains(where: { mezzo($0) == .addebitoDiretto }) else { return false }
            guard torna, puòEssereMeta(m, dallAltraParte: altro), puòEssereMeta(c, dallAltraParte: conto),
                  !smentisce(c.ibanControparte, conto), !smentisce(m.ibanControparte, altro) else { return false }
            // il pagamento di una carta può avere sull'estratto un'altra data
            return conto.tipo == .carta || altro.tipo == .carta || giorniLavorativi(c.data, m.data) <= giorniGiroconto
        }
        // ponytail: vince chi si dichiara giroconto, poi la data più vicina; due ricariche identiche nello stesso giorno possono
        // incrociarsi, i totali non cambiano
        func posto(_ c: Movimento) -> Double { (!c.coppia.isEmpty ? 2e10 : c.tipo == .giroconto ? 0 : 1e10) + lontananza(c.data, m.data) }
        return candidati.min { posto($0) < posto($1) }
    }

    /// Giroconto tra conti propri (ricarica di un conto online, bonifico al conto deposito, saldo della carta di credito…): se sull'altro
    /// conto c'è la `controparte` le lega e le segna tutte e due, così non gonfiano entrate e spese.
    static func segnaGiroconto(_ m: Movimento, in context: ModelContext) {
        var altra = altraMeta(di: m, in: context)
        if altra == nil, let c = controparte(di: m, in: context) {
            if let segnata = altraMeta(di: c, in: context) {   // vale la cifra arrivata
                eredita(m, da: segnata)
                sciogli(c, in: context)
            }
            for x in [m, c] where x.tipo != .giroconto { segnaComeGiroconto(x) }
            lega(m, c)
            altra = c
        }
        guard let altra, m.valutaOriginale != altra.valutaOriginale else { return }
        // un prelievo in franchi non è un cambio tra due banche: arrivato il cambio di quel giorno, i contanti lo seguono
        if creataDallApp(altra) { altra.importo = -m.importo } else { registraCostoCambio(m, altra, in: context) }
    }

    static func segnaComeGiroconto(_ m: Movimento) {
        m.tipo = .giroconto
        m.categoria = nil
        m.sottocategoria = ""
        if [.segno, .ia, .parole].contains(m.fonte) { m.fonte = .banca }
    }

    // MARK: Carte che non si possono collegare

    /// Gli acquisti saldati in quel giorno non vanno contati di nuovo:
    /// 1. la carta è collegata, o c'è un estratto che si è chiuso da meno di quattro settimane (tra la chiusura e l'addebito ne passano due o
    ///    tre; l'estratto prima è di un mese più vecchio);
    /// 2. quell'estratto è solo in ritardo: c'è quello prima e l'addebito è recente. Se non arriva, `riapriPagamenti` lo fa tornare una spesa;
    /// 3. sono di prima che l'app avesse dati, e nel mese dell'addebito ci sono già gli acquisti veri: il primo estratto era cominciato.
    static func coperta(_ carta: Conto, al giorno: Date, oggi: Date = Date()) -> Bool {
        if carta.ebAccountUid != nil { return true }
        let attesa = giorni(da: giorno, a: oggi) <= 35 ? 62 : 27
        let estratti = carta.importazioni.filter { !$0.aZero }
        // finché era collegata la leggeva la banca: scollegata o archiviata, l'ultimo addebito arriva dopo
        if (estratti.map(\.al) + [carta.ultimaSync].compactMap { $0 }).contains(where: { (0...attesa).contains(giorni(da: $0, a: giorno)) }) { return true }
        guard let primo = estratti.min(by: { $0.dal < $1.dal }), primo.dal <= giorno, giorno <= primo.al, let context = carta.modelContext else { return false }
        var d = FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data)])
        d.fetchLimit = 1
        return ((try? context.fetch(d))?.first?.data ?? .distantPast) >= primo.dal
    }

    /// La cifra è esattamente il debito di un estratto che nessun altro addebito ha saldato.
    private static func saldaEsattamente(_ m: Movimento, _ carta: Conto) -> Bool {
        carta.importazioni.contains { i in
            abs((i.saldoFinale ?? 0) - nelConto(m)) < 0.005 && (0...40).contains(giorni(da: i.al, a: m.data))
                && !carta.movimenti.contains { $0.data > i.al && !$0.coppia.isEmpty && $0.coppia != m.coppia && abs(nelConto($0) + nelConto(m)) < 0.005 }
        }
    }

    /// La carta di cui parla un addebito: ha le cifre stampate sui suoi estratti ("SALDO E/C CARTA *4417"), o la paga chi porta il suo nome
    /// ("GAMMA CARD SPA"). Il nome da solo non basta: con «Carta Eni» tra i conti, la bolletta di Eni Plenitude resta una bolletta.
    private static func cartaNominata(in m: Movimento, _ l: LetturaMovimento, con s: Schedario) -> Conto? {
        let testo = m.descrizioneOriginale.lowercased(), parole = Classificatore.parole(testo)
        func cifre(_ c: Conto) -> Bool {
            c.profiliImport.contains { p in
                guard let n = p.firmaIntestazione.split(separator: ":").last.map(String.init), n.count >= 4, n.allSatisfy(\.isNumber), parole.contains(n) else { return false }
                return ["*", "x", "•", "carta ", "card "].contains { testo.contains($0 + n) }   // non un numero di fattura
            }
        }
        return s.carte.first(where: cifre)
            ?? (parole.isDisjoint(with: ["carta", "card", "saldo", "estratto"]) ? nil : s.carte.first { distanzaNomi($0.nome + " " + $0.istituto, l.parole.joined(separator: " ")) == 0 })
    }

    /// L'uscita mensile che salda una carta: se i suoi acquisti sono nell'app diventa un giroconto, con l'entrata sulla carta; senza
    /// quella metà il debito crescerebbe a ogni estratto. Se poi l'estratto porta la riga del pagamento, la completa.
    /// false = non è il pagamento di una carta, o manca il suo estratto.
    static func pagaCarta(_ m: Movimento, con s: Schedario, in context: ModelContext) -> Bool {
        // una carta in franchi la paga il conto in franchi
        func paga(_ c: Conto) -> Bool { m.valutaOriginale == nil || m.valutaOriginale == c.valuta }
        guard m.importo < 0, m.coppia.isEmpty, m.rimborsoDi == nil, m.tipo == .giroconto || m.daRiconoscere, m.fonte != .iban, mezzo(m) != .carta,
              (s.carte + s.carteArchiviate).contains(where: paga) else { return false }
        let d = DatiMovimento(m), l = LetturaMovimento(d)
        let marchio = ArchivioEsercenti.marchio(nome: l.parole, testo: l.base, bonifico: l.bonifico)
        let nominata = cartaNominata(in: m, l, con: s), dichiarata = nominata != nil || marchio?.emittente == true
            || ArchivioEsercenti.operazione(codice: d.codiceOperazione, nome: l.parole, testo: l.testo, importo: d.importo, decisive: true)?.saldoCarta == true
        var carta: Conto?
        // la cifra è il debito di un estratto: è il suo pagamento, qualunque cosa dica la descrizione
        if dichiarata || m.daRiconoscere || m.fonte == .regola || m.fonte == .utente { carta = (s.carte + s.carteArchiviate).first { paga($0) && saldaEsattamente(m, $0) } }
        if carta == nil, let nominata, coperta(nominata, al: m.data) { carta = nominata }
        if carta == nil, dichiarata, nominata == nil, let c = s.carta(pagataDa: l, emittente: marchio?.emittente == true ? marchio : nil, diversaDa: m.conto), coperta(c, al: m.data) { carta = c }
        // l'ultimo addebito di una carta estinta arriva quando l'utente l'ha già archiviata
        if carta == nil, let e = marchio, e.emittente { carta = s.carteArchiviate(di: e).first { coperta($0, al: m.data) } }
        guard let carta, paga(carta) else { return false }
        segnaComeGiroconto(m)
        segnaGiroconto(m, in: context)
        if m.coppia.isEmpty, carta.ebAccountUid == nil {
            let entrata = Movimento(data: m.data, importo: -m.importo, tipo: .giroconto, titolo: String(localized: "Pagamento estratto conto"), origine: m.origine, stato: .confermato, conto: carta)
            entrata.idEsterno = prefissoSaldoCarta + (m.idEsterno ?? UUID().uuidString)
            (entrata.importoOriginale, entrata.valutaOriginale, entrata.cambioStorico) = (m.importoOriginale.map { -$0 }, m.valutaOriginale, m.cambioStorico)
            context.insert(entrata)
            lega(m, entrata)
        }
        return true
    }

    /// È arrivato un estratto della carta: le uscite che la pagano, contate finora come spese perché mancava il dettaglio, diventano
    /// spostamenti.
    static func sistemaPagamenti(dal: Date, in context: ModelContext) {
        let s = Schedario(context)
        for m in Contabilita.movimenti(da: dal, a: .distantFuture, in: context) where m.importo < 0 { _ = pagaCarta(m, con: s, in: context) }
    }

    /// L'estratto di una carta è stato annullato (`dal`: il suo primo giorno), o non è mai arrivato: gli addebiti che pagava, senza più il dettaglio,
    /// tornano a essere la spesa.
    static func riapriPagamenti(di carta: Conto, dal: Date? = nil, in context: ModelContext, oggi: Date = Date()) {
        lazy var s = Schedario(context)
        func rileggi(_ m: Movimento) {
            sciogli(m, in: context)
            cercaMeta(di: m, Classificatore.riclassifica(m, con: s), con: s, in: context)
        }
        // non da `carta.movimenti`: succede a ogni apertura, e li caricherebbe tutti
        let prefisso = prefissoSaldoCarta, saldi = (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno?.starts(with: prefisso) == true }))) ?? []
        for meta in saldi where meta.conto === carta {
            guard let pagamento = altraMeta(di: meta, in: context), pagamento.fonte != .utente, !coperta(carta, al: pagamento.data, oggi: oggi), !saldaEsattamente(pagamento, carta) else { continue }
            rileggi(pagamento)
        }
        // l'altra metà era una riga di quel file, o la doveva mandare la banca: un addebito rimasto solo era uno spostamento sulla sua parola
        guard let dal else { return }
        for m in Contabilita.movimenti(da: dal, a: .distantFuture, in: context) where m.tipo == .giroconto && m.coppia.isEmpty && m.importo < 0 && m.rimborsoDi == nil && m.fonte != .utente { rileggi(m) }
    }

    // MARK: Costo del cambio

    static let prefissoCambio = "costo-cambio:"

    /// Costo di un cambio tra conti propri in valute diverse (spread e commissioni nascoste nel tasso): quanto è uscito
    /// meno quanto è entrato, in euro al cambio BCE. Diventa una spesa in "Commissioni bancarie" senza conto, perché
    /// i saldi dei conti lo contengono già. Se il cambio è stato quello BCE, o migliore, non si registra nulla: i cambi hanno quattro decimali,
    /// e su mille euro pochi centesimi sono solo l'arrotondamento.
    static func registraCostoCambio(_ a: Movimento, _ b: Movimento, in context: ModelContext) {
        guard !a.coppia.isEmpty else { return }
        let chiave: String? = prefissoCambio + a.coppia   // non l'id di una metà: cambia quando arriva dalla banca
        func conId(_ id: String?) -> Movimento? { (try? context.fetch(FetchDescriptor<Movimento>(predicate: #Predicate { $0.idEsterno == id })))?.first }
        let esistente = conId(chiave) ?? [a, b].compactMap(\.idEsterno).lazy.compactMap { conId(prefissoCambio + $0) }.first   // la prima versione usava l'id
        esistente?.idEsterno = chiave
        let costo = a.valutaOriginale == b.valutaOriginale ? 0 : (-(a.importo + b.importo)).centesimi   // spostata una metà su un altro conto, può non essere più un cambio
        guard costo >= max(0.01, abs(a.importo) * 0.0002) else {
            if let esistente { context.delete(esistente) }
            return
        }
        let (uscita, entrata) = a.importo < 0 ? (a, b) : (b, a)
        let m = esistente ?? {
            let titolo = String(localized: "Costo del cambio \(uscita.valutaOriginale ?? "EUR") → \(entrata.valutaOriginale ?? "EUR")")
            let nuovo = Movimento(data: max(a.data, b.data), importo: 0, tipo: .spesa, titolo: titolo, origine: (a.valutaOriginale == nil ? b : a).origine, stato: .confermato)
            nuovo.idEsterno = chiave
            nuovo.sottocategoria = "Cambio valuta"
            context.insert(nuovo)
            return nuovo
        }()
        m.importo = -costo
        m.data = max(a.data, b.data)
        if m.categoria == nil { m.categoria = Classificatore.categoria(nome: "Commissioni bancarie", in: context) }
    }
}

#if DEBUG
/// Un database in memoria con ciò che serve a provare banche, estratti e contanti: giorni fissi, così il risultato non dipende da oggi.
final class BancoDiProva {
    let ctx = ModelContext(try! ModelContainer(for: Persistenza.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    private var contatore = 0

    init() {
        Sincronizzazione.eliminati = []   // in una casa finta: vedi strumenti/verifica.sh
        DatiIniziali.inserisciSeVuoto(ctx)
        contanti.saldoInizialeData = .distantPast   // le prove hanno giorni fissi, il conto nasce oggi
    }

    static func giorno(_ a: Int, _ m: Int, _ g: Int) -> Date { calendario.date(from: DateComponents(year: a, month: m, day: g))! }

    func conto(_ nome: String, _ tipo: TipoConto = .corrente, istituto: String = "", valuta: String = "EUR", iban: String? = nil) -> Conto {
        let c = Conto(nome: nome, tipo: tipo, istituto: istituto)
        c.valuta = valuta
        c.iban = iban
        c.ebImpronta = "impronta di " + nome
        ctx.insert(c)
        return c
    }

    /// Un movimento che arriva dalla banca (o da un estratto) su un conto.
    @discardableResult
    func arriva(_ data: Date, _ importo: Double, _ descrizione: String, _ conto: Conto, iban: String? = nil, codice: String? = nil, origine: Origine = .banca) -> Movimento {
        contatore += 1
        var d = DatiMovimento(descrizione: descrizione, importo: importo, iban: iban, codiceOperazione: codice, data: data), acquisto: Date?
        if origine == .banca {   // con ciò che ha detto la banca, come succede davvero: anche il giorno dell'acquisto, se il testo lo dice
            d.originale = Data(Sincronizzazione.finta(EnableBanking.giornoISO(data), importo, descrizione, codice: codice, valuta: conto.valuta).utf8)
            acquisto = (try? EnableBanking.Transazione(d.originale!))?.giornoAcquisto
        }
        return Sincronizzazione.registra(d, data: acquisto ?? data, certa: acquisto != nil, idEsterno: origine == .banca ? Riconoscimento.prefissi(conto)[0] + "prova-\(contatore)" : "file:\(contatore)", conto: conto, origine: origine, con: Schedario(ctx), in: ctx)
    }

    func scontrino(_ negozio: String, _ data: Date, _ totale: Double, _ conto: Conto?) -> Movimento {
        let s = Scontrino(negozio: negozio, data: data, totale: totale)
        ctx.insert(s)
        let m = Movimento(data: data, importo: -totale, tipo: .spesa, titolo: negozio, origine: .scontrino, stato: .daConfermare, conto: conto)
        ctx.insert(m)
        s.movimento = m
        return m
    }

    /// Un estratto già importato.
    func chiudi(_ carta: Conto, _ dal: Date, _ al: Date, saldo: Double?) {
        let i = Importazione(nomeFile: "estratto", dal: dal, al: al, righe: 0, totale: 0, saldoFinale: saldo, conto: nil)
        ctx.insert(i)
        i.conto = carta
    }

    var movimenti: [Movimento] { (try? ctx.fetch(FetchDescriptor<Movimento>(sortBy: [SortDescriptor(\.data), SortDescriptor(\.importo)]))) ?? [] }
    var contanti: Conto { DatiIniziali.contoContanti(in: ctx) }
    var totali: Contabilita.Totali { Contabilita.totali(movimenti) }
    /// Per i messaggi dei controlli che non tornano.
    var elenco: String { movimenti.map { "\n\($0.data.breve) \($0.importo) \($0.tipo) \($0.categoria?.nome ?? "—") «\($0.titolo)» \($0.conto?.nome ?? "—") [\($0.fonteRaw)]" }.joined() }
}

extension Abbinamento {
    static func autoverifica() {
        func g(_ a: Int, _ m: Int, _ d: Int) -> Date { BancoDiProva.giorno(a, m, d) }

        // giorni di banca aperta: Capodanno, Pasqua, 4 ottobre 2027 (lunedì)
        precondition(pasqua(2027) == g(2027, 3, 28) && pasqua(2026) == g(2026, 4, 5) && pasqua(2038) == g(2038, 4, 25))
        precondition(giorniLavorativi(g(2026, 12, 31), g(2027, 1, 4)) == 1 && giorniLavorativi(g(2027, 3, 30), g(2027, 3, 25)) == 1)
        precondition(giorniLavorativi(g(2027, 1, 11), g(2027, 1, 15)) == 4 && giorniLavorativi(g(2027, 1, 11), g(2027, 1, 11)) == 0 && festivo(g(2027, 10, 4)))

        do {   // le due metà di un bonifico tra conti propri, anche con le feste in mezzo e senza nessuna parola che lo dica
            let b = BancoDiProva(), corrente = b.conto("Corrente"), deposito = b.conto("Deposito", .remunerato)
            for (via, arrivo) in [(g(2026, 12, 31), g(2027, 1, 4)), (g(2027, 3, 25), g(2027, 3, 30)), (g(2027, 5, 11), g(2027, 5, 10))] {
                let a = b.arriva(via, -700, "BONIFICO SEPA A L. ROSSI", corrente), z = b.arriva(arrivo, 700, "BONIFICO SEPA DA L. ROSSI", deposito)
                precondition(a.tipo == .giroconto && z.tipo == .giroconto && z.categoria == nil && !a.coppia.isEmpty && a.coppia == z.coppia, "giroconto \(via.breve)")
            }
            precondition(b.totali.entrate == 0 && b.totali.spese == 0, b.elenco)
            // troppo lontane, importo diverso, stesso conto, già decisa dall'utente: no
            let lontana = b.arriva(g(2027, 6, 7), -40, "BONIFICO A M. BIANCHI", corrente)
            b.arriva(g(2027, 6, 14), 40, "BONIFICO DA M. BIANCHI", deposito)
            b.arriva(g(2027, 6, 7), 40.5, "BONIFICO DA M. VERDI", deposito)
            b.arriva(g(2027, 6, 7), 40, "BONIFICO DA M. NERI", corrente)
            let mia = b.arriva(g(2027, 6, 21), 90, "BONIFICO DA M. NERI", deposito)
            mia.fonte = .utente
            let altra = b.arriva(g(2027, 6, 21), -90, "BONIFICO A M. BIANCHI", corrente)
            precondition(lontana.tipo == .spesa && mia.tipo == .entrata && altra.tipo == .spesa, b.elenco)
        }
        do {   // chi paga qualcuno non sposta soldi: POS, addebito diretto, prelievo (che ha già la sua metà), IBAN di un altro
            let b = BancoDiProva(), a = b.conto("Uno", iban: "IT60X0542811101000000123456"), z = b.conto("Due", iban: "IT28W8000000292100645211151")
            for (i, d) in ["PAGAMENTO POS KROMAX", "ADDEBITO SDD KROMAX SPA", "PRELIEVO BANCOMAT"].enumerated() {
                let v = Double(30 + i)
                let uscita = b.arriva(g(2027, 1, 11 + 7 * i), -v, d, a), amico = b.arriva(g(2027, 1, 12 + 7 * i), v, "BONIFICO DA LUCA VERDI", z)
                precondition(amico.tipo == .entrata && (i == 2 ? uscita.tipo == .giroconto : uscita.tipo == .spesa), "falso giroconto: \(d)")
            }
            b.arriva(g(2027, 2, 8), 77, "BONIFICO DA LUCA VERDI", z)
            precondition(b.arriva(g(2027, 2, 9), -77, "BONIFICO A LUCA BIANCHI", a, iban: "DE89370400440532013000").tipo == .spesa, "l'IBAN dice che è di un altro")
            precondition(b.arriva(g(2027, 2, 9), -78, "BONIFICO A L. ROSSI", a, iban: "IT28 W800 0000 2921 0064 5211 151").fonte == .iban)
            precondition(Contabilita.saldo(b.contanti) == 32, b.elenco)
            // la commissione di un prelievo non è un altro prelievo
            b.arriva(g(2027, 2, 15), -100, "PRELIEVO BANCOMAT", a)
            for (d, v) in [("COMMISSIONE PRELIEVO ALTRA BANCA", -2.1), ("Commissione: Cash withdrawal at ATM", -2)] { precondition(b.arriva(g(2027, 2, 15), v, d, a).tipo == .spesa, d) }
            precondition(Contabilita.saldo(b.contanti) == 132, b.elenco)
        }
        do {   // una frase o il nome di una banca non bastano: senza l'altro conto nell'app sono soldi usciti (o entrati) davvero
            let casi: [(String, Double)] = [("Trasferimento a Mario Rossi", -20), ("RICARICA CARTA PREPAGATA N. ****8812", -200), ("ADDEBITO CARTA DI CREDITO", -640), ("BONIFICO A HYPE SPA", -300),
                                            ("WISE**4471* BRUSSELS BEL", -100), ("ADDEBITO SDD NEXI PAYMENTS SPA SALDO E/C", -812.4), ("Top-Up by *4471", 50)]
            let solo = BancoDiProva(), unico = solo.conto("Corrente")
            for (i, (d, v)) in casi.enumerated() {
                let m = solo.arriva(g(2027, 1, 4).aggiungendo(giorni: i * 14), v, d, unico)
                precondition(m.tipo == (v < 0 ? .spesa : .entrata) && m.daRiconoscere, "\(d): \(m.tipo) \(m.fonteRaw)")
            }
            precondition(solo.totali.spese == 2072.4 && solo.totali.entrate == 50, solo.elenco)
            let tanti = BancoDiProva(), corrente = tanti.conto("Corrente")
            _ = tanti.conto("Prepagata", istituto: "Hype"); _ = tanti.conto("Conto in viaggio", istituto: "Wise Europe SA"); _ = tanti.conto("Risparmi", .remunerato)
            precondition(tanti.arriva(g(2027, 1, 4), -300, "BONIFICO A HYPE SPA", corrente).tipo == .giroconto, tanti.elenco)
            precondition(tanti.arriva(g(2027, 1, 4), -100, "WISE**4471* BRUSSELS BEL", corrente).tipo == .giroconto, tanti.elenco)
            precondition(tanti.arriva(g(2027, 1, 4), -50, "TRASFERIMENTO SU DEPOSITO", corrente).tipo == .giroconto, tanti.elenco)
            precondition(tanti.arriva(g(2027, 1, 4), -51, "GIROCONTO", corrente).tipo == .giroconto && tanti.arriva(g(2027, 1, 4), -52, "To pocket EUR Vacanze", corrente).tipo == .giroconto, tanti.elenco)
        }
        do {   // PayPal com'è davvero: non dice da dove prende i soldi, il saldo lasciato dagli amici paga una parte, e ogni tanto torna in banca
            let b = BancoDiProva(), corrente = b.conto("Corrente"), paypal = b.conto("PayPal", istituto: "PayPal")
            b.arriva(g(2027, 3, 8), 4, "MARCO VERDI", paypal)
            b.arriva(g(2027, 3, 8), -31, "LUCA NERI", paypal)
            let parte = b.arriva(g(2027, 3, 10), -27, "ADDEBITO DIRETTO PayPal Europe S.a.r.l.", corrente)
            b.arriva(g(2027, 3, 14), 26, "ANNA BLU", paypal)
            b.arriva(g(2027, 3, 15), -26, "", paypal, codice: "PAYMENT-MONEY_TRANSFER")
            let ritorno = b.arriva(g(2027, 3, 16), 26, "BONIFICO DA PayPal Europe S.a.r.l.", corrente)
            // verso una banca che l'app non vede
            b.arriva(g(2027, 3, 20), 45, "ANNA BLU", paypal)
            b.arriva(g(2027, 3, 21), -45, "", paypal, codice: "PAYMENT-MONEY_TRANSFER")
            // PayPal non ha mandato l'acquisto: la spesa è quella della banca
            let solo = b.arriva(g(2027, 3, 25), -38, "ADDEBITO DIRETTO PayPal Europe S.a.r.l.", corrente)
            let quanti = b.movimenti.count
            for _ in 1...2 { pareggiaPayPal(in: b.ctx) }
            precondition(parte.tipo == .giroconto && !parte.coppia.isEmpty && ritorno.tipo == .giroconto && !ritorno.coppia.isEmpty && solo.tipo == .spesa && b.movimenti.count == quanti + 1, b.elenco)
            precondition(abs(b.totali.spese - 69) < 0.01 && abs(b.totali.entrate - 75) < 0.01, "PayPal vero: spese \(b.totali.spese) entrate \(b.totali.entrate)" + b.elenco)
        }
        do {   // PayPal collegato insieme alla carta e al conto da cui prende i soldi: la spesa è una sola, col nome vero del negozio
            let b = BancoDiProva(), corrente = b.conto("Corrente"), carta = b.conto("Carta", .carta), paypal = b.conto("PayPal", istituto: "PayPal")
            // dal conto: la banca dice solo «PayPal»
            b.arriva(g(2027, 1, 11), -18.4, "KROMAX SPA", paypal)
            b.arriva(g(2027, 1, 11), 18.4, "Bank Deposit to PP Account", paypal)
            b.arriva(g(2027, 1, 13), -18.4, "ADDEBITO DIRETTO SDD - SDD CORE: 5AB12345C6DEF PayPal Europe S.a.r.l. et Cie S.C.A", corrente)
            // con la carta: il negozio c'è scritto anche lì, e PayPal può non dire da dove ha preso i soldi
            b.arriva(g(2027, 1, 18), -12.5, "ZALANDO SE", paypal)
            b.arriva(g(2027, 1, 18), 12.5, "General Card Deposit", paypal)
            b.arriva(g(2027, 1, 19), -12.5, "PAYPAL *ZALANDO 35314369001", carta)
            b.arriva(g(2027, 1, 25), -7.9, "SPOTIFY AB", paypal)
            b.arriva(g(2027, 1, 26), -7.9, "PAYPAL *SPOTIFYAB 35314369001 LUX", carta)
            // pagato col saldo che c'era, e prima che PayPal fosse collegato
            b.arriva(g(2027, 1, 28), -5, "BAR ALFA", paypal)
            b.arriva(g(2026, 11, 3), -33, "PAYPAL *DECATHLON 35314369001", carta)
            precondition(abs(b.totali.spese - 76.8) < 0.01 && b.totali.entrate == 0, "PayPal: spese \(b.totali.spese) entrate \(b.totali.entrate)" + b.elenco)
            // un rimborso torna indietro per la stessa strada, e due spese uguali lo stesso giorno restano due
            b.arriva(g(2027, 2, 3), 12.5, "ZALANDO SE", paypal)
            b.arriva(g(2027, 2, 3), -12.5, "General Card Withdrawal", paypal)
            b.arriva(g(2027, 2, 5), 12.5, "PAYPAL *ZALANDO 35314369001", carta)
            for _ in 1...2 { b.arriva(g(2027, 2, 9), -4, "METRO ALFA", paypal) }
            for _ in 1...2 { b.arriva(g(2027, 2, 10), -4, "PAYPAL *METROALFA 35314369001", carta) }
            precondition(abs(b.totali.spese - 72.3) < 0.01 && b.totali.entrate == 0, "rimborso e doppie: spese \(b.totali.spese) entrate \(b.totali.entrate)" + b.elenco)
            // eliminato l'addebito, la metà creata dall'app se ne va con lui
            let creati = b.movimenti.filter { ($0.idEsterno ?? "").hasPrefix(prefissoPayPal) }.count
            Contabilita.elimina(b.movimenti.last { $0.descrizioneOriginale.contains("METROALFA") }!, in: b.ctx)
            precondition(b.movimenti.filter { ($0.idEsterno ?? "").hasPrefix(prefissoPayPal) }.count == creati - 1 && abs(b.totali.spese - 72.3) < 0.01, b.elenco)

            // PayPal collegato dopo: la carta c'era già, con una categoria scelta a mano. E i soldi veri presi dal conto prendono il posto di quelli creati
            let c = BancoDiProva(), visa = c.conto("Visa", .carta)
            let vecchia = c.arriva(g(2027, 1, 19), -20, "PAYPAL *KROMAX 35314369001", visa)
            (vecchia.categoria, vecchia.fonte) = (Schedario(c.ctx).categoria("Salute"), .utente)
            let nuovo = c.conto("PayPal")
            let spesa = c.arriva(g(2027, 1, 18), -20, "KROMAX SPA", nuovo)
            c.arriva(g(2027, 1, 18), 20, "General Card Deposit", nuovo)
            precondition(c.movimenti.count == 3 && vecchia.tipo == .giroconto && spesa.tipo == .spesa && DatiIniziali.è(spesa.categoria, "Salute") && c.totali.spese == 20 && c.totali.entrate == 0, c.elenco)
            // chi non ha collegato PayPal vede la spesa sulla carta, come sempre
            let solo = BancoDiProva(), sua = solo.conto("Visa", .carta)
            precondition(solo.arriva(g(2027, 1, 19), -20, "PAYPAL *KROMAX 35314369001", sua).tipo == .spesa)
        }
        do {   // correggere o eliminare una metà sistema l'altra
            let b = BancoDiProva(), a = b.conto("Uno"), z = b.conto("Due")
            let uscita = b.arriva(g(2027, 1, 11), -60, "BONIFICO A LUCA VERDI", a), entrata = b.arriva(g(2027, 1, 12), 60, "BONIFICO DA ANNA NERI", z)
            precondition(uscita.tipo == .giroconto && entrata.tipo == .giroconto, b.elenco)
            uscita.tipo = .spesa
            uscita.fonte = .utente
            sistema(uscita, in: b.ctx)
            precondition(entrata.tipo == .entrata && entrata.titolo == "Anna Neri" && entrata.coppia.isEmpty && uscita.coppia.isEmpty, "l'altra metà è rimasta un giroconto")
            let prelievo = b.arriva(g(2027, 1, 20), -100, "PRELIEVO BANCOMAT", a)
            precondition(Contabilita.saldo(b.contanti) == 100, b.elenco)
            prelievo.importo = -80
            sistema(prelievo, in: b.ctx)
            precondition(Contabilita.saldo(b.contanti) == 80, b.elenco)
            Contabilita.elimina(prelievo, in: b.ctx)
            try! b.ctx.save()
            precondition(Contabilita.saldo(b.contanti) == 0 && b.movimenti.count == 2, "contanti di un prelievo eliminato")
            // un versamento allo sportello consuma i contanti che l'app conosce, non quelli che non ha mai visto
            b.arriva(g(2027, 2, 1), 500, "VERSAMENTO CONTANTI", a)
            precondition(Contabilita.saldo(b.contanti) == 0, b.elenco)
            b.arriva(g(2027, 2, 2), -200, "PRELIEVO BANCOMAT", a)
            b.arriva(g(2027, 2, 3), 150, "VERSAMENTO CONTANTI", a)
            precondition(Contabilita.saldo(b.contanti) == 50, b.elenco)
        }
        do {   // carta non collegata: senza il suo estratto l'addebito è la spesa; quando l'estratto arriva diventa uno spostamento
            let b = BancoDiProva(), corrente = b.conto("Corrente"), carta = b.conto("Nexi", .carta)
            let gennaio = b.arriva(g(2027, 2, 4), -500, "NEXI PAYMENTS ADDEBITO DIRETTO", corrente)
            precondition(gennaio.tipo == .spesa && gennaio.titolo == "Nexi" && b.totali.spese == 500 && Contabilita.saldo(carta) == 0, "spesa sparita")
            for (d, v) in [(g(2026, 12, 28), -180.0), (g(2027, 1, 14), -320)] { b.arriva(d, v, "NEGOZIO", carta, origine: .estratto) }
            b.chiudi(carta, g(2026, 12, 20), g(2027, 1, 19), saldo: nil)
            sistemaPagamenti(dal: g(2026, 12, 1), in: b.ctx)
            precondition(gennaio.tipo == .giroconto && b.totali.spese == 500 && Contabilita.saldo(carta) == 0, "carta: \(gennaio.tipo) \(b.totali.spese) \(Contabilita.saldo(carta))")
            // il mese dopo arriva prima la riga dell'estratto con un'altra data, e non raddoppia
            b.arriva(g(2027, 2, 9), 500, "ADDEBITO IN C/C SALVO BUON FINE", carta, origine: .estratto)
            precondition(Contabilita.saldo(carta) == 0, "pagamento della carta contato due volte: \(Contabilita.saldo(carta))")
            // cifra uguale al debito dell'estratto: è il pagamento anche se la descrizione non dice niente
            b.chiudi(carta, g(2027, 1, 20), g(2027, 2, 21), saldo: -612.35)
            let muto = b.arriva(g(2027, 3, 4), -612.35, "ADDEBITO SDD SERVIZI XYZ", corrente)
            precondition(muto.tipo == .giroconto && Contabilita.saldo(carta) == 612.35, "debito esatto non riconosciuto")   // di quell'estratto qui ci sono solo i saldi
            precondition(b.arriva(g(2027, 3, 5), -612.35, "PAGAMENTO POS KROMAX", corrente).tipo == .spesa)
            // un addebito diretto può saldare una carta, e la riga del pagamento sull'estratto può avere un'altra data; tra due conti no
            let altra = b.conto("Oro", .carta), deposito = b.conto("Deposito", .remunerato)
            let sdd = b.arriva(g(2027, 4, 5), -77.7, "ADDEBITO DIRETTO EMITTENTE XYZW", corrente)
            b.arriva(g(2027, 4, 6), 77.7, "BONIFICO DA LUCA VERDI", deposito)
            precondition(sdd.tipo == .spesa && b.arriva(g(2027, 4, 12), 77.7, "PAGAMENTO", altra, origine: .estratto).coppia == sdd.coppia && sdd.tipo == .giroconto, b.elenco)
        }
        do {   // una carta di cui l'app non conosce l'emittente: la dicono le cifre stampate sull'estratto, o il suo nome
            let b = BancoDiProva(), corrente = b.conto("Corrente"), carta = b.conto("Gamma Card", .carta), profilo = ProfiloImport(nome: "estratto")
            b.ctx.insert(profilo)
            profilo.firmaIntestazione = "data|importo::4417"; profilo.conto = carta
            let testo = "ADDEBITO DIRETTO SDD CREDITOR ID. IT48999 GAMMA CARD SPA RIF. SALDO E/C CARTA *4417"
            b.arriva(g(2026, 11, 2), -30, "PAGAMENTO POS KROMAX", corrente)
            // pagava acquisti di prima che l'app avesse dati; prima di ogni estratto è ancora una spesa
            let novembre = b.arriva(g(2026, 11, 5), -487.2, testo, corrente)
            precondition(novembre.tipo == .spesa)
            b.chiudi(carta, g(2026, 10, 21), g(2026, 11, 20), saldo: nil)
            sistemaPagamenti(dal: g(2026, 10, 21), in: b.ctx)
            precondition(novembre.tipo == .giroconto && b.arriva(g(2026, 12, 7), -252.04, testo, corrente).tipo == .giroconto, b.elenco)
            // lo stesso nome senza una carta nel testo è un altro contratto
            precondition(b.arriva(g(2026, 12, 9), -60, "ADDEBITO SDD GAMMA ENERGIA SPA FATTURA 12", corrente).tipo == .spesa, b.elenco)
            // l'estratto è in ritardo: si aspetta. Se dopo cinque settimane non è arrivato, l'addebito torna una spesa
            precondition(coperta(carta, al: g(2027, 1, 5), oggi: g(2027, 1, 6)) && !coperta(carta, al: g(2027, 1, 5), oggi: g(2027, 2, 12)) && !coperta(carta, al: g(2027, 2, 5), oggi: g(2027, 2, 6)))
            riapriPagamenti(di: carta, in: b.ctx, oggi: g(2027, 2, 12))
            precondition(novembre.tipo == .giroconto && b.totali.spese == 90, b.elenco)
            // una storia più lunga dell'estratto: quell'addebito è l'unica traccia di spese vere
            b.arriva(g(2026, 9, 1), -5, "PAGAMENTO POS KROMAX", corrente)
            riapriPagamenti(di: carta, in: b.ctx, oggi: g(2027, 2, 12))
            precondition(novembre.tipo == .spesa && b.totali.spese == 582.2, b.elenco)
        }
        do {   // scontrini e addebiti
            let b = BancoDiProva(), corrente = b.conto("Corrente"), altro = b.conto("Altro conto")
            let bar = b.scontrino("Bar", g(2027, 1, 8), 12.34, corrente)
            precondition(attendeBanca(bar), b.elenco)
            precondition(b.arriva(g(2027, 1, 14), -12.34, "POS BAR", corrente) === bar && !bar.daConfermare && !attendeBanca(bar), "scontrino non confermato dalla banca")
            let dopo = b.scontrino("Negozio", g(2027, 1, 20), 34.56, nil)
            precondition(b.arriva(g(2027, 1, 18), -34.56, "POS ALTRO", corrente) !== dopo && dopo.daConfermare, "un addebito non precede lo scontrino")
            precondition(b.arriva(g(2027, 1, 21), -34.56, "POS NEGOZIO", corrente) === dopo && dopo.conto === corrente, "il conto lo dice la banca")
            precondition(distanzaNomi("Trattoria da Gino", "FARMACIA CENTRALE") == nil && distanzaNomi("Trattoria da Gino", "SUMUP *ROSSI MARIO") == 1 && distanzaNomi("Market Uno", "DESPAR") == 1)
            for (a, b, attesa) in [("Bar Centrale", "FARMACIA CENTRALE", nil), ("Bar Centrale", "BAR CENTRALE SNC", 0), ("Bar Tabacchi Rossi", "TABACCHI ROSSI", 0), ("Bar Sport", "BAR ROMA", 1),
                                   ("Bar Eni", "ENI STATION 1234", 0)] as [(String, String, Int?)] { precondition(distanzaNomi(a, b) == attesa, "\(a) e \(b)") }
            // stesso negozio su un altro conto: ha ragione la banca. Un altro mestiere con la stessa cifra: non è lui
            let cena = b.scontrino("Trattoria Rossi", g(2027, 2, 9), 45.2, corrente)
            precondition(b.arriva(g(2027, 2, 10), -45.2, "PAGAMENTO POS FARMACIA CENTRALE", altro) !== cena && b.arriva(g(2027, 2, 11), -45.2, "PAGAMENTO POS TRATTORIA ROSSI", altro) === cena)
            precondition(cena.conto === altro && b.movimenti.filter { $0.importo == -45.2 }.count == 2, b.elenco)
            let sbagliato = b.scontrino("Zeta", g(2027, 2, 12), 46.2, corrente)
            precondition(b.arriva(g(2027, 2, 13), -46.2, "POS 77120", altro) === sbagliato && sbagliato.conto === altro, "la carta usata non era quella indicata")
            // collegamento a mano: importo vicino (mancia, valuta estera) anche 20 giorni dopo
            let mancia = b.scontrino("Ristorante", g(2027, 2, 20), 50, corrente), conMancia = b.arriva(g(2027, 3, 11), -55, "POS RISTORANTE", corrente)
            precondition(pagamentiCollegabili(a: mancia, in: b.ctx).contains { $0 === conMancia }, b.elenco)
            // unendo scontrino e banca l'app impara chi c'è dietro una descrizione illeggibile; la volta dopo la riconosce da sola
            let caffe = b.scontrino("Bar della Piazza", g(2027, 4, 5), 3.7, nil)
            precondition(b.arriva(g(2027, 4, 6), -3.7, "SUMUP *ROSSI MARIO", corrente) === caffe && caffe.titolo == "Bar della Piazza")
            precondition(b.arriva(g(2027, 4, 9), -1.4, "SUMUP *ROSSI MARIO", corrente).titolo == "Bar della Piazza", "descrizione non imparata dallo scontrino")
            // la stessa descrizione per due negozi diversi non dice niente: l'app smette di fidarsene
            let uno = b.scontrino("Gelateria Uno", g(2027, 4, 12), 6.1, nil), due = b.scontrino("Copisteria Due", g(2027, 4, 12), 7.2, nil)
            precondition(b.arriva(g(2027, 4, 13), -6.1, "POS 4471 XYZW", corrente) === uno && b.arriva(g(2027, 4, 13), -7.2, "POS 4471 XYZW", corrente) === due)
            precondition(!["Gelateria Uno", "Copisteria Due"].contains(b.arriva(g(2027, 4, 13), -8.3, "POS 4471 XYZW", corrente).titolo), "descrizione ambigua imparata")
            // due scontrini uguali in attesa: l'addebito muto va al più vicino, ma non si impara di chi è
            let prima = b.scontrino("Osteria Nuova", g(2027, 4, 15), 21, nil), poi = b.scontrino("Pizzeria Uno", g(2027, 4, 16), 21, nil)
            precondition(b.arriva(g(2027, 4, 16), -21, "SUMUP *VERDI ANNA", corrente) === poi && Classificatore.regola(chiave: poi.chiave, ambito: .descrizioneBanca, in: b.ctx) == nil)
            precondition(b.arriva(g(2027, 4, 17), -21, "SUMUP *NERI ANNA", corrente) === prima && Classificatore.regola(chiave: prima.chiave, ambito: .descrizioneBanca, in: b.ctx) != nil)
            // la banca dice il giorno dell'acquisto: lo scontrino delle 10 del 6 non è del caffè del 5, né di quello del 9. Senza sapere che negozio
            // è, il nome non diventa una regola
            func paga(_ giorno: Int, _ testo: String) -> Movimento {
                Sincronizzazione.registra(DatiMovimento(descrizione: testo, importo: -1.45), data: g(2027, 6, giorno), certa: true, idEsterno: "certo-\(giorno)", conto: corrente, origine: .banca, con: Schedario(b.ctx), in: b.ctx)
            }
            let stazione = b.scontrino("Bar Stazione", g(2027, 6, 6).addingTimeInterval(36_000), 1.45, corrente)
            precondition(paga(5, "POS CAFFE DEL CORSO") !== stazione && paga(9, "SUMUP *BIANCHI UGO") !== stazione && paga(6, "SUMUP *VILLA ANDREA") === stazione, b.elenco)
            let lontano = b.scontrino("Zeltra Fiori", g(2027, 6, 7).addingTimeInterval(36_000), 1.45, corrente)
            precondition(paga(10, "ZELTRA FIORI SNC") === lontano, "stesso negozio: il giorno scritto dalla banca può essere quello in cui l'ha registrato")
            let grotto = b.scontrino("Zzgrotto", g(2027, 6, 12), 31, corrente)
            grotto.fonte = .segno
            precondition(b.arriva(g(2027, 6, 14), -31, "SUMUP *ZETA UGO", corrente) === grotto && grotto.daRiconoscere && b.arriva(g(2027, 6, 20), -32, "SUMUP *ZETA UGO", corrente).daRiconoscere, b.elenco)
            // Wallet sa con che carta si è pagato: lo stesso biglietto sull'altro conto è un altro
            let tram = Movimento(data: g(2027, 6, 22), importo: -2.2, tipo: .spesa, titolo: "ATM Milano", origine: .applePay, conto: altro)
            b.ctx.insert(tram)
            precondition(b.arriva(g(2027, 6, 23), -2.2, "PAGAMENTO POS ATM MILANO", corrente) !== tram && b.arriva(g(2027, 6, 23), -2.2, "PAGAMENTO POS ATM MILANO", altro) === tram, b.elenco)
            // un reso: il riaccredito arriva come entrata
            let reso = b.arriva(g(2027, 4, 20), 35, "ACCREDITO 7781 KROMAX", corrente)
            precondition(movimentoBancaPer(totale: -35, data: g(2027, 4, 19), negozio: "Kromax", in: b.ctx).map { $0.movimento === reso && $0.nome && $0.unico } == true, b.elenco)
            // la stessa transazione importata da un estratto e poi arrivata dalla banca collegata: niente doppione
            let daFile = b.arriva(g(2027, 5, 3), -61.7, "POS LIBRERIA", corrente, origine: .estratto)
            precondition(b.arriva(g(2027, 5, 4), -61.7, "PAGAMENTO POS LIBRERIA", corrente) === daFile)
        }
        do {   // la stessa cifra nello stesso negozio due giorni di fila, pagata con due carte: la banca dice il 18, e lo scontrino è quello del 18
            let b = BancoDiProva(), corrente = b.conto("Corrente"), ieri = b.scontrino("Farmacia Centrale", g(2027, 2, 17).addingTimeInterval(10.75 * 3_600), 23.44, nil)
            let oggi = b.scontrino("Farmacia Centrale", g(2027, 2, 18).addingTimeInterval(15.35 * 3_600), 23.44, nil)
            precondition(movimentoEsistentePer(importo: -23.44, data: g(2027, 2, 18), certa: true, conto: corrente, descrizione: "PAGAMENTO POS 18/02/2027 FARMACIA CENTRALE", in: b.ctx) === oggi
                && movimentoEsistentePer(importo: -23.44, data: g(2027, 2, 17), certa: true, conto: corrente, descrizione: "PAGAMENTO POS 17/02/2027 FARMACIA CENTRALE", in: b.ctx) === ieri, b.elenco)
        }
        do {   // la banca sa solo quando l'ha registrato: il giorno lo dice chi c'era, anche se arriva dopo; quello scritto dall'utente resta
            let b = BancoDiProva(), corrente = b.conto("Corrente")
            func banca(_ giorno: Date, _ importo: Double) -> Movimento {
                let m = b.arriva(giorno, importo, "PAGAMENTO POS KROMAX TORINO", corrente)
                m.datiBanca = Data(Sincronizzazione.finta(EnableBanking.giornoISO(giorno), importo, "PAGAMENTO POS KROMAX TORINO").utf8)
                return m
            }
            func foto(_ importo: Double) -> Scontrino { let s = Scontrino(negozio: "Kromax", data: g(2027, 1, 30), totale: importo); b.ctx.insert(s); return s }
            // l'utente ne ha corretto la cifra: lo scontrino con quella di prima è ancora il suo
            let corretta = banca(g(2027, 1, 12), -30)
            corretta.importo = -10
            precondition(movimentoBancaPer(totale: 30, data: g(2027, 1, 11), negozio: "Kromax", in: b.ctx)?.movimento === corretta && movimentoBancaPer(totale: 31, data: g(2027, 1, 11), negozio: "Kromax", in: b.ctx) == nil)
            let uno = banca(g(2027, 2, 2), -21), due = banca(g(2027, 2, 2), -22)
            due.data = g(2027, 2, 1)
            for m in [uno, due] { SalvataggioScansione.collega(foto(-m.importo), a: m, categoria: nil, sottocategoria: "", in: b.ctx) }
            precondition(uno.data == g(2027, 1, 30) && due.data == g(2027, 2, 1), b.elenco)
            // lo stesso per la riga di una lista scaricata dal sito, finché non arriva la banca col giorno vero
            func riga(_ importo: Double) -> Movimento {
                let m = b.arriva(g(2027, 2, 2), importo, "PAGAMENTO POS ZELTRA ROMA", corrente, origine: .estratto)
                m.idEsterno = ImportEstratto.identificativo(ParserEstratto.Riga(data: m.data, descrizione: m.descrizioneOriginale, importo: importo))
                return m
            }
            let lista = riga(-23), detta = riga(-24), slittata = riga(-24.5)
            slittata.data = g(2027, 1, 28)   // lo scontrino; la banca poi scrive il giorno dopo quello della lista
            precondition(b.arriva(g(2027, 2, 3), -24.5, "PAGAMENTO POS ZELTRA ROMA", corrente) === slittata, b.elenco)
            giornoVero(di: lista, g(2027, 1, 30))
            precondition(b.arriva(g(2027, 2, 2), -24, "PAGAMENTO POS 31/01/2027 ZELTRA ROMA", corrente) === detta && lista.data == g(2027, 1, 30) && detta.data == g(2027, 1, 31), b.elenco)
            // l'utente aveva diviso la spesa di uno scontrino, poi la collega a mano al suo addebito: resta divisa, col rimborso già arrivato
            let cena = b.scontrino("Trattoria Rossi", g(2027, 3, 5), 96, nil), amico = b.arriva(g(2027, 3, 7), 72, "BONIFICO DA LUCA VERDI", corrente), addebito = b.arriva(g(2027, 3, 25), -96, "POS 4471 XYZW", corrente)
            Rimborsi.dividi(cena, quotaAltri: 72)
            cena.nota = "Compleanno"
            Rimborsi.collega(amico, a: cena)
            SalvataggioScansione.collega(cena.scontrino!, a: addebito, categoria: nil, sottocategoria: "", in: b.ctx)
            try! b.ctx.save()
            precondition(amico.rimborsoDi === addebito && addebito.quotaAltri == 72 && addebito.rimborsato == 72 && addebito.nota == "Compleanno" && b.totali.spese == 148.5 && b.totali.entrate == 0, b.elenco)
            // due caffè uguali, ieri sera e stamattina: ognuno prende l'addebito del suo giorno, anche se mezzanotte è più vicina all'altro
            let caffè = [b.arriva(g(2027, 5, 5), -1.4, "PAGAMENTO POS 04/05/2027 BAR SPORT", corrente), b.arriva(g(2027, 5, 5), -1.4, "PAGAMENTO POS 05/05/2027 BAR SPORT", corrente)]
            precondition(movimentoBancaPer(totale: 1.4, data: g(2027, 5, 4).addingTimeInterval(21 * 3_600), negozio: "Bar Sport", in: b.ctx)?.movimento === caffè[0], b.elenco)
            // di due righe uguali dello stesso giorno in una lista ognuna trova la sua
            let bonifico = b.arriva(g(2027, 5, 26), -44.5, "BONIFICO A LUCA VERDI", corrente, origine: .estratto), maglia = b.arriva(g(2027, 5, 26), -44.5, "PAGAMENTO POS ZARA MILANO", corrente, origine: .estratto)
            precondition(b.arriva(g(2027, 5, 26), -44.5, "PAGAMENTO POS ZARA MILANO", corrente) === maglia && b.arriva(g(2027, 5, 26), -44.5, "BONIFICO A LUCA VERDI", corrente) === bonifico, b.elenco)
            // un centesimo di differenza è un'altra spesa
            let quasi = b.scontrino("Bar Sport", g(2027, 5, 28), 4.01, nil)
            precondition(b.arriva(g(2027, 5, 29), -4, "PAGAMENTO POS BAR SPORT", corrente) !== quasi && b.arriva(g(2027, 5, 29), -4.01, "PAGAMENTO POS BAR SPORT", corrente) === quasi, b.elenco)
            // un bonifico o la rata del mutuo della stessa cifra non sono lo scontrino, né prima né dopo
            let pranzo = b.scontrino("Trattoria Rossi", g(2027, 6, 1), 50, nil)
            for (n, testo) in ["BONIFICO A LUCA VERDI", "ADDEBITO SDD ENEL ENERGIA", "ADDEBITO CARTA DI CREDITO", "RATA MUTUO"].enumerated() { precondition(b.arriva(g(2027, 6, 2), -50, testo, corrente) !== pranzo, "\(n) \(b.elenco)") }
            precondition(movimentoBancaPer(totale: 50, data: g(2027, 6, 1), negozio: "Pizzeria Bianchi", in: b.ctx) == nil && b.arriva(g(2027, 6, 3), -50, "PAGAMENTO POS TRATTORIA ROSSI ROMA", corrente) === pranzo, b.elenco)
            // per l'utente lo scontrino è uno spostamento: il suo addebito non insegna niente sugli altri acquisti lì
            let spostamento = b.scontrino("Zzquix", g(2027, 6, 20), 41, nil)
            (spostamento.tipo, spostamento.categoria, spostamento.fonte) = (.giroconto, nil, .utente)
            _ = b.arriva(g(2027, 6, 21), -41, "PAGAMENTO POS ZZQUIX ROMA", corrente)
            precondition(spostamento.idEsterno != nil && b.arriva(g(2027, 6, 25), -42, "PAGAMENTO POS ZZQUIX ROMA", corrente).categoria != nil, b.elenco)
            // scritto a mano sul suo conto, e lo scontrino di un acquisto uguale fatto con un'altra carta: l'addebito è di quello scritto
            let aMano = Movimento(data: g(2027, 7, 1), importo: -35, tipo: .spesa, titolo: "Kromax", origine: .manuale, stato: .confermato)
            b.ctx.insert(aMano)
            aMano.conto = corrente
            _ = b.scontrino("Kromax", g(2027, 7, 1), 35, nil)
            precondition(b.arriva(g(2027, 7, 2), -35, "PAGAMENTO POS KROMAX TORINO", corrente) === aMano, b.elenco)
            // la spesa di uno scontrino che l'utente ha eliminato tenendola: l'addebito di cinque giorni dopo è ancora il suo
            let tenuta = b.scontrino("Zeltra", g(2027, 4, 5), 40, nil)
            SalvataggioScansione.elimina(tenuta.scontrino!, conSpesa: false, in: b.ctx)
            precondition(b.arriva(g(2027, 4, 10), -40, "PAGAMENTO POS ZELTRA ROMA", corrente) === tenuta, b.elenco)
        }
        do {   // conto in franchi: importo in euro al cambio, saldo nella valuta del conto, giroconto EUR → CHF col 3% di margine
            let cambioPrima = UserDefaults.standard.double(forKey: "cambio.CHF")
            defer { UserDefaults.standard.set(cambioPrima, forKey: "cambio.CHF") }
            Portafoglio.salvaCambio("CHF", 1.07)
            let b = BancoDiProva(), corrente = b.conto("Corrente"), svizzero = b.conto("Svizzero", valuta: "CHF")
            let chf = b.arriva(g(2027, 1, 7), -100, "COOP PRONTO", svizzero)
            precondition(chf.importo == -107 && chf.importoOriginale == -100 && chf.valutaOriginale == "CHF" && Contabilita.saldoInValuta(svizzero) == -100, b.elenco)
            let via = b.arriva(g(2027, 1, 11), -1_000, "BONIFICO SEPA SWISS", corrente), arrivo = b.arriva(g(2027, 1, 12), 920, "GUTSCHRIFT", svizzero)
            precondition(via.tipo == .giroconto && arrivo.tipo == .giroconto, b.elenco)
            // il cambio è costato 1000 − 984,40 = 15,60 €: spesa senza conto in Commissioni bancarie, che non tocca i saldi
            let costo = b.movimenti.first { ($0.idEsterno ?? "").hasPrefix(prefissoCambio) }
            precondition(costo?.importo == -15.6 && costo?.conto == nil && DatiIniziali.è(costo?.categoria, "Commissioni bancarie") && costo?.daConfermare == false)
            sciogli(via, in: b.ctx)
            precondition(!b.movimenti.contains { ($0.idEsterno ?? "").hasPrefix(prefissoCambio) }, b.elenco)
            // un cambio nella stessa banca: le due metà si chiamano «Cambio valuta», che da sola sarebbe una commissione
            let euro = b.arriva(g(2027, 1, 20), -500, "Cambio valuta EUR CHF", corrente), franchi = b.arriva(g(2027, 1, 20), 467.29, "Cambio valuta EUR CHF", svizzero)
            precondition(euro.tipo == .giroconto && franchi.tipo == .giroconto && b.arriva(g(2027, 1, 20), -2.5, "Commissione cambio valuta", corrente).tipo == .spesa, b.elenco)
            // prelievo in franchi: quando arriva il cambio di quel giorno i contanti lo seguono, e non è costato niente
            let prelievo = b.arriva(g(2027, 1, 25), -100, "PRELIEVO BANCOMAT", svizzero), quanti = b.movimenti.count
            prelievo.importo = -110
            segnaGiroconto(prelievo, in: b.ctx)
            precondition(altraMeta(di: prelievo, in: b.ctx)?.importo == 110 && b.movimenti.count == quanti, b.elenco)
            let pane = b.scontrino("Panetteria", g(2027, 2, 1), 0, svizzero)
            Contabilita.imposta(pane, importoInValuta: -8.5, valuta: "CHF")
            pane.importo -= 0.03   // convertito col cambio di un altro giorno
            precondition(b.arriva(g(2027, 2, 2), -8.5, "KARTE PANETTERIA", svizzero) === pane, "scontrino in franchi")
            // 9,50 € di scontrino e 9,50 franchi di addebito sono due spese, se il nome non dice che il negozio è lo stesso
            let inEuro = b.scontrino("Kiosk", g(2027, 2, 8), 9.5, nil)
            precondition(b.arriva(g(2027, 2, 9), -9.5, "KARTE XYZW", svizzero) !== inEuro && inEuro.daConfermare, "euro uniti a franchi")
            // pagato in franchi con la carta in euro: la cifra è un'altra, ma il negozio è quello
            let estero = b.scontrino("Panetteria Muster", g(2027, 2, 12), 0, nil)
            Contabilita.imposta(estero, importoInValuta: -9.5, valuta: "CHF")
            estero.scontrino?.valuta = "CHF"
            precondition(movimentoBancaPer(totale: 9.5, valuta: "CHF", data: g(2027, 2, 12), negozio: "Panetteria Muster", in: b.ctx) == nil)
            precondition(b.arriva(g(2027, 2, 14), -10.3, "PANETTERIA MUSTER BASEL", corrente) === estero && estero.importo == -10.3 && estero.valutaOriginale == nil && estero.scontrino?.valuta == "CHF", b.elenco)
            // tra due conti in franchi contano i franchi: in euro, al cambio di due giorni diversi, non tornerebbe mai
            let partito = b.arriva(g(2027, 3, 1), -500, "BONIFICO A L. ROSSI", svizzero)
            partito.importo = -532.5
            precondition(b.arriva(g(2027, 3, 2), 500, "BONIFICO DA L. ROSSI", b.conto("Altro svizzero", valuta: "CHF")).coppia == partito.coppia && partito.tipo == .giroconto, b.elenco)
        }
        do {   // una carta in franchi pagata dal conto in franchi: gli acquisti contano una volta. Di una estinta e già archiviata può arrivare ancora l'ultimo addebito
            let cambioPrima = UserDefaults.standard.double(forKey: "cambio.CHF")
            defer { UserDefaults.standard.set(cambioPrima, forKey: "cambio.CHF") }
            Portafoglio.salvaCambio("CHF", 1.07)
            let b = BancoDiProva(), svizzero = b.conto("Svizzero", valuta: "CHF"), viseca = b.conto("Viseca", .carta, valuta: "CHF"), corrente = b.conto("Corrente"), nexi = b.conto("Nexi", .carta)
            for c in [viseca, nexi] {
                b.arriva(g(2027, 1, 14), -300, "KROMAX  TORINO", c, origine: .estratto)
                b.chiudi(c, g(2027, 1, 1), g(2027, 1, 31), saldo: -300)
            }
            let franchi = b.arriva(g(2027, 2, 15), -300, "LASTSCHRIFT VISECA PAYMENT SERVICES SA", svizzero, origine: .estratto)
            precondition(franchi.tipo == .giroconto && b.totali.spese == 621 && Contabilita.saldoInValuta(viseca) == 0 && Contabilita.saldoInValuta(svizzero) == -300, b.elenco)
            franchi.importoOriginale = -290   // corretto: il debito che resta è in franchi
            sistema(franchi, in: b.ctx)
            precondition(Contabilita.saldoInValuta(viseca) == -10, b.elenco)
            Conti.archivia(nexi, in: b.ctx)
            precondition(b.arriva(g(2027, 2, 15), -300, "ADDEBITO SDD NEXI PAYMENTS SPA", corrente).tipo == .giroconto && b.totali.spese == 621, b.elenco)
            precondition(b.arriva(g(2027, 6, 15), -80, "ADDEBITO SDD NEXI PAYMENTS SPA", corrente).tipo == .spesa, "di quel mese non c'è un estratto")
            // il file non scrive i saldi: basta chi la emette
            let blu = b.conto("Blu", .carta, istituto: "American Express")
            b.chiudi(blu, g(2027, 1, 1), g(2027, 1, 31), saldo: nil)
            Conti.archivia(blu, in: b.ctx)
            precondition(b.arriva(g(2027, 2, 12), -45, "ADDEBITO SDD AMERICAN EXPRESS ITALIA SRL", corrente).tipo == .giroconto && Contabilita.saldo(blu) == 45, b.elenco)
            // era collegata: gli acquisti li ha dati la banca, fino all'ultima lettura
            let oro = b.conto("Oro", .carta, istituto: "Diners Club")
            oro.ebAccountUid = "oro"
            b.arriva(g(2027, 3, 20), -70, "KROMAX TORINO", oro)
            oro.ultimaSync = g(2027, 4, 1)
            Conti.archivia(oro, in: b.ctx)
            precondition([15, 135].map { b.arriva(g(2027, 4, 1).aggiungendo(giorni: $0), -70, "ADDEBITO SDD DINERS CLUB ITALIA", corrente).tipo } == [.giroconto, .spesa], b.elenco)
        }
        print("Abbinamento.autoverifica OK")
    }
}
#endif
