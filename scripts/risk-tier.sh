#!/usr/bin/env bash
# Usage: scripts/risk-tier.sh [--base REF] [--head REF] [--files-from FILE|-] [--json] [--explain] [--allow-empty]
# Computes the risk tier of a change from its changed paths (see docs/risk-tiers.md). Read-only: it only reads git
# objects (never checks anything out, never runs gh, never evals). Run the BASE branch's copy for a PR you do not trust.
# Output, first lines: TIER=T0|T1|T2|T3, REVIEW=none|one-narrow|two-narrow|human, then one REASON= line per trigger.
# Git mode without --head classifies committed changes AND the working tree (staged, unstaged, untracked non-ignored).
# With --head it classifies only base...head, and a head that is not ahead of the merge base fails closed (T3: swapped
# refs or a stale head). An empty git diff is T0 only in working-tree mode or when head has commits beyond the base;
# an empty --files-from list is T3 (exit 1) unless --allow-empty, since it can mean the producer failed.
# A fresh kit install stays T3; it only gets an informational REASON and NEXT line (see kit_install_ok).
# Every fail-closed exit prints a NEXT= line: the one step that gets a real tier.
# A missing or empty TIER= line means T3: callers must treat it so.
# Exit 0 = computed; 1 = could not compute (a TIER=T3 line is still printed, fail closed); 2 = usage.
# --files-from takes one path per line (a PR's `gh pr diff --name-only`), or `STATUS<TAB>path` / `Rnn<TAB>old<TAB>new`.
# Path-only input cannot see renames' old paths, modes, deleted tests or file content: pair it with pr-guard-paths.sh.
# A path heuristic lags: the tier says who must look, not that the change is safe.
set -u
export LC_ALL=C
usage() { echo "usage: $0 [--base REF] [--head REF] [--files-from FILE|-] [--json] [--explain] [--allow-empty]" >&2; exit 2; }
base="" head="" ffrom="" json=0 explain=0 allow_empty=0
while [ $# -gt 0 ]; do
  case "$1" in
    --base) [ $# -ge 2 ] || usage; base=$2; shift 2;;
    --head) [ $# -ge 2 ] || usage; head=$2; shift 2;;
    --files-from) [ $# -ge 2 ] || usage; ffrom=$2; shift 2;;
    --json) json=1; shift;;
    --explain) explain=1; shift;;
    --allow-empty) allow_empty=1; shift;;
    *) usage;;
  esac
done

NL=$'\n'
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
san() { printf '%s' "$1" | tr '\000-\037\177' '?'; }
# MIRROR of protected_why in scripts/pr-guard-paths.sh (that script cannot be sourced: it runs on load).
# tests/risk-tier/run.sh fails if the two drift apart.
protected_why() { # protected_why <lowercased path> -> reason on stdout, empty if none
  case "/$1" in
    */.claude/*|*/.claude-plugin/*|*/.agents/*|*/.codex/*|*/.cursor/*|*/.gemini/*|*/.github/*|*/.vscode/*|*/.devcontainer/*|*/.cargo/*|*/.githooks/*|*/.husky/*|\
    /rules-src/*|/agents-src/*|/adapters/*|*/.open-factory/*|/evals/*|/tests/eval-compare/*|*/hooks/*|/.lsp.json|/commands/*|/bin/*|/monitors/*|/output-styles/*|/settings.json|/docs/runbooks/*) echo "hook, agent, CI or tool config directory"; return;;
    */agents*.md|*/claude*.md|*/gemini*.md|*/.cursorrules|*/.mcp.json|*/.gitignore|*/.gitattributes|*/.gitmodules|*/codeowners|*/install.sh|*/install.ps1|*/.pre-commit-config.yaml|*/renovate.json*) echo "agent instructions, review control or installer"; return;;
    */scripts/factory-check.sh|*/scripts/pr-guard-paths.sh|/scripts/*|/tests/*.sh|/tests/*.ps1|/tests/*.mjs) echo "factory gate, helper or test-runner script"; return;;
    */.factory/memory/*) echo "agent memory: lessons and principles steer later agents"; return;;
    */.factory/stack.conf) echo "gate commands: stack.conf sets what the verification checks run"; return;;
    */skill.md|/skills/*|/dist/*|/docs/examples/*) echo "skill, generated adapter or sandbox settings example"; return;;
    */clippy.toml|*/.clippy.toml|*/rustfmt.toml|*/.rustfmt.toml|*/rust-toolchain|*/rust-toolchain.toml|*/deny.toml|*/.deny.toml) echo "lint, format or toolchain gate config"; return;;
  esac
}

# name_t3 <lowercased path>: reason if the NAME alone makes it T3 (guard paths, secrets, review control)
name_t3() {
  local w; w=$(protected_why "$1"); [ -n "$w" ] && { echo "guard path: $w"; return; }
  case "$1" in
    *auth*|*crypto*|*secret*|*credential*|*token*|*.pem|*.key|*.p12|*.pfx|*id_rsa*|*id_ed25519*|*/.env|*/.env.*|.env|.env.*|*.keystore) echo "secrets, auth or crypto path"; return;; esac
  case "$1" in
    */.claude*|.claude*|*/skills/*|skills/*|*/agents/*|agents/*|*/hooks/*|hooks/*|*settings*.json|*safe-merge*|*land-pr*|*pr-guard*|*risk-tier*|*reviewer-trust*|.open-factory/*|*/.open-factory/*|*/agents.md|*/claude.md|agents.md|claude.md|*/copilot-instructions.md) echo "agent, skill, hook, settings, instruction or review-control path"; return;; esac
}

# Optional repo override: only ever raises. Every non-comment line must be `T2|T3 <glob>` or `preset <name> T2|T3`
# (tier words in any case); any other line fails closed (T3 + NEXT): an owner who wrote a rule must not silently lose it.
PRESETS="customer-text payments migrations infra supply-chain"
ov_t=(); ov_g=(); pr_n=(); pr_t=(); ov_err="" ln=0 conf_read=0
top=$(git rev-parse --show-toplevel 2>/dev/null || true)
conf="${top:-.}/.open-factory/risk-tiers.conf"
if [ -f "$conf" ] && [ ! -L "$conf" ]; then
  conf_read=1
  while IFS= read -r line || [ -n "$line" ]; do
    ln=$((ln+1))
    line=${line%$'\r'}
    [ "$ln" = 1 ] && line=${line#$'\357\273\277'}   # UTF-8 BOM
    case "$line" in "#"*) continue;; esac
    set -f
    # shellcheck disable=SC2086  # deliberate word splitting of the config line, with globbing off (set -f)
    set -- $line
    set +f
    [ $# -eq 0 ] && continue
    case "$1" in "#"*) continue;; esac
    [ -n "$ov_err" ] && continue
    w1=$(lower "$1"); tw=""
    if [ "$w1" = preset ]; then
      pn=$(lower "${2:-}"); tw=$(lower "${3:-}")
      case " $PRESETS " in *" $pn "*) ;; *) pn="";; esac
      if [ $# -eq 3 ] && [ -n "$pn" ] && { [ "$tw" = t2 ] || [ "$tw" = t3 ]; }; then
        pr_n+=("$pn"); pr_t+=("${tw#t}")
      else
        ov_err="line $ln of .open-factory/risk-tiers.conf is not a known preset ($(san "$line"))"
      fi
      continue
    fi
    if [ $# -eq 2 ] && { [ "$w1" = t2 ] || [ "$w1" = t3 ]; }; then
      ov_t+=("${w1#t}"); ov_g+=("$(lower "$2")")
    else
      ov_err="line $ln of .open-factory/risk-tiers.conf is not a T2|T3 glob override or a preset ($(san "$line"))"
    fi
  done <"$conf"
fi

# Symlink aliasing: a tracked symlink that is, sits at, or sits inside a T3 path makes its (lexically resolved) target T3,
# chained until stable (mirrors pr-guard-paths.sh). Best effort from the index (and the merge base tree in git mode).
normalize() { # normalize <dir> <target>: resolve ./ and ../ lexically; nothing if it escapes
  local out="" part rest="$1/$2" IFS=/ noglob=1
  case $- in *f*) noglob=0;; esac
  set -f
  for part in $rest; do
    case "$part" in
      ""|.) ;;
      ..) case "$out" in */*) out=${out%/*};; ?*) out="";; *) [ "$noglob" = 1 ] && set +f; return 0;; esac;;
      *) out="$out${out:+/}$part";;
    esac
  done
  [ "$noglob" = 1 ] && set +f
  printf '%s' "$out"
}
sl_path=(); sl_tgt=(); ALIASES=$'\n' ALIAS_T3=0
load_symlinks() { # load_symlinks <tree-ish or empty for the index>
  local rec sha lp tgt dir
  if [ -n "$1" ]; then
    while IFS= read -r -d '' rec; do
      [ "${rec%% *}" = 120000 ] || continue
      lp=${rec#*$'\t'}; sha=${rec#* blob }; sha=${sha%%$'\t'*}
      tgt=$(git cat-file blob "$sha" 2>/dev/null) || continue
      dir=${lp%/*}; [ "$dir" = "$lp" ] && dir=""
      sl_path+=("$(lower "$lp")"); sl_tgt+=("$(lower "$(normalize "$dir" "$tgt")")")
    done < <(git ls-tree -r -z "$1" 2>/dev/null)
  else
    while IFS= read -r -d '' rec; do
      [ "${rec%% *}" = 120000 ] || continue
      lp=${rec#*$'\t'}; sha=${rec#* }; sha=${sha%% *}
      tgt=$(git cat-file blob "$sha" 2>/dev/null) || continue
      dir=${lp%/*}; [ "$dir" = "$lp" ] && dir=""
      sl_path+=("$(lower "$lp")"); sl_tgt+=("$(lower "$(normalize "$dir" "$tgt")")")
    done < <(git ls-files -s -z 2>/dev/null)
  fi
}
alias_hit() { local a; while IFS= read -r a; do [ -n "$a" ] || continue; case "$1" in "$a"|"$a"/*) return 0;; esac; done <<<"$ALIASES"; return 1; }
resolve_aliases() {
  local changed=1 i l a
  while [ "$changed" = 1 ]; do
    changed=0
    for i in "${!sl_path[@]}"; do
      l=${sl_path[$i]}
      [ -n "$(name_t3 "$l")" ] || [ -n "$(name_t3 "$l/")" ] || alias_hit "$l" || continue
      a=${sl_tgt[$i]}
      [ -n "$a" ] || { raise 3; ALIAS_T3=1; add_reason "T3 symlink $(san "$l") resolves to the repo root or outside the repo"; continue; }
      case "$ALIASES" in *$'\n'"$a"$'\n'*) ;; *) ALIASES="$ALIASES$a"$'\n'; changed=1;; esac
    done
  done
}

NEXT=""; TIER=0; REASONS=(); FILES=(); WHYS=()   # WHYS[i]: why FILES[i] got its tier, "; " separated (shown by --explain)
add_reason() { # add_reason <reason>: de-duplicated
  local r
  for r in "${REASONS[@]+"${REASONS[@]}"}"; do [ "$r" = "$1" ] && return; done
  REASONS+=("$1")
}
raise() { [ "$1" -gt "$TIER" ] && TIER=$1; }

# classify <path> <status> <oldmode> <newmode>: sets C (0-3) and CW (reasons, newline separated)
C=1 CW=""
classify() {
  local p=$1 st=$2 om=$3 nm=$4 lc t=1 why="" w i g cats=" "
  lc=$(lower "$p")
  # why: one "<tier> <reason>" line per trigger; record keeps only the lines at the file's final tier
  r() { [ "$1" -gt "$t" ] && t=$1; case "$NL$why$NL" in *"$NL$1 $2$NL"*) ;; *) why="$why${why:+$'\n'}$1 $2";; esac; }
  # hostile names
  case "$p" in
    "") C=0; CW=""; return;;
    /*) r 3 "absolute path";;
    *[[:cntrl:]]*|*\\*|*:*) r 3 "control character, backslash or colon in path";;
  esac
  case "$lc" in ../*|*/../*|*/..|..|./*|*/./*|*/.|.) r 3 "path traversal or odd path component";; esac
  case "$lc" in *.|*" "|*./*|*" /"*) r 3 "trailing dot or space in a path component";; esac
  case "$p" in *[!A-Za-z0-9._/@+-]*) r 2 "unusual characters in path (spaces, non-ASCII)";; esac
  case "$om:$nm" in
    120000:*|*:120000) r 3 "symlink";;
    160000:*|*:160000) r 3 "submodule";;
  esac
  case "$om:$nm" in 000000:*|*:000000|"":*|*:"") ;; *) [ "$om" != "$nm" ] && r 2 "file mode change";; esac
  # T3: factory guard paths (mirrors pr-guard-paths.sh), then names that say secrets, auth, review control
  w=$(name_t3 "$lc"); [ -n "$w" ] && r 3 "$w"
  [ -n "$ALIASES" ] && alias_hit "$lc" && r 3 "target of a symlink at a T3 path"
  local bn=${lc##*/}
  # supply chain (category supply-chain), any depth. T3: build-tool wrappers, package-manager binaries and plugins, and
  # dependency verification metadata: they execute (or decide what executes) on every dev and CI machine.
  case "/$lc" in
    */gradlew|*/gradlew.bat|*/gradle/wrapper/*|*/gradle-wrapper.jar|*/gradle-wrapper.properties|*/mvnw|*/mvnw.cmd|*/.mvn/*|\
    */gradle/verification-metadata.xml|*/gradle/verification-keyring*|*/verification-metadata.xml|*/.yarn/releases/*|*/.yarn/plugins/*|*/.pnpmfile.cjs) \
      r 3 "supply chain: build-tool wrapper or dependency verification metadata (runs on every dev and CI machine)"; cats="$cats supply-chain ";;
    */.yarnrc|*/.yarnrc.yml|*/.yarnrc.yaml|*/.npmrc) \
      r 3 "supply chain: package-manager config can point the build at arbitrary code (yarnPath, pnpmfile, node-options, script-shell)"; cats="$cats supply-chain ";;
    */cargo.lock|*/package-lock.json|*/npm-shrinkwrap.json|*/yarn.lock|*/pnpm-lock.yaml|*/go.sum|*/go.work.sum|*/poetry.lock|*/pipfile.lock|*/uv.lock|*/pdm.lock|\
    */gemfile.lock|*/composer.lock|*/bun.lockb|*/bun.lock|*/gradle.lockfile|*.lockfile|*/gradle/dependency-locks/*|*/flake.lock|*/package.resolved|*/podfile.lock|\
    */mix.lock|*/pubspec.lock|*/packages.lock.json|*/libs.versions.toml|*/gradle/*.versions.toml|*/vendor/*|*/settings.gradle|*/settings.gradle.kts) \
      r 2 "supply chain: lockfile, vendored dependency, version catalog or build settings"; cats="$cats supply-chain ";;
    */cargo.toml|*/package.json|*/go.mod|*/go.work|*requirements*.txt|*/pyproject.toml|*/pipfile|*/gemfile|*/composer.json|*/.yarnrc*|*/cargo.toml.orig) \
      r 2 "supply chain: dependency manifest or registry config"; cats="$cats supply-chain ";;
    */pom.xml|*/build.gradle|*/build.gradle.kts|*/setup.py|*/buildsrc/*|*/build-logic/*) \
      r 2 "supply chain: build file that declares dependencies and runs build plugins"; cats="$cats supply-chain ";;
  esac
  # request gates: web middleware runs before every matched request (an *auth* path is already T3 by name)
  case "$bn" in
    middleware.[jt]s|middleware.[jt]sx|middleware.[cm][jt]s|_middleware.[jt]s|_middleware.[jt]sx|proxy.[jt]s|proxy.[cm][jt]s) r 2 "request gate: web middleware runs before every matched request";;
    next.config.*) r 2 "request gate: Next.js config (headers, redirects, rewrites)";;
  esac
  # T2: release and CI pipeline config outside .github/ (which is T3 above): it builds, signs and publishes artifacts and
  # runs with CI secrets. Root and nested, any CI vendor. Go lint config can switch off security linters repo-wide.
  case "/$lc" in
    */.goreleaser.yml|*/.goreleaser.yaml|*/.goreleaser.*.yml|*/.goreleaser.*.yaml|*/goreleaser.yml|*/goreleaser.yaml) r 2 "release config: goreleaser builds, signs and publishes release artifacts";;
    */.gitea/workflows/*|*/.forgejo/workflows/*|*/.gitlab/ci/*|*.gitlab-ci.yml|*.gitlab-ci.yaml|*/.woodpecker.yaml|*/cloudbuild.json|*/buildspec.yml|*/buildspec.yaml|\
    */jenkinsfile|*/jenkinsfile.*|*/.gitlab-ci.yml|*/.gitlab-ci.yaml|*/.gitlab-ci/*|*/azure-pipelines.yml|*/azure-pipelines.yaml|*/azure-pipelines-*.yml|*/azure-pipelines-*.yaml|*/.azure-pipelines/*|*/.azuredevops/*|\
    */.circleci/*|*/bitbucket-pipelines.yml|*/.travis.yml|*/.buildkite/*|*/.drone.yml|*/.woodpecker.yml|*/.woodpecker/*|*/appveyor.yml|*/.appveyor.yml|*/cloudbuild.yaml|*/cloudbuild.yml|*/.tekton/*) \
      r 2 "CI pipeline config: runs with CI secrets and can publish or deploy";;
    */.golangci.yml|*/.golangci.yaml|*/.golangci.toml|*/.golangci.json) r 2 "lint config: can disable security linters (gosec, errcheck) repo-wide";;
  esac
  # T2: native code linked into a Go build. .syso and .s always; C-family sources only when a go.mod sits in the file's
  # directory or an ancestor (checked on disk, up to the repo root), so a plain C project is not flagged.
  case "$lc" in
    *.syso|*.s) r 2 "native code linked into the build";;
    *.c|*.cc|*.cpp|*.m|*.h)
      local d=$lc gm=0
      while :; do
        [ -f "${top:-.}/${d:+$d/}go.mod" ] && { gm=1; break; }
        case "$d" in */*) d=${d%/*};; "") break;; *) d="";; esac
      done
      [ "$gm" = 1 ] && r 2 "native code linked into the build";;
  esac
  # T2: sensitive build, release, API and config surface
  # shellcheck disable=SC2221,SC2222  # harmless overlap: */tsconfig*.json is covered by *config*.json, same arm and result; arms mirror pr-guard-paths.sh, so not reordered
  case "$lc" in
    */build.rs|build.rs|*/makefile|makefile|*.mk|*.cmake|*/cmakelists.txt|cmakelists.txt|*/justfile|justfile|*/meson.build|*/build.bazel|*/build.zig|*/build.sbt|*/build.ps1|*/build.sh|build.sh|*/dockerfile*|dockerfile*|*/docker-compose*|*/.dockerignore|*/setup.cfg|*/wasm-pack*|*/trunk.toml) r 2 "build script or build config";;
    *install.sh|*install.ps1|*release*.sh|*publish*.sh|*release*.ps1|*publish*.ps1|*/release/*|*/releases/*|*/.goreleaser*|*/release-plz.toml|*/.releaserc*|*/dist/*) r 2 "installer or release/publish script";;
    *.sh|*.ps1|*.bat|*.cmd|*.bash|*.zsh) r 2 "executable script";;
    */lib.rs|lib.rs|*/api/*|api/*|*.d.ts|*.wit|*.proto|*.udl|*/openapi*|*/swagger*|*/public_api*|*.pub-api*|*/cbindgen.toml|*.h|*.hpp) r 2 "public API, FFI or schema file";;
    *-macros/*|*_macros/*|*-derive/*|*_derive/*|*proc-macro*|*proc_macro*|*/macros/*) r 2 "proc-macro or macro crate";;
    *config*.json|*config*.yaml|*config*.yml|*config*.toml|*/config/*|*.ini|*.cfg|*.conf|*/.env.example|*.properties|*/tsconfig*.json|*/.eslintrc*|*/.editorconfig|*/rustc-wrapper*|*/.config/*) r 2 "config keys";;
  esac
  # T2: business-sensitive surface (money, schema, infrastructure, customer-facing text, financial data). Case-insensitive,
  # any depth, substring matches on purpose: a false positive costs a second reviewer, a miss lets a refund rule through.
  case "/$lc" in
    *payment*|*billing*|*checkout*|*invoice*|*stripe*|*paypal*|*subscription*|*refund*|*payroll*) r 2 "payments, billing or money path"; cats="$cats payments ";;
  esac
  case "/$lc" in
    */migrations/*|*/migrate/*|*/alembic/*|*/flyway/*|*/liquibase/*|*.sql|*/schema.rb|*/schema.prisma) r 2 "database migration or schema"; cats="$cats migrations ";;
  esac
  case "/$lc" in
    *.tf|*.tfvars|*.tf.json|*.hcl|*/terraform/*|*/k8s/*|*/kubernetes/*|*/kustomization.yaml|*/kustomization.yml|*/helm/*|*/chart.yaml|*/charts/*.yaml|*/charts/*.yml|*/charts/*.tpl|\
    */dockerfile*|*/containerfile*|*/docker-compose*|*/compose.yaml|*/compose.yml|*/pulumi.*|*/cloudformation/*|*/ansible/*|*/procfile|*/fly.toml|*/netlify.toml|*/vercel.json|*/serverless.yml|*/serverless.yaml) r 2 "infrastructure or deployment config"; cats="$cats infra ";;
  esac
  case "/$lc" in
    */templates/email*|*/templates/mail*|*/emails/*|*/email-templates/*|*/email_templates/*|*/mail/templates/*|*/mailers/*|*/locales/*|*/locale/*|*/i18n/*|*/l10n/*|*/translations/*|*.po|*.pot|*.xliff|*.xlf) r 2 "customer-facing text: email template or translation"; cats="$cats customer-text ";;
  esac
  case "$bn" in
    terms|terms[._-]*|privacy|privacy[._-]*|tos|tos.*|eula|eula[._-]*|*policy*.md|*policy*.mdx|*policy*.txt|*policy*.html|*policy*.htm|*policy*.rst|*policy*.adoc) r 2 "customer-facing text: legal or policy page"; cats="$cats customer-text ";;
  esac
  case "/$lc" in
    */finance/*|*/accounting/*|*/ledger/*|*/ledgers/*) case "$bn" in *.csv|*.tsv|*.xlsx|*.xlsm|*.xls|*.ods|*.parquet|*.json) r 2 "financial data file"; cats="$cats payments ";; esac;;
  esac
  # tests: a deleted test removes a safeguard; any other test change (new files too) runs in the test suite: T1
  local is_test=0
  # shellcheck disable=SC2221,SC2222  # harmless overlap: /test_* is covered by */test_*, same arm and result; mirrors pr-guard-paths.sh
  case "/$lc" in /tests/*|*/tests/*|*_test.*|*_tests.*|*.test.*|*.spec.*|*/test_*|/test_*|*/tests.rs|*/test.rs|*.snap) is_test=1;; esac
  if [ "$is_test" = 1 ]; then
    case "$st" in D*) r 2 "test deleted";; esac
  fi
  # overrides can only raise: presets first (a whole category), then globs; each reason names the override
  i=0
  while [ "$i" -lt "${#pr_n[@]}" ]; do
    case "$cats" in *" ${pr_n[$i]} "*) r "${pr_t[$i]}" "override: preset ${pr_n[$i]} T${pr_t[$i]} in .open-factory/risk-tiers.conf";; esac
    i=$((i+1))
  done
  i=0
  while [ "$i" -lt "${#ov_g[@]}" ]; do
    g=${ov_g[$i]}
    case "$g" in */) g="$g*";; esac   # a trailing slash means "everything under"
    # shellcheck disable=SC2254  # $g is a user-supplied glob override and must stay an unquoted pattern
    case "$lc" in $g) r "${ov_t[$i]}" "override: T${ov_t[$i]} glob $(san "${ov_g[$i]}") in .open-factory/risk-tiers.conf";; esac
    # shellcheck disable=SC2254  # $g is a user-supplied glob override and must stay an unquoted pattern
    case "/$lc" in $g) r "${ov_t[$i]}" "override: T${ov_t[$i]} glob $(san "${ov_g[$i]}") in .open-factory/risk-tiers.conf";; esac
    i=$((i+1))
  done
  # T0 only when nothing above fired: docs and assets. Build files, tests and unknown types are never T0.
  if [ "$t" = 1 ]; then
    case "$lc" in
      *.md|*.markdown|*.rst|*.adoc|*.png|*.jpg|*.jpeg|*.gif|*.webp|*.ico|*/license|license|*/license-*|license-*|*/notice|notice|*/changelog|changelog) t=0; why="0 docs or asset";;
      *.txt) case "$lc" in */readme*|readme*|*/license*|license*|*/changelog*|changelog*|*/notice*|notice*|docs/*|*/docs/*) t=0; why="0 docs or asset";; esac;;
    esac
    [ "$is_test" = 1 ] && { t=1; why="1 test file"; }
  fi
  [ "$t" = 1 ] && [ -z "$why" ] && why="1 ordinary source or unrecognised file type"
  C=$t CW=$why
}

record() { # record <path> <status> <oldmode> <newmode> [<oldpath>]
  local best=0 bw="" t
  classify "$1" "$2" "$3" "$4"; best=$C; bw=$CW
  if [ -n "${5:-}" ]; then
    classify "$5" "$2" "$3" "$4"
    if [ "$C" -gt "$best" ]; then best=$C; bw=$CW; elif [ "$C" -eq "$best" ] && [ -n "$CW" ]; then bw="$bw${bw:+$'\n'}$CW"; fi
    case "$2" in R*|C*) [ "$best" -ge 3 ] && bw="$bw${bw:+$'\n'}3 rename or copy touching a T3 path";; esac
  fi
  raise "$best"
  # keep only the triggers at the final tier, so a raised file names what raised it (an override, not "config keys")
  local wj="" wl top_w=""
  while IFS= read -r wl; do
    case "$wl" in "$best "*) wl=${wl#"$best "}; case "$NL$top_w$NL" in *"$NL$wl$NL"*) ;; *) top_w="$top_w${top_w:+$'\n'}$wl";; esac;; esac
  done <<<"$bw"
  while IFS= read -r wl; do [ -n "$wl" ] && wj="$wj${wj:+; }$wl"; done <<<"$top_w"
  FILES+=("T$best $(san "$1")"); WHYS+=("$(san "$wj")")
  [ "$best" -ge 2 ] && while IFS= read -r t; do [ -n "$t" ] && add_reason "T$best $(san "$1"): $t"; done <<<"$top_w"
  return 0
}

je() { # JSON string body: escape backslash, quote, every control character (\u00XX); a byte that is not part of valid
  # UTF-8 becomes ? so the output always parses. No ${//} (bash 3.2 quoting). LC_ALL=C: ${s:i:1} is one byte.
  local s=$1 out="" c hex i=0 len k need lo hi v
  case "$s" in *[!\ -~]*|*[\\\"]*) ;; *) printf '%s' "$s"; return;; esac
  len=${#s}
  while [ "$i" -lt "$len" ]; do
    c=${s:$i:1}; i=$((i+1))
    case "$c" in
      \\) out="$out\\\\"; continue;;
      \") out="$out\\\""; continue;;
      [\ -~]) out="$out$c"; continue;;
    esac
    printf -v v '%d' "'$c"; [ "$v" -lt 0 ] && v=$((v+256))
    if [ "$v" -lt 128 ]; then printf -v hex '\\u%04x' "$v"; out="$out$hex"; continue; fi
    need=0 lo=128 hi=191
    if [ "$v" -ge 194 ] && [ "$v" -le 223 ]; then need=1
    elif [ "$v" -ge 224 ] && [ "$v" -le 239 ]; then need=2; [ "$v" = 224 ] && lo=160; [ "$v" = 237 ] && hi=159
    elif [ "$v" -ge 240 ] && [ "$v" -le 244 ]; then need=3; [ "$v" = 240 ] && lo=144; [ "$v" = 244 ] && hi=143
    fi
    [ "$need" -gt 0 ] && [ $((i+need)) -le "$len" ] || { out="$out?"; continue; }
    k=0
    while [ "$k" -lt "$need" ]; do
      printf -v v '%d' "'${s:$((i+k)):1}"; [ "$v" -lt 0 ] && v=$((v+256))
      [ "$v" -ge "$lo" ] && [ "$v" -le "$hi" ] || break
      lo=128 hi=191; k=$((k+1))
    done
    if [ "$k" = "$need" ]; then out="$out$c${s:$i:$need}"; i=$((i+need)); else out="$out?"; fi
  done
  printf '%s' "$out"
}
fail_closed() { # fail_closed <message> <next step, one line>: T3, exit 1, and say how to get a real tier
  echo "risk-tier: $1. Next: $2" >&2
  if [ "$json" = 1 ]; then
    printf '{"tier":"T3","review":"human","reasons":["could not compute the tier: %s"],"next":"%s","files":[]}\n' "$(je "$1")" "$(je "$2")"
  else
    echo "TIER=T3"; echo "REVIEW=human"; echo "REASON=could not compute the tier: $1"; echo "NEXT=$2"
  fi
  exit 1
}
[ -z "$ov_err" ] || fail_closed "$ov_err" "fix or delete that line: the forms are T2|T3 <glob> and preset <name> T2|T3, and the names are $PRESETS"

# Kit install hint (git mode). The manifest's hashes are written in the same change, so a match proves only that the
# files agree with a manifest the same author could have written, not that they are the genuine kit. It never lowers
# the tier: a T3 change that looks like a fresh install (no manifest at the merge base) just gets a REASON and NEXT line.
sha256_of() { # stdin -> sha256 hex with CR bytes removed (the installer's hash)
  if command -v sha256sum >/dev/null 2>&1; then tr -d '\r' | sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then tr -d '\r' | shasum -a 256 | cut -d' ' -f1
  else return 1; fi
}
kit_path() { # only paths install.sh writes (mirrors valid_rel there), plain characters only
  case "$1" in ""|/*|*..*|*//*|*[!A-Za-z0-9._/-]*) return 1;; esac
  case "$1" in
    AGENTS.md|CLAUDE.md|GEMINI.md|.agents/*|.claude/*|.codex/*|.cursor/*|.gemini/*|rules-src/*) return 0;;
    .github/instructions/*|.github/agents/*|.github/hooks/*|.github/workflows/factory.yml) return 0;;
    scripts/factory-check.sh|scripts/pr-guard-paths.sh|scripts/factory-publish.sh|scripts/factory-memory.py|scripts/factory-insights.py|scripts/factory-skills.py|scripts/factory-trace-eval.py|scripts/factory-ui-capture.mjs|scripts/risk-tier.sh|scripts/audit-report.sh|scripts/audit-seal.sh|scripts/audit-export.sh|scripts/factory-scan.sh|scripts/reviewer-trust.sh|scripts/factory-stack.sh|scripts/factory-allowlist.sh|scripts/factory-docs.sh|scripts/factory-lanes.sh|scripts/factory-run.sh|scripts/factory-outcomes.sh|scripts/safe-merge.sh) return 0;;
  esac
  return 1
}
head_blob() { # head_blob <path>: the changed content (the working tree file in default mode)
  if [ "$wt" = 1 ]; then [ -f "$1" ] && [ ! -L "$1" ] && cat -- "$1"; else git cat-file blob "$h:$1" 2>/dev/null; fi
}
gitignore_ok() { # gitignore_ok <ignored lines>: base lines kept, every other line one the manifest says the installer added
  local l old new
  old=$(git cat-file blob "$mb:.gitignore" 2>/dev/null | tr -d '\r')
  new=$(head_blob .gitignore | tr -d '\r') || return 1
  while IFS= read -r l; do [ -z "$l" ] && continue; printf '%s\n' "$new" | grep -Fxq -- "$l" || return 1; done <<<"$old"
  while IFS= read -r l; do
    [ -z "$l" ] && continue
    printf '%s\n' "$old" | grep -Fxq -- "$l" && continue
    printf '%s\n' "$1" | grep -Fxq -- "$l" || return 1
  done <<<"$new"
}
kit_install_ok() {
  local mf=.open-factory/manifest.json man files ign i p hv saw=0 kt
  [ "${#chg_p[@]}" -ge 2 ] && [ "$ALIAS_T3" = 0 ] || return 1
  git cat-file -e "$mb:$mf" 2>/dev/null && return 1   # the base already has the kit: an update, not a fresh install
  man=$(head_blob "$mf" | tr -d '\r') || return 1
  printf '%s\n' "$man" | grep -qx '  "kit": "open-factory",' || return 1
  files=$'\n'$(printf '%s\n' "$man" | sed -n 's/^    "\([^"]*\)": "\([0-9a-f]\{64\}\)",\{0,1\}$/\1 \2/p')$'\n'
  ign=$(printf '%s\n' "$man" | awk '/^  "ignored": \[/{f=1; if ($0 ~ /\]/) f=0; next} f&&/^  \]/{f=0} f{l=$0; sub(/^    "/,"",l); sub(/",?$/,"",l); print l}')
  kt=$(mktemp) || return 1
  for i in "${!chg_p[@]}"; do
    p=${chg_p[$i]}
    case "${chg_nm[$i]}" in 100644|100755) ;; *) rm -f "$kt"; return 1;; esac
    if [ "$p" = "$mf" ]; then [ "${chg_st[$i]}" = A ] || { rm -f "$kt"; return 1; }; saw=1; continue; fi
    if [ "$p" = .gitignore ]; then gitignore_ok "$ign" || { rm -f "$kt"; return 1; }; continue; fi
    { [ "${chg_st[$i]}" = A ] && kit_path "$p" && head_blob "$p" >"$kt" && hv=$(sha256_of <"$kt"); } || { rm -f "$kt"; return 1; }
    case "$files" in *$'\n'"$p $hv"$'\n'*) ;; *) rm -f "$kt"; return 1;; esac
  done
  rm -f "$kt"
  [ "$saw" = 1 ]
}

n=0
if [ -n "$ffrom" ]; then
  [ -n "$top" ] && { cd "$top" 2>/dev/null || true; load_symlinks ""; resolve_aliases; }
  in=$(mktemp) || exit 1; trap 'rm -f "$in"' EXIT
  if [ "$ffrom" = "-" ]; then cat >"$in"; else [ -r "$ffrom" ] || usage; cat "$ffrom" >"$in"; fi
  # bash drops NUL bytes silently, which would glue two paths together: treat any NUL as hostile
  [ "$(tr -d '\000' <"$in" | wc -c)" = "$(wc -c <"$in")" ] || { raise 3; add_reason "T3 input: NUL byte in the file list"; }
  exec 3<"$in"
  while IFS= read -r line <&3 || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    n=$((n+1))
    st=M; a=$line; b=""
    case "$line" in
      [ADMRCT]*$'\t'*)
        f1=${line%%$'\t'*}; rest=${line#*$'\t'}
        case "$f1" in [ADMRCT]|[RC][0-9]*|[ADMT][0-9]*) st=$f1; a=$rest;; esac
        case "$st" in R*|C*) case "$a" in *$'\t'*) b=${a%%$'\t'*}; a=${a#*$'\t'};; esac;; esac;;
    esac
    record "$a" "$st" "" "" "$b"
  done
else
  [ -n "$top" ] || fail_closed "not a git repository" "run it inside the repository, or pass the changed paths with --files-from"
  cd "$top" || exit 1
  wt=0; [ -n "$head" ] || { head=HEAD; wt=1; }
  if [ -z "$base" ]; then
    for c in origin/main main origin/master master; do git rev-parse --verify -q "$c^{commit}" >/dev/null 2>&1 && { base=$c; break; }; done
    [ -n "$base" ] || fail_closed "no origin/main, main, origin/master or master to compare against" "run git fetch origin, or pass --base <branch or commit>"
  fi
  b=$(git rev-parse --verify -q "$base^{commit}") || fail_closed "base $(san "$base") is not a commit here" "run git fetch origin, or pass --base <an existing branch or commit>"
  h=$(git rev-parse --verify -q "$head^{commit}") || fail_closed "head $(san "$head") is not a commit here" "fetch the PR head (git fetch origin pull/<n>/head:<ref>) or pass --head <an existing commit>"
  bases=$(git merge-base --all "$b" "$h" 2>/dev/null) || fail_closed "base and head share no history" "in a shallow clone run git fetch --unshallow (or --deepen), then retry"
  case "$bases" in ""|*$'\n'*) fail_closed "base and head have no single merge base (criss-cross merges)" "pass --base <the exact commit the branch started from>";; esac
  mb=$bases
  export GIT_LITERAL_PATHSPECS=1
  [ "$wt" = 1 ] || [ "$mb" != "$h" ] || fail_closed "head $(san "$head") has no commits beyond base $(san "$base") (merge base = head: swapped --base/--head, or a stale head)" "fetch the current PR head and pass --base <target branch> --head <PR head>, in that order"
  G=(git -c core.quotepath=off -c diff.relative=false -c color.ui=false -c color.diff=false)
  GP=""   # optional single pathspec for gdiff
  # working-tree mode: the index (git diff --cached) AND the working tree, so a staged edit later undone on disk still counts
  gdiff() {
    local ps=(); [ -n "$GP" ] && ps=(-- "$GP")
    if [ "$wt" = 1 ]; then
      "${G[@]}" diff --no-color --no-ext-diff --no-relative --ignore-submodules=none --cached "$@" "$mb" "${ps[@]+"${ps[@]}"}" || return 1
      "${G[@]}" diff --no-color --no-ext-diff --no-relative --ignore-submodules=none "$@" "$mb" "${ps[@]+"${ps[@]}"}"
    else
      "${G[@]}" diff --no-color --no-ext-diff --no-relative --ignore-submodules=none "$@" "$mb" "$h" "${ps[@]+"${ps[@]}"}"
    fi
  }
  load_symlinks "$mb"; [ "$wt" = 1 ] && load_symlinks ""; [ "$wt" = 0 ] && load_symlinks "$h"
  resolve_aliases
  tmp=$(mktemp) || exit 1; trap 'rm -f "$tmp"' EXIT
  gdiff -M --raw -z >"$tmp" 2>/dev/null || fail_closed "git diff failed" "run git diff $(san "$base") by hand to see the error (corrupt or missing objects?)"
  rs=(); chg_p=(); chg_st=(); chg_nm=(); seen=$'\001'   # rs: files whose changed lines get a content check (Rust, Go, go.mod)
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' p1 || fail_closed "malformed git output" "upgrade git, or run with --files-from and report the issue"
    [ "${meta#:}" != "$meta" ] || fail_closed "malformed git output" "upgrade git, or run with --files-from and report the issue"
    # shellcheck disable=SC2086
    set -- ${meta#:}
    om=${1:-} nm=${2:-} st=${5:-M} p2=""
    case "$st" in R*|C*) IFS= read -r -d '' p2 || fail_closed "malformed git output" "upgrade git, or run with --files-from and report the issue"; { t=$p1; p1=$p2; p2=$t; };; esac
    k="$meta"$'\002'"$p1"$'\002'"$p2"$'\001'   # index and working tree often report the same entry: count it once
    case "$seen" in *$'\001'"$k"*) continue;; esac
    seen="$seen$k"
    n=$((n+1))
    record "$p1" "$st" "$om" "$nm" "$p2"
    chg_p+=("$p1"); chg_st+=("$st"); chg_nm+=("$nm")
    case "$(lower "$p1")" in *.rs|*.go|go.mod|*/go.mod|go.work|*/go.work) rs+=("$p1");; esac
  done <"$tmp"
  # untracked, non-ignored files in the working tree (default mode only)
  ut=()
  if [ "$wt" = 1 ]; then
    : >"$tmp"
    "${G[@]}" ls-files -z -o --exclude-standard >"$tmp" 2>/dev/null || fail_closed "git ls-files failed" "run git status by hand to see the error"
    while IFS= read -r -d '' p1; do
      n=$((n+1)); nm=100644
      if [ -L "$p1" ]; then nm=120000; elif [ -d "$p1" ]; then nm=160000; fi
      record "$p1" A "" "$nm" ""
      chg_p+=("$p1"); chg_st+=(A); chg_nm+=("$nm")
      [ "$nm" = 100644 ] && ut+=("$p1")
      case "$(lower "$p1")" in *.rs|*.go|go.mod|*/go.mod|go.work|*/go.work) [ "$nm" = 100644 ] && rs+=("$p1");; esac
    done <"$tmp"
  fi
  # content triggers (before the kit hint, which never lowers the tier)
  if gdiff -U0 2>/dev/null | grep -aiqE '^[+-].*self-merge:'; then
    raise 3; add_reason "T3 diff: touches a Self-merge: line"
  fi
  for p in "${ut[@]+"${ut[@]}"}"; do
    grep -aiqE 'self-merge:' -- "$p" 2>/dev/null && { raise 3; add_reason "T3 diff: touches a Self-merge: line"; }
  done
  for p in "${rs[@]+"${rs[@]}"}"; do
    if [ -f "$p" ] && ! git ls-files --error-unmatch -- "$p" >/dev/null 2>&1; then
      d=$(sed 's/^/+/' -- "$p" 2>/dev/null)   # untracked: every line is an added line
    else
      d=$(GP=$p gdiff -U0 2>/dev/null)
    fi
    case "/$(lower "$p")" in */vendor/*) continue;; esac   # vendored code: tiered by path (T2), never content-scanned
    case "$(lower "$p")" in
      *.go)
        # Go native code and build-time code execution: go:generate runs commands, linkname and unsafe bypass the type
        # system, cgo links C. unsafe.<Exported> or the "unsafe" import only, so a word like unsafety does not match.
        # (strip the +/- first, so a pattern can match at the start of the changed line)
        if printf '%s\n' "$d" | grep -aE '^[+-]([^+-]|$)' | sed 's/^.//' | grep -aqE '(//go:(generate|linkname)|#cgo[[:space:]]|import[[:space:]]+"C"|^[[:space:]]*"C"|(^|[^A-Za-z0-9_])C\.[A-Za-z_]|#include|"unsafe"|(^|[^A-Za-z0-9_])unsafe\.[A-Z])'; then
          raise 2; add_reason "T2 $(san "$p"): go:generate, cgo, linkname or unsafe in changed lines"
        fi
        continue;;
      go.mod|*/go.mod|go.work|*/go.work)
        # a replace directive points a module at another source (a fork, a local path): name it for the reviewer
        # (the "=>" line names the target, also inside a replace ( ... ) block; else the bare replace line)
        rl=$(printf '%s\n' "$d" | grep -aE '^\+([^+]|$)' | sed 's/^+//' | grep -avE '^[[:space:]]*//' | grep -a '=>' | head -n 1)
        [ -n "$rl" ] || rl=$(printf '%s\n' "$d" | grep -aE '^\+[[:space:]]*replace([[:space:]]|\(|$)' | sed 's/^+//' | grep -avE '^[[:space:]]*//' | head -n 1)
        rl=$(printf '%s' "$rl" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        if [ -n "$rl" ]; then
          raise 2; add_reason "T2 $(san "$p"): replace directive in changed lines: $(san "$rl")"
        fi
        continue;;
    esac
    if printf '%s\n' "$d" | grep -aqE '^[+-]([^+-]|$).*((^|[^A-Za-z0-9_])unsafe([^A-Za-z0-9_]|$)|extern +"|#\[no_mangle\]|wasm_bindgen|proc_macro|#\[link)'; then
      raise 2; add_reason "T2 $(san "$p"): unsafe, FFI, wasm-bindgen export or proc-macro in changed lines"
    fi
    if printf '%s\n' "$d" | grep -aqE '^[+-]([^+-]|$).*(unsafe_code|(forbid|deny)\(unsafe|#!\[allow\()'; then
      raise 2; add_reason "T2 $(san "$p"): lint attribute (unsafe_code, forbid/deny unsafe, #![allow(]) changed"
    fi
  done
  # fresh kit install: informational only, the tier stays T3 (the matching hashes come from the same change)
  if [ "$TIER" -ge 3 ] && kit_install_ok; then
    REASONS=("T3 kit install: looks like a fresh Open Factory install: compare against a clean install (diff -r) before approving" "${REASONS[@]+"${REASONS[@]}"}")
    NEXT="install the same kit version into a clean checkout of the base, then diff -r it against this change; approve only if nothing but the install summary differs"
  fi
fi
if [ "$n" -eq 0 ]; then
  if [ -z "$ffrom" ]; then
    # git mode: the base resolved and git diff succeeded, so an empty diff is truly empty
    add_reason "T0 no changes vs base $(san "$base"): nothing to review"
  elif [ "$allow_empty" = 1 ]; then
    add_reason "T0 no changed files (--allow-empty)"
  else
    fail_closed "no changed paths on the input (an empty list can mean the command that produced it failed)" "check that command's output (e.g. gh pr diff <n> --name-only), use git mode (--base/--head), or pass --allow-empty if the change is truly empty"
  fi
fi
nr=${#REASONS[@]}
if [ -n "$ffrom" ] && [ -z "$top" ] && [ "$conf_read" = 0 ]; then
  echo "risk-tier: note: not inside a git checkout and no ./.open-factory/risk-tiers.conf here, so no risk-tiers.conf was read (run from the repository root to apply its overrides and presets)" >&2
  add_reason "info: no risk-tiers.conf was read (not inside a git checkout): the repository's overrides and presets were not applied"
fi
case $TIER in 0) review=none;; 1) review=one-narrow;; 2) review=two-narrow;; *) review=human;; esac
if [ "$json" = 1 ]; then
  printf '{"tier":"T%s","review":"%s","reasons":[' "$TIER" "$review"
  sep=""; for r in "${REASONS[@]+"${REASONS[@]}"}"; do printf '%s"%s"' "$sep" "$(je "$r")"; sep=","; done
  printf '],"files":['
  sep=""; for f in "${FILES[@]+"${FILES[@]}"}"; do printf '%s"%s"' "$sep" "$(je "$f")"; sep=","; done
  printf ']'
  [ -n "$NEXT" ] && printf ',"next":"%s"' "$(je "$NEXT")"
  printf '}\n'
else
  echo "TIER=T$TIER"; echo "REVIEW=$review"
  for r in "${REASONS[@]+"${REASONS[@]}"}"; do echo "REASON=$r"; done
  [ "$TIER" -le 1 ] && [ "$nr" -eq 0 ] && echo "REASON=highest tier among $n changed file(s): ordinary source, docs or assets"
  [ -n "$NEXT" ] && echo "NEXT=$NEXT"
  if [ "$explain" = 1 ]; then i=0; while [ "$i" -lt "${#FILES[@]}" ]; do echo "FILE=${FILES[$i]}${WHYS[$i]:+ (${WHYS[$i]})}"; i=$((i+1)); done; fi
fi
exit 0
