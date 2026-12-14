# Shared paths and helpers for Groyp Surfer's scripts.
# Source it: . "$(dirname "$0")/lib.sh"
# Layout: <repo>/build/src is the Chromium tree, <repo>/build/baseline holds
# clean copies of every Chromium file Groyp Surfer edits (made by
# edit-start.sh and apply-patches.sh).
# PARALLAX_BUILD and PARALLAX_BASELINE override those two folders.
# Settings that aren't in git (PARALLAX_SIGN_IDENTITY, PARALLAX_SDK,
# PARALLAX_JOBS, PARALLAX_GN_ARGS, ...) can go in build/local.conf, a bash
# file this sources. Update from Source reads it too, so put signing
# settings there rather than only in your shell profile.
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build="${PARALLAX_BUILD:-$repo/build}"
if [[ -f "$build/local.conf" ]]; then
  # shellcheck disable=SC1091
  . "$build/local.conf"
fi
src="$build/src"
baseline="${PARALLAX_BASELINE:-$build/baseline}"
ungoogled="$repo/chromium"
app_name="Groyp Surfer"
bundle_id=app.groypsurfer.browser
built_app="$src/out/Default/$app_name.app"
# patches/<path with / as ->.patch, as Brave names them.
patch_name() { printf '%s.patch' "${1//\//-}"; }
is_text() { file -b --mime "$1" | grep -qE '^(text/|application/(json|javascript|xml))|charset=(us-ascii|utf-8)'; }

# Homebrew's prefix (/opt/homebrew on Apple Silicon, /usr/local on Intel).
# Update from Source starts with a bare PATH, so look in both places too.
brew_prefix() {
  if [[ -z "${_brew_prefix:-}" ]]; then
    local b
    b="$(command -v brew 2>/dev/null)"
    if [[ -z "$b" ]]; then
      for b in /opt/homebrew/bin/brew /usr/local/bin/brew ""; do
        [[ -x "$b" ]] && break
      done
    fi
    [[ -n "$b" ]] && _brew_prefix="$("$b" --prefix 2>/dev/null)"
  fi
  [[ -n "${_brew_prefix:-}" ]] && printf '%s\n' "$_brew_prefix"
}

# A macOS SDK's version, such as 26.5.
sdk_version() { plutil -extract Version raw "$1/SDKSettings.json" 2>/dev/null; }

# Chromium's bundled linker can't read the `arm64e.x1` targets that the
# Xcode 27 SDKs list in their .tbd stubs ("unknown target"), so an SDK with
# them can't link Chromium 157. Chromium also wants SDK 15 or newer.
sdk_usable() {
  [[ -f "$1/SDKSettings.json" && -f "$1/usr/lib/libSystem.B.tbd" ]] || return 1
  grep -q 'arm64e\.x1' "$1/usr/lib/libSystem.B.tbd" && return 1
  local v
  v="$(sdk_version "$1")" || return 1
  (( ${v%%.*} >= 15 ))
}

# 0 when version $1 is newer than $2.
version_gt() {
  [[ "$1" != "$2" ]] &&
    [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" == "$1" ]]
}

# Prints the macOS SDK to build with: PARALLAX_SDK if set, otherwise the
# newest installed SDK that Chromium's linker can use.
find_sdk() {
  if [[ -n "${PARALLAX_SDK:-}" ]]; then
    if [[ ! -f "$PARALLAX_SDK/SDKSettings.json" ]]; then
      echo "PARALLAX_SDK=$PARALLAX_SDK is not a macOS SDK (no SDKSettings.json)." >&2
      return 1
    fi
    (cd "$PARALLAX_SDK" && pwd -P)
    return
  fi
  local dev best="" best_v="" s real v
  dev="$(xcode-select -p 2>/dev/null)"
  local candidates=(/Library/Developer/CommandLineTools/SDKs/MacOSX*.sdk)
  [[ -n "$dev" ]] && candidates+=("$dev"/Platforms/MacOSX.platform/Developer/SDKs/MacOSX*.sdk)
  candidates+=(/Applications/Xcode*.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX*.sdk)
  for s in "${candidates[@]}"; do
    [[ -d "$s" ]] || continue
    real="$(cd "$s" && pwd -P)"
    sdk_usable "$real" || continue
    v="$(sdk_version "$real")"
    if [[ -z "$best" ]] || version_gt "$v" "$best_v"; then
      best="$real"; best_v="$v"
    fi
  done
  if [[ -z "$best" ]]; then
    cat >&2 <<'EOF'
No usable macOS SDK found. Chromium 157 needs SDK 15 or newer, and its
bundled linker can't read the Xcode 27 SDKs (their .tbd files list
"arm64e.x1" targets). Install a macOS 26.x SDK, for example with the
Command Line Tools for Xcode 26.x from https://developer.apple.com/download/all/
(it installs /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk), or set
PARALLAX_SDK to an SDK folder (in build/local.conf or the environment).
EOF
    return 1
  fi
  printf '%s\n' "$best"
}

# PATH (Homebrew, its python@3.13, build/venv) and SDKROOT for building.
setup_env() {
  local bp
  bp="$(brew_prefix)" || true
  if [[ -z "$bp" ]]; then
    echo "Homebrew not found; see docs/BUILDING.md." >&2
    return 1
  fi
  PATH="$bp/bin:$PATH"
  [[ -d "$bp/opt/python@3.13/libexec/bin" ]] && PATH="$bp/opt/python@3.13/libexec/bin:$PATH"
  [[ -x "$build/venv/bin/python3" ]] && PATH="$build/venv/bin:$PATH"
  export PATH
  SDKROOT="$(find_sdk)" || return 1
  export SDKROOT
}

# Parallel compile jobs: PARALLAX_JOBS, or about one per 2 GB of memory
# (Chromium's compile steps take 1-2 GB each), at most one per core.
default_jobs() {
  local mem cpu jobs
  mem=$(( $(sysctl -n hw.memsize) / 1073741824 ))
  cpu=$(sysctl -n hw.ncpu)
  jobs=$(( mem / 2 ))
  (( jobs > cpu )) && jobs=$cpu
  (( jobs < 2 )) && jobs=2
  printf '%s\n' "${PARALLAX_JOBS:-$jobs}"
}

# The version install.sh and release.sh stamp into the app: the newest tag
# (v157.0.8103.78-1, or v157.0.8103.78-1-5-g1234abc five commits later), or
# the commit count when the clone has no tags (shallow clones, some forks).
source_version() {
  git -C "$repo" describe --tags 2>/dev/null ||
    git -C "$repo" rev-list --count HEAD 2>/dev/null ||
    echo 0
}
