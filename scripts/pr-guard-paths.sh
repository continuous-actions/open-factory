#!/usr/bin/env bash
# Usage: scripts/pr-guard-paths.sh <base-rev> <head-rev>
# Fails closed. Lists what a PR changes using git (not `gh pr diff --name-only`, which hides the old path of a
# rename and mangles paths containing " b/") and reports any path the factory must not self-merge: hooks, guard
# scripts, CI, agent instructions, tool configs, symlinks, submodules, and anything with unusual characters.
# It only reads git objects; it never checks anything out and runs nothing from the PR. Run the BASE branch's copy
# of this script (git show <base>:scripts/pr-guard-paths.sh), not the PR's.
# Exit 0 = nothing protected touched; 1 = protected or suspicious paths (listed on stdout); 2 = could not check.
# Known limits: symlinked parents of protected paths and links seen through another symlink are not fully resolved, and runtime grows with the number of symlinks (follow-up #92).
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

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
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
normalize() { # normalize <dir> <target>: resolve ./ and ../ lexically, print the repo-relative path (nothing if it escapes)
  local out="" part rest="$1/$2" IFS=/ noglob=1
  case $- in *f*) noglob=0;; esac
  set -f   # no globbing of the unquoted split below
  for part in $rest; do
    case "$part" in
      ""|.) ;;
      ..) case "$out" in */*) out=${out%/*};; ?*) out="";; *) [ "$noglob" = 1 ] && set +f; return 0;; esac;;
      *) out="$out${out:+/}$part";;
    esac
  done
  [ "$noglob" = 1 ] && set +f
  printf '%s' "$out"
}
# Symlinks already on the base that are, or sit at, protected paths (a file such as CLAUDE.md, or a whole directory
# such as .claude -> tools/claude): editing the target is editing the protected path.
git ls-tree -r -z "$b" >"$tree" 2>/dev/null || { echo "git ls-tree failed" >&2; exit 2; }
# Every symlink on the base: its own path and its lexically resolved target (both lowercased).
sl_path=(); sl_tgt=(); sl_bad=()
while IFS= read -r -d '' rec; do
  [ "${rec%% *}" = 120000 ] || continue
  lpath=${rec#*$'\t'}; sha=${rec#* blob }; sha=${sha%%$'\t'*}
  tgt=$(git cat-file blob "$sha" 2>/dev/null) || { echo "cannot read a symlink target on the base" >&2; exit 2; }
  dir=${lpath%/*}; [ "$dir" = "$lpath" ] && dir=""
  bad=""
  case "$tgt" in /*) bad="an absolute target";; esac
  [ "$(git cat-file -s "$sha" 2>/dev/null)" = "${#tgt}" ] || bad="odd bytes in its target"
  sl_path+=("$(lower "$lpath")"); sl_tgt+=("$(lower "$(normalize "$dir" "$tgt")")"); sl_bad+=("$bad")
done <"$tree"
aliases=$'\n'
alias_hit() { # alias_hit <lowercased path>: is it a protected symlink's target, or inside one?
  local a
  while IFS= read -r a; do
    [ -n "$a" ] || continue
    case "$1" in "$a"|"$a"/*) return 0;; esac
  done <<<"$aliases"
  return 1
}
# Symlinks that are, sit at, or sit inside a protected path (a file such as CLAUDE.md, a whole directory such as
# .claude -> tools/claude, or a link inside such a target): editing the target is editing the protected path.
# Repeat until no new alias appears so chains are followed.
changed=1
while [ "$changed" = 1 ]; do
  changed=0
  for i in "${!sl_path[@]}"; do
    l=${sl_path[$i]}
    [ -n "$(protected_why "$l")" ] || [ -n "$(protected_why "$l/")" ] || alias_hit "$l" || continue
    [ -z "${sl_bad[$i]}" ] || { echo "a protected symlink on the base ($l) has ${sl_bad[$i]}: a human must review this PR" >&2; exit 2; }
    a=${sl_tgt[$i]}
    [ -n "$a" ] || { echo "a protected symlink on the base ($l) resolves to the repo root or outside the repo: a human must review this PR" >&2; exit 2; }
    case "$aliases" in *$'\n'"$a"$'\n'*) ;; *) aliases="$aliases$a"$'\n'; changed=1;; esac
  done
done
# logical_why <lowercased path>: for a path under any base symlink's target, rebuild the path as seen through the
# symlink (docs -> site/docs makes site/docs/runbooks/x also docs/runbooks/x) and report the protected reason.
logical_why() {
  local i t r w
  for i in "${!sl_path[@]}"; do
    t=${sl_tgt[$i]}; [ -n "$t" ] || continue
    case "$1" in "$t"/*) r=${1#"$t"};; *) continue;; esac
    w=$(protected_why "${sl_path[$i]}$r"); [ -n "$w" ] && { printf '%s' "$w (via a base symlink)"; return; }
  done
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
  lc=$(lower "$path")
  why=$(protected_why "$lc")
  case "$path" in
    *[!A-Za-z0-9._/@+-]*) why="unusual characters in path (spaces, non-ASCII, control or Windows alias characters)";;
  esac
  case "$lc" in ../*|*/../*|*/..|./*|*/./*) why="odd path component";; esac
  case "$oldmode:$newmode" in
    120000:*|*:120000) why="symlink";;
    160000:*|*:160000) why="submodule";;
  esac
  [ -n "$why" ] || why=$(logical_why "$lc")
  alias_hit "$lc" && why="target of a protected symlink"
  # a PR that edits or deletes an existing test cannot be vouched for by its own green CI (new test files are fine)
  [ -z "$why" ] && case "${5:-}:$lc" in [MDT]:tests/*|[MDT]:*/tests/*|[MDT]:*_test.*|[MDT]:*_tests.*|[MDT]:*.test.*|[MDT]:*.spec.*|[MDT]:*/test_*|[MDT]:test_*|[MDT]:*/tests.rs|[MDT]:*/test.rs|[MDT]:*.snap) why="existing test modified or deleted";; esac
  [ -n "$why" ] && flag "$why" "$path"
done <"$tmp"
echo "files $n"
[ "$hits" -eq 0 ] && exit 0
exit 1
