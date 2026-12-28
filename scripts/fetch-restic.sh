#!/bin/bash
# Downloads the pinned official restic binaries, checks them against the SHA-256 values
# below, and combines them into one universal binary: vendor/restic/restic
#
# If that binary is there already, it is checked again, so that a replaced or damaged one is noticed.
# How to get the values for a new version is described in CONTRIBUTING.md.
set -euo pipefail

VERSION=0.20.0
sha256_of() {
  case $1 in
    # The downloads, from restic's signed SHA256SUMS file.
    arm64.bz2) echo 0962c515acd9fb6937a658e9d8505200f72a6a0c6a2d334c0290b8002377dfb7 ;;
    amd64.bz2) echo 21f0070ef2bc6f3da2e33c070628e3e026e5237ba5fcddb1f9e0e8cabdd809d5 ;;
    # The same files, unpacked. Computed from the downloads.
    arm64) echo 9263cc41641f056b32a09ac133974bed8359d3310d2f42f9e9e46b19760d80bf ;;
    amd64) echo cfa2b8cba3f554fcb70c216fcd2fd39fe62dfbd3927f8daa1cea816f8e3202ed ;;
  esac
}
matches() {  # matches <name above> <file>
  echo "$(sha256_of "$1")  $2" | shasum -a 256 -c - >/dev/null 2>&1
}

cd "$(dirname "$0")/.."
OUT=vendor/restic
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

is_intact() {  # is_intact <universal binary>: contains exactly the two official ones
  [ -x "$1" ] && [ "$(lipo -archs "$1" 2>/dev/null)" = "x86_64 arm64" ] \
    && lipo "$1" -thin arm64 -output "$TMP/check-arm64" && matches arm64 "$TMP/check-arm64" \
    && lipo "$1" -thin x86_64 -output "$TMP/check-amd64" && matches amd64 "$TMP/check-amd64"
}

if is_intact "$OUT/restic"; then exit 0; fi

for arch in arm64 amd64; do
  file="restic_${VERSION}_darwin_${arch}.bz2"
  curl -fsSL --retry 3 -o "$TMP/$arch.bz2" \
    "https://github.com/restic/restic/releases/download/v$VERSION/$file"
  matches "$arch.bz2" "$TMP/$arch.bz2" \
    || { echo "error: checksum mismatch for $file" >&2; exit 1; }
  bunzip2 "$TMP/$arch.bz2"
done
mkdir -p "$OUT"
lipo -create "$TMP/amd64" "$TMP/arm64" -output "$TMP/restic"
chmod 755 "$TMP/restic"
is_intact "$TMP/restic" || { echo "error: the combined binary is not as expected" >&2; exit 1; }
mv "$TMP/restic" "$OUT/restic"
echo "restic $VERSION -> $OUT/restic"
