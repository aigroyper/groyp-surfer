#!/bin/bash
# Package a built Groyp Surfer.app into an ad-hoc signed DMG for GitHub Releases.
# The signature is always ad-hoc ("-"). This script never reads the keychain
# for a Developer ID, so the disk image does not carry a personal name.
# Apple will warn the first time someone opens the app.
#
# Usage: scripts/release.sh [path/to/Groyp Surfer.app]
set -euo pipefail
. "$(dirname "$0")/lib.sh"

app="${1:-$built_app}"
if [[ ! -d "$app/Contents/MacOS" ]]; then
  echo "No built app at: $app" >&2
  echo "Build first (docs/BUILDING.md), then run this again." >&2
  exit 1
fi

stage="$build/release/stage"
rm -rf "$stage"
mkdir -p "$stage"
ditto "$app" "$stage/$app_name.app"
packed="$stage/$app_name.app"

# Drop a uBlock copy older builds bundled, then put in the current assistant
# and Tor. Both have to be inside the app before it is signed.
rm -rf "$packed/Contents/Resources/ParallaxExtensions"
rm -rf "$packed/Contents/Resources/ParallaxAssistant"
rsync -a --exclude '__pycache__' --exclude '*.pyc' "$repo/assistant/" \
  "$packed/Contents/Resources/ParallaxAssistant/"
"$repo/scripts/add-tor.sh" "$packed"

plist="$packed/Contents/Info.plist"
plutil -replace ParallaxBuildNumber -string "$(source_version)" "$plist"
commit="$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || echo unknown)"
plutil -replace ParallaxCommit -string "$commit" "$plist"

# Quarantine and extra attributes break codesign.
xattr -cs "$packed" || true

fw="$packed/Contents/Frameworks/$app_name Framework.framework"
helpers="$fw/Helpers"
libraries="$fw/Libraries"
ent="$ungoogled/entitlements"
bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"

sign() { codesign --sign - --force "$@"; }

# Identifiers must match each bundle's CFBundleIdentifier or macOS privacy
# permissions (such as Local Network) do not stick. Same layout as
# ungoogled-chromium-macos/sign_and_package_app.sh, ad-hoc only.
sign --identifier chrome_crashpad_handler --options=restrict,library,runtime,kill \
  "$helpers/chrome_crashpad_handler"
sign --identifier "$bid.helper" --options restrict,library,runtime,kill \
  "$helpers/$app_name Helper.app"
sign --identifier "$bid.helper.renderer" --options restrict,kill,runtime \
  --entitlements "$ent/helper-renderer-entitlements.plist" \
  "$helpers/$app_name Helper (Renderer).app"
sign --identifier "$bid.helper" --options restrict,kill,runtime \
  --entitlements "$ent/helper-gpu-entitlements.plist" \
  "$helpers/$app_name Helper (GPU).app"
sign --identifier "$bid.framework.AlertNotificationService" \
  --options restrict,library,runtime,kill \
  "$helpers/$app_name Helper (Alerts).app"

if [[ -d "$helpers/$app_name Helper (Aperitif).app" ]]; then
  sign --identifier "$bid.helper" --options restrict,library,runtime,kill \
    "$helpers/$app_name Helper (Aperitif).app"
  sign --identifier "$bid.helper.renderer" --options restrict,kill,runtime \
    --entitlements "$ent/helper-renderer-entitlements.plist" \
    "$helpers/$app_name Helper (Aperitif Renderer).app"
  sign --identifier "$bid.helper" --options restrict,kill,runtime \
    --entitlements "$ent/helper-gpu-entitlements.plist" \
    "$helpers/$app_name Helper (Aperitif GPU).app"
  sign --identifier "$bid.framework.AlertNotificationService" \
    --options restrict,library,runtime,kill \
    "$helpers/$app_name Helper (Aperitif Alerts).app"
fi

sign --identifier app_mode_loader --options restrict,library,runtime,kill \
  "$helpers/app_mode_loader"
sign --identifier web_app_shortcut_copier --options restrict,library,runtime,kill \
  "$helpers/web_app_shortcut_copier"

if [[ -d "$libraries" ]]; then
  for dylib in "$libraries"/*.dylib; do
    [[ -e "$dylib" ]] || continue
    sign --identifier "$(basename "$dylib" .dylib)" "$dylib"
  done
fi

sign --identifier "$bid.framework" "$fw"
sign --identifier "$bid" --options restrict,library,runtime,kill \
  --entitlements "$ent/app-entitlements.plist" "$packed"
codesign --verify --deep --strict --verbose=2 "$packed"

short="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
stamp="$(source_version | tr ' /' '--')"
mkdir -p "$build/release"
dmg="$build/release/Groyp-Surfer-${short}-${stamp}-arm64.dmg"
rm -f "$dmg"

# The open-me window: deep green, Groyper yellow, an arrow from the app to
# Applications. Finder only uses the picture if the disk's .DS_Store says so,
# which the AppleScript below writes.
background="$build/release/background.png"
swift "$repo/scripts/make-dmg-background.swift" "$background"
mkdir -p "$stage/.background"
cp "$background" "$stage/.background/background.png"
ln -sfn /Applications "$stage/Applications"

volname="Groyp Surfer"
rw="$build/release/rw.dmg"
rm -f "$rw"
hdiutil create -volname "$volname" -srcfolder "$stage" -ov -format UDRW "$rw" >/dev/null
# A previous mount of this name would make Finder style the wrong disk.
if [[ -d "/Volumes/$volname" ]]; then
  hdiutil detach "/Volumes/$volname" >/dev/null || true
fi
mount_point="$build/release/mnt"
rm -rf "$mount_point"
mkdir -p "$mount_point"
hdiutil attach -readwrite -noverify -noautoopen -mountpoint "$mount_point" "$rw" >/dev/null
# The image is mounted outside /Volumes, so Finder is pointed at the folder
# rather than at a disk name. Icon positions match the wells in the picture.
osascript <<APPLESCRIPT
tell application "Finder"
  set theDisk to POSIX file "$mount_point" as alias
  set theWindow to make new Finder window to theDisk
  set current view of theWindow to icon view
  set toolbar visible of theWindow to false
  set statusbar visible of theWindow to false
  set the bounds of theWindow to {200, 120, 880, 540}
  set viewOptions to the icon view options of theWindow
  set arrangement of viewOptions to not arranged
  set icon size of viewOptions to 128
  set background picture of viewOptions to file ".background:background.png" of theDisk
  set position of item "Groyp Surfer.app" of theWindow to {176, 214}
  set position of item "Applications" of theWindow to {504, 214}
  delay 1
  close theWindow
end tell
APPLESCRIPT
# Finder writes the window layout into .DS_Store after a short pause.
sleep 2
hdiutil detach "$mount_point" >/dev/null
hdiutil convert "$rw" -format UDBZ -ov -o "$dmg" >/dev/null
rm -f "$rw"
shasum -a 256 "$dmg" | tee "$dmg.sha256"
echo "Wrote $dmg"
