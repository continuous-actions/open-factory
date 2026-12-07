#!/usr/bin/env bash
# Open Factory guard wrapper for Codex, Cursor, Gemini CLI and Copilot.
# Usage: factory-guard.sh <codex|cursor|gemini|copilot> <secret|panic|fmt|stack|audit>   (hook payload on stdin)
# Normalizes each tool's hook payload and block protocol, then runs the same scripts Claude Code uses
# (secret-guard.sh, rust-panic-check.sh, fmt-check.sh, stack-check.sh), found beside this file or in ../../.claude/hooks.
#   secret : before a file read/edit; blocks .env access and obvious secrets in written content
#   panic  : after a file edit; flags unwrap/expect/panic!/todo!/unimplemented! in production Rust
#   fmt    : at end of turn; requires `cargo fmt --check` to pass when Rust files changed
#   stack  : at end of turn; runs the fast non-Rust checks (scripts/factory-stack.sh --run --quick) when TS/Python/Go/Java files changed
#   audit  : opt-in; normalises the payload into a Claude-shaped one and pipes it to audit-log.sh (pre or post by event).
#            Never blocks: always exits 0. On allow prints only what the tool needs (Cursor: {"permission":"allow"}; others nothing).
tool=${1:-}; check=${2:-}
case "$tool" in codex|cursor|gemini|copilot) ;; *) echo "factory-guard: unknown tool '$tool'" >&2; exit 1;; esac
case "$check" in secret|panic|fmt|stack|audit) ;; *) echo "factory-guard: unknown check '$check'" >&2; exit 1;; esac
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
allow() { # pre-tool allow response; only Cursor needs one (failClosed treats empty output as a block)
  case "$tool" in
    cursor)  echo '{"permission":"allow"}';;
  esac
  exit 0
}

audit_log() { # <phase> : stdin = Claude-shaped payload; never fails, never prints to stdout
  local ad=$here
  [ -f "$ad/audit-log.sh" ] || ad="$here/../../.claude/hooks"
  if [ -f "$ad/audit-log.sh" ]; then OPEN_FACTORY_TOOL=$tool bash "$ad/audit-log.sh" "$1" >/dev/null || true
  else cat >/dev/null; echo "factory-guard: audit-log.sh not found (looked in $ad); nothing logged" >&2; fi
}
if ! command -v jq >/dev/null; then
  if [ "$check" = audit ]; then printf '%s' "$in" | audit_log pre; allow; fi   # audit-log.sh prints its own one-time jq warning
  [ "$check" = secret ] && deny "Blocked: open-factory secret guard requires jq."
  exit 0
fi

# Project root: tool-provided env, then payload workspace/cwd, then cwd. Relative paths resolve against the payload cwd.
cwd=$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd=$(pwd)
root=${GEMINI_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-}}
[ -n "$root" ] || root=$(printf '%s' "$in" | jq -r '.workspace_roots[0]? // empty' 2>/dev/null)
[ -n "$root" ] && [ -d "$root" ] || root=$cwd
export CLAUDE_PROJECT_DIR="$root"
cd "$cwd" 2>/dev/null || true

# One normalized {"tool_input":{"file_path":..,"content":..}} per touched file.
# Handles direct edit/read tools (file_path/absolute_path/path/target_file/paths[], content/file_text/new_string/edits)
# and Codex apply_patch. Fails (non-zero) on a payload it cannot parse so callers can fail closed.
records() { # <with_content: 1|0>
  printf '%s' "$in" | jq -c --argjson wc "$1" --arg cwd "$cwd" '
    def abs: if (startswith("/") or test("^[A-Za-z]:") or startswith("\\")) then . else $cwd + "/" + . end;
    (.tool_input // .toolArgs // .tool_args // (if .file_path then {file_path: .file_path} else {} end)) as $a0
    | ($a0 | if type == "string" then (. as $s | try fromjson catch {command: $s}) else . end) as $a1
    | (if ($a1 | type) == "object" then $a1 else {command: ($a1 | tostring)} end) as $a
    | ($a.command // $a.cmd // $a.input // $a.patch // "" | if type == "array" then join("\n") else tostring end) as $cmd
    | ((.tool_name // .toolName // "") | test("bash|shell"; "i")) as $isshell
    | if ((($isshell | not) and ($cmd | test("\\*\\*\\* *(Add|Update|Delete) File:")))) then
        ([$cmd | split("\n")[] | rtrimstr("\r") | capture("^\\s*\\*\\*\\* *(Add|Update|Delete) File: *(?<p>.+?)\\s*$").p?,
                                  (rtrimstr("\r") | capture("^\\s*\\*\\*\\* *Move to: *(?<p>.+?)\\s*$").p?)] | map(select(. != null))) as $ps
        | if ($ps | length) == 0 then error("apply_patch without parsable paths") else . end
        | ([$cmd | split("\n")[] | select(startswith("+")) | .[1:]] | join("\n")) as $added
        | $ps[] | {tool_input: ({file_path: abs} + (if $wc == 1 then {content: $added} else {} end))}
      else
        ([$a.file_path, $a.filePath, $a.absolute_path, $a.path, $a.target_file, $a.notebook_path, ($a.paths[]?)] | map(select(type == "string" and . != ""))) as $ps
        | ([$a.content, $a.contents, $a.file_text, $a.insert_text, $a.text, $a.new_string, $a.new_str, $a.new_source, $a.code_edit, ($a.edits[]? | objects | (.new_string, .newText))]
           | map(select(type == "string")) | join("\n")) as $body
        | if ($ps | length) == 0 and ((.tool_name // .toolName // "") | test("apply_patch")) then error("apply_patch payload without a recognizable patch") else . end
        | ([(if $isshell then $cmd else empty end), $a.glob, $a.dir_path, (if ((.tool_name // .toolName // "") | test("^glob$"; "i")) then $a.pattern else empty end), ($a.include | if type == "array" then .[] else . end), ($a.paths[]?)]
           | map(select(type == "string" and . != "" and (startswith("!") | not))) | join(" ") | gsub("\\r"; " ")) as $words
        | ((if ($ps | length) == 0 and $body != "" then [""] else $ps end)[] | {tool_input: ({file_path: (if . == "" then "" else abs end)} + (if $wc == 1 then {content: $body} else {} end))}),
          (if $words != "" then {tool_input: {command: $words}} else empty end)
      end'
}

event=$(printf '%s' "$in" | jq -r '.hook_event_name // empty' 2>/dev/null)

case "$check" in
  audit)
    case "$event" in [Ss]top|AfterAgent|BeforeAgent|[Ss]ession[SsEe]*|[Ss]ubagent[Ss]top) allow;; esac
    phase=$(printf '%s' "$in" | jq -r '(.hook_event_name // "") as $e | if ($e | test("post|after"; "i")) then "post" elif $e == "" and ((.toolResult // .tool_result // .tool_response) != null) then "post" else "pre" end' 2>/dev/null)
    base=$(printf '%s' "$in" | jq -c --arg cwd "$cwd" '
      (.tool_input // .toolArgs // .tool_args // {} | if type == "string" then (. as $x | try ($x | fromjson) catch {}) else . end | if type == "object" then . else {} end) as $a
      | {session_id: (.session_id // .sessionId // .conversation_id // .thread_id), cwd: $cwd,
         tool_name: (.tool_name // .toolName // .hook_event_name // "unknown"),
         agent_id: .agent_id, agent_type: .agent_type,
         tool_response: (.tool_response // .toolResult // .tool_result),
         extra: ({url: ($a.url // $a.uri), pattern: $a.pattern, glob: $a.glob} | with_entries(select(.value != null)))}' 2>/dev/null) || base='{"tool_name":"unknown","extra":{}}'
    [ -n "$base" ] || base='{"tool_name":"unknown","extra":{}}'
    recs=$(records 1 2>/dev/null) || recs=""
    if [ -z "$recs" ]; then recs='{"tool_input":{}}'; fi
    ev=$(printf '%s\n' "$recs" | jq -cs --argjson b "$base" '
      ($b | del(.extra) | with_entries(select(.value != null))) + {tool_input: (
        ({file_path: (map(.tool_input.file_path // empty | select(. != "")) | .[0]),
          content: (map(.tool_input.content // empty | select(. != "")) | if length > 0 then join("\n") else null end),
          command: (map(.tool_input.command // empty) | .[0])} + $b.extra)
        | with_entries(select(.value != null)))}' 2>/dev/null) || ev=""
    [ -n "$ev" ] && printf '%s' "$ev" | audit_log "${phase:-pre}"
    allow;;
  secret)
    wc=1; [ "$event" = beforeReadFile ] && wc=0   # Cursor sends the file body on reads: judge reads by path only, never by their content
    [ -f "$hd/secret-guard.sh" ] || deny "Blocked: Open Factory secret-guard.sh not found (looked in $hd)."
    recs=$(records "$wc") || deny "Blocked: Open Factory guard could not parse this hook payload."
    while IFS= read -r rec; do
      [ -n "$rec" ] || continue
      msg=$(printf '%s' "$rec" | bash "$hd/secret-guard.sh" 2>&1 >/dev/null) || deny "${msg:-Blocked by Open Factory secret guard.}"
    done <<< "$recs"
    allow;;
  panic)
    out=""
    recs=$(records 0) || exit 0
    while IFS= read -r rec; do
      [ -n "$rec" ] || continue
      msg=$(printf '%s' "$rec" | bash "$hd/rust-panic-check.sh" 2>&1 >/dev/null) && continue
      [ -n "$msg" ] && out="${out:+$out
}$msg"
    done <<< "$recs"
    [ -n "$out" ] || exit 0
    if [ "$tool" = cursor ]; then   # postToolUse cannot block in Cursor: feed the finding back as context
      printf '{"additional_context":%s}\n' "$(json_str "$out")"; exit 0
    fi
    printf '%s\n' "$out" >&2; exit 2;;
  fmt|stack)
    script=fmt-check.sh; [ "$check" = stack ] && script=stack-check.sh
    if [ "$check" = stack ] && [ ! -f "$hd/$script" ]; then echo "factory-guard: $script not found (looked in $hd); end-of-turn $check check skipped" >&2; exit 0; fi
    active=$(printf '%s' "$in" | jq -r '(.stop_hook_active // ((.loop_count // 0) > 0)) | tostring' 2>/dev/null)
    msg=$(printf '{"stop_hook_active":%s}' "${active:-false}" | bash "$hd/$script" 2>&1 >/dev/null); rc=$?
    # only exit 2 means "block"; 0 or any other code (a crash, a refusal) is reported on stderr and never blocks
    if [ "$rc" != 2 ]; then [ -n "$msg" ] && printf '%s\n' "$msg" >&2; exit 0; fi
    [ -n "$msg" ] || exit 0
    if [ "$tool" = cursor ]; then
      printf '{"followup_message":%s}\n' "$(json_str "$msg")"; exit 0
    fi
    printf '%s\n' "$msg" >&2; exit 2;;
esac
