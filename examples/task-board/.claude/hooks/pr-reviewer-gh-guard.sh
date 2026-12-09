#!/usr/bin/env bash
# PreToolUse guard for the pr-reviewer subagent (wired in its frontmatter by the generator).
# Claude Code's `tools:` field takes tool names, not Bash(...) patterns, so the agent gets all of Bash and
# this hook is what limits it: allow only the exact shapes `gh pr view|diff|checks <number>` (plus `--json headRefOid` or `--name-only`). Exit 2 blocks.
set -u
command -v jq >/dev/null 2>&1 || { echo "pr-reviewer guard: jq is required; blocking." >&2; exit 2; }
in=$(cat)
rule=""
audit_denied() {   # a block (exit 2) is recorded as a "denied" audit line (opt-in; metadata only)
  local rc=$? d
  [ "$rc" = 2 ] || return 0
  [ "${OPEN_FACTORY_AUDIT:-}" = 1 ] || [ -e "${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit.enabled" ] || return 0
  d=$(dirname -- "${BASH_SOURCE[0]}"); [ -f "$d/audit-log.sh" ] || return 0
  # never wait on the audit write: bounded by timeout when there is one, else detached; all fds redirected, exit code stays 2
  if command -v timeout >/dev/null 2>&1; then printf '%s' "$in" | OPEN_FACTORY_AUDIT_LOCK_WAIT=1 timeout 3 bash "$d/audit-log.sh" denied pr-reviewer-gh-guard "${rule:-unclassified}" >/dev/null 2>&1 || true
  else ( printf '%s' "$in" | OPEN_FACTORY_AUDIT_LOCK_WAIT=1 bash "$d/audit-log.sh" denied pr-reviewer-gh-guard "${rule:-unclassified}" >/dev/null 2>&1 & ) >/dev/null 2>&1 || true; fi
}
trap audit_denied EXIT
cmd=$(printf '%s' "$in" | jq -r '.tool_input.command // empty' 2>/dev/null) || cmd=""
[ -n "$cmd" ] || { echo "pr-reviewer guard: could not read the command; blocking." >&2; exit 2; }
case "$cmd" in
  *[\;\&\|\`\$\(\)\<\>\{\}\\]* | *$'\n'* | *$'\r'*)
    rule=shell-operators; echo "Blocked: pr-reviewer may run only a single plain 'gh pr view|diff|checks' command (no shell operators)." >&2; exit 2;;
esac
# Exact shapes only, with single spaces and a bare PR number: no -R/--repo (it would read an attacker's repo), no URL or
# host, no other flags. The repo is the one the session is in.
if [[ "$cmd" =~ ^gh\ pr\ (view|diff|checks)\ [0-9]+(\ --json\ headRefOid|\ --name-only)?$ ]]; then exit 0; fi
rule=not-allowed-command; echo "Blocked: pr-reviewer may run only 'gh pr view|diff|checks <number>' (view: optional --json headRefOid; diff: optional --name-only)." >&2
exit 2
