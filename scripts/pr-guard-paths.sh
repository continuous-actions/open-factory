#!/usr/bin/env bash
# Usage: scripts/pr-guard-paths.sh <base-rev> <head-rev>
# Fails closed. Lists what a PR changes using git (not `gh pr diff --name-only`, which hides the old path of a
# rename and mangles paths containing " b/") and reports any path the factory must not self-merge: hooks, guard
# scripts, CI, agent instructions, tool configs, symlinks, submodules, and anything with unusual characters.
# It only reads git objects; it never checks anything out and runs nothing from the PR. Run the BASE branch's copy
# of this script (git show <base>:scripts/pr-guard-paths.sh), not the PR's.
# Exit 0 = nothing protected touched; 1 = protected or suspicious paths (listed on stdout); 2 = could not check.
# Known limits: base symlinks are resolved lexically from the tree (chains, symlinked parents, links inside protected
# directories are followed). Any base symlink that is absolute, escapes or equals the repo root, has bytes outside
# [A-Za-z0-9._/@+-], loops, follows a symlinked component with `..`, or sits among paths differing only in case, and
# alias overflow, exit 2 whatever the link's name. Symlinks added by the PR itself are only flagged as symlinks.
# A denylist always lags: treat exit 0 as "no known-sensitive path", and review the diff for the rest.
set -u
export LC_ALL=C
[ $# -eq 2 ] || { echo "usage: $0 <base-rev> <head-rev>" >&2; exit 2; }
base=$1 head=$2
top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "not a git repository" >&2; exit 2; }
cd "$top" || exit 2
if [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
  echo "shallow clone: run 'git fetch --unshallow' so the merge base can be found" >&2; exit 2
fi
b=$(git rev-parse --verify -q "$base^{commit}") || { echo "unknown base rev: $base" >&2; exit 2; }
h=$(git rev-parse --verify -q "$head^{commit}") || { echo "unknown head rev: $head" >&2; exit 2; }
bases=$(git merge-base --all "$b" "$h" 2>/dev/null) || { echo "no merge base between base and head" >&2; exit 2; }
[ -n "$bases" ] || { echo "no merge base between base and head" >&2; exit 2; }
case "$bases" in *$'\n'*) echo "several merge bases (criss-cross history): a three-way diff from one of them can hide a revert of a guard; a human must review this PR" >&2; exit 2;; esac
mb=$bases
tmp=$(mktemp) || exit 2
tree=$(mktemp) || exit 2
trap 'rm -f "$tmp" "$tree"' EXIT
# --no-renames: a rename shows as delete + add, so both the old and the new path are checked.
git -c core.quotePath=false -c diff.relative=false -c diff.ignoreSubmodules=none diff --no-renames --no-ext-diff --no-relative --ignore-submodules=none --raw -z "$mb" "$h" >"$tmp" 2>/dev/null || { echo "git diff failed" >&2; exit 2; }
echo "base $b"; echo "merge-base $mb"; echo "head $h"

die2() { echo "$1: a human must review this PR" >&2; exit 2; }
lw() { # lw <string>: sets LW to the byte-exact lowercase of the string (the trailing "." keeps trailing newlines)
  LW=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' && printf .) || exit 2
  case "$LW" in *.) ;; *) exit 2;; esac
  LW=${LW%.}
}
protected_why() { # protected_why <lowercased path> -> reason on stdout, empty if none
  case "/$1" in
    */.claude/*|*/.claude-plugin/*|*/.agents/*|*/.codex/*|*/.cursor/*|*/.gemini/*|*/.github/*|*/.vscode/*|*/.devcontainer/*|*/.cargo/*|*/.githooks/*|*/.husky/*|\
    /rules-src/*|/agents-src/*|/adapters/*|*/.open-factory/*|/evals/*|/tests/eval-compare/*|*/hooks/*|/.lsp.json|/commands/*|/bin/*|/monitors/*|/output-styles/*|/settings.json|/docs/runbooks/*) echo "hook, agent, CI or tool config directory"; return;;
    */agents*.md|*/claude*.md|*/gemini*.md|*/.cursorrules|*/.mcp.json|*/.gitignore|*/.gitattributes|*/.gitmodules|*/codeowners|*/install.sh|*/install.ps1|*/.pre-commit-config.yaml|*/renovate.json*) echo "agent instructions, review control or installer"; return;;
    */scripts/factory-check.sh|*/scripts/pr-guard-paths.sh|/scripts/*|/tests/*.sh|/tests/*.ps1|/tests/*.mjs) echo "factory gate, helper or test-runner script"; return;;
    */.factory/memory/*) echo "agent memory: lessons and principles steer later agents"; return;;
    */.factory/stack.conf) echo "gate commands: stack.conf sets what the verification checks run"; return;;
    */skill.md|/skills/*|/dist/*|/docs/examples/*) echo "skill, generated adapter or sandbox settings example"; return;;
    */clippy.toml|*/.clippy.toml|*/rustfmt.toml|*/.rustfmt.toml|*/rust-toolchain|*/rust-toolchain.toml|*/deny.toml|*/.deny.toml) echo "lint, format or toolchain gate config"; return;;
  esac
}
# Symlinks on the base, resolved to real (symlink-free) paths, so that a changed path can be seen under every name a
# protected pattern might know it by. Everything is lowercased, like the paths it is compared with. Any base symlink
# that cannot be resolved cleanly (odd bytes, absolute or oversize target, leaves the repo, reaches the repo root, loops)
# fails closed with exit 2, whatever its name, so that no chain can route through it unseen.
git ls-tree -r -z "$b" >"$tree" 2>/dev/null || { echo "git ls-tree failed" >&2; exit 2; }
# Two paths that differ only in case could stand for one file on a case-insensitive checkout.
dups=$(git ls-tree -r -t --name-only -z "$b" 2>/dev/null | tr '\0' '\n' | tr '[:upper:]' '[:lower:]' | sort | uniq -d; [ "${PIPESTATUS[0]}" = 0 ]) || die2 "cannot list base paths"
[ -z "$dups" ] || die2 "two base paths differ only in case"
sl_path=(); sl_raw=(); sl_xpath=(); sl_xraw=()
while IFS= read -r -d '' rec; do
  [ "${rec%% *}" = 120000 ] || continue
  lpath=${rec#*$'\t'}; sha=${rec#* blob }; sha=${sha%%$'\t'*}
  tgt=$(git cat-file blob "$sha" 2>/dev/null) || { echo "cannot read a symlink target on the base" >&2; exit 2; }
  [ "$(git cat-file -s "$sha" 2>/dev/null)" = "${#tgt}" ] || die2 "a base symlink ($lpath) has odd bytes in its target"
  [ -n "$tgt" ] && [ "${#tgt}" -le 4096 ] || die2 "a base symlink ($lpath) has an empty or oversize target"
  # outside [A-Za-z0-9._/@+-]: control bytes, non-ASCII, backslash and drive-letter ("c:") forms all land here
  case "$lpath$tgt" in *[!A-Za-z0-9._/@+-]*) die2 "a base symlink ($lpath) has unusual bytes in its path or target";; esac
  case "$tgt" in /*) die2 "a base symlink ($lpath) has an absolute target";; esac
  sl_xpath+=("$lpath"); sl_xraw+=("$tgt")
  lw "$lpath"; sl_path+=("$LW"); lw "$tgt"; sl_raw+=("$LW")
done <"$tree"
MAXSTEPS=64   # bound on symlink substitutions while resolving one target, and on closure rounds
MAXPAIRS=4000 # bound on (name, real path) pairs
link_index() { # link_index <path>: sets LI to the index of the base symlink at that exact path, or empty
  local j; LI=""
  for j in "${!sl_xpath[@]}"; do [ "${sl_xpath[$j]}" = "$1" ] && { LI=$j; return 0; }; done
  # matches a link only after lowercasing: a case-sensitive checkout and a case-folding one would disagree
  lw "$1"
  for j in "${!sl_path[@]}"; do
    [ "${sl_path[$j]}" = "$LW" ] && die2 "a path component ($1) matches a base symlink only after lowercasing"
  done
  return 1
}
# resolve_link <i>: sets RES to the real repo-relative path link i points at; exits 2 if it leaves the repo or is the root.
# Components are substituted one at a time, so chains (tools -> vendor, .claude -> tools/claude) are followed.
# A symlinked component directly before a `..` is ambiguous for a lexical resolver: exit 2.
resolve_link() {
  local i=$1 out queue steps=0 c rest peek r
  RES=""
  out=${sl_xpath[$i]}; if [[ "$out" == */* ]]; then out=${out%/*}; else out=""; fi
  queue=${sl_xraw[$i]}
  while [ -n "$queue" ]; do
    case "$queue" in */*) c=${queue%%/*}; queue=${queue#*/};; *) c=$queue; queue="";; esac
    case "$c" in
      ""|.) continue;;
      ..) [ -n "$out" ] || die2 "the base symlink ${sl_path[$i]} leaves the repo"
          case "$out" in */*) out=${out%/*};; *) out="";; esac; continue;;
    esac
    out="$out${out:+/}$c"
    link_index "$out" || continue
    r=$LI
    steps=$((steps + 1))
    [ "$steps" -le "$MAXSTEPS" ] || die2 "symlink chain too deep or looping at ${sl_path[$i]}"
    # next real component of what remains, to spot `link/..`
    rest=$queue
    while :; do
      case "$rest" in */*) peek=${rest%%/*};; *) peek=$rest;; esac
      case "$peek" in ""|.) [ -n "$rest" ] || break; case "$rest" in */*) rest=${rest#*/};; *) rest="";; esac; continue;; esac
      break
    done
    [ "$peek" != .. ] || die2 "a '..' follows the symlinked component $out (from ${sl_path[$i]})"
    case "$out" in */*) out=${out%/*};; *) out="";; esac
    queue="${sl_xraw[$r]}${queue:+/$queue}"
  done
  [ -n "$out" ] || die2 "the base symlink ${sl_path[$i]} resolves to the repo root"
  lw "$out"; RES=$LW
}
pn=(); pr=(); pairs=$'\n'
add_pair() { # add_pair <name> <real>: records a new pair, failing closed over the limit
  [ "${#1}" -le 4096 ] || die2 "a symlink alias name is oversize"
  pn+=("$1"); pr+=("$2"); pairs="$pairs$1"$'\t'"$2"$'\n'
  [ "${#pn[@]}" -le "$MAXPAIRS" ] || die2 "too many symlink aliases on the base"
}
for i in "${!sl_path[@]}"; do
  resolve_link "$i"
  case "${sl_path[$i]}" in "$RES"/*) die2 "symlink cycle: ${sl_path[$i]} lies under its own target";; esac
  add_pair "${sl_path[$i]}" "$RES"
done
# Names of names: a link that itself sits under another link's real path is also reachable through that link's name.
# Add pairs until none is new (bounded; overflow fails closed).
round=0; added=1
while [ "$added" = 1 ]; do
  added=0; round=$((round + 1))
  [ "$round" -le "$MAXSTEPS" ] || die2 "too many symlink aliases on the base"
  m=${#pn[@]}
  for ((x = 0; x < m; x++)); do
    for ((y = 0; y < m; y++)); do
      case "${pn[$x]}" in "${pr[$y]}"/*) ;; *) continue;; esac
      nn="${pn[$y]}${pn[$x]#"${pr[$y]}"}"
      case "$nn" in "${pr[$x]}"/*) die2 "symlink cycle at $nn";; esac
      case "$pairs" in *$'\n'"$nn"$'\t'"${pr[$x]}"$'\n'*) continue;; esac
      add_pair "$nn" "${pr[$x]}"; added=1
    done
  done
done
self_protected() { [ -n "$(protected_why "$1")" ] || [ -n "$(protected_why "$1/")" ]; }
# alias_names <lowercased path>: sets ANAMES to every name the path has through the base symlinks (docs -> site/docs
# makes site/docs/runbooks/x also docs/runbooks/x), and ARX to the pair index each came from.
alias_names() {
  local x rest; ANAMES=(); ARX=()
  for ((x = 0; x < ${#pn[@]}; x++)); do
    case "$1" in "${pr[$x]}") rest="";; "${pr[$x]}"/*) rest=${1#"${pr[$x]}"};; *) continue;; esac
    ANAMES+=("${pn[$x]}$rest"); ARX+=("$x")
  done
}
# alias_why: report why any name in ANAMES is protected.
alias_why() {
  local k x nm w rest
  for k in "${!ANAMES[@]}"; do
    x=${ARX[$k]}; nm=${ANAMES[$k]}; rest=${nm#"${pn[$x]}"}
    w=$(protected_why "$nm") || exit 2; [ -n "$w" ] || { [ -n "$rest" ] || w=$(protected_why "$nm/") || exit 2; }
    [ -n "$w" ] || continue
    if self_protected "${pn[$x]}"; then printf 'target of a protected symlink'; else printf '%s (via a base symlink)' "$w"; fi
    return
  done
}
test_edit() { # test_edit <status> <lowercased name>: an existing test edited or deleted
  case "$1:$2" in [MDT]:tests/*|[MDT]:*/tests/*|[MDT]:*_test.*|[MDT]:*_tests.*|[MDT]:*.test.*|[MDT]:*.spec.*|[MDT]:*/test_*|[MDT]:test_*|[MDT]:*/tests.rs|[MDT]:*/test.rs|[MDT]:*.snap) return 0;; esac
  return 1
}
hits=0; n=0
flag() { printf 'PROTECTED %s: %q\n' "$1" "$2"; hits=$((hits + 1)); }
while IFS= read -r -d '' meta; do
  IFS= read -r -d '' path || { echo "malformed git output" >&2; exit 2; }
  n=$((n + 1))
  [ "${meta#:}" != "$meta" ] || { echo "malformed git output" >&2; exit 2; }
  # shellcheck disable=SC2086
  set -- ${meta#:}   # oldmode newmode oldsha newsha status
  oldmode=${1:-} newmode=${2:-}
  lw "$path"; lc=$LW
  why=$(protected_why "$lc") || exit 2
  case "$path" in
    *[!A-Za-z0-9._/@+-]*) why="unusual characters in path (spaces, non-ASCII, control or Windows alias characters)";;
  esac
  case "$lc" in ../*|*/../*|*/..|./*|*/./*) why="odd path component";; esac
  case "$oldmode:$newmode" in
    120000:*|*:120000) why="symlink";;
    160000:*|*:160000) why="submodule";;
  esac
  alias_names "$lc"
  aw=$(alias_why) || exit 2
  case "$aw" in "target of"*) why=$aw;; ?*) [ -n "$why" ] || why=$aw;; esac
  # a PR that edits or deletes an existing test cannot be vouched for by its own green CI (new test files are fine);
  # this also holds for every name the path has through a base symlink (tests -> t, edit t/integration.rs)
  if [ -z "$why" ]; then
    for nm in "$lc" ${ANAMES[@]+"${ANAMES[@]}"}; do
      if test_edit "${5:-}" "$nm"; then why="existing test modified or deleted"; break; fi
    done
  fi
  [ -n "$why" ] && flag "$why" "$path"
done <"$tmp"
echo "files $n"
[ "$hits" -eq 0 ] && exit 0
exit 1
