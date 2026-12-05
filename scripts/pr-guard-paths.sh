#!/usr/bin/env bash
# Usage: scripts/pr-guard-paths.sh <base-rev> <head-rev>
# Fails closed. Lists what a PR changes using git (not `gh pr diff --name-only`, which hides the old side
# of a rename and mangles paths containing " b/") and reports any path the factory must not self-merge:
# hooks, guard scripts, agent instructions, CI, tool configs, symlinks, submodules.
# It only reads git objects; it never checks anything out and runs nothing from the PR.
# Exit 0 = nothing protected touched; 1 = protected or suspicious paths (listed on stdout); 2 = could not check.
set -u
[ $# -eq 2 ] || { echo "usage: $0 <base-rev> <head-rev>" >&2; exit 2; }
base=$1 head=$2
git rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repository" >&2; exit 2; }
b=$(git rev-parse --verify -q "$base^{commit}") || { echo "unknown base rev: $base" >&2; exit 2; }
h=$(git rev-parse --verify -q "$head^{commit}") || { echo "unknown head rev: $head" >&2; exit 2; }
mb=$(git merge-base "$b" "$h") || { echo "no merge base between base and head" >&2; exit 2; }
tmp=$(mktemp) || exit 2
trap 'rm -f "$tmp"' EXIT
# --no-renames: a rename shows as delete + add, so both the old and the new path are checked.
git -c core.quotePath=false diff --no-renames --no-ext-diff --raw -z "$mb" "$h" >"$tmp" 2>/dev/null || { echo "git diff failed" >&2; exit 2; }
echo "head $h"
hits=0; n=0
flag() { echo "PROTECTED $1: $2"; hits=$((hits + 1)); }
while IFS= read -r -d '' meta; do
  IFS= read -r -d '' path || { echo "malformed git output" >&2; exit 2; }
  n=$((n + 1))
  set -- ${meta#:}   # oldmode newmode oldsha newsha status
  oldmode=${1:-} newmode=${2:-}
  [ "${meta#:}" != "$meta" ] || { echo "malformed git output" >&2; exit 2; }
  lc=$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')
  why=""
  case "$lc" in
    *[[:cntrl:]]*|*" "*|../*|*/../*|*/..) why="odd characters in path";;
  esac
  case "/$lc" in
    */.claude/*|*/.claude-plugin/*|*/.agents/*|*/.codex/*|*/.cursor/*|*/.gemini/*|*/.github/*|*/.vscode/*|*/.devcontainer/*|*/.cargo/*|\
    */rules-src/*|*/agents-src/*|*/adapters/*|*/hooks/*) why="hook, agent, CI or tool config directory";;
    */agents.md|*/claude.md|*/gemini.md|*/.cursorrules|*/.mcp.json|*/.gitignore|*/.gitattributes|*/install.sh|*/install.ps1) why="agent instructions or installer";;
    */scripts/factory-check.sh|*/scripts/pr-guard-paths.sh) why="factory gate script";;
    */clippy.toml|*/.clippy.toml|*/rustfmt.toml|*/.rustfmt.toml|*/rust-toolchain|*/rust-toolchain.toml|*/deny.toml) why="lint, format or toolchain gate config";;
  esac
  case "$oldmode:$newmode" in
    120000:*|*:120000) why="symlink";;
    160000:*|*:160000) why="submodule";;
  esac
  [ -n "$why" ] && flag "$why" "$path"
done <"$tmp"
echo "files $n"
[ "$hits" -eq 0 ] && exit 0
exit 1
