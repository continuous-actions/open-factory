#!/usr/bin/env bash
# factory-lanes.sh: parallel lanes via git worktrees, tool-neutral.
#   plan FILE | start FILE | check | merge | clean [--force]
# Manifest line: `lane-name: glob glob ...` (# comments and blank lines ok).
# A glob is a bash pattern matched against repo-relative paths; `*` also
# crosses `/`; a trailing `/` means everything below. A worktree is NOT a
# sandbox: `check` detects out-of-lane edits after the fact, it does not stop them.
# Manifest text is data: it is never eval'd or run, and glob expansion is off.
set -u
set -f
MAXLANES=8

die() { echo "factory-lanes: $*" >&2; exit 1; }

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
      case $g in .git|.git/*|.factory|.factory/*) die "$file:$lineno: reserved path not allowed: $g" ;; esac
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
TOP=""; LDIR=""
need_main_worktree() {
  git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"
  TOP=$(git rev-parse --show-toplevel) || die "cannot find repo root"
  local gd cd
  gd=$(cd "$(git rev-parse --git-dir)" && pwd -P); cd=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
  [ "$gd" = "$cd" ] || die "run from the main worktree, not from inside a lane"
  LDIR="$TOP/.factory/lanes"
}

state_get() { sed -n "s/^$1=//p" "$LDIR/.run" 2>/dev/null | head -n 1; }
load_order() { # fills LANES from .order
  LANES=()
  [ -f "$LDIR/.run" ] || die "no active run (use start first)"
  local l
  while IFS= read -r l || [ -n "$l" ]; do [ -n "$l" ] && LANES+=("$l"); done < "$LDIR/.order"
}

in_owned() { # in_owned file path -> 0 if any glob matches
  local g
  while IFS= read -r g || [ -n "$g" ]; do
    [ -n "$g" ] || continue
    case $2 in $g) return 0 ;; esac
  done < "$1"
  return 1
}

lane_dirty() { [ -n "$(git -C "$LDIR/$1" status --porcelain 2>/dev/null)" ]; }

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

cmd_start() {
  [ $# -eq 1 ] || die "usage: start FILE"
  local manifest=$1 i run base br
  need_main_worktree
  parse_manifest "$manifest"
  [ ! -e "$LDIR/.run" ] || die "a run is already active; merge and clean it first"
  [ -z "$(git status --porcelain)" ] || die "main worktree has uncommitted changes; commit or stash first"
  base=$(git rev-parse --verify HEAD) || die "no commits yet"
  run="$(date +%Y%m%d%H%M%S)-$$"
  for i in "${!LANES[@]}"; do
    [ ! -e "$LDIR/${LANES[$i]}" ] || die "$LDIR/${LANES[$i]} already exists"
    git show-ref --verify --quiet "refs/heads/factory/$run/${LANES[$i]}" && die "branch exists"
  done
  mkdir -p "$LDIR" || die "cannot create $LDIR"
  local ex; ex="$(git rev-parse --git-common-dir)/info/exclude"
  mkdir -p "$(dirname "$ex")"
  grep -qxF '/.factory/lanes/' "$ex" 2>/dev/null || echo '/.factory/lanes/' >> "$ex"
  : > "$LDIR/.order"
  for i in "${!LANES[@]}"; do
    br="factory/$run/${LANES[$i]}"
    git worktree add -q -b "$br" "$LDIR/${LANES[$i]}" "$base" || die "worktree add failed for ${LANES[$i]}"
    printf '%s' "${GLOBS[$i]}" > "$LDIR/${LANES[$i]}.owned"
    echo "${LANES[$i]}" >> "$LDIR/.order"
    echo "lane ${LANES[$i]}: $LDIR/${LANES[$i]} (branch $br)"
  done
  { echo "run=$run"; echo "base=$base"; } > "$LDIR/.run"
  echo "started run $run from $base"
}

# Prints out-of-lane paths for one lane; returns 1 if any.
lane_violations() {
  local lane=$1 base=$2 f bad=0 wt="$LDIR/$1"
  [ -d "$wt" ] || { echo "  missing worktree $wt"; return 1; }
  while IFS= read -r -d '' f; do
    in_owned "$LDIR/$lane.owned" "$f" || { echo "  $f"; bad=1; }
  done < <({ git -C "$wt" diff --name-only -z --no-renames "$base"
             git -C "$wt" ls-files --others --exclude-standard -z; } 2>/dev/null)
  return $bad
}

cmd_check() {
  [ $# -eq 0 ] || die "usage: check"
  need_main_worktree; load_order
  local base lane fail=0 out
  base=$(state_get base)
  for lane in "${LANES[@]}"; do
    out=$(lane_violations "$lane" "$base")
    if [ -n "$out" ] || [ ! -d "$LDIR/$lane" ]; then
      echo "FAIL lane $lane touches files outside its owned globs:"; echo "$out"; fail=1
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
  local run lane br
  run=$(state_get run)
  cmd_check >/dev/null || { cmd_check; die "refusing to merge: check failed"; }
  for lane in "${LANES[@]}"; do
    lane_dirty "$lane" && die "lane $lane has uncommitted or untracked changes; commit them in the lane first"
  done
  [ -z "$(git status --porcelain)" ] || die "main worktree has uncommitted changes"
  for lane in "${LANES[@]}"; do
    br="factory/$run/$lane"
    if git merge-base --is-ancestor "$br" HEAD 2>/dev/null; then
      echo "skip $lane (nothing to merge)"; continue
    fi
    if git merge --no-ff -q -m "Merge lane $lane ($br)" "$br" >/dev/null 2>&1; then
      echo "merged $lane"
    else
      git merge --abort >/dev/null 2>&1
      die "conflict merging lane $lane; merge aborted, earlier lanes stay merged. Resolve by hand, then re-run merge"
    fi
  done
  echo "merge OK"
}

cmd_clean() {
  local force=0 run lane br left=0
  case ${1-} in --force) force=1; shift ;; esac
  [ $# -eq 0 ] || die "usage: clean [--force]"
  need_main_worktree; load_order
  run=$(state_get run)
  for lane in "${LANES[@]}"; do
    br="factory/$run/$lane"
    if git show-ref --verify --quiet "refs/heads/$br" && ! git merge-base --is-ancestor "$br" HEAD 2>/dev/null && [ "$force" -eq 0 ]; then
      echo "keep $lane: branch $br is not merged (use --force to discard)" >&2; left=1; continue
    fi
    if [ -d "$LDIR/$lane" ]; then
      if [ "$force" -eq 1 ]; then git worktree remove --force "$LDIR/$lane" || { left=1; continue; }
      else git worktree remove "$LDIR/$lane" 2>/dev/null || { echo "keep $lane: worktree has changes" >&2; left=1; continue; }; fi
    fi
    if git show-ref --verify --quiet "refs/heads/$br"; then
      if [ "$force" -eq 1 ]; then git branch -q -D "$br"; else git branch -q -d "$br" 2>/dev/null || { left=1; continue; }; fi
    fi
    rm -f "$LDIR/$lane.owned"; echo "cleaned $lane"
  done
  if [ "$left" -eq 0 ]; then rm -f "$LDIR/.run" "$LDIR/.order"; git worktree prune; echo "clean OK"; else exit 1; fi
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
