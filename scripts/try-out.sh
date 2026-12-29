#!/bin/bash
# Tries out Backfetch with made-up files, but with the real Keychain and the real launchd. For use before a
# release, see docs/try-out.md.
#
#   scripts/try-out.sh start    makes the files and two backup disks and opens the app. Again: connects the disks and
#                               opens the app, if they are not there
#   scripts/try-out.sh clean    removes everything, also after a failure
#
# Everything is in build/try-out, under names that the normal app does not have. The backup disks are only in
# memory, because setup refuses a disk image on the disk of the home folder. They are gone after a restart.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd -P)
FILES=$ROOT/build/try-out
APP=$FILES/Backfetch.app
PROGRAM=$APP/Contents/MacOS/Backfetch
# The names of the backup disks. The second one is for a second destination.
DISKS=("Backfetch Test Disk" "Backfetch Second Disk")
# Each disk image is on a disk in memory of its own, so that ejecting the backup disk does not delete it, and because
# setup refuses two destinations on the same disk.
MEMORIES=("$FILES/memory" "$FILES/memory-2")
# As in Sources/Backfetch/Live.swift.
NAME=app.backfetch.try-out

fail() { echo "STOP: $*" >&2; exit 1; }

# The jobs that launchd has, one for each destination: their names end with the ID of the destination. Also those that
# have no file any more.
jobs_of_ours() { launchctl list | awk -v name="$NAME.job" 'index($3, name) == 1 { print $3 }'; }

is_loaded() { [ -n "$(jobs_of_ours)" ]; }

has_key() { security find-generic-password -s "$NAME" >/dev/null 2>&1; }

# The device of the disk in memory, or nothing.
memory_device() {  # memory_device <folder where it is mounted>
  mount | MOUNTED=" on $1 (" awk 'index($0, ENVIRON["MOUNTED"]) { print $1 }'
}

# Both in one step fails, because macOS says that the disk is busy. It can still be so for a moment afterwards.
remove_memory() {  # remove_memory <device>
  local try
  umount -f "$1" 2>/dev/null || true
  for try in {1..10}; do
    if hdiutil detach -quiet -force "$1"; then return 0; fi
    echo "The disk $1 is still busy (try $try) ..." >&2
    sleep 1
  done
  return 1
}

# The device of the backup disk, or nothing if it is not connected. Reads to the end: hdiutil fails if it cannot
# write everything.
disk_device() {  # disk_device <folder with its image>
  hdiutil info | IMAGE="$1/disk.dmg" awk '
    /^image-path/ { sub(/^image-path *: /, ""); mine = ($0 == ENVIRON["IMAGE"]) }
    mine && /^\/dev\// { print $1; mine = 0 }'
}

# The programs that run from our folder: the app, a backup, and the restic of that backup.
ours() {
  ps -axww -o pid=,command= | FILES="$FILES/" awk '{
    pid = $1; sub(/^ *[0-9]+ +/, ""); if (index($0, ENVIRON["FILES"]) == 1) print pid }'
}

end_ours() {  # end_ours <signal> <seconds to wait>
  local pid second
  for pid in $(ours); do kill "-$1" "$pid" 2>/dev/null || true; done
  for ((second = 0; second < $2; second++)); do
    [ -n "$(ours)" ] || return 0
    sleep 1
  done
  [ -z "$(ours)" ]
}

make_app() {
  scripts/fetch-restic.sh
  swift build --product Backfetch -Xswiftc -warnings-as-errors
  mkdir -p "$APP/Contents/"{MacOS,Resources}
  cp "$(swift build --show-bin-path)/Backfetch" "$PROGRAM"
  cp art/AppIcon.icns "$APP/Contents/Resources/"
  cp packaging/Info.plist "$APP/Contents/"
  plutil -replace CFBundleIdentifier -string "$NAME.Backfetch" "$APP/Contents/Info.plist"
  plutil -replace CFBundleName -string "Backfetch Try-out" "$APP/Contents/Info.plist"
  # Finder would show it twice.
  plutil -remove NSServices "$APP/Contents/Info.plist"
  codesign --force --sign - "$APP"
  cp vendor/restic/restic "$FILES/restic"
  # Only a development build uses the made-up files. This one has to say so itself.
  local answer
  if answer=$(env -u BACKFETCH_TEST_FOLDER "$PROGRAM" cli status 2>&1) \
    || [[ $answer != *"only works with BACKFETCH_TEST_FOLDER"* ]]; then
    fail "This build would work with your real files. It was not opened. It said: $answer"
  fi
}

make_home() {
  local home=$FILES/home number
  mkdir -p "$home"/{Desktop,Downloads,Movies,Music,Library/Preferences} \
    "$home/Documents/Letters/2026/December" "$home/Documents/Empty folder" \
    "$home/Documents/Rezepte für Gäste" "$home/Pictures/Summer holiday" \
    "$home/Library/Mobile Documents/com~apple~CloudDocs"
  echo "Dear reader, this letter is made up." >"$home/Documents/Letters/2026/December/Letter.txt"
  echo "Buy milk, bread and apples." >"$home/Desktop/Shopping list.txt"
  echo "200 g Mehl, 3 Eier, 1 Prise Salz" >"$home/Documents/Rezepte für Gäste/Süße Brötchen.txt"
  echo "A made-up file in iCloud Drive." >"$home/Library/Mobile Documents/com~apple~CloudDocs/Plan.txt"
  echo "This file is hidden in Finder." >"$home/.hidden-file"
  for number in {1..200}; do
    echo "Note number $number" >"$home/Documents/Letters/Note $number.txt"
  done
  for number in {1..5}; do
    head -c 4000000 /dev/urandom >"$home/Pictures/Summer holiday/Picture $number.dat"
  done
  # Takes no space on the disk, but reading it takes long enough to click "Stop".
  mkfile -n 120g "$home/Movies/Long film.dat"
}

make_disk() {  # make_disk <name> <folder for its image>
  local device
  mkdir "$2"
  # 400 MB, in blocks of 512 bytes.
  device=$(hdiutil attach -nomount ram://819200 | awk '{ print $1 }')
  if ! { newfs_hfs -v "Backfetch Memory" "$device" >/dev/null \
    && mount -t hfs -o nobrowse "$device" "$2"; }; then
    remove_memory "$device" || true
    fail "The disk in memory could not be made."
  fi
  hdiutil create -quiet -size 300m -fs HFS+ -volname "$1" "$2/disk.dmg"
}

start() {
  local number memory
  if [ ! -e "$FILES" ]; then
    if is_loaded || has_key; then
      fail "Another try-out was not cleaned up. Run \"scripts/try-out.sh clean\", in the folder where it was started."
    fi
    echo "Building the app and making the files ..."
    mkdir -p "$FILES"
    # Only a folder with this file is ever deleted by "clean".
    touch "$FILES/made-by-try-out"
    make_app
    make_home
    for number in "${!DISKS[@]}"; do make_disk "${DISKS[number]}" "${MEMORIES[number]}"; done
    touch "$FILES/is-ready"
  fi
  [ -f "$FILES/is-ready" ] || fail "The last start did not get to its end. Run \"clean\", then start again."
  for memory in "${MEMORIES[@]}"; do
    [ -f "$memory/disk.dmg" ] \
      || fail "A backup disk is gone, because the Mac was restarted. Run \"clean\", then start again."
    if [ -z "$(disk_device "$memory")" ]; then hdiutil attach -quiet -noautoopen "$memory/disk.dmg"; fi
  done
  # If the app is open already, this shows its menu.
  open --env BACKFETCH_TEST_FOLDER="$FILES" --env BACKFETCH_TEST_REAL_SERVICES=1 "$APP"
  open -g "$FILES/home"
  cat <<TEXT
Backfetch is open: look for the dog in the menu bar.
Made-up home folder: $FILES/home
Backup disk:         ${DISKS[0]}, in the sidebar of Finder
For a second backup: ${DISKS[1]}
TEXT
}

clean() {
  local device second job memory
  [ ! -L "$FILES" ] || fail "$FILES is a link. Nothing was removed."
  if [ -e "$FILES" ] && [ ! -f "$FILES/made-by-try-out" ]; then
    fail "$FILES was not made by \"start\". Nothing was removed."
  fi
  # First politely, so that a running backup can end properly. The app goes too, or it would install the job again.
  end_ours TERM 60 || true
  for job in $(jobs_of_ours); do launchctl bootout "gui/$(id -u)/$job" 2>/dev/null || true; done
  for ((second = 0; second < 70; second++)); do
    is_loaded || break
    sleep 1
  done
  ! is_loaded || fail "A job of $NAME is still there. Run \"clean\" again."
  end_ours KILL 10 || fail "Backfetch could not be ended. Run \"clean\" again."

  # One entry at a time, until there is none.
  while security delete-generic-password -s "$NAME" >/dev/null 2>&1; do :; done
  ! has_key || fail "The entry $NAME is still in the Keychain. Remove it with the app Keychain Access."

  for memory in "${MEMORIES[@]}"; do
    device=$(disk_device "$memory")
    if [ -n "$device" ]; then
      hdiutil detach -quiet -force "$device" || fail "A backup disk could not be disconnected. Run \"clean\" again."
    fi
    device=$(memory_device "$memory")
    if [ -n "$device" ]; then
      remove_memory "$device" || fail "The disk in memory could not be removed. Run: hdiutil detach $device"
    fi
  done
  defaults delete "$NAME.Backfetch" >/dev/null 2>&1 || true
  # An empty file stays behind otherwise.
  rm -f "$HOME/Library/Preferences/$NAME.Backfetch.plist"
  # macOS makes it for the pictures of the windows.
  rm -rf "$(getconf DARWIN_USER_CACHE_DIR)$NAME.Backfetch"
  # Never goes on to another disk.
  rm -rfx "$FILES"
  echo "Everything that \"start\" has made is gone."
}

case ${1:-} in
  start | clean) [ $# -eq 1 ] && "$1" ;;
  *) fail "Usage: scripts/try-out.sh start | clean" ;;
esac
