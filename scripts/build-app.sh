#!/bin/bash
# Builds build/Backfetch.app
#
# VERSION is the version of a release, such as 1.2.3. Without one, the app calls itself a development version.
# ARCHS lists the kinds of processors, such as "arm64 x86_64". Without it, the app is for the one in this Mac.
# SIGN_ID names the certificate to sign it with. Without one, the signature is only valid on this Mac, and
# macOS takes every build for another app: folder permissions and the keys are gone after each.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=${VERSION:-}
if [[ -n $VERSION && ! $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: '$VERSION' is not a version such as 1.2.3" >&2
  exit 1
fi
build=(-c release --product Backfetch -Xswiftc -warnings-as-errors)
for arch in ${ARCHS:-}; do build+=(--arch "$arch"); done

scripts/fetch-restic.sh
scripts/restic-licences.py --check
swift build "${build[@]}"
BIN=$(swift build "${build[@]}" --show-bin-path)

mkdir -p build
TMP=$(mktemp -d build/.app-XXXXXX)
trap 'rm -rf "$TMP"' EXIT
APP=$TMP/Backfetch.app
mkdir -p "$APP/Contents/"{MacOS,Helpers,Resources/Licences,Resources/Fonts}
cp packaging/Info.plist "$APP/Contents/"
if [ -n "$VERSION" ]; then
  plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
fi
cp "$BIN/Backfetch" "$APP/Contents/MacOS/"
cp vendor/restic/restic "$APP/Contents/Helpers/"
cp packaging/backfetch art/AppIcon.icns "$APP/Contents/Resources/"
cp packaging/fonts/*.ttf "$APP/Contents/Resources/Fonts/"
cp packaging/fonts/*-OFL.txt "$APP/Contents/Resources/Licences/"
cp LICENSE "$APP/Contents/Resources/Licences/Backfetch.txt"
cp packaging/restic-LICENSE.txt "$APP/Contents/Resources/Licences/restic.txt"
cp packaging/restic-libraries.txt "$APP/Contents/Resources/Licences/"
cp .build/checkouts/swift-argument-parser/LICENSE.txt \
  "$APP/Contents/Resources/Licences/swift-argument-parser.txt"

# With it, another program could make Backfetch use a password that everybody knows.
if grep -q BACKFETCH_TEST "$APP/Contents/MacOS/Backfetch"; then
  echo "error: this build contains the code for tests" >&2
  exit 1
fi

plutil -lint -s "$APP/Contents/Info.plist"
scripts/sign-app.sh "$APP"

rm -rf build/Backfetch.app
mv "$APP" build/
echo "build/Backfetch.app"
