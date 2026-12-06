#!/bin/bash
# Crea build/TranslateIt-<versione>.zip e .dmg (firma ad-hoc, non notarizzata).
set -euo pipefail
cd "$(dirname "$0")"
./build_app.sh >/dev/null
V=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
rm -f "build/TranslateIt-$V.zip" "build/TranslateIt-$V.dmg"
ditto -c -k --keepParent build/TranslateIt.app "build/TranslateIt-$V.zip"
STAGE=$(mktemp -d); cp -R build/TranslateIt.app "$STAGE/"; ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "TranslateIt" -srcfolder "$STAGE" -format UDZO "build/TranslateIt-$V.dmg"
rm -rf "$STAGE"
ls -la build/TranslateIt-$V.*
