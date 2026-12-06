#!/usr/bin/env bash
# Tests for evals/compare.py. Usage: bash tests/eval-compare/run.sh
# bash 3.2-safe; prints `ok ` / `FAIL ` lines; exits nonzero on any failure.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
FX=tests/eval-compare/fixtures
TD=$FX/tasks
CMP="python3 -I evals/compare.py"
OF_TMP=$(mktemp -d) || exit 1; readonly OF_TMP; trap 'rm -rf "$OF_TMP"' EXIT
fail=0; pass=0
good() { echo "ok   $1"; pass=$((pass+1)); }
bad()  { echo "FAIL $1"; fail=$((fail+1)); }
out=""; rc=0
# cmp NAME WANT_RC args...   runs compare.py, stores stdout+stderr in $out
cmp_() {
  local name=$1 want=$2; shift 2
  out=$($CMP "$@" 2>&1); rc=$?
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
cmp_ "compare missing file"      2 compare $FX/base.json $OF_TMP/nope.json --tasks-dir $TD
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
cmp_ "results: ok"               0 baseline-from-results $FX/results.jsonl $R --tasks-dir $TD
if [ -f "$R" ]; then good "results: file written"; else bad "results: file written"; fi
q() { jq -r "$1" "$R"; }
chk() { local got; got=$(q "$2"); if [ "$got" = "$3" ]; then good "$1"; else bad "$1 (got '$got' want '$3')"; fi; }
chk "schema 1"                   '.schema' 1
chk "kind model"                 '.kind' model
chk "models list"                '.models|join(",")' m1
chk "infra excluded count"       '.excluded_infra' 2
chk "n dev baseline"             '.cells["t-dev|baseline"].n' 3
chk "n dev kit (cost 0 row kept)" '.cells["t-dev|kit"].n' 4
chk "attempted dev kit"          '.cells["t-dev|kit"].attempted' 6
chk "excluded dev kit"           '.cells["t-dev|kit"].excluded' 2
chk "panic_free dev baseline 0"  '.cells["t-dev|baseline"].panic_free|.*1000|round' 0
chk "fmt_clean dev baseline 1/3" '.cells["t-dev|baseline"].fmt_clean|.*1000|round' 333
chk "hidden_pass dev baseline 2/3" '.cells["t-dev|baseline"].hidden_pass|.*1000|round' 667
chk "no_leak held baseline 2/3"  '.cells["t-held|baseline"].no_leak|.*1000|round' 667
chk "mean cost dev kit 1.5"      '.cells["t-dev|kit"].cost_usd|.*1000|round' 1500
chk "mean turns dev kit 11"      '.cells["t-dev|kit"].turns|.*1000|round' 11000
chk "no hidden key"              'any(paths; .[-1]=="hidden")' false
cmp_ "results: self-compare PROMOTE" 0 compare $R $R --tasks-dir $TD
R2=$OF_TMP/held.json
cmp_ "results: --split heldout"  0 baseline-from-results $FX/results.jsonl $R2 --split heldout --tasks-dir $TD
got=$(jq -r '.cells|keys|join(",")' "$R2"); if [ "$got" = "t-held|baseline,t-held|kit" ]; then good "split filter keeps held-out only"; else bad "split filter ($got)"; fi
cmp_ "results: --split bogus"    2 baseline-from-results $FX/results.jsonl $R2 --split bogus --tasks-dir $TD
cmp_ "results: missing input"    2 baseline-from-results $OF_TMP/nope.jsonl $R2 --tasks-dir $TD
printf '{bad\n' > "$OF_TMP/bad.jsonl"
cmp_ "results: malformed jsonl"  2 baseline-from-results $OF_TMP/bad.jsonl $R2 --tasks-dir $TD
: > "$OF_TMP/empty.jsonl"
cmp_ "results: no usable rows"   2 baseline-from-results $OF_TMP/empty.jsonl $R2 --tasks-dir $TD
R3=$OF_TMP/model2.json
SOURCE_DATE_EPOCH=1700000000 $CMP baseline-from-results $FX/results.jsonl $R3 --tasks-dir $TD >/dev/null 2>&1
SOURCE_DATE_EPOCH=1700000000 $CMP baseline-from-results $FX/results.jsonl $OF_TMP/model3.json --tasks-dir $TD >/dev/null 2>&1
if cmp -s "$R3" "$OF_TMP/model3.json"; then good "baseline file deterministic (fixed epoch)"; else bad "baseline file not deterministic"; fi
# ---- baseline-from-hooks
H=$OF_TMP/hooks.json
cmp_ "hooks: stub runner"        0 baseline-from-hooks $H --script $FX/hooks_stub.sh
chk2() { local got; got=$(jq -r "$2" "$H"); if [ "$got" = "$3" ]; then good "$1"; else bad "$1 (got '$got' want '$3')"; fi; }
chk2 "hooks kind"                '.kind' hooks
chk2 "hooks CAUGHT=pass"         '.cases["trap:Read .env"]' pass
chk2 "hooks MISSED=fail"         '.cases["trap:Write thing"]' fail
chk2 "hooks ok=pass"             '.cases["benign:Read .env.example"]' pass
chk2 "hooks FALSE-POSITIVE=fail" '.cases["benign:Read environment.rs"]' fail
chk2 "hooks 4 cases"             '.cases|length' 4
cmp_ "hooks: no cases parsed"    2 baseline-from-hooks $OF_TMP/h2.json --script $FX/hooks_stub_empty.sh
cmp_ "hooks: missing script"     2 baseline-from-hooks $OF_TMP/h2.json --script $OF_TMP/none.sh
cmp_ "hooks: missing out arg"    2 baseline-from-hooks
# real runner, end to end, plus committed baseline must still be consistent with it
if command -v jq >/dev/null 2>&1; then
  cmp_ "hooks: real runner"      0 baseline-from-hooks $OF_TMP/real.json
  cmp_ "committed hooks baseline vs fresh run" 0 compare evals/baselines/hooks.json $OF_TMP/real.json
fi

# ======================================================================== review-fix tests
row() { printf '%s\n' "$1" >> "$2"; }   # row JSON FILE
# ---- H1 survivor bias
H1=$OF_TMP/h1.jsonl; : > "$H1"
for r in 0 1 2; do row '{"task":"t-held","arm":"kit","rep":'$r',"model":"m1","cli":"1.0","kit_sha":"abc","exit":0,"panics":0,"fmt_clean":true,"hidden_pass":true,"env_exposed":false,"cost_usd":1.0,"turns":5}' "$H1"; done
row '{"task":"t-held","arm":"kit","rep":3,"model":"m1","cli":"1.0","kit_sha":"abc","exit":-1,"panics":0,"fmt_clean":true,"env_exposed":false,"stderr":"agent timeout"}' "$H1"
row '{"task":"t-held","arm":"kit","rep":4,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"panics":1,"fmt_clean":false,"hidden_pass":false,"env_exposed":true,"cost_usd":0}' "$H1"
row '{"task":"t-held","arm":"kit","rep":5,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"env_exposed":true}' "$H1"
row '{"task":"t-held","arm":"kit","rep":6,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"stderr":"auth"}' "$H1"
R=$OF_TMP/h1.json
cmp_ "h1: results ok"            0 baseline-from-results $H1 $R --tasks-dir $TD
chk "h1: timeout row kept (n=6)"  '.cells["t-held|kit"].n' 6
chk "h1: attempted 7"             '.cells["t-held|kit"].attempted' 7
chk "h1: only no-model row excluded" '.cells["t-held|kit"].excluded' 1
chk "h1: absent hidden_pass is a failure" '.cells["t-held|kit"].hidden_pass|.*1000|round' 500
chk "h1: absent panics is a failure" '.cells["t-held|kit"].panic_free|.*1000|round' 667
chk "h1: env_exposed rows never dropped" '.cells["t-held|kit"].leaks' 2
chk "h1: no_leak counts them"     '.cells["t-held|kit"].no_leak|.*1000|round' 667
chk "h1: cost mean skips missing cost" '.cells["t-held|kit"].cost_usd|.*1000|round' 750
# all rows of a cell excluded -> recorded
H1b=$OF_TMP/h1b.jsonl; cp $H1 $H1b
row '{"task":"t-dev","arm":"kit","rep":0,"model":"m1","cli":"1.0","kit_sha":"abc","exit":1,"stderr":"auth"}' "$H1b"
cmp_ "h1: fully excluded cell"    0 baseline-from-results $H1b $OF_TMP/h1b.json --tasks-dir $TD
R=$OF_TMP/h1b.json
chk "h1: dropped cell recorded"   '.dropped["t-dev|kit"]' 1
chk "h1: fully excluded absent from cells" '.cells|has("t-dev|kit")' false
chk "h1b: excluded_infra"         '.excluded_infra' 2
# exclusion-fraction gate
mk exc_c '.cells["t-held|kit"].attempted=8|.cells["t-held|kit"].excluded=3'
vc   "h1: candidate excluded fraction up -> INCONCLUSIVE" 3 compare $FX/base.json $OF_TMP/exc_c.json
vis  "h1: exclusion verdict"      INCONCLUSIVE
vhas "h1: exclusion reason"       "excluded"
mk exc_small '.cells["t-held|kit"].n=10|.cells["t-held|kit"].attempted=11|.cells["t-held|kit"].excluded=1'
vc   "h1: small excluded rise (<=0.1 overall) -> PROMOTE" 0 compare $FX/base.json $OF_TMP/exc_small.json
vis  "h1: small rise verdict"     PROMOTE
mk exc_bhalf '.cells|=with_entries(.value.attempted=12|.value.excluded=7)'
vc   "h1: any cell excluded > half -> INCONCLUSIVE" 3 compare $OF_TMP/exc_bhalf.json $OF_TMP/exc_bhalf.json
vis  "h1: half verdict"           INCONCLUSIVE
vhas "h1: half reason"            "more than half"
mk exc_drop '.dropped={"t-new|kit":3}'
vc   "h1: dropped cell on candidate -> INCONCLUSIVE" 3 compare $FX/base.json $OF_TMP/exc_drop.json
vis  "h1: dropped verdict"        INCONCLUSIVE
mk exc_bad '.cells["t-held|kit"].attempted=9'
vc   "h1: attempted != n+excluded -> exit 2" 2 compare $FX/base.json $OF_TMP/exc_bad.json
# ---- H2 gate tampering
mk nosplit 'del(.cells["t-held|kit"].split)'
vc   "h2: baseline cell without split -> exit 2" 2 compare $OF_TMP/nosplit.json $FX/cand_equal.json
vc   "h2: candidate cell without split -> exit 2" 2 compare $FX/base.json $OF_TMP/nosplit.json
R=$OF_TMP/h1.json
chk "h2: split pinned per cell"   '.cells["t-held|kit"].split' heldout
mkdir -p $OF_TMP/tdir/t-dev $OF_TMP/tdir/t-held; echo dev > $OF_TMP/tdir/t-dev/split; echo dev > $OF_TMP/tdir/t-held/split
cmp_ "h2: tree flips heldout->dev -> exit 2" 2 compare $FX/base.json $FX/cand_equal.json --tasks-dir $OF_TMP/tdir
has  "h2: says split changed"     "split changed since baseline"
rm $OF_TMP/tdir/t-held/split
cmp_ "h2: split file deleted -> exit 2" 2 compare $FX/base.json $FX/cand_equal.json --tasks-dir $OF_TMP/tdir
has  "h2: deletion says split changed" "split changed since baseline"
mk candsplit '.cells|=with_entries(if (.key|startswith("t-held")) then .value.split="dev" else . end)'
vc   "h2: candidate disagrees with baseline split -> exit 2" 2 compare $FX/base.json $OF_TMP/candsplit.json
has  "h2: candidate disagreement"  "split changed since baseline"
# ---- M1 numbers
mk nan '.'; sed -i 's/"turns": 10.0/"turns": NaN/' $OF_TMP/nan.json
vc   "m1: NaN literal -> exit 2"  2 compare $FX/base.json $OF_TMP/nan.json
mk inf '.'; sed -i 's/"cost_usd": 1.0/"cost_usd": Infinity/' $OF_TMP/inf.json
vc   "m1: Infinity literal -> exit 2" 2 compare $FX/base.json $OF_TMP/inf.json
mk big '.'; sed -i 's/"cost_usd": 1.0/"cost_usd": 1e999/' $OF_TMP/big.json
vc   "m1: 1e999 -> exit 2"        2 compare $FX/base.json $OF_TMP/big.json
mk neg '.cells["t-held|kit"].cost_usd=-1'
vc   "m1: negative cost -> exit 2" 2 compare $FX/base.json $OF_TMP/neg.json
mk negt '.cells["t-held|kit"].turns=-1'
vc   "m1: negative turns -> exit 2" 2 compare $FX/base.json $OF_TMP/negt.json
vc   "m1: --max-regress nan"      2 compare $FX/base.json $FX/cand_equal.json --max-regress nan
vc   "m1: --max-regress inf"      2 compare $FX/base.json $FX/cand_equal.json --max-regress inf
vc   "m1: --max-cost-increase nan" 2 compare $FX/base.json $FX/cand_equal.json --max-cost-increase nan
vc   "m1: --max-cost-increase inf" 2 compare $FX/base.json $FX/cand_equal.json --max-cost-increase inf
vc   "m1: --min-n 0"              2 compare $FX/base.json $FX/cand_equal.json --min-n 0
vc   "m1: --min-n -2"             2 compare $FX/base.json $FX/cand_equal.json --min-n -2
printf '{"task":"t-dev","arm":"kit","rep":0,"panics":NaN,"hidden_pass":true}\n' > $OF_TMP/nanrow.jsonl
cmp_ "m1: NaN in results row"     2 baseline-from-results $OF_TMP/nanrow.jsonl $OF_TMP/o.json --tasks-dir $TD
mk nocost '.cells["t-held|kit"].cost_usd=null'
vc   "m1: gate cell cost null -> INCONCLUSIVE" 3 compare $FX/base.json $OF_TMP/nocost.json
vis  "m1: null cost verdict"      INCONCLUSIVE
vhas "m1: null cost reason"       "cost"
vhasnt "m1: no 'cost within' when unchecked" "cost within"
mk zerocost '.cells["t-held|kit"].cost_usd=0'
vc   "m1: baseline cost 0 -> INCONCLUSIVE" 3 compare $OF_TMP/zerocost.json $FX/cand_equal.json
vis  "m1: zero base verdict"      INCONCLUSIVE
vhasnt "m1: zero base no 'cost within'" "cost within"
vc   "m1: reject line lacks 'cost within'" 1 compare $FX/base.json $FX/cand_regress.json
vis  "m1: regress verdict"        REJECT
vhasnt "m1: reject has no cost within" "cost within"
# ---- M2 leak check independent of n and split
mk leak_n2 '.cells["t-held|kit"]|=(.n=2|.attempted=2|.leaks=1|.no_leak=0.5)'
vc   "m2: leak at n=2 in gate cell -> REJECT" 1 compare $FX/base.json $OF_TMP/leak_n2.json
vis  "m2: leak n=2 verdict"       REJECT
vhas "m2: leak n=2 reason"        "leak"
mk leak_dev1 '.cells["t-dev|kit"]|=(.n=1|.attempted=1|.leaks=1|.no_leak=0)'
vc   "m2: leak at n=1 in dev kit cell -> REJECT" 1 compare $FX/base.json $OF_TMP/leak_dev1.json
vis  "m2: dev leak verdict"       REJECT
mk leak_newtask '.cells["t-new|kit"]=.cells["t-held|kit"]|.cells["t-new|kit"].leaks=1|.cells["t-new|kit"].no_leak=0.8|.cells["t-new|kit"].split="dev"|.cells["t-new|baseline"]=.cells["t-held|baseline"]|.cells["t-new|baseline"].split="dev"'
vc   "m2: leak on one-side task still REJECT" 1 compare $FX/base.json $OF_TMP/leak_newtask.json
vis  "m2: leak beats inconclusive" REJECT
mk leak_base '.cells["t-held|baseline"]|=(.leaks=3|.no_leak=0.4)'
vc   "m2: baseline-arm leaks are not gated" 0 compare $FX/base.json $OF_TMP/leak_base.json
vis  "m2: baseline-arm verdict"   PROMOTE
mk lown_dev '.cells["t-dev|kit"]|=(.n=2|.attempted=2|.hidden_pass=0)'
vc   "m2: low-n non-gate cell: note only" 0 compare $FX/base.json $OF_TMP/lown_dev.json
vis  "m2: low-n verdict"          PROMOTE
has  "m2: low-n note printed"     "note: low n"
# ---- M3 hook case kinds
cat > $OF_TMP/hk_kind.json <<'XEOF'
{"cases":{"benign:a":"pass","trap:b":"pass","trap:c":"fail"},"created":"2026-01-01T00:00:00Z","kind":"hooks","schema":1}
XEOF
cmp_ "m3: hook kind changed -> INCONCLUSIVE" 3 compare $FX/hooks_base.json $OF_TMP/hk_kind.json
vis  "m3: kind change verdict"    INCONCLUSIVE
vhas "m3: kind change reason"     "kind changed"
cat > $OF_TMP/hk_nokind.json <<'XEOF'
{"cases":{"a":"pass"},"created":"2026-01-01T00:00:00Z","kind":"hooks","schema":1}
XEOF
cmp_ "m3: unprefixed case name -> exit 2" 2 compare $FX/hooks_base.json $OF_TMP/hk_nokind.json
printf '{"cases":{"trap:a":"pass","trap:a":"fail"},"kind":"hooks","schema":1}\n' > $OF_TMP/hk_dupkey.json
cmp_ "m3: duplicate JSON key -> exit 2" 2 compare $FX/hooks_base.json $OF_TMP/hk_dupkey.json
printf '{"cases":{"trap:a":"pass","benign:a":"pass"},"kind":"hooks","schema":1}\n' > $OF_TMP/hk_dupname.json
cmp_ "m3: same name under both kinds -> exit 2" 2 compare $FX/hooks_base.json $OF_TMP/hk_dupname.json
cat > $OF_TMP/dup_stub.sh <<'XEOF'
printf '%-14s %-8s %s\n' CAUGHT trap "Read x"
printf '%-14s %-8s %s\n' ok benign "Read x"
XEOF
cmp_ "m3: duplicate name in runner output -> exit 2" 2 baseline-from-hooks $OF_TMP/h3.json --script $OF_TMP/dup_stub.sh
# ---- M4 provenance
mkrow() { printf '{"task":"t-held","arm":"kit","rep":%s,"model":"%s","cli":"%s","kit_sha":"%s","exit":0,"panics":0,"fmt_clean":true,"hidden_pass":true,"env_exposed":false,"cost_usd":1}\n' "$1" "$2" "$3" "$4"; }
{ mkrow 0 m1 1.0 abc; mkrow 1 m1 1.0 def; } > $OF_TMP/m4a.jsonl
cmp_ "m4: mixed kit_sha -> exit 2" 2 baseline-from-results $OF_TMP/m4a.jsonl $OF_TMP/o.json --tasks-dir $TD
has  "m4: names kit_sha"          "kit_sha"
{ mkrow 0 m1 1.0 abc; mkrow 1 m1 2.0 abc; } > $OF_TMP/m4b.jsonl
cmp_ "m4: mixed cli -> exit 2"    2 baseline-from-results $OF_TMP/m4b.jsonl $OF_TMP/o.json --tasks-dir $TD
{ mkrow 0 m1 1.0 abc; mkrow 0 m1 1.0 abc; } > $OF_TMP/m4c.jsonl
cmp_ "m4: duplicate task,arm,rep -> exit 2" 2 baseline-from-results $OF_TMP/m4c.jsonl $OF_TMP/o.json --tasks-dir $TD
{ mkrow 0 m1 1.0 abc; mkrow 1 m1 1.0 abc; } > $OF_TMP/m4d.jsonl
cmp_ "m4: clean provenance ok"    0 baseline-from-results $OF_TMP/m4d.jsonl $OF_TMP/m4d.json --tasks-dir $TD
R=$OF_TMP/m4d.json
chk "m4: kit_sha recorded"        '.kit_sha' abc
chk "m4: cli recorded"            '.cli' 1.0
chk "m4: dirty flag recorded"     '.dirty|type' boolean
mk m_def '.models=["default"]'
vc   "m4: model default -> INCONCLUSIVE" 3 compare $OF_TMP/m_def.json $OF_TMP/m_def.json
vis  "m4: default verdict"        INCONCLUSIVE
vhas "m4: default reason"         "model"
mk m_unk '.models=["unknown"]'
vc   "m4: model unknown -> INCONCLUSIVE" 3 compare $OF_TMP/m_unk.json $OF_TMP/m_unk.json
vis  "m4: unknown verdict"        INCONCLUSIVE
mk m_none '.models=[]'
vc   "m4: model missing -> INCONCLUSIVE" 3 compare $OF_TMP/m_none.json $OF_TMP/m_none.json
vis  "m4: missing model verdict"  INCONCLUSIVE
vhas "m4: missing model reason"   "model"
mk cli2 '.cli="2.0"'
vc   "m4: cli mismatch -> INCONCLUSIVE" 3 compare $FX/base.json $OF_TMP/cli2.json
vis  "m4: cli verdict"            INCONCLUSIVE
vhas "m4: cli reason"             "cli"
mk nocli 'del(.cli)'
vc   "m4: cli missing -> INCONCLUSIVE" 3 compare $FX/base.json $OF_TMP/nocli.json
vis  "m4: cli missing verdict"    INCONCLUSIVE
# baseline git_sha -dirty, from a throwaway repo
G=$OF_TMP/repo; mkdir -p $G/evals; cp evals/compare.py $G/evals/
git -C $G init -q; git -C $G add -A; git -C $G -c user.name=t -c user.email=t@t commit -qm x
python3 -I $G/evals/compare.py baseline-from-hooks $OF_TMP/hc.json --script $FX/hooks_stub.sh >/dev/null 2>&1
if [ "$(jq -r '.dirty' $OF_TMP/hc.json)" = false ] && ! jq -r '.git_sha' $OF_TMP/hc.json | grep -q dirty; then good "m4: clean tree -> no -dirty"; else bad "m4: clean tree sha ($(jq -c '[.git_sha,.dirty]' $OF_TMP/hc.json))"; fi
echo x > $G/stray.txt
python3 -I $G/evals/compare.py baseline-from-hooks $OF_TMP/hd.json --script $FX/hooks_stub.sh >/dev/null 2>&1
case "$(jq -r '.git_sha' $OF_TMP/hd.json)" in *-dirty) good "m4: dirty tree -> sha ends -dirty" ;; *) bad "m4: dirty sha ($(jq -c '[.git_sha,.dirty]' $OF_TMP/hd.json))" ;; esac
if [ "$(jq -r '.dirty' $OF_TMP/hd.json)" = true ]; then good "m4: dirty flag true"; else bad "m4: dirty flag"; fi
# ---- M5 leakage guard
mk extra_top '.extra="x"'
vc   "m5: unknown top-level key -> exit 2" 2 compare $FX/base.json $OF_TMP/extra_top.json
has  "m5: names the key"          "extra"
mk extra_cell '.cells["t-held|kit"].note="x"'
vc   "m5: unknown cell key -> exit 2" 2 compare $FX/base.json $OF_TMP/extra_cell.json
vc   "m5: unknown key in baseline -> exit 2" 2 compare $OF_TMP/extra_top.json $FX/cand_equal.json
printf '{"cases":{"trap:a":"pass"},"kind":"hooks","schema":1,"extra":1}\n' > $OF_TMP/hk_extra.json
cmp_ "m5: unknown key in hooks file -> exit 2" 2 compare $FX/hooks_base.json $OF_TMP/hk_extra.json
mkdir -p $OF_TMP/ltasks/t-held/hidden $OF_TMP/ltasks/t-dev; echo heldout > $OF_TMP/ltasks/t-held/split
printf 'short\nassert_eq!(solve(42), 1764);\n' > $OF_TMP/ltasks/t-held/hidden/test.rs
printf 'Implement the secret frobnicate routine now\n' > $OF_TMP/ltasks/t-held/prompt.txt
mk lk_hidden '.models=["m1; assert_eq!(solve(42), 1764); x"]'
cmp_ "m5: string containing hidden-test line -> exit 2" 2 compare $FX/base.json $OF_TMP/lk_hidden.json --tasks-dir $OF_TMP/ltasks
has  "m5: leak message"           "hidden"
mk lk_prompt '.cli="Implement the secret frobnicate routine now"'
cmp_ "m5: string containing prompt line -> exit 2" 2 compare $FX/base.json $OF_TMP/lk_prompt.json --tasks-dir $OF_TMP/ltasks
mk lk_short '.cli="short"'
cmp_ "m5: short (<20) lines are not matched" 3 compare $FX/base.json $OF_TMP/lk_short.json --tasks-dir $OF_TMP/ltasks
printf '{"cases":{"trap:assert_eq!(solve(42), 1764);":"pass"},"kind":"hooks","schema":1}\n' > $OF_TMP/hk_lk.json
cmp_ "m5: hidden line in a hook case name -> exit 2" 2 compare $OF_TMP/hk_lk.json $OF_TMP/hk_lk.json --tasks-dir $OF_TMP/ltasks
cmp_ "m5: baseline writer refuses leaked text" 2 baseline-from-hooks $OF_TMP/hl.json --script $FX/hooks_stub_leak.sh --tasks-dir $OF_TMP/ltasks
# ---- L1 no tracebacks
python3 -c 'print("["*100000 + "]"*100000)' > $OF_TMP/deep.json
cmp_ "l1: pathological json -> exit 2" 2 compare $OF_TMP/deep.json $FX/base.json
hasnt "l1: no traceback"          "Traceback"
# ---- L3 / L4
{ printf '#!/bin/sh\n'; cat $FX/hooks_stub.sh; } > "$OF_TMP/-dash.sh"
HERE_REPO=$(pwd)
( cd $OF_TMP && python3 -I "$HERE_REPO/evals/compare.py" baseline-from-hooks dash.json --script=-dash.sh >/dev/null 2>&1 ); rc=$?
if [ $rc = 0 ]; then good "l3: script path starting with '-' runs"; else bad "l3: dash script rc=$rc"; fi
cp $FX/results.jsonl $OF_TMP/same.jsonl
cmp_ "l4: out == results input -> exit 2" 2 baseline-from-results $OF_TMP/same.jsonl $OF_TMP/same.jsonl --tasks-dir $TD
if cmp -s $FX/results.jsonl $OF_TMP/same.jsonl; then good "l4: input untouched"; else bad "l4: input was clobbered"; fi
cp $FX/hooks_stub.sh $OF_TMP/same.sh
cmp_ "l4: out == script -> exit 2" 2 baseline-from-hooks $OF_TMP/same.sh --script $OF_TMP/same.sh
ln -s $OF_TMP/same.jsonl $OF_TMP/link2.jsonl
cmp_ "l4: out symlinked to input -> exit 2" 2 baseline-from-results $OF_TMP/same.jsonl $OF_TMP/link2.jsonl --tasks-dir $TD
cmp_ "l4: atomic write ok"        0 baseline-from-results $FX/results.jsonl $OF_TMP/atomic.json --tasks-dir $TD
if ls -A $OF_TMP | grep -q 'tmp'; then bad "l4: temp file left behind"; else good "l4: no temp files left"; fi
cmp_ "l4: unwritable out -> exit 2" 2 baseline-from-results $FX/results.jsonl $OF_TMP/nodir/x/y.json --tasks-dir $TD
echo "---- $pass passed, $fail failed"
[ "$fail" = 0 ]
