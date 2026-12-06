#!/usr/bin/env bash
# Parity for the manifest lifecycle: install, update from a changed kit, uninstall and --workflow must leave identical
# trees (including .open-factory/manifest.json) whether done by install.sh or install.ps1. Usage: bash tests/parity-lifecycle.sh
set -u
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v jq >/dev/null || { echo "FAIL jq is required"; exit 1; }
shells=(); for s in ${PARITY_SHELLS:-pwsh powershell}; do command -v "$s" >/dev/null && shells+=("$s"); done
[ ${#shells[@]} -gt 0 ] || { echo "FAIL no PowerShell found"; exit 1; }
winpath() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else printf '%s' "$1"; fi; }
fail=0
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
k2="$tmp/kit2"; mkdir -p "$k2"; (cd "$kit" && tar --exclude=.git -cf - .) | (cd "$k2" && tar xf -)
printf '\n<!-- kit v2 -->\n' >> "$k2/.claude/agents/rust-specialist.md"
printf '\n<!-- kit v2 -->\n' >> "$k2/.claude/agents/test-engineer.md"
printf '\n<!-- kit v2 -->\n' >> "$k2/AGENTS.md"
jq '.permissions.deny += ["Read(./zzz-secret)"]' "$k2/.claude/settings.json" > "$k2/s.json" && mv "$k2/s.json" "$k2/.claude/settings.json"
sh_run() { bash "$1/install.sh" "${@:2}" >/dev/null 2>&1; }
ps_run() { local ps="$1" k="$2" d="$3"; shift 3; "$ps" -NoProfile -ExecutionPolicy Bypass -File "$(winpath "$k/install.ps1")" "$(winpath "$d")" "$@" >/dev/null 2>&1; }
setup() { # name dir
  case "$1" in
    plain) ;;
    crlf) mkdir -p "$2"; printf '# mine\r\n' > "$2/AGENTS.md"; printf 'x\r\n' > "$2/CLAUDE.md"; printf 'target\r\n' > "$2/.gitignore";;
    mine) mkdir -p "$2/.claude"; printf '# mine\n' > "$2/AGENTS.md"; printf 'x\n' > "$2/CLAUDE.md"; printf 'target\n' > "$2/.gitignore"; printf '{"permissions":{"deny":["Bash(rm -rf /)"]}}\n' > "$2/.claude/settings.json";;
  esac
}
for ps in "${shells[@]}"; do
for fx in plain mine crlf; do
  for tool in claude all; do
    name="$ps/$fx/$tool"
    a=$(mktemp -d); b=$(mktemp -d); setup "$fx" "$a"; setup "$fx" "$b"
    step() { # label, then runs the same step on both trees and compares
      local label="$1"; shift
      sh_run "$KA" "$@" "$a"; ra=$?
      ps_run "$ps" "$KB" "$b" "${@}"; rb=$?
      if [ "$ra" != "$rb" ]; then echo "FAIL $name $label exit codes differ (sh=$ra ps1=$rb)"; fail=1; return 1; fi
      if d=$(diff -r "$a" "$b" 2>&1); then echo "ok   $name $label"; else echo "FAIL $name $label trees differ:"; echo "$d" | head -20; fail=1; return 1; fi
    }
    # sh_run takes: kitdir then args; reorder so the target comes last for both
    KA="$kit"; KB="$kit"
    step "install" --tool "$tool" || { rm -rf "$a" "$b"; continue; }
    printf '\n<!-- my edit -->\n' >> "$a/.claude/agents/test-engineer.md"; printf '\n<!-- my edit -->\n' >> "$b/.claude/agents/test-engineer.md"
    KA="$k2"; KB="$k2"
    step "update from a changed kit" --tool "$tool"
    KA="$kit"; KB="$kit"
    step "workflow opt-in" --tool "$tool" --workflow
    if [ "$fx" = plain ] && [ "$tool" = all ]; then # a modified hook config: it and the guard scripts it runs are kept
      printf ' ' >> "$a/.claude/settings.json"; printf ' ' >> "$b/.claude/settings.json"
    fi
    step "uninstall" --uninstall
    rm -rf "$a" "$b"
  done
done
done

# brownfield settings.json: same-kit re-run, changed-kit update, and edit then update then uninstall
for ps in "${shells[@]}"; do
  for scen in rerun update edit nobackup kitedit; do
    name="$ps/brownfield/$scen"
    a=$(mktemp -d); b=$(mktemp -d); fxs=mine; [ "$scen" = kitedit ] && fxs=plain; setup "$fxs" "$a"; setup "$fxs" "$b"
    step() {
      local label="$1"; shift
      sh_run "$KA" "$@" "$a"; ra=$?
      ps_run "$ps" "$KB" "$b" "${@}"; rb=$?
      if [ "$ra" != "$rb" ]; then echo "FAIL $name $label exit codes differ (sh=$ra ps1=$rb)"; fail=1; return 1; fi
      if d=$(diff -r "$a" "$b" 2>&1); then echo "ok   $name $label"; else echo "FAIL $name $label trees differ:"; echo "$d" | head -20; fail=1; return 1; fi
    }
    KA="$kit"; KB="$kit"
    step "install" --tool claude || { rm -rf "$a" "$b"; continue; }
    case "$scen" in
      rerun) step "re-run with the same kit" --tool claude;;
      update) KA="$k2"; KB="$k2"; step "update from a changed kit" --tool claude;;
      edit)
        for t in "$a" "$b"; do jq '.permissions.allow = ["Bash(ls)"]' "$t/.claude/settings.json" > "$tmp/e.json" && cp "$tmp/e.json" "$t/.claude/settings.json"; done
        KA="$k2"; KB="$k2"; step "update after a settings edit" --tool claude;;
      nobackup)
        rm -f "$a/.claude/settings.json.factory-backup" "$b/.claude/settings.json.factory-backup"
        step "re-run after the backup went missing" --tool claude;;
      kitedit) # you edit the kit's own settings.json, then re-run: no backup of the kit's own hooks
        for t in "$a" "$b"; do jq '.permissions.allow = ["Bash(ls)"]' "$t/.claude/settings.json" > "$tmp/e.json" && cp "$tmp/e.json" "$t/.claude/settings.json"; done
        step "re-run after editing the kit's settings.json" --tool claude;;
    esac
    KA="$kit"; KB="$kit"
    step "uninstall" --uninstall
    rm -rf "$a" "$b"
  done
done
exit $fail
