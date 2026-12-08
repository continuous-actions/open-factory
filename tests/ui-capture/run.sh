#!/usr/bin/env bash
# Tests for scripts/factory-ui-capture.mjs. Usage: bash tests/ui-capture/run.sh
# Argument-handling tests always run; capture tests run only when node, playwright and a browser are available (else SKIP).
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
S=scripts/factory-ui-capture.mjs; F=$PWD/tests/ui-capture/fixtures; fail=0
command -v node >/dev/null || { echo "SKIP node not installed"; exit 0; }
OF_TMP=$(mktemp -d) || exit 1; readonly OF_TMP; trap 'rm -rf "$OF_TMP"' EXIT
rcis() { local name=$1 want=$2; shift 2; node "$S" "$@" >"$OF_TMP/o" 2>&1; local rc=$?
  if [ "$rc" = "$want" ]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc want $want)"; sed 's/^/     /' "$OF_TMP/o"; fail=1; fi; }
rcis "no URL"                    2
rcis "remote host refused"       2 https://example.com/
rcis "file: URL refused"         2 "file://$F/ok.html"
rcis "serve missing dir"         2 --serve "$OF_TMP/nope"
rcis "bad viewport"              2 http://localhost/ --viewport 10x
rcis "unknown option"            2 http://localhost/ --nope
node "$S" --serve "$F" /ok.html --out "$OF_TMP/probe" >"$OF_TMP/o" 2>&1; probe=$?
if [ "$probe" = 3 ]; then echo "SKIP capture tests: playwright or browser unavailable"; exit $fail; fi
rcis "clean page"                0 --serve "$F" /ok.html --out "$OF_TMP/a" --selector '#go'
if [ -s "$OF_TMP/a/shot-1280x800.png" ] && [ -s "$OF_TMP/a/shot-390x844.png" ]; then echo "ok   screenshots written"; else echo "FAIL screenshots missing"; fail=1; fi
rcis "off-screen button, console error and blocked host" 1 --serve "$F" /offscreen.html --out "$OF_TMP/b" --selector '#go'
if grep -q '"in_viewport": false' "$OF_TMP/b/report.json" && grep -q evil.example "$OF_TMP/b/report.json"; then echo "ok   report records off-screen and blocked request"; else echo "FAIL report content"; fail=1; fi
rcis "404 page"                 1 --serve "$F" /nope.html --out "$OF_TMP/d"
rcis "invalid selector"          2 --serve "$F" /ok.html --out "$OF_TMP/e" --selector '##('
printf 'TOPSECRET=1\n' > "$F/.hidden"; printf '<!doctype html><iframe src="/.hidden"></iframe>' > "$F/dot.html"
rcis "dotfile not served"        1 --serve "$F" /.hidden --out "$OF_TMP/f"
rm -f "$F/.hidden" "$F/dot.html"
rcis "missing selector"          1 --serve "$F" /ok.html --out "$OF_TMP/c" --selector '#nope'
exit $fail
