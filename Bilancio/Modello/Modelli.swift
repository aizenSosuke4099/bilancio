import Foundation
import SwiftData

// Modello dati SwiftData. Tutto resta sul telefono.
// Convenzione importi: Double con segno sui movimenti (< 0 uscita, > 0 entrata).
// ponytail: Double invece di Decimal per semplicità con Swift Charts; si arrotonda solo in visualizzazione.

// MARK: - Conti e movimenti

@Model final class Conto {
    var nome: String = ""
    var tipoRaw: String = TipoConto.corrente.rawValue
    var istituto: String = ""
    var valuta: String = "EUR"
    /// Saldo di partenza inserito a mano (per i conti non collegati e i contanti).
    var saldoIniziale: Double = 0
    /// Giorno a cui si riferisce `saldoIniziale`: contano solo i movimenti successivi. nil = tutti.
    var saldoInizialeData: Date?
    /// Ultimo saldo letto dalla banca collegata: se presente, vince sul calcolo.
    var saldoBanca: Double?
    var saldoBancaData: Date?
    /// Tasso annuo in % (conti remunerati / deposito).
    var tassoAnnuo: Double?
    /// Identificativo del conto su Enable Banking: cambia a ogni nuovo consenso.
    var ebAccountUid: String?
    /// Impronta stabile del conto su Enable Banking: resta uguale tra un consenso e l'altro.
    var ebImpronta: String?
    /// Tutte le impronte con cui Enable Banking può indicare lo stesso conto (la principale può cambiare se la banca cambia nome).
    var ebImpronte: [String] = []
    /// Ultima lettura riuscita di questo conto: un conto che dà errore non ferma gli altri.
    var ultimaSync: Date?
    /// Nome dell'intestatario dato dalla banca: riconosce i bonifici a se stessi. Resta sul telefono.
    var intestatario: String?
    /// Per il quadro W: paese dell'intermediario, se trattiene lui le imposte italiane ("si", "no", "" = non si sa), quota di possesso.
    var paese: String = "IT"
    var sostitutoImposta: String = ""
    var quota: Double = 1
    var iban: String?
    /// Come Wallet e le notifiche chiamano questa carta: collega i pagamenti registrati dai Comandi rapidi.
    var nomiWallet: [String] = []
    var coloreHex: String = "#2563EB"
    var ordine: Int = 0
    var archiviato: Bool = false

    @Relationship(deleteRule: .nullify, inverse: \Movimento.conto) var movimenti: [Movimento] = []
    @Relationship(deleteRule: .nullify, inverse: \Ricorrenza.conto) var ricorrenze: [Ricorrenza] = []
    @Relationship(deleteRule: .nullify, inverse: \ProfiloImport.conto) var profiliImport: [ProfiloImport] = []
    @Relationship(deleteRule: .nullify, inverse: \Obiettivo.conto) var obiettivi: [Obiettivo] = []
    @Relationship(deleteRule: .cascade, inverse: \Importazione.conto) var importazioni: [Importazione] = []

    init(nome: String, tipo: TipoConto, istituto: String = "", saldoIniziale: Double = 0, coloreHex: String = "#2563EB", ordine: Int = 0) {
        self.nome = nome
        self.tipoRaw = tipo.rawValue
        self.istituto = istituto
        self.saldoIniziale = saldoIniziale
        self.coloreHex = coloreHex
        self.ordine = ordine
    }

    var tipo: TipoConto {
        get { TipoConto(rawValue: tipoRaw) ?? .corrente }
        set { tipoRaw = newValue.rawValue }
    }
}

@Model final class Movimento {
    #Index<Movimento>([\.data], [\.idEsterno], [\.statoRaw], [\.chiave])

    var data: Date = Date()
    /// Con segno: < 0 uscita, > 0 entrata.
    var importo: Double = 0
    var tipoRaw: String = TipoMovimento.spesa.rawValue
    /// Negozio o controparte, già "ripulito".
    var titolo: String = ""
    var nota: String = ""
    /// Testo grezzo della banca/estratto (serve per imparare le regole).
    var descrizioneOriginale: String = ""
    var statoRaw: String = StatoMovimento.daConfermare.rawValue
    var origineRaw: String = Origine.manuale.rawValue
    /// Id della transazione bancaria, per non importarla due volte.
    var idEsterno: String?
    var creatoIl: Date = Date()
    /// Conti in valuta estera (es. CHF): importo nella valuta del conto. `importo` resta sempre in euro.
    var importoOriginale: Double?
    var valutaOriginale: String?
    /// true quando `importo` è stato ricalcolato col cambio BCE del giorno del movimento (non quello di oggi).
    var cambioStorico: Bool = false

    /// Dettaglio della categoria ("Bar e caffè"): nome italiano della `Tassonomia` o scritto dall'utente. "" = nessuno.
    var sottocategoria: String = ""
    /// Identità dell'esercente ricavata dalla descrizione della banca (`Classificatore.chiave`): non cambia se si corregge il titolo.
    var chiave: String = ""
    /// Chi l'ha classificato (`FonteClassificazione`). "" = inserito a mano o da scontrino.
    var fonteRaw: String = ""
    /// Dati della banca che servono a riclassificare: codice merceologico, IBAN della controparte, codice dell'operazione.
    var mcc: String?
    var ibanControparte: String?
    var codiceOperazione: String?
    /// La transazione com'è arrivata dalla banca (JSON): riconosce lo stesso movimento quando la banca ne cambia il riferimento,
    /// anche se l'utente ha corretto data o importo, e permette di riclassificarlo meglio in futuro.
    var datiBanca: Data?
    /// Estratto da cui è nato o che l'ha completato (`Importazione.codice`; più d'uno, divisi da uno spazio, se la riga è in più file): serve ad annullare
    /// un'importazione sbagliata.
    var importazione: String = ""
    /// Uguale sulle due metà di uno spostamento (giroconto, prelievo, saldo della carta): correggendo una si corregge l'altra.
    var coppia: String = ""
    /// Spesa divisa: quanto devono ridare gli altri, in euro (positivo).
    var quotaAltri: Double?
    /// Somma dei `rimborsi` collegati (la tiene aggiornata `Rimborsi`): evita di caricarli per ogni totale.
    var rimborsato: Double = 0
    /// 730: "" = da guardare (l'app propone dalla sottocategoria), "no" = non c'entra, altrimenti la voce ("sanitarie", "trasporti").
    var voceFiscale: String = ""
    /// Quota che vale per il 730 se non è tutto l'importo (solo i farmaci di uno scontrino, tolti i rimborsi).
    var importoFiscale: Double?
    /// Per chi è la spesa ("" = per sé): alcuni limiti valgono per persona.
    var personaFiscale: String = ""
    /// Al distributore: quanto costava al litro (il metano al chilo), se l'utente l'ha scritto. I litri si ricavano dall'importo, che può cambiare con l'addebito.
    var prezzoUnitario: Double?

    var conto: Conto?
    var categoria: Categoria?
    var ricorrenza: Ricorrenza?
    @Relationship(deleteRule: .nullify, inverse: \Scontrino.movimento) var scontrino: Scontrino?
    /// Entrata che rimborsa una spesa divisa: diventa un giroconto, così non conta come guadagno.
    var rimborsoDi: Movimento?
    @Relationship(deleteRule: .nullify, inverse: \Movimento.rimborsoDi) var rimborsi: [Movimento] = []
    /// Operazioni di investimento generate da questo movimento (es. PAC ripartito sugli ETF): si cancellano con lui.
    @Relationship(deleteRule: .cascade, inverse: \Operazione.movimento) var operazioni: [Operazione] = []
    /// Cosa si è messo nel serbatoio, insieme a `prezzoUnitario`.
    var carburante: Prodotto?

    init(data: Date, importo: Double, tipo: TipoMovimento, titolo: String, origine: Origine, stato: StatoMovimento = .daConfermare, conto: Conto? = nil, categoria: Categoria? = nil) {
        self.data = data
        self.importo = importo
        self.tipoRaw = tipo.rawValue
        self.titolo = titolo
        self.origineRaw = origine.rawValue
        self.statoRaw = stato.rawValue
        self.conto = conto
        self.categoria = categoria
    }

    var tipo: TipoMovimento {
        get { TipoMovimento(rawValue: tipoRaw) ?? .spesa }
        set { tipoRaw = newValue.rawValue }
    }
    var stato: StatoMovimento {
        get { StatoMovimento(rawValue: statoRaw) ?? .daConfermare }
        set { statoRaw = newValue.rawValue }
    }
    var origine: Origine {
        get { Origine(rawValue: origineRaw) ?? .manuale }
        set { origineRaw = newValue.rawValue }
    }
    var daConfermare: Bool { stato == .daConfermare }
    var fonte: FonteClassificazione? {
        get { FonteClassificazione(rawValue: fonteRaw) }
        set { fonteRaw = newValue?.rawValue ?? "" }
    }
    /// Nessuno l'ha riconosciuto: la categoria viene solo dal segno. Conta già nei totali, ma conviene guardarlo.
    var daRiconoscere: Bool { fonte == .segno && (tipo == .spesa || tipo == .entrata) }
    /// La banca ne manda solo data e importo (Trade Republic).
    var muto: Bool { idEsterno?.hasPrefix("eb:") == true && !descrizioneOriginale.contains(where: \.isLetter) && codiceOperazione == nil }
    /// Quanto pesa nei totali: di una spesa divisa conta solo la parte propria.
    var impatto: Double { importo + max(quotaAltri ?? 0, rimborsato) }
}

@Model final class Categoria {
    var nome: String = ""
    /// Nome italiano iniziale ("Spesa alimentare"): riconosce la categoria anche se l'utente la rinomina. "" = creata da lui.
    var chiave: String = ""
    /// Nome di un SF Symbol.
    var icona: String = "tag"
    var coloreHex: String = "#8E8E93"
    /// "spesa" o "entrata".
    var tipoRaw: String = TipoMovimento.spesa.rawValue
    var budgetMensile: Double?
    /// Il budget lo propone l'app dalla spesa abituale e lo aggiorna ogni mese, finché l'utente non ne scrive uno suo.
    var budgetAutomatico: Bool = true
    /// Spese detraibili nel 730 (salute, istruzione…).
    var detraibile: Bool = false
    var ordine: Int = 0

    @Relationship(deleteRule: .nullify, inverse: \Movimento.categoria) var movimenti: [Movimento] = []
    @Relationship(deleteRule: .nullify, inverse: \RigaScontrino.categoria) var righe: [RigaScontrino] = []
    @Relationship(deleteRule: .nullify, inverse: \Prodotto.categoria) var prodotti: [Prodotto] = []
    @Relationship(deleteRule: .nullify, inverse: \Ricorrenza.categoria) var ricorrenze: [Ricorrenza] = []
    @Relationship(deleteRule: .nullify, inverse: \RegolaAppresa.categoria) var regole: [RegolaAppresa] = []

    init(nome: String, icona: String, coloreHex: String, tipo: TipoMovimento = .spesa, detraibile: Bool = false, ordine: Int = 0) {
        self.nome = nome
        self.icona = icona
        self.coloreHex = coloreHex
        self.tipoRaw = tipo.rawValue
        self.detraibile = detraibile
        self.ordine = ordine
    }

    var tipo: TipoMovimento {
        get { TipoMovimento(rawValue: tipoRaw) ?? .spesa }
        set { tipoRaw = newValue.rawValue }
    }
}

// MARK: - Scontrini e prodotti

@Model final class Scontrino {
    /// Nome del negozio/azienda: è la "macro" con cui l'archivio raggruppa.
    var negozio: String = ""
    var indirizzo: String = ""
    var partitaIva: String = ""
    var data: Date = Date()
    var totale: Double = 0
    @Attribute(.externalStorage) var immagine: Data?
    var testoOCR: String = ""
    var creatoIl: Date = Date()
    /// "" = a posto, "daLeggere" = foto salvata e non ancora letta, "daControllare" = letta ma con un dubbio.
    var statoRaw: String = ""
    /// Valuta degli importi: quella del conto con cui è stato pagato.
    var valuta: String = "EUR"
    /// "Scontrino parlante": riporta il codice fiscale, quindi vale per il 730.
    var conCodiceFiscale: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \RigaScontrino.scontrino) var righe: [RigaScontrino] = []
    var movimento: Movimento?

    init(negozio: String, data: Date, totale: Double) {
        self.negozio = negozio
        self.data = data
        self.totale = totale
    }

    var righeOrdinate: [RigaScontrino] { righe.sorted { $0.ordine < $1.ordine } }
}

@Model final class RigaScontrino {
    /// Testo così come stampato sullo scontrino.
    var testo: String = ""
    var quantita: Double = 1
    var prezzoUnitario: Double = 0
    /// Totale riga, già scontato.
    var totale: Double = 0
    var ordine: Int = 0
    /// Reparto ("Frutta e verdura"), come `Movimento.sottocategoria`.
    var sottocategoria: String = ""
    /// Dicitura fiscale di farmacia: "farmaco", "dispositivo", "ticket", "parafarmaco" (l'ultimo non è detraibile). "" = nessuna.
    var tipoFiscale: String = ""

    var scontrino: Scontrino?
    var categoria: Categoria?
    var prodotto: Prodotto?

    init(testo: String, quantita: Double, prezzoUnitario: Double, totale: Double, ordine: Int) {
        self.testo = testo
        self.quantita = quantita
        self.prezzoUnitario = prezzoUnitario
        self.totale = totale
        self.ordine = ordine
    }
}

/// Prodotto "normalizzato": unisce righe scritte in modo diverso (anche in negozi diversi)
/// per seguirne il prezzo nel tempo (pagina Inflazione).
@Model final class Prodotto {
    /// Es. "Latte intero Granarolo 1 l".
    var nome: String = ""
    /// "pz", "kg" o "l".
    var unita: String = "pz"
    /// Quantità per confezione nell'unità (es. 0.5 per 500 g in kg). nil = sconosciuta.
    var formato: Double?
    var sottocategoria: String = ""
    var categoria: Categoria?

    @Relationship(deleteRule: .nullify, inverse: \RigaScontrino.prodotto) var righe: [RigaScontrino] = []
    @Relationship(deleteRule: .nullify, inverse: \Movimento.carburante) var rifornimenti: [Movimento] = []

    init(nome: String, unita: String = "pz", formato: Double? = nil) {
        self.nome = nome
        self.unita = unita
        self.formato = formato
    }
}

/// Memoria delle correzioni dell'utente: testo normalizzato → categoria/tipo/prodotto.
@Model final class RegolaAppresa {
    var chiave: String = ""
    var ambitoRaw: String = AmbitoRegola.rigaScontrino.rawValue
    var categoria: Categoria?
    /// Solo per descrizioni bancarie: tipo di movimento (spesa, giroconto…).
    var tipoRaw: String?
    var nomeProdotto: String?
    /// Nome pulito del negozio/controparte.
    var titolo: String?
    var sottocategoria: String = ""
    /// true se l'ha proposta Apple Intelligence: vale finché l'utente non corregge.
    var proposta: Bool = false
    var utilizzi: Int = 0
    var aggiornataIl: Date = Date()

    init(chiave: String, ambito: AmbitoRegola) {
        self.chiave = chiave
        self.ambitoRaw = ambito.rawValue
    }
}

// MARK: - Ricorrenti

@Model final class Ricorrenza {
    var nome: String = ""
    /// Con segno, come i movimenti.
    var importo: Double = 0
    var tipoRaw: String = TipoMovimento.spesa.rawValue
    /// Giorno del mese in cui viene proposto.
    var giorno: Int = 1
    /// 1 = mensile, 3 = trimestrale, 12 = annuale.
    var ogniMesi: Int = 1
    var attiva: Bool = true
    /// Primo giorno dell'ultimo mese per cui è stato proposto il movimento.
    var ultimaGenerazione: Date?
    /// Trovata dall'app nei movimenti: la aggiorna (e la mette in pausa) da sola.
    var automatica: Bool = false
    /// Eliminata dall'utente tra quelle trovate dall'app: resta solo per non riproporla, non si mostra e non conta.
    var ignorata: Bool = false
    /// L'importo cambia ogni volta (bollette): `importo` è quello tipico.
    var importoVariabile: Bool = false
    /// Primo giorno dell'ultimo mese in cui l'utente ha detto che non c'era niente da pagare: si aspetta quello dopo.
    var saltata: Date?
    /// Giorno dell'ultimo rincaro già notificato: qui e non in UserDefaults, che si legge anche a telefono bloccato.
    var rincaroNotificato: Date?
    /// `Classificatore.chiave` dell'esercente: i movimenti con la stessa chiave le appartengono.
    var chiave: String = ""
    var sottocategoria: String = ""
    var conto: Conto?
    var categoria: Categoria?

    @Relationship(deleteRule: .nullify, inverse: \Movimento.ricorrenza) var movimenti: [Movimento] = []

    init(nome: String, importo: Double, tipo: TipoMovimento, giorno: Int, ogniMesi: Int = 1) {
        self.nome = nome
        self.importo = importo
        self.tipoRaw = tipo.rawValue
        self.giorno = giorno
        self.ogniMesi = ogniMesi
    }

    var tipo: TipoMovimento {
        get { TipoMovimento(rawValue: tipoRaw) ?? .spesa }
        set { tipoRaw = newValue.rawValue }
    }
    /// Costo (o entrata) su base annua, sempre positivo e in euro (`importo` è nella valuta del conto).
    var importoAnnuo: Double { abs(Contabilita.inEuro(importo, valuta: conto?.valuta ?? "EUR")) * 12 / Double(max(ogniMesi, 1)) }
}

// MARK: - Investimenti

@Model final class Strumento {
    var nome: String = ""
    var isin: String = ""
    /// Simbolo Yahoo Finance (es. "EUNL.DE"), trovato dall'ISIN.
    var ticker: String?
    var tipoRaw: String = TipoStrumento.etf.rawValue
    /// broker, fondo pensione, robo-advisor…
    var piattaforma: String = ""
    var paese: String = "IT"
    var sostitutoImposta: String = ""
    var valuta: String = "EUR"
    /// Ultimo prezzo nella valuta dello strumento. Per le obbligazioni è in % del nominale.
    var ultimoPrezzo: Double?
    var ultimoPrezzoData: Date?
    /// Fondi pensione e gestioni: il valore lo aggiorna l'utente (Valutazione).
    var valoreManuale: Bool = false
    /// Obbligazioni: cedola annua in % e scadenza.
    var cedola: Double?
    var scadenza: Date?
    /// Fondo pensione italiano: versamenti deducibili fino al limite dell'anno.
    var fondoPensioneItaliano: Bool = false
    var archiviato: Bool = false
    var creatoIl: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \Operazione.strumento) var operazioni: [Operazione] = []
    @Relationship(deleteRule: .cascade, inverse: \Valutazione.strumento) var valutazioni: [Valutazione] = []
    @Relationship(deleteRule: .cascade, inverse: \AllocazionePAC.strumento) var allocazioni: [AllocazionePAC] = []

    init(nome: String, isin: String, tipo: TipoStrumento, piattaforma: String, valuta: String = "EUR") {
        self.nome = nome
        self.isin = isin
        self.tipoRaw = tipo.rawValue
        self.piattaforma = piattaforma
        self.valuta = valuta
        self.valoreManuale = !tipo.quotato
    }

    var tipo: TipoStrumento {
        get { TipoStrumento(rawValue: tipoRaw) ?? .etf }
        set { tipoRaw = newValue.rawValue }
    }
}

@Model final class Operazione {
    var data: Date = Date()
    var tipoRaw: String = TipoOperazione.acquisto.rawValue
    /// Quote acquistate/vendute (frazioni ammesse). Per le obbligazioni: valore nominale.
    var quote: Double = 0
    /// Prezzo unitario nella valuta dello strumento (obbligazioni: % del nominale).
    var prezzo: Double = 0
    /// Importo dell'operazione nella valuta dello strumento, sempre positivo.
    var importo: Double = 0
    var commissioni: Double = 0
    /// 1 unità di valuta dello strumento = cambioEUR euro, al momento dell'operazione.
    var cambioEUR: Double = 1
    var nota: String = ""
    /// Fondi pensione: "" = versamento volontario (deducibile), "bustaPaga" = già dedotto dal datore di lavoro, "tfr" = non deducibile.
    var natura: String = ""

    var strumento: Strumento?
    var movimento: Movimento?

    init(data: Date, tipo: TipoOperazione, quote: Double, prezzo: Double, importo: Double, commissioni: Double = 0, cambioEUR: Double = 1) {
        self.data = data
        self.tipoRaw = tipo.rawValue
        self.quote = quote
        self.prezzo = prezzo
        self.importo = importo
        self.commissioni = commissioni
        self.cambioEUR = cambioEUR
    }

    var tipo: TipoOperazione {
        get { TipoOperazione(rawValue: tipoRaw) ?? .acquisto }
        set { tipoRaw = newValue.rawValue }
    }
}

/// Valore di una posizione aggiornato a mano (fondi pensione, gestioni) o riallineamento quote.
@Model final class Valutazione {
    var data: Date = Date()
    /// Valore totale della posizione nella valuta dello strumento.
    var valore: Double = 0
    var strumento: Strumento?

    init(data: Date, valore: Double) {
        self.data = data
        self.valore = valore
    }
}

/// Piano di accumulo: importo mensile ripartito in % sugli strumenti.
@Model final class PianoPAC {
    var nome: String = ""
    var piattaforma: String = ""
    var importoMensile: Double = 0
    /// Giorno di esecuzione nel mese.
    var giorno: Int = 1
    var attivo: Bool = true
    /// Primo giorno dell'ultimo mese generato.
    var ultimaGenerazione: Date?
    var conto: Conto?

    @Relationship(deleteRule: .cascade, inverse: \AllocazionePAC.piano) var allocazioni: [AllocazionePAC] = []

    init(nome: String, piattaforma: String, importoMensile: Double, giorno: Int) {
        self.nome = nome
        self.piattaforma = piattaforma
        self.importoMensile = importoMensile
        self.giorno = giorno
    }
}

/// Percentuale di un PAC su uno strumento, valida da una certa data (così lo storico resta corretto).
@Model final class AllocazionePAC {
    var percentuale: Double = 0
    var validaDal: Date = Date()
    var piano: PianoPAC?
    var strumento: Strumento?

    init(percentuale: Double, validaDal: Date) {
        self.percentuale = percentuale
        self.validaDal = validaDal
    }
}

// MARK: - Varie

/// Fotografia mensile del patrimonio (liquidità + investimenti) per il grafico annuale.
@Model final class SnapshotPatrimonio {
    /// Primo giorno del mese.
    var mese: Date = Date()
    var liquidita: Double = 0
    var investimenti: Double = 0
    var aggiornatoIl: Date = Date()

    init(mese: Date, liquidita: Double, investimenti: Double) {
        self.mese = mese
        self.liquidita = liquidita
        self.investimenti = investimenti
    }
}

/// Consenso PSD2 su Enable Banking (dura fino a 180 giorni).
@Model final class ConnessioneBanca {
    var banca: String = ""
    var paese: String = "IT"
    var sessionId: String = ""
    var scadenza: Date = Date()
    var ultimaSync: Date?
    var accountUids: [String] = []

    init(banca: String, sessionId: String, scadenza: Date) {
        self.banca = banca
        self.sessionId = sessionId
        self.scadenza = scadenza
    }
}

/// Come leggere il CSV di una certa banca (memorizzato dopo la prima importazione).
@Model final class ProfiloImport {
    var nome: String = ""
    /// Intestazione del CSV normalizzata, per riconoscere la banca.
    var firmaIntestazione: String = ""
    var separatore: String = ";"
    var righeDaSaltare: Int = 0
    var colData: Int = 0
    var colDescrizione: Int = 1
    /// Colonna unica con segno, oppure coppia addebito/accredito.
    var colImporto: Int?
    var colAddebito: Int?
    var colAccredito: Int?
    var formatoData: String = "dd/MM/yyyy"
    var virgolaDecimale: Bool = true
    /// Se true gli importi positivi sono uscite (alcune carte di credito).
    var invertiSegno: Bool = false
    /// Ultimo estratto importato: serve a ricordare quando esce il prossimo.
    var ultimaImportazione: Date?
    var conto: Conto?

    init(nome: String) {
        self.nome = nome
    }
}

/// Un estratto importato: dice quale periodo del conto è coperto, quale mese manca e permette di annullare.
@Model final class Importazione {
    /// Lo stesso scritto in `Movimento.importazione`.
    var codice: String = UUID().uuidString
    var nomeFile: String = ""
    /// Periodo dell'estratto: quello stampato, altrimenti dalla prima all'ultima riga.
    var dal: Date = Date()
    var al: Date = Date()
    var righe: Int = 0
    /// Nella valuta del conto: somma delle righe e saldo finale stampato (nil se non c'è o non si legge).
    var totale: Double = 0
    var saldoFinale: Double?
    var data: Date = Date()
    var conto: Conto?

    init(nomeFile: String, dal: Date, al: Date, righe: Int, totale: Double, saldoFinale: Double? = nil, conto: Conto?) {
        self.nomeFile = nomeFile
        self.dal = dal
        self.al = al
        self.righe = righe
        self.totale = totale
        self.saldoFinale = saldoFinale
        self.conto = conto
    }
}

/// Obiettivo di risparmio. Il progresso è il saldo del conto dedicato, oppure ciò che si risparmia da quando è stato creato.
@Model final class Obiettivo {
    var nome: String = ""
    var icona: String = "target"
    var coloreHex: String = "#0EA5E9"
    var importo: Double = 0
    var scadenza: Date?
    /// Già messo da parte quando l'obiettivo è stato creato (senza conto dedicato).
    var iniziale: Double = 0
    var ordine: Int = 0
    var creatoIl: Date = Date()
    var raggiuntoIl: Date?
    var conto: Conto?

    init(nome: String, importo: Double) {
        self.nome = nome
        self.importo = importo
    }
}

/// Dati del 730 di un anno d'imposta. Il contenuto è JSON (`DatiFiscali`) perché le regole cambiano ogni anno.
@Model final class Dichiarazione {
    /// Anno d'imposta (redditi), non quello in cui si presenta il modello.
    var anno: Int = 0
    var dati: Data = Data()
    var aggiornataIl: Date = Date()

    init(anno: Int) { self.anno = anno }
}
