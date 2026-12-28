#!/bin/bash
# Phase 1 proof: does restic back up iCloud-only ("dataless") files correctly from launchd?
# Uses only generated files in ~/Documents/Backfetch Test/ and scratch repos in a temp folder.
# Prints PASS, FAIL or NOT TESTED per case, and removes its test files, repos and jobs, also on
# failure. The helper in build/spike and its macOS permission stay, for the next run.
# KEEP_LOGS=<new folder> keeps restic's output for inspection.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
ROOT=$PWD
RESTIC=$ROOT/vendor/restic/restic
HELPER=$ROOT/build/spike/spike-helper
BASE="$HOME/Documents/Backfetch Test"
LABEL=dev.backfetch.spike.$$
DOMAIN=gui/$(id -u)
JOB_TIMEOUT=90      # seconds; a backup that takes longer counts as hung
UPLOAD_TIMEOUT=180  # seconds for iCloud to upload the test files

bash scripts/fetch-restic.sh || exit 2
if [ ! -x "$HELPER" ]; then  # not rebuilt when present: that would lose its permission
  mkdir -p "$(dirname "$HELPER")"
  clang -Wall -Wextra -O2 -DRESTIC="\"$RESTIC\"" spike/helper.c -o "$HELPER" || exit 2
  codesign -f -s - --identifier dev.backfetch.spike-helper "$HELPER" 2>/dev/null || exit 2
fi

W=$(mktemp -d) || exit 2
BASE_CREATED=0; [ -d "$BASE" ] || { mkdir "$BASE" && BASE_CREATED=1; } || exit 2
T=$(mktemp -d "$BASE/run-XXXXXX") || exit 2
mkdir "$W/jobs" "$W/sum" "$W/results"
export RESTIC_PASSWORD=throwaway-test-password RESTIC_CACHE_DIR="$W/cache"

cleanup() {
  trap - EXIT INT TERM
  local p
  for p in "$W"/jobs/*.plist; do
    [ -e "$p" ] && launchctl bootout "$DOMAIN/$LABEL.$(basename "$p" .plist)" 2>/dev/null
  done
  [ -n "${KEEP_LOGS:-}" ] && mkdir -p "$KEEP_LOGS" && cp "$W"/jobs/* "$KEEP_LOGS"/
  rm -rf "$T" "$W"
  [ "$BASE_CREATED" = 1 ] && rmdir "$BASE" 2>/dev/null
  echo "Done with testing? Then remove the permission of spike-helper in System Settings >"
  echo "Privacy & Security > Files & Folders."
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# --- helpers -----------------------------------------------------------------
xml() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
mk() {  # mk <relative path> [size]: random file, checksum remembered
  mkdir -p "$(dirname "$T/$1")"
  head -c "${2:-200000}" /dev/urandom > "$T/$1"
  local s="$W/sum/$1"; mkdir -p "$(dirname "$s")"
  shasum -a 256 < "$T/$1" > "$s"
}
dataless() { case "$(stat -f %Sf "$1")" in *dataless*) return 0;; esac; return 1; }
# Evicting removes the local copy of a file; the file itself stays in iCloud.
evict() {  # waits for the upload; checks the flag, because brctl can claim success
  local end=$((SECONDS + UPLOAD_TIMEOUT))
  while [ $SECONDS -lt $end ]; do
    brctl evict "$1" >/dev/null 2>&1
    dataless "$1" && return 0
    sleep 1
  done
  return 1
}
# job <name> <policy: none|off|on> <plist key: -|true|false> <restic args...>
# Runs the helper from launchd. Leaves jobs/<name>.{out,err,exit}; exit is "hung" on timeout.
job() {
  local name=$1 policy=$2 key=$3 a p; shift 3
  p="$W/jobs/$name.plist"
  {
    echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
    echo "<key>Label</key><string>$LABEL.$name</string><key>ProgramArguments</key><array>"
    for a in "$HELPER" "$policy" "$@"; do echo "<string>$(xml "$a")</string>"; done
    echo "</array><key>EnvironmentVariables</key><dict>"
    echo "<key>RESTIC_PASSWORD</key><string>$RESTIC_PASSWORD</string>"
    echo "<key>RESTIC_CACHE_DIR</key><string>$(xml "$RESTIC_CACHE_DIR")</string></dict>"
    [ "$key" = - ] || echo "<key>MaterializeDatalessFiles</key><$key/>"
    echo "<key>RunAtLoad</key><true/>"
    echo "<key>StandardOutPath</key><string>$(xml "$W/jobs/$name.out")</string>"
    echo "<key>StandardErrorPath</key><string>$(xml "$W/jobs/$name.err")</string></dict></plist>"
  } > "$p"
  local end=$((SECONDS + JOB_TIMEOUT)) code=""
  if ! launchctl bootstrap "$DOMAIN" "$p" 2>"$W/jobs/$name.boot"; then
    echo "not started" > "$W/jobs/$name.exit"; return
  fi
  while [ $SECONDS -lt $end ]; do
    code=$(launchctl print "$DOMAIN/$LABEL.$name" 2>/dev/null \
      | sed -n 's/^[[:space:]]*last exit code = \([0-9][0-9]*\).*/\1/p' | head -1)
    [ -n "$code" ] && break
    sleep 0.3
  done
  launchctl bootout "$DOMAIN/$LABEL.$name" 2>/dev/null
  echo "${code:-hung}" > "$W/jobs/$name.exit"
}
# backup <name> <repo> <policy> <plist key> <args...>
backup() {
  local name=$1 repo=$2 policy=$3 key=$4; shift 4
  job "$name" "$policy" "$key" -r "$W/repo-$repo" backup --json -vv --ignore-ctime \
    --host spike --tag backfetch --group-by host,tags "$@"
}
code() { cat "$W/jobs/$1.exit"; }
snap() { jq -rs 'map(select(.message_type=="summary"))[-1].snapshot_id // empty' "$W/jobs/$1.out"; }
action() {  # action <job> <relative path>: new, modified or unchanged, from the JSON output
  jq -rs --arg p "$T/$2" \
    'map(select(.message_type=="verbose_status" and .item==$p))[-1].action // "not listed"' "$W/jobs/$1.out"
}
names_error() {  # is the file named in a JSON error message?
  cat "$W/jobs/$1.out" "$W/jobs/$1.err" | jq -Rse --arg p "$T/$2" \
    '[split("\n")[] | fromjson? | select(.message_type=="error" and .item==$p)] | length > 0' >/dev/null
}
matches() {  # matches <job> <repo> <relative path>: content in that job's snapshot is right
  local id; id=$(snap "$1"); [ -n "$id" ] || return 1
  [ "$("$RESTIC" -q -r "$W/repo-$2" dump "$id" "$T/$3" 2>/dev/null | shasum -a 256)" = "$(cat "$W/sum/$3")" ]
}
missing_from() {  # missing_from <job> <repo> <relative path>: fails if the listing itself fails
  local id list; id=$(snap "$1"); [ -n "$id" ] || return 1
  list=$("$RESTIC" -q -r "$W/repo-$2" ls "$id" 2>/dev/null) || return 1
  ! grep -Fxq "$T/$3" <<< "$list"
}
expect() {  # expect <description> <command...>: collects failed checks in $bad
  local d=$1; shift
  "$@" || bad="$bad; NOT: $d"
}
is() { [ "$1" = "$2" ]; }
isnt() { ! "$@"; }
result() {  # result <sort key> <title>
  if [ -z "$bad" ]; then echo "PASS        $2"; else echo "FAIL        $2 ($(echo "$bad" | cut -c3-))"; fi \
    > "$W/results/$1"
  bad=""
}

# --- 1. files, and the first backup while everything is still local ------------
echo "Creating test files and first backups..."
mk c1/known.bin
mk c2/anchor.bin 1000
mk c3/changed.bin
mk c4/anchor.bin 1000
mk c5/folder/a.bin; mk c5/folder/sub/b.bin
mk c6/one/known.bin
mk c6x/one/known.bin
for r in c1 c2 c2p c3 c4 c4d c5 c6 c6x; do "$RESTIC" -q -r "$W/repo-$r" init || exit 2 & done; wait
backup c1-first  c1  on -  "$T/c1" &
backup c2-first  c2  on -  "$T/c2" &
backup c3-first  c3  on -  "$T/c3" &
backup c4-first  c4  on -  "$T/c4" &
backup c5-first  c5  on -  "$T/c5" &
backup c6-first  c6  on -  "$T/c6/one" &
job    c6x-first on - -r "$W/repo-c6x" backup --json -vv --ignore-ctime --host spike "$T/c6x/one" &
wait
for j in c1 c2 c3 c4 c5 c6 c6x; do
  [ "$(code $j-first)" = 0 ] && continue
  echo "First backup of $j failed (exit $(code $j-first)):"; tail -3 "$W/jobs/$j-first.err"
  echo "If it hung: macOS may be asking whether spike-helper may access Documents. Allow it for the"
  echo "test, and remove it afterwards in System Settings > Privacy & Security > Files & Folders."
  exit 2
done

# --- 2. changes, then evict -----------------------------------------------------
mk c2/new.bin
mk c2p/new.bin
mk c3/changed.bin   # same size, new content: only mtime tells them apart
mk c4/new.bin
mk c4d/new.bin
mk c5/new-folder/c.bin; mk c5/new-folder/sub/d.bin
mk c6/two/new.bin
mk c6x/two/new.bin
echo "Waiting for iCloud to upload the files, then evicting them..."
EVICT="c1/known.bin c2/new.bin c2p/new.bin c3/changed.bin c4/new.bin c4d/new.bin
  c5/folder/a.bin c5/folder/sub/b.bin c5/new-folder/c.bin c5/new-folder/sub/d.bin
  c6/one/known.bin c6x/one/known.bin"
for f in $EVICT; do { evict "$T/$f" || echo "$f" >> "$W/not-evicted"; } & done; wait
if [ -e "$W/not-evicted" ]; then
  echo "iCloud did not let these files be evicted within ${UPLOAD_TIMEOUT}s, so nothing was tested:"
  cat "$W/not-evicted"; exit 2
fi
folder_dataless=no
for d in c5/folder c5/new-folder; do
  brctl evict "$T/$d" >/dev/null 2>&1
  dataless "$T/$d" && folder_dataless=yes
done

# --- 3. second backups ----------------------------------------------------------
echo "Running the second backups from launchd..."
backup c1  c1  on   -     "$T/c1" &
backup c2  c2  on   -     "$T/c2" &
backup c2p c2p none true  "$T/c2p" &      # plist key instead of setiopolicy_np
backup c3  c3  on   -     "$T/c3" &
backup c4  c4  off  -     "$T/c4" &
backup c4d c4d none -     "$T/c4d" &      # neither: the default for a launchd job
backup c5  c5  on   -     "$T/c5" &
backup c6  c6  on   -     "$T/c6/one" "$T/c6/two" &
job    c6x on - -r "$W/repo-c6x" backup --json -vv --ignore-ctime --host spike "$T/c6x/one" "$T/c6x/two" &
wait

# --- 4. checks ------------------------------------------------------------------
bad=""
expect "exit code 0 (was $(code c1))" is "$(code c1)" 0
expect "still iCloud-only afterwards" dataless "$T/c1/known.bin"
expect "restic says unchanged" is "$(action c1 c1/known.bin)" unchanged
expect "content matches" matches c1 c1 c1/known.bin
result 1 "1  known file, then evicted: kept without a download"

expect "exit code 0 (was $(code c2))" is "$(code c2)" 0
expect "downloaded" isnt dataless "$T/c2/new.bin"
expect "content matches" matches c2 c2 c2/new.bin
result 2 "2  new evicted file: downloaded (setiopolicy_np, inherited by restic)"

expect "exit code 0 (was $(code c2p))" is "$(code c2p)" 0
expect "content matches" matches c2p c2p c2p/new.bin
result 2b "2b same, using only the launchd plist key"

expect "exit code 0 (was $(code c3))" is "$(code c3)" 0
expect "restic says modified" is "$(action c3 c3/changed.bin)" modified
expect "new content in the snapshot" matches c3 c3 c3/changed.bin
result 3 "3  known file changed (same size), then evicted: new content saved"

expect "exit code 3 (was $(code c4))" is "$(code c4)" 3
expect "file named in a JSON error" names_error c4 c4/new.bin
expect "a snapshot was still made" matches c4 c4 c4/anchor.bin
expect "missing from the snapshot" missing_from c4 c4 c4/new.bin
expect "not downloaded" dataless "$T/c4/new.bin"
result 4 "4  control, policy off: exit code 3 and the file is named"

expect "exit code 3 (was $(code c4d))" is "$(code c4d)" 3
expect "file named in a JSON error" names_error c4d c4d/new.bin
result 4b "4b control, launchd default: exit code 3 and the file is named"

expect "exit code 0 (was $(code c5))" is "$(code c5)" 0
for f in folder/a.bin folder/sub/b.bin new-folder/c.bin new-folder/sub/d.bin; do
  expect "$f matches" matches c5 c5 "c5/$f"
done
expect "known files not downloaded" dataless "$T/c5/folder/a.bin"
result 5 "5  folder whose files are all evicted, known and new: all in the snapshot"
[ $folder_dataless = yes ] \
  || echo "NOT TESTED  5b folder that is itself iCloud-only: evicting did not produce one; tested by hand, see docs/icloud-findings.md" > "$W/results/5b"

expect "exit code 0 (was $(code c6))" is "$(code c6)" 0
expect "known file still iCloud-only" dataless "$T/c6/one/known.bin"
expect "known file content matches" matches c6 c6 c6/one/known.bin
expect "file in the added folder matches" matches c6 c6 c6/two/new.bin
result 6 "6  source folder added: known evicted file not downloaded"

expect "known file was downloaded" isnt dataless "$T/c6x/one/known.bin"
result 6b "6b control, default grouping: the same change does download it"

echo "NOT TESTED  7  file that cannot be downloaded: no way to cause it without going offline" > "$W/results/7"

echo; cat "$W"/results/*; echo
echo "Finished in ${SECONDS}s."
! grep -q '^FAIL' "$W"/results/*
