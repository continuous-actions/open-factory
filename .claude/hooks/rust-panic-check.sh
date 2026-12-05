#!/usr/bin/env bash
# PostToolUse (Edit|Write): flag forbidden panics in non-test Rust code.
# Allow a justified invariant with a trailing "// factory:allow-panic <reason>" comment; a marker without a reason does not count.
# Diff-aware: only lines changed since HEAD (or OPEN_FACTORY_DIFF_BASE, a commit) are flagged; OPEN_FACTORY_FULL_SCAN=1 scans the whole file.
command -v jq >/dev/null || { echo "open-factory hook: jq is required" >&2; exit 2; }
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
case "/$rel" in */tests/*|*/benches/*|*/tests.rs|*_test.rs|*_tests.rs) exit 0;; esac
# examples/ is exempt only as a Cargo example dir: the nearest Cargo.toml above the file declares a [package] and the file
# lies under that crate's examples/. A repo-root examples/ folder of whole projects is production code.
case "/$rel" in */examples/*)
  d=${nf%/*}
  while [ -n "$d" ] && [ "$d" != "${d%/*}" ]; do
    if [ -f "$d/Cargo.toml" ]; then
      case "${nf:$((${#d}+1))}" in examples/*) grep -Eq '^[[:space:]]*\[[[:space:]]*package[[:space:]]*\]' "$d/Cargo.toml" 2>/dev/null && exit 0;; esac
      break
    fi
    d=${d%/*}
  done;;
esac
# Diff-aware: for a tracked file with a HEAD commit, only lines added or changed since HEAD (or since OPEN_FACTORY_DIFF_BASE, a commit) can be
# flagged, so old unwrap() calls in brownfield code never block. Untracked files, files outside
# git, or OPEN_FACTORY_FULL_SCAN=1 scan every line. A tracked file identical to HEAD has no new lines.
unset GIT_DIFF_OPTS
dbase=${OPEN_FACTORY_DIFF_BASE:-HEAD}; case "$dbase" in -*) dbase=HEAD; OPEN_FACTORY_FULL_SCAN=1;; esac   # an option-looking base is never passed to git
RANGES=ALL; dir=${f%/*}; [ "$dir" = "$f" ] && dir=.; base=${f##*/}
if [ "${OPEN_FACTORY_FULL_SCAN:-}" != 1 ] && command -v git >/dev/null 2>&1 \
   && git -C "$dir" -c core.fsmonitor=false ls-files --error-unmatch -- "$base" >/dev/null 2>&1 \
   && git -C "$dir" -c core.fsmonitor=false rev-parse --verify -q HEAD >/dev/null 2>&1; then
  if d=$(git -C "$dir" -c core.fsmonitor=false -c diff.interHunkContext=0 diff -U0 --text --no-textconv --no-color --no-ext-diff "$dbase" -- "$base" 2>/dev/null); then
    RANGES=$(printf '%s\n' "$d" | sed -n 's/^@@ -[0-9,]* +\([0-9]*\)\(,\([0-9]*\)\)\{0,1\} @@.*/\1 \3/p')
    [ -z "$RANGES" ] && exit 0
  fi
fi
export RANGES
# Tiny Rust lexer: blanks out comments, string/char literals and #[cfg(test)] mod bodies, then
# scans what is left. Production code after a test module is still scanned.
lex() { awk '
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
  hit = (r ~ /\.(unwrap|expect)[[:space:]]*\(|(panic|todo|unimplemented)[[:space:]]*![[:space:]]*[({[]/)
  if (cmt ~ /factory:allow-panic/) {
    why = cmt; sub(/^.*factory:allow-panic[ \t]*[:-]*[ \t]*/, "", why)
    if (length(why) >= 3) next            # justified: reason text follows the marker
    if (hit) print ((all || (NR in chg)) ? "C" : "O") "\t" NR "\t" $0 "   <- factory:allow-panic needs a reason"
    next
  }
  if (hit) print ((all || (NR in chg)) ? "C" : "O") "\t" NR "\t" $0
}' "$1"; }
cur=$(lex "$f")
[ -z "$cur" ] && exit 0
# A hit counts as new if its line changed, or if its text now occurs more often than in HEAD
# (e.g. an edit removed a #[cfg(test)] or comment opener and exposed old code). Pure moves of
# old panics (same text, same count) are not flagged. Untracked files have no HEAD baseline.
headhits=""
if [ "$RANGES" != ALL ]; then
  tmp=$(mktemp "${TMPDIR:-/tmp}/ofhead.XXXXXX") && {
    git -C "$dir" -c core.fsmonitor=false show "$dbase:./$base" > "$tmp" 2>/dev/null && headhits=$(RANGES=ALL lex "$tmp" | cut -f3-)
    rm -f "$tmp"; }
fi
hits=$(HEADHITS="$headhits" FILE="$f" awk -F'\t' '
  function trim(x) { sub(/^[[:space:]]+/, "", x); sub(/[[:space:]]+$/, "", x); return x }
  BEGIN { n = split(ENVIRON["HEADHITS"], hl, "\n"); for (i = 1; i <= n; i++) if (hl[i] != "") hc[trim(hl[i])]++ ; all = (ENVIRON["RANGES"] == "ALL") }
  { t = $0; sub(/^[^\t]*\t[^\t]*\t/, "", t); k = trim(t); cnt[k]++; ln[NR] = $2; kind[NR] = $1; txt[NR] = t; key[NR] = k; tot = NR }
  END {
    if (all) { for (i = 1; i <= tot; i++) print ENVIRON["FILE"] ":" ln[i] ": " txt[i]; exit }
    for (i = 1; i <= tot; i++) left[key[i]] = cnt[key[i]] - hc[key[i]]    # new occurrences to attribute
    for (pass = 1; pass <= 2; pass++)                                   # changed lines first, then exposed old ones
      for (i = 1; i <= tot; i++)
        if (!done[i] && left[key[i]] > 0 && (pass == 2 || kind[i] == "C")) { left[key[i]]--; done[i] = 1; out[i] = 1 }
    for (i = 1; i <= tot; i++) if (out[i]) print ENVIRON["FILE"] ":" ln[i] ": " txt[i]
  }' <<EOF2
$cur
EOF2
)
if [ -n "$hits" ]; then
  echo "Open Factory policy: avoid unwrap/expect/panic!/todo!/unimplemented! in production code (mark real invariants with // factory:allow-panic <reason>). Found:" >&2
  echo "$hits" >&2
  exit 2
fi
exit 0
