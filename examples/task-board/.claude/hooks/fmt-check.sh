#!/usr/bin/env bash
# Stop: when Rust files changed, require `cargo fmt --check` to pass (exit 2 returns stderr to Claude).
# Diff-aware: only formatting hunks on lines changed since HEAD (or in untracked files) block; OPEN_FACTORY_FULL_SCAN=1 checks whole changed files.
# Also runs `cargo test` (scoped to the crates whose files changed) by default.
# OPEN_FACTORY_STOP_CHECKS is a space separated list shared with stack-check.sh: default "test stack"; add clippy ("test stack clippy");
#   a list without "test" skips the tests here; "" or "none" opts out of both hooks' extra checks.
# OPEN_FACTORY_STOP_TIMEOUT (seconds, default 300): a test run that takes longer is reported but never blocks.
command -v jq >/dev/null || { echo "open-factory hook: jq is missing, so the Stop-time fmt check did not run" >&2; exit 0; }
in=$(cat)
# On a retry (stop_hook_active) keep enforcing the cheap, auto-fixable fmt check so Claude cannot
# finish with unformatted code. To bound the loop, a retry only blocks on a real formatting diff
# (not on rustfmt parse/config errors); tests are re-run on a retry (so a fix is verified) but clippy is not,
# and after 3 blocks the hook lets the agent stop.
active=$(printf '%s' "$in" | jq -r '.stop_hook_active // false')
command -v cargo >/dev/null && cargo fmt --version >/dev/null 2>&1 || exit 0
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
[ -f Cargo.toml ] || exit 0
fail() { echo "$1 failed:" >&2; case "$1" in "cargo test") printf '%s\n' "$2" | tail -n 40 >&2;; *) printf '%s\n' "$2" | head -30 >&2;; esac; exit 2; }
top=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
unset GIT_DIFF_OPTS
proj=$PWD
cd "$top" || exit 0   # git paths below are all relative to the repo top
G="git -c core.quotePath=false -c diff.interHunkContext=0"
changed=$({ $G diff --name-only --diff-filter=d HEAD 2>/dev/null; $G ls-files --others --exclude-standard 2>/dev/null; } | grep '\.rs$' | sort -u)
[ -n "$changed" ] || exit 0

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
cd "$proj" || exit 0   # slow checks run from the project dir
checks=${OPEN_FACTORY_STOP_CHECKS-test}
# Cap blocks per session-ish window so an unfixable failure cannot trap the agent: after 3 blocks, allow stopping.
# The counter lives in a directory only this user owns (never a predictable file in a shared /tmp), and its value is
# checked before use, so another local user cannot plant a file that is evaluated or that switches the checks off.
od="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/open-factory-$(id -u 2>/dev/null || echo 0)"
mkdir -m 700 "$od" 2>/dev/null || true
if [ -d "$od" ] && [ ! -L "$od" ] && [ -O "$od" ]; then cnt="$od/stop-$(printf '%s' "$PWD" | cksum | cut -d' ' -f1)"; else cnt=""; fi
n=0; [ -n "$cnt" ] && [ -f "$cnt" ] && [ ! -L "$cnt" ] && n=$(cat "$cnt" 2>/dev/null)
case "$n" in ''|*[!0-9]*) n=0;; esac
# A retry whose block cannot be counted (counter write failed) is let through, so it can never block forever.
# stack-check.sh keeps its own counter: failures that alternate between the two hooks are bounded per hook (3 blocks each).
block() {
  if ! { [ -n "$cnt" ] && [ ! -L "$cnt" ] && { echo $((n + 1)) > "$cnt"; } 2>/dev/null; } && [ "$active" = "true" ]; then
    echo "open-factory hook: $1 failed, but the retry counter could not be written, so the stop is not blocked. Report the failure to the user." >&2; exit 0
  fi
  fail "$1" "$2"; }
# A first stop starts a fresh count, so blocks left over from an interrupted session cannot cut this one short.
[ "$active" = "true" ] || { n=0; [ -n "$cnt" ] && rm -f "$cnt" "$cnt.told"; }
# Packages that own the changed .rs files; fall back to the whole workspace when any file is not in a package.
scope() {
  command -v jq >/dev/null || { echo "--workspace"; return; }
  meta=$(cargo metadata --no-deps --format-version 1 2>/dev/null) || { echo "--workspace"; return; }
  root=$(pwd -P); pk=""; all=0
  for f in $({ git diff --name-only HEAD; git ls-files --others --exclude-standard; } 2>/dev/null | grep '\.rs$' | sort -u); do
    abs="$root/$f"; found=""
    while IFS=$'\t' read -r name dir; do
      case "$abs" in "$dir"/*) found=$name;; esac
    done < <(printf '%s' "$meta" | jq -r '.packages[] | [.name, (.manifest_path | sub("/Cargo.toml$"; ""))] | @tsv' | awk -F'\t' '{print length($2) "\t" $0}' | sort -n | cut -f2-)
    if [ -z "$found" ]; then all=1; else case " $pk " in *" $found "*) ;; *) pk="$pk $found";; esac; fi
  done
  if [ "$all" = 1 ] || [ -z "$pk" ]; then echo "--workspace"; return; fi
  # Add the workspace crates that depend on a changed crate (directly or not), so a breaking change is caught
  # where it lands. Needs the dependency graph; offline so a missing registry cannot stall the hook.
  if full=$(cargo metadata --offline --filter-platform "$(rustc -vV | sed -n 's/^host: //p')" --format-version 1 2>/dev/null); then
    more=$(printf '%s' "$full" | jq -r --arg names "$pk" '
      . as $m | ($m.workspace_members) as $ws
      | ([$m.packages[] | select((.id as $i | $ws | index($i)) and (.name as $n | ($names | split(" ") | index($n)))) | .id]) as $start
      | def grow($s): ([$m.resolve.nodes[] | select(.id as $i | ($ws | index($i)) and ($s | index($i) | not) and (any(.dependencies[]; . as $d | $s | index($d)))) | .id]) as $n
          | if ($n | length) == 0 then $s else grow($s + $n) end;
        grow($start) as $all | [$m.packages[] | select(.id as $i | $all | index($i)) | "\(.name)@\(.version)"] | join(" ")' 2>/dev/null) && [ -n "$more" ] && pk=" $more"
  fi
  for p in $pk; do printf -- '-p %s ' "$p"; done
}
if [ "$checks" = "none" ]; then checks=""; fi
[ -z "$checks" ] && exit 0
if [ "$active" = "true" ] && [ "$n" -ge 3 ]; then [ -n "$cnt" ] && rm -f "$cnt"; exit 0; fi
# No usable counter directory: we cannot count blocks, so a retry is let through rather than risk blocking forever.
if [ -z "$cnt" ] && [ "$active" = "true" ]; then echo "open-factory hook: no writable state directory, so the retry stop is not enforced." >&2; exit 0; fi
for c in $checks; do
  case "$c" in
    clippy) [ "$active" = "true" ] && continue
      out=$(cargo clippy --workspace --all-targets -- -D warnings 2>&1) || block "cargo clippy" "$out";;
    test) tmo=${OPEN_FACTORY_STOP_TIMEOUT:-300}
      sc=$(scope)
      tb=""; for c2 in timeout gtimeout; do command -v "$c2" >/dev/null && "$c2" --version 2>/dev/null | grep -q GNU && { tb=$c2; break; }; done
      # shellcheck disable=SC2086
      if [ -n "$tb" ]; then out=$("$tb" "$tmo" cargo test -q $sc 2>&1); rc=$?; else out=$(cargo test -q $sc 2>&1); rc=$?; fi
      if [ "$rc" = 124 ]; then
        msg="cargo test exceeded ${tmo}s. Run only the tests for what you changed (cargo test -p <crate> <name>) and report the result, or raise OPEN_FACTORY_STOP_TIMEOUT, or set OPEN_FACTORY_STOP_CHECKS=none to stop the hook running tests."
        # Tell the agent once (exit 2 shows stderr); on the retry let it finish so a slow suite cannot trap it.
        # (a marker, not stop_hook_active, decides "once": an earlier fmt or test block makes the next stop a retry too)
        if { [ -n "$cnt" ] && [ -e "$cnt.told" ]; } || { [ -z "$cnt" ] && [ "$active" = "true" ]; }; then echo "open-factory hook: $msg It was not enforced." >&2; else [ -n "$cnt" ] && touch "$cnt.told"; echo "$msg" >&2; exit 2; fi
      elif [ "$rc" != 0 ]; then block "cargo test" "$out"; fi;;
  esac
done
[ -n "$cnt" ] && rm -f "$cnt" "$cnt.told"
exit 0
