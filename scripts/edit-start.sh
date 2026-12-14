#!/bin/bash
# Save a clean copy of each Chromium file before Parallax first edits it.
# Run it before editing, then edit under build/src and run update-patches.sh.
# Usage: scripts/edit-start.sh chrome/browser/ui/foo.cc [...]
set -eu
. "$(dirname "$0")/lib.sh"
for f in "$@"; do
  f="${f#build/src/}"; s="$src/$f"; b="$baseline/$f"
  [[ -e "$b" || -e "$b.new" ]] && continue
  mkdir -p "$(dirname "$b")"
  if [[ -e "$s" ]]; then cp -p "$s" "$b"; else touch "$b.new"; fi
done
