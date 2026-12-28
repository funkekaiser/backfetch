#!/bin/bash
# Fails if a file contains this Mac's user path, host name, or the committer's email address.
# (The address in the commits themselves is public on purpose.)
# Looks at the working files and at what is staged, because the two can differ.
set -euo pipefail
cd "$(dirname "$0")/.."

patterns=(-e "/Users/$(id -un)")
email=$(git config user.email || true)
if [ -n "$email" ]; then patterns+=(-e "$email"); fi
host=$(scutil --get LocalHostName 2>/dev/null || true)
if [ -n "$host" ]; then patterns+=(-e "$host"); fi

for where in --untracked --cached; do
  status=0
  git grep "$where" -nIiF "${patterns[@]}" -- . ':!LICENSE' || status=$?
  case $status in
    1) ;; # nothing found
    0) echo "error: private data in the files above" >&2; exit 1 ;;
    *) echo "error: the search for private data failed" >&2; exit 1 ;;
  esac
done
