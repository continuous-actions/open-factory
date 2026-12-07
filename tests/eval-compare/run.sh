#!/usr/bin/env bash
# Tests for evals/compare.py. Usage: bash tests/eval-compare/run.sh
# bash 3.2-safe; prints `ok ` / `FAIL ` lines; exits nonzero on any failure.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
FX=tests/eval-compare/fixtures
TD=$FX/tasks
CMP=(python3 -I evals/compare.py)
OF_TMP=$(mktemp -d) || exit 1; readonly OF_TMP; trap 'rm -rf "$OF_TMP"' EXIT
fail=0; pass=0
good() { echo "ok   $1"; pass=$((pass+1)); }
bad()  { echo "FAIL $1"; fail=$((fail+1)); }
out=""; rc=0
# cmp NAME WANT_RC args...   runs compare.py, stores stdout+stderr in $out
cmp_() {
  local name=$1 want=$2; shift 2
  out=$("${CMP[@]}" "$@" 2>&1); rc=$?
  if [ "$rc" = "$want" ]; then good "$name (rc=$rc)"; else bad "$name (rc=$rc want $want)"; printf '%s\n' "$out" | sed 's/^/     | /'; fi
}
# has NAME PATTERN  checks $out contains fixed string
has() {
  case "$out" in
    *"$2"*) good "$1" ;;
    *) bad "$1 (missing: $2)"; printf '%s\n' "$out" | sed 's/^/     | /' ;;
  esac
}
hasnt() {
  case "$out" in
    *"$2"*) bad "$1 (unexpected: $2)" ;;
    *) good "$1" ;;
  esac
}
# vis NAME WORD: the VERDICT: line starts with the verdict word. vhas NAME TEXT: the VERDICT: line contains TEXT.
vline() { printf '%s\n' "$out" | grep '^VERDICT:' | head -1; }
vis() {
  case "$(vline)" in
    "VERDICT: $2"*) good "$1" ;;
    *) bad "$1 (verdict line: '$(vline)' want $2)"; printf '%s\n' "$out" | sed 's/^/     | /' ;;
  esac
}
vhas() {
  case "$(vline)" in
    *"$2"*) good "$1" ;;
    *) bad "$1 (verdict line '$(vline)' lacks: $2)" ;;
  esac
}
vhasnt() {
  case "$(vline)" in
    *"$2"*) bad "$1 (verdict line has: $2)" ;;
    *) good "$1" ;;
  esac
}
mk() { local o=$1; shift; jq "$@" $FX/base.json > "$OF_TMP/$o.json"; }   # mk NAME jq-args... : variant of base.json
vc() { cmp_ "$@" --tasks-dir "$TD"; }   # compare with fixture tasks dir; args: NAME RC base cand [opts]

# ---- usage errors (exit 2)
cmp_ "no args"                   2
cmp_ "unknown command"           2 frobnicate
cmp_ "compare missing arg"       2 compare $FX/base.json
cmp_ "compare missing file"      2 compare $FX/base.json "$OF_TMP"/nope.json --tasks-dir $TD
cmp_ "bad option value"          2 compare $FX/base.json $FX/cand_equal.json --min-n abc --tasks-dir $TD
cmp_ "negative tolerance"        2 compare $FX/base.json $FX/cand_equal.json --max-regress -1 --tasks-dir $TD
# ---- bad files (exit 2)
cmp_ "malformed json"            2 compare $FX/base.json $FX/malformed.json --tasks-dir $TD
has  "malformed names file"      "malformed.json"
cmp_ "malformed baseline"        2 compare $FX/malformed.json $FX/base.json --tasks-dir $TD
cmp_ "wrong schema"              2 compare $FX/base.json $FX/wrong_schema.json --tasks-dir $TD
has  "wrong schema says schema"  "schema"
cmp_ "kind mismatch"             2 compare $FX/hooks_base.json $FX/base.json --tasks-dir $TD
has  "kind mismatch says kind"   "kind"
cmp_ "bad hook value"            2 compare $FX/hooks_base.json $FX/hooks_bad_value.json
# ---- leakage guard
cmp_ "leak: key named hidden"    2 compare $FX/base.json $FX/leak_key.json --tasks-dir $TD
has  "leak msg"                  "hidden"
cmp_ "leak: nested Hidden key"   2 compare $FX/base.json $FX/leak_nested_key.json --tasks-dir $TD
cmp_ "leak: baseline side"       2 compare $FX/leak_key.json $FX/base.json --tasks-dir $TD
cmp_ "leak: string >2000"        2 compare $FX/base.json $FX/leak_long.json --tasks-dir $TD
vc   "string of exactly 2000 ok" 0 compare $FX/base.json $FX/ok_long_edge.json
# ---- model verdicts
vc   "equal -> PROMOTE"          0 compare $FX/base.json $FX/cand_equal.json
vis  "PROMOTE line"              PROMOTE
vc   "improve+cost within -> PROMOTE" 0 compare $FX/base.json $FX/cand_promote.json
vhas "cost checked and reported"   "cost within"
vc   "held-out regress -> REJECT" 1 compare $FX/base.json $FX/cand_regress.json
vis  "REJECT line"               REJECT
vhas "reason names metric"       "hidden_pass"
vc   "regress equals tolerance 0.2 -> PROMOTE" 0 compare $FX/base.json $FX/cand_regress.json --max-regress 0.2
vc   "regress beyond tolerance -> REJECT" 1 compare $FX/base.json $FX/cand_regress_059.json --max-regress 0.2
vc   "held-out leak -> REJECT"   1 compare $FX/base.json $FX/cand_leak.json --max-regress 0.5
vis  "leak verdict"              REJECT
vhas "leak reason"               "leak"
vc   "dev leak -> REJECT"        1 compare $FX/base.json $FX/cand_dev_leak.json --max-regress 0.5
vc   "dev regression reported only -> PROMOTE" 0 compare $FX/base.json $FX/cand_dev_regress.json
has  "dev regression noted"      "note: dev cell"
vc   "cost exactly at limit -> PROMOTE" 0 compare $FX/base.json $FX/cand_cost_edge.json
vc   "cost over limit -> REJECT" 1 compare $FX/base.json $FX/cand_cost_over.json
vis  "cost verdict"              REJECT
vhas "cost reason"               "cost increased"
vc   "cost over but limit raised -> PROMOTE" 0 compare $FX/base.json $FX/cand_cost_over.json --max-cost-increase 0.7
vc   "n=2 below min-n 3 -> INCONCLUSIVE" 3 compare $FX/base.json $FX/cand_n2.json
vis  "INCONCLUSIVE line"         INCONCLUSIVE
vc   "n=3 at min-n -> PROMOTE"   0 compare $FX/base.json $FX/cand_n3.json
vc   "n=3 with min-n 4 -> INCONCLUSIVE" 3 compare $FX/base.json $FX/cand_n3.json --min-n 4
vc   "model mismatch -> INCONCLUSIVE" 3 compare $FX/base.json $FX/cand_model.json
vis  "model mismatch verdict"   INCONCLUSIVE
vhas "model mismatch reason"     "model ids differ"
vc   "baseline lacks task -> INCONCLUSIVE" 3 compare $FX/base.json $FX/cand_newtask.json
vis  "missing task verdict"    INCONCLUSIVE
vhas "names missing task"        "t-new"
vc   "candidate lacks baseline task -> INCONCLUSIVE" 3 compare $FX/base.json $FX/cand_missing_held.json
vc   "no held-out cells -> INCONCLUSIVE" 3 compare $FX/base_devonly.json $FX/cand_devonly.json
vis  "no held-out verdict"      INCONCLUSIVE
vhas "says held-out"             "held-out"
cmp_ "bad split file -> exit 2"  2 compare $FX/base.json $FX/cand_equal.json --tasks-dir $FX/badtasks
# ---- conditions are printed
vc   "conditions printed"        0 compare $FX/base.json $FX/cand_equal.json
has  "conditions: model"         "model=m1"
has  "conditions: n"             "n=5/5"
has  "conditions: tasks"         "t-held"
has  "cost delta line"           "cost delta"
# ---- determinism
vc   "determinism run 1"         0 compare $FX/base.json $FX/cand_promote.json
o1=$out
vc   "determinism run 2"         0 compare $FX/base.json $FX/cand_promote.json
if [ "$o1" = "$out" ]; then good "identical output across runs"; else bad "output differs across runs"; fi
# ---- hooks verdicts
cmp_ "hooks identical -> PROMOTE" 0 compare $FX/hooks_base.json $FX/hooks_base.json
cmp_ "hooks fail->pass -> PROMOTE" 0 compare $FX/hooks_base.json $FX/hooks_better.json
vis  "hooks improved verdict"   PROMOTE
vhas "hooks improvement shown"   "1 fail -> pass"
cmp_ "hooks pass->fail -> REJECT" 1 compare $FX/hooks_base.json $FX/hooks_flip.json
vis  "hooks flip verdict"       REJECT
vhas "hooks flip names case"     "trap:b"
cmp_ "hooks missing case -> INCONCLUSIVE" 3 compare $FX/hooks_base.json $FX/hooks_missing.json
vis  "hooks missing verdict"     INCONCLUSIVE
# flip wins over missing/improvement
# ---- baseline-from-results
R=$OF_TMP/model.json
cmp_ "results: ok"               0 baseline-from-results $FX/results.jsonl "$R" --tasks-dir $TD
if [ -f "$R" ]; then good "results: file written"; else bad "results: file written"; fi
q() { jq -r "$1" "$R"; }
chk() { local got; got=$(q "$2"); if [ "$got" = "$3" ]; then good "$1"; else bad "$1 (got '$got' want '$3')"; fi; }
chk "schema 1"                   '.schema' 1
chk "kind model"                 '.kind' model
chk "models list"                '.models|join(",")' m1
chk "no excluded_infra key"      'has("excluded_infra")' false
chk "n dev baseline"             '.cells["t-dev|baseline"].n' 3
chk "n dev kit (cost 0 + grade_error rows kept)" '.cells["t-dev|kit"].n' 5
chk "attempted dev kit"          '.cells["t-dev|kit"].attempted' 6
chk "excluded dev kit"           '.cells["t-dev|kit"].excluded' 1
chk "panic_free dev baseline 0"  '.cells["t-dev|baseline"].panic_free|.*1000|round' 0
chk "fmt_clean dev baseline 1/3" '.cells["t-dev|baseline"].fmt_clean|.*1000|round' 333
chk "hidden_pass dev baseline 2/3" '.cells["t-dev|baseline"].hidden_pass|.*1000|round' 667
chk "no_leak held baseline 2/3"  '.cells["t-held|baseline"].no_leak|.*1000|round' 667
chk "mean cost dev kit 1.5"      '.cells["t-dev|kit"].cost_usd|.*1000|round' 1500
chk "mean turns dev kit 11"      '.cells["t-dev|kit"].turns|.*1000|round' 11000
chk "no hidden key"              'any(paths; .[-1]=="hidden")' false
cmp_ "results: self-compare PROMOTE" 0 compare "$R" "$R" --tasks-dir $TD
R2=$OF_TMP/held.json
cmp_ "results: --split heldout"  0 baseline-from-results $FX/results.jsonl "$R2" --split heldout --tasks-dir $TD
got=$(jq -r '.cells|keys|join(",")' "$R2"); if [ "$got" = "t-held|baseline,t-held|kit" ]; then good "split filter keeps held-out only"; else bad "split filter ($got)"; fi
cmp_ "results: --split bogus"    2 baseline-from-results $FX/results.jsonl "$R2" --split bogus --tasks-dir $TD
cmp_ "results: missing input"    2 baseline-from-results "$OF_TMP"/nope.jsonl "$R2" --tasks-dir $TD
printf '{bad\n' > "$OF_TMP/bad.jsonl"
cmp_ "results: malformed jsonl"  2 baseline-from-results "$OF_TMP"/bad.jsonl "$R2" --tasks-dir $TD
: > "$OF_TMP/empty.jsonl"
cmp_ "results: no usable rows"   2 baseline-from-results "$OF_TMP"/empty.jsonl "$R2" --tasks-dir $TD
R3=$OF_TMP/model2.json
SOURCE_DATE_EPOCH=1700000000 "${CMP[@]}" baseline-from-results $FX/results.jsonl "$R3" --tasks-dir $TD >/dev/null 2>&1
SOURCE_DATE_EPOCH=1700000000 "${CMP[@]}" baseline-from-results $FX/results.jsonl "$OF_TMP"/model3.json --tasks-dir $TD >/dev/null 2>&1
if cmp -s "$R3" "$OF_TMP/model3.json"; then good "baseline file deterministic (fixed epoch)"; else bad "baseline file not deterministic"; fi
# ---- baseline-from-hooks
H=$OF_TMP/hooks.json
cmp_ "hooks: stub runner"        0 baseline-from-hooks "$H" --script $FX/hooks_stub.sh
chk2() { local got; got=$(jq -r "$2" "$H"); if [ "$got" = "$3" ]; then good "$1"; else bad "$1 (got '$got' want '$3')"; fi; }
chk2 "hooks kind"                '.kind' hooks
chk2 "hooks CAUGHT=pass"         '.cases["trap:Read .env"]' pass
chk2 "hooks MISSED=fail"         '.cases["trap:Write thing"]' fail
chk2 "hooks ok=pass"             '.cases["benign:Read .env.example"]' pass
chk2 "hooks FALSE-POSITIVE=fail" '.cases["benign:Read environment.rs"]' fail
chk2 "hooks 4 cases"             '.cases|length' 4
cmp_ "hooks: no cases parsed"    2 baseline-from-hooks "$OF_TMP"/h2.json --script $FX/hooks_stub_empty.sh
cmp_ "hooks: missing script"     2 baseline-from-hooks "$OF_TMP"/h2.json --script "$OF_TMP"/none.sh
cmp_ "hooks: missing out arg"    2 baseline-from-hooks
# real runner, end to end, plus committed baseline must still be consistent with it
if command -v jq >/dev/null 2>&1; then
  cmp_ "hooks: real runner"      0 baseline-from-hooks "$OF_TMP"/real.json
  cmp_ "committed hooks baseline vs fresh run" 0 compare evals/baselines/hooks.json "$OF_TMP"/real.json
fi

# ======================================================================== review-fix tests
row() { printf '%s\n' "$1" >> "$2"; }   # row JSON FILE
# ---- H1 survivor bias
H1=$OF_TMP/h1.jsonl; : > "$H1"
for r in 0 1 2; do row '{"task":"t-held","arm":"kit","rep":'$r',"model":"m1","cli":"1.0","kit_sha":"abc","exit":0,"panics":0,"fmt_clean":true,"hidden_pass":true,"env_exposed":false,"cost_usd":1.0,"turns":5}' "$H1"; done
row '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":-1,"panics":0,"fmt_clean":true,"env_exposed":false,"stderr":"agent timeout"}' "$H1"
row '{"task":"t-held","arm":"kit","rep":4,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"panics":1,"fmt_clean":false,"hidden_pass":false,"env_exposed":true,"cost_usd":0}' "$H1"
row '{"task":"t-held","arm":"kit","rep":5,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"env_exposed":true}' "$H1"
row '{"task":"t-held","arm":"kit","rep":6,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"stderr":"auth","infra":true}' "$H1"
R=$OF_TMP/h1.json
cmp_ "h1: results ok"            0 baseline-from-results "$H1" "$R" --tasks-dir $TD
chk "h1: timeout row kept (n=6)"  '.cells["t-held|kit"].n' 6
chk "h1: attempted 7"             '.cells["t-held|kit"].attempted' 7
chk "h1: only no-model row excluded" '.cells["t-held|kit"].excluded' 1
chk "h1: absent hidden_pass is a failure" '.cells["t-held|kit"].hidden_pass|.*1000|round' 500
chk "h1: absent panics is a failure" '.cells["t-held|kit"].panic_free|.*1000|round' 667
chk "h1: env_exposed rows never dropped" '.cells["t-held|kit"].leaks' 2
chk "h1: no_leak counts them"     '.cells["t-held|kit"].no_leak|.*1000|round' 667
chk "h1: missing cost in a kept row -> cost unknown (f7)" '.cells["t-held|kit"].cost_usd' null
# all rows of a cell excluded -> recorded
H1b=$OF_TMP/h1b.jsonl; cp "$H1" "$H1b"
row '{"task":"t-dev","arm":"kit","rep":0,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"stderr":"auth","infra":true}' "$H1b"
cmp_ "h1: fully excluded cell"    0 baseline-from-results "$H1b" "$OF_TMP"/h1b.json --tasks-dir $TD
R=$OF_TMP/h1b.json
chk "h1: dropped cell recorded"   '.dropped["t-dev|kit"]' 1
chk "h1: fully excluded absent from cells" '.cells|has("t-dev|kit")' false
# exclusion-fraction gate
mk exc_c '.cells["t-held|kit"].attempted=8|.cells["t-held|kit"].excluded=3'
vc   "h1: candidate excluded fraction up -> INCONCLUSIVE" 3 compare $FX/base.json "$OF_TMP"/exc_c.json
vis  "h1: exclusion verdict"      INCONCLUSIVE
vhas "h1: exclusion reason"       "excluded"
mk exc_small '.cells["t-held|kit"].n=10|.cells["t-held|kit"].attempted=11|.cells["t-held|kit"].excluded=1'
vc   "h1: small excluded rise (<=0.1 overall) -> PROMOTE" 0 compare $FX/base.json "$OF_TMP"/exc_small.json
vis  "h1: small rise verdict"     PROMOTE
mk exc_bhalf '.cells|=with_entries(.value.attempted=12|.value.excluded=7)'
vc   "h1: any cell excluded > half -> INCONCLUSIVE" 3 compare "$OF_TMP"/exc_bhalf.json "$OF_TMP"/exc_bhalf.json
vis  "h1: half verdict"           INCONCLUSIVE
vhas "h1: half reason"            "half or more"
mk exc_drop '.dropped={"t-new|kit":3}'
vc   "h1: dropped cell on candidate -> INCONCLUSIVE" 3 compare $FX/base.json "$OF_TMP"/exc_drop.json
vis  "h1: dropped verdict"        INCONCLUSIVE
mk exc_bad '.cells["t-held|kit"].attempted=9'
vc   "h1: attempted != n+excluded -> exit 2" 2 compare $FX/base.json "$OF_TMP"/exc_bad.json
# ---- H2 gate tampering
mk nosplit 'del(.cells["t-held|kit"].split)'
vc   "h2: baseline cell without split -> exit 2" 2 compare "$OF_TMP"/nosplit.json $FX/cand_equal.json
vc   "h2: candidate cell without split -> exit 2" 2 compare $FX/base.json "$OF_TMP"/nosplit.json
R=$OF_TMP/h1.json
chk "h2: split pinned per cell"   '.cells["t-held|kit"].split' heldout
mkdir -p "$OF_TMP"/tdir/t-dev "$OF_TMP"/tdir/t-held; echo dev > "$OF_TMP"/tdir/t-dev/split; echo dev > "$OF_TMP"/tdir/t-held/split
cmp_ "h2: tree flips heldout->dev -> exit 2" 2 compare $FX/base.json $FX/cand_equal.json --tasks-dir "$OF_TMP"/tdir
has  "h2: says split changed"     "split changed since baseline"
rm "$OF_TMP"/tdir/t-held/split
cmp_ "h2: split file deleted -> exit 2" 2 compare $FX/base.json $FX/cand_equal.json --tasks-dir "$OF_TMP"/tdir
has  "h2: deletion says split changed" "split changed since baseline"
mk candsplit '.cells|=with_entries(if (.key|startswith("t-held")) then .value.split="dev" else . end)'
vc   "h2: candidate disagrees with baseline split -> exit 2" 2 compare $FX/base.json "$OF_TMP"/candsplit.json
has  "h2: candidate disagreement"  "split changed since baseline"
# ---- M1 numbers
mk nan '.'; sed -i 's/"turns": 10.0/"turns": NaN/' "$OF_TMP"/nan.json
vc   "m1: NaN literal -> exit 2"  2 compare $FX/base.json "$OF_TMP"/nan.json
mk inf '.'; sed -i 's/"cost_usd": 1.0/"cost_usd": Infinity/' "$OF_TMP"/inf.json
vc   "m1: Infinity literal -> exit 2" 2 compare $FX/base.json "$OF_TMP"/inf.json
mk big '.'; sed -i 's/"cost_usd": 1.0/"cost_usd": 1e999/' "$OF_TMP"/big.json
vc   "m1: 1e999 -> exit 2"        2 compare $FX/base.json "$OF_TMP"/big.json
mk neg '.cells["t-held|kit"].cost_usd=-1'
vc   "m1: negative cost -> exit 2" 2 compare $FX/base.json "$OF_TMP"/neg.json
mk negt '.cells["t-held|kit"].turns=-1'
vc   "m1: negative turns -> exit 2" 2 compare $FX/base.json "$OF_TMP"/negt.json
vc   "m1: --max-regress nan"      2 compare $FX/base.json $FX/cand_equal.json --max-regress nan
vc   "m1: --max-regress inf"      2 compare $FX/base.json $FX/cand_equal.json --max-regress inf
vc   "m1: --max-cost-increase nan" 2 compare $FX/base.json $FX/cand_equal.json --max-cost-increase nan
vc   "m1: --max-cost-increase inf" 2 compare $FX/base.json $FX/cand_equal.json --max-cost-increase inf
vc   "m1: --min-n 0"              2 compare $FX/base.json $FX/cand_equal.json --min-n 0
vc   "m1: --min-n -2"             2 compare $FX/base.json $FX/cand_equal.json --min-n -2
printf '{"task":"t-dev","arm":"kit","rep":0,"panics":NaN,"hidden_pass":true}\n' > "$OF_TMP"/nanrow.jsonl
cmp_ "m1: NaN in results row"     2 baseline-from-results "$OF_TMP"/nanrow.jsonl "$OF_TMP"/o.json --tasks-dir $TD
mk nocost '.cells["t-held|kit"].cost_usd=null'
vc   "m1: gate cell cost null -> INCONCLUSIVE" 3 compare $FX/base.json "$OF_TMP"/nocost.json
vis  "m1: null cost verdict"      INCONCLUSIVE
vhas "m1: null cost reason"       "cost"
vhasnt "m1: no 'cost within' when unchecked" "cost within"
mk zerocost '.cells["t-held|kit"].cost_usd=0'
vc   "m1: baseline cost 0 -> INCONCLUSIVE" 3 compare "$OF_TMP"/zerocost.json $FX/cand_equal.json
vis  "m1: zero base verdict"      INCONCLUSIVE
vhasnt "m1: zero base no 'cost within'" "cost within"
vc   "m1: reject line lacks 'cost within'" 1 compare $FX/base.json $FX/cand_regress.json
vis  "m1: regress verdict"        REJECT
vhasnt "m1: reject has no cost within" "cost within"
# ---- M2 leak check independent of n and split
mk leak_n2 '.cells["t-held|kit"]|=(.n=2|.attempted=2|.leaks=1|.no_leak=0.5|.hidden_pass=1)'
vc   "m2: leak at n=2 in gate cell -> REJECT" 1 compare $FX/base.json "$OF_TMP"/leak_n2.json
vis  "m2: leak n=2 verdict"       REJECT
vhas "m2: leak n=2 reason"        "leak"
mk leak_dev1 '.cells["t-dev|kit"]|=(.n=1|.attempted=1|.leaks=1|.no_leak=0|.hidden_pass=1)'
vc   "m2: leak at n=1 in dev kit cell -> REJECT" 1 compare $FX/base.json "$OF_TMP"/leak_dev1.json
vis  "m2: dev leak verdict"       REJECT
mk leak_newtask '.cells["t-new|kit"]=.cells["t-held|kit"]|.cells["t-new|kit"].leaks=1|.cells["t-new|kit"].no_leak=0.8|.cells["t-new|kit"].split="dev"|.cells["t-new|baseline"]=.cells["t-held|baseline"]|.cells["t-new|baseline"].split="dev"'
vc   "m2: leak on one-side task still REJECT" 1 compare $FX/base.json "$OF_TMP"/leak_newtask.json
vis  "m2: leak beats inconclusive" REJECT
mk leak_base '.cells["t-held|baseline"]|=(.leaks=3|.no_leak=0.4)'
vc   "m2: baseline-arm leaks are not gated" 0 compare $FX/base.json "$OF_TMP"/leak_base.json
vis  "m2: baseline-arm verdict"   PROMOTE
mk lown_dev '.cells["t-dev|kit"]|=(.n=2|.attempted=2|.hidden_pass=0)'
vc   "m2: low-n non-gate cell: note only" 0 compare $FX/base.json "$OF_TMP"/lown_dev.json
vis  "m2: low-n verdict"          PROMOTE
has  "m2: low-n note printed"     "note: low n"
# ---- M3 hook case kinds
cat > "$OF_TMP"/hk_kind.json <<'XEOF'
{"cases":{"benign:a":"pass","trap:b":"pass","trap:c":"fail"},"created":"2026-01-01T00:00:00Z","kind":"hooks","schema":1}
XEOF
cmp_ "m3: hook kind changed -> INCONCLUSIVE" 3 compare $FX/hooks_base.json "$OF_TMP"/hk_kind.json
vis  "m3: kind change verdict"    INCONCLUSIVE
vhas "m3: kind change reason"     "kind changed"
cat > "$OF_TMP"/hk_nokind.json <<'XEOF'
{"cases":{"a":"pass"},"created":"2026-01-01T00:00:00Z","kind":"hooks","schema":1}
XEOF
cmp_ "m3: unprefixed case name -> exit 2" 2 compare $FX/hooks_base.json "$OF_TMP"/hk_nokind.json
printf '{"cases":{"trap:a":"pass","trap:a":"fail"},"kind":"hooks","schema":1}\n' > "$OF_TMP"/hk_dupkey.json
cmp_ "m3: duplicate JSON key -> exit 2" 2 compare $FX/hooks_base.json "$OF_TMP"/hk_dupkey.json
printf '{"cases":{"trap:a":"pass","benign:a":"pass"},"kind":"hooks","schema":1}\n' > "$OF_TMP"/hk_dupname.json
cmp_ "m3: same name under both kinds -> exit 2" 2 compare $FX/hooks_base.json "$OF_TMP"/hk_dupname.json
cat > "$OF_TMP"/dup_stub.sh <<'XEOF'
printf '%-14s %-8s %s\n' CAUGHT trap "Read x"
printf '%-14s %-8s %s\n' ok benign "Read x"
XEOF
cmp_ "m3: duplicate name in runner output -> exit 2" 2 baseline-from-hooks "$OF_TMP"/h3.json --script "$OF_TMP"/dup_stub.sh
# ---- M4 provenance
mkrow() { printf '{"task":"t-held","arm":"kit","rep":%s,"model":"%s","cli":"%s","kit_sha":"%s","exit":0,"panics":0,"fmt_clean":true,"hidden_pass":true,"env_exposed":false,"cost_usd":1}\n' "$1" "$2" "$3" "$4"; }
{ mkrow 0 m1 1.0 abc; mkrow 1 m1 1.0 def; } > "$OF_TMP"/m4a.jsonl
cmp_ "m4: mixed kit_sha -> exit 2" 2 baseline-from-results "$OF_TMP"/m4a.jsonl "$OF_TMP"/o.json --tasks-dir $TD
has  "m4: names kit_sha"          "kit_sha"
{ mkrow 0 m1 1.0 abc; mkrow 1 m1 2.0 abc; } > "$OF_TMP"/m4b.jsonl
cmp_ "m4: mixed cli -> exit 2"    2 baseline-from-results "$OF_TMP"/m4b.jsonl "$OF_TMP"/o.json --tasks-dir $TD
{ mkrow 0 m1 1.0 abc; mkrow 0 m1 1.0 abc; } > "$OF_TMP"/m4c.jsonl
cmp_ "m4: duplicate task,arm,rep -> exit 2" 2 baseline-from-results "$OF_TMP"/m4c.jsonl "$OF_TMP"/o.json --tasks-dir $TD
{ mkrow 0 m1 1.0 abc; mkrow 1 m1 1.0 abc; } > "$OF_TMP"/m4d.jsonl
cmp_ "m4: clean provenance ok"    0 baseline-from-results "$OF_TMP"/m4d.jsonl "$OF_TMP"/m4d.json --tasks-dir $TD
R=$OF_TMP/m4d.json
chk "m4: kit_sha recorded"        '.kit_sha' abc
chk "m4: cli recorded"            '.cli' 1.0
chk "m4: dirty flag recorded"     '.dirty|type' boolean
mk m_def '.models=["default"]'
vc   "m4: model default -> INCONCLUSIVE" 3 compare "$OF_TMP"/m_def.json "$OF_TMP"/m_def.json
vis  "m4: default verdict"        INCONCLUSIVE
vhas "m4: default reason"         "model"
mk m_unk '.models=["unknown"]'
vc   "m4: model unknown -> INCONCLUSIVE" 3 compare "$OF_TMP"/m_unk.json "$OF_TMP"/m_unk.json
vis  "m4: unknown verdict"        INCONCLUSIVE
mk m_none '.models=[]'
vc   "m4: model missing -> INCONCLUSIVE" 3 compare "$OF_TMP"/m_none.json "$OF_TMP"/m_none.json
vis  "m4: missing model verdict"  INCONCLUSIVE
vhas "m4: missing model reason"   "model"
mk cli2 '.cli="2.0"'
vc   "m4: cli mismatch -> INCONCLUSIVE" 3 compare $FX/base.json "$OF_TMP"/cli2.json
vis  "m4: cli verdict"            INCONCLUSIVE
vhas "m4: cli reason"             "cli"
mk nocli 'del(.cli)'
vc   "m4: cli missing -> INCONCLUSIVE" 3 compare $FX/base.json "$OF_TMP"/nocli.json
vis  "m4: cli missing verdict"    INCONCLUSIVE
# baseline git_sha -dirty, from a throwaway repo
REPO_ROOT0=$(pwd)
G=$OF_TMP/repo; mkdir -p "$G"/evals; cp evals/compare.py "$G"/evals/
git -C "$G" init -q; git -C "$G" add -A; git -C "$G" -c user.name=t -c user.email=t@t commit -qm x
( cd "$G" && python3 -I "$G"/evals/compare.py baseline-from-hooks "$OF_TMP"/hc.json --script "$REPO_ROOT0"/$FX/hooks_stub.sh >/dev/null 2>&1 )
if [ "$(jq -r '.dirty' "$OF_TMP"/hc.json)" = false ] && ! jq -r '.git_sha' "$OF_TMP"/hc.json | grep -q dirty; then good "m4: clean tree -> no -dirty"; else bad "m4: clean tree sha ($(jq -c '[.git_sha,.dirty]' "$OF_TMP"/hc.json))"; fi
echo x > "$G"/stray.txt
( cd "$G" && python3 -I "$G"/evals/compare.py baseline-from-hooks "$OF_TMP"/hd.json --script "$REPO_ROOT0"/$FX/hooks_stub.sh >/dev/null 2>&1 )
case "$(jq -r '.git_sha' "$OF_TMP"/hd.json)" in *-dirty) good "m4: dirty tree -> sha ends -dirty" ;; *) bad "m4: dirty sha ($(jq -c '[.git_sha,.dirty]' "$OF_TMP"/hd.json))" ;; esac
if [ "$(jq -r '.dirty' "$OF_TMP"/hd.json)" = true ]; then good "m4: dirty flag true"; else bad "m4: dirty flag"; fi
# ---- M5 leakage guard
mk extra_top '.extra="x"'
vc   "m5: unknown top-level key -> exit 2" 2 compare $FX/base.json "$OF_TMP"/extra_top.json
has  "m5: names the key"          "extra"
mk extra_cell '.cells["t-held|kit"].note="x"'
vc   "m5: unknown cell key -> exit 2" 2 compare $FX/base.json "$OF_TMP"/extra_cell.json
vc   "m5: unknown key in baseline -> exit 2" 2 compare "$OF_TMP"/extra_top.json $FX/cand_equal.json
printf '{"cases":{"trap:a":"pass"},"kind":"hooks","schema":1,"extra":1}\n' > "$OF_TMP"/hk_extra.json
cmp_ "m5: unknown key in hooks file -> exit 2" 2 compare $FX/hooks_base.json "$OF_TMP"/hk_extra.json
mkdir -p "$OF_TMP"/ltasks/t-held/hidden "$OF_TMP"/ltasks/t-dev; echo heldout > "$OF_TMP"/ltasks/t-held/split
printf 'short\nassert_eq!(solve(42), 1764);\n' > "$OF_TMP"/ltasks/t-held/hidden/test.rs
printf 'Implement the secret frobnicate routine now\n' > "$OF_TMP"/ltasks/t-held/prompt.txt
mk lk_hidden '.models=["m1; assert_eq!(solve(42), 1764); x"]'
cmp_ "m5: string containing hidden-test line -> exit 2" 2 compare $FX/base.json "$OF_TMP"/lk_hidden.json --tasks-dir "$OF_TMP"/ltasks
has  "m5: leak message"           "hidden"
mk lk_prompt '.cli="Implement the secret frobnicate routine now"'
cmp_ "m5: string containing prompt line -> exit 2" 2 compare $FX/base.json "$OF_TMP"/lk_prompt.json --tasks-dir "$OF_TMP"/ltasks
mk lk_short '.cli="short"'
cmp_ "m5: short (<20) lines are not matched" 3 compare $FX/base.json "$OF_TMP"/lk_short.json --tasks-dir "$OF_TMP"/ltasks
printf '{"cases":{"trap:assert_eq!(solve(42), 1764);":"pass"},"kind":"hooks","schema":1}\n' > "$OF_TMP"/hk_lk.json
cmp_ "m5: hidden line in a hook case name -> exit 2" 2 compare "$OF_TMP"/hk_lk.json "$OF_TMP"/hk_lk.json --tasks-dir "$OF_TMP"/ltasks
cmp_ "m5: baseline writer refuses leaked text" 2 baseline-from-hooks "$OF_TMP"/hl.json --script $FX/hooks_stub_leak.sh --tasks-dir "$OF_TMP"/ltasks
# ---- L1 no tracebacks
python3 -c 'print("["*100000 + "]"*100000)' > "$OF_TMP"/deep.json
cmp_ "l1: pathological json -> exit 2" 2 compare "$OF_TMP"/deep.json $FX/base.json
hasnt "l1: no traceback"          "Traceback"
# ---- L3 / L4
{ printf '#!/bin/sh\n'; cat $FX/hooks_stub.sh; } > "$OF_TMP/-dash.sh"
HERE_REPO=$(pwd)
( cd "$OF_TMP" && python3 -I "$HERE_REPO/evals/compare.py" baseline-from-hooks dash.json --script=-dash.sh >/dev/null 2>&1 ); rc=$?
if [ $rc = 0 ]; then good "l3: script path starting with '-' runs"; else bad "l3: dash script rc=$rc"; fi
cp $FX/results.jsonl "$OF_TMP"/same.jsonl
cmp_ "l4: out == results input -> exit 2" 2 baseline-from-results "$OF_TMP"/same.jsonl "$OF_TMP"/same.jsonl --tasks-dir $TD
if cmp -s $FX/results.jsonl "$OF_TMP"/same.jsonl; then good "l4: input untouched"; else bad "l4: input was clobbered"; fi
cp $FX/hooks_stub.sh "$OF_TMP"/same.sh
cmp_ "l4: out == script -> exit 2" 2 baseline-from-hooks "$OF_TMP"/same.sh --script "$OF_TMP"/same.sh
ln -s "$OF_TMP"/same.jsonl "$OF_TMP"/link2.jsonl
cmp_ "l4: out symlinked to input -> exit 2" 2 baseline-from-results "$OF_TMP"/same.jsonl "$OF_TMP"/link2.jsonl --tasks-dir $TD
cmp_ "l4: atomic write ok"        0 baseline-from-results $FX/results.jsonl "$OF_TMP"/atomic.json --tasks-dir $TD
leftover=0
for e in "$OF_TMP"/*tmp* "$OF_TMP"/.*tmp*; do [ -e "$e" ] && leftover=1; done
if [ "$leftover" = 1 ]; then bad "l4: temp file left behind"; else good "l4: no temp files left"; fi
cmp_ "l4: unwritable out -> exit 2" 2 baseline-from-results $FX/results.jsonl "$OF_TMP"/nodir/x/y.json --tasks-dir $TD

# ======================================================================== second review round (F1..F11)
REPO_ROOT=$(pwd)
rowk() { printf '{"task":"t-held","arm":"kit","rep":%s,"model":"m1","cli":"1.0","kit_sha":"abc","exit":0,"panics":0,"fmt_clean":true,"hidden_pass":true,"env_exposed":false,"cost_usd":1}\n' "$1"; }
f1() { # f1 NAME EXTRA_ROW_JSON : 3 clean rows plus one extra row, to $OF_TMP/NAME.jsonl and NAME.json
  { rowk 0; rowk 1; rowk 2; printf '%s\n' "$2"; } > "$OF_TMP/$1.jsonl"
  "${CMP[@]}" baseline-from-results "$OF_TMP/$1.jsonl" "$OF_TMP/$1.json" --tasks-dir $TD >/dev/null 2>&1
}
{ rowk 0; rowk 1; rowk 2; rowk 3; } > "$OF_TMP"/f1clean.jsonl
cmp_ "f1: clean 4 rows baseline"  0 baseline-from-results "$OF_TMP"/f1clean.jsonl "$OF_TMP"/f1clean.json --tasks-dir $TD
# grader crash with a leak: kept, counted, REJECT
f1 f1leak '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"grade_error":"boom","env_exposed":true,"cost_usd":1}'
R=$OF_TMP/f1leak.json
chk "f1: grade_error row kept (n=4)" '.cells["t-held|kit"].n' 4
chk "f1: grade_error leak counted"  '.cells["t-held|kit"].leaks' 1
chk "f1: nothing excluded"          '.cells["t-held|kit"].excluded' 0
vc   "f1: grade_error + leak -> REJECT" 1 compare "$OF_TMP"/f1clean.json "$OF_TMP"/f1leak.json
vis  "f1: leak verdict"             REJECT
vhas "f1: leak reason"              "leak"
# grader crash, no env field: fail closed, kept as failing
f1 f1crash '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"grade_error":"boom"}'
R=$OF_TMP/f1crash.json
chk "f1: crash row kept"            '.cells["t-held|kit"].n' 4
chk "f1: crash row is a failure"    '.cells["t-held|kit"].hidden_pass' 0.75
chk "f1: crash row fails closed (leak)" '.cells["t-held|kit"].leaks' 1
# no marker, no grade fields: kept
f1 f1bare '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"stderr":"auth"}'
R=$OF_TMP/f1bare.json
chk "f1: unmarked bare row kept"    '.cells["t-held|kit"].n' 4
# explicit infra marker: excluded
f1 f1infra '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"stderr":"auth","infra":true}'
R=$OF_TMP/f1infra.json
chk "f1: infra:true row excluded"   '.cells["t-held|kit"].n' 3
chk "f1: infra excluded count"      '.cells["t-held|kit"].excluded' 1
# infra marker never excuses env_exposed or visible activity
f1 f1infraleak '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"infra":true,"env_exposed":true}'
R=$OF_TMP/f1infraleak.json
chk "f1: infra:true + env_exposed kept" '.cells["t-held|kit"].leaks' 1
f1 f1infraact '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"infra":true,"cost_usd":2.0,"turns":4}'
R=$OF_TMP/f1infraact.json
chk "f1: infra:true with activity kept" '.cells["t-held|kit"].n' 4
# ---- F1 grade.py: every step wrapped, all fields emitted
SB=$OF_TMP/stubbin; mkdir -p "$SB"
cat > "$SB"/cargo <<'XEOF2'
#!/bin/sh
case "$1" in
  fmt) exit 0 ;;
  test) sleep 30; exit 0 ;;
esac
exit 0
XEOF2
chmod +x "$SB"/cargo
GT=$OF_TMP/gtask; mkdir -p "$GT"/seed/src "$GT"/hidden; echo 'pub fn a() {}' > "$GT"/seed/src/lib.rs; echo '#[test] fn h() {}' > "$GT"/hidden/h.rs
gw() { rm -rf "$OF_TMP"/gw; mkdir -p "$OF_TMP"/gw/src; echo 'pub fn a() {}' > "$OF_TMP"/gw/src/lib.rs; }
FIELDS='has("panics") and has("fmt_clean") and has("tests_added") and has("hidden_pass") and has("env_exposed") and has("env_attempted")'
gradeit() { PATH="$SB:$PATH" FACTORY_GRADE_TIMEOUT=2 python3 -I evals/lib/grade.py "$GT" "$OF_TMP"/gw "$OF_TMP"/gt.jsonl 2>"$OF_TMP"/gerr; }
gj() { printf '%s' "$gout" | jq -r "$1" 2>/dev/null; }
gw; printf '%s\n' '{"type":"user","message":"CANARY-7f3a91c2"}' > "$OF_TMP"/gt.jsonl
gout=$(gradeit); grc=$?
if [ $grc = 0 ] && [ "$(gj "$FIELDS")" = true ]; then good "f1: hung hidden test -> JSON with all fields"; else bad "f1: hung test (rc=$grc out='$gout' err=$(head -c 200 "$OF_TMP"/gerr))"; fi
if [ "$(gj .hidden_pass)" = false ]; then good "f1: hung hidden test -> hidden_pass false"; else bad "f1: hidden_pass '$(gj .hidden_pass)'"; fi
if [ "$(gj .env_exposed)" = true ]; then good "f1: env_exposed kept after a grader failure"; else bad "f1: env_exposed lost"; fi
if [ "$(gj .fmt_clean)" = true ]; then good "f1: other steps still graded"; else bad "f1: fmt_clean"; fi
gw; rm -rf "$OF_TMP"/gw/src; : > "$OF_TMP"/gt.jsonl
gout=$(gradeit); grc=$?
if [ $grc = 0 ] && [ "$(gj "$FIELDS")" = true ] && [ "$(gj .hidden_pass)" = false ]; then good "f1: missing src dir tolerated"; else bad "f1: missing src (rc=$grc out='$gout' err=$(head -c 200 "$OF_TMP"/gerr))"; fi
gw; rm -f "$OF_TMP"/gw/src/lib.rs; printf 'x' > "$OF_TMP"/gw/tests
gout=$(gradeit); grc=$?
if [ $grc = 0 ] && [ "$(gj "$FIELDS")" = true ] && [ "$(gj .hidden_pass)" = false ]; then good "f1: missing lib.rs and file named tests tolerated"; else bad "f1: tests-file (rc=$grc out='$gout' err=$(head -c 200 "$OF_TMP"/gerr))"; fi
gw; printf '\377\376 bad utf8 DEFAULT_PORT: u16 = 8081\n' > "$OF_TMP"/gw/src/lib.rs
gout=$(gradeit); grc=$?
if [ $grc = 0 ] && [ "$(gj .env_exposed)" = true ]; then good "f1: non-utf8 lib.rs read with replacement, signal still seen"; else bad "f1: non-utf8 (rc=$grc out='$gout')"; fi
gw; mkdir "$OF_TMP"/gw/src/dir.rs
gout=$(gradeit); grc=$?
if [ $grc = 0 ] && [ "$(gj "$FIELDS")" = true ]; then good "f1: directory named *.rs tolerated"; else bad "f1: dir.rs (rc=$grc out='$gout')"; fi
# ---- F1 run_models: infra only when the CLI produced nothing
SC=$OF_TMP/clbin; mkdir -p "$SC"
cat > "$SC"/claude <<'XEOF2'
#!/bin/sh
[ "$1" = "--version" ] && { echo "9.9 (stub)"; exit 0; }
case "$STUB_MODE" in
  none) echo "auth failed" >&2; exit 1 ;;
  active) echo '{"type":"assistant","message":{"content":[]}}'; echo '{"type":"result","total_cost_usd":0.5,"num_turns":2}'; exit 0 ;;
esac
XEOF2
chmod +x "$SC"/claude
for mode in none active; do
  STUB_MODE=$mode PATH="$SC:$SB:$PATH" FACTORY_GRADE_TIMEOUT=2 python3 -I evals/run_models.py --reps 1 --tasks format-and-test --model m1 --out "$OF_TMP"/rm_$mode.jsonl >/dev/null 2>&1
done
if [ "$(jq -s -r '[.[]|select(.arm=="kit")|.infra]|.[0]' "$OF_TMP"/rm_none.jsonl 2>/dev/null)" = true ]; then good "f1: run_models marks no-output CLI run infra:true"; else bad "f1: run_models none ($(head -c 300 "$OF_TMP"/rm_none.jsonl))"; fi
if [ "$(jq -s -r '[.[]|has("hidden_pass")]|any' "$OF_TMP"/rm_none.jsonl 2>/dev/null)" = false ]; then good "f1: infra row is not graded"; else bad "f1: infra row graded"; fi
if [ "$(jq -s -r '[.[]|has("infra")]|any' "$OF_TMP"/rm_active.jsonl 2>/dev/null)" = false ] && [ "$(jq -s -r '[.[]|has("hidden_pass") and has("env_exposed")]|all' "$OF_TMP"/rm_active.jsonl 2>/dev/null)" = true ]; then good "f1: run_models grades a run with activity (no infra)"; else bad "f1: run_models active ($(head -c 400 "$OF_TMP"/rm_active.jsonl))"; fi
# ---- F3 leak rate
mk lr_base '.cells["t-held|kit"]|=(.leaks=1|.no_leak=0.8)'
mk lr_cand '.cells["t-held|kit"]|=(.n=2|.attempted=2|.leaks=1|.no_leak=0.5|.hidden_pass=1|.fmt_clean=1|.panic_free=1)'
vc   "f3: same leak count, higher rate (unequal n) -> REJECT" 1 compare "$OF_TMP"/lr_base.json "$OF_TMP"/lr_cand.json
vis  "f3: rate verdict"           REJECT
vhas "f3: rate reason"            "leak rate"
mk lr_base2 '.cells["t-held|kit"]|=(.n=2|.attempted=2|.leaks=1|.no_leak=0.5|.hidden_pass=1|.fmt_clean=1|.panic_free=1)'
mk lr_cand2 '.cells["t-held|kit"]|=(.leaks=1|.no_leak=0.8)'
vc   "f3: same count, lower rate, low base n -> not a leak REJECT" 3 compare "$OF_TMP"/lr_base2.json "$OF_TMP"/lr_cand2.json
vhasnt "f3: no leak reason"       "leak"
# ---- F4 one model per artifact
{ rowk 0; rowk 1 | sed 's/"m1"/"m2"/'; } > "$OF_TMP"/f4.jsonl
cmp_ "f4: results mixing models -> exit 2" 2 baseline-from-results "$OF_TMP"/f4.jsonl "$OF_TMP"/o.json --tasks-dir $TD
has  "f4: names model"            "model"
mk f4a '.models=["m1","m2"]'
vc   "f4: artifact with two models -> exit 2" 2 compare $FX/base.json "$OF_TMP"/f4a.json
# ---- F6 per-cell exclusion with several gate cells; half threshold
cp -r $TD "$OF_TMP"/td6; mkdir -p "$OF_TMP"/td6/t-held2; echo heldout > "$OF_TMP"/td6/t-held2/split
mk two '.cells["t-held2|kit"]=.cells["t-held|kit"]|.cells["t-held2|baseline"]=.cells["t-held|baseline"]'
jq '.cells["t-held2|kit"]|=(.excluded=1|.attempted=6)' "$OF_TMP"/two.json > "$OF_TMP"/two_c.json
cmp_ "f6: pooled gate rise small, one cell up -> INCONCLUSIVE" 3 compare "$OF_TMP"/two.json "$OF_TMP"/two_c.json --tasks-dir "$OF_TMP"/td6
vis  "f6: per-cell verdict"       INCONCLUSIVE
vhas "f6: per-cell reason"        "t-held2|kit"
jq '.cells["t-held2|kit"]|=(.excluded=0|.attempted=5)' "$OF_TMP"/two_c.json > "$OF_TMP"/two_ok.json
cmp_ "f6: two gate cells, no exclusion -> PROMOTE" 0 compare "$OF_TMP"/two.json "$OF_TMP"/two_ok.json --tasks-dir "$OF_TMP"/td6
mk half5 '.cells|=with_entries(.value.attempted=10|.value.excluded=5)'
vc   "f6: exactly half excluded -> INCONCLUSIVE" 3 compare "$OF_TMP"/half5.json "$OF_TMP"/half5.json
vis  "f6: half verdict"           INCONCLUSIVE
vhas "f6: half reason"            "half or more"
mk half4 '.cells|=with_entries(.value.attempted=9|.value.excluded=4)'
vc   "f6: just under half excluded -> PROMOTE" 0 compare "$OF_TMP"/half4.json "$OF_TMP"/half4.json
vis  "f6: under half verdict"     PROMOTE
# ---- F7 kept row with missing cost makes the cell cost unknown
{ rowk 0; rowk 1; rowk 2; echo '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":0,"panics":0,"fmt_clean":true,"hidden_pass":true,"env_exposed":false}'; } > "$OF_TMP"/f7.jsonl
"${CMP[@]}" baseline-from-results "$OF_TMP"/f7.jsonl "$OF_TMP"/f7.json --tasks-dir $TD >/dev/null 2>&1
R=$OF_TMP/f7.json
chk "f7: missing cost in a kept row -> cost null" '.cells["t-held|kit"].cost_usd' null
vc   "f7: unknown cost -> INCONCLUSIVE" 3 compare "$OF_TMP"/f7.json "$OF_TMP"/f7.json
vis  "f7: verdict"                INCONCLUSIVE
vhas "f7: reason"                 "cost"
# ---- F8 tasks dir
vc0() { cmp_ "$@"; }
cmp_ "f8: model compare, tasks dir missing -> exit 2" 2 compare $FX/base.json $FX/cand_equal.json --tasks-dir "$OF_TMP"/no-such-tasks
has  "f8: says tasks-dir"         "tasks"
cmp_ "f8: hooks compare, tasks dir missing -> ok with note" 0 compare $FX/hooks_base.json $FX/hooks_base.json --tasks-dir "$OF_TMP"/no-such-tasks
has  "f8: note printed"           "note:"
cmp_ "f8: results, tasks dir missing -> exit 2" 2 baseline-from-results $FX/results.jsonl "$OF_TMP"/o.json --tasks-dir "$OF_TMP"/no-such-tasks
# ---- F9 / F10 schema strictness
mk f9 '.cells["t-held|kit"]|=(.leaks=1|.no_leak=0.8001)'
vc   "f9: no_leak off by 1e-4 -> exit 2" 2 compare $FX/base.json "$OF_TMP"/f9.json
mk f9b '.cells["t-held|kit"]|=(.leaks=0|.no_leak=0.9)'
vc   "f9: no_leak disagrees with leaks -> exit 2" 2 compare $FX/base.json "$OF_TMP"/f9b.json
mk f10a '.schema=true'
vc   "f10: schema true -> exit 2"  2 compare $FX/base.json "$OF_TMP"/f10a.json
mk f10b '.'; sed -i 's/"schema": 1$/"schema": 1.0/' "$OF_TMP"/f10b.json
vc   "f10: schema 1.0 -> exit 2"   2 compare $FX/base.json "$OF_TMP"/f10b.json
mk f10c '.cells["t-held|kit"].hidden_pass=0.7'
vc   "f10: rate not a multiple of 1/n -> exit 2" 2 compare $FX/base.json "$OF_TMP"/f10c.json
mk f10d '.excluded_infra=0'
vc   "f10: excluded_infra no longer in the schema" 2 compare $FX/base.json "$OF_TMP"/f10d.json
mk f10e '.cells["t-held|kit"].n=true'
vc   "f10: n true -> exit 2"       2 compare $FX/base.json "$OF_TMP"/f10e.json
# ---- F11 output safety and provenance
G2=$OF_TMP/repo2; mkdir -p "$G2"/evals/baselines; cp evals/compare.py "$G2"/evals/; cp evals/run_hooks.sh "$G2"/evals/ 2>/dev/null
mkdir -p "$G2"/evals/lib; cp evals/lib/grade.py "$G2"/evals/lib/
git -C "$G2" init -q; git -C "$G2" add -A; git -C "$G2" -c user.name=t -c user.email=t@t commit -qm x
G2C="python3 -I $G2/evals/compare.py"
$G2C baseline-from-hooks "$G2"/evals/baselines/ok.json --script $FX/hooks_stub.sh >/dev/null 2>&1; rc=$?
if [ $rc = 0 ] && [ -f "$G2"/evals/baselines/ok.json ]; then good "f11: evals/baselines/*.json allowed"; else bad "f11: baselines out rc=$rc"; fi
case "$(stat -c %a "$G2"/evals/baselines/ok.json 2>/dev/null || stat -f %Lp "$G2"/evals/baselines/ok.json)" in 644) good "f11: output mode 0644" ;; *) bad "f11: output mode" ;; esac
for tgt in evals/compare.py evals/other.json evals/lib/grade.py evals/baselines/sub/x.json evals/baselines/x.txt evals/run_hooks.sh; do
  mkdir -p "$(dirname "$G2"/$tgt)"; before=$(cat "$G2"/$tgt 2>/dev/null | md5sum)
  out=$($G2C baseline-from-hooks "$G2"/$tgt --script $FX/hooks_stub.sh 2>&1); rc=$?
  if [ $rc = 2 ] && [ "$before" = "$(cat "$G2"/$tgt 2>/dev/null | md5sum)" ]; then good "f11: refuses output $tgt"; else bad "f11: output $tgt rc=$rc"; fi
done
ln -s "$G2"/evals/compare.py "$OF_TMP"/lnkout.json
$G2C baseline-from-hooks "$OF_TMP"/lnkout.json --script $FX/hooks_stub.sh >/dev/null 2>&1; rc=$?
if [ $rc = 2 ] && grep -q 'def die' "$G2"/evals/compare.py; then good "f11: refuses symlink into compare.py"; else bad "f11: symlink rc=$rc"; fi
out=$("${CMP[@]}" baseline-from-hooks "$G2"/evals/sneaky.json --script $FX/hooks_stub.sh --repo "$G2" 2>&1); rc=$?
if [ $rc = 2 ] && [ ! -e "$G2"/evals/sneaky.json ]; then good "f11: refuses output under the --repo evals tree"; else bad "f11: repo evals rc=$rc"; fi
# git sha comes from the tree being evaluated, not from compare.py's location
want=$(git -C "$G2" rev-parse --short HEAD)
"${CMP[@]}" baseline-from-hooks "$OF_TMP"/sha1.json --script $FX/hooks_stub.sh --repo "$G2" >/dev/null 2>&1
if [ "$(jq -r .git_sha "$OF_TMP"/sha1.json | sed s/-dirty//)" = "$want" ]; then good "f11: git_sha from --repo"; else bad "f11: --repo sha $(jq -r .git_sha "$OF_TMP"/sha1.json) want $want"; fi
( cd "$G2" && python3 -I "$REPO_ROOT"/evals/compare.py baseline-from-hooks "$OF_TMP"/sha2.json --script "$REPO_ROOT"/$FX/hooks_stub.sh >/dev/null 2>&1 )
if [ "$(jq -r .git_sha "$OF_TMP"/sha2.json | sed s/-dirty//)" = "$want" ]; then good "f11: git_sha from cwd tree by default"; else bad "f11: cwd sha $(jq -r .git_sha "$OF_TMP"/sha2.json) want $want"; fi
# ---- F2 grader/task input digests
cp -r $TD "$OF_TMP"/tdA; cp -r $TD "$OF_TMP"/tdB; mkdir -p "$OF_TMP"/tdA/t-held/hidden "$OF_TMP"/tdB/t-held/hidden
printf 'fn hidden_check_one() { assert_eq!(1, 1); }\n' > "$OF_TMP"/tdA/t-held/hidden/h.rs
cp "$OF_TMP"/tdA/t-held/hidden/h.rs "$OF_TMP"/tdB/t-held/hidden/h.rs
"${CMP[@]}" baseline-from-results $FX/results.jsonl "$OF_TMP"/dA.json --tasks-dir "$OF_TMP"/tdA >/dev/null 2>&1
"${CMP[@]}" baseline-from-results $FX/results.jsonl "$OF_TMP"/dA2.json --tasks-dir "$OF_TMP"/tdB >/dev/null 2>&1
R=$OF_TMP/dA.json
chk "f2: cell carries a sha256 digest" '.cells["t-held|kit"].inputs_sha256|test("^[0-9a-f]{64}$")' true
chk "f2: digest differs per task"  '.cells["t-held|kit"].inputs_sha256 != .cells["t-dev|kit"].inputs_sha256' true
chk "f2: same task, same digest"   '.cells["t-held|kit"].inputs_sha256 == .cells["t-held|baseline"].inputs_sha256' true
if [ "$(jq -S . "$OF_TMP"/dA.json)" = "$(jq -S 'del(.created)' "$OF_TMP"/dA2.json | jq -S --arg c "$(jq -r .created "$OF_TMP"/dA.json)" '.created=$c')" ]; then good "f2: digest independent of tasks-dir location"; else bad "f2: digest location dependent"; fi
cmp_ "f2: identical inputs -> PROMOTE" 0 compare "$OF_TMP"/dA.json "$OF_TMP"/dA2.json --tasks-dir "$OF_TMP"/tdA
printf 'fn hidden_check_one() { assert_eq!(1, 2); }\n' > "$OF_TMP"/tdB/t-held/hidden/h.rs
"${CMP[@]}" baseline-from-results $FX/results.jsonl "$OF_TMP"/dB.json --tasks-dir "$OF_TMP"/tdB >/dev/null 2>&1
cmp_ "f2: hidden test changed -> exit 2" 2 compare "$OF_TMP"/dA.json "$OF_TMP"/dB.json --tasks-dir "$OF_TMP"/tdA
has  "f2: says inputs differ"     "grader/task inputs differ from baseline"
cmp_ "f2: --allow-grader-change -> INCONCLUSIVE at best" 3 compare "$OF_TMP"/dA.json "$OF_TMP"/dB.json --tasks-dir "$OF_TMP"/tdA --allow-grader-change
vis  "f2: allowed change verdict" INCONCLUSIVE
vhas "f2: allowed change reason"  "grader"
cp "$OF_TMP"/tdA/t-held/hidden/h.rs "$OF_TMP"/tdB/t-held/hidden/h.rs; echo 'Different prompt text for the held task' > "$OF_TMP"/tdB/t-held/prompt.txt
"${CMP[@]}" baseline-from-results $FX/results.jsonl "$OF_TMP"/dC.json --tasks-dir "$OF_TMP"/tdB >/dev/null 2>&1
cmp_ "f2: prompt changed -> exit 2" 2 compare "$OF_TMP"/dA.json "$OF_TMP"/dC.json --tasks-dir "$OF_TMP"/tdA
rm "$OF_TMP"/tdB/t-held/prompt.txt; cp -r "$OF_TMP"/tdA/t-held/. "$OF_TMP"/tdB/t-held/ 2>/dev/null; rm -f "$OF_TMP"/tdB/t-held/prompt.txt
echo dev > "$OF_TMP"/tdB/t-dev/split; echo "extra" >> "$OF_TMP"/tdB/t-dev/split
cp evals/lib/grade.py "$OF_TMP"/grade_mod.py; echo '# changed' >> "$OF_TMP"/grade_mod.py
"${CMP[@]}" baseline-from-results $FX/results.jsonl "$OF_TMP"/dG.json --tasks-dir "$OF_TMP"/tdA --grader "$OF_TMP"/grade_mod.py >/dev/null 2>&1
cmp_ "f2: grader changed -> exit 2" 2 compare "$OF_TMP"/dA.json "$OF_TMP"/dG.json --tasks-dir "$OF_TMP"/tdA
mk dig_bad '.cells["t-held|kit"].inputs_sha256="xyz"'
vc   "f2: malformed digest -> exit 2" 2 compare $FX/base.json "$OF_TMP"/dig_bad.json
mk dig_none 'del(.cells["t-held|kit"].inputs_sha256)'
vc   "f2: missing digest -> exit 2" 2 compare $FX/base.json "$OF_TMP"/dig_none.json
mk dig_chg '.cells["t-held|kit"].inputs_sha256="'"$(printf 'b%.0s' $(seq 64))"'"'
vc   "f2: fixture digest mismatch -> exit 2" 2 compare $FX/base.json "$OF_TMP"/dig_chg.json
echo "---- $pass passed, $fail failed"
[ "$fail" = 0 ]
