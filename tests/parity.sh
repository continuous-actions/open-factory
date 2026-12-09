#!/usr/bin/env bash
# Parity: install.sh and install.ps1 must produce identical trees, warnings and exit codes on the same fixtures,
# on a first and a second run. Needs bash, jq and pwsh and/or powershell. Usage: bash tests/parity.sh
set -u
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v jq >/dev/null || { echo "FAIL jq is required for the parity test"; exit 1; }
shells=(); for s in ${PARITY_SHELLS:-pwsh powershell}; do command -v "$s" >/dev/null && shells+=("$s"); done
[ ${#shells[@]} -gt 0 ] || { echo "FAIL no PowerShell found"; exit 1; }
winpath() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else printf '%s' "$1"; fi; }
warn_block() { grep -E '^(WARNING: the install is incomplete|  - )' | sed 's/\r$//'; }
fail=0
fixture() { # name dir
  d="$2"
  case "$1" in
    empty) ;;
    existing) printf 'mine\n' > "$d/CLAUDE.md"; printf '.env' > "$d/.gitignore"; mkdir -p "$d/.claude"; printf '{}' > "$d/.claude/settings.json";;
    detected) mkdir -p "$d/.cursor" "$d/.github/instructions";;
    contracts) printf '# mine\n' > "$d/AGENTS.md"; printf '# mine\n' > "$d/GEMINI.md"; printf 'x\n' > "$d/CLAUDE.md";;
    atagents) printf '@AGENTS.md\n' > "$d/CLAUDE.md"; printf '@AGENTS.md\n' > "$d/GEMINI.md";;
    linked) printf '# mine\n<!-- open-factory:start -->\nx\n<!-- open-factory:end -->\n' > "$d/AGENTS.md"; printf '@.agents/open-factory.md\n' > "$d/CLAUDE.md";;
    settings) mkdir -p "$d/.claude"; printf '{"permissions":{"deny":["Bash(rm -rf /)"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo hi"}]}]}}\n' > "$d/.claude/settings.json";;
    kitsettings) mkdir -p "$d/.claude"; cp "$kit/.claude/settings.json" "$d/.claude/settings.json";;
    arrayjson) mkdir -p "$d/.claude"; printf '[]' > "$d/.claude/settings.json";;
    badjson) mkdir -p "$d/.claude" "$d/.codex"; printf '{ nope' > "$d/.claude/settings.json"; printf '{}' > "$d/.codex/hooks.json";;
    hookconf) mkdir -p "$d/.cursor" "$d/.gemini" "$d/.github/hooks"; printf '{}' > "$d/.cursor/hooks.json"; printf '{}' > "$d/.gemini/settings.json"; printf '{}' > "$d/.github/hooks/open-factory.json";;
    modhooks) mkdir -p "$d/.claude/hooks" "$d/.agents/hooks"; printf '#!/bin/sh\n' > "$d/.claude/hooks/secret-guard.sh"; printf '#!/bin/sh\n' > "$d/.agents/hooks/factory-guard.sh"; printf 'mine\n' > "$d/.agents/open-factory.md";;
    barepy) printf '[project]\nname="x"\n' > "$d/pyproject.toml"; printf 'x = 1\n' > "$d/a.py";;
    gitignore) printf 'target\n.claude/settings.local.json\n' > "$d/.gitignore";;
  esac
}
tools=(claude codex cursor gemini copilot all auto "claude,codex" "copilot,codex")
for ps in "${shells[@]}"; do
for fx in ${PARITY_FIXTURES:-empty existing detected contracts atagents linked settings kitsettings arrayjson badjson hookconf modhooks gitignore barepy}; do
  for tool in "${tools[@]}"; do
    a=$(mktemp -d); b=$(mktemp -d); name="$ps/$fx/$tool"
    fixture "$fx" "$a"; fixture "$fx" "$b"
    out_a=""; out_b=""; rc_a=0; rc_b=0
    for run in 1 2; do
      out_a=$(bash "$kit/install.sh" --tool "$tool" "$a" 2>&1); rc_a=$?
      out_b=$("$ps" -NoProfile -ExecutionPolicy Bypass -File "$(winpath "$kit/install.ps1")" "$(winpath "$b")" -Tool "$tool" 2>&1); rc_b=$?
      [ "$rc_a" = "$rc_b" ] || break
      [ "$rc_a" = 0 ] || break
      if [ "$(printf '%s\n' "$out_a" | warn_block)" != "$(printf '%s\n' "$out_b" | warn_block)" ]; then
        echo "FAIL $name run $run warnings differ:"; diff <(printf '%s\n' "$out_a" | warn_block) <(printf '%s\n' "$out_b" | warn_block) | head -10; fail=1
      fi
    done
    if [ "$rc_a" != "$rc_b" ]; then echo "FAIL $name exit codes differ (sh=$rc_a ps1=$rc_b)"; fail=1; rm -rf "$a" "$b"; continue; fi
    if [ "$rc_a" != 0 ]; then echo "FAIL $name installer failed (rc=$rc_a): $(printf '%s' "$out_a" | tail -2)"; fail=1; rm -rf "$a" "$b"; continue; fi
    if [ ! -f "$a/AGENTS.md" ] || [ ! -f "$b/AGENTS.md" ]; then echo "FAIL $name installed nothing"; fail=1; rm -rf "$a" "$b"; continue; fi
    if d=$(diff -r "$a" "$b" 2>&1); then echo "ok   $name"; else echo "FAIL $name trees differ:"; echo "$d" | head -20; fail=1; fi
    rm -rf "$a" "$b"
  done
done
# error paths: both installers must refuse with exit 1
for args in "bogus" "codex,auto" "claude,all"; do
  d=$(mktemp -d)
  bash "$kit/install.sh" --tool "$args" "$d" >/dev/null 2>&1; ra=$?
  "$ps" -NoProfile -ExecutionPolicy Bypass -File "$(winpath "$kit/install.ps1")" "$(winpath "$d")" -Tool "$args" >/dev/null 2>&1; rb=$?
  if [ "$ra" = 1 ] && [ "$rb" = 1 ]; then echo "ok   $ps/refuses --tool $args"; else echo "FAIL $ps/--tool $args exit codes sh=$ra ps1=$rb (want 1/1)"; fail=1; fi
  rm -rf "$d"
done
bash "$kit/install.sh" --tool claude "$kit" >/dev/null 2>&1; ra=$?
"$ps" -NoProfile -ExecutionPolicy Bypass -File "$(winpath "$kit/install.ps1")" "$(winpath "$kit")" -Tool claude >/dev/null 2>&1; rb=$?
if [ "$ra" = 1 ] && [ "$rb" = 1 ]; then echo "ok   $ps/refuses the kit itself"; else echo "FAIL $ps/kit itself sh=$ra ps1=$rb"; fail=1; fi
done
exit $fail
