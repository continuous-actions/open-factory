#!/usr/bin/env bash
# PreToolUse (Edit|Write|MultiEdit|NotebookEdit|Read|Grep|Bash): block .env access and obvious secrets in written content.
# Fails closed if jq is missing. Bash is checked best-effort by command words (cat .env, > .env, source .env); variables, globs and scripts can still bypass it, so use a sandbox for untrusted runs.
command -v jq >/dev/null || { echo "Blocked: open-factory secret guard requires jq." >&2; exit 2; }
in=$(cat)
f=$(printf '%s' "$in" | jq -r '.tool_input.file_path // .tool_input.notebook_path // .tool_input.path // empty')
f=${f//\\//}   # Windows backslashes -> slashes
# check_path <path>: exit 2 if it names a secret file (.env*, private keys, cloud credentials)
check_path() {
  local lc
  lc=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  while case "$lc" in *[[:space:]/.]) true;; *) false;; esac; do lc=${lc%?}; done   # trailing space/slash/dot
  case "$lc" in
    *.example|*.sample|*.template) ;;
    */.env|*/.env.*|.env|.env.*|*.env|*/.envrc|.envrc)
      echo "Blocked: .env files are off-limits. Do not work around this; the user must handle .env themselves.${BASH_CTX:+ If you only need to mention the name (commit message, docs), write the text to a file and use git commit -F or gh pr create --body-file; never read or write the file itself.}" >&2; exit 2;;
    */id_rsa|*/id_dsa|*/id_ecdsa|*/id_ed25519|id_rsa|id_dsa|id_ecdsa|id_ed25519|*/.aws/credentials|*/.netrc|.netrc|*/.pgpass|*/.git-credentials|*/.ssh|.ssh)
      echo "Blocked: private key / credential files are off-limits unless the user explicitly authorizes." >&2; exit 2;;
  esac
}
check_path "$f"
# Grep's glob names files too: a glob aimed at .env or a key must not slip past the path check.
g=$(printf '%s' "$in" | jq -r '.tool_input.glob // empty' | tr '[:upper:]' '[:lower:]'); g=${g//\\//}
if [ -n "$g" ]; then
  check_path "$g"
  case "$g" in */.ssh/*|.ssh/*|.ssh) echo "Blocked: a glob into .ssh is off-limits." >&2; exit 2;; esac
  case "${g##*/}" in
    *.example|*.sample|*.template) ;;
    .env\**|.en\?*|.e\?v*|.e\*|*.env|.envrc*|*\{*env*|*\[*env*|*\[*en\]*|.\[*|.e\[*|.en\[*|id_rsa|id_rsa.*|id_rsa\*|id_dsa*|id_ecdsa*|id_ed25519*|id_\*) echo "Blocked: a glob aimed at .env or key files is off-limits." >&2; exit 2;;
  esac
fi
# A symlink must not smuggle a secret path past the name check: judge the resolved target too.
if [ -n "$f" ]; then   # always resolve: a symlinked directory (~/.aws -> elsewhere) hides the name too
  tgt=$(readlink -f "$f" 2>/dev/null || realpath "$f" 2>/dev/null || true)   # no-op on old macOS lacking both
  [ -n "$tgt" ] && [ "$tgt" != "$f" ] && check_path "${tgt//\\//}"
fi
# Bash: best-effort scan of the command's words for secret files (cat .env, echo > .env, source .env,
# grep K path/.env, cp ~/.ssh/id_rsa x). Not a sandbox: variables, globs and scripts can still reach files.
cmd=$(printf '%s' "$in" | jq -r '.tool_input.command // empty')
if [ -n "$cmd" ]; then
  # One pass (no per-word subshells): split on shell metacharacters incl. : @ { } (HEAD:.env, curl -F @.env,
  # {.env,x}), lower-case once, map \ to /, drop trailing / and . so ".env\" and ".env/" still name .env.
  words=$(printf '%s\n' "$cmd" | tr '\t;&|<>(){}=`$"'"'"',:@' '\n' | tr ' ' '\n' | tr '[:upper:]' '[:lower:]' |
    sed -e 's#\\#/#g' -e 's#[/.]*$##' |
    grep -E '(^|/)(\.env([.*?[~].*)?|\.envrc|id_(rsa|dsa|ecdsa|ed25519)|credentials|\.netrc|\.pgpass|\.git-credentials)$')
  set -f; BASH_CTX=1
  for w in $words; do
    check_path "$w"
    case "${w##*/}" in .env\**|.env\?*|.env\[*|.env~*) echo "Blocked: .env files are off-limits (glob or backup name)." >&2; exit 2;; esac
  done
  set +f
fi
body=$(printf '%s' "$in" | jq -r '[.tool_input.content, .tool_input.new_string, .tool_input.new_source, (.tool_input.edits[]?.new_string)] | map(select(. != null)) | join("\n")')
if printf '%s' "$body" | grep -Eq '(AKIA|ASIA)[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|(^|[^A-Za-z0-9_])ya29\.[0-9A-Za-z_-]{40,}|npm_[A-Za-z0-9]{36}|glpat-[A-Za-z0-9_-]{20,}|SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}|(sk|rk)_live_[A-Za-z0-9]{16,}|(^|[^A-Za-z0-9_])hf_[A-Za-z0-9]{34,}|-----BEGIN ([A-Z]+ )*PRIVATE KEY( BLOCK)?-----|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{60,}|xox[baprs]-[A-Za-z0-9-]{10,}|(^|[^A-Za-z0-9])sk-(ant-|proj-)?[A-Za-z0-9_-]{32,}'; then
  echo "Blocked: content looks like a secret. Use env/config injection instead." >&2; exit 2
fi
exit 0
