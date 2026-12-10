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
#   --baseline-ref REF  (default off) when checks fail, re-run ONLY the failed checks in a clean `git worktree` of REF (a mktemp dir, removed
#                    afterwards; the worktree gets symlinks to the root node_modules/.venv/venv so missing dependencies do not fake a failure). If
#                    every one of them fails there too, the run is reported as "pre-existing at REF": a loud WARNING, exit 0. If any of them passes at REF
#                    (or REF cannot be checked out) the run fails as usual. Nothing the project or agent writes can switch this on: the verdict is computed
#                    from the re-run, there is no flag file; the caller (CI) names REF, which must be a trusted base such as origin/main. Same scope flag
#                    (--all/--changed/--staged) is used at REF, so a panic found only on changed lines passes at REF and still fails. Hidden checks that
#                    are never excused: --require-checks failures and --max-allow.
#   --install-hook   write .git/hooks/pre-commit that runs `--staged --quick` (never overwrites an existing hook)
# --changed and --staged scope only the panic scan; fmt and clippy always cover the whole workspace (use --quick to skip clippy).
#   In CI, --changed needs history back to the base (fetch-depth: 0); on pushes to main use --changed HEAD^.
# Checks (stack-aware): for Rust, production panics (same scanner the agent hooks use; markers need a reason), `cargo fmt
# --check`, `cargo clippy -D warnings` and `cargo test --workspace` (the workspace `[workspace.lints.clippy]` table is the real gate), printed only
# when Rust files are in scope; for other stacks, the checks scripts/factory-stack.sh detects.
set -u
mode=all; quick=0; maxallow=""; base=""; reqchecks=0; bootstrap=0; baseref=""; only=""; fnfile=""
while [ $# -gt 0 ]; do
  case "$1" in
    --staged) mode=staged;; --all) mode=all;; --quick) quick=1;; --require-checks) reqchecks=1;; --bootstrap) bootstrap=1;;
    --baseline-ref) [ -n "${2:-}" ] || { echo "--baseline-ref needs a git ref" >&2; exit 1; }; baseref="$2"; shift;;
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
    -h|--help) sed -n 2,19p "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 1;;
  esac; shift
done
command -v jq >/dev/null || { echo "factory-check: jq is required" >&2; exit 1; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# Run from the project root: from a subdirectory (or via a relative script path) nothing would be detected and the gate would be a false green.
# Walk up from here to the git toplevel and stop at the first directory that is the kit's parent or holds scripts/factory-check.sh (a project with its
# own copy of the kit is its own root); none found: the toplevel. If that directory has no Cargo.toml but one nearer to the start does (the kit sits above
# a Rust project, as in examples/*), that Cargo.toml's directory is the root so the Rust gate still runs.
herep=$(cd "$here/.." && pwd -P)
# gtop is normalised with pwd -P so it compares equal to the physical cwd (Git Bash returns C:/... from git but /c/... from pwd)
if gtop=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$gtop" ] && gtop=$(cd "$gtop" 2>/dev/null && pwd -P) && [ -n "$gtop" ] && [ "$gtop" != "$(pwd -P)" ]; then
  stop=""; wd=$(pwd -P)
  # only walk when the physical cwd is inside the toplevel; otherwise (symlinks, odd mounts) leave the directory alone
  case "$wd/" in "$gtop"/*) walk=1;; *) walk=0;; esac
  if [ "$walk" = 1 ]; then
    while :; do
      if [ "$wd" = "$herep" ] || [ -f "$wd/scripts/factory-check.sh" ]; then stop=$wd; break; fi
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
# third-party and generated trees are not the project's code: node_modules, vendor, target, dist, .venv, site-packages (tracked or not)
rs=$(printf '%s\n' "$files" | grep '\.rs$' | grep -Ev '^(.*/)?evals/tasks/[^/]+/(hidden|ref)/' | grep -Ev '(^|/)(node_modules|vendor|target|dist|\.venv|site-packages)/' || true)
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
    sfn=$(mktemp "${TMPDIR:-/tmp}/factory-check-fail.XXXXXX") || sfn=""
    if [ -n "$sfn" ]; then
      bash "$stk" --run --no-root $stkargs ${only:+--only "$only"} --failed-file "$sfn" || { fail=1; while IFS= read -r sn; do [ -n "$sn" ] && mark "$sn"; done < "$sfn"; [ -n "$fnames" ] || mark stack-run; }
      rm -f "$sfn"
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
# --baseline-ref: re-run only the failed checks at REF; excused only when every one of them fails there too (never for --require-checks)
if [ -n "$baseref" ] && [ "$fail" != 0 ] && [ "$reqfail" = 0 ] && [ -z "$only" ]; then
  bl=""; bw=""; bwt=""; blok=0
  if ! git rev-parse --git-dir >/dev/null 2>&1; then echo "factory-check: --baseline-ref needs a git repository; failing as usual" >&2
  elif ! rev=$(git rev-parse --verify --quiet "$baseref^{commit}"); then echo "factory-check: --baseline-ref: cannot resolve $baseref; failing as usual" >&2
  else
    bw=$(mktemp -d "${TMPDIR:-/tmp}/factory-baseline.XXXXXX") && bwt="$bw/tree" && bl="$bw/names"
    if [ -n "$bw" ] && git worktree add --detach -q "$bwt" "$rev" >/dev/null 2>&1; then
      # untracked dependency dirs (not part of REF) are linked so a missing node_modules cannot make a check fail at REF for the wrong reason
      for dd in node_modules .venv venv; do [ -d "$PWD/$dd" ] && [ ! -e "$bwt/$dd" ] && ln -s "$PWD/$dd" "$bwt/$dd"; done
      subp=$(git rev-parse --show-prefix); bargs=""; case "$mode" in staged) bargs="--staged";; changed) bargs="--changed ${base:-}";; *) bargs="--all";; esac
      [ "$quick" = 1 ] && bargs="$bargs --quick"
      [ -n "$maxallow" ] && bargs="$bargs --max-allow $maxallow"
      echo "== baseline: re-running the failed check(s) [$(printf '%s' "$fnames" | sed 's/,/, /g')] at $baseref ($(printf '%s' "$rev" | cut -c1-12))" >&2
      # shellcheck disable=SC2086
      (cd "$bwt/${subp:-.}" && bash "$here/factory-check.sh" $bargs --only "$fnames" --failed-names-file "$bl") >/dev/null 2>"$bw/err"; brc=$?
      if [ -f "$bl" ]; then
        blok=1
        # every currently failed check must also be in the baseline's failed set
        for nmf in $(printf '%s' "$fnames" | tr ',' ' '); do grep -qxF -- "$nmf" "$bl" || blok=0; done
      fi
      [ "$blok" = 1 ] || { echo "factory-check: baseline run at $baseref did not reproduce the failure (exit $brc); failing as usual" >&2; head -n 5 "$bw/err" >&2; }
    else echo "factory-check: --baseline-ref: could not create a worktree for $baseref; failing as usual" >&2; fi
    [ -z "$bwt" ] || git worktree remove --force "$bwt" >/dev/null 2>&1
    git worktree prune >/dev/null 2>&1
    [ -z "$bw" ] || rm -rf "$bw"
  fi
  if [ "$blok" = 1 ]; then
    echo "factory-check: WARNING PRE-EXISTING at $baseref: these checks already fail there, so this run is not failed for them: $(printf '%s' "$fnames" | sed 's/,/, /g')" >&2
    echo "factory-check: WARNING the baseline does not hide these failures; fix them separately. Exiting 0 only because of --baseline-ref." >&2
    exit 0
  fi
fi
if [ "$fail" != 0 ] || [ "$reqfail" != 0 ]; then
  echo "factory-check: FAILED: $(printf '%s' "$fnames" | sed 's/,/, /g')" >&2
  # the generic hint only when a check found a problem; a --require-checks "nothing ran" failure gets its own
  [ "$fail" != 0 ] && echo "factory-check: in plain words: at least one check above found a problem (look for FAIL or the tool's error lines); fix it, or ask your AI agent to fix it, then run this again." >&2
  [ "$reqfail" != 0 ] && echo "factory-check: in plain words: --require-checks needs at least one real check to run, and none (or no stack check) did. Install scripts/factory-stack.sh, add checks with bash scripts/factory-stack.sh --init, or run without --require-checks if this repo has nothing to check." >&2
  fail=1
fi
exit "$fail"
