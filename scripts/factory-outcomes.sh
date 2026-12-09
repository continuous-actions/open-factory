#!/usr/bin/env bash
# Link run records to what happened to their work: did the PR merge, get closed, or sit open?
# Usage: scripts/factory-outcomes.sh [--runs DIR] [--no-write]
# For each .factory/runs/<id>.json that has a branch, asks GitHub for the pull request whose head is that branch (needs gh and jq)
# and writes .factory/runs/<id>.outcome.json {pr, state: merged|closed|open|none, checked}. Prints counts per tool. Parallel-lane records have no branch and are not counted.
# Run records and branch names are data: the branch goes to gh as a field value, never into a shell string.
# shellcheck disable=SC2015
set -u
umask 077
die() { echo "factory-outcomes: $*" >&2; exit 2; }
RUNS=""; WRITE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --runs) [ $# -ge 2 ] || die "--runs needs a directory"; RUNS=$2; shift 2;;
    --no-write) WRITE=0; shift;;
    -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *) die "unknown argument: $1";;
  esac
done
command -v jq >/dev/null 2>&1 || die "jq not found"
[ -n "$RUNS" ] || { ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository"; RUNS="$ROOT/.factory/runs"; }
[ -d "$RUNS" ] && [ ! -L "$RUNS" ] || { echo "factory-outcomes: no run records ($RUNS not found)"; exit 0; }
# test hook, honoured only under OPEN_FACTORY_RUN_TEST=1: a command that prints the PR JSON array for "$1" (a branch)
GH=(gh api -X GET)
OWNER_REPO='repos/{owner}/{repo}/pulls'
lookup() { # BRANCH STARTED -> prints "merged|closed|open|none PRNUMBER"
  local out
  if [ "${OPEN_FACTORY_RUN_TEST:-}" = 1 ] && [ -n "${OPEN_FACTORY_OUTCOMES_CMD:-}" ]; then out=$("$OPEN_FACTORY_OUTCOMES_CMD" "$1" 2>/dev/null) || return 1
  else
    command -v gh >/dev/null 2>&1 || return 1
    local owner; owner=$(git remote get-url origin 2>/dev/null | sed -E 's#/+$##; s#\.git$##; s#^.*[:/]([^/:]+)/[^/]+$#\1#')
    case "$owner" in ''|*[!A-Za-z0-9-]*) return 1;; esac
    out=$("${GH[@]}" "$OWNER_REPO" -f state=all -f per_page=5 -f head="$owner:$1" 2>/dev/null) || return 1
  fi
  # only PRs created at or after the run started (a reused branch name must not inherit an older PR's outcome)
  printf '%s' "$out" | jq -r --arg st "$2" '(if type=="array" then map(select($st=="" or ((.created_at // "9999") >= $st))) else [] end) | if length>0 then (sort_by(.number) | last) | "\(if .merged_at then "merged" elif .state=="closed" then "closed" else "open" end) \(.number)" else "none 0" end' 2>/dev/null
}
FAILED=0
tmp=$(mktemp) || die "mktemp failed"; trap 'rm -f "$tmp"' EXIT
for f in "$RUNS"/*.json; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  case "$f" in *.outcome.json|*.plan.json) continue;; esac
  rec=$(jq -r 'select(type=="object" and (.outcome // "")=="completed" and ((.branch // "")|tostring)!="" and ((.id // "")|tostring)!="") | "\((.id // "")|tostring)\t\((.tool // "unknown")|tostring)\t\((.branch // "")|tostring)\t\((.started // "")|tostring)"' "$f" 2>/dev/null) || continue
  [ -n "$rec" ] || continue
  IFS=$'\t' read -r id tool br st <<< "$rec"
  case "$tool" in ''|*[!A-Za-z0-9._-]*) continue;; esac
  case "$st" in *[!0-9A-Za-z:.+-]*) st="";; esac
  case "$id" in ''|*[!A-Za-z0-9._-]*) continue;; esac
  case "$br" in ''|-*|*[!A-Za-z0-9._/-]*) continue;; esac
  res=$(lookup "$br" "$st") || { echo "factory-outcomes: could not look up $id (gh missing or not authenticated); skipped" >&2; FAILED=$((FAILED + 1)); continue; }
  state=${res%% *}; pr=${res#* }
  printf '%s\t%s\n' "$tool" "$state" >> "$tmp"
  if [ "$WRITE" = 1 ]; then
    dest="$RUNS/$id.outcome.json"
    if [ -L "$dest" ] || [ -d "$dest" ]; then echo "factory-outcomes: $dest is a symlink or directory; not writing" >&2; continue; fi
    t=$(mktemp "$RUNS/.tmp.XXXXXX") || { echo "factory-outcomes: cannot create temp file in $RUNS" >&2; continue; }
    jq -n --arg s "$state" --argjson pr "$pr" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{state:$s, pr:(if $pr==0 then null else $pr end), checked:$t}' > "$t" && mv -f "$t" "$dest" || rm -f "$t"
  fi
done
[ -s "$tmp" ] || { [ "$FAILED" = 0 ] && echo "factory-outcomes: no completed runs with a branch" || echo "factory-outcomes: $FAILED lookups failed" >&2; exit "$([ "$FAILED" = 0 ] && echo 0 || echo 1)"; }
awk -F'\t' '{c[$1" "$2]++; t[$1]=1} END{for(k in t) printf "%-10s merged=%d closed=%d open=%d none=%d\n", k, c[k" merged"], c[k" closed"], c[k" open"], c[k" none"]}' "$tmp" | sort
if [ "$FAILED" != 0 ]; then echo "factory-outcomes: $FAILED lookups failed; the counts above are partial" >&2; exit 1; fi
