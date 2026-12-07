#!/usr/bin/env bash
# Stop: when non-Rust source changed since HEAD (tracked diff + untracked files) for a stack that
# scripts/factory-stack.sh detects (node, python, go, java), run its fast checks:
#   bash scripts/factory-stack.sh --run --quick --no-rust   (lint, typecheck, format; never tests, installs or network)
# and block (exit 2, last 40 lines on stderr) when they fail, so the agent fixes them before it stops.
# Rust is left to fmt-check.sh. Nothing happens when only Rust (or nothing) changed or factory-stack.sh is not installed.
# OPEN_FACTORY_STOP_CHECKS (space separated, shared with fmt-check.sh): unset means "test stack" (this check on);
#   a list without "stack", "" or "none" turns it off.
# OPEN_FACTORY_STOP_TIMEOUT (seconds, default 300): a run that takes longer is reported but never blocks.
# The working copy of scripts/factory-stack.sh runs, so the hook refuses to run (exit 0, says why) when that script
# or .factory/stack.conf is itself among the changed files: an agent cannot rewrite the check it is judged by.
# Retry bound as in fmt-check.sh: after 3 blocks in a row (stop_hook_active) the agent is let stop.
checks=${OPEN_FACTORY_STOP_CHECKS-test stack}
case " $checks " in *" stack "*) ;; *) exit 0;; esac
command -v jq >/dev/null || { echo "open-factory hook: jq is missing, so the Stop-time stack check did not run" >&2; exit 0; }
in=$(cat)
active=$(printf '%s' "$in" | jq -r '.stop_hook_active // false' 2>/dev/null)
cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0
proj=$PWD
command -v git >/dev/null || exit 0
top=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -f scripts/factory-stack.sh ] || exit 0
pre=$(git rev-parse --show-prefix 2>/dev/null) || pre=""   # project dir relative to the repo top, with a trailing /
if git rev-parse --verify -q HEAD >/dev/null 2>&1; then
  changed=$({ git -C "$top" -c core.quotePath=false diff --name-only --no-renames HEAD 2>/dev/null; git -C "$top" -c core.quotePath=false ls-files --others --exclude-standard 2>/dev/null; } | sort -u)
else   # no commit yet: everything is new
  changed=$({ git -C "$top" -c core.quotePath=false ls-files 2>/dev/null; git -C "$top" -c core.quotePath=false ls-files --others --exclude-standard 2>/dev/null; } | sort -u)
fi
[ -n "$changed" ] || exit 0

# Which stacks have changed source? (extensions and manifests per stack; Rust files are fmt-check.sh's job)
want=""
addw() { case " $want " in *" $1 "*) ;; *) want="$want $1";; esac; }
while IFS= read -r f; do
  case "$f" in
    */node_modules/*|node_modules/*|*/.venv/*|.venv/*|*/vendor/*|vendor/*|*/dist/*|dist/*|*/build/*|build/*|*/target/*|target/*) continue;;
  esac
  b=${f##*/}
  case "$b" in
    *.ts|*.tsx|*.mts|*.cts|*.js|*.jsx|*.mjs|*.cjs|*.vue|*.svelte|package.json|tsconfig*.json) addw node;;
    *.py|*.pyi|pyproject.toml|setup.cfg|requirements*.txt) addw python;;
    *.go|go.mod) addw go;;
    *.java|*.kt|*.kts|*.groovy|pom.xml) addw java;;
  esac
done <<EOF
$changed
EOF
[ -n "$want" ] || exit 0

# The check must not be judged by a copy the agent just rewrote (deletions count: the diff includes them).
while IFS= read -r f; do
  case "$f" in
    "${pre}scripts/factory-stack.sh"|"${pre}.factory/stack.conf"|"${pre}.factory")
      echo "open-factory hook: stack check not run: $f is new, changed or deleted since HEAD, and the hook will not judge your work with a check that was edited in the same change. Revert it, or have a human review and commit it; then the check runs again." >&2
      exit 0;;
  esac
done <<EOF
$changed
EOF
for f in scripts/factory-stack.sh .factory/stack.conf; do   # an ignored, untracked copy is not in the list above
  if [ -e "$f" ] && ! git ls-files --error-unmatch -- "$f" >/dev/null 2>&1; then
    echo "open-factory hook: stack check not run: $f is not committed (untracked or git-ignored), and the hook will not judge your work with a check nobody reviewed. Have a human review and commit it." >&2
    exit 0
  fi
done
if [ -L scripts/factory-stack.sh ] || [ -L .factory ] || [ -L .factory/stack.conf ]; then
  echo "open-factory hook: stack check not run: scripts/factory-stack.sh or .factory/stack.conf is a symlink." >&2; exit 0
fi

# Only run when factory-stack.sh detects one of those stacks (or the owner added custom checks in stack.conf).
list=$(bash scripts/factory-stack.sh --list --quick --no-rust 2>/dev/null </dev/null) || {
  echo "open-factory hook: scripts/factory-stack.sh --list failed, so the Stop-time stack check did not run; run it by hand to see why." >&2; exit 0; }
hit=0
while IFS=$'\t' read -r st _; do
  [ -n "$st" ] || continue
  case " $want custom " in *" $st "*) hit=1;; esac
done <<EOF
$list
EOF
[ "$hit" = 1 ] || exit 0

# Retry bound, same scheme as fmt-check.sh (own counter file, so the two hooks never cut each other short).
od="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/open-factory-$(id -u 2>/dev/null || echo 0)"
mkdir -m 700 "$od" 2>/dev/null || true
if [ -d "$od" ] && [ ! -L "$od" ] && [ -O "$od" ]; then cnt="$od/stack-$(printf '%s' "$proj" | cksum | cut -d' ' -f1)"; else cnt=""; fi
n=0; [ -n "$cnt" ] && [ -f "$cnt" ] && [ ! -L "$cnt" ] && n=$(cat "$cnt" 2>/dev/null)
case "$n" in ''|*[!0-9]*) n=0;; esac
[ "$active" = "true" ] || { n=0; [ -n "$cnt" ] && rm -f "$cnt"; }
if [ "$active" = "true" ] && [ "$n" -ge 3 ]; then
  [ -n "$cnt" ] && rm -f "$cnt"
  echo "open-factory hook: stack checks still fail after 3 attempts; letting you stop. Report the failure to the user." >&2; exit 0
fi
if [ -z "$cnt" ] && [ "$active" = "true" ]; then echo "open-factory hook: no writable state directory, so the retry stop is not enforced." >&2; exit 0; fi

tmo=${OPEN_FACTORY_STOP_TIMEOUT:-300}
case "$tmo" in ''|*[!0-9]*) tmo=300;; esac
out=$(mktemp "${TMPDIR:-/tmp}/open-factory-stack.XXXXXX" 2>/dev/null) || { echo "open-factory hook: mktemp failed, so the Stop-time stack check did not run" >&2; exit 0; }
trap 'rm -f "$out"' EXIT
tb=""; for c in timeout gtimeout; do command -v "$c" >/dev/null && "$c" --version 2>/dev/null | grep -q GNU && { tb=$c; break; }; done
if [ -n "$tb" ]; then "$tb" -k 5 "$tmo" bash scripts/factory-stack.sh --run --quick --no-rust </dev/null >"$out" 2>&1; rc=$?
else bash scripts/factory-stack.sh --run --quick --no-rust </dev/null >"$out" 2>&1; rc=$?; fi
case "$rc" in
  0) [ -n "$cnt" ] && rm -f "$cnt"; exit 0;;
  124|137)
    echo "open-factory hook: stack checks (factory-stack.sh --run --quick) exceeded ${tmo}s and were stopped; not enforced. Run them yourself and report the result, or raise OPEN_FACTORY_STOP_TIMEOUT." >&2
    exit 0;;
esac
[ -n "$cnt" ] && [ ! -L "$cnt" ] && echo $((n + 1)) > "$cnt" 2>/dev/null
{
  echo "stack checks failed (bash scripts/factory-stack.sh --run --quick --no-rust, for the non-Rust files you changed). Fix these, then stop again:"
  tail -n 40 "$out"
} >&2
exit 2
