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
# Never write through a symlink that leads outside the target: a cloned repo could plant one (for example
# .claude/settings.json.factory-backup -> ~/.bashrc). A symlink that stays inside the target is fine.
resolve() { # canonical path with symlinks followed; readlink -f is missing on macOS before 12.3
  readlink -f "$1" 2>/dev/null && return 0
  realpath "$1" 2>/dev/null && return 0
  perl -MCwd -e 'print Cwd::abs_path(shift)' "$1" 2>/dev/null && return 0
  if [ -d "$1" ] && [ ! -L "$1" ]; then (cd "$1" && pwd -P); return; fi
  return 1
}
real="$(resolve "$dst")" || real="$(cd "$dst" && pwd -P)"   # same resolver as safe_write, so both agree (Git Bash: readlink -f and pwd -P differ)
safe_write() { # target-relative path; true when its nearest existing ancestor (or itself) resolves inside the target
  local p="$dst/$1" r
  while [ ! -e "$p" ] && [ ! -L "$p" ]; do p="$(dirname "$p")"; done
  r="$(resolve "$p")" || return 1
  case "$r/" in "$real"/*) return 0;; *) return 1;; esac
}
refuse() { warn "$1 is, or sits inside, a symlink that points outside the target, so the installer did not write it"; echo "skipped $1 (symlink leads outside the target)"; }
has() { local t; for t in "${tool_list[@]}"; do [ "$t" = "$1" ] && return 0; done; return 1; }

copy() { # kit-relative source path, target-relative path
  local rel="$1" out="$dst/$2"
  if ! safe_write "$2" || ! safe_write "$2.factory-new"; then refuse "$2"; return; fi
  case "$2" in AGENTS.md|CLAUDE.md|GEMINI.md) # instruction files: never leave a .factory-new, link_contract wires them up instead
    if [ -e "$out" ] || [ -L "$out" ]; then echo "kept existing $2"; return; fi;; esac
  mkdir -p "$(dirname "$out")"
  if [ -e "$out" ] || [ -L "$out" ]; then
    if cmp -s "$src/$rel" "$out"; then echo "unchanged $2"
    else cp "$src/$rel" "$out.factory-new"; conflicts+=("$2"); echo "kept existing $2 (kit version: $2.factory-new, merge by hand)"; fi
  else cp "$src/$rel" "$out"; echo "installed $2"; fi
}
copy_tree() { # kit-relative dir, target-relative prefix ("" for same)
  local dir="$1" prefix="$2" f
  while read -r f; do copy "$dir/$f" "$prefix$f"; done < <(cd "$src/$dir" && find . -type f | sed 's#^\./##')
}

warnings=(); conflicts=()
warn() { warnings+=("$1"); }
append_line() { # file, line: append the line unless the file already has it, never gluing onto the last line
  local f="$1" line="$2"
  grep -qxF "$line" "$f" 2>/dev/null && return 0
  [ -s "$f" ] && [ -n "$(tail -c1 "$f")" ] && printf '\n' >> "$f"
  printf '%s\n' "$line" >> "$f"
}
# Existing contract files are never overwritten. The kit's contract always lives at .agents/open-factory.md,
# and an existing instruction file gets a pointer to it so the factory still loads.
link_contract() { # target-relative file, style: import|pointer
  local f="$dst/$1"
  [ -e "$f" ] || return 0
  safe_write "$1" || { refuse "$1"; return 0; }
  if [ -L "$f" ]; then # a symlink (e.g. CLAUDE.md -> AGENTS.md): the target is linked by its own call
    local t; t=$(readlink -f "$f" 2>/dev/null) || return 0
    [ -f "$t" ] && grep -qF "open-factory" "$t" && return 0
  fi
  cmp -s "$src/AGENTS.md" "$f" && return 0
  [ "$(cat "$f")" = "@AGENTS.md" ] && return 0
  copy AGENTS.md .agents/open-factory.md   # the kit contract, only written when an existing file needs a link to it
  if [ "$2" = import ]; then
    grep -qxF "@.agents/open-factory.md" "$f" && return 0
    append_line "$f" "@.agents/open-factory.md"
  else
    grep -qF "open-factory:start" "$f" && return 0
    printf '\n<!-- open-factory:start -->\nOpen Factory contract: read .agents/open-factory.md and follow it for all engineering work in this repo.\n<!-- open-factory:end -->\n' >> "$f"
  fi
  echo "linked $1 to .agents/open-factory.md"
}
merge_settings() { # merge the kit's .claude/settings.json into an existing one (union of deny rules, append missing hooks)
  local ex="$dst/.claude/settings.json" kit="$src/.claude/settings.json" tmp
  if [ ! -e "$ex" ]; then copy .claude/settings.json .claude/settings.json; return; fi
  if ! safe_write .claude/settings.json || ! safe_write .claude/settings.json.factory-backup || ! safe_write .claude/settings.json.factory-new; then refuse .claude/settings.json; return; fi
  for f in "$ex" "$dst/.claude/settings.local.json"; do
    [ -f "$f" ] && [ "$(jq -r '.disableAllHooks // false' "$f" 2>/dev/null)" = true ] && warn "${f#"$dst"/} sets disableAllHooks: all hooks, including the kit's guards, are OFF until you remove it"
  done
  if cmp -s "$kit" "$ex"; then echo "unchanged .claude/settings.json"; return; fi
  tmp="$(mktemp)"
  if jq -s '
      .[0] as $e | .[1] as $k |
      # old kit rules that also denied .env.example; the kit now names the real secret files instead
      ["Read(./.env.*)","Read(**/.env.*)","Edit(./.env.*)","Edit(**/.env.*)","Write(./.env.*)","Write(**/.env.*)"] as $stale |
      $e * {
        permissions: (($e.permissions // {}) * {deny: (((($e.permissions.deny // []) - $stale) + ($k.permissions.deny // [])) | unique)}),
        hooks: (reduce ($k.hooks | keys[]) as $ev (($e.hooks // {});
          # an existing kit entry (same command) gains any matcher tools the kit added since (e.g. Bash)
          ((.[$ev] // []) | map(. as $x |
              ((($k.hooks[$ev] // []) | map(select(.hooks[0].command == $x.hooks[0].command and .matcher != null)) | first) // null) as $kk
              | if $kk != null and $x.matcher != null
                then ($x.matcher | split("|")) as $a | ($kk.matcher | split("|")) as $b | .matcher = (($a + ($b - $a)) | join("|"))
                     # and any hook fields the kit added since (e.g. onFailure), without overriding values you already set
                     | .hooks |= map(if .command == $kk.hooks[0].command then (($kk.hooks[0] | del(.type, .command)) + .) else . end)
                else . end)) as $w
          # append a kit entry unless an entry with the same matcher already runs the same command (a decoy entry with
          # another matcher that merely lists the command does not count)
          | .[$ev] = ($w + [ $k.hooks[$ev][]
            | select(. as $kx | ($w | map(select(.matcher == $kx.matcher) | .hooks[]?.command) | index($kx.hooks[0].command)) == null) ])))
      }' "$ex" "$kit" > "$tmp" 2>/dev/null; then
    if cmp -s "$tmp" "$ex"; then echo "unchanged .claude/settings.json (kit guards already present)"
    else cp "$ex" "$ex.factory-backup"; cp "$tmp" "$ex"; echo "merged kit hooks and deny rules into .claude/settings.json (backup: .claude/settings.json.factory-backup)"; fi
  else
    cp "$kit" "$ex.factory-new"
    warn ".claude/settings.json is not valid JSON, so the kit's hooks and .env deny rules are NOT active. Merge .claude/settings.json.factory-new by hand."
  fi
  rm -f "$tmp"
}

if has claude && ! command -v jq >/dev/null; then echo "error: jq is required by the Claude Code hooks; install it and re-run." >&2; exit 1; fi

# One source per thing: Claude Code reads .claude/skills and .claude/rules, so a Claude-only install does not also
# get .agents/skills or rules-src. Other tools read .agents/skills; Codex and Gemini read rules-src.
nonclaude=0; for t in "${tool_list[@]}"; do [ "$t" != claude ] && nonclaude=1; done
copy AGENTS.md AGENTS.md
link_contract AGENTS.md pointer
[ "$nonclaude" = 1 ] && copy_tree .agents ".agents/"
if has codex || has gemini; then copy_tree rules-src "rules-src/"; fi
copy scripts/factory-check.sh scripts/factory-check.sh   # tool-neutral gate for CI and pre-commit
safe_exec() { local f="$dst/$1"; [ -f "$f" ] && [ ! -L "$f" ] && safe_write "$1" && chmod +x "$f"; return 0; }   # chmod only files that really live in the target
safe_exec scripts/factory-check.sh
copy scripts/pr-guard-paths.sh scripts/pr-guard-paths.sh   # land-pr / address-review protected-path gate
safe_exec scripts/pr-guard-paths.sh

if has claude; then
  copy CLAUDE.md CLAUDE.md
  link_contract CLAUDE.md import
  merge_settings
  for d in agents skills hooks rules; do copy_tree ".claude/$d" ".claude/$d/"; done
  for h in "$dst"/.claude/hooks/*.sh; do safe_exec ".claude/hooks/${h##*/}"; done
  if ! safe_write .gitignore; then refuse .gitignore
  elif touch "$dst/.gitignore" && ! grep -qxF '.claude/settings.local.json' "$dst/.gitignore"; then
    # make sure the last line ends with a newline so we never glue onto an existing entry
    [ -s "$dst/.gitignore" ] && [ -n "$(tail -c1 "$dst/.gitignore")" ] && printf '\n' >> "$dst/.gitignore"
    echo '.claude/settings.local.json' >> "$dst/.gitignore"
  fi
fi
has codex   && copy_tree dist/codex/.codex ".codex/"
has cursor  && copy_tree dist/cursor/.cursor ".cursor/"
has gemini  && { copy dist/gemini/GEMINI.md GEMINI.md; link_contract GEMINI.md import; copy_tree dist/gemini/.gemini ".gemini/"; }
has copilot && copy_tree dist/copilot/.github ".github/"

# Hook guards for the other tools: the shared wrapper (.agents/hooks/factory-guard.sh, installed above with
# .agents) runs the same guard scripts as Claude Code, so copy them beside it, plus each tool's hook config.
hook_tools=""
for t in codex cursor gemini copilot; do
  if has "$t"; then hook_tools="$hook_tools $t"; copy_tree "adapters/hooks/$t" ""; fi
done
if [ -n "$hook_tools" ]; then
  for h in secret-guard rust-panic-check fmt-check; do copy ".claude/hooks/$h.sh" ".agents/hooks/$h.sh"; done
  for h in "$dst"/.agents/hooks/*.sh; do safe_exec ".agents/hooks/${h##*/}"; done
  command -v jq >/dev/null || warn "jq is required by the hook guards; install it (without it the secret guard blocks file access, and on Copilot every tool call)."
fi
if [ -n "$hook_tools" ]; then
  for t in $hook_tools; do
    case "$t" in codex) c=.codex/hooks.json;; cursor) c=.cursor/hooks.json;; gemini) c=.gemini/settings.json;; copilot) c=.github/hooks/open-factory.json;; esac
    [ -e "$dst/$c.factory-new" ] && warn "$t hook guards are NOT active: your $c already exists; merge $c.factory-new into it."
  done
fi
for f in "${conflicts[@]:-}"; do
  case "$f" in
    .agents/open-factory.md) warn "your $f differs from the kit's contract, so the kit's contract is not what is loaded; review $f.factory-new";;
    .agents/hooks/*) warn "your $f differs from the kit's, so the kit's hook wrapper or guard is not what runs; review $f.factory-new";;
    .claude/hooks/*) warn "your $f differs from the kit's, so the kit's guard is not what runs; review $f.factory-new";;
    AGENTS.md|CLAUDE.md|GEMINI.md) ;; # handled by link_contract
  esac
done
if [ ${#warnings[@]} -gt 0 ]; then
  echo "" >&2; echo "WARNING: the install is incomplete:" >&2
  for w in "${warnings[@]}"; do echo "  - $w" >&2; done
fi
echo "Done ($tools). Hook guards installed for:$(has claude && echo -n " claude")${hook_tools:- (no other tools)} (see adapters/README.md for what each enforces)."
if git -C "$dst" rev-parse --git-dir >/dev/null 2>&1; then
  kit=(); for p in AGENTS.md CLAUDE.md GEMINI.md .agents .claude .codex .cursor .gemini .github/instructions .github/agents .github/hooks rules-src scripts/factory-check.sh scripts/pr-guard-paths.sh .gitignore; do [ -e "$dst/$p" ] && kit+=("$p"); done
  echo "Next: commit the kit on its own (cd $dst && git add ${kit[*]} && git commit -m 'Add Open Factory'), then start your tool and describe an outcome."
else
  echo "Next: start your tool in $dst and describe an outcome."
fi
