#!/bin/bash
# Answering Claude Code from the island, with the real `claude`: does its hook still work as we expect?
# By hand, after an update of Claude Code: it uses the user's account (two short sessions with Haiku: one can
# only ask questions, the other only run a command that makes an empty file, after asking). Nothing appears on screen, and no settings.json is touched: the hook goes in --settings.
#   tests/app/ask.sh <empty folder that Claude Code already trusts> [folder to work in]
set -e
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
[ -d "$1" ] || { echo "Use: tests/app/ask.sh <empty folder that Claude Code already trusts> [folder to work in]"; exit 2; }
PROJECT="$(cd "$1" && pwd)"
WORK="${2:-$(mktemp -d)}"
mkdir -p "$WORK"
xcrun swiftc -swift-version 5 -j "$(sysctl -n hw.ncpu)" -D TESTING -target "$(uname -m)-apple-macos14.0" -F "$ROOT/vendor/sparkle" -framework Sparkle \
  -Xlinker -rpath -Xlinker "$ROOT/vendor/sparkle" -o "$WORK/tests" \
  "$ROOT"/app/Shared/*.swift "$ROOT"/app/Sources/*.swift "$ROOT"/app/Dictation/{Controller,Engine,KeyMonitor,TextInserter}.swift "$ROOT"/tests/app/{main,english}.swift
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -Osize -wmo -o "$WORK/macman-answer" "$ROOT"/app/Shared/*.swift "$ROOT"/app/Answer/*.swift
# signed as app/build.sh does: with the developer's certificate when there is one
ID="${MC_LOCAL_SIGN:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/{print $2}' | sort | head -1)}"
codesign --force --timestamp=none -s "${ID:--}" --identifier local.macman.ask "$WORK/tests"
codesign --force --timestamp=none -s "${ID:--}" --identifier local.macman.ask.answer "$WORK/macman-answer"
export MACMAN_ANSWER="$WORK/macman-answer"
one() {          # each with its own folder: its server, its hook and its files
  mkdir -p "$WORK/$1/with a space"          # as in "Application Support"
  cp "$WORK/tests" "$WORK/$1/tests"
  /usr/bin/python3 -I "$ROOT/tests/app/ask.py" "$WORK/$1" "$WORK/$1/with a space" "$(command -v claude)" "$PROJECT" "$1" > "$WORK/$1.log" 2>&1
}
one questions & q=$!; one permissions & p=$!
bad=0; wait $q || bad=1; wait $p || bad=1
cat "$WORK/questions.log" "$WORK/permissions.log"
exit $bad
