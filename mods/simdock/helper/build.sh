#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
dev=$(xcode-select -p 2>/dev/null) || dev=""
case "$dev" in
  *.app/Contents/Developer) ;;
  *) echo "SimDock needs Xcode. Install it, then run: sudo xcode-select -s /Applications/Xcode.app" >&2; exit 1 ;;
esac
xcode=$(defaults read "$dev/../version" ProductBuildVersion 2>/dev/null || echo unknown)
key=$( (cat "$here/main.swift" "$here/agent.swift" "$here/place.swift" "$here/guest.m" "$here/build.sh"; echo "$dev $xcode $(uname -m)") | shasum | cut -c1-12)
cache="$HOME/Library/Caches/herdr-simdock"
out="$cache/$key"
if [ ! -x "$out/simdockd" ]; then
  mkdir -p "$cache"
  tmp=$(mktemp -d "$cache/build.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  xcrun swiftc -swift-version 5 -O "$here/main.swift" "$here/agent.swift" "$here/place.swift" -o "$tmp/simdockd" >&2 &
  swift=$!
  xcrun --sdk iphonesimulator clang -arch "$(uname -m)" -mios-simulator-version-min=16.0 -fobjc-arc \
    -framework Foundation -framework QuartzCore -O2 "$here/guest.m" -o "$tmp/guest" >&2 || true
  wait $swift
  mv "$tmp" "$out" 2>/dev/null || true
  trap - EXIT
  [ -d "$tmp" ] && rm -rf "$tmp"
  chmod 755 "$out"
fi
echo "$out"
