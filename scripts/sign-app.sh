#!/bin/bash
# Signs an app with the hardened runtime: scripts/sign-app.sh <app>
#
# SIGN_ID names the certificate. Without one, the signature is only valid on this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=$1
SIGN_ID=${SIGN_ID:--}

case $SIGN_ID in
  "Developer ID "*) time=--timestamp ;; # Apple only notarises signatures with its own time stamp.
  *) time=--timestamp=none ;;
esac
# From the inside out, because the signature of the app covers that of restic.
codesign --force --sign "$SIGN_ID" --options runtime "$time" \
  --identifier app.backfetch.restic "$APP/Contents/Helpers/restic"
codesign --force --sign "$SIGN_ID" --options runtime "$time" \
  --entitlements packaging/Backfetch.entitlements "$APP"
codesign --verify --strict --deep "$APP"
