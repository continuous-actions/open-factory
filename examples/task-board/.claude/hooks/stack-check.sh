#!/usr/bin/env bash
# Stop: when non-Rust source changed on this branch (working tree against the merge-base with the default branch: tracked
# diff, untracked files, and edited files hidden with skip-worktree/assume-unchanged) for a stack that scripts/factory-stack.sh
# detects (node, python, go, java), run its fast checks:
#   bash <reviewed copy of scripts/factory-stack.sh> --run --quick --no-rust --config <reviewed copy of .factory/stack.conf>
#   (lint, typecheck, format; never tests, installs or network)
# Diff-scoped: it blocks (exit 2, FAIL lines plus the last 20 lines on stderr) only when the failure output names a file
# you changed (its path relative to the repo root, the project dir or a sub-project dir). A failure that names none of
# your files (an old lint error elsewhere, a missing tool) is reported to the user and does not block, with one exception:
# output lines that were not in the last such failure (counts, line numbers and timings aside; kept per project and base) or
# any such failure right after a clean pass are new output, and block, so an old failure cannot hide a new one. If the agent
# is let go after 3 blocks, that output becomes the baseline.
# Rust is left to fmt-check.sh. Nothing happens when only Rust (or nothing) changed or factory-stack.sh is not installed.
# OPEN_FACTORY_STOP_CHECKS (space separated, shared with fmt-check.sh): unset means "test stack" (this check on);
#   a list without "stack", "" or "none" turns it off.
# OPEN_FACTORY_STOP_TIMEOUT (seconds, default 300, capped at 320 to stay inside the 330 s hook timeout): a longer run is
#   killed (its whole process group) and reported, never blocks.
# Tamper resistance: the script and .factory/stack.conf are taken from the merge-base of HEAD with the default branch
# (origin/HEAD, else origin/main or origin/master; with no origin, a local main or master that is not the current
# branch), extracted with `git show` into a private temp dir, and the conf copy is passed with --config, so the
# working-tree (or branch-committed) stack.conf is never read. An edited, committed, deleted or skip-worktree'd copy of
# either is never what runs. No commit at all: it refuses.
# Without an origin the base is weaker, because an agent can move a local branch (git branch -f main HEAD) or commit on it:
# with a local main/master base, and when working directly on a local-only main/master (the HEAD commit's copy runs,
# against uncommitted changes only), a systemMessage (once per project) says the protection is weaker; with a local main/master base on another branch an EMPTY --config is passed (custom rows ignored); in HEAD-copy mode the HEAD commit's stack.conf is used. For strong protection, have an
# origin, or deny writes to .git/refs and .factory in the sandbox (denyWrite). In the HEAD-copy mode a stop with nothing
# uncommitted but stack files in the last commit reports that those committed changes were not checked.
# Non-blocking reports go to stderr and, for Claude Code, as {"systemMessage": ...} on stdout.
# Retry bound as in fmt-check.sh: after 3 blocks in a row (stop_hook_active) the agent is let stop. Each hook keeps its own
# counter, so failures that alternate between this hook and fmt-check.sh are bounded per hook (at most 3 blocks each).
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
# State directory (retry counter, once-only notes, last unnamed failure), private to this user.
od="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/open-factory-$(id -u 2>/dev/null || echo 0)"
mkdir -m 700 "$od" 2>/dev/null || true
if [ -d "$od" ] && [ ! -L "$od" ] && [ -O "$od" ]; then pk=$(printf '%s' "$proj" | cksum | cut -d' ' -f1); else od=""; pk=""; fi
once() { # once <key>: true the first time for this project (and records it); true always when there is no state directory
  [ -n "$od" ] || return 0
  local m="$od/once-$pk-$1"; [ -e "$m" ] && return 1; { : > "$m"; } 2>/dev/null; return 0; }
command -v git >/dev/null || exit 0
export GIT_NO_REPLACE_OBJECTS=1   # refs/replace cannot swap the reviewed blobs or the merge-base
# Every git call runs from the repo top, so paths in and out of git are top-relative whatever the project dir is.
G() { git -c core.fsmonitor=false -c core.quotePath=false "$@"; }
top=$(G rev-parse --show-toplevel 2>/dev/null) || exit 0
pre=$(G rev-parse --show-prefix 2>/dev/null) || pre=""   # project dir relative to the repo top, with a trailing /
T() { G -C "$top" "$@"; }

# The reviewed base: the merge-base of HEAD with the default branch (found quietly here; refusals come later, and only
# when a stack actually changed).
# No origin (a local-only repo): a local branch named exactly main or master that is not the current branch; when the
# current branch is itself main/master (or there is no such branch), the HEAD commit's copy (headonly=1, weaker: a copy
# committed on this branch is what runs, and the user is told so).
def=""; headonly=0
if T rev-parse --verify -q HEAD >/dev/null 2>&1; then
  dref=$(T symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)
  for r in "$dref" refs/remotes/origin/main refs/remotes/origin/master; do
    [ -n "$r" ] && T rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1 && { def=$r; break; }
  done
  if [ -z "$def" ]; then
    cur=$(T symbolic-ref -q HEAD 2>/dev/null)
    for r in refs/heads/main refs/heads/master; do
      [ "$r" != "$cur" ] && T rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1 && { def=$r; break; }
    done
    [ -n "$def" ] || { def=HEAD; headonly=1; }
  fi
fi
deflabel=${def#refs/remotes/}; deflabel=${deflabel#refs/heads/}
base=""; [ -n "$def" ] && base=$(T merge-base HEAD "$def" 2>/dev/null)
localbase=0; case "$def" in refs/heads/*|HEAD) localbase=1;; esac
stackfile() { # stackfile <path>: set st to the stack (node, python, go, java) a changed path belongs to, else empty
  st=""
  case "$1" in
    */node_modules/*|node_modules/*|*/.venv/*|.venv/*|*/vendor/*|vendor/*|*/dist/*|dist/*|*/build/*|build/*|*/target/*|target/*) return 0;;
  esac
  case "${1##*/}" in
    *.ts|*.tsx|*.mts|*.cts|*.js|*.jsx|*.mjs|*.cjs|*.vue|*.svelte|package.json|tsconfig*.json) st=node;;
    *.py|*.pyi|pyproject.toml|setup.cfg|requirements*.txt) st=python;;
    *.go|go.mod) st=go;;
    *.java|*.kt|*.kts|*.groovy|pom.xml) st=java;;
  esac; }
headnote="no origin: checked with the stack script committed at HEAD (weaker; add an origin). "
# headcommitted: in the HEAD-copy mode, did the last commit touch stack source? Then a stop with nothing (stack-related)
# uncommitted is reported, not silent: the committed changes were never checked.
headcommitted() {
  [ "$headonly" = 1 ] || return 0
  T cat-file -e "HEAD:${pre}scripts/factory-stack.sh" 2>/dev/null || return 0   # not installed: stay quiet
  local f
  while IFS= read -r -d '' f; do
    stackfile "$f"
    if [ -n "$st" ]; then
      once "head-$(T rev-parse HEAD 2>/dev/null)" || return 0   # tell the user once per commit, not at every stop
      report "${headnote}The last commit (${f}, ...) changed stack source that this check never saw; run bash scripts/factory-stack.sh --run --quick --no-rust yourself and report the result."
    fi
  done < <(T diff-tree --no-commit-id --name-only -r -z --root HEAD 2>/dev/null)
  return 0; }

# Changed paths (relative to the repo top), NUL separated so no file name can split or inject: the working tree against
# the base (so commits made on this branch still count), else against HEAD when there is no base yet.
changed=()
cmpto=${base:-HEAD}
if T rev-parse --verify -q HEAD >/dev/null 2>&1; then
  while IFS= read -r -d '' f; do changed+=("$f"); done < <(T diff --name-only -z --no-renames "$cmpto" -- 2>/dev/null)
  # files hidden from diff with skip-worktree (S) or assume-unchanged (lowercase tag) count when their bytes differ
  while IFS= read -r -d '' rec; do
    tag=${rec%% *}; f=${rec#* }
    case "$tag" in S|h|s|m|r|c|k) ;; *) continue;; esac
    [ -f "$top/$f" ] || continue
    T cat-file blob "$cmpto:$f" 2>/dev/null | cmp -s - "$top/$f" || changed+=("$f")
  done < <(T ls-files -v -z 2>/dev/null)
else   # no commit yet: everything is new
  while IFS= read -r -d '' f; do changed+=("$f"); done < <(T ls-files -z 2>/dev/null)
fi
while IFS= read -r -d '' f; do changed+=("$f"); done < <(T ls-files -z --others --exclude-standard 2>/dev/null)
[ "${#changed[@]}" -gt 0 ] || { headcommitted; exit 0; }

# Which stacks have changed source? (extensions and manifests per stack; Rust files are fmt-check.sh's job)
want=""
addw() { case " $want " in *" $1 "*) ;; *) want="$want $1";; esac; }
for f in "${changed[@]}"; do
  stackfile "$f"; [ -n "$st" ] && addw "$st"
done
[ -n "$want" ] || { headcommitted; exit 0; }

# The reviewed copy: scripts/factory-stack.sh and .factory/stack.conf from the base.
S="${pre}scripts/factory-stack.sh"; C="${pre}.factory/stack.conf"
mode_at() { T ls-tree --full-tree -z "$1" -- "$2" 2>/dev/null | { IFS= read -r -d '' r && printf '%s' "${r%% *}"; }; }
if [ -z "$def" ]; then   # no commit at all
  [ -e scripts/factory-stack.sh ] || exit 0   # not installed at all: stay quiet
  report "stack check not run: this repository has no commit yet, so there is no committed copy of scripts/factory-stack.sh to run. Commit it (with .factory/stack.conf) to enable the check."
fi
[ -n "$base" ] || report "stack check not run: HEAD has no merge-base with $deflabel, so there is no reviewed copy of scripts/factory-stack.sh to run."
smode=$(mode_at "$base" "$S")
note=""
if [ "$headonly" = 1 ]; then note=$headnote
elif [ "$localbase" = 1 ]; then
  note="no origin: compared with the local $deflabel branch (weaker than an origin: it can be moved; custom .factory/stack.conf rows are ignored; add an origin). "
fi
case "$smode" in
  100644|100755) ;;
  '') [ -e scripts/factory-stack.sh ] || [ -L scripts/factory-stack.sh ] || exit 0   # not installed anywhere: nothing to do
      [ "$headonly" = 1 ] && report "stack check not run: scripts/factory-stack.sh is not committed yet; the hook only runs a committed copy. Commit it to enable the check."
      report "stack check not run: scripts/factory-stack.sh is not on the default branch ($deflabel, merge-base ${base:0:12}) yet; the hook only runs a reviewed copy. Have a human review and merge it.";;
  *) report "stack check not run: scripts/factory-stack.sh on the default branch is not a regular file (mode $smode).";;
esac
dnote=""; [ -f scripts/factory-stack.sh ] && [ ! -L scripts/factory-stack.sh ] || dnote="scripts/factory-stack.sh is missing (deleted?) from the working tree; the copy from the default branch was run. "   # always shown
priv=$(mktemp -d "${TMPDIR:-/tmp}/open-factory-stack.XXXXXX" 2>/dev/null) || report "mktemp failed, so the Stop-time stack check did not run"
trap 'rm -rf "$priv"' EXIT
T show "$base:$S" > "$priv/factory-stack.sh" 2>/dev/null || report "stack check not run: could not extract scripts/factory-stack.sh from ${base:0:12}."
# The base copy of .factory/stack.conf (an empty file when the base has none) goes to --config, so the working tree's
# stack.conf is never read: editing, adding or deleting it on the branch changes nothing until it is merged.
cmode=$(mode_at "$base" "$C")
# Custom rows are trusted from a base that is the HEAD commit itself (local-only main: the same copy that supplies the script, so
# no weaker than it). With a movable local base on another branch they are ignored, because that base can be moved.
[ "$localbase" = 1 ] && [ "$headonly" = 0 ] && cmode=''
case "$cmode" in
  '') : > "$priv/stack.conf" || report "stack check not run: could not write the private config copy.";;
  100644|100755) T show "$base:$C" > "$priv/stack.conf" 2>/dev/null || report "stack check not run: could not extract .factory/stack.conf from ${base:0:12}.";;
  *) report "stack check not run: .factory/stack.conf on the default branch is not a regular file (mode $cmode).";;
esac
# nn: the weaker-protection note for a user-facing report: shown once per project and per kind of note (never on a quiet pass).
# nb: the same for a block (stderr to the agent): shown, but it does not use up the once-only note, so the user still gets it via a report.
nn() { [ -n "$note" ] || return 0; once "weak-$(printf '%s' "$note" | cksum | cut -d' ' -f1)" && printf '%s' "$note"; }
nb() { printf '%s' "$note"; }
FS=(bash "$priv/factory-stack.sh" --quick --no-rust --config "$priv/stack.conf")
# The project is the current directory (the hook cds to CLAUDE_PROJECT_DIR, possibly a subdirectory of the repo): never let the script jump to the
# git toplevel. A base copy older than --no-root rejects it (exit 2); it is then run without it, as before.
"${FS[@]}" --list --no-root </dev/null >/dev/null 2>&1 && FS+=(--no-root)

# Only run when factory-stack.sh detects one of those stacks (or the owner added custom checks in stack.conf).
list=$("${FS[@]}" --list 2>/dev/null </dev/null) ||
  report "$(nn)scripts/factory-stack.sh --list (the default branch copy, with its .factory/stack.conf) failed, so the Stop-time stack check did not run; run it by hand to see why (a default-branch copy older than the --config option fails here: update it)."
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
if [ -n "$od" ]; then cnt="$od/stack-$pk"; else cnt=""; fi
n=0; [ -n "$cnt" ] && [ -f "$cnt" ] && [ ! -L "$cnt" ] && n=$(cat "$cnt" 2>/dev/null)
case "$n" in ''|*[!0-9]*) n=0;; esac
[ "$active" = "true" ] || { n=0; [ -n "$cnt" ] && rm -f "$cnt"; [ -n "$od" ] && rm -f "$od/pending-$pk"; }
if [ "$active" = "true" ] && [ "$n" -ge 3 ]; then
  [ -n "$cnt" ] && rm -f "$cnt"
  # the output that kept blocking becomes the baseline, so a lasting change costs one turn, not every turn
  [ -n "$od" ] && [ -f "$od/pending-$pk" ] && { cat "$od/seen-$pk" "$od/pending-$pk" 2>/dev/null | LC_ALL=C sort -u > "$od/seen-$pk.tmp$$" && mv -f "$od/seen-$pk.tmp$$" "$od/seen-$pk"; rm -f "$od/pending-$pk"; } 2>/dev/null
  report "stack checks still fail after 3 attempts; letting you stop. Report the failure to the user."
fi
[ -z "$cnt" ] && [ "$active" = "true" ] && report "no writable state directory, so the retry stop is not enforced."

# Run with a bash watchdog (no GNU timeout needed): the check gets its own process group (set -m), and on timeout the
# whole group gets TERM, then KILL 5 s later. Capped at 320 s so TERM + 5 s grace ends inside the 330 s hook timeout.
tmo=${OPEN_FACTORY_STOP_TIMEOUT:-300}
case "$tmo" in ''|*[!0-9]*) tmo=300;; esac
tmo=$(printf '%s' "$tmo" | sed 's/^0*//'); [ -n "$tmo" ] || tmo=1
{ [ "${#tmo}" -gt 3 ] || [ "$tmo" -gt 320 ]; } && tmo=320
out="$priv/out"
# --full-output: the diff-scoped check below must see every diagnostic, not the capped head/tail shown to people.
# Probe support by running --list with it (exit 2 = unknown option); the run itself retries without it on exit 2 (older base copy).
fo=(); "${FS[@]}" --list --full-output </dev/null >/dev/null 2>&1 && fo=(--full-output)
# the child's scratch and log dirs live under $priv (TMPDIR), so they are removed with it and never leak
runfs() { TMPDIR="$priv" "${FS[@]}" --run "$@" </dev/null >"$out" 2>&1; }
runfull() { runfs ${fo[@]+"${fo[@]}"}; rc=$?; if [ "$rc" = 2 ] && [ "${#fo[@]}" -gt 0 ] && grep -q 'unknown option' "$out" 2>/dev/null; then
    fo=(); runfs; rc=$?; echo "factory-stack-check: NOTE --full-output is not supported by the base copy of factory-stack.sh (exit 2, unknown option); it was run without it, so diagnostics may be capped" >>"$out"; fi; return $rc; }
set -m; runfull & pid=$!; set +m
# A TERM to the watchdog before the timeout just ends it; after the timeout (grace phase) it sends KILL at once.
( trap 'kill "$sp" 2>/dev/null; [ -e "$priv/timedout" ] || exit 0' TERM
  sleep "$tmo" & sp=$!; wait "$sp"
  : > "$priv/timedout"; kill -TERM -- "-$pid" 2>/dev/null
  sleep 5 & sp=$!; wait "$sp"
  kill -KILL -- "-$pid" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
wd=$!
wait "$pid"; rc=$?
# Timed out: the group leader died of TERM, but a child that ignores TERM may live on, so let the watchdog send KILL.
if [ -e "$priv/timedout" ]; then wait "$wd" 2>/dev/null; else kill -TERM "$wd" 2>/dev/null; wait "$wd" 2>/dev/null; fi
if [ -e "$priv/timedout" ]; then
  report "${dnote}$(nn)stack checks (factory-stack.sh --run --quick) exceeded ${tmo}s and were stopped; not enforced. Run them yourself and report the result, or raise OPEN_FACTORY_STOP_TIMEOUT."
fi
if [ "$rc" = 0 ]; then [ -n "$cnt" ] && rm -f "$cnt"; [ -n "$od" ] && [ -n "$od" ] && { rm -f "$od/pending-$pk"; : > "$od/seen-$pk.tmp$$" && mv -f "$od/seen-$pk.tmp$$" "$od/seen-$pk"; } 2>/dev/null; exit 0; fi
fails=$(LC_ALL=C grep -a '^FAIL:' "$out" 2>/dev/null)

# Diff scope: block only when the output names a changed file, as a whole path (relative to the repo top, the
# project dir or a sub-project dir): "src/new.ts" matches "./src/new.ts:3:1" and "/abs/src/new.ts" but not "xsrc/new.tsx".
# When a '/' comes right before the match, the text before it must be exactly the directory that path is relative to
# ($top/, $proj/ or $proj/<sub-project>/) or "./", so a changed root go.mod is not matched by "web/go.mod".
names() { # names <path> <dir/>...: does the output mention <path>, bare, as ./<path> or as <dir/><path>?
  local c=$1; shift
  LC_ALL=C grep -a -F -- "$c" "$out" 2>/dev/null | {
    while IFS= read -r line; do
      rest=$line
      while :; do
        case "$rest" in *"$c"*) ;; *) break;; esac
        p=${rest%%"$c"*}; a=${rest#*"$c"}; rest=$a
        case "${a:0:1}" in [A-Za-z0-9_]) continue;; esac
        case "$p" in
          */) for d in ./ "$@"; do
                case "$p" in *"$d") q=${p%"$d"}; case "${q: -1}" in [A-Za-z0-9_./-]) ;; *) exit 0;; esac;; esac
              done;;
          *) case "${p: -1}" in [A-Za-z0-9_.-]) ;; *) exit 0;; esac;;
        esac
      done
    done; exit 1; }; }
projp=$(pwd -P)
pdirs=("$proj/" "$top/$pre"); [ "$projp" = "$proj" ] || pdirs+=("$projp/")
hitf=""
for f in "${changed[@]}"; do
  if [ -z "$pre" ]; then names "$f" "$top/" "${pdirs[@]}" && { hitf=$f; break; }
  else names "$f" "$top/" && { hitf=$f; break; }; fi
  case "$f" in "$pre"?*) r=${f#"$pre"}
    [ -n "$pre" ] && names "$r" "${pdirs[@]}" && { hitf=$f; break; }
    for d in ${subs[@]+"${subs[@]}"}; do
      case "$r" in "$d"/?*)
        sdirs=(); for x in "${pdirs[@]}"; do sdirs+=("$x$d/"); done
        names "${r#"$d"/}" "${sdirs[@]}" && { hitf=$f; break 2; };;
      esac
    done;;
  esac
done
# An old failure must not hide a new one. When the output names none of the changed files, compare it with the output
# of the last such run (kept per project): lines that were not there before (timings aside) are new failure output, so
# that is treated as a failure of this change and blocks, showing only the new lines. The first sight of a failure is
# reported and remembered; an identical repeat stays a non-blocking report.
# Only diagnostic-shaped lines are compared (a path followed by :line or (line, e.g. "src/a.ts:3:7 error ..."), plus FAIL lines other
# than a missing tool), with line and column numbers removed. Summaries, counts, timings, pids, hashes and tool notices are never
# compared, so text that changes from run to run cannot look like a new failure.
norm() { LC_ALL=C grep -a -E '[A-Za-z0-9_]\.[A-Za-z0-9]+[:(][0-9]+|^FAIL: ' "$1" 2>/dev/null |
  LC_ALL=C grep -a -v 'command or tool not found' | LC_ALL=C sed -E 's/(\.[A-Za-z0-9]+)[:(][0-9]+([:,][0-9]+)?\)?/\1:/g' | LC_ALL=C sort -u; }
if [ -z "$hitf" ] && [ -n "$od" ]; then
  seen="$od/seen-$pk"; newn="$priv/norm"; norm "$out" > "$newn"
  if [ -f "$seen" ] && [ ! -L "$seen" ]; then
    newl=$(LC_ALL=C grep -a -v -x -F -f "$seen" "$newn" 2>/dev/null | head -n 20)
    [ -n "$newl" ] && { hitf="new failure output (nothing in the changed files is named)"; cp "$newn" "$od/pending-$pk" 2>/dev/null; }
  fi
  # remember it (merged with what was seen, through a temp file so a planted fifo or symlink is replaced); nothing normalised: keep the old record
  if [ -z "$hitf" ] && [ -s "$newn" ]; then
    { { [ -f "$seen" ] && [ ! -L "$seen" ] && cat "$seen"; cat "$newn"; } | LC_ALL=C sort -u > "$seen.tmp$$" && mv -f "$seen.tmp$$" "$seen"; } 2>/dev/null
  fi
fi
if [ -z "$hitf" ]; then
  [ -n "$cnt" ] && rm -f "$cnt"
  report "${dnote}$(nn)stack checks fail, but the output names none of the files you changed, so the stop is not blocked (an older problem or a missing tool). ${fails:+$(printf '%s\n' "$fails" | head -n 10 | tr '\n' ' ')}Run bash scripts/factory-stack.sh --run --quick --no-rust to see it."
fi
# Count this block. On a retry, a count that cannot be written could block forever, so let the agent stop instead.
if ! { [ -n "$cnt" ] && [ ! -L "$cnt" ] && { echo $((n + 1)) > "$cnt"; } 2>/dev/null; }; then
  [ "$active" = "true" ] && report "stack checks failed on files you changed (first: $hitf), but the retry counter could not be written, so the stop is not blocked. Report the failure to the user."
fi
{
  echo "stack checks failed on files you changed (first: $hitf), from bash scripts/factory-stack.sh --run --quick --no-rust. ${dnote}$(nb)Fix these, then stop again:"
  [ -n "$fails" ] && printf '%s\n' "$fails"
  [ -n "${newl:-}" ] && printf -- '--- new since the last check (an earlier failure elsewhere does not excuse these) ---\n%s\n' "$newl"
  printf -- '--- last 20 lines ---\n'
  tail -n 20 "$out"
} >&2
exit 2
