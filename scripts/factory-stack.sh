#!/usr/bin/env bash
# Stack detection for the Open Factory gate: finds the non-Rust (and Rust) stacks in the current directory and lists or runs their checks.
# Usage: scripts/factory-stack.sh --list|--run [--no-rust] [--quick] [--require-complete] [--full-output] [--config PATH] [--no-root] | --init
#   --init      write a commented .factory/stack.conf template if none exists (never overwrites)
#   --list      print one line per check: stack<TAB>name<TAB>command
#   --run       run every check; a missing tool or a failing command is a FAIL (exit 1), never a silent skip
#   --no-rust   leave out the Rust row (factory-check.sh runs cargo itself)
#   --quick     leave out slow checks (tests, mvn verify, gradle check); Java compile checks run in their place only when opted in
#               (java-quick=1 in the config, or OPEN_FACTORY_JAVA_QUICK=1): they run the project's build code, with network
#   --require-complete  exit 3 when detection was incomplete (projects over the cap, skipped directories or symlinked manifests)
#   --full-output  with --run: print a failing check's whole output (default: first 10 + last 15 lines and a saved log; in CI the full log in a group, nothing saved)
#   --no-root   stay in the current directory (the project root) instead of jumping to the git toplevel (the Stop hook and the installer pass it)
#   --only A,B  with --list/--run: only the checks with these exact names (used by factory-check.sh --baseline-ref)
#   --failed-file PATH  with --run: append the name of each failing check to PATH, one per line (used by factory-check.sh for its summary)
#   --config PATH  read overrides from PATH instead of .factory/stack.conf (which is then ignored); PATH must be a regular file
#   --print-baseline-excusable  print the comma-separated names from the `baseline-excusable=` line of the config and exit (used by factory-check.sh
#               --baseline-ref on the REF's config); the line opts custom check names in to --baseline-ref excusal, and it is never read from the
#               tree under test. Names containing test, panic, max-allow, require, clippy, vet, typecheck, mypy or compile are rejected (exit 2).
# Detection looks at the root and manifests up to 2 directories deep, at most 12 projects (see docs/stacks.md). `.factory/stack.conf` (`name=command` lines) overrides or extends the
# built-in checks. In CI that file must come from the default branch, never from the PR under test: its commands run through `bash -c`.
set -u
# Resolve the repo root first: run from a subdirectory (or through a relative script path) this would otherwise detect nothing and report a false green.
# The jump happens only when this script itself lives inside the repo (a copy kept elsewhere, such as the Stop hook's reviewed copy or the
# installer's source, serves the directory it was started in) and never with --no-root. A project that carries its own copy of the kit
# (this script's parent directory is the current directory) is its own root.
sdir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P); origpwd=$PWD; noroot=0
# go-fmt body (kept out of the check list so --list stays readable); run as: factory-stack.sh --gofmt-check, in the project directory
gofmt_check() { ( l=$(mktemp) || exit 1; f=$(mktemp) || exit 1; trap "rm -f $l $f" EXIT; if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then git ls-files -z --cached --others --exclude-standard -- "*.go" > "$l" || exit 1; else find . \( -name .factory -o -name .git -o -name vendor \) -prune -o -type f -name "*.go" -print0 > "$l" || exit 1; fi; : > "$f"; while IFS= read -r -d "" p; do case "$p" in .factory/*|./.factory/*) continue;; esac; if [ -f "$p" ]; then printf "%s\0" "$p" >> "$f"; fi; done < "$l"; out=""; if [ -s "$f" ]; then out=$(xargs -0 gofmt -l -- < "$f") || exit 1; fi; [ -z "$out" ] || { printf "%s\n" "$out"; echo "gofmt: files above are not formatted" >&2; exit 1; } ); }
mode=""; only=""; failfile=""; fullout=0; norust=0; quick=0; reqcomplete=0; incomplete=0; conf=.factory/stack.conf; confset=0
while [ $# -gt 0 ]; do
  case "$1" in
    --gofmt-check) gofmt_check; exit $?;;
    --check-rust-tests) mode=rustreg;; --print-baseline-excusable) mode=bexc;; --list) mode=list;; --run) mode=run;; --no-rust) norust=1;; --quick) quick=1;; --init) mode=init;; --require-complete) reqcomplete=1;; --no-root) noroot=1;; --full-output) fullout=1;;
    --only) [ $# -ge 2 ] || { echo "factory-stack: --only needs a comma-separated list of check names" >&2; exit 2; }; only=$2; shift;;
    --failed-file) [ $# -ge 2 ] && [ -n "$2" ] || { echo "factory-stack: --failed-file needs a path" >&2; exit 2; }; failfile=$2; shift;;
    --config) [ $# -ge 2 ] && [ -n "$2" ] || { echo "factory-stack: --config needs a file path" >&2; exit 2; }; conf=$2; confset=1; shift;;
    -h|--help) sed -n 2,20p "$0"; exit 0;;
    *) echo "factory-stack: unknown option: $1" >&2; exit 2;;
  esac; shift
done
[ -n "$mode" ] || { echo "factory-stack: pass --list, --run or --init" >&2; exit 2; }
# baseline-excusable=a,b (reserved stack.conf key): custom check names that factory-check --baseline-ref may excuse like fmt/lint.
# Only formatting/lint-style names qualify: anything that names a test, panic scan, max-allow, require, clippy, vet, type or compile check is rejected.
bexc_validate() { # CONF LINENO VALUE -> prints the names, comma-separated; exit 2 on a bad one
  local v=$3 nme low out="" bx_ok
  [ -n "$v" ] || { echo "factory-stack: $1:$2: baseline-excusable needs a comma-separated list of check names" >&2; exit 2; }
  local -a nmes=()
  IFS=, read -r -a nmes <<< "$v"   # split on commas without globbing (a name like * must not expand to files)
  for nme in ${nmes[@]+"${nmes[@]}"}; do
    nme="${nme#"${nme%%[![:space:]]*}"}"; nme="${nme%"${nme##*[![:space:]]}"}"
    case "$nme" in ''|-*|*[!A-Za-z0-9_.:/@+-]*) echo "factory-stack: $1:$2: baseline-excusable: bad check name '$nme' (use the name: letters, digits and _ . : / @ + -)" >&2; exit 2;; esac
    low=$(printf '%s' "$nme" | tr 'A-Z' 'a-z')
    # allowlist on name SHAPE: must look like a formatter/linter AND carry no test/type/compile/panic-style word; built-in non-formatter names and
    # factory-check's own mark names are rejected outright (sub-project suffix after the first ':' ignored for that exact match)
    bx_ok=0
    case "$low" in *fmt*|*format*|*lint*|*style*|*prettier*|*eslint*|*ruff*) bx_ok=1;; esac
    case "$low" in *test*|*panic*|*max-allow*|*require*|*clippy*|*vet*|*typecheck*|*mypy*|*compile*) bx_ok=0;; esac
    case "${low%%:*}" in
      node-typecheck|node-test|python-mypy|python-pytest|go-vet|go-test|java-maven|java-maven-compile|java-gradle|java-gradle-compile|rust-clippy|rust-test|rust-test-registration|docs-links|\
      stack-config|stack-run|stack-detection|rust-config|cargo-missing|node-jq-missing|node-package-json|tool-missing|require-checks|max-allow|project-memory|plans|panic-scan|cargo-fmt|cargo-clippy|cargo-test) bx_ok=0;; esac
    if [ "$bx_ok" != 1 ]; then
      echo "factory-stack: $1:$2: baseline-excusable: '$nme' can never be excused (only names that contain fmt, format, lint, style, prettier, eslint or ruff qualify, and never one that contains test, panic, max-allow, require, clippy, vet, typecheck, mypy or compile, or is a built-in non-formatter check)" >&2; exit 2
    fi
    out="$out${out:+,}$nme"
  done
  printf '%s' "$out"; }
if [ "$mode" = bexc ]; then
  [ -f "$conf" ] || exit 0
  bl_ln=0; bl_res=""
  while IFS= read -r bl_line || [ -n "$bl_line" ]; do
    bl_ln=$((bl_ln+1)); bl_line="${bl_line%$'\r'}"; bl_line="${bl_line#"${bl_line%%[![:space:]]*}"}"
    case "$bl_line" in baseline-excusable[[:space:]=]*) ;; *) continue;; esac
    case "$bl_line" in *=*) ;; *) continue;; esac
    bl_k="${bl_line%%=*}"; bl_k="${bl_k%"${bl_k##*[![:space:]]}"}"; [ "$bl_k" = baseline-excusable ] || continue
    bl_v="${bl_line#*=}"; bl_v="${bl_v#"${bl_v%%[![:space:]]*}"}"; bl_v="${bl_v%"${bl_v##*[![:space:]]}"}"
    bl_res="$bl_res${bl_res:+,}$(bexc_validate "$conf" "$bl_ln" "$bl_v")" || exit 2
  done < "$conf"
  printf '%s\n' "$bl_res"; exit 0
fi
if [ "$noroot" = 0 ] && [ "$(cd "$sdir/.." && pwd -P)" != "$(pwd -P)" ] && gtop=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$gtop" ] && gtop=$(cd "$gtop" 2>/dev/null && pwd -P) && [ -n "$gtop" ] && [ "$gtop" != "$(pwd -P)" ] && case "$sdir/" in "$gtop"/*) true;; *) false;; esac; then
  # a relative --config path was given from the original directory
  if [ "$confset" = 1 ]; then case "$conf" in /*) ;; *) conf="$origpwd/$conf";; esac; fi
  cd "$gtop" || { echo "factory-stack: cannot enter the repo root $gtop" >&2; exit 2; }
  echo "factory-stack: running from the repo root $gtop" >&2
fi
if [ "$confset" = 1 ]; then
  [ "$mode" != init ] || { echo "factory-stack: --config cannot be used with --init" >&2; exit 2; }
  [ -f "$conf" ] && [ -r "$conf" ] || { echo "factory-stack: --config $(printf '%q' "$conf"): not a readable regular file" >&2; exit 2; }
fi
if [ "$mode" = init ]; then
  if [ -L .factory ] || [ -L .factory/stack.conf ]; then echo "factory-stack: refusing --init: .factory or .factory/stack.conf is a symlink" >&2; exit 1; fi
  [ -e .factory/stack.conf ] && { echo "factory-stack: .factory/stack.conf already exists; left untouched"; exit 0; }
  mkdir -p .factory || exit 1
  # noclobber: never follow or overwrite a file that appears between the check and the write
  set -C
  cat > .factory/stack.conf <<'CONF'
# Open Factory checks for this project: one `name=command` per line, run from the project root through bash.
# A name such as go-test replaces the built-in check; a new name adds one. Remove the leading # to enable.
# In CI this file must come from the default branch, not from the pull request under test.
#
# web-lint=cd web && npm run lint
# api-test=cd services/api && pytest -q
# license=./scripts/check-licenses.sh --strict
#
# Go (staticcheck and govulncheck run by default only when the binary is on PATH; the others are opt-in):
# go-staticcheck=staticcheck ./...
# go-govulncheck=govulncheck ./...
# go-gosec=gosec -quiet ./...
# go-test=go test -race ./...    # slow and needs cgo; replaces the default go test
#
# Rust: clippy runs with --all-targets by default, which breaks crates with nightly-only benches or examples. Opt out of them:
# rust-clippy=cargo clippy --lib --tests -- -D warnings
CONF
  [ $? -eq 0 ] || { echo "factory-stack: could not create .factory/stack.conf" >&2; exit 1; }
  echo "factory-stack: wrote .factory/stack.conf (all lines commented out; edit it to add checks)"; exit 0
fi

# autotests = false in the [package] table of Cargo.toml: tests/*.rs are then compiled only when a [[test]] target names them
rust_autotests_off() { [ -f Cargo.toml ] && [ ! -L Cargo.toml ] && awk '/^\[/ { p = ($0 ~ /^\[package\][[:space:]]*(#.*)?$/) } p && /^[[:space:]]*autotests[[:space:]]*=[[:space:]]*false/ { f = 1 } END { exit !f }' Cargo.toml; }
# --check-rust-tests: list top-level tests/*.rs and tests/*/main.rs that no [[test]] target covers and fail. A [[test]] with a path covers that
# file; one without a path covers tests/NAME.rs or tests/NAME/main.rs. Files a covered target pulls in with `mod x;` or #[path = "..."] (resolved
# from the target's directory, as for a crate root) are covered too (helper modules such as tests/util.rs).
rust_test_registration() {
  rust_autotests_off || { echo "factory-stack: autotests is not false in Cargo.toml; nothing to check"; return 0; }
  local reg f miss="" cov="" work="" roots="" w dir m p k cand
  reg=$(awk '
    function flush() { if (t) { if (path != "") print "P\t" path; else if (name != "") print "N\t" name } path = ""; name = "" }
    function val(   v) { v = $0; sub(/^[^=]*=[[:space:]]*/, "", v); sub(/[[:space:]]*#.*$/, "", v); gsub(/["\047 \t\r]/, "", v); return v }
    /^\[/ { flush(); t = ($0 ~ /^\[\[test\]\][[:space:]]*(#.*)?$/); next }
    t && /^[[:space:]]*path[[:space:]]*=/ { path = val() }
    t && /^[[:space:]]*name[[:space:]]*=/ { name = val() }
    END { flush() }' Cargo.toml)
  while IFS=$'\t' read -r k p; do
    [ -n "$p" ] || continue
    p=${p#./}
    if [ "$k" = P ]; then cand="$p"; else cand="tests/$p.rs
tests/$p/main.rs"; fi
    while IFS= read -r f; do case "$f" in /*|..|../*|*/..|*/../*) continue;; esac; [ -f "$f" ] && [ ! -L "$f" ] && { work="$work$f"$'\n'; roots="$roots|$f"; }; done <<EOF3
$cand
EOF3
  done <<EOF4
$reg
EOF4
  local guard=0
  # queue a candidate module file: no absolute or `..` paths (never leave the crate), only regular files, no duplicates
  rust_queue() {
    case "$1" in /*|..|../*|*/..|*/../*) return 0;; esac
    [ -f "$1" ] && [ ! -L "$1" ] || return 0
    case "$cov"$'\n'"$work" in *$'\n'"$1"$'\n'*) return 0;; esac
    work="$work$1"$'\n'
  }
  while [ -n "$work" ] && [ "$guard" -lt 5000 ]; do
    guard=$((guard+1))
    w=${work%%$'\n'*}; work=${work#*$'\n'}
    case "$cov" in *$'\n'"$w"$'\n'*) continue;; esac
    cov="$cov"$'\n'"$w"$'\n'
    # a target (crate root) or mod.rs resolves `mod x;` beside itself; any other module file inside a directory named after it
    case "|$roots|" in *"|$w|"*) dir=${w%/*};; *) case "$w" in */mod.rs) dir=${w%/*};; *) dir=${w%.rs};; esac;; esac
    while IFS= read -r m; do
      [ -n "$m" ] || continue
      for cand in "$dir/$m.rs" "$dir/$m/mod.rs"; do rust_queue "$cand"; done
    done <<EOF5
$(grep -hoE '^[[:space:]]*(pub(\([a-z]+\))?[[:space:]]+)?mod[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*;' "$w" 2>/dev/null | sed -E 's/^[[:space:]]*(pub(\([a-z]+\))?[[:space:]]+)?mod[[:space:]]+//; s/[[:space:]]*;$//')
EOF5
    while IFS= read -r m; do
      [ -n "$m" ] || continue
      cand="${w%/*}/$m"; cand=${cand#./}
      rust_queue "$cand"
    done <<EOF6
$(grep -hoE '#\[path[[:space:]]*=[[:space:]]*"[^"]+"\]' "$w" 2>/dev/null | sed -E 's/^#\[path[[:space:]]*=[[:space:]]*"//; s/"\]$//')
EOF6
  done
  for f in tests/*.rs tests/*/main.rs; do
    [ -f "$f" ] || continue
    case "$cov" in *$'\n'"$f"$'\n'*) continue;; esac
    miss="$miss $f"
  done
  if [ -n "$miss" ]; then
    echo "FAIL: autotests = false, so these test files are never compiled or run (no [[test]] target names or includes them):$miss" >&2
    echo "      add a [[test]] entry (name = ..., path = ...) for each, remove autotests = false, or opt out with rust-test-registration=true in .factory/stack.conf." >&2
    return 1
  fi
  return 0
}

if [ "$mode" = rustreg ]; then rust_test_registration; exit $?; fi
st=(); nm=(); cm=(); sl=(); dr=(); rw=(); ov=()
cur=.
add() { st+=("$1"); nm+=("$2"); cm+=("$3"); sl+=("${4:-0}"); dr+=("$cur"); rw+=("$3"); ov+=(0); }
# Java compile checks under --quick are opt-in: they run agent-editable build code (gradle scripts, maven plugins) with network
javaquick=0; [ "${OPEN_FACTORY_JAVA_QUICK:-}" = 1 ] && javaquick=1
# Python virtualenv preference at --run time: opt-in (python-venv=1 in the config, or OPEN_FACTORY_VENV=1)
pyvenv=0; [ "${OPEN_FACTORY_VENV:-}" = 1 ] && pyvenv=1
clog=""; logdir=""
# CI mode (::group:: output): GITHUB_ACTIONS or CI set to something other than empty, false or 0
ci=0
for cv in "${GITHUB_ACTIONS:-}" "${CI:-}"; do case "$cv" in ''|false|FALSE|False|0) ;; *) ci=1;; esac; done
# Manifests at depth 1-2 (skipping dependency and build dirs). Cargo.toml is not a stack-script project.
# NUL-separated so a newline in a name cannot split it; unsupported names and dirs we skip on purpose are reported, never silent.
start=$PWD; list=""
fdir=$(mktemp -d "${TMPDIR:-/tmp}/factory-stack.XXXXXX" 2>/dev/null) || fdir=""
trap '[ -z "$fdir" ] || rm -rf "$fdir"' EXIT
if [ -z "$fdir" ]; then echo "factory-stack: WARNING no scratch directory (mktemp failed): sub-project detection skipped" >&2; incomplete=1; fi
# find runs to a file so its exit status and errors are seen: an unreadable directory means detection is incomplete, never silently empty
if [ -n "$fdir" ]; then
  find . -maxdepth 3 \( -name node_modules -o -name .git -o -name target -o -name vendor -o -name dist -o -name build \) -prune -o -type f \( -name package.json -o -name pyproject.toml -o -name 'requirements*.txt' -o -name setup.cfg -o -name setup.py -o -name go.mod -o -name pom.xml -o -name build.gradle -o -name build.gradle.kts \) -print0 > "$fdir/found" 2> "$fdir/err"
  frc=$?
  if [ "$frc" -ne 0 ] || [ -s "$fdir/err" ]; then
    echo "factory-stack: WARNING find could not read part of the tree (exit $frc), some projects may not be detected: $(head -n 3 "$fdir/err" | tr '\n' ' ')" >&2; incomplete=1
  fi
fi
foundf=/dev/null; [ -z "$fdir" ] || foundf=$fdir/found
while IFS= read -r -d '' f; do
  pth=${f#./}
  case "$pth" in */*) ;; *) continue;; esac
  d=${pth%/*}
  case "/$d/" in */.venv/*|*/.factory/*) echo "factory-stack: WARNING manifest under a skipped directory, not checked: $(printf '%q' "$pth")" >&2; incomplete=1; continue;; esac
  case "$d" in *[!A-Za-z0-9_./@+-]*) echo "factory-stack: WARNING skipping directory with unsupported characters: $(printf '%q' "$d")" >&2; incomplete=1; continue;; esac
  list="$list$d"$'\n'
done < "$foundf"
dirs=(.)
while IFS= read -r d; do [ -n "$d" ] && dirs+=("$d"); done <<EOF2
$(printf '%s' "$list" | LC_ALL=C sort -u)
EOF2

# upfind TEST: walk from the current directory up to the repo root ($start); print the relative prefix ("" here, "../", ...)
# of the nearest directory where `TEST <dir>` succeeds; non-zero when none does
upfind() {
  local dir=$PWD pre=""
  while :; do
    if "$1" "$dir"; then printf '%s' "$pre"; return 0; fi
    [ "$dir" != "$start" ] || return 1
    case "$dir" in "$start"/*) ;; *) return 1;; esac
    dir=${dir%/*}; pre="../$pre"
  done
}
lockpm() { # DIR -> the package manager its lockfile names, or nothing
  if [ -f "$1/pnpm-lock.yaml" ]; then echo pnpm; elif [ -f "$1/yarn.lock" ]; then echo yarn
  elif [ -f "$1/bun.lockb" ] || [ -f "$1/bun.lock" ]; then echo bun
  elif [ -f "$1/package-lock.json" ] || [ -f "$1/npm-shrinkwrap.json" ]; then echo npm; fi
}
haslock() { [ -n "$(lockpm "$1")" ]; }
fieldpm() { # package.json -> manager from its packageManager field (npm|pnpm|yarn|bun[@version]), or nothing
  local v
  mfok "$1" && command -v jq >/dev/null || return 0
  v=$(jq -r '.packageManager // empty | strings' "$1" 2>/dev/null) || return 0
  case "$v" in npm|npm@*) echo npm;; pnpm|pnpm@*) echo pnpm;; yarn|yarn@*) echo yarn;; bun|bun@*) echo bun;; esac
}
nodepm() { # nearest lockfile up to the repo root, else packageManager (this package.json, then the root one), else npm
  local pre p
  if pre=$(upfind haslock); then lockpm "./$pre"; return 0; fi
  p=$(fieldpm package.json); [ -n "$p" ] || [ "$cur" = . ] || p=$(fieldpm "$start/package.json")
  echo "${p:-npm}"
}
# Python tools are listed by their bare name (the canonical form). With python-venv=1 (stack.conf) or OPEN_FACTORY_VENV=1, --run uses the
# project's own virtualenv tool when one exists (see pyresolve); it is never preferred by default because the repo controls that file.
pyresolve() { # DIR TOOL: the virtualenv tool for a project dir (here, then each parent up to the repo root), absolute path; nothing if none
  local d=$1 t=$2 x v
  while :; do
    for v in .venv venv; do x=$start; [ "$d" = . ] || x="$start/$d"; [ -x "$x/$v/bin/$t" ] && [ -f "$x/$v/bin/$t" ] && { echo "$x/$v/bin/$t"; return; }; done
    case "$d" in .|"") return;; */*) d=${d%/*};; *) d=.;; esac
  done
}
hasuvlock() { [ -f "$1/uv.lock" ]; }
hasgradlew() { [ -x "$1/gradlew" ] && [ -f "$1/gradlew" ]; }

# mypy_files_set: does the mypy config that mypy itself would read set `files`? mypy tries mypy.ini, .mypy.ini, pyproject.toml ([tool.mypy]),
# setup.cfg ([mypy]) in that order and uses the first one that has the section; the others are ignored.
mypy_files_set() {
  local f hdr
  for f in mypy.ini .mypy.ini pyproject.toml setup.cfg; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    case "$f" in pyproject.toml) hdr='^[[]tool[.]mypy[]][[:space:]]*(#.*)?$';; *) hdr='^[[]mypy[]][[:space:]]*(#.*)?$';; esac   # bracket classes, not \[ : awk -v would process the escape (warning on gawk)
    grep -qE "$hdr" "$f" 2>/dev/null || continue
    awk -v h="$hdr" '/^\[/ { p = ($0 ~ h) } p && /^[[:space:]]*files[[:space:]]*=/ { f = 1 } END { exit !f }' "$f"; return
  done
  return 1
}
mfok() { [ -f "$1" ] && [ ! -L "$1" ]; }   # a symlinked manifest is never read (it could point at /dev/zero)
has() { [ ! -L "$1" ] && grep -qE "$2" "$1" 2>/dev/null; }

detect() {
for m in package.json pyproject.toml setup.cfg setup.py go.mod pom.xml build.gradle build.gradle.kts requirements*.txt; do
  if [ -L "$m" ]; then echo "factory-stack: WARNING skipping symlinked manifest $(printf '%q' "$m") in $cur" >&2; incomplete=1; fi
done

# Rust
if [ "$norust" = 0 ] && [ "$cur" = . ] && [ -f Cargo.toml ]; then
  add rust rust-fmt 'cargo fmt --all -- --check'; add rust rust-clippy 'cargo clippy --workspace --all-targets -- -D warnings' 1
  add rust rust-test 'cargo test --workspace' 1
  # the invoking script's own path (not scripts/factory-stack.sh in the project), and --no-root: the check reads the current directory's Cargo.toml
  if rust_autotests_off; then add rust rust-test-registration "bash $(printf '%q' "$sdir/factory-stack.sh") --check-rust-tests --no-root"; fi
fi

# Node / TypeScript: only scripts the package.json actually defines, run through the package manager the lockfile names.
if mfok package.json; then
  pm=$(nodepm)
  if ! command -v jq >/dev/null; then
    add node node-jq-missing 'echo "factory-stack: jq is required to read package.json scripts" >&2; exit 1'
  elif ! jq -e '(.scripts // {}) | type == "object"' package.json >/dev/null 2>&1; then
    add node node-package-json 'echo "factory-stack: package.json is not valid JSON or its scripts field is not an object" >&2; exit 1'
  else
    for s in lint typecheck test format:check; do
      v=$(jq -r --arg s "$s" '(.scripts // {})[$s] // empty | strings' package.json 2>/dev/null) || v=""
      [ -n "$v" ] || continue
      case "$v" in *"no test specified"*) continue;; esac   # npm init's placeholder test script
      slow=0; [ "$s" = test ] && slow=1
      add node "node-${s/:/-}" "$pm run $s" "$slow"
    done
  fi
fi

# Python: only tools that are configured, listed in a requirements file, or (pytest) have tests present (a bare tests/ dir does not count in a repo with a Cargo.toml).
reqs=""
for r in requirements*.txt; do mfok "$r" && reqs="$reqs$r"$'\n'; done
reqs=${reqs%$'\n'}
if mfok pyproject.toml || [ -n "$reqs" ] || mfok setup.cfg || mfok setup.py; then
  # keep the kit's own installed scripts out of the user's linters (exact files only: user code in scripts/ or evals/ is still checked)
  kitruff=" --extend-exclude .factory"; kitmypy=""
  if [ "$cur" = . ]; then
    kitruff=' --extend-exclude scripts/factory-memory.py,scripts/factory-insights.py,scripts/factory-skills.py,scripts/factory-trace-eval.py,scripts/factory-verify.py,.factory'
    kitmypy="--exclude '^scripts/factory-(memory|insights|skills|trace-eval|verify)\\.py\$'"
  fi
  inreq() { [ -n "$reqs" ] && printf '%s\n' "$reqs" | while IFS= read -r r; do grep -qiE "^[[:space:]]*$1([[:space:]]|[<>=!~\[;#]|\$)" "$r" && echo y; done | grep -q y; }
  # uv projects (uv.lock here or in a parent up to the repo root, or [tool.uv] in pyproject.toml) run the tools through `uv run`
  # --frozen: use uv.lock as it is, never resolve or rewrite it (uv run still creates .venv and installs the locked packages and the project)
  uvr=""; if upfind hasuvlock >/dev/null || has pyproject.toml '^\[tool\.uv'; then uvr="uv run --frozen "; fi
  if [ -f ruff.toml ] || [ -f .ruff.toml ] || has pyproject.toml '^\[tool\.ruff' || inreq ruff; then
    # concise output (one line per finding, no source-context gutters) when the plain ruff supports it, so --baseline-ref can parse it
    rfmt=""; if [ -z "$uvr" ] && command -v ruff >/dev/null 2>&1 && ruff check --help 2>/dev/null | grep -q -- '--output-format'; then ruff check --help 2>/dev/null | grep -q concise && rfmt=" --output-format concise"; fi
    add python python-ruff "${uvr}ruff check .$rfmt$kitruff"; fi
  # mypy runs only when the project configures it: a bare `mypy .` fails on ordinary projects (duplicate modules under build/, files found twice)
  if [ -f mypy.ini ] || [ -f .mypy.ini ] || has pyproject.toml '^\[tool\.mypy' || has setup.cfg '^\[mypy'; then
    # when the config sets `files`, plain `mypy` honours it; `mypy .` would check directories the project never checks
    mt="."; if mypy_files_set; then mt=""; fi
    add python python-mypy "${uvr}mypy${mt:+ $mt} --exclude '(^|/)(build|dist|\.venv|venv|node_modules|\.tox|\.factory)(/|\$)'${kitmypy:+ $kitmypy}"
  elif inreq mypy; then
    [ "$mode" != run ] || echo "NOTE: python-mypy skipped in $cur: mypy is listed in requirements but not configured ([tool.mypy], mypy.ini or setup.cfg [mypy]); add a config to enable it." >&2
  fi
  # pytest evidence: its own config, tox running it, listed requirements, or test_*.py / *_test.py files in tests/ or test/ (not in a Cargo.toml repo)
  pytest_tests() { local td; [ ! -f Cargo.toml ] || return 1; for td in tests test; do [ -d "$td" ] && [ ! -L "$td" ] && [ -n "$(find "$td" -maxdepth 3 -type f \( -name 'test_*.py' -o -name '*_test.py' \) -print 2>/dev/null | head -n 1)" ] && return 0; done; return 1; }
  pytest_tox() { mfok tox.ini && awk '/^[[]/ { t = ($0 ~ /^[[]testenv/) } t && /pytest/ { f = 1 } END { exit !f }' tox.ini; }
  if [ -f pytest.ini ] || [ -f conftest.py ] || pytest_tests || pytest_tox || has pyproject.toml '^\[tool\.pytest' || has setup.cfg '^\[tool:pytest' || inreq pytest; then add python python-pytest "${uvr}pytest" 1; fi
fi

# Go
if mfok go.mod; then
  # git-tracked and untracked-but-not-ignored .go files only (never the .factory/ lane worktrees, .git or other tool dirs); outside git a pruned find
  add go go-fmt "bash $(printf '%q' "$sdir/factory-stack.sh") --gofmt-check"
  add go go-vet 'go vet ./...'
  add go go-test 'go test ./...' 1
  # extra analyzers run only when installed (never a failure for being absent); opt in to others in .factory/stack.conf
  for gt in staticcheck govulncheck; do
    if command -v "$gt" >/dev/null 2>&1; then
      gs=0; [ "$gt" = govulncheck ] && gs=1
      add go "go-$gt" "$gt ./..." "$gs"
    elif [ "$mode" = run ]; then echo "NOTE: go-$gt skipped: $gt is not on PATH (install it to enable, or add go-$gt=... to .factory/stack.conf)" >&2; fi
  done
fi

# Java: the full check (slow) and a compile-only check that runs ONLY under --quick and only when opted in (java-quick=1 in the
# config or OPEN_FACTORY_JAVA_QUICK=1; verify/check compile anyway)
if mfok pom.xml; then add java java-maven 'mvn -q verify' 1; add java java-maven-compile 'mvn -q compile' 2; fi
if mfok build.gradle || mfok build.gradle.kts; then
  # the wrapper here, else the repo root's wrapper (multi-project builds keep gradlew at the root), else gradle on PATH
  gw=gradle
  if gpre=$(upfind hasgradlew); then if [ -z "$gpre" ]; then gw=./gradlew; else gw="${gpre}gradlew"; fi; fi
  add java java-gradle "$gw check" 1; add java java-gradle-compile "$gw -q compileJava" 2
fi

}
projects=0; capped=0
for d in "${dirs[@]}"; do
  cur=$d
  b=${#nm[@]}
  if [ "$d" != . ]; then
    if ! cd -- "./$d" 2>/dev/null; then
      cur=.; add stack "stack-dir:$d" "echo \"factory-stack: cannot enter directory $(printf '%q' "$d")\" >&2; exit 1"
      continue
    fi
  fi
  detect
  if [ "$d" != . ]; then
    cd "$start" || exit 1
    [ "${#nm[@]}" -gt "$b" ] || continue
    projects=$((projects+1))
    if [ "$projects" -gt 12 ]; then   # only directories that produce a check count toward the cap
      st=("${st[@]:0:$b}"); nm=("${nm[@]:0:$b}"); cm=("${cm[@]:0:$b}"); sl=("${sl[@]:0:$b}"); dr=("${dr[@]:0:$b}"); rw=("${rw[@]:0:$b}"); ov=("${ov[@]:0:$b}")
      capped=$((capped+1)); continue
    fi
    # rename sub-project checks `name:dir` and show the directory in the command
    case "$d" in -*) q=$(printf '%q' "./$d");; *) q=$(printf '%q' "$d");; esac
    j=$b
    while [ "$j" -lt "${#nm[@]}" ]; do nm[$j]="${nm[$j]}:$d"; cm[$j]="cd $q && ${rw[$j]}"; j=$((j+1)); done
  fi
done
cur=.
if [ "$capped" -gt 0 ]; then
  echo "factory-stack: WARNING more than 12 projects found; $capped not checked (add them to .factory/stack.conf)" >&2; incomplete=1
fi


# Owner overrides: .factory/stack.conf (or --config PATH), `name=command`, `#` comments. A known name replaces that check; a new name adds one.
if [ -f "$conf" ]; then
  ln=0
  while IFS= read -r line || [ -n "$line" ]; do
    ln=$((ln+1)); line="${line%$'\r'}"   # tolerate CRLF files
    line="${line#"${line%%[![:space:]]*}"}"
    case "$line" in ''|'#'*) continue;; esac
    case "$line" in *=*) ;; *) echo "factory-stack: $conf:$ln: expected name=command" >&2; exit 2;; esac
    n="${line%%=*}"; c="${line#*=}"
    n="${n%"${n##*[![:space:]]}"}"; c="${c#"${c%%[![:space:]]*}"}"
    case "$n" in ''|-*|*[!A-Za-z0-9_.:/@+-]*) echo "factory-stack: $conf:$ln: bad check name" >&2; exit 2;; esac
    case "$c" in *$'\t'*) echo "factory-stack: $conf:$ln: tabs are not allowed in a command" >&2; exit 2;; esac
    [ -n "$c" ] || { echo "factory-stack: $conf:$ln: empty command for '$n' (a check cannot be silently disabled)" >&2; exit 2; }
    # reserved option: python-venv=1 lets --run prefer the project's own .venv/venv tools (off by default: the repo controls that file)
    if [ "$n" = python-venv ]; then
      case "$c" in 1|on|true|yes) pyvenv=1;; 0|off|false|no) pyvenv=0;; *) echo "factory-stack: $conf:$ln: python-venv must be 1 or 0" >&2; exit 2;; esac
      continue
    fi
    # reserved option, not a check: baseline-excusable=a,b is read by factory-check --baseline-ref from the base ref's copy; here it is only validated
    if [ "$n" = baseline-excusable ]; then bexc_validate "$conf" "$ln" "$c" >/dev/null || exit 2; continue; fi
    # reserved option, not a check: java-quick=1 (or 0) turns the Java compile checks under --quick on (off is the default)
    if [ "$n" = java-quick ]; then
      case "$c" in 1|on|true|yes) javaquick=1;; 0|off|false|no) javaquick=0;; *) echo "factory-stack: $conf:$ln: java-quick must be 1 or 0" >&2; exit 2;; esac
      continue
    fi
    # --no-rust leaves the Rust rows to the caller (which runs cargo itself) when there is a root Cargo.toml: an override of one must not come back
    # as a custom row. Without a root Cargo.toml (nested crates) nobody else runs them, so the override stays a row. (After validation above.)
    if [ "$norust" = 1 ] && [ -f Cargo.toml ]; then case "$n" in rust-fmt|rust-clippy|rust-test|rust-test-registration) continue;; esac; fi
    i=0; found=-1
    while [ "$i" -lt "${#nm[@]}" ]; do [ "${nm[$i]}" = "$n" ] && found=$i; i=$((i+1)); done
    if [ "$found" -ge 0 ]; then
      # an override of a sub-project check (name:dir) keeps running in that project directory
      rw[$found]=$c; cm[$found]=$c; ov[$found]=1
      if [ "${dr[$found]}" != . ]; then case "${dr[$found]}" in -*) q=$(printf '%q' "./${dr[$found]}");; *) q=$(printf '%q' "${dr[$found]}");; esac; cm[$found]="cd $q && $c"; fi
    else add custom "$n" "$c" 0; fi
  done < "$conf"
fi

# A built-in Java compile check (quick-only) is dropped when its slow sibling in the same directory was overridden
# (java-maven -> java-maven-compile, java-gradle -> java-gradle-compile): the owner replaced how that project builds.
# Built-in compile checks also stay off unless java-quick is on; a compile check the owner overrode is kept.
i=0
while [ "$i" -lt "${#nm[@]}" ]; do
  if [ "${sl[$i]}" = 2 ] && [ "${ov[$i]}" = 0 ]; then
    if [ "$javaquick" = 0 ]; then sl[$i]=9
    else
      n=${nm[$i]}; case "$n" in *:*) sib="${n%%:*}"; sib="${sib%-compile}:${n#*:}";; *) sib=${n%-compile};; esac
      k=0; while [ "$k" -lt "${#nm[@]}" ]; do [ "${nm[$k]}" = "$sib" ] && [ "${ov[$k]}" = 1 ] && sl[$i]=9; k=$((k+1)); done
    fi
  fi
  i=$((i+1))
done

# Markdown-only repo (a knowledge base or docs): nothing else detected (counting rows hidden by --no-rust and stack.conf rows),
# no Cargo.toml, no manifest or source file at any depth (the kit's own files do not count), the kit's docs checker is installed
# and .md files exist
if [ "${#nm[@]}" -eq 0 ] && { [ "$norust" = 0 ] || [ ! -e Cargo.toml ]; } && mfok scripts/factory-docs.sh; then
  skipd='-name .git -o -name node_modules -o -name vendor -o -name target -o -name .venv -o -name dist -o -name build -o -name .claude -o -name .agents -o -name .codex -o -name .cursor -o -name .gemini -o -name .factory -o -name .open-factory -o -name .github'
  kitx=''; for k in factory-memory.py factory-insights.py factory-skills.py factory-trace-eval.py factory-verify.py factory-ui-capture.mjs factory-check.sh pr-guard-paths.sh risk-tier.sh audit-report.sh audit-seal.sh audit-export.sh factory-scan.sh reviewer-trust.sh factory-stack.sh factory-allowlist.sh factory-docs.sh factory-lanes.sh factory-run.sh factory-outcomes.sh safe-merge.sh factory-publish.sh; do kitx="$kitx ! -path ./scripts/$k"; done   # the kit's own files do not count as the repo's source
  # shellcheck disable=SC2086
  if [ -z "$(find . \( $skipd \) -prune -o -type f \( -name Cargo.toml -o -name package.json -o -name 'pyproject.toml' -o -name 'requirements*.txt' -o -name setup.py -o -name setup.cfg -o -name go.mod -o -name pom.xml -o -name 'build.gradle*' -o -name Gemfile -o -name composer.json -o -name '*.csproj' -o -name '*.sln' -o -name Makefile -o -name '*.py' -o -name '*.js' -o -name '*.ts' -o -name '*.go' -o -name '*.rs' -o -name '*.java' -o -name '*.kt' -o -name '*.rb' -o -name '*.cs' -o -name '*.c' -o -name '*.cpp' -o -name '*.php' -o -name '*.swift' -o -name '*.sh' -o -name '*.tf' -o -name '*.tsx' -o -name '*.jsx' -o -name '*.mjs' -o -name '*.scala' -o -name '*.ex' \) $kitx -print 2>/dev/null | head -n 1)" ] \
     && [ -n "$(find . \( $skipd \) -prune -o -type f -name '*.md' \! -name AGENTS.md \! -name CLAUDE.md \! -name GEMINI.md -print 2>/dev/null | head -n 1)" ]; then
    cur=.; add docs docs-links 'bash scripts/factory-docs.sh' 1
  fi
fi

i=0; total=0; failed=0
while [ "$i" -lt "${#nm[@]}" ]; do
  # sl 9: dropped (see above)
  if [ "${sl[$i]}" = 9 ]; then i=$((i+1)); continue; fi
  # sl: 0 always, 1 slow (left out by --quick), 2 quick-only (left out without --quick: the slow check covers it)
  if [ "$quick" = 1 ] && [ "${sl[$i]}" = 1 ]; then i=$((i+1)); continue; fi
  if [ "$quick" = 0 ] && [ "${sl[$i]}" = 2 ]; then i=$((i+1)); continue; fi
  if [ -n "$only" ]; then case ",$only," in *",${nm[$i]},"*) ;; *) i=$((i+1)); continue;; esac; fi
  total=$((total+1))
  if [ "$mode" = list ]; then printf '%s\t%s\t%s\n' "${st[$i]}" "${nm[$i]}" "${cm[$i]}"
  else
    runner=""; runcmd=${rw[$i]}
    if [ "${st[$i]}" = python ]; then
      case "${rw[$i]}" in
        "uv run"*) runner="uv run --frozen";;
        *) tool=${rw[$i]%% *}; vt=""
           # opt-in only: a repo-controlled .venv/bin/<tool> would otherwise run in place of the tool on PATH; owner overrides are left as written
           if [ "$pyvenv" = 1 ] && [ "${ov[$i]}" = 0 ]; then vt=$(pyresolve "${dr[$i]}" "$tool"); fi
           if [ -n "$vt" ]; then runner="virtualenv $vt (python-venv opt-in)"; runcmd="$(printf '%q' "$vt")${rw[$i]#"$tool"}"
           else runner="$tool from PATH ($(command -v "$tool" 2>/dev/null || echo not found))"; fi;;
      esac
    fi
    echo "== ${st[$i]}: ${nm[$i]}${runner:+  [runner: $runner]}" >&2
    # output goes to a log (collision-free name: check index); when no scratch dir exists it streams straight to stderr
    clog=""; [ -z "$fdir" ] || clog="$fdir/check.$i.log"
    if [ -n "$clog" ]; then
      if [ "${dr[$i]}" = . ]; then bash -c "$runcmd" </dev/null >"$clog" 2>&1; rc=$?
      else (cd -- "./${dr[$i]}" && bash -c "$runcmd" </dev/null) >"$clog" 2>&1; rc=$?; fi
    else
      if [ "${dr[$i]}" = . ]; then bash -c "$runcmd" </dev/null >&2 2>&1; rc=$?
      else (cd -- "./${dr[$i]}" && bash -c "$runcmd" </dev/null) >&2 2>&1; rc=$?; fi
    fi
    # pytest exits 5 when it collects no tests: a fresh project has none yet, so that is a note, not a failure
    # only the built-in check, and only when no test file exists (a collection error with tests present stays a failure)
    if [ "$rc" = 5 ] && [ "${st[$i]}" = python ] && [ "${ov[$i]}" = 0 ]; then case "${nm[$i]}" in python-pytest|python-pytest:*)
      if ! find "./${dr[$i]}" \( -name .venv -o -name node_modules -o -name .git \) -prune -o \( -name 'test_*.py' -o -name '*_test.py' \) -print 2>/dev/null | grep -q .; then
        echo "NOTE: ${nm[$i]}: pytest collected no tests (exit 5); not a failure. Add a test to make this check meaningful." >&2; rc=0
      fi;; esac; fi
    if [ "$rc" -eq 0 ]; then
      # a passing check's output is kept to the last lines only, so a long test run does not flood the log
      [ -z "$clog" ] || tail -n 5 "$clog" >&2
    else
      lg=/dev/null; keep=""
      if [ -n "$clog" ]; then
        lg=$clog
        tot=$(wc -l < "$clog" | tr -d ' ')
        if [ "$fullout" = 1 ] || [ "$ci" = 1 ]; then
          # everything is printed, so no extra log is saved (nothing to leak)
          if [ "$fullout" = 1 ]; then cat "$clog" >&2
          else echo "::group::full output of ${nm[$i]}" >&2; cat "$clog" >&2; echo "::endgroup::" >&2; fi
          keep="printed above"
        else
          # persist the full log (the scratch dir is removed on exit); only for a failing check that is shown capped
          if [ -z "$logdir" ]; then logdir=$(mktemp -d "${TMPDIR:-/tmp}/factory-stack-logs.XXXXXX" 2>/dev/null) || logdir=""; fi
          [ -z "$logdir" ] || { lname="$i.${nm[$i]//[\/:]/_}.log"; cp "$clog" "$logdir/$lname" 2>/dev/null && keep="$logdir/$lname"; }
          if [ "$tot" -le 25 ] || [ -z "$keep" ]; then
            cat "$clog" >&2   # short, or no log could be saved: never hide output that cannot be recovered
            [ "$tot" -le 25 ] || echo "factory-stack: could not save a log (mktemp or copy failed); the whole output is shown above (--full-output also prints it all)" >&2
          else
            head -n 10 "$clog" >&2
            echo "... ($((tot-25)) line(s) omitted; full log: $keep) ..." >&2
            tail -n 15 "$clog" >&2
          fi
        fi
      fi
      [ "$rc" = 127 ] && echo "FAIL: ${nm[$i]}: command or tool not found (a missing tool is a failure, not a skip)" >&2 || echo "FAIL: ${nm[$i]} exited $rc" >&2
      case "${nm[$i]}" in
        node-*) if [ "$rc" = 127 ] || grep -qE "Error: Cannot find (module|package)|ERR_MODULE_NOT_FOUND|npm ERR! missing|command not found|(^|[: ])[A-Za-z0-9_.@/-]+: not found\$" "$lg"; then
                  echo "HINT: ${nm[$i]}: the output looks like missing dependencies: run the project's install first (npm install, pnpm install, yarn install or bun install), or run factory-check.sh --bootstrap (root Node project only)." >&2
                else echo "HINT: ${nm[$i]}: the check itself reported the problem shown above; fix it and re-run (full output: ${keep:-not saved})." >&2; fi;;
        python-*) if [ "$rc" = 127 ] || grep -qE "No module named|ModuleNotFoundError|ImportError" "$lg"; then
                    echo "HINT: ${nm[$i]}: ran with ${runner:-the bare tool}; a missing tool or module usually means the wrong interpreter. Create or sync the project environment (for example 'uv sync' or 'python -m venv .venv && .venv/bin/pip install -e .[dev]') and activate it, or set python-venv=1 in .factory/stack.conf (or OPEN_FACTORY_VENV=1) to use a ./.venv or ./venv tool, then re-run." >&2
                  else case "${nm[$i]}" in python-ruff*) echo "HINT: ${nm[$i]}: a new project often fails import sorting (I001) or formatting; try 'ruff check --fix .'." >&2;; *) echo "HINT: ${nm[$i]}: ran with ${runner:-the bare tool}; the problem is in the output above (full output: ${keep:-not saved})." >&2;; esac; fi;;
        *) echo "HINT: ${nm[$i]}: see the output above (full output: ${keep:-not saved})." >&2;;
      esac
      failed=$((failed+1))
      [ -z "$failfile" ] || printf '%s\n' "${nm[$i]}" >> "$failfile"
      # a missing tool (rc 127) is never a pre-existing lint/format failure: factory-check --baseline-ref must not excuse it
      [ -z "$failfile" ] || [ "$rc" != 127 ] || printf '%s\n' tool-missing >> "$failfile"
    fi
    [ -z "$clog" ] || rm -f "$clog"
  fi
  i=$((i+1))
done
[ "$mode" = run ] && [ "$failed" -gt 0 ] && exit 1
[ "$reqcomplete" = 1 ] && [ "$incomplete" = 1 ] && { echo "factory-stack: detection incomplete (see warnings above)" >&2; exit 3; }
exit 0
