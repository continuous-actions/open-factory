#!/usr/bin/env bash
# Parity: install.sh and install.ps1 must produce identical trees on the same fixtures.
# Needs bash, jq and pwsh (or powershell). Usage: bash tests/parity.sh
set -u
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ps=$(command -v pwsh || command -v powershell) || { echo "no PowerShell found"; exit 1; }
winpath() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else printf '%s' "$1"; fi; }
fail=0
fixture() { # name dir
  case "$1" in
    empty) ;;
    existing) printf 'mine\n' > "$2/CLAUDE.md"; printf '.env' > "$2/.gitignore"; mkdir -p "$2/.claude"; printf '{}' > "$2/.claude/settings.json";;
    detected) mkdir -p "$2/.cursor" "$2/.github/instructions";;
    contracts) printf '# mine\n' > "$2/AGENTS.md"; printf '# mine\n' > "$2/GEMINI.md"; printf 'x\n' > "$2/CLAUDE.md";;
    settings) mkdir -p "$2/.claude"; printf '{"permissions":{"deny":["Bash(rm -rf /)"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo hi"}]}]}}\n' > "$2/.claude/settings.json";;
    badjson) mkdir -p "$2/.claude" "$2/.codex"; printf '{ nope' > "$2/.claude/settings.json"; printf '{}' > "$2/.codex/hooks.json";;
  esac
}
for fx in empty existing detected contracts settings badjson; do
  for tool in claude codex cursor gemini copilot all auto; do
    a=$(mktemp -d); b=$(mktemp -d)
    fixture "$fx" "$a"; fixture "$fx" "$b"
    bash "$kit/install.sh" --tool "$tool" "$a" >/dev/null 2>&1; rc_a=$?
    "$ps" -NoProfile -ExecutionPolicy Bypass -File "$(winpath "$kit/install.ps1")" "$(winpath "$b")" -Tool "$tool" >/dev/null 2>&1; rc_b=$?
    if [ "$rc_a" != "$rc_b" ]; then echo "FAIL $fx/$tool exit codes differ (sh=$rc_a ps1=$rc_b)"; fail=1; rm -rf "$a" "$b"; continue; fi
    if d=$(diff -r "$a" "$b" 2>&1); then echo "ok   $fx/$tool"; else echo "FAIL $fx/$tool trees differ:"; echo "$d" | head -20; fail=1; fi
    rm -rf "$a" "$b"
  done
done
exit $fail
