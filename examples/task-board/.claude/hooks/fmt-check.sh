#!/usr/bin/env bash
# Stop: when Rust files changed, require `cargo fmt --check` to pass (exit 2 returns stderr to Claude).
# Also runs `cargo test` (scoped to the crates whose files changed) by default.
# OPEN_FACTORY_STOP_CHECKS is a space separated list: default "test"; add clippy ("test clippy"); "" or "none" opts out.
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
{ git diff --name-only HEAD 2>/dev/null; git ls-files --others --exclude-standard 2>/dev/null; } | grep -q '\.rs$' || exit 0
fail() { echo "$1 failed:" >&2; case "$1" in "cargo test") printf '%s\n' "$2" | tail -n 40 >&2;; *) printf '%s\n' "$2" | head -30 >&2;; esac; exit 2; }
out=$(cargo fmt --all -- --check 2>&1) || { [ "$active" = "true" ] && ! printf '%s' "$out" | grep -q "^Diff in" && exit 0; fail "cargo fmt --check (run cargo fmt --all)" "$out"; }
checks=${OPEN_FACTORY_STOP_CHECKS-test}
# Cap blocks per session-ish window so an unfixable failure cannot trap the agent: after 3 blocks, allow stopping.
cnt="${TMPDIR:-/tmp}/open-factory-stop-$(printf '%s' "$PWD" | cksum | cut -d' ' -f1)"
n=$(cat "$cnt" 2>/dev/null || echo 0)
block() { echo $((n + 1)) > "$cnt" 2>/dev/null; fail "$1" "$2"; }
# A first stop starts a fresh count, so blocks left over from an interrupted session cannot cut this one short.
[ "$active" = "true" ] || { n=0; rm -f "$cnt" "$cnt.told"; }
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
if [ "$active" = "true" ] && [ "$n" -ge 3 ]; then rm -f "$cnt"; exit 0; fi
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
        if [ -e "$cnt.told" ]; then echo "open-factory hook: $msg It was not enforced." >&2; else touch "$cnt.told"; echo "$msg" >&2; exit 2; fi
      elif [ "$rc" != 0 ]; then block "cargo test" "$out"; fi;;
  esac
done
rm -f "$cnt" "$cnt.told"
exit 0
