#!/bin/bash
# Install the freshly built Groyp Surfer into /Applications (it must be quit).
set -eu
. "$(dirname "$0")/lib.sh"
app="/Applications/Groyp Surfer.app"
# Before the rename the app was /Applications/Parallax.app (same bundle id).
old=/Applications/Parallax.app
if pgrep -f "$app/Contents/MacOS/Groyp Surfer" >/dev/null ||
   pgrep -f "$old/Contents/MacOS/Parallax" >/dev/null; then
  echo "Quit Groyp Surfer first."; exit 1
fi
ditto "$src/out/Default/Groyp Surfer.app" "$app"
# Remove the pre-rename copy, but only if it is this browser (not Parallax WebKit).
if [[ -d "$old" ]] && [[ "$(defaults read "$old/Contents/Info" CFBundleIdentifier 2>/dev/null)" == local.personal.parallax.browser ]]; then
  rm -rf "$old"
fi
# ditto keeps files the new build no longer has: drop the uBlock Origin copy
# older builds bundled.
rm -rf "$app/Contents/Resources/ParallaxExtensions"
# The assistant column: its page, the page-tool scripts and the CLI bridge
# (assistant/), read at runtime so they can change without a Chromium build.
rm -rf "$app/Contents/Resources/ParallaxAssistant"
rsync -a --exclude __pycache__ --exclude '*.pyc' "$repo/assistant/" \
  "$app/Contents/Resources/ParallaxAssistant/"
# Tor for Private windows with Tor (before signing, so it's signed too).
"$repo/scripts/add-tor.sh" "$app"
# Build number for About Groyp Surfer: the repo's commit count. The page compares
# it with the repo's count now to say whether source has newer changes.
plist="$app/Contents/Info.plist"
plutil -replace ParallaxBuildNumber -string "$(git -C "$repo" rev-list --count HEAD)" "$plist"
plutil -replace ParallaxCommit -string "$(git -C "$repo" rev-parse --short HEAD)" "$plist"
# Sign with a stable identity so the Keychain keeps trusting the app across
# rebuilds. Ad-hoc signing ("-") ties the Keychain's "Always Allow" to the exact
# binary hash, so every new build asked for "Chromium Safe Storage" again.
# Override with PARALLAX_SIGN_IDENTITY; falls back to ad-hoc if none is found.
identity="${PARALLAX_SIGN_IDENTITY:-$(security find-identity -v -p codesigning \
  | awk '/Apple Development|Developer ID Application/ {print $2; exit}')}"
codesign --force --deep --sign "${identity:--}" "$app"
[ -n "$identity" ] || echo "Warning: signed ad-hoc; the Keychain will ask again after each rebuild."
echo "Installed $app"
