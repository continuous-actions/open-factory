#!/usr/bin/env bash
# Usage: scripts/risk-tier.sh [--base REF] [--head REF] [--files-from FILE|-] [--json] [--explain] [--allow-empty]
# Computes the risk tier of a change from its changed paths (see docs/risk-tiers.md). Read-only: it only reads git
# objects (never checks anything out, never runs gh, never evals). Run the BASE branch's copy for a PR you do not trust.
# Output, first lines: TIER=T0|T1|T2|T3, REVIEW=none|one-narrow|two-narrow|human, then one REASON= line per trigger.
# Git mode without --head classifies committed changes AND the working tree (staged, unstaged, untracked non-ignored).
# With --head it classifies only base...head. Zero changed files is never T0 (fail closed: T3, exit 1) unless --allow-empty.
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

# Optional repo override: only ever raises. Malformed lines are ignored.
ov_t=(); ov_g=()
top=$(git rev-parse --show-toplevel 2>/dev/null || true)
conf="${top:-.}/.open-factory/risk-tiers.conf"
if [ -f "$conf" ] && [ ! -L "$conf" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in ""|"#"*) continue;; esac
    set -f
    # shellcheck disable=SC2086  # deliberate word splitting of the config line, with globbing off (set -f)
    set -- $line
    set +f
    [ $# -eq 2 ] || continue
    case "$1" in T2|T3) ;; *) continue;; esac
    ov_t+=("${1#T}"); ov_g+=("$(lower "$2")")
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
sl_path=(); sl_tgt=(); ALIASES=$'\n'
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
      [ -n "$a" ] || { raise 3; add_reason "T3 symlink $(san "$l") resolves to the repo root or outside the repo"; continue; }
      case "$ALIASES" in *$'\n'"$a"$'\n'*) ;; *) ALIASES="$ALIASES$a"$'\n'; changed=1;; esac
    done
  done
}

TIER=0; REASONS=(); FILES=()
add_reason() { # add_reason <reason>: de-duplicated
  local r
  for r in "${REASONS[@]+"${REASONS[@]}"}"; do [ "$r" = "$1" ] && return; done
  REASONS+=("$1")
}
raise() { [ "$1" -gt "$TIER" ] && TIER=$1; }

# classify <path> <status> <oldmode> <newmode>: sets C (0-3) and CW (reasons, newline separated)
C=1 CW=""
classify() {
  local p=$1 st=$2 om=$3 nm=$4 lc t=1 why="" w i g
  lc=$(lower "$p")
  r() { [ "$1" -gt "$t" ] && t=$1; case "$why" in *"$2"*) ;; *) why="$why${why:+$'\n'}$2";; esac; }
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
  # T2: sensitive build, dependency, release, API and config surface
  # shellcheck disable=SC2221,SC2222  # harmless overlap: */tsconfig*.json is covered by *config*.json, same arm and result; arms mirror pr-guard-paths.sh, so not reordered
  case "$lc" in
    */cargo.toml|cargo.toml|*/cargo.lock|cargo.lock|*/package.json|package.json|*/package-lock.json|package-lock.json|*/npm-shrinkwrap.json|*/yarn.lock|yarn.lock|*/pnpm-lock.yaml|pnpm-lock.yaml|*/go.mod|go.mod|*/go.sum|go.sum|\
    *requirements*.txt|*/pyproject.toml|pyproject.toml|*/poetry.lock|*/pipfile|*/pipfile.lock|*/gemfile|*/gemfile.lock|*/composer.json|*/composer.lock|*/.npmrc|.npmrc|*/uv.lock|*/bun.lockb|*/bun.lock|*/cargo/config*|*/cargo.toml.orig) r 2 "dependency manifest or lockfile";;
    */build.rs|build.rs|*/build.gradle*|*/pom.xml|*/makefile|makefile|*.mk|*.cmake|*/cmakelists.txt|cmakelists.txt|*/justfile|justfile|*/meson.build|*/build.bazel|*/build.zig|*/build.sbt|*/build.ps1|*/build.sh|build.sh|*/dockerfile*|dockerfile*|*/docker-compose*|*/.dockerignore|*/setup.py|*/setup.cfg|*/wasm-pack*|*/trunk.toml) r 2 "build script or build config";;
    *install.sh|*install.ps1|*release*.sh|*publish*.sh|*release*.ps1|*publish*.ps1|*/release/*|*/releases/*|*/.goreleaser*|*/release-plz.toml|*/.releaserc*|*/dist/*) r 2 "installer or release/publish script";;
    *.sh|*.ps1|*.bat|*.cmd|*.bash|*.zsh) r 2 "executable script";;
    */lib.rs|lib.rs|*/api/*|api/*|*.d.ts|*.wit|*.proto|*.udl|*/openapi*|*/swagger*|*/public_api*|*.pub-api*|*/cbindgen.toml|*.h|*.hpp) r 2 "public API, FFI or schema file";;
    *-macros/*|*_macros/*|*-derive/*|*_derive/*|*proc-macro*|*proc_macro*|*/macros/*) r 2 "proc-macro or macro crate";;
    *config*.json|*config*.yaml|*config*.yml|*config*.toml|*/config/*|*.ini|*.cfg|*.conf|*/.env.example|*.properties|*/tsconfig*.json|*/.eslintrc*|*/.editorconfig|*/rustc-wrapper*|*/.config/*) r 2 "config keys";;
  esac
  # tests: a deleted test removes a safeguard; any other test change (new files too) is run by cargo test: T1
  local is_test=0
  # shellcheck disable=SC2221,SC2222  # harmless overlap: /test_* is covered by */test_*, same arm and result; mirrors pr-guard-paths.sh
  case "/$lc" in /tests/*|*/tests/*|*_test.*|*_tests.*|*.test.*|*.spec.*|*/test_*|/test_*|*/tests.rs|*/test.rs|*.snap) is_test=1;; esac
  if [ "$is_test" = 1 ]; then
    case "$st" in D*) r 2 "test deleted";; esac
  fi
  # overrides can only raise
  i=0
  while [ "$i" -lt "${#ov_g[@]}" ]; do
    g=${ov_g[$i]}
    case "$g" in */) g="$g*";; esac   # a trailing slash means "everything under"
    # shellcheck disable=SC2254  # $g is a user-supplied glob override and must stay an unquoted pattern
    case "$lc" in $g) r "${ov_t[$i]}" "override T${ov_t[$i]} glob ${ov_g[$i]}";; esac
    # shellcheck disable=SC2254  # $g is a user-supplied glob override and must stay an unquoted pattern
    case "/$lc" in $g) r "${ov_t[$i]}" "override T${ov_t[$i]} glob ${ov_g[$i]}";; esac
    i=$((i+1))
  done
  # T0 only when nothing above fired: docs and assets. Build files, tests and unknown types are never T0.
  if [ "$t" = 1 ]; then
    case "$lc" in
      *.md|*.markdown|*.rst|*.adoc|*.png|*.jpg|*.jpeg|*.gif|*.webp|*.ico|*/license|license|*/license-*|license-*|*/notice|notice|*/changelog|changelog) t=0; why="docs or asset";;
      *.txt) case "$lc" in */readme*|readme*|*/license*|license*|*/changelog*|changelog*|*/notice*|notice*|docs/*|*/docs/*) t=0; why="docs or asset";; esac;;
    esac
    [ "$is_test" = 1 ] && { t=1; why="test file (cargo test runs it)"; }
  fi
  [ "$t" = 1 ] && [ -z "$why" ] && why="ordinary source or unrecognised file type"
  C=$t CW=$why
}

record() { # record <path> <status> <oldmode> <newmode> [<oldpath>]
  local best=0 bw="" t
  classify "$1" "$2" "$3" "$4"; best=$C; bw=$CW
  if [ -n "${5:-}" ]; then
    classify "$5" "$2" "$3" "$4"
    if [ "$C" -gt "$best" ]; then best=$C; bw=$CW; elif [ "$C" -eq "$best" ] && [ -n "$CW" ]; then bw="$bw${bw:+$'\n'}$CW"; fi
    case "$2" in R*|C*) [ "$best" -ge 3 ] && bw="$bw${bw:+$'\n'}rename or copy touching a T3 path";; esac
  fi
  raise "$best"
  FILES+=("T$best $(san "$1")")
  [ "$best" -ge 2 ] && while IFS= read -r t; do [ -n "$t" ] && add_reason "T$best $(san "$1"): $t"; done <<<"$bw"
  return 0
}

fail_closed() { # fail_closed <message>
  echo "risk-tier: $1" >&2
  echo "TIER=T3"; echo "REVIEW=human"; echo "REASON=could not compute the tier: $1"; exit 1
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
  [ -n "$top" ] || fail_closed "not a git repository (use --files-from)"
  cd "$top" || exit 1
  wt=0; [ -n "$head" ] || { head=HEAD; wt=1; }
  if [ -z "$base" ]; then
    for c in origin/main main origin/master master; do git rev-parse --verify -q "$c^{commit}" >/dev/null 2>&1 && { base=$c; break; }; done
    [ -n "$base" ] || fail_closed "no origin/main or main to compare against (use --base)"
  fi
  b=$(git rev-parse --verify -q "$base^{commit}") || fail_closed "unknown base rev"
  h=$(git rev-parse --verify -q "$head^{commit}") || fail_closed "unknown head rev"
  bases=$(git merge-base --all "$b" "$h" 2>/dev/null) || fail_closed "no merge base"
  case "$bases" in ""|*$'\n'*) fail_closed "no single merge base";; esac
  mb=$bases
  export GIT_LITERAL_PATHSPECS=1
  G=(git -c core.quotepath=off -c diff.relative=false)
  GP=""   # optional single pathspec for gdiff
  gdiff() { local ps=(); [ -n "$GP" ] && ps=(-- "$GP"); if [ "$wt" = 1 ]; then "${G[@]}" diff --no-ext-diff --no-relative --ignore-submodules=none "$@" "$mb" "${ps[@]+"${ps[@]}"}"; else "${G[@]}" diff --no-ext-diff --no-relative --ignore-submodules=none "$@" "$mb" "$h" "${ps[@]+"${ps[@]}"}"; fi; }
  load_symlinks "$mb"; [ "$wt" = 1 ] && load_symlinks ""; [ "$wt" = 0 ] && load_symlinks "$h"
  resolve_aliases
  tmp=$(mktemp) || exit 1; trap 'rm -f "$tmp"' EXIT
  gdiff -M --raw -z >"$tmp" 2>/dev/null || fail_closed "git diff failed"
  rs=()
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' p1 || fail_closed "malformed git output"
    [ "${meta#:}" != "$meta" ] || fail_closed "malformed git output"
    # shellcheck disable=SC2086
    set -- ${meta#:}
    om=${1:-} nm=${2:-} st=${5:-M} p2=""
    case "$st" in R*|C*) IFS= read -r -d '' p2 || fail_closed "malformed git output"; { t=$p1; p1=$p2; p2=$t; };; esac
    n=$((n+1))
    record "$p1" "$st" "$om" "$nm" "$p2"
    case "$(lower "$p1")" in *.rs) rs+=("$p1");; esac
  done <"$tmp"
  # untracked, non-ignored files in the working tree (default mode only)
  ut=()
  if [ "$wt" = 1 ]; then
    : >"$tmp"
    "${G[@]}" ls-files -z -o --exclude-standard >"$tmp" 2>/dev/null || fail_closed "git ls-files failed"
    while IFS= read -r -d '' p1; do
      n=$((n+1)); nm=100644
      if [ -L "$p1" ]; then nm=120000; elif [ -d "$p1" ]; then nm=160000; fi
      record "$p1" A "" "$nm" ""
      [ "$nm" = 100644 ] && ut+=("$p1")
      case "$(lower "$p1")" in *.rs) [ "$nm" = 100644 ] && rs+=("$p1");; esac
    done <"$tmp"
  fi
  # content triggers
  if gdiff -U0 2>/dev/null | grep -aiqE '^[+-].*self-merge:'; then
    raise 3; add_reason "T3 diff: touches a Self-merge: line"
  fi
  for p in "${ut[@]+"${ut[@]}"}"; do
    grep -aiq 'self-merge:' -- "$p" 2>/dev/null && { raise 3; add_reason "T3 diff: touches a Self-merge: line"; }
  done
  for p in "${rs[@]+"${rs[@]}"}"; do
    if [ -f "$p" ] && ! git ls-files --error-unmatch -- "$p" >/dev/null 2>&1; then
      d=$(sed 's/^/+/' -- "$p" 2>/dev/null)   # untracked: every line is an added line
    else
      d=$(GP=$p gdiff -U0 2>/dev/null)
    fi
    if printf '%s\n' "$d" | grep -aqE '^[+-]([^+-]|$).*((^|[^A-Za-z0-9_])unsafe([^A-Za-z0-9_]|$)|extern +"|#\[no_mangle\]|wasm_bindgen|proc_macro|#\[link)'; then
      raise 2; add_reason "T2 $(san "$p"): unsafe, FFI, wasm-bindgen export or proc-macro in changed lines"
    fi
    if printf '%s\n' "$d" | grep -aqE '^[+-]([^+-]|$).*(unsafe_code|(forbid|deny)\(unsafe|#!\[allow\()'; then
      raise 2; add_reason "T2 $(san "$p"): lint attribute (unsafe_code, forbid/deny unsafe, #![allow(]) changed"
    fi
  done
fi
if [ "$n" -eq 0 ] && [ "$allow_empty" != 1 ]; then
  echo "TIER=T3"; echo "REVIEW=human"; echo "REASON=no changed files could be read (fail closed)"; exit 1
fi
[ "$n" -eq 0 ] && add_reason "T0 no changed files (--allow-empty)"
case $TIER in 0) review=none;; 1) review=one-narrow;; 2) review=two-narrow;; *) review=human;; esac
if [ "$json" = 1 ]; then
  je() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
  printf '{"tier":"T%s","review":"%s","reasons":[' "$TIER" "$review"
  sep=""; for r in "${REASONS[@]+"${REASONS[@]}"}"; do printf '%s"%s"' "$sep" "$(je "$r")"; sep=","; done
  printf '],"files":['
  sep=""; for f in "${FILES[@]+"${FILES[@]}"}"; do printf '%s"%s"' "$sep" "$(je "$f")"; sep=","; done
  printf ']}\n'
else
  echo "TIER=T$TIER"; echo "REVIEW=$review"
  for r in "${REASONS[@]+"${REASONS[@]}"}"; do echo "REASON=$r"; done
  [ "$TIER" -le 1 ] && [ "${#REASONS[@]}" -eq 0 ] && echo "REASON=highest tier among $n changed file(s): ordinary source, docs or assets"
  if [ "$explain" = 1 ]; then for f in "${FILES[@]+"${FILES[@]}"}"; do echo "FILE=$f"; done; fi
fi
exit 0
