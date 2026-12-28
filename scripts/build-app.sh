#!/bin/bash
# Builds build/Backfetch.app, for the kind of processor that this Mac has.
#
# SIGN_ID names the certificate to sign it with. Without one, the signature is only valid on this Mac, and
# macOS takes every build for another app: folder permissions and the keys are gone after each.
set -euo pipefail
cd "$(dirname "$0")/.."
SIGN_ID=${SIGN_ID:--}

scripts/fetch-restic.sh
swift build -c release --product Backfetch -Xswiftc -warnings-as-errors
BIN=$(swift build -c release --show-bin-path)

mkdir -p build
TMP=$(mktemp -d build/.app-XXXXXX)
trap 'rm -rf "$TMP"' EXIT
APP=$TMP/Backfetch.app
mkdir -p "$APP/Contents/"{MacOS,Helpers,Resources/Licences}
cp packaging/Info.plist "$APP/Contents/"
cp "$BIN/Backfetch" "$APP/Contents/MacOS/"
cp vendor/restic/restic "$APP/Contents/Helpers/"
cp packaging/backfetch art/AppIcon.icns "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/Licences/Backfetch.txt"
cp packaging/restic-LICENSE.txt "$APP/Contents/Resources/Licences/restic.txt"
cp .build/checkouts/swift-argument-parser/LICENSE.txt \
  "$APP/Contents/Resources/Licences/swift-argument-parser.txt"

# With it, another program could make Backfetch use a password that everybody knows.
if grep -q BACKFETCH_TEST "$APP/Contents/MacOS/Backfetch"; then
  echo "error: this build contains the code for tests" >&2
  exit 1
fi

plutil -lint -s "$APP/Contents/Info.plist"
# From the inside out, because the signature of the app covers that of restic.
codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none \
  --identifier app.backfetch.restic "$APP/Contents/Helpers/restic"
codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none \
  --entitlements packaging/Backfetch.entitlements "$APP"
codesign --verify --strict --deep "$APP"

rm -rf build/Backfetch.app
mv "$APP" build/
echo "build/Backfetch.app"
