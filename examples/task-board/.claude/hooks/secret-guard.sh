#!/usr/bin/env bash
# PreToolUse (Edit|Write|MultiEdit|NotebookEdit|Read|Grep|Bash): block .env access and obvious secrets in written content.
# Fails closed if jq is missing. Bash is checked best-effort by command words (cat .env, > .env, source .env, cat ~/.kube/config,
# cat "$HOME"/.npmrc, cat /proc/$$/environ), for whole-environment dumps (env, printenv, export -p, bare declare) and for
# credential printers (gh auth token, gcloud auth print-access-token, kubectl config view --raw); other variables, globs and
# scripts can still bypass it, so use a sandbox for untrusted runs. Paths are normalised (//, /./, ..) before matching.
# Also: Edit/Write/MultiEdit/NotebookEdit of the kit's own safety files (.claude/settings*.json, .claude/hooks/*) is blocked unless
# OPEN_FACTORY_KIT_MAINTENANCE=1 is set in the environment Claude Code runs in; Read/Edit/Write of private-key files
# (*.pem *.key *.p12 *.pfx *.jks *.keystore) is blocked; Bash globs that can match .env (cat .e*) and cheap obfuscation
# (cat $(echo .e)nv, python -c 'open(".en"+"v")') are blocked on reading verbs.
command -v jq >/dev/null || { echo "Blocked: open-factory secret guard requires jq." >&2; exit 2; }
in=$(cat)
# Audit: a block (exit 2) is recorded as a "denied" line through audit-log.sh (opt-in, metadata only; see that script). rule names which check fired.
rule=""
audit_denied() {
  local rc=$? d
  [ "$rc" = 2 ] || return 0
  [ "${OPEN_FACTORY_AUDIT:-}" = 1 ] || [ -e "${CLAUDE_PROJECT_DIR:-$PWD}/.open-factory/audit.enabled" ] || return 0
  d=$(dirname -- "${BASH_SOURCE[0]}"); [ -f "$d/audit-log.sh" ] || return 0
  # never wait on the audit write: bounded by timeout when there is one, else detached; all fds redirected, exit code stays 2
  if command -v timeout >/dev/null 2>&1; then printf '%s' "$in" | OPEN_FACTORY_AUDIT_LOCK_WAIT=1 timeout 3 bash "$d/audit-log.sh" denied secret-guard "${rule:-unclassified}" >/dev/null 2>&1 || true
  else ( printf '%s' "$in" | OPEN_FACTORY_AUDIT_LOCK_WAIT=1 bash "$d/audit-log.sh" denied secret-guard "${rule:-unclassified}" >/dev/null 2>&1 & ) >/dev/null 2>&1 || true; fi
}
trap audit_denied EXIT
f=$(printf '%s' "$in" | jq -r '.tool_input.file_path // .tool_input.notebook_path // .tool_input.path // empty')
f=${f//\\//}   # Windows backslashes -> slashes
# check_path <path>: exit 2 if it names a secret file (.env*, private keys, cloud and registry credentials: ~/.aws,
# ~/.kube/config, ~/.docker/config.json, gcloud ADC and token stores, ~/.gradle/gradle.properties, ~/.npmrc, .pypirc,
# /proc/*/environ)
# norm_path <path>: sets np to the path with // collapsed and /./ and dir/.. segments removed (lexically, no symlinks), so
# ~/./.npmrc, /home/u//.npmrc and /home/u/../u/.npmrc are judged as ~/.npmrc and /home/u/.npmrc. A leading ~ is kept.
norm_path() {
  local p=$1 lead="" seg n=0 i out=""
  local -a st
  case "$p" in /*) lead=/;; esac
  local nf=1; case $- in *f*) nf=0;; esac
  set -f; local IFS=/; set -- $p; [ "$nf" = 1 ] && set +f   # split on / only, no globbing (bash 3.2 safe)
  for seg in "$@"; do
    case "$seg" in
      ''|.) ;;
      ..) if [ "$n" -gt 0 ] && [ "${st[n-1]}" != .. ] && [ "${st[n-1]}" != "~" ]; then n=$((n-1)); unset "st[$n]"
          elif [ -z "$lead" ]; then st[n]=..; n=$((n+1)); fi;;
      *) st[n]=$seg; n=$((n+1));;
    esac
  done
  i=0; while [ "$i" -lt "$n" ]; do out="$out${out:+/}${st[i]}"; i=$((i+1)); done
  np=$lead$out; [ -n "$np" ] || { [ -n "$p" ] && np=.; }
}
# is_home <dir>: is <dir> (lower-case, normalised) a home directory (~, /root, /home/x, /Users/x, C:/Users/x, $HOME)?
# In a Bash command an empty prefix counts too: "$HOME"/.npmrc and ${HOME}/.npmrc split into an empty word plus /.npmrc.
is_home() {
  [ -n "$1" ] && [ "$1" = "$home_lc" ] && return 0
  case "$1" in
    "~"|home|/root) return 0;;
    /home/*/*|/users/*/*|?:/users/*/*) return 1;;   # a project under a home dir
    /home/*|/users/*|?:/users/*) return 0;;
    '') [ -n "${BASH_CTX:-}" ];;
    *) return 1;;
  esac
}
# is_tracked <path>: 0 when git tracks the file (git ls-files --error-unmatch, in the payload cwd for a relative path)
is_tracked() {
  local p=$1 b dd
  command -v git >/dev/null 2>&1 || return 1
  case "$p" in /*) ;; *) b=$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null); [ -n "$b" ] || b=$PWD; p="$b/$p";; esac
  dd=${p%/*}; [ -d "$dd" ] && [ -f "$p" ] || return 1
  git -C "$dd" ls-files --error-unmatch -- "${p##*/}" >/dev/null 2>&1
}
check_path() {
  local lc np d
  lc=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  norm_path "$lc"; lc=$np
  while case "$lc" in *[[:space:]/.]) true;; *) false;; esac; do lc=${lc%?}; done   # trailing space/slash/dot
  case "$lc" in
    *.example|*.sample|*.template) ;;
    */.env|*/.env.*|.env|.env.*|*.env|*/.envrc|.envrc)
      rule=env-file; echo "Blocked: .env files are off-limits. Do not work around this; the user must handle .env themselves.${BASH_CTX:+ If you only need to mention the name (commit message, docs), write the text to a file and use git commit -F or gh pr create --body-file; never read or write the file itself.}" >&2; exit 2;;
    */id_rsa|*/id_dsa|*/id_ecdsa|*/id_ed25519|id_rsa|id_dsa|id_ecdsa|id_ed25519|*/.aws/credentials|*/.netrc|.netrc|*/.pgpass|*/.git-credentials|*/.ssh|.ssh|\
    */.gradle/gradle.properties|*/.kube/config|*/.docker/config.json|*/.pypirc|.pypirc|\
    */.config/gcloud/application_default_credentials.json|*/.config/gcloud/credentials.db|*/.config/gcloud/access_tokens.db|*/.config/gcloud/legacy_credentials|*/.config/gcloud/legacy_credentials/*|\
    /proc/*/environ|*/proc/*/environ)
      rule=credential-file; echo "Blocked: private key / credential files are off-limits unless the user explicitly authorizes." >&2; exit 2;;
    */secrets.json|secrets.json|*/secrets.yml|secrets.yml|*/secrets.yaml|secrets.yaml|*/secrets.toml|secrets.toml)
      # ordinary source also uses these names (Helm templates/secrets.yaml, i18n files): a git-tracked file or a path under templates/ is not a local secret
      # (not for secret_path callers: NO_TRACK_EXEMPT=1, which judge a tree-wide scan or a listing, where a tracked secrets.json still counts)
      if [ -z "${NO_TRACK_EXEMPT:-}" ]; then
        case "/$lc" in */templates/*) return 0;; esac
        is_tracked "$1" && return 0
      fi
      rule=credential-file; echo "Blocked: private key / credential files are off-limits unless the user explicitly authorizes." >&2; exit 2;;
    */.config/gcloud|*/.config/gcloud/*|.config/gcloud|.config/gcloud/*)   # gcloud's token stores and legacy_credentials
      rule=gcloud-credentials; echo "Blocked: the gcloud credential directory (~/.config/gcloud) is off-limits unless the user explicitly authorizes." >&2; exit 2;;
    */.npmrc|.npmrc)   # the user-level ~/.npmrc holds registry tokens; a project's own .npmrc is ordinary config
      d=${lc%/.npmrc}; [ "$d" = "$lc" ] && d=.
      is_home "$d" && { rule=user-npmrc; echo "Blocked: your user-level ~/.npmrc holds registry tokens and is off-limits unless the user explicitly authorizes." >&2; exit 2; };;
    */.aws|*/.kube|*/.docker)   # the whole credential directory in a home dir (Grep or Read on ~/.aws, like ~/.ssh)
      d=${lc%/*}
      is_home "$d" && { rule=credential-dir; echo "Blocked: the credential directory ${lc##*/} in a home directory is off-limits unless the user explicitly authorizes." >&2; exit 2; };;
  esac
}
home_lc=$(printf '%s' "${HOME:-/nonexistent-home}" | tr '[:upper:]' '[:lower:]'); home_lc=${home_lc%/}
# kit_guard <path>: the kit's own safety files (.claude/settings.json, settings.local.json, hooks/*, agents/*; .agents/hooks/*; the
# other tools' hook configs) are not edited through a file tool by the agent (AGENTS.md: do not change hooks or safety configuration
# to get past a block). Kit maintainers set OPEN_FACTORY_KIT_MAINTENANCE=1 when starting Claude Code. Installers and git are shell
# commands, not tool calls, so unaffected; Bash can still write these files (see docs/how-it-works.md).
kit_guard() {
  local lc np
  [ "${OPEN_FACTORY_KIT_MAINTENANCE:-}" = 1 ] && return 0
  lc=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]'); norm_path "$lc"; lc=$np
  case "$lc" in
    */.claude/settings.json|.claude/settings.json|*/.claude/settings.local.json|.claude/settings.local.json|*/.claude/hooks/*|.claude/hooks/*|\
    */.claude/agents/*|.claude/agents/*|*/.agents/hooks/*|.agents/hooks/*|\
    */.codex/hooks.json|.codex/hooks.json|*/.cursor/hooks.json|.cursor/hooks.json|*/.gemini/settings.json|.gemini/settings.json|\
    */.github/hooks/open-factory.json|.github/hooks/open-factory.json|\
    */.open-factory/*|.open-factory/*)
      rule=kit-safety-file; echo "Blocked: $1 is one of the kit's own safety files (.claude/settings*.json, .claude/hooks/*, .claude/agents/*, .agents/hooks/*, the other tools' hook configs, anything under .open-factory/ such as audit/*, audit.enabled and strict-shell); agents must not edit hooks, the audit log, the strict-shell switch or permissions. The user changes them, or kit maintainers start Claude Code with OPEN_FACTORY_KIT_MAINTENANCE=1." >&2; exit 2;;
  esac
}
# key_guard <path>: private-key containers are off-limits to Read/Edit/Write. Public material passes: *.pub, *.pub.pem, *.crt,
# the CA bundles cert.pem, cacert.pem and ca-bundle*.pem, and *.example/*.sample/*.template.
key_guard() {
  local b
  b=$(printf '%s' "${1##*/}" | tr '[:upper:]' '[:lower:]')
  case "$b" in *.pub.pem|*.crt|cert.pem|cacert.pem|ca-bundle*.pem) return 0;; esac
  case "$b" in
    *.pem|*.key|*.p12|*.pfx|*.jks|*.keystore|*.p8|*.ppk)
      rule=private-key; echo "Blocked: $b looks like a private key or keystore and is off-limits unless the user explicitly authorizes. Use a *.example placeholder, or reference the key by path from config." >&2; exit 2;;
  esac
}
# These two judge only Claude Code's file tools by tool_name: the other tools' wrapper (.agents/hooks/factory-guard.sh) passes
# records without a tool_name (and always with content), so a Gemini read_file of .claude/settings.json is not an edit.
tool_is() { local n; for n in "$@"; do [ "$n" = "$tool" ] && return 0; done; return 1; }
check_path "$f"
tool=$(printf '%s' "$in" | jq -r '.tool_name // .toolName // empty' | tr '[:upper:]' '[:lower:]')
if [ -n "$f" ]; then
  tool_is read edit write multiedit notebookedit && key_guard "$f"
  tool_is edit write multiedit notebookedit && kit_guard "$f"
fi
# Grep's glob names files too: a glob aimed at .env or a key must not slip past the path check.
g=$(printf '%s' "$in" | jq -r '.tool_input.glob // empty' | tr '[:upper:]' '[:lower:]'); g=${g//\\//}
if [ -n "$g" ]; then
  check_path "$g"
  case "$g" in */.ssh/*|.ssh/*|.ssh) rule=ssh-glob; echo "Blocked: a glob into .ssh is off-limits." >&2; exit 2;; esac
  case "${g##*/}" in
    *.example|*.sample|*.template) ;;
    .env\**|.en\?*|.e\?v*|.e\*|*.env|.envrc*|*\{*env*|*\[*env*|*\[*en\]*|.\[*|.e\[*|.en\[*|id_rsa|id_rsa.*|id_rsa\*|id_dsa*|id_ecdsa*|id_ed25519*|id_\*) rule=env-glob; echo "Blocked: a glob aimed at .env or key files is off-limits." >&2; exit 2;;
  esac
fi
# Grep path + glob together: the glob is relative to the path, so judge the joined path (path ~/.docker, glob config.json),
# and a glob that can match a credential file name searched from a home directory, an ancestor of one or its .config
# (path ~, glob **/.npmrc or *.json) is blocked too. Brace alternatives ({a,b}) are treated as a wildcard.
if [ -n "$g" ] && [ -n "$f" ]; then
  check_path "${f%/}/$g"
  pl=$(printf '%s' "$f" | tr '[:upper:]' '[:lower:]'); norm_path "$pl"; pl=$np
  while case "$pl" in ?*/) true;; *) false;; esac; do pl=${pl%/}; done
  homeish=0
  is_home "$pl" && homeish=1
  case "$pl" in /|/home|/users|?:|?:/users|*/.config) homeish=1;; esac
  case "$home_lc/" in "$pl"/*) homeish=1;; esac
  if [ "$homeish" = 1 ]; then
    gb=${g##*/}; gb=${gb//\{*\}/*}
    for n in .npmrc config config.json credentials .netrc .pgpass .git-credentials gradle.properties .pypirc \
             application_default_credentials.json credentials.db access_tokens.db adc.json id_rsa id_ed25519 id_ecdsa id_dsa; do
      # shellcheck disable=SC2254  # $gb is deliberately a pattern here
      case "$n" in $gb) rule=credential-glob; echo "Blocked: this Grep glob ($g) can match the credential file $n under a home directory ($f); search the project instead." >&2; exit 2;; esac
    done
  fi
fi
# A symlink must not smuggle a secret path past the name check: judge the resolved target too.
if [ -n "$f" ]; then   # always resolve: a symlinked directory (~/.aws -> elsewhere) hides the name too
  tgt=$(readlink -f "$f" 2>/dev/null || realpath "$f" 2>/dev/null || true)   # no-op on old macOS lacking both
  [ -n "$tgt" ] && [ "$tgt" != "$f" ] && { check_path "${tgt//\\//}"; tool_is read edit write multiedit notebookedit && key_guard "${tgt//\\//}"; tool_is edit write multiedit notebookedit && kit_guard "${tgt//\\//}"; }
fi
# env_dump <command>: block commands that print the whole environment (env, printenv, export -p, declare -x, bare declare,
# typeset or set, npm/yarn run env) or a secret-named variable (printenv GITHUB_TOKEN), and commands whose job is to print
# a credential (gh auth token, gh auth status --show-token, gcloud auth print-access-token / print-identity-token,
# kubectl config view --raw): tokens would land in the transcript.
# Judged per simple command (split on ; & | ( ) < > ` and newlines), by the command word only, so text that merely mentions
# env or printenv (grep printenv README.md, git commit -m "document env") is not blocked. Allowed: env FOO=1 cmd, env -u X
# cmd, printenv PATH, set -e, set -euo pipefail, declare -a/-f, kubectl config view (redacted by default).
# npm run env is blocked: npm's built-in env script prints the whole environment (a project script named env is rare;
# run it by its own name, or under another script name).
env_filter_ok() { # env_filter_ok <command>: 0 for the narrow filtered-dump forms
  local c=$1 fp up tail names
  case "$c" in *$'\n'*|*$'\r'*) return 1;; esac
  tail="([[:space:]]*\|[[:space:]]*(sort|head|tail|wc|uniq)([[:space:]]+-[A-Za-z0-9]+)*)*[[:space:]]*\$"
  names="^[[:space:]]*(env|printenv)[[:space:]]*\|[[:space:]]*cut[[:space:]]+-d[[:space:]]*['\"]?=['\"]?[[:space:]]+-f[[:space:]]*1[[:space:]]*(\|[[:space:]]*(grep|egrep)([[:space:]]+-[iwxcqnvE]+)*[[:space:]]+['\"]?[A-Za-z0-9_^\$.*]+['\"]?)?"
  if printf '%s\n' "$c" | grep -Eq "${names}${tail}"; then return 0; fi
  fp=$(printf '%s\n' "$c" | sed -nE "s/^[[:space:]]*(env|printenv)[[:space:]]*\|[[:space:]]*(grep|egrep)([[:space:]]+-[iwxcqnE]+)*[[:space:]]+['\"]?(\^[A-Za-z0-9_]+=|[A-Za-z0-9_]+)['\"]?${tail}/\4/p")
  [ -n "$fp" ] || return 1
  up=$(printf '%s' "$fp" | tr '[:lower:]' '[:upper:]')
  case "$up" in
    \^*) up=${up#^}; up=${up%=}
      printf '%s\n' "$up" | grep -Eq 'TOKEN|SECRET|PASSW|KEY|CREDENTIAL|AUTH|PRIVATE|COOKIE|SESSION|(^|_)PAT($|_)|DSN|API' && return 1
      return 0;;
    PATH|HOME|SHELL|LANG|LC_ALL|PWD|USER|TERM|EDITOR|TZ|NODE_ENV|GOPATH|VIRTUAL_ENV) return 0;;
  esac
  return 1
}
env_dump() {
  local seg w a only_dash args rest fp
  # Filtered dumps that stay allowed (round 7b), only when the WHOLE command is one line holding just the pipe (optionally | sort|head|tail|wc|uniq):
  #  - names only: `env | cut -d= -f1 | grep NAME` (the values are cut off, so any name pattern is fine);
  #  - `env | grep -i PATH`, `printenv | grep ^HOME=`: grep flags only -i -w -x -c -q -n -E, and ONE pattern that is either an anchored
  #    ^NAME= (NAME not secret-ish) or a plain word from a short allowlist of non-secret names (PATH HOME SHELL LANG LC_ALL PWD USER TERM
  #    EDITOR TZ NODE_ENV GOPATH VIRTUAL_ENV). No `|` in the pattern, no other word: `env | grep -i aws` and `grep -E 'A|E|O'` print values.
  env_filter_ok "$1" && return 0
  while IFS= read -r seg; do
    set -f; set -- $seg; set +f
    while [ $# -gt 0 ]; do   # skip assignments and wrappers: FOO=1 sudo command env
      case "$1" in *=*|sudo|command|builtin|exec|nohup|time|'$'|'{'|'!') shift;; *) break;; esac
    done
    [ $# -gt 0 ] || continue
    w=${1//[\"\'\\]/}; w=${w##*/}; shift
    rest=" $* "; rest=${rest//[\"\']/}
    case "$w" in
      gh) case "$rest" in " auth token "*|" auth status "*"--show-token "*|" auth status "*"-t "*) ;; *) continue;; esac
          tok_print "gh auth token";;
      gcloud) case "$rest" in *" auth "*"print-access-token "*|*" auth "*"print-identity-token "*) ;; *) continue;; esac
          tok_print "gcloud auth print-*-token";;
      kubectl) case "$rest" in *" config view "*"--raw "*|*" config view "*"--raw=true "*) ;; *) continue;; esac
          tok_print "kubectl config view --raw";;
      npm|yarn) case "$rest" in " run env "|" run-script env ") ;; *) continue;; esac;;
      env|printenv|export|declare|typeset|set) ;;
      *) continue;;
    esac
    only_dash=1; args=""
    for a in "$@"; do
      a=${a//[\"\']/}
      case "$a" in -*) args="$args${a#-}";; '#'*) break;; *) only_dash=0; break;; esac
    done
    case "$w" in
      env|export) [ "$only_dash" = 1 ] || continue;;
      set) [ $# -eq 0 ] || continue;;
      declare|typeset) [ "$only_dash" = 1 ] || continue; [ $# -eq 0 ] || case "$args" in *x*|*p*) ;; *) continue;; esac;;
      printenv)
        if [ "$only_dash" = 0 ]; then
          printf '%s\n' "$@" | tr '[:lower:]' '[:upper:]' | grep -Eq 'TOKEN|SECRET|PASSW|KEY|CREDENTIAL|AUTH|PRIVATE|COOKIE|SESSION|_PAT($|_)|DSN' || continue
        fi;;
    esac
    rule=env-dump; echo "Blocked: this prints environment variables ($w), which can hold tokens and keys, into the transcript. Print only the non-secret variable you need by name (printenv PATH), list the variable NAMES only with env | cut -d= -f1 | grep NAME, or check that a secret is set without printing it ([ -n \"\$GITHUB_TOKEN\" ] && echo set). If the command only mentions env in text (a PR body or commit message), write the text to a file and pass it with gh pr create --body-file or git commit -F." >&2; exit 2
  done <<EOF
$(printf '%s\n' "$1" | tr ';&|()<>`' '\n\n\n\n\n\n\n\n')
EOF
}
tok_print() { # tok_print <what>: block a command that prints a credential
  rule=credential-printer; echo "Blocked: $1 prints a credential into the transcript. Let the tool use it directly (gh, gcloud and kubectl authenticate themselves), or check it works without printing it (gh auth status). If the command only mentions it in text (a PR body or commit message), write the text to a file and pass it with gh pr create --body-file or git commit -F." >&2; exit 2
}
# glob_guard <command>: Bash best-effort for what the word scan cannot see. The command, and the text inside every $(..) and
# backtick pair as its own command, is judged per simple command (split on ; & | ( ) ` and newlines; < and > are split off as
# redirect operators, so cat<.en? works). Expansions ($(..) ${..} $VAR) become a placeholder; quotes and backslashes are then
# removed, and a glob character that was quoted or escaped no longer counts as a glob (cat ".e"* is the glob .e*, grep ".*" f is not).
#  - a reading/copying command (cat head tail grep rg cp mv source . ...; found behind wrappers such as sudo, timeout 5, nice -n 5,
#    xargs, env) or a < > redirect target whose word is a glob that can match .env (.e* .en? .e?v .[e]nv .*) is blocked;
#    so is a word that quote-splitting turns into .env (cat .e"n"v). ls, find, echo are not reading verbs.
#  - the same commands with a word glued to an expansion whose literal part (2+ chars) is a fragment of .env (cat $(echo .e)nv,
#    cat .e$x) are blocked; jq -r ".$k" f is not.
#  - python/node/ruby/perl/php snippets (-c -e -r) that split ".env" with quotes, + or spaces (open(".en"+"v")) are blocked.
# Not covered: brace expansion (.{e,x}nv), variables holding the whole name or a name split over two variables ($f$g, set -- .e nv; "$1$2"), interpreter string-building beyond the pattern above, scripts in files or heredocs, eval, base64 and the like.
glob_guard() {
  local ph nb c all work inner i seg w t t2 b n nr verb reading wr
  local verbs=" cat tac less more head tail nl od xxd hexdump strings base64 grep egrep fgrep rg ag cp mv source . bat sort uniq cut paste awk sed diff jq "
  local wraps=" sudo doas command builtin exec nohup time env nice ionice timeout xargs stdbuf setsid then do else elif if while until ! { } \$ "
  local -a ws rs cand
  ph=$(printf '\001'); nb=$(printf '\002')
  if printf '%s\n' "$1" | grep -Eq '(^|[^A-Za-z0-9_./-])(python[0-9.]*|node|nodejs|ruby|perl|php|deno|bun)[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*[cepr]([[:space:]=]|$)' &&
     printf '%s\n' "$1" | grep -Eiq "\\.['\"+ ]+e['\"+ ]*n['\"+ ]*v([^A-Za-z0-9_]|\$)|\\.['\"+ ]*e['\"+ ]+n['\"+ ]*v([^A-Za-z0-9_]|\$)|\\.['\"+ ]*e['\"+ ]*n['\"+ ]+v([^A-Za-z0-9_]|\$)"; then
    rule=env-obfuscation; echo "Blocked: this interpreter snippet builds the name .env from pieces; .env files are off-limits (the user must handle .env themselves)." >&2; exit 2
  fi
  # the text inside each $(..) and backtick pair is a command of its own (innermost first, three levels deep)
  all=$1; work=$1
  for i in 1 2 3; do
    inner=$(printf '%s\n' "$work" | grep -oE '\$\([^()]*\)|`[^`]*`')
    [ -n "$inner" ] || break
    all=$all$'\n'$(printf '%s\n' "$inner" | sed -E -e 's/^\$\(//' -e 's/\)$//' -e 's/^`//' -e 's/`$//')
    work=$(printf '%s\n' "$work" | sed -E -e 's/\$\([^()]*\)/X/g' -e 's/`[^`]*`/X/g')
  done
  c=$(printf '%s\n' "$all" | sed -E -e 's/""//g' -e "s/''//g" -e 's/\$\([^()]*\)/'"$ph"'/g' -e 's/\$\([^()]*\)/'"$ph"'/g' -e 's/`[^`]*`/'"$ph"'/g' \
    -e 's/\$\{[^}]*\}/'"$ph"'/g' -e 's/\$[A-Za-z_][A-Za-z0-9_]*/'"$ph"'/g' \
    -e 's/\\([*?[])/'"$nb"'/g' \
    -e ':d' -e 's/^(([^"]*"[^"]*")*[^"]*"[^"]*)[*?[]([^"]*")/\1'"$nb"'\3/' -e 'td' \
    -e ':s' -e "s/^(([^']*'[^']*')*[^']*'[^']*)[*?[]([^']*')/\\1$nb\\3/" -e 'ts' \
    -e 's/["'"'"'\\]//g' | tr ';&|()`' '\n\n\n\n\n\n' | sed -E 's/[<>]+/ & /g')
  while IFS= read -r seg; do
    case "$seg" in *"$ph"*|*\**|*\?*|*\[*|*[eE][nN][vV]*) ;; *) continue;; esac   # nothing to judge in this segment
    ws=(); rs=(); nr=0
    set -f; set -- $seg; set +f
    for t in "$@"; do
      case "$t" in *[!\<\>]*) if [ "$nr" = 1 ]; then rs+=("$t"); nr=0; else ws+=("$t"); fi;; *) nr=1;; esac
    done
    # the command word: skip assignments; behind a wrapper (sudo -u x, timeout 5, nice -n 5, xargs -0) the first reading verb
    verb=""; reading=0; wr=0
    for t in ${ws[@]+"${ws[@]}"}; do
      if [ "$wr" = 0 ]; then
        case "$t" in *=*) continue;; esac
        w=${t##*/}; case "$w" in *[A-Z]*) w=$(printf '%s' "$w" | tr '[:upper:]' '[:lower:]');; esac
        verb=$w; case "$wraps" in *" $w "*) wr=1; continue;; esac
        break
      else
        w=${t##*/}; case "$w" in *[A-Z]*) w=$(printf '%s' "$w" | tr '[:upper:]' '[:lower:]');; esac
        case "$verbs" in *" $w "*) verb=$w; break;; esac
      fi
    done
    case "$verbs" in *" $verb "*) reading=1;; esac
    cand=(${rs[@]+"${rs[@]}"}); [ "$reading" = 1 ] && cand+=(${ws[@]+"${ws[@]}"})
    for t in ${cand[@]+"${cand[@]}"}; do
      case "$t" in
        *"$ph"*)
          t2=${t//"$ph"/}
          if [ "${#t2}" -ge 2 ]; then case ".env" in *"$t2"*) rule=env-obfuscation; echo "Blocked: a command word is built from an expansion plus a fragment of .env ($t), which looks like a way to reach .env; .env files are off-limits (the user must handle .env themselves). Name the file you need literally. Note this check is a best-effort text match: it catches only some forms (cat .e\$x, cat \${f}nv) and cannot see others (a name split over two variables, set -- .e nv, an interpreter building the string), so a command that passes is not proof it is safe; the real boundary for secret files is the sandbox mask (docs/sandbox.md)." >&2; exit 2;; esac; fi
          continue;;
      esac
      case "$t" in .[eE][nN][vV]*|*/.[eE][nN][vV]*) BASH_CTX=1 check_path "$t";; esac   # .e"n"v, .en\v: quotes already stripped
      b=${t##*/}
      case "$b" in *[\*\?\[]*) ;; *) continue;; esac
      case "$b" in .*|\[.\]*) ;; *) continue;; esac
      for n in .env .env.local .env.production .envrc; do
        # shellcheck disable=SC2254  # $b is deliberately a pattern here
        set -f; case "$n" in $b) set +f; rule=env-glob; echo "Blocked: the glob $t can expand to $n; .env files are off-limits (the user must handle .env themselves). Name the file you need explicitly." >&2; exit 2;; esac; set +f
      done
    done
  done <<GGEOF
$c
GGEOF
}
# build_guard <command>: two cheap gaps of glob_guard in the default mode.
#  - a command substitution whose printf builds a dotenv name from octal/hex escapes or %s pieces ($(printf "\056env"),
#    $(printf '%s%s' . env), x=$(printf '\x2eenv'); cat "$x"): the printf is run here as a pure builtin on its literal arguments
#    (no expansion) and the decoded text is judged; denied only when a .env-like file exists in the project (payload cwd, hook cwd,
#    CLAUDE_PROJECT_DIR; find depth <= 3), so a printf of any other text, or in a tree without .env files, passes.
#  - a for loop over a dot-glob that can match .env (.e* .en? .[e]nv .*) whose command holds a reading verb (for f in .e*; do cat $f; done).
# Not covered: other ways to build the name (brace expansion, variables, interpreters) and printf with its own expansions as arguments.
build_guard() {
  local inner dec a f w d found=0 reads v n verbs=" cat tac less more head tail nl od xxd hexdump strings base64 grep egrep fgrep rg ag cp mv source bat sort uniq cut paste awk sed diff jq tar zip "
  local -a pa
  while IFS= read -r inner; do
    [ -n "$inner" ] || continue
    inner=${inner#\$(}; inner=${inner%)}; inner=${inner#\`}; inner=${inner%\`}
    inner=${inner#"${inner%%[![:space:]]*}"}   # $( printf ...)
    case "$inner" in command[[:space:]]*|builtin[[:space:]]*) inner=${inner#*[[:space:]]}; inner=${inner#"${inner%%[![:space:]]*}"};; esac   # $(command printf ...)
    case "$inner" in *\$*|*\`*) continue;; esac
    # a huge width or precision (%2000000000s) would make this printf allocate and print that much: such a format is not judged
    printf '%s\n' "$inner" | grep -Eq '%[^a-zA-Z%]*(\*|[0-9]{3,}|[7-9][0-9]|6[5-9])' && continue
    pa=(); set -f
    # shellcheck disable=SC2206  # word splitting of the literal printf arguments is the point; quotes are removed by hand
    for a in ${inner#printf}; do a=${a//[\"\']/}; pa+=("$a"); done
    set +f
    [ "${#pa[@]}" -gt 0 ] || continue
    case "${pa[0]}" in -*) pa=("${pa[@]:1}");; esac
    [ "${#pa[@]}" -gt 0 ] || continue
    dec=$(printf -- "${pa[0]}" "${pa[@]:1}" 2>/dev/null | head -c 4096 | tr '[:upper:]' '[:lower:]')
    case "${dec##*/}" in .env*|*.env|.|.e|.en) ;; *) continue;; esac   # the file name part: process.env.X is not a dotenv name
    for d in "$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null)" "$PWD" "${CLAUDE_PROJECT_DIR:-}"; do
      [ -n "$d" ] && [ -d "$d" ] || continue
      f=$(find "$d" -maxdepth 3 \( -name node_modules -o -name .git \) -prune -o -type f \( -name .env -o -name '.env.*' -o -name '*.env' -o -name .envrc \) ! -name '*.example' ! -name '*.sample' ! -name '*.template' -print -quit 2>/dev/null)
      [ -n "$f" ] && found=1 && break
    done
    if [ "$found" = 1 ]; then
      rule=env-printf-build; echo "Blocked: printf builds a .env file name at run time ($(san "$dec")) and a .env-like file exists in the project; .env files are off-limits (the user must handle .env themselves). Name the file you need explicitly." >&2; exit 2
    fi
  done < <(printf '%s\n' "$1" | grep -oE '\$\([[:space:]]*((command|builtin)[[:space:]]+)?printf[[:space:]][^()]*\)|`[[:space:]]*((command|builtin)[[:space:]]+)?printf[[:space:]][^`]*`')
  # for NAME in WORDS; do ... : a dot-glob that can match .env, with a reading verb in the command
  if printf '%s\n' "$1" | grep -Eq '(^|[;&|(`[:space:]])for[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]+in[[:space:]]'; then
    reads=0; set -f; for w in $(printf '%s\n' "$1" | tr ';&|()`<>' '          '); do v=${w##*/}; case "$verbs" in *" $v "*) reads=1; break;; esac; done; set +f
    if [ "$reads" = 1 ]; then
      while IFS=$'\t' read -r lv inner; do
        printf '%s\n' "$1" | grep -Eq '\$\{?'"$lv"'([^A-Za-z0-9_]|$)' || continue   # the loop variable is never expanded: nothing is read through it
        set -f
        for w in $inner; do
          case "$w" in *[\"\'\\\$]*) continue;; esac
          w=${w##*/}   # ./.e* and dir/.e*
          case "$w" in .*) ;; *) continue;; esac
          case "$w" in *[\*\?\[]*) ;; *) continue;; esac
          for n in .env .env.local .envrc; do
            # shellcheck disable=SC2254  # $w is deliberately a pattern here
            case "$n" in $w) set +f; rule=env-glob-loop; echo "Blocked: a for loop over the glob $w can reach $n and feeds a reader; .env files are off-limits (the user must handle .env themselves). Name the files you need explicitly." >&2; exit 2;; esac
          done
        done
        set +f
      done < <(printf '%s\n' "$1" | grep -oE '(^|[;&|(`[:space:]])for[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]+in[[:space:]]+[^;&|)]*' | sed -E 's/^[;&|(`[:space:]]?for[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)[[:space:]]+in[[:space:]]+/\1\t/')
    fi
  fi
}
# secret_exists: 0 when a .env-like file (not .example/.sample/.template) exists within depth 3 of the payload cwd, the hook cwd or CLAUDE_PROJECT_DIR
secret_exists() {
  local d f
  for d in "$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null)" "$PWD" "${CLAUDE_PROJECT_DIR:-}"; do
    [ -n "$d" ] && [ -d "$d" ] || continue
    f=$(find "$d" -maxdepth 3 \( -name node_modules -o -name .git \) -prune -o -type f \( -name .env -o -name '.env.*' -o -name '*.env' -o -name .envrc \) ! -name '*.example' ! -name '*.sample' ! -name '*.template' -print -quit 2>/dev/null)
    [ -n "$f" ] && return 0
  done
  return 1
}
# expand_guard <command>: two more default-mode gaps next to build_guard.
#  - brace expansion: in a command with a reading verb, every unquoted word like .e{n,n}v or .{e,x}nv is expanded here (bounded, only
#    words of [A-Za-z0-9_.,{}/~*?-], so nothing is evaluated that could run code) and each result judged as a file name; one that is a
#    secret name (.env, .env.local, .envrc, a key file) denies. cat file{1,2}.txt expands to ordinary names and passes.
#  - cat $(ls -a | grep ^.env), cat `ls -A`, cat $(git ls-files -o): a reading verb fed by a substitution of ls -a/-A, ls with a dot
#    glob, or git ls-files -o/-i/--others/--ignored lists hidden or ignored names, so it is denied when a .env-like file exists in
#    the project (find depth <= 3). Plain ls, ls *.txt and git ls-files (tracked names) pass; find substitutions are judged by exfil_guard.
expand_guard() {
  local w w2 v reads=0 x b n e verbs=" cat tac less more head tail nl od xxd hexdump strings base64 grep egrep fgrep rg ag cp mv source . bat sort uniq cut paste awk sed diff jq tar zip " cnt=0 ng
  local -a ex
  local lsw='(command[[:space:]]+|builtin[[:space:]]+|exec[[:space:]]+|env[[:space:]]+|sudo[[:space:]]+|\\)*(/[A-Za-z/]*/)?'
  set -f
  for w in $(printf '%s\n' "$1" | tr ';&|()`<>' '          '); do v=${w##*/}; case "$verbs" in *" $v "*) reads=1; break;; esac; done
  if [ "$reads" = 1 ]; then
    for w in $(printf '%s\n' "$1" | tr ';&|()`<>' '          '); do
      case "$w" in *\{*\}*) ;; *) continue;; esac
      case "$w" in *[!A-Za-z0-9_.,{}/~*?-]*) continue;; esac
      case "$w" in *,*|*..*) ;; *) continue;; esac
      cnt=$((cnt+1))
      if [ "$cnt" -gt 20 ]; then set +f; rule=env-brace-expansion; echo "Blocked: too many brace expansions in one command to judge (over 20); .env files are off-limits (the user must handle .env themselves). Split the command or name the files literally." >&2; exit 2; fi
      # a {a..b} range is never evaluated (it can be huge): it becomes * and the word is judged as a glob (.e{n..n}v -> .e*v, which can be .env)
      w2=$(printf '%s' "$w" | sed -E 's/\{[^{},]*\.\.[^{},]*\}/*/g')
      case "$w2" in *\{*\}*) ;; *) w2=${w2//\{/}; w2=${w2//\}/}
          b=$(printf '%s' "${w2##*/}" | tr '[:upper:]' '[:lower:]')
          if secret_path "$w2"; then set +f; rule=env-brace-expansion; echo "Blocked: the brace expansion $w produces $(san "$w2"), a secret file name; .env files are off-limits (the user must handle .env themselves). Name the file you need literally." >&2; exit 2; fi
          case "$b" in .*[\*\?\[]*) for n in .env .env.local .envrc; do case "$n" in $b) set +f; rule=env-brace-expansion; echo "Blocked: the brace expansion $w can expand to $n; .env files are off-limits (the user must handle .env themselves). Name the file you need literally." >&2; exit 2;; esac; done;; esac
          continue;; esac
      ng=${w2//[!\{]/}
      if [ "${#ng}" -gt 4 ] || [ "${#w2}" -gt 120 ]; then set +f; rule=env-brace-expansion; echo "Blocked: the brace expansion $w has too many groups or is too long to judge (over 4 groups or 120 characters); .env files are off-limits (the user must handle .env themselves). Name the files you need literally." >&2; exit 2; fi
      ex=(); while IFS= read -r x; do ex+=("$x"); done < <(eval "printf '%s\n' $w2" 2>/dev/null | head -n 257)
      if [ "${#ex[@]}" -gt 256 ]; then set +f; rule=env-brace-expansion; echo "Blocked: the brace expansion $w expands to more than 256 words, too many to judge; .env files are off-limits (the user must handle .env themselves). Name the files you need literally." >&2; exit 2; fi
      for x in ${ex[@]+"${ex[@]}"}; do
        b=$(printf '%s' "${x##*/}" | tr '[:upper:]' '[:lower:]')
        if secret_path "$x"; then
          set +f; rule=env-brace-expansion; echo "Blocked: the brace expansion $w produces $(san "$x"), a secret file name; .env files are off-limits (the user must handle .env themselves). Name the file you need literally." >&2; exit 2
        fi
        case "$b" in .*[\*\?\[]*) for n in .env .env.local .envrc; do case "$n" in $b) set +f; rule=env-brace-expansion; echo "Blocked: the brace expansion $w can expand to $n; .env files are off-limits (the user must handle .env themselves). Name the file you need literally." >&2; exit 2;; esac; done;; esac
      done
    done
  fi
  set +f
  if [ "$reads" = 1 ] && printf '%s\n' "$1" | grep -Eq "(\\\$\\(|\`)[[:space:]]*(${lsw}ls([[:space:]]+-[A-Za-z0-9]+)*[[:space:]]+(-[A-Za-z0-9]*[aA][A-Za-z0-9]*|--all|--almost-all)([[:space:]]|[)\`|;&]|\$)|${lsw}ls[^|;&)\`]*[[:space:]]\\.[*?[]|(command[[:space:]]+)?git([[:space:]]+-C[[:space:]]+[^[:space:]]+)*[[:space:]]+ls-files[^|;&)\`]*([[:space:]]-[A-Za-z]*[oi][A-Za-z]*([[:space:]]|[)\`]|\$)|--others|--ignored))" && secret_exists; then
    rule=env-list-substitution; echo "Blocked: a command substitution lists hidden or ignored file names (ls -a, git ls-files -o) and feeds a reader while a .env-like file exists in the project; .env files are off-limits (the user must handle .env themselves). Name the files you need literally, or list with plain ls / git ls-files (tracked files)." >&2; exit 2
  fi
}
# secret_path <path>: 0 when the path names a secret file by the same matchers as the file tools: .env* (not
# .example/.sample/.template), private keys (*.pem *.key ... but not *.pub.pem, *.crt, CA bundles), id_rsa and the credential files.
# Only exit status 2 (a deny) from check_path / key_guard is a hit: ordinary config such as a project .npmrc returns 1 there.
secret_path() {
  local rc
  ( NO_TRACK_EXEMPT=1; check_path "$1" ) >/dev/null 2>&1; rc=$?; [ "$rc" = 2 ] && return 0
  ( key_guard "$1" ) >/dev/null 2>&1; rc=$?; [ "$rc" = 2 ] && return 0
  return 1
}
# san <text>: a name safe to print (control characters removed, shell-quoted), for stderr messages
san() { local s; s=$(printf '%s' "$1" | tr -d '[:cntrl:]'); printf '%q' "$s"; }
# cg_resolve <base dir> <word>: prints the absolute directory <word> names from <base>, or fails (unset $VAR, quoted spaces, missing dir).
cg_resolve() {
  local d=$2 r
  case "$d" in '~') d=${HOME:-};; '~/'*) d=${HOME:-}/${d#\~/};; esac
  case "$d" in ''|*'$'*|*$'\003'*) return 1;; esac
  r=$( CDPATH= cd -P -- "$1" 2>/dev/null && CDPATH= cd -P -- "$d" 2>/dev/null && pwd -P ) || return 1
  [ -n "$r" ] || return 1
  printf '%s\n' "${r##*$'\n'}"   # last line only
}
# cg_unquote <command>: sets UQ to the command with quote state tracked (' and ", backslash escapes): a quoted span that holds
# whitespace or a shell operator (; & | ( ) < > `) becomes one placeholder (\003) so its text cannot split the command or pose as a
# git word; other quoted spans lose their quotes ("push" -> push, g''it -> git); operators outside quotes are left for the splitter.
# A double-quoted span holding $( or a backtick is kept as is (it runs). UQ_HID=1 when a placeholder replaced a span that follows
# -c / eval and names git (bash -c 'git commit'): the callers then re-judge the quote-stripped text.
cg_unquote() {
  local s=$1 out="" i=0 n j ch q c2 span pv nx ph=$'\003' wsops=$' \t\n;&|()<>`'
  UQ_HID=0
  case "$s" in *[\"\'\\]*) ;; *) UQ=$s; return 0;; esac
  n=${#s}
  while [ "$i" -lt "$n" ]; do
    ch=${s:i:1}
    case "$ch" in
      \\) i=$((i+1)); nx=${s:i:1}
        case "$nx" in ''|$'\n') ;; ' '|$'\t'|';'|'&'|'|'|'('|')'|'<'|'>'|'`') out+=$ph;; *) out+=$nx;; esac;;
      \'|\")
        q=$ch; j=$((i+1))
        while [ "$j" -lt "$n" ]; do
          c2=${s:j:1}
          if [ "$q" = '"' ] && [ "$c2" = '\' ]; then j=$((j+2)); continue; fi
          [ "$c2" = "$q" ] && break
          j=$((j+1))
        done
        [ "$j" -le "$n" ] || j=$n
        span=${s:i+1:j-i-1}
        if [ -z "$span" ]; then
          pv=${out: -1}; nx=${s:j+1:1}
          case "$wsops" in *"$pv"*) case "$wsops" in *"$nx"*) out+=$ph;; esac;; esac   # an empty argument ("") stays one; g''it vanishes
        elif [ "$q" = '"' ] && case "$span" in *'$('*|*'`'*) true;; *) false;; esac; then
          out+=$span
        else
          case "$span" in
            *[[:space:]\;\&\|\(\)\<\>\`]*)
              out+=$ph
              case " $span " in *[!A-Za-z0-9_./-]git[!A-Za-z0-9_./-]*) case " $out" in *" -c "$ph|*" -lc "$ph|*" -cl "$ph|*" -ic "$ph|*" eval "$ph) UQ_HID=1;; esac;; esac;;
            *) out+=$span;;
          esac
        fi
        i=$j;;
      *) out+=$ch;;
    esac
    i=$((i+1))
  done
  UQ=$out
}
cg_segs() { printf '%s\n' "$1" | tr ';&|()`' '\n\n\n\n\n\n'; }
cg_adddir() { local x; for x in ${CG_DIRS[@]+"${CG_DIRS[@]}"}; do [ "$x" = "$1" ] && return 0; done; CG_DIRS+=("$1"); }
# commit_guard <command>: block `git commit` (also -a/-am/--amend, a pathspec) while the index, the tracked changes a commit would take
# (-a, a pathspec) or, when the same command also stages (git add/rm/mv/stash/checkout/restore/switch, update-index --add,
# apply --index, xargs git add, a non-literal or directory pathspec), the untracked-not-ignored and modified paths hold a
# secret-shaped path (with add -f also the ignored ones), and `git add -f/--force` of one (an ignored .env is otherwise never
# staged). The repositories checked are the union of the payload cwd, the hook cwd and every directory a `cd DIR` / `git -C DIR`
# word resolves to (subshells, popd, cd -, bare cd and $(cd ..) are not modelled, so every candidate is scanned; an unresolvable
# DIR falls back to the cwd). Quotes are tracked (see cg_unquote); when nothing was recognised but the command still has a git word
# followed by commit, the scan is broad. Judged per simple command like push_guard. Reads only path names (git diff/ls-files -z),
# never contents. A git error (not a repository, ...) allows: git itself then fails too. Not covered: git aliases from config
# files (only `git -c alias.x=...` is seen), paths staged by an earlier tool call that are then changed again by a script, secrets
# inside ordinary files, commits hidden behind eval or a variable.
commit_guard() {
  local pcwd i d flat
  flat=${1//[\"\'\\]/}
  case "$flat" in *git*) ;; *) return 0;; esac   # cheap skip: no git word, even through g''it
  CG_BROAD=0; CG_FORCE=0; CG_NAMED=""; CG_B=(); CG_A=(); CG_P=(); CG_DIRS=(); CG_SEEN=0; CG_ECHO=0; CG_XARGS=0
  pcwd=$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null)
  d=$(cg_resolve "$PWD" "${pcwd:-.}") || d=$(cg_resolve "$PWD" .) || d=$PWD
  CG_CUR=$d; cg_adddir "$d"
  d=$(cg_resolve "$PWD" .) || d=$PWD; cg_adddir "$d"
  cg_unquote "$1"
  commit_pass "$UQ"
  if [ "$UQ_HID" = 1 ] || [ "$CG_SEEN" = 0 ]; then CG_CUR=${CG_DIRS[0]}; commit_pass "$flat"; fi
  if [ "${#CG_B[@]}" = 0 ] && [ "$CG_ECHO" = 0 ] && printf '%s\n' "$flat" | grep -Eq '(^|[^A-Za-z0-9_.-])git([[:space:]]+[^;&|]*)?[[:space:]]commit([^A-Za-z0-9_-]|$)'; then
    CG_BROAD=1; CG_B+=("${CG_DIRS[0]}"); CG_A+=(1); CG_P+=("")   # fail closed: a commit we could not parse
  fi
  [ "${#CG_B[@]}" -gt 0 ] || return 0
  if [ -n "$CG_NAMED" ]; then
    rule=git-add-secret; echo "Blocked: git add of a secret-shaped path ($(san "$CG_NAMED")) in the same command as git commit; .env files, private keys and credential files must not be committed. The user must handle them themselves." >&2; exit 2
  fi
  i=0; while [ "$i" -lt "${#CG_B[@]}" ]; do
    for d in "${CG_DIRS[@]}"; do cg_scan "$d" "${CG_A[$i]}" "${CG_P[$i]}"; done
    i=$((i+1))
  done
}
commit_pass() {
  local seg w arg xg
  while IFS= read -r seg; do
    case "$seg" in *git*|*cd*|*pushd*) ;; *) continue;; esac
    case "$seg" in *git*) CG_SEEN=1;; esac
    seg=${seg//[\"\'\\]/}
    set -f; set -- $seg; set +f
    case "${1:-}" in echo|printf) CG_ECHO=1; continue;; esac
    case "${1:-}" in cd|pushd)
      shift; arg=""
      while [ $# -gt 0 ]; do case "$1" in -) arg=-; break;; -*) shift;; *) arg=$1; break;; esac; done
      if [ "$arg" = - ]; then :
      elif [ -z "$arg" ]; then if w=$(cg_resolve "${HOME:-/}" .); then CG_CUR=$w; cg_adddir "$w"; fi
      elif w=$(cg_resolve "$CG_CUR" "$arg"); then CG_CUR=$w; cg_adddir "$w"; fi
      continue;;
    esac
    xg=0
    while [ $# -gt 0 ]; do
      w=${1##*/}; shift
      [ "$w" = xargs ] && xg=1
      if [ "$w" = git ]; then CG_XARGS=$xg; commit_guard_args "$@"; fi
    done
  done <<CGEOF
$(cg_segs "$1")
CGEOF
}
# cg_scan <dir> <all 0|1> <pathspec words, newline separated, or empty>: exits 2 when a secret-shaped path would be committed
cg_scan() {
  local base=$1 all=$2 ps=$3 nl f hit="" top w
  local -a g pa
  g=(git -c core.hooksPath=/dev/null -c core.fsmonitor= -c diff.relative=false -C "$base")
  top=$("${g[@]}" rev-parse --show-toplevel 2>/dev/null) || return 0   # not a repository: git itself will fail
  [ -n "$top" ] || return 0
  nl=$(mktemp "${TMPDIR:-/tmp}/secret-guard.XXXXXX" 2>/dev/null) || { rule=git-commit-secret; echo "Blocked: the secret guard could not create a temporary file to check what git commit would include (is TMPDIR writable?)." >&2; exit 2; }
  pa=()
  if [ -n "$ps" ]; then
    set -f; local IFS=$'\n'; for w in $ps; do pa+=("$w"); done; unset IFS; set +f
    for w in ${pa[@]+"${pa[@]}"}; do case "$w" in *$'\003'*|*'$'*) pa=(); break;; esac; done
  fi
  {
    "${g[@]}" diff --cached --name-only -z --diff-filter=d --no-renames 2>/dev/null
    if [ "$all" = 1 ] || [ "$CG_BROAD" = 1 ] || [ -n "$ps" ]; then
      if [ "$all" = 1 ] || [ "$CG_BROAD" = 1 ] || [ "${#pa[@]}" = 0 ]; then "${g[@]}" diff --name-only -z --diff-filter=d --no-renames 2>/dev/null
      else "${g[@]}" diff --name-only -z --diff-filter=d --no-renames -- "${pa[@]}" 2>/dev/null; fi
    fi
    if [ "$CG_BROAD" = 1 ]; then
      "${g[@]}" -C "$top" ls-files -z --others --exclude-standard 2>/dev/null
      [ "$CG_FORCE" = 0 ] || "${g[@]}" -C "$top" ls-files -z --others --ignored --exclude-standard 2>/dev/null
    fi
  } | tr '[:upper:]' '[:lower:]' > "$nl"   # lower-cased once; the matchers lower-case again, which is cheap on the few that pass the filter
  while IFS= read -r -d '' f; do
    # pure-bash pre-filter (a superset of what secret_path can match): thousands of ordinary paths never fork
    case "$f" in
      *.env|*.env.*|.env*|*/.env*|*envrc|*id_rsa|*id_dsa|*id_ecdsa|*id_ed25519|*.pem|*.key|*.p12|*.pfx|*.jks|*.keystore|*.p8|*.ppk|\
      .ssh|.ssh/*|*/.ssh|*/.ssh/*|*/.aws/*|*/.kube/*|*/.docker/*|.aws/*|.kube/*|.docker/*|*.netrc|*.pgpass|*.git-credentials|*gradle.properties|*.pypirc|*.npmrc|\
      *gcloud*|*/proc/*|*environ) ;;
      *) continue;;
    esac
    # judged by absolute path so ~/.aws/credentials-style matchers ($home/.npmrc, */.pgpass, */.kube/config) see the directory
    if secret_path "$top/$f"; then hit=$f; break; fi
  done < "$nl"
  rm -f "$nl"
  if [ -n "$hit" ]; then rule=git-commit-secret; echo "Blocked: git commit would include a secret-shaped path ($(san "$hit"): .env, private key or credential file). Unstage it (git restore --staged -- <path>) and add it to .gitignore; the user must handle such files themselves. Contents were not read." >&2; exit 2; fi
}
commit_guard_args() {
  local a c ch dir=$CG_CUR sub="" alias_n="" alias_v="" all=0 force=0 broad=0 ps="" skip=0 dd=0 w n r p np ph=$'\003'
  while [ $# -gt 0 ]; do   # git global options
    case "$1" in
      -C) if [ -n "${2:-}" ] && r=$(cg_resolve "$dir" "$2"); then dir=$r; cg_adddir "$r"; fi; shift; [ $# -gt 0 ] && shift;;
      -c) case "${2:-}" in alias.*=*) alias_n=${2#alias.}; alias_v=${alias_n#*=}; alias_n=${alias_n%%=*};; esac; shift; [ $# -gt 0 ] && shift;;
      --git-dir|--work-tree|--namespace|--exec-path|--config-env) shift; [ $# -gt 0 ] && shift;;
      -*) shift;;
      *) break;;
    esac
  done
  sub=${1:-}; [ -n "$sub" ] && shift
  if [ -n "$alias_n" ] && [ "$sub" = "$alias_n" ]; then
    case " add rm mv stash checkout restore switch commit push pull fetch status log diff show branch merge rebase reset tag clone init remote config apply update-index " in
      *" $sub "*) case "$alias_v" in commit|commit\ *|'!git commit'*) sub=commit;; esac;;
      *) sub=commit; all=1; CG_BROAD=1;;   # any other alias may expand to a commit that stages: judge it as commit -a, broad
    esac
  fi
  case "$sub" in
    add)
      [ "$CG_XARGS" = 0 ] || broad=1   # xargs git add: the paths come from elsewhere
      for a in "$@"; do
        case "$a" in
          --) break;;
          --*) w=${a#--}; w=${w%%=*}   # long options may be abbreviated (--forc)
            if [ -n "$w" ]; then
              case force in "$w"*) force=1;; esac
              case all in "$w"*) broad=1;; esac
              case update in "$w"*) broad=1;; esac
              case pathspec-from-file in "$w"*) broad=1;; esac
              case pathspec-file-nul in "$w"*) broad=1;; esac
            fi;;
          -*) case "${a#-}" in *f*) force=1;; esac; case "${a#-}" in *[Au]*) broad=1;; esac;;
        esac
      done
      if [ "$force" = 1 ]; then   # -f/--force/-fA/-Af (any short cluster holding f) overrides .gitignore: the human does that
        rule=git-add-force; echo "Blocked: git add -f / --force (also -fA, -Af and any short flag cluster holding f) stages files that .gitignore keeps out, which is how an ignored .env or key ends up in a commit. Agents do not force-add; ask the user to run it themselves (the kit installer prints its own commands). Plain git add <paths>, git add -A and git add . are unaffected." >&2; exit 2
      fi
      np=0; dd=0
      for a in "$@"; do
        if [ "$dd" = 0 ]; then case "$a" in --) dd=1; continue;; -*) continue;; esac; fi
        np=$((np+1))
        case "$a" in /*) p=$a;; *) p=$dir/$a;; esac
        if [ "$force" = 1 ] && secret_path "$p"; then rule=git-add-secret; echo "Blocked: git add -f of a secret-shaped path ($(san "$a")); .env files, private keys and credential files must not be committed. The user must handle them themselves." >&2; exit 2; fi
        case "$a" in .|*/|*[\*\?\[]*|:*|'~'*|*'$'*|*[\{\}]*|*"$ph"*) broad=1;; *) [ ! -d "$p" ] || broad=1; secret_path "$p" && CG_NAMED=$a;; esac
      done
      [ "$np" -gt 0 ] || broad=1
      [ "$broad" = 0 ] || CG_BROAD=1
      [ "$force" = 0 ] || CG_FORCE=1;;
    rm|mv|stash|checkout|restore|switch) CG_BROAD=1;;
    update-index) for a in "$@"; do case "$a" in --a|--ad|--add|--info-only|--cacheinfo|--index-info|--chmod=*) CG_BROAD=1; CG_FORCE=1;; esac; done;;
    apply) for a in "$@"; do case "$a" in --index|--cached|--ind|--inde|--cache|--cache[d]) CG_BROAD=1; CG_FORCE=1;; esac; done;;
    commit)
      for a in "$@"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        if [ "$dd" = 1 ]; then ps="$ps${ps:+$'\n'}$a"; continue; fi
        case "$a" in
          --) dd=1;;
          --all|--al|--a) all=1;;
          --message|--file|--reuse-message|--reedit-message|--template|--author|--date|--cleanup|--fixup|--squash|--trailer) skip=1;;
          --*) ;;
          -?*) c=${a#-}
            while [ -n "$c" ]; do ch=${c:0:1}; c=${c:1}; case "$ch" in a) all=1;; m|F|c|C|t) [ -n "$c" ] || skip=1; c=;; esac; done;;
          *) ps="$ps${ps:+$'\n'}$a";;
        esac
      done
      cg_adddir "$dir"; CG_B+=("$dir"); CG_A+=("$all"); CG_P+=("$ps");;
  esac
}
# push_guard <command>: block history-rewriting or remote-deleting pushes: --force, --force-with-lease, --mirror, --prune,
# --delete / -d, a short-flag cluster holding f or d (-f, -uf), a +refspec or an empty-source :ref (delete). Judged per simple
# command (split on ; & | ( ) and newlines, quotes tracked by cg_unquote) after git's own global options (-C dir, -c k=v,
# --git-dir x, ...) and wrappers (sudo, env, command, time) are skipped. A plain git push, git push -u origin branch and
# git push origin HEAD:refs/heads/x pass. If no git word survives the quote pass (or a -c / eval string hides one), the
# quote-stripped text is judged as well.
push_guard() {
  local flat
  flat=${1//[\"\'\\]/}
  case "$flat" in *git*) ;; *) return 0;; esac
  PG_SEEN=0
  cg_unquote "$1"
  push_pass "$UQ"
  if [ "$UQ_HID" = 1 ] || [ "$PG_SEEN" = 0 ]; then push_pass "$flat"; fi
}
push_pass() {
  local seg w
  while IFS= read -r seg; do
    case "$seg" in *git*) PG_SEEN=1;; *) continue;; esac   # cheap skip: no git word
    # remaining quotes and backslashes are dropped ("push", pu\sh, \+main)
    seg=${seg//[\"\'\\]/}
    set -f; set -- $seg; set +f
    case "${1:-}" in echo|printf) continue;; esac   # text that only mentions a push
    while [ $# -gt 0 ]; do   # every git word in the segment (sudo -u git git push ...), not only the first
      w=${1##*/}; shift
      [ "$w" = git ] && push_guard_args "$@"
    done
  done <<EOF
$(cg_segs "$1")
EOF
}
# push_guard_args <words after git>: exits 2 when the git command is a dangerous push
push_guard_args() {
  local a n w bad=""
  while [ $# -gt 0 ]; do   # git global options
    case "$1" in
      -c) shift; case "${1:-}" in *mirror*|*push*|*alias*|*force*) bad="-c $1";; esac; shift;;
      -C|--git-dir|--work-tree|--namespace|--exec-path|--config-env) shift; shift;;
      -*) shift;;
      *) break;;
    esac
  done
  [ "${1:-}" = push ] || [ -n "$bad" ] || return 0
  [ "${1:-}" = push ] && shift
  for a in "$@"; do
    [ -n "$bad" ] && break
    case "$a" in
      --) ;;
      --*) w=${a#--}; w=${w%%=*}   # long options may be abbreviated (--mirr, --del, --force-w): any prefix of the dangerous ones
        if [ -n "$w" ]; then for n in force force-with-lease force-if-includes mirror prune delete; do case "$n" in "$w"*) bad=$a;; esac; done; fi;;
      -*) case "${a#-}" in *[fd]*) bad=$a;; esac;;
      +*|:?*) bad=$a;;
    esac
  done
  if [ -n "$bad" ]; then
    rule=git-force-push; echo "Blocked: git push with '$(san "$bad")' rewrites or deletes remote history. Push normally (git push -u origin <branch>); if a force or delete is truly needed, the user must run it themselves. If the command only mentions it in text (a commit message or PR body), write the text to a file and use git commit -F or gh pr create --body-file." >&2; exit 2
  fi
}
# kit_bash_guard <command>: a cheap Bash-side counterpart of kit_guard for .open-factory/ (strict-shell switch, audit log and flag).
# The command is split into simple-command segments (on ; && || | & and newlines, outside quotes); a segment is denied when a destructive
# verb OUTSIDE quotes (rm mv unlink truncate tee shred dd rmdir, sed -i / perl -i, git rm|clean|checkout|restore, find ... -delete,
# cp|install|ln with .open-factory as the target) has a path naming .open-factory as an ARGUMENT in the same segment, or a redirect
# (> >> >|) targets it. Quoted text is not a verb (git commit -m "docs: .open-factory/trust; rm old notes" passes); a quoted span that
# holds $( or a backtick is not masked. Allowed unless OPEN_FACTORY_KIT_MAINTENANCE=1. Text scan only: a variable or a script can still do it.
kit_bash_guard() {
  [ "${OPEN_FACTORY_KIT_MAINTENANCE:-}" = 1 ] && return 0
  printf '%s\n' "$1" | grep -Eqi '\.open-factory' || return 0
  if printf '%s\n' "$1" | awk '
    function judge(raw, msk,    v, rest, n, w, last) {
      if (raw !~ /\.open-factory/) return 0
      if (match(tolower(msk), /(^|[^a-z0-9_-])(rm|mv|unlink|truncate|tee|shred|dd|rmdir)([^a-z0-9_-]|$)/)) { if (substr(raw, RSTART + RLENGTH - 1) ~ /\.open-factory/) return 1 }
      if (match(msk, /(^|[^A-Za-z0-9_-])(sed|perl)[ \t]+(-[A-Za-z]*i|--in-place)/)) { if (substr(raw, RSTART + RLENGTH) ~ /\.open-factory/) return 1 }
      if (match(msk, /(^|[^A-Za-z0-9_-])git[ \t]+([^;&|]*[ \t])?(rm|clean|checkout|restore)([ \t]|$)/)) { if (substr(raw, RSTART + RLENGTH - 1) ~ /\.open-factory/) return 1 }
      if (match(msk, /(^|[^A-Za-z0-9_-])find[ \t]/) && msk ~ /[ \t]-delete([ \t]|$)/) return 1
      if (match(msk, /(^|[^A-Za-z0-9_-])(cp|install|ln)[ \t]/)) {
        rest = substr(raw, RSTART + RLENGTH)
        if (rest ~ /(^|[ \t])(-t|--target-directory)[ \t=]*["\047]?[^ \t]*\.open-factory/) return 1
        n = split(rest, w, /[ \t]+/); last = ""
        while (n > 0 && last == "") { last = w[n]; n-- }
        if (last ~ /\.open-factory/) return 1
      }
      if (match(msk, />\|?[ \t]*["\047]?[^ \t]*\.open-factory/) ) return 1
      if (match(raw, />\|?[ \t]*["\047]?[^ \t;&|]*\.open-factory/) && substr(raw, RSTART, 1) == ">") { if (substr(msk, RSTART, 1) == ">") return 1 }
      return 0
    }
    { line = $0
      L = length(line); raw = ""; msk = ""; i = 1
      while (i <= L) {
        c = substr(line, i, 1)
        if (c == "\\") { raw = raw substr(line, i, 2); msk = msk substr(line, i, 2); i += 2; continue }
        if (c == "\"" || c == "\047") {
          j = i + 1
          while (j <= L) { d = substr(line, j, 1); if (c == "\"" && d == "\\") { j += 2; continue } if (d == c) break; j++ }
          span = substr(line, i, j - i + 1)
          raw = raw span
          if (c == "\047" || (span !~ /\$\(/ && span !~ /`/)) { gsub(/./, "_", span); msk = msk span }
          else msk = msk substr(line, i, j - i + 1)
          i = j + 1; continue
        }
        two = substr(line, i, 2)
        if (c == ">" && substr(line, i + 1, 1) == "|") { raw = raw ">|"; msk = msk ">|"; i += 2; continue }
        if (c == ";" || c == "|" || (c == "&" && substr(line, i - 1, 1) !~ /[<>]/ && substr(line, i + 1, 1) != ">")) {
          if (judge(raw, msk)) { found = 1; exit }
          raw = ""; msk = ""
          if (two == "&&" || two == "||") i++
          i++; continue
        }
        raw = raw c; msk = msk c; i++
      }
      if (judge(raw, msk)) { found = 1; exit }
    }
    END { exit found ? 0 : 1 }'; then
    rule=kit-safety-file; echo "Blocked: this command removes or rewrites something under .open-factory/ (strict-shell switch, audit log or flag), which is one of the kit's own safety files; agents must not change it. The user does that, or kit maintainers start Claude Code with OPEN_FACTORY_KIT_MAINTENANCE=1." >&2; exit 2
  fi
}
# strict_shell <command>: opt-in (OPEN_FACTORY_STRICT_SHELL=1 in the environment, or a file .open-factory/strict-shell in the project)
# stricter Bash mode. It denies commands that build or hide their target at run time, WHEN the command also holds a reading/exfil
# verb (cat less more head tail cp mv tar zip base64 xxd od strings grep sed awk curl wget scp nc, also behind a path such as /bin/cat)
# as a word anywhere in the text:
#   $(...) or `...` command substitution, eval, [path/]sh|bash|zsh|dash|ksh with -c (options before it are fine), [path/]xargs,
#   process substitution <( or >(, ${...} other than a bare ${NAME}, arithmetic other than plain $(( 1 + 2 )), ANSI-C quoting
#   $'..\x..' (escapes), find -exec/-execdir/-ok/-okdir, and source|. of /dev/stdin, /dev/fd/N or /proc/self/fd/N.
#   base64 -d / xxd -r piped into a shell is denied even without a verb.
# Allowed forms (removed before judging) are FIXED command lines only: $(pwd) $(date) $(date -u) and date with one of a few fixed formats
# (+%F +%s +%T +%Y%m%d +%Y-%m-%d +%H%M%S +%Y%m%d%H%M%S) $(whoami) $(hostname) $(nproc) $(uname [-s|-m|-r|-n|-o]) $(git rev-parse HEAD|--short HEAD|
# --show-toplevel|--abbrev-ref HEAD) $(git branch --show-current); the same in backticks; $(( arithmetic )); and, in a git commit or
# gh pr/issue command, the quoted-delimiter heredoc message $(cat <<'EOF' ... EOF) when NOTHING else is on the line that opens the heredoc,
# the terminator line is only the tag and the next line starts with the closing parenthesis (an unquoted delimiter expands its body, so
# it is judged). Text inside quotes is not parsed: a verb word in a commit message with a $(...) is a false positive, by design.
# strict_extra <command> <verb regex>: strict-mode checks for names that are built from variables or the shell's own word splitting,
# applied only when the command also holds a reading/exfil verb: a variable assigned in the same command (name=value, export/declare,
# read name, set -- words, for name in ...) and then expanded ($name, ${name}, $1..); $IFS / ${IFS}; a brace word that joins a
# dot-prefixed name (.{env}, .{e,}nv, {.e,}nv); and a for loop over a glob whose variable is expanded. Text inside quotes is not parsed.
strict_extra() {
  local c nm rest names deny=""
  c=$(printf '%s\n' "$1" | tr '\n' ';')
  printf '%s\n' "$c" | grep -Eq '(^|[^A-Za-z0-9_./-])'"$2"'([^A-Za-z0-9_-]|$)' || return 0
  if printf '%s\n' "$c" | grep -Eq '\$\{?IFS([^A-Za-z0-9_]|$)'; then deny='$IFS used as a word separator'
  elif printf '%s\n' "$c" | sed -E 's/\{[0-9]*,?[0-9]*\}/Q/g' | grep -Eq '(^|[^A-Za-z0-9_$.^-])\.[A-Za-z0-9_-]*\{[^}[:space:]]*\}|(^|[[:space:]=;&|(])\{\.[^}[:space:]]*\}'; then deny='a brace-expansion word that joins a dot-prefixed name'
  fi
  if [ -z "$deny" ]; then
    # names set in this command: name=value (also export/declare/local, name+=), read [-opts] names, for name in
    names=$( { printf '%s\n' "$c" | grep -oE '(^|[[:space:];&|(])[A-Za-z_][A-Za-z0-9_]*\+?=' | sed -E 's/^[[:space:];&|(]*//; s/\+?=$//'
            printf '%s\n' "$c" | grep -oE '(^|[[:space:];&|(])read([[:space:]]+[^;&|]*)?' | sed -E 's/^[[:space:];&|(]*read//' | tr -s ' \t' '\n\n' | grep -E '^[A-Za-z_][A-Za-z0-9_]*$'
            printf '%s\n' "$c" | grep -oE '(^|[[:space:];&|(])for[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]+in[[:space:]]' | sed -E 's/^[[:space:];&|(]*for[[:space:]]+//; s/[[:space:]]+in[[:space:]]$//'; } 2>/dev/null )
    for nm in $names; do
      # an assignment's own value may mention the name (PATH=$PATH:x); that is not an expansion as a word
      rest=$(printf '%s\n' "$c" | sed -E "s/(^|[[:space:];&|(])$nm\\+?=[^[:space:];&|)]*/\\1/g")
      printf '%s\n' "$rest" | grep -Eq '\$\{?'"$nm"'([^A-Za-z0-9_]|$)' || continue
      # a for loop variable counts only when the list is a glob or brace list; any other name counts once it is expanded
      if printf '%s\n' "$c" | grep -Eq "(^|[[:space:];&|(])for[[:space:]]+$nm[[:space:]]+in[[:space:]]" &&
         ! printf '%s\n' "$c" | grep -Eq '(^|[[:space:];&|(])for[[:space:]]+'"$nm"'[[:space:]]+in[[:space:]][^;]*[*?[{]' &&
         ! printf '%s\n' "$c" | grep -Eq "(^|[[:space:];&|(])($nm\\+?=|read[[:space:]]([^;&|]*[[:space:]])?$nm([[:space:]]|;|\$))"; then continue; fi
      # relax: every assignment of the name is a plain literal that cannot be a secret name (f=camelcase.go; cat "$f"), and the name is
      # not also set by read or a for loop, or with an expansion
      if ! printf '%s\n' "$c" | grep -Eq "(^|[[:space:];&|(])(read[[:space:]]([^;&|]*[[:space:]])?$nm([[:space:]]|;|\$)|for[[:space:]]+$nm[[:space:]])" && strict_literal_only "$c" "$nm" && strict_whole_word_only "$rest" "$nm"; then continue; fi
      deny="the variable $nm is set and then expanded in the same command"; break
    done
  fi
  if [ -z "$deny" ] && printf '%s\n' "$c" | grep -Eq '(^|[[:space:];&|(])set[[:space:]]+--([[:space:]]|;|$)' && printf '%s\n' "$c" | grep -Eq '\$([0-9@*]|\{[0-9]+\})'; then
    deny='set -- words are expanded as $1..$9'
  fi
  [ -n "$deny" ] || return 0
  rule=strict-shell; echo "Blocked (strict shell mode): this command reads or copies files and also builds its target through shell indirection ($deny), which hides what it touches from the secret guard. Name the file literally, or compute the value in one command and read the literal path in the next. See docs/security.md (Strict shell mode)." >&2; exit 2
}
# strict_literal_only <command> <name>: 0 when every assignment of NAME in the command is a plain literal (letters, digits, _ . / + -;
# quotes removed) with no secret-looking part: so f=camelcase.go; cat "$f" is no indirection. Any other value (an expansion, a glob, a
# ~, "env", secret, key, pem, cred, token, pass, id_, ssh, aws, kube, docker, gnupg, netrc, npmrc, pypirc, shadow, proc, ..) is not.
strict_whole_word_only() { # strict_whole_word_only <command without the assignments> <name>: every expansion of NAME is an entire word ($f "$f" ${f} "${f}")
  local r=$1 prev=""
  while [ "$r" != "$prev" ]; do   # a second pass catches `$f $f`, which share the blank between them
    prev=$r
    r=$(printf '%s\n' "$r" | sed -E 's/(^|[[:space:];&|(`])"?\$\{?'"$2"'\}?"?([[:space:];&|)`]|$)/\1X\2/g')
  done
  ! printf '%s\n' "$r" | grep -Eq '\$\{?'"$2"'([^A-Za-z0-9_]|$)'
}
strict_literal_only() {
  local v n=0 q
  while IFS= read -r v; do
    n=$((n+1))
    # a quoted value is cut at its first blank by the extraction below: an unbalanced quote means the value goes on (f="x $y")
    case "$v" in *\"*) q=${v//[!\"]/}; [ $(( ${#q} % 2 )) = 0 ] || return 1;; esac
    case "$v" in *"'"*) q=${v//[!\']/}; [ $(( ${#q} % 2 )) = 0 ] || return 1;; esac
    v=${v//[\"\']/}
    case "$v" in ''|*[!A-Za-z0-9_./+-]*|.*|*/.*) return 1;; esac   # a dot-leading name or path part could be a dotfile or a fragment of .env
    case "$(printf '%s' "$v" | tr '[:upper:]' '[:lower:]')" in *env*|*secret*|*key*|*pem*|*cred*|*token*|*pass*|*id_*|*ssh*|*aws*|*kube*|*docker*|*gnupg*|*netrc*|*npmrc*|*pypirc*|*shadow*|*proc*|*..*|*p12*|*pfx*|*jks*) return 1;; esac
  done < <(printf '%s\n' "$1" | grep -oE "(^|[[:space:];&|(])$2\\+?=[^[:space:];&|)]*" | sed -E "s/^[[:space:];&|(]*$2\\+?=//")
  [ "$n" -gt 0 ]
}
# strict_relax_list <command>: prints the command with `ls | xargs`, `git ls-files | xargs` and $(git ls-files [| head -N]) reduced to
# nothing/X when the listing provably holds no secret-looking name: plain `ls` (non-hidden entries of the cwd) or tracked files of the
# repository in the cwd, each judged by secret_path. Left untouched otherwise, and when the command changes directory (cd is not modelled).
strict_relax_list() {
  local d c=$1 xa
  # only a command that IS the listing form: anchored, no cd (cd is not modelled), no -a/--arg-file, no tar/cp/rsync verbs
  case "$c" in *pushd*|*"git -C"*) printf '%s\n' "$c"; return 0;; esac
  printf '%s\n' "$c" | grep -Eq '(^|[^A-Za-z0-9_])cd[[:space:]]' && { printf '%s\n' "$c"; return 0; }
  d=$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null); [ -n "$d" ] || d=$PWD
  [ -d "$d" ] || { printf '%s\n' "$c"; return 0; }
  xa='xargs([[:space:]]+-0)?[[:space:]]+(cat|head|grep)([[:space:]]+[-A-Za-z0-9_.=,:+/]+)*[[:space:]]*'
  if printf '%s\n' "$c" | grep -Eq '^[[:space:]]*ls[[:space:]]*\|[[:space:]]*'"$xa"'$'; then
    # no directory (or link) among the entries (xargs cat of a directory is harmless, but grep/others recurse), and no secret-looking name
    if [ -z "$(find "$d" -maxdepth 1 -mindepth 1 ! -name '.*' \( -type d -o -type l \) -print -quit 2>/dev/null)" ] &&
       ! ls -1 -- "$d" 2>/dev/null | grep -Eiq "$SECRET_NAME_RE"; then
      c=$(printf '%s\n' "$c" | sed -E 's/^([[:space:]]*)ls[[:space:]]*\|[[:space:]]*xargs[[:space:]]+/\1/')
    fi
  fi
  if printf '%s\n' "$c" | grep -Eq '^[[:space:]]*git[[:space:]]+ls-files[[:space:]]*\|[[:space:]]*'"$xa"'$' ||
     printf '%s\n' "$c" | grep -Eq 'git[[:space:]]+ls-files([[:space:]]*\|[[:space:]]*(head|tail|sort)([[:space:]]+-[0-9n]*[[:space:]0-9]*)?)*[[:space:]]*(\)|`)'; then
    if git_list_clean "$d"; then
      c=$(printf '%s\n' "$c" | sed -E -e 's/\$\(git[[:space:]]+ls-files([[:space:]]*\|[[:space:]]*(head|tail|sort)([[:space:]]+-[0-9n]*[[:space:]0-9]*)?)*[[:space:]]*\)/X/g' \
        -e 's/`git[[:space:]]+ls-files([[:space:]]*\|[[:space:]]*(head|tail|sort)([[:space:]]+-[0-9n]*[[:space:]0-9]*)?)*[[:space:]]*`/X/g' \
        -e 's/^([[:space:]]*)git[[:space:]]+ls-files[[:space:]]*\|[[:space:]]*xargs[[:space:]]+/\1/')
    fi
  fi
  printf '%s\n' "$c"
}
# names that look like secrets (one regex for a whole listing; deliberately broad: a hit only means "not relaxed")
SECRET_NAME_RE='(^|/)(\.env.*|.*\.env|\.envrc|id_(rsa|dsa|ecdsa|ed25519).*|credentials.*|\.netrc|\.pgpass|\.git-credentials|gradle\.properties|config\.json|\.pypirc|\.npmrc|secrets?\..*|.*\.(pem|key|p12|pfx|jks|keystore|p8|ppk)|application_default_credentials\.json|access_tokens\.db|legacy_credentials)$|(^|/)\.(aws|ssh|kube|docker|gnupg)(/|$)|(^|/)\.config/gcloud'
# git_list_clean <dir>: 0 when the tracked files of the repository in <dir> are few (<= 5000), none is a directory/submodule entry
# and none looks secret: one grep over the whole list (no subshell per file), reading stops at the cap
git_list_clean() {
  local list n
  list=$(git -C "$1" ls-files -z 2>/dev/null | tr '\0' '\n' | head -n 5001) || return 1
  n=$(printf '%s\n' "$list" | wc -l)
  [ "$n" -le 5000 ] || return 1
  [ -n "$list" ] || return 0
  printf '%s\n' "$list" | grep -Ev '\.(example|sample|template)$' | grep -Eiq "$SECRET_NAME_RE" && return 1
  [ -z "$(git -C "$1" ls-files -s 2>/dev/null | head -n 5001 | grep -m1 '^160000')" ] || return 1   # a submodule entry is a directory
  return 0
}
strict_shell() {
  local pd c on=0 q="'" safe verbs pfx
  [ "${OPEN_FACTORY_STRICT_SHELL:-}" = 1 ] && on=1
  if [ "$on" = 0 ]; then
    for pd in "${CLAUDE_PROJECT_DIR:-}" "$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null)" "$PWD"; do
      [ -n "$pd" ] && [ -f "$pd/.open-factory/strict-shell" ] && { on=1; break; }
      # the switch may also be set in the project's .claude/settings.json (or settings.local.json) "env" block
      for c in "$pd/.claude/settings.json" "$pd/.claude/settings.local.json"; do
        [ -n "$pd" ] && [ -f "$c" ] && [ "$(jq -r '.env.OPEN_FACTORY_STRICT_SHELL // empty | tostring' "$c" 2>/dev/null)" = 1 ] && { on=1; break 2; }
      done
    done
  fi
  [ "$on" = 1 ] || return 0
  c=$1
  pfx='(\.{0,2}/([A-Za-z0-9_.+-]+/)*)?'   # optional path before a verb or shell: /bin/cat, /usr/bin/xargs, ./bin/sh
  verbs='(cat|less|more|head|tail|cp|mv|tar|zip|base64|xxd|od|strings|grep|sed|awk|curl|wget|scp|nc)'
  # a quoted-delimiter heredoc message of git commit / gh pr / gh issue is plain text, not code. Only when the opening line ends
  # right after the delimiter and the line after the terminator starts with ")": anything else is code and is judged.
  if printf '%s\n' "$c" | grep -Eq '(^|[^A-Za-z0-9_./-])(git[^;&|]*[[:space:]]commit|gh[[:space:]]+(pr|issue))([^A-Za-z0-9_-]|$)'; then
    c=$(printf '%s\n' "$c" | awk -v q="$q" '
      BEGIN { re = "\\$\\(cat[ \t]*<<-?[ \t]*[\"" q "][A-Za-z_][A-Za-z0-9_]*[\"" q "]" }
      skip == 1 { buf = buf "\n" $0; if ($0 ~ ("^[ \t]*" tag "[ \t]*$")) skip = 2; next }
      skip == 2 { if ($0 ~ /^[ \t]*\)/) { i = index($0, ")"); print pend substr($0, i + 1) } else { print buf; print $0 }; skip = 0; next }
      { if (match($0, re) && substr($0, RSTART + RLENGTH) ~ /^[ \t]*$/ && substr($0, 1, RSTART - 1) ~ /(^|[ \t])(-m|--message|--body|--title)([ \t]+|=)"$/ && index(substr($0, 1, RSTART - 1), "#") == 0 && index(substr($0, 1, RSTART - 1), q) == 0) { tag = substr($0, RSTART, RLENGTH); gsub(/^.*<<-?[ \t]*["'"'"']|["'"'"']$/, "", tag); pend = substr($0, 1, RSTART - 1) "X"; buf = $0; skip = 1; next } print }
      END { if (skip) print buf }')
  fi
  c=$(strict_relax_list "$c")
  strict_extra "$c" "$pfx$verbs"
  safe='(pwd|date([ ]-u)?([ ]\+%(F|s|T|Y%m%d|Y-%m-%d|H%M%S|Y%m%d%H%M%S))?|whoami|hostname|nproc|uname([ ]-[smrno])?|git[ ](rev-parse[ ](HEAD|--short[ ]HEAD|--show-toplevel|--abbrev-ref[ ]HEAD)|branch[ ]--show-current))'
  c=$(printf '%s\n' "$c" | sed -E -e 's/\$\(\([-0-9A-Za-z_ +*\/%()]*\)\)/X/g' -e 's/\$\('"$safe"'\)/X/g' -e 's/`'"$safe"'`/X/g' -e 's/\$\{[A-Za-z_][A-Za-z0-9_]*\}/X/g')
  printf '%s\n' "$c" | grep -Eq '(^|[^A-Za-z0-9_./-])'"$pfx$verbs"'([^A-Za-z0-9_-]|$)' || {
    printf '%s\n' "$c" | grep -Eiq '(base64[[:space:]]+(-d|-D|--decode)|xxd[[:space:]]+-r[a-z]*)[^;&]*\|[[:space:]]*(sudo[[:space:]]+)?(/[a-z/]*/)?(ba|z|da|k)?sh([^A-Za-z0-9_-]|$)' || return 0
    rule=strict-shell; echo "Blocked (strict shell mode): a decoded payload is piped into a shell. See docs/security.md (Strict shell mode)." >&2; exit 2
  }
  if printf '%s\n' "$c" | grep -Eq '\$\(|`|\$\{|[<>]\(|\$'"$q"'[^'"$q"']*\\|[A-Za-z0-9_.-]\$'"$q"'[A-Za-z0-9_.-]+'"$q"'([^A-Za-z0-9_'"$q"']|$)|(^|[^A-Za-z0-9_./-])eval([^A-Za-z0-9_-]|$)|\|[[:space:]]*(sudo[[:space:]]+)?'"$pfx"'(ba|z|da|k)?sh([[:space:]]+-s)?[[:space:]]*($|[;&|)])|(^|[^A-Za-z0-9_./-])'"$pfx"'(ba|z|da|k)?sh[[:space:]]+([^;&|<>]*[[:space:]]+)?<<<|(^|[^A-Za-z0-9_./-])'"$pfx"'(ba|z|da|k)?sh[[:space:]]+([^;&|<>]*[[:space:]]+)?-[A-Za-z]*c([[:space:]]|$)|(^|[^A-Za-z0-9_./-])'"$pfx"'xargs([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_./-])'"$pfx"'find[[:space:]]([^;&|]*[[:space:]])?-(exec|execdir|ok|okdir)([[:space:]]|$)|(^|[;&|(]|[[:space:]])(source|\.)[[:space:]]+("|'"$q"')?(/dev/stdin|/dev/fd/|/proc/self/fd/)' ||
     printf '%s\n' "$c" | grep -Eiq '(base64[[:space:]]+(-d|-D|--decode)|xxd[[:space:]]+-r[a-z]*)[^;&]*\|[[:space:]]*(sudo[[:space:]]+)?(/[a-z/]*/)?(ba|z|da|k)?sh([^A-Za-z0-9_-]|$)'; then
    rule=strict-shell; echo "Blocked (strict shell mode, OPEN_FACTORY_STRICT_SHELL=1 or .open-factory/strict-shell): this command reads or copies files and also builds its target at run time (command substitution, backticks, eval, sh -c, | sh, bash <<<, xargs, find -exec, process substitution, \${...} indirection, \$'...' escapes, source /dev/stdin or a decoded payload), which hides what it touches from the secret guard. Name the file literally, or split it: compute the value in one command and read the literal path in the next. Allowed: \$(pwd), \$(date +%F), \$(git rev-parse HEAD) and similar fixed forms, \$(( 1 + 2 )), and the git commit -m \"\$(cat <<'EOF' ...)\" heredoc. See docs/security.md (Strict shell mode)." >&2; exit 2
  fi
}
# search_guard <command>: deny a RECURSIVE content search that would read a secret file that exists: grep -r/-R/--recursive (and
# -rn style clusters), rg, ag, ack, git grep, over `.`, a directory, a glob (`*`, expanded with compgen) or no path at all (no path
# means the current directory; the payload cwd, else the hook's cwd, moved by `cd DIR &&` and `git -C DIR`), WHEN a secret file
# (.env, .env.*, *.env, .envrc; not .example/.sample/.template) exists in that tree (find, depth <= 3, node_modules and .git
# skipped) and the command does not exclude it. Exclusions it understands, kept as separate FILE and DIRECTORY lists: grep
# --exclude=GLOB (files only) / --exclude-dir=GLOB (directories only: --exclude-dir='.env*' does not keep grep off a file .env) /
# --include=GLOB with GNU's rule (the last of --include/--exclude whose glob matches the file name wins; when none matches, the
# file is read unless the FIRST of them is --include); rg -g '!GLOB', --glob, --iglob (files and directories; positive -g globs
# and -t/--type narrow the search); ag --ignore GLOB (both) / --ignore-dir (directories); ack --ignore-dir / --ignore-file is:NAME;
# git grep pathspecs ':!GLOB' ':^GLOB' ':(exclude)GLOB' which match the path relative to the directory git runs in (':!.env*' keeps
# off the top-level .env only; use ':(exclude,glob)**/.env*' for every depth); or a path argument that is a specific directory
# holding no secret file. Listing modes (rg --files, ag -g, ack -f/-g) read no contents and pass. rg, ag and git grep get a NARROWED
# scan only when every option is on the known-safe list (sg_safe_opts): rg/ag then skip secret files that are hidden (a dot-prefixed
# path component: .env, sub/.envrc) or gitignored (git check-ignore), so only a visible, unignored one (prod.env, config/app.env) is a
# hit; git grep without --untracked reads tracked files only. ANY other flag (--hidden, -u, -., a positive glob, --iglob, an
# abbreviation such as git grep --untrack), a `$` word, RIPGREP_CONFIG_PATH (unless --no-config), or an ignore file whitelisting a
# secret name (`!.env`) keeps the full scan, judged like grep -r. A segment piped into (cat x | rg y) searches stdin and passes. Not
# covered: variables and substitutions that hide the command or the path (a path word holding a dollar sign is treated as `.`),
# scripts, find -exec grep, aliases, shell functions, interpreters.
sg_match() { case "$1" in $2) return 0;; esac; return 1; }   # sg_match <name> <glob>: case matching, no pathname expansion
sg_excluded() { # sg_excluded <relative path of the file>: 0 when this command's own filters keep the search off it
  local rel=$1 base=${1##*/} comp g n e k last="" m dirs=""
  case "$rel" in */*) dirs=${rel%/*}; dirs=${dirs//\// };; esac
  for e in ${SG_RS[@]+"${SG_RS[@]}"}; do   # rsync include/exclude rules: the FIRST rule that matches the file or a directory above it decides
    k=${e%%|*}; g=${e#*|}; g=${g#./}; g=${g#\*\*/}; g=${g%/}; g=${g#/}
    [ -n "$g" ] || continue
    m=0
    sg_match "$base" "$g" && m=1
    [ "$m" = 1 ] || sg_match "$rel" "$g" && m=1
    if [ "$m" = 0 ]; then set -f; for comp in $dirs; do sg_match "$comp" "$g" && m=1; done; set +f; fi
    if [ "$m" = 1 ]; then [ "$k" = x ] && return 0; return 1; fi
  done
  if [ "${#SG_FOPT[@]}" -gt 0 ]; then   # grep --include/--exclude: the last matching one wins; none matching: read unless the first is --include
    for e in "${SG_FOPT[@]}"; do k=${e%%:*}; g=${e#*:}; sg_match "$base" "$g" && last=$k; done
    if [ -n "$last" ]; then [ "$last" = x ] && return 0
    elif [ "${SG_FOPT[0]%%:*}" = i ]; then return 0; fi
  fi
  if [ "${#SG_INCL[@]}" -gt 0 ]; then
    n=1; for g in "${SG_INCL[@]}"; do sg_match "$base" "$g" && n=0; done
    [ "$n" = 1 ] && return 0
  fi
  for g in ${SG_ZX[@]+"${SG_ZX[@]}"}; do   # zip -x: the pattern is matched against the whole stored path, and * also crosses /
    g=${g#./}; [ -n "$g" ] || continue
    sg_match "${EX_PFX:+$EX_PFX/}$rel" "$g" && return 0
  done
  for g in ${SG_XF[@]+"${SG_XF[@]}"}; do   # file exclusions
    g=${g#./}; g=${g#\*\*/}; g=${g%/}; g=${g#/}
    [ -n "$g" ] || continue
    sg_match "$base" "$g" && return 0
    sg_match "$rel" "$g" && return 0
    sg_match "./$rel" "$g" && return 0
  done
  for g in ${SG_XD[@]+"${SG_XD[@]}"}; do   # directory exclusions: a directory above the file
    g=${g#./}; g=${g#\*\*/}; g=${g%/}; g=${g#/}
    [ -n "$g" ] || continue
    set -f; for comp in $dirs; do sg_match "$comp" "$g" && { set +f; return 0; }; done; set +f
    [ -n "$dirs" ] && sg_match "${rel%/*}" "$g" && return 0
  done
  for e in ${SG_XP[@]+"${SG_XP[@]}"}; do   # git pathspec exclusions: matched against the path relative to the directory git runs in
    m=${e%%|*}; g=${e#*|}; g=${g#./}
    [ -n "$g" ] || continue
    if [ "$m" = g ]; then
      case "$g" in '**/'*) g=${g#\*\*/}; sg_match "$base" "$g" && return 0;; esac
      if sg_match "$rel" "$g"; then case "$rel$g" in */*) case "$g" in */*) return 0;; esac;; *) return 0;; esac; fi
    else
      sg_match "$rel" "$g" && return 0
    fi
    case "$rel" in "${g%/}"/*) return 0;; esac
  done
  for g in ${SG_ACKRE[@]+"${SG_ACKRE[@]}"}; do printf '%s\n' "$base" | grep -Eq -- "$g" && return 0; done
  return 1
}
sg_deny() { # sg_deny <hit name> <searched dir>
  [ -z "${EX_WHAT:-}" ] || ex_deny "$1" "$2"
  rule=recursive-search-secret
  echo "Blocked: this recursive search ($SG_VERB) would read $(san "$1"), a secret file in the searched tree ($(san "$2")); .env files are off-limits (the user must handle .env themselves). Safe alternatives: use plain rg (it skips hidden and ignored files) or git grep, or add --exclude='.env*' to grep -r. Exclude it and run again: grep -r --exclude='.env*' ...; rg -g '!.env*' ...; ag --ignore '.env*' ...; ack --ignore-file=match:/^\\.env/ ...; git grep ... -- ':(exclude,glob)**/.env*' (a plain ':!.env*' only matches the top-level file); or search a specific source directory (src/) that holds no .env file. This check only sees a plain command line: a variable, a script or an interpreter can still read the file, so the real boundary for secret files is the sandbox mask (docs/sandbox.md)." >&2
  exit 2
}
ex_deny() { # ex_deny <hit name> <dir>: a whole-tree copy or a find that would read a secret file
  rule=tree-exfil-secret
  echo "Blocked: $EX_WHAT would read $(san "$1"), a secret file in the tree ($(san "$2")); .env files are off-limits (the user must handle .env themselves). Exclude it (tar --exclude='.env*', zip -x '.env*' '*/.env*', rsync --exclude='.env*', find ... -not -name '.env*', git archive ... ':(exclude,glob)**/.env*'), or name only a source directory that holds no secret file; cp -r and git stash -u have no exclude, so copy or stash named paths. This check only sees a plain command line: a variable, a script or an interpreter can still read the file, so the real boundary for secret files is the sandbox mask (docs/sandbox.md)." >&2
  exit 2
}
sg_scan() { # sg_scan <absolute dir>: exits 2 when a secret file under it is not excluded
  local d=$1 f rel hit="" cnt=0
  local -a negs=()
  [ "${SG_PLAIN:-0}" = 1 ] && sg_negations "$d"
  while IFS= read -r -d '' f; do
    cnt=$((cnt+1)); [ "$cnt" -le 300 ] || break
    secret_path "$f" || continue
    [ "${SG_TRKONLY:-0}" = 1 ] && ! is_tracked "$f" && continue   # git grep without --untracked never opens an untracked file
    [ "${SG_PLAIN:-0}" = 1 ] && sg_plain_skips "$f" "$d" && continue   # plain rg/ag skip hidden and gitignored files
    rel=${f#"$d"/}
    sg_excluded "$rel" && continue
    hit=$rel; break
  done < <(find "$d" -maxdepth 3 \( -name node_modules -o -name .git \) -prune -o \( -type f -o -type l \) \( -name .env -o -name '.env.*' -o -name '*.env' -o -name .envrc \) -print0 2>/dev/null)
  [ -n "$hit" ] || return 0
  sg_deny "$hit" "$d"
}
# the redirects go before the command is split on & (2>&1, >&2, &>file, 2>file, <file would otherwise leave a stray word)
sg_split() { local x=${1//||/;}; x=${x//|/$'\n\004'}; printf '%s\n' "$x" | tr ';&()`' '\n\n\n\n\n'; }
sg_redir() { printf '%s' "$1" | sed -E -e 's/&>>?[[:space:]]*[^[:space:];&|<>]+//g' -e 's/[0-9]*[<>]&[0-9-]+//g' -e 's/[0-9]*(>>|>\||>|<)[[:space:]]*[^[:space:];&|<>()]+//g'; }
sg_glob() { case "$1" in '!'*) SG_XF+=("${1#!}"); SG_XD+=("${1#!}");; ?*) SG_INCL+=("$1");; esac; }   # ! excludes; a plain glob limits the search to what it matches
sg_pathspec() { # git pathspec: ':!GLOB' ':^GLOB' ':\006exclude,glob\006GLOB' (the parenthesised long form, rewritten before the split)
  local t=$1 mg pat m=n
  case "$t" in
    ':!'*|':^'*) SG_XP+=("n|${t:2}");;
    ":"$'\006'*$'\006'*) mg=${t#:$'\006'}; mg=${mg%%$'\006'*}; pat=${t#:$'\006'*$'\006'}
      case ",$mg," in *,glob,*) m=g;; esac
      case ",$mg," in *,exclude,*) SG_XP+=("$m|$pat");; esac;;
  esac
}
sg_is_search_seg() { # sg_is_search_seg <segment>: 0 when its command word is a content-search tool (wrappers and assignments skipped)
  local t i=0 n
  local -a k
  set -f; k=($1); set +f; n=${#k[@]}
  while [ "$i" -lt "$n" ]; do
    t=${k[i]}; i=$((i+1))
    case "$t" in *=*|-*|[0-9]*|sudo|doas|command|builtin|exec|nohup|time|env|nice|ionice|timeout|stdbuf|setsid|then|do|else|elif|if|while|until|'!'|'{'|'}') continue;; esac
    t=${t##*/}
    case "$t" in
      grep|egrep|fgrep|rg|ag|ack) return 0;;
      git) while [ "$i" -lt "$n" ]; do case "${k[i]}" in -C|-c|--git-dir|--work-tree|--namespace|--exec-path) i=$((i+2));; -*) i=$((i+1));; *) break;; esac; done
        [ "${k[i]:-}" = grep ]; return;;
      *) return 1;;
    esac
  done
  return 1
}
# sg_strip_excl <command>: prints the command with the operand of an exclusion option of a search command blanked (grep
# --exclude=.env*, rg -g '!.env*'), so the word scan does not take what is NOT to be read for a secret operand. Only inside a
# segment whose command word is a search tool; --opt=VALUE needs a non-empty VALUE, --opt VALUE a single space; the operand stops
# at whitespace and shell operators, so it cannot swallow a following command (git log --exclude=x;cat<~/.ssh/id_rsa).
ex_seg_tool() { # ex_seg_tool <segment>: prints tar, zip, rsync, find or gitx (git archive|stash) when that is the segment's command word
  local t i=0 n
  local -a k
  set -f; k=($1); set +f; n=${#k[@]}
  while [ "$i" -lt "$n" ]; do
    t=${k[i]}; i=$((i+1))
    case "$t" in *=*|-*|[0-9]*|sudo|doas|command|builtin|exec|nohup|time|env|nice|ionice|timeout|stdbuf|setsid|then|do|else|elif|if|while|until|'!'|'{'|'}') continue;; esac
    t=${t##*/}
    case "$t" in
      tar|bsdtar) echo tar;; zip) echo zip;; rsync) echo rsync;; find) echo find;;
      git) while [ "$i" -lt "$n" ]; do case "${k[i]}" in -C|-c|--git-dir|--work-tree|--namespace|--exec-path) i=$((i+2));; -*) i=$((i+1));; *) break;; esac; done
        case "${k[i]:-}" in archive|stash) echo gitx;; esac;;
    esac
    return 0
  done
}
ex_find_listing() { # ex_find_listing <whole command>: 0 when it is ONE find that only lists (no pipe ; & backtick $( newline redirect, no -delete/-exec*/-ok*/-fprint*/-fls)
  local c=$1
  case "$c" in *$'\n'*|*$'\r'*|*'`'*|*'$('*|*'|'*|*';'*|*'<'*) return 1;; esac
  c=${c//2>\/dev\/null/}; c=${c//2>&1/}
  case "$c" in *'&'*|*'>'*) return 1;; esac
  printf '%s\n' "$c" | grep -Eq '^[[:space:]]*find[[:space:]]' || return 1
  printf '%s\n' "$c" | grep -Eq -- '-(delete|exec|execdir|ok|okdir|fprint0?|fprintf|fls)([^A-Za-z0-9]|$)' && return 1
  return 0
}
sg_strip_excl() {
  local seg out="" op='[^[:space:];&|<>()`$]+' tool
  while IFS= read -r seg; do
    tool=""; sg_is_search_seg "$seg" || tool=$(ex_seg_tool "$seg")
    if [ -n "$tool" ]; then   # the operands of tar/rsync --exclude, zip -x, find -not -name, git archive pathspecs name what is NOT to be read
      case "$tool" in
        tar) seg=$(printf '%s\n' "$seg" | sed -E -e "s/--exclude(-from)?(=| )$op/--exclude X/g" -e "s/(^|[[:space:]])-X[[:space:]]$op/\1-X X/g");;   # -X is tar's exclude-from only (rsync -X is xattrs)
        rsync) seg=$(printf '%s\n' "$seg" | sed -E -e "s/--(exclude|include)(-from)?(=| )$op/--exclude X/g" -e "s/(--filter(=| )|(^|[[:space:]])-f[[:space:]])[\"'][-+][[:space:]]?[^\"']+[\"']?/\1X/g");;
        zip) seg=$(printf '%s\n' "$seg" | sed -E -e "s/(^|[[:space:]])(-x|--exclude)([[:space:]]+[^-[:space:];&|<>()\`\$][^[:space:];&|<>()\`\$]*)+/\1-x X/g");;
        find) if ex_find_listing "$1"; then seg=$(printf '%s\n' "$seg" | sed -E -e "s/-(i?name|i?path|i?wholename|regex)[[:space:]]+$op/-name X/g"); fi   # a name test alone reads nothing (find . -name '.env*' -print): only when the WHOLE command is that one find
          seg=$(printf '%s\n' "$seg" | sed -E -e "s/(-not|!)[[:space:]]+-(i?name|i?path|i?wholename)[[:space:]]+$op/\1 -name X/g" -e "s/-(i?name|i?path)[[:space:]]+$op[[:space:]]+-prune/-name X -prune/g");;
        gitx) seg=$(printf '%s\n' "$seg" | sed -E -e "s/:\([^)]*exclude[^)]*\)$op/:X/g" -e "s/:[!^]$op/:X/g");;
      esac
    elif sg_is_search_seg "$seg"; then
      seg=$(printf '%s\n' "$seg" | sed -E -e "s/(--exclude(-dir)?|--ignore(-dir)?|--ignore-file)(=| )$op/\1 X/g" -e "s/(--glob|--iglob)(=| )[\"']?!$op/\1 X/g" -e "s/(^|[[:space:]])-g[[:space:]]?[\"']?!$op/\1-g X/g" -e "s/:\([^)]*exclude[^)]*\)$op/:X/g" -e "s/:[!^]$op/:X/g")
    fi
    out+="$seg"$'\n'
  done <<SEGEOF
$(printf '%s\n' "$1" | tr ';&|`' '\n\n\n\n')
SEGEOF
  printf '%s' "$out"
}
# sg_negations <dir>: fills negs (caller's local array) with the negated patterns (`!PATTERN`) of the ignore files (.gitignore .ignore
# .rgignore .agignore) in <dir>, up to depth 3 below it and in every directory above it: a whitelist can bring a hidden or ignored .env back.
sg_negations() {
  local x nf l up
  while IFS= read -r nf; do
    while IFS= read -r l || [ -n "$l" ]; do
      l=${l%$'\r'}; l=${l%"${l##*[![:space:]]}"}
      case "$l" in '!'*) negs+=("${l#!}");; esac
    done < "$nf" 2>/dev/null
  done < <(
    find "$1" -maxdepth 3 \( -name node_modules -o -name .git \) -prune -o -type f \( -name .gitignore -o -name .ignore -o -name .rgignore -o -name .agignore \) -print 2>/dev/null
    up=$1; while [ "$up" != / ] && [ -n "$up" ]; do up=${up%/*}; for x in .gitignore .ignore .rgignore .agignore; do [ -f "${up:-/}/$x" ] && echo "${up:-/}/$x"; done; done
  )
}
# sg_plain_skips <abs file> <searched dir>: 0 when plain rg/ag would not open this secret file: a dot-prefixed path component (hidden) or
# git-ignored, and no ignore file whitelists a name that matches it. prod.env, config/app.env (not hidden) are read unless ignored.
sg_plain_skips() {
  local f=$1 d=$2 rel g base
  rel=${f#"$d"/}; base=${rel##*/}
  for g in ${negs[@]+"${negs[@]}"}; do
    g=${g#/}; g=${g#\*\*/}; g=${g%/}
    [ -n "$g" ] || continue
    sg_match "$base" "$g" && return 1
    sg_match "$rel" "$g" && return 1
  done
  case "/$rel" in */.*) return 0;; esac
  git -C "${f%/*}" check-ignore --no-index -q -- "$f" 2>/dev/null && return 0
  return 1
}
# sg_safe_opts <rg|ag|"git grep"> <words after the command word...>: 0 when EVERY option is on the known-safe list (display, counting, case,
# context, -e PATTERN as a separate word, -t/-T TYPE, a NEGATIVE -g/--glob), so that the tool keeps skipping hidden/ignored (rg, ag) or
# untracked (git grep) files. Anything else (an unknown or abbreviated flag, -. --hidden -u, a positive glob, --iglob, a word with a
# `$` expansion or backtick, an attached cluster such as -eDB that swallows what follows) returns 1: the full scan applies.
sg_safe_opts() {
  local verb=$1 t v zl al longs arglongs eo=0 re
  shift
  case "$verb" in
    rg) zl='nilwFHcSsvxoNIq'; al='ABCmtT'
      longs=' --line-number --no-line-number --ignore-case --case-sensitive --smart-case --word-regexp --line-regexp --fixed-strings --files-with-matches --files-without-match --count --count-matches --with-filename --no-filename --invert-match --only-matching --no-heading --heading --no-messages --quiet --no-config --stats --column --no-column '
      arglongs=' --max-count --after-context --before-context --context --type --type-not --regexp ';;
    ag) zl='iwQlLcSsv'; al='ABCm'
      longs=' --ignore-case --case-sensitive --smart-case --word-regexp --literal --files-with-matches --files-without-matches --count --nocolor --nogroup --noheading --heading --numbers --nonumbers --stats --silent '
      arglongs=' --ignore --ignore-dir --after --before --context --max-count ';;
    *) zl='nivwFEGPlLcaHhopqW'; al='ABCm'
      longs=' --line-number --ignore-case --invert-match --word-regexp --fixed-strings --extended-regexp --basic-regexp --perl-regexp --files-with-matches --files-without-match --count --text --full-name --no-color --heading --break --show-function --function-context --only-matching --quiet --cached --column --and --or --not '
      arglongs=' --max-count --after-context --before-context --context --regexp ';;
  esac
  while [ $# -gt 0 ]; do
    t=$1; shift
    case "$t" in *'$'[A-Za-z_\{\(@*#?!0-9\'-]*|*$'\003'*|*'`'*|'$'|'"$') return 1;; esac
    [ "$eo" = 1 ] && continue
    case "$t" in --) eo=1; continue;; -|[!-]*|'') continue;; esac
    case "$t" in
      --color=*) continue;;
      --color) [ $# -gt 0 ] && case "$1" in never|auto|always|ansi) shift;; esac; continue;;
      --glob=*) [ "$verb" = rg ] && case "${t#*=}" in '!'*) continue;; esac; return 1;;
      --glob) [ "$verb" = rg ] && [ $# -gt 0 ] && case "$1" in '!'*) shift; continue;; esac; return 1;;
      --*=*) v=${t%%=*}; case "$arglongs" in *" $v "*) continue;; esac; return 1;;
      --*) case "$longs" in *" $t "*) continue;; esac
        case "$arglongs" in *" $t "*) [ $# -gt 0 ] && shift; continue;; esac
        return 1;;
      -g) [ "$verb" = rg ] && [ $# -gt 0 ] && case "$1" in '!'*) shift; continue;; esac; return 1;;
      -g?*) [ "$verb" = rg ] && case "${t#-g}" in '!'*) continue;; esac; return 1;;
    esac
    re="^-[$zl]+\$"; [[ $t =~ $re ]] && continue
    re="^-[$zl]*[$al]\$"; if [[ $t =~ $re ]]; then [ $# -gt 0 ] && shift; continue; fi
    re="^-[$zl]*[ABCm][0-9]+\$"; [[ $t =~ $re ]] && continue
    if [ "$verb" = rg ]; then re="^-[$zl]*[tT][A-Za-z0-9_+-]+\$"; [[ $t =~ $re ]] && continue; fi
    if [ "$verb" != ag ]; then
      re="^-[$zl]*e\$"; if [[ $t =~ $re ]]; then [ $# -gt 0 ] && shift; continue; fi
      re="^-[$zl]*e."; [[ $t =~ $re ]] && continue   # the rest of the word is the pattern
    fi
    return 1
  done
  return 0
}
search_guard() {
  local flat uq seg piped w t i n verb nxt pat_given end_opts rec base dirp rx nosearch b m rel cur arg k cl cc
  local -a tk pos paths tgts sb cargs cands
  flat=${1//[\"\'\\]/}
  printf '%s\n' "$flat" | grep -Eiq '(^|[^A-Za-z0-9_.-])(grep|egrep|fgrep|rg|ag|ack|git)([^A-Za-z0-9_-]|$)' || return 0
  cg_unquote "$(printf '%s' "$1" | sed -E "s/:\\(([^)]*)\\)/:"$'\006'"\\1"$'\006'"/g")"; uq=$(sg_redir "$UQ")   # the parentheses would split the command
  base=$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null); [ -n "$base" ] || base=$PWD
  base=$(cg_resolve "$PWD" "$base" 2>/dev/null) || base=$PWD
  cur=$base; cands=("$base"); SG_UNION=0
  case "$uq" in *'('*|*')'*|*'`'*|*popd*|*pushd*|*'cd -'*) SG_UNION=1;; esac   # subshells and cd - are not modelled: every candidate directory is searched
  while IFS= read -r seg; do
    case "$seg" in $'\004'*) piped=1; seg=${seg#$'\004'};; *) piped=0;; esac
    set -f; tk=($seg); set +f
    case "${tk[0]:-}" in cd|pushd) # honour `cd DIR &&`
      arg=""; for t in "${tk[@]:1}"; do case "$t" in -) arg=-; break;; -*) ;; *) arg=$t; break;; esac; done
      if [ -n "$arg" ] && [ "$arg" != - ] && dirp=$(cg_resolve "$cur" "$arg"); then cur=$dirp; cands+=("$dirp"); fi
      continue;;
    esac
    case "$seg" in *grep*|*rg*|*ag*|*ack*) ;; *) continue;; esac
    seg=$(printf '%s\n' "$seg" | sed -E 's/[0-9]*[<>]+[&|]?[[:space:]]*[^[:space:]]+//g')
    set -f; tk=($seg); set +f
    # command word: skip assignments, wrappers, numbers and options; behind a wrapper keep looking for the search tool
    verb=""; i=0; n=${#tk[@]}; w=0; cargs=()
    while [ "$i" -lt "$n" ]; do
      t=${tk[i]}; i=$((i+1))
      case "$t" in *=*|-*|[0-9]*) continue;; esac
      t=${t##*/}; t=$(printf '%s' "$t" | tr '[:upper:]' '[:lower:]')
      case "$t" in
        sudo|doas|command|builtin|exec|nohup|time|env|nice|ionice|timeout|xargs|stdbuf|setsid|then|do|else|elif|if|while|until|'!'|'{'|'}') w=1; continue;;
        grep|egrep|fgrep|rg|ag|ack) verb=$t; break;;
        git) # git [global options] grep
          while [ "$i" -lt "$n" ]; do
            case "${tk[i]}" in -C) cargs+=("${tk[i+1]:-.}"); i=$((i+2));; -c|--git-dir|--work-tree|--namespace|--exec-path) i=$((i+2));; -*) i=$((i+1));; *) break;; esac
          done
          [ "${tk[i]:-}" = grep ] && { verb="git grep"; i=$((i+1)); }
          break;;
        *) [ "$w" = 1 ] && continue; break;;
      esac
    done
    [ -n "$verb" ] || continue
    pos=(); SG_XF=(); SG_XD=(); SG_XP=(); SG_FOPT=(); SG_INCL=(); SG_ACKRE=(); rec=0; pat_given=0; end_opts=0; nosearch=0
    SG_TRKONLY=0; SG_PLAIN=0
    # rg/ag/git grep: a full scan (rec=1) unless EVERY option is on a known-safe list (sg_safe_opts); then the narrowed scan applies:
    # rg/ag skip hidden and gitignored files, git grep reads tracked files only. Any unknown flag, `$` word, positive glob, `-.`
    # or a RIPGREP_CONFIG_PATH keeps the full scan.
    case "$verb" in
      grep|egrep|fgrep) ;;
      rg|ag) rec=1; sg_safe_opts "$verb" "${tk[@]:i}" && SG_PLAIN=1
        if [ "$verb" = rg ] && [ "$SG_PLAIN" = 1 ]; then
          case " ${tk[*]:i} " in *" --no-config "*) ;; *) { case "$1" in *RIPGREP_CONFIG_PATH*) true;; *) [ -n "${RIPGREP_CONFIG_PATH:-}" ];; esac; } && SG_PLAIN=0;; esac
        fi;;
      "git grep") rec=1; sg_safe_opts "git grep" "${tk[@]:i}" && SG_TRKONLY=1;;
      *) rec=1;;
    esac
    while [ "$i" -lt "$n" ]; do
      t=${tk[i]}; i=$((i+1)); nxt=${tk[i]:-}
      if [ "$end_opts" = 1 ]; then
        case "$t" in :*) sg_pathspec "$t";; *) pos+=("$t");; esac; continue
      fi
      case "$t" in
        --) end_opts=1;;
        --recursive|--dereference-recursive) rec=1;;
        --directories=recurse) [ "$verb" = grep ] || [ "$verb" = egrep ] || [ "$verb" = fgrep ] && rec=1;;
        --directories) [ "$nxt" = recurse ] && rec=1; i=$((i+1));;
        --version|--help|--type-list|-V|-h) nosearch=1;;
        --files) [ "$verb" = rg ] && nosearch=1;;
        --exclude=*) SG_XF+=("${t#*=}"); SG_FOPT+=("x:${t#*=}");;
        --exclude) SG_XF+=("$nxt"); SG_FOPT+=("x:$nxt"); i=$((i+1));;
        --exclude-dir=*) SG_XD+=("${t#*=}");;
        --exclude-dir) SG_XD+=("$nxt"); i=$((i+1));;
        --include=*) SG_FOPT+=("i:${t#*=}");;
        --include) SG_FOPT+=("i:$nxt"); i=$((i+1));;
        --glob=*) sg_glob "${t#*=}";;
        --glob) sg_glob "$nxt"; i=$((i+1));;
        --iglob=*) case "${t#*=}" in '!'*) sg_glob "${t#*=}";; esac;;   # case-insensitive: only a negative one counts (under-excludes, so conservative); a positive one may whitelist hidden files and is not modelled (sg_safe_opts rejects it: full scan)
        --iglob) case "$nxt" in '!'*) sg_glob "$nxt";; esac; i=$((i+1));;
        --ignore=*) SG_XF+=("${t#*=}"); SG_XD+=("${t#*=}");;
        --ignore) SG_XF+=("$nxt"); SG_XD+=("$nxt"); i=$((i+1));;
        --ignore-dir=*) SG_XD+=("${t#*=}");;
        --ignore-dir) SG_XD+=("$nxt"); i=$((i+1));;
        --ignore-file=is:*) SG_XF+=("${t#*=is:}");;
        --ignore-file=ext:*) SG_XF+=("*.${t#*=ext:}");;
        --ignore-file=match:/*/) rx=${t#*=match:/}; SG_ACKRE+=("${rx%/}");;
        --type=*) [ "$verb" = rg ] && SG_INCL+=("*.__type_filter__");;
        --type) [ "$verb" = rg ] && SG_INCL+=("*.__type_filter__"); i=$((i+1));;
        --regexp=*|--file=*) pat_given=1;;
        --regexp|--file) pat_given=1; i=$((i+1));;
        --max-count|--after-context|--before-context|--context|--devices|--label|--binary-files|--exclude-from|--max-depth|--threads|--max-columns|--encoding|--sort|--sortr|--replace|--type-not|--type-add|--depth|--file-search-regex|--pager|--path-to-ignore|--workers|--colors|--ignore-file|--pre|--pre-glob|--path-separator) i=$((i+1));;
        --*) ;;
        -g) if [ "$verb" = rg ]; then sg_glob "$nxt"; i=$((i+1)); elif [ "$verb" = ag ]; then nosearch=1; i=$((i+1)); elif [ "$verb" = ack ]; then nosearch=1; fi;;
        -g?*) if [ "$verb" = rg ]; then sg_glob "${t#-g}"; fi;;
        -f) if [ "$verb" = ack ]; then nosearch=1; else pat_given=1; i=$((i+1)); fi;;
        -t) if [ "$verb" = rg ]; then SG_INCL+=("*.__type_filter__"); i=$((i+1)); fi;;
        -t?*) if [ "$verb" = rg ]; then SG_INCL+=("*.__type_filter__"); fi;;
        -e) pat_given=1; i=$((i+1));;
        -[A-Za-z]*) # short cluster
          case "$verb" in
            grep|egrep|fgrep) case "${t#-}" in *[rR]*) rec=1;; esac
              case "${t#-}" in *e|*f) pat_given=1; i=$((i+1));; *d) [ "$nxt" = recurse ] && rec=1; i=$((i+1));; *[mABCD]) i=$((i+1));; esac;;
            rg|ag) cl=${t#-}   # the first letter that takes an argument ends the cluster: the rest of the word is its value, or the next word when nothing follows
              while [ -n "$cl" ]; do
                cc=${cl:0:1}; cl=${cl:1}
                case "$verb:$cc" in
                  rg:[mABCjMEdTrefgt]|ag:[GmABCp])
                    case "$cc" in e|f) pat_given=1;; esac
                    if [ -z "$cl" ]; then
                      [ "$cc" = g ] && [ "$verb" = rg ] && sg_glob "$nxt"
                      [ "$cc" = t ] && [ "$verb" = rg ] && SG_INCL+=("*.__type_filter__")
                      i=$((i+1))
                    else
                      [ "$cc" = g ] && [ "$verb" = rg ] && sg_glob "$cl"
                      [ "$cc" = t ] && [ "$verb" = rg ] && SG_INCL+=("*.__type_filter__")
                    fi
                    break;;
                esac
              done;;
            ack) case "${t#-}" in *[ABCm]) i=$((i+1));; esac;;
            "git grep") case "${t#-}" in *e) pat_given=1; i=$((i+1));; *[mABC]) i=$((i+1));; esac;;
          esac;;
        :*) if [ "$verb" = "git grep" ]; then sg_pathspec "$t"; else pos+=("$t"); fi;;
        *[\<\>]*) ;;   # a stray redirect word
        -?*) ;;   # any other option word (-. -@ ...): not a path
        *) pos+=("$t");;
      esac
    done
    [ "$rec" = 1 ] && [ "$nosearch" = 0 ] || continue
    if [ "$pat_given" = 0 ] && [ ${#pos[@]} -gt 0 ]; then case "${pos[0]}" in *'$'*|*$'\003'*) ;; *) pos=("${pos[@]:1}");; esac; fi   # a `$` word may be a flag or the pattern: kept as a (searched) path
    if [ "$SG_UNION" = 1 ]; then sb=("${cands[@]}"); else sb=("$cur"); fi
    if [ ${#cargs[@]} -gt 0 ]; then   # git -C DIR (relative DIRs compound)
      local -a nb=(); for b in "${sb[@]}"; do for t in "${cargs[@]}"; do dirp=$(cg_resolve "$b" "$t") && b=$dirp; done; nb+=("$b"); done
      sb=("${nb[@]}")
    fi
    SG_VERB=$verb
    [ ${#pos[@]} -eq 0 ] && [ "$piped" = 1 ] && continue   # searches stdin
    for b in "${sb[@]}"; do
      tgts=()
      if [ ${#pos[@]} -eq 0 ]; then
        tgts+=("$b")
      else
        for t in "${pos[@]}"; do
          case "$t" in
            *'$'*|*$'\003'*) tgts+=("$b"); continue;;
            *[\*\?\[]*) # a glob: what the shell would expand it to; the directories among it are searched
              while IFS= read -r m; do
                [ -n "$m" ] || continue
                if [ -d "$b/$m" ]; then dirp=$(cg_resolve "$b" "$m") && tgts+=("$dirp")
                elif secret_path "$b/$m"; then sg_excluded "$m" || sg_deny "$m" "$b"; fi
              done < <(cd -P -- "$b" 2>/dev/null && compgen -G "$t")
              continue;;
          esac
          dirp=$(cg_resolve "$b" "$t") && tgts+=("$dirp")
        done
      fi
      for t in ${tgts[@]+"${tgts[@]}"}; do sg_scan "$t"; done
    done
  done <<SGEOF
$(sg_split "$uq")
SGEOF
  SG_TRKONLY=0; SG_PLAIN=0   # the narrowed scans belong to one search segment only (exfil_guard resets them too)
}
# exfil_guard <command>: deny whole-tree copies and finds that would read a secret file that exists in the tree, by the same
# discovery as search_guard (sg_scan: .env, .env.*, *.env, .envrc; depth <= 3; node_modules and .git skipped) and the same exclusion lists:
#  - tar c* / -c* / --create, zip -r, cp -r|-R|-a|--recursive (cp has no exclude), rsync -r|-a, git archive, git stash -u|-a|
#    --include-untracked|--all, over `.`, a directory, a glob or a bare `$`-word; tar --exclude / --exclude-from / -X, zip -x, rsync
#    --exclude / --exclude-from / -f '- GLOB' and git pathspecs ':(exclude,glob)**/.env*' keep it off the file;
#  - find ROOT ... -exec|-execdir|-ok|-okdir cat|less|head|tail|grep|cp|tar|base64|..., find ... | xargs cat|grep|..., and
#    cat $(find ...) / cat `find ...`, unless the find excludes the file (-not -name '.env*', ! -name, -not -path, -prune of it) or
#    a positive -name/-iname filter (without -o) cannot match it.
# Not covered: sh -c strings, scripts, variables holding the command or the directory, aliases, other archivers (7z, bsdtar -c is
# covered, cpio, pax, rclone, scp -r), interpreters, a find that is only listed (find . -name x -print) or fed to a non-listed verb.
EX_READERS=" cat tac less more head tail nl od xxd hexdump strings base64 grep egrep fgrep rg ag ack cp mv tar bsdtar zip rsync scp curl sed awk bat sort "
ex_reader() { case "$EX_READERS" in *" ${1##*/} "*) return 0;; esac; return 1; }
ex_clear() { SG_XF=(); SG_XD=(); SG_XP=(); SG_FOPT=(); SG_INCL=(); SG_ACKRE=(); SG_RS=(); SG_ZX=(); EX_PFX=""; SG_TRKONLY=0; SG_PLAIN=0; }
ex_cmd() { # sets EX_V (command word) and EX_I (index after it) from the array tk: assignments and wrappers are skipped
  local i=0 n=${#tk[@]} t w=0
  EX_V=""
  while [ "$i" -lt "$n" ]; do
    t=${tk[i]}; i=$((i+1))
    if [ "$w" = 1 ]; then case "$t" in -*|[0-9]*) continue;; esac; fi
    case "$t" in *=*) continue;; esac
    t=${t##*/}
    case "$t" in sudo|doas|command|builtin|exec|nohup|time|env|nice|ionice|timeout|stdbuf|setsid|then|do|else|elif|if|while|until|'!'|'{'|'}') w=1; continue;; esac
    EX_V=$t; EX_I=$i; return 0
  done
  return 1
}
ex_exfile() { # ex_exfile <file>: the lines of a tar/rsync exclude-from file become file and directory exclusions
  local f=$1 l k=0
  case "$f" in /*) ;; *) f=$EX_CUR/$f;; esac
  [ -r "$f" ] && [ -f "$f" ] || return 0
  while IFS= read -r l && [ "$k" -lt 200 ]; do
    k=$((k+1)); l=${l%$'\r'}; case "$l" in ''|'#'*) continue;; esac
    if [ "${EX_RSYNC:-0}" = 1 ]; then
      case "$l" in '+ '*) SG_RS+=("i|${l#+ }");; '- '*) SG_RS+=("x|${l#- }");; *) SG_RS+=("${EX_FROMKIND:-x}|$l");; esac
    else SG_XF+=("$l"); SG_XD+=("$l"); fi
  done < "$f"
}
ex_targets() { # ex_targets <base> <words...>: scans what each word names, as the shell would expand it
  local b=$1 t m dirp cnt; shift
  EX_WHAT=${EX_WHAT:-a whole-tree read}
  for t in "$@"; do
    EX_PFX=""
    case "$t" in
      *'$'*|*$'\003'*) sg_scan "$b"; continue;;
      *[\*\?\[]*)
        cnt=0
        while IFS= read -r m; do
          [ -n "$m" ] || continue
          cnt=$((cnt+1)); [ "$cnt" -le 1000 ] || { sg_scan "$b"; break; }   # a glob with more matches than this is judged as the whole directory
          if [ -d "$b/$m" ]; then EX_PFX=${m#./}; EX_PFX=${EX_PFX%/}; dirp=$(cg_resolve "$b" "$m") && sg_scan "$dirp"; EX_PFX=""
          elif secret_path "$b/$m"; then sg_excluded "$m" || sg_deny "$m" "$b"; fi
        done < <(cd -P -- "$b" 2>/dev/null && compgen -G "$t")
        continue;;
    esac
    EX_PFX=${t#./}; EX_PFX=${EX_PFX#/}; EX_PFX=${EX_PFX%/}; [ "$EX_PFX" = . ] && EX_PFX=""
    dirp=$(cg_resolve "$b" "$t") && sg_scan "$dirp"
  done
}
ex_find() { # words after find: the expression is split at top-level -o into branches; each branch keeps its own filters
  local t nxt neg=0 inroots=1 x depth=0 ign=0 nb=0 i
  local -a bp=() bn=() gs=() ap=() xf=() allp=()
  local bpr=0 bex=0 brd=0 bany=0 allhave=1 nact=0 anyread=0
  local -a rpr=() rrd=() rex=() rps=() rns=()   # per closed branch (patterns joined with \001)
  ex_clear; FD_ROOTS=(); FD_PEND=1
  fd_close() {
    if [ "$bany" = 1 ]; then
      rps[nb]=$(IFS=$'\001'; printf '%s' "${bp[*]:-}"); rns[nb]=$(IFS=$'\001'; printf '%s' "${bn[*]:-}")
      rpr[nb]=$bpr; rrd[nb]=$brd; rex[nb]=$bex; nb=$((nb+1))
    fi
    bp=(); bn=(); bpr=0; bex=0; brd=0; bany=0; neg=0
  }
  while [ $# -gt 0 ]; do
    t=$1; shift
    if [ "$inroots" = 1 ]; then case "$t" in -*|'!'|'\('|'(') inroots=0;; *) FD_ROOTS+=("$t"); continue;; esac; fi
    case "$t" in
      -not|'!') neg=$((1-neg)); continue;;
      '\('|'(') gs[depth]=$neg; [ "$neg" = 1 ] && ign=$((ign+1)); depth=$((depth+1)); neg=0; bany=1; continue;;
      '\)'|')') if [ "$depth" -gt 0 ]; then depth=$((depth-1)); [ "${gs[depth]:-0}" = 1 ] && ign=$((ign-1)); fi; neg=0; continue;;
      -name|-iname|-path|-ipath|-wholename|-iwholename) nxt=${1:-}; [ $# -gt 0 ] && shift; bany=1
        if [ "$ign" = 0 ]; then
          if [ "$neg" = 1 ]; then [ "$depth" = 0 ] && bn+=("$nxt"); else bp+=("$nxt"); fi
        fi;;
      -prune) bpr=1; bany=1;;
      -o|-or) if [ "$depth" = 0 ]; then fd_close; continue; fi;;
      -exec|-execdir|-ok|-okdir) bex=1; bany=1; ex_reader "${1:-x}" && brd=1
        while [ $# -gt 0 ]; do x=$1; shift; case "$x" in $'\003'|+) break;; esac; done;;
      *) bany=1;;
    esac
    neg=0
  done
  fd_close
  # a branch that only prunes (-name X -prune) keeps the files it matches out of the branches after it; a branch with a reading
  # exec is an action branch; without one every other branch counts (its files are listed into xargs / a substitution).
  # Positive name filters limit the search only when every action branch has one; -not -name counts for a single action branch.
  for ((i=0;i<nb;i++)); do [ "${rrd[i]}" = 1 ] && anyread=1; done
  for ((i=0;i<nb;i++)); do
    if [ "${rpr[i]}" = 1 ] && [ "${rex[i]}" = 0 ] && [ -z "${rns[i]}" ]; then
      if [ "$nact" = 0 ]; then
        IFS=$'\001' read -r -a ap <<< "${rps[i]}"
        for x in ${ap[@]+"${ap[@]}"}; do [ -n "$x" ] && { SG_XF+=("$x"); SG_XD+=("$x"); }; done
      fi
      continue
    fi
    if [ "$anyread" = 1 ]; then [ "${rrd[i]}" = 1 ] || continue; fi
    nact=$((nact+1))
    if [ -z "${rps[i]}" ]; then allhave=0; else IFS=$'\001' read -r -a ap <<< "${rps[i]}"; allp+=("${ap[@]}"); fi
    IFS=$'\001' read -r -a xf <<< "${rns[i]}"
  done
  [ "$nact" -ge 1 ] || return 0
  if [ "$allhave" = 1 ] && [ "${#allp[@]}" -gt 0 ]; then SG_INCL=("${allp[@]}"); fi
  if [ "$nact" = 1 ]; then for x in ${xf[@]+"${xf[@]}"}; do [ -n "$x" ] && SG_XF+=("$x"); done; fi
  [ "$anyread" = 1 ] || [ "$EX_SUBFIND" = 1 ] || return 0
  EX_WHAT="find (-exec or command substitution) reading files"
  [ "${#FD_ROOTS[@]}" -gt 0 ] || FD_ROOTS=(.)
  ex_targets "$EX_CUR" "${FD_ROOTS[@]}"
}
ex_xargs() { # words after xargs; the previous segment was a find when EX_PREV_FIND=1
  while [ $# -gt 0 ]; do
    case "$1" in -I|-n|-P|-L|-s|-E|-d|-a|--max-args|--max-procs|--max-lines|--replace|--delimiter|--arg-file|--eof) shift; [ $# -gt 0 ] && shift; continue;; -*) shift; continue;; esac
    break
  done
  [ -n "${1:-}" ] && ex_reader "$1" && [ "$EX_PREV_FIND" = 1 ] || return 0
  EX_WHAT="find piped into xargs ${1##*/}"
  [ "${#FD_ROOTS[@]}" -gt 0 ] || FD_ROOTS=(.)
  ex_targets "$EX_CUR" "${FD_ROOTS[@]}"
}
ex_tar() { # words after tar
  local t cl first=1 create=0 tb=$EX_CUR ch idx letters
  local -a paths=()
  ex_clear
  while [ $# -gt 0 ]; do
    t=$1; shift
    case "$t" in
      --create) create=1;;
      --exclude=*) SG_XF+=("${t#*=}"); SG_XD+=("${t#*=}");;
      --exclude) SG_XF+=("${1:-}"); SG_XD+=("${1:-}"); [ $# -gt 0 ] && shift;;
      --exclude-from=*) ex_exfile "${t#*=}";;
      --exclude-from) ex_exfile "${1:-}"; [ $# -gt 0 ] && shift;;
      --directory=*) tb=$(cg_resolve "$tb" "${t#*=}") || tb=$EX_CUR;;
      --directory) tb=$(cg_resolve "$tb" "${1:-.}") || tb=$EX_CUR; [ $# -gt 0 ] && shift;;
      --file|--files-from|--exclude-tag|--exclude-tag-all|--exclude-tag-under|--exclude-ignore|--use-compress-program|--transform|--xform|--strip-components|--owner|--group|--mode) [ $# -gt 0 ] && shift;;
      --*) ;;
      -?*|*) cl=${t#-}
        if [ "$first" = 0 ] && [ "${t#-}" = "$t" ]; then paths+=("$t"); continue; fi
        first=0
        case "$cl" in *c*) create=1;; esac
        # arguments are consumed in letter order: C is a directory, X an exclude file, f the archive
        idx=0; letters=$cl
        while [ -n "$letters" ]; do ch=${letters:0:1}; letters=${letters:1}
          case "$ch" in f|C|X) if [ "$idx" -lt $# ]; then
              case "$ch" in C) tb=$(cg_resolve "$tb" "${@:idx+1:1}") || tb=$EX_CUR;; X) ex_exfile "${@:idx+1:1}";; esac
              idx=$((idx+1)); fi;; esac
        done
        shift "$idx";;
    esac
    first=0
  done
  [ "$create" = 1 ] && [ "${#paths[@]}" -gt 0 ] || return 0
  EX_WHAT="tar create"; ex_targets "$tb" "${paths[@]}"
}
ex_zip() { # words after zip
  local t mode="" rec=0
  local -a pos=()
  ex_clear
  for t in "$@"; do
    case "$t" in
      -x|--exclude) mode=x;;
      -i|--include) mode=i;;
      --recurse-paths) rec=1; mode="";;
      -?*) mode=""; case "${t#-}" in *[rR]*) rec=1;; esac;;
      *) case "$mode" in x) SG_ZX+=("$t");; i) ;; *) pos+=("$t");; esac;;
    esac
  done
  [ "$rec" = 1 ] && [ "${#pos[@]}" -gt 1 ] || return 0
  EX_WHAT="zip -r"; ex_targets "$EX_CUR" "${pos[@]:1}"
}
ex_cp() { # words after cp
  local t rec=0 td=0
  local -a pos=()
  ex_clear
  while [ $# -gt 0 ]; do
    t=$1; shift
    case "$t" in
      --recursive|--archive) rec=1;;
      --target-directory=*) td=1;;
      --target-directory) td=1; [ $# -gt 0 ] && shift;;
      --*) ;;
      -?*) case "${t#-}" in *[rRa]*) rec=1;; esac; case "${t#-}" in *t) td=1; [ $# -gt 0 ] && shift;; *S) [ $# -gt 0 ] && shift;; esac;;
      *) pos+=("$t");;
    esac
  done
  [ "$rec" = 1 ] || return 0
  [ "$td" = 1 ] || { [ "${#pos[@]}" -gt 0 ] && unset 'pos[${#pos[@]}-1]'; }   # the last word is the destination
  [ "${#pos[@]}" -gt 0 ] || return 0
  EX_WHAT="cp -r (cp has no exclude option)"; ex_targets "$EX_CUR" "${pos[@]}"
}
ex_rsync() { # words after rsync
  local t rec=0 v kind rule
  local -a pos=()
  ex_clear
  while [ $# -gt 0 ]; do
    t=$1; shift
    case "$t" in
      --recursive|--archive) rec=1;;
      --exclude-from=*) EX_RSYNC=1 EX_FROMKIND=x ex_exfile "${t#*=}";;
      --exclude-from) EX_RSYNC=1 EX_FROMKIND=x ex_exfile "${1:-}"; [ $# -gt 0 ] && shift;;
      --include-from=*) EX_RSYNC=1 EX_FROMKIND=i ex_exfile "${t#*=}";;
      --include-from) EX_RSYNC=1 EX_FROMKIND=i ex_exfile "${1:-}"; [ $# -gt 0 ] && shift;;
      --exclude=*|--include=*|--filter=*) ;;   # the rules are read in order from the raw command below
      --exclude|--include|--filter|-f) [ $# -gt 0 ] && shift;;
      --rsh|--port|--files-from|--rsync-path|--log-file|--backup-dir|--suffix|--timeout|--bwlimit|--chmod|--out-format|-e|-M) [ $# -gt 0 ] && shift;;
      --*) ;;
      -?*) case "${t#-}" in *[ra]*) rec=1;; esac; case "${t#-}" in *e) [ $# -gt 0 ] && shift;; esac;;
      *) pos+=("$t");;
    esac
  done
  [ "$rec" = 1 ] && [ "${#pos[@]}" -gt 1 ] || return 0
  unset 'pos[${#pos[@]}-1]'
  # include/exclude/filter rules: the first rule that matches a file decides, so their order matters (the quote pass hides quoted ones)
  while IFS= read -r v; do
    v=${v#"${v%%[![:space:]]*}"}; kind=${v%%[= ]*}; rule=${v#"$kind"}; rule=${rule#[= ]}; rule=${rule#"${rule%%[![:space:]]*}"}
    case "$rule" in \"*\"|\'*\') rule=${rule:1:${#rule}-2};; esac
    case "$kind" in
      --exclude) SG_RS+=("x|$rule");;
      --include) SG_RS+=("i|$rule");;
      --filter|-f) case "$rule" in '+'*) rule=${rule#+}; SG_RS+=("i|${rule# }");; '-'*) rule=${rule#-}; SG_RS+=("x|${rule# }");; esac;;
    esac
  done < <(printf '%s\n' "$EX_RAW" | grep -oE "(^|[[:space:]])(--include|--exclude|--filter|-f)(=|[[:space:]]+)(\"[^\"]*\"|'[^']*'|[^[:space:];&|<>]+)")
  EX_WHAT="rsync"; ex_targets "$EX_CUR" "${pos[@]}"
}
ex_inscope() { # ex_inscope <path relative to the git directory>: 0 when one of the pathspec words in pos covers it (none: everything)
  local p f=$1
  [ "${#pos[@]}" -gt 0 ] || return 0
  for p in "${pos[@]}"; do
    p=${p#./}; p=${p%/}
    case "$p" in ''|.) return 0;; esac
    case "$f" in "$p"|"$p"/*) return 0;; esac
    sg_match "$f" "$p" && return 0
  done
  return 1
}
ex_gitlist() { # ex_gitlist <git dir> <git args...>: a secret file in the NUL-separated file list is denied unless a filter keeps it out
  local cb=$1 f out
  shift
  out=$(git -C "$cb" "$@" 2>/dev/null | tr '\0' '\001'; exit "${PIPESTATUS[0]}") || return 1
  while IFS= read -r -d $'\001' f; do
    case "${f##*/}" in .env|.env.*|*.env|.envrc) ;; *) continue;; esac
    ex_inscope "$f" || continue
    secret_path "$cb/$f" || continue
    sg_excluded "$f" && continue
    sg_deny "$f" "$cb"
  done <<< "$out"$'\001'
  return 0
}
ex_git() { # words after git
  local t sub="" cb=$EX_CUR u=0 all=0 dd=0 treeish="" r hadtree=0 save=0 push=0 letters ch
  local -a pos=()
  ex_clear
  while [ $# -gt 0 ]; do
    case "$1" in
      -C) shift; r=$(cg_resolve "$cb" "${1:-.}") && cb=$r; [ $# -gt 0 ] && shift;;
      -c|--git-dir|--work-tree|--namespace|--exec-path|--config-env) shift; [ $# -gt 0 ] && shift;;
      -*) shift;;
      *) break;;
    esac
  done
  sub=${1:-}; [ -n "$sub" ] && shift
  case "$sub" in
    archive)
      while [ $# -gt 0 ]; do
        t=$1; shift
        case "$t" in
          --remote=*) return 0;;
          -o|--output|--prefix|--format|--remote|--exec|--add-file) [ $# -gt 0 ] && shift;;
          -*) ;;
          :*) sg_pathspec "$t";;
          *) if [ "$hadtree" = 0 ]; then hadtree=1; treeish=$t; else pos+=("$t"); fi;;
        esac
      done
      EX_WHAT="git archive (no exclude option; use a pathspec like ':(exclude,glob)**/.env*')"
      # an archive holds the tracked files of the tree-ish, not what is on disk: judge the files git lists for it
      [ -n "$treeish" ] && case "$treeish" in *[\$\`]*) ;; *) ex_gitlist "$cb" ls-tree -r --name-only -z "$treeish" && return 0;; esac
      [ "${#pos[@]}" -gt 0 ] || pos=(.)
      ex_targets "$cb" "${pos[@]}";;
    stash)
      while [ $# -gt 0 ]; do
        t=$1; shift
        if [ "$dd" = 1 ]; then case "$t" in :*) sg_pathspec "$t";; *) pos+=("$t");; esac; continue; fi
        case "$t" in
          --) dd=1;;
          -m|--message) [ $# -gt 0 ] && shift;;
          --message=*) ;;
          --*) r=${t#--}; r=${r%%=*}; [ -n "$r" ] && { case include-untracked in "$r"*) u=1;; esac; case all in "$r"*) u=1; all=1;; esac; };;
          -?*) letters=${t#-}   # -um MSG: letters after m are the message, a trailing m takes the next word
            while [ -n "$letters" ]; do ch=${letters:0:1}; letters=${letters:1}
              case "$ch" in u) u=1;; a) u=1; all=1;; m) [ -z "$letters" ] && [ $# -gt 0 ] && shift; break;; esac
            done;;
          :*) sg_pathspec "$t";;
          save) save=1;;
          push) push=1;;
          create|store) ;;
          *) [ "$push" = 1 ] && pos+=("$t");;   # without "push" a bare word is the legacy stash message, not a pathspec
        esac
      done
      [ "$u" = 1 ] || return 0
      EX_WHAT="git stash --include-untracked (stash pathspecs: git stash push -- <paths>)"
      # untracked files are stashed, ignored ones only with -a: judge the files git lists
      if [ "$all" = 1 ]; then ex_gitlist "$cb" ls-files -z --others && return 0
      else ex_gitlist "$cb" ls-files -z --others --exclude-standard && return 0; fi
      [ "${#pos[@]}" -gt 0 ] || pos=(.)
      ex_targets "$cb" "${pos[@]}";;
  esac
}
exfil_guard() {
  local flat uq seg piped base arg dirp t
  local -a tk
  SG_TRKONLY=0; SG_PLAIN=0   # a git grep / rg segment of search_guard must not leak its narrowed scan into the tree-copy checks
  flat=${1//[\"\'\\]/}
  printf '%s\n' "$flat" | grep -Eq '(^|[^A-Za-z0-9_.-])(tar|bsdtar|zip|cp|rsync|git|find|xargs)([^A-Za-z0-9_-]|$)' || return 0
  cg_unquote "$(printf '%s' "$1" | sed -E "s/:\\(([^)]*)\\)/:"$'\006'"\\1"$'\006'"/g")"; uq=$(sg_redir "$UQ")
  base=$(printf '%s' "$in" | jq -r '.cwd // empty' 2>/dev/null); [ -n "$base" ] || base=$PWD
  base=$(cg_resolve "$PWD" "$base" 2>/dev/null) || base=$PWD
  EX_RAW=$1; EX_CUR=$base; EX_SUBFIND=0; EX_PREV_FIND=0; FD_PEND=0; FD_ROOTS=()
  printf '%s\n' "$uq" | grep -Eq '(^|[^A-Za-z0-9_.-])(cat|tac|less|more|head|tail|nl|od|xxd|strings|base64|grep|egrep|fgrep|rg|cp|mv|tar|zip|sed|awk|curl|scp|rsync)[[:space:]][^;&|]*(\$\(|`)[[:space:]]*find[[:space:]]' && EX_SUBFIND=1
  while IFS= read -r seg; do
    case "$seg" in $'\004'*) piped=1; seg=${seg#$'\004'};; *) piped=0;; esac
    EX_PREV_FIND=$FD_PEND; FD_PEND=0
    set -f; tk=($seg); set +f
    [ "${#tk[@]}" -gt 0 ] || continue
    case "${tk[0]}" in cd|pushd)
      arg=""; for t in "${tk[@]:1}"; do case "$t" in -) arg=-; break;; -*) ;; *) arg=$t; break;; esac; done
      if [ -n "$arg" ] && [ "$arg" != - ] && dirp=$(cg_resolve "$EX_CUR" "$arg"); then EX_CUR=$dirp; fi
      continue;;
    esac
    ex_cmd || continue
    set -f; set -- ${tk[@]:EX_I}; set +f   # the words are not globbed here
    case "$EX_V" in
      find) ex_find "$@";;
      xargs) [ "$piped" = 1 ] && ex_xargs "$@";;
      tar|bsdtar) ex_tar "$@";;
      zip) ex_zip "$@";;
      cp) ex_cp "$@";;
      rsync) ex_rsync "$@";;
      git) ex_git "$@";;
    esac
  done <<EXEOF
$(sg_split "$uq")
EXEOF
}
# Bash: best-effort scan of the command's words for secret files (cat .env, echo > .env, source .env,
# grep K path/.env, cp ~/.ssh/id_rsa x, anything under ~/.config/gcloud even when @ splits the word). Not a sandbox: variables, globs and scripts can still reach files.
cmd=$(printf '%s' "$in" | jq -r '.tool_input.command // empty')
if [ -n "$cmd" ]; then
  # One pass (no per-word subshells): split on shell metacharacters incl. : @ { } (HEAD:.env, curl -F @.env,
  # {.env,x}), lower-case once, map \ to /, drop trailing / and . so ".env\" and ".env/" still name .env.
  # A credential path behind $HOME / ${HOME} / "$HOME" is judged as ~/...; /proc/<anything>/environ ($$, $PPID) is blocked
  # whole, since $ splits the word.
  hcmd=$cmd
  # the operand of an exclusion option of a search command (grep --exclude=.env*, rg -g '!.env*') names what NOT to read
  if printf '%s\n' "$cmd" | grep -Eiq '(^|[^A-Za-z0-9_.-])(grep|egrep|fgrep|rg|ag|ack|git|tar|bsdtar|zip|rsync|find)([^A-Za-z0-9_-]|$)'; then
    hcmd=$(sg_strip_excl "$cmd")
  fi
  hcmd=$(printf '%s\n' "$hcmd" | sed -E -e 's/""//g' -e "s/''//g" -e 's/"\$\{HOME\}"/~/g' -e 's/"\$HOME"/~/g' -e 's/\$\{HOME\}/~/g' -e 's/\$HOME([^A-Za-z0-9_]|$)/~\1/g')
  if printf '%s\n' "$cmd" | grep -Eq '/proc/[^[:space:];&|<>()]*/environ([^A-Za-z0-9_.-]|$)'; then
    rule=proc-environ; echo "Blocked: /proc/*/environ holds a process's environment (tokens, keys) and is off-limits." >&2; exit 2
  fi
  words=$(printf '%s\n' "$hcmd" | tr '\t;&|<>(){}=`$"'"'"',:@' '\n' | tr ' ' '\n' | tr '[:upper:]' '[:lower:]' |
    sed -e 's#\\#/#g' -e 's#[/.]*$##' |
    grep -E '(^|/)(\.env([.*?[~].*)?|\.envrc|id_(rsa|dsa|ecdsa|ed25519)|credentials|\.netrc|\.pgpass|\.git-credentials|gradle\.properties|config|config\.json|\.pypirc|secrets\.(json|ya?ml|toml)|\.npmrc|application_default_credentials\.json|credentials\.db|access_tokens\.db|legacy_credentials|environ)$|(^|/)\.config/gcloud(/|$)')
  # secrets.json / secrets.yaml named in a commit message, PR title or body is text, not a read: judged on the command without those quoted operands
  smsg=$hcmd
  if printf '%s\n' "$cmd" | grep -Eq '(^|[^A-Za-z0-9_./-])(git[^;&|]*[[:space:]]commit|gh[[:space:]]+(pr|issue))([^A-Za-z0-9_-]|$)'; then
    smsg=$(printf '%s\n' "$hcmd" | sed -E -e 's/(-m|--message|--title|--body|-t|-b)([[:space:]]+|=)"[^"]*"//g' -e "s/(-m|--message|--title|--body|-t|-b)([[:space:]]+|=)'[^']*'//g")
  fi
  set -f; BASH_CTX=1
  for w in $words; do
    case "${w##*/}" in secrets.*) printf '%s\n' "$smsg" | grep -qiF -- "${w##*/}" || continue;; esac
    check_path "$w"
    case "${w##*/}" in .env\**|.env\?*|.env\[*|.env~*) rule=env-glob; echo "Blocked: .env files are off-limits (glob or backup name)." >&2; exit 2;; esac
  done
  set +f
  glob_guard "$cmd"
  build_guard "$cmd"
  search_guard "$cmd"
  exfil_guard "$cmd"
  kit_bash_guard "$cmd"
  strict_shell "$cmd"
  expand_guard "$cmd"
  env_dump "$cmd"
  push_guard "$cmd"
  commit_guard "$cmd"
fi
body=$(printf '%s' "$in" | jq -r '[.tool_input.content, .tool_input.new_string, .tool_input.new_source, (.tool_input.edits[]?.new_string)] | map(select(. != null)) | join("\n")')
if printf '%s' "$body" | grep -Eq '(AKIA|ASIA)[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|(^|[^A-Za-z0-9_])ya29\.[0-9A-Za-z_-]{40,}|npm_[A-Za-z0-9]{36}|glpat-[A-Za-z0-9_-]{20,}|SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}|(sk|rk)_live_[A-Za-z0-9]{16,}|(^|[^A-Za-z0-9_])hf_[A-Za-z0-9]{34,}|-----BEGIN ([A-Z]+ )*PRIVATE KEY( BLOCK)?-----|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{60,}|xox[baprs]-[A-Za-z0-9-]{10,}|(^|[^A-Za-z0-9])sk-(ant-|proj-)?[A-Za-z0-9_-]{32,}'; then
  rule=secret-content; echo "Blocked: content looks like a secret. Use env/config injection instead." >&2; exit 2
fi
exit 0
