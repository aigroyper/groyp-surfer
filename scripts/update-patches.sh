#!/bin/bash
# Write Groyp Surfer's source changes into the repo from build/src:
#   patches/  one patch per edited Chromium text file
#   src/      text files Groyp Surfer adds (at their Chromium paths)
#   files/    binary files Groyp Surfer adds or replaces
# Each run rewrites all three, so a file that no longer differs drops out.
# It also records each saved file's hash in build/patches-applied.txt, so
# apply-patches.sh knows build/src holds nothing unsaved.
set -eu
. "$(dirname "$0")/lib.sh"
cd "$baseline"
rm -rf "$repo/patches" "$repo/src" "$repo/files"
mkdir -p "$repo/patches" "$repo/src" "$repo/files"
copy_to() { mkdir -p "$(dirname "$1/$2")"; cp -p "$src/$2" "$1/$2"; }
np=0; ns=0; nf=0
manifest="$build/patches-applied.txt"
saved="$(mktemp)"
trap 'rm -f "$saved"' EXIT
while read -r f; do
  f="${f#./}"
  if [[ -e "$src/${f%.new}" ]]; then
    printf '%s %s\n' "$(shasum -a 256 < "$src/${f%.new}" | cut -c1-64)" "${f%.new}" >> "$saved"
  else
    printf 'absent %s\n' "${f%.new}" >> "$saved"
  fi
  if [[ "$f" == *.new ]]; then
    f="${f%.new}"
    [[ -e "$src/$f" ]] || { echo "missing: $f (marked new, not in build/src)" >&2; continue; }
    if is_text "$src/$f"; then copy_to "$repo/src" "$f"; ns=$((ns+1))
    else copy_to "$repo/files" "$f"; nf=$((nf+1)); fi
  elif [[ -e "$f.new" ]]; then
    continue  # stray copy of a file Groyp Surfer adds; the .new marker wins
  elif ! is_text "$f"; then
    cmp -s "$f" "$src/$f" || { copy_to "$repo/files" "$f"; nf=$((nf+1)); }
  else
    p="$repo/patches/$(patch_name "$f")"
    [[ -e "$p" ]] && { echo "name clash: $f -> $p" >&2; exit 1; }
    if ! diff -u --label "a/$f" --label "b/$f" "$f" "$src/$f" > "$p"; then
      np=$((np+1))
    else
      rm "$p"
    fi
  fi
done < <(find . -type f ! -name .DS_Store | sort)
sort -k2 -u "$saved" > "$manifest"
echo "patches: $np, added text files: $ns, binary files: $nf"
