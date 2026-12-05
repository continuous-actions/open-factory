#!/usr/bin/env bash
# PreToolUse (Edit|Write|MultiEdit|NotebookEdit|Read|Grep): block .env access and obvious secrets in written content.
# Fails closed if jq is missing. Bash commands are NOT covered (permissions.deny does not stop cat/grep in Bash); use a sandbox for untrusted runs.
command -v jq >/dev/null || { echo "Blocked: open-factory secret guard requires jq." >&2; exit 2; }
in=$(cat)
f=$(printf '%s' "$in" | jq -r '.tool_input.file_path // .tool_input.notebook_path // .tool_input.path // empty')
f=${f//\\//}   # Windows backslashes -> slashes
lc=$(printf '%s' "$f" | tr '[:upper:]' '[:lower:]')
while case "$lc" in *[[:space:]/.]) true;; *) false;; esac; do lc=${lc%?}; done   # trailing space/slash/dot
case "$lc" in
  *.example|*.sample|*.template) ;;
  */.env|*/.env.*|.env|.env.*|*.env|*/.envrc|.envrc)
    echo "Blocked: .env files are off-limits. Do not work around this; the user must handle .env themselves." >&2; exit 2;;
esac
body=$(printf '%s' "$in" | jq -r '[.tool_input.content, .tool_input.new_string, .tool_input.new_source, (.tool_input.edits[]?.new_string)] | map(select(. != null)) | join("\n")')
if printf '%s' "$body" | grep -Eq 'AKIA[0-9A-Z]{16}|-----BEGIN ([A-Z]+ )*PRIVATE KEY( BLOCK)?-----|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{60,}|xox[baprs]-[A-Za-z0-9-]{10,}|sk_live_[A-Za-z0-9]{16,}|(^|[^A-Za-z0-9])sk-(ant-|proj-)?[A-Za-z0-9_-]{32,}'; then
  echo "Blocked: content looks like a secret. Use env/config injection instead." >&2; exit 2
fi
exit 0
