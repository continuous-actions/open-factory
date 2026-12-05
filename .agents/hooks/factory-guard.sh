#!/usr/bin/env bash
# Open Factory guard wrapper for Codex, Cursor, Gemini CLI and Copilot.
# Usage: factory-guard.sh <codex|cursor|gemini|copilot> <secret|panic|fmt>   (hook payload on stdin)
# Normalizes each tool's hook payload and block protocol, then runs the same scripts Claude Code uses
# (secret-guard.sh, rust-panic-check.sh, fmt-check.sh), found beside this file or in ../../.claude/hooks.
#   secret : before a file read/edit; blocks .env access and obvious secrets in written content
#   panic  : after a file edit; flags unwrap/expect/panic!/todo!/unimplemented! in production Rust
#   fmt    : at end of turn; requires `cargo fmt --check` to pass when Rust files changed
tool=${1:-}; check=${2:-}
case "$tool" in codex|cursor|gemini|copilot) ;; *) echo "factory-guard: unknown tool '$tool'" >&2; exit 1;; esac
case "$check" in secret|panic|fmt) ;; *) echo "factory-guard: unknown check '$check'" >&2; exit 1;; esac
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
hd=$here; [ -f "$hd/secret-guard.sh" ] || hd="$here/../../.claude/hooks"
in=$(cat)

# Block protocol per tool. Always exits; never returns.
deny() { # <message>
  printf '%s\n' "$1" >&2
  case "$tool" in
    cursor)  printf '{"permission":"deny","user_message":"Open Factory guard blocked this action.","agent_message":%s}\n' "$(json_str "$1")";;
    copilot) printf '{"permissionDecision":"deny","permissionDecisionReason":%s}\n' "$(json_str "$1")";;
  esac
  exit 2
}
json_str() { if command -v jq >/dev/null; then jq -Rn --arg s "$1" '$s'; else printf '"blocked by Open Factory guard"'; fi; }
allow() { # pre-tool allow response
  case "$tool" in
    cursor)  echo '{"permission":"allow"}';;
    copilot) echo '{"permissionDecision":"allow"}';;
    gemini)  echo '{"decision":"allow"}';;
  esac
  exit 0
}

if ! command -v jq >/dev/null; then
  [ "$check" = secret ] && deny "Blocked: open-factory secret guard requires jq."
  exit 0
fi

# Project root: tool-provided env, then payload, then git, then cwd.
root=${GEMINI_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-}}
[ -n "$root" ] || root=$(printf '%s' "$in" | jq -r '.workspace_roots[0]? // .cwd // empty' 2>/dev/null)
[ -n "$root" ] && [ -d "$root" ] || root=.
root=$(git -C "$root" rev-parse --show-toplevel 2>/dev/null || (cd "$root" && pwd))
export CLAUDE_PROJECT_DIR="$root"
cd "$root" 2>/dev/null || true   # relative paths from apply_patch resolve against the project root

# One normalized {"tool_input":{"file_path":..,"content":..}} per touched file.
# Handles direct edit/read tools (file_path/path/target_file, content/new_string/edits) and Codex apply_patch.
records() { # <with_content: 1|0>
  printf '%s' "$in" | jq -c --argjson wc "$1" '
    (.tool_input // .toolArgs // .tool_args // (if .file_path then {file_path: .file_path} else {} end)) as $a0
    | ($a0 | if type == "string" then (try fromjson catch {command: .}) else . end) as $a
    | ($a.command // "") as $cmd
    | if ($cmd | type) == "string" and ($cmd | test("\\*\\*\\* (Add|Update|Delete) File: ")) then
        ([$cmd | split("\n")[] | capture("^\\*\\*\\* (Add|Update|Delete) File: (?<p>.+)$").p, (capture("^\\*\\*\\* Move to: (?<p>.+)$").p)] | map(select(. != null))) as $ps
        | ([$cmd | split("\n")[] | select(startswith("+") and (startswith("+++") | not)) | .[1:]] | join("\n")) as $added
        | $ps[] | {tool_input: ({file_path: .} + (if $wc == 1 then {content: $added} else {} end))}
      else
        ($a.file_path // $a.filePath // $a.path // $a.target_file // $a.notebook_path // empty) as $p
        | select(($p | type) == "string" and $p != "")
        | {tool_input: ({file_path: $p} + (if $wc == 1 then
            {content: ([$a.content, $a.contents, $a.new_string, $a.new_str, $a.new_source, $a.code_edit, ($a.edits[]?.new_string), ($a.edits[]?.newText)]
                       | map(select(type == "string")) | join("\n"))} else {} end))}
      end' 2>/dev/null
}

event=$(printf '%s' "$in" | jq -r '.hook_event_name // empty' 2>/dev/null)

case "$check" in
  secret)
    wc=1; [ "$event" = beforeReadFile ] && wc=0   # Cursor sends the file body on reads: judge reads by path only, never by their content
    while IFS= read -r rec; do
      [ -n "$rec" ] || continue
      msg=$(printf '%s' "$rec" | bash "$hd/secret-guard.sh" 2>&1 >/dev/null); rc=$?
      [ "$rc" = 2 ] && deny "${msg:-Blocked by Open Factory secret guard.}"
    done < <(records "$wc")
    allow;;
  panic)
    out=""
    while IFS= read -r rec; do
      [ -n "$rec" ] || continue
      msg=$(printf '%s' "$rec" | bash "$hd/rust-panic-check.sh" 2>&1 >/dev/null) && continue
      [ -n "$msg" ] && out="${out:+$out
}$msg"
    done < <(records 0)
    [ -n "$out" ] || exit 0
    if [ "$tool" = cursor ]; then   # postToolUse cannot block in Cursor: feed the finding back as context
      printf '{"additional_context":%s}\n' "$(json_str "$out")"; exit 0
    fi
    printf '%s\n' "$out" >&2; exit 2;;
  fmt)
    active=$(printf '%s' "$in" | jq -r '(.stop_hook_active // ((.loop_count // 0) > 0)) | tostring' 2>/dev/null)
    msg=$(printf '{"stop_hook_active":%s}' "${active:-false}" | bash "$hd/fmt-check.sh" 2>&1 >/dev/null) && exit 0
    [ -n "$msg" ] || exit 0
    if [ "$tool" = cursor ]; then
      printf '{"followup_message":%s}\n' "$(json_str "$msg")"; exit 0
    fi
    printf '%s\n' "$msg" >&2; exit 2;;
esac
