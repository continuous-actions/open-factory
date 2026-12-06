#!/usr/bin/env bash
# Merge a PR only when it is safe: the head contains current base, CI ran on that exact head and is green,
# and the merge is pinned to that head SHA. Squash merge, no attribution footer in the commit message.
#
# usage: scripts/safe-merge.sh PR [--repo OWNER/REPO] [--title TITLE] [--wait SECONDS] [--ignore REGEX] [--skip-ci REASON] [--allow-review-bypass] [--sha HEAD_SHA] [--dry-run]
# --skip-ci REASON: owner-approved bypass of the CI check only (for example while Actions is unavailable). The head must
#   still contain current base and the merge is still pinned to the head SHA. REASON is required and printed.
# exit:  0 merged (or dry-run ok) | 3 CI red | 4 head behind base, head moved or retargeted | 5 CI still running at timeout
#        6 PR not open | 7 no checks ran on the head | 9 required approvals missing | 1 usage or API error
# Required review: an admin or bypass-actor token is allowed to merge a PR that lacks the approvals the base branch
# requires, and GitHub does it without a word. So this script counts the approvals itself and refuses (exit 9) unless you
# pass --allow-review-bypass, which says "I know review is being skipped". It exits 9 too when it cannot read both the
# rulesets and the classic protection (a non-admin token cannot read the latter), or the rules need code-owner review,
# last-push approval or thread resolution, which it cannot check. Approvals from GitHub Apps are not counted.
# Needs `gh` (REST only) and `jq`. It never edits the PR body and never merges a stale head.
set -u
PR=""; REPO=""; TITLE=""; WAIT=600; IGNORE='Socket Security'; DRY=0; BYPASS=0; WANT=""; SKIPCI=""
val() { case "${2:-}" in ''|-*) echo "$1 needs a value" >&2; exit 1;; esac; }
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) val "$1" "${2:-}"; REPO=$2; shift 2;; --title) val "$1" "${2:-}"; TITLE=$2; shift 2;; --wait) val "$1" "${2:-}"; WAIT=$2; shift 2;;
    --ignore) val "$1" "${2:-}"; IGNORE=$2; shift 2;; --dry-run) DRY=1; shift;;
    --allow-review-bypass) BYPASS=1; shift;;
    --sha) val "$1" "${2:-}"; WANT=$2; shift 2;;
    --skip-ci) case "${2:-}" in ''|-*) echo "--skip-ci needs a reason" >&2; exit 1;; esac; SKIPCI=$2; shift 2;;
    -h|--help) sed -n 2,14p "$0"; exit 0;;
    -*) echo "unknown option $1" >&2; exit 1;; *) PR=$1; shift;;
  esac
done
case "$PR" in ''|*[!0-9]*) echo "usage: safe-merge.sh PR [--repo OWNER/REPO] [--title T] [--wait S] [--ignore RE] [--skip-ci REASON] [--allow-review-bypass] [--sha SHA] [--dry-run]" >&2; exit 1;; esac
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
if [ -n "$WANT" ] && [ "$WANT" != "$SHA" ]; then echo "PR head is $SHA, not the expected $WANT: it moved; re-review before merging" >&2; exit 4; fi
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
[ "$(printf '%s' "$info" | jq -r .base.ref)" = "$BASE" ] || { echo "PR was retargeted while waiting; re-run" >&2; exit 4; }
b=$(behind "$SHA") || exit 1
[ "$b" = 0 ] || { echo "$BASE moved while waiting (head now $b behind); refresh the branch and re-run" >&2; exit 4; }

# Required review: count what the base branch demands and what this head has, so an admin token cannot skip it silently.
# GitHub counts only approvals from people with write access, on the current head. We do the same.
need=0; rules_known=0; classic_known=0; codeowner=0; lastpush=0; threads=0
if r=$(api "repos/$REPO/rules/branches/$BASE?per_page=100" 2>/dev/null); then
  rules_known=1
  need=$(printf '%s' "$r" | jq -r '[.[]? | select(.type=="pull_request") | .parameters.required_approving_review_count // 0] | max // 0') || { echo "cannot read the review rules (bad response)" >&2; exit 1; }
  case "$need" in ''|*[!0-9]*) echo "cannot read the review rules (bad response)" >&2; exit 1;; esac
  [ "$(printf '%s' "$r" | jq -r '[.[]? | select(.type=="pull_request") | .parameters.require_code_owner_review // false] | any')" = true ] && codeowner=1
  [ "$(printf '%s' "$r" | jq -r '[.[]? | select(.type=="pull_request") | .parameters.require_last_push_approval // false] | any')" = true ] && lastpush=1
  [ "$(printf '%s' "$r" | jq -r '[.[]? | select(.type=="pull_request") | .parameters.required_review_thread_resolution // false] | any')" = true ] && threads=1
fi
if p=$(api "repos/$REPO/branches/$BASE/protection" 2>&1); then
  classic_known=1
  pn=$(printf '%s' "$p" | jq -r '.required_pull_request_reviews.required_approving_review_count // 0') || { echo "cannot read branch protection (bad response)" >&2; exit 1; }
  case "$pn" in ''|*[!0-9]*) echo "cannot read branch protection (bad response)" >&2; exit 1;; esac
  [ "$pn" -gt "$need" ] && need=$pn
  [ "$(printf '%s' "$p" | jq -r '.required_pull_request_reviews.require_code_owner_reviews // false')" = true ] && codeowner=1
  [ "$(printf '%s' "$p" | jq -r '.required_pull_request_reviews.require_last_push_approval // false')" = true ] && lastpush=1
  [ "$(printf '%s' "$p" | jq -r '.required_conversation_resolution.enabled // false')" = true ] && threads=1
elif printf '%s' "$p" | grep -q 'Branch not protected'; then
  classic_known=1   # no classic protection is a known answer
fi
# Both reads must have worked: the rulesets and the classic rules each can demand approvals the other does not.
# A classic read needs admin on the repo, so a non-admin token lands in "unknown" here and gets exit 9: do not guess.
skip_msg=""
if [ "$rules_known" = 0 ] || [ "$classic_known" = 0 ]; then
  skip_msg="could not read both the rulesets and the classic branch protection for $BASE (the classic read needs admin), so required review cannot be checked"
elif [ "$codeowner" = 1 ]; then
  skip_msg="$BASE requires code-owner review, which this script cannot verify"
elif [ "$lastpush" = 1 ]; then
  skip_msg="$BASE requires approval of the most recent push by someone other than the pusher, which this script cannot verify"
elif [ "$threads" = 1 ]; then
  skip_msg="$BASE requires all review threads to be resolved, which this script cannot verify"
elif [ "$need" -gt 0 ]; then
  author=$(printf '%s' "$info" | jq -r .user.login)
  rv=""; pg=1
  while :; do
    c=$(api "repos/$REPO/pulls/$PR/reviews?per_page=100&page=$pg") || exit 1
    rv+=$(printf '%s' "$c" | jq -c '.[]') || exit 1; rv+=$'\n'
    [ "$(printf '%s' "$c" | jq 'length')" -lt 100 ] && break
    pg=$((pg + 1)); [ "$pg" -gt 20 ] && { echo "too many reviews to read" >&2; exit 1; }
  done
  # approvals count only on this head; a reviewer's latest decisive review on ANY commit still blocks if it requests changes
  cand=$(printf '%s' "$rv" | jq -rs --arg sha "$SHA" --arg a "$author" '
    [.[] | select(.user.login != $a and .commit_id == $sha and (.state|IN("APPROVED","CHANGES_REQUESTED","DISMISSED")))]
    | group_by(.user.login) | map(last | select(.state=="APPROVED") | .user.login) | .[]') || exit 1
  blockers=$(printf '%s' "$rv" | jq -rs --arg a "$author" '
    [.[] | select(.user.login != $a and (.state|IN("APPROVED","CHANGES_REQUESTED","DISMISSED")))]
    | group_by(.user.login) | map(last | select(.state=="CHANGES_REQUESTED") | .user.login) | .[]') || exit 1
  have=0; set -f
  for u in $cand; do
    perm=$(api "repos/$REPO/collaborators/$u/permission" 2>/dev/null | jq -r '.permission // empty')
    case "$perm" in admin|maintain|write) have=$((have + 1));; esac
  done
  set +f
  if [ -n "$blockers" ]; then skip_msg="an outstanding change request from $(printf '%s' "$blockers" | tr '\n' ' ')blocks the merge until they approve or the review is dismissed"
  elif [ "$have" -lt "$need" ]; then skip_msg="$BASE requires $need approval(s) from people with write access and this head has $have"; fi
fi
if [ -n "$skip_msg" ]; then
  if [ "$BYPASS" = 1 ]; then echo "warning: $skip_msg; continuing because of --allow-review-bypass" >&2
  else
    echo "$skip_msg. A token with admin or bypass rights would merge anyway and skip review without saying so; refusing. Get an approval on $SHA, or pass --allow-review-bypass if skipping review is intended." >&2
    exit 9
  fi
fi

if [ "$DRY" = 1 ]; then echo "dry-run ok: would squash-merge PR $PR at $SHA as \"$TITLE\""; exit 0; fi
if [ "$(printf '%s' "$info" | jq -r .draft)" = true ]; then
  api -X POST "repos/$REPO/pulls/$PR/ccr/ready_for_review" >/dev/null 2>&1 \
    || api -X POST "repos/$REPO/pulls/$PR/ready_for_review" >/dev/null 2>&1 || true
fi
out=$(api -X PUT "repos/$REPO/pulls/$PR/merge" -f merge_method=squash -f sha="$SHA" -f commit_title="$TITLE" -f commit_message="" --jq .merged) || { echo "merge refused: $out" >&2; exit 1; }
if [ "$out" = true ]; then echo "merged PR $PR at $SHA"; else echo "merge not completed: $out" >&2; exit 1; fi
