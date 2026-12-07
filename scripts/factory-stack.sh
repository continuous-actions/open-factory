#!/usr/bin/env bash
# Stack detection for the Open Factory gate: finds the non-Rust (and Rust) stacks in the current directory and lists or runs their checks.
# Usage: scripts/factory-stack.sh --list|--run [--no-rust] [--quick] | --init
#   --init      write a commented .factory/stack.conf template if none exists (never overwrites)
#   --list      print one line per check: stack<TAB>name<TAB>command
#   --run       run every check; a missing tool or a failing command is a FAIL (exit 1), never a silent skip
#   --no-rust   leave out the Rust row (factory-check.sh runs cargo itself)
#   --quick     leave out slow checks (tests, mvn verify, gradle check)
# Detection looks at the root and manifests up to 2 directories deep, at most 12 projects (see docs/stacks.md). `.factory/stack.conf` (`name=command` lines) overrides or extends the
# built-in checks. In CI that file must come from the default branch, never from the PR under test: its commands run through `bash -c`.
set -u
mode=""; norust=0; quick=0
while [ $# -gt 0 ]; do
  case "$1" in
    --list) mode=list;; --run) mode=run;; --no-rust) norust=1;; --quick) quick=1;; --init) mode=init;;
    -h|--help) sed -n 2,10p "$0"; exit 0;;
    *) echo "factory-stack: unknown option: $1" >&2; exit 2;;
  esac; shift
done
[ -n "$mode" ] || { echo "factory-stack: pass --list, --run or --init" >&2; exit 2; }
if [ "$mode" = init ]; then
  [ -e .factory/stack.conf ] && { echo "factory-stack: .factory/stack.conf already exists; left untouched"; exit 0; }
  mkdir -p .factory || exit 1
  cat > .factory/stack.conf <<'CONF'
# Open Factory checks for this project: one `name=command` per line, run from the project root through bash.
# A name such as go-test replaces the built-in check; a new name adds one. Remove the leading # to enable.
# In CI this file must come from the default branch, not from the pull request under test.
#
# web-lint=cd web && npm run lint
# api-test=cd services/api && pytest -q
# license=./scripts/check-licenses.sh --strict
CONF
  echo "factory-stack: wrote .factory/stack.conf (all lines commented out; edit it to add checks)"; exit 0
fi

st=(); nm=(); cm=(); sl=(); dr=(); rw=()
cur=.
add() { st+=("$1"); nm+=("$2"); cm+=("$3"); sl+=("${4:-0}"); dr+=("$cur"); rw+=("$3"); }
has() { grep -qE "$2" "$1" 2>/dev/null; }
# Manifests at depth 1-2 (skipping dependency, build and kit dirs). Cargo.toml is not a stack-script project.
dirs=(.); capped=0
while IFS= read -r d; do
  [ -n "$d" ] || continue
  case "$d" in *[!A-Za-z0-9_./@+-]*) echo "factory-stack: WARNING skipping directory with unsupported characters: $d" >&2; continue;; esac
  if [ "${#dirs[@]}" -ge 13 ]; then capped=$((capped+1)); continue; fi
  dirs+=("$d")
done <<EOF2
$(find . -maxdepth 3 \( -name node_modules -o -name .git -o -name target -o -name vendor -o -name dist -o -name build -o -name .venv -o -name .factory \) -prune -o -type f \( -name package.json -o -name pyproject.toml -o -name 'requirements*.txt' -o -name setup.cfg -o -name setup.py -o -name go.mod -o -name pom.xml -o -name build.gradle -o -name build.gradle.kts \) -print 2>/dev/null | sed 's#^\./##' | grep / | sed 's#/[^/]*$##' | LC_ALL=C sort -u)
EOF2
[ "$capped" -gt 0 ] && echo "factory-stack: WARNING more than 12 projects found; $capped not checked (add them to .factory/stack.conf)" >&2

detect() {

# Rust
[ "$norust" = 0 ] && [ "$cur" = . ] && [ -f Cargo.toml ] && { add rust rust-fmt 'cargo fmt --all -- --check'; add rust rust-clippy 'cargo clippy --workspace --all-targets -- -D warnings' 1; }

# Node / TypeScript: only scripts the package.json actually defines, run through the package manager the lockfile names.
if [ -f package.json ]; then
  pm=npm
  if [ -f pnpm-lock.yaml ]; then pm=pnpm; elif [ -f yarn.lock ]; then pm=yarn; elif [ -f bun.lockb ] || [ -f bun.lock ]; then pm=bun; fi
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
if [ -f pyproject.toml ] || ls requirements*.txt >/dev/null 2>&1 || [ -f setup.cfg ] || [ -f setup.py ]; then
  # keep the kit's own scripts and state out of the user's linters, without touching their config
  kitruff=""; kitmypy=""; kitpytest=""
  if [ "$cur" = . ]; then
    kitruff='--extend-exclude scripts/factory-memory.py,scripts/factory-insights.py,scripts/factory-skills.py,evals,.factory,.claude,.agents'
    kitmypy="--exclude '(^scripts/factory-(memory|insights|skills)\.py$|^(evals|\.factory|\.claude|\.agents)/)'"
    kitpytest='--ignore=scripts --ignore=evals --ignore=.factory --ignore=.claude --ignore=.agents'
  fi
  reqs=$(ls requirements*.txt 2>/dev/null)
  inreq() { [ -n "$reqs" ] && printf '%s\n' "$reqs" | while IFS= read -r r; do grep -qiE "^[[:space:]]*$1([[:space:]]|[<>=!~\[;#]|\$)" "$r" && echo y; done | grep -q y; }
  if [ -f ruff.toml ] || [ -f .ruff.toml ] || has pyproject.toml '^\[tool\.ruff' || inreq ruff; then add python python-ruff "ruff check .${kitruff:+ $kitruff}"; fi
  if [ -f mypy.ini ] || [ -f .mypy.ini ] || has pyproject.toml '^\[tool\.mypy' || has setup.cfg '^\[mypy' || inreq mypy; then add python python-mypy "mypy .${kitmypy:+ $kitmypy}"; fi
  if [ -f pytest.ini ] || [ -f conftest.py ] || { [ -d tests ] && [ ! -f Cargo.toml ]; } || has pyproject.toml '^\[tool\.pytest' || has setup.cfg '^\[tool:pytest' || inreq pytest; then add python python-pytest "pytest${kitpytest:+ $kitpytest}" 1; fi
fi

# Go
if [ -f go.mod ]; then
  add go go-fmt 'out=$(gofmt -l .) || exit 1; [ -z "$out" ] || { printf "%s\n" "$out"; echo "gofmt: files above are not formatted" >&2; exit 1; }'
  add go go-vet 'go vet ./...'
  add go go-test 'go test ./...' 1
fi

# Java
[ -f pom.xml ] && add java java-maven 'mvn -q verify' 1
if [ -f build.gradle ] || [ -f build.gradle.kts ]; then
  if [ -x ./gradlew ]; then add java java-gradle './gradlew check' 1; else add java java-gradle 'gradle check' 1; fi
fi

}
for d in "${dirs[@]}"; do
  cur=$d
  if [ "$d" != . ]; then cd "$d" || continue; fi
  b=${#nm[@]}
  detect
  if [ "$d" != . ]; then
    cd "$OLDPWD" || exit 1
    # rename sub-project checks `name:dir` and show the directory in the command
    q=$(printf '%q' "$d"); j=$b
    while [ "$j" -lt "${#nm[@]}" ]; do nm[$j]="${nm[$j]}:$d"; cm[$j]="cd $q && ${rw[$j]}"; j=$((j+1)); done
  fi
done
cur=.

# Owner overrides: .factory/stack.conf, `name=command`, `#` comments. A known name replaces that check; a new name adds one.
conf=.factory/stack.conf
if [ -f "$conf" ]; then
  ln=0
  while IFS= read -r line || [ -n "$line" ]; do
    ln=$((ln+1)); line="${line%$'\r'}"   # tolerate CRLF files
    line="${line#"${line%%[![:space:]]*}"}"
    case "$line" in ''|'#'*) continue;; esac
    case "$line" in *=*) ;; *) echo "factory-stack: $conf:$ln: expected name=command" >&2; exit 2;; esac
    n="${line%%=*}"; c="${line#*=}"
    n="${n%"${n##*[![:space:]]}"}"; c="${c#"${c%%[![:space:]]*}"}"
    case "$n" in ''|*[!A-Za-z0-9_.:-]*) echo "factory-stack: $conf:$ln: bad check name" >&2; exit 2;; esac
    case "$c" in *$'\t'*) echo "factory-stack: $conf:$ln: tabs are not allowed in a command" >&2; exit 2;; esac
    [ -n "$c" ] || { echo "factory-stack: $conf:$ln: empty command for '$n' (a check cannot be silently disabled)" >&2; exit 2; }
    i=0; found=-1
    while [ "$i" -lt "${#nm[@]}" ]; do [ "${nm[$i]}" = "$n" ] && found=$i; i=$((i+1)); done
    if [ "$found" -ge 0 ]; then cm[$found]=$c; else add custom "$n" "$c" 0; fi
  done < "$conf"
fi

i=0; total=0; failed=0
while [ "$i" -lt "${#nm[@]}" ]; do
  if [ "$quick" = 1 ] && [ "${sl[$i]}" = 1 ]; then i=$((i+1)); continue; fi
  total=$((total+1))
  if [ "$mode" = list ]; then printf '%s\t%s\t%s\n' "${st[$i]}" "${nm[$i]}" "${cm[$i]}"
  else
    echo "== ${st[$i]}: ${nm[$i]}" >&2
    if [ "${dr[$i]}" = . ]; then bash -c "${cm[$i]}" </dev/null >&2; rc=$?
    else (cd "${dr[$i]}" && bash -c "${rw[$i]}" </dev/null >&2); rc=$?; fi
    if [ "$rc" -ne 0 ]; then
      [ "$rc" = 127 ] && echo "FAIL: ${nm[$i]}: command or tool not found (a missing tool is a failure, not a skip)" >&2 || echo "FAIL: ${nm[$i]} exited $rc" >&2
      failed=$((failed+1))
    fi
  fi
  i=$((i+1))
done
[ "$mode" = run ] && [ "$failed" -gt 0 ] && exit 1
exit 0
