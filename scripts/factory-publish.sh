#!/usr/bin/env bash
# Publish step of the issue-to-PR workflow. Runs in a trusted checkout with a write token and never runs agent code.
# Inputs (env): ART (dir with result.bundle, pr-body.md, question.md), BASE_SHA, N (issue number), BASE (default branch),
# REPO, AGENT_RESULT, GH_TOKEN. Test hooks: PUSH_URL (default: the GitHub remote), GH (default: gh).
set -euo pipefail
GH=${GH:-gh}
: "${ART:?}" "${BASE_SHA:?}" "${N:?}" "${BASE:?}" "${REPO:?}"
case "$N" in ''|*[!0-9]*) echo "bad issue number" >&2; exit 1 ;; esac
SECRET='sk-ant-|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}|-----BEGIN [A-Z ]*PRIVATE KEY'
comment() { "$GH" issue comment "$N" --repo "$REPO" --body "$1"; }
# Untrusted text from the agent: cap its size, refuse obvious secrets (scan a file, never a pipe: grep -q + pipefail fails open).
safe_text() { # file -> prints at most 20000 bytes, or fails
  local f; f=$(mktemp); head -c 20000 "$1" > "$f"
  if grep -aqE "$SECRET" "$f"; then return 1; fi
  cat "$f"
}
fail_comment() { comment "$1"; exit 1; }
if [ ! -f "$ART/result.bundle" ]; then
  if [ -s "$ART/question.md" ]; then
    q=$(mktemp); safe_text "$ART/question.md" > "$q" || fail_comment "The factory run's question looked like it contained a secret, so it was not posted."
    "$GH" issue comment "$N" --repo "$REPO" --body-file "$q"
  else comment "The factory run ended without a change (agent job: ${AGENT_RESULT:-unknown})."; fi
  exit 0
fi
# The bundle is untrusted: verify objects, require that it builds on the base the agent started from.
git -c transfer.fsckObjects=true fetch "$ART/result.bundle" HEAD:refs/heads/factory-result \
  || fail_comment "The factory result bundle could not be verified; not published."
git merge-base --is-ancestor "$BASE_SHA" factory-result || fail_comment "Factory result does not build on the base commit; not published."
[ "$(git rev-list --count "$BASE_SHA..factory-result")" -le 50 ] || fail_comment "Factory result has too many commits; not published."
list=$(mktemp)
git -c core.quotepath=off diff --no-renames --name-only -z "$BASE_SHA" factory-result > "$list"
# case-insensitive: .Claude/ lands in .claude/ on macOS and Windows checkouts
if grep -ziqE '^(\.github/|\.claude/|\.agents/|\.codex/|\.cursor/|\.gemini/|\.mcp\.json|agents\.md|claude\.md|gemini\.md|rules-src/|scripts/factory-)' "$list"; then
  fail_comment "The factory run touched protected paths (.github, agent config, skills, hooks, AGENTS.md, factory scripts), so it was not published."
fi
# A gitlink (mode 160000) is a nested repository or submodule: whoever checks it out recursively runs its config.
raw=$(mktemp); git diff --no-renames --raw -z "$BASE_SHA" factory-result > "$raw"
if grep -zqE '^:[0-7]{6} 160000 ' "$raw"; then
  fail_comment "The factory run added a submodule or nested repository (gitlink, mode 160000), so it was not published."
fi
diff_file=$(mktemp); git diff -a --no-textconv "$BASE_SHA" factory-result > "$diff_file"
added=$(mktemp); grep -a '^+' "$diff_file" > "$added" || true
if grep -aqE "$SECRET" "$added"; then fail_comment "The factory run's diff looks like it contains a secret, so it was not published."; fi
url=${PUSH_URL:-https://github.com/${REPO}.git}
auth=$(printf 'x-access-token:%s' "${GH_TOKEN:-}" | base64 | tr -d '\n')
if git diff --quiet "$BASE_SHA" factory-result; then comment "The factory run's commits made no net change; nothing published."; exit 0; fi
# Publish ONE commit built from the scanned tree, so history and commit messages the agent wrote are never pushed.
c=$(git -c user.name=open-factory -c user.email=open-factory@users.noreply.github.com commit-tree "factory-result^{tree}" -p "$BASE_SHA" -m "Factory: resolve #${N}") || fail_comment "Could not build the result commit; not published."
git -c "http.extraheader=AUTHORIZATION: basic ${auth}" push "$url" "${c}:refs/heads/factory/issue-${N}" \
  || fail_comment "Pushing factory/issue-${N} failed (does the branch already exist? delete it and re-label)."
body=$(mktemp); printf 'Closes #%s\n\n' "$N" > "$body"
# shellcheck disable=SC2016 # literal backticks for markdown
if [ "${AGENT_RESULT:-success}" != success ]; then printf '**Partial run: the agent job ended as `%s`. Review carefully.**\n\n' "$AGENT_RESULT" >> "$body"; fi
if [ -s "$ART/question.md" ]; then
  {
    printf '**Question from the agent:**\n\n'
    safe_text "$ART/question.md" || printf '(withheld: it looked like it contained a secret)'
    printf '\n\n'
  } >> "$body"
fi
if [ -f "$ART/pr-body.md" ]; then safe_text "$ART/pr-body.md" >> "$body" || printf '(PR description withheld: it looked like it contained a secret.)\n' >> "$body"; fi
"$GH" pr create --draft --repo "$REPO" --base "$BASE" --head "factory/issue-${N}" --title "Factory: resolve #${N}" --body-file "$body" \
  || fail_comment "Branch factory/issue-${N} was pushed but opening the PR failed (is 'Allow GitHub Actions to create and approve pull requests' enabled?)."
