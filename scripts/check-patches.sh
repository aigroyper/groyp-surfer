#!/bin/bash
# Dry run: which Parallax patches still apply to a Chromium tree (for example
# a new Chromium version after ungoogled's build.sh patched it). Changes nothing.
# Usage: scripts/check-patches.sh [build/src]
set -u
. "$(dirname "$0")/lib.sh"
tree="${1:-$src}"
ok=0; bad=0
for p in "$repo"/patches/*.patch; do
  f="$(sed -n 's|^+++ b/||p' "$p" | head -1)"
  if out="$(patch --dry-run -N -p1 -d "$tree" < "$p" 2>&1)"; then ok=$((ok+1))
  else bad=$((bad+1)); echo "FAILS  $f"; echo "$out" | grep -iE 'hunk|reversed|can.t find' | sed 's/^/       /'; fi
done
(cd "$repo/src" && find . -type f) | while read -r f; do
  [[ -e "$tree/${f#./}" ]] && echo "EXISTS ${f#./} (Chromium added a file Parallax also adds)"
done
echo "$ok apply, $bad fail"
