#!/bin/bash
# Puts Tor into Groyp Surfer.app for Private windows with Tor: the Tor Project's macOS "expert
# bundle" (tor, libevent, the lyrebird and conjure pluggable transports, their bridge lines in
# pt_config.json, and the GeoIP files) goes into Contents/Resources/GroypSurferTor.
#
# Xcode runs this as the "Bundle Tor" build phase, before it signs the app. It can also be run
# by hand on a built app:   scripts/bundle-tor.sh path/to/Groyp Surfer.app
#
# The tarball is cached in build/download_cache and checked against the Tor Project's SHA-256
# before every use. A copy already cached by the Chromium build (~/Projects/parallax) is reused, so
# the network is touched only when neither cache has it. When the tarball can't be had, the
# build still succeeds without Tor and Tor windows say Tor isn't available.
#
# Groyp Surfer is sandboxed, and a sandboxed app may only start helpers that are signed with
# exactly app-sandbox + inherit (Config/GroypSurferTor.entitlements). Each executable and the
# dylib is signed that way here; Xcode then signs the app around them. They get the app's own
# identity (Xcode's EXPANDED_CODE_SIGN_IDENTITY, or CODE_SIGN_IDENTITY when run by hand), so a
# certificate-signed app starts helpers from the same team. Ad hoc when that is "-" or unset.
set -euo pipefail

version=16.0.3
arch=aarch64
sha256=0afc78ae11288edd5e5cbb6f3ca45ede0505f275aabd95ccccd620630ee59e28
name="tor-expert-bundle-macos-$arch-$version.tar.gz"

repo="${PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
if [[ $# -ge 1 ]]; then
    app="$1"
    resources="$app/Contents/Resources"
else
    resources="${TARGET_BUILD_DIR:?run from Xcode or pass the app}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}"
fi
dest="$resources/GroypSurferTor"
entitlements="$repo/Config/GroypSurferTor.entitlements"
cache="$repo/build/download_cache/$name"
shared_cache="$HOME/Projects/parallax/build/download_cache/$name"

verified() { [[ -f "$1" ]] && echo "$sha256  $1" | shasum -a 256 -c - >/dev/null 2>&1; }

rm -rf "$dest"

if ! verified "$cache"; then
    mkdir -p "$(dirname "$cache")"
    rm -f "$cache"
    if verified "$shared_cache"; then
        cp "$shared_cache" "$cache"
    elif [[ "${GROYP_TOR_OFFLINE:-0}" != 1 ]]; then
        echo "Downloading $name"
        curl -fsSL --max-time 300 -o "$cache.part" "https://dist.torproject.org/torbrowser/$version/$name" \
            && mv "$cache.part" "$cache" || rm -f "$cache.part"
    fi
fi
if ! verified "$cache"; then
    # A warning, not an error: Groyp Surfer builds and runs without Tor.
    echo "warning: Tor $version isn't cached in build/download_cache and couldn't be downloaded (or failed its checksum). Groyp Surfer is built without Tor."
    rm -f "$cache"
    exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tar xzf "$cache" -C "$tmp"

mkdir -p "$dest/pluggable_transports"
cp "$tmp/tor/tor" "$tmp/tor/libevent-2.1.7.dylib" "$dest/"
cp "$tmp/tor/pluggable_transports/lyrebird" "$tmp/tor/pluggable_transports/conjure-client" \
   "$tmp/tor/pluggable_transports/pt_config.json" "$dest/pluggable_transports/"
cp "$tmp/data/geoip" "$tmp/data/geoip6" "$dest/"
xattr -cr "$dest" 2>/dev/null || true
chmod -R u+rwX,go+rX "$dest"
chmod 755 "$dest/tor" "$dest/pluggable_transports/lyrebird" "$dest/pluggable_transports/conjure-client"

identity="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"
sign=(--force -s "$identity")
# With a certificate, no timestamp server, as Xcode's own development signing.
if [[ "$identity" != "-" ]]; then sign+=(--timestamp=none); fi

# The dylib first: tor's signature doesn't cover it, but each must be valid on its own.
codesign "${sign[@]}" "$dest/libevent-2.1.7.dylib"
for exe in "$dest/tor" "$dest/pluggable_transports/lyrebird" "$dest/pluggable_transports/conjure-client"; do
    codesign "${sign[@]}" --entitlements "$entitlements" "$exe"
done
if [[ "$identity" == "-" ]]; then
    echo "Tor $version in $dest (signed ad hoc)"
else
    echo "Tor $version in $dest (signed with the app's identity)"
fi
