#!/usr/bin/env bash
# Checks for a Markdown-only workspace (knowledge base, docs, support articles): markdownlint when installed, plus a built-in
# check that every relative link and #anchor in a .md file points at something that exists. Never touches the network.
# Usage: scripts/factory-docs.sh [dir]   Exit 1 on any finding, 2 on bad usage, 0 when clean.
set -u
root=${1:-.}
[ -d "$root" ] || { echo "factory-docs: not a directory: $root" >&2; exit 2; }
cd "$root" || exit 2
rc=0; n=0
files=$(find . \( -name .git -o -name node_modules -o -name vendor \) -prune -o -type f -name '*.md' -print | LC_ALL=C sort)
[ -n "$files" ] || { echo "factory-docs: no Markdown files found; nothing checked" >&2; exit 1; }
if command -v markdownlint >/dev/null 2>&1; then
  markdownlint $files || rc=1
elif command -v markdownlint-cli2 >/dev/null 2>&1; then
  markdownlint-cli2 $files || rc=1
else
  echo "factory-docs: markdownlint not installed; running the link check only (npm i -g markdownlint-cli to add lint)" >&2
fi
slug() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9 _-]//g; s/ /-/g'; }
while IFS= read -r f; do
  n=$((n+1)); dir=$(dirname "$f")
  # Links outside fenced code blocks: [text](target)
  while IFS= read -r t; do
    case "$t" in http://*|https://*|mailto:*|tel:*|'') continue;; esac
    path=${t%%#*}; frag=""; case "$t" in *'#'*) frag=${t#*#};; esac
    if [ -z "$path" ]; then tf=$f; else
      case "$path" in /*) tf=".$path";; *) tf="$dir/$path";; esac
      if [ ! -e "$tf" ]; then echo "$f: broken link: $t" >&2; rc=1; continue; fi
    fi
    if [ -n "$frag" ] && [ -f "$tf" ]; then
      case "$tf" in *.md) grep -E '^#{1,6} ' "$tf" | sed -E 's/^#+ +//' | while IFS= read -r h; do slug "$h"; echo; done | grep -qxF "$frag" || { echo "$f: broken anchor: $t" >&2; rc=1; };; esac
    fi
  done < <(awk '/^```/{c=!c; next} !c' "$f" | grep -oE '\]\([^)[:space:]]+\)' | sed -E 's/^\]\(//; s/\)$//')
done <<< "$files"
[ "$rc" = 0 ] && echo "factory-docs: $n Markdown files checked, no findings"
exit "$rc"
