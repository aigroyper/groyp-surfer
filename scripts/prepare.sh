#!/bin/bash
# Point the ungoogled-chromium-macos submodule at this repo's build/ folder
# and apply chromium.patch. Safe to re-run. Does not apply
# chromium.low-memory.patch; that one is optional (see docs/BUILDING.md).
set -euo pipefail
. "$(dirname "$0")/lib.sh"

mkdir -p "$build"
link="$ungoogled/build"
if [[ -L "$link" ]]; then
  :
elif [[ -e "$link" ]]; then
  echo "$link exists and is not a symlink. Move it aside, then run this again." >&2
  exit 1
else
  ln -s ../build "$link"
fi

cd "$ungoogled"
if git apply --check "$repo/chromium.patch" >/dev/null 2>&1; then
  git apply "$repo/chromium.patch"
  echo "Applied chromium.patch"
elif git apply --reverse --check "$repo/chromium.patch" >/dev/null 2>&1; then
  echo "chromium.patch is already applied"
else
  echo "chromium.patch does not apply. The chromium submodule may not be the pinned commit." >&2
  exit 1
fi
