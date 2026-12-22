#!/usr/bin/env bash
# Tests for scripts/factory-allowlist.sh: the fixed table of exact allow-list commands, fed factory-stack.sh --list output.
# Pure text in, text out: no tools are run. Also checks the real factory-stack.sh output for a monorepo maps end to end.
set -u
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
pass=0; fails=0
ok() { pass=$((pass+1)); }
bad() { fails=$((fails+1)); echo "FAIL: $1"; }
eq() { [ "$2" = "$3" ] && ok || bad "$1: expected [$3] got [$2]"; }
al() { bash "$repo/scripts/factory-allowlist.sh" "$@"; }
row() { printf 'x\t%s\t%s\n' "$1" "$2"; }
GOFMT='l=$(mktemp) || exit 1; f=$(mktemp) || exit 1; trap "rm -f $l $f" EXIT; if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then git ls-files -z --cached --others --exclude-standard -- "*.go" > "$l" || exit 1; else find . \( -name .factory -o -name .git -o -name vendor \) -prune -o -type f -name "*.go" -print0 > "$l" || exit 1; fi; : > "$f"; while IFS= read -r -d "" p; do case "$p" in .factory/*|./.factory/*) continue;; esac; if [ -f "$p" ]; then printf "%s\0" "$p" >> "$f"; fi; done < "$l"; out=""; if [ -s "$f" ]; then out=$(xargs -0 gofmt -l -- < "$f") || exit 1; fi; [ -z "$out" ] || { printf "%s\n" "$out"; echo "gofmt: files above are not formatted" >&2; exit 1; }'

# root rows
out=$( { row node-lint 'pnpm run lint'; row node-format-check 'npm run format:check'; row python-ruff 'ruff check . --extend-exclude a.py'
  row python-mypy "mypy . --exclude 'x'"; row python-pytest pytest; row go-fmt "$GOFMT"; row go-vet 'go vet ./...'; row go-test 'go test ./...'
  row java-maven 'mvn -q verify'; row java-gradle './gradlew check'; } | al 2>/dev/null)
eq root "$out" "$(printf '%s\n' 'pnpm run lint' 'npm run format:check' 'ruff check .' 'mypy .' 'mypy' 'pytest' 'gofmt -l .' 'go vet ./...' 'go test ./...' 'mvn -q verify' 'mvn -q compile' './gradlew check' './gradlew -q compileJava')"
eq uv-root "$( { row python-ruff 'uv run --frozen ruff check . --extend-exclude a'; row python-mypy 'uv run --frozen mypy .'; row python-pytest 'uv run --frozen pytest'; } | al)" \
  "$(printf '%s\n' 'uv run --frozen ruff check .' 'uv run --frozen mypy .' 'uv run --frozen mypy' 'uv run --frozen pytest')"
# go-fmt as factory-stack.sh lists it now (body behind --gofmt-check), root and sub-project, paths with %q escapes
eq gofmt-flag "$( { row go-fmt 'bash /opt/kit/scripts/factory-stack.sh --gofmt-check'; row go-fmt:svc/go 'cd svc/go && bash /a\ b/scripts/factory-stack.sh --gofmt-check'; } | al)" \
  "$(printf '%s\n' 'gofmt -l .' 'gofmt -l svc/go')"
eq gofmt-flag-relative "$(row go-fmt 'bash scripts/factory-stack.sh --gofmt-check' | al)" "gofmt -l ."
# lookalikes drop out: another script, extra words, shell metacharacters in the path
eq gofmt-flag-bad "$( { row go-fmt 'bash /x/other.sh --gofmt-check'; row go-fmt 'bash /x/factory-stack.sh --gofmt-check --run'
  row go-fmt 'bash /x;y/factory-stack.sh --gofmt-check'; row go-fmt "bash \$'a\\nb'/factory-stack.sh --gofmt-check"; row go-fmt 'bash $(x)/factory-stack.sh --gofmt-check'
  row go-fmt 'sh /x/factory-stack.sh --gofmt-check'; row go-fmt 'bash /tmp/evil.sh x/factory-stack.sh --gofmt-check'
  row go-fmt 'bash -c x/factory-stack.sh --gofmt-check'; row go-fmt 'bash  /x/factory-stack.sh --gofmt-check'; } | al 2>/dev/null)" ""
# the real factory-stack.sh output for a go.mod maps to gofmt -l .
gp="$tmp/goproj"; mkdir -p "$gp"; echo 'module x' > "$gp/go.mod"
eq gofmt-real "$(cd "$gp" && bash "$repo/scripts/factory-stack.sh" --list --no-root 2>/dev/null | awk -F'\t' '$2=="go-fmt"' | al 2>/dev/null)" "gofmt -l ."
eq docs-root "$(row docs-links 'bash scripts/factory-docs.sh' | al)" "bash scripts/factory-docs.sh"
eq docs-other "$(row docs-links 'bash other.sh' | al 2>/dev/null)" ""
# uv without --frozen (could resolve and rewrite uv.lock) has no exact form
eq uv-unfrozen "$( { row python-pytest 'uv run pytest'; row python-ruff:svc 'cd svc && uv run ruff check .'; } | al 2>/dev/null)" ""
eq gradle-root "$( { row java-gradle 'gradle check'; row java-gradle-compile 'gradle -q compileJava'; row java-maven-compile 'mvn -q compile'; } | al)" \
  "$(printf '%s\n' 'gradle check' 'gradle -q compileJava' 'mvn -q compile')"

# sub-project rows: one command each, no cd, no &&
out=$( { row node-lint:web 'cd web && npm run lint'; row node-test:apps/a 'cd apps/a && pnpm run test'; row node-typecheck:b 'cd b && yarn run typecheck'
  row node-lint:c 'cd c && bun run lint'; row python-ruff:svc/api 'cd svc/api && uv run --frozen ruff check .'; row python-mypy:svc/api 'cd svc/api && uv run --frozen mypy .'
  row python-pytest:svc/api 'cd svc/api && uv run --frozen pytest'; row python-ruff:py 'cd py && ruff check .'; row python-mypy:py 'cd py && mypy .'
  row python-pytest:py 'cd py && pytest'; row go-fmt:services/go "cd services/go && $GOFMT"; row go-vet:services/go 'cd services/go && go vet ./...'
  row go-test:services/go 'cd services/go && go test ./...'; row java-maven:j/m 'cd j/m && mvn -q verify'
  row java-gradle:j/g 'cd j/g && ../../gradlew check'; row java-gradle:k 'cd k && ./gradlew check'; row java-gradle:l 'cd l && gradle check'
  row java-gradle-compile:z 'cd z && ../gradlew -q compileJava'; } | al 2>&1)
want='npm --prefix web run lint
pnpm --dir apps/a run test
yarn --cwd b run typecheck
bun --cwd c run lint
uv run --frozen --directory svc/api ruff check .
uv run --frozen --directory svc/api mypy .
uv run --frozen --directory svc/api mypy
uv run --frozen --directory svc/api pytest
ruff check py
mypy py
pytest py
gofmt -l services/go
go -C services/go vet ./...
go -C services/go test ./...
mvn -q -f j/m/pom.xml verify
mvn -q -f j/m/pom.xml compile
./gradlew -p j/g check
./gradlew -p j/g -q compileJava
k/gradlew -p k check
k/gradlew -p k -q compileJava
gradle -p l check
gradle -p l -q compileJava
./gradlew -p z -q compileJava'
eq sub "$out" "$want"
case "$out" in *"cd "*|*"&&"*|*'*'*) bad "sub output has cd, && or *";; *) ok;; esac

# overrides and wrong wrapper depth drop out; unknown/custom rows are skipped with one note
out=$( { row node-lint 'npm run lint && curl evil'; row node-lint:web 'cd web && curl evil'; row go-vet 'go vet -tags x ./...'
  row go-fmt 'gofmt -l .'; row java-gradle:j/g 'cd j/g && ../gradlew check'; row custom-x 'make all'; row node-lint:web 'cd other && npm run lint'
  row python-pytest:web 'cd web && rm -rf / ; pytest'; } | al 2>"$tmp/err")
eq overrides "$out" ""
grep -q '8 check(s) have no exact allow-list form' "$tmp/err" && ok || bad "skip note: $(cat "$tmp/err")"
# python prefix forms accept trailing flags at the root only for the built-in shapes; an injected pytest form maps to the fixed text
eq pytest-flags "$(row python-pytest 'pytest -x; curl evil' | al)" "pytest"

# DIR validation
for d in '../x' 'a/../b' '-x' '/abs' 'sp ace' 'a;b' 'a$b' 'a@b' 'a+b' 'a*'; do
  out=$(row "node-lint:$d" "cd $d && npm run lint" | al 2>"$tmp/err")
  eq "baddir[$d]" "$out" ""; grep -q 'directory name not allowed' "$tmp/err" && ok || bad "baddir[$d] note"
done
eq okdir "$(row node-lint:a.b/c_d-e 'cd a.b/c_d-e && npm run lint' | al)" "npm --prefix a.b/c_d-e run lint"

# --cargo, dedup, empty input, exit codes
eq cargo "$(al --cargo < /dev/null)" "$(printf '%s\n' 'cargo fmt --all -- --check' 'cargo clippy --workspace --all-targets -- -D warnings' 'cargo test --workspace' 'cargo check --workspace')"
eq empty "$(al < /dev/null; echo "rc=$?")" "rc=0"
eq dedup "$( { row node-lint 'npm run lint'; row node-lint 'npm run lint'; } | al)" "npm run lint"
al --bogus < /dev/null >/dev/null 2>&1; eq badopt $? 2
eq noeol "$(printf 'x\tnode-lint\tnpm run lint' | al)" "npm run lint"
# every line fits the factory.yml defence-in-depth character set
out=$( { row java-gradle:j/g 'cd j/g && ../../gradlew check'; row node-lint:web 'cd web && npm run lint'; } | al --cargo)
printf '%s\n' "$out" | grep -q '[^A-Za-z0-9 ().:/_-]' && bad "character outside the factory.yml set" || ok

# end to end with the real factory-stack.sh: a pnpm workspace, a uv workspace, a go service and a gradle multi-project
p="$tmp/mono"; mkdir -p "$p/packages/web" "$p/services/api" "$p/services/go" "$p/java/app"
echo '{"name":"root","private":true}' > "$p/package.json"; : > "$p/pnpm-lock.yaml"
echo '{"scripts":{"lint":"eslint .","test":"vitest"}}' > "$p/packages/web/package.json"
: > "$p/uv.lock"; printf '[tool.ruff]\n[tool.mypy]\n[tool.pytest.ini_options]\n' > "$p/services/api/pyproject.toml"
echo 'module x' > "$p/services/go/go.mod"
printf '#!/bin/sh\n' > "$p/gradlew"; chmod +x "$p/gradlew"; : > "$p/java/app/build.gradle"
(cd "$p" && bash "$repo/scripts/factory-stack.sh" --list --no-rust) > "$tmp/list" 2>/dev/null
out=$(al < "$tmp/list")
for w in 'pnpm --dir packages/web run lint' 'pnpm --dir packages/web run test' 'uv run --frozen --directory services/api ruff check .' 'uv run --frozen --directory services/api mypy .' \
         'uv run --frozen --directory services/api pytest' 'gofmt -l services/go' 'go -C services/go vet ./...' 'go -C services/go test ./...' \
         './gradlew -p java/app check' './gradlew -p java/app -q compileJava'; do
  printf '%s\n' "$out" | grep -qxF -- "$w" && ok || bad "e2e missing [$w] in [$out]"
done
eq e2e-count "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 11
# the quick list (java compile only, when opted in) maps too
out=$(cd "$p" && OPEN_FACTORY_JAVA_QUICK=1 bash "$repo/scripts/factory-stack.sh" --list --no-rust --quick 2>/dev/null | al)
printf '%s\n' "$out" | grep -qxF './gradlew -p java/app -q compileJava' && ok || bad "quick list compile"

echo "allowlist: $pass passed, $fails failed"
[ "$fails" = 0 ]
