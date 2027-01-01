#!/bin/bash
# Runs the test suite in an empty, throw-away HOME: tests never read or write real data.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "shell syntax…"
for f in "$ROOT"/bin/*.sh "$ROOT"/bin/mac-care "$ROOT"/install.sh "$ROOT"/site/install.sh "$ROOT"/app/build.sh "$ROOT"/app/Media/build.sh "$ROOT"/tests/app/{run,smoke,ask}.sh; do bash -n "$f"; done
echo "python…"
export MC_LANG=es   # the tests compare the texts in the code; test_i18n.py tries the English ones
# Independent parts at the same time, each in its own HOME. The watchman's tests wait for its real
# loop (~4 s each), so each of them is a part.
part() { # name, unittest target
  mkdir -p "$TMP/$1"
  ( cd "$ROOT/tests" && HOME="$TMP/$1" /usr/bin/python3 -I -c 'import sys, unittest; sys.path[:0] = [sys.argv.pop(1), sys.argv.pop(1)]; unittest.main(module=None)' \
      "$ROOT/tests" "$ROOT/bin" "$2" ) > "$TMP/$1.log" 2>&1 || echo "$1" >> "$TMP/failed"
}
( "$ROOT/tests/web_install.sh" > "$TMP/web_install.log" 2>&1 || echo web_install >> "$TMP/failed" ) &
cd "$ROOT/tests"
for f in test_*.py; do
  m="${f%.py}"
  if [ "$m" = test_monitor ]; then
    for t in $(sed -n 's/^    def \(test_[a-z0-9_]*\).*/\1/p' "$f"); do part "$t" "$m.Loop.$t" & done
  else part "$m" "$m" & fi
done
wait
cat "$TMP"/*.log | awk '/^Ran /{n+=$2} END{print n+0 " pruebas"}'
[ ! -f "$TMP/failed" ] && { echo OK; exit 0; }
while IFS= read -r n; do echo "=== $n"; cat "$TMP/$n.log"; done < "$TMP/failed"
exit 1
