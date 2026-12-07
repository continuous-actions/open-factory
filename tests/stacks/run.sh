#!/usr/bin/env bash
# Tests for scripts/factory-stack.sh and its wiring in factory-check.sh. Stub tools only; no network.
set -u
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
pass=0; fails=0
ok() { pass=$((pass+1)); }
bad() { fails=$((fails+1)); echo "FAIL: $1"; }
eq() { [ "$2" = "$3" ] && ok || bad "$1: expected [$3] got [$2]"; }
has() { case "$2" in *"$3"*) ok;; *) bad "$1: missing [$3] in [$2]";; esac; }

# Stub tools: record the invocation; fail when FAIL_TOOL names them.
stubs="$tmp/stubs"; mkdir -p "$stubs"
for t in npm pnpm yarn bun ruff mypy pytest go gofmt mvn gradle; do
  cat > "$stubs/$t" <<STUB
#!/bin/bash
echo "$t \$*" >> "\${STUB_LOG:-/dev/null}"
case ",\${FAIL_TOOL:-}," in *,$t,*) exit 3;; esac
exit 0
STUB
  chmod +x "$stubs/$t"
done
# PATH with stubs plus the basics but no real npm/go/etc.
export PATH="$stubs:$PATH"
stack() { bash "$repo/scripts/factory-stack.sh" "$@"; }
newproj() { p="$tmp/$1"; rm -rf "$p"; mkdir -p "$p"; echo "$p"; }

# node: scripts detected, lockfile picks the manager, absent scripts skipped, placeholder test skipped
p=$(newproj "node proj")   # space in the path
echo '{"scripts":{"lint":"x","test":"y","build":"z"}}' > "$p/package.json"; : > "$p/pnpm-lock.yaml"
out=$(cd "$p" && stack --list)
eq node-list "$out" "$(printf 'node\tnode-lint\tpnpm run lint\nnode\tnode-test\tpnpm run test')"
echo '{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}' > "$p/package.json"
eq node-placeholder "$(cd "$p" && stack --list)" ""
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
eq py-all "$(cd "$p" && stack --list | cut -f2 | tr '\n' ' ')" "python-ruff python-mypy python-pytest "
p=$(newproj py-bare); echo 'requests' > "$p/requirements.txt"
eq py-none "$(cd "$p" && stack --list)" ""

# go and java
p=$(newproj go); echo 'module x' > "$p/go.mod"
eq go "$(cd "$p" && stack --list | cut -f2 | tr '\n' ' ')" "go-fmt go-vet go-test "
(cd "$p" && stack --run >/dev/null 2>&1); eq go-run $? 0
# gofmt -l printing a file must fail even though it exits 0
cat > "$tmp/gofmt-out" <<'S'
#!/bin/bash
echo bad.go
S
mkdir "$tmp/gf"; cp "$tmp/gofmt-out" "$tmp/gf/gofmt"; chmod +x "$tmp/gf/gofmt"
(cd "$p" && PATH="$tmp/gf:$PATH" stack --run >/dev/null 2>&1); eq go-unformatted $? 1
p=$(newproj java); : > "$p/pom.xml"; : > "$p/build.gradle"
eq java "$(cd "$p" && stack --list | cut -f3 | tr '\n' '|')" "mvn -q verify|gradle check|"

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

# factory-check wiring: needs the kit's scripts and hooks in the project
kit() { p=$(newproj "$1"); mkdir -p "$p/scripts"; cp "$repo/scripts/factory-check.sh" "$repo/scripts/factory-stack.sh" "$p/scripts/"
  [ -d "$repo/.claude/hooks" ] && cp -r "$repo/.claude" "$p/.claude" || cp -r "$repo/.agents" "$p/.agents"; }
kit "no stack"
out=$(cd "$p" && bash scripts/factory-check.sh 2>&1); rc=$?
eq nostack-rc $rc 0; has nostack-msg "$out" "factory-check: NOTHING CHECKED (no supported stack detected)"
case "$out" in *"factory-check: ok"*) bad "nostack printed ok";; *) ok;; esac
out=$(cd "$p" && bash scripts/factory-check.sh --require-checks 2>&1); eq require-rc $? 1
kit "go repo"; echo module > "$p/go.mod"
out=$(cd "$p" && bash scripts/factory-check.sh --require-checks 2>&1); rc=$?
eq go-gate-rc $rc 0; has go-gate "$out" "factory-check: ok"
out=$(cd "$p" && FAIL_TOOL=go bash scripts/factory-check.sh 2>&1); eq go-gate-fail $? 1
kit "rust only"; printf '[package]\nname="x"\nversion="0.1.0"\n' > "$p/Cargo.toml"
out=$(cd "$p" && bash scripts/factory-check.sh --quick 2>&1)
case "$out" in *"== stacks"*|*NOTHING*) bad "rust-only output changed";; *) ok;; esac

echo "stacks: $pass passed, $fails failed"
[ "$fails" = 0 ]
