#!/usr/bin/env bash
# Refuse to let a PR that edits the factory's own gates be checked out or self-merged by land-pr.
# A PR that changes the reviewer's guard hook, agent files, settings or CI would run its own version of
# those gates the moment it is checked out. This lists the files changed between the base branch and the
# head SHA from the API (no checkout, pinned to one SHA) and fails closed if any path is protected, if a
# rename touches one, if a name looks like a case or short-name trick, or if the list may be incomplete.
#
# A PR must target the default branch (a fork can aim at any old branch with weaker gates).
# usage: pr-guard-check.sh PR [--repo OWNER/REPO] [--sha HEAD_SHA]
#   --sha: the head you intend to check out or merge; the check fails (exit 4) if the PR head is anything else.
#   Run a copy made before the first checkout (cp it to a temp dir), never the one in a checked-out PR tree.
# exit:  0 clean (prints "clean <head sha>") | 8 protected path touched or list incomplete
#        4 head is not the expected sha, or is behind its base | 1 usage or API error
# Needs `gh` (REST only) and `jq`. Not covered: symlink or submodule mode changes (the API does not report modes)
# and code that runs when a PR is built (build.rs, proc macros, tests): never build a PR you did not write
# outside a sandbox.
set -u
PR=""; REPO=""; WANT=""
usage() { echo "usage: pr-guard-check.sh PR [--repo OWNER/REPO] [--sha HEAD_SHA]" >&2; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || usage; REPO=$2; shift 2;;
    --sha) [ $# -ge 2 ] || usage; WANT=$2; shift 2;;
    -h|--help) sed -n 2,15p "$0"; exit 0;;
    -*) echo "unknown option $1" >&2; exit 1;; *) PR=$1; shift;;
  esac
done
case "$PR" in ''|*[!0-9]*) usage;; esac
if [ -z "$REPO" ]; then
  url=$(git remote get-url origin 2>/dev/null) || { echo "no origin remote; pass --repo" >&2; exit 1; }
  REPO=$(printf '%s' "$url" | sed -E 's#^(git@[^:]+:|https?://[^/]+/)##; s#\.git$##')
fi
command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 1; }
info=$(gh api "repos/$REPO/pulls/$PR") || { echo "cannot read PR $PR" >&2; exit 1; }
SHA=$(printf '%s' "$info" | jq -r .head.sha) || exit 1; BASE=$(printf '%s' "$info" | jq -r .base.ref) || exit 1
[ -n "$SHA" ] && [ "$SHA" != null ] || { echo "no head sha" >&2; exit 1; }
DEF=$(gh api "repos/$REPO" | jq -r .default_branch) || exit 1
[ -n "$DEF" ] && [ "$DEF" != null ] || { echo "cannot read the default branch" >&2; exit 1; }
if [ "$BASE" != "$DEF" ]; then echo "PR targets $BASE, not the default branch $DEF; hand it to a human" >&2; exit 8; fi
if [ -n "$WANT" ] && [ "$WANT" != "$SHA" ]; then echo "PR head is $SHA, not the expected $WANT: it moved; start over" >&2; exit 4; fi

# Protected, compared case-insensitively. Directory names match with or without a trailing slash (a symlink named
# `.claude` is a file entry). Instruction files match at any depth.
PROTECTED='(^|/)(\.claude|\.agents|\.codex|\.cursor|\.gemini|\.cargo|\.githooks|\.husky|\.vscode)(/|$)|^(\.github|\.claude-plugin|hooks|agents-src|rules-src|adapters|dist)(/|$)|(^|/)(\.mcp\.json|\.cursorrules|\.pre-commit-config\.yaml|rust-toolchain(\.toml)?|\.gitmodules|\.gitattributes|\.lfsconfig)$|^scripts/(factory-check|factory-publish|safe-merge)\.sh$|(^|/)(claude|agents|gemini)(\.local|\.override)?\.md$|(^|/)codeowners$'
# Names that file systems may fold onto a protected name (non-ASCII, short names, trailing dot or space) are refused outright.
ODD='[^ -~]|~|[. ](/|$)'

# The compare API lists changed files only on its first page, and at most 300 of them.
chunk=$(gh api "repos/$REPO/compare/$BASE...$SHA?per_page=100&page=1") || { echo "cannot compare $BASE...$SHA" >&2; exit 1; }
behind=$(printf '%s' "$chunk" | jq -r '.behind_by | numbers') || exit 1
n=$(printf '%s' "$chunk" | jq '.files | length') || { echo "unexpected compare response" >&2; exit 1; }
[ -n "$behind" ] || { echo "unexpected compare response" >&2; exit 1; }
if [ "$n" -ge 300 ]; then echo "PR changes 300 or more files; the list may be incomplete. Hand it to a human." >&2; exit 8; fi
names=$(printf '%s' "$chunk" | jq -r '.files[] | .filename, (.previous_filename // empty)') || exit 1

lower=$(printf '%s' "$names" | LC_ALL=C tr 'A-Z' 'a-z')
hit=$(printf '%s\n' "$lower" | LC_ALL=C grep -E -e "$PROTECTED" -e '(^|/)\.\.(/|$)' -e '^/' -e "$ODD"); rc=$?
[ "$rc" -le 1 ] || { echo "path check failed (grep exit $rc)" >&2; exit 1; }
if [ -n "$hit" ]; then
  echo "PR $PR touches the factory's own gates or an odd path; do not check it out or self-merge it. Hand it to a human:" >&2
  printf '%s\n' "$hit" | sort -u | sed 's/^/  /' >&2
  exit 8
fi
if [ "$behind" != 0 ]; then echo "head $SHA is $behind commit(s) behind $BASE: merge $BASE into the branch first" >&2; exit 4; fi
echo "clean $SHA"
