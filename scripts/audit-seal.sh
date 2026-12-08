#!/usr/bin/env bash
# Sign (seal) and verify the head of the agent audit hash chain, so a rewritten log is detectable.
# Usage: scripts/audit-seal.sh keygen [--key-dir DIR]
#        scripts/audit-seal.sh seal   --key PRIVATE.pem [--dir AUDIT_DIR] [--seal-dir DIR]
#        scripts/audit-seal.sh verify --pub PUBLIC.pem  [--dir AUDIT_DIR] [--seal-dir DIR]
# Why: the chain in agent-actions-*.jsonl is unkeyed, so anyone who can write the log can recompute it. A seal is an
# Ed25519 signature (openssl) over {seq, sha256 of the chain head}. Keep the PRIVATE key where the agent cannot read it
# (an operator account, a CI job, a KMS-backed signer); the agent session only ever needs the log. Verifiers need only the PUBLIC key.
# `verify` checks every seal's signature and that the log still contains the sealed line at that seq with the same hash.
# It cannot see lines appended after the newest seal (seal often, for example hourly), and it prints the unsealed tail size.
# Exit: 0 ok, 2 usage/missing tool, 3 broken chain, bad signature or log no longer matches a seal.
# Env: OPEN_FACTORY_AUDIT_DIR (log dir), OPEN_FACTORY_AUDIT_SEAL_DIR (default <log dir>/../audit-seals).
# Nothing from the log or a seal is eval'd; values are validated as hex/digits before use.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
[ $# -ge 1 ] || usage
cmd=$1; shift
key="" pub="" dir="" sdir="" keydir=""
while [ $# -gt 0 ]; do
  case "$1" in
    --key) [ $# -ge 2 ] || usage; key=$2; shift;;
    --pub) [ $# -ge 2 ] || usage; pub=$2; shift;;
    --dir) [ $# -ge 2 ] || usage; dir=$2; shift;;
    --seal-dir) [ $# -ge 2 ] || usage; sdir=$2; shift;;
    --key-dir) [ $# -ge 2 ] || usage; keydir=$2; shift;;
    -h|--help) usage;;
    *) echo "audit-seal: unknown argument $1" >&2; usage;;
  esac
  shift
done
command -v openssl >/dev/null || { echo "audit-seal: requires openssl (3.x, Ed25519)" >&2; exit 2; }
command -v jq >/dev/null || { echo "audit-seal: requires jq" >&2; exit 2; }
dir=${dir:-${OPEN_FACTORY_AUDIT_DIR:-${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit}}
sdir=${sdir:-${OPEN_FACTORY_AUDIT_SEAL_DIR:-$dir/../audit-seals}}
sha() {
  if command -v sha256sum >/dev/null; then sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null; then shasum -a 256 | cut -d' ' -f1
  else openssl dgst -sha256 -r | cut -d' ' -f1; fi
}
chained_re='"chain\.seq":[0-9]+\}$'
logs() { for f in "$dir"/agent-actions-*.jsonl; do [ -f "$f" ] && [ ! -L "$f" ] && printf '%s\n' "$f"; done; }

case "$cmd" in
keygen)
  keydir=${keydir:-.}
  umask 077
  mkdir -p "$keydir" || exit 2
  [ ! -e "$keydir/audit-seal.key.pem" ] || { echo "audit-seal: $keydir/audit-seal.key.pem exists; not overwriting" >&2; exit 2; }
  openssl genpkey -algorithm ed25519 -out "$keydir/audit-seal.key.pem" 2>/dev/null || { echo "audit-seal: openssl cannot make Ed25519 keys" >&2; exit 2; }
  openssl pkey -in "$keydir/audit-seal.key.pem" -pubout -out "$keydir/audit-seal.pub.pem" || exit 2
  echo "private key: $keydir/audit-seal.key.pem  (keep it away from the agent; never commit it)"
  echo "public key:  $keydir/audit-seal.pub.pem  (safe to commit or hand to auditors)";;
seal)
  [ -n "$key" ] && [ -r "$key" ] || { echo "audit-seal: --key PRIVATE.pem required and readable" >&2; exit 2; }
  bash "$here/audit-report.sh" --verify --dir "$dir" >/dev/null 2>&1; rc=$?
  [ "$rc" = 0 ] || { echo "audit-seal: refusing to seal: chain verification exit $rc (run audit-report.sh --verify)" >&2; [ "$rc" = 3 ] && exit 3; exit 2; }
  head="" hf=""
  while IFS= read -r f; do l=$(grep -E "$chained_re" "$f" | tail -n 1); [ -n "$l" ] && { head=$l; hf=$f; }; done < <(logs)
  [ -n "$head" ] || { echo "audit-seal: no chained lines to seal" >&2; exit 2; }
  seq=${head##*'"chain.seq":'}; seq=${seq%\}}
  hash=$(printf '%s' "$head" | sha)
  case "$seq" in ''|*[!0-9]*) echo "audit-seal: bad chain.seq" >&2; exit 2;; esac
  case "$hash" in *[!0-9a-f]*|'') echo "audit-seal: bad hash" >&2; exit 2;; esac
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  (umask 022; mkdir -p "$sdir") || exit 2
  name="seal-$ts-$seq"
  body=$(jq -nc --arg ts "$ts" --argjson seq "$seq" --arg h "$hash" --arg f "$(basename "$hf")" '{schema:"open-factory.audit-seal/1",sealed_at:$ts,seq:$seq,head_sha256:$h,file:$f}')
  printf '%s\n' "$body" >"$sdir/$name.json" || exit 2
  openssl pkeyutl -sign -rawin -inkey "$key" -in "$sdir/$name.json" -out "$sdir/$name.json.sig" 2>/dev/null || { rm -f "$sdir/$name.json"; echo "audit-seal: signing failed (need an Ed25519 private key)" >&2; exit 2; }
  echo "sealed seq $seq -> $sdir/$name.json";;
verify)
  [ -n "$pub" ] && [ -r "$pub" ] || { echo "audit-seal: --pub PUBLIC.pem required and readable" >&2; exit 2; }
  [ -d "$sdir" ] || { echo "audit-seal: no seal directory at $sdir" >&2; exit 2; }
  bash "$here/audit-report.sh" --verify --dir "$dir" >/dev/null 2>&1; rc=$?
  [ "$rc" = 0 ] || { echo "BROKEN chain: audit-report.sh --verify exit $rc"; exit 3; }
  n=0 last=0
  for s in "$sdir"/seal-*.json; do
    [ -f "$s" ] || continue
    n=$((n+1))
    openssl pkeyutl -verify -rawin -pubin -inkey "$pub" -in "$s" -sigfile "$s.sig" >/dev/null 2>&1 || { echo "BROKEN seal $(basename "$s"): bad or missing signature"; exit 3; }
    seq=$(jq -r '.seq | select(type == "number" and . >= 0 and . == floor) | tostring' "$s" 2>/dev/null)
    hash=$(jq -r '.head_sha256 | select(type == "string" and test("^[0-9a-f]{64}$"))' "$s" 2>/dev/null)
    { [ -n "$seq" ] && [ -n "$hash" ]; } || { echo "BROKEN seal $(basename "$s"): malformed"; exit 3; }
    found=""
    while IFS= read -r f; do
      l=$(grep -E "\"chain\.seq\":$seq\}\$" "$f" | head -n 1) && [ -n "$l" ] && { found=$l; break; }
    done < <(logs)
    [ -n "$found" ] || { echo "BROKEN seal $(basename "$s"): sealed seq $seq no longer in the log (truncated or deleted)"; exit 3; }
    [ "$(printf '%s' "$found" | sha)" = "$hash" ] || { echo "BROKEN seal $(basename "$s"): line at seq $seq was rewritten"; exit 3; }
    [ "$seq" -gt "$last" ] && last=$seq
  done
  [ "$n" -gt 0 ] || { echo "audit-seal: no seals in $sdir" >&2; exit 2; }
  tail_n=0
  while IFS= read -r f; do c=$(grep -Ec "\"chain\.seq\":([0-9]+)\}\$" "$f"); tail_n=$((tail_n + c)); done < <(logs)
  echo "ok     $n seal(s) valid; newest seals seq $last; $((tail_n - last)) chained line(s) after it are unsealed";;
*) usage;;
esac
