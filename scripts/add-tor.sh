#!/bin/bash
# Put Tor (the Tor Project's macOS "expert bundle": tor, libevent, the
# lyrebird and conjure pluggable transports, GeoIP data and bridge lines)
# into a Groyp Surfer.app, for Private windows with Tor. Downloaded once into
# build/download_cache and checked against the Tor Project's SHA-256 list.
# Usage: scripts/add-tor.sh "/Applications/Groyp Surfer.app"
set -eu
. "$(dirname "$0")/lib.sh"
app="${1:?usage: add-tor.sh path/to/Groyp Surfer.app}"
version=16.0.3
arch=aarch64
sha256=0afc78ae11288edd5e5cbb6f3ca45ede0505f275aabd95ccccd620630ee59e28
name="tor-expert-bundle-macos-$arch-$version.tar.gz"
cache="$build/download_cache/$name"
if [[ ! -f "$cache" ]] || ! echo "$sha256  $cache" | shasum -a 256 -c - >/dev/null 2>&1; then
  mkdir -p "$(dirname "$cache")"
  curl -fsSL -o "$cache.part" "https://dist.torproject.org/torbrowser/$version/$name"
  mv "$cache.part" "$cache"
fi
echo "$sha256  $cache" | shasum -a 256 -c - >/dev/null || { echo "Tor bundle checksum mismatch"; exit 1; }
dest="$app/Contents/Resources/ParallaxTor"
rm -rf "$dest"; mkdir -p "$dest"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
tar xzf "$cache" -C "$tmp"
cp "$tmp/tor/tor" "$tmp/tor/libevent-2.1.7.dylib" "$dest/"
mkdir -p "$dest/pluggable_transports"
cp "$tmp/tor/pluggable_transports/lyrebird" "$tmp/tor/pluggable_transports/conjure-client" \
   "$tmp/tor/pluggable_transports/pt_config.json" "$dest/pluggable_transports/"
cp "$tmp/data/geoip" "$tmp/data/geoip6" "$dest/"
# Downloaded files carry quarantine; Parallax runs these itself.
xattr -dr com.apple.quarantine "$dest" 2>/dev/null || true
echo "Tor $version in $dest"
