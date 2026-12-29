#!/bin/bash
# Runs `swift test` with the temporary folders of the tests on a disk in memory: scripts/test.sh [options]
#
# restic and Backfetch wait after nearly every file until the disk has really stored it. An SSD does that
# for one file after the other, so on it the tests mostly queue. What a test left behind goes away with
# the disk. It takes as much memory as there are files on it, at most about 1.5 GB for all tests together.
set -euo pipefail

cd "$(dirname "$0")/.."

# The small Macs of GitHub: macOS 26 hangs there as soon as disk images lie on a disk in memory, and time
# limits in the tests run out if all of them start at once.
if [ -n "${CI:-}" ]; then
  if [[ " $* " == *" --filter "* ]]; then exec swift test "$@"; fi
  result=0
  for tests in BackfetchCoreTests BackfetchEngineTests BackfetchTests; do
    swift test --filter "^$tests\." "$@" || result=1
  done
  exit $result
fi

NAME=backfetch-tests-$$
FOLDER=$(mktemp -d)
DEVICE=

remove() {
  if [ -n "$DEVICE" ]; then
    # Something that was just killed may still have a file open.
    for _ in 1 2 3 4 5; do
      if hdiutil detach -force -quiet "$DEVICE"; then break; fi
      sleep 1
    done
  fi
  rmdir "$FOLDER" || echo "The test disk $DEVICE is still there, at $FOLDER." >&2
}
trap remove EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

DEVICE=$(hdiutil attach -nomount ram://8388608 2>/dev/null | awk '{ print $1 }')  # 4 GB in blocks of 512 bytes
newfs_apfs -U "$(id -u)" -G "$(id -g)" -v "$NAME" "$DEVICE"
# Without owners, no other disk could be mounted on it.
diskutil quiet mount -mountOptions owners,nobrowse -mountPoint "$FOLDER" "$NAME"

TEST_DISK=$FOLDER swift test "$@"
