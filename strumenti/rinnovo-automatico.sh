#!/bin/sh
# La firma dell'app dura 7 giorni: con questo il Mac la rinnova da solo, via Wi-Fi.
#   strumenti/rinnovo-automatico.sh attiva | disattiva | stato
#
# Alle 13:10 e alle 21:10 (o al risveglio, se il Mac dormiva), solo quando mancano meno di 3 giorni. Lancia l'installa.sh salvato con i
# sorgenti dell'ultima installazione: mai quello del progetto, che può essere a metà di una modifica, e mai codice scaricato.
set -eu
STATO="${BILANCIO_STATO:-$HOME/Library/Application Support/Bilancio-rinnovo}"
NOME=it.bilancio.rinnovo
AGENTE="$HOME/Library/LaunchAgents/$NOME.plist"
SESSIONE="gui/$(id -u)"

case "${1:-stato}" in
attiva)
  [ -f "$STATO/sorgenti/installa.sh" ] || { echo "Prima installa l'app una volta con ./installa.sh: serve la copia da rinnovare."; exit 1; }
  mkdir -p "$(dirname "$AGENTE")"
  cat > "$AGENTE" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$NOME</string>
	<key>ProgramArguments</key><array><string>/bin/sh</string><string>$STATO/sorgenti/installa.sh</string><string>--rinnova</string><string>--se-serve</string></array>
	<key>StartCalendarInterval</key>
	<array>
		<dict><key>Hour</key><integer>13</integer><key>Minute</key><integer>10</integer></dict>
		<dict><key>Hour</key><integer>21</integer><key>Minute</key><integer>10</integer></dict>
	</array>
	<!-- nella sessione dell'utente: il Portachiavi con il certificato è aperto e le notifiche si vedono -->
	<key>LimitLoadToSessionType</key><string>Aqua</string>
	<key>ProcessType</key><string>Background</string>
	<key>StandardOutPath</key><string>$STATO/ultima-esecuzione.txt</string>
	<key>StandardErrorPath</key><string>$STATO/ultima-esecuzione.txt</string>
</dict>
</plist>
P
  plutil -lint -s "$AGENTE"
  launchctl bootout "$SESSIONE/$NOME" 2>/dev/null || true
  launchctl bootstrap "$SESSIONE" "$AGENTE"
  echo "Attivo. La prima volta provalo adesso, con l'iPhone sbloccato vicino: il Mac può chiedere il permesso di usare il certificato (scegli «Consenti sempre»)."
  echo "  sh \"$STATO/sorgenti/installa.sh\" --rinnova"
  ;;
disattiva)
  launchctl bootout "$SESSIONE/$NOME" 2>/dev/null || true
  rm -f "$AGENTE"
  echo "Spento: ogni 7 giorni va lanciato installa.sh a mano."
  ;;
stato)
  if launchctl print "$SESSIONE/$NOME" >/dev/null 2>&1; then echo "Rinnovo automatico: attivo."; else echo "Rinnovo automatico: spento."; fi
  scade=$(security cms -D -i "$STATO/profilo.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null) || scade=
  [ -n "$scade" ] && echo "La firma installata scade il $(date -j -f '%Y-%m-%dT%H:%M:%S%z' "${scade%Z}+0000" '+%d/%m/%Y alle %H:%M')." || echo "Nessuna installazione registrata su questo Mac."
  [ ! -f "$STATO/registro.txt" ] || { echo "Ultime righe del registro:"; tail -5 "$STATO/registro.txt"; }
  ;;
*) echo "Uso: strumenti/rinnovo-automatico.sh attiva | disattiva | stato" >&2; exit 2 ;;
esac
