#!/usr/bin/env bash
# Export the agent audit log to a SIEM: JSONL, RFC 5424 syslog lines, or OTLP/JSON logs.
# Usage: scripts/audit-export.sh [--format jsonl|syslog|otlp] [--dir DIR] [--cursor FILE] [--send URL] [--logger]
#   --format   jsonl (default; one event per line, ECS-like keys, ready for Splunk/Elastic/Datadog file inputs),
#              syslog (RFC 5424, facility local0, severity info, APP-NAME open-factory-audit, MSG = the JSON line),
#              otlp (one OTLP/JSON ExportLogsServiceRequest for the batch; attributes are the flattened event keys).
#   --cursor F remember how far we got (file name + byte offset) so a cron/systemd timer ships only new lines.
#   --send URL POST the batch (otlp: Content-Type application/json to an OTLP/HTTP /v1/logs endpoint or a local collector;
#              jsonl/syslog: text/plain). https only, or http to localhost. No credentials are sent: put auth in a local
#              collector (recommended) rather than on this command line. The cursor advances only if the POST succeeds.
#   --logger   pipe each syslog line to logger(1) instead of stdout (implies --format syslog).
# Lines are already redacted by the hook (docs/audit-log.md); the export adds nothing and never reads the environment into the output.
# Exit: 0 ok (even if nothing new), 2 usage or missing tool, 4 send failed.
set -u
usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
fmt=jsonl dir="" cursor="" send="" use_logger=0
while [ $# -gt 0 ]; do
  case "$1" in
    --format) [ $# -ge 2 ] || usage; fmt=$2; shift;;
    --dir) [ $# -ge 2 ] || usage; dir=$2; shift;;
    --cursor) [ $# -ge 2 ] || usage; cursor=$2; shift;;
    --send) [ $# -ge 2 ] || usage; send=$2; shift;;
    --logger) use_logger=1; fmt=syslog;;
    -h|--help) usage;;
    *) echo "audit-export: unknown argument $1" >&2; usage;;
  esac
  shift
done
case "$fmt" in jsonl|syslog|otlp) ;; *) echo "audit-export: --format must be jsonl, syslog or otlp" >&2; exit 2;; esac
command -v jq >/dev/null || { echo "audit-export: requires jq" >&2; exit 2; }
if [ -n "$send" ]; then
  case "$send" in
    https://*) ;;
    http://localhost[:/]*|http://127.0.0.1[:/]*|'http://[::1]'[:/]*) ;;
    *) echo "audit-export: --send needs https:// (or http:// to localhost)" >&2; exit 2;;
  esac
  case "$send" in *@*) echo "audit-export: no credentials in the URL; use a local collector" >&2; exit 2;; esac
  command -v curl >/dev/null || { echo "audit-export: --send requires curl" >&2; exit 2; }
fi
[ "$use_logger" = 0 ] || command -v logger >/dev/null || { echo "audit-export: --logger requires logger" >&2; exit 2; }
dir=${dir:-${OPEN_FACTORY_AUDIT_DIR:-${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit}}
[ -d "$dir" ] || { echo "audit-export: no audit directory at $dir" >&2; exit 2; }

cfile="" coff=0
if [ -n "$cursor" ] && [ -f "$cursor" ] && read -r cfile coff <"$cursor"; then
  case "$cfile" in agent-actions-????-??-??.jsonl) [ -f "$dir/$cfile" ] || { cfile=""; coff=0; };; *) cfile=""; coff=0;; esac
  case "$coff" in ''|*[!0-9]*) coff=0; cfile="";; esac
fi

today=$(date -u +%Y-%m-%d); dropped=0
batch=$(mktemp "${TMPDIR:-/tmp}/auditexp.XXXXXX") || exit 2
trap 'rm -f "$batch"' EXIT
newcur=""
for f in "$dir"/agent-actions-*.jsonl; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  b=$(basename "$f")
  d=${b#agent-actions-}; d=${d%.jsonl}
  case "$d" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) continue;; esac
  [[ "$d" > "$today" ]] && { echo "audit-export: ignoring $b (date is in the future)" >&2; continue; }
  size=$(wc -c <"$f" | tr -d ' ')
  skip=0
  if [ -n "$cfile" ]; then
    [[ "$b" < "$cfile" ]] && continue
    [ "$b" = "$cfile" ] && skip=$coff
    [ "$skip" -le "$size" ] || skip=0   # file shrank: ship it again from the start
  fi
  # Only valid JSON objects are shipped (jq -R keeps the original text); anything else is counted and skipped, never fatal.
  tail -c +"$((skip + 1))" "$f" | jq -rR 'select(try (fromjson | type == "object") catch false)' >>"$batch" 2>/dev/null
  tot=$(tail -c +"$((skip + 1))" "$f" | grep -c . || true); got=$(tail -c +"$((skip + 1))" "$f" | jq -rR 'select(try (fromjson | type == "object") catch false)' 2>/dev/null | grep -c . || true)
  dropped=$((dropped + tot - got))
  newcur="$b $size"
done

[ "$dropped" -le 0 ] || echo "audit-export: skipped $dropped line(s) that are not JSON objects" >&2
render() {
  case "$fmt" in
  jsonl) jq -c . <"$batch";;
  syslog) jq -r --arg host "$(hostname 2>/dev/null || echo -)" '
      def f($v; $re): ($v // "-" | tostring | gsub($re; "_") | .[0:64] | if . == "" then "-" else . end);
      "<134>1 \(f(.["@timestamp"]; "[^0-9TZ:.+-]")) \(f(.["host.name"] // $host; "[^A-Za-z0-9._-]")) open-factory-audit - \(f(.["event.phase"]; "[^a-z]")) [of@32473 seq=\"\(f(.["chain.seq"]; "[^0-9]"))\" tool=\"\(f(.["agent.tool"]; "[^A-Za-z0-9_.-]"))\"] \(tojson)"' <"$batch";;
  otlp) jq -sc '
      def attrs: [ to_entries[] | select(.key != "target") | {key: .key, value: {stringValue: (.value | tostring)}} ]
                 + [ (.target // {}) | to_entries[] | {key: ("target." + .key), value: {stringValue: (.value | tostring)}} ];
      def nanos: (try (sub("Z$"; "Z") | fromdateiso8601 * 1000000000 | tostring) catch "0");
      { resourceLogs: [ { resource: { attributes: [ {key: "service.name", value: {stringValue: "open-factory-agent"}} ] },
          scopeLogs: [ { scope: {name: "open-factory.audit"},
            logRecords: [ .[] | { timeUnixNano: (.["@timestamp"] // "" | nanos), severityText: "INFO", severityNumber: 9,
                                  body: {stringValue: (.["event.action"] // "event" | tostring)}, attributes: attrs } ] } ] } ] }' <"$batch";;
  esac
}
out=$(mktemp "${TMPDIR:-/tmp}/auditexp.XXXXXX") || exit 2
trap 'rm -f "$batch" "$out"' EXIT
if [ -s "$batch" ] || [ "$fmt" != otlp ]; then render >"$out" || { echo "audit-export: could not render batch" >&2; exit 2; }; fi

if [ -n "$send" ] && [ -s "$out" ] && [ -s "$batch" ]; then
  ct=text/plain; [ "$fmt" = otlp ] && ct=application/json
  curl -sS --fail --max-time 30 -X POST -H "Content-Type: $ct" --data-binary @"$out" "$send" >/dev/null || { echo "audit-export: send failed; cursor not advanced" >&2; exit 4; }
elif [ "$use_logger" = 1 ]; then
  while IFS= read -r l; do logger -t open-factory-audit -- "$l" 2>/dev/null || true; done <"$out"
elif [ -z "$send" ]; then
  cat "$out"
fi
if [ -n "$cursor" ] && [ -n "$newcur" ]; then
  (umask 077; printf '%s\n' "$newcur" >"$cursor.tmp" && mv "$cursor.tmp" "$cursor") || echo "audit-export: could not write cursor" >&2
fi
exit 0
