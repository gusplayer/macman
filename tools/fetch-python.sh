#!/bin/bash
# Downloads the Python that ships inside the app (python-build-standalone, pinned and verified),
# for Apple Silicon (vendor/python) and Intel (vendor/python-x86_64), stripped to ~30 MB each.
#   tools/fetch-python.sh [arm64|x86_64|all]   (default: all)
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAG=20261003
DL="$ROOT/vendor/dl"; mkdir -p "$DL"

fetch() { # arch triple dest sha
  local name="cpython-3.12.15+${TAG}-$2-install_only.tar.gz" dest="$ROOT/vendor/$3"
  [ -f "$DL/$name" ] || curl -sSL -o "$DL/$name" "https://github.com/astral-sh/python-build-standalone/releases/download/$TAG/${name//+/%2B}"
  echo "$4  $DL/$name" | shasum -a 256 -c -
  rm -rf "$dest" "$ROOT/vendor/x"; mkdir -p "$ROOT/vendor/x"
  tar -xzf "$DL/$name" -C "$ROOT/vendor/x"
  mv "$ROOT/vendor/x/python" "$dest"; rmdir "$ROOT/vendor/x"
  local L="$dest/lib/python3.12"
  rm -rf "$L/test" "$L/idlelib" "$L/tkinter" "$L/turtledemo" "$L/ensurepip" "$L/lib2to3" "$L/pydoc_data" \
         "$L/unittest/test" "$L/config-3.12-darwin" "$L/site-packages"/pip* "$dest/include" "$dest/share"
  find "$dest/lib" -maxdepth 1 \( -name 'libpython*' -o -name 'libtcl*' -o -name 'libtk*' -o -name 'itcl*' -o -name 'thread*' -o -name 'tcl*' -o -name 'tk*' \) -exec rm -rf {} +
  rm -f "$L"/lib-dynload/_tkinter*.so
  find "$dest/bin" -mindepth 1 ! -name 'python' ! -name 'python3' ! -name 'python3.12' -exec rm -f {} +
  find "$dest" -name __pycache__ -type d -prune -exec rm -rf {} +
  du -sh "$dest"
}

WHICH="${1:-all}"
if [ "$WHICH" = arm64 ] || [ "$WHICH" = all ]; then
  fetch arm64 aarch64-apple-darwin python 316a463172740e71d8dca1f2730784e325f3f720941137b5d674d5801a632213
fi
if [ "$WHICH" = x86_64 ] || [ "$WHICH" = all ]; then
  fetch x86_64 x86_64-apple-darwin python-x86_64 a8fd7a91852f19b6d959793ef41fad048631ccb2a334a9ecdf573255298f7978
fi
"$ROOT/vendor/python/bin/python3" -I -c "import ctypes, json, ssl, sqlite3; print('python ok')" 2>/dev/null || true
