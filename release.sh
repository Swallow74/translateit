#!/bin/bash
# Crea build/TranslateIt-<versione>.zip e .dmg firmati Developer ID, notarizzati e con ticket allegato.
# Credenziali una tantum: xcrun notarytool store-credentials dev-notary --apple-id … --team-id …
# Non pubblica: stampa il comando gh da eseguire.
set -euo pipefail
cd "$(dirname "$0")"
PROFILE="${NOTARY_PROFILE:-dev-notary}"
APP=build/TranslateIt.app
V=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
ZIP="build/TranslateIt-$V.zip"; DMG="build/TranslateIt-$V.dmg"
TIMESTAMP=--timestamp ./build_app.sh
"$APP/Contents/MacOS/TranslateIt" --selftest
# Senza Developer ID l'aggiornamento in-app rifiuterebbe lo zip: meglio fermarsi qui.
SIGN=$(codesign -dv "$APP" 2>&1)
[[ $SIGN == *TeamIdentifier=* && $SIGN != *"TeamIdentifier=not set"* ]] || { echo "Firma Developer ID mancante"; exit 1; }
rm -f "$ZIP" "$DMG"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
STAGE=$(mktemp -d); ditto "$APP" "$STAGE/TranslateIt.app"; ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "TranslateIt" -srcfolder "$STAGE" -format UDZO "$DMG"
rm -rf "$STAGE"
echo "Pronti: $ZIP $DMG"
echo "gh release create v$V $ZIP $DMG --repo Swallow74/translateit --title \"TranslateIt $V\" --notes \"…\""
