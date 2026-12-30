# Bilancio

App iPhone per il bilancio personale. Legge da sola i movimenti delle banche, capisce che cosa hai comprato e dove, prevede come
finisce il mese, segue investimenti e prezzi, prepara il 730. A te restano gli scontrini da fotografare.

**I dati stanno sul telefono**: niente server, niente account, niente cloud dell'app. La copia di riserva va su iCloud Drive già cifrata, con
un codice che hai solo tu.

SwiftUI + SwiftData, nessuna dipendenza esterna. Italiano e inglese.

> **Se riprendi il progetto dopo tanto tempo**, leggi [In breve](#in-breve) e poi il capitolo che ti serve. Per chi mette mano al codice:
> [Per lo sviluppo](#per-lo-sviluppo) e [`tasks/todo.md`](tasks/todo.md).

---

## Indice

1. [In breve](#in-breve)
2. [Cominciare](#cominciare)
3. [Cosa fa l'app](#cosa-fa-lapp)
4. [Dove stanno i dati e i segreti](#dove-stanno-i-dati-e-i-segreti)
5. [Installare, rinnovare e aggiornare](#installare-rinnovare-e-aggiornare)
6. [Banche collegate (Enable Banking)](#banche-collegate-enable-banking)
7. [Estratti conto (PDF e CSV)](#estratti-conto-pdf-e-csv)
8. [Automazioni](#automazioni)
9. [Come vengono riconosciuti i movimenti](#come-vengono-riconosciuti-i-movimenti)
10. [Contanti e conti in valuta](#contanti-e-conti-in-valuta)
11. [Scontrini](#scontrini)
12. [Previsione, budget, obiettivi, consigli, spese divise](#previsione-budget-obiettivi-consigli-spese-divise)
13. [Inflazione](#inflazione)
14. [Investimenti](#investimenti)
15. [Il 730](#il-730)
16. [Copie, ripristino, cambio di telefono](#copie-ripristino-cambio-di-telefono)
17. [Sicurezza](#sicurezza)
18. [Servizi esterni](#servizi-esterni)
19. [Cosa scade e quando](#cosa-scade-e-quando)
20. [Problemi frequenti](#problemi-frequenti)
21. [Per lo sviluppo](#per-lo-sviluppo)

---

## In breve

| Cosa | Dove / come |
|---|---|
| Codice | questa repository; sul Mac in `~/Developer/bilancio` |
| Installare o aggiornare | iPhone collegato al Mac, poi `./installa.sh` dalla cartella del progetto |
| La firma dell'app scade | ogni **7 giorni** (Apple ID gratuito): la rinnova il Mac da solo se hai lanciato `strumenti/rinnovo-automatico.sh attiva` |
| Il collegamento con una banca scade | dopo **180 giorni** (alcune banche 90): *Altro › Banche collegate › Rinnova il collegamento* |
| Una volta al mese | l'estratto delle carte e dei conti che non si collegano: dalla loro app **Condividi › Bilancio**. Se manca, l'app te lo dice |
| Segreti | chiave `.pem` e Application ID di Enable Banking, codice di recupero delle copie: nel tuo **gestore di password** |
| Copia di riserva | *Altro › Sicurezza e copie › Copia cifrata*: una al giorno su iCloud Drive, da sola |
| Account Enable Banking | <https://enablebanking.com/cp/applications> (si entra con un link via email) |
| Nuove versioni | *Altro › Impostazioni › Versione* dice se su GitHub c'è qualcosa di nuovo |
| Farla usare a un'altra persona | le serve un identificativo dell'app suo e un suo account Enable Banking ([come](#se-la-vuole-usare-unaltra-persona)) |

---

## Cominciare

Nell'ordine, una volta sola (circa mezz'ora). La Panoramica tiene l'elenco di ciò che manca.

1. **Installa** l'app dal Mac ([come](#installare-rinnovare-e-aggiornare)). Alla prima apertura acconsenti a Face ID e alle notifiche: senza, gli
   avvisi restano solo dentro l'app.
2. **Collega le banche**: chiave e Application ID in *Banche collegate* (la prima volta la guida è già aperta), poi **Collega una banca** per
   ognuna. Fallo di fila: subito dopo il consenso la banca concede lo storico più lungo, spesso uno o più anni; dopo circa un'ora di solito
   solo 90 giorni.
3. **Importa gli estratti** delle carte che non si collegano ([come](#estratti-conto-pdf-e-csv)). Più mesi metti, prima previsione e consigli
   diventano precisi.
4. **Attiva la copia cifrata** e metti il codice di recupero nel gestore di password. Senza il codice la copia non la apre nessuno.
5. **Prepara le automazioni** ([quali](#automazioni)): scontrino col tasto Azione, aggiornamento da solo, pagamenti con Apple Pay.
6. **Aggiungi gli investimenti** che hai già, con la loro situazione di oggi.
7. **Conta i contanti** che hai in tasca, una volta.

Dopo qualche giorno guarda *Altro › Da riconoscere*: bastano pochi tocchi, e valgono per tutti i movimenti di quel negozio, passati e futuri.

---

## Cosa fa l'app

Cinque schede in basso:

- **Panoramica**: come va il mese, in una schermata. In alto c'è scritto se è tutto a posto o cosa guardare. Poi quanto puoi ancora spendere,
  la curva della spesa con la previsione, entrate, spese, risparmio e patrimonio, le categorie che pesano di più, i prossimi pagamenti, un
  consiglio. Ogni cosa si tocca e porta alla sua spiegazione; tirando giù si aggiorna.
- **Spese**: un mese, un anno o gli ultimi 12 mesi, con il confronto sugli stessi giorni e sugli stessi conti. Toccando una categoria si scende
  alla sottocategoria e poi al **singolo negozio**: quanto ci spendi, quante volte ci vai, quanto lasci in media, mese per mese.
- **Scansiona**: si apre sulla fotocamera. Fotografi gli scontrini di fila e basta ([Scontrini](#scontrini)).
- **Investimenti**: valore, versato e guadagno, per strumento e per piattaforma; prezzi e versamenti si aggiornano da soli
  ([Investimenti](#investimenti)).
- **Altro**
  - *Soldi*: conti e contanti, patrimonio mese per mese, **pagamenti fissi** (li trova l'app: abbonamenti, bollette, stipendio, rincari),
    obiettivi, spese divise.
  - *Movimenti*: tutti, con ricerca e filtri; quelli da riconoscere.
  - *Analisi*: previsione del mese, consigli, inflazione, archivio degli scontrini (si cercano anche i prodotti), 730.
  - *Dati*: banche collegate, estratti conto, automazioni, sicurezza e copie.
  - *Impostazioni*: categorie e budget, notifiche, lingua, versione, ricomincia da zero.

Le regole che valgono ovunque:

- **Niente da confermare.** Ciò che arriva dalla banca conta subito. Quando correggi un movimento scegli se vale per tutti quelli dello stesso
  negozio, passati e futuri, o solo per quello.
- **Uno stesso numero è uguale in ogni pagina**, e una stima si chiama stima. Se mancano dei dati l'app lo dice invece di mostrare un numero.
- **Tipi di movimento**: *spesa*, *entrata*, *giroconto* (tra conti tuoi: non conta nei totali), *investimento*.
- **Controllo del mese** (in fondo a *Spese*, sul mese): per prima cosa dice quali dati mancano, per esempio «Manca l'estratto di Carta di
  credito: dati fino al 30 novembre». Finché non arrivano le spese sembrano più basse di quelle vere. Poi gli scontrini pagati con carta senza
  addebito, i pagamenti senza scontrino nei negozi in cui di solito lo fotografi e, nel mese in corso, i contanti che dovresti avere.
- **Notifiche**: firma dell'app e collegamenti in scadenza, estratto da importare, un pagamento fisso aumentato, il mese finito, le date del
  730. Mai importi né nomi: si leggono anche a telefono bloccato.
- **Lingua**: quella dell'iPhone (italiano o inglese). Per cambiarla solo qui: *Impostazioni › Lingua dell'app*; la voce compare in iOS se
  l'iPhone ha almeno due lingue. Le categorie iniziali nascono nella lingua del telefono.

---

## Dove stanno i dati e i segreti

| Cosa | Dove | Note |
|---|---|---|
| Movimenti, conti, scontrini, investimenti | iPhone, cartella privata dell'app | illeggibili a telefono bloccato |
| Foto degli scontrini | file accanto al database | stessa protezione |
| Copie sul telefono | dentro l'app (*Sicurezza e copie › Copie sul telefono*) | una alla settimana, le ultime 4, più quelle fatte prima di sostituire i dati; non si vedono nell'app File |
| File condivisi con Bilancio e non ancora aperti | Portachiavi dell'iPhone, in un gruppo a parte | spariscono appena li apri, importati o no |
| Copia cifrata | la cartella di iCloud Drive che hai scelto | una al giorno: le ultime 8 e la prima di ogni mese per un anno |
| Codice di recupero delle copie | **gestore di password** e Portachiavi dell'iPhone | senza, quelle copie non si aprono |
| Chiave privata Enable Banking (`.pem`) | Portachiavi dell'iPhone + **gestore di password** | senza, l'app non legge le banche; non si riscarica |
| Application ID Enable Banking | Portachiavi dell'iPhone + gestore di password | non è segreto, ma serve |
| Elenco delle tue banche | app e Control Panel di Enable Banking | apposta **non** in questa repository |

Questa repository è **pubblica**: mai nomi dei tuoi conti, IBAN, chiavi, email. I commit usano l'email anonima di GitHub
(`…@users.noreply.github.com`, già impostata nella copia locale).

---

## Installare, rinnovare e aggiornare

L'app non è sull'App Store: la installi tu dal Mac, firmata col tuo Apple ID gratuito.

### Cosa serve

- Un Mac con **Xcode** (App Store). In *Xcode › Settings › Accounts* il tuo **Apple ID**.
- L'iPhone con iOS 26 o successivo e la **Modalità sviluppatore** attiva (*Impostazioni › Privacy e sicurezza*; se la voce non c'è, collega
  l'iPhone al Mac e apri Xcode: compare dopo qualche secondo).
- Il codice: `git clone https://github.com/aizenSosuke4099/bilancio.git ~/Developer/bilancio`

### Installare

1. Collega l'iPhone al Mac col cavo e sbloccalo.
2. Dal Terminale:

   ```bash
   ~/Developer/bilancio/installa.sh
   ```

   Lo script trova da solo Apple ID e iPhone (se sono più d'uno chiede quale), **mostra le novità di GitHub e chiede** se unirle, compila,
   installa proprio quelle e apre l'app. I titoli li scrive chi pubblica: per vedere le modifiche vere stampa il comando da lanciare. Se cambiano
   anche gli strumenti che girano sul Mac, lo dice.
3. **Solo la prima volta** iOS blocca l'app: *Impostazioni › Generali › VPN e gestione dispositivi*, tocca il tuo Apple ID › **Autorizza**.

### La firma dura 7 giorni

Con l'Apple ID gratuito dopo 7 giorni l'app non si apre più finché non si rinnova la firma. **I dati non si perdono.** Il Mac può farlo da
solo, via Wi-Fi:

```bash
~/Developer/bilancio/strumenti/rinnovo-automatico.sh attiva
```

Alle 13:10 e alle 21:10, quando mancano meno di 3 giorni, ricompila la versione **già installata** e la rimette sul telefono. Non scarica
codice nuovo e non sostituisce una versione diversa. La prima volta lancialo a mano come dice lo script: il Mac può chiedere il permesso di
usare il certificato («Consenti sempre»). Con `stato` vedi come va, con `disattiva` lo spegni.

Se il Mac non ci riesce l'app avvisa la sera prima e la mattina stessa. Con l'account sviluppatore a pagamento (99 €/anno) la firma
durerebbe un anno.

### Aggiornare

*Altro › Impostazioni › Versione* confronta la versione installata con GitHub ed elenca le novità. iOS non lascia che un'app installata così si
aggiorni da sola: lo fa `installa.sh`, stesso comando. Un'app più vecchia dei dati si rifiuta di aprirli, invece di cancellarne una parte.

### Se la vuole usare un'altra persona

Il progetto è pubblico e non contiene dati di nessuno: chi lo scarica parte da un'app vuota.

1. Le servono le stesse cose: un Mac con Xcode, il suo Apple ID, l'iPhone con la Modalità sviluppatore, il codice.
2. **Sceglie un identificativo dell'app suo**, una volta sola: quello del progetto è registrato sull'Apple ID dell'autore, e Apple non lo
   concede a un altro. Il file resta sul suo Mac (git lo ignora).

   ```bash
   echo it.iltuonome.bilancio > ~/Developer/bilancio/.identificativo
   ```

3. Lancia `installa.sh`, come sopra.
4. Per le banche crea un **suo** account Enable Banking con la sua chiave. Come indirizzo di ritorno può registrare la pagina ponte di questo
   progetto, che rimanda soltanto all'app. Se ne usa una sua, l'indirizzo va cambiato anche nel codice.

---

## Banche collegate (Enable Banking)

### Come funziona

[Enable Banking](https://enablebanking.com) è un intermediario autorizzato (PSD2) che permette di **leggere** saldi e movimenti dei conti
europei. Per uso personale è **gratuito** in modalità "restricted": l'applicazione legge **solo i conti che hai collegato a mano nel Control
Panel**. L'accesso è **in sola lettura**: con questa configurazione nessuno può fare pagamenti.

1. **Account**: si entra su <https://enablebanking.com/sign-in/> con la tua email (arriva un link).
2. **Applicazione "Bilancio"** nel Control Panel (*API applications*), ambiente **Production**, con:
   - **Application ID** (un codice tipo `xxxxxxxx-xxxx-…`; è anche il nome del file `.pem`);
   - **chiave privata** `.pem`, generata nel browser alla creazione e **non riscaricabile**: copia nel gestore di password;
   - **Redirect URL**: `https://aizensosuke4099.github.io/bilancio/callback/`, la pagina ponte;
   - email per la protezione dei dati e link a termini e privacy (va bene il link a questa repository).
3. **Conti collegati** nel Control Panel (*Link accounts*): l'elenco dei conti che l'applicazione può leggere.
4. **Collegamenti nell'app** (*Altro › Banche collegate*): un consenso per banca, valido 180 giorni o meno.

**La pagina ponte.** Enable Banking accetta solo indirizzi di ritorno `https`. Il login si apre nel browser sicuro di iOS, che può passare
all'app della banca e tornare; alla fine la banca rimanda a quella pagina ([`docs/callback/index.html`](docs/callback/index.html), pubblicata con
GitHub Pages), che riapre l'app. Non salva nulla, e il codice che passa di lì non serve a niente senza la chiave privata. L'app accetta il
ritorno solo se appartiene al login in corso. Se un giorno la repository cambia nome, l'indirizzo va aggiornato **sia** nel Control Panel **sia**
nel codice (`EnableBanking.indirizzoRitorno`).

### Aggiungere un conto o una banca

**Passo 1, Control Panel (una volta per conto).** Vai su <https://enablebanking.com/cp/applications>, sotto **Bilancio** premi **Link accounts**,
scegli **Country**, la banca (**ASPSP**) e **Usage type: personal**, poi **Link**. Accedi alla banca, conferma, scegli i conti. Senza questo
passo l'app riceve un elenco di conti vuoto.

**Passo 2, app.** *Altro › Banche collegate › Collega una banca*: scegli la banca, accedi, conferma. Se la banca ti porta nella sua app e poi in
Safari, sulla pagina "Torno a Bilancio…" tocca **Apri Bilancio**. Se intanto iOS chiude Bilancio, al ritorno te lo dice: il collegamento va
rifatto. Se l'app non capisce da sola quale conto è quale, lo chiede. Arrivano **tutti i movimenti che la banca concede**; per quelli vecchi
alcune banche chiedono una seconda conferma. Se chiudi l'app a metà riprende da dove era.

Se la banca ti dice di scaricare la sua app, che hai già, è perché il browser predefinito dell'iPhone non è Safari e non sa passarle il
collegamento: chiudi la pagina e scegli **Riprova con Safari**.

Se compare «Prima questa banca va aggiunta nel tuo pannello», aprilo dal pulsante, tocca *Link accounts*, scegli la banca e accedi: è il modo in
cui Enable Banking sa che il conto è tuo. Poi torna nell'app e riprova.

**PayPal si collega come una banca.** Un acquisto pagato con PayPal arriva due volte, da PayPal col nome del negozio e dalla banca o dalla carta come
addebito di PayPal: resta una spesa sola, quella col nome del negozio, e l'addebito diventa uno spostamento. Lo stesso per i rimborsi.

Certe banche mandano solo data e importo di ogni movimento (Trade Republic). Che cosa sono lo dice il loro estratto: importalo, e i movimenti già
arrivati si completano.

### Rinnovare un collegamento

Accanto a ogni banca c'è scritto tra quanti giorni scade. Tocca **Rinnova il collegamento** (compare nell'ultima settimana; prima sta nei tre
puntini) e rifai il login: i conti si riconoscono da soli e i movimenti restano. Le notifiche arrivano 7 giorni prima, il giorno prima e alla
scadenza. Poi, finché non rinnovi, lo dice la Panoramica e ogni volta che usi l'app ti arriva un altro avviso la mattina dopo.

### Aggiornamento dei movimenti

- Parte da solo **quando apri l'app**, al massimo ogni 30 minuti, e con l'automazione [«Aggiornamento da solo»](#automazioni). *Aggiorna adesso*
  lo forza.
- Ogni volta rilegge gli ultimi 30 giorni, perché le banche registrano in ritardo, e riconosce ciò che ha già. Due caffè uguali nello stesso
  giorno restano due.
- Un movimento che **elimini** non ricompare. Uno già importato da un estratto non si duplica.
- **Se qualcosa non va lo dice la Panoramica**: collegamento scaduto, banca che non risponde da tre giorni, chiave che manca. Un conto che dà
  errore non ferma gli altri.
- Il saldo è quello **contabile**, non il disponibile; di una carta si guarda il debito, mai il plafond.
- Con te davanti l'app manda le **intestazioni PSU** (indirizzo IP, versione dell'app e di iOS): la banca sa che ci sei e non applica il limite di
  circa 4 letture al giorno.

### Se la chiave privata va persa

Non si riscarica. Nel Control Panel si crea una nuova applicazione (*Add a new application*, **Production**, stessi Redirect URL, email e link), si
rifà **Link accounts** per ogni conto, poi nell'app *Banche collegate* › **Importa il file .pem** e si rinnova ogni collegamento.

### Banche che non ci sono

L'app elenca le banche che lavorano in Italia. Non tutte le banche e le carte sono su Enable Banking: in particolare alcune carte di credito e
le **banche svizzere**, perché la Svizzera non è nella PSD2. Per quelle ci sono gli [estratti conto](#estratti-conto-pdf-e-csv) e le [automazioni](#automazioni).

---

## Estratti conto (PDF e CSV)

Per le carte e i conti che non si collegano: una volta al mese, quando esce l'estratto. L'app te lo ricorda.

1. Nell'app della carta apri l'estratto del mese in PDF, poi **Condividi › Bilancio** (se non è tra le prime icone, è sotto *Altro*). Il file aspetta
   lì: apri Bilancio e te lo mostra. Oppure *Altro › Importa estratto conto*, o **Importa un estratto** dalla pagina del conto, e scegli il file:
   PDF, CSV o testo (un Excel va salvato come CSV). Se il PDF ha una password l'app la chiede, e non la conserva.
2. L'app riconosce la carta e fa la **controprova**: saldo di partenza più movimenti deve dare il saldo finale stampato, anche nei CSV che lo
   scrivono. Se torna basta un tocco su **Importa N movimenti**. La prima volta crea lei la carta o il conto, nella valuta scritta nel file;
   se non c'è, la scegli prima di importare.
3. Se i saldi **non tornano** dice di quanto e quali righe guardare: un segno al contrario, una riga di troppo, una rimasta senza data.
4. Alla fine c'è **Annulla importazione**; dopo si trova nella pagina del conto, sotto *Estratti importati*.

Cosa fa da sola:

- **Niente doppioni**: le righe già arrivate dalla banca, da un altro file o da Apple Pay si completano, non si ripetono.
- **Pagare la carta non è una seconda spesa.** L'estratto divide quell'uscita tra i singoli acquisti, ognuno nel suo giorno e nella sua categoria;
  ciò che esce dal conto diventa uno spostamento verso la carta. Se paghi a rate, ogni rata riduce il debito, gli acquisti non si contano di
  nuovo e in più contano solo gli interessi. Se l'ultimo estratto è in ritardo l'app lo aspetta per cinque settimane; se non arriva, o se di
  quella carta non hai mai importato niente, conta l'addebito, perché è l'unica traccia di quei soldi.
- **Se manca un estratto te lo dice**, per ogni conto e carta che aggiorni così: una notifica 3 e 10 giorni dopo la chiusura e poi una al mese,
  un avviso in Panoramica finché non arriva, e il mese resta segnato come incompleto. Rispetta la cadenza (mensile o trimestrale) e vede anche quello
  saltato in mezzo. In *Importa estratto conto* puoi dire **È a zero**, se quel mese non è successo niente, o **Non lo uso più**, che archivia
  il conto.
- **Il saldo finale** dell'estratto diventa il nuovo punto di partenza del conto.
- **Correzioni**: tocca una riga per cambiare nome, tipo, categoria, data o importo. Nome e categoria valgono anche per i prossimi estratti.

**CSV**: l'app riconosce separatore, codifica, colonne (italiano, inglese, tedesco), formato di date e importi, la valuta del conto, e se
gli acquisti sono scritti in positivo. Se il file ha sia il giorno dell'acquisto sia quello della registrazione vale il primo. Ciò che non
si legge si corregge una volta nella schermata *Colonne*. Una colonna **commissione** diventa un movimento a parte.

**PDF**: le righe si leggono dalla posizione delle parole sulla pagina, con regole provate su estratti veri di carte e di banche. Se gli
importi non hanno il segno lo ricava dal saldo stampato accanto, anche negli elenchi che cominciano dal più recente. Apple Intelligence
entra solo se le regole non bastano, e in quel caso l'app chiede di controllare. Un PDF scansionato non si legge.

**Banche svizzere**: dal loro sito esporta i movimenti in PDF, con i dettagli e il saldo se lo chiede, oppure in CSV. L'XML (camt.053) non si legge. Se
il file non dice da che saldo si parte, la prima volta scrivi quello di oggi in *Conti e contanti* › il conto › **Modifica**.

---

## Automazioni

Si preparano una volta sola da *Altro › Automazioni*. La pagina dice quando ognuna ha funzionato l'ultima volta.

**Tutte tranne la prima sono quasi pronte**: *Aggiungi il comando già pronto* apre Comandi Rapidi con l'azione e i suoi campi già collegati. In cima al
comando una nota dice che cosa manca: il blocco dell'automazione (*Cerca › Automazioni*) e un tocco sul triangolo, per dare il permesso. Il pulsante
c'è se `installa.sh` ha potuto far firmare i comandi, e per questo servono la rete e iCloud attivo sul Mac; se no restano i passi per farli a mano.

Per gli acquisti dalle notifiche si sceglie l'app della carta. Se dopo un pagamento avvisa anche **Wallet**, col negozio e l'importo, vale anche quella.

| Automazione | Cosa fa |
|---|---|
| **Scontrino col tasto Azione** | tieni premuto il tasto e si apre la fotocamera |
| **Aggiornamento da solo** | quando apri un'app che usi ogni giorno, Bilancio legge le tue banche senza aprirsi, al massimo ogni 6 ore |
| **Pagamenti con Apple Pay** | l'automazione di Wallet registra importo, esercente e carta, anche a telefono bloccato: serve soprattutto per le carte che non si collegano |
| **Acquisti dalle notifiche** (iOS 27) | legge gli avvisi di spesa dell'app della carta, quindi anche gli acquisti in rete. Codici, saldi, riepiloghi della settimana o del mese, bonifici e pubblicità si scartano |

**Che cosa succede a un pagamento.** Conta subito e aspetta l'addebito. Quando arriva, dalla banca o dall'estratto, resta un movimento solo; lo
stesso se hai fotografato lo scontrino. Se la cifra cambia dopo la cassa, per la mancia o la cauzione del benzinaio, vale quella addebitata. Se
l'addebito non arriva mai (carta rifiutata) il pagamento si toglie da solo. La prima volta che paghi con una carta nuova, se l'app non capisce di
quale conto è, lo chiede con un tocco.

Se l'addebito mensile della carta arriva prima del suo estratto, la riga «Già contati con Apple Pay» evita di contare due volte gli stessi
acquisti. Sparisce quando importi l'estratto.

**Limiti.** Wallet passa solo i pagamenti in negozio con Apple Pay, e con certe carte o certe casse passa un pagamento vuoto: lo dice *Altro › Automazioni*, e
la spesa arriva dalla banca o dall'estratto. Dopo un riavvio, prima di sbloccare l'iPhone la prima volta, un pagamento non
si registra. L'aggiornamento in sottofondo lo decide iOS: è un di più.

---

## Come vengono riconosciuti i movimenti

In ordine:

1. **Un conto tuo dall'altra parte**, se la banca ne dà l'IBAN: è un giroconto.
2. **Le tue correzioni**: valgono per l'esercente, comunque lo scriva la banca. Dietro Amazon, PayPal e simili c'è di tutto: lì una correzione
   vale solo per quel movimento, se non dici altro.
3. **Ciò che dice la banca**: stipendio, canone, bollo, prelievo, rata del mutuo.
4. **L'archivio degli esercenti** (`Bilancio/Archivio/`): circa 6.000 marchi, scritti in oltre 10.000 modi, poi il codice merceologico della
   carta, poi le parole di mestiere ("pizzeria", "farmacia"). È generico: ciò che impara da te resta sul telefono.
5. **Apple Intelligence**, sul telefono e una volta sola per negozio: vale solo se due domande diverse danno la stessa risposta, e resta una
   proposta.
6. Altrimenti resta in "Altro" o "Altre entrate", e compare in *Da riconoscere*.

**Quanto ci prende.** Su 481 movimenti inventati da chi non conosceva l'archivio, scritti nei modi di molte banche, alla prima lettura: tipo giusto
99,4%, categoria 93,3%, sottocategoria 92,3%. Le correzioni di allora sono poi servite a migliorarlo.

Altri automatismi:

- **Lo stesso negozio, un nome solo**: ogni banca lo scrive a modo suo, con la città, la via, la ragione sociale o un codice, e a volte lo taglia.
  «BAR CENTRALE LODI ITA», «SUMUP \*BAR CENTRALE» e «BAR CENTRALE DI ROSSI & C. SNC» sono tutti il Bar Centrale: così vedi quanto spendi
  proprio lì. Vale anche per gli scontrini. Due negozi con lo stesso nome in città diverse contano come uno.
- **Giroconti tra conti tuoi**: un'uscita su un conto e un'entrata uguale su un altro, entro tre giorni di banca aperta, non contano nei totali.
  Vale solo per ciò che nessuno ha riconosciuto: uno stipendio e un affitto uguali restano quello che sono. Se correggi o elimini una metà,
  l'altra si sistema da sola.
- **Scontrini**: uno scontrino e l'addebito della stessa cifra diventano un solo movimento, anche se l'addebito arriva fino a 10 giorni dopo e nel
  mese seguente. Se la banca dice il giorno dell'acquisto, lo scontrino si unisce solo a quello: due caffè della stessa cifra in due bar diversi
  non si scambiano. Se non si uniscono da soli, nel *Controllo del mese* **Collega a un pagamento** propone i più vicini.
- **Soldi da una persona**: un bonifico o un pagamento con un'app, con «rimborso» o «pizza» nella causale, è un rimborso.
- **Commissioni**: canoni, spese dei bonifici, cambio e interessi passivi in *Commissioni bancarie*; bolli, F24 e imposte in *Tasse e imposte*.

---

## Contanti e conti in valuta

**Contanti.** Si sa quanti ne prelevi, non sempre dove vanno.

- I **prelievi** arrivano da soli. Quelli di prima che cominciassi a usare l'app non contano: sono già spesi.
- **Contanti senza scontrino**: a mese concluso ciò che hai prelevato e non ha uno scontrino diventa una spesa con questo nome. Se poi aggiungi
  uno scontrino, la cifra scende da sola. Si spegne dalla pagina *Contanti*.
- **Conta i contanti**, quando vuoi: scrivi quanti ne hai. La prima volta l'app capisce da dove partivi; dopo, la differenza diventa una spesa.

**Più valute.** Ogni conto tiene saldo e movimenti nella sua valuta; un conto multivaluta è un conto per ogni valuta.

- **Per valuta**, in *Patrimonio* e in *Conti e contanti*, appena hai soldi in un'altra valuta: quanto hai in ognuna, tra conti e investimenti,
  quanto vale in euro **al cambio di questo momento**, e a che cambio. Toccandola vedi dove sono quei soldi, i cambi che hai fatto e
  l'andamento degli ultimi anni.
- **I tuoi cambi**: quando sposti soldi tra due valute le due metà si uniscono da sole, dalla banca o dagli estratti. Non è una spesa: si vede che
  cambio hai ottenuto davvero e quanto ti è costato rispetto a quello ufficiale. Il costo va in *Commissioni bancarie*. Se un conto non si
  collega puoi segnarlo tu con **Segna un cambio** («ho dato», «ho ricevuto»); quando importi l'estratto non raddoppia, e se la cifra vera è un po'
  diversa (una commissione) vale quella. Se lo elimini prima, spariscono tutte e due le metà.
- Nei totali ogni movimento vale al **cambio BCE del suo giorno**, e il patrimonio di un mese passato al cambio di fine mese.

---

## Scontrini

- **Scansione**: ritaglio automatico e testo letto sul telefono. Più foto di fila si dividono da sole in scontrini; quelli lunghi si fanno in più
  foto, e le righe fotografate due volte contano una volta sola. Se l'app si chiude, la lettura riprende.
- **Cosa controlla da sola**: totale, prodotti che fanno il totale, importi pagati, data, nome del negozio, nessuna copia già salvata. Se torna
  tutto lo scontrino si salva senza chiedere; se no resta *da controllare* e dice perché.
- **Pagamento**: con la carta non si sceglie il conto, lo dice la banca. In contanti va sul conto Contanti. Di un pagamento coi buoni pasto conta
  solo la parte uscita dal conto; un reso riduce le spese. Uno scontrino in franchi resta in franchi.
- **Prodotti e reparti**: prima le tue correzioni, poi un elenco di parole e abbreviazioni degli scontrini italiani; Apple Intelligence solo per ciò
  che resta. La spesa al supermercato si divide così tra frutta, carne, casa, igiene.
- **Scontrini digitali**: i PDF delle app dei supermercati si aprono con Bilancio come un estratto conto.
- **Sconti**: tolti dal prodotto a cui si riferiscono; il prezzo unitario resta quello di listino.

---

## Previsione, budget, obiettivi, consigli, spese divise

- **Pagamenti fissi**: li trova l'app. Se uno manca lo dice; **Questo mese no** toglie l'avviso, e aspetta quello dopo. Se manca due mesi di fila lo
  considera finito, e se riparte lo riattiva da sola.
- **Previsione del mese**: ciò che hai già speso, più ciò che una carta senza estratto non ha ancora mostrato, più i pagamenti fissi in arrivo, più
  la spesa di tutti i giorni stimata dai mesi passati. Dice anche quanto può sbagliare, il giorno con meno soldi sui conti e se rischi di andare
  sotto zero. In un anno simulato l'errore medio sulla spesa finale è stato il 7% il giorno 5 e il 9% il 15 (con la semplice media dei mesi prima
  12% e 13%). Un mese eccezionale non lo può prevedere.
- **Puoi ancora spendere**: entrate del mese, meno ciò che è uscito, le spese fisse, gli investimenti e gli obiettivi.
- **Budget**: l'app ne propone uno per categoria dai tuoi mesi passati; li puoi cambiare o togliere.
- **Obiettivi**: quanto e, se vuoi, entro quando. Si riempiono da soli con ciò che risparmi ogni mese, o seguono il saldo di un conto dedicato.
- **Consigli**: abbonamenti doppi o rincarati, bollette più alte di un anno prima, commissioni evitabili, categorie salite, dove costa meno ciò che
  compri già, scadenze. Ognuno ha una cifra e porta ai movimenti da cui viene. Mai cosa comprare o vendere.
- **Spese divise**: di' quanto devono ridarti gli altri e conta solo la tua parte. Quando ti rimborsano il bonifico si collega da solo e non sembra
  un'entrata. Vale anche per ciò che anticipi per il lavoro.

---

## Inflazione

Risponde a due domande diverse, e non le mescola.

- **La tua inflazione**: quanta parte della tua spesa degli ultimi 12 mesi va in ogni categoria, per la variazione annua della voce **ISTAT**
  corrispondente. Di affitto, abbonamenti e altri pagamenti fissi si usa il prezzo pagato davvero, e così dei prodotti ricomprati nello stesso
  negozio. Spendere di più non è inflazione: contano solo i prezzi. Servono almeno 28 giorni di spese.
- **Il carburante**: nella pagina di un pagamento al distributore si può scrivere, se si vuole, che carburante era e quanto costava al litro (il
  metano al chilo). L'app ricorda l'ultimo scelto, ricava i litri e tiene la storia del prezzo, distributore per distributore. Se fotografi lo
  scontrino li legge da lì.
- **Il tuo carrello**, dagli scontrini: ogni prodotto si confronta con sé stesso, **nello stesso negozio**, dal primo all'ultimo mese in cui l'hai
  comprato; media geometrica pesata sulla spesa. L'ISTAT è misurato sugli stessi mesi, senza riportare niente su base annua: +2% in tre mesi resta
  +2% in tre mesi. Cambiare negozio non è un rincaro: è la pagina **Dove costa meno**.
- In più: i rincari, le confezioni rimpicciolite, la storia dei prezzi di ogni prodotto.
- **Prezzi che non contano**: una cifra letta male, un'offerta isolata, un prodotto al banco senza il peso, un acquisto in un'altra valuta. Il
  dettaglio del prodotto dice perché.
- **Dati ISTAT**: flusso SDMX `167_745` (indice NIC), base 2015 fino a dicembre 2025 e base 2025 dopo, uniti con la media del 2025. Al massimo una
  richiesta al giorno, uguale per tutti. Se il servizio si ferma, l'app lo dice.

---

## Investimenti

- **Strumenti** dall'ISIN: ETF, azioni, obbligazioni, fondi, fondi pensione, gestioni. L'app cerca le borse dove è quotato e ti fa scegliere il
  listino (quelli in euro per primi). I prezzi si aggiornano al massimo ogni 6 ore; uno in un'altra valuta si scarta.
- **I versamenti si registrano da soli** dagli addebiti della banca: dall'ISIN nella descrizione, dal **piano di accumulo** su quella piattaforma
  (che divide la cifra tra gli strumenti), o come l'ultima volta. Se non è chiaro resta **da assegnare** e un avviso lo apre. Le quote si calcolano
  al prezzo di quel giorno, e si riallineano dal dettaglio.
- **Il file del broker** dice anche che cosa hai comprato: CSV o PDF di Trade Republic, CSV di Scalable Capital e Trading 212, o una tabella con data,
  tipo, ISIN, quote e importo. Si importa come un estratto conto. Gli strumenti nascono da soli con quote, prezzo e commissioni vere; quelli che hai
  venduto del tutto vanno in archivio, col guadagno o la perdita. Reimportarlo ogni tanto aggiunge solo ciò che manca.
- **Un fondo pensione o una gestione** hanno un prodotto solo: lo strumento nasce col primo versamento, e i prossimi ci vanno da soli.
- **Una piattaforma chiusa**: in *Da assegnare* scegli **Non c'è più, i soldi sono tornati**, e quei soldi escono dagli investimenti senza diventare
  una spesa.
- **Guadagno e rendimento**: valore di oggi più dividendi e cedole, meno il versato netto; il rendimento è su tutto ciò che hai investito, quindi
  resta sensato anche dopo una vendita.
- **Situazione iniziale**: riassume ciò che possiedi quando aggiungi uno strumento, senza farlo sembrare un guadagno.
- **Fondi pensione e gestioni**: il valore si scrive a mano (*Aggiorna il valore*), e se passa più di un mese l'app lo ricorda. Ogni versamento a
  un fondo pensione italiano ha una natura (tuo, busta paga, TFR), che decide quanto si deduce nel 730.
- **Patrimonio nel tempo**: la liquidità è quella di oggi meno i movimenti venuti dopo; gli investimenti sono le quote di allora al prezzo e al
  cambio di fine mese.

---

## Il 730

L'app **non invia nulla** e non entra al posto tuo sul sito dell'Agenzia delle Entrate: prepara un promemoria da confrontare con la
dichiarazione precompilata.

**Cosa fa da sola.** Segna gli scontrini di farmacia fotografati con il codice fiscale, solo per farmaci, ticket e dispositivi con il marchio CE.
Ricorda le risposte già date (dentista, psicologo, abbonamento) e per il resto fa una domanda con risposta in un tocco. Di una spesa divisa o
rimborsata conta solo la parte rimasta a tuo carico. In contanti contano solo farmaci, dispositivi medici e strutture pubbliche o convenzionate.

**Cosa serve da te, una volta l'anno**

1. Dal 9 febbraio, il file delle spese mediche: si scarica dal sito del Sistema Tessera Sanitaria con «Scarica tutte le spese» (Excel o CSV).
2. Entro il 16 marzo, la Certificazione Unica (CU) del datore di lavoro: si legge dal PDF o si copiano i numeri. Con due datori servono tutte e due.
3. In *La tua situazione*, solo ciò che ti riguarda: affitto, mutuo, familiari a carico, altri redditi.

**Quando dà un risultato.** Senza CU dice solo quanto possono valere le spese, «fino a». Con la CU rifà i conti del datore: se non li ritrova lo
dice e non mostra la stima. Familiari a carico, case, altri redditi e lavori in casa a rate non sono compresi: in quei casi lo dice e non dà il
totale. Finché le istruzioni ufficiali dell'anno non sono definitive accanto al numero c'è scritto «provvisorio».

**Conti e investimenti all'estero.** Per ognuno chiede se chi lo gestisce trattiene già le imposte italiane, poi dice se va nel quadro W e quanto si
paga circa.

**Riepilogo.** Un PDF e una tabella CSV con quadri, righi, colonne ed elenco delle spese. Si creano sul telefono solo quando li condividi.
Contengono dati sulla salute.

---

## Copie, ripristino, cambio di telefono

### Attivare la copia cifrata

*Altro › Sicurezza e copie › Copia cifrata*, una volta sola:

1. l'app mostra un codice di 56 lettere e cifre: mettilo nel gestore di password;
2. riprendilo da lì e incollalo, così sei sicuro di averlo salvato giusto;
3. scegli una cartella di iCloud Drive.

Poi fa tutto da sola, una volta al giorno, quando apri l'app o si aggiorna. **Senza il codice la copia non la apre nessuno, nemmeno tu.** Se una
copia non riesce o è vecchia di più di 7 giorni, l'app te lo dice.

### Ripartire da una copia, anche su un iPhone nuovo

1. Installa l'app con `installa.sh`.
2. Nella Panoramica ancora vuota tocca **Hai già una copia? Riparti da lì…**; se l'app ha già dei dati, *Copia cifrata › Riparti da una copia*.
   Scegli la cartella e metti il codice. Vedi data e contenuto prima di confermare, poi chiudi e riapri. Prima di sostituire i dati l'app ne
   fa una copia sul telefono: puoi tornare indietro.
3. *Banche collegate*: rimetti chiave e Application ID dal gestore di password. I collegamenti continuano fino alla loro scadenza; se danno
   errore, **Rinnova**.

Le copie sul telefono si ripristinano da *Copie sul telefono*, allo stesso modo.

### Senza l'app

Le copie si aprono su qualsiasi computer con Python 3: `python3 decifra.py` nella cartella delle copie, e il codice. Lo script scrive tutto **in
chiaro** in `Bilancio-decifrato`, nella tua cartella utente: cancellala quando hai finito. Dentro c'è `bilancio.json`, tutti i dati in
formato aperto, più le foto. Il formato è descritto in `LEGGIMI.txt` (italiano e inglese): AES-256-GCM, chiave
derivata dal codice con HKDF-SHA256. Così una futura app per Android, o uno script, li può leggere.

*Copie sul telefono › Esporta i movimenti per Excel* crea invece un CSV in chiaro.

### Ricominciare da zero

*Impostazioni › Ricomincia da zero* fa prima una copia, poi toglie da questo iPhone movimenti, scontrini, conti, banche e copie sul telefono. Puoi
tenere la chiave di Enable Banking.

---

## Sicurezza

**Da che cosa protegge**

- **Chi ruba o trova l'iPhone bloccato.** Database e foto sono cifrati da iOS con una chiave legata al codice dell'iPhone, e a telefono bloccato non
  si leggono. iOS, aprendo il database, abbassa questa protezione: l'app la rimette ogni volta che la chiudi o che il telefono si blocca. Si
  controlla in *Sicurezza e copie › Blocco*, alla voce «File a telefono bloccato».
- **Chi ha in mano il telefono sbloccato.** Serve Face ID a ogni apertura e a ogni ritorno. I conti restano coperti nel selettore delle app e mentre
  lo schermo è registrato o condiviso. Le notifiche non contengono nomi di banche né importi. Anche ad app già aperta, esportare i movimenti o
  il riepilogo del 730, ripartire da una copia, vedere il codice di recupero, togliere il blocco e ricominciare da zero chiedono Face ID.
- **Chi legge il tuo iCloud.** La copia è cifrata prima di uscire dal telefono. Quando funziona, l'app chiede a iOS di lasciare i dati fuori dal
  backup dell'iPhone; se si ferma, o la cartella non è su iCloud Drive, i dati restano anche lì, perché sarebbe l'unica rete.
- **Un guasto o un aggiornamento sbagliato.** Copie cifrate ogni giorno e una alla settimana sul telefono; un'app più vecchia dei dati si rifiuta di
  aprirli.
- **Chi leggesse i pagamenti in attesa.** A telefono bloccato quelli di Apple Pay aspettano in una casella cifrata: chi scrive ha solo la chiave
  pubblica, e si apre solo a telefono sbloccato.

**Da che cosa non protegge**

- **Chi conosce il codice dell'iPhone** può aprire l'app e vedere anche il codice di recupero.
- **Il Mac da cui installi l'app.** Chi lo controlla può modificare l'app, o copiarne i dati quando l'iPhone è sbloccato e collegato. Tieni acceso
  FileVault e il blocco dello schermo.
- **Chi ha sia la cartella delle copie sia il codice di recupero.** Se qualcuno vede il codice, creane uno nuovo dall'app.
- **Chi può scrivere nella tua cartella iCloud** non legge le copie, ma può cancellarle o sostituire lo script che le apre. In quel caso prendi
  lo script dal codice dell'app: sta in `Bilancio/Features/Backup/LeggimiCopie.swift`.
- **Un iPhone già compromesso** mentre è sbloccato.
- **Chi vede i dati per farli arrivare**: la banca ed Enable Banking conoscono i tuoi movimenti, Yahoo Finance i titoli che segui.

Se togli il codice dell'iPhone, iOS cancella dal Portachiavi la chiave della banca e il codice di recupero. Si rimettono dal gestore di password.

**E i computer quantistici?**

- *Copie*: AES-256 con un codice casuale da 256 bit. Reggono anche a un computer quantistico.
- *Rete*: solo TLS 1.3. Con Enable Banking iOS usa già uno scambio di chiavi ibrido, classico e post-quantistico (misurato il 28 dicembre 2026). Con
  ISTAT e GitHub no, ma da lì passano solo dati pubblici.
- *Casella dei pagamenti*: HPKE con X-Wing, cioè ML-KEM-768 e X25519 insieme, e AES-256-GCM.
- *Dove non c'è*: la firma con cui l'app si presenta a Enable Banking è RS256, imposta da loro. Serve a riconoscerti, non a nascondere dati: chi
  registrasse il traffico oggi non ci ricaverebbe nulla domani.

---

## Servizi esterni

| Servizio | A cosa serve | Cosa riceve |
|---|---|---|
| Enable Banking (`api.enablebanking.com`) | saldi e movimenti; loghi nell'elenco delle banche | richieste firmate con la chiave; indirizzo IP, versione dell'app e di iOS |
| Pagina ponte su GitHub Pages | ritorno dal login della banca | un codice inutile senza la chiave |
| Cloudflare (`1.1.1.1`) | con quale indirizzo il telefono esce su internet, da dire alla banca | solo l'indirizzo IP |
| Yahoo Finance | simboli e prezzi degli strumenti, cambio del momento | ISIN, nomi e simboli degli strumenti, codici delle valute |
| justETF | scheda dell'ETF, solo se la apri tu | l'ISIN, nel browser |
| Frankfurter (dati BCE) | cambio ufficiale di ogni giorno | codici delle valute e date |
| ISTAT (`esploradati.istat.it`) | indice dei prezzi | nulla di personale |
| GitHub API | *Impostazioni › Versione* | il commit installato |

Nessuna analitica, nessuna pubblicità. Nella cache di iOS non resta traccia né delle richieste né delle risposte.

---

## Cosa scade e quando

| Cosa | Durata | Avviso | Cosa fare |
|---|---|---|---|
| Firma dell'app (Apple ID gratuito) | 7 giorni | la sera prima e la mattina, se il Mac non l'ha già rinnovata | niente, col rinnovo automatico; se no `installa.sh` |
| Collegamento con una banca | 180 giorni (alcune 90) | 7 giorni prima, il giorno prima, alla scadenza; poi resta in Panoramica | *Banche collegate* › **Rinnova il collegamento** |
| Estratto di una carta non collegata | ogni mese | un mese e tre giorni dopo l'ultimo | **Condividi › Bilancio** |
| 730 | da febbraio a settembre | nelle date che contano | seguire la pagina *730* |
| Regole del 730 | ogni anno, tra gennaio e marzo | – | aggiornare `Bilancio/Archivio/730-parametri.json` |

---

## Problemi frequenti

| Sintomo | Causa e soluzione |
|---|---|
| L'app non si apre | firma scaduta: `installa.sh`. I dati ci sono ancora |
| "Sviluppatore non autorizzato" | *Impostazioni › Generali › VPN e gestione dispositivi* › Autorizza |
| `installa.sh`: "Nessun iPhone collegato" | sblocca l'iPhone, tocca "Autorizza questo computer", controlla la Modalità sviluppatore |
| `installa.sh`: "Compilazione o firma non riuscita" | apri Xcode con l'iPhone collegato e controlla l'Apple ID in *Settings › Accounts* |
| In *Banche collegate* non c'è il tasto **Collega una banca** | mancano la chiave o l'Application ID: si mettono lì, sotto *Configurazione* |
| Dopo il login, **nessun conto** | quel conto non è in *Linked accounts* nel Control Panel: Link accounts e ricollega |
| «Manca l'indirizzo di ritorno», o il login resta fermo su "reindirizzamento" | nel Control Panel il Redirect URL deve essere `https://aizensosuke4099.github.io/bilancio/callback/` |
| Resti su Safari dopo aver confermato | tocca **Apri Bilancio** sulla pagina "Torno a Bilancio…" |
| «La banca ha ricevuto troppe richieste» | troppe letture senza di te davanti: l'app riprova da sola dopo qualche ora |
| L'addebito della carta compare come spesa | manca il suo estratto: importalo, e la spesa si divide nei singoli acquisti |
| Un pagamento con Apple Pay non arriva | *Altro › Automazioni* dice quando è arrivato l'ultimo e quale passo rivedere |
| Lo stesso negozio ha due nomi | toccane uno, **Correggi**, e dagli il nome dell'altro |
| La copia cifrata non si apre | serve il codice di recupero di quando è stata fatta |

---

## Per lo sviluppo

Codice, nomi e commenti in **italiano**. Swift 5, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, target iOS 26. Decisioni e insidie in
[`tasks/todo.md`](tasks/todo.md).

```
Bilancio/
  App/            avvio, schede, dove porta ogni tocco
  Modello/        tutti i @Model di SwiftData e gli enum
  Core/           persistenza e protezione dei file, contabilità, classificatore, abbinamenti, avvisi, formati
  Archivio/       esercenti, mestieri, codici merceologici, operazioni della banca, comuni, regole del 730
  Features/       una cartella per parte dell'app
  *.xcstrings     traduzioni (la chiave è il testo italiano)
Condividi/        «Bilancio» nel foglio di condivisione: passa il file all'app, che lo mostra appena si apre
docs/callback/    pagina ponte (GitHub Pages)
strumenti/        prove, fotografie delle schermate, traduzioni, rinnovo della firma
installa.sh       compila e installa sull'iPhone
```

### Provare senza telefono né simulatore

```bash
strumenti/verifica.sh                                   # tutta la logica, sul Mac: un paio di minuti
OTTIMIZZA=1 strumenti/verifica.sh                       # lo stesso col codice com'è sull'iPhone: SEMPRE prima di installare
strumenti/verifica.sh -caos 1-300                       # trecento vite inventate: banca, estratti, scontrini, Wallet e l'utente che
                                                        # corregge, elimina, annulla. Ogni mese deve tornare al centesimo
strumenti/verifica.sh -estratti <file>… [-righe]        # legge estratti veri; con -insieme li importa e cerca doppie uscite
strumenti/verifica.sh -pagamenti 1-10                   # dieci anni di pagamenti inventati, controllati giorno per giorno
strumenti/verifica.sh -vita <cartella>                  # una vita simulata passo per passo, con banca e orologio finti
strumenti/verifica.sh -classificatore <cartella>        # quanti movimenti di un elenco riconosce
strumenti/verifica.sh -dati <copia dei dati> [file…]    # che cosa cambierebbe nei dati veri col codice di adesso, e importando quei file
strumenti/verifica.sh -solo broker                      # una prova sola, mentre ci si lavora
strumenti/fotografa.sh <cartella> tab0,previsione,fisco # fotografa le schermate (SCURO=1, CARATTERE=grande, LINGUA=en, VUOTO=1,
                                                        # GIORNO=2027-01-01 finge un giorno, ROTTO=scaduta,copia rompe i dati di prova)
strumenti/rinnovo-prova.sh                              # il rinnovo della firma, con un telefono finto
FILE_TS=spese.xls CU_PDF=cu.pdf strumenti/verifica.sh   # legge anche file veri del 730
```

Ogni logica non banale ha un'`autoverifica()` accanto al codice, solo nelle build di sviluppo. La versione ottimizzata va provata a parte: un
difetto delle copie, che perdevano i legami tra i dati, si vedeva solo lì.

### Compilare

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Bilancio.xcodeproj -scheme Bilancio \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/sim ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
```

Nelle build di sviluppo `-demo` apre l'app con 12 mesi di dati di esempio e senza Face ID, `-tab N` una scheda, `-AppleLanguages "(en)"`
l'inglese. In quella installata nessun argomento ha effetto.

### Traduzioni

`xcodebuild` non aggiorna i cataloghi. Dopo aver compilato:

```bash
strumenti/traduzioni.py build/sim               # che cosa manca, che cosa non serve più
strumenti/traduzioni.py build/sim nuove.json    # aggiunge o corregge {"testo italiano": "English text"}
```

### Regole del 730

Aliquote, soglie, massimi e scadenze stanno in `Bilancio/Archivio/730-parametri.json`, insieme a 102 prove. Per un anno nuovo si aggiunge il suo
blocco; quando le istruzioni ufficiali escono si scrive `"istruzioni": "definitive"`.

### Pubblicare

`git push origin main`. La pagina ponte si pubblica da sola. Prima di ogni commit controlla che non ci siano dati personali: nomi dei conti, IBAN,
chiavi, email, negozi e paesi tuoi.

### Dati di altri

- Marchi: in parte dal [name-suggestion-index](https://github.com/osmlab/name-suggestion-index) di OpenStreetMap (BSD-3, licenza in testa ad
  `archivio-osm.txt`), © OpenStreetMap contributors.
- Elenco dei comuni e indici dei prezzi: ISTAT.
- Cambi: BCE, tramite [Frankfurter](https://frankfurter.dev).
