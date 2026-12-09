#!/usr/bin/env bash
# PreToolUse guard for connector (MCP) tools whose NAME says they release: send, publish, delete, cancel, share, push, invite,
# schedule, create/update an event, pull request or issue, move money. Name-based only: move, restore, execute and run_action names are blocked unless they start like a read
# (list_, get_, search_ ...); other catch-all tools (browser_click, dispatch_workflow) are not judged. Draft tools and plain reads pass. Exit 2 blocks.
# A human can allow release by starting the session with OPEN_FACTORY_ALLOW_RELEASE=1, or allow single tools with
# OPEN_FACTORY_ALLOW_TOOLS=name1,name2 (full tool names). Both are session environment set outside the agent; a Claude Code
# agent that can write .claude/settings.local.json could set them for later sessions, so keep that file out of agent reach.
set -u
command -v jq >/dev/null 2>&1 || { echo "connector-guard: jq is required; blocking." >&2; exit 2; }
in=$(cat)
rule=""
audit_denied() {   # a block (exit 2) is recorded as a "denied" audit line (opt-in; metadata only)
  local rc=$? d
  [ "$rc" = 2 ] || return 0
  [ "${OPEN_FACTORY_AUDIT:-}" = 1 ] || [ -e "${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit.enabled" ] || return 0
  d=$(dirname -- "${BASH_SOURCE[0]}"); [ -f "$d/audit-log.sh" ] || return 0
  # never wait on the audit write: bounded by timeout when there is one, else detached; all fds redirected, exit code stays 2
  if command -v timeout >/dev/null 2>&1; then printf '%s' "$in" | OPEN_FACTORY_AUDIT_LOCK_WAIT=1 timeout 3 bash "$d/audit-log.sh" denied connector-guard "${rule:-unclassified}" >/dev/null 2>&1 || true
  else ( printf '%s' "$in" | OPEN_FACTORY_AUDIT_LOCK_WAIT=1 bash "$d/audit-log.sh" denied connector-guard "${rule:-unclassified}" >/dev/null 2>&1 & ) >/dev/null 2>&1 || true; fi
}
trap audit_denied EXIT
name=$(printf '%s' "$in" | jq -er '.tool_name' 2>/dev/null) || { rule=unreadable-payload; echo "connector-guard: could not read the tool name; blocking." >&2; exit 2; }
case "$name" in mcp__*) ;; *) exit 0;; esac
[ "${OPEN_FACTORY_ALLOW_RELEASE:-}" = 1 ] && exit 0
case ",${OPEN_FACTORY_ALLOW_TOOLS:-}," in *",$name,"*) exit 0;; esac
tool=${name#mcp__}; tool=${tool#*__}                       # drop mcp__<server>__ only
tok=$(printf '%s' "$tool" | sed -E 's/([a-z0-9])([A-Z])/\1_\2/g' | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9\n' '_')
t="_${tok}_"
has() { [[ "$t" == *"_$1_"* ]]; }
strong="send publish unpublish delete remove trash destroy cancel share unshare invite deploy release merge submit approve spam push commit upload schedule refund payout transfer pay purchase order archive"
risky="move restore execute"   # only judged when the name does not start like a read
case "$tok" in list_*|get_*|search_*|read_*|describe_*|fetch_*|find_*|query_*|check_*) readonly=1;; *) readonly=0;; esac
if [ "$readonly" = 0 ]; then
  for v in $risky; do
    if has "$v" && ! has draft; then rule=moves-or-executes; echo "Blocked: connector tool '$name' looks like it moves, restores or executes something ($v). A human allows it with OPEN_FACTORY_ALLOW_TOOLS=$name." >&2; exit 2; fi
  done
fi
if [ "$readonly" = 0 ] && has run && has action; then rule=action-runner; echo "Blocked: connector tool '$name' is a catch-all action runner that can release anything. A human allows it with OPEN_FACTORY_ALLOW_TOOLS=$name." >&2; exit 2; fi
weak="reply forward post comment create update respond"
for v in $strong; do
  if has "$v"; then
    if has draft && ! has send && ! has publish && ! has delete; then continue; fi
    rule=releases; echo "Blocked: connector tool '$name' looks like it releases ($v). Draft instead and let a human release it, or the human allows it with OPEN_FACTORY_ALLOW_TOOLS=$name." >&2; exit 2
  fi
done
for v in $weak; do
  if has "$v"; then
    has draft && continue
    # create/update only matter for things other people see
    case "$v" in create|update|respond) for o in event events message pull request issue comment invoice subscription page pages file calendar; do has "$o" && { rule=writes-shared; echo "Blocked: connector tool '$name' writes something others see ($v $o). Draft instead, or the human allows it with OPEN_FACTORY_ALLOW_TOOLS=$name." >&2; exit 2; }; done;; *) rule=sends-or-posts; echo "Blocked: connector tool '$name' looks like it sends or posts ($v). Draft instead, or the human allows it with OPEN_FACTORY_ALLOW_TOOLS=$name." >&2; exit 2;; esac
  fi
done
exit 0
