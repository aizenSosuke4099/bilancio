# Appunti per chi mette mano al codice

Che cosa fa l'app e come si usa è nel [README](../README.md). Qui ci sono le decisioni che dal codice non si capiscono, le insidie già
incontrate e ciò che resta da fare. La storia di come ci si è arrivati è nei commit.

## Regole di prodotto (decise con l'utente)

1. **Niente da confermare.** Ciò che arriva dalla banca conta subito; «Da riconoscere» è facoltativo. Una correzione vale per tutto l'esercente.
2. **Ogni elemento si tocca** e porta alla sua spiegazione (`Destinazione`). In alto, a parole, se è tutto a posto.
3. **Un numero è lo stesso ovunque**: ogni spesa passa da `Contabilita.quote`, ogni totale da `Contabilita.totali`, che usano `Movimento.impatto`.
   `strumenti/ProvaNumeri.swift` lo controlla pagina per pagina.
4. **Una stima si chiama stima.** Se i dati non bastano si dice cosa manca.
5. **Mai consigli di investimento.** I consigli riguardano spese, commissioni, abbonamenti, scadenze.
6. **I dati restano sul telefono**; fuori escono solo cifrati. La repository è pubblica: niente dati personali, nemmeno negli esempi.
7. Le copie sul telefono non devono comparire nell'app File: niente `UIFileSharingEnabled`.
8. **Un silenzio non è uno zero.** Un estratto che manca si dice finché non arriva, finché l'utente non dice che quel periodo è a zero o finché
   non archivia il conto. Di una valuta senza cambio si dice quanto ce n'è, non quanto vale.
9. **Ogni uscita conta una volta.** Pagare una carta, prelevare, cambiare valuta e spostare tra conti propri non è spendere: lo è solo ciò che
   costa farlo.

## Contratti

- **Modello** (`Modello/Modelli.swift`). Un campo nuovo ha un valore predefinito e va in `BackupAperto` (la prova fallisce e dice quale manca). Un
  campo rinominato vuole `@Attribute(originalName:)`: senza, SwiftData lo svuota in silenzio. Un campo tolto di proposito va in
  `Persistenza.campiTolti`. Accanto al database c'è `schema.json`: un'app che non conosce tutti i campi salvati si rifiuta di aprirlo.
- **Importi**: `Double` con segno (< 0 uscita). `Movimento.importo` è **sempre in euro**; `importoOriginale` è sempre nella valuta del conto. Per
  confrontare due importi si usa `Abbinamento.nelConto`.
- **Estratti**: un'`Importazione` senza file, righe e saldo è un periodo detto a zero dall'utente; se poi il saldo dell'estratto seguente lo
  smentisce torna a mancare. In coda a `idEsterno`, «+» è un movimento che c'era già e che l'estratto ha completato, «#1» il secondo uguale.
- **Cambi**: le due metà hanno la stessa `coppia`, e il costo è il movimento `costo-cambio:` + coppia. Una metà segnata a mano e non ancora
  arrivata (origine manuale, fonte utente, nessun `idEsterno`) cede il posto a quella che porta la banca, anche con una cifra un po' diversa, e
  sparisce con l'altra.
- **Scontrini**: contano solo quelli con `statoRaw == ""`; gli altri stati sono `daLeggere`, `tentata`, `daControllare`.
- **Movimenti eliminati**: solo con `Contabilita.elimina`. Sistema rimborsi, giroconti e l'elenco degli eliminati.
- **PayPal**: l'acquisto resta sul conto PayPal col nome del negozio; l'addebito in banca o sulla carta diventa un giroconto, legato all'altra metà
  (`paypal:` + id se PayPal non la manda). `Abbinamento.conPayPal`.
- **Rifornimenti**: `Movimento.prezzoUnitario` e `carburante` (un `Prodotto`), senza uno scontrino finto: i litri si ricavano dall'importo, che può
  cambiare quando arriva l'addebito. `CalcoloInflazione.Lettura` li legge come righe di scontrino.
- **Broker**: il loro conto non va sotto zero. Se dopo un prelievo mancano uno o due centesimi erano nell'ultima vendita (`FileBroker.pareggia`).
- **Persistenza**: `Persistenza.container` può essere nil (telefono bloccato). Si usa `try Persistenza.apri()`, mai in `App.body`.
- **UserDefaults** non è protetto a telefono bloccato: solo preferenze e date. Mai nomi, importi, id, messaggi d'errore che li contengono.
- **Rete**: una sessione sola, `URLSession.senzaTracce` (TLS 1.3, niente cache né cookie).
- **File da fuori** (estratti, CU, scontrini digitali): limiti prima di leggere, e `FileDaFuori.eliminaCopia` dopo.
- **Doppi addebiti** solo in `Ricorrenti.avvisi`, **rincari** solo in `Consigli`: non si ripetono altrove.
- **Automatismi**: `Automatismi.esegui` gira dopo ogni sincronizzazione o importazione e si può ripetere senza cambiare nulla. `Avvio.esegui` è
  l'unico punto da cui partono i lavori, anche in sottofondo: niente interfaccia lì dentro.
- `// ponytail:` segna una semplificazione voluta, col suo limite.

## Insidie

**Banche**
- `entry_reference` è stabile per conto ma non unico tra conti diversi; `transaction_id` può cambiare a ogni lettura. L'id di un movimento è
  impronta del conto + riferimento + importo.
- Lo storico lungo (`strategy=longest`) va chiesto entro circa un'ora dal consenso.
- La data contabile può arrivare a mese finito: vale `transaction_date`, poi il giorno scritto nel testo, poi la valuta.
- Alcune banche mettono nel campo della controparte l'IBAN del conto stesso. Chiunque può scrivere un IBAN nella causale: da solo non prova un
  giroconto.
- Senza intestazioni PSU ogni banca concede circa 4 letture al giorno, poi risponde 429.
- Il ritorno dal login vale solo con lo `state` del login in corso: lo schema `bilancio://` può aprirlo qualunque app.

**Estratti**
- L'elenco scaricato dal sito di una banca comincia spesso dal più recente: il saldo accanto va letto dal basso.
- Nel CSV di una banca svizzera «Valuta» è un giorno, e la valuta del conto è solo in testa o sopra le colonne («Belastung (CHF)»).
- «ADDEBITO DIRETTO» da solo è il pagamento di una carta, con un nome dopo è una bolletta; «SALDO AL 31/12» è un saldo, «SALDO AL IDRAULICO» un pagamento.
- Tanti importi in positivo sono acquisti solo nel file di una carta: un conto di risparmio riceve e basta.

**iOS**
- Core Data, aprendo il database, abbassa la protezione dei file: `Persistenza.proteggi` va richiamata a ogni uscita, mai prima di aprire, e mai
  su `-shm` (SQLite lo tiene in memoria: l'app si chiuderebbe).
- La casella dei pagamenti sta fuori da Application Support proprio perché deve funzionare a telefono bloccato.
- `@ModelActor` lavora sul thread di chi lo chiama: da solo non libera l'interfaccia.
- iOS concede circa 30 secondi in sottofondo; allo scadere si restituisce il tempo subito, senza aspettare iCloud.
- I nomi dei menu di Comandi Rapidi cambiano tra una versione di iOS e l'altra: quelli in `AutomazioniView` sono di iOS 27.3. Lì l'automazione è un
  blocco dentro il comando.
- I comandi già pronti (`strumenti/comandi.py`) nascono in `installa.sh`, nella copia che si compila: hanno dentro l'identificativo di chi installa.
  Dentro non c'è l'automazione: arrivata da un file è spenta, e quella delle notifiche non si accende proprio (provato in iOS 27.2). Aggiunta a mano nasce
  accesa, e i campi la trovano perché cercano il tipo (`TriggerIdentifier`). I nomi dei campi: `propertyBuilders` di `WF…ContentItem` in WorkflowKit.
- Wallet passa l'importo come testo («12,34 €»): un parametro `IntentCurrencyAmount` o `Double` resta vuoto, quindi in `RegistraPagamento` è una `String`.
  A volte passa tutto vuoto, per la carta o per la cassa: `Automazione.arrivato` tiene quali campi c'erano.
- Il comando di Wallet lanciato a mano arriva all'app tutto vuoto (`Automazione.provata`): non è un errore. A telefono bloccato sì.
- `shortcuts sign` ogni tanto finisce bene senza scrivere il file: si controlla e si riprova.
- A telefono bloccato una foto non si apre, e Core Data non dà un errore: lancia un'eccezione che chiude l'app. Nei lavori lunghi si guarda
  `Persistenza` prima di ogni passo.
- Un doppio tocco arriva due volte: ogni «Salva» che aggiunge qualcosa usa `TastoSalva`.
- Mentre l'utente è nella pagina della banca iOS può chiudere l'app: quello che serve al ritorno va salvato prima di uscire.
- `NavigationLink { vista }` e `NavigationLink(value:)` nella stessa pila non vanno d'accordo: dentro una pagina aperta nel primo modo i secondi aprono la
  loro sotto quella che si vede, e il tocco sembra non fare niente. Si usa sempre `Apri` (o un valore), tranne dove dentro non c'è altro da aprire.
- «Apri con» compare solo se l'altra app condivide un file: se condivide i dati di un PDF serve l'estensione (`Condividi/`). L'estensione non può aprire
  l'app: lascia un avviso. Ha un identificativo suo (`$(BILANCIO_ID).condividi`) e un profilo di firma suo, da rinnovare insieme.
- Con l'Apple ID gratuito `xcodebuild` non crea i gruppi di app (il profilo ne ha un elenco vuoto): estensione e app si passano i file dal Portachiavi,
  dove il profilo ammette qualunque gruppo. In `Bilancio.entitlements` il primo gruppo deve restare quello dell'app: ciò che si scrive va lì.
- Con l'Apple ID gratuito: niente CloudKit, notifiche push, SiriKit, Associated Domains. App Intents e BGAppRefresh sì.
- Non modificare `Bilancio-Info.plist` con PlistBuddy: toglie i commenti e riordina il file.

**Calcoli**
- ISTAT: il flusso in base 2015 (`167_744`) si è fermato a dicembre 2025; dal 2026 vale `167_745`, base 2025.
- `leggiNumero("1.500")` vale 1,5: trattarlo come migliaia romperebbe pesi e prezzi con tre decimali sugli scontrini.
- In Swift "\r\n" è un carattere solo, e una lettera può portarsi dietro migliaia di accenti: i limiti sui testi da fuori si contano in scalari.
- Yahoo risponde 429 a un User-Agent completo da browser: se ne usa uno generico.

- Trade Republic, collegata, manda solo importo, valuta e data (lo scrive Enable Banking): inutile cercare altri campi. Un'uscita di là può essere un
  acquisto di titoli come un caffè: non si indovina, si aspetta il suo estratto.
- Nel PDF di Trade Republic ogni riga della tabella è centrata sulla data, che sta su due o tre righe: `FileBroker` assegna le parole al centro più
  vicino, e il saldo di ogni riga dice se torna.

**Swift**
- `\b` nelle espressioni regolari di Swift segue i confini di parola di Unicode: tra "PFM" e ":MCC" non c'è.
- La versione installata è ottimizzata e libera un oggetto appena non serve più: `ObjectIdentifier` di un modello può tornare diverso, o uguale a
  quello di un altro. Le copie perdevano i legami, e solo lì: prima di installare va lanciata `OTTIMIZZA=1 strumenti/verifica.sh`.
- `JSONSerialization.data` e Core Data lanciano eccezioni di Objective-C, che `try` non prende: i dati si controllano prima.
- Le espressioni regolari sui testi da fuori hanno quantificatori limitati: con `.*?` e `\s+` un file fatto apposta terrebbe ferma l'app.
- Il catalogo dei testi non genera simboli (`STRING_CATALOG_GENERATE_SYMBOLS = NO`): «%ANNO%» verrebbe letto come un formato. Dopo ogni testo
  cambiato si compila per iPhone.

**Mac**
- Il JSON di `devicectl` (Xcode 27.3) ha in testa una nota che ripete i nomi dei campi: chi lo legge salta le chiavi che cominciano con "_".
- Il progetto non deve stare in una cartella sincronizzata con iCloud: toglie i file dal disco.
- Il simulatore è pesante e non applica la protezione dei file: si prova con `strumenti/verifica.sh` e `strumenti/fotografa.sh`.
- Il rinnovo della firma ricompila i sorgenti salvati dall'ultima installazione, mai il progetto: potrebbe essere a metà di una modifica.
- Le prove usano una casa finta (`CFFIXED_USER_HOME`), ma le preferenze stanno in quella vera, sotto il nome del programma.

## Limiti accettati

- Due negozi con lo stesso nome in città diverse contano come uno: molte banche la città non la scrivono.
- Di due scontrini nella stessa foto si legge il primo, e lo si dice.
- Se la riga del pagamento manca dallo scontrino si aspetta l'addebito; se non arriva lo dice un avviso.
- La previsione non conosce i giroconti futuri: un conto può andare in rosso mentre gli altri sono pieni.
- Il 730 copre chi lavora da dipendente. Familiari a carico, immobili, altri redditi e rate edilizie: lo dice e non dà il totale.
- Con la carta senza estratto gli acquisti in rete si vedono solo dalle notifiche, o quando arriva il file.

## Da fare

- [ ] Cedolini (`Cedolino`, `ArchivioCedolini`), acquisti a rate (`ContrattoRate`) e resoconti dei fondi pensione (`ResocontoPensione`): i lettori ci
      sono e sono provati, mancano le pagine e un'unica porta che riconosca il documento.
- [ ] Ogni anno, tra gennaio e marzo: aggiornare `Bilancio/Archivio/730-parametri.json` (legge di bilancio, istruzioni, circolare).
- [ ] Quando la prima CU e il primo file del Sistema Tessera Sanitaria veri sono arrivati, provarli con `CU_PDF=… FILE_TS=… strumenti/verifica.sh`.
