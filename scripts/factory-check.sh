#!/usr/bin/env bash
# Tool-neutral Open Factory gate: works from any shell, CI or git hook, with or without an agent tool.
# Runs from the project root even when started in a subdirectory: the nearest directory above (or at) the current one that holds a copy of the kit, else the git
# repo root; when the kit lives above a project that has its own Cargo.toml (examples/*), the directory holding that Cargo.toml.
# Usage: scripts/factory-check.sh [--staged|--all|--changed [BASE]] [--quick] [--max-allow N] [--require-checks] [--baseline-ref REF] [--install-hook]
#   --all (default)  check every line of every tracked and untracked Rust file
#   --staged         check only files staged for commit (for a pre-commit hook)
#   --changed [BASE] check only lines changed since the merge-base with BASE (default origin/main, main or master), plus
#                    uncommitted and untracked files: for repos with old panics you have not cleaned up yet (use in CI)
#   --quick          skip clippy, cargo test and the slow stack checks (tests, mvn verify, gradle check); the skipped checks are printed
#   --max-allow N    fail if the project holds more than N `factory:allow-panic` markers
#   --require-checks exit 1 when no check actually ran, stack checks were skipped, or stack detection was incomplete (cap, skipped dirs, symlinked manifests) (default: print NOTHING CHECKED / WARNING and exit 0)
#   --bootstrap      first install the root Node project's dependencies when node_modules is missing (lockfile respected; runs the packages' install scripts, so use it only on code you trust)
#   --baseline-ref REF  (default off) when ONLY formatting/lint checks fail (the built-ins rust-fmt, node-lint, node-format-check, python-ruff, go-fmt, plus custom names opted in below),
#                    re-run just those in a clean `git worktree` of REF (mktemp dir, hooks off, python/node env vars cleared, only node_modules linked,
#                    removed afterwards, also on INT/TERM). If every one of them fails there too, the run is "pre-existing at REF": a loud WARNING
#                    with the baseline's output and the resolved SHA, exit 0. Never excused: tests, panic-scan, max-allow, clippy/mypy/compile/type
#                    checks, --require-checks, missing tools (rc 127), config/detection/stack-run errors; one non-excusable failure fails the run.
#                    Custom check names are excusable only when REF's own .factory/stack.conf (the trusted base, never the working tree) lists them in a
#                    `baseline-excusable=name1,name2` line; names containing test, panic, max-allow, require, clippy, vet, typecheck, mypy or compile
#                    are rejected when that file is parsed. A check that does not exist at REF is reported as "not detected at REF" and fails as usual.
#                    REF must resolve to one commit (an ambiguous tag/remote/branch name is rejected); the caller names it (trusted base such as
#                    origin/main); nothing in the project can switch this on. --changed is re-run with the resolved base SHA.
#   --install-hook   write .git/hooks/pre-commit that runs `--staged --quick` (never overwrites an existing hook)
# Plans step: when any *.md or *.markdown (any case) is under docs/plans/, runs `scripts/factory-verify.py plan-check` (shape and evidence tags of factory plans, files with a Scenarios heading; others are skipped); a fail or unchecked fails the gate, so does a symlink in or as docs/plans, a missing script is UNVERIFIED and fails it; it is not a code check for --require-checks.
# --changed and --staged scope only the panic scan; fmt and clippy always cover the whole workspace (use --quick to skip clippy).
#   In CI, --changed needs history back to the base (fetch-depth: 0); on pushes to main use --changed HEAD^.
# Checks (stack-aware): for Rust, production panics (same scanner the agent hooks use; markers need a reason), `cargo fmt
# --check`, `cargo clippy -D warnings` and `cargo test --workspace` (the workspace `[workspace.lints.clippy]` table is the real gate), printed only
# when Rust files are in scope; for other stacks, the checks scripts/factory-stack.sh detects.
set -u
mode=all; quick=0; maxallow=""; base=""; reqchecks=0; bootstrap=0; baseref=""; only=""; fnfile=""; nowalk=0; fullout=0
while [ $# -gt 0 ]; do
  case "$1" in
    --staged) mode=staged;; --all) mode=all;; --quick) quick=1;; --require-checks) reqchecks=1;; --bootstrap) bootstrap=1;;
    --baseline-ref) [ -n "${2:-}" ] || { echo "--baseline-ref needs a git ref" >&2; exit 1; }; baseref="$2"; shift;;
    --full-output) fullout=1;;   # internal: print failing checks' whole output (used by --baseline-ref)
    --no-walk) nowalk=1;;   # internal: do not re-root (the baseline run is already in place)
    --only) only="${2:-}"; shift;;   # internal: run only these check names (used by --baseline-ref)
    --failed-names-file) fnfile="${2:-}"; shift;;   # internal: write the failed check names here
    --changed) mode=changed; case "${2:-}" in ''|-*) ;; *) base="$2"; shift;; esac;;
    --max-allow) maxallow="${2:-}"; case "$maxallow" in ''|*[!0-9]*) echo "--max-allow needs a number" >&2; exit 1;; esac; shift;;
    --install-hook)
      git rev-parse --show-toplevel >/dev/null 2>&1 || { echo "not a git repository" >&2; exit 1; }
      prefix=$(git rev-parse --show-prefix)   # project dir relative to the repo root ("" at the root)
      hook=$(git rev-parse --git-path hooks/pre-commit); case "$hook" in /*) ;; *) hook="$PWD/$hook";; esac
      [ -e "$hook" ] && { echo "$hook already exists; add this line yourself: bash scripts/factory-check.sh --staged --quick" >&2; exit 1; }
      mkdir -p "$(dirname "$hook")"
      # the sub-directory goes in single-quoted by printf %q, so a folder name like 'a$(cmd)' is data, not code
      # shellcheck disable=SC2016  # the $(...) is meant to be literal in the generated hook
      printf '#!/usr/bin/env bash\ncd "$(git rev-parse --show-toplevel)"/%q && exec bash scripts/factory-check.sh --staged --quick\n' "${prefix:-.}" > "$hook"
      chmod +x "$hook"; echo "installed $hook"; exit 0;;
    -h|--help) sed -n 2,25p "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 1;;
  esac; shift
done
command -v jq >/dev/null || { echo "factory-check: jq is required" >&2; exit 1; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# Run from the project root: from a subdirectory (or via a relative script path) nothing would be detected and the gate would be a false green.
# Walk up from here to the git toplevel and stop at the first directory that is the kit's parent or holds scripts/factory-check.sh or
# scripts/factory-verify.py (factory-verify.py picks its project root the same way; a project with its
# own copy of the kit is its own root); none found: the toplevel. If that directory has no Cargo.toml but one nearer to the start does (the kit sits above
# a Rust project, as in examples/*), that Cargo.toml's directory is the root so the Rust gate still runs.
herep=$(cd "$here/.." && pwd -P)
# gtop is normalised with pwd -P so it compares equal to the physical cwd (Git Bash returns C:/... from git but /c/... from pwd)
if [ "$nowalk" = 0 ] && gtop=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$gtop" ] && gtop=$(cd "$gtop" 2>/dev/null && pwd -P) && [ -n "$gtop" ] && [ "$gtop" != "$(pwd -P)" ]; then
  stop=""; wd=$(pwd -P)
  # only walk when the physical cwd is inside the toplevel; otherwise (symlinks, odd mounts) leave the directory alone
  case "$wd/" in "$gtop"/*) walk=1;; *) walk=0;; esac
  if [ "$walk" = 1 ]; then
    while :; do
      if [ "$wd" = "$herep" ] || [ -f "$wd/scripts/factory-check.sh" ] || [ -f "$wd/scripts/factory-verify.py" ]; then stop=$wd; break; fi
      [ "$wd" != "$gtop" ] && [ "$wd" != / ] && [ -n "$wd" ] || break
      wd=${wd%/*}
    done
    [ -n "$stop" ] || stop=$gtop
    # the kit sits above a Rust project (examples/*): use the nearest Cargo.toml's directory, but only when the stop directory has no stack of its own
    if [ "$stop" != "$(pwd -P)" ] && [ ! -f "$stop/Cargo.toml" ]; then
      own=0; for m in package.json pyproject.toml setup.py setup.cfg go.mod pom.xml build.gradle build.gradle.kts; do [ -f "$stop/$m" ] && own=1; done
      if [ "$own" = 0 ]; then
        wd=$(pwd -P)
        while [ "$wd" != "$stop" ] && [ -n "$wd" ] && [ "$wd" != / ]; do
          if [ -f "$wd/Cargo.toml" ]; then
            echo "factory-check: WARNING scope narrowed to the nested crate $wd (the project root $stop has no stack of its own)" >&2
            stop=$wd; break
          fi
          wd=${wd%/*}
        done
      fi
    fi
    if [ "$stop" != "$(pwd -P)" ]; then
      cd "$stop" || { echo "factory-check: cannot enter the project root $stop" >&2; exit 1; }
      echo "factory-check: running from the project root $stop"
    fi
  fi
fi
hd=""
for d in "$here/../.claude/hooks" "$here/../.agents/hooks" "$PWD/.claude/hooks" "$PWD/.agents/hooks"; do [ -f "$d/rust-panic-check.sh" ] && { hd=$d; break; }; done
[ -n "$hd" ] || { echo "factory-check: rust-panic-check.sh not found (install the kit first)" >&2; exit 1; }
root=$PWD   # the project is the directory you run from (a subdirectory of a repo works)
export CLAUDE_PROJECT_DIR="$root"
fail=0; ran=0; stkmissing=0; reqfail=0   # reqfail: --require-checks found that nothing (or no stack check) ran
fnames=""   # comma-separated names of the sub-checks that failed
mark() { fail=1; case ",$fnames," in *",$1,"*) ;; *) fnames="${fnames:+$fnames,}$1";; esac; }
want() { [ -z "$only" ] && return 0; case ",$only," in *",$1,"*) return 0;; esac; return 1; }
unset OPEN_FACTORY_FULL_SCAN OPEN_FACTORY_DIFF_BASE   # never inherit scan scope from the caller
# The agent hook only flags changed lines (so old code never blocks an agent). As a gate, --all means everything,
# --changed means lines changed since the base, --staged means lines changed since HEAD.
case "$mode" in all) export OPEN_FACTORY_FULL_SCAN=1;; esac
if git rev-parse --git-dir >/dev/null 2>&1; then
  if [ "$mode" = changed ]; then
    mb=""
    if [ -n "$base" ]; then mb=$(git merge-base "$base" HEAD 2>/dev/null) || mb=""
    else for b in origin/main main master; do mb=$(git merge-base "$b" HEAD 2>/dev/null) && [ -n "$mb" ] && break; mb=""; done; fi
    if [ -z "$mb" ]; then
      echo "factory-check: --changed could not find a base (tried ${base:-origin/main, main, master}); pass one: --changed origin/<branch>" >&2
      [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ] && echo "factory-check: this clone is shallow; fetch more history (CI: actions/checkout with fetch-depth: 0)" >&2
      exit 1
    fi
    export OPEN_FACTORY_DIFF_BASE=$mb
    files=$({ git -c core.quotePath=false diff --name-only --relative --diff-filter=ACMR "$mb" -- .; git -c core.quotePath=false ls-files --others --exclude-standard -- .; } 2>/dev/null | sort -u)
  elif [ "$mode" = staged ]; then files=$(git -c core.quotePath=false diff --cached --name-only --relative --diff-filter=ACMR 2>/dev/null)
  else files=$({ git -c core.quotePath=false ls-files -- .; git -c core.quotePath=false ls-files --others --exclude-standard -- .; } 2>/dev/null | sort -u); fi
elif [ "$mode" != all ]; then echo "factory-check: --$mode needs a git repository" >&2; exit 1
else files=$(find . \( -name node_modules -o -name vendor -o -name target -o -name dist -o -name .venv -o -name site-packages \) -prune -o -name '*.rs' -print | sed 's#^\./##'); fi
# evals/tasks/*/hidden and */ref hold deliberately bad Rust (the eval reference answers and hidden tests): not production code
# UNTRACKED .rs under node_modules, .venv, site-packages, vendor, dist or target are third-party/generated output and are skipped.
# TRACKED .rs under those directories are the project's own source and are scanned.
rs=$(printf '%s\n' "$files" | grep '\.rs$' | grep -Ev '^(.*/)?evals/tasks/[^/]+/(hidden|ref)/' || true)
if git rev-parse --git-dir >/dev/null 2>&1; then
  untr=$(git -c core.quotePath=false ls-files --others --exclude-standard -- . 2>/dev/null | grep -E '(^|/)(vendor|dist|target|node_modules|\.venv|site-packages)/' || true)
  [ -z "$untr" ] || rs=$(printf '%s\n' "$rs" | grep -vxFf <(printf '%s\n' "$untr") || true)
fi
# Rust gate scope: Rust files, or a changed Cargo.toml / Cargo.lock (a dependency or [[test]] edit can break the build with no .rs change)
rsgate=$rs
if printf '%s\n' "$files" | grep -qE '(^|/)Cargo\.(toml|lock)$'; then rsgate=${rsgate:-Cargo manifest}; fi

# The Rust panic scan and its lines are printed only when Rust files are in scope (no Rust noise in other stacks).
n=0; markers=0
if [ -n "$rs" ] && want panic-scan; then
  echo "== panic scan"
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$f" ] || continue
    out=$(jq -n --arg p "$root/$f" '{tool_input:{file_path:$p}}' | bash "$hd/rust-panic-check.sh" 2>&1 >/dev/null) || { printf '%s\n' "$out" >&2; mark panic-scan; }
    n=$((n+1))
  done <<< "$rs"
  echo "scanned $n Rust file(s)"
  [ "$n" -gt 0 ] && ran=1
  markers=$(printf '%s\n' "$rs" | while IFS= read -r f; do [ -f "$f" ] && grep -H 'factory:allow-panic' "$f"; done 2>/dev/null | wc -l | tr -d ' ')
  echo "allow-panic markers: $markers"
fi
if [ -n "$maxallow" ] && [ "$markers" -gt "$maxallow" ] && want max-allow; then echo "FAIL: $markers allow-panic markers exceed --max-allow $maxallow" >&2; mark max-allow; fi

# the Rust commands come from factory-stack.sh so .factory/stack.conf overrides (rust-fmt, rust-clippy, rust-test, rust-test-registration) are honoured.
# The listing and its exit status are captured first (never through a pipeline): a configuration error must fail the gate, not drop a check.
cfmt='cargo fmt --all -- --check'; cclip='cargo clippy --workspace --all-targets -- -D warnings'; ctest='cargo test --workspace'; rtr=""
if [ -f Cargo.toml ] && [ -f "$here/factory-stack.sh" ]; then
  rrows=$(bash "$here/factory-stack.sh" --list --no-root 2>/dev/null); rrc=$?
  if [ "$rrc" != 0 ]; then
    echo "FAIL: factory-stack.sh could not read its configuration (the Rust checks cannot be resolved)" >&2; mark rust-config; rrows=""
  fi
  x=$(printf '%s\n' "$rrows" | awk -F'\t' '$2=="rust-fmt"{print $3; exit}'); [ -z "$x" ] || cfmt=$x
  x=$(printf '%s\n' "$rrows" | awk -F'\t' '$2=="rust-clippy"{print $3; exit}'); [ -z "$x" ] || cclip=$x
  x=$(printf '%s\n' "$rrows" | awk -F'\t' '$2=="rust-test"{print $3; exit}'); [ -z "$x" ] || ctest=$x
  rtr=$(printf '%s\n' "$rrows" | awk -F'\t' '$2=="rust-test-registration"{print $3; exit}')
fi
if [ -f Cargo.toml ] && command -v cargo >/dev/null && [ -n "$rsgate" ]; then
  ran=1
  if want cargo-fmt; then echo "== cargo fmt"; bash -c "$cfmt" </dev/null >&2 || mark cargo-fmt; fi
  if [ "$quick" = 0 ]; then
    if want cargo-clippy; then echo "== cargo clippy"; bash -c "$cclip" </dev/null >&2 || mark cargo-clippy; fi
    if want cargo-test; then echo "== cargo test"; bash -c "$ctest" </dev/null >&2 || mark cargo-test; fi
  else qskip="rust-clippy, rust-test"; fi
elif [ -f Cargo.toml ] && [ -n "$rsgate" ]; then echo "FAIL: Cargo.toml present but cargo is not installed, so fmt and clippy did not run" >&2; mark cargo-missing
elif [ -f Cargo.toml ]; then echo "== cargo checks skipped (no Rust files in scope)"; fi
# autotests = false: a tests/*.rs file no [[test]] target names is never compiled, so the gates above pass without running it. Cheap, needs no cargo,
# so it runs whenever a Cargo.toml exists, whatever is in scope; a rust-test-registration=... override (for example `true`) is honoured.
if [ -n "$rtr" ] && want rust-test-registration; then ran=1; echo "== rust test registration"; bash -c "$rtr" </dev/null >&2 || mark rust-test-registration; fi
# The Rust gate is root-only; say loudly when a nested Cargo.toml is therefore not covered.
if [ ! -f Cargo.toml ]; then
  find . -maxdepth 3 \( -name node_modules -o -name .git -o -name target -o -name vendor -o -name dist -o -name build -o -name .venv -o -name .factory \) -prune -o -type f -name Cargo.toml -print 2>/dev/null | sed 's#^\./##; s#/[^/]*$##' | LC_ALL=C sort -u | head -12 |
    while IFS= read -r cd_; do echo "factory-check: WARNING found Cargo.toml in $cd_, not checked by the Rust gate" >&2; done
fi
nstack=0; qskip=${qskip:-}
stk="$here/factory-stack.sh"
if [ "$bootstrap" = 1 ] && [ -f package.json ] && [ ! -d node_modules ] && [ -f "$stk" ]; then
  # the package manager the lockfile (then the packageManager field) names, never the first row of the stack list
  if [ -f pnpm-lock.yaml ]; then bpm=pnpm; elif [ -f yarn.lock ]; then bpm=yarn; elif [ -f bun.lock ] || [ -f bun.lockb ]; then bpm=bun
  elif [ -f package-lock.json ] || [ -f npm-shrinkwrap.json ]; then bpm=npm
  else bpm=$(jq -r '(.packageManager // "npm") | split("@")[0]' package.json 2>/dev/null); case "$bpm" in pnpm|yarn|bun|npm) ;; *) bpm=npm;; esac; fi
  echo "factory-check: --bootstrap: installing dependencies with $bpm (node_modules was missing)"
  case "$bpm" in
    pnpm|yarn|bun) { if [ -f pnpm-lock.yaml ] || [ -f yarn.lock ] || [ -f bun.lock ] || [ -f bun.lockb ]; then "$bpm" install --frozen-lockfile; else "$bpm" install; fi; } >&2 || echo "factory-check: WARNING $bpm install failed; the node checks below will fail" >&2;;
    *) if [ -f package-lock.json ] || [ -f npm-shrinkwrap.json ]; then npm ci >&2; else npm install >&2; fi || echo "factory-check: WARNING npm install failed; the node checks below will fail" >&2;;
  esac
fi
if [ -f "$stk" ]; then
  stkargs="--no-rust"; [ "$quick" = 1 ] && stkargs="--no-rust --quick"
  # shellcheck disable=SC2086  # fixed flags, word splitting intended
  rcflag=""; [ "$reqchecks" = 1 ] && rcflag="--require-complete"
  [ "$fullout" = 1 ] && stkargs="$stkargs --full-output"
  rows=$(bash "$stk" --list --no-root $stkargs ${only:+--only "$only"} $rcflag); src=$?
  if [ "$src" = 3 ]; then echo "FAIL: stack detection incomplete (--require-checks): projects were skipped or dropped, see warnings" >&2; mark stack-detection
  elif [ "$src" != 0 ]; then echo "FAIL: factory-stack.sh could not read its configuration" >&2; mark stack-config; rows=""; fi
  if [ "$quick" = 1 ]; then
    allrows=$(bash "$stk" --list --no-root --no-rust 2>/dev/null | cut -f2) || allrows=""
    keptrows=$(printf '%s\n' "$rows" | cut -f2)
    for nmx in $allrows; do case " $(printf '%s ' $keptrows)" in *" $nmx "*) ;; *) qskip="${qskip:+$qskip, }$nmx";; esac; done
  fi
  if [ -n "$rows" ]; then
    nstack=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')
    echo "== stacks ($nstack check(s))"
    ran=1
    # shellcheck disable=SC2086
    sfd=$(mktemp -d "${TMPDIR:-/tmp}/factory-check-fail.XXXXXX") && sfn="$sfd/failed" || { sfd=""; sfn=""; }
    if [ -n "$sfn" ]; then
      bash "$stk" --run --no-root $stkargs ${only:+--only "$only"} --failed-file "$sfn" || { fail=1; while IFS= read -r sn; do [ -n "$sn" ] && mark "$sn"; done < "$sfn"; [ -s "$sfn" ] || mark stack-run; }
      rm -rf "$sfd"
    else bash "$stk" --run --no-root $stkargs ${only:+--only "$only"} || mark stack-run; fi
  fi
else
  stkmissing=1
  echo "factory-check: WARNING stack checks skipped (scripts/factory-stack.sh not installed)" >&2
  [ "$reqchecks" = 1 ] && { echo "factory-check: FAILED (--require-checks: stack checks did not run)" >&2; reqfail=1; }
fi
[ -n "$qskip" ] && echo "factory-check: --quick skipped: $qskip"
if [ -f scripts/factory-memory.py ] && [ -d .factory/memory ] && want project-memory; then
  echo "== project memory"
  if command -v python3 >/dev/null; then python3 -I scripts/factory-memory.py check >&2 || mark project-memory; else echo "FAIL: python3 missing, lessons were not checked" >&2; mark project-memory; fi
fi
# plan files (any *.md or *.markdown under docs/plans/, sub-folders and hidden files included; plan-check skips files
# with no Scenarios heading): shape and evidence tags, not @receipt (receipts are local, and this gate records the check receipt).
# Unchecked (exit 2) fails the gate like a fail. Not a code check, so it does not count toward --require-checks.
# Plan files are *.md or *.markdown in any case; nothing outside the repo is followed, so a symlinked docs, docs/plans
# or anything under it fails the step instead of being read.
hasplans=0; planlink=""
if [ -L docs ] || [ -L docs/plans ]; then planlink=1; hasplans=1
elif [ -d docs/plans ]; then
  [ -n "$(find docs/plans -type l -print 2>/dev/null | head -n 1)" ] && { planlink=1; hasplans=1; }
  [ -n "$(find docs/plans \( -iname '*.md' -o -iname '*.markdown' \) -print 2>/dev/null | head -n 1)" ] && hasplans=1
fi
if [ "$hasplans" = 1 ] && want plans; then
  echo "== plans"
  if [ -n "$planlink" ]; then echo "plans: docs/plans contains a symlink (plans are read only from real folders inside the project)" >&2; mark plans
  elif [ ! -f scripts/factory-verify.py ]; then echo "plans: UNVERIFIED (scripts/factory-verify.py missing)" >&2; mark plans
  elif command -v python3 >/dev/null; then python3 -I scripts/factory-verify.py plan-check --root . >&2 || mark plans
  else echo "plans: UNVERIFIED (python3 missing, plans were not checked)" >&2; mark plans; fi
fi
if [ "$ran" = 0 ]; then
  if [ -n "$qskip" ]; then echo "factory-check: NOTHING CHECKED (--quick skipped every detected check: $qskip)"
  elif [ ! -f Cargo.toml ] && [ "$nstack" = 0 ]; then echo "factory-check: NOTHING CHECKED (no supported stack detected)"
  else echo "factory-check: NOTHING CHECKED (no check ran: no Rust files in scope and no stack checks)"; fi
  if [ ! -f Cargo.toml ] && [ "$nstack" = 0 ] && [ -z "$qskip" ]; then
    srcn=$(find . -maxdepth 4 \( -name node_modules -o -name .git -o -name target -o -name vendor -o -name dist -o -name build -o -name .venv -o -name .factory -o -name .claude -o -name .agents \) -prune -o -type f \( -name '*.py' -o -name '*.ts' -o -name '*.tsx' -o -name '*.js' -o -name '*.go' -o -name '*.java' -o -name '*.rb' -o -name '*.php' -o -name '*.c' -o -name '*.cpp' -o -name '*.cs' \) -print 2>/dev/null | head -1)
    if [ -n "$srcn" ]; then
      echo "factory-check: HINT source files were found but no checks are configured. To add your own, run:"
      echo "  bash scripts/factory-stack.sh --init     # writes a commented .factory/stack.conf"
      echo "then add lines like:   test=npm test    or    lint=ruff check .    or    web-test=cd web && npm test"
      if [ -f pyproject.toml ] || ls requirements*.txt >/dev/null 2>&1 || [ -f setup.py ]; then
        echo "factory-check: HINT a Python project was found but no ruff, mypy or pytest is configured, so there is nothing for the gate to run. Add one (for example [tool.ruff] in pyproject.toml, or tests/ with pytest in your requirements), or add a line such as   test=python -m pytest"
      fi
    fi
  fi
  [ "$reqchecks" = 1 ] && { echo "factory-check: FAILED (--require-checks)" >&2; reqfail=1; }
elif [ "$fail" = 0 ] && [ "$stkmissing" = 0 ]; then echo "factory-check: ok"; fi
[ "$reqfail" != 0 ] && case ",$fnames," in *",require-checks,"*) ;; *) fnames="${fnames:+$fnames,}require-checks";; esac
[ -z "$fnfile" ] || printf '%s\n' "$fnames" | tr ',' '\n' > "$fnfile" 2>/dev/null
# --baseline-ref: re-run only the failed checks at REF; excused only when every failed check is a formatting/lint-style check that also fails there
excusable() { # exact allowlist of the builtin formatting/lint check names (sub-project suffix after the first ':' is ignored); custom stack.conf names are never excusable
  local b=${1%%:*}
  case "$b" in
    rust-fmt|cargo-fmt|node-lint|node-format-check|python-ruff|go-fmt) return 0;;
  esac
  case ",$bexc," in *",$b,"*) return 0;; esac
  return 1; }
bexc=""   # custom names the REF's stack.conf opted in (filled below, once REF is resolved)
# bfind ROOT1 ROOT2 FILE...: print the sorted findings (a multiset: a repeated finding is printed as many times as it occurs) of the check output,
# one per line as "check|F|file|message" (recognised, line/column ignored) or "check|U|text" (an unrecognised non-blank line, digits folded to N).
# The check name (which carries the sub-project dir) comes from the "== stack: name" section headers. ROOT1/ROOT2 are the logical and physical project roots.
bfind() {
  local r1=$1 r2=$2; shift 2
  sed 's/\x1b\[[0-9;]*[A-Za-z]//g' "$@" 2>/dev/null | awk -v r1="$r1" -v r2="$r2" '
    function norm(p) { while (index(p, "//")) sub(/\/\//, "/", p); while (index(p, "/./")) sub(/\/\.\//, "/", p); return p }
    function strip(p,   i, r, k) {
      p = norm(p)
      for (k = 1; k <= 2; k++) { r = (k == 1 ? R1 : R2); if (r == "" || r == "/") continue
        while ((i = index(p, r "/")) > 0) p = substr(p, 1, i - 1) substr(p, i + length(r) + 1) }
      sub(/^\.\//, "", p); return p }
    function emitF(f, m) { gsub(/[ \t][ \t]+/, " ", m); print nm "|F|" strip(f) "|" m }
    function emitU(t) { t = strip(t); gsub(/[0-9]+/, "N", t); gsub(/^[ \t]+|[ \t]+$/, "", t); print nm "|U|" t }
    function flush() { if (hdr != "") { emitU(hdr); hdr = "" } }
    BEGIN { R1 = norm(r1); R2 = norm(r2); sub(/\/+$/, "", R1); sub(/\/+$/, "", R2); nm = "" }
    /^== / { flush(); cur = ""; q = $0
      if (q ~ /^== cargo fmt$/) nm = "cargo-fmt"
      else if (q ~ /^== [A-Za-z0-9_-]+: /) { sub(/^== [A-Za-z0-9_-]+: /, "", q); sub(/  \[runner:.*$/, "", q); nm = q }
      else nm = ""
      next }
    nm == "" { next }
    /^[ \t]*$/ { inblk = 0; next }
    /^(FAIL|HINT|NOTE): / || /^factory-(check|stack):/ || /^::(end)?group::/ { next }
    # Skips are scoped. Ruff full-format gutters/help/diff lines are dropped only for python-ruff and only inside a block opened by " --> ";
    # tool summary lines only for node-lint and python-ruff. Every other check (custom baseline-excusable=, phpcs tables, bullet lists) skips nothing,
    # so a new "20 | ERROR | msg" row or "- finding" line stays a finding.
    { ck = nm; sub(/:.*$/, "", ck) }
    ck == "python-ruff" && inblk && (/^[ \t]*[0-9]*[ \t]*\|([ \t]|$)/ || /^[ \t]*help: / || /^[ \t]*= (help|note): / || /^[ \t]+[0-9]*[ \t]*[-+] /) { next }
    (ck == "python-ruff" || ck == "node-lint") && (/^Found [0-9]+ errors?\.?$/ || /^\[\*\] [0-9]+ fixable/ || /^No fixes available/ || /^[0-9]+ fixable with/ || /^[ \t]*✖ [0-9]+ problems? / || /^[ \t]*[0-9]+ errors? and [0-9]+ warnings? potentially fixable/) { next }
    /^[A-Z]+[0-9]+ / { flush(); inblk = 0; hdr = $0; next }
    /^[ \t]*--> / && hdr != "" { q = $0; sub(/^[ \t]*--> /, "", q); sub(/:[0-9]+(:[0-9]+)?$/, "", q); emitF(q, hdr); hdr = ""; inblk = 1; next }
    { flush() }
    /^Diff in / { q = $0; sub(/^Diff in /, "", q); sub(/:[0-9]+:?$/, "", q); emitF(q, "fmt-diff"); next }
    /^\[warn\] [^ ]+$/ { q = $0; sub(/^\[warn\] /, "", q); emitF(q, "prettier"); next }
    /^\[error\] [^ :]+: / { q = $0; m = $0; sub(/^\[error\] /, "", q); sub(/: .*$/, "", q); sub(/^\[error\] [^ :]+: /, "", m); sub(/ \([0-9]+:[0-9]+\)$/, "", m); emitF(q, m); next }
    /^[^ \t:]+\.go$/ { emitF($0, "gofmt"); next }
    /^[^ \t(:]+\([0-9]+,[0-9]+\): / { q = $0; m = $0; sub(/\([0-9]+,[0-9]+\): .*$/, "", q); sub(/^[^ \t(:]+\([0-9]+,[0-9]+\): /, "", m); emitF(q, m); next }
    /^[^ \t:]+:[0-9]+(:[0-9]+)?: / { q = $0; m = $0; sub(/:[0-9]+(:[0-9]+)?: .*$/, "", q); sub(/^[^ \t:]+:[0-9]+(:[0-9]+)?: /, "", m); emitF(q, m); next }
    /^[^ \t:]+\.[A-Za-z]+$/ { cur = $0; next }
    /^[ \t]+[0-9]+:[0-9]+[ \t]+(error|warning)/ && cur != "" { m = $0; sub(/^[ \t]+[0-9]+:[0-9]+[ \t]+/, "", m); emitF(cur, m); next }
    { emitU($0) }
    END { flush() }
  ' | LC_ALL=C sort | { local x; x=$(cat); [ -n "$x" ] || return 1; printf '%s\n' "$x"; }
}
# bphys DIR: the physical (symlink-free) form of DIR
bphys() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s' "$1"; }
if [ -n "$baseref" ] && [ "$fail" != 0 ] && [ "$reqfail" = 0 ] && [ -z "$only" ]; then
  bl=""; bw=""; bwt=""; blok=0; bnote=""; allx=1; bgo=0; notdet=""
  if ! git rev-parse --git-dir >/dev/null 2>&1; then echo "factory-check: --baseline-ref needs a git repository; failing as usual" >&2
  else
    # resolve REF to one commit: ambiguous names (matching more than one of tag/remote/branch) are rejected, remotes preferred over local branches
    rev=""; nm_=0
    if printf '%s' "$baseref" | grep -qE '^[0-9a-f]{40}([0-9a-f]{24})?$'; then
      # a full object id resolves only as an object, never through ref-name lookup; refuse when a ref has that name
      for pre in refs/tags refs/remotes refs/heads; do git rev-parse --verify -q "$pre/$baseref" >/dev/null 2>&1 && nm_=$((nm_+2)); done
      if [ "$nm_" -gt 1 ]; then echo "factory-check: --baseline-ref: $baseref looks like a commit id but a ref has that name; refusing; failing as usual" >&2
      elif git cat-file -e "$baseref^{commit}" 2>/dev/null; then rev=$baseref; fi
    else
    for pre in refs/tags refs/remotes refs/heads; do git rev-parse --verify -q "$pre/$baseref^{commit}" >/dev/null 2>&1 && nm_=$((nm_+1)); done
    if [ "$nm_" -gt 1 ]; then echo "factory-check: --baseline-ref: $baseref is ambiguous (matches more than one of tag, remote, branch); pass a full ref or a SHA; failing as usual" >&2
    else
      for cand in "refs/remotes/$baseref" "refs/heads/$baseref" "$baseref"; do rev=$(git rev-parse --verify -q "$cand^{commit}" 2>/dev/null) && [ -n "$rev" ] && break; rev=""; done
    fi
    fi
    if [ -z "$rev" ]; then [ "$nm_" -gt 1 ] || echo "factory-check: --baseline-ref: cannot resolve $baseref; failing as usual" >&2
    else
      # custom names are excusable only when REF's own stack.conf (the trusted base, never the working tree) lists them in baseline-excusable=
      bexc=""; bsub=$(git rev-parse --show-prefix 2>/dev/null); bcf=$(mktemp "${TMPDIR:-/tmp}/factory-bexc.XXXXXX" 2>/dev/null) || bcf=""
      if [ -n "$bcf" ] && [ -f "$here/factory-stack.sh" ] && git show "$rev:${bsub}.factory/stack.conf" > "$bcf" 2>/dev/null; then
        bexc=$(bash "$here/factory-stack.sh" --print-baseline-excusable --config "$bcf" 2>&1) || { echo "factory-check: --baseline-ref: $baseref:${bsub}.factory/stack.conf is invalid: $bexc; failing as usual" >&2; bexc=""; allx=0; }
      fi
      [ -z "$bcf" ] || rm -f "$bcf"
      [ -n "$fnames" ] || allx=0
      for nmf in $(printf '%s' "$fnames" | tr ',' ' '); do excusable "$nmf" || allx=0; done
      if [ "$allx" = 0 ]; then echo "factory-check: --baseline-ref: baseline refused: $(printf '%s' "$fnames" | sed 's/,/, /g') failed, and not every failed check is a formatting/lint check. Tests, panic-scan, clippy, type and compile checks can never be excused as pre-existing, so fix those; only formatting/lint checks (and custom names listed in baseline-excusable= in $baseref's .factory/stack.conf) can be pre-existing noise; failing as usual" >&2
      else bgo=1; fi
    fi
    if [ "$bgo" = 1 ]; then
      bw=$(mktemp -d "${TMPDIR:-/tmp}/factory-baseline.XXXXXX") && bwt="$bw/tree" && bl="$bw/names"
      bcleanup() { [ -z "$bwt" ] || git worktree remove --force "$bwt" >/dev/null 2>&1; git worktree prune >/dev/null 2>&1; [ -z "$bw" ] || rm -rf "$bw"; bw=""; bwt=""; }
      trap 'bcleanup' EXIT; trap 'bcleanup; exit 130' INT; trap 'bcleanup; exit 143' TERM
      if [ -n "$bw" ] && env -u GIT_INDEX_FILE -u GIT_DIR -u GIT_WORK_TREE git -c core.hooksPath=/dev/null worktree add --detach -q "$bwt" "$rev" >/dev/null 2>&1; then
        # only node_modules is linked (a missing install must not fake a failure); Python envs are never linked
        [ -d "$PWD/node_modules" ] && [ ! -e "$bwt/node_modules" ] && ln -s "$PWD/node_modules" "$bwt/node_modules"
        subp=$(git rev-parse --show-prefix); bargs=""
        case "$mode" in
          staged) bargs="--staged";;
          changed) bsha=""; [ -n "$base" ] && bsha=$(git rev-parse --verify -q "$base^{commit}" 2>/dev/null); bargs="--changed ${bsha:-${mb:-}}";;
          *) bargs="--all";;
        esac
        bargs="$bargs --full-output"   # never compare the capped (head+tail) output: a finding in the middle would be hidden
        [ "$quick" = 1 ] && bargs="$bargs --quick"
        [ -n "$maxallow" ] && bargs="$bargs --max-allow $maxallow"
        # the current tree's own findings, from the same failed checks run again with the same flags
        mkdir -p "$bw/cur" && (cd "$PWD" && bash "$here/factory-check.sh" $bargs --no-walk --only "$fnames" --failed-names-file "$bw/cur/names") >"$bw/cur/out" 2>"$bw/cur/err"
        echo "== baseline: re-running the failed check(s) [$(printf '%s' "$fnames" | sed 's/,/, /g')] at $baseref ($(printf '%s' "$rev" | cut -c1-12))" >&2
        # shellcheck disable=SC2086
        (cd "$bwt/${subp:-.}" && env -u GIT_INDEX_FILE -u GIT_DIR -u GIT_WORK_TREE -u PYTHONPATH -u NODE_PATH -u VIRTUAL_ENV -u PYTHONHOME UV_PROJECT_ENVIRONMENT="$bw/uv-env" bash "$here/factory-check.sh" $bargs --no-walk --only "$fnames" --failed-names-file "$bl") >"$bw/out" 2>"$bw/err"; brc=$?
        if [ -f "$bl" ]; then
          blok=1
          # every currently failed check must also be in the baseline's failed set
          for nmf in $(printf '%s' "$fnames" | tr ',' ' '); do grep -qxF -- "$nmf" "$bl" || blok=0; done
          # and every check that failed at the baseline must itself be excusable (a missing tool or stack error there invalidates the excusal)
          while IFS= read -r nmb; do [ -z "$nmb" ] || excusable "$nmb" || { blok=0; echo "factory-check: --baseline-ref: baseline could not run the check ($nmb failed there)" >&2; }; done < "$bl"
        fi
        if [ "$blok" = 1 ]; then
          # excuse by finding, not by check name: every finding now (file + rule + message, line/column ignored) must already exist at REF
          croot=$PWD; cphys=$(bphys "$PWD"); bdir="$bwt/${subp:-.}"; bphy=$(bphys "$bdir")
          # fail closed when any capped-output marker is present on either side (the comparison would be of truncated text)
          if cat "$bw/cur/out" "$bw/cur/err" "$bw/out" "$bw/err" 2>/dev/null | grep -q 'line(s) omitted; full log'; then
            blok=0; bnote=1; echo "factory-check: --baseline-ref: check output was truncated (omitted marker); cannot compare findings; failing as usual" >&2
          fi
          if [ "$blok" = 1 ]; then
            curf=$(bfind "$croot" "$cphys" "$bw/cur/out" "$bw/cur/err"); crc=$?
            basef=$(bfind "$bdir" "$bphy" "$bw/out" "$bw/err"); brc2=$?
            # every failed check must yield at least one recognised finding on both sides (an unparseable check is never excused)
            if [ "$crc" != 0 ] || [ "$brc2" != 0 ]; then blok=0; echo "factory-check: --baseline-ref: could not parse the failing check output into findings ($([ "$crc" != 0 ] && echo 'current tree' || echo "$baseref")); cannot tell whether they are pre-existing; failing as usual" >&2; fi
            for nmf in $(printf '%s' "$fnames" | tr ',' ' '); do
              [ "$blok" = 1 ] || break
              for side in cur base; do
                if [ "$side" = cur ]; then sf=$curf; else sf=$basef; fi
                printf '%s\n' "$sf" | awk -F'|' -v n="$nmf" '$1==n && $2=="F" { f=1 } END { exit !f }' || { blok=0; echo "factory-check: --baseline-ref: could not parse the failing output of $nmf into findings ($([ "$side" = cur ] && echo 'current tree' || echo "$baseref")); cannot tell whether they are pre-existing; failing as usual" >&2; break; }
              done
            done
            if [ "$blok" = 0 ]; then bnote=1
            else
              # multiset difference: a second identical finding (or any line the baseline does not have as many times) is new
              newf=$(comm -23 <(printf '%s\n' "$curf") <(printf '%s\n' "$basef"))
              if [ -n "$newf" ]; then blok=0; bnote=1; echo "factory-check: --baseline-ref: new finding(s) not present at $baseref (failing as usual):" >&2; printf '%s\n' "$newf" | head -n 10 | sed 's/^/  /' >&2; fi
            fi
          fi
        fi
        if [ "$blok" = 1 ]; then
          echo "factory-check: baseline output at $baseref (tail):" >&2; { grep -v 'in plain words' "$bw/err" | sed 's/^factory-check: FAILED/baseline: checks failed (as expected)/' | tail -n 15; } >&2
        else
          # say which failed checks the baseline could not even run (not detected there) versus ran and passed
          for nmf in $(printf '%s' "$fnames" | tr ',' ' '); do
            [ -f "$bl" ] && grep -qxF -- "$nmf" "$bl" && continue
            det=0
            case "${nmf%%:*}" in rust-fmt|cargo-fmt) [ -f "$bwt/${subp:-.}/Cargo.toml" ] && det=1;; *) [ -n "$(cd "$bwt/${subp:-.}" && bash "$here/factory-stack.sh" --list --no-root --only "$nmf" 2>/dev/null)" ] && det=1;; esac
            if [ "$det" = 0 ]; then echo "factory-check: --baseline-ref: check $nmf not detected at $baseref" >&2; else echo "factory-check: --baseline-ref: check $nmf passes at $baseref" >&2; fi
          done
          if [ -z "$bnote" ]; then echo "factory-check: baseline run at $baseref did not reproduce every failure (exit $brc); failing as usual" >&2; tail -n 5 "$bw/err" >&2; fi; fi
      else echo "factory-check: --baseline-ref: could not create a worktree for $baseref; failing as usual" >&2; fi
      bcleanup; trap - EXIT INT TERM
    fi
  fi
  if [ "$blok" = 1 ]; then
    echo "factory-check: WARNING PRE-EXISTING at $baseref ($(printf '%s' "$rev" | cut -c1-12)): these formatting/lint checks already fail there, so this run is not failed for them: $(printf '%s' "$fnames" | sed 's/,/, /g')" >&2
    echo "factory-check: WARNING the baseline does not hide these failures; fix them separately. Exiting 0 only because of --baseline-ref." >&2
    echo "factory-check: OK (with pre-existing failures)" >&2
    exit 0
  fi
fi
if [ "$fail" != 0 ] || [ "$reqfail" != 0 ]; then
  echo "factory-check: FAILED: $(printf '%s' "$fnames" | sed 's/,/, /g')" >&2
  # the generic hint only when a check found a problem; a --require-checks "nothing ran" failure gets its own
  [ "$fail" != 0 ] && echo "factory-check: in plain words: at least one check above found a problem (look for FAIL or the tool's error lines); fix it, or ask your AI agent to fix it, then run this again." >&2
  [ "$reqfail" != 0 ] && echo "factory-check: in plain words: --require-checks needs at least one real check to run, and none (or no stack check) did. Install scripts/factory-stack.sh, add checks with bash scripts/factory-stack.sh --init, or run without --require-checks if this repo has nothing to check." >&2
  # a red gate on a project that was already red: only formatting/lint failures can be set aside, so hint once, and only then
  if [ "$fail" != 0 ] && [ -z "$baseref" ] && [ -z "$only" ] && [ -n "$fnames" ]; then
    hx=1; for nmf in $(printf '%s' "$fnames" | tr ',' ' '); do excusable "$nmf" || hx=0; done
    [ "$hx" = 1 ] && echo "factory-check: HINT if these failures were already there before your change, compare against the default branch with: bash scripts/factory-check.sh --baseline-ref <default-branch>  (it excuses only findings that also exist there)" >&2
  fi
  fail=1
fi
exit "$fail"
