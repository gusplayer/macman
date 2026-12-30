#!/bin/bash
# Downloads Sparkle (the standard macOS update framework), pinned and verified, into vendor/sparkle.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VER=2.10.0
SHA256=c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c
DL="$ROOT/vendor/dl"; mkdir -p "$DL"
F="$DL/Sparkle-$VER.tar.xz"
[ -f "$F" ] || curl -sSL -o "$F" "https://github.com/sparkle-project/Sparkle/releases/download/$VER/Sparkle-$VER.tar.xz"
echo "$SHA256  $F" | shasum -a 256 -c -
rm -rf "$ROOT/vendor/sparkle"; mkdir -p "$ROOT/vendor/sparkle"
tar -xJf "$F" -C "$ROOT/vendor/sparkle"
ls "$ROOT/vendor/sparkle"
