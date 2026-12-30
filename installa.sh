#!/bin/sh
# Compila Bilancio e la installa sull'iPhone.
#
#   ./installa.sh             con l'iPhone collegato: mostra le novità di GitHub, chiede, compila, installa e apre l'app
#   ./installa.sh --rinnova   rinnova la firma (dura 7 giorni) della versione GIÀ installata, anche via Wi-Fi: ricompila i sorgenti
#                             salvati l'ultima volta. Non scarica nulla, non guarda il progetto, non apre l'app.
#               --se-serve    solo se mancano meno di 3 giorni (lo usa strumenti/rinnovo-automatico.sh)
#
# Team e iPhone si trovano da soli (Apple ID in Xcode › Settings › Accounts). Se gli iPhone sono più di uno chiede quale.
#
# Se NON sei l'autore del progetto: l'identificativo dell'app qui sotto è già registrato sul suo Apple ID e Apple
# non lo concede a un altro. Scegline uno tuo, una volta sola (resta su questo Mac, non va su GitHub):
#   echo it.iltuonome.bilancio > .identificativo
set -eu
# lanciato da un altro programma può ereditare variabili che lo portano su un altro repository o su altre impostazioni di Xcode
unset CDPATH GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE XCODE_XCCONFIG_FILE
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

# Fuori dal progetto: i sorgenti esatti dell'ultima installazione, il commit, il numero, il profilo di firma, il registro.
STATO="${BILANCIO_STATO:-$HOME/Library/Application Support/Bilancio-rinnovo}"
RINNOVA= SE_SERVE=
for a in "$@"; do
  case "$a" in
    --rinnova) RINNOVA=1 ;;
    --se-serve) SE_SERVE=1 ;;
    *) echo "Non capisco «$a». Uso: ./installa.sh [--rinnova [--se-serve]]" >&2; exit 2 ;;
  esac
done
mkdir -p "$STATO"
chmod 700 "$STATO"

dici() { echo "$*"; echo "$(date '+%Y-%m-%d %H:%M') $*" >> "$STATO/registro.txt"; }
# in automatico nessuno guarda il Terminale: il Mac lo dice con una notifica
DETTO=
fermati() {
  DETTO=1
  dici "$1"
  [ -z "$RINNOVA" ] || osascript -e 'on run a' -e 'display notification (item 1 of a) with title "Rinnovo di Bilancio"' -e 'end run' "$1" >/dev/null 2>&1 || true
  exit 1
}
chiedi() { printf '%s [s/N] ' "$1"; read -r r || r=; case "$r" in [sSyY]*) return 0 ;; *) return 1 ;; esac; }

# secondi che mancano alla scadenza della firma installata (0 = scaduta, o non si sa)
rimasti() {
  s=$(security cms -D -i "$STATO/profilo.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null) || s=
  s=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$s" +%s 2>/dev/null) || s=0
  s=$((s - $(date +%s)))
  [ "$s" -gt 0 ] && echo "$s" || echo 0
}
[ -z "$SE_SERVE" ] || [ "$(rimasti)" -lt $((3 * 86400)) ] || exit 0

# una sola installazione alla volta; un blocco vecchio di un'ora è di una interrotta
if ! mkdir "$STATO/in-corso" 2>/dev/null; then
  [ -n "$(find "$STATO/in-corso" -maxdepth 0 -mmin +60)" ] || { dici "C'è già un'installazione in corso."; exit 0; }
  touch "$STATO/in-corso"   # da adesso è di questa: chi parte insieme non lo prende anche lui per vecchio
fi
# anche un comando che fallisce senza che qui sotto lo si preveda non deve fermare i rinnovi in silenzio
trap 'esito=$?; rmdir "$STATO/in-corso" 2>/dev/null || true; [ "$esito" = 0 ] || [ -n "$DETTO" ] || fermati "Qualcosa non è riuscito: rilancia ./installa.sh e guarda cosa dice."' EXIT

# Legge il JSON di devicectl. I campi si cercano per nome a qualunque profondità: Apple li sposta da una versione all'altra.
leggi_json() {
  /usr/bin/python3 -I -c '
import json, sys
def cerca(d, nome):
    if isinstance(d, dict):
        if isinstance(d.get(nome), (str, bool, int)): return d[nome]
        d = [v for k, v in d.items() if not k.startswith("_")]  # "_deprecationNotice" ripete i nomi dei campi, con un consiglio al posto del valore
    for v in d if isinstance(d, list) else []:
        r = cerca(v, nome)
        if r is not None: return r
def nome(d):  # non con cerca(): anche il processore ha un campo "name"
    for c in [d.get("deviceProperties"), *(d.get("properties") or {}).values()]:
        if isinstance(c, dict) and isinstance(c.get("name"), str): return c["name"]
    return cerca(d, "marketingName") or "iPhone"
def stampabile(s):  # il nome lo sceglie chi ha il telefono: un a capo, una tabulazione o una barra rovescia farebbero un iPhone in più
    return "".join(c if c.isprintable() and c != "\\" else " " for c in s)
try: r = json.load(sys.stdin)["result"]
except Exception: sys.exit()
if sys.argv[1] == "iphone":
    for d in r.get("devices", []):
        if "iPhone" in (cerca(d, "productFamily"), cerca(d, "deviceType")) and "simulated" not in (cerca(d, "fidelity"), cerca(d, "reality")) and cerca(d, "pairingState") in (None, "paired") and cerca(d, "tunnelState") != "unavailable":
            u = cerca(d, "udid") or cerca(d, "identifier")
            print(u, stampabile(nome(d)) + "  (" + u + ")", sep="\t")
else:
    app = [a for a in r.get("apps", []) if a.get("bundleIdentifier") == sys.argv[2]] if "apps" in r else None
    if app is not None: print(cerca(app, "bundleVersion") if app else "assente")
' "$@"
}

if [ -n "$RINNOVA" ]; then
  { [ -f "$STATO/sorgenti/installa.sh" ] && [ -s "$STATO/commit" ] && [ -s "$STATO/numero" ] && [ -s "$STATO/iphone" ]; } || fermati "Non c'è ancora nulla da rinnovare: installa l'app una volta con ./installa.sh."
  SORGENTI="$STATO/sorgenti"
  COMMIT=$(cat "$STATO/commit")
  NUMERO=$(cat "$STATO/numero")
else
  SORGENTI="$STATO/sorgenti-nuovi"
fi

TEAM=$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | sed -n 's/.*teamID = \([A-Z0-9]*\);.*/\1/p' | head -1)
[ -n "$TEAM" ] || fermati "Nessun Apple ID in Xcode: aggiungilo da Xcode › Settings › Accounts."

# uno per riga: identificativo, tabulazione, nome
IPHONE=$(xcrun devicectl list devices --timeout 30 --json-output - 2>/dev/null | leggi_json iphone) || IPHONE=
if [ -n "$RINNOVA" ]; then
  # solo quello scelto a mano: con il telefono vecchio ancora in casa si rinnoverebbe quello, mentre la firma di quello in uso scade
  IPHONE=$(echo "$IPHONE" | cut -f1 | grep -Fx "$(cat "$STATO/iphone" 2>/dev/null)") || IPHONE=
elif [ "$(echo "$IPHONE" | wc -l)" -gt 1 ]; then
  echo "Ci sono più iPhone:"
  echo "$IPHONE" | cut -f2 | cat -n
  printf 'Su quale installo? Il rinnovo automatico userà lo stesso. [numero] '
  read -r n || n=
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  IPHONE=$(echo "$IPHONE" | awk -F '\t' -v n="$n" 'NR == n { print $1 }')
  [ -n "$IPHONE" ] || fermati "Non ho capito quale: non ho installato nulla."
else
  IPHONE=$(echo "$IPHONE" | cut -f1)
fi
if [ -z "$IPHONE" ]; then
  [ -n "$RINNOVA" ] || fermati "Nessun iPhone collegato e sbloccato."
  [ "$(rimasti)" -gt 86400 ] || fermati "Bilancio sta per scadere e non trovo l'iPhone: tienilo sbloccato vicino al Mac, o collegalo e lancia installa.sh."
  dici "iPhone non raggiungibile: riprovo più tardi."
  exit 0
fi

if [ -z "$RINNOVA" ]; then
  # Le novità si leggono prima di unirle: chi entrasse nell'account GitHub arriverebbe così sul telefono. Contano come modifiche anche
  # i file nuovi, perché Xcode compila tutto ciò che trova in Bilancio/.
  if [ -n "$(git status --porcelain)" ]; then
    echo "Modifiche locali presenti: installo questa versione, senza guardare GitHub."
  elif ! git fetch --quiet origin main || ! NUOVO=$(git rev-parse --verify --quiet 'origin/main^{commit}'); then
    echo "ATTENZIONE: non riesco a leggere GitHub (manca la rete?). Installo la versione che c'è su questo Mac."
  elif [ "$(git rev-list --count "HEAD..$NUOVO")" = 0 ]; then
    echo "Sei già all'ultima versione."
  else
    # da qui si usa solo quel commit, non origin/main, che può avanzare: ciò che si legge è ciò che si installa. Il testo viene da
    # fuori: senza caratteri di controllo non può cancellare o riscrivere righe del Terminale
    echo "Su GitHub ci sono novità:"
    git --no-pager log --date=short --format='  %h  %ad  %an  %s' "HEAD..$NUOVO" | LC_ALL=C tr -d '\000-\010\013-\037\177'
    git --no-pager diff --stat "HEAD...$NUOVO" | tail -1
    echo "  I titoli li scrive chi pubblica. Per leggere le modifiche vere: git diff HEAD...$(git rev-parse --short "$NUOVO")"
    git diff --quiet "HEAD...$NUOVO" -- installa.sh strumenti Bilancio.xcodeproj ||
      echo "  Attenzione: cambiano anche installa.sh, gli strumenti o il progetto Xcode, che girano su questo Mac."
    if chiedi "Le unisco e installo quelle?"; then
      git merge --ff-only --quiet "$NUOVO" || fermati "Questo ramo ha preso un'altra strada: uniscile a mano."
    else
      echo "Installo la versione che c'è su questo Mac."
    fi
  fi
  COMMIT=$(git rev-parse HEAD)
  [ -z "$(git status --porcelain)" ] || COMMIT="$COMMIT-modificata"
  NUMERO=$(git rev-list --count HEAD)
  # si compila la copia, non il progetto: così ciò che si salva è per forza ciò che si installa
  rsync -a --delete --exclude .git --exclude build --exclude DerivedData ./ "$SORGENTI/"
fi

APP_ID=$(tr -d '[:space:]' 2>/dev/null < "$SORGENTI/.identificativo") || APP_ID=
[ -n "$APP_ID" ] || APP_ID=it.bilanciopersonale.app.k7x2

# Mai una versione più vecchia di quella sul telefono: non conoscerebbe tutti i dati e si rifiuterebbe di aprirli.
SUL_TELEFONO=$(xcrun devicectl device info apps --device "$IPHONE" --bundle-id "$APP_ID" --timeout 60 --json-output - 2>/dev/null | leggi_json app "$APP_ID") || SUL_TELEFONO=
if [ -n "$RINNOVA" ]; then
  case "$SUL_TELEFONO" in
    "$NUMERO") ;;
    "") dici "Non riesco a leggere la versione sul telefono: rinnovo l'ultima installata da questo Mac." ;;
    assente) fermati "Su questo iPhone Bilancio non c'è: per rimetterla lancia ./installa.sh." ;;
    *) fermati "Sul telefono c'è la versione $SUL_TELEFONO, qui è salvata la $NUMERO: non la sostituisco. Lancia ./installa.sh dal progetto aggiornato." ;;
  esac
else
  case "$SUL_TELEFONO" in
    ""|*[!0-9]*) ;;
    *) [ "$SUL_TELEFONO" -le "$NUMERO" ] || chiedi "Sul telefono c'è una versione più nuova ($SUL_TELEFONO): con questa ($NUMERO) i dati non si aprirebbero. Continuo?" || fermati "Non ho installato nulla." ;;
  esac
fi

# Con l'Apple ID gratuito Xcode riusa il profilo di firma finché non scade: reinstallare non sposterebbe la scadenza.
# Si toglie quello di questa app e di «Importa in Bilancio», così Xcode ne crea uno nuovo da 7 giorni.
for f in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/"*.mobileprovision "$HOME/Library/MobileDevice/Provisioning Profiles/"*.mobileprovision; do
  [ -f "$f" ] || continue
  if security cms -D -i "$f" 2>/dev/null | grep -qE "\.$APP_ID(\.condividi)?</string>"; then rm -f "$f"; fi
done

# I comandi rapidi già pronti stanno solo nella copia che si compila: hanno dentro l'identificativo di chi installa. Un rinnovo ritrova quelli di prima.
COMANDI="$SORGENTI/Bilancio/Archivio/Comandi"
if [ -z "$RINNOVA" ]; then
  rm -rf "$COMANDI"
  /usr/bin/python3 -I "$SORGENTI/strumenti/comandi.py" "$APP_ID" "$TEAM" "$COMANDI" "$STATO/comandi" 2>/dev/null ||
    echo "Apple non ha firmato tutti i comandi rapidi già pronti (serve la rete, e iCloud attivo su questo Mac): per quelli nell'app restano i passi a mano."
fi

echo "Compilo per l'iPhone $IPHONE (team $TEAM, app $APP_ID)…"
if ! xcodebuild -project "$SORGENTI/Bilancio.xcodeproj" -scheme Bilancio -configuration Release \
  -destination "id=$IPHONE" -derivedDataPath "$STATO/build" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic BILANCIO_ID="$APP_ID" BILANCIO_COMMIT="$COMMIT" CURRENT_PROJECT_VERSION="$NUMERO" \
  COMPILER_INDEX_STORE_ENABLE=NO build -quiet > "$STATO/xcodebuild.txt" 2>&1; then
  tail -20 "$STATO/xcodebuild.txt" >&2
  fermati "Compilazione o firma non riuscita. Apri Xcode › Settings › Accounts e controlla l'accesso; i dettagli sono in $STATO/xcodebuild.txt"
fi

APP="$STATO/build/Build/Products/Release-iphoneos/Bilancio.app"
echo "Installo…"
xcrun devicectl device install app --device "$IPHONE" --timeout 300 "$APP" >> "$STATO/xcodebuild.txt" 2>&1 || fermati "L'iPhone non ha accettato l'app: sbloccalo, tienilo vicino al Mac e riprova."

cp "$APP/embedded.mobileprovision" "$STATO/profilo.mobileprovision"
if [ -z "$RINNOVA" ]; then
  # prima si mettono da parte quelli vecchi: senza una copia dei sorgenti non si rinnova più nulla
  mv "$STATO/sorgenti" "$STATO/sorgenti-vecchi" 2>/dev/null || true
  mv "$SORGENTI" "$STATO/sorgenti"
  rm -rf "$STATO/sorgenti-vecchi"
  echo "$COMMIT" > "$STATO/commit"
  echo "$NUMERO" > "$STATO/numero"
  echo "$IPHONE" > "$STATO/iphone"
fi
rm -rf "$STATO/build"   # centinaia di MB, e la prossima volta si ricompila comunque tutto
dici "$([ -n "$RINNOVA" ] && echo Rinnovata || echo Installata) la versione $NUMERO ($(echo "$COMMIT" | cut -c1-7)): vale ancora $(($(rimasti) / 86400)) giorni."
tail -200 "$STATO/registro.txt" > "$STATO/registro.nuovo" && mv "$STATO/registro.nuovo" "$STATO/registro.txt"

[ -n "$RINNOVA" ] || xcrun devicectl device process launch --device "$IPHONE" "$APP_ID" || \
  echo "Se non si apre: sblocca l'iPhone; la prima volta vai in Impostazioni › Generali › VPN e gestione dispositivi e autorizza il tuo Apple ID."
