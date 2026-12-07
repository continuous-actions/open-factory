#!/usr/bin/env bash
# factory-lanes.sh: parallel lanes via git worktrees, tool-neutral.
#   plan [--tasks DIR] FILE | start [--tasks DIR] FILE | run --tool T [caps] [--dry-run] | check | merge | clean [--force]
# Manifest line: `lane-name: glob glob ...` (# comments and blank lines ok).
# Optional task line: `lane-name.task: path/to/task.md` (relative to the manifest's directory),
# or `--tasks DIR` holding <lane>.md. Task text is data: it is copied, never run or interpolated.
# `run` launches scripts/factory-run.sh once per lane, inside that lane's worktree; it never merges.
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
PRIV=""
on_exit() { rm -f "$TMPF"; [ -z "$PRIV" ] || rm -rf "${PRIV:?}"; }
trap on_exit EXIT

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
LANES=(); GLOBS=(); TASKL=(); TASKP=()
parse_manifest() {
  local file=$1 line name rest g n i lineno=0 globs
  [ -f "$file" ] || die "manifest not found: $file"
  LANES=(); GLOBS=(); TASKL=(); TASKP=()
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line=${line%$'\r'}
    case $line in ''|'#'*) continue ;; esac
    case $line in *[![:space:]]*) ;; *) continue ;; esac
    case $line in *:*) ;; *) die "$file:$lineno: expected 'lane-name: globs'" ;; esac
    name=${line%%:*}; rest=${line#*:}
    name=${name#"${name%%[![:space:]]*}"}; name=${name%"${name##*[![:space:]]}"}
    case $name in
      *.task) # `lane.task: path`: one path, may contain spaces; read as data only
        name=${name%.task}
        case $name in ''|*[!a-z0-9-]*) die "$file:$lineno: invalid lane name '$name' in task line" ;; esac
        rest=${rest#"${rest%%[![:space:]]*}"}; rest=${rest%"${rest##*[![:space:]]}"}
        [ -n "$rest" ] || die "$file:$lineno: task line for '$name' has no path"
        for i in ${TASKL[@]+"${TASKL[@]}"}; do
          [ "$i" = "$name" ] && die "$file:$lineno: duplicate task line for '$name'"
        done
        case $rest in /*) ;; *) rest="$(dirname "$file")/$rest" ;; esac
        TASKL+=("$name"); TASKP+=("$rest"); continue ;;
    esac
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
  for n in ${TASKL[@]+"${TASKL[@]}"}; do
    lane_index "$n" >/dev/null || die "$file: task line for unknown lane '$n'"
  done
  check_overlap
}

lane_index() { # prints the index of lane $1 in LANES
  local i
  for i in "${!LANES[@]}"; do [ "${LANES[$i]}" = "$1" ] && { echo "$i"; return 0; }; done
  return 1
}

# Fills TASKSRC (one source path per lane, empty when none) from the manifest's task
# lines and an optional --tasks DIR. Every source must be a readable, non-blank file.
TASKSRC=()
resolve_tasks() {
  local dir=$1 i j f
  TASKSRC=()
  for i in "${!LANES[@]}"; do TASKSRC[$i]=""; done
  for j in ${TASKL[@]+"${!TASKL[@]}"}; do
    i=$(lane_index "${TASKL[$j]}"); TASKSRC[$i]=${TASKP[$j]}
  done
  if [ -n "$dir" ]; then
    [ -d "$dir" ] || die "--tasks: not a directory: $dir"
    for i in "${!LANES[@]}"; do
      f="$dir/${LANES[$i]}.md"
      [ -e "$f" ] || continue
      [ -z "${TASKSRC[$i]}" ] || die "lane '${LANES[$i]}' has a task in the manifest and in $dir; keep one"
      TASKSRC[$i]=$f
    done
  fi
  for i in "${!LANES[@]}"; do
    f=${TASKSRC[$i]}
    [ -n "$f" ] || continue
    [ -f "$f" ] && [ -r "$f" ] || die "task for lane '${LANES[$i]}' is not a readable file: $f"
    [ -n "$(tr -d '[:space:]' < "$f")" ] || die "task for lane '${LANES[$i]}' is empty: $f"
  done
}

# start/plan arguments: [--tasks DIR] FILE in either order
ARG_FILE=""; ARG_TASKS=""
parse_file_args() {
  local usage=$1; shift
  ARG_FILE=""; ARG_TASKS=""
  while [ $# -gt 0 ]; do
    case $1 in
      --tasks) [ $# -ge 2 ] || die "usage: $usage"; ARG_TASKS=$2; shift 2 ;;
      -*) die "usage: $usage" ;;
      *) [ -z "$ARG_FILE" ] || die "usage: $usage"; ARG_FILE=$1; shift ;;
    esac
  done
  [ -n "$ARG_FILE" ] || die "usage: $usage"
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
  rm -f "${SD:?}/order" "${SD:?}/run" "${SD:?}/run.new" "${SD:?}"/*.owned "${SD:?}"/*.task.md
  rm -rf "${SD:?}/logs"
  rmdir "$SD" 2>/dev/null
  return 0
}

# ---- subcommands ------------------------------------------------------------
cmd_plan() {
  parse_file_args "plan [--tasks DIR] FILE" "$@"
  parse_manifest "$ARG_FILE"
  resolve_tasks "$ARG_TASKS"
  local i
  for i in "${!LANES[@]}"; do
    echo "lane ${LANES[$i]}:"
    printf '%s' "${GLOBS[$i]}" | sed 's/^/  /'
    [ -z "${TASKSRC[$i]}" ] || echo "  task: ${TASKSRC[$i]}"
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
  parse_file_args "start [--tasks DIR] FILE" "$@"
  local manifest=$ARG_FILE i base br ex st
  case $manifest in /*) ;; *) manifest="$PWD/$manifest" ;; esac
  case $ARG_TASKS in ''|/*) ;; *) ARG_TASKS="$PWD/$ARG_TASKS" ;; esac
  need_main_worktree
  parse_manifest "$manifest"
  resolve_tasks "$ARG_TASKS"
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
    if [ -n "${TASKSRC[$i]}" ]; then
      cp "${TASKSRC[$i]}" "$SD/${LANES[$i]}.task.md" || { start_rollback; die "cannot copy task for ${LANES[$i]}; start rolled back"; }
    fi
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
    rm -f "${SD:?}/$lane.owned" "${SD:?}/$lane.task.md"; echo "cleaned $lane"
  done
  if [ "$left" -eq 0 ]; then state_remove; g worktree prune; echo "clean OK"; else exit 1; fi
}

# ---- run: one factory-run.sh per lane, in parallel --------------------------
SELFDIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
RUNNER="$SELFDIR/factory-run.sh"
isint() { case $1 in ''|*[!0-9]*) return 1 ;; esac; [ "$1" -gt 0 ] 2>/dev/null; }
isnum() { case $1 in ''|.|*[!0-9.]*|*.*.*) return 1 ;; esac; awk -v n="$1" 'BEGIN{exit !(n+0>0)}'; }
num_gt() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a+0>b+0)}'; }
runner_const() { # the runner's own defaults and hard maxima, so the two scripts never disagree
  local v
  v=$(grep -oE "(^|[; ])$1=[0-9]+" "$RUNNER" | head -n 1 | sed 's/.*=//')
  isint "$v" || die "cannot read $1 from $RUNNER"
  printf '%s' "$v"
}
qcmd() { local a o=""; for a in "$@"; do o="$o$(printf '%q' "$a") "; done; printf '%s' "${o% }"; }

# Runs as a background job under set -m, so it leads its own process group. Setup first, then
# the runner, both with cwd = the lane worktree and stdin from /dev/null. Writes "phase rc".
SETUP_ARGV=(); RUN_ARGS=(); RES=""; LOGS=""
lane_job() { # lane worktree taskfile
  local lane=$1 wt=$2 task=$3 rc
  set +m
  trap - EXIT   # the parent's EXIT trap removes the private dir; a lane must never run it
  # a caller's GIT_DIR or GIT_WORK_TREE would point every lane at one checkout
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX
  cd "$wt" || { echo "setup 1" > "$RES/$lane.rc"; exit 1; }
  if [ "${#SETUP_ARGV[@]}" -gt 0 ]; then
    "${SETUP_ARGV[@]}" < /dev/null > "$LOGS/$lane.setup.log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ]; then echo "setup $rc" > "$RES/$lane.rc"; exit "$rc"; fi
  fi
  bash "$RUNNER" "${RUN_ARGS[@]}" --task-file "$task" < /dev/null > "$LOGS/$lane.run.log" 2>&1; rc=$?
  echo "run $rc" > "$RES/$lane.rc"
  exit "$rc"
}

job_running() { case " $(jobs -pr | tr '\n' ' ') " in *" $1 "*) return 0 ;; esac; return 1; }

PIDS=(); STATE=(); INTR=0; SIG=""
cmd_run() {
  local tool="" par=4 setup="" turns="" usd="" min="" high=0 dry=0
  while [ $# -gt 0 ]; do
    case $1 in
      --tool) [ $# -ge 2 ] || die "--tool needs a value"; tool=$2; shift 2 ;;
      --max-parallel) [ $# -ge 2 ] || die "--max-parallel needs a value"; par=$2; shift 2 ;;
      --setup) [ $# -ge 2 ] || die "--setup needs a value"; setup=$2; shift 2 ;;
      --max-turns) [ $# -ge 2 ] || die "--max-turns needs a value"; turns=$2; shift 2 ;;
      --max-budget-usd) [ $# -ge 2 ] || die "--max-budget-usd needs a value"; usd=$2; shift 2 ;;
      --timeout-min) [ $# -ge 2 ] || die "--timeout-min needs a value"; min=$2; shift 2 ;;
      --allow-high) high=1; shift ;;
      --dry-run) dry=1; shift ;;
      *) die "run: unknown argument '$1'" ;;
    esac
  done
  case $tool in claude|codex|gemini) ;; '') die "run: --tool claude|codex|gemini is required" ;; *) die "run: unknown tool '$tool'" ;; esac
  isint "$par" && [ "$par" -le "$MAXLANES" ] || die "--max-parallel must be 1 to $MAXLANES"
  # same rule as factory-run --allow-cmd: one plain command, split on spaces, run as argv (never eval)
  SETUP_ARGV=()
  if [ -n "$setup" ]; then
    case $setup in *[!A-Za-z0-9_./:=@%+\ -]*) die "--setup must be one plain command: letters, digits, spaces and _ . / : = @ % + - only (no * ; & | \$ \` < > ( ) quotes or newlines)" ;; esac
    # shellcheck disable=SC2206 # set -f is on (no globbing) and the value holds no tabs or newlines
    SETUP_ARGV=($setup)
    [ "${#SETUP_ARGV[@]}" -gt 0 ] || die "--setup is blank"
  fi
  [ -f "$RUNNER" ] || die "runner not found: $RUNNER"
  local max_turns max_usd max_min
  max_turns=$(runner_const MAX_TURNS) || exit 1; max_usd=$(runner_const MAX_USD) || exit 1; max_min=$(runner_const MAX_MIN) || exit 1
  [ -n "$turns" ] || turns=$(runner_const DEF_TURNS) || exit 1
  [ -n "$usd" ] || usd=$(runner_const DEF_USD) || exit 1
  [ -n "$min" ] || min=$(runner_const DEF_MIN) || exit 1
  isint "$turns" || die "--max-turns must be a positive integer"
  isnum "$usd" || die "--max-budget-usd must be a positive number"
  isint "$min" || die "--timeout-min must be a positive integer"

  need_main_worktree; load_order
  local run lane i n total missing="" wt br head
  run=$(state_get run); n=${#LANES[@]}
  for lane in "${LANES[@]}"; do [ -s "$SD/$lane.task.md" ] || missing="$missing $lane"; done
  [ -z "$missing" ] || die "no task for lane(s):$missing. Give each lane a task at start (manifest 'lane.task: FILE' or --tasks DIR); run does not guess"
  for lane in "${LANES[@]}"; do
    wt="$LDIR/$lane"; br="refs/heads/factory/$run/$lane"
    [ -d "$wt" ] || die "lane $lane: missing worktree $wt"
    head=$(g -C "$wt" symbolic-ref -q HEAD) || die "lane $lane: worktree HEAD is detached; it must be on $br"
    [ "$head" = "$br" ] || die "lane $lane: worktree is on $head, not on $br"
  done
  total=$(awk -v u="$usd" -v n="$n" 'BEGIN{printf "%g", u*n}')
  echo "lanes run: $n lane(s), tool $tool, at most $par at once"
  echo "per lane:  max_turns=$turns max_budget_usd=$usd timeout_min=$min"
  echo "total budget: $total USD ($usd per lane x $n lanes)$([ "$tool" != claude ] && echo "; $tool does not enforce spend or turn caps, only the timeout")"
  if [ "$high" -eq 0 ]; then
    [ "$turns" -le "$max_turns" ] || die "--max-turns $turns is above factory-run's hard maximum $max_turns (pass --allow-high to override)"
    [ "$min" -le "$max_min" ] || die "--timeout-min $min is above factory-run's hard maximum $max_min (pass --allow-high to override)"
    ! num_gt "$usd" "$max_usd" || die "--max-budget-usd $usd is above factory-run's hard maximum $max_usd (pass --allow-high to override)"
    ! num_gt "$total" "$max_usd" || die "total budget $total USD is above factory-run's hard maximum $max_usd; lower --max-budget-usd or run fewer lanes (pass --allow-high to override)"
  fi
  RUN_ARGS=(--tool "$tool" --max-turns "$turns" --max-budget-usd "$usd" --timeout-min "$min")
  [ "$high" -eq 0 ] || RUN_ARGS+=(--allow-high)

  if [ "$dry" -eq 1 ]; then
    echo "dry run: nothing is executed"
    for lane in "${LANES[@]}"; do
      echo "lane $lane (cwd $LDIR/$lane):"
      [ "${#SETUP_ARGV[@]}" -eq 0 ] || echo "  setup: $(qcmd "${SETUP_ARGV[@]}")"
      echo "  run:   bash $(qcmd "$RUNNER" "${RUN_ARGS[@]}") --task-file <private copy of $SD/$lane.task.md>"
    done
    return 0
  fi
  command -v jq >/dev/null 2>&1 || die "jq not found (factory-run needs it too)"

  # private copies: each runner is given only its own task, from a mode-700 dir outside the repo
  PRIV=$(mktemp -d "${TMPDIR:-/tmp}/factory-lanes-run.XXXXXX") || die "mktemp failed"
  chmod 700 "$PRIV" || die "cannot chmod $PRIV"
  RES="$PRIV/res"; LOGS="$SD/logs"
  mkdir -p "$RES" "$LOGS" || die "cannot create $RES or $LOGS"
  for lane in "${LANES[@]}"; do
    rm -f "${SD:?}/logs/$lane.setup.log" "${SD:?}/logs/$lane.run.log"
    mkdir -m 700 "$PRIV/$lane" && cp "$SD/$lane.task.md" "$PRIV/$lane/$lane.md" || die "cannot copy task for $lane"
  done

  local next=0 running=0 j alive
  PIDS=(); STATE=(); INTR=0; SIG=""
  for i in "${!LANES[@]}"; do PIDS[$i]=""; STATE[$i]=waiting; done
  trap 'INTR=1; SIG=INT' INT
  trap 'INTR=1; SIG=TERM' TERM
  while :; do
    [ "$INTR" -eq 0 ] || break
    for i in "${!LANES[@]}"; do
      [ "${STATE[$i]}" = running ] || continue
      if ! job_running "${PIDS[$i]}"; then wait "${PIDS[$i]}" 2>/dev/null; STATE[$i]=done; running=$((running - 1)); fi
    done
    while [ "$INTR" -eq 0 ] && [ "$running" -lt "$par" ] && [ "$next" -lt "$n" ]; do
      lane=${LANES[$next]}
      echo "start lane $lane ($(date -u +%H:%M:%SZ))"
      set -m
      lane_job "$lane" "$LDIR/$lane" "$PRIV/$lane/$lane.md" &
      PIDS[$next]=$!
      set +m
      STATE[$next]=running; running=$((running + 1)); next=$((next + 1))
    done
    [ "$running" -gt 0 ] || [ "$next" -lt "$n" ] || break
    sleep 1
  done
  if [ "$INTR" -eq 1 ]; then
    echo "interrupted (SIG$SIG): stopping every running lane" >&2
    for i in "${!LANES[@]}"; do
      [ "${STATE[$i]}" = running ] && kill -s TERM -- "-${PIDS[$i]}" 2>/dev/null
    done
    # The job leader (a subshell) dies at once; factory-run in the same group traps TERM, kills its
    # tool's own process group and records `interrupted`. Wait for each whole group, then KILL.
    for i in "${!LANES[@]}"; do
      [ "${STATE[$i]}" = running ] || continue
      if [ -s "$RES/${LANES[$i]}.rc" ]; then wait "${PIDS[$i]}" 2>/dev/null; STATE[$i]=done; continue; fi
      wait "${PIDS[$i]}" 2>/dev/null; STATE[$i]=interrupted
    done
    j=0
    while [ "$j" -lt 15 ]; do
      alive=0
      for i in "${!LANES[@]}"; do
        [ "${STATE[$i]}" = interrupted ] && kill -0 -- "-${PIDS[$i]}" 2>/dev/null && alive=1
      done
      [ "$alive" -eq 1 ] || break
      sleep 1; j=$((j + 1))
    done
    for i in "${!LANES[@]}"; do
      [ "${STATE[$i]}" = interrupted ] && kill -s KILL -- "-${PIDS[$i]}" 2>/dev/null
    done
  fi
  trap - INT TERM
  lanes_summary
  local rc=$SUMMARY_RC
  if [ "$INTR" -eq 1 ]; then rc=130; [ "$SIG" = TERM ] && rc=143; fi
  echo "logs: $LOGS"
  echo "run never merges. Next: review each lane, then bash scripts/factory-lanes.sh check, then merge"
  return "$rc"
}

# Prints lane, outcome, exit, run record, usage; sets SUMMARY_RC=1 unless every lane completed.
SUMMARY_RC=0
lanes_summary() {
  local i lane phase rc line rec id outcome usage
  SUMMARY_RC=0
  printf '%-16s %-18s %-5s %-60s %s\n' lane outcome exit record usage
  for i in "${!LANES[@]}"; do
    lane=${LANES[$i]}; phase=""; rc=""; rec="-"; usage="-"; outcome=""
    if [ -s "$RES/$lane.rc" ]; then read -r phase rc < "$RES/$lane.rc"; fi
    case $rc in ''|*[!0-9]*) rc="" ;; esac
    # the runner's own final status line (the tool's output is never written to this log)
    line=$(grep '^factory-run: [a-z_]* (exit [0-9]*) ' "$LOGS/$lane.run.log" 2>/dev/null | tail -n 1)
    id=$(printf '%s' "$line" | sed -n 's|.* record=\.factory/runs/\([A-Za-z0-9._-]*\)\.json$|\1|p')
    if [ -n "$id" ] && [ -f "$LDIR/$lane/.factory/runs/$id.json" ]; then
      rec=".factory/lanes/$lane/.factory/runs/$id.json"
      outcome=$(jq -r '.outcome // "unknown"' "$TOP/$rec" 2>/dev/null)
      usage=$(jq -r '.usage | "cost_usd=\(.cost_usd // "n/a") tokens=\(.tokens // "n/a") turns=\(.turns // "n/a")"' "$TOP/$rec" 2>/dev/null) || usage="-"
    fi
    case ${STATE[$i]} in
      waiting) outcome=not_started; rc=- ;;
      interrupted) outcome=interrupted; rc=${rc:-143} ;;
      *)
        if [ "$phase" = setup ]; then outcome=setup_failed
        elif [ -z "$outcome" ]; then
          if [ "$phase" = run ] && [ "$rc" = 2 ]; then outcome=runner_refused; else outcome=failed; fi
        fi
        rc=${rc:-1} ;;
    esac
    { [ "$rc" = 0 ] && [ "$outcome" = completed ]; } || SUMMARY_RC=1
    printf '%-16s %-18s %-5s %-60s %s\n' "$lane" "$outcome" "$rc" "$rec" "$usage"
  done
}

cmd=${1-}; [ $# -gt 0 ] && shift
case $cmd in
  plan) cmd_plan "$@" ;;
  start) cmd_start "$@" ;;
  run) cmd_run "$@" ;;
  check) cmd_check "$@" ;;
  merge) cmd_merge "$@" ;;
  clean) cmd_clean "$@" ;;
  *) echo "usage: factory-lanes.sh plan [--tasks DIR] FILE | start [--tasks DIR] FILE | run --tool claude|codex|gemini [--max-parallel N] [--setup 'CMD'] [--max-turns N] [--max-budget-usd N] [--timeout-min N] [--allow-high] [--dry-run] | check | merge | clean [--force]" >&2; exit 2 ;;
esac
