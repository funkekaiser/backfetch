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

# Backfetch only gives the keys to a restic that is signed like itself (ResticSignature.swift). A mistake here would show
# only when a backup fails, or not at all.
ours='identifier "app.backfetch.restic"'
if [ "$SIGN_ID" != - ]; then
  own=$(codesign --display --requirements - "$APP" 2>/dev/null | sed -n 's/^designated => //p')
  ours=$(sed -E "s/identifier \"app\.backfetch\.[^\"]*\"/$ours/" <<<"$own")
  if [ "$ours" = "$own" ]; then
    echo "error: macOS does not recognise this app by a name app.backfetch.… and its certificate: $own" >&2
    exit 1
  fi
fi
if ! codesign --verify --strict -R="$ours" "$APP/Contents/Helpers/restic"; then
  echo "error: restic is not signed as Backfetch expects it: $ours" >&2
  exit 1
fi
