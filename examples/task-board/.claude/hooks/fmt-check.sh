#!/usr/bin/env bash
# Stop: when Rust files changed, require them to be rustfmt-clean (exit 2 returns stderr to Claude).
# Diff-aware: only formatting differences on lines changed since HEAD (or in new files) block, so an
# unformatted brownfield repo never forces unrelated edits. OPEN_FACTORY_FULL_SCAN=1 checks whole changed files.
# Opt in to slower checks: OPEN_FACTORY_STOP_CHECKS="clippy test" (space separated).
command -v jq >/dev/null || { echo "open-factory hook: jq is missing, so the Stop-time fmt check did not run" >&2; exit 0; }
in=$(cat)
# On a retry (stop_hook_active) keep enforcing the cheap, auto-fixable fmt check so Claude cannot
# finish with unformatted code. To bound the loop, a retry only blocks on a real formatting diff
# (not on rustfmt parse/config errors) and skips the slow opt-in checks.
active=$(printf '%s' "$in" | jq -r '.stop_hook_active // false')
command -v cargo >/dev/null && cargo fmt --version >/dev/null 2>&1 || exit 0
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
[ -f Cargo.toml ] || exit 0
top=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
unset GIT_DIFF_OPTS
proj=$PWD
cd "$top" || exit 0   # git paths below are all relative to the repo top
G="git -c core.quotePath=false -c diff.interHunkContext=0"
changed=$({ $G diff --name-only --diff-filter=d HEAD 2>/dev/null; $G ls-files --others --exclude-standard 2>/dev/null; } | grep '\.rs$' | sort -u)
[ -n "$changed" ] || exit 0
fail() { echo "$1 failed:" >&2; printf '%s\n' "$2" | head -30 >&2; exit 2; }

# changed-line spec per file: "<abs path>\tALL" for untracked files / full scan, else "<abs path>\t<start> <len>;..."
spec=""; files=()
while IFS= read -r rel; do
  abs="$top/$rel"; [ -f "$abs" ] || continue
  files+=("$abs")
  if [ "${OPEN_FACTORY_FULL_SCAN:-}" = 1 ] || ! git ls-files --error-unmatch -- "$rel" >/dev/null 2>&1 || ! git rev-parse --verify -q HEAD >/dev/null 2>&1; then
    spec="$spec$abs	ALL
"
  else
    rg=$($G diff -U0 --text --no-textconv --no-color --no-ext-diff HEAD -- "$rel" | sed -n 's/^@@ -[0-9,]* +\([0-9]*\)\(,\([0-9]*\)\)\{0,1\} @@.*/\1:\3/p' | tr '\n' ';')
    spec="$spec$abs	$rg
"
  fi
done <<EOT
$changed
EOT
[ ${#files[@]} -gt 0 ] || exit 0

out=$(cd "$proj" && cargo fmt --all -- --check --color never 2>&1); rc=$?
toplog=$(pwd -P)   # cargo prints canonical paths; map them back to $top
[ "$toplog" != "$top" ] && out=$(printf '%s\n' "$out" | sed "s#^Diff in $toplog/#Diff in $top/#")
if [ "$rc" -ne 0 ]; then
  # keep only hunks whose removed/added lines touch changed lines of a changed file
  export SPEC="$spec"
  hits=$(printf '%s\n' "$out" | awk '
    BEGIN {
      n = split(ENVIRON["SPEC"], sl, "\n")
      for (i = 1; i <= n; i++) {
        if (sl[i] == "") continue
        split(sl[i], kv, "\t"); f = kv[1]
        if (kv[2] == "ALL") { all[f] = 1; continue }
        m = split(kv[2], rg, ";")
        for (j = 1; j <= m; j++) { if (rg[j] == "") continue; split(rg[j], p, ":"); len = (p[2] == "" ? 1 : p[2]); if (len == 0) { chg[f, p[1]] = 1; chg[f, p[1] + 1] = 1 } for (k = 0; k < len; k++) chg[f, p[1] + k] = 1 }
      }
    }
    function flush() { if (hdr != "" && hit) { print hdr; printf "%s", body } hdr = ""; body = ""; hit = 0 }
    /^Diff in / {
      flush()
      line = $0; sub(/^Diff in /, "", line)
      if (match(line, /(:| at line )[0-9]+:?$/)) {
        file = substr(line, 1, RSTART - 1); num = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", num)
      } else { file = line; num = 0 }
      hdr = $0; del = 0; cur = num + 0; hf = file; body = ""; hit = 0; next
    }
    hdr != "" {
      body = body $0 "\n"
      c = substr($0, 1, 1)
      if (c == "-") { del = 1; if (all[hf] || ((hf, cur) in chg)) hit = 1; cur++ }
      else if (c == "+") { if (!del && (all[hf] || ((hf, cur) in chg) || ((hf, cur - 1) in chg))) hit = 1 }
      else { del = 0; cur++ }
      next
    }
    END { flush() }')
  if [ -n "$hits" ]; then
    # a retry only blocks on a real formatting diff, never on stale/other-file noise
    fail "cargo fmt --check, on lines you changed (fix just these hunks; do not reformat unrelated old code)" "$hits"
  fi
  # rustfmt failed without a diff touching changed lines: parse/config error (block once, not on retry)
  if ! printf '%s' "$out" | grep -q '^Diff in '; then
    [ "$active" = "true" ] && exit 0
    fail "rustfmt (could not format changed files)" "$out"
  fi
fi
[ "$active" = "true" ] && exit 0
cd "$proj" || exit 0
for c in ${OPEN_FACTORY_STOP_CHECKS:-}; do
  case "$c" in
    clippy) out=$(cargo clippy --workspace --all-targets -- -D warnings 2>&1) || fail "cargo clippy" "$out";;
    test) out=$(cargo test --workspace 2>&1) || fail "cargo test" "$out";;
  esac
done
exit 0
