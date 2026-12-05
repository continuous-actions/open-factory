#!/usr/bin/env bash
# Install the Open Factory kit into a target project.
# Usage: ./install.sh [--tool claude,codex,cursor,gemini,copilot|all|auto] [target-dir]
# Never overwrites: existing files are kept and the kit's version is written beside them as *.factory-new.
set -euo pipefail
src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tools=auto; dst=.
while [ $# -gt 0 ]; do
  case "$1" in
    --tool) tools="${2:?--tool needs a value}"; shift 2;;
    --tool=*) tools="${1#--tool=}"; shift;;
    -h|--help) sed -n 2,4p "$0"; exit 0;;
    -*) echo "unknown option: $1" >&2; exit 1;;
    *) dst="$1"; shift;;
  esac
done
dst="$(cd "$dst" && pwd)"
[ "$src" = "$dst" ] && { echo "Target is the kit itself; pass a project directory." >&2; exit 1; }

if [ "$tools" = auto ]; then
  tools=""
  for t in claude codex cursor gemini; do
    if command -v "$t" >/dev/null 2>&1 || [ -d "$dst/.$t" ]; then tools="$tools,$t"; fi
  done
  [ -d "$dst/.github" ] && [ -d "$dst/.github/instructions" ] && tools="$tools,copilot"
  tools="${tools#,}"; [ -n "$tools" ] || tools=claude
  echo "auto-detected tools: $tools"
elif [ "$tools" = all ]; then tools=claude,codex,cursor,gemini,copilot; fi
IFS=, read -r -a tool_list <<< "$tools"
for t in "${tool_list[@]}"; do
  case "$t" in claude|codex|cursor|gemini|copilot) ;; *) echo "unknown tool: $t (use claude,codex,cursor,gemini,copilot,all,auto)" >&2; exit 1;; esac
done
has() { local t; for t in "${tool_list[@]}"; do [ "$t" = "$1" ] && return 0; done; return 1; }

copy() { # kit-relative source path, target-relative path
  local rel="$1" out="$dst/$2"
  mkdir -p "$(dirname "$out")"
  if [ -e "$out" ] || [ -L "$out" ]; then
    if cmp -s "$src/$rel" "$out"; then echo "unchanged $2"
    else cp "$src/$rel" "$out.factory-new"; echo "kept existing $2 (kit version: $2.factory-new, merge by hand)"; fi
  else cp "$src/$rel" "$out"; echo "installed $2"; fi
}
copy_tree() { # kit-relative dir, target-relative prefix ("" for same)
  local dir="$1" prefix="$2" f
  while read -r f; do copy "$dir/$f" "$prefix$f"; done < <(cd "$src/$dir" && find . -type f | sed 's#^\./##')
}

if has claude && ! command -v jq >/dev/null; then echo "error: jq is required by the Claude Code hooks; install it and re-run." >&2; exit 1; fi

# Portable core, always installed
copy AGENTS.md AGENTS.md
copy_tree .agents ".agents/"
copy_tree rules-src "rules-src/"

if has claude; then
  copy CLAUDE.md CLAUDE.md
  copy .claude/settings.json .claude/settings.json
  for d in agents skills hooks rules; do copy_tree ".claude/$d" ".claude/$d/"; done
  chmod +x "$dst"/.claude/hooks/*.sh 2>/dev/null || true
  touch "$dst/.gitignore"
  if ! grep -qxF '.claude/settings.local.json' "$dst/.gitignore"; then
    # make sure the last line ends with a newline so we never glue onto an existing entry
    [ -s "$dst/.gitignore" ] && [ -n "$(tail -c1 "$dst/.gitignore")" ] && printf '\n' >> "$dst/.gitignore"
    echo '.claude/settings.local.json' >> "$dst/.gitignore"
  fi
fi
has codex   && copy_tree dist/codex/.codex ".codex/"
has cursor  && copy_tree dist/cursor/.cursor ".cursor/"
has gemini  && { copy dist/gemini/GEMINI.md GEMINI.md; copy_tree dist/gemini/.gemini ".gemini/"; }
has copilot && copy_tree dist/copilot/.github ".github/"

# Hook guards for the other tools: the shared wrapper (.agents/hooks/factory-guard.sh, installed above with
# .agents) runs the same guard scripts as Claude Code, so copy them beside it, plus each tool's hook config.
hook_tools=""
for t in codex cursor gemini copilot; do
  if has "$t"; then hook_tools="$hook_tools $t"; copy_tree "adapters/hooks/$t" ""; fi
done
if [ -n "$hook_tools" ]; then
  for h in secret-guard rust-panic-check fmt-check; do copy ".claude/hooks/$h.sh" ".agents/hooks/$h.sh"; done
  chmod +x "$dst"/.agents/hooks/*.sh 2>/dev/null || true
  command -v jq >/dev/null || echo "warning: jq is required by the hook guards; install it (without it the secret guard blocks file access, and on Copilot every tool call)."
fi
if [ -n "$hook_tools" ]; then
  for t in $hook_tools; do
    case "$t" in codex) c=.codex/hooks.json;; cursor) c=.cursor/hooks.json;; gemini) c=.gemini/settings.json;; copilot) c=.github/hooks/open-factory.json;; esac
    [ -e "$dst/$c.factory-new" ] && echo "warning: $t hook guards are NOT active: $c already existed; merge $c.factory-new into it."
  done
fi
echo "Done ($tools). Hook guards installed for:$(has claude && echo -n " claude")${hook_tools:- (no other tools)} (see adapters/README.md for what each enforces)."
