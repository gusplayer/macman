#!/bin/bash
# Deletes regenerable files only. Each category can be rebuilt by the tool that owns it.
# Usage: clean.sh [--dry-run] <caches|xcode|pkg|builds|deps|installers|all-safe> ...
source "$(dirname "$0")/lib.sh"
H="$HOME"
cd "$H" || exit 1   # npm/yarn/brew read config from the current folder: never a project's
# Every argument is read before anything is deleted: a preview never turns into a real run because of
# where the flag is, and a typo deletes nothing.
DRY=0; CATS=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1;;
    all-safe|caches|xcode|pkg|builds|deps|installers) CATS="$CATS $arg";;
    *) echo "$(T "categoría desconocida" "unknown category"): $arg. $(T "No se borró nada" "Nothing was deleted")" >&2; exit 1;;
  esac
done
[ -n "$CATS" ] || { echo "$(T uso usage): clean.sh [--dry-run] caches|xcode|pkg|builds|deps|installers|all-safe"; exit 1; }

del() { # paths...
  if [ $DRY = 1 ]; then local p; for p in "$@"; do [ -e "$p" ] && rm_allowed "$p" && ! is_excluded "$p" && echo "  $WOULD_DELETE $(human "$(size_kb "$p")")  $p"; done
  else safe_rm "$@"; fi
}
# Things a person might miss (installers, project dependencies) go to the quarantine for 7 days.
WOULD_DELETE=$(T "borraría" "would delete"); WOULD_RUN=$(T "ejecutaría" "would run")
BATCH="$(date +%Y%m%d-%H%M%S)"
keep() { # paths...
  if [ $DRY = 1 ]; then local p; for p in "$@"; do [ -e "$p" ] && ! is_excluded "$p" && echo "  $WOULD_DELETE $(human "$(size_kb "$p")")  $p"; done; else quarantine_mv "$BATCH" "$@"; fi
}
run() { [ $DRY = 1 ] && echo "  $WOULD_RUN: $*" || "$@" >/dev/null 2>&1; }

c_caches() {
  local d b c keep
  for d in "$H"/Library/Caches/*; do
    b=$(basename "$d"); keep=0
    for c in "${KEEP_CACHES[@]}"; do [ "$b" = "$c" ] && keep=1; done
    [ $keep = 0 ] && del "$d"
  done
  del "$H/Library/Application Support/Claude/Cache" "$H/Library/Application Support/Claude/Code Cache"
}
c_xcode() {
  local d
  for d in "$H"/Library/Developer/Xcode/DerivedData/* "$H/Library/Developer/Xcode/iOS DeviceSupport"/*; do del "$d"; done
  run xcrun simctl delete unavailable
}
c_pkg() {
  command -v npm >/dev/null && run npm cache clean --force
  command -v pnpm >/dev/null && run pnpm store prune
  command -v yarn >/dev/null && run yarn cache clean
  del "$H/.bun/install/cache" "$H/.gradle/caches"
  command -v brew >/dev/null && run brew cleanup -s --prune=all
}
c_builds() {
  local d
  while IFS= read -r d; do del "$d"; done < <(
    find "${DEV_ROOTS[@]}" -maxdepth 5 -type d -name .turbo -prune 2>/dev/null
    find "${DEV_ROOTS[@]}" -maxdepth 5 -type d \( -name .next -o -path '*/android/app/build' \) -prune -mtime +"$STALE_BUILD_DAYS" 2>/dev/null)
}
c_deps() {
  local d
  while IFS= read -r d; do keep "$d"; done < <(
    find "${DEV_ROOTS[@]}" -maxdepth 5 -type d \( -name node_modules -o -name Pods \) -prune -mtime +"$STALE_DEPS_DAYS" 2>/dev/null)
}
c_installers() {
  local f
  [ "$MC_FDA" = 1 ] || return 0   # Downloads is a protected folder: no prompt, just skip it
  while IFS= read -r f; do keep "$f"; done < <(
    find "$H/Downloads" -maxdepth 1 \( -name '*.dmg' -o -name '*.pkg' -o -name '*.crdownload' -o -name '*.download' \) -mtime +0 2>/dev/null)
}

before=$(free_kb)
for cat in $CATS; do   # only known words, checked above
  case "$cat" in
    all-safe) for c in caches xcode pkg builds installers; do echo "→ $c"; "c_$c"; done;;
    *) echo "→ $cat"; "c_$cat";;
  esac
done
after=$(free_kb)
if [ $DRY = 0 ]; then
  freed=$(( after - before )); [ $freed -lt 0 ] && freed=0
  qkb=0
  [ -f "$QUARANTINE/$BATCH/manifest.jsonl" ] && qkb=$("$MC_PYTHON" -I -c 'import json,sys; print(sum(json.loads(l)["kb"] for l in open(sys.argv[1])))' "$QUARANTINE/$BATCH/manifest.jsonl")
  msg="$(T Liberado Freed): $(human $freed)"
  [ "$qkb" -gt 0 ] && msg="$msg · $(T "en cuarentena $(human "$qkb") (se puede restaurar 7 días; mac-care quarantine)" "in quarantine $(human "$qkb") (can be restored for 7 days; mac-care quarantine)")"
  echo "$msg  ·  $(T "libres ahora" "free now"): $(human "$after")"
  log "clean$CATS freed $(human $freed) quarantined $(human "$qkb")"
fi
