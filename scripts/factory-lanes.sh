#!/usr/bin/env bash
# factory-lanes.sh: parallel lanes via git worktrees, tool-neutral.
#   plan FILE | start FILE | check | merge | clean [--force]
# Manifest line: `lane-name: glob glob ...` (# comments and blank lines ok).
# A glob is a bash pattern matched against repo-relative paths; `*` also
# crosses `/`; a trailing `/` means everything below. A worktree is NOT a
# sandbox: `check` detects out-of-lane edits after the fact, it does not stop them.
# Manifest text is data: it is never eval'd or run, and glob expansion is off.
# Run state (base sha, owned globs, main head) lives in <git-common-dir>/factory-lanes/,
# never inside a lane worktree. Every git call disables hooks and fsmonitor, because a
# lane can write to the shared .git. Protected paths (see protected_path) are never
# lane-ownable, whatever the manifest globs match.
set -u
set -f
export LC_ALL=C
shopt -u nocasematch extglob 2>/dev/null || true
MAXLANES=8

die() { echo "factory-lanes: $*" >&2; exit 1; }

# All git goes through g: lanes can plant hooks or core.fsmonitor in the shared .git.
g() { git -c core.hooksPath=/dev/null -c core.fsmonitor= "$@"; }

TMPF=$(mktemp "${TMPDIR:-/tmp}/factory-lanes.XXXXXX") || exit 1
trap 'rm -f "$TMPF"' EXIT

# Paths a lane may never own (matched lower-cased). Enforced at plan for literal globs
# and at check for every changed path, so `*` or `*.md` cannot reach them.
protected_path() {
  local p
  p=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
  case $p in
    .git|.git/*|*/.git|*/.git/*|.factory|.factory/*|.claude|.claude/*|.agents|.agents/*|.github|.github/*) return 0 ;;
    agents.md|claude.md|scripts/pr-guard-paths.sh|scripts/risk-tier.sh) return 0 ;;
  esac
  return 1
}

# ---- manifest parsing -------------------------------------------------------
# Fills LANES (names) and GLOBS (one string per lane, globs separated by newline).
LANES=(); GLOBS=()
parse_manifest() {
  local file=$1 line name rest g n i lineno=0 globs
  [ -f "$file" ] || die "manifest not found: $file"
  LANES=(); GLOBS=()
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line=${line%$'\r'}
    case $line in ''|'#'*) continue ;; esac
    case $line in *[![:space:]]*) ;; *) continue ;; esac
    case $line in *:*) ;; *) die "$file:$lineno: expected 'lane-name: globs'" ;; esac
    name=${line%%:*}; rest=${line#*:}
    name=${name#"${name%%[![:space:]]*}"}; name=${name%"${name##*[![:space:]]}"}
    case $name in ''|*[!a-z0-9-]*) die "$file:$lineno: invalid lane name '$name' (use [a-z0-9-]+)" ;; esac
    for i in ${LANES[@]+"${LANES[@]}"}; do
      [ "$i" = "$name" ] && die "$file:$lineno: duplicate lane '$name'"
    done
    globs=""; n=0
    for g in $rest; do
      case $g in /*|[A-Za-z]:*) die "$file:$lineno: absolute path not allowed: $g" ;; esac
      case /$g/ in */../*|*/./*) die "$file:$lineno: '..' or '.' path component not allowed: $g" ;; esac
      case $g in *\\*) die "$file:$lineno: backslash not allowed: $g" ;; esac
      case $g in *\"*|*\'*) die "$file:$lineno: quote characters not allowed (globs cannot contain spaces): $g" ;; esac
      if protected_path "$g"; then die "$file:$lineno: reserved path not allowed: $g"; fi
      case $g in */) g="$g*" ;; esac
      globs="$globs$g"$'\n'; n=$((n + 1))
    done
    [ "$n" -gt 0 ] || die "$file:$lineno: lane '$name' owns nothing"
    LANES+=("$name"); GLOBS+=("$globs")
  done < "$file"
  [ "${#LANES[@]}" -gt 0 ] || die "$file: no lanes"
  [ "${#LANES[@]}" -le "$MAXLANES" ] || die "$file: ${#LANES[@]} lanes, maximum is $MAXLANES"
  check_overlap
}

literal_prefix() { # text before the first glob metacharacter
  local g=$1 p=""
  while [ -n "$g" ]; do
    case ${g:0:1} in '*'|'?'|'['|'{') break ;; esac
    p="$p${g:0:1}"; g=${g:1}
  done
  printf '%s' "$p"
}

# Conservative: two globs overlap when one literal prefix starts the other.
check_overlap() {
  local a b ga gb pa pb
  a=0
  while [ "$a" -lt "${#LANES[@]}" ]; do
    b=$((a + 1))
    while [ "$b" -lt "${#LANES[@]}" ]; do
      while IFS= read -r ga; do
        [ -n "$ga" ] || continue
        pa=$(literal_prefix "$ga")
        while IFS= read -r gb; do
          [ -n "$gb" ] || continue
          pb=$(literal_prefix "$gb")
          case $pa in "$pb"*) die "lanes '${LANES[$a]}' and '${LANES[$b]}' overlap: '$ga' vs '$gb'" ;; esac
          case $pb in "$pa"*) die "lanes '${LANES[$a]}' and '${LANES[$b]}' overlap: '$ga' vs '$gb'" ;; esac
        done <<EOG
${GLOBS[$b]}
EOG
      done <<EOG
${GLOBS[$a]}
EOG
      b=$((b + 1))
    done
    a=$((a + 1))
  done
}

# ---- git helpers ------------------------------------------------------------
TOP=""; LDIR=""; GC=""; SD=""; RUN=""; CREATED=()
need_main_worktree() {
  g rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"
  local gd
  TOP=$(g rev-parse --show-toplevel) || die "cannot find repo root"
  gd=$(cd "$(g rev-parse --git-dir)" && pwd -P) || die "cannot resolve git dir"
  GC=$(cd "$(g rev-parse --git-common-dir)" && pwd -P) || die "cannot resolve git common dir"
  [ "$gd" = "$GC" ] || die "run from the main worktree, not from inside a lane"
  cd "$TOP" || die "cannot enter $TOP"
  LDIR="$TOP/.factory/lanes"
  SD="$GC/factory-lanes"
}

state_get() { sed -n "s/^$1=//p" "$SD/run" 2>/dev/null | head -n 1; }
state_put() { # state_put run base mainhead
  { echo "run=$1"; echo "base=$2"; echo "mainhead=$3"; } > "$SD/run.new" && mv "$SD/run.new" "$SD/run" || die "cannot write run state"
}
load_order() { # fills LANES from the stored order
  LANES=()
  [ -f "$SD/run" ] && [ -f "$SD/order" ] || die "no active run (use start first)"
  local l
  while IFS= read -r l || [ -n "$l" ]; do
    [ -n "$l" ] || continue
    case $l in *[!a-z0-9-]*) die "corrupt run state: bad lane name" ;; esac
    LANES+=("$l")
  done < "$SD/order"
}

in_owned() { # in_owned file path -> 0 only if a glob matches and the path is not protected
  local gl
  if protected_path "$2"; then return 1; fi
  while IFS= read -r gl || [ -n "$gl" ]; do
    [ -n "$gl" ] || continue
    case $2 in $gl) return 0 ;; esac
  done < "$1"
  return 1
}

is_ancestor() { # is_ancestor A B -> 0 yes, 1 no; any git error is fatal
  local rc
  g merge-base --is-ancestor "$1" "$2"; rc=$?
  case $rc in 0|1) return "$rc" ;; esac
  die "git merge-base failed (exit $rc) for $1 and $2"
}

lane_dirty() {
  local st
  st=$(g -C "$LDIR/$1" status --porcelain) || die "cannot read status of lane $1"
  [ -n "$st" ]
}

state_remove() {
  rm -f "${SD:?}/order" "${SD:?}/run" "${SD:?}/run.new" "${SD:?}"/*.owned
  rmdir "$SD" 2>/dev/null
  return 0
}

# ---- subcommands ------------------------------------------------------------
cmd_plan() {
  [ $# -eq 1 ] || die "usage: plan FILE"
  parse_manifest "$1"
  local i
  for i in "${!LANES[@]}"; do
    echo "lane ${LANES[$i]}:"
    printf '%s' "${GLOBS[$i]}" | sed 's/^/  /'
  done
  echo "plan OK: ${#LANES[@]} lane(s)"
}

start_rollback() { # remove what this start created
  local l
  for l in ${CREATED[@]+"${CREATED[@]}"}; do
    g worktree remove --force "$LDIR/$l" >/dev/null 2>&1
    g branch -q -D "factory/$RUN/$l" >/dev/null 2>&1
  done
  g worktree prune >/dev/null 2>&1
  state_remove
}

cmd_start() {
  [ $# -eq 1 ] || die "usage: start FILE"
  local manifest=$1 i base br ex st
  need_main_worktree
  parse_manifest "$manifest"
  [ ! -e "$SD/run" ] || die "a run is already active; merge and clean it first"
  st=$(g status --porcelain) || die "cannot read main worktree status"
  [ -z "$st" ] || die "main worktree has uncommitted changes (a manifest inside the repo counts; keep it outside); commit or stash first"
  base=$(g rev-parse --verify 'HEAD^{commit}') || die "no commits yet"
  RUN="$(date +%Y%m%d%H%M%S)-$$"; CREATED=()
  for i in "${!LANES[@]}"; do
    [ ! -e "$LDIR/${LANES[$i]}" ] || die "$LDIR/${LANES[$i]} already exists"
    ! g show-ref --verify --quiet "refs/heads/factory/$RUN/${LANES[$i]}" || die "branch exists"
  done
  # State first, so an interrupted start can still be cleaned; roll back on failure.
  mkdir -p "$SD" "$LDIR" || die "cannot create state directories"
  : > "$SD/order"
  for i in "${!LANES[@]}"; do
    printf '%s' "${GLOBS[$i]}" > "$SD/${LANES[$i]}.owned"
    echo "${LANES[$i]}" >> "$SD/order"
  done
  state_put "$RUN" "$base" "$base"
  ex="$GC/info/exclude"
  mkdir -p "$(dirname "$ex")"
  grep -qxF '/.factory/lanes/' "$ex" 2>/dev/null || echo '/.factory/lanes/' >> "$ex"
  for i in "${!LANES[@]}"; do
    br="factory/$RUN/${LANES[$i]}"
    if g worktree add -q -b "$br" "$LDIR/${LANES[$i]}" "$base"; then
      CREATED+=("${LANES[$i]}")
    else
      start_rollback
      die "worktree add failed for ${LANES[$i]}; start rolled back"
    fi
    echo "lane ${LANES[$i]}: $LDIR/${LANES[$i]} (branch $br)"
  done
  echo "started run $RUN from $base"
}

# Prints problems for one lane; returns 1 if any. The lane BRANCH is what merge takes,
# so that is what is inspected; the worktree must be on that branch. Any git error fails.
lane_violations() {
  local lane=$1 base=$2 run=$3 f bad=0 wt="$LDIR/$1" br="refs/heads/factory/$3/$1" tip head
  [ -d "$wt" ] || { echo "  missing worktree $wt"; return 1; }
  case $base in ''|-*) echo "  run state has no valid base"; return 1 ;; esac
  g cat-file -e "$base^{commit}" 2>/dev/null || { echo "  base $base is not a commit"; return 1; }
  tip=$(g rev-parse --verify -q "$br^{commit}") || { echo "  lane branch $br is missing"; return 1; }
  g merge-base --is-ancestor "$base" "$tip" || { echo "  base is not an ancestor of lane branch $br"; return 1; }
  head=$(g -C "$wt" symbolic-ref -q HEAD) || { echo "  worktree HEAD is detached; it must be on $br"; return 1; }
  [ "$head" = "$br" ] || { echo "  worktree is on $head, not on its lane branch $br"; return 1; }
  g diff --name-only -z --no-renames "$base" "$tip" -- > "$TMPF" || { echo "  git diff failed for $br"; return 1; }
  while IFS= read -r -d '' f; do
    in_owned "$SD/$lane.owned" "$f" || { echo "  $f"; bad=1; }
  done < "$TMPF"
  g -C "$wt" diff --name-only -z --no-renames HEAD -- > "$TMPF" || { echo "  git diff failed in worktree"; return 1; }
  while IFS= read -r -d '' f; do
    in_owned "$SD/$lane.owned" "$f" || { echo "  $f (uncommitted)"; bad=1; }
  done < "$TMPF"
  g -C "$wt" ls-files --others --exclude-standard -z > "$TMPF" || { echo "  git ls-files failed in worktree"; return 1; }
  while IFS= read -r -d '' f; do
    in_owned "$SD/$lane.owned" "$f" || { echo "  $f (untracked)"; bad=1; }
  done < "$TMPF"
  return $bad
}

cmd_check() {
  [ $# -eq 0 ] || die "usage: check"
  need_main_worktree; load_order
  local base run lane fail=0 out rc st head want
  base=$(state_get base); run=$(state_get run); want=$(state_get mainhead)
  head=$(g rev-parse --verify 'HEAD^{commit}') || die "cannot read main HEAD"
  if [ "$head" != "$want" ]; then
    echo "FAIL main checkout has new commits since the run started or last merged (HEAD $head, expected $want)"; fail=1
  fi
  st=$(g status --porcelain) || die "cannot read main worktree status"
  if [ -n "$st" ]; then
    echo "FAIL main checkout has uncommitted changes:"; printf '%s\n' "$st" | sed 's/^/  /'; fail=1
  fi
  for lane in "${LANES[@]}"; do
    out=$(lane_violations "$lane" "$base" "$run"); rc=$?
    if [ "$rc" -ne 0 ] || [ -n "$out" ]; then
      echo "FAIL lane $lane (outside owned globs, protected, or not verifiable):"; echo "$out"; fail=1
    else
      echo "ok   lane $lane"
    fi
  done
  [ "$fail" -eq 0 ] || exit 1
  echo "check OK"
}

cmd_merge() {
  [ $# -eq 0 ] || die "usage: merge"
  need_main_worktree; load_order
  local run lane br chk mo files base
  run=$(state_get run); base=$(state_get base)
  if ! chk=$(cmd_check 2>&1); then
    printf '%s\n' "$chk" >&2
    die "refusing to merge: check failed (see above)"
  fi
  for lane in "${LANES[@]}"; do
    if lane_dirty "$lane"; then die "refusing to merge: lane $lane has uncommitted or untracked changes; commit them in the lane first"; fi
  done
  for lane in "${LANES[@]}"; do
    br="factory/$run/$lane"
    if is_ancestor "refs/heads/$br" HEAD; then
      echo "skip $lane (nothing to merge)"; continue
    fi
    if mo=$(g merge --no-ff -q -m "Merge lane $lane ($br)" "refs/heads/$br" 2>&1); then
      echo "merged $lane"
      state_put "$run" "$base" "$(g rev-parse --verify 'HEAD^{commit}')"
    else
      files=$(g diff --name-only --diff-filter=U 2>/dev/null | tr '\n' ' ')
      g merge --abort >/dev/null 2>&1
      die "conflict merging lane $lane (${files:-see git output}); merge aborted, earlier lanes stay merged. Resolve by hand, then re-run merge. git said: $mo"
    fi
  done
  echo "merge OK"
}

cmd_clean() {
  local force=0 run lane br left=0 wt wthead tip unmerged
  case ${1-} in --force) force=1; shift ;; esac
  [ $# -eq 0 ] || die "usage: clean [--force]"
  need_main_worktree; load_order
  run=$(state_get run)
  for lane in "${LANES[@]}"; do
    br="factory/$run/$lane"; wt="$LDIR/$lane"; unmerged=""
    if g show-ref --verify --quiet "refs/heads/$br"; then
      tip=$(g rev-parse --verify "refs/heads/$br^{commit}") || die "cannot read $br"
      is_ancestor "$tip" HEAD || unmerged="branch $br is not merged"
    fi
    if [ -d "$wt" ]; then
      # A detached or switched lane HEAD can hold commits the branch does not; keep those too.
      wthead=$(g -C "$wt" rev-parse -q --verify 'HEAD^{commit}') || wthead=""
      if [ -n "$wthead" ] && ! is_ancestor "$wthead" HEAD; then unmerged="${unmerged:+$unmerged; }worktree HEAD $wthead is not merged"; fi
    fi
    if [ -n "$unmerged" ] && [ "$force" -eq 0 ]; then
      echo "keep $lane: $unmerged (use --force to discard)" >&2; left=1; continue
    fi
    if [ -d "$wt" ]; then
      if [ "$force" -eq 1 ]; then g worktree remove --force "$wt" || { left=1; continue; }
      else g worktree remove "$wt" || { echo "keep $lane: worktree has changes" >&2; left=1; continue; }; fi
    fi
    if g show-ref --verify --quiet "refs/heads/$br"; then
      if [ "$force" -eq 1 ]; then g branch -q -D "$br" || { left=1; continue; }
      else g branch -q -d "$br" || { echo "keep $lane: git refused to delete $br" >&2; left=1; continue; }; fi
    fi
    rm -f "${SD:?}/$lane.owned"; echo "cleaned $lane"
  done
  if [ "$left" -eq 0 ]; then state_remove; g worktree prune; echo "clean OK"; else exit 1; fi
}

cmd=${1-}; [ $# -gt 0 ] && shift
case $cmd in
  plan) cmd_plan "$@" ;;
  start) cmd_start "$@" ;;
  check) cmd_check "$@" ;;
  merge) cmd_merge "$@" ;;
  clean) cmd_clean "$@" ;;
  *) echo "usage: factory-lanes.sh plan FILE | start FILE | check | merge | clean [--force]" >&2; exit 2 ;;
esac
