#!/bin/bash
# Compila e impacchetta build/TranslateIt.app (firma ad-hoc).
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/TranslateIt.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp .build/release/TranslateIt "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"
echo "$APP"
