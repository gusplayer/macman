# Sourced: MC_LANG (es|en) and T, which picks a text. The same order as i18n.py: whoever runs it (the
# app), what the user picked in the app (settings.sh), the system's. English for any other language.
mc_match() { # languages, the preferred one first
  local l
  for l in "$@"; do case "$l" in es|es[-_]*) echo es; return;; en|en[-_]*) echo en; return;; esac; done
  echo en
}
case "$MC_LANG" in es|en) ;; *)
  MC_LANG=$(sed -nE "s/^[[:space:]]*(export[[:space:]]+)?MC_LANG=[\"']?(es|en)?[\"']?[[:space:]]*$/\2/p" "$HOME/Library/Application Support/mac-care/settings.sh" 2>/dev/null | tail -1)
  # shellcheck disable=SC2046   # one word per language
  [ -n "$MC_LANG" ] || MC_LANG=$(mc_match $(defaults read -g AppleLanguages 2>/dev/null | tr -d '(),"'));;
esac
export MC_LANG
# T "texto en español" "text in English"
T() { if [ "$MC_LANG" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
