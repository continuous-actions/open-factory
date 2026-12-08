#!/usr/bin/env bash
# PreToolUse guard for connector (MCP) tools that release: send, publish, delete, cancel, share or otherwise change things
# other people see. Draft and read tools pass. Exit 2 blocks. A human can allow release for one session by starting it with
# OPEN_FACTORY_ALLOW_RELEASE=1; the agent cannot set that for itself.
set -u
command -v jq >/dev/null 2>&1 || { echo "connector-guard: jq is required; blocking." >&2; exit 2; }
name=$(jq -r '.tool_name // empty' 2>/dev/null) || name=""
case "$name" in mcp__*) ;; *) exit 0;; esac
[ "${OPEN_FACTORY_ALLOW_RELEASE:-}" = 1 ] && exit 0
tool=${name##*__}
shopt -s nocasematch
# Draft-first tools are fine; match them before the release verbs.
if [[ "$tool" =~ (^|[_-])(create|update|get|list|read|search|query|fetch)[_-]?(draft|drafts)([_-]|$) ]] || [[ "$tool" =~ ^(get|list|read|search|query|fetch|find|describe|download|view)([_-]|$) ]]; then exit 0; fi
if [[ "$tool" =~ (^|[_-])(send|forward|reply|publish|post|delete|trash|remove|cancel|share|invite|deploy|release|merge|submit|approve|spam|transfer|pay|purchase|order|destroy|archive)([_-]|$) ]]; then
  echo "Blocked: connector tool '$name' sends, publishes or deletes. Draft it instead and let a human release it (or the human starts the session with OPEN_FACTORY_ALLOW_RELEASE=1)." >&2
  exit 2
fi
exit 0
