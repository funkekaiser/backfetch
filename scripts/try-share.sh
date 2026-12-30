#!/bin/bash
# Tries a real server with a shared folder (SMB), such as a NAS: once from an app, and once from a job of launchd.
#
#   SIGN_ID=<certificate> scripts/try-share.sh    asks for the server and the login, tries everything, removes it
#   scripts/try-share.sh clean                    removes what is left, for example after a crash
#
# It uses an app of its own, "Backfetch Share Test", never the real one, and only made-up files. On the server, it makes
# one new folder and removes only that. The password is in memory and in one entry of the Keychain until the end, never in a
# file, an argument or the report. See docs/try-share.md.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd -P)
FILES=$ROOT/build/try-share
REPORT=$ROOT/build/try-share-report.txt
APP=$FILES/Backfetch\ Share\ Test.app
PROGRAM=$APP/Contents/MacOS/TryShare
# As in Sources/TryShare/Trial.swift. All names begin with it.
NAME=app.backfetch.test.share
JOB=gui/$(id -u)/$NAME
MOUNTS=$(cd "$(getconf DARWIN_USER_DIR)" && pwd -P)/app.backfetch.test.shares
# Long enough for a slow server and for somebody who reads a question first.
LIMIT=1800

fail() { echo "STOP: $*" >&2; exit 1; }

has_login() { security find-generic-password -s "$NAME" >/dev/null 2>&1; }

has_job() { launchctl print "$JOB" >/dev/null 2>&1; }

# The programs that run from our folder.
ours() {
  ps -axww -o pid=,command= | FILES="$FILES/" awk '{
    pid = $1; sub(/^ *[0-9]+ +/, ""); if (index($0, ENVIRON["FILES"]) == 1) print pid }'
}

end_ours() {
  local signal pid second
  for signal in TERM KILL; do
    # With their children, such as one that waits for an answer to a question of macOS.
    for pid in $(ours); do
      pkill "-$signal" -P "$pid" 2>/dev/null || true
      kill "-$signal" "$pid" 2>/dev/null || true
    done
    for ((second = 0; second < 10; second++)); do
      [ -n "$(ours)" ] || return 0
      sleep 1
    done
  done
  echo "NOTE   A program of this test hangs in macOS. It is gone after a restart of the Mac." >&2
}

make_app() {
  scripts/fetch-restic.sh
  swift build --product TryShare -Xswiftc -warnings-as-errors
  mkdir -p "$APP/Contents/"{MacOS,Helpers,Resources}
  cp "$(swift build --show-bin-path)/TryShare" "$PROGRAM"
  cp vendor/restic/restic "$APP/Contents/Helpers/"
  cp art/AppIcon.icns "$APP/Contents/Resources/"
  local plist=$APP/Contents/Info.plist
  cp packaging/Info.plist "$plist"
  plutil -replace CFBundleIdentifier -string "$NAME" "$plist"
  plutil -replace CFBundleExecutable -string TryShare "$plist"
  plutil -replace CFBundleName -string "Backfetch Share Test" "$plist"
  # Another one each time, so that a second run shows whether the answers survive an update.
  plutil -replace CFBundleVersion -string "$(date +%s)" "$plist"
  plutil -replace NSNetworkVolumesUsageDescription -string \
    "Backfetch saves your backups to a shared folder that you choose." "$plist"
  plutil -remove NSServices "$plist"
  scripts/sign-app.sh "$APP"
}

# Shows what a part of the test says, until it has ended.
follow() {  # follow <file with its report>
  local file=$1 shown=0 second line
  for ((second = 0; second < LIMIT; second++)); do
    while IFS= read -r line; do
      shown=$((shown + 1))
      case $line in
        "END good") return 0 ;;
        "END bad") return 1 ;;
        *) echo "$line" | tee -a "$REPORT" ;;
      esac
    done < <(tail -n "+$((shown + 1))" "$file" 2>/dev/null)
    # A crash has no last line. At the beginning, macOS may still be starting it.
    if [ "$second" -gt 20 ] && [ -z "$(ours)" ] && ! grep -q "^END" "$file" 2>/dev/null; then
      echo "FAILED It ended without a word." | tee -a "$REPORT"
      return 1
    fi
    sleep 1
  done
  echo "FAILED No end after $((LIMIT / 60)) minutes." | tee -a "$REPORT"
  return 1
}

# Like a click in Finder, so that macOS asks in the name of the app and not of Terminal.
open_app() {  # open_app <part> <file or pipe for its input>
  : >"$FILES/$1.txt"
  open -n -g --stdin "$2" --stdout "$FILES/$1.txt" --stderr "$FILES/$1-errors.txt" "$APP" --args "$1" "$FILES"
}

start_job() {
  local plist=$FILES/$NAME.plist
  : >"$FILES/job.txt"
  plutil -create xml1 "$plist"
  plutil -insert Label -string "$NAME" "$plist"
  plutil -insert ProgramArguments -array "$plist"
  plutil -insert ProgramArguments.0 -string "$PROGRAM" "$plist"
  plutil -insert ProgramArguments.1 -string job "$plist"
  plutil -insert ProgramArguments.2 -string "$FILES" "$plist"
  plutil -insert RunAtLoad -bool true "$plist"
  plutil -insert AssociatedBundleIdentifiers -array "$plist"
  plutil -insert AssociatedBundleIdentifiers.0 -string "$NAME" "$plist"
  plutil -insert StandardOutPath -string "$FILES/job.txt" "$plist"
  plutil -insert StandardErrorPath -string "$FILES/job-errors.txt" "$plist"
  launchctl bootstrap "gui/$(id -u)" "$plist"
}

# Removes the folders where the server was connected, but only if they are empty and nothing can still use them: after a
# restart of the Mac, or if the server has answered since. Otherwise macOS could connect it late, and without the folder,
# nothing could disconnect it any more.
remove_mounts() {
  local session current pid second
  current=$(sysctl -n kern.bootsessionuuid)
  # In the background, because macOS can hold it up at a connection that hangs.
  {
    for session in "$MOUNTS"/*; do
      if [ "$(basename "$session")" != "$current" ] || { [ -e "$FILES/server-answers" ] && [ -z "$(ours)" ]; }; then
        chmod u+w "$session"/*
        rmdir "$session"/*/mount "$session"/*
      fi
    done
    rmdir "$MOUNTS"/* "$MOUNTS"
  } >/dev/null 2>&1 &
  pid=$!
  for ((second = 0; second < 10; second++)); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 1
  done
}

clean() {
  # To the end, also after Ctrl-C, if the window is closed, or if one step fails.
  trap '' INT TERM
  trap 'exec >>"$REPORT" 2>&1' HUP
  set +e
  local pid
  # It has the password, and waits for ever if the app never came to read it.
  for pid in $(jobs -pr); do { kill -KILL "$pid"; wait "$pid"; } 2>/dev/null; done
  [ ! -L "$FILES" ] || fail "$FILES is a link. Nothing was removed."
  if [ -e "$FILES" ] && [ ! -f "$FILES/made-by-try-share" ]; then
    fail "$FILES was not made by this script. Nothing was removed."
  fi
  if has_job; then launchctl bootout "$JOB" 2>/dev/null; fi
  end_ours
  if has_login; then
    echo "Removing everything that this test has made. This can take a few minutes ..."
    if [ -x "$PROGRAM" ] && open_app clean /dev/null; then follow "$FILES/clean.txt"; fi
    end_ours
    if has_login; then
      security delete-generic-password -s "$NAME" >/dev/null 2>&1
      if [ -e "$FILES/has-folder-on-server" ]; then
        echo "NOTE   A folder 'Backfetch Test ...' may still be on the server. Delete it in Finder." | tee -a "$REPORT"
      fi
    fi
  fi
  ! has_login || fail "The entry $NAME is still in the Keychain. Remove it with the app Keychain Access."
  if [ -d "$MOUNTS" ]; then
    # Not opened by macOS, because it uses no files on the server.
    if [ -x "$PROGRAM" ] && ! "$PROGRAM" disconnect "$FILES" >/dev/null 2>&1; then
      fail "The shared folder is still connected, because the server does not answer. When it does, run
\"scripts/try-share.sh clean\". Or restart the Mac first."
    fi
    remove_mounts
    if [ -e "$MOUNTS" ]; then
      echo "NOTE   The connection did not end normally, so empty folders stay in $MOUNTS.
       They do no harm. To remove them, restart the Mac and run \"scripts/try-share.sh clean\"."
    fi
  fi
  rm -rfx "$FILES"
  rm -rf "$(getconf DARWIN_USER_CACHE_DIR)$NAME"
  [ ! -e "$FILES" ] || fail "Some files are left in $FILES."
}

try() {
  local server share user password result=0
  if [ -e "$FILES" ] || has_login || has_job; then
    fail "The last test was not cleaned up. Run \"scripts/try-share.sh clean\" first."
  fi
  [ -n "${SIGN_ID:-}" ] || echo "NOTE   Without SIGN_ID, macOS takes every build for another app and asks again." >&2
  echo "Building the test app ..."
  mkdir -p "$FILES"
  # Only a folder with this file is ever deleted.
  touch "$FILES/made-by-try-share"
  trap clean EXIT
  trap 'exit 130' INT TERM
  trap 'exec >>"$REPORT" 2>&1; exit 129' HUP
  make_app >"$FILES/build.txt" 2>&1 || { tail -5 "$FILES/build.txt" >&2; fail "The app could not be built."; }

  cat <<'TEXT'

This saves a few made-up files (about 20 MB) in a new folder on your server, and removes them at the end.
Stay at the Mac. macOS may ask up to three things about "Backfetch Share Test". Click Allow each time:
  - whether it may find devices in your local network
  - whether it may access files on a network volume
  - whether it may run in the background (only a notification)
Please note which questions came, and whether they came in part 1 or in part 2.

TEXT
  read -r -p "Server (name or address): " server
  # Spaces at the ends can belong to a name or a password.
  IFS= read -r -p "Shared folder: " share
  read -r -p "User name: " user
  IFS= read -rs -p "Password (not shown): " password
  echo

  printf 'Test of a shared folder, %s, macOS %s\n' "$(date +%Y-%m-%d)" "$(sw_vers -productVersion)" >"$REPORT"
  echo "Part 1: from the app" | tee -a "$REPORT"
  mkfifo -m 600 "$FILES/input"
  # Not a file: the pipe only passes it on.
  printf '%s\n' "$server" "$share" "$user" "$password" >"$FILES/input" &
  unset password
  if ! open_app app "$FILES/input"; then
    echo "FAILED macOS could not open the test app. Nothing was saved." | tee -a "$REPORT"
    result=1
  elif follow "$FILES/app.txt"; then
    echo "Part 2: from the background job" | tee -a "$REPORT"
    if start_job; then
      follow "$FILES/job.txt" || result=1
    else
      echo "FAILED macOS could not start the background job." | tee -a "$REPORT"
      result=1
    fi
  else
    result=1
  fi
  if [ "$result" = 0 ]; then
    echo "Everything worked." | tee -a "$REPORT"
  else
    echo "Something did not work. The first line with FAILED says what." | tee -a "$REPORT"
  fi

  trap '' INT TERM
  trap - EXIT
  clean
  cat <<TEXT

Report, without the names of the server and the user: $REPORT
Run it a second time: if macOS does not ask again, your answers survive an update of the app.
macOS forgets them with: tccutil reset All $NAME
TEXT
  return "$result"
}

case ${1:-try} in
  try) try ;;
  clean)
    clean
    [ -e "$MOUNTS" ] || echo "Everything of this test is gone from this Mac."
    ;;
  *) fail "Usage: scripts/try-share.sh [clean]" ;;
esac
