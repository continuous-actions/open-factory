#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && ok || bad is safe here: ok/echo never fail, so bad runs only when A fails
# Tests for scripts/risk-tier.sh. Usage: bash tests/risk-tier/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
ROOT=$PWD; RT="$ROOT/scripts/risk-tier.sh"; GUARD="$ROOT/scripts/pr-guard-paths.sh"
fail=0
OF_TMP=$(mktemp -d) || exit 1; readonly OF_TMP; trap 'rm -rf "$OF_TMP"' EXIT
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+ ($2)}"; fail=1; }
tier() { printf '%s\n' "$@" | bash "$RT" --files-from - | sed -n 's/^TIER=//p'; }   # paths as args
want() { # want <name> <tier> <paths...>
  local n=$1 w=$2 got; shift 2
  got=$(tier "$@"); if [ "$got" = "$w" ]; then ok "$n"; else bad "$n" "got $got want $w"; fi
}
want "docs md T0"                  T0 README.md docs/guide.md
want "image asset T0"              T0 docs/logo.png
want "new test file T1"            T1 "A	crates/core/tests/new_case.rs"
out=$(printf 'web/src/a.test.ts\n' | bash "$RT" --files-from - --explain); echo "$out" | grep -qx 'FILE=T1 web/src/a.test.ts (test file)' && ok "test label is language-neutral" || bad "test label" "$out"
want "ordinary source T1"          T1 crates/core/src/lib_helper.rs
want "CMakeLists.txt not doc T2"   T2 CMakeLists.txt
want "Makefile T2"                 T2 Makefile
want ".envrc at root T2"           T2 .envrc
want ".tool-versions at root T2"   T2 .tool-versions
want "mise.toml at root T2"        T2 mise.toml
out=$(printf '.envrc\n' | bash "$RT" --files-from - --explain); echo "$out" | grep -q "auto-run on cd" && ok ".envrc reason is auto-run on cd" || bad ".envrc reason" "$out"
want "nested .envrc T2"            T2 services/api/.envrc
want "nested .tool-versions T2"    T2 services/api/.tool-versions
want "nested mise.toml T2"         T2 a/b/mise.toml
want "nested .mise.toml T2"        T2 a/.mise.toml
want "justfile T2"                 T2 justfile
want "cmake file T2"               T2 cmake/x.cmake
want "Dockerfile T2"               T2 Dockerfile
want "random txt T1"               T1 notes/todo.txt
want "docs txt T0"                 T0 docs/notes.txt
want "README.txt T0"               T0 README.txt
want "docs plus source T1"         T1 README.md src/main.rs
want "unknown type T1 not T0"      T1 data/blob.xyz
want "no extension T1"             T1 src/thing
want "Cargo.toml T2"               T2 crates/core/Cargo.toml
want "Cargo.lock T2"               T2 Cargo.lock
want ".cargo/config.toml T3"      T3 .cargo/config.toml
want "nested .cargo/config T3"     T3 crates/x/.cargo/config
# supply chain: wrappers and verification metadata execute everywhere (T3); lockfiles, vendor, catalogs T2, any depth
want "gradle wrapper jar T3"       T3 gradle/wrapper/gradle-wrapper.jar
want "gradlew T3"                  T3 gradlew
want "gradlew.bat T3"              T3 gradlew.bat
want "nested gradlew T3"           T3 android/gradlew
want "wrapper properties T3"       T3 gradle/wrapper/gradle-wrapper.properties
want "mvnw T3"                     T3 mvnw
want "maven wrapper jar T3"        T3 .mvn/wrapper/maven-wrapper.jar
want "verification metadata T3"   T3 gradle/verification-metadata.xml
want "yarn release binary T3"      T3 .yarn/releases/yarn-4.1.0.cjs
want "version catalog T2"          T2 gradle/libs.versions.toml
want "gradle.lockfile T2"          T2 gradle.lockfile
want "settings.gradle T2"          T2 settings.gradle
want "settings.gradle.kts T2"      T2 settings.gradle.kts
want "go vendor T2"                T2 vendor/github.com/x/y/z.go
want "nested vendor T2"            T2 services/api/vendor/golang.org/x/net/http.go
want "root uv.lock T2"             T2 uv.lock
want "root poetry.lock T2"         T2 poetry.lock
want "root Pipfile T2"             T2 Pipfile
for lf in package-lock.json pnpm-lock.yaml yarn.lock go.sum web/package-lock.json api/uv.lock bun.lock Gemfile.lock composer.lock; do want "lockfile $lf T2" T2 "$lf"; done
out=$(printf '%s\n' uv.lock gradlew | bash "$RT" --files-from - --explain)
echo "$out" | grep -qx 'REASON=T2 uv.lock: supply chain: lockfile, vendored dependency, version catalog or build settings' && ok "lockfile reason says supply chain" || bad "lockfile reason" "$out"
echo "$out" | grep -qx 'FILE=T3 gradlew (supply chain: build-tool wrapper or dependency verification metadata (runs on every dev and CI machine))' && ok "wrapper reason says supply chain" || bad "wrapper reason" "$out"
# build files that declare dependencies: root and nested, all in the supply-chain category
for bf in pom.xml build.gradle build.gradle.kts setup.py services/api/pom.xml app/build.gradle.kts tools/py/setup.py buildSrc/src/main/kotlin/Conv.kt build-logic/conventions/build.gradle.kts gradle/build-logic/x.kt; do want "build file $bf T2" T2 "$bf"; done
out=$(printf 'pom.xml\n' | bash "$RT" --files-from -); [ "$(echo "$out" | grep -c '^REASON=')" = 1 ] && echo "$out" | grep -qx 'REASON=T2 pom.xml: supply chain: build file that declares dependencies and runs build plugins' && ok "pom.xml reason is supply chain, once" || bad "pom reason" "$out"
# route-arounds: config that points the package manager or build at arbitrary code
for rf in .yarnrc .yarnrc.yml web/.yarnrc.yml .npmrc web/.npmrc .mvn/extensions.xml .mvn/maven.config svc/.mvn/extensions.xml; do want "route-around $rf T3" T3 "$rf"; done
# request gates: web middleware and Next.js config T2; an auth path stays T3
want "src/middleware.ts T2"        T2 src/middleware.ts
want "root middleware.js T2"       T2 middleware.js
want "nested middleware T2"        T2 apps/web/src/middleware.ts
want "next proxy.ts T2"            T2 src/proxy.ts
want "next.config.js T2"           T2 next.config.js
want "next.config.mjs T2"          T2 apps/web/next.config.mjs
want "auth middleware T3"          T3 src/auth/middleware.ts
want "app/api/auth route T3"       T3 app/api/auth/[...nextauth]/route.ts
want "middleware.go not a gate"    T1 internal/middleware.go
out=$(printf 'src/middleware.ts\n' | bash "$RT" --files-from -); echo "$out" | grep -qx 'REASON=T2 src/middleware.ts: request gate: web middleware runs before every matched request' && ok "middleware reason says request gate" || bad "middleware reason" "$out"
# release and CI pipeline config outside .github/ (T2, root and nested) and Go lint config
for cf in .goreleaser.yaml .goreleaser.yml Jenkinsfile ci/Jenkinsfile .gitlab-ci.yml azure-pipelines.yml .circleci/config.yml bitbucket-pipelines.yml .buildkite/pipeline.yml .golangci.yml svc/.golangci.yaml; do want "release/CI config $cf T2" T2 "$cf"; done
out=$(printf '.gitlab-ci.yml\n' | bash "$RT" --files-from -); echo "$out" | grep -qx 'REASON=T2 .gitlab-ci.yml: CI pipeline config: runs with CI secrets and can publish or deploy' && ok "CI config reason" || bad "CI config reason" "$out"
out=$(printf '.goreleaser.yaml\n' | bash "$RT" --files-from -); echo "$out" | grep -qx 'REASON=T2 .goreleaser.yaml: release config: goreleaser builds, signs and publishes release artifacts' && ok "goreleaser reason" || bad "goreleaser reason" "$out"
want "plain go file path T1"       T1 cmd/app/main.go
want "package.json T2"             T2 web/package.json
want "build.rs T2"                 T2 crates/core/build.rs
want "lib.rs public API T2"        T2 crates/core/src/lib.rs
want "deleted test T2"             T2 "D	crates/core/tests/old.rs"
want "modified test is not T0"     T1 "M	crates/core/tests/old.rs"
want "release script T2"           T2 tools/publish.sh
want "workflow T3"                 T3 .github/workflows/ci.yml
want "installer T3"                T3 install.sh
want "AGENTS.md T3"                T3 AGENTS.md
want ".factory/stack.conf T3"      T3 .factory/stack.conf
want "nested stack.conf T3"        T3 sub/.factory/stack.conf
want "redteam suite T3"            T3 evals/redteam/case.json
want "open-factory dir T3"         T3 .open-factory/x.conf
want "reviewer-trust T3"           T3 scripts/reviewer-trust.sh
want "audit-log hook T3"           T3 .claude/hooks/audit-log.sh
want "skill T3"                    T3 .agents/skills/x/SKILL.md
want "hook T3"                     T3 .claude/hooks/a.sh
want "settings T3"                 T3 .claude/settings.json
want "safe-merge T3"               T3 scripts/safe-merge.sh
want "auth glob T3"                T3 crates/core/src/auth.rs
want "crypto glob T3"              T3 src/Crypto/mod.rs
want "secret glob T3"              T3 src/secrets.rs
want "credential glob T3"          T3 src/credentials.rs
want "token glob T3"               T3 src/token_store.rs
want "highest wins"                T3 README.md src/a.rs Cargo.toml AGENTS.md
want "highest wins T2"             T2 README.md src/a.rs Cargo.toml
# business-sensitive surface: T2 at any depth, any case
want "payments stripe T2"          T2 app/payments/stripe.py
want "billing dir T2"              T2 services/Billing/handler.go
want "checkout T2"                 T2 web/src/Checkout.tsx
want "invoice T2"                  T2 src/invoice_render.rs
want "paypal T2"                   T2 lib/PayPal/client.rb
want "subscription T2"             T2 api_v2/subscriptions.ts
want "refund T2"                   T2 src/refunds.py
want "migrations dir T2"           T2 backend/migrations/0001_init.py
want "alembic versions T2"         T2 alembic/versions/001.py
want "rails db/migrate T2"         T2 db/migrate/20240101_add_users.rb
want "prisma migrations T2"        T2 prisma/migrations/20240101/migration.sql
want "sql schema T2"               T2 db/Schema.SQL
want "terraform T2"                T2 infra/terraform/main.tf
want "tfvars T2"                   T2 prod.tfvars
want "k8s T2"                      T2 deploy/k8s/deployment.yaml
want "helm chart T2"               T2 charts/api/Chart.yaml
want "helm values T2"              T2 charts/api/values.yaml
want "ui charts code not infra"    T1 src/components/charts/Bar.tsx
want "nested Dockerfile T2"        T2 services/api/Dockerfile
want "docker-compose T2"           T2 docker-compose.prod.yml
want "email template T2"           T2 app/templates/email/welcome.html
want "emails dir T2"               T2 emails/receipt.mjml
want "locales T2"                  T2 web/public/locales/de/common.json
want "i18n T2"                     T2 src/i18n/fr.ts
want "refund policy md T2"         T2 docs/refund-policy.md
want "policy md T2"                T2 docs/Cancellation_Policy.md
want "terms page T2"               T2 site/content/terms.md
want "privacy page T2"             T2 PRIVACY.html
want "termsize not legal"          T1 src/termsize.rs
want "finance csv T2"              T2 data/finance/q1.csv
want "finance xlsx T2"             T2 Finance/Budget.XLSX
want "invoices csv T2"             T2 exports/invoices.csv
want "payroll T2"                  T2 data/payroll_2024.xlsx
want "plain csv stays T1"          T1 data/cities.csv
want "workflows still T3"          T3 .github/workflows/deploy.yml
want "auth still T3 in payments"   T3 app/payments/auth.py
want "secrets still T3 in infra"   T3 infra/terraform/secrets.tf
out=$(printf '%s\n' app/payments/stripe.py docs/a.md | bash "$RT" --files-from - --explain)
echo "$out" | grep -qx 'FILE=T2 app/payments/stripe.py (payments, billing or money path)' && ok "--explain shows why per file" || bad "--explain why" "$out"
echo "$out" | grep -qx 'REASON=T2 app/payments/stripe.py: payments, billing or money path' && ok "reason names the category" || bad "reason category" "$out"
out=$(printf '%s\n' alembic/versions/001.py | bash "$RT" --files-from - --explain); echo "$out" | grep -q '^FILE=T2 alembic/versions/001.py (database migration or schema)' && ok "--explain migration why" || bad "--explain migration" "$out"
# hostile paths
want "uppercase .CLAUDE T3"        T3 .CLAUDE/settings.json
want "mixed case .Github T3"       T3 .GitHub/Workflows/x.yml
want "dotdot traversal T3"         T3 docs/../.claude/x.md
want "leading dotdot T3"           T3 ../outside.md
want "dot-slash normalised T3"     T3 ./.claude/x
want "absolute path T3"            T3 /etc/passwd
want "backslash T3"                T3 'docs\..\x.md'
want "trailing dot T3"             T3 'docs/x.md.'
want "spaces not T0"               T2 "docs/my notes.md"
got=$(printf 'docs/a.md\n.claude/x\rb\n' | bash "$RT" --files-from - | sed -n 's/^TIER=//p'); [ "$got" = T3 ] && ok "control char T3" || bad "control char T3" "$got"
got=$(printf 'docs/a.md\0.claude/x\n' | bash "$RT" --files-from - 2>/dev/null | sed -n 's/^TIER=//p'); [ "$got" = T3 ] && ok "NUL-joined path T3" || bad "NUL-joined path T3" "$got"
out=$(printf 'a\n' | bash "$RT" --files-from - --json); case "$out" in '{"tier":"T1"'*) ok "json output";; *) bad "json output" "$out";; esac
out=$(printf 'README.md\n' | bash "$RT" --files-from -); [ "$(printf '%s\n' "$out" | sed -n 1p)" = TIER=T0 ] && [ "$(printf '%s\n' "$out" | sed -n 2p)" = REVIEW=none ] && ok "first two lines" || bad "first two lines" "$out"
for pair in T0:none T1:one-narrow T2:two-narrow T3:human; do
  case ${pair%%:*} in T0) p=README.md;; T1) p=src/a.rs;; T2) p=Cargo.toml;; T3) p=AGENTS.md;; esac
  r=$(printf '%s\n' "$p" | bash "$RT" --files-from - | sed -n 's/^REVIEW=//p'); [ "$r" = "${pair#*:}" ] && ok "review routing ${pair%%:*}" || bad "review routing ${pair%%:*}" "$r"
done
bash "$RT" --bogus >/dev/null 2>&1; [ $? = 2 ] && ok "usage exit 2" || bad "usage exit 2"
bash "$RT" --files-from /nonexistent/x >/dev/null 2>&1; [ $? = 2 ] && ok "missing file exit 2" || bad "missing file exit 2"

# agreement with pr-guard-paths.sh: every path the guard's protected_why flags is T3 here, and the mirrored function is identical
sed -n '/^protected_why() {/,/^}/p' "$GUARD" >"$OF_TMP/guard-fn"; sed -n '/^protected_why() {/,/^}/p' "$RT" >"$OF_TMP/rt-fn"
if [ -s "$OF_TMP/guard-fn" ] && cmp -s <(sed 's/^ *//' "$OF_TMP/guard-fn") <(sed 's/^ *//' "$OF_TMP/rt-fn"); then ok "protected_why mirrors pr-guard-paths.sh"; else bad "protected_why drifted from pr-guard-paths.sh"; fi
# behavioural agreement over a corpus covering every guard pattern
corpus=(evals/redteam/a.json .factory/stack.conf sub/.factory/stack.conf evals/compare.py evals/baselines/hooks.json evals/lib/grade.py evals/tasks/t/split evals/tasks/t/hidden/h.rs tests/eval-compare/run.sh tests/eval-compare/fixtures/b.json .open-factory/c .claude/x .claude-plugin/p.json .agents/a .codex/c .cursor/c .gemini/g .github/workflows/ci.yml .vscode/s.json .devcontainer/d .cargo/config.toml .githooks/h .husky/h rules-src/r agents-src/a.md adapters/g.py hooks/h.json .lsp.json commands/c bin/b monitors/m output-styles/o settings.json docs/runbooks/r.md sub/AGENTS.md sub/CLAUDE.md GEMINI.md .cursorrules .mcp.json .gitignore .gitattributes .gitmodules CODEOWNERS install.sh install.ps1 .pre-commit-config.yaml renovate.json scripts/factory-check.sh scripts/anything.sh tests/x.sh tests/x.ps1 tests/x.mjs skills/s/SKILL.md dist/plugin/x docs/examples/e.json x/skill.md clippy.toml rustfmt.toml rust-toolchain.toml deny.toml .DENY.toml README.md src/main.rs docs/a.md crates/core/Cargo.toml)
mism=0
# shellcheck disable=SC1090
source <(cat "$OF_TMP/guard-fn")
for p in "${corpus[@]}"; do
  lc=$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')
  g=$(protected_why "$lc"); t=$(tier "$p")
  if [ -n "$g" ] && [ "$t" != T3 ]; then echo "  guard flags '$p' but tier is $t"; mism=1; fi
done
[ "$mism" = 0 ] && ok "guard paths are all T3" || bad "guard paths are all T3"

# empty input never yields T0
out=$(printf '' | bash "$RT" --files-from - 2>/dev/null); rc=$?; [ "$rc" = 1 ] && [ "$(printf '%s\n' "$out" | sed -n 1p)" = TIER=T3 ] && echo "$out" | grep -q '^REASON=could not compute the tier: no changed paths on the input' && ok "empty input fails closed T3" || bad "empty input fails closed" "rc=$rc $out"
echo "$out" | grep -q '^NEXT=.*--allow-empty' && [ "$(echo "$out" | grep -c '^NEXT=')" = 1 ] && ok "empty input says what to do next (one NEXT line)" || bad "empty input NEXT" "$out"
out=$(printf '' | bash "$RT" --files-from - --json 2>/dev/null); case "$out" in '{"tier":"T3","review":"human",'*'"next":"'*) ok "fail closed --json carries next";; *) bad "fail closed --json" "$out";; esac
out=$(printf '\n\n' | bash "$RT" --files-from - 2>/dev/null); [ "${out%%$'\n'*}" = TIER=T3 ] && ok "blank lines fail closed T3" || bad "blank lines" "$out"
out=$(printf '' | bash "$RT" --files-from - --allow-empty); rc=$?; [ "$rc" = 0 ] && [ "${out%%$'\n'*}" = TIER=T0 ] && ok "--allow-empty prints T0" || bad "--allow-empty" "rc=$rc $out"

# overrides: raise only, malformed ignored
mkrepo() { # mkrepo <dir>: base commit on main, then branch feat
  git init -q -b main "$1" 2>/dev/null || { git init -q "$1"; git -C "$1" checkout -q -b main 2>/dev/null; }
  git -C "$1" config user.email t@t; git -C "$1" config user.name t; git -C "$1" config commit.gpgsign false
  mkdir -p "$1/src" "$1/docs"; echo 'fn a() {}' >"$1/src/a.rs"; echo hi >"$1/docs/a.md"; echo '[package]' >"$1/Cargo.toml"
  git -C "$1" add -A >/dev/null; git -C "$1" commit -q -m base; git -C "$1" checkout -q -b feat
}
cm() { git -C "$1" add -A >/dev/null; git -C "$1" commit -q -m c; }
rt_in() { (cd "$1" && shift && bash "$RT" "$@"); }
R="$OF_TMP/ov"; mkrepo "$R"; mkdir -p "$R/.open-factory" "$R/gen"
printf '\357\273\277# c (BOM first line)\n  # indented comment\nT3 gen/*\nt2 docs/*\n\n' >"$R/.open-factory/risk-tiers.conf"
echo x >"$R/gen/out.txt"; echo y >"$R/src/a.rs"; cm "$R"
out=$(rt_in "$R" --base main --head feat --explain)
echo "$out" | grep -q '^FILE=T3 gen/out.txt' && ok "override raises to T3" || bad "override raises to T3" "$out"
echo "$out" | grep -q '^FILE=T1 src/a.rs' && ok "src untouched by the overrides stays T1" || bad "src stays T1" "$out"
echo "$out" | grep -q '^FILE=T3 .open-factory/risk-tiers.conf' && ok "editing the override file is T3" || bad "override file T3" "$out"
R2="$OF_TMP/ov2"; mkrepo "$R2"; mkdir -p "$R2/.open-factory"
printf 'T2 docs/*\n' >"$R2/.open-factory/risk-tiers.conf"; git -C "$R2" add -A >/dev/null; git -C "$R2" commit -q -m conf; git -C "$R2" branch b2
echo more >>"$R2/docs/a.md"; cm "$R2"
t=$(rt_in "$R2" --base b2 --head feat | sed -n 's/^TIER=//p'); [ "$t" = T2 ] && ok "override T2 raises docs" || bad "override T2 raises docs" "$t"
R3="$OF_TMP/ov3"; mkrepo "$R3"; mkdir -p "$R3/.open-factory"; printf 'T2\nT7 docs/*\nnonsense\n' >"$R3/.open-factory/risk-tiers.conf"
git -C "$R3" add -A >/dev/null; git -C "$R3" commit -q -m conf; git -C "$R3" branch b3; echo more >>"$R3/docs/a.md"; cm "$R3"
out=$(rt_in "$R3" --base b3 --head feat 2>/dev/null); rc=$?; [ "$rc" = 1 ] && [ "${out%%$'\n'*}" = TIER=T3 ] && echo "$out" | grep -q '^NEXT=' && ok "malformed override fails closed (T3 + NEXT)" || bad "malformed override fails closed" "rc=$rc $out"
# a malformed line is never silently dropped: lowering attempts, typos and near-misses all fail closed, never lower
for badline in 'T0 src/*' 'T1 docs/*' 'T9 x' 'T2' 'T2 a b' 'bogus line here' 'presets payments T3' 'preset: payments T3' 'T3 preset payments' 'prest payments T3' 'Presets infra T3'; do
  printf 'T3 gen/*\n%s\n' "$badline" >"$R3/.open-factory/risk-tiers.conf"
  out=$(printf 'docs/a.md\n' | rt_in "$R3" --files-from - 2>/dev/null); rc=$?
  [ "$rc" = 1 ] && [ "${out%%$'\n'*}" = TIER=T3 ] && echo "$out" | grep -q '^REASON=could not compute the tier: line 2 of' && echo "$out" | grep -q '^NEXT=' && ok "bad config line '$badline' fails closed" || bad "bad config line '$badline'" "rc=$rc $out"
done
printf '\357\273\277preset payments T3\n' >"$R3/.open-factory/risk-tiers.conf"
out=$(printf 'app/payments/x.py\n' | rt_in "$R3" --files-from -); echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q 'preset payments T3' && ok "BOM-prefixed preset first line is honoured" || bad "BOM preset" "$out"
printf 'preset Payments t3\nt3 GEN/*\n' >"$R3/.open-factory/risk-tiers.conf"
out=$(printf '%s\n' app/payments/x.py gen/y.rs | rt_in "$R3" --files-from - --explain); echo "$out" | grep -q '^FILE=T3 app/payments/x.py' && echo "$out" | grep -q '^FILE=T3 gen/y.rs' && ok "lowercase tier words accepted" || bad "lowercase tier words" "$out"

# presets: raise a whole built-in category; the REASON names the override, not the old category text
P="$OF_TMP/preset"; mkrepo "$P"; mkdir -p "$P/.open-factory"
printf '# owners want a human on these\n   \npreset customer-text T3\nPRESET payments T3\npreset migrations T3\npreset infra T3\npreset supply-chain T3\nT3 config/*\n' >"$P/.open-factory/risk-tiers.conf"
pt() { printf '%s\n' "$@" | rt_in "$P" --files-from - --explain; }
for pp in app/templates/email/welcome.html:customer-text locales/de.json:customer-text docs/privacy.md:customer-text app/payments/stripe.py:payments data/finance/q1.csv:payments \
  db/migrate/1_add.rb:migrations infra/main.tf:infra Dockerfile:infra package-lock.json:supply-chain Cargo.toml:supply-chain vendor/x/y.go:supply-chain \
  pom.xml:supply-chain build.gradle.kts:supply-chain build.gradle:supply-chain setup.py:supply-chain svc/pom.xml:supply-chain app/build.gradle.kts:supply-chain buildSrc/a.kt:supply-chain build-logic/b.kt:supply-chain; do
  f=${pp%%:*} c=${pp#*:}
  out=$(pt "$f"); echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -qxF "REASON=T3 $f: override: preset $c T3 in .open-factory/risk-tiers.conf" && ok "preset $c raises $f to T3" || bad "preset $c $f" "$out"
done
out=$(pt src/main.rs docs/a.md); echo "$out" | grep -q '^TIER=T1' && ok "presets leave other files alone" || bad "preset scope" "$out"
out=$(pt config/app.yaml); echo "$out" | grep -qxF 'REASON=T3 config/app.yaml: override: T3 glob config/* in .open-factory/risk-tiers.conf' && ! echo "$out" | grep -q 'config keys' && ok "glob override reason names the override, not config keys" || bad "override reason" "$out"
out=$(pt app/payments/stripe.py); [ "$(echo "$out" | grep -c '^REASON=')" = 1 ] && ok "raised file has only the override reason" || bad "one reason" "$out"
printf 'preset customer-texts T3\n' >"$P/.open-factory/risk-tiers.conf"
out=$(pt src/main.rs 2>/dev/null); rc=$?; [ "$rc" = 1 ] && [ "${out%%$'\n'*}" = TIER=T3 ] && echo "$out" | grep -q '^REASON=could not compute the tier: line 1 of .open-factory/risk-tiers.conf is not a known preset' && echo "$out" | grep -q '^NEXT=.*customer-text payments migrations infra supply-chain' && ok "unknown preset fails closed T3 with NEXT" || bad "unknown preset" "rc=$rc $out"
for badline in 'preset payments T1' 'preset payments' 'preset payments T3 extra' 'preset'; do
  printf 'preset infra T3\n%s\n' "$badline" >"$P/.open-factory/risk-tiers.conf"
  out=$(pt src/main.rs 2>/dev/null); rc=$?; [ "$rc" = 1 ] && [ "${out%%$'\n'*}" = TIER=T3 ] && echo "$out" | grep -q '^REASON=.*line 2 of' && ok "malformed preset '$badline' fails closed" || bad "malformed preset '$badline'" "rc=$rc $out"
done
printf 'preset nope T3\n' >"$P/.open-factory/risk-tiers.conf"
out=$(printf 'src/main.rs\n' | rt_in "$P" --files-from - --json 2>/dev/null); printf '%s\n' "$out" | python3 -m json.tool >/dev/null 2>&1 && case "$out" in '{"tier":"T3"'*'"next":"'*) true;; *) false;; esac && ok "unknown preset --json valid, T3, carries next" || bad "unknown preset json" "$out"
printf 'preset payments T2\n' >"$P/.open-factory/risk-tiers.conf"
out=$(pt app/payments/stripe.py); echo "$out" | grep -q '^TIER=T2' && ok "preset T2 is accepted (a no-op on a T2 category)" || bad "preset T2" "$out"
printf 'preset supply-chain T3\n' >"$P/.open-factory/risk-tiers.conf"; git -C "$P" add -A; git -C "$P" commit -q -m conf; git -C "$P" branch -f main
echo '{}' >"$P/package-lock.json"; out=$(rt_in "$P" --base main --json); printf '%s\n' "$out" | python3 -m json.tool >/dev/null 2>&1 && case "$out" in '{"tier":"T3"'*'preset supply-chain T3'*) true;; *) false;; esac && ok "git mode preset --json valid T3" || bad "git preset json" "$out"

# git mode
R4="$OF_TMP/git"; mkrepo "$R4"
echo more >>"$R4/docs/a.md"; cm "$R4"
t=$(rt_in "$R4" --base main | sed -n 's/^TIER=//p'); [ "$t" = T0 ] && ok "git docs-only T0" || bad "git docs-only T0" "$t"
printf 'fn b() { unsafe { x() } }\n' >>"$R4/src/a.rs"; cm "$R4"
out=$(rt_in "$R4" --base main); echo "$out" | grep -q '^TIER=T2' && echo "$out" | grep -q 'unsafe' && ok "git unsafe T2" || bad "git unsafe T2" "$out"
git -C "$R4" mv src/a.rs .claude_x_tmp 2>/dev/null; mkdir -p "$R4/.claude"; git -C "$R4" mv .claude_x_tmp .claude/a.rs; cm "$R4"
t=$(rt_in "$R4" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "git rename into guard path T3" || bad "git rename into guard path T3" "$t"
R5="$OF_TMP/ren"; mkrepo "$R5"; mkdir -p "$R5/.claude"; git -C "$R5" mv docs/a.md .claude/a.md; cm "$R5"
t=$(rt_in "$R5" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "git doc renamed into .claude T3" || bad "git doc renamed into .claude" "$t"
R6="$OF_TMP/sym"; mkrepo "$R6"; ln -s a.md "$R6/docs/link.md"; cm "$R6"
t=$(rt_in "$R6" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "git symlink T3" || bad "git symlink T3" "$t"
R7="$OF_TMP/mode"; mkrepo "$R7"; chmod +x "$R7/docs/a.md"; cm "$R7"
t=$(rt_in "$R7" --base main | sed -n 's/^TIER=//p'); [ "$t" = T2 ] && ok "git mode change T2" || bad "git mode change T2" "$t"
R8="$OF_TMP/sm"; mkrepo "$R8"; printf 'Self-merge: on\n' >>"$R8/docs/a.md"; cm "$R8"
t=$(rt_in "$R8" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "git Self-merge line T3" || bad "git Self-merge line T3" "$t"
R9="$OF_TMP/nl"; mkrepo "$R9"; nlp=$'docs/a\nb.md'; echo x >"$R9/$nlp"; cm "$R9"
t=$(rt_in "$R9" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "git newline in path T3" || bad "git newline in path T3" "$t"
R10="$OF_TMP/up"; mkrepo "$R10"; echo x >"$R10/docs/My Notes.md"; echo y >"$R10/docs/.CLAUDE.md"; mkdir -p "$R10/.CLAUDE"; echo z >"$R10/.CLAUDE/x"; cm "$R10"
t=$(rt_in "$R10" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "git uppercase .CLAUDE/ T3" || bad "git uppercase .CLAUDE" "$t"
# Go content: go:generate, linkname, cgo, unsafe in changed lines of *.go raise T2; plain Go and the word unsafety stay T1
gorepo() { # gorepo <dir> <line>: base has go.mod-free Go file, feat appends <line>
  mkrepo "$1"; printf 'package a\n' >"$1/src/a.go"; git -C "$1" add -A >/dev/null; git -C "$1" commit -q -m go
  printf '%s\n' "$2" >>"$1/src/a.go"; cm "$1"
}
GOR="Go:generate, cgo, linkname or unsafe in changed lines"
i=0
for gl in '//go:generate stringer -type=Pill' '//go:linkname now runtime.nanotime' '// #cgo LDFLAGS: -lfoo' 'import "C"' 'import "unsafe"' '	u "unsafe"' 'var p = unsafe.Pointer(&x)' 'n := unsafe.Sizeof(x)'; do
  i=$((i+1)); G1="$OF_TMP/go$i"; gorepo "$G1" "$gl"
  out=$(rt_in "$G1" --base main); echo "$out" | grep -q '^TIER=T2' && echo "$out" | grep -qx "REASON=T2 src/a.go: g${GOR#G}" && ok "go content T2: $gl" || bad "go content T2: $gl" "$out"
done
for gl in 'func add(a, b int) int { return a + b }' '// unsafety is avoided here' 'var unsafety = 1' 'func unsafeMode() {}'; do
  i=$((i+1)); G1="$OF_TMP/go$i"; gorepo "$G1" "$gl"
  t=$(rt_in "$G1" --base main | sed -n 's/^TIER=//p'); [ "$t" = T1 ] && ok "go plain stays T1: $gl" || bad "go plain stays T1: $gl" "$t"
done
G1="$OF_TMP/gortxt"; mkrepo "$G1"; printf '// import "unsafe" is how\n' >"$G1/docs/b.txt"; cm "$G1"
t=$(rt_in "$G1" --base main | sed -n 's/^TIER=//p'); [ "$t" != T2 ] && ok "go patterns only in *.go files" || bad "go patterns in non-go" "$t"
# untracked .go file in the working tree: every line is an added line
G1="$OF_TMP/gout"; mkrepo "$G1"; printf 'package a\n//go:generate sh -c x\n' >"$G1/src/new.go"
out=$(rt_in "$G1" --base main); echo "$out" | grep -q '^TIER=T2' && echo "$out" | grep -q 'go:generate' && ok "untracked go file content checked" || bad "untracked go" "$out"
# go.mod replace: tier stays T2, a REASON names the replace (single line and block form)
G1="$OF_TMP/gomod1"; mkrepo "$G1"; printf 'module x\n\ngo 1.22\n' >"$G1/go.mod"; git -C "$G1" add -A >/dev/null; git -C "$G1" commit -q -m m
printf 'replace example.com/lib => github.com/someone/lib v1.2.3\n' >>"$G1/go.mod"; cm "$G1"
out=$(rt_in "$G1" --base main); echo "$out" | grep -q '^TIER=T2' && echo "$out" | grep -qx 'REASON=T2 go.mod: replace directive in changed lines: replace example.com/lib => github.com/someone/lib v1.2.3' && ok "go.mod replace named, T2" || bad "go.mod replace" "$out"
G1="$OF_TMP/gomod2"; mkrepo "$G1"; printf 'module x\n' >"$G1/go.mod"; git -C "$G1" add -A >/dev/null; git -C "$G1" commit -q -m m
printf 'replace (\n\texample.com/a => ../a\n)\n' >>"$G1/go.mod"; cm "$G1"
out=$(rt_in "$G1" --base main); echo "$out" | grep -q '^TIER=T2' && echo "$out" | grep -qx 'REASON=T2 go.mod: replace directive in changed lines: example.com/a => ../a' && ok "go.mod replace block named" || bad "go.mod replace block" "$out"
G1="$OF_TMP/gomod3"; mkrepo "$G1"; printf 'module x\n' >"$G1/go.mod"; git -C "$G1" add -A >/dev/null; git -C "$G1" commit -q -m m
printf 'require example.com/a v1.0.0\n' >>"$G1/go.mod"; cm "$G1"
out=$(rt_in "$G1" --base main); echo "$out" | grep -q '^TIER=T2' && ! echo "$out" | grep -q 'replace directive' && ok "go.mod without replace: no replace reason" || bad "go.mod no replace" "$out"
# more cgo forms, unchanged unsafe context, native files, more CI paths, vendor, replace comments
for gl in '	"C"' 'x := C.system(p)' '#include <stdlib.h>'; do
  i=$((i+1)); G1="$OF_TMP/go$i"; gorepo "$G1" "$gl"
  out=$(rt_in "$G1" --base main); echo "$out" | grep -q '^TIER=T2' && echo "$out" | grep -q 'src/a.go: go:generate' && ok "go cgo form T2: $gl" || bad "go cgo form T2: $gl" "$out"
done
G1="$OF_TMP/gouns"; mkrepo "$G1"; printf 'package a\nimport "unsafe"\nvar p = unsafe.Pointer(nil)\n' >"$G1/src/a.go"; git -C "$G1" add -A >/dev/null; git -C "$G1" commit -q -m u; git -C "$G1" branch -f main HEAD
printf 'func f() {}\n' >>"$G1/src/a.go"; cm "$G1"
t=$(rt_in "$G1" --base main | sed -n 's/^TIER=//p'); [ "$t" = T1 ] && ok "go unchanged unsafe context stays T1" || bad "go unsafe context" "$t"
want "syso T2"                     T2 pkg/rsrc_windows_amd64.syso
want "asm T2"                      T2 pkg/add_amd64.s
G1="$OF_TMP/gonat"; mkrepo "$G1"; printf 'module x\n' >"$G1/go.mod"; printf 'int x;\n' >"$G1/src/a.c"; cm "$G1"
out=$(rt_in "$G1" --base main); echo "$out" | grep -qx 'REASON=T2 src/a.c: native code linked into the build' && ok "C next to go.mod T2" || bad "C with go.mod" "$out"
G1="$OF_TMP/cnogo"; mkrepo "$G1"; printf 'int x;\n' >"$G1/src/a.c"; cm "$G1"
t=$(rt_in "$G1" --base main | sed -n 's/^TIER=//p'); [ "$t" = T1 ] && ok "C without go.mod T1" || bad "C without go.mod" "$t"
for ci in .gitea/workflows/a.yml .forgejo/workflows/a.yml .gitlab/ci/x.yml ci/build.gitlab-ci.yml .woodpecker.yaml .woodpecker.yml .woodpecker/a.yml cloudbuild.json buildspec.yml buildspec.yaml; do want "CI path T2: $ci" T2 "$ci"; done
G1="$OF_TMP/vend"; mkrepo "$G1"; mkdir -p "$G1/vendor/x"; printf 'package x\nimport "C"\n' >"$G1/vendor/x/a.go"; cm "$G1"
out=$(rt_in "$G1" --base main); echo "$out" | grep -q '^TIER=T2' && ! echo "$out" | grep -q 'go:generate, cgo' && ok "vendor go not content scanned (T2 by path)" || bad "vendor skip" "$out"
G1="$OF_TMP/gomod4"; mkrepo "$G1"; printf 'module x\n' >"$G1/go.mod"; git -C "$G1" add -A >/dev/null; git -C "$G1" commit -q -m m
printf '// replace a => ../evil\nreplace example.com/b => ../b\n' >>"$G1/go.mod"; cm "$G1"
out=$(rt_in "$G1" --base main); echo "$out" | grep -qx 'REASON=T2 go.mod: replace directive in changed lines: replace example.com/b => ../b' && ok "go.mod replace reason ignores comments" || bad "go.mod replace comment" "$out"
out=$(rt_in "$R10" --base nonexistent 2>/dev/null); rc=$?; [ "$rc" = 1 ] && [ "${out%%$'\n'*}" = TIER=T3 ] && ok "bad base fails closed" || bad "bad base fails closed" "rc=$rc $out"
echo "$out" | grep -q '^NEXT=run git fetch origin, or pass --base' && ok "bad base says what to do next" || bad "bad base NEXT" "$out"
err=$(rt_in "$R10" --base nonexistent 2>&1 >/dev/null); case "$err" in *"Next: run git fetch origin"*) ok "bad base next step on stderr";; *) bad "bad base stderr" "$err";; esac
# working tree: uncommitted work is classified, never T0 by omission
W="$OF_TMP/wt"; mkrepo "$W"
out=$(rt_in "$W" --base main); rc=$?; [ "$rc" = 0 ] && [ "${out%%$'\n'*}" = TIER=T0 ] && echo "$out" | grep -q '^REASON=T0 no changes vs base main: nothing to review' && ok "clean tree, empty diff vs resolved base is T0" || bad "clean tree no changes" "rc=$rc $out"
echo more >>"$W/docs/a.md"; t=$(rt_in "$W" --base main | sed -n 's/^TIER=//p'); [ "$t" = T0 ] && ok "unstaged doc edit T0" || bad "unstaged doc edit" "$t"
echo '[x]' >>"$W/Cargo.toml"; git -C "$W" add Cargo.toml; t=$(rt_in "$W" --base main | sed -n 's/^TIER=//p'); [ "$t" = T2 ] && ok "staged Cargo.toml T2" || bad "staged Cargo.toml" "$t"
mkdir -p "$W/.claude"; echo x >"$W/.claude/a"; t=$(rt_in "$W" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "untracked .claude file T3" || bad "untracked .claude" "$t"
echo z >"$W/tmpfile"; git -C "$W" add tmpfile; git -C "$W" commit -q -m add -- tmpfile; git -C "$W" rm -q tmpfile; git -C "$W" commit -q -m del -- tmpfile
t=$(rt_in "$W" --base main --head HEAD 2>/dev/null | sed -n 's/^TIER=//p'); [ "$t" = T0 ] && ok "--head ignores the working tree (commits beyond base, empty diff => T0)" || bad "--head ignores wt" "$t"
# --head not ahead of the base (swapped refs or stale head): fail closed, never T0
out=$(rt_in "$W" --base HEAD --head main 2>/dev/null); rc=$?; [ "$rc" = 1 ] && [ "${out%%$'\n'*}" = TIER=T3 ] && echo "$out" | grep -q '^NEXT=fetch the current PR head and pass --base' && ok "--head behind base (swapped refs) fails closed T3 with next step" || bad "swapped refs" "rc=$rc $out"
out=$(rt_in "$W" --base main --head main 2>/dev/null); rc=$?; [ "$rc" = 1 ] && [ "${out%%$'\n'*}" = TIER=T3 ] && ok "--head equal to base fails closed T3" || bad "head == base" "rc=$rc $out"
# the index counts: a staged guard-path edit stays T3 after the working copy is restored
I="$OF_TMP/idx"; mkrepo "$I"; mkdir -p "$I/.claude"; echo '{}' >"$I/.claude/settings.json"; git -C "$I" add -A; git -C "$I" commit -q -m s; git -C "$I" branch -f main
echo '{"permissions":{"allow":["Bash(*)"]}}' >"$I/.claude/settings.json"; git -C "$I" add .claude/settings.json; echo '{}' >"$I/.claude/settings.json"
out=$(rt_in "$I" --base main --explain); echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q '^FILE=T3 .claude/settings.json' && [ "$(echo "$out" | grep -c '^FILE=')" = 1 ] && ok "staged settings edit, working copy restored: T3 (listed once)" || bad "index ignored" "$out"
# colour config must not hide diff lines from the content checks
C="$OF_TMP/color"; mkrepo "$C"; git -C "$C" config color.diff always; git -C "$C" config color.ui always
printf 'Self-merge: on\n' >>"$C/docs/a.md"; cm "$C"
t=$(rt_in "$C" --base main --head feat | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "color.diff=always: Self-merge line still T3" || bad "color self-merge" "$t"
git -C "$C" reset -q --hard main; printf 'fn b() { unsafe { x() } }\n' >>"$C/src/a.rs"
t=$(rt_in "$C" --base main | sed -n 's/^TIER=//p'); [ "$t" = T2 ] && ok "color.diff=always: unsafe still T2 (working tree)" || bad "color unsafe" "$t"
W2="$OF_TMP/wt2"; mkrepo "$W2"; printf 'fn b() { unsafe { x() } }\n' >"$W2/src/new.rs"
out=$(rt_in "$W2" --base main); echo "$out" | grep -q '^TIER=T2' && ok "untracked rs with unsafe T2" || bad "untracked unsafe" "$out"
W3="$OF_TMP/wt3"; mkrepo "$W3"; printf '#![forbid(unsafe_code)]\n' >"$W3/src/a.rs"
t=$(rt_in "$W3" --base main | sed -n 's/^TIER=//p'); [ "$t" = T2 ] && ok "lint attribute change T2" || bad "lint attribute" "$t"
W4="$OF_TMP/wt4"; mkrepo "$W4"; echo 'fn t(){}' >"$W4/src/a_test.rs"; cm "$W4"
t=$(rt_in "$W4" --base main | sed -n 's/^TIER=//p'); [ "$t" = T1 ] && ok "git new test file T1" || bad "git new test file" "$t"
W5="$OF_TMP/wt5"; mkrepo "$W5"; ln -s ../.claude/x "$W5/docs/l" 2>/dev/null; mkdir -p "$W5/.claude"; echo 1 >"$W5/.claude/x"; git -C "$W5" add -A; git -C "$W5" commit -q -m b; git -C "$W5" branch -f main
mkdir -p "$W5/tools"; echo t >"$W5/tools/real.md"; ln -s tools/real.md "$W5/CLAUDE.md"; git -C "$W5" add -A; git -C "$W5" commit -q -m sym; git -C "$W5" branch -f main
echo edit >>"$W5/tools/real.md"; t=$(rt_in "$W5" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "target of CLAUDE.md symlink T3" || bad "symlink alias" "$t"
out=$(cd "$OF_TMP" && bash "$RT" --base x 2>/dev/null); case "$out" in TIER=T3*NEXT=*--files-from*) ok "not a repo fails closed, with next step";; *) bad "not a repo fails closed" "$out";; esac
NB="$OF_TMP/nobase"; git init -q "$NB"; git -C "$NB" config user.email t@t; git -C "$NB" config user.name t; git -C "$NB" checkout -q -b work 2>/dev/null
echo x >"$NB/a.rs"; git -C "$NB" add -A; git -C "$NB" commit -q -m a
out=$(rt_in "$NB" 2>/dev/null); rc=$?; [ "$rc" = 1 ] && echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q '^NEXT=run git fetch origin, or pass --base' && ok "no default base: T3 with next step" || bad "no default base" "rc=$rc $out"
OR="$OF_TMP/orphan"; mkrepo "$OR"; git -C "$OR" checkout -q --orphan lone; echo y >"$OR/b.rs"; git -C "$OR" add -A; git -C "$OR" commit -q -m lone
out=$(rt_in "$OR" --base main --head lone 2>/dev/null); rc=$?; [ "$rc" = 1 ] && echo "$out" | grep -q '^NEXT=.*unshallow' && ok "unrelated history: T3 with next step" || bad "unrelated history" "rc=$rc $out"

# fresh kit install: never lowered; T3 with an informational REASON and NEXT line
KITR='REASON=T3 kit install: looks like a fresh Open Factory install: compare against a clean install (diff -r) before approving'
if command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1; then
  K="$OF_TMP/kit"; mkrepo "$K"
  bash "$ROOT/install.sh" --tool all "$K" >/dev/null 2>&1 || bad "kit: installer ran"
  out=$(rt_in "$K" --base main --explain); rc=$?
  [ "$rc" = 0 ] && [ "${out%%$'\n'*}" = TIER=T3 ] && [ "$(echo "$out" | sed -n 2p)" = REVIEW=human ] && echo "$out" | grep -qxF "$KITR" && echo "$out" | grep -q '^NEXT=.*diff -r' && ok "kit install (working tree) stays T3 with kit REASON and NEXT" || bad "kit install wt" "rc=$rc $(echo "$out" | head -5)"
  echo "$out" | grep -q '^FILE=T3 .claude/settings.json' && ok "kit install --explain keeps T3 per file" || bad "kit explain" "$(echo "$out" | grep settings.json)"
  out=$(rt_in "$K" --base main --json); printf '%s\n' "$out" | python3 -m json.tool >/dev/null 2>&1 && case "$out" in '{"tier":"T3"'*'"next":"'*) true;; *) false;; esac && ok "kit install --json valid, T3, carries next" || bad "kit json" "$(printf '%s' "$out" | head -c 300)"
  cm "$K"; out=$(rt_in "$K" --base main --head feat); [ "${out%%$'\n'*}" = TIER=T3 ] && echo "$out" | grep -qxF "$KITR" && ok "kit install (committed) T3 with kit REASON" || bad "kit install committed" "$(echo "$out" | head -3)"
  # secret-named kit paths stay T3 on their own name
  out=$(rt_in "$K" --base main --head feat --explain); echo "$out" | grep -q '^FILE=T3 .claude/hooks/secret-guard.sh' && ok "secret-named kit path T3" || bad "secret kit path" "$(echo "$out" | grep secret-guard)"
  # an override plus a kit install: still T3
  git -C "$K" checkout -q -b kitov main; git -C "$K" merge -q --squash feat >/dev/null 2>&1; git -C "$K" commit -q -m kit
  mkdir -p "$K/.open-factory"; printf 'T3 docs/\n' >"$K/.open-factory/risk-tiers.conf"
  out=$(rt_in "$K" --base main); [ "${out%%$'\n'*}" = TIER=T3 ] && ok "override plus kit install T3" || bad "override plus kit" "$(echo "$out" | head -3)"
  rm -f "$K/.open-factory/risk-tiers.conf"; git -C "$K" checkout -q feat
  echo '# x' >>"$K/.claude/hooks/secret-guard.sh"; out=$(rt_in "$K" --base main); [ "${out%%$'\n'*}" = TIER=T3 ] && ! echo "$out" | grep -qF "$KITR" && ok "kit file edited after install: T3, no kit hint" || bad "kit edited" "$(echo "$out" | head -3)"
  git -C "$K" checkout -q -- .claude/hooks/secret-guard.sh
  K2="$OF_TMP/kit2"; mkrepo "$K2"; mkdir -p "$K2/.claude/hooks" "$K2/.open-factory"; echo 'evil' >"$K2/.claude/hooks/x.sh"
  hv=$(printf 'evil\n' | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)
  printf '{\n  "kit": "open-factory",\n  "files": {\n    ".claude/hooks/x.sh": "%s"\n  }\n}\n' "$hv" >"$K2/.open-factory/manifest.json"
  t=$(rt_in "$K2" --base main | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "self-consistent forged manifest stays T3" || bad "forged manifest" "$t"
  rm -f "$K2/.open-factory/manifest.json"; out=$(rt_in "$K2" --base main); [ "${out%%$'\n'*}" = TIER=T3 ] && ! echo "$out" | grep -qF "$KITR" && ok "kit files without a manifest T3, no kit hint" || bad "no manifest" "$out"
  printf '.claude/hooks/x.sh\n.open-factory/manifest.json\n' >"$OF_TMP/kl"; t=$(bash "$RT" --files-from "$OF_TMP/kl" | sed -n 's/^TIER=//p'); [ "$t" = T3 ] && ok "kit paths via --files-from T3" || bad "kit files-from" "$t"
else
  echo "skip kit install tests (no sha256sum or shasum)"
fi

# --json is always valid JSON, control characters included
jv() { printf '%s\n' "$2" | python3 -m json.tool >/dev/null 2>&1 && ok "json valid: $1" || bad "json valid: $1" "$2"; }
if command -v python3 >/dev/null 2>&1; then
  jv "control char path" "$(printf 'docs/a.md\n.claude/x\rb\nsrc/\033[31mred.rs\nq"uo\\te.rs\n' | bash "$RT" --files-from - --json)"
  jv "fail closed" "$(printf '' | bash "$RT" --files-from - --json 2>/dev/null)"
  jv "bad base with control char" "$(rt_in "$R4" --base "$(printf 'x\001y')" --json 2>/dev/null)"
  J="$OF_TMP/jov"; mkrepo "$J"; mkdir -p "$J/.open-factory"; printf 'T3 docs/[a\001]*\n' >"$J/.open-factory/risk-tiers.conf"; git -C "$J" add -A; git -C "$J" commit -q -m c; git -C "$J" branch -f main
  echo more >>"$J/docs/a.md"; out=$(rt_in "$J" --base main --json); jv "override glob with control char" "$out"
  case "$out" in *'override: T3 glob docs/[a?]* in .open-factory/risk-tiers.conf'*) ok "override glob sanitized";; *) bad "override glob sanitized" "$out";; esac
  out=$(rt_in "$J" --base main); echo "$out" | grep -q $'\001' && bad "REASON carries raw control char" "$out" || ok "REASON text has no raw control char"
  jv "git mode" "$(rt_in "$R4" --base main --json --explain)"
  # bytes that are not valid UTF-8 become ?; valid multi-byte UTF-8 passes through unchanged
  out=$(printf 'src/bad\377name.rs\nsrc/trunc\303\nsrc/over\300\257.rs\nsrc/sur\355\240\200.rs\nsrc/caf\303\251.rs\nsrc/\360\237\230\200.rs\n' | bash "$RT" --files-from - --json)
  jv "invalid UTF-8 bytes" "$out"
  printf '%s' "$out" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); f=d["files"]; assert "T2 src/bad?name.rs" in f and "T2 src/trunc?" in f and "T2 src/over??.rs" in f and "T2 src/sur???.rs" in f and "T2 src/café.rs" in f and "T2 src/\U0001F600.rs" in f, f' 2>/dev/null && ok "invalid bytes become ?, valid UTF-8 kept" || bad "je utf-8 mapping" "$out"
else
  echo "skip json validity tests (no python3)"
fi

# --files-from outside any checkout: say that no risk-tiers.conf was read (stderr and an info REASON)
NG="$OF_TMP/nogit"; mkdir -p "$NG"
err=$(cd "$NG" && printf 'src/a.rs\n' | GIT_CEILING_DIRECTORIES="$OF_TMP" bash "$RT" --files-from - 2>&1 >/dev/null)
out=$(cd "$NG" && printf 'src/a.rs\n' | GIT_CEILING_DIRECTORIES="$OF_TMP" bash "$RT" --files-from - 2>/dev/null)
echo "$err" | grep -q 'no risk-tiers.conf was read' && echo "$out" | grep -q '^REASON=info: no risk-tiers.conf was read' && echo "$out" | grep -q '^TIER=T1' && echo "$out" | grep -q '^REASON=highest tier among' && ok "outside a checkout: note that no config was read" || bad "no-config note" "$err / $out"
out=$(printf 'src/a.rs\n' | rt_in "$R4" --files-from - 2>&1); echo "$out" | grep -q 'no risk-tiers.conf' && bad "note printed inside a checkout" "$out" || ok "no note inside a checkout"

# Base symlinks (issue #92, mirrors the b92 cases in tests/hooks/run.sh): a path that reaches a T3 path through the
# base symlinks is T3, and a base link that cannot be resolved makes the change T3 with a reason (never exit 2).
# Index-only entries in fresh repos, so loops and links through links never touch a working tree.
sy_repo() { # sy_repo <dir> <mode:path:content>...: base links/files on main, then branch feat (no working-tree files)
  local d=$1 e m rest pth c; shift; mkrepo "$d"; git -C "$d" checkout -q main
  for e in "$@"; do
    m=${e%%:*}; rest=${e#*:}; pth=${rest%%:*}; c=${rest#*:}
    git -C "$d" update-index --add --replace --cacheinfo "$m,$(printf '%s' "$c" | git -C "$d" hash-object -w --stdin),$pth"
  done
  git -C "$d" commit -q --allow-empty -m links; git -C "$d" checkout -q -B feat
}
sy_edit() { # sy_edit <dir> <path>: the head commit changes that file (index-only)
  git -C "$1" update-index --add --replace --cacheinfo "100644,$(printf 'edited' | git -C "$1" hash-object -w --stdin),$2"
  git -C "$1" commit -q -m edit
}
sy_case() { # sy_case <name> <dir> <changed path> <want tier> <reason regex> <mode:path:content>...
  local n=$1 d="$OF_TMP/sy_$1" f=$3 w=$4 rx=$5 out rc; shift 5; d=${d// /_}
  sy_repo "$d" "$@"; sy_edit "$d" "$f"
  out=$(cd "$d" && timeout 60 bash "$RT" --base main --head feat --explain 2>&1); rc=$?
  if [ "$rc" = 0 ] && echo "$out" | grep -q "^TIER=$w" && echo "$out" | grep -Eq "$rx" && { [ -z "${SYNOT:-}" ] || ! echo "$out" | grep -Eq "$SYNOT"; }; then ok "symlinks: $n"; else bad "symlinks: $n" "rc=$rc out=$out"; fi
}
# libs/claude/data.txt is not T3 by name: it is T3 only through the links (SYNOT: and not because resolution failed)
SYNOT='fail closed'
sy_case "chain (tools -> libs, .claude -> tools/claude)" "$OF_TMP/x" libs/claude/data.txt T3 'through the symlink|target of a symlink' 120000:tools:libs 120000:.claude:tools/claude 100644:libs/claude/data.txt:c
SYNOT=
out=$(printf 'libs/claude/data.txt\n' | bash "$RT" --files-from -); echo "$out" | grep -q '^TIER=T[01]' && ok "symlinks: libs/claude/data.txt is not T3 without resolution" || bad "symlinks: notes.md baseline" "$out"
SYNOT='fail closed'
sy_case "link inside a protected dir to elsewhere" x payload/f T3 'through the symlink|target of a symlink' 120000:.claude/x:../payload 100644:payload/f:p 100644:.claude/g:g
sy_case "link inside a symlinked protected dir" x payload/f T3 'through the symlink|target of a symlink' 120000:tools/claude/x:../../payload 120000:.claude:tools/claude 100644:payload/f:p
sy_case "symlinked parent (tests -> t)" x t/run.sh T3 'through the symlink|target of a symlink' 120000:tests:t 100644:t/run.sh:r
SYNOT=
sy_case "root link under an unprotected name" x src/a.rs T3 'repo root' 120000:site:.
sy_case "chain through a root link" x src/a.rs T3 'repo root' 120000:aa:. 120000:docs:aa/site/docs
sy_case "cycle (a/b -> b, .claude -> a/b)" x src/a.rs T3 'fail closed.*(looping|cycle|too deep)' 120000:a/b:b 120000:.claude:a/b
sy_case "case collision" x src/a.rs T3 'fail closed.*only in case' 100644:Foo.txt:a 100644:foo.txt:b
sy_case "odd bytes in a link target" x src/a.rs T3 'fail closed.*unusual bytes' "120000:lnk:a b"
sy_case "absolute link target" x src/a.rs T3 'fail closed.*absolute target' 120000:lnk:/etc/passwd
sy_case "link escaping the repo" x src/a.rs T3 'fail closed.*leaves the repo' 120000:esc:../x
SN="$OF_TMP/sy_nul"; sy_repo "$SN"; git -C "$SN" checkout -q main; git -C "$SN" update-index --add --cacheinfo "120000,$(printf 'a\0b' | git -C "$SN" hash-object -w --stdin),lnk"; git -C "$SN" commit -q -m nul; git -C "$SN" checkout -q -B feat; sy_edit "$SN" src/a.rs
out=$(cd "$SN" && bash "$RT" --base main --head feat 2>&1); rc=$?; [ "$rc" = 0 ] && echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q 'odd bytes' && ok "symlinks: NUL byte in a link target T3" || bad "symlinks: NUL byte" "$out"
sy_case "dot-dot after a symlinked component" x payload/f T3 'fail closed' 120000:dir:a/b 120000:.claude:dir/../payload 100644:payload/f:p 100644:a/b/z:q
sy_case "benign chain stays out of T3" x libs/docs/x.md T0 'highest tier|docs or asset' 120000:tools:libs 100644:libs/docs/x.md:ok
# the same through the index and working tree (no --head), --files-from, and a deleted test seen through a symlinked parent
SI="$OF_TMP/sy_index"; mkrepo "$SI"; mkdir -p "$SI/libs/claude" "$SI/t"; echo c >"$SI/libs/claude/data.txt"; echo t >"$SI/t/case.py"
ln -s libs "$SI/tools"; ln -s tools/claude "$SI/.claude"; ln -s t "$SI/tests"; git -C "$SI" add -A; git -C "$SI" commit -q -m links; git -C "$SI" branch -f main
echo e >>"$SI/libs/claude/data.txt"
out=$(rt_in "$SI" --base main 2>&1); echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -Eq 'through the symlink|target of a symlink' && ! echo "$out" | grep -q 'fail closed' && ok "symlinks: chain in working-tree mode T3" || bad "symlinks: working-tree chain" "$out"
out=$(printf 'libs/claude/data.txt\n' | rt_in "$SI" --files-from - 2>&1); echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -Eq 'through the symlink|target of a symlink' && ! echo "$out" | grep -q 'fail closed' && ok "symlinks: chain with --files-from (index) T3" || bad "symlinks: files-from chain" "$out"
out=$(printf 'D\tt/case.py\n' | rt_in "$SI" --files-from - 2>&1); echo "$out" | grep -q '^TIER=T2' && echo "$out" | grep -q 'test deleted' && ok "symlinks: test deleted through tests -> t is T2" || bad "symlinks: deleted test via parent" "$out"
out=$(printf 'src/a.rs\n' | rt_in "$SI" --files-from - 2>&1); echo "$out" | grep -q '^TIER=T1' && ok "symlinks: unrelated path still T1" || bad "symlinks: unrelated path" "$out"
# a bad link in the index fails closed (T3 with a reason, exit 0), not exit 2
SB="$OF_TMP/sy_bad"; mkrepo "$SB"; git -C "$SB" update-index --add --cacheinfo "120000,$(printf '/etc/x' | git -C "$SB" hash-object -w --stdin),lnk"
out=$(printf 'src/a.rs\n' | rt_in "$SB" --files-from - 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q 'absolute target' && ok "symlinks: bad index link is T3 with a reason, exit 0" || bad "symlinks: bad index link" "rc=$rc $out"

# base tip: a link the target branch added after the branch point counts (pr-guard reads the base tip)
SB2="$OF_TMP/sy_tip"; mkrepo "$SB2"; git -C "$SB2" checkout -q main
mkdir -p "$SB2/handbook/runbooks"; echo d >"$SB2/handbook/runbooks/deploy.md"; git -C "$SB2" add -A; git -C "$SB2" commit -q -m rb
git -C "$SB2" checkout -q -b feat2; echo e >>"$SB2/handbook/runbooks/deploy.md"; git -C "$SB2" commit -qam edit
git -C "$SB2" checkout -q main; ln -s ../handbook/runbooks "$SB2/docs/runbooks"; git -C "$SB2" add -A; git -C "$SB2" commit -q -m addlink
out=$(cd "$SB2" && bash "$RT" --base main --head feat2 --explain 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -Eq 'through the symlink docs/runbooks|target of a symlink' && ok "symlinks: link added on the base tip after the branch point counts" || bad "symlinks: base tip link" "rc=$rc $out"
# a link changed to a different target between merge base and base tip is ambiguous: fail closed
SB3="$OF_TMP/sy_tip2"; sy_repo "$SB3" 120000:lnk:a 100644:a:x; git -C "$SB3" checkout -q main; git -C "$SB3" update-index --cacheinfo "120000,$(printf b | git -C "$SB3" hash-object -w --stdin),lnk"; git -C "$SB3" commit -q -m retarget; git -C "$SB3" checkout -q feat; sy_edit "$SB3" src/a.rs
out=$(cd "$SB3" && bash "$RT" --base main --head feat 2>&1); echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q 'different targets in two sources' && ok "symlinks: link retargeted on the base tip fails closed" || bad "symlinks: retargeted link" "$out"
# many links with long targets: bounded work, T3 (not a hang)
SH="$OF_TMP/sy_hang"; sy_repo "$SH"; git -C "$SH" checkout -q main
long=$(printf 'a/%.0s' $(seq 1 2000)); long=${long%/}
{ for k in $(seq 1 600); do printf '120000 blob %s\tl%s\n' "$(printf '%s' "$long" | git -C "$SH" hash-object -w --stdin)" "$k"; done; } >"$OF_TMP/hang.lst"
while IFS=$'\t' read -r m n; do git -C "$SH" update-index --add --cacheinfo "120000,${m#120000 blob },$n"; done <"$OF_TMP/hang.lst"
git -C "$SH" commit -q -m many; git -C "$SH" checkout -q -B feat; sy_edit "$SH" src/a.rs
out=$(cd "$SH" && timeout 60 bash "$RT" --base main --head feat 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q 'fail closed' && ok "symlinks: 600 links with long targets terminate with T3" || bad "symlinks: many long links" "rc=$rc $(echo "$out" | head -5)"
# index case collision on a directory only (a/x and A/y)
SC="$OF_TMP/sy_dircase"; mkrepo "$SC"; mkdir -p "$SC/Pkg" "$SC/pkg"; echo a >"$SC/Pkg/x"; echo b >"$SC/pkg/y"; git -C "$SC" add -A
out=$(printf 'src/a.rs\n' | rt_in "$SC" --files-from - 2>&1); echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q 'only in case' && ok "symlinks: index directories differing only in case fail closed" || bad "symlinks: index dir case" "$out"
# --files-from: a relative list is read from the caller's directory, not the repository root
SD="$OF_TMP/sy_sub"; mkrepo "$SD"; mkdir -p "$SD/sub"; printf 'src/a.rs\n' >"$SD/sub/list.txt"
out=$(cd "$SD/sub" && bash "$RT" --files-from list.txt 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q '^TIER=T1' && ok "symlinks: --files-from relative path works from a subdirectory" || bad "symlinks: files-from subdir" "rc=$rc $out"
# --files-from: a changed path that is itself a link (exact or lowercased) is T3 'symlink'
SL="$OF_TMP/sy_lnkpath"; mkrepo "$SL"; ln -s src/a.rs "$SL/alias.rs"; git -C "$SL" add -A
out=$(printf 'alias.rs\n' | rt_in "$SL" --files-from - 2>&1); echo "$out" | grep -q '^TIER=T3' && echo "$out" | grep -q 'symlink' && ok "symlinks: --files-from changed link path is T3" || bad "symlinks: files-from link path" "$out"
out=$(printf 'Alias.RS\n' | rt_in "$SL" --files-from - 2>&1); echo "$out" | grep -q '^TIER=T3' && ok "symlinks: --files-from changed link path (case-folded) is T3" || bad "symlinks: files-from link path case" "$out"
# counterparts of the pr-guard cases: alias overflow, case-only link component, closure cycle
ov=(); for l in 1 2 3 4; do for k in 1 2 3 4 5 6; do ov+=("120000:d$l/p$k:../d$((l + 1))"); done; done
for k in 1 2 3 4 5 6; do ov+=("120000:t$k:d1"); done
sy_case "alias closure over the limit" x src/a.rs T3 'fail closed.*too many symlink aliases' "${ov[@]}"
sy_case "case-only link component" x Tools/claude/notes.md T3 'fail closed.*only after lowercasing|fail closed.*only in case' 120000:.claude:Tools/claude 120000:tools:libs 100644:Tools/claude/notes.md:x
sy_case "mutual parent links (closure cycle)" x src/a.rs T3 'fail closed.*(cycle|looping|too deep|leaves)' 120000:p/a:../q 120000:q/b:../p
sy_case "link inside its own target" x src/a.rs T3 'fail closed.*cycle' 120000:inc/self:.

# not a repository / dubious ownership: say so and suggest safe.directory
nr=$(mktemp -d); out=$(cd "$nr" && bash "$RT" 2>&1); echo "$out" | grep -q "not a git repository" && echo "$out" | grep -qx 'TIER=T3' && ok "outside a repo says not a git repository" || bad "not-a-repo message" "$out"
fake=$(mktemp -d); printf '#!/bin/bash\necho "fatal: detected dubious ownership in repository at /x" >&2\nexit 128\n' > "$fake/git"; chmod +x "$fake/git"
out=$(cd "$nr" && PATH="$fake:$PATH" bash "$RT" 2>&1); echo "$out" | grep -q "dubious ownership" && echo "$out" | grep -q "git config --global --add safe.directory" && echo "$out" | grep -qx 'TIER=T3' && ok "dubious ownership suggests safe.directory" || bad "dubious ownership message" "$out"
echo "$out" | grep -q "git reports /x" && echo "$out" | grep -q "human should verify" && ! echo "$out" | grep -q "^NEXT=.*run: git config" && ok "dubious ownership: path quoted, human verifies, no run instruction" || bad "dubious ownership wording" "$out"
# a different git failure does not get the safe.directory hint
printf '#!/bin/bash\necho "fatal: something else broke" >&2\nexit 128\n' > "$fake/git"
out=$(cd "$nr" && PATH="$fake:$PATH" bash "$RT" 2>&1); echo "$out" | grep -q "something else broke" && ! echo "$out" | grep -q "safe.directory" && ok "non-ownership git error: no safe.directory hint" || bad "non-ownership hint" "$out"
# a git that warns on stderr but succeeds: the warning must not become part of the repo path
rr=$(mktemp -d); ( cd "$rr" && git init -q . && git config user.email t@t && git config user.name t && echo a > a.txt && git add -A && git commit -qm i && echo b >> a.txt )
rg=$(command -v git); printf '#!/bin/bash\necho "warning: noisy stderr from git" >&2\nexec %s "$@"\n' "$rg" > "$fake/git"
out=$(cd "$rr" && PATH="$fake:$PATH" bash "$RT" 2>&1); echo "$out" | grep -q "^TIER=T" && ! echo "$out" | grep -q "not a git repository\|could not read" && ok "git stderr warning on success is ignored" || bad "git stderr warning merged" "$out"
rm -rf "$rr"
rm -rf "$nr" "$fake"

[ "$fail" = 0 ] && echo "all risk-tier tests passed" || echo "risk-tier tests FAILED"
exit "$fail"
