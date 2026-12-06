#!/usr/bin/env bash
# Refuse to let a PR that edits the factory's own gates be self-merged or checked out by land-pr.
# A PR that changes the reviewer's guard hook, agent files, settings or CI would run its own version of
# those gates the moment it is checked out. This lists the PR's files from the API (no checkout) and fails
# closed if any path is protected, if a rename touches one, or if the file list may be incomplete.
#
# usage: scripts/pr-guard-check.sh PR [--repo OWNER/REPO]
# exit:  0 clean (prints "clean <head sha>") | 8 protected path touched or list incomplete
#        4 head is behind its base (a stale head carries old guard files) | 1 usage or API error
# Needs `gh` (REST only) and `jq`.
set -u
PR=""; REPO=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO=${2:-}; shift 2;;
    -h|--help) sed -n 2,10p "$0"; exit 0;;
    -*) echo "unknown option $1" >&2; exit 1;; *) PR=$1; shift;;
  esac
done
case "$PR" in ''|*[!0-9]*) echo "usage: pr-guard-check.sh PR [--repo OWNER/REPO]" >&2; exit 1;; esac
if [ -z "$REPO" ]; then
  url=$(git remote get-url origin 2>/dev/null) || { echo "no origin remote; pass --repo" >&2; exit 1; }
  REPO=$(printf '%s' "$url" | sed -E 's#^(git@[^:]+:|https?://[^/]+/)##; s#\.git$##')
fi
command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 1; }
info=$(gh api "repos/$REPO/pulls/$PR") || { echo "cannot read PR $PR" >&2; exit 1; }
SHA=$(printf '%s' "$info" | jq -r .head.sha); BASE=$(printf '%s' "$info" | jq -r .base.ref)
[ -n "$SHA" ] && [ "$SHA" != null ] || { echo "no head sha" >&2; exit 1; }

# Protected, compared case-insensitively (macOS and Windows file systems ignore case).
PROTECTED='^(\.claude|\.agents|\.codex|\.cursor|\.gemini|\.github|\.claude-plugin|hooks|agents-src|adapters|dist)/|^(\.mcp\.json|agents\.md|claude\.md|gemini\.md|\.gitmodules|scripts/(factory-check|factory-publish|safe-merge|pr-guard-check)\.sh)$'

names=""; page=1
while :; do
  chunk=$(gh api "repos/$REPO/pulls/$PR/files?per_page=100&page=$page") || { echo "cannot list PR files" >&2; exit 1; }
  n=$(printf '%s' "$chunk" | jq 'length') || exit 1
  names+=$(printf '%s' "$chunk" | jq -r '.[] | .filename, (.previous_filename // empty)')$'\n'
  [ "$n" -lt 100 ] && break
  page=$((page + 1))
  # the API stops at 3000 files: a list that long may be cut off, so it cannot be trusted
  [ "$page" -gt 30 ] && { echo "PR lists 3000 or more files; the list may be incomplete. Hand it to a human." >&2; exit 8; }
done

hit=$(printf '%s' "$names" | tr 'A-Z' 'a-z' | grep -E -e "$PROTECTED" -e '(^|/)\.\.(/|$)' -e '^/' || true)
if [ -n "$hit" ]; then
  echo "PR $PR touches the factory's own gates; do not check it out or self-merge it. Hand it to a human:" >&2
  printf '%s\n' "$hit" | sort -u | sed 's/^/  /' >&2
  exit 8
fi
b=$(gh api "repos/$REPO/compare/$BASE...$SHA" --jq .behind_by) || { echo "cannot compare with $BASE" >&2; exit 1; }
if [ "$b" != 0 ]; then echo "head $SHA is $b commit(s) behind $BASE: merge $BASE into the branch first" >&2; exit 4; fi
echo "clean $SHA"
