#!/usr/bin/env bash
# Stop: when non-Rust source changed since HEAD (tracked diff, untracked files, and edited files hidden with
# skip-worktree/assume-unchanged) for a stack that scripts/factory-stack.sh detects (node, python, go, java), run its fast checks:
#   bash <reviewed copy of scripts/factory-stack.sh> --run --quick --no-rust   (lint, typecheck, format; never tests, installs or network)
# Diff-scoped: it blocks (exit 2, FAIL lines plus the last 40 lines on stderr) only when the failure output names a file
# you changed (its path relative to the repo root, the project dir or a sub-project dir). A failure that names none of
# your files (an old lint error elsewhere, a missing tool) is reported to the user and never blocks.
# Rust is left to fmt-check.sh. Nothing happens when only Rust (or nothing) changed or factory-stack.sh is not installed.
# OPEN_FACTORY_STOP_CHECKS (space separated, shared with fmt-check.sh): unset means "test stack" (this check on);
#   a list without "stack", "" or "none" turns it off.
# OPEN_FACTORY_STOP_TIMEOUT (seconds, default 300): a longer run is killed (its whole process group) and reported, never blocks.
# Tamper resistance: the script and .factory/stack.conf are taken from the merge-base of HEAD with the default branch
# (origin/HEAD, else origin/main or origin/master), extracted with `git show` into a private temp dir, so an edited,
# committed, deleted or skip-worktree'd copy is never what runs. With no default branch the hook refuses (and says why).
# factory-stack.sh reads .factory/stack.conf from the working tree, so the hook refuses when that file's bytes differ
# from the base copy. Non-blocking reports go to stderr and, for Claude Code, as {"systemMessage": ...} on stdout.
# Retry bound as in fmt-check.sh: after 3 blocks in a row (stop_hook_active) the agent is let stop.
checks=${OPEN_FACTORY_STOP_CHECKS-test stack}
case " $checks " in *" stack "*) ;; *) exit 0;; esac
report() { # report <message>: tell the user without blocking (stderr + Claude Code systemMessage), exit 0
  local m="open-factory hook: $1"
  printf '%s\n' "$m" >&2
  if command -v jq >/dev/null; then jq -cn --arg m "$m" '{systemMessage:$m}'
  else printf '{"systemMessage":"open-factory hook: a non-blocking stack-check message was written to stderr"}\n'; fi
  exit 0; }
command -v jq >/dev/null || report "jq is missing, so the Stop-time stack check did not run"
in=$(cat)
active=$(printf '%s' "$in" | jq -r '.stop_hook_active // false' 2>/dev/null)
cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0
proj=$PWD
command -v git >/dev/null || exit 0
G() { git -c core.fsmonitor=false -c core.quotePath=false "$@"; }
top=$(G rev-parse --show-toplevel 2>/dev/null) || exit 0
pre=$(G rev-parse --show-prefix 2>/dev/null) || pre=""   # project dir relative to the repo top, with a trailing /

# Changed paths (relative to the repo top), NUL separated so no file name can split or inject.
changed=()
if G rev-parse --verify -q HEAD >/dev/null 2>&1; then
  while IFS= read -r -d '' f; do changed+=("$f"); done < <(G -C "$top" diff --name-only -z --no-renames HEAD 2>/dev/null)
  # files hidden from diff with skip-worktree (S) or assume-unchanged (lowercase tag) count when their bytes differ from HEAD
  while IFS= read -r -d '' rec; do
    tag=${rec%% *}; f=${rec#* }
    case "$tag" in S|h|s|m|r|c|k) ;; *) continue;; esac
    [ -f "$top/$f" ] || continue
    [ "$(G -C "$top" hash-object -- "$f" 2>/dev/null)" = "$(G -C "$top" rev-parse -q --verify "HEAD:$f" 2>/dev/null)" ] || changed+=("$f")
  done < <(G -C "$top" ls-files -v -z 2>/dev/null)
else   # no commit yet: everything is new
  while IFS= read -r -d '' f; do changed+=("$f"); done < <(G -C "$top" ls-files -z 2>/dev/null)
fi
while IFS= read -r -d '' f; do changed+=("$f"); done < <(G -C "$top" ls-files -z --others --exclude-standard 2>/dev/null)
[ "${#changed[@]}" -gt 0 ] || exit 0

# Which stacks have changed source? (extensions and manifests per stack; Rust files are fmt-check.sh's job)
want=""
addw() { case " $want " in *" $1 "*) ;; *) want="$want $1";; esac; }
for f in "${changed[@]}"; do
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
done
[ -n "$want" ] || exit 0

# The reviewed copy: scripts/factory-stack.sh and .factory/stack.conf from the merge-base with the default branch.
S="${pre}scripts/factory-stack.sh"; C="${pre}.factory/stack.conf"
mode_at() { G ls-tree -z "$1" -- "$2" 2>/dev/null | { IFS= read -r -d '' r && printf '%s' "${r%% *}"; }; }
def=""
dref=$(G symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)
for r in "$dref" refs/remotes/origin/main refs/remotes/origin/master; do
  [ -n "$r" ] && G rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1 && { def=$r; break; }
done
if [ -z "$def" ]; then
  [ -e scripts/factory-stack.sh ] || [ -n "$(mode_at HEAD "$S")" ] || exit 0   # not installed at all: stay quiet
  report "stack check not run: no default branch found (origin/HEAD, origin/main or origin/master), so there is no reviewed copy of scripts/factory-stack.sh to run. Fetch the default branch (git fetch origin) to enable it."
fi
base=$(G merge-base HEAD "$def" 2>/dev/null) || report "stack check not run: HEAD has no merge-base with ${def#refs/remotes/}, so there is no reviewed copy of scripts/factory-stack.sh to run."
smode=$(mode_at "$base" "$S")
note=""
case "$smode" in
  100644|100755) ;;
  '') [ -e scripts/factory-stack.sh ] || [ -L scripts/factory-stack.sh ] || exit 0   # not installed anywhere: nothing to do
      report "stack check not run: scripts/factory-stack.sh is not on the default branch (merge-base ${base:0:12}) yet; the hook only runs a reviewed copy. Have a human review and merge it.";;
  *) report "stack check not run: scripts/factory-stack.sh on the default branch is not a regular file (mode $smode).";;
esac
[ -f scripts/factory-stack.sh ] && [ ! -L scripts/factory-stack.sh ] || note="scripts/factory-stack.sh is missing (deleted?) from the working tree; the copy from the default branch was run. "
priv=$(mktemp -d "${TMPDIR:-/tmp}/open-factory-stack.XXXXXX" 2>/dev/null) || report "mktemp failed, so the Stop-time stack check did not run"
trap 'rm -rf "$priv"' EXIT
G show "$base:$S" > "$priv/factory-stack.sh" 2>/dev/null || report "stack check not run: could not extract scripts/factory-stack.sh from ${base:0:12}."
# factory-stack.sh reads .factory/stack.conf from the project dir, so its bytes must match the reviewed copy.
cmode=$(mode_at "$base" "$C")
if [ -L .factory ] || [ -L .factory/stack.conf ]; then report "stack check not run: .factory or .factory/stack.conf is a symlink."; fi
case "$cmode" in
  '') [ -e .factory/stack.conf ] && report "stack check not run: .factory/stack.conf is not on the default branch, and the hook will not judge your work with check commands nobody reviewed. Remove it, or have a human review and merge it.";;
  100644|100755)
    [ -f .factory/stack.conf ] || report "stack check not run: .factory/stack.conf was deleted, but the default branch has one; restore it (git checkout -- .factory/stack.conf)."
    [ "$(G hash-object -- .factory/stack.conf 2>/dev/null)" = "$(G rev-parse -q --verify "$base:$C" 2>/dev/null)" ] ||
      report "stack check not run: .factory/stack.conf differs from the default branch copy, and the hook will not judge your work with a check that was edited in the same change. Revert it, or have a human review and merge it.";;
  *) report "stack check not run: .factory/stack.conf on the default branch is not a regular file.";;
esac

# Only run when factory-stack.sh detects one of those stacks (or the owner added custom checks in stack.conf).
list=$(bash "$priv/factory-stack.sh" --list --quick --no-rust 2>/dev/null </dev/null) ||
  report "${note}scripts/factory-stack.sh --list failed, so the Stop-time stack check did not run; run it by hand to see why."
hit=0; subs=()
while IFS=$'\t' read -r st nm _; do
  [ -n "$st" ] || continue
  case " $want custom " in *" $st "*) hit=1;; esac
  case "$nm" in *:*) subs+=("${nm#*:}");; esac   # sub-project checks are named name:dir and run inside dir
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
  report "stack checks still fail after 3 attempts; letting you stop. Report the failure to the user."
fi
[ -z "$cnt" ] && [ "$active" = "true" ] && report "no writable state directory, so the retry stop is not enforced."

# Run with a bash watchdog (no GNU timeout needed): the check gets its own process group (set -m), and on timeout the
# whole group gets TERM, then KILL 5 s later.
tmo=${OPEN_FACTORY_STOP_TIMEOUT:-300}
case "$tmo" in ''|*[!0-9]*) tmo=300;; esac
out="$priv/out"
set -m; bash "$priv/factory-stack.sh" --run --quick --no-rust </dev/null >"$out" 2>&1 & pid=$!; set +m
( trap 'kill "$sp" 2>/dev/null; exit 0' TERM
  sleep "$tmo" & sp=$!; wait "$sp"
  : > "$priv/timedout"; kill -TERM -- "-$pid" 2>/dev/null
  sleep 5 & sp=$!; wait "$sp"
  kill -KILL -- "-$pid" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
wd=$!
wait "$pid"; rc=$?
kill -TERM "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
if [ -e "$priv/timedout" ]; then
  report "${note}stack checks (factory-stack.sh --run --quick) exceeded ${tmo}s and were stopped; not enforced. Run them yourself and report the result, or raise OPEN_FACTORY_STOP_TIMEOUT."
fi
if [ "$rc" = 0 ]; then [ -n "$cnt" ] && rm -f "$cnt"; [ -n "$note" ] && report "$note"; exit 0; fi
fails=$(grep '^FAIL:' "$out" 2>/dev/null)

# Diff scope: block only when the output names a changed file, as a whole path (relative to the repo top, the
# project dir or a sub-project dir): "src/new.ts" matches "./src/new.ts:3:1" and "/abs/src/new.ts" but not "xsrc/new.tsx".
names() { # names <path>: does the output mention it?
  local c=$1
  grep -F -- "$c" "$out" 2>/dev/null | {
    while IFS= read -r line; do
      rest=$line
      while :; do
        case "$rest" in *"$c"*) ;; *) break;; esac
        p=${rest%%"$c"*}; a=${rest#*"$c"}
        case "${p: -1}" in [A-Za-z0-9_.-]) ;; *) case "${a:0:1}" in [A-Za-z0-9_]) ;; *) exit 0;; esac;; esac
        rest=$a
      done
    done; exit 1; }; }
hitf=""
for f in "${changed[@]}"; do
  cands=("$f")
  case "$f" in "$pre"?*) r=${f#"$pre"}; cands+=("$r")
    for d in ${subs[@]+"${subs[@]}"}; do case "$r" in "$d"/?*) cands+=("${r#"$d"/}");; esac; done;; esac
  for c in "${cands[@]}"; do names "$c" && { hitf=$f; break 2; }; done
done
if [ -z "$hitf" ]; then
  [ -n "$cnt" ] && rm -f "$cnt"
  report "${note}stack checks fail, but the output names none of the files you changed, so the stop is not blocked (an older problem or a missing tool). ${fails:+$(printf '%s' "$fails" | head -n 10 | tr '\n' ' ')}Run bash scripts/factory-stack.sh --run --quick --no-rust to see it."
fi
[ -n "$cnt" ] && [ ! -L "$cnt" ] && echo $((n + 1)) > "$cnt" 2>/dev/null
{
  echo "stack checks failed on files you changed (first: $hitf), from bash scripts/factory-stack.sh --run --quick --no-rust. ${note}Fix these, then stop again:"
  [ -n "$fails" ] && printf '%s\n--- last 40 lines ---\n' "$fails"
  tail -n 40 "$out"
} >&2
exit 2
