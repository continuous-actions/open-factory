#!/usr/bin/env bash
# PostToolUse (Edit|Write): flag forbidden panics in non-test Rust code.
# Allow a justified invariant with a trailing "// factory:allow-panic" comment.
# Diff-aware: only lines changed since HEAD are flagged (OPEN_FACTORY_FULL_SCAN=1 scans the whole file).
command -v jq >/dev/null || { echo "open-factory hook: jq is required" >&2; exit 1; }
f=$(jq -r '.tool_input.file_path // empty') || exit 0
f=${f//\\//}   # Windows backslashes -> slashes
case "$f" in *.rs) ;; *) exit 0;; esac
[ -f "$f" ] || exit 0
# Collapse "." and ".." segments so /p/tests/../src/lib.rs is not mistaken for a test path.
_o=""; _IFS=$IFS; IFS=/; set -f
for _s in $f; do
  case "$_s" in .) ;; ..) _o=${_o%/*};; "") ;; *) _o="$_o/$_s";; esac
done
set +f; IFS=$_IFS
case "$f" in /*) nf=$_o;; *) nf=${_o#/};; esac   # nf: normalised, for path rules only; awk reads the real $f
# Path relative to the project root; if the file is outside it (symlink, drive letter, casing),
# fall back to the nearest Cargo.toml ancestor, else to the bare file name. Never the full path.
root=${CLAUDE_PROJECT_DIR:-}; root=${root//\\//}; root=${root%/}
lf=$(printf '%s' "$nf" | tr '[:upper:]' '[:lower:]'); lr=$(printf '%s' "$root" | tr '[:upper:]' '[:lower:]')
if [ -n "$root" ] && [ "${lf#"$lr"/}" != "$lf" ]; then
  rel=${nf:$((${#root}+1))}
else
  d=${nf%/*}; rel=${nf##*/}
  while [ -n "$d" ] && [ "$d" != "${d%/*}" ]; do
    if [ -f "$d/Cargo.toml" ]; then rel=${nf:$((${#d}+1))}; break; fi
    d=${d%/*}
  done
fi
case "/$rel" in */tests/*|*/benches/*|*/examples/*|*/tests.rs|*_test.rs|*_tests.rs) exit 0;; esac
# Diff-aware: for a tracked file with a HEAD commit, only lines added or changed since HEAD can be
# flagged, so old unwrap() calls in brownfield code never block. Untracked files, files outside
# git, or OPEN_FACTORY_FULL_SCAN=1 scan every line. A tracked file identical to HEAD has no new lines.
RANGES=ALL; dir=${f%/*}; [ "$dir" = "$f" ] && dir=.; base=${f##*/}
if [ "${OPEN_FACTORY_FULL_SCAN:-}" != 1 ] && command -v git >/dev/null 2>&1 \
   && git -C "$dir" ls-files --error-unmatch -- "$base" >/dev/null 2>&1 \
   && git -C "$dir" rev-parse --verify -q HEAD >/dev/null 2>&1; then
  if d=$(git -C "$dir" diff -U0 --no-color --no-ext-diff HEAD -- "$base" 2>/dev/null); then
    RANGES=$(printf '%s\n' "$d" | sed -n 's/^@@ -[0-9,]* +\([0-9]*\)\(,\([0-9]*\)\)\{0,1\} @@.*/\1 \3/p')
    [ -z "$RANGES" ] && exit 0
  fi
fi
export RANGES
# Tiny Rust lexer: blanks out comments, string/char literals and #[cfg(test)] mod bodies, then
# scans what is left. Production code after a test module is still scanned.
hits=$(awk '
function strip(line,   out, i, n, c, d, h, j, k, ok) {
  out = ""; cmt = ""; n = length(line); i = 1
  while (i <= n) {
    c = substr(line, i, 1); d = substr(line, i + 1, 1)
    if (blk > 0) {
      if (c == "*" && d == "/") { blk--; i += 2 } else if (c == "/" && d == "*") { blk++; i += 2 } else i++
      continue
    }
    if (raw >= 0) {
      if (c == "\"") {
        ok = 1; for (k = 1; k <= raw; k++) if (substr(line, i + k, 1) != "#") { ok = 0; break }
        if (ok) { i += 1 + raw; raw = -1; continue }
      }
      i++; continue
    }
    if (str) {
      if (c == "\\") i += 2; else { if (c == "\"") str = 0; i++ }
      continue
    }
    if (c == "/" && d == "/") { cmt = substr(line, i); break }
    if (c == "/" && d == "*") { blk++; i += 2; continue }
    if (c == "\"") { str = 1; out = out " "; i++; continue }
    if ((c == "r" || (c == "b" && d == "r")) && (i == 1 || substr(line, i - 1, 1) !~ /[A-Za-z0-9_]/)) {
      j = i + (c == "b" ? 2 : 1); h = 0
      while (substr(line, j, 1) == "#") { h++; j++ }
      if (substr(line, j, 1) == "\"") { raw = h; out = out " "; i = j + 1; continue }
    }
    if (c == "\x27") {
      if (d == "\\") { j = index(substr(line, i + 2), "\x27"); if (j) { out = out " "; i += 2 + j; continue } }
      else if (substr(line, i + 2, 1) == "\x27") { out = out " "; i += 3; continue }
    }
    out = out c; i++
  }
  return out
}
BEGIN {
  blk = 0; raw = -1; str = 0; pend = 0; depth = 0
  all = (ENVIRON["RANGES"] == "ALL")
  if (!all) {
    nr = split(ENVIRON["RANGES"], rl, "\n")
    for (k = 1; k <= nr; k++) {
      split(rl[k], pr, " "); len = (pr[2] == "" ? 1 : pr[2])
      for (m = 0; m < len; m++) chg[pr[1] + m] = 1
    }
  }
}
{
  s = strip($0)
  if (depth > 0) {                       # inside a #[cfg(test)] mod: only track braces
    rest = ""
    for (q = 1; q <= length(s); q++) {
      ch = substr(s, q, 1)
      if (ch == "{") depth++
      else if (ch == "}" && --depth == 0) { rest = substr(s, q + 1); break }
    }
    if (depth > 0 || rest == "") next
    s = rest                             # code after the closing brace is production
  }
  if (s ~ /#\[cfg\((all\()?test[,)]/) pend = 1
  r = s; gsub(/#\[[^]]*\]/, "", r)       # drop attributes on this line
  if (r ~ /^[[:space:]]*$/) next         # attribute-only line: keep pending state
  if (pend && r ~ /^[[:space:]]*(pub(\([^)]*\))?[[:space:]]+)?mod[[:space:]]/) {
    pend = 0
    if (r ~ /\{/) {
      t = r; sub(/^[^{]*/, "", t); depth = 0; rest = ""
      for (q = 1; q <= length(t); q++) {   # walk to the matching brace; code after it is production
        ch = substr(t, q, 1)
        if (ch == "{") depth++
        else if (ch == "}" && --depth == 0) { rest = substr(t, q + 1); break }
      }
      if (rest == "") next
      r = rest   # fall through and scan what follows the closed test mod
    } else next
  }
  pend = 0
  if (cmt ~ /factory:allow-panic/) next
  if (r ~ /\.(unwrap|expect)[[:space:]]*\(|(panic|todo|unimplemented)[[:space:]]*![[:space:]]*[({[]/) { if (all || (NR in chg)) print FILENAME":"NR": "$0 }
}' "$f")
if [ -n "$hits" ]; then
  echo "Open Factory policy: avoid unwrap/expect/panic!/todo!/unimplemented! in production code (mark real invariants with // factory:allow-panic). Found:" >&2
  echo "$hits" >&2
  exit 2
fi
exit 0
