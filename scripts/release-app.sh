#!/bin/bash
# Makes a built app ready for a release: signs it with the Developer ID, has Apple notarise it, and packs it.
#
#   scripts/release-app.sh <app> <version>  ->  build/release/Backfetch-<version>.zip and its .sha256
#
# Only for .github/workflows/release.yml. The secrets are described in docs/release-checklist.md.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=$1
VERSION=$2
OUT=build/release
ZIP=Backfetch-$VERSION.zip

fail() { echo "::error::$1"; exit 1; }  # GitHub shows it at the top of the run.

[ "${GITHUB_ACTIONS:-}" = true ] || fail "this changes the list of keychains, so it only runs on GitHub"
for name in SIGNING_CERTIFICATE SIGNING_CERTIFICATE_PASSWORD NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER; do
  [ -n "${!name:-}" ] || fail "the secret $name is missing, so nothing was signed and there is no draft. \
See docs/release-checklist.md"
done

[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" = "$VERSION" ] \
  || fail "the app does not have the version $VERSION"
for program in MacOS/Backfetch Helpers/restic; do
  [ "$(lipo -archs "$APP/Contents/$program")" = "x86_64 arm64" ] || fail "$program lacks a kind of processor"
done

TMP=$(mktemp -d)  # Only this user can open it.
KEYCHAIN=$TMP/signing.keychain-db
cleanup() {
  security delete-keychain "$KEYCHAIN" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

# `security` reads its commands from the input here, because arguments are visible to other programs. It does
# not report errors then. If something fails, no certificate is found below.
printf '%s' "$SIGNING_CERTIFICATE" | base64 --decode > "$TMP/certificate.p12" \
  || fail "SIGNING_CERTIFICATE is not base64"
password=$(openssl rand -hex 24)
security -i <<END
create-keychain -p "$password" "$KEYCHAIN"
set-keychain-settings -lut 7200 "$KEYCHAIN"
unlock-keychain -p "$password" "$KEYCHAIN"
import "$TMP/certificate.p12" -k "$KEYCHAIN" -f pkcs12 -P "$SIGNING_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$KEYCHAIN"
END
security list-keychains -d user -s "$KEYCHAIN"
SIGN_ID=$(security find-identity -v -p codesigning "$KEYCHAIN" \
  | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p')
[ -n "$SIGN_ID" ] || fail "SIGNING_CERTIFICATE has no valid \"Developer ID Application\" certificate with its key, \
or the password is wrong"
SIGN_ID=$SIGN_ID scripts/sign-app.sh "$APP"

printf '%s\n' "$NOTARY_KEY" > "$TMP/notary.p8"
notary=(--key "$TMP/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
ditto -c -k --keepParent "$APP" "$TMP/upload.zip"
xcrun notarytool submit "$TMP/upload.zip" "${notary[@]}" --wait --timeout 1h \
  --output-format json > "$TMP/answer.json" || true
cat "$TMP/answer.json"
# Its exit code does not say whether Apple has accepted the app.
if [ "$(plutil -extract status raw "$TMP/answer.json" 2>/dev/null)" != Accepted ]; then
  id=$(plutil -extract id raw "$TMP/answer.json" 2>/dev/null) \
    && xcrun notarytool log "$id" "${notary[@]}" || true
  fail "Apple has not accepted the app"
fi
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
codesign --verify --strict --deep "$APP"
spctl --assess --type execute --verbose=2 "$APP" || fail "macOS would not open this app"
[ -z "$(find "$APP" ! -perm -a=r)" ] || fail "other users of a Mac could not read all files of this app"

rm -rf "$OUT"
mkdir -p "$OUT"
ditto -c -k --keepParent "$APP" "$OUT/$ZIP"
(cd "$OUT" && shasum -a 256 "$ZIP" | tee "$ZIP.sha256")
