#!/usr/bin/env bash
# Tests for scripts/audit-seal.sh, scripts/audit-export.sh, scripts/factory-scan.sh. Usage: bash tests/audit/enterprise.sh
set -u
export OPEN_FACTORY_AUDIT=1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$ROOT/.claude/hooks/audit-log.sh"; SEAL="$ROOT/scripts/audit-seal.sh"; EXP="$ROOT/scripts/audit-export.sh"; SCAN="$ROOT/scripts/factory-scan.sh"
fail=0; pass=0
tmp=$(mktemp -d "${TMPDIR:-/tmp}/entaudit.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
ok()  { pass=$((pass+1)); echo "ok    $1"; }
bad() { fail=$((fail+1)); echo "FAIL  $1 ($2)"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want '$2' got '$3'"; fi; }
A="$tmp/audit"; mkdir -p "$A"; export OPEN_FACTORY_AUDIT_DIR="$A" OPEN_FACTORY_AUDIT_SEAL_DIR="$tmp/seals"
for i in 1 2 3; do printf '%s' "{\"session_id\":\"s\",\"cwd\":\"/p\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo $i\"}}" | CLAUDE_PROJECT_DIR=/p bash "$HOOK" pre; done
bash "$SEAL" keygen --key-dir "$tmp/keys" >/dev/null; K="$tmp/keys/audit-seal.key.pem"; P="$tmp/keys/audit-seal.pub.pem"
check "keygen private key is 0600" 600 "$(stat -c %a "$K" 2>/dev/null || stat -f %Lp "$K")"
out=$(bash "$SEAL" seal --key "$K" 2>&1); check "seal ok" 0 $?
out=$(bash "$SEAL" verify --pub "$P" 2>&1); check "verify ok" 0 $?
case "$out" in *"WARNING"*"--expect-seq"*) ok "verify without --expect-seq warns";; *) bad "verify warns" "$out";; esac
o2=$(bash "$SEAL" verify --pub "$P" --expect-seq 1 2>&1); case "$o2" in *WARNING*) bad "no warn with expect-seq" "$o2";; *) ok "no warn with --expect-seq";; esac
bash "$SEAL" verify --pub "$P" --expect-seq "" >/dev/null 2>&1; check "seal verify --expect-seq empty is a usage error" 2 $?
bash "$SEAL" verify --pub "$P" --expect-seq 99999999999999999999 >/dev/null 2>&1; check "seal verify --expect-seq overflow fails closed" 3 $?
o2=$(bash "$SEAL" seal --key "$tmp/PRIVATE.pem" 2>&1); case "$o2" in *audit-seal.key.pem*) ok "seal bad --key names keygen filename";; *) bad "seal key message" "$o2";; esac
o2=$(OPEN_FACTORY_AUDIT_SEAL_DIR="$tmp/fresh/seals" bash "$SEAL" seal --key "$K" 2>&1); check "seal creates missing seal dir" 0 $?
check "seal dir mode 700" 700 "$(stat -c %a "$tmp/fresh/seals" 2>/dev/null || stat -f %Lp "$tmp/fresh/seals")"
case "$out" in *"0 chained line"*) ok "no unsealed tail";; *) bad "unsealed tail count" "$out";; esac
printf '%s' '{"session_id":"s","cwd":"/p","tool_name":"Bash","tool_input":{"command":"echo 4"}}' | CLAUDE_PROJECT_DIR=/p bash "$HOOK" pre
out=$(bash "$SEAL" verify --pub "$P" 2>&1); case "$out" in *"1 chained line"*) ok "unsealed tail reported";; *) bad "unsealed tail reported" "$out";; esac
# attack: rewrite the whole log with a freshly recomputed chain: seal must catch it
f=$(ls "$A"/agent-actions-*.jsonl); cp "$f" "$tmp/orig"
sed -i 's/echo 2/echo 9/' "$f"; bash "$SEAL" verify --pub "$P" >/dev/null 2>&1; check "edited line detected (chain)" 3 $?
# recompute the chain after the edit so the unkeyed chain verifies, seal must still fail
prev=$(printf '%064d' 0); : >"$tmp/re"; while IFS= read -r l; do
  body=${l%,\"chain.prev\":*}; seq=${l##*'"chain.seq":'}; seq=${seq%\}}
  nl="$body,\"chain.prev\":\"$prev\",\"chain.seq\":$seq}"; printf '%s\n' "$nl" >>"$tmp/re"; prev=$(printf '%s' "$nl" | sha256sum | cut -d' ' -f1); done <"$f"
cp "$tmp/re" "$f"; bash "$SEAL" verify --pub "$P" >/dev/null 2>&1; check "recomputed chain still fails seal" 3 $?
cp "$tmp/orig" "$f"; bash "$SEAL" verify --pub "$P" >/dev/null 2>&1; check "restored log verifies" 0 $?
head -n 1 "$f" >"$tmp/trunc"; cp "$tmp/trunc" "$f"; bash "$SEAL" verify --pub "$P" >/dev/null 2>&1; check "truncated log fails" 3 $?
cp "$tmp/orig" "$f"
bash "$SEAL" keygen --key-dir "$tmp/keys2" >/dev/null; bash "$SEAL" verify --pub "$tmp/keys2/audit-seal.pub.pem" >/dev/null 2>&1; check "wrong public key fails" 3 $?
s=$(ls "$tmp"/seals/seal-*.json | head -n 1); echo '{}' >"$s"; bash "$SEAL" verify --pub "$P" >/dev/null 2>&1; check "forged seal body fails" 3 $?
rm -rf "$tmp/seals"; bash "$SEAL" verify --pub "$P" >/dev/null 2>&1; check "no seals is a usage error" 2 $?
# export
n=$(wc -l <"$f" | tr -d ' ')
check "jsonl export line count" "$n" "$(bash "$EXP" | wc -l | tr -d ' ')"
check "syslog is RFC5424 shaped" "$n" "$(bash "$EXP" --format syslog | grep -Ec '^<134>1 [0-9T:Z-]+ [^ ]+ open-factory-audit - pre \[of@32473 seq="[0-9]+" tool="[^"]+"\] \{')"
o=$(bash "$EXP" --format otlp); check "otlp record count" "$n" "$(printf '%s' "$o" | jq '.resourceLogs[0].scopeLogs[0].logRecords | length')"
check "otlp time is nanos" 1 "$(printf '%s' "$o" | jq '[.resourceLogs[0].scopeLogs[0].logRecords[0].timeUnixNano | test("^[0-9]{19}$")] | map(select(.)) | length')"
bash "$EXP" --cursor "$tmp/cur" >/dev/null; check "cursor: second run ships nothing" 0 "$(bash "$EXP" --cursor "$tmp/cur" | wc -l | tr -d ' ')"
printf '%s' '{"session_id":"s","cwd":"/p","tool_name":"Bash","tool_input":{"command":"echo 5"}}' | CLAUDE_PROJECT_DIR=/p bash "$HOOK" pre
check "cursor: new line shipped alone" 1 "$(bash "$EXP" --cursor "$tmp/cur" | wc -l | tr -d ' ')"
bash "$EXP" --send http://evil.example/x >/dev/null 2>&1; check "send refuses plain http" 2 $?
bash "$EXP" --send https://user:pw@h.example/x >/dev/null 2>&1; check "send refuses credentials in url" 2 $?
bash "$EXP" --format bogus >/dev/null 2>&1; check "bad format" 2 $?
# --- review regressions: forged chain.broken head, seal deletion, export poisoning
newdir2() { :; }
cp "$tmp/orig" "$f"; rm -rf "$tmp/seals"
bash "$SEAL" seal --key "$K" >/dev/null 2>&1
printf '%s' '{"session_id":"s","cwd":"/p","tool_name":"Bash","tool_input":{"command":"echo 6"}}' | CLAUDE_PROJECT_DIR=/p bash "$HOOK" pre
printf '%s\n' '{"chain.broken":true,"chain.seq":999,"chain.prev":"x"}' >>"$f"
bash "$SEAL" seal --key "$K" >/dev/null 2>&1
check "second seal written" 2 "$(ls "$tmp"/seals/seal-*.json | wc -l | tr -d ' ')"
check "forged broken line is not sealed as head" 0 "$(grep -l '"seq":999' "$tmp"/seals/seal-*.json 2>/dev/null | wc -l | tr -d ' ')"
bash "$SEAL" verify --pub "$P" >/dev/null 2>&1; check "verify ok with forged broken line present" 0 $?
bash "$SEAL" verify --pub "$P" --expect-seq 9999 >/dev/null 2>&1; check "--expect-seq catches rollback" 3 $?
rm "$(ls "$tmp"/seals/seal-*.json | head -n 1)" "$(ls "$tmp"/seals/seal-*.json.sig | head -n 1)"
bash "$SEAL" verify --pub "$P" >/dev/null 2>&1; check "deleted oldest seal detected" 3 $?
cp "$tmp/orig" "$f"; rm -rf "$tmp/seals"
# export poisoning
printf '%s\n' '{not json}' >>"$f"; printf '%s\n' '{"@timestamp":"2026-01-01T00:00:00Z\nINJECTED","event.phase":"pre","agent.tool":5}' >>"$f"
out=$(bash "$EXP" --format syslog 2>/dev/null); rc=$?; check "bad line does not fail export" 0 $rc
check "syslog has no injected record" 0 "$(printf '%s\n' "$out" | grep -c '^INJECTED')"
cp "$tmp/orig" "$f"; : >"$tmp/future"; cp "$tmp/orig" "$A/agent-actions-9999-12-31.jsonl"
rm -f "$tmp/cur"; bash "$EXP" --cursor "$tmp/cur" >/dev/null 2>&1
check "future-dated file ignored by cursor" "$(basename "$f") $(wc -c <"$f" | tr -d ' ')" "$(cat "$tmp/cur")"
rm -f "$A/agent-actions-9999-12-31.jsonl"
# scan: stub scanners live in a fresh dir, never inside a real tool dir
cd "$tmp" || exit 1; mkdir -p stubs cleanbin; ln -s "$(command -v jq)" cleanbin/jq
out=$(PATH="$tmp/cleanbin:/usr/bin:/bin" bash "$SCAN" 2>&1); rc=$?
if command -v syft grype osv-scanner >/dev/null 2>&1; then ok "scan skip (tools present on host; skipped)"; else check "scan skips without tools" 0 $rc; case "$out" in *SKIPPED*) ok "scan says SKIPPED";; *) bad "scan says SKIPPED" "$out";; esac; fi
PATH="$tmp/cleanbin:/usr/bin:/bin" bash "$SCAN" --require >/dev/null 2>&1; rc=$?
[ -z "$(command -v grype syft osv-scanner)" ] && check "scan --require fails without tools" 2 "$rc"
printf '#!/bin/sh\nf=""; while [ $# -gt 0 ]; do [ "$1" = --file ] && f=$2; shift; done; echo "{}" >"$f"; exit 2\n' >stubs/grype; chmod +x stubs/grype
PATH="$tmp/stubs:$tmp/cleanbin:/usr/bin:/bin" bash "$SCAN" vulns --out "$tmp/scanout" >/dev/null 2>&1; check "scan: grype finding gives exit 1" 1 $?
PATH="$tmp/stubs:$tmp/cleanbin:/usr/bin:/bin" bash "$SCAN" vulns --fail-on bogus >/dev/null 2>&1; check "scan: bad --fail-on" 2 $?
echo; echo "enterprise audit tests: $pass passed, $fail failed"
[ "$fail" = 0 ]
