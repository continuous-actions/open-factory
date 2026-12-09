#!/usr/bin/env bash
# PreToolUse / PostToolUse (matcher "*"): append one tamper-evident JSON line per tool call. Usage: audit-log.sh [pre|post]
# Guard hooks that block a call (secret-guard, connector-guard, pr-reviewer-gh-guard) also run: audit-log.sh denied HOOK RULE with the
# same payload on stdin, which appends a phase "denied" line (guard.hook, guard.rule, event.outcome "denied"; same metadata-only target,
# never content). Same opt-in as everything else here: no line unless OPEN_FACTORY_AUDIT=1 or .open-factory/audit.enabled.
# This hook NEVER blocks (always exit 0): logging must not become a denial-of-service lever, and hooks run in
# parallel, so it cannot depend on the guard hooks. It logs the ATTEMPT in `pre`, so calls that secret-guard or
# another hook then blocks are still visible. Metadata only: file bodies, patches, new_string and tool output are never logged.
# Log: ${OPEN_FACTORY_AUDIT_DIR:-$CLAUDE_PROJECT_DIR/.open-factory/audit}/agent-actions-YYYY-MM-DD.jsonl (UTC, 0600; dir 0700).
# Recommended: set OPEN_FACTORY_AUDIT_DIR to a directory OUTSIDE the project tree (see docs/audit-log.md).
# Each line carries chain.prev (sha256 of the previous line, across daily files) and chain.seq (counter, continues across files).
# Refuses to write through a symlinked directory, file or lock. On lock timeout (OPEN_FACTORY_AUDIT_LOCK_WAIT, default 2s) the
# line is still written but UNCHAINED ("chain.broken":true) instead of being dropped.
# Payloads of Claude Code, Codex, Cursor, Gemini CLI and Copilot are normalised (tool name, toolArgs JSON string, command arrays).
# Optional: OPEN_FACTORY_AUDIT_SYSLOG=1 also sends the line through logger(1). OPEN_FACTORY_TOOL=<tool> names the agent tool.
# No network code, nothing from the env or the payload is executed.
# Opt-in: does nothing (one cheap exit, no jq) unless OPEN_FACTORY_AUDIT=1 or the file .open-factory/audit.enabled exists.
[ "${OPEN_FACTORY_AUDIT:-}" = 1 ] || [ -e "${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit.enabled" ] || exit 0
phase=${1:-pre}; case "$phase" in pre|post|denied) ;; *) phase=pre;; esac
ghook=""; grule=""
if [ "$phase" = denied ]; then   # names come from the calling hook; keep them short and plain
  ghook=$(printf '%s' "${2:-}" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-60); grule=$(printf '%s' "${3:-}" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-60)
fi
umask 077
have() { command -v "$1" >/dev/null 2>&1; }
warn() { echo "open-factory audit-log: $*" >&2; }
sha() { # sha256 of stdin -> hex
  if have sha256sum; then sha256sum | cut -d' ' -f1
  elif have shasum; then shasum -a 256 | cut -d' ' -f1
  elif have openssl; then openssl dgst -sha256 -r | cut -d' ' -f1
  else return 1; fi
}
ZERO=$(printf '%064d' 0)
in=$(cat 2>/dev/null) || in=""
ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
day=${ts%%T*}
dir=${OPEN_FACTORY_AUDIT_DIR:-${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit}
file="$dir/agent-actions-$day.jsonl"
host=${HOSTNAME:-$(hostname 2>/dev/null)}
user=${USER:-${USERNAME:-$(id -un 2>/dev/null)}}
project=${CLAUDE_PROJECT_DIR:-$PWD}; project=${project//\\//}; project=${project##*/}
case "${OPEN_FACTORY_TOOL:-}" in claude-code|codex|cursor|gemini|copilot) envtool=$OPEN_FACTORY_TOOL;; *) envtool="";; esac
lockwait=${OPEN_FACTORY_AUDIT_LOCK_WAIT:-2}; case "$lockwait" in ''|*[!0-9]*) lockwait=2;; esac
lockwait=$((10#$lockwait))   # 08 and 09 are not octal

# Payload normalisation shared by the body hash and the main program.
# args: tool arguments as an object (Claude tool_input; Copilot toolArgs may be a JSON string, or a bare command string).
# A patch or unified diff passed in `command` (or `input`/`patch`) is a BODY: only bytes + sha256 are logged, never the text.
# shellcheck disable=SC2016  # jq program, not shell
JQ_NORM='
def s: if . == null then null elif type == "string" then . else tojson end;
def args: (.tool_input // .toolArgs // .tool_args // {})
  | if type == "string" then (. as $x | try ($x | fromjson) catch {command: $x}) else . end
  | if type == "object" then . else {command: tostring} end;
def cmdraw: (args | (.command // .cmd) | if type == "array" then map(tostring) | join(" ") elif type == "string" then . else null end);
def isbody($c): ($c | type) == "string" and ($c | test("\\*\\*\\* *Begin Patch|(^|\\n)diff --git |(^|\\n)--- [^\\n]+\\n\\+\\+\\+ "));
def bodyparts: args as $a
  | [ $a.content, $a.contents, $a.file_text, $a.insert_text, $a.new_string, $a.new_str, $a.new_source, $a.code_edit, $a.patch,
      ($a.edits[]? | objects | (.new_string, .newText)),
      (cmdraw | select(isbody(.))), ($a.input | select(isbody(.))) ]
  | map(select(type == "string"));
def bodytext: bodyparts | join("\n");
'
# shellcheck disable=SC2016  # jq program, not shell
JQ_PROG='
def tok: "(AKIA|ASIA)[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|(?<![A-Za-z0-9_])ya29\\.[0-9A-Za-z_-]{40,}|npm_[A-Za-z0-9]{36}|glpat-[A-Za-z0-9_-]{20,}|SG\\.[A-Za-z0-9_-]{22}\\.[A-Za-z0-9_-]{43}|(sk|rk)_live_[A-Za-z0-9]{16,}|(?<![A-Za-z0-9_])hf_[A-Za-z0-9]{34,}|-----BEGIN ([A-Z]+ )*PRIVATE KEY( BLOCK)?-----([\\s\\S]*?-----END ([A-Z]+ )*PRIVATE KEY( BLOCK)?-----|[\\s\\S]*$)|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{60,}|xox[baprs]-[A-Za-z0-9-]{10,}|(?<![A-Za-z0-9])sk-(ant-|proj-)?[A-Za-z0-9_-]{32,}";
def val: "(?:\"[^\"]*\"|\u0027[^\u0027]*\u0027|[^\\s;&|]+)";
def segred: gsub("(?<pre>://[^\\s\"\u0027]*?/)(?=[A-Za-z0-9_-]*[0-9])(?=[A-Za-z0-9_-]*[A-Za-z])[A-Za-z0-9_-]{24,}(?=[/?#\\s\"\u0027]|$)"; "\(.pre)[REDACTED]");
def redact:
  gsub("(?<n>[A-Za-z0-9_.-]*(?i:token|secret|passw(?:or)?d|key|credential)[A-Za-z0-9_.-]*)=(?<v>\"[^\"]*\"|\u0027[^\u0027]*\u0027|[^\\s]+)"; "\(.n)=[REDACTED]")
  | gsub("(?<f>--?[A-Za-z-]*(?i:token|secret|passw(?:or)?d|api-?key)[A-Za-z-]*(?:=|\\s+))(?:\"[^\"]*\"|\u0027[^\u0027]*\u0027|[^\\s]+)"; "\(.f)[REDACTED]")
  | gsub("(?<f>gh\\s+(?:secret|variable)\\s+set\\s[^;&|]*?(?:--body|-b)(?:=|\\s+))" + val; "\(.f)[REDACTED]")
  | gsub("(?i)(?<h>(?:x-api-key|x-auth-token|private-token|x-gitlab-token|x-github-token|api-key|apikey|authorization|proxy-authorization)\\s*:\\s*)[^\"\u0027\\n]+"; "\(.h)[REDACTED]")
  | gsub("(?<f>(?<![A-Za-z0-9_-])mysql[a-z_]*(?:\\s[^;&|]*?)?\\s-p)(?=[^\\s])" + val; "\(.f)[REDACTED]")
  | gsub("(?<f>(?<![A-Za-z0-9_-])sshpass\\s+(?:-[A-Za-z]+\\s+)*?-p\\s*)" + val; "\(.f)[REDACTED]")
  | gsub("(?i)(?<n>aws_(?:secret_access_key|session_token))(?<sep>(?:\"?\\s*[:=]\\s*|\\s+)\"?)[^\\s\"\u0027,;]+"; "\(.n)\(.sep)[REDACTED]")
  | gsub("(?i)(?<p>bearer|basic)\\s+[A-Za-z0-9._~+/=-]{8,}"; "\(.p) [REDACTED]")
  | gsub("://[^/\\s@\"\u0027]+@"; "://[REDACTED]@")
  | gsub("(?<p>/services/)T[A-Za-z0-9]+/B[A-Za-z0-9]+/[A-Za-z0-9]+"; "\(.p)[REDACTED]")
  | segred | segred | segred
  | gsub(tok; "[REDACTED]");
def cut($n): if . == null then null elif length > $n then .[0:$n] + "...[truncated]" else . end;
def clean: s | if . == null then null else redact end;
def detect: if $envtool != "" then $envtool
  elif ((.hook_event_name // "") | test("^(BeforeTool|AfterTool|BeforeAgent|AfterAgent)$")) then "gemini"
  elif has("workspace_roots") or has("cursor_version") or ((.hook_event_name // "") | test("^[a-z]")) then "cursor"
  elif has("toolName") then "copilot"
  elif has("turn_id") then "codex"
  elif has("tool_name") then "claude-code"
  else "unknown" end;
def category($n; $hascmd):
  ($n | ascii_downcase) as $x
  | if ($x | startswith("mcp__")) then "other"
    elif ($x | test("bash|shell|powershell|terminal|exec|^run_command|^cmd$")) then "shell"
    elif ($x | test("webfetch|web_fetch|websearch|web_search|google_web_search|^fetch|browser")) then "fetch"
    elif ($x | test("write|edit|patch|^replace$|^create$|str_replace|strreplace|^delete|multiedit|notebookedit|edit_notebook|editnotebook")) then "write"
    elif ($x | test("read|grep|glob|^ls$|^list|search|^view$|^cat$|find")) then "read"
    elif $hascmd then "shell"
    else "other" end;
(if type == "object" then . else {} end)
| (args) as $ti
| (cmdraw | if type == "string" then .[0:8000] else . end) as $cr   # cut BEFORE redaction so a huge command cannot stall the regexes
| (isbody($cr)) as $cbody
| (bodyparts | length > 0) as $hasbody
| (detect) as $tool
| ((.tool_name // .toolName | s) // "unknown" | cut(200)) as $name
| (.tool_response // .toolResult // .tool_result) as $tr
| ([ ($cr, ($ti.input // null), ($ti.patch // null)) | strings | select(isbody(.)) | scan("(?m)^\\s*\\*\\*\\* *(?:Add|Update|Delete) File: *(.+?)\\s*$") | .[0] ] | .[0]) as $patchpath
| {
    "@timestamp": $ts,
    "schema": "open-factory.audit/1",
    "event.action": $name,
    "event.category": category($name; ($cr != null)),
    "event.phase": $phase,
    "agent.tool": $tool,
    "agent.session_id": ((.session_id // .sessionId // .conversation_id // .thread_id | s) // "" | cut(200)),
    "agent.type": ((.agent_type | s) // (if .agent_id != null then "subagent" elif $tool == "claude-code" then "main" else "unknown" end) | cut(100)),
    "host.name": $host,
    "user.name": $user,
    "process.cwd": (((.cwd | select(type == "string" and length > 0)) // $cwd) | clean | cut(1000)),
    "project": $project,
    "target": ({
      "file_path": (($ti.file_path // $ti.filePath // $ti.notebook_path // $ti.absolute_path // $ti.target_file // $patchpath) | clean | cut(1000)),
      "path": ($ti.path | clean | cut(1000)),
      "glob": ($ti.glob | clean | cut(500)),
      "pattern": ($ti.pattern | clean | cut(200)),
      "command": (if $cbody then null else ($cr | clean | cut(500)) end),
      "url": (($ti.url // $ti.uri) | clean | if . == null then null else sub("\\?.*$"; "?[query-omitted]") end | cut(500)),
      "input_keys": ($ti | keys | map(.[0:60]) | .[0:30])
    } + (if $hasbody and $cbytes != "" then {"content_bytes": ($cbytes | tonumber), "content_sha256": $csha} else {} end)
      | with_entries(select(.value != null)))
  }
| if $phase == "post" then
    . + (
      ( if ($tr | type) == "object" then
          ($tr.is_error | if . == null then $tr.isError else . end) as $err0
          | (if $err0 != null then $err0 elif ($tr.resultType | type) == "string" then ($tr.resultType != "success") elif ($tr.error // null) != null then true else null end) as $err
          | ($tr.exit_code // $tr.exitCode // $tr.returncode) as $code
          | { "event.outcome": (if $err == true then "failure"
                                elif ($code | type) == "number" then (if $code == 0 then "success" else "failure" end)
                                elif $err == false then "success"
                                else "unknown" end) }
            + (if ($code | type) == "number" then {"process.exit_code": $code} else {} end)
        else { "event.outcome": "unknown" } end ) )
  elif $phase == "denied" then
    . + {"event.outcome": "denied", "guard.hook": $ghook, "guard.rule": $grule}
  else . end
'
cbytes=""; csha=""
fallback() { # <note>
  printf '{"@timestamp":"%s","schema":"open-factory.audit/1","event.phase":"%s","agent.tool":"%s","note":"%s"}' "$ts" "$phase" "${envtool:-unknown}" "$1"
}
build() {
  local base
  if ! have jq; then fallback "jq missing"; return 0; fi
  if [ -n "$in" ] && [ "$(printf '%s' "$in" | jq -r "$JQ_NORM (if type == \"object\" then bodyparts | length else 0 end)" 2>/dev/null)" -gt 0 ] 2>/dev/null; then
    cbytes=$(printf '%s' "$in" | jq -j "$JQ_NORM bodytext" 2>/dev/null | wc -c | tr -d ' ')
    csha=$(printf '%s' "$in" | jq -j "$JQ_NORM bodytext" 2>/dev/null | sha) || csha=""
    [ -n "$csha" ] || cbytes=""
  fi
  base=$(printf '%s' "$in" | jq -c --arg phase "$phase" --arg ts "$ts" --arg host "$host" --arg user "$user" --arg envtool "$envtool" \
    --arg project "$project" --arg cwd "${PWD:-}" --arg ghook "$ghook" --arg grule "$grule" --arg cbytes "$cbytes" --arg csha "$csha" "$JQ_NORM $JQ_PROG" 2>/dev/null) || base=""
  case "$base" in
    '{'*'}') printf '%s' "$base";;
    *) fallback "unparseable payload";;
  esac
}
endsnl() { [ "$(tail -c 1 "$1" 2>/dev/null | wc -l | tr -d ' ')" = 1 ]; }   # last byte is a newline (a NUL or text there is not)
last_chained() { # <file> [today] -> its last chained line (one carrying chain.seq), nothing if none. Bounded: a 64 KiB window, widened stepwise to 1 MiB.
  # Returns 3 only for today's file (second arg "today") when it does not end in a newline (emit repairs that, and the line is written unchained);
  # for an older file the trailing fragment is skipped. Returns 3 for today's file too when no chained line shows in the widest window of a bigger file.
  local size w r="" t
  [ -s "$1" ] || return 0
  if ! endsnl "$1"; then [ "$2" != today ] || return 3; t=drop; fi
  size=$(wc -c <"$1" 2>/dev/null | tr -d ' '); case "$size" in ''|*[!0-9]*) size=0;; esac
  for w in 65536 1048576; do
    # the first window line may be cut off: drop it when the file is larger than the window; drop an unterminated last fragment
    r=$(tail -c "$w" "$1" 2>/dev/null | { if [ "$size" -gt "$w" ]; then tail -n +2; else cat; fi; } | { if [ "${t:-}" = drop ]; then sed '$d'; else cat; fi; } \
        | grep -a '"chain.seq":.*}$' | tail -n 1)
    if [ -n "$r" ]; then printf '%s' "$r"; return 0; fi
    [ "$size" -gt "$w" ] || return 0   # the whole file was in the window: no chained line in it
  done
  [ "$2" != today ] || return 3
  return 0
}
chain_state() { # sets prev and seq from the last chained line of today's file, else of the newest earlier file; 3 = give up chaining
  local last f i s rc cands=()
  last=$(last_chained "$file" today); rc=$?
  [ "$rc" = 0 ] || return 3
  if [ -z "$last" ]; then
    for f in "$dir"/agent-actions-*.jsonl; do
      [ -f "$f" ] && [ ! -L "$f" ] && [ "$f" != "$file" ] && [[ "$f" < "$file" ]] && cands+=("$f")
    done
    for ((i = ${#cands[@]} - 1; i >= 0; i--)); do last=$(last_chained "${cands[i]}" older); [ -n "$last" ] && break; done
  fi
  if [ -z "$last" ]; then prev=$ZERO; seq=1; return 0; fi
  prev=$(printf '%s' "$last" | sha) || prev=unavailable
  s=${last##*'"chain.seq":'}; s=${s%\}}
  case "$s" in ''|*[!0-9]*) s=0;; esac
  seq=$((10#$s + 1))
}
emit() { # <line>
  [ ! -s "$file" ] || endsnl "$file" || printf '\n' >>"$file"   # never glue a line onto an unterminated one
  printf '%s\n' "$1" >>"$file" || return 1
  if [ "${OPEN_FACTORY_AUDIT_SYSLOG:-}" = 1 ] && have logger; then logger -t open-factory-audit -- "$1" 2>/dev/null || true; fi
  return 0
}
append() { # uses base; chains the line to the previous one (across daily files)
  local prev seq
  chain_state || { append_unchained "unreadable log tail; line not chained"; return; }
  emit "${base%\}},\"chain.prev\":\"$prev\",\"chain.seq\":$seq}"
}
append_unchained() { # lock timeout or unreadable tail: keep the event, mark it as outside the chain
  emit "${base%\}},\"chain.broken\":true,\"note\":\"${1:-lock timeout; line not chained}\"}"
}
run_log() {
  local rc
  base=$(build) || return 1
  [ -n "$base" ] || return 1
  if [ -L "$dir" ]; then warn "refusing to write: $dir is a symlink (agent not blocked)"; return 0; fi
  (umask 077; mkdir -p "$dir") 2>/dev/null && [ -d "$dir" ] && [ -w "$dir" ] || return 1
  chmod 700 "$dir" 2>/dev/null || true
  if [ -L "$file" ] || [ -L "$dir/.audit.lock" ] || { [ -e "$file" ] && [ ! -f "$file" ]; } || { [ -e "$dir/.audit.lock" ] && [ ! -f "$dir/.audit.lock" ]; }; then warn "refusing to write: $file or its lock is a symlink or not a regular file (agent not blocked)"; return 0; fi
  if ! have jq && [ ! -e "$dir/.nojq-warned-$day" ]; then
    : >"$dir/.nojq-warned-$day" 2>/dev/null
    warn "jq not found: audit lines carry no tool details (install jq; this warning shows once per day)"
  fi
  if have flock; then
    ( flock -w "$lockwait" 9 || exit 9; append ) 9>>"$dir/.audit.lock"; rc=$?
    if [ "$rc" = 9 ]; then append_unchained; rc=$?; fi
    return "$rc"
  else   # no flock: a mkdir lock, so the denied and pre writers do not both read the same chain state
    local ld="$dir/.audit.lock.d" tries=$((lockwait * 10)) n=0 p old
    if [ -L "$ld" ] || { [ -e "$ld" ] && [ ! -d "$ld" ]; }; then warn "$ld is a symlink or not a directory; writing unchained (agent not blocked)"; append_unchained "lock path unusable; line not chained"; return $?; fi
    until mkdir "$ld" 2>/dev/null; do
      n=$((n + 1))
      # stale: its owner pid is dead, or it is older than a minute. Break it by an atomic rename to a unique name, never by rmdir of a lock that may be fresh.
      p=$(cat "$ld/pid" 2>/dev/null); old=""
      case "$p" in ''|*[!0-9]*) p="";; esac
      if [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; then old=1
      elif [ -n "$(find "$ld" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then old=1; fi
      if [ -n "$old" ] && [ ! -L "$ld" ] && mv "$ld" "$ld.stale.$$.$n" 2>/dev/null; then rm -f "$ld.stale.$$.$n/pid" 2>/dev/null; rmdir "$ld.stale.$$.$n" 2>/dev/null; continue; fi
      if [ "$n" -gt "$tries" ]; then append_unchained; return $?; fi
      sleep 0.1 2>/dev/null || sleep 1
    done
    LOCKD=$ld
    trap 'release_lock' EXIT; trap 'exit 0' HUP INT TERM
    printf '%s\n' "$$" >"$ld/pid" 2>/dev/null
    append; rc=$?
    release_lock; trap - EXIT HUP INT TERM
    return "$rc"
  fi
}
LOCKD=""
release_lock() { [ -z "$LOCKD" ] || { rm -f "$LOCKD/pid" 2>/dev/null; rmdir "$LOCKD" 2>/dev/null; LOCKD=""; }; }
run_log || warn "could not write audit line to $dir (agent not blocked)"
exit 0
