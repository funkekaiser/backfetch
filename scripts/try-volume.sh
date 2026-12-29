#!/bin/bash
# Shows made-up backups as a volume in Finder, to try it by hand: scripts/try-volume.sh
#
# It is in the sidebar and in "Computer" (Cmd-Shift-C) for 30 minutes, or until it is ejected or Ctrl-C is pressed.
# Everything is in a temporary folder and is removed at the end. After Ctrl-C, macOS removes the volume within
# half a minute, and the folder stays until the Mac tidies up its temporary files.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/fetch-restic.sh
# "hidden" leaves it out in Finder.
export TRY_VOLUME=${1:-visible}
exec swift test --filter VolumeByHand
