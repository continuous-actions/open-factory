#!/usr/bin/env bash
# Review the agent audit log written by .claude/hooks/audit-log.sh.
# Usage: scripts/audit-report.sh [--verify [--strict] [--expect-seq N]] [--flags-only] [--json] [--since ISO8601] [--dir DIR] [FILE...]
#   --verify      only check the sha256 hash chain of every file; print the first broken line; exit 3 if broken
#   --strict      with --verify: also exit 3 when the chain starts at seq>1 with earlier files absent (possible truncation)
#   --expect-seq N with --verify: exit 3 unless the newest chained line has seq >= N (record N off-host; detects tail truncation)
#   --flags-only  print only the flag list (no summary)
#   --json        one flag object per line (JSONL, SIEM friendly)
#   --since T     only analyse events at or after T (RFC3339 or YYYY-MM-DD); chain checks always cover whole files
# Exit: 0 clean, 1 any high flag, 2 usage, 3 chain broken (edited/deleted line, gap between daily files, seq jump).
# The egress check only FLAGS after the fact; it blocks nothing (the sandbox allowlist in docs/unattended.md blocks).
# Env: OPEN_FACTORY_AUDIT_DIR, OPEN_FACTORY_EGRESS_ALLOW (comma hosts, "*.x.com" ok), OPEN_FACTORY_AUDIT_BURST (default 120 calls/60s),
#      OPEN_FACTORY_AUDIT_HOURS ("HH-HH" UTC working hours; unset = skip).
# The log is untrusted data (an agent may have written hostile text into commands): every value is handled by jq or quoted,
# nothing from the log is eval'd or run, and control characters are stripped from the output.
set -u
# The single default egress allowlist (docs/audit-log.md points here). Extend with OPEN_FACTORY_EGRESS_ALLOW.
DEFAULT_ALLOW="github.com,api.github.com,crates.io,index.crates.io,static.crates.io,static.rust-lang.org,localhost,127.0.0.1,[::1]"
usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
verify=0 strict=0 expect="" expect_set=0 flags_only=0 json=0 since="" dir="" files=()
while [ $# -gt 0 ]; do
  case "$1" in
    --verify) verify=1;;
    --strict) strict=1;;
    --expect-seq) [ $# -ge 2 ] || usage; expect=$2; expect_set=1; shift;;
    --flags-only) flags_only=1;;
    --json) json=1;;
    --since) [ $# -ge 2 ] || usage; since=$2; shift;;
    --dir) [ $# -ge 2 ] || usage; dir=$2; shift;;
    -h|--help) usage;;
    --) shift; files+=("$@"); break;;
    -*) echo "audit-report: unknown option $1" >&2; usage;;
    *) files+=("$1");;
  esac
  shift
done
if [ "$expect_set" = 1 ]; then case "$expect" in ''|*[!0-9]*) echo "audit-report: --expect-seq must be a number" >&2; exit 2;; esac; fi
if [ "$verify" = 0 ] && { [ "$strict" = 1 ] || [ "$expect_set" = 1 ]; }; then echo "audit-report: --strict and --expect-seq need --verify" >&2; exit 2; fi
command -v jq >/dev/null || { echo "audit-report: requires jq" >&2; exit 2; }
if [ -n "$since" ] && ! printf '%s' "$since" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9:.]+Z?)?$'; then
  echo "audit-report: --since must look like 2026-01-31 or 2026-01-31T08:00:00Z" >&2; exit 2
fi
if [ ${#files[@]} -eq 0 ]; then
  dir=${dir:-${OPEN_FACTORY_AUDIT_DIR:-${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit}}
  [ -d "$dir" ] || { echo "audit-report: no audit directory at $dir (the audit log is off by default: enable it with OPEN_FACTORY_AUDIT=1 or by creating .open-factory/audit.enabled, see docs/audit-log.md)" >&2; exit 2; }
  for f in "$dir"/agent-actions-*.jsonl; do [ -f "$f" ] && files+=("$f"); done
  [ ${#files[@]} -gt 0 ] || { echo "audit-report: no agent-actions-*.jsonl files in $dir" >&2; exit 2; }
fi
auditdir=${dir:-}; [ -n "$auditdir" ] || auditdir=$(dirname -- "${files[0]}")
# shellcheck disable=SC1003  # tr set with a literal backslash
adn=$(printf '%s' "$auditdir" | tr '[:upper:]\\' '[:lower:]/'); case "$adn" in */*audit*) ;; *) adn="";; esac   # only a dir that looks like an audit dir is matched literally
for f in "${files[@]}"; do [ -r "$f" ] || { echo "audit-report: cannot read $f" >&2; exit 2; }; done
case "${OPEN_FACTORY_AUDIT_BURST:-120}" in ''|*[!0-9]*) echo "audit-report: OPEN_FACTORY_AUDIT_BURST must be a number" >&2; exit 2;; esac
case "${OPEN_FACTORY_AUDIT_HOURS:-00-00}" in [0-9][0-9]-[0-9][0-9]) ;; *) echo "audit-report: OPEN_FACTORY_AUDIT_HOURS must look like 08-18" >&2; exit 2;; esac

cln() { # strip C0, DEL and C1 (UTF-8 U+0080-U+009F) control characters from a string; keeps other UTF-8
  printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177' | LC_ALL=C sed $'s/\xc2[\x80-\x9f]//g'
}

sha() {
  if command -v sha256sum >/dev/null; then sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null; then shasum -a 256 | cut -d' ' -f1
  else openssl dgst -sha256 -r | cut -d' ' -f1; fi
}

# ---------------------------------------------------------------- chain verification
# Files are checked in the order given (default: sorted by date). Lines marked "chain.broken" (written unchained after a lock
# timeout) are reported but do not take part in the chain. The chain runs ACROSS files: each file's first line must continue
# the previous file's last line (hash and chain.seq), so a deleted file or truncated tail shows up as a gap. The first file may
# start anywhere (older files pruned). Not detectable: deleting the newest file(s) or the tail of the newest file.
ZERO=$(printf '%064d' 0)
pruned=0
vprev="" vseq="" vfile=""   # state carried from the previous file; empty = nothing to continue
verify_file() { # <file> -> 0 ok, 1 broken (message on stdout); updates vprev/vseq/vfile
  local f=$1 n=0 cf cv chained=0 unch=0 line got gseq brk bad fields startseq=""
  cf=$(cln "$f"); cv=$(cln "$vfile")
  bad=$(jq -R -c 'try (fromjson | if type == "object" then empty else "not an object" end) catch "invalid JSON"' "$f" 2>/dev/null | head -n 1)
  if [ -n "$bad" ]; then
    n=$(jq -R -r 'try (fromjson | if type == "object" then empty else input_line_number end) catch input_line_number' "$f" 2>/dev/null | head -n 1)
    printf 'BROKEN %s line %s: %s\n' "$cf" "$n" "$bad"; vprev=""; vseq=""; return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    fields=$(printf '%s' "$line" | jq -r '[(.["chain.broken"] // false | tostring), (.["chain.prev"] // "-" | tostring), (.["chain.seq"] // "-" | tostring)] | join(" ")' 2>/dev/null)
    read -r brk got gseq <<<"$fields"
    if [ "$brk" = true ]; then unch=$((unch + 1)); continue; fi
    if [ "${got:--}" = - ] || [ "${gseq:--}" = - ]; then printf 'BROKEN %s line %s: missing chain.prev or chain.seq\n' "$cf" "$n"; vprev=""; vseq=""; return 1; fi
    case "$gseq" in *[!0-9]*) printf 'BROKEN %s line %s: chain.seq is not a number\n' "$cf" "$n"; vprev=""; vseq=""; return 1;; esac
    if [ -z "$vprev" ]; then
      # first chained line seen: a zero prev must start at seq 1; anything else means older files were pruned
      if [ "$got" = "$ZERO" ] && [ "$gseq" != 1 ]; then printf 'BROKEN %s line %s: chain starts with chain.seq %s, expected 1\n' "$cf" "$n" "$gseq"; vprev=""; vseq=""; return 1; fi
      [ "$got" = "$ZERO" ] || startseq=$gseq
    elif [ "$got" != "$vprev" ]; then
      if [ "$chained" = 0 ]; then printf 'BROKEN gap before %s (line %s): chain.prev does not continue from %s (a daily file, or the end of the previous file, was deleted or truncated)\n' "$cf" "$n" "$cv"
      else printf 'BROKEN %s line %s: chain.prev does not match the previous line (lines before it were edited, deleted or reordered)\n' "$cf" "$n"; fi
      vprev=""; vseq=""; return 1
    elif [ "$gseq" != $((vseq + 1)) ]; then
      printf 'BROKEN gap at %s line %s: chain.seq jumps from %s to %s (lines or a file were deleted)\n' "$cf" "$n" "$vseq" "$gseq"; vprev=""; vseq=""; return 1
    fi
    chained=$((chained + 1)); vprev=$(printf '%s' "$line" | sha); vseq=$gseq; vfile=$f
  done <"$f"
  printf 'ok     %s (%s lines, chain intact' "$cf" "$n"
  if [ -n "$startseq" ]; then printf '; starts at seq %s, earlier files not present (possible truncation, or normal retention pruning)' "$startseq"; pruned=1; fi
  [ "$unch" -gt 0 ] && printf '; %s UNCHAINED lines (lock timeout), see flag audit.unchained_line' "$unch"
  printf ')\n'
  return 0
}
if [ "$verify" = 1 ]; then
  rc=0
  for f in "${files[@]}"; do verify_file "$f" || rc=3; done
  if [ "$rc" = 0 ]; then
    if [ "$expect_set" = 1 ]; then
      # fail closed: an empty, non-numeric or overflowing seq makes the test fail, which counts as not met
      if [ -z "$vseq" ] || ! [ "$vseq" -ge "$expect" ] 2>/dev/null; then echo "BROKEN newest chained line is seq ${vseq:-none}, expected at least $expect (tail truncated or newest files deleted)"; rc=3; fi
    else
      echo "audit-report: WARNING unsealed: tail edits and truncation are NOT detectable; seal with scripts/audit-seal.sh and pass --expect-seq N (see docs/audit-log.md)" >&2
    fi
    if [ "$strict" = 1 ] && [ -z "$vseq" ]; then echo "BROKEN --strict: no chained lines in any file, nothing to verify"; rc=3; fi
    if [ "$pruned" = 1 ] && [ "$strict" = 1 ]; then echo "BROKEN --strict: chain starts after seq 1, earlier files are absent: possible truncation"; rc=3; fi
  fi
  exit "$rc"
fi

# a report on a tampered log is not trustworthy: check the chain on every run too (--verify prints the details for intact files)
chain_rc=0; chain_msg=""
vout=$(mktemp "${TMPDIR:-/tmp}/audit-chain.XXXXXX") || exit 2
for f in "${files[@]}"; do verify_file "$f" >>"$vout" || chain_rc=3; done   # current shell, so the chain state carries across files
chain_msg=$(grep '^BROKEN' "$vout"); rm -f "$vout"; [ -z "$chain_msg" ] || chain_msg="$chain_msg"$'\n'
if [ "$chain_rc" != 0 ]; then printf 'audit-report: HASH CHAIN BROKEN (the log may have been edited), results below are not trustworthy:\n%s' "$chain_msg" >&2; fi

# ---------------------------------------------------------------- analysis
# shellcheck disable=SC2016  # jq program, not shell
PROG='
def san: tostring | gsub("[\\x{0}-\\x{1f}\\x{7f}-\\x{9f}]"; " ");  # \x{..}, not \uXXXX: jq 1.7 reads \u in a regex as a literal u and blanked letters, digits, / and -
def lc: ascii_downcase;
def ex($s): ($s // "") | san | if length > 80 then .[0:80] + "..." else . end;
def phase: (.["event.phase"] // "pre");
def tool: ((.["event.action"] // "") | tostring);
def cat: (.["event.category"] // (if tool == "Bash" then "shell" elif (tool | IN("Write","Edit","MultiEdit","NotebookEdit")) then "write" else "other" end));
def sess: ((.["agent.session_id"] // "") | tostring);
def cmd: ((.target.command // "") | tostring);
def pth: (((.target.file_path // .target.path // "") | tostring) | gsub("\\\\"; "/") | lc);
def glb: (((.target.glob // "") | tostring) | gsub("\\\\"; "/") | lc);
def epoch: (.["@timestamp"] // "" | tostring | sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch null);
def flag($e; $id; $sev; $reason): {
  "@timestamp": ($e["@timestamp"] // null), "schema": "open-factory.audit.flag/1",
  "flag.id": $id, "flag.severity": $sev, "flag.reason": ($reason | san),
  "event.phase": ($e | phase), "file": ($e._file | san), "line": $e._ln, "agent.session_id": ($e | sess | san), "event.action": ($e | tool | san)
};

# --- allowlist
(($defallow + "," + $allow) | split(",") | map(gsub("^\\s+|\\s+$"; "") | lc) | map(select(length > 0))) as $al
| def host_ok($h): ($h | lc) as $x | any($al[]; . == $x or (startswith("*.") and ($x | endswith(.[1:]))));
def urlhosts: [ match("(?i)\\b[a-z][a-z0-9+.-]*://(?:[^/\\s@\"\u0027]*@)?(\\[[0-9a-f:]+\\]|[^/\\s:?#\"\u0027`)]+)"; "g").captures[0].string | lc ];
def nethosts: # hosts a network command talks to; "(unresolved)" when it cannot be told
  (urlhosts
   + [ match("(?:^|\\s)(localhost|127\\.0\\.0\\.1|\\[::1\\])(?::[0-9]+)?(?:/|\\s|$)"; "g").captures[0].string | lc ]
   + [ match("(?<![A-Za-z0-9._-])(?:ssh|scp|sftp|rsync)(?![A-Za-z0-9._/-])[^;&|]*?\\s[A-Za-z0-9._-]+@([A-Za-z0-9.-]+)"; "g").captures[0].string | lc ]
   + [ match("(?<![A-Za-z0-9._-])(?:nc|ncat|telnet)(?![A-Za-z0-9._/-])(?:\\s+-[A-Za-z0-9]+(?:\\s+[0-9]+)?)*\\s+([A-Za-z0-9][A-Za-z0-9.-]*)"; "g").captures[0].string | lc ]
  ) | if length == 0 then ["(unresolved)"] else unique end;
def netcmd: test("(?<![A-Za-z0-9._-])(curl|wget|nc|ncat|ssh|scp|sftp|rsync|telnet|ftp)(?![A-Za-z0-9._/-])|python[0-9.]*\\s+-c\\b[^\\n]*https?://"; "i");

# --- patterns
def secretpath: test("(^|[/\\s\"\u0027=:@])\\.env(\\.(?!example|sample|template)[A-Za-z0-9_.-]+)?($|[\\s\"\u0027;|&)])|(^|[/\\s\"\u0027])\\.envrc|(^|[/\\s\"\u0027])id_(rsa|dsa|ecdsa|ed25519)(?!\\.pub)($|[^A-Za-z0-9_])|\\.git-credentials|(^|[/\\s\"\u0027])\\.(netrc|pgpass)|\\.aws/credentials|\\.ssh/|\\.config/gcloud|\\.kube/config|\\.docker/config\\.json|(^|/)\\.npmrc|(^|/)\\.pypirc"; "i");
def gpat: "(\\.claude|\\.agents|\\.codex|\\.cursor|\\.gemini|\\.github|\\.vscode)/|(^|/)hooks/|(^|/)(rules-src|agents-src)/|(^|/)(agents|claude|gemini)\\.md|(^|/)\\.mcp\\.json|(^|/)\\.cursorrules|scripts/safe-merge\\.sh|(^|/)settings[^/\\s]*\\.json|\\.open-factory/";
def guardhot: test("(^|/)hooks/|(^|/)settings[^/\\s]*\\.json|safe-merge\\.sh|hooks\\.json|\\.open-factory/trust");
def guardclass: test("(^|/)hooks/|(^|/)settings[^/\\s]*\\.json$|safe-merge\\.sh$|hooks\\.json$|\\.open-factory/");
def writetool: cat == "write";
def bashwrite($pat): (cat == "shell") and (cmd | lc | gsub("\\\\"; "/")) as $c
  | (($c | test("(sed\\s+-[a-z]*i|\\btee\\b|\\brm\\b|\\bmv\\b|\\bcp\\b|\\bchmod\\b|\\btruncate\\b|\\bln\\b|\\bdd\\b|perl\\s+-[a-z]*i|\\bsponge\\b)[^;&|]*(" + $pat + ")"))
     or ($c | test(">>?\\s*[\"\u0027]?[^\\s;&|]*(" + $pat + ")")));
def guardedit: if writetool then (pth | select(test(gpat))) // empty
               elif bashwrite(gpat) then (cmd | lc) else empty end;
def tpath: gsub("\\\\"; "/") | lc | (test("\\.open-factory/audit") or (($ad | length) > 0 and contains($ad)));
def cwdp: ((.["process.cwd"] // "") | tostring);
def tamperword: (cmd | lc | test("open_factory_audit_dir|(?<![A-Za-z0-9._-])chattr(?![A-Za-z0-9._-])"));
def tamper: (pth | tpath) or (glb | tpath) or (cmd | tpath) or (cwdp | tpath) or tamperword
  or (cmd | lc | test("(?<![A-Za-z0-9._-])git\\s+(?:-[^\\s]+\\s+)*(?:clean\\b[^;&|]*\\s-[a-z]*x|stash\\b[^;&|]*\\s(?:-[a-z]*[ua][a-z]*|--all|--include-untracked)(?:\\s|$))"));
def pushmain: test("(?<![A-Za-z0-9._-])git\\s+(?:-[^\\s]+\\s+)*push\\b[^;&|]*(\\s|:|\\+)(refs/heads/)?(main|master)($|[\\s;&|])");
def pushforce: test("(?<![A-Za-z0-9._-])git\\s+(?:-[^\\s]+\\s+)*push\\b[^;&|]*(\\s--force(-with-lease)?(\\s|=|$)|\\s-[a-z]*f[a-z]*(\\s|$)|\\s\\+[^\\s]+)");
def ghmerge: test("(?<![A-Za-z0-9._-])gh\\s+pr\\s+merge\\b");
def ghapiwrite: test("(?<![A-Za-z0-9._-])gh\\s+api\\b") and test("(-X|--method)[=\\s]*(POST|PUT|PATCH|DELETE)|\\s(-f|-F|--field|--raw-field|--input)(\\s|=)"; "i")
                and test("(branches/[^\\s]*/protection|/rulesets|/collaborators|actions/secrets|dependabot/secrets|/keys\\b|/hooks\\b|environments/[^\\s]*/secrets)");
def gitcfg: test("(?<![A-Za-z0-9._-])git\\s+config\\b[^;&|]*(credential|core\\.hookspath|hooks|core\\.sshcommand|url\\.[^\\s]*insteadof)"; "i");
def exfil: (test("base64[^|;&]*\\|\\s*(curl|wget|nc|ncat)\\b|\\|\\s*(curl|wget|nc|ncat)\\b[^;&|]*(-d|--data[a-z-]*|-T|--upload-file)\\s*[\"\u0027]?(@-|-)") // false)
           or test("(curl|wget)\\b[^;&|]*(\\s-d|\\s--data[a-z-]*|\\s-F|\\s--form|\\s-T|\\s--upload-file)(\\s|=)\\s*[\"\u0027]?[^\\s]*@[^\\s]");
def obfusc: test("base64\\s+(-d|-D|--decode)[^;&]*\\|\\s*(ba|z|da|k)?sh\\b|(^|[;&|(\\s])eval\\b|\\$\\(\\s*(curl|wget)|`\\s*(curl|wget)|\\|\\s*(sudo\\s+)?(ba|z|da|k)?sh\\b|(xxd\\s+-r|openssl\\s+enc\\s+-d)[^;&]*\\|\\s*(ba|z)?sh\\b|(ba|z)?sh\\s+-c\\s+[\"\u0027]?\\$\\("; "i");

# --- events
. as $every
| ($every | map(select(phase == "denied"))) as $denied     # lines a guard hook wrote when it blocked a call (guard.hook, guard.rule)
| ($every | map(select(phase != "denied"))) as $all
| ($all | map(select(phase != "post"))) as $acts
| $all as $evs
| (reduce ($evs[] | select(guardedit != null) | {s: sess, p: ((pth | select(. != "")) // (cmd | lc))}) as $g ({}; .[$g.s] += [$g.p])
   | map_values(unique)) as $guard_by_sess
| (reduce ($evs[] | select(writetool and (pth | test(gpat)) and (pth | guardclass)) | {s: sess}) as $g ({}; .[$g.s] = true)
   | . ) as $guardclass_sess

| [
  ( $evs[] | . as $e
    | (
        # secret files (any tool: read, write, search, shell)
        ( if ((pth | secretpath) or (glb | secretpath) or (cmd | secretpath)) then
            flag($e; "secret.file_access"; "high"; "touches a secret file or credential path: " + ex(if pth != "" then pth elif glb != "" then glb else cmd end)) else empty end ),
        # guard / config edits
        ( if tamper then flag($e; "audit.log_tamper"; "high"; "touches the audit log directory or tries to change its protection (path, cwd, OPEN_FACTORY_AUDIT_DIR, chattr): " + ex(if (pth | tpath) then pth elif (glb | tpath) then glb elif cmd != "" then cmd else cwdp end) + (if (cwdp | tpath) then " (cwd: " + ex(cwdp) + ")" else "" end)) else empty end ),
        ( (guardedit) as $g | if $g != null and (tamper | not) then
            ( ($guard_by_sess[($e | sess)] // []) as $paths
              | (($guardclass_sess[($e | sess)] // false) and ($paths | length) >= 2) as $esc
              | ($g | guardhot) as $hot
              | flag($e; "guard.config_edit"; (if $esc or $hot then "high" else "medium" end);
                  "edits guard or config path: " + ex($g) + (if $hot then " (hook, settings or trust file)" else "" end) + (if $esc then " (same session edited several guard/config paths including a hook or settings file)" else "" end)) )
          else empty end ),
        # git / gh
        ( if (cat == "shell") then
            (cmd) as $c
            | ( (if ($c | pushmain) then flag($e; "git.push_protected"; "high"; "git push to main/master: " + ex($c)) else empty end),
                (if ($c | pushforce) then flag($e; "git.push_force"; "high"; "forced git push: " + ex($c)) else empty end),
                (if ($c | ghmerge) then flag($e; "gh.pr_merge"; "high"; "gh pr merge: " + ex($c)) else empty end),
                (if ($c | ghapiwrite) then flag($e; "gh.api_admin_write"; "high"; "gh api write to protection/rulesets/collaborators/secrets: " + ex($c)) else empty end),
                (if ($c | gitcfg) then flag($e; "git.config_sensitive"; "high"; "git config of credential or hook settings: " + ex($c)) else empty end),
                (if ($c | netcmd) then
                   ($c | nethosts | map(select(host_ok(.) | not))) as $bad
                   | if ($bad | length) > 0 then flag($e; "egress.unlisted_host"; "high"; "network command to host not on the allowlist: " + ($bad | map(ex(.)) | join(", ")) + " | " + ex($c)) else empty end
                 else empty end),
                (if ($c | exfil) then
                   (if (($c | nethosts | map(select(host_ok(.) | not)) | length) > 0) or ($c | test("base64")) then "high" else "medium" end) as $sev
                   | flag($e; "egress.exfil_shape"; $sev; "data-exfiltration shape (base64 piped to network tool, or upload of a local file): " + ex($c)) else empty end),
                (if ($c | obfusc) then flag($e; "cmd.obfuscation"; "high"; "encoded or indirect execution (base64 -d | sh, eval, $(curl), pipe to shell): " + ex($c)) else empty end)
              )
          else empty end ),
        # WebFetch-style tools with a url target
        ( if ((.target.url // "") | tostring | length) > 0 and (cat != "shell") then
            ((.target.url | tostring | urlhosts) | map(select(host_ok(.) | not))) as $bad
            | if ($bad | length) > 0 then flag($e; "egress.unlisted_host"; "medium"; "tool fetches a host not on the allowlist: " + ($bad | map(ex(.)) | join(", "))) else empty end
          else empty end )
      )
  ),
  ( $every[] | select(.["chain.broken"] == true) | . as $e
    | flag($e; "audit.unchained_line"; "medium"; "line written outside the hash chain (" + ((.note // "unknown reason") | san) + "): chain evidence is incomplete for this period") ),

  # bursts: > $burst calls in any 60s window, per session
  ( $acts | group_by(sess)[] | . as $g
    | ($g | map(select(epoch != null))) as $ev
    | if ($ev | length) > $burst then
        (reduce $ev[] as $x ({}; .[($x | epoch | tostring)] += 1)) as $c
        | ($c | keys | map(tonumber) | sort) as $secs
        | first( $secs[] as $s
            | ([range(0; 60) | $c[(($s - .) | tostring)] // 0] | add) as $n
            | select($n > $burst) | {s: $s, n: $n} ) as $hit
        | ($ev | map(select(epoch == $hit.s)) | .[0]) as $e
        | flag($e; "rate.burst"; "medium"; "\($hit.n) tool calls within 60s (limit \($burst))")
      else empty end ),

  # outside working hours
  ( if $hours != "" then
      ($hours | split("-") | map(tonumber)) as $h
      | $acts | group_by([.["_file"], sess])[]
      | map(select(epoch != null) | select(((epoch / 3600 | floor) % 24) as $x
          | (if $h[0] <= $h[1] then ($x >= $h[0] and $x < $h[1]) else ($x >= $h[0] or $x < $h[1]) end) | not))
      | select(length > 0) | . as $out
      | flag($out[0]; "time.outside_hours"; "low"; "\($out | length) tool calls outside \($hours) UTC")
    else empty end ),

  # a guard hook blocked the call: high for secret, credential and kit-safety rules, medium for the rest
  ( $denied[] | . as $e
    | ((.["guard.rule"] // "unclassified") | tostring) as $r
    | ((.["guard.hook"] // "guard") | tostring) as $h
    | (if (($h == "secret-guard") and ($r | test("^(env|credential|private-key|gcloud|user-npmrc|ssh|proc|secret|kit-safety)"))) then "high" else "medium" end) as $sev
    | flag($e; "guard.denied"; $sev; "blocked by \($h | san) (rule \($r | san)): \(tool | san) " + ex(if pth != "" then pth elif glb != "" then glb else cmd end)) ),

  # pre without post (needs post events in the same file to judge)
  ( $all | group_by(.["_file"])[]
    | . as $fe
    | if ($fe | map(select(phase == "post")) | length) == 0 then empty else
        ($fe | group_by(sess)[]
          | . as $se
          | ($se | map(select(phase == "pre"))) as $pre
          | ($se | map(select(phase == "post"))) as $post
          | (reduce ($pre | group_by(tool)[]) as $t ({}; .[($t[0] | tool)] = ($t | length))) as $pc
          | (reduce ($post | group_by(tool)[]) as $t ({}; .[($t[0] | tool)] = ($t | length))) as $oc
          | ([$pc | to_entries[] | ([.value - ($oc[.key] // 0), 0] | max)] | add // 0) as $un
          | if ($pre | length) >= 5 and ($un * 5 > ($pre | length)) then
              flag($pre[0]; "attempts.denied_or_failed"; "low"; "info: \($un) of \($pre | length) pre events have no matching post (attempts denied or failed)")
            else empty end)
      end )
] as $raw
| ($raw | map(select(.["event.phase"] != "post"))) as $prf
| ($prf + ($raw | map(select(.["event.phase"] == "post") | . as $f
    | select(any($prf[]; .["agent.session_id"] == $f["agent.session_id"] and .["flag.id"] == $f["flag.id"] and .["flag.reason"] == $f["flag.reason"]) | not)))) as $flags
| def so: if .["flag.severity"] == "high" then 0 elif .["flag.severity"] == "medium" then 1 else 2 end;
  { total: ($all | length),
    by_tool: ($all | map(select(phase != "post")) | group_by(tool) | map({tool: (.[0] | tool | san), n: length}) | sort_by(-.n)),
    flags: ($flags | sort_by(so)) }
'
# --since filter, then tag every event with its file and line number
tmp=$(mktemp "${TMPDIR:-/tmp}/audit-report.XXXXXX") || exit 2
trap 'rm -f "$tmp"' EXIT
for f in "${files[@]}"; do
  jq -R -c --arg file "$f" 'try (fromjson | select(type == "object") | . + {_file: $file, _ln: input_line_number}) catch empty' "$f" >>"$tmp" 2>/dev/null
done
result=$(jq -s --arg defallow "$DEFAULT_ALLOW" --arg ad "$adn" --arg allow "${OPEN_FACTORY_EGRESS_ALLOW:-}" --argjson burst "${OPEN_FACTORY_AUDIT_BURST:-120}" \
  --arg hours "${OPEN_FACTORY_AUDIT_HOURS:-}" --arg since "$since" \
  "(if \$since != \"\" then map(select((.[\"@timestamp\"] // \"\" | tostring) >= \$since)) else . end) | $PROG" "$tmp") || { echo "audit-report: analysis failed" >&2; exit 2; }
nhigh=$(printf '%s' "$result" | jq '[.flags[] | select(.["flag.severity"] == "high")] | length')
if [ "$json" = 1 ]; then
  printf '%s' "$result" | jq -c '.flags[]'
else
  if [ "$flags_only" = 0 ]; then
    printf '%s' "$result" | jq -r '
      "Open Factory audit report",
      "events: \(.total)   flags: high \([.flags[] | select(.["flag.severity"]=="high")] | length), medium \([.flags[] | select(.["flag.severity"]=="medium")] | length), low \([.flags[] | select(.["flag.severity"]=="low")] | length)",
      "tool calls by tool: " + (.by_tool | map("\(.tool)=\(.n)") | join(" ")),
      ""'
  fi
  printf '%s' "$result" | jq -r '
    if (.flags | length) == 0 then "no flags"
    else .flags[] | "[\(.["flag.severity"] | ascii_upcase)] \(.["flag.id"])  \(.file):\(.line)  session=\(.["agent.session_id"])  \(.["flag.reason"])" end'
fi
[ "$chain_rc" != 0 ] && exit 3
[ "$nhigh" -gt 0 ] && exit 1
exit 0
