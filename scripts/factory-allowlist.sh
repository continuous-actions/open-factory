#!/usr/bin/env bash
# Exact allow-list commands for unattended agents, built from `scripts/factory-stack.sh --list` output.
# Usage: bash scripts/factory-allowlist.sh [--cargo] < LIST     (LIST: stack<TAB>name<TAB>command lines)
#   --cargo   also print the four exact cargo commands (the ones scripts/factory-check.sh runs)
# Prints one EXACT command per line (deduplicated, no `*`, no `cd`, no `&&`, no shell metacharacters) and exits 0.
# Used by scripts/factory-run.sh (and meant for .github/workflows/factory.yml), which wrap each line as Bash(<command>).
# Entries are chosen from the fixed table below by check NAME; the listed command is only compared with the built-in
# form so an overridden check (.factory/stack.conf) drops out. Command text from the list is never copied or run.
# Bash 3.2 compatible. See docs/stacks.md ("Allow list for unattended runs").
#
# THE TABLE (the only copy; factory-run.sh calls this script). DIR is the sub-project directory from a
# `name:DIR` check; it must be relative, without `..`, not start with `-` or `/`, and use only A-Za-z0-9._/- (else the
# row is skipped with a note on stderr). A sub-project row must be listed as `cd DIR && <root form>`.
#
#   check name           listed (root) form                 root command                  sub-project command
#   node-<s>             <pm> run <s>   (pm npm|pnpm|yarn|bun) <pm> run <s>               npm --prefix DIR run <s> | pnpm --dir DIR run <s>
#                        (s: lint typecheck test format:check)                             yarn --cwd DIR run <s> | bun --cwd DIR run <s>
#   python-ruff          ruff check .[ flags]               ruff check .                  ruff check DIR
#                        uv run --frozen ruff check .[ flags]  uv run --frozen ruff check .  uv run --frozen --directory DIR ruff check .
#   python-mypy          mypy .[ flags] / mypy[ flags] (config sets `files`) / uv run --frozen mypy[ .]   mypy . and mypy (both)   mypy DIR / uv run --frozen --directory DIR mypy . and mypy
#   python-pytest        pytest[ flags] / uv run --frozen pytest  same, without flags        pytest DIR / uv run --frozen --directory DIR pytest
#   (uv: --frozen never resolves or rewrites uv.lock; uv run still creates .venv and installs the locked packages and the project)
#   go-fmt               bash .../factory-stack.sh --gofmt-check (or the older inline gofmt -l snippet)
#                                                           gofmt -l .                    gofmt -l DIR
#   go-vet               go vet ./...                       go vet ./...                  go -C DIR vet ./...
#   go-test              go test ./...                      go test ./...                 go -C DIR test ./...
#   java-maven           mvn -q verify                      mvn -q verify, mvn -q compile mvn -q -f DIR/pom.xml verify, ... compile
#   java-maven-compile   mvn -q compile                     mvn -q compile                mvn -q -f DIR/pom.xml compile
#   java-gradle          ./gradlew check                    ./gradlew check, ./gradlew -q compileJava
#                                                           sub-project: DIR/gradlew -p DIR check, DIR/gradlew -p DIR -q compileJava
#                        ../(..)/gradlew check (root wrapper, sub-project only): ./gradlew -p DIR check, ./gradlew -p DIR -q compileJava
#                        gradle check                       gradle check, gradle -q compileJava
#                                                           sub-project: gradle -p DIR check, gradle -p DIR -q compileJava
#   java-gradle-compile  same three wrapper forms with `-q compileJava` in place of `check`: only the compile command
#   --cargo              cargo fmt --all -- --check | cargo clippy --workspace --all-targets -- -D warnings |
#                        cargo test --workspace | cargo check --workspace
# Any other name (custom checks, overrides, unknown stacks) is skipped and counted in one stderr note.
set -u
cargo=0
while [ $# -gt 0 ]; do
  case "$1" in
    --cargo) cargo=1;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *) echo "factory-allowlist: unknown option: $1" >&2; exit 2;;
  esac; shift
done

OUT=()
emit() { local e; for e in ${OUT[@]+"${OUT[@]}"}; do [ "$e" = "$1" ] && return 0; done; OUT[${#OUT[@]}]=$1; }

# the inline go-fmt body that older factory-stack.sh copies list (still accepted)
GOFMT='l=$(mktemp) || exit 1; f=$(mktemp) || exit 1; trap "rm -f $l $f" EXIT; if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then git ls-files -z --cached --others --exclude-standard -- "*.go" > "$l" || exit 1; else find . \( -name .factory -o -name .git -o -name vendor \) -prune -o -type f -name "*.go" -print0 > "$l" || exit 1; fi; : > "$f"; while IFS= read -r -d "" p; do case "$p" in .factory/*|./.factory/*) continue;; esac; if [ -f "$p" ]; then printf "%s\0" "$p" >> "$f"; fi; done < "$l"; out=""; if [ -s "$f" ]; then out=$(xargs -0 gofmt -l -- < "$f") || exit 1; fi; [ -z "$out" ] || { printf "%s\n" "$out"; echo "gofmt: files above are not formatted" >&2; exit 1; }'
# the go-fmt form factory-stack.sh lists since the body moved behind a flag:
# bash <printf %q of an absolute or relative path ending in /factory-stack.sh> --gofmt-check
gofmt_ref() {
  local p
  case "$1" in "bash "*" --gofmt-check") p=${1#bash }; p=${p% --gofmt-check};; *) return 1;; esac
  case "$p" in factory-stack.sh|*/factory-stack.sh) ;; *) return 1;; esac
  # a %q-quoted path: plain path characters, plus backslash escapes for spaces and the like; no quotes, ;, &, |, $, ` or newlines
  case "$p" in *[!A-Za-z0-9._/\\\ +@%,=~-]*) return 1;; esac
  # one word: every space must be %q-escaped (no `bash -c x/...` or `bash evil.sh x/...`), and no leading option
  case "$p" in -*|\ *|*[!\\]\ *) return 1;; esac
  return 0
}

okdir() {
  case "$1" in ''|/*|-*|*..*|*[!A-Za-z0-9._/-]*) return 1;; esac
  return 0
}
updir() { # DIR -> ../ per path component, then gradlew (the root wrapper as seen from DIR)
  local r="" x=$1
  while :; do r="../$r"; case "$x" in */*) x=${x#*/};; *) break;; esac; done
  printf '%sgradlew' "$r"
}

# map BASE INNER [DIR]: emit the exact command(s) for one check; return 1 when the row has no exact form
map() {
  local b=$1 c=$2 d=${3:-} s pm
  case "$b" in
    node-lint|node-typecheck|node-test|node-format-check)
      s=${b#node-}; [ "$s" != format-check ] || s=format:check
      for pm in npm pnpm yarn bun; do
        [ "$c" = "$pm run $s" ] || continue
        if [ -z "$d" ]; then emit "$pm run $s"; return 0; fi
        case "$pm" in
          npm) emit "npm --prefix $d run $s";; pnpm) emit "pnpm --dir $d run $s";;
          yarn) emit "yarn --cwd $d run $s";; bun) emit "bun --cwd $d run $s";;
        esac; return 0
      done;;
    python-ruff)
      case "$c" in
        "ruff check ."|"ruff check . "*) if [ -z "$d" ]; then emit "ruff check ."; else emit "ruff check $d"; fi; return 0;;
        "uv run --frozen ruff check ."|"uv run --frozen ruff check . "*) if [ -z "$d" ]; then emit "uv run --frozen ruff check ."; else emit "uv run --frozen --directory $d ruff check ."; fi; return 0;;
      esac;;
    python-mypy)
      # `mypy .` and plain `mypy` (the form used when the mypy config sets `files`) are both allowed, whichever one was listed
      case "$c" in
        "mypy ."|"mypy . "*|"mypy"|"mypy --"*) if [ -z "$d" ]; then emit "mypy ."; emit "mypy"; else emit "mypy $d"; fi; return 0;;
        "uv run --frozen mypy ."|"uv run --frozen mypy . "*|"uv run --frozen mypy"|"uv run --frozen mypy --"*) if [ -z "$d" ]; then emit "uv run --frozen mypy ."; emit "uv run --frozen mypy"; else emit "uv run --frozen --directory $d mypy ."; emit "uv run --frozen --directory $d mypy"; fi; return 0;;
      esac;;
    python-pytest)
      case "$c" in
        "pytest"|"pytest "*) if [ -z "$d" ]; then emit "pytest"; else emit "pytest $d"; fi; return 0;;
        "uv run --frozen pytest"|"uv run --frozen pytest "*) if [ -z "$d" ]; then emit "uv run --frozen pytest"; else emit "uv run --frozen --directory $d pytest"; fi; return 0;;
      esac;;
    docs-links) if [ "$c" = "bash scripts/factory-docs.sh" ] && [ -z "$d" ]; then emit "bash scripts/factory-docs.sh"; return 0; fi;;
    go-fmt) if [ "$c" = "$GOFMT" ] || gofmt_ref "$c"; then if [ -z "$d" ]; then emit "gofmt -l ."; else emit "gofmt -l $d"; fi; return 0; fi;;
    go-vet) if [ "$c" = "go vet ./..." ]; then if [ -z "$d" ]; then emit "go vet ./..."; else emit "go -C $d vet ./..."; fi; return 0; fi;;
    go-test) if [ "$c" = "go test ./..." ]; then if [ -z "$d" ]; then emit "go test ./..."; else emit "go -C $d test ./..."; fi; return 0; fi;;
    java-maven|java-maven-compile)
      local goal=verify; [ "$b" = java-maven ] || goal=compile
      if [ "$c" = "mvn -q $goal" ]; then
        if [ -z "$d" ]; then emit "mvn -q $goal"; [ "$goal" = compile ] || emit "mvn -q compile"
        else emit "mvn -q -f $d/pom.xml $goal"; [ "$goal" = compile ] || emit "mvn -q -f $d/pom.xml compile"; fi
        return 0
      fi;;
    java-gradle|java-gradle-compile)
      local task=check w p=""; [ "$b" = java-gradle ] || task="-q compileJava"
      case "$c" in
        "./gradlew $task") w=./gradlew; [ -z "$d" ] || { w="$d/gradlew"; p="-p $d "; };;
        "gradle $task") w=gradle; [ -z "$d" ] || p="-p $d ";;
        *) if [ -n "$d" ] && [ "$c" = "$(updir "$d") $task" ]; then w=./gradlew; p="-p $d "; else return 1; fi;;
      esac
      emit "$w $p$task"; [ "$task" != check ] || emit "$w $p-q compileJava"
      return 0;;
  esac
  return 1
}

skipped=0; baddir=0
TAB=$(printf '\t')
while IFS="$TAB" read -r _st nm cmd || [ -n "${nm:-}" ]; do
  [ -n "${nm:-}" ] && [ -n "${cmd:-}" ] || continue
  case "$nm" in
    *:*)
      base=${nm%%:*}; dir=${nm#*:}
      if ! okdir "$dir"; then
        baddir=$((baddir + 1)); echo "factory-allowlist: skipped $base: directory name not allowed in an exact command: $(printf '%q' "$dir")" >&2; continue
      fi
      case "$cmd" in "cd $dir && "*) inner=${cmd#"cd $dir && "};; *) skipped=$((skipped + 1)); continue;; esac
      map "$base" "$inner" "$dir" || skipped=$((skipped + 1));;
    *) map "$nm" "$cmd" || skipped=$((skipped + 1));;
  esac
  nm=""; cmd=""
done
[ "$skipped" = 0 ] || echo "factory-allowlist: $skipped check(s) have no exact allow-list form (custom or overridden in stack.conf, or unknown); pass them explicitly if an unattended run needs them" >&2

if [ "$cargo" = 1 ]; then
  for c in 'cargo fmt --all -- --check' 'cargo clippy --workspace --all-targets -- -D warnings' 'cargo test --workspace' 'cargo check --workspace'; do emit "$c"; done
fi
for e in ${OUT[@]+"${OUT[@]}"}; do
  # defence in depth: every line is a plain command from the table above
  case "$e" in *[!A-Za-z0-9._/:\ -]*|'') echo "factory-allowlist: internal error: unexpected character in $(printf '%q' "$e")" >&2; continue;; esac
  printf '%s\n' "$e"
done
exit 0
