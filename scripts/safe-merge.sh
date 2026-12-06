#!/usr/bin/env bash
# Merge a PR only when it is safe: the head contains current base, CI ran on that exact head and is green,
# and the merge is pinned to that head SHA. Squash merge, no attribution footer in the commit message.
#
# usage: scripts/safe-merge.sh PR [--repo OWNER/REPO] [--title TITLE] [--wait SECONDS] [--ignore REGEX] [--skip-ci REASON] [--dry-run]
# --skip-ci REASON: owner-approved bypass of the CI check only (for example while Actions is unavailable). The head must
#   still contain current base and the merge is still pinned to the head SHA. REASON is required and printed.
# exit:  0 merged (or dry-run ok) | 3 CI red | 4 head behind base | 5 CI still running at timeout
#        6 PR not open | 7 no checks ran on the head | 1 usage or API error
# Needs `gh` (REST only) and `jq`. It never edits the PR body and never merges a stale head.
set -u
PR=""; REPO=""; TITLE=""; WAIT=600; IGNORE='Socket Security'; DRY=0; SKIPCI=""
val() { case "${2:-}" in ''|-*) echo "$1 needs a value" >&2; exit 1;; esac; }
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) val "$1" "${2:-}"; REPO=$2; shift 2;; --title) val "$1" "${2:-}"; TITLE=$2; shift 2;; --wait) val "$1" "${2:-}"; WAIT=$2; shift 2;;
    --ignore) val "$1" "${2:-}"; IGNORE=$2; shift 2;; --dry-run) DRY=1; shift;;
    --skip-ci) case "${2:-}" in ''|-*) echo "--skip-ci needs a reason" >&2; exit 1;; esac; SKIPCI=$2; shift 2;;
    -h|--help) sed -n 2,10p "$0"; exit 0;;
    -*) echo "unknown option $1" >&2; exit 1;; *) PR=$1; shift;;
  esac
done
case "$PR" in ''|*[!0-9]*) echo "usage: safe-merge.sh PR [--repo OWNER/REPO] [--title T] [--wait S] [--ignore RE] [--skip-ci REASON] [--dry-run]" >&2; exit 1;; esac
case "$WAIT" in ''|*[!0-9]*) echo "--wait needs a number of seconds" >&2; exit 1;; esac
if [ -z "$REPO" ]; then
  url=$(git remote get-url origin 2>/dev/null) || { echo "no origin remote; pass --repo" >&2; exit 1; }
  REPO=$(printf '%s' "$url" | sed -E 's#^(git@[^:]+:|https?://[^/]+/)##; s#\.git$##')
fi
api() { gh api "$@"; }
info=$(api "repos/$REPO/pulls/$PR") || { echo "cannot read PR $PR" >&2; exit 1; }
[ "$(printf '%s' "$info" | jq -r .state)" = open ] || { echo "PR $PR is not open" >&2; exit 6; }
BASE=$(printf '%s' "$info" | jq -r .base.ref)
[ -n "$TITLE" ] || TITLE="$(printf '%s' "$info" | jq -r .title) (#$PR)"

behind() { api "repos/$REPO/compare/$BASE...$1" --jq .behind_by; }
checks() { # prints "total pending bad" for the head, ignoring checks whose name matches $IGNORE
  api "repos/$REPO/commits/$1/check-runs?per_page=100" | jq -r --arg ig "$IGNORE" '
    [.check_runs[] | select(.name | test($ig) | not)] as $c
    | "\($c|length) \([$c[]|select(.status!="completed")]|length) \([$c[]|select(.status=="completed" and (.conclusion|IN("success","skipped","neutral")|not))]|length)"'
}

SHA=$(printf '%s' "$info" | jq -r .head.sha)
b=$(behind "$SHA") || exit 1
if [ "$b" != 0 ]; then echo "head $SHA is $b commit(s) behind $BASE: merge $BASE into the branch, push, and let CI run on it" >&2; exit 4; fi
if [ -n "$SKIPCI" ]; then
  echo "WARNING: skipping the CI check on $SHA: $SKIPCI" >&2
else
  waited=0
  while :; do
    r=$(checks "$SHA") || exit 1
    read -r total pending bad <<<"$r"
    [ "$bad" -gt 0 ] && { echo "CI is red on $SHA ($bad failing check(s))" >&2; exit 3; }
    # no checks yet usually means CI has not started: keep waiting, and only fail once the wait is spent
    [ "$pending" = 0 ] && [ "$total" -ge 1 ] && break
    if [ "$waited" -ge "$WAIT" ]; then
      [ "$total" -ge 1 ] || { echo "no CI checks ran on $SHA after ${WAIT}s (is CI configured for this branch?)" >&2; exit 7; }
      echo "CI still running on $SHA after ${WAIT}s" >&2; exit 5
    fi
    sleep 15; waited=$((waited + 15))
  done
fi

# re-check right before merging: the base may have moved, or someone may have pushed to the branch
info=$(api "repos/$REPO/pulls/$PR") || exit 1
[ "$(printf '%s' "$info" | jq -r .head.sha)" = "$SHA" ] || { echo "branch moved while waiting; re-run" >&2; exit 4; }
b=$(behind "$SHA") || exit 1
[ "$b" = 0 ] || { echo "$BASE moved while waiting (head now $b behind); refresh the branch and re-run" >&2; exit 4; }

if [ "$DRY" = 1 ]; then echo "dry-run ok: would squash-merge PR $PR at $SHA as \"$TITLE\""; exit 0; fi
if [ "$(printf '%s' "$info" | jq -r .draft)" = true ]; then
  api -X POST "repos/$REPO/pulls/$PR/ccr/ready_for_review" >/dev/null 2>&1 \
    || api -X POST "repos/$REPO/pulls/$PR/ready_for_review" >/dev/null 2>&1 || true
fi
out=$(api -X PUT "repos/$REPO/pulls/$PR/merge" -f merge_method=squash -f sha="$SHA" -f commit_title="$TITLE" -f commit_message="" --jq .merged) || { echo "merge refused: $out" >&2; exit 1; }
if [ "$out" = true ]; then echo "merged PR $PR at $SHA"; else echo "merge not completed: $out" >&2; exit 1; fi
