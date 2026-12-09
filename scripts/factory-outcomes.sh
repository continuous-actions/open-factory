#!/usr/bin/env bash
# Link run records to what happened to their work: did the PR merge, get closed, or sit open?
# Usage: scripts/factory-outcomes.sh [--runs DIR] [--no-write]
# For each .factory/runs/<id>.json that has a branch, asks GitHub for the pull request whose head is that branch (needs gh and jq)
# and writes .factory/runs/<id>.outcome.json {pr, state: merged|closed|open|none, checked}. Prints counts per tool.
# Run records and branch names are data: the branch goes to gh as a field value, never into a shell string.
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
lookup() { # BRANCH -> prints "merged|closed|open|none PRNUMBER"
  local out
  if [ "${OPEN_FACTORY_RUN_TEST:-}" = 1 ] && [ -n "${OPEN_FACTORY_OUTCOMES_CMD:-}" ]; then out=$("$OPEN_FACTORY_OUTCOMES_CMD" "$1" 2>/dev/null) || return 1
  else
    command -v gh >/dev/null 2>&1 || return 1
    out=$("${GH[@]}" "$OWNER_REPO" -f state=all -f per_page=5 -f head="$(git remote get-url origin 2>/dev/null | sed -E 's#^.*[:/]([^/]+)/[^/]+$#\1#'):$1" 2>/dev/null) || return 1
  fi
  printf '%s' "$out" | jq -r 'if type=="array" and length>0 then (sort_by(.number) | last) | "\(if .merged_at then "merged" elif .state=="closed" then "closed" else "open" end) \(.number)" else "none 0" end' 2>/dev/null
}
tmp=$(mktemp) || die "mktemp failed"; trap 'rm -f "$tmp"' EXIT
for f in "$RUNS"/*.json; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  case "$f" in *.outcome.json|*.plan.json) continue;; esac
  rec=$(jq -r 'select(type=="object" and (.outcome // "")=="completed") | "\((.id // "")|tostring)\t\((.tool // "unknown")|tostring)\t\((.branch // "")|tostring)"' "$f" 2>/dev/null) || continue
  [ -n "$rec" ] || continue
  id=${rec%%$'\t'*}; rest=${rec#*$'\t'}; tool=${rest%%$'\t'*}; br=${rest#*$'\t'}
  case "$id" in ''|*[!A-Za-z0-9._-]*) continue;; esac
  case "$br" in ''|-*|*[!A-Za-z0-9._/-]*) continue;; esac
  res=$(lookup "$br") || { echo "factory-outcomes: could not look up $id (gh missing or not authenticated); skipped" >&2; continue; }
  state=${res%% *}; pr=${res#* }
  printf '%s\t%s\n' "$tool" "$state" >> "$tmp"
  if [ "$WRITE" = 1 ]; then
    jq -n --arg s "$state" --argjson pr "$pr" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{state:$s, pr:(if $pr==0 then null else $pr end), checked:$t}' > "$RUNS/$id.outcome.json.tmp" && mv -f "$RUNS/$id.outcome.json.tmp" "$RUNS/$id.outcome.json"
  fi
done
[ -s "$tmp" ] || { echo "factory-outcomes: no completed runs with a branch"; exit 0; }
awk -F'\t' '{c[$1" "$2]++; t[$1]=1} END{for(k in t) printf "%-10s merged=%d closed=%d open=%d none=%d\n", k, c[k" merged"], c[k" closed"], c[k" open"], c[k" none"]}' "$tmp" | sort
