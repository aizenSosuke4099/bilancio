#!/bin/bash
# Prova installa.sh e rinnovo-automatico.sh senza iPhone, senza Xcode e senza rete: comandi finti al posto di quelli veri, una casa e un
# GitHub finti in una cartella temporanea. Uso: strumenti/rinnovo-prova.sh
set -euo pipefail
cd "$(dirname "$0")/.."
QUI=$PWD
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T/casa" BILANCIO_STATO="$T/casa/Library/Application Support/Bilancio-rinnovo" FINTI="$T/finti"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"   # git e python3 del Mac stanno lì
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Prova GIT_AUTHOR_EMAIL=p@p GIT_COMMITTER_NAME=Prova GIT_COMMITTER_EMAIL=p@p
STATO=$BILANCIO_STATO
mkdir -p "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$FINTI" "$T/bin"
export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"

profilo() { # $1 = giorni alla scadenza
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>ExpirationDate</key><date>%s</date><key>x</key><string>SQUADRA.it.bilanciopersonale.app.k7x2</string></dict></plist>' "$(date -u -v"$1"d '+%Y-%m-%dT%H:%M:%SZ')"
}
export -f profilo
# ogni comando finto annota come è stato chiamato; i file in $FINTI decidono come risponde
cat > "$T/bin/xcrun" <<'E'
#!/bin/bash
echo "xcrun $*" >> "$FINTI/chiamate"
case "$*" in
  *"list devices"*) [ -f "$FINTI/iphone-lontano" ] && stato=unavailable || stato=connected
    [ -f "$FINTI/due-iphone" ] && altro='{"identifier":"I2","deviceProperties":{"name":"Quello vecchio"},"hardwareProperties":{"deviceType":"iPhone","udid":"VECCHIO"}},' || altro=
    [ -f "$FINTI/nome-ostile" ] && altro=${altro/Quello vecchio/'Quello\u001b[2K\nFALSO\tvecchio \\nFALSO\tdue\\c'}
    echo '{"result":{"devices":[{"identifier":"I0","properties":{"hardware":{"deviceType":"iPad","udid":"IPAD"}}},'"$altro"'{"identifier":"SIM","properties":{"hardware":{"productFamily":"iPhone","fidelity":"simulated","udid":"SIMULATO"}}},{"_deprecationNotice":{"deprecatedProperties":{"hardware":{"deviceType":"Use productFamily instead.","reality":"Use fidelity instead."}}},"identifier":"I1","properties":{"hardware":{"cpuType":{"name":"arm64e"},"deviceType":"iPhone","udid":"TELEFONO","reality":"physical"},"state":{"name":"Quello nuovo"},"connection":{"pairingState":"paired","tunnelState":"'$stato'"}}}]}}' ;;
  *"info apps"*) [ -f "$FINTI/versione" ] && v=$(cat "$FINTI/versione") || v=
    case "$v" in illeggibile) echo 'errore' ;; "") echo '{"result":{"apps":[]}}' ;; *) echo '{"result":{"apps":[{"bundleIdentifier":"it.bilanciopersonale.app.k7x2","bundleVersion":"'$v'","version":"1.0"}]}}' ;; esac ;;
  *"install app"*) [ ! -f "$FINTI/installazione-ko" ] || exit 1; cp "$FINTI/compilata" "$FINTI/versione" ;;
esac
E
cat > "$T/bin/xcodebuild" <<'E'
#!/bin/bash
echo "xcodebuild $*" >> "$FINTI/chiamate"
[ ! -f "$FINTI/compilazione-ko" ] || { echo "error: no account"; exit 65; }
[ ! -f "$FINTI/lenta" ] || sleep 1
while [ $# -gt 0 ]; do case "$1" in -project) progetto=$2 ;; -derivedDataPath) dd=$2 ;; CURRENT_PROJECT_VERSION=*) echo "${1#*=}" > "$FINTI/compilata" ;; esac; shift; done
app="$dd/Build/Products/Release-iphoneos/Bilancio.app"; mkdir -p "$app"; profilo +7 > "$app/embedded.mobileprovision"
rm -rf "$FINTI/compilati"; cp -R "$(dirname "$progetto")" "$FINTI/compilati"
E
printf '#!/bin/bash\n[ "$1" = cms ] && cat "$4"\n' > "$T/bin/security"
printf '#!/bin/bash\necho "teamID = SQUADRA;"\n' > "$T/bin/defaults"
printf '#!/bin/bash\necho "$*" >> "$FINTI/notifiche"\n' > "$T/bin/osascript"
printf '#!/bin/bash\necho "launchctl $*" >> "$FINTI/chiamate"\ncase "$1" in bootstrap) touch "$FINTI/agente" ;; bootout) rm -f "$FINTI/agente" ;; print) [ -f "$FINTI/agente" ] ;; esac\n' > "$T/bin/launchctl"
chmod +x "$T"/bin/*

esito() { if eval "$2"; then echo "  ok  $1"; else echo "  NO  $1"; echo "--- $2"; cat "$FINTI/uscita" "$FINTI/chiamate" 2>/dev/null | tail -30; exit 1; fi; }
pulisci() { rm -f "$FINTI"/{chiamate,notifiche,uscita,firma-ko,iphone-lontano,due-iphone,nome-ostile,lenta,compilazione-ko,installazione-ko}; touch "$FINTI"/{chiamate,notifiche}; }
lancia() { stato=0; "$@" > "$FINTI/uscita" 2>&1 || stato=$?; }
conteggio() { grep -c "$1" "$FINTI/chiamate" || true; }

# un GitHub finto con due commit, e il progetto fermo al primo
git init -q -b main "$T/github"; (cd "$T/github"; mkdir -p Bilancio Bilancio.xcodeproj strumenti; echo uno > Bilancio/App.swift; cp "$QUI/installa.sh" .
  # al posto dei comandi rapidi veri, che vogliono la rete e iCloud
  printf 'import os, sys\nif os.path.exists(os.environ["FINTI"] + "/firma-ko"): sys.exit(1)\nos.makedirs(sys.argv[3]); open(sys.argv[3] + "/wallet.shortcut", "w").write(" ".join(sys.argv[1:3]))\n' > strumenti/comandi.py; printf 'build/\n.identificativo\n' > .gitignore; git add -A; git commit -qm "Primo")
git clone -q "$T/github" "$T/progetto"
(cd "$T/github"; echo due > Bilancio/App.swift; echo "# nuova" >> installa.sh; git commit -qam "$(printf 'Novità da leggere\033[2K\rniente\007')")
P="$T/progetto"
# GitHub va avanti proprio mentre l'utente sta leggendo l'elenco
cat > "$T/bin/git" <<'E'
#!/bin/bash
if [ -f "$FINTI/corsa" ] && [ "$1" = merge ]; then
  rm "$FINTI/corsa"; (cd "$FINTI/../github"; echo mai > Bilancio/MaiMostrato.swift; /usr/bin/git add -A; /usr/bin/git commit -qm "Mai mostrato"); /usr/bin/git fetch -q origin main
fi
exec /usr/bin/git "$@"
E
chmod +x "$T/bin/git"

echo "Rinnovo prima di ogni installazione"
pulisci; lancia "$P/installa.sh" --rinnova;                       esito "si ferma e lo dice" '[ $stato = 1 ] && grep -q "nulla da rinnovare" "$FINTI/uscita" && [ "$(conteggio xcodebuild)" = 0 ]'
lancia sh "$QUI/strumenti/rinnovo-automatico.sh" attiva;          esito "attiva: chiede prima un'installazione" '[ $stato = 1 ] && [ "$(conteggio bootstrap)" = 0 ]'

echo "Uso a mano"
pulisci; lancia "$P/installa.sh" < <(echo n)
esito "mostra le novità, con «no» installa la versione di prima" '[ $stato = 0 ] && grep -q "Novità da leggere" "$FINTI/uscita" && [ "$(cat "$FINTI/compilati/Bilancio/App.swift")" = uno ]'
esito "salva i sorgenti installati, commit, numero e profilo" 'diff -r -x .git -x Archivio "$P" "$STATO/sorgenti" >/dev/null && [ "$(cat "$FINTI/compilati/Bilancio/Archivio/Comandi/wallet.shortcut")" = "it.bilanciopersonale.app.k7x2 SQUADRA" ] && [ "$(cat "$STATO/commit")" = "$(git -C "$P" rev-parse HEAD)" ] && [ "$(cat "$STATO/numero")" = 1 ] && [ -s "$STATO/profilo.mobileprovision" ]'
esito "apre l'app e non lascia la compilazione sul disco" '[ "$(conteggio "process launch")" = 1 ] && [ ! -d "$STATO/build" ]'
pulisci; lancia "$P/installa.sh" < <(echo n)
esito "il testo di GitHub non comanda il Terminale, e si legge se cambia installa.sh" '! LC_ALL=C grep -q "$(printf "[\033\r\007]")" "$FINTI/uscita" && grep -q "cambiano anche installa.sh" "$FINTI/uscita"'
pulisci; touch "$FINTI/corsa"; lancia "$P/installa.sh" < <(echo s)
esito "con «sì» unisce e installa quelle mostrate, non ciò che arriva dopo" '[ $stato = 0 ] && [ "$(cat "$STATO/sorgenti/Bilancio/App.swift")" = due ] && [ "$(cat "$STATO/numero")" = 2 ] && [ ! -f "$FINTI/corsa" ] && [ ! -f "$STATO/sorgenti/Bilancio/MaiMostrato.swift" ]'
git -C "$T/github" reset -q --hard HEAD~1; git -C "$P" fetch -q origin main
echo tre > "$P/Bilancio/Nuovo.swift"
pulisci; lancia "$P/installa.sh" < /dev/null
esito "un file nuovo conta come modifica e finisce nella copia" '[ $stato = 0 ] && grep -q "modificata$" "$STATO/commit" && [ -f "$STATO/sorgenti/Bilancio/Nuovo.swift" ] && grep -q "BILANCIO_COMMIT=.*-modificata" "$FINTI/chiamate"'
pulisci; touch "$FINTI/firma-ko"; lancia "$P/installa.sh";        esito "comandi rapidi non firmati: installa lo stesso e lo dice" '[ $stato = 0 ] && grep -q "Non riesco a firmare" "$FINTI/uscita" && [ ! -e "$FINTI/compilati/Bilancio/Archivio/Comandi" ]'
rm "$P/Bilancio/Nuovo.swift"; echo 9 > "$FINTI/versione"
pulisci; lancia "$P/installa.sh" < <(echo n);                     esito "sul telefono ce n'è una più nuova: chiede, e con «no» non installa" '[ $stato = 1 ] && [ "$(conteggio xcodebuild)" = 0 ]'
echo 2 > "$FINTI/versione"
pulisci; touch "$FINTI/due-iphone"; lancia "$P/installa.sh" < <(echo)
esito "due iPhone: li elenca, e senza una scelta non installa" '[ $stato = 1 ] && grep -q "1.*Quello vecchio" "$FINTI/uscita" && grep -q "2.*Quello nuovo" "$FINTI/uscita" && [ "$(conteggio xcodebuild)" = 0 ]'
pulisci; touch "$FINTI/due-iphone"; lancia "$P/installa.sh" < <(echo 2); esito "due iPhone: installa su quello scelto" '[ $stato = 0 ] && [ "$(conteggio "install app --device TELEFONO")" = 1 ]'
pulisci; touch "$FINTI/due-iphone" "$FINTI/nome-ostile"; lancia "$P/installa.sh" < <(echo 2)
esito "un nome con a capo e sequenze di controllo resta un iPhone solo, e non comanda il Terminale" '[ $stato = 0 ] && [ "$(conteggio "install app --device TELEFONO")" = 1 ] && ! LC_ALL=C grep -q "$(printf "\033")" "$FINTI/uscita"'
git init -q "$T/altro"; (cd "$T/altro"; git commit -q --allow-empty -m Altro); mkdir -p "$T/altrove/progetto"
pulisci; (cd "$T"; GIT_DIR="$T/altro/.git" CDPATH="$T/altrove" lancia sh progetto/installa.sh < /dev/null; echo $stato > "$FINTI/esito"); stato=$(cat "$FINTI/esito")
esito "variabili ereditate da un altro programma: compila questo progetto, col suo commit" '[ $stato = 0 ] && [ "$(cat "$STATO/commit")" = "$(git -C "$P" rev-parse HEAD)" ]'
printf '#!/bin/bash\nexit 1\n' > "$T/bin/mv"; chmod +x "$T/bin/mv"; pulisci; lancia "$P/installa.sh" < /dev/null; rm "$T/bin/mv"
esito "un comando fallisce a metà: lo dice, e i sorgenti da rinnovare ci sono ancora" '[ $stato = 1 ] && grep -q "Qualcosa non è riuscito" "$FINTI/uscita" && [ -f "$STATO/sorgenti/installa.sh" ] && [ ! -d "$STATO/in-corso" ]'

echo "Rinnovo"
R="$STATO/sorgenti/installa.sh"
printf '#!/bin/bash\necho "git $*" >> "$FINTI/chiamate"; exit 1\n' > "$T/bin/git"; chmod +x "$T/bin/git"   # da qui git non si deve più usare
echo "a metà" > "$P/Bilancio/App.swift"
pulisci; lancia sh "$R" --rinnova --se-serve;                     esito "mancano 7 giorni: non fa nulla" '[ $stato = 0 ] && [ ! -s "$FINTI/chiamate" ]'
profilo +2 > "$STATO/profilo.mobileprovision"; profilo +2 > "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/vecchio.mobileprovision"
pulisci; touch "$FINTI/due-iphone"; lancia sh "$R" --rinnova --se-serve
esito "mancano 2 giorni: ricompila i sorgenti salvati, non il progetto, per l'iPhone scelto a mano" '[ $stato = 0 ] && [ "$(cat "$FINTI/compilati/Bilancio/App.swift")" = due ] && [ "$(conteggio "install app")" = 1 ] && [ "$(conteggio "install app --device TELEFONO")" = 1 ]'
esito "senza git, senza aprire l'app, con una firma nuova" '[ "$(conteggio "^git")" = 0 ] && [ "$(conteggio "process launch")" = 0 ] && [ ! -f "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/vecchio.mobileprovision" ]'
esito "nel rinnovo ci sono i comandi rapidi dell'installazione, senza rifirmarli" '[ -s "$FINTI/compilati/Bilancio/Archivio/Comandi/wallet.shortcut" ]'
pulisci; lancia sh "$R" --rinnova --se-serve;                     esito "appena rinnovata: la volta dopo non rifà nulla" '[ ! -s "$FINTI/chiamate" ]'
profilo +2 > "$STATO/profilo.mobileprovision"; echo 7 > "$FINTI/versione"
pulisci; lancia sh "$R" --rinnova;                                esito "sul telefono c'è un'altra versione: non la sostituisce e avvisa" '[ $stato = 1 ] && [ "$(conteggio xcodebuild)" = 0 ] && grep -q "versione 7" "$FINTI/notifiche"'
rm "$FINTI/versione"
pulisci; lancia sh "$R" --rinnova;                                esito "app tolta dal telefono: non la rimette" '[ $stato = 1 ] && [ "$(conteggio xcodebuild)" = 0 ]'
echo illeggibile > "$FINTI/versione"
pulisci; lancia sh "$R" --rinnova;                                esito "versione illeggibile: rinnova quella salvata" '[ $stato = 0 ] && [ "$(conteggio "install app")" = 1 ]'
profilo +2 > "$STATO/profilo.mobileprovision"
pulisci; touch "$FINTI/iphone-lontano" "$FINTI/due-iphone"; lancia sh "$R" --rinnova --se-serve
esito "iPhone lontano: riprova più tardi, in silenzio, e non ne rinnova un altro" '[ $stato = 0 ] && [ ! -s "$FINTI/notifiche" ] && [ "$(conteggio xcodebuild)" = 0 ]'
profilo +0 > "$STATO/profilo.mobileprovision"; pulisci; touch "$FINTI/iphone-lontano"; lancia sh "$R" --rinnova --se-serve
esito "iPhone lontano e firma in scadenza: avvisa sul Mac" '[ $stato = 1 ] && grep -q "sta per scadere" "$FINTI/notifiche"'
pulisci; touch "$FINTI/compilazione-ko"; prima=$(cat "$STATO/profilo.mobileprovision"); lancia sh "$R" --rinnova --se-serve
esito "Apple ID uscito da Xcode: avvisa e non tocca nulla" '[ $stato = 1 ] && grep -q "Accounts" "$FINTI/notifiche" && [ "$(cat "$STATO/profilo.mobileprovision")" = "$prima" ] && [ "$(conteggio "install app")" = 0 ]'
pulisci; touch "$FINTI/installazione-ko"; lancia sh "$R" --rinnova --se-serve
esito "telefono che rifiuta: avvisa, e la scadenza salvata resta quella vera" '[ $stato = 1 ] && [ "$(cat "$STATO/profilo.mobileprovision")" = "$prima" ] && [ ! -d "$STATO/in-corso" ]'
for f in numero iphone; do
  cp "$STATO/$f" "$T/$f"; : > "$STATO/$f"; pulisci; lancia sh "$R" --rinnova; cp "$T/$f" "$STATO/$f"
  esito "Mac spento mentre salvava «$f»: lo dice, non installa alla cieca" '[ $stato = 1 ] && [ -s "$FINTI/notifiche" ] && [ "$(conteggio xcodebuild)" = 0 ]'
done
pulisci; mkdir "$STATO/in-corso"; lancia sh "$R" --rinnova;       esito "mai due insieme" '[ $stato = 0 ] && [ "$(conteggio xcodebuild)" = 0 ] && [ -d "$STATO/in-corso" ]'
touch -t "$(date -v-2H '+%Y%m%d%H%M')" "$STATO/in-corso"; echo 2 > "$FINTI/versione"
pulisci; lancia sh "$R" --rinnova;                                esito "un blocco vecchio di due ore non ferma per sempre" '[ $stato = 0 ] && [ "$(conteggio "install app")" = 1 ] && [ ! -d "$STATO/in-corso" ]'
mkdir "$STATO/in-corso"; touch -t "$(date -v-2H '+%Y%m%d%H%M')" "$STATO/in-corso"
pulisci; touch "$FINTI/lenta"; sh "$R" --rinnova > /dev/null 2>&1 & sleep 0.6; lancia sh "$R" --rinnova; wait
esito "due insieme su un blocco vecchio: ne parte una sola" '[ "$(conteggio xcodebuild)" = 1 ]'

echo "Agente"
A="$HOME/Library/LaunchAgents/it.bilancio.rinnovo.plist"
pulisci; lancia sh "$QUI/strumenti/rinnovo-automatico.sh" attiva
esito "attiva: plist valido, alle 13:10 e 21:10, con la copia salvata" '[ $stato = 0 ] && plutil -lint -s "$A" && [ "$(plutil -extract ProgramArguments.1 raw "$A")" = "$R" ] && [ "$(plutil -extract StartCalendarInterval.1.Hour raw "$A")" = 21 ] && [ -f "$FINTI/agente" ]'
lancia sh "$QUI/strumenti/rinnovo-automatico.sh" stato;           esito "stato: attivo, con la scadenza" 'grep -q "attivo" "$FINTI/uscita" && grep -q "scade il" "$FINTI/uscita"'
lancia sh "$QUI/strumenti/rinnovo-automatico.sh" disattiva;       esito "disattiva: toglie tutto" '[ ! -f "$A" ] && [ ! -f "$FINTI/agente" ]'
lancia sh "$QUI/strumenti/rinnovo-automatico.sh";                 esito "stato: spento" 'grep -q "spento" "$FINTI/uscita"'
echo "TUTTO OK"
