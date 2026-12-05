#!/usr/bin/env bash
# Install the Open Factory kit into a target Rust project.
# Usage: ./install.sh [target-dir]   (default: current directory)
# Never overwrites: existing files are kept and the kit's version is written beside them as *.factory-new.
set -euo pipefail
src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dst="$(cd "${1:-.}" && pwd)"
[ "$src" = "$dst" ] && { echo "Target is the kit itself; pass a project directory." >&2; exit 1; }
command -v jq >/dev/null || { echo "error: jq is required by the hooks; install it and re-run." >&2; exit 1; }
copy() { # rel path
  local rel="$1" out="$dst/$1"
  mkdir -p "$(dirname "$out")"
  if [ -e "$out" ] || [ -L "$out" ]; then
    if cmp -s "$src/$rel" "$out"; then echo "unchanged $rel"
    else cp "$src/$rel" "$out.factory-new"; echo "kept existing $rel (kit version: $rel.factory-new, merge by hand)"; fi
  else cp "$src/$rel" "$out"; echo "installed $rel"; fi
}
for f in CLAUDE.md .claude/settings.json; do copy "$f"; done
(cd "$src" && find .claude/agents .claude/skills .claude/hooks .claude/rules -type f) | while read -r f; do copy "$f"; done
chmod +x "$dst"/.claude/hooks/*.sh 2>/dev/null || true
touch "$dst/.gitignore"
if ! grep -qxF '.claude/settings.local.json' "$dst/.gitignore"; then
  # ensure the last line ends with a newline before appending, so we never glue onto an existing entry
  [ -s "$dst/.gitignore" ] && [ -n "$(tail -c1 "$dst/.gitignore")" ] && printf '\n' >> "$dst/.gitignore"
  echo '.claude/settings.local.json' >> "$dst/.gitignore"
fi
echo "Done. Start Claude Code in $dst and describe what you want built."
