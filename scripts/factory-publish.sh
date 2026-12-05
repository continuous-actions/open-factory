#!/usr/bin/env bash
# Publish step of the issue-to-PR workflow. Runs in a trusted checkout with a write token and never runs agent code.
# Inputs (env): ART (dir with result.bundle, pr-body.md, question.md), BASE_SHA, N (issue number), BASE (default branch),
# REPO, AGENT_RESULT, GH_TOKEN. Test hooks: PUSH_URL (default: the GitHub remote), GH (default: gh).
set -euo pipefail
GH=${GH:-gh}
: "${ART:?}" "${BASE_SHA:?}" "${N:?}" "${BASE:?}" "${REPO:?}"
case "$N" in ''|*[!0-9]*) echo "bad issue number" >&2; exit 1 ;; esac
comment() { "$GH" issue comment "$N" --repo "$REPO" --body "$1"; }
if [ ! -f "$ART/result.bundle" ]; then
  if [ -s "$ART/question.md" ]; then "$GH" issue comment "$N" --repo "$REPO" --body-file "$ART/question.md"
  else comment "The factory run ended without a change (agent job: ${AGENT_RESULT:-unknown})."; fi
  exit 0
fi
# The bundle is untrusted: verify objects, require that it builds on the base the agent started from.
git -c transfer.fsckObjects=true fetch "$ART/result.bundle" HEAD:refs/heads/factory-result
git merge-base --is-ancestor "$BASE_SHA" factory-result || { comment "Factory result does not build on the base commit; not published."; exit 1; }
[ "$(git rev-list --count "$BASE_SHA..factory-result")" -le 50 ] || { comment "Factory result has too many commits; not published."; exit 1; }
list=$(mktemp)
git -c core.quotepath=off diff --no-renames --name-only -z "$BASE_SHA" factory-result > "$list"
if grep -zqE '^(\.github/|\.claude/(settings|hooks/|rules/)|\.agents/hooks/|\.codex/|\.cursor/|\.gemini/|scripts/factory-)' "$list"; then
  comment "The factory run touched protected paths (.github, agent settings or hooks, factory scripts), so it was not published."; exit 1
fi
if git diff "$BASE_SHA" factory-result | grep -qE 'sk-ant-|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}|-----BEGIN [A-Z ]*PRIVATE KEY'; then
  comment "The factory run's diff looks like it contains a secret, so it was not published."; exit 1
fi
url=${PUSH_URL:-https://github.com/${REPO}.git}
auth=$(printf 'x-access-token:%s' "${GH_TOKEN:-}" | base64 -w0)
git -c "http.extraheader=AUTHORIZATION: basic ${auth}" push "$url" "refs/heads/factory-result:refs/heads/factory/issue-${N}"
body=$(mktemp); printf 'Closes #%s\n\n' "$N" > "$body"
if [ -f "$ART/pr-body.md" ] && ! grep -qE 'sk-ant-|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}' "$ART/pr-body.md"; then head -c 20000 "$ART/pr-body.md" >> "$body"; fi
"$GH" pr create --draft --repo "$REPO" --base "$BASE" --head "factory/issue-${N}" --title "Factory: resolve #${N}" --body-file "$body"
