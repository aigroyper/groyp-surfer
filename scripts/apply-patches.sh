#!/bin/bash
# Apply Groyp Surfer's patches/, src/ and files/ to a Chromium tree that
# ungoogled-chromium's patches and domain substitution have already been
# applied to. Saves clean copies into build/baseline first, so edit-start.sh
# and update-patches.sh work afterwards.
#
# Safe to re-run, for example after `git pull` changed patches: every file is
# rebuilt from its clean copy in build/baseline and written only when its
# content changes (so ninja rebuilds only what changed). Files Groyp Surfer
# no longer edits go back to Chromium's version, and files it no longer adds
# are deleted.
#
# It refuses, changing nothing, when build/src has edits that
# update-patches.sh hasn't saved (they would be lost). --force overwrites
# them; --check only reports what would change.
# Usage: scripts/apply-patches.sh [--check|--force] [build/src]
set -u
. "$(dirname "$0")/lib.sh"
mode=apply
case "${1:-}" in
  --check) mode=check; shift ;;
  --force) mode=force; shift ;;
  -*) echo "usage: apply-patches.sh [--check|--force] [build/src]" >&2; exit 2 ;;
esac
tree="${1:-$src}"
[[ -d "$tree/chrome" ]] || { echo "not a Chromium tree: $tree" >&2; exit 1; }
# What this script last wrote: "<sha256> <path>" or "absent <path>" per file.
manifest="$build/patches-applied.txt"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

hash_of() { if [[ -e "$1" ]]; then shasum -a 256 < "$1" | cut -c1-64; else echo absent; fi; }

keep() {  # keep <path> <dir>: clean copy, or a .new marker if Chromium lacks it
  local b="$baseline/$1"
  [[ -e "$b" || -e "$b.new" ]] && return
  [[ "$2" == src && -e "$tree/$1" ]] &&
    echo "warning: Chromium now has its own $1; Groyp Surfer's copy replaces it" >&2
  mkdir -p "$(dirname "$b")"
  if [[ -e "$tree/$1" ]]; then cp -p "$tree/$1" "$b"; else touch "$b.new"; fi
}

# repo_file <rev> <path>: a repo file from the working copy (rev "") or a commit.
repo_file() {
  if [[ -z "$1" ]]; then [[ -f "$repo/$2" ]] && cat "$repo/$2"
  else git -C "$repo" cat-file -e "$1:$2" 2>/dev/null && git -C "$repo" show "$1:$2"; fi
}

# wanted <rev> <path> <out>: write the content Groyp Surfer wants at <path>
# into <out>. Returns 0 (written), 3 (the file should not exist) or 2 (the
# patch doesn't apply; rejects in <out>.rej).
wanted() {
  local rev="$1" f="$2" out="$3" p
  p="patches/$(patch_name "$f")"
  rm -f "$out" "$out.rej"
  if repo_file "$rev" "$p" > "$out.patch"; then
    [[ -f "$baseline/$f" ]] || return 2
    patch -s -N -o "$out" -r "$out.rej" "$baseline/$f" < "$out.patch" > /dev/null 2>&1 || return 2
  elif repo_file "$rev" "src/$f" > "$out" || repo_file "$rev" "files/$f" > "$out"; then
    :
  elif [[ -f "$baseline/$f" ]]; then
    cp "$baseline/$f" "$out"
  else
    rm -f "$out"; return 3
  fi
  return 0
}

# Every Chromium path Groyp Surfer touches now or touched before.
paths="$tmp/paths"
{
  for p in "$repo"/patches/*.patch; do
    [[ -e "$p" ]] && printf 'patch %s\n' "$(sed -n 's|^+++ b/||p' "$p" | head -1)"
  done
  for dir in src files; do
    [[ -d "$repo/$dir" ]] &&
      (cd "$repo/$dir" && find . -type f ! -name .DS_Store) | sed "s|^\./|$dir |"
  done
  [[ -d "$baseline" ]] &&
    (cd "$baseline" && find . -type f ! -name .DS_Store) | sed -e 's|^\./|old |' -e 's|\.new$||'
} | sort -s -k2 -u > "$paths"

# Pass 1: work out every file's new content; change nothing yet.
failed=(); unsaved=(); changes=0
: > "$tmp/plan"
n=0
while read -r kind f; do
  n=$((n+1))
  keep "$f" "$kind"
  out="$tmp/$n"
  [[ "$mode" == check ]] || rm -f "$tree/$f.rej"
  wanted "" "$f" "$out"; rc=$?
  if (( rc == 2 )); then
    failed+=("$f")
    # Keep the record of what's there, and show the rejected hunks.
    awk -v f="$f" 'substr($0, index($0, " ") + 1) == f' "$manifest" >> "$tmp/manifest" 2>/dev/null
    [[ "$mode" == check ]] || cp "$out.rej" "$tree/$f.rej" 2>/dev/null
    continue
  fi
  now="$(hash_of "$tree/$f")"
  if (( rc == 3 )); then new=absent; else new="$(hash_of "$out")"; fi
  printf '%s %s\n' "$new" "$f" >> "$tmp/manifest"
  [[ "$now" == "$new" ]] && continue
  # Would change. Fine if build/src still has what this script, Chromium or
  # update-patches.sh left there, or what the current commit's patches
  # produce; otherwise it holds edits that aren't saved in patches/ yet.
  if [[ "$mode" != force ]]; then
    last="$(awk -v f="$f" 'substr($0, index($0, " ") + 1) == f {print $1; exit}' "$manifest" 2>/dev/null)"
    if [[ -z "$last" ]]; then
      if [[ -f "$baseline/$f" ]]; then last="$(hash_of "$baseline/$f")"
      elif [[ -e "$baseline/$f.new" ]]; then last=absent; fi
    fi
    if [[ "$now" != "$last" ]]; then
      wanted HEAD "$f" "$out.head"
      case $? in 0) last="$(hash_of "$out.head")" ;; 3) last=absent ;; esac
    fi
    [[ "$now" == "$last" ]] || { unsaved+=("$f"); continue; }
  fi
  printf '%s\t%s\t%s\n' "$n" "$new" "$f" >> "$tmp/plan"
  changes=$((changes+1))
done < "$paths"

if (( ${#unsaved[@]} )); then
  echo "build/src has edits that aren't saved in patches/, src/ or files/:" >&2
  printf '  %s\n' "${unsaved[@]}" >&2
  echo "Save them with scripts/update-patches.sh (and commit), or overwrite them with scripts/apply-patches.sh --force." >&2
  exit 1
fi
if [[ "$mode" == check ]]; then
  echo "$changes file(s) would change, ${#failed[@]} patch(es) fail"
  (( ${#failed[@]} )) && printf 'FAILS  %s\n' "${failed[@]}"
  exit 0
fi

# Pass 2: write the changes.
while IFS=$'\t' read -r n new f; do
  if [[ "$new" == absent ]]; then
    rm -f "$tree/$f"
    # Groyp Surfer no longer adds it.
    rm -f "$baseline/$f.new"
  else
    mkdir -p "$(dirname "$tree/$f")"
    cp "$tmp/$n" "$tree/$f"
  fi
done < "$tmp/plan"
# Remember what's there now, so the next run can tell our files from edits.
mkdir -p "$(dirname "$manifest")"
cp "$tmp/manifest" "$manifest"

if (( ${#failed[@]} )); then
  printf 'FAILED: %s (see .rej next to it)\n' "${failed[@]}" >&2
  exit 1
fi
echo "Groyp Surfer applied to $tree ($changes file(s) changed)"
