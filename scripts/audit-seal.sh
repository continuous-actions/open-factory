#!/usr/bin/env bash
# Sign (seal) and verify the head of the agent audit hash chain, so a rewritten log is detectable.
# Usage: scripts/audit-seal.sh keygen [--key-dir DIR]
#        scripts/audit-seal.sh seal   --key PRIVATE.pem [--dir AUDIT_DIR] [--seal-dir DIR]
#        scripts/audit-seal.sh verify --pub PUBLIC.pem  [--dir AUDIT_DIR] [--seal-dir DIR] [--expect-seq N]
# Why: the chain in agent-actions-*.jsonl is unkeyed, so anyone who can write the log can recompute it. A seal is an
# Ed25519 signature (openssl) over {seq, sha256 of the chain head}. Keep the PRIVATE key where the agent cannot read it
# (an operator account, a CI job, a KMS-backed signer); the agent session only ever needs the log. Verifiers need only the PUBLIC key.
# `verify` checks every seal's signature and that the log still contains the sealed line at that seq with the same hash.
# It cannot see lines appended after the newest seal (seal often, for example hourly), and it prints the unsealed tail size.
# Exit: 0 ok, 2 usage/missing tool, 3 broken chain, bad signature or log no longer matches a seal.
# Seals are chained (each carries the sha256 of the previous seal), so deleting old seals is caught; deleting the NEWEST seals is
# only caught if you record the newest seq off-host and pass --expect-seq N (or compare the printed seq).
# Trust: run seal/verify from a pinned copy of this script and audit-report.sh that the agent cannot edit, as an account the
# agent cannot become, with the seal dir and public key outside the agent's reach; the seal dir must be yours and not group/world writable.
# Env: OPEN_FACTORY_AUDIT_DIR (log dir), OPEN_FACTORY_AUDIT_SEAL_DIR (default ${XDG_STATE_HOME:-~/.local/state}/open-factory/audit-seals).
# Nothing from the log or a seal is eval'd; values are validated as hex/digits before use.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
[ $# -ge 1 ] || usage
cmd=$1; shift
key="" pub="" dir="" sdir="" keydir="" expect="" expect_set=0
while [ $# -gt 0 ]; do
  case "$1" in
    --key) [ $# -ge 2 ] || usage; key=$2; shift;;
    --pub) [ $# -ge 2 ] || usage; pub=$2; shift;;
    --dir) [ $# -ge 2 ] || usage; dir=$2; shift;;
    --seal-dir) [ $# -ge 2 ] || usage; sdir=$2; shift;;
    --key-dir) [ $# -ge 2 ] || usage; keydir=$2; shift;;
    --expect-seq) [ $# -ge 2 ] || usage; expect=$2; expect_set=1; shift;;
    -h|--help) usage;;
    *) echo "audit-seal: unknown argument $1" >&2; usage;;
  esac
  shift
done
command -v openssl >/dev/null || { echo "audit-seal: requires openssl (3.x, Ed25519)" >&2; exit 2; }
command -v jq >/dev/null || { echo "audit-seal: requires jq" >&2; exit 2; }
dir=${dir:-${OPEN_FACTORY_AUDIT_DIR:-${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit}}
sdir=${sdir:-${OPEN_FACTORY_AUDIT_SEAL_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/open-factory/audit-seals}}
if [ "$expect_set" = 1 ]; then case "$expect" in ""|*[!0-9]*) echo "audit-seal: --expect-seq must be a number" >&2; exit 2;; esac; fi
if [ "$expect_set" = 1 ] && [ "$cmd" != verify ]; then echo "audit-seal: --expect-seq needs the verify command" >&2; exit 2; fi
sha() {
  if command -v sha256sum >/dev/null; then sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null; then shasum -a 256 | cut -d' ' -f1
  else openssl dgst -sha256 -r | cut -d' ' -f1; fi
}
# Original text of the lines that are part of the chain exactly as audit-report.sh --verify treats them: a JSON object with numeric
# chain.seq and string chain.prev, not marked chain.broken. A forged "chain.broken" or malformed line can never become a head.
# jq -R keeps the raw line, so the hash is taken over the original bytes.
raw_chained() { jq -rR 'select(try (fromjson | type == "object" and ((.["chain.broken"] // false) != true) and ((.["chain.seq"] | type) == "number") and ((.["chain.prev"] | type) == "string")) catch false)' "$1" 2>/dev/null; }
seq_of() { printf '%s' "$1" | jq -r '.["chain.seq"] | select(. >= 0 and . == floor) | tostring' 2>/dev/null; }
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
  [ -n "$key" ] && [ -r "$key" ] || { echo "audit-seal: seal needs --key <path to your private key file>, readable (got: ${key:-nothing}). 'keygen --key-dir DIR' writes DIR/audit-seal.key.pem (private) and DIR/audit-seal.pub.pem (public); use: audit-seal.sh seal --key DIR/audit-seal.key.pem" >&2; exit 2; }
  bash "$here/audit-report.sh" --verify --dir "$dir" >/dev/null 2>&1; rc=$?
  [ "$rc" = 0 ] || { echo "audit-seal: refusing to seal: chain verification exit $rc (run audit-report.sh --verify)" >&2; [ "$rc" = 3 ] && exit 3; exit 2; }
  head="" hf=""
  while IFS= read -r f; do l=$(raw_chained "$f" | tail -n 1); [ -n "$l" ] && { head=$l; hf=$f; }; done < <(logs)
  [ -n "$head" ] || { echo "audit-seal: no chained lines to seal" >&2; exit 2; }
  seq=$(seq_of "$head"); hash=$(printf '%s' "$head" | sha)
  case "$seq" in ''|*[!0-9]*) echo "audit-seal: bad chain.seq" >&2; exit 2;; esac
  case "$hash" in *[!0-9a-f]*|'') echo "audit-seal: bad hash" >&2; exit 2;; esac
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  (umask 077; mkdir -p "$sdir") || exit 2
  [ ! -L "$sdir" ] && [ -d "$sdir" ] && [ -O "$sdir" ] || { echo "audit-seal: seal dir $sdir must be a real directory you own" >&2; exit 2; }
  chmod 700 "$sdir" 2>/dev/null || true
  prevseal=$(ls "$sdir"/seal-*.json 2>/dev/null | sort | tail -n 1); prevsha=$(printf '%064d' 0)
  if [ -n "$prevseal" ]; then prevsha=$(sha <"$prevseal") || exit 2; fi
  name="seal-$ts-$seq"
  work=$(umask 077; mktemp -d "${TMPDIR:-/tmp}/auditseal.XXXXXX") || exit 2
  trap 'rm -rf "$work"' EXIT
  jq -nc --arg ts "$ts" --argjson seq "$seq" --arg h "$hash" --arg f "$(basename "$hf")" --arg p "$prevsha" \
    '{schema:"open-factory.audit-seal/1",sealed_at:$ts,seq:$seq,head_sha256:$h,file:$f,prev_seal_sha256:$p}' >"$work/s.json" || exit 2
  openssl pkeyutl -sign -rawin -inkey "$key" -in "$work/s.json" -out "$work/s.sig" 2>/dev/null || { echo "audit-seal: signing failed (need an Ed25519 private key)" >&2; exit 2; }
  # Sign in a private temp dir, then publish; never write through a path in a shared dir between create and sign.
  { [ -e "$sdir/$name.json" ] || [ -L "$sdir/$name.json" ] || [ -e "$sdir/$name.json.sig" ] || [ -L "$sdir/$name.json.sig" ]; } && { echo "audit-seal: $name already exists" >&2; exit 2; }
  mv -n "$work/s.sig" "$sdir/$name.json.sig" && mv -n "$work/s.json" "$sdir/$name.json" || exit 2
  echo "sealed seq $seq -> $sdir/$name.json";;
verify)
  [ -n "$pub" ] && [ -r "$pub" ] || { echo "audit-seal: verify needs --pub <path to your public key file>, readable (got: ${pub:-nothing}). keygen writes DIR/audit-seal.pub.pem; use: audit-seal.sh verify --pub DIR/audit-seal.pub.pem --expect-seq N" >&2; exit 2; }
  [ -d "$sdir" ] || { echo "audit-seal: no seal directory at $sdir (nothing has been sealed yet: run 'audit-seal.sh seal --key KEY' first)" >&2; exit 2; }
  bash "$here/audit-report.sh" --verify --dir "$dir" >/dev/null 2>&1; rc=$?
  [ "$rc" = 0 ] || { echo "BROKEN chain: audit-report.sh --verify exit $rc"; exit 3; }
  n=0 last=0 expect_prev=$(printf '%064d' 0)
  for s in $(ls "$sdir"/seal-*.json 2>/dev/null | sort); do
    [ -f "$s" ] && [ ! -L "$s" ] || continue
    n=$((n+1))
    openssl pkeyutl -verify -rawin -pubin -inkey "$pub" -in "$s" -sigfile "$s.sig" >/dev/null 2>&1 || { echo "BROKEN seal $(basename "$s"): bad or missing signature"; exit 3; }
    seq=$(jq -r '.seq | select(type == "number" and . >= 0 and . == floor) | tostring' "$s" 2>/dev/null)
    hash=$(jq -r '.head_sha256 | select(type == "string" and test("^[0-9a-f]{64}$"))' "$s" 2>/dev/null)
    pv=$(jq -r '.prev_seal_sha256 | select(type == "string" and test("^[0-9a-f]{64}$"))' "$s" 2>/dev/null)
    { [ -n "$seq" ] && [ -n "$hash" ] && [ -n "$pv" ]; } || { echo "BROKEN seal $(basename "$s"): malformed"; exit 3; }
    [ "$pv" = "$expect_prev" ] || { echo "BROKEN seal $(basename "$s"): does not follow the previous seal (a seal was deleted or replaced)"; exit 3; }
    [ "$seq" -ge "$last" ] || { echo "BROKEN seal $(basename "$s"): seq goes backwards"; exit 3; }
    expect_prev=$(sha <"$s")
    found=""
    while IFS= read -r f; do
      l=$(raw_chained "$f" | jq -rR --argjson q "$seq" 'select((fromjson | .["chain.seq"]) == $q)' | head -n 1); [ -n "$l" ] && { found=$l; break; }
    done < <(logs)
    [ -n "$found" ] || { echo "BROKEN seal $(basename "$s"): sealed seq $seq no longer in the log (truncated or deleted)"; exit 3; }
    [ "$(printf '%s' "$found" | sha)" = "$hash" ] || { echo "BROKEN seal $(basename "$s"): line at seq $seq was rewritten"; exit 3; }
    last=$seq
  done
  [ "$n" -gt 0 ] || { echo "audit-seal: no seals in $sdir" >&2; exit 2; }
  if [ "$expect_set" = 1 ] && ! [ "$last" -ge "$expect" ] 2>/dev/null; then echo "BROKEN newest seal is seq $last, expected at least $expect (newest seals deleted or rolled back)"; exit 3; fi
  tail_n=0
  while IFS= read -r f; do c=$(raw_chained "$f" | jq -rR --argjson q "$last" 'select((fromjson | .["chain.seq"]) > $q)' | wc -l); tail_n=$((tail_n + c)); done < <(logs)
  [ "$expect_set" = 1 ] || echo "audit-seal: WARNING no --expect-seq given: deleting or rolling back the newest seals is NOT detectable. Record the newest sealed seq off-host and pass --expect-seq N" >&2
  echo "ok     $n seal(s) valid; newest seals seq $last; $tail_n chained line(s) after it are unsealed";;
*) usage;;
esac
