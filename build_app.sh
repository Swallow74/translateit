#!/bin/bash
# Compila e impacchetta build/TranslateIt.app. Firma Developer ID se presente nel portachiavi
# (il permesso Accessibilità sopravvive alle ricompilazioni e agli aggiornamenti), altrimenti ad-hoc.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/TranslateIt.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/TranslateIt "$APP/Contents/MacOS/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Info.plist "$APP/Contents/"
ID=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')
if [ -n "$ID" ]; then codesign --force --options runtime ${TIMESTAMP:---timestamp=none} --sign "$ID" "$APP"
else codesign --force --sign - "$APP"; fi
echo "$APP"
