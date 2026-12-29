#!/bin/bash
# Fotografa le schermate sul Mac, senza simulatore. Uso:
#   strumenti/fotografa.sh <cartella delle immagini> tab0,tab1,previsione,"spese:Ristoranti e bar"
# Variabili: SCURO=1, CARATTERE=grande, ALTEZZA=1600 (schermata lunga), ATTESA=3 (secondi per schermata), LINGUA=en,
#            VUOTO=1 (app appena installata), SOLO_FOTO=1 (non ricompila), LARGHEZZA=250 (finestra stretta),
#            ARGOMENTI="-anno YES" (argomenti di avvio dell'app), FISCO=completo|debito|insieme|sbagliata (dati per il 730)
#            GIORNO=2027-01-01 (che giorno è), ROTTO=scaduta,copia,prezzi (cosa non funziona: vedi strumenti/fotografa/DatiRotti.swift)
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
app=build/fotografa/Fotografo.app/Contents
mkdir -p "$app/MacOS" "$app/Resources" "$1"
sdk=$(xcrun --sdk macosx --show-sdk-path)
if [ -z "${SOLO_FOTO:-}" ]; then
  xcrun swiftc -swift-version 5 -default-isolation MainActor -D DEBUG -D FOTOGRAFO -Onone -suppress-warnings -target arm64-apple-ios26.0-macabi -sdk "$sdk" \
    -Fsystem "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/lib/swift" -L "$sdk/System/iOSSupport/usr/lib/swift" \
    -o "$app/MacOS/Fotografo" $(find Bilancio strumenti/fotografa -name '*.swift')
  cp Bilancio/Archivio/*.txt Bilancio/Archivio/*.json "$app/Resources/"
  for c in Bilancio/*.xcstrings; do xcrun xcstringstool compile "$c" --output-directory "$app/Resources" >/dev/null; done
  # il colore d'accento del progetto, chiaro e scuro
  xcrun actool Bilancio/Assets.xcassets --compile "$app/Resources" --platform macosx --target-device mac --minimum-deployment-target 26.0 \
    --accent-color AccentColor --output-partial-info-plist build/fotografa/accento.plist >/dev/null
  cat > "$app/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>it.bilanciopersonale.fotografo.$(basename "$PWD")</string><key>CFBundleExecutable</key><string>Fotografo</string><key>CFBundleName</key><string>Fotografo</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>1</string><key>CFBundleVersion</key><string>1</string><key>LSMinimumSystemVersion</key><string>26.0</string>
<key>CFBundleDevelopmentRegion</key><string>it</string><key>CFBundleLocalizations</key><array><string>it</string><string>en</string></array><key>UIDeviceFamily</key><array><integer>2</integer></array><key>LSUIElement</key><true/><key>NSAccentColorName</key><string>AccentColor</string>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict></dict></plist>
P
  xcrun clang -dynamiclib -target arm64-apple-ios26.0-macabi -isysroot "$sdk" -o build/fotografa/orologio.dylib strumenti/fotografa/orologio.c
  codesign -s - -f --deep "${app%/Contents}" 2>/dev/null
fi
[ -z "${GIORNO:-}" ] || export DYLD_INSERT_LIBRARIES="$PWD/build/fotografa/orologio.dylib"
dati=$(mktemp -d); trap 'rm -rf "$dati"' EXIT
USCITA="$(cd "$1" && pwd)" SCHERMATE="$2" CFFIXED_USER_HOME="$dati" "$app/MacOS/Fotografo" -AppleLanguages "(${LINGUA:-it})" ${ARGOMENTI:-} 2>/dev/null | grep -E "schermata" || true
