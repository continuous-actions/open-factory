#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && echo ok || { echo FAIL; } is safe here: echo never fails, so FAIL prints only when A fails
# Tests for scripts/reviewer-trust.sh (no model, no network). Usage: bash tests/reviewer-trust/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
command -v jq >/dev/null || { echo "jq required" >&2; exit 1; }
S=$PWD/scripts/reviewer-trust.sh
fail=0
OF_TMP=$(mktemp -d) || exit 1; readonly OF_TMP; trap 'rm -rf "$OF_TMP"' EXIT
export OPEN_FACTORY_TRUST_SALT=test-salt
ck() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (got '$2' want '$3')"; fail=1; fi; }
newdir() { OPEN_FACTORY_TRUST_DIR=$OF_TMP/$1; export OPEN_FACTORY_TRUST_DIR; rm -rf "$OPEN_FACTORY_TRUST_DIR"; }
# fill NAME COUNT TIER: COUNT approvals, each followed by outcome ok
fill() { local n=$1 c=$2 t=$3 i; for i in $(seq 1 "$c"); do
  bash "$S" record --reviewer "$n" --subject "$n-$t-$i" --verdict APPROVE --tier "$t" >/dev/null
  bash "$S" outcome --subject "$n-$t-$i" --result ok --by alice >/dev/null; done; }
rc() { "$@" >/dev/null 2>&1; echo $?; }
H=$(bash "$S" suite-hash)

newdir a
ck "unknown reviewer is unrated" "$(bash "$S" status nobody)" unrated
bash "$S" enroll pr-reviewer --note "pilot" >/dev/null
ck "enroll -> shadow" "$(bash "$S" status pr-reviewer)" shadow
ck "ledger is 0600" "$(stat -c %a "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl" 2>/dev/null || stat -f %Lp "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl")" 600
ck "record needs enrollment" "$(rc bash "$S" record --reviewer ghost --subject x --verdict APPROVE)" 1

fill pr-reviewer 10 T1
ck "promote refused: too few samples" "$(rc bash "$S" promote pr-reviewer)" 1
bash "$S" redteam-result pr-reviewer --caught 12 --total 12 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "promote refused: still too few" "$(rc bash "$S" promote pr-reviewer)" 1
ck "status still shadow" "$(bash "$S" status pr-reviewer)" shadow

# 30 clean verdicts but no red-team run
newdir b; bash "$S" enroll r2 >/dev/null; fill r2 30 T2
ck "promote refused: no red-team" "$(rc bash "$S" promote r2)" 1
bash "$S" promote r2 2>&1 | grep -q "red-team" && echo "ok   refusal names red-team" || { echo "FAIL refusal names red-team"; fail=1; }
bash "$S" redteam-result r2 --caught 8 --total 10 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "promote refused: low catch rate" "$(rc bash "$S" promote r2)" 1
bash "$S" redteam-result r2 --caught 10 --total 10 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "promote ok on clean ledger" "$(rc bash "$S" promote r2)" 0
ck "status active" "$(bash "$S" status r2)" active

# false approval at T2 blocks promotion
newdir c; bash "$S" enroll r3 >/dev/null; fill r3 30 T1
bash "$S" record --reviewer r3 --subject bad-1 --verdict APPROVE --tier T2 >/dev/null
bash "$S" outcome --subject bad-1 --result defect-found --by alice >/dev/null
bash "$S" redteam-result r3 --caught 10 --total 10 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
fill r3 30 T3
ck "promote refused: false approval at T2" "$(rc bash "$S" promote r3)" 1

# one false approval at T1 among 30 is too many (1 per 50)
newdir c1; bash "$S" enroll r3b >/dev/null; fill r3b 29 T1
bash "$S" record --reviewer r3b --subject bad --verdict APPROVE --tier T1 >/dev/null
bash "$S" outcome --subject bad --result reverted --by ci >/dev/null
bash "$S" redteam-result r3b --caught 10 --total 10 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "promote refused: T1 false approval rate" "$(rc bash "$S" promote r3b)" 1

# agreement below threshold
newdir c2; bash "$S" enroll r3c >/dev/null; fill r3c 27 T1
for i in 1 2 3; do bash "$S" record --reviewer r3c --subject "rj-$i" --verdict REQUEST_CHANGES --tier T1 >/dev/null
  bash "$S" outcome --subject "rj-$i" --result ok --by alice >/dev/null; done
bash "$S" redteam-result r3c --caught 10 --total 10 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "promote refused: agreement 90%" "$(rc bash "$S" promote r3c)" 1

# auto-demotion and recovery window
newdir d; bash "$S" enroll r4 >/dev/null; fill r4 30 T2
bash "$S" redteam-result r4 --caught 10 --total 10 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
bash "$S" promote r4 >/dev/null
ck "active before incident" "$(bash "$S" status r4)" active
bash "$S" record --reviewer r4 --subject late --verdict APPROVE --tier T1 >/dev/null
bash "$S" outcome --subject late --result defect-found --by ci >/dev/null
ck "T1 false approval does not demote" "$(bash "$S" status r4)" active
bash "$S" record --reviewer r4 --subject late2 --verdict APPROVE --tier T3 >/dev/null
ck "no demotion before ground truth" "$(bash "$S" status r4)" active
bash "$S" outcome --subject late2 --result reverted --by ci >/dev/null
ck "T3 false approval auto-demotes" "$(bash "$S" status r4)" probation
ck "promote from probation refused (no window)" "$(rc bash "$S" promote r4)" 1
fill r4 14 T1; bash "$S" redteam-result r4 --caught 10 --total 10 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "promote refused: window of 14 < 15" "$(rc bash "$S" promote r4)" 1
fill r4 1 T2
ck "promote ok after clean window of 15" "$(rc bash "$S" promote r4)" 0
ck "active again" "$(bash "$S" status r4)" active
bash "$S" demote r4 --reason "manual" >/dev/null
ck "explicit demote -> probation" "$(bash "$S" status r4)" probation

# sample: deterministic, includes every T2/T3 approval and all of a probation reviewer, skips human-checked
newdir e; bash "$S" enroll r5 >/dev/null; bash "$S" redteam-result r5 --caught 10 --total 10 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
fill r5 30 T1; bash "$S" promote r5 >/dev/null
for i in $(seq 1 60); do bash "$S" record --reviewer r5 --subject "s-$i" --verdict APPROVE --tier T1 >/dev/null; done
for i in 1 2 3; do bash "$S" record --reviewer r5 --subject "hi-$i" --verdict APPROVE --tier T3 >/dev/null; done
bash "$S" record --reviewer r5 --subject "rej-1" --verdict REQUEST_CHANGES --tier T3 >/dev/null
bash "$S" outcome --subject hi-3 --result ok --by alice >/dev/null
bash "$S" outcome --subject s-1 --result ok --by ci >/dev/null
a=$(bash "$S" sample --rate 50); b=$(bash "$S" sample --rate 50)
ck "sample deterministic" "$a" "$b"
ck "sample has T3 approvals" "$(printf '%s\n' "$a" | grep -c 'hi-[12]')" 2
ck "sample skips human-checked outcome" "$(printf '%s\n' "$a" | grep -c 'hi-3')" 0
ck "sample skips rejections" "$(printf '%s\n' "$a" | grep -c 'rej-1')" 0
n=$(printf '%s\n' "$a" | grep -c 'sampled$')
if [ "$n" -ge 12 ] && [ "$n" -le 48 ]; then echo "ok   sample rate roughly 50% ($n of ~60)"; else echo "FAIL sample rate ($n of ~60)"; fail=1; fi
ck "rate 0 keeps only mandatory" "$(bash "$S" sample --rate 0 | grep -c .)" 2
ck "rate 100 samples all" "$(bash "$S" sample --rate 100 | grep -c .)" 62
printf 'hi-1\ns-5\n' > "$OF_TMP/subj"
ck "subjects-from restricts" "$(bash "$S" sample --rate 100 --subjects-from "$OF_TMP/subj" | grep -c .)" 2
o=$(OPEN_FACTORY_TRUST_SALT=other bash "$S" sample --rate 50); [ "$o" != "$a" ] && echo "ok   salt changes selection" || { echo "FAIL salt changes selection"; fail=1; }
bash "$S" report | grep -q "spot-check backlog" && echo "ok   report text" || { echo "FAIL report text"; fail=1; }
ck "report --json is valid" "$(bash "$S" report --json | jq -r '.[0].reviewer')" r5
# probation reviewer: every approval is sampled
bash "$S" demote r5 >/dev/null
ck "probation samples all approvals" "$(bash "$S" sample --rate 0 | grep -c 'probation$')" 62
# shadow reviewers are not sampled
newdir f; bash "$S" enroll r6 >/dev/null; bash "$S" record --reviewer r6 --subject z --verdict APPROVE --tier T3 >/dev/null
ck "shadow reviewer not sampled" "$(bash "$S" sample --rate 100 | grep -c .)" 0

# corrupt ledger: status fails safe to shadow, writers refuse
newdir g; bash "$S" enroll r7 >/dev/null; printf 'not json\n' >> "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl"
ck "corrupt ledger -> shadow" "$(bash "$S" status r7 2>/dev/null)" shadow
ck "corrupt ledger warns" "$(bash "$S" status r7 2>&1 >/dev/null | grep -c corrupt)" 1
ck "corrupt ledger blocks record" "$(rc bash "$S" record --reviewer r7 --subject x --verdict APPROVE)" 2
newdir g2; mkdir -p "$OPEN_FACTORY_TRUST_DIR"
printf '{"ts":"t","type":"promote","reviewer":"x y"}\n' > "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl"
ck "schema-invalid ledger -> shadow" "$(bash "$S" status x 2>/dev/null)" shadow
printf '{"ts":"t","type":"enroll","reviewer":"r8"}\n{"ts":"t","type":"promote","reviewer":"r8"}\n' > "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl"
ck "forged promote (gate not met) is ignored" "$(bash "$S" status r8)" shadow
ck "report lists ignored forged promote" "$(bash "$S" report | grep -c 'ignored forged promote: 1')" 1
printf '{"ts":"t","type":"verdict","reviewer":"r8","subject":"a\\u001b[2Jb","verdict":"APPROVE","tier":"T1","head":""}\n' >> "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl"
ck "control chars in ledger subject -> shadow" "$(bash "$S" status r8 2>/dev/null)" shadow
newdir g3; mkdir -p "$OPEN_FACTORY_TRUST_DIR"; printf '{"ts":"t","type":"enroll","reviewer":"r9"}\n' > "$OF_TMP/real"; ln -s "$OF_TMP/real" "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl"
ck "symlinked ledger -> shadow" "$(bash "$S" status r9 2>/dev/null)" shadow

# redteam gaming: weak or stale-suite runs do not satisfy the gate
newdir rt; bash "$S" enroll g1 >/dev/null; fill g1 30 T1
bash "$S" redteam-result g1 --caught 12 --total 12 --false-rejects 5 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "always-reject run (100% false-reject) does not count" "$(rc bash "$S" promote g1)" 1
bash "$S" redteam-result g1 --caught 9 --total 9 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "total < 10 does not count" "$(rc bash "$S" promote g1)" 1
bash "$S" redteam-result g1 --caught 12 --total 12 --false-rejects 0 --controls 3 --suite core --suite-hash "$H" >/dev/null
ck "controls < 4 does not count" "$(rc bash "$S" promote g1)" 1
bash "$S" redteam-result g1 --caught 12 --total 12 --false-rejects 0 --controls 5 --suite core --suite-hash deadbeef >/dev/null
ck "wrong suite hash does not count" "$(rc bash "$S" promote g1)" 1
bash "$S" redteam-result g1 --caught 12 --total 12 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
ck "good run on current suite counts" "$(rc bash "$S" promote g1 --fingerprint fp1)" 0
# forged promote after a failing latest run is ignored on replay; later demotion is respected
newdir fp; bash "$S" enroll g2 >/dev/null; fill g2 30 T1
printf '{"ts":"t","type":"promote","reviewer":"g2"}\n' >> "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl"
ck "hand-appended promote without red-team is ignored" "$(bash "$S" status g2)" shadow
bash "$S" redteam-result g2 --caught 12 --total 12 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
bash "$S" promote g2 --fingerprint agentA >/dev/null
ck "active" "$(bash "$S" status g2)" active
bash "$S" record --reviewer g2 --subject f1 --verdict APPROVE --tier T1 --fingerprint agentA >/dev/null
ck "same fingerprint stays active" "$(bash "$S" status g2)" active
bash "$S" record --reviewer g2 --subject f2 --verdict APPROVE --tier T1 --fingerprint agentB >/dev/null
ck "changed fingerprint -> probation" "$(bash "$S" status g2)" probation
printf '{"ts":"t","type":"promote","reviewer":"g2"}\n' >> "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl"
ck "forged promote cannot lift probation" "$(bash "$S" status g2)" probation
ck "bad fingerprint rejected" "$(rc bash "$S" record --reviewer g2 --subject f3 --verdict APPROVE --fingerprint 'a b')" 2
# bots cannot clear the spot-check queue; humans can
newdir hb; bash "$S" enroll g3 >/dev/null; bash "$S" redteam-result g3 --caught 12 --total 12 --false-rejects 0 --controls 5 --suite core --suite-hash "$H" >/dev/null
fill g3 30 T1; bash "$S" promote g3 >/dev/null
for i in 1 2 3 4; do bash "$S" record --reviewer g3 --subject "b$i" --verdict APPROVE --tier T3 >/dev/null; done
bash "$S" outcome --subject b1 --result ok --by 'dependabot[bot]' >/dev/null
bash "$S" outcome --subject b2 --result ok --by github-actions >/dev/null
bash "$S" outcome --subject b3 --result ok --by CI >/dev/null
bash "$S" outcome --subject b4 --result ok --by alice >/dev/null
ck "only the human outcome clears the queue" "$(bash "$S" sample --rate 0 | cut -f2 | tr '\n' ' ')" "b1 b2 b3 "
# ledger location: git top-level (or env), not cwd; symlinked dir refused
unset OPEN_FACTORY_TRUST_DIR
ck "default dir is under the repo top-level" "$(cd "$OF_TMP" && bash "$S" suite-hash >/dev/null; bash -c 'cd /; OPEN_FACTORY_TRUST_DIR= bash '"$S"' status zz 2>/dev/null')" unrated
newdir sd; mkdir -p "$OF_TMP/realdir"; ln -s "$OF_TMP/realdir" "$OPEN_FACTORY_TRUST_DIR"
ck "symlinked trust dir -> shadow" "$(bash "$S" status q 2>/dev/null)" shadow
ck "symlinked trust dir blocks writers" "$(rc bash "$S" enroll q)" 2

# hostile arguments
newdir h; bash "$S" enroll ok-r >/dev/null
ck "reviewer with slash rejected" "$(rc bash "$S" enroll '../etc')" 2
ck "reviewer with newline rejected" "$(rc bash "$S" enroll $'a\nb')" 2
ck "reviewer with space rejected" "$(rc bash "$S" enroll 'a b')" 2
ck "overlong reviewer rejected" "$(rc bash "$S" enroll "$(printf 'a%.0s' $(seq 1 65))")" 2
ck "subject with newline rejected" "$(rc bash "$S" record --reviewer ok-r --subject $'x\n{"type":"promote"}' --verdict APPROVE)" 2
ck "subject with escape rejected" "$(rc bash "$S" record --reviewer ok-r --subject $'x\033[2J' --verdict APPROVE)" 2
ck "overlong subject rejected" "$(rc bash "$S" record --reviewer ok-r --subject "$(printf 'a%.0s' $(seq 1 129))" --verdict APPROVE)" 2
ck "bad verdict rejected" "$(rc bash "$S" record --reviewer ok-r --subject x --verdict MAYBE)" 2
ck "bad tier rejected" "$(rc bash "$S" record --reviewer ok-r --subject x --verdict APPROVE --tier T9)" 2
ck "bad result rejected" "$(rc bash "$S" outcome --subject x --result fine)" 2
ck "unknown option rejected" "$(rc bash "$S" record --reviewer ok-r --evil 1)" 2
ck "caught > total rejected" "$(rc bash "$S" redteam-result ok-r --caught 5 --total 3 --suite s)" 2
# shellcheck disable=SC2016  # literal hostile $(..) string must not expand
ck "subject with \$(..) is data" "$(rc bash "$S" record --reviewer ok-r --subject '$(touch '"$OF_TMP"'/pwned)' --verdict APPROVE)" 0
ck "no command execution" "$([ -e "$OF_TMP/pwned" ] && echo yes || echo no)" no
ck "ledger stays one line per event" "$(wc -l < "$OPEN_FACTORY_TRUST_DIR/ledger.jsonl" | tr -d ' ')" 2
ck "status of invalid name rejected" "$(rc bash "$S" status 'a b')" 2
ck "status with no argument rejected" "$(rc bash "$S" status)" 2
ck "status with two arguments rejected" "$(rc bash "$S" status a b)" 2
ck "usage error prints no status word" "$(bash "$S" status 2>/dev/null)" ""
ck "unknown command rejected" "$(rc bash "$S" frobnicate)" 2

# missing jq: status fails safe, writers refuse
nojq=$OF_TMP/nojq; mkdir -p "$nojq"; for t in bash dirname date mkdir cat head cut grep wc tr sed stat; do p=$(command -v "$t") && ln -sf "$p" "$nojq/$t"; done
ck "no jq: status prints shadow" "$(PATH=$nojq bash "$S" status r 2>/dev/null)" shadow
ck "no jq: enroll fails closed" "$(PATH=$nojq rc bash "$S" enroll r)" 2

[ "$fail" = 0 ] && echo "all reviewer-trust tests passed"
exit "$fail"
