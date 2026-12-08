#!/usr/bin/env bash
# Checks for a Markdown-only workspace (knowledge base, docs, support articles): markdownlint when installed, plus a built-in
# check that every relative link and #anchor in a .md file points at something that exists. Never touches the network.
# Usage: scripts/factory-docs.sh [dir]   Exit 1 on any finding, 2 on bad usage, 0 when clean.
set -u
root=${1:-.}
[ -d "$root" ] || { echo "factory-docs: not a directory: $root" >&2; exit 2; }
cd "$root" || exit 2
rc=0; n=0
files=(); while IFS= read -r -d '' f; do files+=("$f"); done < <(find . \( -name .git -o -name node_modules -o -name vendor -o -name target -o -name .venv -o -name venv -o -name dist -o -name build -o -name .tox -o -name __pycache__ \) -prune -o -type f -name '*.md' -print0 | LC_ALL=C sort -z)
[ "${#files[@]}" -gt 0 ] || { echo "factory-docs: no Markdown files found; nothing checked" >&2; exit 1; }
if command -v markdownlint >/dev/null 2>&1; then
  printf '%s\0' "${files[@]}" | xargs -0 markdownlint -- || rc=1
elif command -v markdownlint-cli2 >/dev/null 2>&1; then
  printf '%s\0' "${files[@]}" | xargs -0 markdownlint-cli2 || rc=1
else
  echo "factory-docs: markdownlint not installed; running the link check only (npm i -g markdownlint-cli to add lint)" >&2
fi
slug() { printf '%s' "$1" | sed -E 's/[[:space:]]+#+[[:space:]]*$//; s/[[:space:]]+$//; s/\[([^]]*)\]\([^)]*\)/\1/g' | tr '[:upper:]' '[:lower:]' | sed -E 's/[^[:alnum:] _-]//g; s/ /-/g'; }
# Anchors a file offers: headings outside code fences (GitHub-style, with -1, -2 for repeats) and explicit id/name attributes.
anchors() { awk '/^(```|~~~)/{c=!c; next} !c && /^#{1,6} /' "$1" | sed -E 's/^#+ +//' | while IFS= read -r h; do slug "$h"; echo; done | awk 'NF{n=seen[$0]++; print (n? $0 "-" n : $0)}'; grep -oE '(id|name)="[^"]+"' "$1" | sed -E 's/^[a-z]+="//; s/"$//'; }
skipped=0
for f in "${files[@]}"; do
  n=$((n+1)); dir=$(dirname "$f")
  # Inline links and images outside fenced code: [text](target) and [text](target "title"); <target> form allowed
  while IFS= read -r t; do
    t=${t#<}; t=${t%>}
    case "$t" in ''|[a-zA-Z]*:*|//*) continue;; esac
    t=${t%%\?*}
    path=${t%%#*}; frag=""; case "$t" in *'#'*) frag=${t#*#};; esac
    path=$(printf '%b' "${path//%/\\x}")
    if [ -z "$path" ]; then tf=$f; else
      case "$path" in /*) tf=".$path";; *) tf="$dir/$path";; esac
      if [ ! -e "$tf" ]; then echo "$f: broken link: $t" >&2; rc=1; continue; fi
    fi
    if [ -n "$frag" ] && [ -f "$tf" ]; then
      case "$tf" in *.md) anchors "$tf" | grep -qxF "$frag" || { echo "$f: broken anchor: $t" >&2; rc=1; };; esac
    fi
  done < <(awk '/^(```|~~~)/{c=!c; next} !c' "$f" | grep -oE '\]\((<[^>]+>|[^)[:space:]]+)([[:space:]]+"[^"]*")?\)' | sed -E 's/^\]\(//; s/\)$//; s/[[:space:]]+"[^"]*"$//')
  # Forms this script does not follow are counted, never silently passed
  c=$(awk '/^(```|~~~)/{c=!c; next} !c' "$f" | grep -cE '^\[[^]]+\]:|<(a|img)[[:space:]][^>]*(href|src)=' || true)
  skipped=$((skipped+c))
done
[ "$skipped" = 0 ] || echo "factory-docs: $skipped reference-style or HTML links were not checked" >&2
[ "$rc" = 0 ] && echo "factory-docs: $n Markdown files checked, no findings"
exit "$rc"
