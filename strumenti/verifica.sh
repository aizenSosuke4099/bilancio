#!/bin/bash
# Prova la logica dell'app sul Mac, senza simulatore: compila i file che non disegnano schermate insieme a
# strumenti/verifica.swift ed esegue tutte le `autoverifica()`. Uso: strumenti/verifica.sh
# Vite inventate a caso, con tutte le azioni dell'utente: strumenti/verifica.sh -caos 1-300 (vedi strumenti/ProvaCaos.swift)
# Una vita intera, passo per passo: strumenti/verifica.sh -vita <cartella>   (SOLO_PROVA=1 non ricompila)
# OTTIMIZZA=1 prova il codice com'è sull'iPhone: installa.sh compila ottimizzato, e certi sbagli si vedono solo lì. Prima di installare va lanciata.
set -euo pipefail
cd "$(dirname "$0")/.."
# le preferenze non stanno nella casa finta creata più sotto: quelle di una prova interrotta falserebbero la prossima
defaults delete verifica >/dev/null 2>&1 || true
export CFLOG_FORCE_DISABLE_STDERR=YES   # PDFKit scrive una riga per ogni pagina che legge
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
uscita="${VERIFICA_CARTELLA:-build/verifica}"
mkdir -p "$uscita"; uscita=$(cd "$uscita" && pwd)
# tutta la rete passa da `URLSession.senzaTracce`: ciò che usa la sessione condivisa scrive su disco cosa si è chiesto
if grep -rnE 'AsyncImage\(|URLSession\.shared' Bilancio --include='*.swift'; then echo "NO: qui si usa la sessione di rete condivisa"; exit 1; fi
# le schermate (SwiftUI con UIKit) si provano nel simulatore; qui solo dati e calcoli
file=$(grep -LE '^import (UIKit|VisionKit|PhotosUI|WebKit)|: (some )?View( \{|$)|: View \{|@main' -r Bilancio --include='*.swift')
if [ -z "${SOLO_PROVA:-}" ]; then
  livello=-Onone; [ -z "${OTTIMIZZA:-}" ] || livello="-O -assert-config Debug"   # ottimizzato, ma i controlli delle prove restano
  xcrun --sdk macosx swiftc -swift-version 5 -default-isolation MainActor -D DEBUG $livello -wmo -num-threads 8 -suppress-warnings \
    -target arm64-apple-macos26.0 -o "$uscita/verifica" $file strumenti/*.swift
fi
# una casa finta: le prove creano, rovinano e cancellano database e copie. Le preferenze invece stanno in quella vera, sotto il nome del
# programma: uno per cartella e per prova, vuotato prima e dopo, se no due prove insieme si cambiano i valori a vicenda
casa=$(mktemp -d); nome="verifica-$(basename "$PWD")${1:-}"
trap 'rm -rf "$casa" "$uscita/$nome"; defaults delete "$nome" >/dev/null 2>&1 || true' EXIT
defaults delete "$nome" >/dev/null 2>&1 || true
ln -f "$uscita/verifica" "$uscita/$nome"
# un orologio finto fa credere all'app di essere al giorno di ogni passo (ProvaVita, ProvaCaos)
[ -n "${SOLO_PROVA:-}" ] && [ -f "$uscita/orologio.dylib" ] || clang -dynamiclib -o "$uscita/orologio.dylib" strumenti/orologio.c
export DYLD_INSERT_LIBRARIES="$uscita/orologio.dylib"
CFFIXED_USER_HOME="$casa" BILANCIO_ARCHIVIO="${BILANCIO_ARCHIVIO:-$PWD/Bilancio/Archivio}" "$uscita/$nome" "$@"
