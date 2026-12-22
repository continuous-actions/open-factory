#!/usr/bin/env bash
# Tests for scripts/factory-stack.sh and its wiring in factory-check.sh. Stub tools only; no network.
set -u
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d); export TMPDIR=$tmp; trap 'rm -rf "$tmp"' EXIT
pass=0; fails=0
ok() { pass=$((pass+1)); }
bad() { fails=$((fails+1)); echo "FAIL: $1"; }
eq() { [ "$2" = "$3" ] && ok || bad "$1: expected [$3] got [$2]"; }
has() { case "$2" in *"$3"*) ok;; *) bad "$1: missing [$3] in [$2]";; esac; }

# Stub tools: record the invocation; fail when FAIL_TOOL names them.
stubs="$tmp/stubs"; mkdir -p "$stubs"
for t in npm pnpm yarn bun ruff mypy pytest go gofmt mvn gradle uv; do
  cat > "$stubs/$t" <<STUB
#!/bin/bash
echo "$t \$*" >> "\${STUB_LOG:-/dev/null}"
case ",\${FAIL_TOOL:-}," in *,$t,*) echo "src/a.js:1:1: error $t-rule stub failure"; exit 3;; esac
exit 0
STUB
  chmod +x "$stubs/$t"
done
# PATH with stubs plus the basics but no real npm/go/etc.
export PATH="$stubs:$PATH"; unset OPEN_FACTORY_JAVA_QUICK
stack() { bash "$repo/scripts/factory-stack.sh" "$@"; }
newproj() { p="$tmp/$1"; rm -rf "$p"; mkdir -p "$p"; echo "$p"; }

# node: scripts detected, lockfile picks the manager, absent scripts skipped, placeholder test skipped
p=$(newproj "node proj")   # space in the path
echo '{"scripts":{"lint":"x","test":"y","build":"z"}}' > "$p/package.json"; : > "$p/pnpm-lock.yaml"
out=$(cd "$p" && stack --list)
eq node-list "$out" "$(printf 'node\tnode-lint\tpnpm run lint\nnode\tnode-test\tpnpm run test')"
echo '{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}' > "$p/package.json"
out=$(cd "$p" && stack --list); eq node-placeholder-rc $? 0; eq node-placeholder "$out" ""
echo '{"scripts":{"typecheck":"t","format:check":"f"}}' > "$p/package.json"; rm "$p/pnpm-lock.yaml"; : > "$p/yarn.lock"
out=$(cd "$p" && stack --list)
has node-yarn "$out" "yarn run typecheck"; has node-fmt "$out" "node-format-check	yarn run format:check"
rm "$p/yarn.lock"; : > "$p/bun.lockb"; has node-bun "$(cd "$p" && stack --list)" "bun run typecheck"
rm "$p/bun.lockb"; has node-npm "$(cd "$p" && stack --list)" "npm run typecheck"

# run: executes through the stub and passes; quick drops slow checks
echo '{"scripts":{"lint":"x","test":"y"}}' > "$p/package.json"
export STUB_LOG="$tmp/log"; : > "$STUB_LOG"
(cd "$p" && stack --run >/dev/null 2>&1); eq node-run-rc $? 0
has node-run-log "$(cat "$STUB_LOG")" "npm run test"
eq quick "$(cd "$p" && stack --list --quick | cut -f2)" "node-lint"
(cd "$p" && FAIL_TOOL=npm stack --run >/dev/null 2>&1); eq node-fail-rc $? 1

# python: only configured/present tools
p=$(newproj py); printf '[tool.ruff]\nline-length=100\n' > "$p/pyproject.toml"
eq py-ruff-only "$(cd "$p" && stack --list | cut -f2)" "python-ruff"
mkdir "$p/tests"; printf 'mypy>=1\npytest\n' > "$p/requirements-dev.txt"
eq py-all-unconfigured-mypy "$(cd "$p" && stack --list | cut -f2 | tr '\n' ' ')" "python-ruff python-pytest "
out=$(cd "$p" && stack --run 2>&1); has py-mypy-skip-note "$out" "python-mypy skipped"
p=$(newproj py-bare); echo 'requests' > "$p/requirements.txt"
out=$(cd "$p" && stack --list); eq py-none-rc $? 0; eq py-none "$out" ""

# go and java
p=$(newproj go); echo 'module x' > "$p/go.mod"
eq go "$(cd "$p" && stack --list | cut -f2 | tr '\n' ' ')" "go-fmt go-vet go-test "
(cd "$p" && stack --run >/dev/null 2>&1); eq go-run $? 0
# gofmt -l printing a file must fail even though it exits 0
cat > "$tmp/gofmt-out" <<'S'
#!/bin/bash
echo bad.go
S
echo 'package x' > "$p/x.go"
mkdir "$tmp/gf"; cp "$tmp/gofmt-out" "$tmp/gf/gofmt"; chmod +x "$tmp/gf/gofmt"
(cd "$p" && PATH="$tmp/gf:$PATH" stack --run >/dev/null 2>&1); eq go-unformatted $? 1
p=$(newproj java); : > "$p/pom.xml"; : > "$p/build.gradle"
eq java "$(cd "$p" && stack --list | cut -f3 | tr '\n' '|')" "mvn -q verify|gradle check|"

# Java quick: compile-only checks are opt-in (they run build code with network); default --quick lists no Java check
eq java-quick-off "$(cd "$p" && stack --list --quick | cut -f2)" ""
: > "$STUB_LOG"; (cd "$p" && stack --run --quick >/dev/null 2>&1); eq java-quick-off-run $? 0
eq java-quick-off-log "$(cat "$STUB_LOG")" ""
export OPEN_FACTORY_JAVA_QUICK=1
# opted in: compile-only checks appear only under --quick; the full list keeps verify/check only
eq java-quick "$(cd "$p" && stack --list --quick | cut -f2,3 | tr '\n' '|')" "java-maven-compile	mvn -q compile|java-gradle-compile	gradle -q compileJava|"
eq java-quick-full "$(cd "$p" && stack --list | cut -f2 | tr '\n' '|')" "java-maven|java-gradle|"
: > "$STUB_LOG"; (cd "$p" && stack --run --quick >/dev/null 2>&1); eq java-quick-run $? 0
has java-quick-log "$(cat "$STUB_LOG")" "mvn -q compile"; has java-quick-log2 "$(cat "$STUB_LOG")" "gradle -q compileJava"
case "$(cat "$STUB_LOG")" in *verify*|*"gradle check"*) bad "java --quick ran a slow check";; *) ok;; esac
printf '#!/bin/sh\n' > "$p/gradlew"; chmod +x "$p/gradlew"
eq java-gradlew "$(cd "$p" && stack --list --quick | cut -f3 | tr '\n' '|')" "mvn -q compile|./gradlew -q compileJava|"
# gradle multi-project: the root wrapper is used from a sub-project
p=$(newproj gradlemulti); mkdir -p "$p/libs/core"; : > "$p/libs/core/build.gradle"; printf '#!/bin/sh\n' > "$p/gradlew"; chmod +x "$p/gradlew"
out=$(cd "$p" && stack --list); has gradle-root-wrapper "$out" "java-gradle:libs/core	cd libs/core && ../../gradlew check"
has gradle-root-wrapper-quick "$(cd "$p" && stack --list --quick)" "cd libs/core && ../../gradlew -q compileJava"
unset OPEN_FACTORY_JAVA_QUICK
# java-quick in the config file (the base copy via --config in the hook); a bad value is an error
p=$(newproj javaconf); : > "$p/pom.xml"; : > "$p/build.gradle"; mkdir "$p/.factory"
printf 'java-quick=1\n' > "$p/.factory/stack.conf"
eq javaconf-on "$(cd "$p" && stack --list --quick | cut -f2 | tr '\n' '|')" "java-maven-compile|java-gradle-compile|"
eq javaconf-not-a-check "$(cd "$p" && stack --list | cut -f2 | tr '\n' '|')" "java-maven|java-gradle|"
printf 'java-quick=0\n' > "$p/.factory/stack.conf"
eq javaconf-off "$(cd "$p" && OPEN_FACTORY_JAVA_QUICK=1 stack --list --quick | cut -f2)" ""
printf 'java-quick=maybe\n' > "$p/.factory/stack.conf"; (cd "$p" && stack --list >/dev/null 2>&1); eq javaconf-bad $? 2
# overriding the slow Java check drops its built-in compile sibling (same directory only)
printf 'java-quick=1\njava-maven=./ci/maven.sh\n' > "$p/.factory/stack.conf"
eq java-override-sib "$(cd "$p" && stack --list --quick | cut -f2 | tr '\n' '|')" "java-gradle-compile|"
eq java-override-full "$(cd "$p" && stack --list | cut -f2,3 | tr '\n' '|')" "java-maven	./ci/maven.sh|java-gradle	gradle check|"
printf 'java-quick=1\njava-gradle=./ci/g.sh\njava-gradle-compile=./ci/gc.sh\n' > "$p/.factory/stack.conf"
eq java-override-both "$(cd "$p" && stack --list --quick | cut -f2,3 | tr '\n' '|')" "java-maven-compile	mvn -q compile|java-gradle-compile	./ci/gc.sh|"
p=$(newproj javasub); mkdir -p "$p/a" "$p/b"; : > "$p/a/pom.xml"; : > "$p/b/pom.xml"; mkdir "$p/.factory"
printf 'java-quick=1\njava-maven:a=./m.sh\n' > "$p/.factory/stack.conf"
eq java-override-subdir "$(cd "$p" && stack --list --quick | cut -f2 | tr '\n' '|')" "java-maven-compile:b|"

# workspaces: the package manager comes from the nearest lockfile up to the repo root, then packageManager, then npm
p=$(newproj pnpmws); mkdir -p "$p/packages/web" "$p/packages/own" "$p/apps/x"
echo '{"private":true}' > "$p/package.json"; : > "$p/pnpm-lock.yaml"
echo '{"scripts":{"lint":"l"}}' > "$p/packages/web/package.json"
echo '{"scripts":{"lint":"l"}}' > "$p/packages/own/package.json"; echo '{}' > "$p/packages/own/package-lock.json"
out=$(cd "$p" && stack --list)
has ws-pnpm "$out" "node-lint:packages/web	cd packages/web && pnpm run lint"
has ws-nearest "$out" "node-lint:packages/own	cd packages/own && npm run lint"
for lk in yarn.lock bun.lock bun.lockb; do
  rm -f "$p"/pnpm-lock.yaml "$p"/yarn.lock "$p"/bun.lock "$p"/bun.lockb; : > "$p/$lk"
  pm=${lk%%.*}; has "ws-$lk" "$(cd "$p" && stack --list)" "cd packages/web && $pm run lint"
done
rm -f "$p"/bun.lockb; echo '{"private":true,"packageManager":"yarn@4.1.0"}' > "$p/package.json"
has ws-pmfield-root "$(cd "$p" && stack --list)" "cd packages/web && yarn run lint"
echo '{"scripts":{"lint":"l"},"packageManager":"bun@1.1.0"}' > "$p/packages/web/package.json"
has ws-pmfield-own "$(cd "$p" && stack --list)" "cd packages/web && bun run lint"
echo '{"scripts":{"lint":"l"},"packageManager":"evil; rm -rf /"}' > "$p/packages/web/package.json"; echo '{}' > "$p/package.json"
has ws-pmfield-bad "$(cd "$p" && stack --list)" "cd packages/web && npm run lint"
# a lockfile above the repo root is never consulted
p=$(newproj outer); : > "$p/pnpm-lock.yaml"; mkdir "$p/inner"; echo '{"scripts":{"lint":"l"}}' > "$p/inner/package.json"
has ws-stop-at-root "$(cd "$p/inner" && stack --list)" "npm run lint"

# uv: uv.lock (here or at the repo root) or [tool.uv] runs ruff/mypy/pytest through `uv run --frozen` (never rewrites uv.lock)
p=$(newproj uvroot); printf '[tool.ruff]\n[tool.mypy]\n[tool.pytest.ini_options]\n' > "$p/pyproject.toml"; : > "$p/uv.lock"
out=$(cd "$p" && stack --list)
has uv-ruff "$out" "python-ruff	uv run --frozen ruff check . --extend-exclude"; has uv-mypy "$out" "python-mypy	uv run --frozen mypy . --exclude"; has uv-pytest "$out" "python-pytest	uv run --frozen pytest"
p=$(newproj uvtool); printf '[tool.uv]\ndev-dependencies=[]\n[tool.ruff]\n' > "$p/pyproject.toml"
eq uv-toolsec "$(cd "$p" && stack --list | cut -f3)" "uv run --frozen ruff check . --extend-exclude scripts/factory-memory.py,scripts/factory-insights.py,scripts/factory-skills.py,scripts/factory-trace-eval.py,scripts/factory-verify.py,.factory"
p=$(newproj uvws); : > "$p/uv.lock"; mkdir -p "$p/services/api" "$p/plain"; printf '[tool.ruff]\n' > "$p/services/api/pyproject.toml"
out=$(cd "$p" && stack --list); has uv-member "$out" "python-ruff:services/api	cd services/api && uv run --frozen ruff check ."
p=$(newproj nouv); mkdir -p "$p/svc"; printf '[tool.ruff]\n' > "$p/svc/pyproject.toml"
has nouv "$(cd "$p" && stack --list)" "cd svc && ruff check ."
: > "$STUB_LOG"; p=$(newproj uvrun); printf '[tool.ruff]\n' > "$p/pyproject.toml"; : > "$p/uv.lock"
(cd "$p" && stack --run >/dev/null 2>&1); eq uv-run $? 0; has uv-run-log "$(cat "$STUB_LOG")" "uv run --frozen ruff check ."

# mixed repo
p=$(newproj "mixed repo"); echo module > "$p/go.mod"; echo '{"scripts":{"lint":"l"}}' > "$p/package.json"
eq mixed "$(cd "$p" && stack --list | cut -f1 | tr '\n' ' ')" "node go go go "

# missing tool is a FAIL, not a skip
p=$(newproj missing); echo module > "$p/go.mod"
mkdir "$tmp/empty"; ln -sf "$(command -v bash)" "$tmp/empty/bash"
out=$(cd "$p" && PATH="$tmp/empty" /bin/bash "$repo/scripts/factory-stack.sh" --run 2>&1); rc=$?
eq missing-rc $rc 1; has missing-msg "$out" "not found"

# override file
p=$(newproj ovr); echo module > "$p/go.mod"; mkdir "$p/.factory"
printf '# owner\ngo-test=go test -race ./...\nlicense = ./check-licenses.sh --strict\n' > "$p/.factory/stack.conf"
out=$(cd "$p" && stack --list)
has ovr-replace "$out" "go-test	go test -race ./..."; has ovr-add "$out" "custom	license	./check-licenses.sh --strict"
printf 'go-test=\n' > "$p/.factory/stack.conf"
(cd "$p" && stack --list >/dev/null 2>&1); eq ovr-empty-rejected $? 2
printf 'ci=true\n' > "$p/.factory/stack.conf"; rm "$p/go.mod"
eq ovr-only "$(cd "$p" && stack --list | cut -f2)" "ci"
(cd "$p" && stack --run >/dev/null 2>&1); eq ovr-run $? 0
printf 'ci=false\n' > "$p/.factory/stack.conf"; (cd "$p" && stack --run >/dev/null 2>&1); eq ovr-run-fail $? 1
# --config PATH: read overrides from PATH; the working .factory/stack.conf is ignored entirely
printf 'alt=echo ALT\n' > "$tmp/alt.conf"
out=$(cd "$p" && stack --list --config "$tmp/alt.conf"); eq config-list "$out" "$(printf 'custom\talt\techo ALT')"
(cd "$p" && stack --run --config "$tmp/alt.conf" >/dev/null 2>&1); eq config-run-ignores-working-conf $? 0
: > "$tmp/empty.conf"; eq config-empty "$(cd "$p" && stack --list --config "$tmp/empty.conf")" ""
(cd "$p" && stack --list --config "$tmp/nope.conf" >/dev/null 2>&1); eq config-missing $? 2
(cd "$p" && stack --list --config "$tmp" >/dev/null 2>&1); eq config-dir $? 2
(cd "$p" && stack --list --config >/dev/null 2>&1); eq config-noarg $? 2
(cd "$p" && stack --init --config "$tmp/alt.conf" >/dev/null 2>&1); eq config-init $? 2
printf 'bad line\n' > "$tmp/bad.conf"; out=$(cd "$p" && stack --list --config "$tmp/bad.conf" 2>&1); eq config-bad-rc $? 2; has config-bad-msg "$out" "bad.conf:1"

# factory-check wiring: needs the kit's scripts and hooks in the project
kit() { p=$(newproj "$1"); mkdir -p "$p/scripts"; cp "$repo/scripts/factory-check.sh" "$repo/scripts/factory-stack.sh" "$p/scripts/"
  [ -d "$repo/.claude/hooks" ] && cp -r "$repo/.claude" "$p/.claude" || cp -r "$repo/.agents" "$p/.agents"; }
# --bootstrap installs the root Node dependencies (lockfile respected) only when node_modules is missing
kit "boot"; echo '{"scripts":{"test":"x"}}' > "$p/package.json"; : > "$p/pnpm-lock.yaml"
out=$(cd "$p" && STUB_LOG="$tmp/boot.log" bash scripts/factory-check.sh --bootstrap 2>&1); has boot-log "$(cat "$tmp/boot.log")" "pnpm install --frozen-lockfile"; has boot-msg "$out" "--bootstrap: installing dependencies with pnpm"
rm -f "$tmp/boot.log"; mkdir "$p/node_modules"; (cd "$p" && STUB_LOG="$tmp/boot.log" bash scripts/factory-check.sh --bootstrap >/dev/null 2>&1); case "$(cat "$tmp/boot.log" 2>/dev/null)" in *"install"*) bad boot-twice;; *) ok;; esac
kit "no stack"
out=$(cd "$p" && bash scripts/factory-check.sh 2>&1); rc=$?
eq nostack-rc $rc 0; has nostack-msg "$out" "factory-check: NOTHING CHECKED (no supported stack detected)"
case "$out" in *"factory-check: ok"*) bad "nostack printed ok";; *) ok;; esac
out=$(cd "$p" && bash scripts/factory-check.sh --require-checks 2>&1); eq require-rc $? 1
kit "go repo"; echo module > "$p/go.mod"
out=$(cd "$p" && bash scripts/factory-check.sh --require-checks 2>&1); rc=$?
eq go-gate-rc $rc 0; has go-gate "$out" "factory-check: ok"
out=$(cd "$p" && FAIL_TOOL=go bash scripts/factory-check.sh 2>&1); eq go-gate-fail $? 1
kit "rust only"; printf '[package]\nname="x"\nversion="0.1.0"\n' > "$p/Cargo.toml"; mkdir "$p/src" "$p/tests"
printf 'fn main() {}\n' > "$p/src/main.rs"
out=$(cd "$p" && bash scripts/factory-check.sh --quick 2>&1); rc=$?
eq rust-only-rc $rc 0; has rust-only-ok "$out" "factory-check: ok"
case "$out" in *"== stacks"*|*NOTHING*) bad "rust-only output changed";; *) ok;; esac
# a bare tests/ dir in a Rust repo is not a pytest signal
eq rust-tests-dir "$(cd "$p" && stack --list --no-rust; echo "rc=$?")" "rc=0"

# --require-checks: Cargo.toml but no .rs in scope (--changed) means nothing ran
rm -rf "$p/src"; (cd "$p" && git init -q && git add -A && git -c user.email=a@b -c user.name=n commit -qm i)
out=$(cd "$p" && bash scripts/factory-check.sh --changed HEAD 2>&1); rc=$?
eq cargo-noscope-rc $rc 0; has cargo-noscope "$out" "NOTHING CHECKED"
case "$out" in *"factory-check: ok"*) bad "cargo-noscope printed ok";; *) ok;; esac
out=$(cd "$p" && bash scripts/factory-check.sh --changed HEAD --require-checks 2>&1); eq cargo-noscope-require $? 1

# factory-stack.sh not installed: warning, no ok, --require-checks fails
kit "no stack script"; rm "$p/scripts/factory-stack.sh"; echo module > "$p/go.mod"
out=$(cd "$p" && bash scripts/factory-check.sh 2>&1); rc=$?
eq nostk-rc $rc 0; has nostk-warn "$out" "factory-check: WARNING stack checks skipped (scripts/factory-stack.sh not installed)"
case "$out" in *"factory-check: ok"*) bad "nostk printed ok";; *) ok;; esac
out=$(cd "$p" && bash scripts/factory-check.sh --require-checks 2>&1); eq nostk-require $? 1

# invalid package.json / non-object scripts is a visible FAIL
p=$(newproj badpkg); echo '{not json' > "$p/package.json"
out=$(cd "$p" && stack --run 2>&1); eq badpkg-rc $? 1; has badpkg-msg "$out" "not valid JSON"
echo '{"scripts":"lint"}' > "$p/package.json"
out=$(cd "$p" && stack --run 2>&1); eq badscripts-rc $? 1; has badscripts-msg "$out" "not an object"
echo '{"scripts":["a"]}' > "$p/package.json"; (cd "$p" && stack --run >/dev/null 2>&1); eq badscripts-array $? 1
echo '{"name":"x"}' > "$p/package.json"; (cd "$p" && stack --run >/dev/null 2>&1); eq nopkgscripts-ok $? 0

# --quick names what it skipped; a pytest-only repo must not claim "no supported stack"
kit "py quick"; printf '[tool.pytest.ini_options]\n' > "$p/pyproject.toml"
out=$(cd "$p" && bash scripts/factory-check.sh --quick 2>&1); rc=$?
eq pyquick-rc $rc 0; has pyquick-skipped "$out" "--quick skipped: python-pytest"
has pyquick-nothing "$out" "NOTHING CHECKED (--quick skipped every detected check"
case "$out" in *"no supported stack"*) bad "pyquick claimed no stack";; *) ok;; esac
out=$(cd "$p" && bash scripts/factory-check.sh --quick --require-checks 2>&1); eq pyquick-require $? 1
kit "java quick"; : > "$p/pom.xml"
out=$(cd "$p" && bash scripts/factory-check.sh --quick 2>&1)
has javaquick "$out" "--quick skipped: java-maven"
case "$out" in *"no supported stack"*) bad "javaquick claimed no stack";; *) ok;; esac
has help-quick "$(bash "$repo/scripts/factory-check.sh" --help)" "slow stack checks"

# stack.conf: bad names, tabs, CRLF, no '='
p=$(newproj conf); mkdir "$p/.factory"
for bad in 'bad name=true' 'a;b=true' 'x$y=true' 'noequals'; do
  printf '%s\n' "$bad" > "$p/.factory/stack.conf"; (cd "$p" && stack --list >/dev/null 2>&1); eq "conf-bad[$bad]" $? 2
done
printf 'ci=echo\ta\n' > "$p/.factory/stack.conf"; (cd "$p" && stack --list >/dev/null 2>&1); eq conf-tab $? 2
printf 'ci=true\r\n' > "$p/.factory/stack.conf"
# CRLF: the command must not silently carry a trailing CR into bash -c (it would run `true\r`)
(cd "$p" && stack --run >/dev/null 2>&1); eq conf-crlf-run $? 0

# monorepo: manifests at depth 1 and 2, noise dirs skipped, dir shown in name and command
p=$(newproj mono); mkdir -p "$p/web" "$p/services/api" "$p/svc-go" "$p/node_modules/x" "$p/web/node_modules/y" "$p/.venv/z"
echo '{"scripts":{"lint":"l"}}' > "$p/web/package.json"; printf '[tool.ruff]\n' > "$p/services/api/pyproject.toml"
echo module > "$p/svc-go/go.mod"; echo '{"scripts":{"lint":"l"}}' > "$p/node_modules/x/package.json"
echo '{"scripts":{"lint":"l"}}' > "$p/web/node_modules/y/package.json"; echo '[tool.ruff]' > "$p/.venv/z/pyproject.toml"
out=$(cd "$p" && stack --list)
has mono-node "$out" "node-lint:web	cd web && npm run lint"; has mono-py "$out" "python-ruff:services/api	cd services/api && ruff check ."
has mono-go "$out" "go-vet:svc-go	cd svc-go && go vet ./..."
case "$out" in *node_modules*|*.venv*) bad "mono scanned noise dirs";; *) ok;; esac
export STUB_LOG="$tmp/log"; : > "$STUB_LOG"; (cd "$p" && stack --run >/dev/null 2>&1); eq mono-run $? 0
has mono-log "$(cat "$STUB_LOG")" "npm run lint"
(cd "$p" && FAIL_TOOL=go stack --run >/dev/null 2>&1); eq mono-fail $? 1
# cap at 12 projects with a warning
p=$(newproj many); for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do mkdir "$p/s$i"; echo module > "$p/s$i/go.mod"; done
out=$(cd "$p" && stack --list 2>&1 >/dev/null); has cap-warn "$out" "WARNING more than 12 projects"
eq cap-count "$(cd "$p" && stack --list 2>/dev/null | grep -c go-fmt)" 12
# kit files excluded from ruff/mypy/pytest on detection
p=$(newproj kitex); printf '[tool.ruff]\n[tool.mypy]\n[tool.pytest.ini_options]\n' > "$p/pyproject.toml"
out=$(cd "$p" && stack --list)
has kit-ruff "$out" "ruff check . --extend-exclude scripts/factory-memory.py"; has kit-mypy "$out" "mypy . --exclude"; eq kit-pytest "$(printf '%s\n' "$out" | grep -c "ignore")" 0
(cd "$p" && stack --run >/dev/null 2>&1); eq kit-run $? 0
# --init writes a template once and never overwrites
p=$(newproj init); (cd "$p" && stack --init >/dev/null); [ -f "$p/.factory/stack.conf" ] && ok || bad "init no file"
eq init-empty "$(cd "$p" && stack --list)" ""
echo 'mine=true' > "$p/.factory/stack.conf"; (cd "$p" && stack --init >/dev/null); eq init-keep "$(cat "$p/.factory/stack.conf")" "mine=true"
# factory-check: nested Cargo.toml warning, root Rust gate unchanged; hint when sources but nothing checked
kit "nested rust"; mkdir -p "$p/crates/x"; printf '[package]\nname="x"\nversion="0.1.0"\n' > "$p/crates/x/Cargo.toml"
out=$(cd "$p" && bash scripts/factory-check.sh 2>&1); eq nested-rc $? 0
has nested-warn "$out" "factory-check: WARNING found Cargo.toml in crates/x, not checked by the Rust gate"
kit "hint"; echo 'print(1)' > "$p/app.py"
out=$(cd "$p" && bash scripts/factory-check.sh 2>&1); eq hint-rc $? 0; has hint "$out" "factory-stack.sh --init"; has hint-nc "$out" "NOTHING CHECKED"
kit "mono check"; mkdir "$p/web"; echo '{"scripts":{"lint":"l"}}' > "$p/web/package.json"
out=$(cd "$p" && bash scripts/factory-check.sh 2>&1); eq monochk-rc $? 0; has monochk "$out" "factory-check: ok"

# --- review fixes ---
# HIGH1: override of a sub-project check applies to list AND run; names may contain / @ + .
p=$(newproj ovrsub); mkdir -p "$p/apps/web" "$p/.factory"; echo '{"scripts":{"lint":"l"}}' > "$p/apps/web/package.json"
printf 'node-lint:apps/web=echo OVERRIDDEN >> %s\n' "$tmp/ovrlog" > "$p/.factory/stack.conf"
: > "$tmp/ovrlog"; : > "$tmp/log"; export STUB_LOG="$tmp/log"
has ovrsub-list "$(cd "$p" && stack --list)" "OVERRIDDEN"
(cd "$p" && stack --run >/dev/null 2>&1); eq ovrsub-run $? 0
has ovrsub-ran "$(cat "$tmp/ovrlog")" "OVERRIDDEN"
case "$(cat "$tmp/log")" in *"npm run lint"*) bad "ovrsub ran the built-in";; *) ok;; esac
for okn in 'a/b@c+d.e=true'; do printf '%s\n' "$okn" > "$p/.factory/stack.conf"; (cd "$p" && stack --list >/dev/null 2>&1); eq "name-ok[$okn]" $? 0; done
for badn in '-x=true' 'a b=true' '==true'; do printf '%s\n' "$badn" > "$p/.factory/stack.conf"; (cd "$p" && stack --list >/dev/null 2>&1); eq "name-bad[$badn]" $? 2; done

# HIGH2: only the kit's exact files are excluded; user evals/ and scripts/ code is still checked
p=$(newproj usercode); printf '[tool.ruff]\n[tool.mypy]\n[tool.pytest.ini_options]\n' > "$p/pyproject.toml"
mkdir "$p/evals" "$p/scripts"; echo 'import os' > "$p/evals/x.py"; echo 'def test_a(): pass' > "$p/scripts/test_a.py"
out=$(cd "$p" && stack --list)
case "$out" in *evals*|*"--ignore"*|*.claude*|*.agents*) bad "user dirs excluded: $out";; *) ok;; esac
has kit-exact "$out" "scripts/factory-memory.py,scripts/factory-insights.py,scripts/factory-skills.py,scripts/factory-trace-eval.py,scripts/factory-verify.py"
has kit-mypy-anchor "$out" "^scripts/factory-(memory|insights|skills|trace-eval|verify)\\.py\$"
cat > "$tmp/ruffreal" <<'S'
#!/bin/bash
# stub ruff that reports any unexcluded evals/x.py
case " $* " in *" evals"*) exit 0;; esac
[ -f evals/x.py ] && { echo "evals/x.py: F401" >&2; exit 1; }
exit 0
S
mkdir "$tmp/rf"; cp "$tmp/ruffreal" "$tmp/rf/ruff"; chmod +x "$tmp/rf/ruff"
(cd "$p" && PATH="$tmp/rf:$PATH" stack --run >/dev/null 2>&1); eq user-evals-checked $? 1

# MED3: newline / leading-dash / unsupported names
p=$(newproj oddnames); mkdir -p "$p/-dash" "$p/good"; echo module > "$p/-dash/go.mod"; echo module > "$p/good/go.mod"
mkdir -p "$p/$(printf 'a\nb')"; echo module > "$p/$(printf 'a\nb')/go.mod"; mkdir "$p/sp ace"; echo module > "$p/sp ace/go.mod"
out=$(cd "$p" && stack --list 2>"$tmp/err"); err=$(cat "$tmp/err")
has odd-warn "$err" "unsupported characters"; has odd-dash "$out" "go-vet:-dash	cd ./-dash && go vet"; has odd-good "$out" "go-vet:good"
eq odd-lines "$(printf '%s\n' "$out" | grep -vc '	')" 0
(cd "$p" && stack --run >/dev/null 2>&1); eq odd-run $? 0
# a directory that cannot be entered is a FAIL
p=$(newproj noenter); mkdir "$p/locked"; echo module > "$p/locked/go.mod"
if [ "$(id -u)" != 0 ]; then chmod 000 "$p/locked"; (cd "$p" && stack --run >/dev/null 2>&1); eq noenter-rc $? 1; chmod 755 "$p/locked"; fi

# MED4: cap counts only directories that produce a check; dropped projects fail --require-checks
p=$(newproj capnoise); for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do mkdir "$p/n$i"; echo requests > "$p/n$i/requirements.txt"; done
for i in 1 2 3; do mkdir "$p/z$i"; echo module > "$p/z$i/go.mod"; done
eq cap-noise "$(cd "$p" && stack --list 2>/dev/null | grep -c go-fmt)" 3
p=$(newproj many2); for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do mkdir "$p/s$i"; echo module > "$p/s$i/go.mod"; done
(cd "$p" && stack --list --require-complete >/dev/null 2>&1); eq cap-complete-rc $? 3
(cd "$p" && stack --list >/dev/null 2>&1); eq cap-default-rc $? 0
kit "capreq"; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do mkdir "$p/s$i"; echo module > "$p/s$i/go.mod"; done
out=$(cd "$p" && bash scripts/factory-check.sh 2>&1); eq capreq-default $? 0
out=$(cd "$p" && bash scripts/factory-check.sh --require-checks 2>&1); eq capreq-fail $? 1; has capreq-msg "$out" "detection incomplete"
kit "skipreq"; mkdir -p "$p/.venv/x" "$p/ok"; echo module > "$p/ok/go.mod"; echo '[tool.ruff]' > "$p/.venv/x/pyproject.toml"
out=$(cd "$p" && bash scripts/factory-check.sh --require-checks 2>&1); eq skipreq-fail $? 1; has skipreq-warn "$out" "under a skipped directory"
kit "buildok"; mkdir -p "$p/build" "$p/ok"; echo module > "$p/ok/go.mod"; echo module > "$p/build/go.mod"
out=$(cd "$p" && bash scripts/factory-check.sh --require-checks 2>&1); eq buildok $? 0

# LOW7: --init refuses symlinks (including dangling) and never writes through them
p=$(newproj initlink); ln -s "$tmp/outside" "$p/.factory"
(cd "$p" && stack --init >/dev/null 2>&1); eq initlink-dir $? 1; [ ! -e "$tmp/outside" ] && ok || bad "init wrote through .factory symlink"
p=$(newproj initlink2); mkdir "$p/.factory"; ln -s "$tmp/victim" "$p/.factory/stack.conf"
(cd "$p" && stack --init >/dev/null 2>&1); eq initlink-file $? 1; [ ! -e "$tmp/victim" ] && ok || bad "init wrote through stack.conf symlink"

# LOW8: symlinked manifests are never read (a /dev/zero link must not hang) and are reported
p=$(newproj symman); ln -s /dev/zero "$p/pyproject.toml"; ln -s /dev/zero "$p/requirements.txt"
out=$(cd "$p" && timeout 20 bash "$repo/scripts/factory-stack.sh" --list 2>&1); eq symman-rc $? 0; has symman-warn "$out" "symlinked manifest"
(cd "$p" && stack --list --require-complete >/dev/null 2>&1); eq symman-complete $? 3

# re-review: a name:dir override still runs in its project directory; unreadable directories make detection incomplete
p=$(newproj ovrdir); mkdir -p "$p/web" "$p/.factory"; echo '{"scripts":{"test":"t"}}' > "$p/web/package.json"
printf 'node-test:web=pwd > %s/ovrpwd\n' "$tmp" > "$p/.factory/stack.conf"; : > "$tmp/ovrpwd"
out=$(cd "$p" && stack --list); has ovrdir-list "$out" "cd web && pwd"
(cd "$p" && stack --run >/dev/null 2>&1); eq ovrdir-run $? 0
case "$(cat "$tmp/ovrpwd")" in */ovrdir/web) ok;; *) bad "ovrdir ran in [$(cat "$tmp/ovrpwd")]";; esac
if [ "$(id -u)" != 0 ]; then
  p=$(newproj unread); mkdir -p "$p/secret" "$p/ok"; echo module > "$p/ok/go.mod"; echo module > "$p/secret/go.mod"; chmod 000 "$p/secret"
  out=$(cd "$p" && stack --list --require-complete 2>&1); rc=$?; chmod 755 "$p/secret"
  eq unread-rc $rc 3; has unread-warn "$out" "could not read"
else ok; ok; fi

# first-run friendliness: pytest exit 5 (no tests collected) is a note; node failures hint at install
cat > "$stubs/pytest5" <<'STUB'
#!/bin/bash
exit 5
STUB
p=$(newproj pyfresh); echo '[tool.pytest.ini_options]' > "$p/pyproject.toml"
mkdir -p "$tmp/s5"; cp "$stubs/pytest5" "$tmp/s5/pytest"; chmod +x "$tmp/s5/pytest"
out=$(cd "$p" && PATH="$tmp/s5:$PATH" stack --run 2>&1); eq pytest5-rc $? 0; has pytest5-note "$out" "collected no tests"
p=$(newproj nodefail); echo '{"scripts":{"lint":"x"}}' > "$p/package.json"
out=$(cd "$p" && FAIL_TOOL=npm stack --run 2>&1); eq nodefail-rc $? 1; has nodefail-hint "$out" "the check itself reported"
p=$(newproj pyexit5neg); echo '[tool.pytest.ini_options]' > "$p/pyproject.toml"; echo 'def test_a(): pass' > "$p/test_a.py"
out=$(cd "$p" && PATH="$tmp/s5:$PATH" stack --run 2>&1); eq pytest5-with-tests-rc $? 1
p=$(newproj pyexit5ovr); echo '[tool.pytest.ini_options]' > "$p/pyproject.toml"; mkdir "$p/.factory"; echo 'python-pytest=pytest -q' > "$p/.factory/stack.conf"
out=$(cd "$p" && PATH="$tmp/s5:$PATH" stack --run 2>&1); eq pytest5-override-rc $? 1

# Markdown-only repo gets the docs check; a repo with a real stack does not
p=$(newproj kb); mkdir "$p/scripts"; printf '#!/bin/bash\necho docs-ran >> "%s/docslog"\n' "$tmp" > "$p/scripts/factory-docs.sh"; echo '# KB' > "$p/README.md"
out=$(cd "$p" && stack --list); eq kb-list "$out" "$(printf 'docs\tdocs-links\tbash scripts/factory-docs.sh')"
(cd "$p" && stack --run >/dev/null 2>&1); eq kb-run $? 0; has kb-ran "$(cat "$tmp/docslog")" docs-ran
# the kit's own installed .py scripts must not hide the markdown-only repo
p=$(newproj kbkit); mkdir "$p/scripts"; echo 1 > "$p/scripts/factory-docs.sh"; echo 1 > "$p/scripts/factory-memory.py"; echo '# KB' > "$p/README.md"
out=$(cd "$p" && stack --list); eq kb-kit-scripts "$out" "$(printf 'docs\tdocs-links\tbash scripts/factory-docs.sh')"
p=$(newproj kbsh); mkdir "$p/scripts"; echo 1 > "$p/scripts/factory-docs.sh"; echo 1 > "$p/scripts/factory-memory.py"; echo 1 > "$p/AGENTS.md"; echo 1 > "$p/deploy.sh"; echo '# KB' > "$p/README.md"
case "$(cd "$p" && stack --list)" in *docs-links*) bad kb-with-own-shell-script;; *) ok;; esac
p=$(newproj kbagents); mkdir "$p/scripts"; echo 1 > "$p/scripts/factory-docs.sh"; echo 1 > "$p/AGENTS.md"
case "$(cd "$p" && stack --list)" in *docs-links*) bad kb-only-kit-md;; *) ok;; esac
echo '{"scripts":{"lint":"x"}}' > "$p/package.json"; case "$(cd "$p" && stack --list)" in *docs-links*) bad kb-with-node;; *) ok;; esac
rm "$p/package.json"; mkdir -p "$p/a/b/c/d"; echo '{}' > "$p/a/b/c/d/package.json"; eq kb-deep-manifest "$(cd "$p" && stack --list)" ""
rm -r "$p/a"; echo x > "$p/tool.rb"; touch "$p/Cargo.toml"; eq kb-cargo-norust "$(cd "$p" && stack --list --no-rust)" ""; rm "$p/Cargo.toml"; eq kb-ruby "$(cd "$p" && stack --list)" ""; rm "$p/tool.rb"
mkdir -p "$p/.factory"; echo 'mine=true' > "$p/.factory/stack.conf"; has kb-conf "$(cd "$p" && stack --list)" "mine"; case "$(cd "$p" && stack --list)" in *docs-links*) bad kb-conf-docs;; *) ok;; esac; rm -r "$p/.factory"
eq kb-no-md "$(cd "$p" && stack --list)" ""

p=$(newproj pyexit5neg); echo '[tool.pytest.ini_options]' > "$p/pyproject.toml"; echo 'def test_a(): pass' > "$p/test_a.py"
out=$(cd "$p" && PATH="$tmp/s5:$PATH" stack --run 2>&1); eq pytest5-with-tests-rc $? 1
p=$(newproj pyexit5ovr); echo '[tool.pytest.ini_options]' > "$p/pyproject.toml"; mkdir "$p/.factory"; echo 'python-pytest=pytest -q' > "$p/.factory/stack.conf"
out=$(cd "$p" && PATH="$tmp/s5:$PATH" stack --run 2>&1); eq pytest5-override-rc $? 1

# --- r1 stack fixes ---
# mypy: only when configured; excludes build dirs
p=$(newproj mypycfg); printf '[tool.mypy]\n' > "$p/pyproject.toml"
out=$(cd "$p" && stack --list); has mypy-cfg "$out" "python-mypy"; has mypy-excl-build "$out" "build|dist|"; has mypy-excl-venv "$out" "node_modules|\\.tox"
p=$(newproj mypyini); echo 'x==1' > "$p/requirements.txt"; printf '[mypy]\n' > "$p/setup.cfg"; has mypy-setupcfg "$(cd "$p" && stack --list)" "python-mypy"
# venv: the listed form stays bare; --run uses the venv only when opted in (python-venv=1 or OPEN_FACTORY_VENV=1)
p=$(newproj venvp); printf '[tool.pytest.ini_options]\n' > "$p/pyproject.toml"; mkdir -p "$p/.venv/bin"
printf '#!/bin/bash\necho venv-pytest "$@" >> "${STUB_LOG:-/dev/null}"\n' > "$p/.venv/bin/pytest"; chmod +x "$p/.venv/bin/pytest"
eq venv-list-bare "$(cd "$p" && stack --list | cut -f3)" "pytest"
: > "$tmp/vlog"; out=$(cd "$p" && STUB_LOG="$tmp/vlog" stack --run 2>&1); eq venv-default-rc $? 0
case "$(cat "$tmp/vlog")" in *venv-pytest*) bad venv-default-not-used;; *) ok;; esac; has venv-default-runner "$out" "pytest from PATH"
: > "$tmp/vlog"; out=$(cd "$p" && OPEN_FACTORY_VENV=1 STUB_LOG="$tmp/vlog" stack --run 2>&1); eq venv-env-rc $? 0; has venv-env-used "$(cat "$tmp/vlog")" "venv-pytest"; has venv-env-runner "$out" "virtualenv $p/.venv/bin/pytest"
eq venv-env-list-bare "$(cd "$p" && OPEN_FACTORY_VENV=1 stack --list | cut -f3)" "pytest"
mkdir -p "$p/.factory"; echo 'python-venv=1' > "$p/.factory/stack.conf"
: > "$tmp/vlog"; out=$(cd "$p" && STUB_LOG="$tmp/vlog" stack --run 2>&1); has venv-conf-used "$(cat "$tmp/vlog")" "venv-pytest"
eq venv-conf-not-a-check "$(cd "$p" && stack --list | cut -f2)" "python-pytest"
echo 'python-venv=maybe' > "$p/.factory/stack.conf"; (cd "$p" && stack --list >/dev/null 2>&1); eq venv-conf-bad $? 2
rm -r "$p/.factory"
# allow-list: with a venv present the listed command is still the canonical bare form, so the allow-list keeps it
printf '[tool.ruff]\n' >> "$p/pyproject.toml"; printf '#!/bin/bash\nexit 0\n' > "$p/.venv/bin/ruff"; chmod +x "$p/.venv/bin/ruff"
al=$(cd "$p" && stack --list | bash "$repo/scripts/factory-allowlist.sh" 2>/dev/null); has allow-ruff "$al" "ruff check ."; has allow-pytest "$al" "pytest"
case "$al" in *.venv*) bad allow-no-venv;; *) ok;; esac
# uv projects are unchanged
p=$(newproj uvp); printf '[tool.ruff]\n[tool.uv]\n' > "$p/pyproject.toml"; mkdir -p "$p/.venv/bin"; printf '#!/bin/bash\nexit 0\n' > "$p/.venv/bin/ruff"; chmod +x "$p/.venv/bin/ruff"
has uv-list "$(cd "$p" && OPEN_FACTORY_VENV=1 stack --list | cut -f3)" "uv run --frozen ruff check ."
has uv-runner "$(cd "$p" && OPEN_FACTORY_VENV=1 stack --run 2>&1)" "runner: uv run --frozen"
# opt-in venv in a sub-project falls back to the parent's venv
p=$(newproj venvsub); mkdir -p "$p/.venv/bin" "$p/svc"; printf '[tool.pytest.ini_options]\n' > "$p/svc/pyproject.toml"
printf '#!/bin/bash\necho parent-venv >> "${STUB_LOG:-/dev/null}"\n' > "$p/.venv/bin/pytest"; chmod +x "$p/.venv/bin/pytest"
: > "$tmp/vlog"; (cd "$p" && OPEN_FACTORY_VENV=1 STUB_LOG="$tmp/vlog" stack --run >/dev/null 2>&1); has venv-parent "$(cat "$tmp/vlog")" "parent-venv"
# failing python check: head + tail of the output, the log named, hint on missing module
p=$(newproj noisyp); printf '[tool.pytest.ini_options]\n' > "$p/pyproject.toml"
mkdir -p "$tmp/noisy"; cat > "$tmp/noisy/pytest" <<'STUB'
#!/bin/bash
for n in $(seq 1 40); do echo "noise line $n"; done
echo "ModuleNotFoundError: No module named text_unidecode"
exit 1
STUB
chmod +x "$tmp/noisy/pytest"
out=$(cd "$p" && env -u CI -u GITHUB_ACTIONS PATH="$tmp/noisy:$PATH" bash "$repo/scripts/factory-stack.sh" --run 2>&1); eq noisy-rc $? 1
has noisy-head "$out" "noise line 10"; case "$out" in *"noise line 11"*) bad "noisy-cap: line 11 shown";; *) ok;; esac
has noisy-tail "$out" "No module named text_unidecode"; has noisy-omitted "$out" "line(s) omitted; full log:"; has noisy-hint "$out" "wrong interpreter"
lg=$(printf '%s\n' "$out" | sed -n 's/.*full log: \(.*\)) \.\.\.$/\1/p' | head -1); [ -f "$lg" ] && grep -q "noise line 20" "$lg" && ok || bad "noisy-log [$lg]"
case "$lg" in */0.python-pytest.log) ok;; *) bad "log name has the check index [$lg]";; esac
[ -n "$lg" ] && rm -rf "$(dirname "$lg")"
# --full-output: nothing is cut
out=$(cd "$p" && env -u CI -u GITHUB_ACTIONS PATH="$tmp/noisy:$PATH" bash "$repo/scripts/factory-stack.sh" --run --full-output 2>&1); has full-mid "$out" "noise line 20"; case "$out" in *omitted*) bad full-no-omit;; *) ok;; esac
# CI: the whole log inside a group
out=$(cd "$p" && CI=true PATH="$tmp/noisy:$PATH" stack --run 2>&1); has ci-group "$out" "::group::"; has ci-endgroup "$out" "::endgroup::"; has ci-mid "$out" "noise line 20"
# CI=false / CI=0 are not CI; full-output and CI print everything and save no log directory
out=$(cd "$p" && env -u GITHUB_ACTIONS CI=false PATH="$tmp/noisy:$PATH" bash "$repo/scripts/factory-stack.sh" --run 2>&1); case "$out" in *"::group::"*) bad ci-false-nogroup;; *) ok;; esac
out=$(cd "$p" && env -u GITHUB_ACTIONS CI=0 PATH="$tmp/noisy:$PATH" bash "$repo/scripts/factory-stack.sh" --run 2>&1); case "$out" in *"::group::"*) bad ci-zero-nogroup;; *) ok;; esac
ltmp=$(mktemp -d)
(cd "$p" && env -u GITHUB_ACTIONS CI=true TMPDIR=$ltmp PATH="$tmp/noisy:$PATH" bash "$repo/scripts/factory-stack.sh" --run >/dev/null 2>&1); eq ci-no-logdir "$(ls "$ltmp" | wc -l | tr -d ' ')" 0
(cd "$p" && env -u CI -u GITHUB_ACTIONS TMPDIR=$ltmp PATH="$tmp/noisy:$PATH" bash "$repo/scripts/factory-stack.sh" --run --full-output >/dev/null 2>&1); eq fulloutput-no-logdir "$(ls "$ltmp" | wc -l | tr -d ' ')" 0
rm -rf "$ltmp"
# a passing run leaves no log directories behind; a failing one keeps them (and says where)
ltmp=$(mktemp -d); p2=$(newproj okp); printf '[tool.pytest.ini_options]\n' > "$p2/pyproject.toml"
(cd "$p2" && TMPDIR=$ltmp stack --run >/dev/null 2>&1); eq pass-no-leftovers "$(ls "$ltmp" | wc -l | tr -d ' ')" 0
(cd "$p" && env -u CI -u GITHUB_ACTIONS TMPDIR=$ltmp PATH="$tmp/noisy:$PATH" bash "$repo/scripts/factory-stack.sh" --run >/dev/null 2>&1); eq fail-keeps-log "$(ls "$ltmp" | grep -c factory-stack-logs)" 1
rm -rf "$ltmp"
# two failing checks never share a log name
p=$(newproj twofail); printf '[tool.ruff]\n[tool.pytest.ini_options]\n' > "$p/pyproject.toml"; ltmp=$(mktemp -d)
mkdir -p "$tmp/allfail"; for t in ruff pytest; do printf '#!/bin/bash\necho %s-out\nexit 1\n' $t > "$tmp/allfail/$t"; chmod +x "$tmp/allfail/$t"; done
(cd "$p" && TMPDIR=$ltmp PATH="$tmp/allfail:$PATH" stack --run >/dev/null 2>&1); eq two-logs "$(ls "$ltmp"/factory-stack-logs.*/ | wc -l | tr -d ' ')" 2; rm -rf "$ltmp"
# a log dir that cannot be created: a long failing output is shown whole, with a note
ltmp=$(mktemp -d); mkdir -p "$tmp/nolog"; printf '#!/bin/bash\ncase "$*" in *factory-stack-logs*) exit 1;; esac\nexec "$(PATH=/usr/bin:/bin command -v mktemp)" "$@"\n' > "$tmp/nolog/mktemp"; chmod +x "$tmp/nolog/mktemp"
p3=$(newproj nologp); printf '[tool.pytest.ini_options]\n' > "$p3/pyproject.toml"
out=$(cd "$p3" && env -u CI -u GITHUB_ACTIONS PATH="$tmp/nolog:$tmp/noisy:$PATH" bash "$repo/scripts/factory-stack.sh" --run 2>&1); has nolog-mid "$out" "noise line 20"; has nolog-note "$out" "could not save a log"; rm -rf "$ltmp"
# mktemp failing: output still reaches stderr, no fixed /tmp name
mkdir -p "$tmp/nomk"; printf '#!/bin/bash\nexit 1\n' > "$tmp/nomk/mktemp"; chmod +x "$tmp/nomk/mktemp"
out=$(cd "$p" && PATH="$tmp/nomk:$tmp/allfail:$PATH" stack --run 2>&1); has nomktemp-out "$out" "ruff-out"; has nomktemp-fail "$out" "FAIL: python-ruff exited 1"
# node hint: a TypeScript 'Cannot find module' diagnostic is a code error, not missing dependencies
mkdir -p "$tmp/tsc"; printf '#!/bin/bash\necho "src/a.ts(1,8): error TS2307: Cannot find module ./b or its type declarations."\nexit 2\n' > "$tmp/tsc/npm"; chmod +x "$tmp/tsc/npm"
p=$(newproj tshint); echo '{"scripts":{"typecheck":"tsc"}}' > "$p/package.json"
out=$(cd "$p" && PATH="$tmp/tsc:$PATH" stack --run 2>&1); case "$out" in *"missing dependencies"*) bad node-hint-ts;; *) ok;; esac
printf '#!/bin/bash\necho "Error: Cannot find module typescript"\nexit 1\n' > "$tmp/tsc/npm"
out=$(cd "$p" && PATH="$tmp/tsc:$PATH" stack --run 2>&1); has node-hint-real "$out" "missing dependencies"
# a lint failure is not blamed on dependencies
mkdir -p "$tmp/lint"; printf '#!/bin/bash\necho "src/a.py:1:1: E501 line too long"\nexit 1\n' > "$tmp/lint/ruff"; chmod +x "$tmp/lint/ruff"
p=$(newproj lintfail); printf '[tool.ruff]\n' > "$p/pyproject.toml"
out=$(cd "$p" && PATH="$tmp/lint:$PATH" stack --run 2>&1); has lint-shown "$out" "E501 line too long"; case "$out" in *"not installed"*|*"wrong interpreter"*) bad "lint-misleading-hint";; *) ok;; esac
# go: optional analyzers only when on PATH; stack.conf template documents them. The host's own staticcheck/govulncheck are hidden:
# a PATH of the stubs plus symlinks to every other tool the host has.
clean="$tmp/clean"; mkdir -p "$clean"
IFS=: read -r -a pdirs <<< "/usr/bin:/bin:$PATH"
for d in "${pdirs[@]}"; do [ "$d" = "$stubs" ] && continue; for f in "$d"/*; do b=${f##*/}; case "$b" in staticcheck|govulncheck|gosec) continue;; esac; [ -x "$f" ] && [ ! -e "$clean/$b" ] && ln -s "$f" "$clean/$b"; done; done 2>/dev/null
cpath="$stubs:$clean"
p=$(newproj goopt); echo 'module x' > "$p/go.mod"
out=$(cd "$p" && PATH="$cpath" stack --run 2>&1); has go-skip-note "$out" "go-staticcheck skipped"; has go-skip-note2 "$out" "go-govulncheck skipped"
mkdir -p "$tmp/goa"; for t in staticcheck govulncheck; do printf '#!/bin/bash\necho %s >> "${STUB_LOG:-/dev/null}"\n' $t > "$tmp/goa/$t"; chmod +x "$tmp/goa/$t"; done
out=$(cd "$p" && PATH="$tmp/goa:$cpath" stack --list | cut -f2 | tr '\n' ' '); eq go-optional "$out" "go-fmt go-vet go-test go-staticcheck go-govulncheck "
out=$(cd "$p" && PATH="$tmp/goa:$cpath" stack --list --quick | cut -f2 | tr '\n' ' '); eq go-optional-quick "$out" "go-fmt go-vet go-staticcheck "
out=$(cd "$p" && PATH="$cpath" stack --list | cut -f2 | tr '\n' ' '); eq go-hidden "$out" "go-fmt go-vet go-test "
(cd "$p" && stack --init >/dev/null); has conf-template "$(cat "$p/.factory/stack.conf")" "go-gosec"; has conf-race "$(cat "$p/.factory/stack.conf")" "-race"

# --- repo root resolution: a subdirectory (or a relative script path) must not give a false green
kit "subdir"; echo module > "$p/go.mod"; mkdir -p "$p/pkg/deep"
(cd "$p" && git init -q && git add -A && git -c user.email=a@b -c user.name=n commit -qm i)
out=$(cd "$p/pkg/deep" && bash ../../scripts/factory-check.sh 2>&1); rc=$?
eq subdir-check-rc $rc 0; has subdir-check-ran "$out" "== stacks"; has subdir-check-ok "$out" "factory-check: ok"
case "$out" in *NOTHING*) bad "subdir false green";; *) ok;; esac
out=$(cd "$p/pkg/deep" && FAIL_TOOL=go bash ../../scripts/factory-check.sh 2>&1); eq subdir-check-fail $? 1
eq subdir-stack-list "$(cd "$p/pkg" && bash ../scripts/factory-stack.sh --list 2>/dev/null | cut -f2 | tr '\n' ' ')" "go-fmt go-vet go-test "
printf 'x-test=echo hi\n' > "$tmp/rel.conf"; cp "$tmp/rel.conf" "$p/pkg/rel.conf"
has subdir-config-rel "$(cd "$p/pkg" && bash ../scripts/factory-stack.sh --list --config rel.conf 2>/dev/null)" "x-test"
# a project holding its own kit copy in a subdirectory stays its own root
mkdir -p "$p/sub/scripts"; cp "$repo/scripts/factory-stack.sh" "$p/sub/scripts/"; echo module > "$p/sub/go.mod"
eq subdir-own-kit "$(cd "$p/sub" && bash scripts/factory-stack.sh --list 2>/dev/null | cut -f2 | head -1)" "go-fmt"
# no stack at the root of a git repo: still reported loudly, rc unchanged
kit "nostack git"; (cd "$p" && git init -q); out=$(cd "$p" && bash scripts/factory-check.sh 2>&1); eq nostack-git-rc $? 0; has nostack-git "$out" "NOTHING CHECKED"

# --- Rust: cargo test is a default check (not --quick); autotests=false registration check
p=$(newproj rs-test); printf '[package]\nname="x"\nversion="0.1.0"\n' > "$p/Cargo.toml"
has rust-test-row "$(cd "$p" && stack --list)" "rust	rust-test	cargo test --workspace"
eq rust-quick-no-test "$(cd "$p" && stack --list --quick | cut -f2 | tr '\n' ' ')" "rust-fmt "
eq rust-no-reg-row "$(cd "$p" && stack --list | cut -f2 | tr '\n' ' ')" "rust-fmt rust-clippy rust-test "
printf '[package]\nname="x"\nversion="0.1.0"\nautotests = false\n\n[[test]]\nname = "a"\npath = "tests/a.rs"\n\n[[test]]\nname = "dir"\n' > "$p/Cargo.toml"
mkdir -p "$p/tests/dir" "$p/tests/helpers"; : > "$p/tests/a.rs"; : > "$p/tests/dir/main.rs"; : > "$p/tests/helpers/mod.rs"
has rust-reg-row "$(cd "$p" && stack --list)" "rust-test-registration"
out=$(cd "$p" && stack --check-rust-tests 2>&1); eq rust-reg-ok $? 0
: > "$p/tests/new.rs"; out=$(cd "$p" && stack --check-rust-tests 2>&1); eq rust-reg-fail $? 1; has rust-reg-names "$out" "tests/new.rs"
case "$out" in *tests/a.rs*|*tests/dir*) bad "registered tests reported";; *) ok;; esac
printf '[package]\nname="x"\nautotests = false\n\n[[test]]\nname = "new"\n[[test]]\nname = "a"\n[[test]]\nname = "dir"\n' > "$p/Cargo.toml"; (cd "$p" && stack --check-rust-tests >/dev/null 2>&1); eq rust-reg-byname $? 0
printf '[package]\nname="x"\n\n[lib]\nautotests = false\n' > "$p/Cargo.toml"; eq rust-reg-notpkg "$(cd "$p" && stack --list | cut -f2 | tr '\n' ' ')" "rust-fmt rust-clippy rust-test "
printf '[package]\nname="x"\nautotests = false\n' > "$p/Cargo.toml"; (cd "$p" && stack --check-rust-tests >/dev/null 2>&1); eq rust-reg-fails-unregistered $? 1

# --- python-mypy: plain `mypy` when the config sets `files`
p=$(newproj mypyf); printf '[tool.mypy]\nfiles = ["src"]\n' > "$p/pyproject.toml"
has mypy-files-pyproject "$(cd "$p" && stack --list | cut -f3)" "mypy --exclude"
case "$(cd "$p" && stack --list | cut -f3)" in *"mypy ."*) bad "mypy . with files set";; *) ok;; esac
printf '[tool.mypy]\nstrict = true\n[tool.other]\nfiles = 1\n' > "$p/pyproject.toml"; has mypy-nofiles "$(cd "$p" && stack --list | cut -f3)" "mypy . --exclude"
printf '[mypy]\nfiles=pkg\n' > "$p/mypy.ini"; echo requests > "$p/requirements.txt"; rm "$p/pyproject.toml"; has mypy-files-ini "$(cd "$p" && stack --list | cut -f3)" "mypy --exclude"
rm "$p/mypy.ini"; printf '[mypy]\n# files = x\nstrict = true\n' > "$p/setup.cfg"; has mypy-comment "$(cd "$p" && stack --list | cut -f3)" "mypy . --exclude"
printf '[mypy]\nfiles = a, b\n' > "$p/setup.cfg"; l=$(cd "$p" && stack --list)
al=$(printf '%s\n' "$l" | bash "$repo/scripts/factory-allowlist.sh" 2>/dev/null); eq mypy-allow "$(printf '%s\n' "$al" | grep -c '^mypy')" 2; has mypy-allow-plain "$al" "mypy"
# --init template carries the opt-in clippy example
p=$(newproj initc); (cd "$p" && stack --init >/dev/null); has init-clippy "$(cat "$p/.factory/stack.conf")" "# rust-clippy=cargo clippy --lib --tests -- -D warnings"

# factory-check runs cargo test (stub cargo) and honours a rust-clippy override from stack.conf
cs="$tmp/cargostub"; mkdir -p "$cs"; printf '#!/bin/bash\necho "cargo $*" >> "$STUB_LOG"\nexit 0\n' > "$cs/cargo"; chmod +x "$cs/cargo"
kit "rs gate"; printf '[package]\nname="x"\nversion="0.1.0"\n' > "$p/Cargo.toml"; mkdir "$p/src"; echo 'fn main() {}' > "$p/src/main.rs"
: > "$tmp/cl"; (cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh >/dev/null 2>&1); eq rs-gate-rc $? 0
has rs-gate-test "$(cat "$tmp/cl")" "cargo test --workspace"; has rs-gate-clippy "$(cat "$tmp/cl")" "--all-targets"
: > "$tmp/cl"; (cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh --quick >/dev/null 2>&1)
case "$(cat "$tmp/cl")" in *"cargo test"*|*clippy*) bad "quick ran test/clippy";; *) ok;; esac
mkdir "$p/.factory"; printf 'rust-clippy=cargo clippy --lib --tests -- -D warnings\n' > "$p/.factory/stack.conf"
: > "$tmp/cl"; (cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh >/dev/null 2>&1)
has rs-clippy-override "$(cat "$tmp/cl")" "cargo clippy --lib --tests"
printf '[package]\nname="x"\nautotests = false\n' > "$p/Cargo.toml"; mkdir "$p/tests"; : > "$p/tests/lost.rs"
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh 2>&1); eq rs-autotests-rc $? 1; has rs-autotests "$out" "tests/lost.rs"

# --- H1: the root jump happens only for a script that lives inside the repo, and never with --no-root
kit "noroot"; echo module > "$p/go.mod"; mkdir -p "$p/pkg/deep"; echo module > "$p/pkg/deep/go.mod"
(cd "$p" && git init -q && git add -A && git -c user.email=a@b -c user.name=n commit -qm i)
eq noroot-injrepo-jumps "$(cd "$p/pkg/deep" && bash ../../scripts/factory-stack.sh --list 2>/dev/null | cut -f2 | grep -c ':pkg/deep')" 3
eq noroot-flag "$(cd "$p/pkg/deep" && bash ../../scripts/factory-stack.sh --list --no-root 2>/dev/null | cut -f2 | tr '\n' ' ')" "go-fmt go-vet go-test "
mkdir -p "$tmp/outkit"; cp "$repo/scripts/factory-stack.sh" "$tmp/outkit/"
eq noroot-outside-script "$(cd "$p/pkg/deep" && bash "$tmp/outkit/factory-stack.sh" --list 2>/dev/null | cut -f2 | tr '\n' ' ')" "go-fmt go-vet go-test "
(cd "$p/pkg/deep" && bash "$tmp/outkit/factory-stack.sh" --init >/dev/null 2>&1); [ -f "$p/pkg/deep/.factory/stack.conf" ] && [ ! -e "$p/.factory/stack.conf" ] && ok || bad "init outside script wrote outside the project"
# M2: the nearest directory holding a kit copy is the root; a kit above a Rust project leaves the gate in that project
mkdir -p "$p/sub/scripts" "$p/sub/a/b"; cp "$repo/scripts/factory-check.sh" "$repo/scripts/factory-stack.sh" "$p/sub/scripts/"; echo module > "$p/sub/go.mod"
out=$(cd "$p/sub/a/b" && bash ../../../scripts/factory-check.sh --quick 2>&1); has walk-nearest-kit "$out" "running from the project root $(cd "$p/sub" && pwd -P)"
kit "exroot"; mkdir -p "$p/examples/ex/src"; printf '[package]\nname="x"\nversion="0.1.0"\n' > "$p/examples/ex/Cargo.toml"; echo 'fn main() {}' > "$p/examples/ex/src/main.rs"
(cd "$p" && git init -q && git add -A && git -c user.email=a@b -c user.name=n commit -qm i)
: > "$tmp/cl"; out=$(cd "$p/examples/ex" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash ../../scripts/factory-check.sh --all 2>&1); eq example-style-rc $? 0
has example-style-cargo "$(cat "$tmp/cl")" "cargo test --workspace"; case "$out" in *"running from"*) bad "example-style run jumped to the toplevel";; *) ok;; esac
# M3: a rust-* override does not come back as a custom row under --no-rust (factory-check --quick, the Stop hook)
kit "rs ov"; printf '[package]\nname="x"\n' > "$p/Cargo.toml"; mkdir "$p/.factory"; printf 'rust-clippy=cargo clippy --lib\nrust-test=echo t\nrust-fmt=echo f\nmy-check=echo c\n' > "$p/.factory/stack.conf"
eq norust-override "$(cd "$p" && stack --list --no-rust --quick | cut -f2 | tr '\n' ' ')" "my-check "
eq rust-override-listed "$(cd "$p" && stack --list | cut -f2 | tr '\n' ' ')" "rust-fmt rust-clippy rust-test my-check "
: > "$tmp/cl"; mkdir -p "$p/src"; echo 'fn main() {}' > "$p/src/main.rs"; out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh --quick 2>&1)
case "$out" in *"== stacks (1 check"*) ok;; *) bad "quick with rust override: $out";; esac; case "$(cat "$tmp/cl")" in *clippy*|*"cargo test"*) bad "quick ran an overridden rust row";; *) ok;; esac
# M4/L1: helper modules a registered test includes are covered; a name next to a path does not cover tests/NAME.rs; opt-out through stack.conf
p=$(newproj rs-mod); printf '[package]\nname="x"\nautotests = false\n\n[[test]]\nname = "a"\npath = "./tests/a.rs"\n' > "$p/Cargo.toml"
mkdir -p "$p/tests/common" "$p/tests/support"; printf 'mod util;\nmod common;\n#[path = "support/s.rs"]\nmod s;\n' > "$p/tests/a.rs"
: > "$p/tests/util.rs"; : > "$p/tests/common/mod.rs"; : > "$p/tests/support/s.rs"
(cd "$p" && stack --check-rust-tests >/dev/null 2>&1); eq rs-mod-covered $? 0
: > "$p/tests/loose.rs"; out=$(cd "$p" && stack --check-rust-tests 2>&1); eq rs-mod-loose $? 1; has rs-mod-loose-name "$out" "tests/loose.rs"
printf '[package]\nname="x"\nautotests = false\n\n[[test]]\nname = "loose"\npath = "tests/a.rs"\n' > "$p/Cargo.toml"
out=$(cd "$p" && stack --check-rust-tests 2>&1); eq rs-name-with-path $? 1; has rs-name-with-path-msg "$out" "tests/loose.rs"
mkdir "$p/.factory"; printf 'rust-test-registration=true\n' > "$p/.factory/stack.conf"
has rs-reg-override-row "$(cd "$p" && stack --list)" "rust-test-registration	true"
kit "rs regov"; cp -r "$p/tests" "$p/Cargo.toml" "$p/.factory" "$tmp/rs-mod/" 2>/dev/null; cp -r "$tmp/rs-mod/tests" "$tmp/rs-mod/Cargo.toml" "$tmp/rs-mod/.factory" "$p/"; mkdir -p "$p/src"; echo 'fn main() {}' > "$p/src/main.rs"
: > "$tmp/cl"; (cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh >/dev/null 2>&1); eq rs-reg-override-gate $? 0
# M5: a changed Cargo.toml alone puts the Rust gate in scope (--changed); the registration check runs without Rust files in scope
kit "rs manifest"; printf '[package]\nname="x"\nversion="0.1.0"\n' > "$p/Cargo.toml"; mkdir "$p/src"; echo 'fn main() {}' > "$p/src/main.rs"
(cd "$p" && git init -q -b main && git add -A && git -c user.email=a@b -c user.name=n commit -qm i); printf '# c\n' >> "$p/Cargo.toml"
: > "$tmp/cl"; (cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh --changed HEAD >/dev/null 2>&1); has rs-manifest-scope "$(cat "$tmp/cl")" "cargo fmt"
printf '[package]\nname="x"\nautotests = false\n' > "$p/Cargo.toml"; mkdir "$p/tests"; : > "$p/tests/lost.rs"; (cd "$p" && git add -A && git -c user.email=a@b -c user.name=n commit -qm l)
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh --changed HEAD 2>&1); eq rs-reg-no-scope $? 1; has rs-reg-no-scope-msg "$out" "tests/lost.rs"
# H1: the installer's --init into a subdirectory of a git repo that also holds the kit source writes only inside the target
ig="$tmp/instrepo"; rm -rf "$ig"; mkdir -p "$ig/a/b/c"; (cd "$repo" && tar --exclude=.git -cf - .) | (mkdir -p "$ig/kit" && cd "$ig/kit" && tar -xf -)
(cd "$ig" && git init -q); echo module > "$ig/a/b/c/go.mod"
bash "$ig/kit/install.sh" --tool claude "$ig/a/b/c" >/dev/null 2>&1
[ -f "$ig/a/b/c/.factory/stack.conf" ] && [ ! -e "$ig/.factory" ] && [ ! -e "$ig/a/.factory" ] && ok || bad "installer --init wrote outside the target subdirectory"
# L5: only the first mypy config that has the section counts (mypy.ini, .mypy.ini, pyproject.toml, setup.cfg)
p=$(newproj mypyorder); printf '[tool.mypy]\nfiles = ["src"]\n' > "$p/pyproject.toml"; printf '[mypy]\nstrict = true\n' > "$p/mypy.ini"
has mypy-order-ini "$(cd "$p" && stack --list | cut -f3)" "mypy . --exclude"
rm "$p/mypy.ini"; printf '[mypy]\nstrict = true\n' > "$p/setup.cfg"; has mypy-order-pyproject "$(cd "$p" && stack --list | cut -f3)" "mypy --exclude"

# R2 M1: a malformed rust-* line is still rejected under --no-rust, and factory-check fails (not green) on it
kit "rs bad"; printf '[package]\nname="x"\n' > "$p/Cargo.toml"; mkdir -p "$p/.factory" "$p/src"; echo 'fn main() {}' > "$p/src/main.rs"
printf 'rust-clippy=\n' > "$p/.factory/stack.conf"
(cd "$p" && stack --list --no-rust >/dev/null 2>&1); eq norust-empty-rc $? 2
printf 'rust-test=a\tb\n' > "$p/.factory/stack.conf"; (cd "$p" && stack --list --no-rust >/dev/null 2>&1); eq norust-tab-rc $? 2
printf 'rust-test-registration=\n' > "$p/.factory/stack.conf"
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --quick 2>&1); eq check-badconf-rc $? 1; has check-badconf-msg "$out" "could not read its configuration"
# R2 M2: nested crate only (no root Cargo.toml): a rust-* override stays a row under --no-rust
p=$(newproj nested-rs); mkdir -p "$p/app" "$p/.factory"; printf '[package]\nname="x"\n' > "$p/app/Cargo.toml"; printf 'rust-test=cd app && cargo test\n' > "$p/.factory/stack.conf"
eq nested-rust-override "$(cd "$p" && stack --list --no-rust | cut -f2)" "rust-test"
# R2 M2: a rust-fmt override is honoured by factory-check
kit "rs fmtov"; printf '[package]\nname="x"\n' > "$p/Cargo.toml"; mkdir -p "$p/.factory" "$p/src"; echo 'fn main() {}' > "$p/src/main.rs"; printf 'rust-fmt=echo FMT-OVERRIDE\n' > "$p/.factory/stack.conf"
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --quick 2>&1); has rust-fmt-override "$out" "FMT-OVERRIDE"
# R2 L3: a [[test]] path that escapes the crate does not cover anything
p=$(newproj rs-esc); printf '[package]\nname="x"\nautotests = false\n\n[[test]]\nname = "a"\npath = "../a.rs"\n' > "$p/Cargo.toml"; mkdir "$p/tests"; : > "$p/tests/lost.rs"; : > "$tmp/a.rs"
out=$(cd "$p" && stack --check-rust-tests 2>&1); eq rs-escape-rc $? 1; has rs-escape-msg "$out" "tests/lost.rs"

# R1 #1: pytest detected from tox.ini, a singular test/ dir, *_test.py; a bare tests/ in a Cargo.toml repo still does not count
p=$(newproj py-tox); printf '[project]\nname="x"\n' > "$p/pyproject.toml"; printf '[tox]\nenvlist=py\n[testenv]\ncommands = pytest\n' > "$p/tox.ini"
eq py-tox "$(cd "$p" && stack --list | cut -f2)" "python-pytest"
p=$(newproj py-test-dir); printf '[project]\nname="x"\n' > "$p/pyproject.toml"; mkdir "$p/test"; : > "$p/test/test_a.py"
eq py-test-singular "$(cd "$p" && stack --list | cut -f2)" "python-pytest"
p=$(newproj py-suffix); printf '[project]\nname="x"\n' > "$p/pyproject.toml"; mkdir "$p/tests"; : > "$p/tests/a_test.py"
eq py-suffix "$(cd "$p" && stack --list | cut -f2)" "python-pytest"
p=$(newproj py-notests); printf '[project]\nname="x"\n' > "$p/pyproject.toml"; printf '[testenv]\ncommands = make\n' > "$p/tox.ini"; mkdir "$p/test"; : > "$p/test/helper.py"
eq py-no-evidence "$(cd "$p" && stack --list | cut -f2)" ""
p=$(newproj py-cargo); printf '[project]\nname="x"\n' > "$p/pyproject.toml"; printf '[package]\nname="x"\n' > "$p/Cargo.toml"; mkdir "$p/tests"; : > "$p/tests/test_a.py"
eq py-cargo-tests "$(cd "$p" && stack --list --no-rust | cut -f2)" ""

# R1 #4: no awk warnings from stack detection (mypy config parsing)
p=$(newproj awkwarn); printf '[tool.mypy]\nfiles = ["src"]\n' > "$p/pyproject.toml"
out=$(cd "$p" && stack --list 2>&1 >/dev/null); eq awk-warning "$out" ""

# R1 #2/#3: the panic scan skips untracked node_modules; a failing check is named in the summary
kit "nodepanic"; git -C "$p" init -q; echo '{"scripts":{"test":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"
mkdir -p "$p/node_modules/dep/src"; printf 'fn f() { None::<u8>.unwrap(); }\n' > "$p/node_modules/dep/src/lib.rs"
mkdir -p "$p/.venv/lib/site-packages/x" "$p/vendor"; cp "$p/node_modules/dep/src/lib.rs" "$p/vendor/v.rs"; cp "$p/vendor/v.rs" "$p/.venv/lib/site-packages/x/y.rs"
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" bash scripts/factory-check.sh 2>&1); eq node-rs-skip-rc $? 0
case "$out" in *"panic scan"*) bad "panic scan ran on third-party Rust: $out";; *) ok;; esac
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh 2>&1); eq named-fail-rc $? 1; has named-fail "$out" "FAILED: node-test"
mkdir -p "$p/src"; printf 'fn f() { None::<u8>.unwrap(); }\n' > "$p/src/a.rs"
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh 2>&1); has named-two "$out" "FAILED: panic-scan, node-test"

# R1 #6: --baseline-ref: a lint failure that already exists at REF is excused loudly; one that does not exist there still fails
cm() { git -C "$p" add -A; git -C "$p" -c user.email=a@b -c user.name=n commit -qm "${1:-c}"; }
chk() { (cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" "$@" 2>&1); }
kit "baseline"; git -C "$p" init -q; echo '{"scripts":{"lint":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"
cm base; echo 'x' > "$p/new.txt"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq baseline-same-rc $? 0; has baseline-warn "$out" "PRE-EXISTING at HEAD~1"
eq baseline-last-line "$(printf '%s\n' "$out" | tail -n 1)" "factory-check: OK (with pre-existing failures)"
printf "%s\n" "$out" > "$tmp/exc.out"; case "$out" in *FAILED*) bad "baseline excused run printed FAILED: $(grep -n FAILED "$tmp/exc.out")";; *) ok;; esac
has baseline-sha "$out" "($(git -C "$p" rev-parse HEAD~1 | cut -c1-12))"; has baseline-tail "$out" "baseline output at HEAD~1"
eq baseline-wt-clean "$(git -C "$p" worktree list | wc -l | tr -d ' ')" 1
eq baseline-tmp-clean "$(ls -d "$tmp"/factory-baseline.* 2>/dev/null | wc -l | tr -d ' ')" 0
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh 2>&1); eq baseline-off-rc $? 1
# tests are never excused, even when they fail at REF too
kit "baseline-t"; git -C "$p" init -q; echo '{"scripts":{"test":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"
cm base; echo x > "$p/n.txt"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq baseline-test-rc $? 1; has baseline-test "$out" "FAILED: node-test"
# partial reproduction: lint+format both fail now, only lint failed at REF (format script added later) -> fails
kit "baseline-p"; git -C "$p" init -q; echo '{"scripts":{"lint":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"
cm base; echo '{"scripts":{"lint":"x","format:check":"f"}}' > "$p/package.json"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq baseline-partial-rc $? 1; has baseline-notdet "$out" "check node-format-check not detected at HEAD~1"
eq baseline-partial-wt "$(git -C "$p" worktree list | wc -l | tr -d ' ')" 1
# the check passes at REF (the failing check did not exist there): the run fails
kit "baseline2"; git -C "$p" init -q; echo '{"scripts":{"lint":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"
cm base; mkdir -p "$p/.factory"; echo 'boom=exit 1' > "$p/.factory/stack.conf"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq baseline-passes-rc $? 1; has baseline-passes "$out" "FAILED: boom"
[ "$(git -C "$p" worktree list | wc -l | tr -d ' ')" = 1 ] && ok || bad "baseline worktree not removed"
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref nosuchref 2>&1); eq baseline-badref-rc $? 1
# panic-scan red at REF and a new panic now: never excused
kit "baseline-ps"; git -C "$p" init -q; mkdir -p "$p/src"; printf 'fn f() { None::<u8>.unwrap(); }\n' > "$p/src/a.rs"
cm base; printf 'fn g() { None::<u8>.unwrap(); }\n' >> "$p/src/a.rs"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq baseline-panic-rc $? 1; has baseline-panic "$out" "panic-scan"
# max-allow is never excused
kit "baseline-ma"; git -C "$p" init -q; mkdir -p "$p/src"; printf '// factory:allow-panic reason\nfn f() {}\n' > "$p/src/a.rs"
cm base; echo x > "$p/n.txt"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --max-allow 0 --baseline-ref HEAD~1 2>&1); eq baseline-maxallow-rc $? 1; has baseline-maxallow "$out" "max-allow"
# R2 #3: a TRACKED .rs under dist/ is project source and is scanned in --changed mode; an untracked one is not
kit "tracked-dist"; git -C "$p" init -q; mkdir -p "$p/src/dist"; echo 'fn ok() {}' > "$p/src/dist/x.rs"; cm base
git -C "$p" branch -M main; printf 'fn f() { None::<u8>.unwrap(); }\n' > "$p/src/dist/x.rs"
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --changed main 2>&1); eq tracked-dist-rc $? 1; has tracked-dist "$out" "FAILED: panic-scan"
cm next; mkdir -p "$p/dist"; printf 'fn f() { None::<u8>.unwrap(); }\n' > "$p/dist/u.rs"
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --changed HEAD 2>&1); eq untracked-dist-rc $? 0
# R2 #4: factory-stack exiting non-zero without naming a check is marked stack-run
kit "stackrun"; git -C "$p" init -q; echo '{"scripts":{"lint":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"
printf '#!/bin/bash\nexit 1\n' > "$p/scripts/factory-stack.sh.new"; cat "$repo/scripts/factory-stack.sh" > "$p/scripts/real-stack.sh"
cat > "$p/scripts/factory-stack.sh" <<'WRAP'
#!/bin/bash
case " $* " in *" --run "*) exit 1;; esac
exec bash "$(dirname "$0")/real-stack.sh" "$@"
WRAP
rm -f "$p/scripts/factory-stack.sh.new"
printf 'fn f() { None::<u8>.unwrap(); }\n' > "$p/a.rs"
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh 2>&1); eq stackrun-rc $? 1; has stackrun "$out" "stack-run"
# missing tool (rc 127) is a non-excusable tool-missing failure
kit "toolmiss"; git -C "$p" init -q; echo 'lintx=nosuchtool-xyz' > /dev/null; mkdir -p "$p/.factory"; echo 'lint=nosuchtool-xyz --check' > "$p/.factory/stack.conf"
cm base; echo x > "$p/n.txt"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq toolmissing-rc $? 1; has toolmissing "$out" "tool-missing"

# baseline hardening: custom names never excused; a full SHA resolves only as an object; a ref named like a SHA is refused
kit "baseline-c"; git -C "$p" init -q; mkdir -p "$p/.factory"; echo 'my-lint=echo "a.txt:1:1: E1 bad"; exit 1' > "$p/.factory/stack.conf"
cm base; echo x > "$p/n.txt"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq baseline-custom-rc $? 1
kit "baseline-sha"; git -C "$p" init -q; echo '{"scripts":{"lint":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"
cm base; echo x > "$p/n.txt"; cm next
sha=$(git -C "$p" rev-parse HEAD~1)
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh --baseline-ref "$sha" 2>&1); eq baseline-sha-rc $? 0
git -C "$p" tag "$(git -C "$p" rev-parse HEAD)" HEAD~1 2>/dev/null
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh --baseline-ref "$(git -C "$p" rev-parse HEAD)" 2>&1); eq baseline-shaname-rc $? 1; has baseline-shaname "$out" "a ref has that name"
# tracked .rs under node_modules is scanned; untracked is skipped
kit "nm-rs"; git -C "$p" init -q; mkdir -p "$p/node_modules/x" "$p/node_modules/y"
printf 'fn f() { None::<u8>.unwrap(); }\n' > "$p/node_modules/x/a.rs"; git -C "$p" add -f node_modules/x/a.rs; cm base
printf 'fn f() { None::<u8>.unwrap(); }\n' > "$p/node_modules/y/b.rs"
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh 2>&1); has nm-tracked "$out" "node_modules/x/a.rs"; case "$out" in *node_modules/y/b.rs*) bad "untracked node_modules .rs scanned";; *) ok;; esac

# R6 #1: --baseline-ref excuses by finding (file + rule + message, line/col ignored), not by check name
rs_=$(mktemp -d "$tmp/rstub.XXXXXX"); printf '#!/bin/bash\ncat ruff.out 2>/dev/null; exit 3\n' > "$rs_/ruff"; chmod +x "$rs_/ruff"
rkit() { kit "$1"; git -C "$p" init -q; printf '[tool.ruff]\nline-length = 100\n' > "$p/pyproject.toml"; printf 'a.py:3:1: E402 module import not at top\n' > "$p/ruff.out"; cm base; }
rchk() { (cd "$p" && PATH="$rs_:$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); }
rkit "rb-same"; printf 'a.py:9:5: E402 module import not at top\n' > "$p/ruff.out"; cm next
out=$(rchk); eq rb-shifted-rc $? 0; has rb-shifted "$out" "PRE-EXISTING"
rkit "rb-new"; printf 'a.py:3:1: E402 module import not at top\nb.py:1:1: F401 unused import\n' > "$p/ruff.out"; cm next
out=$(rchk); eq rb-newrule-rc $? 1; has rb-newrule "$out" "new finding(s) not present"; has rb-newrule-which "$out" "b.py|F401"
rkit "rb-diffrule"; printf 'a.py:3:1: F841 local variable unused\n' > "$p/ruff.out"; cm next
out=$(rchk); eq rb-diffrule-rc $? 1
rkit "rb-full"; printf 'E402 Module level import not at top of file\n --> a.py:3:1\n' > "$p/ruff.out"; cm base2; printf 'E402 Module level import not at top of file\n --> a.py:8:1\n' > "$p/ruff.out"; cm next
out=$(rchk); eq rb-fullfmt-rc $? 0
rkit "rb-unparse"; printf 'something went wrong\n' > "$p/ruff.out"; cm next
out=$(rchk); eq rb-unparse-rc $? 1; has rb-unparse "$out" "could not parse"

# R7 (round 6 review): baseline compares complete, per-check, multiset findings
bkit() { kit "$1"; git -C "$p" init -q; mkdir -p "$p/.factory"
  printf 'lint-a=cat a.out; exit 1\nlint-b=cat b.out; exit 1\nbaseline-excusable=lint-a,lint-b\n' > "$p/.factory/stack.conf"; printf 'src/x.js:1:1: E1 bad\n' > "$p/a.out"; printf 'src/y.js:1:1: E2 worse\n' > "$p/b.out"; }
bchk() { (cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); }
# H1: >60 findings (output capped at 10+15 lines by default), a new one in the middle
bkit "bh1"; : > "$p/a.out"; for n in $(seq 1 80); do printf 'src/f%03d.js:1:1: E1 bad\n' "$n" >> "$p/a.out"; done; cm base
{ for n in $(seq 1 40); do printf 'src/f%03d.js:1:1: E1 bad\n' "$n" ; done; printf 'src/NEW.js:1:1: E9 new in the middle\n'; for n in $(seq 41 80); do printf 'src/f%03d.js:1:1: E1 bad\n' "$n"; done; } > "$p/a.out"; cm next
out=$(bchk); eq bh1-mid-rc $? 1; has bh1-mid "$out" "src/NEW.js"
bkit "bh1b"; : > "$p/a.out"; for n in $(seq 1 80); do printf 'src/f%03d.js:1:1: E1 bad\n' "$n" >> "$p/a.out"; done; cm base; printf 'x\n' > "$p/touch"; cm next
out=$(bchk); eq bh1-same-rc $? 0; has bh1-same "$out" "PRE-EXISTING"
# H2: a new TS-style line in a second check that already has a parsed finding; prettier [error]; unrecognised line
bkit "bh2a"; cm base; printf 'src/y.js:1:1: E2 worse\nsrc/a.ts(3,5): error TS2322: Type bad\n' > "$p/b.out"; cm next
out=$(bchk); eq bh2-ts-rc $? 1; has bh2-ts "$out" "src/a.ts"
bkit "bh2b"; cm base; printf 'src/y.js:1:1: E2 worse\n[error] b.js: SyntaxError: Unexpected token (3:5)\n' > "$p/b.out"; cm next
out=$(bchk); eq bh2-prettier-rc $? 1; has bh2-prettier "$out" "b.js"
bkit "bh2c"; cm base; printf 'src/y.js:1:1: E2 worse\nsomething unrecognised blew up\n' > "$p/b.out"; cm next
out=$(bchk); eq bh2-unrec-rc $? 1; has bh2-unrec "$out" "something unrecognised"
bkit "bh2d"; cm base; printf 'src/y.js:9:9: E2 worse\nsrc/x.js:4:4: E1 bad\n' > "$p/b.out"; cm next   # same finding in lint-b masked by lint-a at the baseline
out=$(bchk); eq bh2-mask-rc $? 1; has bh2-mask "$out" "lint-b|F|src/x.js"
bkit "bh2e"; printf 'weird\n' > "$p/b.out"; cm base; printf 'weird\n' > "$p/b.out"; printf 'x\n' > "$p/touch"; cm next   # no parsed finding in a failed check: never excused
out=$(bchk); eq bh2-noparse-rc $? 1; has bh2-noparse "$out" "could not parse"
# M7: skip rules are scoped: a phpcs-style table row or a bullet finding in a custom check is a finding; ruff gutters are skipped only inside a block
bkit "bm7a"; cm base; printf 'src/x.js:1:1: E1 bad\n20 | ERROR | Missing doc comment\n' > "$p/a.out"; cm next
out=$(bchk); eq bm7-phpcs-rc $? 1; has bm7-phpcs "$out" "ERROR | Missing doc comment"
bkit "bm7b"; cm base; printf 'src/x.js:1:1: E1 bad\n - unused variable foo\n' > "$p/a.out"; cm next
out=$(bchk); eq bm7-bullet-rc $? 1; has bm7-bullet "$out" "unused variable foo"
bkit "bm7c"; printf 'src/x.js:1:1: E1 bad\n20 | ERROR | Missing doc comment\n' > "$p/a.out"; cm base; printf 'x\n' > "$p/touch"; cm next
out=$(bchk); eq bm7-same-rc $? 0
rkit "rb-gutter"; printf 'E402 Module level import not at top of file\n --> a.py:3:1\n  |\n3 | import os\n  | ^^^^^^^^^\n  |\nhelp: move it\n' > "$p/ruff.out"; cm base2
printf 'E402 Module level import not at top of file\n --> a.py:8:1\n   |\n 8 | import sys\n   | ^^^^^^^^^^\n   |\nhelp: move it\n\nFound 1 error.\n' > "$p/ruff.out"; cm next
out=$(rchk); eq rb-gutter-rc $? 0; has rb-gutter "$out" "PRE-EXISTING"
# M1: a second identical finding in the same file is new
bkit "bm1"; cm base; printf 'src/x.js:1:1: E1 bad\nsrc/x.js:5:2: E1 bad\n' > "$p/a.out"; cm next
out=$(bchk); eq bm1-dup-rc $? 1; has bm1-dup "$out" "new finding(s)"
# M2: absolute-path eslint-style output through a symlinked project root, with // and /./
bkit "bm2"; printf 'lint-a=printf "%%s/./src//x.js\\n  1:1  error  no-undef\\n" "$PWD"; exit 1\nbaseline-excusable=lint-a\n' > "$p/.factory/stack.conf"; cm base; printf 'x\n' > "$p/touch"; cm next
ln -s "$p" "$tmp/bm2-link"
out=$(cd "$tmp/bm2-link" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq bm2-abs-rc $? 0; has bm2-abs "$out" "PRE-EXISTING"
# L9: the Rust fmt check (cargo-fmt) is baseline-excusable, and a worse state still fails
rfk() { kit "$1"; git -C "$p" init -q; printf '[package]\nname="x"\nversion="0.1.0"\n' > "$p/Cargo.toml"; mkdir -p "$p/src"; printf 'fn main() {}\n' > "$p/src/main.rs"
  rs2=$(mktemp -d "$tmp/cstub.XXXXXX"); printf '#!/bin/bash\ncase "$1" in fmt) printf "Diff in %%s/src/main.rs:%%s:\\n" "$PWD" "$(cat fmt.out)"; exit 1;; esac\nexit 0\n' > "$rs2/cargo"; chmod +x "$rs2/cargo"; printf '1\n' > "$p/fmt.out"; cm base; }
rfk "bl9"; printf '5\n' > "$p/fmt.out"; cm next
out=$(cd "$p" && PATH="$rs2:$PATH" bash scripts/factory-check.sh --quick --baseline-ref HEAD~1 2>&1); eq bl9-rc $? 0; has bl9 "$out" "PRE-EXISTING"

# R6 #5: the go-fmt listing row is a short readable command, not a 700-char one-liner
p=$(newproj gofmt-short); echo 'module x' > "$p/go.mod"
[ "$(cd "$p" && stack --list | awk -F'\t' '$2=="go-fmt"{print length($3)}')" -lt 160 ] && ok || bad "go-fmt listing row still long"
has gofmt-short-name "$(cd "$p" && stack --list | awk -F'\t' '$2=="go-fmt"{print $3}')" "--gofmt-check"

# R6 #4: a red lint-only gate hints once at --baseline-ref; a red test gate does not
kit "hint-lint"; git -C "$p" init -q; echo '{"scripts":{"lint":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"; cm base
out=$(chk env FAIL_TOOL=npm bash scripts/factory-check.sh); eq hint-rc $? 1 ; has hint-baseline "$out" "--baseline-ref <default-branch>"
eq hint-once "$(printf '%s\n' "$out" | grep -c 'HINT if these failures')" 1
kit "hint-test"; git -C "$p" init -q; echo '{"scripts":{"test":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"; cm base
out=$(chk env FAIL_TOOL=npm bash scripts/factory-check.sh); case "$out" in *"HINT if these failures"*) bad "baseline hint shown for a test failure";; *) ok;; esac

# R2: go-fmt never walks .factory/ lane worktrees; baseline-excusable= (read from REF's stack.conf only)
p=$(newproj gofmt-lane); echo 'module x' > "$p/go.mod"; echo 'package x' > "$p/a.go"; mkdir -p "$p/.factory/lanes/l1" "$p/vendor"; echo 'package y' > "$p/.factory/lanes/l1/b.go"
: > "$tmp/gl"; (cd "$p" && STUB_LOG="$tmp/gl" stack --run >/dev/null 2>&1); has gofmt-nongit "$(cat "$tmp/gl")" "gofmt -l -- ./a.go"; case "$(cat "$tmp/gl")" in *b.go*) bad "gofmt walked .factory (non-git)";; *) ok;; esac
git -C "$p" init -q; : > "$tmp/gl"; (cd "$p" && STUB_LOG="$tmp/gl" stack --run >/dev/null 2>&1); has gofmt-git "$(cat "$tmp/gl")" "gofmt -l -- a.go"; case "$(cat "$tmp/gl")" in *b.go*) bad "gofmt walked .factory (git)";; *) ok;; esac
p=$(newproj bexc-parse); mkdir -p "$p/.factory"
for bn in 'foo' 'stack-config' 'tool-missing' 'panic-scan' 'project-memory' 'plans' 'node-test' 'go-vet' 'my-fmt-test' 'lint-typecheck' 'my-lint,foo' 'my-test' 'a,my-panic' 'x-clippy' 'ty-vet' 'mypy-x' 'Compile-it' 'max-allow' 'require-x' 'typecheck' 'a b' '-x' ''; do printf 'baseline-excusable=%s\n' "$bn" > "$p/.factory/stack.conf"; out=$(cd "$p" && stack --list 2>&1 >/dev/null); eq "bexc-bad[$bn]" $? 2; done
# M4: a glob is never expanded against files in the working directory
: > "$p/lint-a"; printf 'baseline-excusable=*\n' > "$p/.factory/stack.conf"; out=$(cd "$p" && stack --print-baseline-excusable 2>&1); eq bexc-glob $? 2; rm -f "$p/lint-a"
printf 'baseline-excusable=my-lint, fmt-x\n' > "$p/.factory/stack.conf"; (cd "$p" && stack --list >/dev/null 2>&1); eq bexc-ok-parse $? 0
eq bexc-print "$(cd "$p" && stack --print-baseline-excusable 2>&1)" "my-lint,fmt-x"
out=$(cd "$p" && stack --print-baseline-excusable 2>&1 >/dev/null); eq bexc-print-noerr "$out" ""
printf 'baseline-excusable=my-test\n' > "$p/.factory/stack.conf"; out=$(cd "$p" && stack --print-baseline-excusable 2>&1); eq bexc-print-bad $? 2; has bexc-print-msg "$out" "can never be excused"
kit "bexc"; git -C "$p" init -q; mkdir -p "$p/.factory"; printf 'my-lint=echo "a.txt:1:1: E1 bad"; exit 1\nbaseline-excusable=my-lint\n' > "$p/.factory/stack.conf"
cm base; echo x > "$p/n.txt"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq bexc-rc $? 0; has bexc-ok "$out" "OK (with pre-existing failures)"
# the working tree cannot opt itself in: REF has no baseline-excusable line
kit "bexc-wt"; git -C "$p" init -q; mkdir -p "$p/.factory"; echo 'my-lint=echo "a.txt:1:1: E1 bad"; exit 1' > "$p/.factory/stack.conf"; cm base
printf 'my-lint=echo "a.txt:1:1: E1 bad"; exit 1\nbaseline-excusable=my-lint\n' > "$p/.factory/stack.conf"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq bexc-wt-rc $? 1
# a test-like name at REF is rejected at parse and the run fails
kit "bexc-bad"; git -C "$p" init -q; mkdir -p "$p/.factory"; printf 'my-test=exit 1\nbaseline-excusable=my-test\n' > "$p/.factory/stack.conf"
cm base; echo x > "$p/n.txt"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); eq bexc-bad-rc $? 1

# R7: baseline parsing. ruff full-format source context and eslint stylish padding/summary must not confuse the comparison
cm() { git -C "$p" add -A; git -C "$p" -c user.email=a@b -c user.name=n commit -qm "${1:-c}"; }
r7=$tmp/r7stub; mkdir -p "$r7"
cat > "$r7/ruff" <<'STUB'
#!/bin/bash
case "$*" in *"check --help"*) echo "  --output-format <FMT>  [possible values: concise, full]"; exit 0;; esac
[ -f "$PWD/ruff.out" ] || exit 0
sed "s#@ROOT@#$PWD#g" "$PWD/ruff.out"; exit 1
STUB
cat > "$r7/npm" <<'STUB'
#!/bin/bash
[ -f "$PWD/eslint.out" ] || exit 0
sed "s#@ROOT@#$PWD#g" "$PWD/eslint.out"; exit 1
STUB
chmod +x "$r7/ruff" "$r7/npm"
r7chk() { (cd "$p" && PATH="$r7:$PATH" bash scripts/factory-check.sh "$@" 2>&1); }
# ruff: the builtin asks for concise output when the tool has it
kit "r7-ruff"; git -C "$p" init -q; printf '[tool.ruff]\nline-length=88\n' > "$p/pyproject.toml"; echo 'import os' > "$p/a.py"
has r7-ruff-concise "$(cd "$p" && PATH="$r7:$PATH" bash scripts/factory-stack.sh --list | cut -f3)" "ruff check . --output-format concise"
# ruff full format: an edit that shifts the old finding's line and context must still be excused
ruff_full() { printf 'F401 [*] `os` imported but unused\n --> a.py:%s:8\n  |\n%s | import os\n  |        ^^\n  |\nhelp: Remove unused import: `os`\n  |\n  - import os\n  |\n\nFound 1 error.\n[*] 1 fixable with the `--fix` option.\n' "$1" "$1"; }
ruff_full 1 > "$p/ruff.out"; cm base; ruff_full 3 > "$p/ruff.out"; echo '# c' >> "$p/a.py"
out=$(r7chk --baseline-ref HEAD); eq r7-ruff-full-rc $? 0; has r7-ruff-full "$out" "OK (with pre-existing failures)"
# a genuinely new ruff finding still fails
{ ruff_full 3; printf 'E501 Line too long\n --> b.py:1:90\n  |\n1 | x\n  |\n\nFound 2 errors.\n'; } > "$p/ruff.out"
out=$(r7chk --baseline-ref HEAD); eq r7-ruff-new-rc $? 1
# eslint stylish: a changed column padding and summary line is not a new finding; a duplicate of an existing finding is
kit "r7-es"; git -C "$p" init -q; echo '{"scripts":{"lint":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"
printf '@ROOT@/test.js\n  1:5  error  '"'old1'"' is assigned a value but never used  no-unused-vars\n\n✖ 1 problem (1 error, 0 warnings)\n' > "$p/eslint.out"; cm base
printf '@ROOT@/test.js\n  1:5  error  '"'old1'"' is assigned a value but never used  no-unused-vars\n\n✖ 1 problem (1 error, 0 warnings)\n' > "$p/eslint.out"; echo 'x' > "$p/n.txt"
out=$(r7chk --baseline-ref HEAD); eq r7-es-same-rc $? 0
printf '@ROOT@/test.js\n  1:5  error  '"'old1'"' is assigned a value but never used  no-unused-vars\n  4:5  error  '"'old1'"' is assigned a value but never used  no-unused-vars\n\n✖ 2 problems (2 errors, 0 warnings)\n' > "$p/eslint.out"
out=$(r7chk --baseline-ref HEAD); eq r7-es-dup-rc $? 1; has r7-es-dup "$out" "new finding(s)"
printf '@ROOT@/test.js\n  1:5  error  '"'old1'"' is assigned a value but never used          no-unused-vars\n  4:5  error  a very long other message here that widens the gutter  x\n\n✖ 2 problems (2 errors, 0 warnings)\n' > "$p/eslint.out"
out=$(r7chk --baseline-ref HEAD); has r7-es-pad "$out" "widens the gutter x"   # only the new finding is listed; the re-padded old one matches
case "$out" in *"  node-lint|F|test.js|error 'old1'"*) bad "r7-es-pad: old finding listed as new";; *) ok;; esac
# refusal text names the failed check and says tests cannot be excused
kit "r7-msg"; git -C "$p" init -q; echo '{"scripts":{"test":"x"}}' > "$p/package.json"; : > "$p/package-lock.json"; cm base; echo x > "$p/n.txt"; cm next
out=$(cd "$p" && PATH="$cs:$PATH" STUB_LOG="$tmp/cl" FAIL_TOOL=npm bash scripts/factory-check.sh --baseline-ref HEAD~1 2>&1); has r7-msg-name "$out" "baseline refused: node-test failed"; has r7-msg-tests "$out" "Tests, panic-scan"

echo "stacks: $pass passed, $fails failed"
[ "$fails" = 0 ]
