#!/usr/bin/env bash
# factory-lanes.sh: parallel lanes via git worktrees, tool-neutral.
#   init [FILE] | plan [--tasks DIR] FILE | start [--tasks DIR] [--name NAME] [--isolate=worktree|clone] FILE | run --tool T [caps] [--dry-run]
#   | rerun LANE [--yes] [run options] | check [LANE...] | merge [gate options] [LANE...]
#   | publish [--dry-run] [--no-checks] [--setup 'CMD']... [--base BRANCH] [LANE...] | drop LANE --yes [--force] | clean [--force]
# merge gates every lane at a pinned sha: scripts/factory-check.sh --require-checks in a fresh detached
# worktree of that sha (after any --setup commands) and scripts/risk-tier.sh, both copied from the main
# checkout's HEAD, against the lane's merge-base with the tip it lands on. A lane that fails checks is refused;
# a T3 lane is refused unless --accept-t3 LANE. A lane's tier is the higher of its diff from the run base and from its merge-base with the target (so reverting a reviewed guard change is T3).
# --setup runs on the host over lane-written build files: when a lane changed pyproject.toml, setup.py, setup.cfg or requirements*.txt, merge/publish print a WARNING and
# refuse the --setup unless --allow-manifest-setup is passed (review those files first). Without --setup the gate tree gets the same derived setup as `run --dry-run` shows (e.g. npm ci --ignore-scripts), unless a lane
# changed a manifest, lockfile or package-manager config (then pass --setup) or --no-derive is given. Lanes merge into the integration branch lanes/<plan>,
# never into the checked-out branch unless --into-default.
# `init [FILE]` writes a starter manifest derived from the repo layout (never overwrites; default <repo-parent>/<repo>.lanes, never inside the repo).
# run/rerun/merge/publish derive --setup and --allow-cmd defaults from the stack at HEAD (see derive_stack) unless given or --no-derive.
# Manifest line: `lane-name: glob glob ...` (# comments and blank lines ok).
# Optional task line: `lane-name.task: path/to/task.md` (relative to the manifest's directory),
# or `--tasks DIR` holding <lane>.md. Task text is data: it is copied, never run or interpolated.
# `run` launches scripts/factory-run.sh once per lane, inside that lane's worktree; it never merges.
# A glob is a bash pattern matched against repo-relative paths; `*` also
# crosses `/`; a trailing `/` means everything below. A worktree is NOT a
# sandbox: `check` detects out-of-lane edits after the fact, it does not stop them.
# Manifest text is data: it is never eval'd or run, and glob expansion is off.
# Run state (base sha, owned globs, main head, integration tip, config fingerprint) is written to a
# private mode-700 dir outside the repo, ${XDG_STATE_HOME:-~/.local/state}/open-factory/lanes/<repo-hash>/,
# which is the copy every decision reads, and mirrored to <git-common-dir>/factory-lanes/ (never inside
# a lane worktree). A lane can write the shared .git, so check, merge and publish refuse when the two
# copies differ. Every git call disables hooks and fsmonitor, for the same reason. Protected paths (see
# protected_path) are never lane-ownable, whatever the manifest globs match.
# `start --isolate=clone` (default: worktrees) gives each lane its own full clone (own .git, config, hooks,
# refs and objects, no hardlinks, no alternates, no remote), so a lane cannot touch the main repo's .git. Only this
# script moves lane tips into the main repo: lane_sync fetches refs/heads/factory/<run>/<lane> from the clone
# (hooks off, fsck on) before check, merge, publish and clean read it. Not a sandbox: a lane can still read and
# write anything else the user can on disk.
set -u
set -f
export LC_ALL=C
# a lane clone can be configured as a partial clone with a promisor remote whose uploadpack is a script; a missing object
# would then make git run it. Never let any git call here fetch lazily (git >= 2.44; lane_gitdir validation covers older gits).
export GIT_NO_LAZY_FETCH=1
shopt -u nocasematch extglob 2>/dev/null || true
MAXLANES=8

die() { echo "factory-lanes: $*" >&2; exit 1; }

# All git goes through g: lanes can plant hooks or core.fsmonitor in the shared .git.
g() { git -c core.hooksPath=/dev/null -c core.fsmonitor= "$@"; }

# priv_mkdir DIR: create ONE new directory (parent must exist), mode 700. Atomic: it fails (rc 1) only when mkdir fails, e.g. DIR exists, so it
# can still be a lock. `mkdir -m 700` fails on Git Bash for Windows, so: (umask 077 && mkdir), then a best-effort chmod 700. The new dir must
# be ours and not a symlink (else rc 2, a distinct error from "exists"; PRIV_RC holds the code). A filesystem that ignores chmod and shows a
# wider mode only gets one warning: the dir is kept (never deleted, a lock must stay a lock) and the caller continues.
PRIV_RC=0; PRIV_WARNED=0
priv_mkdir() {
  local d=$1 mode
  PRIV_RC=1
  (umask 077 && mkdir -- "$d") 2>/dev/null || return 1
  chmod 700 -- "$d" 2>/dev/null || true
  if [ -L "$d" ] || [ ! -d "$d" ] || [ ! -O "$d" ]; then PRIV_RC=2; return 2; fi
  PRIV_RC=0
  case $(uname -s 2>/dev/null) in MINGW*|MSYS*|CYGWIN*) return 0 ;; esac
  mode=$(stat -c %a "$d" 2>/dev/null || stat -f %Lp "$d" 2>/dev/null) || mode=""
  if [ "$mode" != 700 ] && [ "$PRIV_WARNED" = 0 ]; then
    PRIV_WARNED=1; echo "warning: filesystem does not support private modes ($d is mode ${mode:-unknown}, not 700); continuing" >&2
  fi
  return 0
}

TMPF=$(mktemp "${TMPDIR:-/tmp}/factory-lanes.XXXXXX") || exit 1
PRIV=""; RUNLOCK=""; GATEWT=""; GATEPG=""
on_exit() {
  if [ -n "$GATEPG" ]; then
    kill -s TERM -- "-$GATEPG" 2>/dev/null; sleep 2; kill -s KILL -- "-$GATEPG" 2>/dev/null
    # a killed baseline run may have left its scratch worktree behind
    g worktree prune >/dev/null 2>&1
    for _b in "${TMPDIR:-/tmp}"/factory-baseline.*; do [ -d "$_b" ] && [ -O "$_b" ] && [ ! -e "$_b/tree/.git" ] && rm -rf "$_b"; done 2>/dev/null
  fi
  if [ -n "$GATEWT" ]; then g worktree remove --force "$GATEWT" >/dev/null 2>&1; g worktree prune >/dev/null 2>&1; fi
  rm -f "$TMPF" "$TMPF.top" "$TMPF.sub" "$TMPF.root" "$TMPF.subcnt" "$TMPF.subcnt.names" "$TMPF.units" "$TMPF.units2" "$TMPF.sorted" "$TMPF.kit" "$TMPF.scr"; [ -z "$PRIV" ] || rm -rf "${PRIV:?}"
  [ -z "$RUNLOCK" ] || { rm -f "$RUNLOCK/pid"; rmdir "$RUNLOCK" 2>/dev/null; }
}
trap on_exit EXIT

# Paths a lane may never own (matched lower-cased). Enforced at plan for literal globs
# and at check for every changed path, so `*` or `*.md` cannot reach them.
protected_path() {
  local p
  p=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
  case $p in
    .git|.git/*|*/.git|*/.git/*|.factory|.factory/*|.claude|.claude/*|.agents|.agents/*|.github|.github/*) return 0 ;;
    agents.md|claude.md|scripts/pr-guard-paths.sh|scripts/risk-tier.sh|scripts/factory-docs.sh) return 0 ;;
  esac
  return 1
}

# ---- manifest parsing -------------------------------------------------------
# Fills LANES (names) and GLOBS (one string per lane, globs separated by newline).
LANES=(); GLOBS=(); TASKL=(); TASKP=(); TASKLN=(); MANIFEST=""
parse_manifest() {
  local file=$1 line name rest g n i lineno=0 globs
  [ -f "$file" ] || die "manifest not found: $file"
  LANES=(); GLOBS=(); TASKL=(); TASKP=(); TASKLN=(); MANIFEST=$file
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line=${line%$'\r'}
    case $line in ''|'#'*) continue ;; esac
    case $line in *[![:space:]]*) ;; *) continue ;; esac
    case $line in *:*) ;; *) die "$file:$lineno: expected 'lane-name: globs' (one lane per line, for example 'api: src/api/**'); run 'lanes init' (bash scripts/factory-lanes.sh init) to write a template manifest" ;; esac
    name=${line%%:*}; rest=${line#*:}
    name=${name#"${name%%[![:space:]]*}"}; name=${name%"${name##*[![:space:]]}"}
    case $name in
      *.task) # `lane.task: path`: one path, may contain spaces; read as data only
        name=${name%.task}
        case $name in ''|-*|*[!a-z0-9-]*|base) die "$file:$lineno: invalid or reserved lane name '$name' in task line" ;; esac
        rest=${rest#"${rest%%[![:space:]]*}"}; rest=${rest%"${rest##*[![:space:]]}"}
        [ -n "$rest" ] || die "$file:$lineno: task line for '$name' has no path"
        for i in ${TASKL[@]+"${TASKL[@]}"}; do
          [ "$i" = "$name" ] && die "$file:$lineno: duplicate task line for '$name'"
        done
        case $rest in /*) ;; *) rest="$(dirname "$file")/$rest" ;; esac
        TASKL+=("$name"); TASKP+=("$rest"); TASKLN+=("$lineno"); continue ;;
      *.*) die "$file:$lineno: unknown key '$name' (a line is 'lane-name: globs' or 'lane-name.task: path'; check the spelling; run 'lanes init' (bash scripts/factory-lanes.sh init) for a template manifest)" ;;
    esac
    case $name in ''|-*|*[!a-z0-9-]*) die "$file:$lineno: invalid lane name '$name' (use [a-z0-9-]+, not starting with -)" ;; base) die "$file:$lineno: lane name 'base' is reserved" ;; esac
    for i in ${LANES[@]+"${LANES[@]}"}; do
      [ "$i" = "$name" ] && die "$file:$lineno: duplicate lane '$name' (each lane is one 'name: glob glob' line; give each lane a unique name, or run 'lanes init' (bash scripts/factory-lanes.sh init) to write a template manifest)"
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
  for i in ${TASKL[@]+"${!TASKL[@]}"}; do
    lane_index "${TASKL[$i]}" >/dev/null || die "$file:${TASKLN[$i]}: task line for unknown lane '${TASKL[$i]}'"
  done
  check_overlap
}

lane_index() { # prints the index of lane $1 in LANES
  local i
  for i in "${!LANES[@]}"; do [ "${LANES[$i]}" = "$1" ] && { printf '%s\n' "$i"; return 0; }; done
  return 1
}

# Fills TASKSRC (one source path per lane, empty when none) from the manifest's task
# lines and an optional --tasks DIR. Every source must be a readable, non-blank file.
TASKSRC=(); TASKLNO=()
resolve_tasks() {
  local dir=$1 i j f at
  TASKSRC=(); TASKLNO=()
  for i in "${!LANES[@]}"; do TASKSRC[$i]=""; TASKLNO[$i]=""; done
  for j in ${TASKL[@]+"${!TASKL[@]}"}; do
    i=$(lane_index "${TASKL[$j]}"); TASKSRC[$i]=${TASKP[$j]}; TASKLNO[$i]=${TASKLN[$j]}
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
    if [ -n "${TASKLNO[$i]}" ]; then at="$MANIFEST:${TASKLNO[$i]}: "; else at=""; fi
    [ -f "$f" ] && [ -r "$f" ] || die "${at}task for lane '${LANES[$i]}' is not a readable file: $f"
    [ -n "$(tr -d '[:space:]' < "$f")" ] || die "${at}task for lane '${LANES[$i]}' is empty: $f"
  done
}

# start/plan arguments: [--tasks DIR] FILE in either order
ARG_FILE=""; ARG_TASKS=""; ARG_NAME=""
parse_file_args() {
  local usage=$1; shift
  ARG_FILE=""; ARG_TASKS=""; ARG_NAME=""; ARG_ISO=worktree
  while [ $# -gt 0 ]; do
    case $1 in
      --tasks) [ $# -ge 2 ] || die "usage: $usage"; ARG_TASKS=$2; shift 2 ;;
      --name) case $usage in start*) ;; *) die "usage: $usage" ;; esac
        [ $# -ge 2 ] || die "usage: $usage"; ARG_NAME=$2; shift 2 ;;
      --isolate=*) case $usage in start*) ;; *) die "usage: $usage" ;; esac
        ARG_ISO=${1#--isolate=}; case $ARG_ISO in worktree|clone) ;; *) die "--isolate must be worktree or clone" ;; esac; shift ;;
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
  # a core.worktree planted in the shared config (a worktree lane can write it) would move the "main checkout" elsewhere
  [ -e "$TOP/.git" ] && [ ! -L "$TOP/.git" ] && [ "$(cd "$TOP/.git" 2>/dev/null && pwd -P)" = "$GC" ] \
    || die "the main checkout's top level ($TOP) is not this repository's own working tree (core.worktree in $GC/config?); review the config, then clean the run and start again"
  cd "$TOP" || die "cannot enter $TOP"
  LDIR="$TOP/.factory/lanes"
  SD="$GC/factory-lanes"
  priv_state_dir
}

# PS: this repo's private state dir, outside the repo and outside the shared .git.
PS=""
priv_state_dir() {
  local root h
  root=${XDG_STATE_HOME:-}
  case $root in /*) ;; *) [ -n "${HOME:-}" ] || die "neither XDG_STATE_HOME nor HOME is set"; root="$HOME/.local/state" ;; esac
  h=$(printf '%s' "$GC" | sha256) && [ -n "$h" ] || die "cannot hash the repo path (needs sha256sum or shasum)"
  PS="$root/open-factory/lanes/$(printf '%s' "$h" | cut -c1-32)"
}
ps_create() { # a fresh, empty private state dir for a new run
  [ ! -L "$PS" ] || die "$PS is a symlink; remove it first"
  rm -rf "${PS:?}"
  (umask 077 && mkdir -p "$(dirname "$PS")") || die "cannot create $(dirname "$PS")"
  priv_mkdir "$PS" || die "cannot create $PS (mode 700; exit $PRIV_RC: 1 = exists or mkdir failed, 2 = not owned by you or a symlink)"
  printf '%s\n' "$GC" > "$PS/repo" || die "cannot write $PS/repo"
}
ps_ok() { [ -d "$PS" ] && [ ! -L "$PS" ] && [ -O "$PS" ] && [ -f "$PS/run" ]; }
mirror() { # NAME: copy $PS/NAME over $SD/NAME through a fresh file and a rename (never writes through a symlink)
  local t
  t=$(mktemp "$SD/mirror.XXXXXX") || die "cannot write run state"
  cp "$PS/$1" "$t" && mv -f "$t" "$SD/$1" || { rm -f "$t"; die "cannot write run state"; }
}
ps_write() { # NAME (content on stdin): private copy first, then the mirror in .git
  local t
  t=$(mktemp "$PS/w.XXXXXX") || die "cannot write private run state"
  cat > "$t" && mv -f "$t" "$PS/$1" || { rm -f "$t"; die "cannot write private run state"; }
  mirror "$1"
}
same_file() { # both absent, or both regular files with the same bytes
  if [ ! -e "$1" ] && [ ! -L "$1" ] && [ ! -e "$2" ] && [ ! -L "$2" ]; then return 0; fi
  [ -f "$1" ] && [ ! -L "$1" ] && [ -f "$2" ] && [ ! -L "$2" ] && cmp -s "$1" "$2"
}
# state_verify WHAT: the .git copy of the run state must equal the private copy, file by file.
state_verify() {
  local l f diff=""
  ps_ok || die "refusing to $1: the private copy of the run state ($PS) is missing; the run was started by an older factory-lanes.sh, by another user or with another HOME/XDG_STATE_HOME. Clean the run (clean --force) and start again"
  for f in run order; do same_file "$PS/$f" "$SD/$f" || diff="$diff $f"; done
  for l in "${LANES[@]}"; do same_file "$PS/$l.owned" "$SD/$l.owned" || diff="$diff $l.owned"; done
  [ -z "$diff" ] || die "refusing to $1: the run state in $SD differs from the private copy in $PS (changed:$diff). A lane can write the shared .git; review the lanes, then clean the run and start again"
}

# Reads come from the private copy only. State files are rewritten through a fresh mktemp file and a
# rename, so a symlink planted in the shared .git is replaced, never written through.
state_get() { sed -n "s/^$1=//p" "$PS/run" 2>/dev/null | head -n 1; }
state_set() { # state_set KEY VALUE: replaces KEY, keeps every other key
  { printf '%s=%s\n' "$1" "$2"; grep -v "^$1=" "$PS/run" 2>/dev/null || true; } | ps_write run
}
state_put() { # state_put run base mainhead; other keys (plan, branch, itip, cfg) are kept
  state_set run "$1"; state_set base "$2"; state_set mainhead "$3"
}
state_add() { state_set "$1" "$2"; }
load_order() { # [gitcopy]: fills LANES from the private stored order (clean alone may fall back to .git's)
  LANES=()
  [ -f "$SD/run" ] && [ -f "$SD/order" ] || die "no active run (use start first)"
  local l src="$PS/order"
  if ! ps_ok || [ ! -f "$PS/order" ]; then
    [ "${1-}" = gitcopy ] || die "the private copy of the run state ($PS) is missing; the run was started by an older factory-lanes.sh, by another user or with another HOME/XDG_STATE_HOME. Clean the run (clean --force) and start again"
    echo "factory-lanes: WARNING no private copy of the run state in $PS; clean reads the copy in $SD" >&2
    src="$SD/order"; PS="$SD"
  fi
  while IFS= read -r l || [ -n "$l" ]; do
    [ -n "$l" ] || continue
    case $l in -*|*[!a-z0-9-]*) die "corrupt run state: bad lane name" ;; esac
    LANES+=("$l")
  done < "$src"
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

# ---- isolation: worktree (default) or clone ---------------------------------
iso_clone() { [ "$(state_get isolate)" = clone ]; }
lane_sync() { # lane [fresh]: clone mode only; the lane branch tip in the clone becomes the main repo's branch (script-run fetch, never the clone's own push)
  iso_clone || return 0
  local wt="$LDIR/$1" br="factory/$(state_get run)/$1"
  [ -d "$wt/.git" ] && [ ! -L "$wt" ] && [ ! -L "$wt/.git" ] || { echo "lane $1: $wt is not a standalone clone" >&2; return 1; }
  # fetch runs upload-pack inside the clone, which reads the clone's config: validate it first (a clone this script just made is "fresh")
  [ "${2-}" = fresh ] || lane_gitdir "$1" >/dev/null || return 1
  g -c transfer.fsckObjects=true fetch -q --no-tags --no-recurse-submodules --no-write-fetch-head -- "$wt" "+refs/heads/$br:refs/heads/$br" </dev/null >/dev/null 2>&1 \
    || { echo "lane $1: cannot fetch $br from $wt" >&2; return 1; }
}
# sync_lanes [lenient]: lenient (merge, publish) skips a clone whose git config is untrusted, without fetching from it; lane_at then
# refuses that lane with the config hint. check stays strict.
sync_lanes() {
  local l
  for l in "${LANES[@]}"; do
    if [ "${1-}" = lenient ] && iso_clone && ! lane_gitdir "$l" >/dev/null 2>&1; then continue; fi
    lane_sync "$l" || die "cannot read lane $l; is its clone intact?"
  done
}
# The git dir a lane's git commands use, resolved by this script and never found through the lane's own
# .git file or config (a lane can write both). Clone mode: <clone>/.git, whose config must still hash to the
# value recorded at start, hold no include, and have no commondir, config.worktree or alternates. Worktree
# mode: the main repo's .git/worktrees/<name> recorded at start, whose config is the shared one that cfg_hash
# watches. Prints the path; returns 1 with a reason on stderr when the lane's git state is not trustworthy.
lane_gitdir() {
  local lane=$1 wt="$LDIR/$1" gd want have cdir
  [ ! -L "$LDIR" ] && [ ! -L "$wt" ] && [ -d "$wt" ] || { echo "lane $lane: $wt is not a plain directory" >&2; return 1; }
  if iso_clone; then
    gd="$wt/.git"
    [ -d "$gd" ] && [ ! -L "$gd" ] && [ -f "$gd/config" ] && [ ! -L "$gd/config" ] || { echo "lane $lane: $wt is not a standalone clone" >&2; return 1; }
    if [ -e "$gd/commondir" ] || [ -L "$gd/commondir" ] || [ -e "$gd/config.worktree" ] || [ -e "$gd/objects/info/alternates" ]; then
      echo "lane $lane: its .git has a commondir, config.worktree or alternates file; refusing to run git in it" >&2; return 1
    fi
    if [ -n "$(find "$gd" -path "$gd/hooks" -prune -o -type l -print -quit 2>/dev/null)" ]; then
      echo "lane $lane: its .git contains a symlink (a reflog or ref symlink could make git read or write elsewhere); refusing to run git in it. clean --force discards the lane" >&2; return 1
    fi
    want=$(state_get "ccfg.$lane")
    [ -n "$want" ] || { echo "lane $lane: run state has no clone config fingerprint (started by an older factory-lanes.sh); clean --force and start again" >&2; return 1; }
    have=$(cfg_fp "$gd/config" 2>/dev/null)
    if [ -z "$have" ] || [ "$have" != "$want" ] || grep -qiE '^[[:space:]]*\[[[:space:]]*include' "$gd/config"; then
      echo "lane $lane: the clone's .git/config changed since start (core.worktree, a filter or an include would make git act elsewhere or run code); refusing to run git in it. Review $gd/config; clean --force discards the lane" >&2; return 1
    fi
  else
    gd=$(state_get "gd.$lane")
    [ -n "$gd" ] || { echo "lane $lane: run state has no git dir for it (started by an older factory-lanes.sh); clean --force and start again" >&2; return 1; }
    case $gd in "$GC"/worktrees/*) ;; *) echo "lane $lane: recorded git dir $gd is not under $GC/worktrees" >&2; return 1 ;; esac
    [ -d "$gd" ] && [ ! -L "$gd" ] && [ ! -e "$gd/config.worktree" ] || { echo "lane $lane: its git dir $gd is missing or has a config.worktree; refusing to run git in it" >&2; return 1; }
    cdir=$(cd "$gd" 2>/dev/null && cd "$(cat commondir 2>/dev/null)" 2>/dev/null && pwd -P)
    [ "$cdir" = "$GC" ] || { echo "lane $lane: its git dir's commondir does not point at $GC" >&2; return 1; }
    want=$(state_get cfg)
    [ -n "$want" ] && [ "$(cfg_hash)" = "$want" ] || { echo "lane $lane: $GC/config changed since the run started (a worktree lane shares it; core.worktree or a filter there would make git act elsewhere or run code); refusing to run git in the lane" >&2; return 1; }
  fi
  printf '%s' "$gd"
}
# lg LANE git-args...: git inside a lane with an explicit --git-dir and --work-tree (never the lane's own
# discovery or core.worktree) and no user-level attributes file. Callers add --no-ext-diff --no-textconv to diffs.
lg() {
  local lane=$1 gd sub extra=(); shift
  gd=$(lane_gitdir "$lane") || return 1
  sub=${1-}; [ $# -eq 0 ] || shift
  # status and diff never look inside a submodule (a lane can commit a gitlink plus sub/.git with a filter config, which would run code)
  case $sub in status|diff) extra=(--ignore-submodules=all) ;; esac
  g -C "$LDIR/$lane" --git-dir="$gd" --work-tree="$LDIR/$lane" -c core.attributesFile=/dev/null -c submodule.recurse=false -c protocol.file.allow=never \
    ${sub:+"$sub"} ${extra[@]+"${extra[@]}"} "$@"
}
lane_record_git() { # lane: remember the clone's config hash or the worktree's git dir (private state), right after creation
  local wt="$LDIR/$1" gd
  if iso_clone; then
    gd="$wt/.git"; [ -d "$gd" ] && [ ! -L "$gd" ] || return 1
    state_set "ccfg.$1" "$(cfg_fp "$gd/config")"
  else
    gd=$(g -C "$wt" rev-parse --absolute-git-dir) && gd=$(cd "$gd" && pwd -P) || return 1
    state_set "gd.$1" "$gd"
  fi
}
# lane_archive LANE: clone mode. Every branch, the stash and HEAD of the clone are fetched into the main repo under
# refs/factory-archive/<run>/<lane>/ (heads/*, stash, HEAD) with the same safe fetch as lane_sync, so removing the
# clone cannot lose a commit. Returns 1 when the clone is not an intact, trusted standalone clone (its git config is validated
# by lane_gitdir before any fetch or ls-remote touches it) or a fetch fails, and 2 when everything else was archived but a
# branch had to be skipped (its commits are NOT archived).
lane_archive() {
  iso_clone || return 0
  local wt="$LDIR/$1" ar skipped=0
  ar="refs/factory-archive/$(state_get run)/$1"
  [ -d "$wt/.git" ] && [ ! -L "$wt" ] && [ ! -L "$wt/.git" ] || { echo "lane $1: $wt is not a standalone clone; nothing was archived" >&2; return 1; }
  lane_gitdir "$1" >/dev/null || { echo "lane $1: its clone is not trusted, so nothing was archived or fetched from it" >&2; return 1; }
  if ! g -c transfer.fsckObjects=true fetch -q --no-tags --no-recurse-submodules --no-write-fetch-head -- "$wt" "+refs/heads/*:$ar/heads/*" </dev/null >/dev/null 2>&1; then
    # a directory/file ref conflict (a packed ref a/b next to a branch a) fails the whole batch: archive branch by branch and skip what cannot be stored
    local sha bn bad=0
    while IFS=$'\t' read -r sha bn; do
      case $bn in refs/heads/?*) ;; *) continue ;; esac
      g -c transfer.fsckObjects=true fetch -q --no-tags --no-recurse-submodules --no-write-fetch-head -- "$wt" "+$bn:$ar/heads/${bn#refs/heads/}" </dev/null >/dev/null 2>&1 \
        || { echo "WARN lane $1: skipped branch ${bn#refs/heads/} (ref conflict or fetch error); its commits are not archived" >&2; bad=1; skipped=1; }
    done < <(g ls-remote --heads -- "$wt" </dev/null 2>/dev/null)
    [ "$bad" -eq 1 ] || { echo "lane $1: cannot archive the branches of $wt" >&2; return 1; }
  fi
  if g ls-remote -- "$wt" refs/stash </dev/null 2>/dev/null | grep -q $'\trefs/stash$'; then
    g -c transfer.fsckObjects=true fetch -q --no-tags --no-recurse-submodules --no-write-fetch-head -- "$wt" "+refs/stash:$ar/stash" </dev/null >/dev/null 2>&1 \
      || { echo "lane $1: cannot archive the stash of $wt" >&2; return 1; }
  fi
  # a detached HEAD can hold commits no branch has; an unborn HEAD has nothing to archive
  g -c transfer.fsckObjects=true fetch -q --no-tags --no-recurse-submodules --no-write-fetch-head -- "$wt" "+HEAD:$ar/HEAD" </dev/null >/dev/null 2>&1 || true
  [ "$skipped" -eq 0 ] || return 2
  return 0
}
archive_unmerged() { # lane: one line per archived clone ref that is not an ancestor of HEAD (a stash never is)
  local ar sha ref
  ar="refs/factory-archive/$(state_get run)/$1/"
  g for-each-ref --format='%(objectname) %(refname)' "$ar" | while read -r sha ref; do
    g merge-base --is-ancestor "$sha" HEAD 2>/dev/null || printf '%s\n' "${ref#"$ar"}"
  done
}

lane_rm() { # lane [force]: remove a lane's worktree or clone; rm -rf only for a real directory physically inside $TOP/.factory/lanes
  local d="$LDIR/$1" real
  if ! iso_clone; then
    # the dirty check runs here, through lg; `worktree remove` without --force would run git status via the lane's own .git file
    if [ "${2-}" != force ] && [ -d "$d" ]; then lane_clean_or_say "$1" || return 1; fi
    g worktree remove --force "$d"
    return
  fi
  [ -e "$d" ] || [ -L "$d" ] || return 0
  [ ! -L "$LDIR" ] && [ ! -L "$d" ] && [ -d "$d" ] || { echo "refusing to remove $d: not a plain directory" >&2; return 1; }
  real=$(cd "$d" && pwd -P) && [ "$real" = "$(cd "$TOP" && pwd -P)/.factory/lanes/$1" ] || { echo "refusing to remove $d: it resolves outside the lanes directory" >&2; return 1; }
  if [ "${2-}" != force ]; then lane_clean_or_say "$1" || return 1; fi
  rm -rf "${d:?}"
}

lane_clean_or_say() { # lane: 0 when the lane has no changes; otherwise says why on stderr and returns 1 (never dies)
  local st
  st=$(lg "$1" status --porcelain) || { echo "$LDIR/$1: cannot read its git status (see above); --force discards it" >&2; return 1; }
  [ -z "$st" ] || { echo "$LDIR/$1 has changes" >&2; return 1; }
  if lane_populated_gitlink "$1"; then
    echo "$LDIR/$1 has a populated submodule or nested repository ($LANE_GITLINK): status never looks inside it, so work there would be lost; --force discards it" >&2; return 1
  fi
}
# lane_populated_gitlink LANE: 0 (and LANE_GITLINK = first path) when the index has a gitlink (mode 160000) whose directory holds a .git.
# status and diff run with --ignore-submodules=all, so work inside such a directory is invisible to them.
LANE_GITLINK=""
lane_populated_gitlink() {
  local rec path wt="$LDIR/$1"
  LANE_GITLINK=""
  lane_gitdir "$1" >/dev/null || die "cannot read the index of lane $1 (see above)"
  while IFS= read -r -d '' rec; do
    case $rec in 160000\ *) ;; *) continue ;; esac
    path=${rec#*$'\t'}
    if [ -e "$wt/$path/.git" ] || [ -L "$wt/$path/.git" ]; then LANE_GITLINK=$path; return 0; fi
  done < <(lg "$1" ls-files -s -z)
  return 1
}
lane_dirty_all() { # like lane_dirty, and ignored files count too (an agent can hide a file in .git/info/exclude)
  local st
  st=$(lg "$1" status --porcelain --ignored -uall) || die "cannot read status of lane $1 (see above)"
  [ -n "$st" ]
}
lane_dirty() {
  local st
  st=$(lg "$1" status --porcelain) || die "cannot read status of lane $1 (see above)"
  [ -n "$st" ]
}

state_remove() {
  # the run lock lives in $SD; a command that holds it releases it here
  [ -z "$RUNLOCK" ] || { rm -f "$RUNLOCK/pid"; rmdir "$RUNLOCK" 2>/dev/null; RUNLOCK=""; }
  # globbing is off script-wide (set -f); turn it on just for these patterns
  set +f
  rm -f "${SD:?}/order" "${SD:?}/run" "${SD:?}"/run.?????? "${SD:?}"/order.?????? "${SD:?}"/mirror.?????? "${SD:?}"/*.owned "${SD:?}"/*.task.md
  set -f
  rm -rf "${SD:?}/logs"
  rmdir "$SD" 2>/dev/null
  if [ -n "$PS" ] && [ "$PS" != "$SD" ] && [ -d "$PS" ] && [ ! -L "$PS" ]; then rm -rf "${PS:?}"; fi
  return 0
}

# Fingerprint of the shared git config (main config and the main worktree's config.worktree). A lane
# shares .git and could set core.sshCommand, gpg.program, aliases or url rewrites there; merge and
# publish refuse when it changed since start (or since this script's own last write) recorded it.
# The fingerprint is the parsed key/value list (git config --no-includes -lz) minus core.hooksPath: honest tools (husky)
# write it, and g overrides it on every call anyway. Every other key, an include included, stays part of the hash.
cfg_fp_text() { # FILE: one line per entry (newlines inside a value become \002), core.hooksPath left out; fails on an unreadable file
  local raw
  raw=$(git config --file "$1" --no-includes -lz 2>/dev/null | tr '\0\n' '\n\002'; exit "${PIPESTATUS[0]}") || return 1
  printf '%s\n' "$raw" | grep -viE $'^core\\.hookspath(\002|$)' || true
}
cfg_fp() { # FILE: hash of cfg_fp_text; empty output and status 1 when the file cannot be parsed
  local t
  t=$(cfg_fp_text "$1") || return 1
  printf '%s\n' "$t" | g hash-object --stdin
}
cfg_hash() {
  local f
  { for f in "$GC/config" "$GC/config.worktree"; do
      [ -f "$f" ] || continue
      printf '== %s\n' "${f##*/}"; cfg_fp_text "$f" || echo UNREADABLE
    done; } | g hash-object --stdin
}
cfg_record() { state_set cfg "$(cfg_hash)"; }
cfg_verify() { # what
  local want
  want=$(state_get cfg)
  [ -n "$want" ] || die "run state has no git config fingerprint (started by an older factory-lanes.sh); clean the run and start again"
  [ "$(cfg_hash)" = "$want" ] || die "refusing to $1: $GC/config changed since the run started (a lane can write the shared .git). Review it (git config --list --show-origin); if every change is yours, clean the run and start again"
}

# ---- subcommands ------------------------------------------------------------
cmd_plan() {
  parse_file_args "plan [--tasks DIR] FILE" "$@"
  parse_manifest "$ARG_FILE"
  resolve_tasks "$ARG_TASKS"
  local i
  for i in "${!LANES[@]}"; do
    printf 'lane %s:\n' "${LANES[$i]}"
    printf '%s' "${GLOBS[$i]}" | sed 's/^/  /'
    [ -z "${TASKSRC[$i]}" ] || echo "  task: ${TASKSRC[$i]}"
  done
  echo "plan OK: ${#LANES[@]} lane(s)"
}

start_rollback() { # remove what this start created
  local l
  for l in ${CREATED[@]+"${CREATED[@]}"}; do
    lane_rm "$l" force >/dev/null 2>&1
    g branch -q -D "factory/$RUN/$l" >/dev/null 2>&1
  done
  g worktree prune >/dev/null 2>&1
  state_remove
}

# The plan name names the integration branch lanes/<plan>: --name, else the manifest's file name
# without its extension, lower-cased, other characters turned into '-'.
man_phys() { # man_phys FILE: the physical absolute path of a manifest file
  local d b; d=$(dirname -- "$1"); b=$(basename -- "$1"); d=$(cd -- "$d" 2>/dev/null && pwd -P) || d=$(dirname -- "$1"); printf '%s/%s' "${d%/}" "$b"
}
plan_name() {
  local n
  if [ -n "$ARG_NAME" ]; then
    case $ARG_NAME in -*|*[!a-z0-9-]*) die "--name must be [a-z0-9-]+, not starting with -" ;; esac
    n=$ARG_NAME
  else
    n=${1##*/}; case $n in ?*.*) n=${n%.*} ;; esac
    n=$(printf '%s' "$n" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9-' '-' | tr -s '-' | cut -c1-40)
    while :; do case $n in -*) n=${n#-} ;; *-) n=${n%-} ;; *) break ;; esac; done
    [ -n "$n" ] || n="run-$RUN"
  fi
  g check-ref-format --branch "lanes/$n" >/dev/null 2>&1 || die "lanes/$n is not a valid branch name; pass --name NAME"
  printf '%s' "$n"
}

lane_create() { # lane branch base
  local wt="$LDIR/$1" k v
  iso_clone || { g worktree add -q -b "$2" "$wt" "$3"; return; }
  # full local copy: --no-hardlinks (no shared inodes), no alternates; the remote that pointed at the main repo is removed
  g clone -q --no-hardlinks --no-checkout --no-tags -- "$TOP" "$wt" >/dev/null 2>&1 || return 1
  g -C "$wt" remote remove origin || return 1
  for k in user.name user.email; do v=$(g config --get "$k") && g -C "$wt" config "$k" "$v"; done
  g -C "$wt" checkout -q -b "$2" "$3" && lane_sync "$1" fresh
}

cmd_start() {
  parse_file_args "start [--tasks DIR] [--name NAME] [--isolate=worktree|clone] FILE" "$@"
  local manifest=$ARG_FILE i base br ex st n plan startbr
  case $manifest in /*) ;; *) manifest="$PWD/$manifest" ;; esac
  case $ARG_TASKS in ''|/*) ;; *) ARG_TASKS="$PWD/$ARG_TASKS" ;; esac
  need_main_worktree
  parse_manifest "$manifest"
  resolve_tasks "$ARG_TASKS"
  [ ! -e "$SD/run" ] || die "a run is already active; merge and clean it first"
  st=$(g status --porcelain) || die "cannot read main worktree status"
  if [ -n "$st" ]; then
    # status already leaves out ignored paths; untracked directories show as one line
    n=$(printf '%s\n' "$st" | wc -l | tr -d ' ')
    {
      echo "factory-lanes: main worktree has $n uncommitted or untracked path(s); commit, stash or ignore them first:"
      printf '%s\n' "$st" | head -n 20 | sed 's/^/  /'
      [ "$n" -le 20 ] || echo "  ... and $((n - 20)) more"
      echo "A manifest inside the repo counts; keep it outside. Build outputs (build/, .gradle/, dist/, target/) belong in .gitignore; ignored paths never block start."
    } >&2
    exit 1
  fi
  base=$(g rev-parse --verify 'HEAD^{commit}') || die "no commits yet"
  RUN="$(date +%Y%m%d%H%M%S)-$$"; CREATED=()
  plan=$(plan_name "$manifest") || exit 1
  startbr=$(g symbolic-ref -q --short HEAD) || startbr=""
  ex=$(g rev-parse --verify -q "refs/heads/lanes/$plan^{commit}") || ex=""
  if [ -n "$ex" ] && [ "$ex" != "$base" ] && [ "$startbr" != "lanes/$plan" ]; then
    die "branch lanes/$plan already exists with other commits (an earlier run?); delete it (git branch -D lanes/$plan) or pass --name NAME"
  fi
  for i in "${!LANES[@]}"; do
    [ ! -e "$LDIR/${LANES[$i]}" ] || die "$LDIR/${LANES[$i]} already exists"
    ! g show-ref --verify --quiet "refs/heads/factory/$RUN/${LANES[$i]}" || die "branch exists"
  done
  # State first, so an interrupted start can still be cleaned; roll back on failure.
  [ ! -L "$SD" ] || die "$SD is a symlink; remove it first"
  (umask 077 && mkdir -p "$SD" "$LDIR") || die "cannot create state directories"
  ps_create
  for i in "${!LANES[@]}"; do printf '%s\n' "${LANES[$i]}"; done | ps_write order
  for i in "${!LANES[@]}"; do
    rm -f "$SD/${LANES[$i]}.task.md"
    printf '%s' "${GLOBS[$i]}" | ps_write "${LANES[$i]}.owned"
    if [ -n "${TASKSRC[$i]}" ]; then
      cp "${TASKSRC[$i]}" "$SD/${LANES[$i]}.task.md" || { start_rollback; die "cannot copy task for ${LANES[$i]}; start rolled back"; }
    fi
  done
  state_put "$RUN" "$base" "$base"
  state_add plan "$plan"; state_add branch "$startbr"; state_add isolate "$ARG_ISO"
  state_add manifest "$(man_phys "$manifest")"
  ex="$GC/info/exclude"
  mkdir -p "$(dirname "$ex")"
  grep -qxF '/.factory/lanes/' "$ex" 2>/dev/null || echo '/.factory/lanes/' >> "$ex"
  for i in "${!LANES[@]}"; do
    br="factory/$RUN/${LANES[$i]}"
    CREATED+=("${LANES[$i]}")
    if ! { lane_create "${LANES[$i]}" "$br" "$base" && lane_record_git "${LANES[$i]}"; }; then
      start_rollback
      die "creating lane ${LANES[$i]} ($ARG_ISO) failed; start rolled back"
    fi
    echo "lane ${LANES[$i]}: $LDIR/${LANES[$i]} (branch $br)"
  done
  cfg_record
  echo "started run $RUN from $base (plan $plan; merge goes to branch lanes/$plan)"
  # lane worktrees live under .factory/lanes inside the repo: project tools that scan the tree see them
  if g ls-files -z 2>/dev/null | tr '\0' '\n' | grep -Eq '(^|/)(package\.json|tsconfig[^/]*\.json|vitest\.config\.[^/]*|vite\.config\.[^/]*|jest\.config\.[^/]*|\.eslintrc[^/]*|eslint\.config\.[^/]*)$'; then
    echo "WARN JS/TS tooling detected (package.json, tsconfig, vitest, jest or eslint): exclude .factory/** in your lint/test config while lanes exist (lane worktrees live there)"
  fi
}

# Prints problems for one lane; returns 1 if any. The lane BRANCH is what merge takes,
# so that is what is inspected; the worktree must be on that branch. Any git error fails.
lane_violations() {
  local lane=$1 base=$2 run=$3 pin=${4-} f bad=0 wt="$LDIR/$1" br="refs/heads/factory/$3/$1" tip head
  [ -d "$wt" ] || { echo "  missing worktree $wt"; return 1; }
  case $base in ''|-*) echo "  run state has no valid base"; return 1 ;; esac
  g cat-file -e "$base^{commit}" 2>/dev/null || { echo "  base $base is not a commit"; return 1; }
  tip=$(g rev-parse --verify -q "$br^{commit}") || { echo "  lane branch $br is missing"; return 1; }
  [ -z "$pin" ] || [ "$tip" = "$pin" ] || { echo "  lane branch $br moved from the pinned ${pin:0:12} to ${tip:0:12}"; return 1; }
  g merge-base --is-ancestor "$base" "$tip" || { echo "  base is not an ancestor of lane branch $br"; return 1; }
  lane_gitdir "$lane" >/dev/null || { echo "  the lane's git state is not trustworthy (reason above); not inspected"; return 1; }
  head=$(lg "$lane" symbolic-ref -q HEAD) || { echo "  worktree HEAD is detached; it must be on $br"; return 1; }
  [ "$head" = "$br" ] || { echo "  worktree is on $head, not on its lane branch $br"; return 1; }
  g diff --name-only -z --no-renames "$base" "$tip" -- > "$TMPF" || { echo "  git diff failed for $br"; return 1; }
  while IFS= read -r -d '' f; do
    in_owned "$PS/$lane.owned" "$f" || { echo "  $f"; bad=1; }
  done < "$TMPF"
  lg "$lane" diff --no-ext-diff --no-textconv --name-only -z --no-renames HEAD -- > "$TMPF" || { echo "  git diff failed in worktree"; return 1; }
  while IFS= read -r -d '' f; do
    in_owned "$PS/$lane.owned" "$f" || { echo "  $f (uncommitted)"; bad=1; }
  done < "$TMPF"
  lg "$lane" ls-files --others --exclude-standard -z > "$TMPF" || { echo "  git ls-files failed in worktree"; return 1; }
  while IFS= read -r -d '' f; do
    in_owned "$PS/$lane.owned" "$f" || { echo "  $f (untracked)"; bad=1; }
  done < "$TMPF"
  return $bad
}

# SEL = the named lanes (each must be in the run), or every lane when none is named.
SEL=()
select_lanes() {
  local a l hit
  SEL=()
  if [ $# -eq 0 ]; then SEL=("${LANES[@]}"); return 0; fi
  for a in "$@"; do
    hit=0
    for l in "${LANES[@]}"; do [ "$l" = "$a" ] && hit=1; done
    [ "$hit" -eq 1 ] || die "unknown lane '$a' (lanes: ${LANES[*]})"
    for l in ${SEL[@]+"${SEL[@]}"}; do [ "$l" = "$a" ] && die "lane '$a' is named twice"; done
    SEL+=("$a")
  done
}

# The base a lane is gated against is never read from stored state alone: it is the merge-base of the
# lane's commit and the tip it would land on, and the recorded base must be that commit or an ancestor.
# lane_base SHA TARGET -> prints that merge-base; returns 1 (with a reason on stderr) otherwise.
lane_base() {
  local rb mb
  rb=$(state_get base)
  case $rb in ''|-*) echo "run state has no valid base" >&2; return 1 ;; esac
  g cat-file -e "$rb^{commit}" 2>/dev/null || { echo "base $rb is not a commit" >&2; return 1; }
  mb=$(g merge-base "$2" "$1" 2>/dev/null) && [ -n "$mb" ] || { echo "the lane shares no history with the target" >&2; return 1; }
  is_ancestor "$rb" "$mb" || { echo "its merge-base with the target (${mb:0:12}) is older than the run's base ${rb:0:12}" >&2; return 1; }
  printf '%s' "$mb"
}
# The tip check and merge compare against: lanes/<plan> when it is this run's (at the base or at the
# integration tip this run recorded), else the main checkout's HEAD.
check_target() {
  local plan ex itip base
  plan=$(state_get plan); [ -n "$plan" ] || plan="run-$(state_get run)"
  base=$(state_get base); itip=$(state_get itip)
  if ex=$(g rev-parse --verify -q "refs/heads/lanes/$plan^{commit}"); then
    if [ "$ex" = "$base" ] || { [ -n "$itip" ] && [ "$ex" = "$itip" ]; }; then printf '%s' "$ex"; return 0; fi
  fi
  g rev-parse --verify 'HEAD^{commit}' || die "cannot read main HEAD"
}

# check_lanes TARGET LANE...: the main checkout's state, then each lane. Prints a report; returns 1 on any FAIL.
# CL_TIPS (when set, one sha per lane in the same order) pins the tips the lanes are judged at; merge and publish set it to the pinned tips.
CL_TIPS=()
check_lanes() {
  local base run lane fail=0 out rc st head want target=$1 tip lb why i=0 pin
  shift
  base=$(state_get base); run=$(state_get run); want=$(state_get mainhead)
  head=$(g rev-parse --verify 'HEAD^{commit}') || die "cannot read main HEAD"
  if [ "$head" != "$want" ]; then
    echo "FAIL main checkout has new commits since the run started or last merged (HEAD $head, expected $want)"; fail=1
  fi
  st=$(g status --porcelain) || die "cannot read main worktree status"
  if [ -n "$st" ]; then
    echo "FAIL main checkout has uncommitted changes:"; printf '%s\n' "$st" | sed 's/^/  /'; fail=1
  fi
  for lane in "$@"; do
    lb=$base; pin=${CL_TIPS[$i]-}; i=$((i + 1))
    if tip=${pin:-$(g rev-parse --verify -q "refs/heads/factory/$run/$lane^{commit}")} && [ -n "$tip" ] && g merge-base --is-ancestor "$base" "$tip" 2>/dev/null; then
      if ! lb=$(lane_base "$tip" "$target" 2>"$TMPF"); then
        why=$(cat "$TMPF")
        echo "FAIL lane $lane: not verifiable against the target ${target:0:12}: $why"; fail=1; continue
      fi
    fi
    out=$(lane_violations "$lane" "$lb" "$run" "$pin"); rc=$?
    if [ "$rc" -ne 0 ] || [ -n "$out" ]; then
      echo "FAIL lane $lane (outside owned globs, protected, or not verifiable):"; echo "$out"; fail=1
    else
      echo "ok   lane $lane"
    fi
  done
  return "$fail"
}

# Two lanes that each add a migration almost always produce two heads (alembic), two files with the
# same number (Django) or an order that depends on merge order (Rails, Prisma). Path heuristic only.
is_migration_path() {
  case /$(printf '%s' "$1" | tr 'A-Z' 'a-z') in */alembic/versions/*|*/migrations/*|*/db/migrate/*) return 0 ;; esac
  return 1
}
migration_warning() { # lanes...: prints a WARN block when two or more add a migration file
  local lane base run tip f found hits="" n=0
  base=$(state_get base); run=$(state_get run)
  for lane in "$@"; do
    tip=$(g rev-parse --verify -q "refs/heads/factory/$run/$lane^{commit}") || continue
    { g diff --name-only -z --no-renames --diff-filter=A "$base" "$tip" -- 2>/dev/null
      [ ! -d "$LDIR/$lane" ] || lg "$lane" ls-files --others --exclude-standard -z 2>/dev/null; } > "$TMPF"
    found=""
    while IFS= read -r -d '' f; do
      if is_migration_path "$f"; then found=$f; break; fi
    done < "$TMPF"
    [ -z "$found" ] || { hits="$hits  $lane adds $found"$'\n'; n=$((n + 1)); }
  done
  [ "$n" -ge 2 ] || return 0
  echo "WARN $n lanes each add a new migration; their migration heads likely conflict (alembic multiple heads, duplicate numbers):"
  printf '%s' "$hits"
  echo "  merge them one at a time and re-link or regenerate the later migration after the first lands;"
  echo "  next time put every schema change in one lane (see docs/parallel-lanes.md)"
}

cmd_check() {
  local a
  for a in "$@"; do case $a in -*) die "usage: check [LANE...]" ;; esac; done
  need_main_worktree; load_order
  state_verify check
  select_lanes "$@"
  sync_lanes
  check_lanes "$(check_target)" "${SEL[@]}" || { migration_warning "${LANES[@]}"; exit 1; }
  migration_warning "${LANES[@]}"
  echo "check OK (ownership/scope check only (does not compile or test); run merge for the full gate, which includes each lane's own test and lint checks and can still refuse)"
}

# ---- merge gate: factory-check.sh in a fresh tree of the lane's commit, risk-tier.sh from HEAD ----
# Lane code runs during the checks (its tests, build scripts), so nothing the gate trusts is read from a
# working tree at call time: gate_prepare copies the gate scripts and .factory/stack.conf out of HEAD's
# blobs into a private mode-700 dir outside the repo, and every lane's tier is computed before any lane
# check runs. Each lane is checked in a fresh detached worktree of its pinned commit (never the live lane
# worktree, whose ignored files and earlier writes the gate cannot see), in its own process group that is
# killed when the check ends, and the tree is removed before the next lane. After EACH lane,
# gate_verify_after refuses when the main checkout, the private copies, the run state or the git config
# changed. A fresh tree has no ignored dependencies (node_modules, .venv): checks that need them need
# --setup 'CMD' (run in the gate tree first, like run's --setup). A gate is not a sandbox.
NOCHECKS=0; GATE_CHECK=""; GATE_TIER=""; GATE_REVIEW=""; GATE_LOG=""; GSNAP=""; GSNAPSUM=""; GLOGS=""; GATE_WHAT=""
GATE_SETUPS=(); GATE_NOTE=""; ALLOW_MANIFEST_SETUP=0
hard_env() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
    GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null \
    GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1= "$@"
}
# Files factory-check.sh and risk-tier.sh run or source from the kit (factory-check finds its hooks at
# ../.claude/hooks or ../.agents/hooks next to itself, and only then in the tree it checks).
# The lane's own scripts/factory-memory.py still runs in the gate tree, like its tests.
GATE_FILES="scripts/factory-check.sh scripts/factory-stack.sh scripts/risk-tier.sh scripts/factory-docs.sh .claude/hooks/rust-panic-check.sh .agents/hooks/rust-panic-check.sh"
# Everything in the snapshot, hashed in a fixed order: the copies, the stack wrapper and stack.conf.
SNAP_FILES="$GATE_FILES scripts/factory-stack.real.sh stack.conf"
snap_sum() {
  local f
  for f in $SNAP_FILES; do
    if [ -f "$GSNAP/$f" ]; then printf '%s %s\n' "$f" "$(g hash-object --no-filters "$GSNAP/$f")"; else printf '%s -\n' "$f"; fi
  done
}
gate_prepare() { # [nologs]: private dirs, snapshot of the gate scripts from HEAD, fresh log dir
  local f h want
  want=$(state_get mainhead)
  h=$(g rev-parse --verify 'HEAD^{commit}') || die "cannot read main HEAD"
  [ "$h" = "$want" ] || die "main checkout HEAD moved since check; refusing"
  PRIV=$(mktemp -d "${TMPDIR:-/tmp}/factory-lanes-gate.XXXXXX") || die "mktemp failed"
  chmod 700 "$PRIV" || die "cannot chmod $PRIV"
  GSNAP="$PRIV/kit"
  for f in $GATE_FILES; do
    g cat-file -e "$h:$f" 2>/dev/null || continue
    mkdir -p "$GSNAP/$(dirname "$f")" || die "cannot create $GSNAP"
    g show "$h:$f" > "$GSNAP/$f" || die "cannot read $f from HEAD"
  done
  # The panic hook comes from HEAD or not at all: without one, factory-check would fall back to the
  # copy in the tree it checks (the lane's own). A placeholder that says so stands in for it.
  GATE_NOTE=""
  if [ -f "$GSNAP/scripts/factory-check.sh" ] && [ ! -f "$GSNAP/.claude/hooks/rust-panic-check.sh" ] && [ ! -f "$GSNAP/.agents/hooks/rust-panic-check.sh" ]; then
    mkdir -p "$GSNAP/.claude/hooks" || die "cannot create $GSNAP"
    printf '#!/usr/bin/env bash\necho "factory-lanes: rust-panic-check.sh is not committed at the main checkout HEAD; panic scan skipped (the lane copy is never used)" >&2\nexit 0\n' > "$GSNAP/.claude/hooks/rust-panic-check.sh"
    GATE_NOTE="rust-panic-check.sh is not committed at HEAD: the Rust panic scan is skipped (the lane's own copy is never used)"
  fi
  # Stack overrides come from HEAD's .factory/stack.conf (empty when HEAD has none), never from the gate
  # tree, where a build script could rewrite it mid-check: factory-stack.sh is wrapped to pass --config.
  if g cat-file -e "$h:.factory/stack.conf" 2>/dev/null; then
    g show "$h:.factory/stack.conf" > "$GSNAP/stack.conf" || die "cannot read .factory/stack.conf from HEAD"
  else
    : > "$GSNAP/stack.conf" || die "cannot write $GSNAP/stack.conf"
  fi
  if [ -f "$GSNAP/scripts/factory-stack.sh" ]; then
    mv "$GSNAP/scripts/factory-stack.sh" "$GSNAP/scripts/factory-stack.real.sh" || die "cannot snapshot factory-stack.sh"
    printf '#!/usr/bin/env bash\nexec bash %s "$@" --config %s\n' "$(printf '%q' "$GSNAP/scripts/factory-stack.real.sh")" "$(printf '%q' "$GSNAP/stack.conf")" > "$GSNAP/scripts/factory-stack.sh" \
      || die "cannot write the factory-stack.sh wrapper"
  fi
  GSNAPSUM=$(snap_sum)
  [ -z "$GATE_NOTE" ] || echo "note: $GATE_NOTE"
  [ "${1-}" != nologs ] || return 0
  # logs live outside the repo and outside the shared .git, in a fresh mode-700 dir that is kept
  GLOGS=$(mktemp -d "${TMPDIR:-/tmp}/factory-lanes-logs.XXXXXX") || die "mktemp failed"
  chmod 700 "$GLOGS" || die "cannot chmod $GLOGS"
}
gate_derive_setup() { # after pin_and_tier: derived installs, judged on the PINNED tips
  # no --setup given: the gate tree's installs come from the stack at HEAD (explicit flags always win)
  if [ "$NOCHECKS" -eq 0 ] && [ "$NODERIVE" -eq 0 ] && [ "${#GATE_SETUPS[@]}" -eq 0 ]; then
    derive_stack setup
    if [ "${#DERIVED_SETUP[@]}" -gt 0 ]; then
      if lanes_keep_installs; then
        GATE_SETUPS=("${DERIVED_SETUP[@]}")
        show_derived "gate setup" "derived from the stack at HEAD (--no-derive or --setup overrides)" "${GATE_SETUPS[@]}"
      else
        DERIVE_NOTE="${DERIVE_NOTE:+$DERIVE_NOTE; }gate setup derivation skipped: $NOBASE_WHY, so the install would run over agent-written manifests or package-manager config; pass --setup 'CMD' to install"
      fi
    fi
    [ -z "$DERIVE_NOTE" ] || echo "note: $DERIVE_NOTE"
  fi
}
# gate_manifest_guard: a --setup command (pip install -r / -e ., npm ci ...) builds lane-written code on the host: a lane that changed a Python
# manifest (pyproject.toml, setup.py, setup.cfg, requirements*.txt) can make that install run arbitrary code. Say so loudly and refuse
# unless --allow-manifest-setup is given. Judged on the pinned tips, like lanes_keep_installs.
gate_manifest_guard() {
  local base i l f b hits=""
  [ "$NOCHECKS" -eq 0 ] && [ "${#GATE_SETUPS[@]}" -gt 0 ] || return 0
  base=$(state_get base)
  for i in "${!SEL[@]}"; do
    l=${SEL[$i]}; [ -n "${TIPS[$i]-}" ] || continue
    g diff --name-only -z --no-renames "$base" "${TIPS[$i]}" > "$TMPF" 2>/dev/null || die "lane $l's diff cannot be read"
    while IFS= read -r -d '' f; do
      b=$(printf '%s' "${f##*/}" | tr 'A-Z' 'a-z')
      case $b in pyproject.toml|setup.py|setup.cfg|requirements*.txt) hits="$hits $l:$f" ;; esac
    done < "$TMPF"
  done
  [ -n "$hits" ] || return 0
  echo "WARNING: --setup runs on the host over lane-written Python build files, which can execute arbitrary code (setup.py, build backends, pip install -r/-e .):$hits" >&2
  [ "$ALLOW_MANIFEST_SETUP" -eq 1 ] || die "refusing to run --setup after a lane changed a Python manifest. Review those files, then pass --allow-manifest-setup, or use --no-checks / drop --setup"
  echo "WARNING: continuing because --allow-manifest-setup was given" >&2
}
gate_verify_after() { # what: the main checkout, the gate snapshot, the run state and git config are as before the checks
  local h st
  h=$(g rev-parse --verify 'HEAD^{commit}') || die "cannot read main HEAD"
  st=$(g status --porcelain) || die "cannot read main worktree status"
  if [ "$h" != "$(state_get mainhead)" ] || [ -n "$st" ]; then
    printf '%s\n' "$st" | sed 's/^/  /' >&2
    die "refusing to $1: the main checkout changed while lane checks ran (a lane's tests wrote outside their worktree); nothing was ${1}d. Restore it (git status), review the lanes, then try again"
  fi
  [ "$(snap_sum)" = "$GSNAPSUM" ] || die "refusing to $1: the private copy of the gate scripts changed while lane checks ran; nothing was ${1}d"
  state_verify "$1"
  cfg_verify "$1"
}
GATE_NOTREE=0; GATE_REPORT=""; GATE_BASEARG=(); GATE_BASEOK=""
# gate_baseline_arg BASE: when the gate's factory-check.sh knows --baseline-ref, a check that also fails at the lane's base
# (judged by that script in a clean worktree of BASE, never by a flag file or this log) is reported as pre-existing and does
# not fail the lane. Older kits: nothing is passed.
gate_baseline_arg() {
  GATE_BASEARG=()
  if [ -z "$GATE_BASEOK" ]; then
    GATE_BASEOK=0
    if (cd "$PRIV" && hard_env bash "$GSNAP/scripts/factory-check.sh" --help 2>&1 < /dev/null) | grep -q -- '--baseline-ref'; then GATE_BASEOK=1; fi
  fi
  [ "$GATE_BASEOK" -eq 0 ] || GATE_BASEARG=(--baseline-ref "$1")
}
# python_gate_hint LOG SHA: after a failed gate of a python project run without --setup, the exact recipe
python_gate_hint() {
  local f py=0
  [ "${#GATE_SETUPS[@]}" -eq 0 ] || return 0
  for f in pyproject.toml setup.py setup.cfg requirements.txt; do g cat-file -e "$2:$f" 2>/dev/null && py=1; done
  [ "$py" -eq 1 ] || return 0
  grep -qE 'command not found|not found|ModuleNotFoundError|ImportError|No module named|ERROR collecting|errors? during collection' "$1" 2>/dev/null || return 0
  GATE_REPORT="$GATE_REPORT"$'\n'"  hint (python): the lane gate tree is a fresh checkout: no .venv and no gitignored files, so tools and imports are missing, and an editable install elsewhere would make tests import the MAIN checkout. Re-run with --setup 'bash .factory/lanes-setup.sh' (ONE command: a script committed on main under .factory/ that creates .venv and installs the project; set python-venv=1 in .factory/stack.conf so checks use .venv/bin tools). For a src layout the gate already puts the lane's own src/ first on PYTHONPATH"
}
# gate_exec NAME SHA CHECKBASE LOG: a fresh detached worktree of SHA, the setups, then factory-check.sh in it, in its own process
# group that is killed when the check ends; returns the check's exit status. GATE_NOTREE=1 when the tree could not be created.
gate_exec() {
  local name=$1 sha=$2 cbase=$3 log=$4 gt rc
  GATE_NOTREE=0
  (umask 077 && mkdir -p "$PRIV/gate") || die "cannot create $PRIV/gate"
  gt="$PRIV/gate/$name"
  if ! g worktree add -q --detach "$gt" "$sha" > "$log" 2>&1; then GATE_NOTREE=1; return 1; fi
  GATEWT=$gt
  set -m
  (
    set +m   # the check and everything it starts stay in this job's process group
    trap - EXIT
    cd "$gt" || exit 1
    for s in ${GATE_SETUPS[@]+"${GATE_SETUPS[@]}"}; do
      # validated plain command (plain_cmd); set -f is on and it holds no tabs or newlines
      # shellcheck disable=SC2206
      argv=($s)
      echo "== setup: $s"
      hard_env "${argv[@]}" || { echo "factory-lanes: setup failed: $s"; exit 1; }
    done
    # python src-layout: an editable install elsewhere would make tests import the MAIN checkout; put THIS tree's src first
    # (the pinned lane tree being tested, nothing from the agent's environment)
    pp=()
    if [ -d "$gt/src" ] && { [ -f "$gt/pyproject.toml" ] || [ -f "$gt/setup.py" ] || [ -f "$gt/setup.cfg" ]; }; then
      pp=("PYTHONPATH=$gt/src")
    fi
    hard_env ${pp[@]+"${pp[@]}"} bash "$GSNAP/scripts/factory-check.sh" --require-checks --changed "$cbase" ${GATE_BASEARG[@]+"${GATE_BASEARG[@]}"}
  ) < /dev/null >> "$log" 2>&1 &
  GATEPG=$!
  set +m
  wait "$GATEPG"; rc=$?
  # nothing the check started outlives it into the next lane's check
  if kill -0 -- "-$GATEPG" 2>/dev/null; then
    kill -s TERM -- "-$GATEPG" 2>/dev/null
    for _w in 1 2 3 4 5 6 7 8 9 10; do kill -0 -- "-$GATEPG" 2>/dev/null || break; sleep 0.2; done
    kill -s KILL -- "-$GATEPG" 2>/dev/null
  fi
  GATEPG=""
  g worktree remove --force "$gt" >/dev/null 2>&1 || { rm -rf "${gt:?}"; g worktree prune >/dev/null 2>&1; }
  GATEWT=""
  return "$rc"
}
# gate_failed_checks LOG: one "name<TAB>exit" per check the stack runner reported as failed (and that has its own "== stack: name" header)
gate_failed_checks() {
  local n e
  { sed -n -e 's/^FAIL: \(.*\) exited \([0-9][0-9]*\)$/\1\t\2/p' -e 's/^FAIL: \(.*\): command or tool not found.*$/\1\t127/p' "$1"; } 2>/dev/null |
    while IFS="$(printf '\t')" read -r n e; do
      awk -v n="$n" '/^== /{h=$0; sub(/^== [^:]*: /,"",h); sub(/  \[runner.*$/,"",h); if (h==n) f=1} END{exit !f}' "$1" && printf '%s\t%s\n' "$n" "$e"
    done
}
# gate_section LOG NAME: the first lines of one check's own output
gate_section() {
  awk -v n="$2" 'f&&/^== /{exit} /^== /{h=$0; sub(/^== [^:]*: /,"",h); sub(/  \[runner.*$/,"",h); if (h==n) {f=1; k=0; next}} f&&k<6{print; k++}' "$1"
}
# gate_explain LANE LOG: after a failed lane gate, sets GATE_REPORT: each failing check, its exit status and first lines, and the log path.
# Advisory only: the decision to refuse was made from the gate's exit status, never from this log (lane code can write to it); every
# line from it is stripped of control characters before it is printed.
gate_explain() {
  local log=$2 fl n e tab
  tab=$(printf '\t'); GATE_REPORT=""
  fl=$(gate_failed_checks "$log")
  if [ -z "$fl" ]; then
    GATE_REPORT="  could not tell which check failed from the log (full log: $log)"; return 0
  fi
  while IFS="$tab" read -r n e; do
    [ -n "$n" ] || continue
    GATE_REPORT="$GATE_REPORT  failing check $n (exit $e)"$'\n'
    GATE_REPORT="$GATE_REPORT$(gate_section "$log" "$n" | sed 's/^/    | /')"$'\n'
  done <<< "$fl"
  GATE_REPORT="${GATE_REPORT}  log: $log"$'\n'"  a failing gate always refuses. If the same check also fails on main it may be pre-existing: compare the output and fix it on main first, or run merge --no-checks as a human decision"
  GATE_REPORT=$(printf '%s' "$GATE_REPORT" | clean_text)
}
clean_text() { tr -d '\000-\010\013-\037\177'; }
gate_checks() { # lane base sha -> GATE_CHECK pass|fail|skipped|missing|moved|notree; returns 1 unless pass or skipped
  local lane=$1 base=$2 sha=$3 rc
  GATE_LOG=""; GATE_REPORT=""; GATE_WARN=""
  if [ "$NOCHECKS" -eq 1 ]; then GATE_CHECK=skipped; return 0; fi
  if [ ! -f "$GSNAP/scripts/factory-check.sh" ]; then GATE_CHECK=missing; return 1; fi
  GATE_LOG="$GLOGS/$lane.check.log"
  if ! lane_at "$lane" "$sha"; then GATE_CHECK=moved; [ "$LANE_AT_CFG" -eq 0 ] || GATE_CHECK=cfg; return 1; fi
  GATE_WARN=""
  gate_baseline_arg "$base"
  gate_exec "$lane" "$sha" "$base" "$GATE_LOG"; rc=$?
  if [ "$GATE_NOTREE" -eq 1 ]; then GATE_CHECK=notree; return 1; fi
  if [ "$rc" -eq 0 ]; then GATE_CHECK=pass; else GATE_CHECK=fail; fi
  gate_verify_after "$GATE_WHAT"
  if [ "$GATE_CHECK" = fail ]; then
    gate_explain "$lane" "$GATE_LOG"
    python_gate_hint "$GATE_LOG" "$sha"
  elif [ "$GATE_CHECK" = pass ] && [ "${#GATE_BASEARG[@]}" -gt 0 ]; then
    # exit status 0 with --baseline-ref means every failing check also fails at the base: say so loudly
    GATE_WARN=$(grep '^factory-check: WARNING PRE-EXISTING at ' "$GATE_LOG" 2>/dev/null | head -n 5 | clean_text | sed 's/^/    | /')
    if [ -n "$GATE_WARN" ]; then
      GATE_WARN="  WARNING pre-existing failures (informational, read from the check log: it never affects the merge decision, which is the check's exit status; they also fail at the lane's base ${base:0:12}). Fix them on main:"$'\n'"$GATE_WARN"
      GATE_REPORT=$GATE_WARN
    fi
  fi
  # the gate tree was the pinned sha; the lane must still be there for that result to be the lane's
  lane_at "$lane" "$sha" || { GATE_CHECK=moved; [ "$LANE_AT_CFG" -eq 0 ] || GATE_CHECK=cfg; }
  [ "$GATE_CHECK" = pass ]
}
# cfg_hint LANE: what to do when a lane's git config changed (printed by merge, publish and check refusals)
cfg_hint() {
  local f="$GC/config"; iso_clone && f="$LDIR/$1/.git/config"
  echo "lane config changed: its git config no longer matches the one recorded at start. Inspect it with: git diff --no-index -- /dev/null $f (look for filter, core.worktree, include, fsmonitor, alias); clean --force discards the lane's work"
}
LANE_AT_CFG=0
lane_at() { # lane sha: the lane branch and its worktree HEAD are both exactly sha; LANE_AT_CFG=1 when it failed because the lane's git state is untrusted
  local t h
  LANE_AT_CFG=0
  lane_gitdir "$1" >/dev/null 2>&1 || { LANE_AT_CFG=1; return 1; }
  lane_sync "$1" || return 1
  t=$(g rev-parse --verify -q "refs/heads/factory/$(state_get run)/$1^{commit}") || return 1
  h=$(lg "$1" rev-parse --verify -q 'HEAD^{commit}') || return 1
  [ "$t" = "$2" ] && [ "$h" = "$2" ]
}
gate_tier() { # base sha -> GATE_TIER, GATE_REVIEW, GATE_T3WHY (the paths that made it T3); anything unreadable is T3
  local out t r
  GATE_TIER=T3; GATE_REVIEW=human; GATE_T3WHY=""
  if [ ! -f "$GSNAP/scripts/risk-tier.sh" ]; then GATE_REVIEW="human (scripts/risk-tier.sh not committed at HEAD, so T3)"; return 0; fi
  out=$(cd "$TOP" && hard_env bash "$GSNAP/scripts/risk-tier.sh" --base "$1" --head "$2" --explain < /dev/null 2>/dev/null)
  t=$(printf '%s\n' "$out" | sed -n 's/^TIER=\(T[0-3]\)$/\1/p' | head -n 1)
  GATE_T3WHY=$(printf '%s\n' "$out" | sed -n 's/^FILE=T3 //p' | head -n 3 | tr '\n' ';' | sed 's/;$//')
  r=$(printf '%s\n' "$out" | sed -n 's/^REVIEW=\([a-z-]*\)$/\1/p' | head -n 1)
  [ -z "$t" ] || { GATE_TIER=$t; GATE_REVIEW=${r:-unknown}; }
}
gate_check_desc() {
  case $GATE_CHECK in
    pass) echo "pass$([ -z "${GATE_WARN:-}" ] || echo ' WITH PRE-EXISTING FAILURES (see below)') (scripts/factory-check.sh --require-checks)" ;;
    fail) echo "FAILED (scripts/factory-check.sh --require-checks)" ;;
    moved) echo "NOT TRUSTED (the lane branch or worktree moved while it was gated)" ;;
    cfg) echo "NOT TRUSTED (lane config changed while it was gated)" ;;
    notree) echo "NOT RUN (could not create the gate worktree; see the log)" ;;
    skipped) echo "SKIPPED (--no-checks)" ;;
    missing) echo "NOT RUN (scripts/factory-check.sh not committed at the main checkout's HEAD)" ;;
    *) echo "$GATE_CHECK" ;;
  esac
}
# Pins every selected lane: TIPS[i] is its branch tip, read once; everything after uses the sha.
# LBASES[i] is the lane's own base: its merge-base with the target tip, at or after the recorded base.
# TIERS[i] is the tier of the lane's OWN diff: from the commit the lane was branched from (the run's base) to its tip, so a
# guard-path change already on the feature branch does not make every lane T3. A lane that really touches a guard path is still T3.
TIPS=(); TIERS=(); REVIEWS=(); LBASES=(); T3WHY=()
pin_and_tier() { # target-tip
  local i lane why
  local rb tb
  TIPS=(); TIERS=(); REVIEWS=(); LBASES=(); T3WHY=()
  rb=$(state_get base)
  for i in "${!SEL[@]}"; do
    lane=${SEL[$i]}
    TIPS[$i]=$(g rev-parse --verify "refs/heads/factory/$(state_get run)/$lane^{commit}") || die "cannot read lane $lane's branch"
    if ! lane_at "$lane" "${TIPS[$i]}"; then
      [ "$LANE_AT_CFG" -eq 0 ] || die "lane $lane: $(cfg_hint "$lane")"
      die "lane $lane's worktree HEAD is not its branch tip; commit in the lane, then retry"
    fi
    LBASES[$i]=$(lane_base "${TIPS[$i]}" "$1" 2>"$TMPF") || { why=$(cat "$TMPF"); die "refusing to gate lane $lane: $why"; }
  done
  # every tier before any lane's checks run, so no lane's tests can influence another lane's tier
  for i in "${!SEL[@]}"; do
    tb=$1
    # the lane's own start base, when it is an ancestor of the tip (else fall back to the target tip, as before)
    if [ -n "$rb" ] && g cat-file -e "$rb^{commit}" 2>/dev/null && [ "$rb" != "${TIPS[$i]}" ] && is_ancestor "$rb" "${TIPS[$i]}"; then tb=$rb; fi
    gate_tier "$tb" "${TIPS[$i]}"; TIERS[$i]=$GATE_TIER; REVIEWS[$i]=$GATE_REVIEW; T3WHY[$i]=$GATE_T3WHY
    # also from the lane's base against the target (LBASES..tip): a revert of a human-reviewed guard change is T3 even though
    # the run's base..tip diff is empty; the higher tier wins and its reason is kept
    if [ "${LBASES[$i]}" != "$tb" ]; then
      gate_tier "${LBASES[$i]}" "${TIPS[$i]}"
      if [ "${GATE_TIER#T}" -gt "${TIERS[$i]#T}" ]; then TIERS[$i]=$GATE_TIER; REVIEWS[$i]=$GATE_REVIEW; T3WHY[$i]=$GATE_T3WHY
      elif [ "$GATE_TIER" = T3 ] && [ "${TIERS[$i]}" = T3 ] && [ -z "${T3WHY[$i]}" ]; then T3WHY[$i]=$GATE_T3WHY; fi   # both T3: keep a non-empty reason
    fi
  done
}
nochecks_warning() {
  {
    echo "factory-lanes: WARNING --no-checks: scripts/factory-check.sh is NOT run on any lane."
    echo "factory-lanes: WARNING tests, lint and build of these lanes are UNVERIFIED; run the full suite yourself."
  } >&2
}
is_default_branch() {
  local d
  case $1 in main|master) return 0 ;; esac
  d=$(g symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || d=""
  [ -n "$d" ] && [ "$1" = "${d#origin/}" ]
}
default_branch_ref() { # prints refs/heads/<default> when one exists locally
  local d b
  d=$(g symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || d=""
  for b in "${d#origin/}" main master; do
    [ -n "$b" ] || continue
    if g show-ref --verify --quiet "refs/heads/$b"; then printf 'refs/heads/%s' "$b"; return 0; fi
  done
  return 1
}

cmd_merge() {
  local into=0 finish=0 dref dbr a args=() accept=() ready=() readysha=() run lane br chk mo files base cur target tref ttip plan refused="" hit i sha itip ex now
  NOCHECKS=0
  while [ $# -gt 0 ]; do
    case $1 in
      --no-checks) NOCHECKS=1; shift ;;
      --into-default) into=1; shift ;;
      --finish) finish=1; shift ;;
      --accept-t3) [ $# -ge 2 ] || die "--accept-t3 needs a lane name"; accept+=("$2"); shift 2 ;;
      --setup) [ $# -ge 2 ] || die "--setup needs a value"; plain_cmd --setup "$2"; GATE_SETUPS+=("$2"); shift 2 ;;
      --no-derive) NODERIVE=1; shift ;;
      --allow-manifest-setup) ALLOW_MANIFEST_SETUP=1; shift ;;
      -*) die "usage: merge [--no-checks] [--no-derive] [--allow-manifest-setup] [--accept-t3 LANE]... [--setup 'CMD']... [--into-default] [--finish] [MANIFEST] [LANE...]" ;;
      *) args+=("$1"); shift ;;
    esac
  done
  [ "$finish" -eq 0 ] || [ "$into" -eq 0 ] || die "--finish cannot be combined with --into-default (it fast-forwards the default branch to the integration branch)"
  need_main_worktree; load_order
  take_run_lock merge
  state_verify merge
  cfg_verify merge
  for a in ${accept[@]+"${accept[@]}"}; do select_lanes "$a"; done
  # an optional manifest file (like plan/start: `merge ../x.lanes`) may stand among the lane names; it is only checked, never re-read
  local largs=() mf="" l ishit mname
  for a in ${args[@]+"${args[@]}"}; do
    ishit=0; for l in "${LANES[@]}"; do [ "$l" = "$a" ] && ishit=1; done
    if [ "$ishit" -eq 0 ] && [ -f "$a" ]; then
      [ -z "$mf" ] || die "usage: merge [OPTIONS] [MANIFEST] [LANE...]   (one manifest at most; lanes: ${LANES[*]})"
      mf=$a
    elif [ "$ishit" -eq 0 ]; then
      die "unknown lane or manifest '$a' (lanes: ${LANES[*]})"$'\n'"usage: merge [OPTIONS] [MANIFEST] [LANE...]"
    else largs+=("$a"); fi
  done
  if [ -n "$mf" ]; then
    # the file must be THE manifest this run was started from (its recorded physical path); a run recorded without one
    # (an older start) falls back to the derived plan name. Anything else is an error, never a silent merge of every lane.
    local rec mnow; rec=$(state_get manifest); mnow=$(man_phys "$mf")
    if [ -n "$rec" ]; then
      [ "$mnow" = "$rec" ] || die "manifest $mf is not the manifest this run was started from ($rec); merging nothing. Name the lanes to merge instead, or pass the original manifest"
    else
      ARG_NAME=""; mname=$(plan_name "$mf") || exit 1
      [ "$mname" = "$(state_get plan)" ] || die "manifest $mf (plan '$mname') does not match this run's plan '$(state_get plan)'; merging nothing. Name the lanes to merge instead, or pass the original manifest"
    fi
    RUN=${RUN:-$(state_get run)}
  fi
  select_lanes ${largs[@]+"${largs[@]}"}
  sync_lanes lenient
  run=$(state_get run); base=$(state_get base)
  cur=$(g symbolic-ref -q --short HEAD) || die "main checkout HEAD is detached; check out a branch first"
  plan=$(state_get plan); [ -n "$plan" ] || plan="run-$run"
  if [ "$into" -eq 1 ]; then target=$cur; else target="lanes/$plan"; fi
  tref=HEAD
  if [ "$target" != "$cur" ] && ex=$(g rev-parse --verify -q "refs/heads/$target^{commit}"); then
    # reuse lanes/<plan> only when it is this run's: still at the base, or at a merge this run recorded
    # (itip comes from the private copy of the run state, never from the shared .git)
    itip=$(state_get itip)
    if [ "$ex" != "$base" ] && { [ -z "$itip" ] || [ "$ex" != "$itip" ]; }; then
      die "branch $target exists but is not this run's integration branch (its tip is neither the run's base nor a merge this run made); delete it (git branch -D $target) or start the run with --name NAME"
    fi
    tref="refs/heads/$target"
  fi
  ttip=$(g rev-parse --verify "$tref^{commit}") || die "cannot read $tref"
  if ! chk=$(check_lanes "$ttip" "${SEL[@]}" 2>&1); then
    printf '%s\n' "$chk" >&2
    die "refusing to merge: check failed (see above)"
  fi
  migration_warning "${LANES[@]}"
  for lane in "${SEL[@]}"; do
    if lane_dirty "$lane"; then die "refusing to merge: lane $lane has uncommitted or untracked changes; commit them in the lane first"; fi
  done
  [ "$NOCHECKS" -eq 0 ] || nochecks_warning
  GATE_WHAT=merge
  if [ "$NOCHECKS" -eq 1 ]; then gate_prepare nologs; else gate_prepare; fi
  pin_and_tier "$ttip"
  # ownership again on the pinned tips (the early check above gives the readable errors), so a lane that moved in between cannot slip past
  CL_TIPS=("${TIPS[@]}")
  if ! chk=$(check_lanes "$ttip" "${SEL[@]}" 2>&1); then
    printf '%s\n' "$chk" >&2
    die "refusing to merge: check failed on the pinned tips (see above)"
  fi
  gate_derive_setup
  gate_manifest_guard
  # Then the checks, lane by lane, each in a fresh tree of its pinned commit; the main checkout moves only if one passes.
  for i in "${!SEL[@]}"; do
    lane=${SEL[$i]}; sha=${TIPS[$i]}
    if is_ancestor "$sha" "$tref"; then
      echo "skip $lane (nothing to merge)"; continue
    fi
    gate_checks "$lane" "${LBASES[$i]}" "$sha"
    GATE_TIER=${TIERS[$i]}; GATE_REVIEW=${REVIEWS[$i]}
    echo "lane $lane: checks $(gate_check_desc), tier $GATE_TIER (review: $GATE_REVIEW)"
    [ "$GATE_CHECK" != pass ] || [ -z "$GATE_REPORT" ] || printf '%s\n' "$GATE_REPORT"
    case $GATE_CHECK in
      fail)
        echo "refuse $lane: checks failed in a fresh tree of ${sha:0:12} (full log: $GATE_LOG):"
        [ -z "$GATE_REPORT" ] || printf '%s\n' "$GATE_REPORT"
        tail -n 15 "$GATE_LOG" | clean_text | sed 's/^/  | /'
        refused="$refused $lane"; continue ;;
      notree)
        echo "refuse $lane: could not create a gate worktree for ${sha:0:12} (log: $GATE_LOG)"
        refused="$refused $lane"; continue ;;
      cfg)
        echo "refuse $lane: $(cfg_hint "$lane")"
        refused="$refused $lane"; continue ;;
      moved)
        echo "refuse $lane: its branch or worktree moved away from ${sha:0:12} while it was gated; merge again to gate the new commits"
        refused="$refused $lane"; continue ;;
      missing)
        echo "refuse $lane: scripts/factory-check.sh is not committed in the main checkout; install the kit, or pass --no-checks"
        refused="$refused $lane"; continue ;;
    esac
    if [ "$GATE_TIER" = T3 ]; then
      hit=0; for a in ${accept[@]+"${accept[@]}"}; do [ "$a" = "$lane" ] && hit=1; done
      if [ "$hit" -eq 0 ]; then
        echo "refuse $lane: tier T3 needs a human review; once a human has reviewed it, merge with --accept-t3 $lane"
        [ -z "${T3WHY[$i]}" ] || echo "  T3 because of: ${T3WHY[$i]} (a guard-path change must land on the default branch first, in its own reviewed PR)"
        refused="$refused $lane"; continue
      fi
      echo "accept $lane: T3 accepted with --accept-t3"
    fi
    ready+=("$lane"); readysha+=("$sha")
  done
  gate_verify_after merge
  if [ "${#ready[@]}" -gt 0 ]; then
    if [ "$into" -eq 1 ]; then
      if is_default_branch "$cur"; then echo "merging into the default branch $cur (--into-default)"; else echo "merging into the current branch $cur (--into-default)"; fi
    elif [ "$cur" != "$target" ]; then
      if [ "$tref" != HEAD ]; then
        g checkout -q "$target" || die "cannot check out $target"
        echo "switched the main checkout from $cur to the existing integration branch $target"
      else
        g checkout -q --no-track -b "$target" || die "cannot create $target"
        echo "created integration branch $target from $cur and checked it out (pass --into-default to merge into $cur instead)"
      fi
      now=$(g rev-parse --verify 'HEAD^{commit}')
      state_put "$run" "$base" "$now"
      [ "$into" -eq 1 ] || state_set itip "$now"
      state_set origbranch "$cur"
    fi
  fi
  CHECKOUT_NOTE=""
  if [ "$into" -eq 0 ] && [ "$(g symbolic-ref -q --short HEAD 2>/dev/null)" = "$target" ]; then
    a=$(state_get origbranch); [ -n "$a" ] || a=$cur
    [ "$a" = "$target" ] || CHECKOUT_NOTE="now on $target (the main checkout was on $a); run git checkout $a when you are done with this run (after clean). It stays checked out until then because this run's later merge, check and clean compare against the integration tip"
  fi
  for i in ${ready[@]+"${!ready[@]}"}; do
    lane=${ready[$i]}; sha=${readysha[$i]}; br="factory/$run/$lane"
    # the commit that was gated is the commit that is merged, and only while the branch still names it
    if ! lane_at "$lane" "$sha"; then
      [ "$LANE_AT_CFG" -eq 0 ] || { echo "refuse $lane: $(cfg_hint "$lane")"; refused="$refused $lane"; continue; }
      echo "refuse $lane: branch $br moved after it was gated (gated ${sha:0:12}); merge again to gate the new commits"
      refused="$refused $lane"; continue
    fi
    if mo=$(g -c commit.gpgSign=false merge --no-ff -q -m "Merge lane $lane ($br at ${sha:0:12})" "$sha" 2>&1); then
      echo "merged $lane into $target"
      now=$(g rev-parse --verify 'HEAD^{commit}')
      state_put "$run" "$base" "$now"
      [ "$into" -eq 1 ] || state_set itip "$now"
      lane_at "$lane" "$sha" || echo "WARN lane $lane moved during the merge; only the gated commit ${sha:0:12} was merged"
    else
      files=$(g diff --name-only --diff-filter=U 2>/dev/null | tr '\n' ' ')
      g merge --abort >/dev/null 2>&1
      [ -z "$CHECKOUT_NOTE" ] || echo "$CHECKOUT_NOTE" >&2
      die "conflict merging lane $lane (${files:-see git output}); merge aborted, earlier lanes stay merged. Resolve by hand, then re-run merge. git said: $mo"
    fi
  done
  [ "$NOCHECKS" -eq 1 ] || echo "gate logs: $GLOGS"
  if [ -n "$refused" ]; then
    echo "merge incomplete on $target; refused:$refused (fix, or rerun/drop those lanes, then merge again)"
    [ -z "$CHECKOUT_NOTE" ] || echo "$CHECKOUT_NOTE"
    exit 1
  fi
  echo "merge OK on $target"
  if [ "$into" -eq 0 ]; then
    dref=$(default_branch_ref) || dref=""; dbr=${dref#refs/heads/}
    if [ "$finish" -eq 1 ]; then
      [ -n "$dbr" ] || die "--finish: cannot find the default branch (no local main, master or origin/HEAD branch); $target is kept"
      ob=$(state_get origbranch); [ -n "$ob" ] || ob=$cur
      [ "$ob" = "$dbr" ] || die "--finish: this run started on branch '${ob:-?}', not the default branch $dbr; refusing to fast-forward $dbr. $target is kept; open a PR from it or merge it by hand"
      g merge-base --is-ancestor "$dref" "$target" || die "--finish: $dbr is not an ancestor of $target (the default branch moved); not fast-forwarding. $target is kept; rebase or merge $dbr into it, then run: git checkout $dbr && git merge --ff-only $target && bash scripts/factory-lanes.sh clean"
      g checkout -q "$dbr" || die "--finish: cannot check out $dbr; $target is kept"
      g merge --ff-only -q "$target" || die "--finish: fast-forward of $dbr to $target failed; $target is kept"
      echo "finished: fast-forwarded $dbr to $target (nothing was pushed)"
      # release the run lock so clean can take it; clean then removes the lanes and the run state
      [ -z "$RUNLOCK" ] || { rm -f "$RUNLOCK/pid"; rmdir "$RUNLOCK" 2>/dev/null; RUNLOCK=""; }
      cmd_clean
      return 0
    fi
    echo "next: run the full suite and an independent review on $target, then open a PR from it (nothing was pushed). To finish locally instead, run exactly:"
    echo "  git checkout ${dbr:-<default-branch>}"
    echo "  git merge --ff-only $target"
    echo "  bash scripts/factory-lanes.sh clean"
    echo "(or pass --finish to merge to do these three steps; it fast-forwards only when ${dbr:-the default branch} is an ancestor of $target)"
  fi
  [ -z "$CHECKOUT_NOTE" ] || echo "$CHECKOUT_NOTE"
}

# ---- drop / publish ---------------------------------------------------------
cmd_drop() {
  local yes=0 force=0 lane="" run br wt tip l ord arc
  while [ $# -gt 0 ]; do
    case $1 in
      --yes) yes=1; shift ;;
      --force) force=1; shift ;;
      -*) die "usage: drop LANE --yes [--force]" ;;
      *) [ -z "$lane" ] || die "usage: drop LANE --yes (one lane at a time)"; lane=$1; shift ;;
    esac
  done
  [ -n "$lane" ] || die "usage: drop LANE --yes"
  need_main_worktree; load_order; select_lanes "$lane"
  take_run_lock "drop a lane"
  run=$(state_get run); br="factory/$run/$lane"; wt="$LDIR/$lane"
  if [ "$yes" -eq 0 ]; then
    lane_sync "$lane" || echo "note: cannot read the lane's clone; the preview below may be stale" >&2
    echo "drop $lane would remove $wt and delete branch $br; commits not merged into HEAD are lost (a clone's branches, stash and HEAD are archived under refs/factory-archive/ first)"
    tip=$(g rev-parse --verify -q "refs/heads/$br^{commit}") && ! is_ancestor "$tip" HEAD && echo "branch $br has commits not merged into HEAD"
    die "pass --yes to drop lane $lane"
  fi
  if iso_clone && [ -e "$wt" ]; then
    lane_sync "$lane" || true
    lane_archive "$lane"; arc=$?
    [ "$arc" -eq 0 ] || { [ "$arc" -eq 2 ] && [ "$force" -eq 1 ]; } || die "cannot archive all of the clone's refs (a skipped branch counts), so nothing was dropped; clean --force discards the clone, or drop --yes --force the lane"
    echo "archived the clone's branches, stash and HEAD under refs/factory-archive/$run/$lane/"
  fi
  if [ -d "$wt" ] && [ "$force" -eq 0 ] && lane_populated_gitlink "$lane"; then
    die "lane $lane has a populated submodule or nested repository ($LANE_GITLINK) whose work status cannot see; nothing was dropped. Add --force to discard it"
  fi
  if [ -d "$wt" ]; then lane_rm "$lane" force || die "cannot remove $wt"; fi
  if g show-ref --verify --quiet "refs/heads/$br"; then g branch -q -D "$br" || die "cannot delete $br"; fi
  # listed one by one: globbing is off script-wide (set -f)
  rm -f "${SD:?}/$lane.owned" "${SD:?}/$lane.task.md" "${SD:?}/logs/$lane.setup.log" "${SD:?}/logs/$lane.run.log" "${SD:?}/logs/$lane.check.log"
  rm -f "${PS:?}/$lane.owned"
  for l in "${LANES[@]}"; do [ "$l" = "$lane" ] || printf '%s\n' "$l"; done | ps_write order
  echo "dropped $lane"
  if [ ! -s "$PS/order" ]; then state_remove; g worktree prune; echo "no lanes left; run state removed"; fi
}

lane_title() { # first non-blank line of the lane's task, without leading #, control characters or trailing space
  local t
  t=$(grep -m 1 '[^[:space:]]' "$SD/$1.task.md" 2>/dev/null | tr -d '\000-\037\177' | sed 's/^[[:space:]#]*//; s/[[:space:]]*$//')
  if [ "${#t}" -gt 200 ]; then
    t=$(printf '%s' "$t" | cut -c1-200)
    if command -v iconv >/dev/null 2>&1; then t=$(printf '%s' "$t" | iconv -c -f UTF-8 -t UTF-8 2>/dev/null); fi
  fi
  [ -n "$t" ] || t="Lane $1"
  printf '%s' "$t"
}

# GHHOST and GHREPO (OWNER/REPO) from origin's configured URL; returns 1 when it is not a host/owner/repo URL.
GHHOST=""; GHREPO=""
origin_repo() {
  local u h p o r
  GHHOST=""; GHREPO=""
  u=$(g config --get remote.origin.url) || return 1
  case $u in
    https://*|http://*|ssh://*|git+ssh://*) u=${u#*://}; h=${u%%/*}; p=${u#*/}; h=${h##*@}; h=${h%%:*} ;;
    *://*) return 1 ;;
    *:*) h=${u%%:*}; p=${u#*:}; h=${h##*@}; case $h in */*) return 1 ;; esac ;;
    *) return 1 ;;
  esac
  p=${p%/}; p=${p%.git}
  o=${p%%/*}; r=${p#*/}
  case $h in ''|-*|*[!A-Za-z0-9.-]*) return 1 ;; esac
  case $o in ''|-*|*[!A-Za-z0-9-]*) return 1 ;; esac
  case $r in ''|-*|.|..|*[!A-Za-z0-9._-]*) return 1 ;; esac
  GHHOST=$h; GHREPO="$o/$r"
}

cmd_publish() {
  local dry=0 basebr="" args=() run base plan ptip lane br chk body title out ghok=0 failed=0 i sha hostarg=() checks=() logs=() reports=() warns=()
  NOCHECKS=0
  while [ $# -gt 0 ]; do
    case $1 in
      --dry-run) dry=1; shift ;;
      --no-checks) NOCHECKS=1; shift ;;
      --base) [ $# -ge 2 ] || die "--base needs a branch"; basebr=$2; shift 2 ;;
      --setup) [ $# -ge 2 ] || die "--setup needs a value"; plain_cmd --setup "$2"; GATE_SETUPS+=("$2"); shift 2 ;;
      --no-derive) NODERIVE=1; shift ;;
      --allow-manifest-setup) ALLOW_MANIFEST_SETUP=1; shift ;;
      -*) die "usage: publish [--dry-run] [--no-checks] [--no-derive] [--allow-manifest-setup] [--setup 'CMD']... [--base BRANCH] [LANE...]" ;;
      *) args+=("$1"); shift ;;
    esac
  done
  need_main_worktree; load_order
  take_run_lock publish
  state_verify publish
  g remote get-url origin >/dev/null 2>&1 || die "no git remote named origin; add one first"
  cfg_verify publish
  select_lanes ${args[@]+"${args[@]}"}
  sync_lanes lenient
  run=$(state_get run); base=$(state_get base); plan=$(state_get plan)
  [ -n "$basebr" ] || basebr=$(state_get branch)
  [ -n "$basebr" ] || die "the run started on a detached HEAD; pass --base BRANCH (the branch the PRs target)"
  case $basebr in -*) die "invalid --base '$basebr'" ;; esac
  g check-ref-format --branch "$basebr" >/dev/null 2>&1 || die "invalid --base '$basebr'"
  # the PRs land on $basebr: lanes are gated against its local tip, else origin's, else HEAD
  ptip=$(g rev-parse --verify -q "refs/heads/$basebr^{commit}") || ptip=$(g rev-parse --verify -q "refs/remotes/origin/$basebr^{commit}") \
    || ptip=$(g rev-parse --verify 'HEAD^{commit}') || die "cannot read a tip for $basebr"
  if ! chk=$(check_lanes "$ptip" "${SEL[@]}" 2>&1); then
    printf '%s\n' "$chk" >&2
    die "refusing to publish: check failed (see above)"
  fi
  for lane in "${SEL[@]}"; do
    if lane_dirty "$lane"; then die "refusing to publish: lane $lane has uncommitted or untracked changes; commit them in the lane first"; fi
  done
  [ "$NOCHECKS" -eq 0 ] || nochecks_warning
  if command -v gh >/dev/null 2>&1 && (cd "$TOP" && gh auth status) >/dev/null 2>&1; then ghok=1; fi
  if [ "$ghok" -eq 1 ]; then
    if origin_repo; then
      [ "$GHHOST" = github.com ] || hostarg=(--hostname "$GHHOST")
    else
      echo "origin's URL is not a HOST/OWNER/REPO URL, so no PR can be opened for it: push only"; ghok=0
    fi
  fi
  [ "$dry" -eq 0 ] || echo "dry run: nothing is pushed or opened, and checks are not run"
  GATE_WHAT=publish
  if [ "$dry" -eq 1 ] || [ "$NOCHECKS" -eq 1 ]; then gate_prepare nologs; else gate_prepare; fi
  pin_and_tier "$ptip"
  CL_TIPS=("${TIPS[@]}")   # ownership again on the pinned tips
  if ! chk=$(check_lanes "$ptip" "${SEL[@]}" 2>&1); then
    printf '%s\n' "$chk" >&2
    die "refusing to publish: check failed on the pinned tips (see above)"
  fi
  gate_derive_setup
  gate_manifest_guard
  # checks for every lane, then one verification of the main checkout, then push the gated commits
  for i in "${!SEL[@]}"; do
    checks[$i]=""; logs[$i]=""; warns[$i]=""; reports[$i]=""
    [ "${TIPS[$i]}" != "$base" ] || continue
    ! is_ancestor "${TIPS[$i]}" "$ptip" || continue   # already contained in the target: nothing to publish
    GATE_WARN=""; GATE_REPORT=""
    if [ "$dry" -eq 1 ]; then GATE_CHECK="not run (dry run)"; else gate_checks "${SEL[$i]}" "${LBASES[$i]}" "${TIPS[$i]}" || true; fi
    checks[$i]=$GATE_CHECK; logs[$i]=$GATE_LOG; reports[$i]=$GATE_REPORT; warns[$i]=${GATE_WARN:-}
  done
  if [ "$dry" -eq 0 ]; then gate_verify_after publish; fi
  for i in "${!SEL[@]}"; do
    lane=${SEL[$i]}; sha=${TIPS[$i]}; br="factory/$run/$lane"
    if [ "$sha" = "$base" ]; then echo "skip $lane (no commits beyond the base)"; continue; fi
    if is_ancestor "$sha" "$ptip"; then echo "skip $lane (already contained in $basebr)"; continue; fi
    GATE_CHECK=${checks[$i]}; GATE_WARN=${warns[$i]}; GATE_TIER=${TIERS[$i]}; GATE_REVIEW=${REVIEWS[$i]}
    title=$(lane_title "$lane")
    body="Lane \`$lane\` of factory-lanes run $run (plan \`${plan:-?}\`), opened as a draft by scripts/factory-lanes.sh publish.

- Checks: $(gate_check_desc)
- Risk tier: $GATE_TIER (review: $GATE_REVIEW)
- Commit: ${sha:0:12}
- Base: \`$basebr\` at ${base:0:12}

Review before merging. A T3 lane needs a human reviewer."
    [ -z "${reports[$i]}" ] || [ "$GATE_CHECK" != pass ] || body="$body"$'\n\n'"Pre-existing check failures (informational, taken from the check log; the check itself decides the merge):"$'\n'"${reports[$i]}"
    echo "lane $lane: checks $(gate_check_desc), tier $GATE_TIER (review: $GATE_REVIEW)"
    [ "$GATE_TIER" != T3 ] || [ -z "${T3WHY[$i]}" ] || echo "  T3 because of: ${T3WHY[$i]} (a guard-path change must land on the default branch first)"
    [ -z "${logs[$i]}" ] || [ "$GATE_CHECK" = pass ] || echo "  check log: ${logs[$i]}"
    [ -z "${reports[$i]}" ] || printf '%s\n' "${reports[$i]}"
    if [ "$dry" -eq 1 ]; then
      echo "  would push: git push origin ${sha:0:12}:refs/heads/$br (and set its upstream)"
      if [ "$ghok" -eq 1 ]; then echo "  would open a draft PR $br -> $basebr on $GHREPO titled: $title"
      else echo "  gh is not installed or not signed in: would push only"; fi
      continue
    fi
    if [ "$GATE_CHECK" = cfg ]; then
      echo "  not pushed: $(cfg_hint "$lane")"; failed=1; continue
    fi
    if [ "$GATE_CHECK" = moved ]; then
      echo "  not pushed: $br moved while it was gated; publish again to gate the new commits"; failed=1; continue
    fi
    if ! lane_at "$lane" "$sha"; then
      [ "$LANE_AT_CFG" -eq 0 ] || { echo "  not pushed: $(cfg_hint "$lane")"; failed=1; continue; }
      echo "  not pushed: $br moved after it was gated (gated ${sha:0:12}); publish again to gate the new commits"; failed=1; continue
    fi
    # push the gated commit itself, never whatever the branch names by then
    if out=$(g push origin "$sha:refs/heads/$br" < /dev/null 2>&1); then
      echo "  pushed $br (${sha:0:12}) to origin"
      g config "branch.$br.remote" origin && g config "branch.$br.merge" "refs/heads/$br" && cfg_record || echo "  could not set the upstream of $br"
    else
      echo "  push failed for $br (never forced):"; printf '%s\n' "$out" | sed 's/^/  | /'; failed=1; continue
    fi
    if [ "$ghok" -eq 0 ]; then echo "  gh is not installed or not signed in: open a draft PR for $br by hand"; continue; fi
    # -f sends title and body as plain strings (never read as @file); only draft is typed.
    # The repository is origin's, named explicitly, so gh never guesses it from other remotes.
    if out=$(cd "$TOP" && gh api ${hostarg[@]+"${hostarg[@]}"} "repos/$GHREPO/pulls" -X POST -F draft=true -f "title=$title" -f "head=$br" -f "base=$basebr" -f "body=$body" --jq .html_url < /dev/null 2>&1); then
      echo "  opened draft PR: $out"
    else
      echo "  gh could not open the PR for $br:"; printf '%s\n' "$out" | sed 's/^/  | /'; failed=1
    fi
  done
  [ "$failed" -eq 0 ] || exit 1
  [ "$dry" -eq 1 ] || echo "publish OK"
}

cmd_clean() {
  local force=0 run lane br left=0 wt wthead tip unmerged um archived=0 arc
  case ${1-} in --force) force=1; shift ;; esac
  [ $# -eq 0 ] || die "usage: clean [--force]"
  need_main_worktree; load_order gitcopy
  take_run_lock clean
  run=$(state_get run)
  for lane in "${LANES[@]}"; do
    br="factory/$run/$lane"; wt="$LDIR/$lane"; unmerged=""
    lane_sync "$lane" || true   # best effort: a broken clone keeps its last synced tip
    if iso_clone && [ -e "$wt" ]; then
      # every branch, the stash and HEAD of the clone are kept in the main repo before the clone can be removed
      lane_archive "$lane"; arc=$?
      if [ "$arc" -eq 0 ] || [ "$arc" -eq 2 ]; then
        archived=1
        um=$(archive_unmerged "$lane" | tr '\n' ' ')
        [ -z "$um" ] || unmerged="clone ref(s) not merged into HEAD: ${um% }"
        # a skipped branch was never archived: its commits exist only in the clone, so it counts as unmerged work
        [ "$arc" -eq 0 ] || { unmerged="${unmerged:+$unmerged; }branch(es) skipped by the archive (see WARN above), their commits are only in the clone"
          [ "$force" -eq 0 ] || echo "WARNING lane $lane: removing a clone with branches that could not be archived" >&2; }
      else
        unmerged="the clone's refs could not be archived (see above)"
        [ "$force" -eq 0 ] || echo "WARNING lane $lane: removing a clone whose refs could not be archived" >&2
      fi
    fi
    if g show-ref --verify --quiet "refs/heads/$br"; then
      tip=$(g rev-parse --verify "refs/heads/$br^{commit}") || die "cannot read $br"
      is_ancestor "$tip" HEAD || unmerged="${unmerged:+$unmerged; }branch $br is not merged"
    fi
    if [ -d "$wt" ] && ! iso_clone; then
      # A detached or switched lane HEAD can hold commits the branch does not; keep those too.
      if wthead=$(lg "$lane" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null); then
        if [ -n "$wthead" ] && { ! g cat-file -e "$wthead^{commit}" 2>/dev/null || ! is_ancestor "$wthead" HEAD; }; then unmerged="${unmerged:+$unmerged; }worktree HEAD $wthead is not merged"; fi
      else
        unmerged="${unmerged:+$unmerged; }the lane's git state could not be read, so its HEAD is unknown"
      fi
    fi
    if [ -n "$unmerged" ] && [ "$force" -eq 0 ]; then
      echo "keep $lane: $unmerged (use --force to discard)" >&2; left=1; continue
    fi
    if [ -d "$wt" ]; then
      if [ "$force" -eq 1 ]; then lane_rm "$lane" force || { left=1; continue; }
      else lane_rm "$lane" || { echo "keep $lane: worktree has changes" >&2; left=1; continue; }; fi
    fi
    if g show-ref --verify --quiet "refs/heads/$br"; then
      if [ "$force" -eq 1 ]; then g branch -q -D "$br" || { left=1; continue; }
      else g branch -q -d "$br" || { echo "keep $lane: git refused to delete $br" >&2; left=1; continue; }; fi
    fi
    rm -f "${SD:?}/$lane.owned" "${SD:?}/$lane.task.md" "${PS:?}/$lane.owned"; echo "cleaned $lane"
  done
  [ "$archived" -eq 0 ] || echo "the clones' branches, stashes and HEADs are kept in this repo under refs/factory-archive/$run/ (delete them with git update-ref -d when you no longer need them)"
  if [ "$left" -eq 0 ]; then
    state_remove; g worktree prune; echo "clean OK"
  else exit 1; fi
}

# ---- run: one factory-run.sh per lane, in parallel --------------------------
SELFDIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
RUNNER="$SELFDIR/factory-run.sh"   # the working copy; lanes run a private snapshot (snapshot_runner)
RSNAP=""; RUNNER_DESC=""
isint() { case $1 in ''|*[!0-9]*) return 1 ;; esac; [ "$1" -gt 0 ] 2>/dev/null; }
isnum() { case $1 in ''|.|*[!0-9.]*|*.*.*) return 1 ;; esac; awk -v n="$1" 'BEGIN{exit !(n+0>0)}'; }
num_gt() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a+0>b+0)}'; }
sha256() { # stdin -> hex digest; fails when no sha256 tool exists
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1
  else return 1; fi
}
runner_const() { # the runner's own defaults and hard maxima, so the two scripts never disagree
  local v
  v=$(grep -oE "(^|[; ])$1=[0-9]+" "$RSNAP" | head -n 1 | sed 's/.*=//')
  isint "$v" || die "cannot read $1 from $RUNNER_DESC"
  printf '%s' "$v"
}
qcmd() { local a o=""; for a in "$@"; do o="$o$(printf '%q' "$a") "; done; printf '%s' "${o% }"; }

# One snapshot of factory-run.sh, taken before any lane starts and run for every lane, so a lane
# cannot change the runner the next lane gets. Source: the main checkout's HEAD. The working copy is
# used only when HEAD has no runner (an uncommitted install); a working copy in the main checkout that
# differs from HEAD is refused.
snapshot_runner() { # dest
  if g -C "$TOP" cat-file -e "HEAD:scripts/factory-run.sh" 2>/dev/null; then
    g -C "$TOP" show "HEAD:scripts/factory-run.sh" > "$1" || die "cannot read HEAD:scripts/factory-run.sh"
    RUNNER_DESC="HEAD:scripts/factory-run.sh"
    if [ -e "$TOP/scripts/factory-run.sh" ] && ! cmp -s "$TOP/scripts/factory-run.sh" "$1"; then
      die "scripts/factory-run.sh in the main checkout differs from HEAD; commit or restore it (run uses the committed copy)"
    fi
  else
    [ -f "$RUNNER" ] || die "runner not found: not committed at HEAD:scripts/factory-run.sh and no $RUNNER"
    cp "$RUNNER" "$1" || die "cannot snapshot $RUNNER"
    RUNNER_DESC="$RUNNER (not committed at HEAD)"
  fi
  [ -s "$1" ] || die "runner snapshot is empty"
}

# mkdir lock in the state dir, held by run, rerun, merge, publish, drop and clean for their whole life
# (released on exit): two concurrent `run`s would launch every lane twice, and merge, publish or clean
# while lanes still change their branches would act on moving state.
take_run_lock() { # [what]
  local lk="$SD/run.lock" p what=${1:-run}
  if ! mkdir "$lk" 2>/dev/null; then
    p=$(cat "$lk/pid" 2>/dev/null)
    case $p in ''|*[!0-9]*) die "refusing to $what: another factory-lanes.sh command (run, merge, publish, drop or clean) holds $lk. If none is running, remove that directory and retry" ;; esac
    kill -0 "$p" 2>/dev/null && die "refusing to $what: another factory-lanes.sh command (pid $p) holds $lk (a run may still be changing the lane branches); wait for it or stop it first"
    rm -f "$lk/pid"; rmdir "$lk" 2>/dev/null
    mkdir "$lk" 2>/dev/null || die "cannot take over the stale run lock $lk; remove it by hand"
    echo "factory-lanes: took over a stale run lock (pid $p is gone)" >&2
  fi
  RUNLOCK=$lk
  printf '%s\n' "$$" > "$lk/pid" || die "cannot write $lk/pid"
}

# Runs as a background job under set -m, so it leads its own process group. Setup first, then
# the runner, both with cwd = the lane worktree and stdin from /dev/null. Writes "phase rc" to
# $RES/<lane>.rc (via rename, so the file is the lane's done marker).
SETUPS=(); RUN_ARGS=(); RES=""; LOGS=""
lane_job() { # lane worktree taskfile
  local lane=$1 wt=$2 task=$3 rc
  set +m
  trap - EXIT   # the parent's EXIT trap removes the private dir; a lane must never run it
  # a caller's GIT_DIR or GIT_WORK_TREE would point every lane at one checkout
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX
  cd "$wt" || { lane_mark "$lane" setup 1; exit 1; }
  local s argv
  lane_cmds "$lane"
  for s in ${LSETUPS[@]+"${LSETUPS[@]}"}; do
    # validated plain command; set -f is on and it holds no tabs or newlines
    # shellcheck disable=SC2206
    argv=($s)
    # env: always an executable from PATH, never a shell function or builtin
    env -- "${argv[@]}" < /dev/null >> "$LOGS/$lane.setup.log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ]; then lane_mark "$lane" setup "$rc"; exit "$rc"; fi
  done
  bash "$RSNAP" "${LARGS[@]}" --task-file "$task" < /dev/null > "$LOGS/$lane.run.log" 2>&1; rc=$?
  lane_mark "$lane" run "$rc"
  exit "$rc"
}
CHECKOUT_NOTE=""; SCOPE_SETUP=0; SCOPE_ALLOW=0; ALLOWS=(); LSETUPS=(); LARGS=()
lane_cmds() { # lane -> LSETUPS and LARGS (runner args) for that lane; derived commands are scoped to the lane's paths
  local c
  LSETUPS=(${SETUPS[@]+"${SETUPS[@]}"})
  if [ "$SCOPE_SETUP" -eq 1 ]; then lane_scope "$1" ${SETUPS[@]+"${SETUPS[@]}"}; LSETUPS=(${SCOPED[@]+"${SCOPED[@]}"}); fi
  LARGS=("${RUN_ARGS[@]}")
  if [ "$SCOPE_ALLOW" -eq 1 ]; then lane_scope "$1" ${ALLOWS[@]+"${ALLOWS[@]}"}; else SCOPED=(${ALLOWS[@]+"${ALLOWS[@]}"}); fi
  for c in ${SCOPED[@]+"${SCOPED[@]}"}; do LARGS+=(--allow-cmd "$c"); done
}
lane_mark() { printf '%s %s\n' "$2" "$3" > "$RES/$1.rc.tmp" && mv -f "$RES/$1.rc.tmp" "$RES/$1.rc"; }

# A lane is finished once its done marker exists or its job leader is gone (bash reaps it).
lane_finished() { [ -e "$RES/$1.rc" ] || ! kill -0 "$2" 2>/dev/null; }
# Reaps lane index $1; a status above 128 (killed by a signal) means interrupted.
reap_lane() {
  local i=$1 st phase="" rc=""
  wait "${PIDS[$i]}" 2>/dev/null; st=$?
  if [ -s "$RES/${LANES[$i]}.rc" ]; then read -r phase rc < "$RES/${LANES[$i]}.rc"; case $rc in ''|*[!0-9]*) ;; *) st=$rc ;; esac; fi
  if [ "$st" -gt 128 ]; then STATE[$i]=interrupted; else STATE[$i]=done; fi
}
group_alive() { kill -0 -- "-$1" 2>/dev/null; }

# Copies lane $1's task into a fresh mode-700 dir just before launch and checks it against the
# sha256 recorded when run started. Returns 1 (lane refused) on any mismatch or error.
stage_task() {
  local i=$1 lane=${LANES[$1]} d h
  d="$PRIV/tasks/$lane"
  priv_mkdir "$d" || { echo "lane $lane: cannot create $d; lane refused" >&2; return 1; }
  cp "$SD/$lane.task.md" "$d/task.md" 2>/dev/null || { echo "lane $lane: cannot copy its task; lane refused" >&2; return 1; }
  h=$(sha256 < "$d/task.md") || h=""
  if [ -z "$h" ] || [ "$h" != "${TASKSHA[$i]}" ]; then
    echo "lane $lane: its task changed after run started (sha256 ${TASKSHA[$i]} -> ${h:-unreadable}); lane refused" >&2
    return 1
  fi
}

# Same rule as factory-run --allow-cmd: one plain command, split on spaces, run as argv (never eval).
plain_cmd() { # option value
  local o=$1 v=$2
  case $v in *[!A-Za-z0-9_./:=@%+\ -]*) die "$o must be one plain command: letters, digits, spaces and _ . / : = @ % + - only (no * ; & | \$ \` < > ( ) quotes, commas or newlines)" ;; esac
  # shellcheck disable=SC2086 # set -f is on (no globbing) and the value holds no tabs or newlines
  set -- $v
  [ $# -gt 0 ] || die "$o is blank"
  case $1 in *=*) die "a $o command cannot start with VAR=value (environment assignments are not supported)" ;; esac
}

plain_ok() { # same character rule as plain_cmd, without dying: 0 when v is one plain command
  case $1 in *[!A-Za-z0-9_./:=@%+\ -]*|''|-*|*=*) return 1 ;; esac
  case $1 in *[![:space:]]*) ;; *) return 1 ;; esac
  case $1 in *=*) return 1 ;; esac
  return 0
}

# ---- derived defaults: setup and allowed commands from the stack at HEAD ------------------------
# Reuses what factory-run.sh and .github/workflows/factory.yml do: `factory-stack.sh --list --no-rust` and
# `factory-allowlist.sh` map checks to exact allowed commands; lockfiles at HEAD map to the workflow's
# frozen installs. The scripts and .factory/stack.conf come from HEAD's blobs (never the working tree),
# run with a minimal environment. Output is data: each line must pass plain_ok, then plain_cmd.
DERIVED_SETUP=(); DERIVED_ALLOW=(); DERIVE_NOTE=""; NODERIVE=0
derive_blob() { # path-at-HEAD mode: 100644/100755 only (no symlink, no submodule)
  local m
  m=$(g ls-tree HEAD -- "$1" 2>/dev/null | cut -d' ' -f1)
  case $m in 100644|100755) return 0 ;; esac
  return 1
}
# Derived setup runs a package manager over the lane's own tree (its manifests, .npmrc, .yarnrc.yml, build backends), so it is
# derived only when no lane in play has changed anything since the base: the branch's tree is the base's tree and, for a lane
# worktree, nothing is modified or untracked. NOBASE_WHY names the first lane that fails this. gate=1 skips the worktree check
# (the gate builds a fresh tree of the commit). SKIPLANE is a lane that is about to be reset to the base (rerun).
NOBASE_WHY=""
lanes_at_base() { # gate|run LANE...
  local mode=$1 base run bt l t; shift
  NOBASE_WHY=""
  base=$(state_get base); run=$(state_get run)
  bt=$(g rev-parse --verify -q "$base^{tree}") || { NOBASE_WHY="the run's base is unreadable"; return 1; }
  for l in "$@"; do
    [ "$l" != "${RERUN_LANE:-}" ] || continue
    lane_sync "$l" || { NOBASE_WHY="lane $l cannot be read"; return 1; }
    t=$(g rev-parse --verify -q "refs/heads/factory/$run/$l^{tree}") && [ "$t" = "$bt" ] || { NOBASE_WHY="lane $l differs from the base"; return 1; }
    if [ "$mode" = run ] && lane_dirty_all "$l"; then NOBASE_WHY="lane $l has uncommitted, untracked or ignored files"; return 1; fi
  done
  return 0
}
# The merge/publish gate builds a fresh tree of each lane's commit. A lane that changed code (the normal case) still gets the derived
# install, because the install commands come from HEAD's lockfiles; only a lane that changed a file the install reads (a manifest,
# lockfile or package-manager config) stops it, and NOBASE_WHY names that lane and file.
INSTALL_FILES='package.json package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml pnpm-workspace.yaml .npmrc .yarnrc .yarnrc.yml .pnpmfile.cjs .pnpmfile.mjs pyproject.toml uv.lock uv.toml setup.py setup.cfg Pipfile Pipfile.lock go.mod go.sum go.work'
lanes_keep_installs() { # judged on the pinned TIPS[i] of SEL[i], never a re-fetched branch tip
  local base l f b hit x i
  NOBASE_WHY=""
  base=$(state_get base)
  g cat-file -e "$base^{commit}" 2>/dev/null || { NOBASE_WHY="the run's base is unreadable"; return 1; }
  for i in "${!SEL[@]}"; do
    l=${SEL[$i]}
    [ -n "${TIPS[$i]-}" ] || { NOBASE_WHY="lane $l has no pinned tip"; return 1; }
    g diff --name-only -z --no-renames "$base" "${TIPS[$i]}" > "$TMPF" 2>/dev/null || { NOBASE_WHY="lane $l's diff cannot be read"; return 1; }
    while IFS= read -r -d '' f; do
      b=$(printf '%s' "${f##*/}" | tr 'A-Z' 'a-z'); hit=0
      case $b in requirements*.txt) hit=1 ;; *) for x in $INSTALL_FILES; do [ "$b" = "$(printf '%s' "$x" | tr 'A-Z' 'a-z')" ] && hit=1; done ;; esac
      case $(printf '%s' "$f" | tr 'A-Z' 'a-z') in .yarn/*|*/.yarn/*) hit=1 ;; esac
      [ "$hit" -eq 0 ] || { NOBASE_WHY="lane $l changed $f"; return 1; }
    done < "$TMPF"
  done
  return 0
}
derive_stack() { # [setup|allow|both]: fills DERIVED_SETUP / DERIVED_ALLOW (cwd must be the main checkout)
  local want=${1:-both} d f list nm dd dirs=. p cmd inst line n=0 skipped=0 tmo=""
  DERIVED_SETUP=(); DERIVED_ALLOW=(); DERIVE_NOTE=""
  d=$(mktemp -d "${TMPDIR:-/tmp}/factory-lanes-derive.XXXXXX") || die "mktemp failed"
  chmod 700 "$d" || die "cannot chmod $d"
  for f in scripts/factory-stack.sh scripts/factory-allowlist.sh .factory/stack.conf; do
    if derive_blob "$f"; then g show "HEAD:$f" > "$d/$(basename "$f")" || { rm -rf "${d:?}"; die "cannot read $f from HEAD"; }; fi
  done
  [ -f "$d/stack.conf" ] || : > "$d/stack.conf"
  if [ ! -f "$d/factory-stack.sh" ]; then
    DERIVE_NOTE="scripts/factory-stack.sh is not committed at HEAD: nothing derived"; rm -rf "${d:?}"; return 0
  fi
  command -v timeout >/dev/null 2>&1 && tmo="timeout 60"
  # shellcheck disable=SC2086
  if ! ( cd "$TOP" && $tmo env -i PATH=/usr/local/bin:/usr/bin:/bin LC_ALL=C bash "$d/factory-stack.sh" --list --no-rust --config "$d/stack.conf" < /dev/null > "$d/list" 2>/dev/null ); then
    DERIVE_NOTE="factory-stack.sh --list failed: nothing derived"; rm -rf "${d:?}"; return 0
  fi
  list="$d/list"
  if [ "$want" != setup ] && [ -f "$d/factory-allowlist.sh" ]; then
    # shellcheck disable=SC2086
    if ( cd "$TOP" && $tmo env -i PATH=/usr/local/bin:/usr/bin:/bin LC_ALL=C bash "$d/factory-allowlist.sh" < "$list" > "$d/allow" 2>/dev/null ); then
      while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        if plain_ok "$line"; then plain_cmd --allow-cmd "$line"; DERIVED_ALLOW+=("$line"); else skipped=$((skipped + 1)); fi
      done < "$d/allow"
    else
      DERIVE_NOTE="factory-allowlist.sh failed: no allow-cmds derived"
    fi
  elif [ "$want" != setup ]; then
    DERIVE_NOTE="scripts/factory-allowlist.sh is not committed at HEAD: no allow-cmds derived"
  fi
  if [ "$want" != allow ]; then
    # lockfile installs for the root and the sub-project dirs the stack list names (as the workflow's setup plan)
    while IFS="$(printf '\t')" read -r _st nm _c || [ -n "${nm:-}" ]; do
      case $nm in *:*) dd=${nm#*:} ;; *) continue ;; esac
      case $dd in ''|-*|/*|*..*|*[!A-Za-z0-9._/-]*) continue ;; esac
      case " $dirs " in *" $dd "*) ;; *) dirs="$dirs $dd" ;; esac
    done < "$list"
    for dd in $dirs; do
      p="$dd/"; [ "$dd" != . ] || p=""
      # inst PREFIX-WORDS... : root form from "$1 ...", sub-project form inserts the directory flag
      if derive_blob "${p}pnpm-lock.yaml"; then
        if [ "$dd" = . ]; then cmd="pnpm install --frozen-lockfile --ignore-scripts --ignore-pnpmfile"; else cmd="pnpm --dir $dd install --frozen-lockfile --ignore-scripts --ignore-pnpmfile"; fi
        DERIVED_SETUP+=("$cmd")
      elif derive_blob "${p}yarn.lock"; then
        if derive_blob "${p}.yarnrc.yml"; then
          if [ "$dd" = . ]; then DERIVED_SETUP+=("env YARN_ENABLE_SCRIPTS=false yarn install --immutable"); else n=$((n + 1)); fi
        elif [ "$dd" = . ]; then DERIVED_SETUP+=("yarn install --frozen-lockfile --ignore-scripts")
        else DERIVED_SETUP+=("yarn --cwd $dd install --frozen-lockfile --ignore-scripts"); fi
      elif derive_blob "${p}package-lock.json" || derive_blob "${p}npm-shrinkwrap.json"; then
        if [ "$dd" = . ]; then cmd="npm ci --ignore-scripts"; else cmd="npm --prefix $dd ci --ignore-scripts"; fi
        DERIVED_SETUP+=("$cmd")
      fi
      if derive_blob "${p}uv.lock"; then
        if [ "$dd" = . ]; then cmd="uv sync --frozen --no-install-project"; else cmd="uv sync --frozen --no-install-project --directory $dd"; fi
        DERIVED_SETUP+=("$cmd")
      fi
      if derive_blob "${p}go.mod"; then
        if [ "$dd" = . ]; then cmd="go mod download"; else cmd="go -C $dd mod download"; fi
        DERIVED_SETUP+=("$cmd")
      fi
    done
    for inst in ${DERIVED_SETUP[@]+"${!DERIVED_SETUP[@]}"}; do plain_cmd --setup "${DERIVED_SETUP[$inst]}"; done
    # python without a uv.lock: nothing is installed in the fresh gate tree, so pytest/ruff/mypy from PATH miss the project's .venv
    if ! derive_blob uv.lock && { derive_blob pyproject.toml || derive_blob setup.py || derive_blob requirements.txt || derive_blob Pipfile; }; then
      DERIVE_NOTE="${DERIVE_NOTE:+$DERIVE_NOTE; }python project without uv.lock: no setup is derived and the gate tree has no .venv, so tests fail with ModuleNotFoundError. Pass --setup 'uv sync --frozen' (needs a committed uv.lock), or --setup 'bash .factory/lanes-setup.sh' (ONE command: a script committed on main under .factory/ that creates the venv and installs; set python-venv=1 in .factory/stack.conf so checks use .venv/bin tools); --setup takes one plain command, never a compound or sh -c"
    fi
    [ "$n" -eq 0 ] || DERIVE_NOTE="${DERIVE_NOTE:+$DERIVE_NOTE; }$n yarn berry sub-project install(s) skipped (no --cwd); pass --setup"
  fi
  [ "$skipped" -eq 0 ] || DERIVE_NOTE="${DERIVE_NOTE:+$DERIVE_NOTE; }$skipped allow-list line(s) dropped (unexpected character)"
  rm -rf "${d:?}"
}
# Lane scoping of derived commands: a derived command for a sub-project (go -C DIR, npm --prefix DIR, ...) is given only
# to lanes that own something in or above DIR; root-level commands go to every lane. Explicit --setup/--allow-cmd are never scoped.
# TODO(least privilege): scripts/factory-run.sh still builds its own repo-wide allow list from the default branch's stack
# scripts and only ADDS the --allow-cmd values given here, so this scoping narrows --setup and the values passed, not what
# the agent tool list permits. Enforcing it needs a factory-run option to replace (not extend) that list.
cmd_subdir() { # CMD -> the sub-project dir it runs in ("." for a root-level command)
  local w prev="" d="" first="" n=0
  # shellcheck disable=SC2086 # set -f is on; a plain command holds no tabs or newlines
  set -- $1
  first=${1-}
  for w in "$@"; do
    n=$((n + 1))
    case $prev in -C|--prefix|--dir|--cwd|--directory|-p) d=$w; break ;; -f) d=${w%/*}; [ "$d" != "$w" ] || d=.; break ;; esac
    case $n:$w in 1:./gradlew) ;; 1:*/gradlew) d=${w%/gradlew}; break ;; esac
    prev=$w
  done
  if [ -z "$d" ]; then
    # positional forms from factory-allowlist.sh: ruff check DIR, mypy DIR, pytest DIR, gofmt -l DIR
    case $first in ruff|mypy|pytest|gofmt) [ "$n" -lt 2 ] || d=${*: -1}; case $d in -*) d="" ;; esac ;; esac
  fi
  while :; do case $d in *//*) d=${d//\/\//\/} ;; */./*) d=${d//\/.\//\/} ;; ./*) d=${d#./} ;; *) break ;; esac; done
  d=${d%/}; d=${d%/.}; [ "$d" != . ] || d=""
  [ -n "$d" ] || d=.
  printf '%s' "$d"
}
lane_owns_dir() { # LANE DIR -> 0 when the lane owns DIR, something inside it, or something above it
  local gl p d="$2/"
  [ "$2" != . ] || return 0
  [ -f "$PS/$1.owned" ] || return 1
  while IFS= read -r gl || [ -n "$gl" ]; do
    [ -n "$gl" ] || continue
    p=$(literal_prefix "$gl")
    if [ "$p" = "$gl" ]; then  # no glob characters: exact path or a directory boundary, so "pay" is not "payments/"
      p=${p%/}/
      case $d in "$p"*) return 0 ;; esac
      case $p in "$d"*) return 0 ;; esac
      continue
    fi
    case $d in "$p"*) return 0 ;; esac
    case $p in "$d"*) return 0 ;; esac
  done < "$PS/$1.owned"
  return 1
}
SCOPED=()
lane_scope() { # LANE CMD...: SCOPED gets the commands that are root-level or run in a dir the lane owns
  local lane=$1 c; shift
  SCOPED=()
  for c in "$@"; do lane_owns_dir "$lane" "$(cmd_subdir "$c")" && SCOPED+=("$c"); done
  return 0
}
show_derived() { # LABEL SOURCE ITEMS...
  local label=$1 src=$2 i; shift 2
  if [ $# -eq 0 ]; then echo "$label: none ($src)"; return 0; fi
  echo "$label: $src"
  for i in "$@"; do echo "  $i"; done
}

# ---- init: a starter manifest derived from the repo layout -------------------------------------------
generated_dir() { # NAME -> 0 for a generated, build-output or vendored directory name (never a default lane)
  case $1 in dist|build|out|target|node_modules|.venv|venv|__pycache__|coverage|.next|vendor) return 0 ;; esac
  return 1
}
init_tmp_rm() { local x; for x in top sub root subcnt subcnt.names units units2 sorted kit scr mvn mvnfiles; do rm -f "$TMPF.$x"; done; }
# Maven/Gradle feature lanes: pair src/main/java/<pkg>/<seg>/ with src/test/java/<pkg>/<seg>/ (one lane per seg), where <pkg> is
# the chain of single-child directories below src/main/java and <seg> are the children of the first level with 2+ children.
# Everything else under src/ (resources, loose classes, other source sets) goes to one 'shared' lane. Writes "cnt globs" lines to
# $TMPF.units and "firstglob<TAB>name" to $TMPF.mvn. Returns 1 (writing nothing) when the layout is not standard.
mvn_units() {
  local rel="" kids nk loose pre seg f g n shared sc depth=0 lines="" rx_seg=""
  tr '\0' '\n' < "$TMPF" | grep -E '^src/[A-Za-z0-9._/+@=-]+$' > "$TMPF.mvnfiles" || true
  while :; do
    pre="src/main/java/$rel"
    kids=$(awk -v p="$pre" 'index($0,p)==1 { r=substr($0,length(p)+1); i=index(r,"/"); if (i>0) print substr(r,1,i-1) }' "$TMPF.mvnfiles" | sort -u)
    loose=$(awk -v p="$pre" 'index($0,p)==1 { r=substr($0,length(p)+1); if (r!="" && index(r,"/")==0) print r }' "$TMPF.mvnfiles" | head -1)
    nk=$(printf '%s' "$kids" | grep -c . || true)
    if [ "$nk" -ge 2 ]; then break; fi
    if [ "$nk" -eq 1 ] && [ -z "$loose" ] && [ "$depth" -lt 12 ]; then rel="$rel$kids/"; depth=$((depth + 1)); continue; fi
    return 1
  done
  : > "$TMPF.mvn"; shared=""
  # segments come from BOTH trees: a test-only package (src/test/java/<pkg>/testutil) is a lane too (paired with its absent main dir)
  local tpre="src/test/java/$rel" tkids
  tkids=$(awk -v p="$tpre" 'index($0,p)==1 { r=substr($0,length(p)+1); i=index(r,"/"); if (i>0) print substr(r,1,i-1) }' "$TMPF.mvnfiles" | sort -u)
  kids=$(printf '%s\n%s\n' "$kids" "$tkids" | grep . | sort -u)
  local rx_rel
  rx_rel=$(printf '%s' "$rel" | sed 's/[][\.^$*+?(){}|]/\\&/g')
  while IFS= read -r seg; do
    [ -n "$seg" ] || continue
    g="src/main/java/$rel$seg/ src/test/java/$rel$seg/"
    rx_seg=$(printf '%s' "$seg" | sed 's/[][\.^$*+?(){}|]/\\&/g')
    n=$(grep -cE "^(src/main/java/$rx_rel$rx_seg/|src/test/java/$rx_rel$rx_seg/)" "$TMPF.mvnfiles" || true)
    lines="$lines$n $g"$'\n'
    printf '%s\t%s\n' "src/main/java/$rel$seg/" "$seg" >> "$TMPF.mvn"
  done <<< "$kids"
  # whatever is not in a feature: dir globs for resources and other source sets, literal files elsewhere (never a glob that is a prefix of a feature)
  shared=$(while IFS= read -r f; do
    seg=""
    case $f in
      src/main/java/$rel*|src/test/java/$rel*)
        r=${f#src/*/java/$rel}; case $r in */*) continue ;; esac; printf '%s\n' "$f"; continue ;;
      src/main/java/*|src/test/java/*) printf '%s\n' "$f"; continue ;;
      src/main/*/*|src/test/*/*) r=${f#src/*/}; printf '%s\n' "${f%"/${r#*/}"}/"; continue ;;
      src/main/*|src/test/*) printf '%s\n' "$f"; continue ;;
      src/*/*) r=${f#src/}; printf 'src/%s/\n' "${r%%/*}"; continue ;;
      *) printf '%s\n' "$f" ;;
    esac
  done < "$TMPF.mvnfiles" | sort -u)
  sc=$(printf '%s' "$shared" | grep -c . || true)
  if [ "$sc" -gt 40 ]; then return 1; fi
  if [ "$sc" -gt 0 ]; then
    n=$(wc -l < "$TMPF.mvnfiles" | tr -d ' ')
    g=$(printf '%s\n' "$shared" | tr '\n' ' ' | sed 's/ $//')
    lines="$lines$sc $g"$'\n'
    printf '%s\t%s\n' "${g%% *}" shared >> "$TMPF.mvn"
  fi
  printf '%s' "$lines" >> "$TMPF.units"
  return 0
}
# flat_example: a ready-to-paste manifest for a flat repo, split by file role (source, tests, docs) from the tracked files
flat_example() {
  local f top src="" tst="" doc="" ns=0 nt=0 nd=0 xs=0 xt=0 xd=0 seen=" "
  while IFS= read -r f; do
    case $f in *[[:space:]]*|.*|AGENTS.md|CLAUDE.md|scripts/pr-guard-paths.sh|scripts/risk-tier.sh) continue ;; esac
    case $f in */*) top=${f%%/*}/ ;; *) top=$f ;; esac
    case $seen in *" $top "*) continue ;; esac; seen="$seen$top "
    case $top in
      test/|tests/|spec/|__tests__/|*_test.*|test_*|*.test.*|*.spec.*) if [ "$nt" -ge 12 ]; then xt=$((xt + 1)); else tst="$tst $top"; nt=$((nt + 1)); fi ;;
      docs/|doc/|*.md|*.rst|*.txt|LICENSE*) if [ "$nd" -ge 12 ]; then xd=$((xd + 1)); else doc="$doc $top"; nd=$((nd + 1)); fi ;;
      *) if [ "$ns" -ge 12 ]; then xs=$((xs + 1)); else src="$src $top"; ns=$((ns + 1)); fi ;;
    esac
  done < <(g ls-files 2>/dev/null)
  echo "Example manifest for this flat repo (split by file role; paste it into a file OUTSIDE the repo, check with 'plan FILE', then 'start FILE'):"
  [ -z "$src" ] || echo "  source:$src$([ "$xs" -eq 0 ] || echo " ... and $xs more")"
  [ -z "$tst" ] || echo "  tests:$tst$([ "$xt" -eq 0 ] || echo " ... and $xt more")"
  [ -z "$doc" ] || echo "  docs:$doc$([ "$xd" -eq 0 ] || echo " ... and $xd more")"
  [ -n "$src$tst$doc" ] || echo "  (no files to split)"
}
# py_setup_script: for a Python project, write .factory/lanes-setup.sh (never overwrites) that makes a venv with the project installed editable plus test deps
PYS_WROTE=""
py_setup_script() {
  local f py=0 t=$TOP/.factory/lanes-setup.sh
  for f in pyproject.toml setup.py setup.cfg requirements.txt; do g ls-files --error-unmatch -- "$f" >/dev/null 2>&1 && py=1; done
  [ "$py" -eq 1 ] || return 0
  # never write through a symlink (a link at .factory or at lanes-setup.sh, dangling or not, would redirect the write elsewhere)
  if [ -L "$TOP/.factory" ] || [ -L "$t" ]; then die "refusing to write $t: $([ -L "$TOP/.factory" ] && echo ".factory" || echo ".factory/lanes-setup.sh") is a symlink; replace it with a real $([ -L "$TOP/.factory" ] && echo directory || echo file) first"; fi
  if [ -e "$t" ]; then echo "note: $t already exists; left as it is. Use it with: --setup 'bash .factory/lanes-setup.sh'" >&2; return 0; fi
  mkdir -p "$TOP/.factory" && cat > "$t" <<'PYS'
#!/usr/bin/env bash
# Written by factory-lanes.sh init: creates .venv, installs this project in editable mode with test deps. Edit as needed.
set -eu
python3 -m venv .venv
.venv/bin/python -m pip install -q --upgrade pip
for r in requirements.txt requirements-dev.txt requirements-test.txt; do [ ! -f "$r" ] || .venv/bin/python -m pip install -q -r "$r"; done
if [ -f pyproject.toml ] || [ -f setup.py ] || [ -f setup.cfg ]; then
  if ! .venv/bin/python -m pip install -q -e '.[test]'; then
    echo "lanes-setup: '.[test]' did not install (no such extra, or a build error); trying '.[dev]'" >&2
    if ! .venv/bin/python -m pip install -q -e '.[dev]'; then
      echo "lanes-setup: '.[dev]' did not install either; trying the plain editable install '.'" >&2
      .venv/bin/python -m pip install -q -e .
    fi
  fi
fi
.venv/bin/python -m pip install -q pytest
PYS
  [ -s "$t" ] || return 0
  PYS_WROTE=$t
  echo "note: Python project: wrote .factory/lanes-setup.sh (venv + editable install + test deps). Commit it on main (git add .factory/lanes-setup.sh && git commit), then pass: --setup 'bash .factory/lanes-setup.sh'  (and set python-venv=1 in .factory/stack.conf)" >&2
}
cmd_init() {
  local nreal mc cwd0 out="" top n i f u c nm base lane sub rest ctr fl root_ok units="" cnt unit nl=0 txt tmp rootf=""
  [ $# -le 1 ] || die "usage: init [FILE]   (FILE '-' prints to stdout)"
  case ${1-} in -?*) die "usage: init [FILE]" ;; esac
  out=${1-}
  g rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"
  TOP=$(g rev-parse --show-toplevel) || die "cannot find repo root"
  cwd0=$PWD; cd "$TOP" || die "cannot enter $TOP"
  if [ -z "$out" ]; then out="$(dirname "$TOP")/$(basename "$TOP").lanes"; fi
  case $out in /*|-) ;; *)
    # a Windows drive path (E:/..., E:\...) is absolute only under Git Bash/MSYS/Cygwin; on Linux "a:b.lanes" is a relative file name
    case $(uname -s 2>/dev/null) in
      MINGW*|MSYS*|CYGWIN*) case $out in [A-Za-z]:[/\\]*) ;; *) out="$cwd0/$out" ;; esac ;;
      *) out="$cwd0/$out" ;;
    esac ;;
  esac
  if [ "$out" != - ]; then   # resolve symlinks and '..' in the parent directory, so a path that reaches the repo indirectly is caught before anything is written
    _od=$(dirname "$out"); _top=$(cd "$TOP" && pwd -P)
    if [ -d "$_od" ] && _odp=$(cd "$_od" && pwd -P); then
      case $_odp in "$_top"|"$_top"/*) out="$TOP${_odp#"$_top"}/$(basename "$out")" ;; esac
    fi
  fi
  case $out in "$TOP"/*) g check-ignore -q -- "$out" 2>/dev/null || die "$out is inside the repo; start needs a clean main checkout and would refuse it. Omit FILE (default $(dirname "$TOP")/$(basename "$TOP").lanes), pass a path outside the repo, or '-' to print it" ;; esac
  if [ "$out" != - ] && { [ -e "$out" ] || [ -L "$out" ]; }; then die "$out already exists; init never overwrites (pass another FILE)"; fi
  # unit keys: top-level dirs, and members one level down (top/sub) for every dir that has 2+ of them
  g ls-files -z > "$TMPF" || die "git ls-files failed"
  : > "$TMPF.top"; : > "$TMPF.sub"; : > "$TMPF.root"; : > "$TMPF.kit"; : > "$TMPF.scr"
  while IFS= read -r -d '' f; do
    case $f in *[!A-Za-z0-9._/+@=-]*|-*) continue ;; esac
    if protected_path "$f"; then continue; fi
    # the installer's *.factory-new copies beside an edited kit file are kit files too
    case ${f%.factory-new} in scripts/factory-check.sh|scripts/factory-memory.py|scripts/factory-insights.py|scripts/factory-skills.py|scripts/factory-trace-eval.py|scripts/factory-verify.py|scripts/factory-ui-capture.mjs|scripts/factory-stack.sh|scripts/factory-allowlist.sh|scripts/factory-docs.sh|scripts/factory-lanes.sh|scripts/factory-run.sh|scripts/factory-demo.sh|scripts/factory-sandbox.sh|scripts/factory-outcomes.sh|scripts/factory-scan.sh|scripts/factory-publish.sh|scripts/audit-report.sh|scripts/audit-seal.sh|scripts/audit-export.sh|scripts/risk-tier.sh|scripts/reviewer-trust.sh|scripts/safe-merge.sh|scripts/pr-guard-paths.sh) echo k >> "$TMPF.kit"; continue ;; esac   # the kit's own installed scripts are never a lane
    case $f in scripts/*) printf '%s\n' "$f" >> "$TMPF.scr" ;; esac
    case $f in
      */*) top=${f%%/*}; case $top in .*) continue ;; esac
           generated_dir "$top" && continue   # generated and vendored dirs are never a default lane
           rest=${f#*/}
           case $rest in */*) generated_dir "${rest%%/*}" && continue ;; esac
           printf '%s\n' "$top" >> "$TMPF.top"
           case $rest in */*) printf '%s/%s\n' "$top" "${rest%%/*}" >> "$TMPF.sub" ;; esac ;;
      *) case $f in .*) continue ;; esac; printf '%s\n' "$f" >> "$TMPF.root" ;;
    esac
  done < "$TMPF"
  sort "$TMPF.sub" | uniq -c | sed 's/^ *//' > "$TMPF.subcnt"
  awk '{print $2}' "$TMPF.subcnt" > "$TMPF.subcnt.names"
  local mvn=0
  : > "$TMPF.units"
  while read -r cnt top; do
    [ -n "$top" ] || continue
    n=0; while read -r c sub; do case $sub in "$top"/*) n=$((n + 1)) ;; esac; done < "$TMPF.subcnt"
    case $top in crates|packages|apps|services|libs|modules|plugins|projects|components|cmd|internal) ctr=1 ;; *) ctr=0 ;; esac
    # Maven/Gradle: src/main and src/test are the lanes, not a single useless 'src'
    if [ "$top" = src ] && grep -qx 'src/main' "$TMPF.subcnt.names" 2>/dev/null && grep -qx 'src/test' "$TMPF.subcnt.names" 2>/dev/null; then
      # prefer FEATURE lanes (main+test of one package segment together); a non-standard layout falls back to the main/test split
      if mvn_units; then mvn=2; continue; fi
      ctr=1; mvn=1
    fi
    if [ "$top" = scripts ] && [ -s "$TMPF.kit" ]; then
      # scripts/ also holds the kit's files: a 'scripts/' glob would hand them to a lane, so list the project's own
      # files literally (subdirectories as dir/); with only kit files there, scripts/ gets no lane at all
      printf '%s' "$cnt" >> "$TMPF.units"
      sed -n 's#^\(scripts/[^/]*/\).*#\1#p; /^scripts\/[^/]*$/p' "$TMPF.scr" | sort -u | tr '\n' ' ' | sed 's/ $//; s/^/ /' >> "$TMPF.units"
      echo >> "$TMPF.units"
    elif [ "$ctr" -eq 1 ] && [ "$n" -ge 2 ]; then
      while read -r c sub; do case $sub in "$top"/*) printf '%s %s/\n' "$c" "$sub" >> "$TMPF.units" ;; esac; done < "$TMPF.subcnt"
    else
      printf '%s %s/\n' "$cnt" "$top" >> "$TMPF.units"
    fi
  done < <(sort "$TMPF.top" | uniq -c | sed 's/^ *//')
  # schema changes belong in ONE lane (docs/parallel-lanes.md): fold migrations/ and alembic/ together
  if [ "$(grep -cE '^[0-9]+ (migrations|alembic)/$' "$TMPF.units")" -ge 2 ]; then
    mc=$(awk '/^[0-9]+ (migrations|alembic)\/$/{n+=$1} END{print n}' "$TMPF.units")
    grep -vE '^[0-9]+ (migrations|alembic)/$' "$TMPF.units" > "$TMPF.units2"; printf '%s migrations/ alembic/\n' "$mc" >> "$TMPF.units2"; mv "$TMPF.units2" "$TMPF.units"
  fi
  sort -k1,1nr -k2,2 "$TMPF.units" > "$TMPF.sorted"
  nl=$(wc -l < "$TMPF.sorted" | tr -d ' ')
  if [ "$nl" -le 0 ]; then
    init_tmp_rm
    flat_example >&2
    [ "$out" = - ] || py_setup_script
    die "no lane-able directories found (tracked, not protected, safe names). This looks like a flat project (for example one Go package at the root): lanes need disjoint paths, so there is nothing to split automatically. Write a manifest by hand if you can name disjoint file groups, for example:
  api: api/ handlers.go
  docs: docs/ README.md
(one 'lane-name: glob glob' per line, see 'factory-lanes.sh plan'), or skip lanes for this repo. Details and a manifest example: docs/parallel-lanes.md"
  fi
  # at most MAXLANES lanes: the biggest units, the rest together in "misc" (listed literally, no overlap)
  LN=(); LG=(); lane=""
  mklane() { # unit -> unique lane name in $lane
    local nm cand k=1
    nm=${1%/}
    if [ "$mvn" -eq 1 ]; then case $nm in src/main|src/test) nm=${nm#src/} ;; esac; fi
    nm=$(printf '%s' "$nm" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9\n' '-' | tr -s '-' | cut -c1-30)
    while :; do case $nm in -*) nm=${nm#-} ;; *-) nm=${nm%-} ;; *) break ;; esac; done
    [ -n "$nm" ] || nm=lane
    cand=$nm
    while :; do
      hit=0; for u in ${LN[@]+"${LN[@]}"}; do [ "$u" = "$cand" ] && hit=1; done
      [ "$hit" -eq 0 ] && break
      k=$((k + 1)); cand="$nm-$k"
    done
    lane=$cand
  }
  local limit=$MAXLANES misc="" hit
  [ "$mvn" -ne 2 ] || limit=$((MAXLANES - 1))   # keep room for the 'root' lane (build files)
  [ "$nl" -le "$limit" ] || limit=$((limit - 1))   # and for 'misc' when units overflow
  i=0
  while read -r cnt unit; do
    i=$((i + 1))
    if [ "$i" -le "$limit" ]; then
      mvname=""; [ "$mvn" -ne 2 ] || mvname=$(awk -F'\t' -v g="${unit%% *}" '$1==g { print $2; exit }' "$TMPF.mvn")
      if [ -n "$mvname" ]; then mklane "$mvname"; else case $unit in scripts/*" "*) mklane scripts ;; *) mklane "$unit" ;; esac; fi
      LN+=("$lane"); LG+=("$unit")
    else misc="$misc $unit"; fi
  done < "$TMPF.sorted"
  if [ -n "$misc" ]; then mklane misc; LN+=("$lane"); LG+=("${misc# }"); fi
  # loose root files only when none of them is a literal prefix of (or prefixed by) a lane glob
  root_ok=""
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    hit=0
    for u in "${LG[@]}"; do for c in $u; do
      case $c in "$f"*) hit=1 ;; esac; case $f in "$c"*) hit=1 ;; esac
    done; done
    [ "$hit" -eq 1 ] || root_ok="$root_ok $f"
  done < <(sort "$TMPF.root")
  root_ok=${root_ok# }
  if [ "$mvn" -ne 1 ] && [ -n "$root_ok" ] && [ "$(printf '%s\n' $root_ok | wc -l | tr -d ' ')" -le 20 ] && [ "${#LN[@]}" -lt "$MAXLANES" ]; then
    mklane root; LN+=("$lane"); LG+=("$root_ok")
  fi
  txt="# Lane manifest for $(basename "$TOP"), written by factory-lanes.sh init. Edit it, then: factory-lanes.sh plan FILE
# Format: one 'lane-name: glob glob ...' per line. Names are [a-z0-9-]+. A glob is a repo-relative bash pattern
# ('*' also crosses '/'; a trailing '/' means everything below). Globs cannot contain spaces. Lanes must not overlap
# (two globs overlap when one's literal prefix starts the other). At most $MAXLANES lanes. .git, .factory, .claude,
# .agents, .github, AGENTS.md, CLAUDE.md and the pr-guard/risk-tier scripts can never be owned by a lane.
# A lane's task (needed for 'run') is 'lane-name.task: path/to/task.md', relative to this file, or a file
# <lane>.md in a directory given with --tasks DIR. Uncomment and write the task files; init does not invent them.
# Files directly under a grouping directory (crates/, packages/, ...) and dot-directories belong to no lane.
# Keep this file outside the repo: 'start' needs a clean main checkout."$'\n'
  for i in "${!LN[@]}"; do txt="$txt${LN[$i]}: ${LG[$i]}"$'\n'; done
  txt="$txt"$'\n'
  for i in "${!LN[@]}"; do txt="$txt# ${LN[$i]}.task: tasks/${LN[$i]}.md"$'\n'; done
  tmp=$(mktemp "${TMPDIR:-/tmp}/factory-lanes-init.XXXXXX") || die "mktemp failed"
  printf '%s' "$txt" > "$tmp" || { rm -f "$tmp"; die "cannot write $tmp"; }
  init_tmp_rm
  # the result must pass plan's own parser, or init has a bug
  if ! ( parse_manifest "$tmp" ) >/dev/null 2>"$TMPF"; then
    echo "factory-lanes: init produced an invalid manifest (bug): $(cat "$TMPF")" >&2; rm -f "$tmp"; exit 1
  fi
  # a flat project: lanes need disjoint directories to run in parallel
  nreal=0; for i in "${!LN[@]}"; do case ${LN[$i]} in root|misc) ;; *) nreal=$((nreal + 1)) ;; esac; done
  [ "$mvn" -ne 2 ] || echo "note: Maven/Gradle layout: one lane per package segment, pairing src/main/java/<pkg>/<seg>/ with src/test/java/<pkg>/<seg>/ so a lane keeps its tests; 'shared' holds resources and loose classes, 'root' the build files (pom.xml, build.gradle). Edit the manifest if a lane must also change them" >&2
  [ "$mvn" -ne 1 ] || echo "note: Maven/Gradle layout: lanes are src/main and src/test; build files at the root (pom.xml, build.gradle) belong to no lane, edit the manifest by hand if a lane must change them" >&2
  if [ "$nreal" -lt 2 ]; then
    echo "WARNING: this project looks flat (${nreal} lane-able top-level director$([ "$nreal" -eq 1 ] && echo y || echo ies) with their own files): lanes may not parallelise. Lanes only help when their paths are disjoint; edit the manifest to split by real module boundaries, or skip lanes for this repo" >&2
    flat_example >&2
  elif [ -n "$root_ok" ] && [ "$(printf '%s\n' $root_ok | wc -l | tr -d ' ')" -gt 20 ]; then
    echo "WARNING: more than 20 loose files at the repo root belong to no lane; a lane that edits them needs a manifest line by hand" >&2
  fi
  if [ "$out" = - ]; then cat "$tmp"; rm -f "$tmp"; return 0; fi
  py_setup_script
  # fails if $out appeared meanwhile (hard link never replaces; noclobber covers filesystems without links)
  if ! ln "$tmp" "$out" 2>/dev/null; then
    ( set -C; cat "$tmp" > "$out" ) 2>/dev/null || { rm -f "$tmp"; [ -z "$PYS_WROTE" ] || { rm -f "$PYS_WROTE"; echo "note: removed .factory/lanes-setup.sh again (init failed, nothing was written; rerun init, then commit it with: git add .factory/lanes-setup.sh && git commit)" >&2; }; die "cannot create $out (exists, or its directory is not writable); pass another FILE"; }
  fi
  rm -f "$tmp"
  echo "wrote $out: ${#LN[@]} lane(s): ${LN[*]}"
  case $out in "$TOP"/*) echo "note: $out is inside the repo but git-ignored, so start does not count it as a change; keep it ignored" ;; esac
  local qo; qo=$(printf '%q' "$out")
  echo "next: edit it, add lane.task lines, then: bash scripts/factory-lanes.sh plan $qo && bash scripts/factory-lanes.sh start $qo"
}

PIDS=(); STATE=(); TASKSHA=(); INTR=0; SIG=""; RERUN_LANE=""; RERUN_YES=0
cmd_run() {
  local tool="" par=4 turns="" usd="" min="" high=0 dry=0 grace=${OPEN_FACTORY_LANES_GRACE:-75} allow=() c
  SETUPS=()
  while [ $# -gt 0 ]; do
    case $1 in
      --tool) [ $# -ge 2 ] || die "--tool needs a value"; tool=$2; shift 2 ;;
      --max-parallel) [ $# -ge 2 ] || die "--max-parallel needs a value"; par=$2; shift 2 ;;
      --setup) [ $# -ge 2 ] || die "--setup needs a value"; SETUPS+=("$2"); shift 2 ;;
      --allow-cmd) [ $# -ge 2 ] || die "--allow-cmd needs a value"; allow+=("$2"); shift 2 ;;
      --max-turns) [ $# -ge 2 ] || die "--max-turns needs a value"; turns=$2; shift 2 ;;
      --max-budget-usd) [ $# -ge 2 ] || die "--max-budget-usd needs a value"; usd=$2; shift 2 ;;
      --timeout-min) [ $# -ge 2 ] || die "--timeout-min needs a value"; min=$2; shift 2 ;;
      --allow-high) high=1; shift ;;
      --no-derive) NODERIVE=1; shift ;;
      --dry-run) dry=1; shift ;;
      -*) die "run: unknown argument '$1'" ;;
      *) die "run: unexpected argument '$1'. run takes no manifest FILE (give it to start; run works on the active run). Usage: run --tool claude|codex|gemini|cursor [options]" ;;
    esac
  done
  case $tool in claude|codex|gemini|cursor) ;; '') die "run: --tool claude|codex|gemini|cursor is required" ;; *) die "run: unknown tool '$tool'" ;; esac
  isint "$par" && [ "$par" -le "$MAXLANES" ] || die "--max-parallel must be 1 to $MAXLANES"
  case $grace in ''|*[!0-9]*) die "OPEN_FACTORY_LANES_GRACE must be a whole number of seconds" ;; esac
  for c in ${SETUPS[@]+"${SETUPS[@]}"}; do plain_cmd --setup "$c"; done
  for c in ${allow[@]+"${allow[@]}"}; do plain_cmd --allow-cmd "$c"; done

  need_main_worktree; load_order
  [ ! -e "$TOP/.factory/STOP" ] || die "kill switch is on ($TOP/.factory/STOP exists); delete it to allow runs again"
  if [ -n "$RERUN_LANE" ]; then select_lanes "$RERUN_LANE"; LANES=("${SEL[@]}"); fi
  # explicit --setup / --allow-cmd always win; otherwise derive from the stack at HEAD (shown below)
  local ssrc=explicit asrc=explicit dnote=""
  SCOPE_SETUP=0; SCOPE_ALLOW=0
  if [ "$NODERIVE" -eq 1 ]; then
    [ "${#SETUPS[@]}" -gt 0 ] || ssrc="none (--no-derive)"; [ "${#allow[@]}" -gt 0 ] || asrc="none (--no-derive)"
  elif [ "${#SETUPS[@]}" -eq 0 ] || [ "${#allow[@]}" -eq 0 ]; then
    local dw=both
    [ "${#SETUPS[@]}" -eq 0 ] || dw=allow; [ "${#allow[@]}" -eq 0 ] || dw=setup
    [ "${#SETUPS[@]}" -eq 0 ] && [ "${#allow[@]}" -eq 0 ] && dw=both
    derive_stack "$dw"; dnote=$DERIVE_NOTE
    if [ "${#SETUPS[@]}" -eq 0 ]; then
      if [ "${#DERIVED_SETUP[@]}" -eq 0 ] || lanes_at_base run "${LANES[@]}"; then
        ssrc="derived from the stack at HEAD"; SETUPS=(${DERIVED_SETUP[@]+"${DERIVED_SETUP[@]}"}); SCOPE_SETUP=1
      else
        ssrc="none (derivation skipped: $NOBASE_WHY; its manifests and package-manager config are agent-written; pass --setup 'CMD' to install)"
      fi
    fi
    if [ "${#allow[@]}" -eq 0 ]; then asrc="derived from the stack at HEAD"; allow=(${DERIVED_ALLOW[@]+"${DERIVED_ALLOW[@]}"}); SCOPE_ALLOW=1; fi
  fi
  # private dir outside the repo: runner snapshot, per-lane task copies (tasks/), lane results (res/)
  PRIV=$(mktemp -d "${TMPDIR:-/tmp}/factory-lanes-run.XXXXXX") || die "mktemp failed"
  chmod 700 "$PRIV" || die "cannot chmod $PRIV"
  RSNAP="$PRIV/factory-run.sh"
  snapshot_runner "$RSNAP"
  local max_turns max_usd max_min
  max_turns=$(runner_const MAX_TURNS) || exit 1; max_usd=$(runner_const MAX_USD) || exit 1; max_min=$(runner_const MAX_MIN) || exit 1
  [ -n "$turns" ] || turns=$(runner_const DEF_TURNS) || exit 1
  [ -n "$usd" ] || usd=$(runner_const DEF_USD) || exit 1
  [ -n "$min" ] || min=$(runner_const DEF_MIN) || exit 1
  isint "$turns" || die "--max-turns must be a positive integer"
  isnum "$usd" || die "--max-budget-usd must be a positive number"
  isint "$min" || die "--timeout-min must be a positive integer"

  local run lane i n total over missing="" wt br head
  run=$(state_get run); n=${#LANES[@]}
  for lane in "${LANES[@]}"; do [ -s "$SD/$lane.task.md" ] || missing="$missing $lane"; done
  [ -z "$missing" ] || die "no task for lane(s):$missing. Give each lane a task at start (manifest 'lane.task: FILE' or --tasks DIR); run does not guess"
  for lane in "${LANES[@]}"; do
    wt="$LDIR/$lane"; br="refs/heads/factory/$run/$lane"
    [ -d "$wt" ] || die "lane $lane: missing worktree $wt"
    head=$(lg "$lane" symbolic-ref -q HEAD) || die "lane $lane: cannot read its HEAD (detached, or its git state is not trustworthy: see above); it must be on $br"
    [ "$head" = "$br" ] || die "lane $lane: worktree is on $head, not on $br"
  done
  local rbase rtip rwork=0
  if [ -n "$RERUN_LANE" ]; then
    lane_sync "$RERUN_LANE" || die "cannot read lane $RERUN_LANE"
    rbase=$(state_get base); rtip=$(g rev-parse --verify "refs/heads/factory/$run/$RERUN_LANE^{commit}") || die "cannot read lane $RERUN_LANE's branch"
    if [ "$rtip" != "$rbase" ]; then
      # merged anywhere this run merges to: HEAD, the integration branch lanes/<plan>, the default branch
      local mref mplan
      mplan=$(state_get plan); [ -n "$mplan" ] || mplan="run-$run"
      for mref in HEAD "refs/heads/lanes/$mplan" "$(default_branch_ref || true)"; do
        [ -n "$mref" ] || continue
        g rev-parse --verify -q "$mref^{commit}" >/dev/null || continue
        if is_ancestor "$rtip" "$mref"; then
          die "lane $RERUN_LANE is already merged into $mref; rerunning it would fork its history. Start a new run for more work"
        fi
      done
    fi
    # ignored files count (a lane can hide a file in .git/info/exclude), and so does a populated submodule
    { [ "$rtip" != "$rbase" ] || lane_dirty_all "$RERUN_LANE" || lane_populated_gitlink "$RERUN_LANE"; } && rwork=1
    if [ "$rwork" -eq 1 ] && [ "$RERUN_YES" -eq 0 ] && [ "$dry" -eq 0 ]; then
      die "rerun resets lane $RERUN_LANE to the run's base, discarding its commits and uncommitted changes; pass --yes"
    fi
  fi
  # the product is compared raw; %.2f is only for display
  total=$(awk -v u="$usd" -v n="$n" 'BEGIN{printf "%.2f", u*n}')
  over=$(awk -v u="$usd" -v n="$n" -v m="$max_usd" 'BEGIN{print ((u*n > m+0) ? 1 : 0)}')
  echo "lanes run: $n lane(s), tool $tool, at most $par at once"
  echo "runner:    snapshot of $RUNNER_DESC"
  echo "per lane:  max_turns=$turns max_budget_usd=$usd timeout_min=$min"
  show_derived "setup" "$ssrc" ${SETUPS[@]+"${SETUPS[@]}"}
  show_derived "allow-cmd" "$asrc" ${allow[@]+"${allow[@]}"}
  [ "$SCOPE_SETUP$SCOPE_ALLOW" = 00 ] || echo "derived --setup and --allow-cmd values are scoped per lane (root-level ones plus those for directories the lane owns); factory-run still adds its own repo-wide allow list, so the agent tool list is not yet least-privilege"
  [ -z "$dnote" ] || echo "note: $dnote"
  if [ "$tool" = claude ]; then
    echo "total budget: $total USD ($usd per lane x $n lanes)"
  else
    echo "total budget: $total USD ($usd per lane x $n lanes); $tool has no USD budget or turn cap, only the timeout applies, so this total is advisory"
  fi
  if [ "$high" -eq 0 ]; then
    [ "$turns" -le "$max_turns" ] || die "--max-turns $turns is above factory-run's hard maximum $max_turns (pass --allow-high to override)"
    [ "$min" -le "$max_min" ] || die "--timeout-min $min is above factory-run's hard maximum $max_min (pass --allow-high to override)"
    ! num_gt "$usd" "$max_usd" || die "--max-budget-usd $usd is above factory-run's hard maximum $max_usd (pass --allow-high to override)"
    if [ "$tool" = claude ] && [ "$over" = 1 ]; then
      die "total budget $total USD is above factory-run's hard maximum $max_usd; lower --max-budget-usd or run fewer lanes (pass --allow-high to override)"
    fi
  fi
  RUN_ARGS=(--tool "$tool" --max-turns "$turns" --max-budget-usd "$usd" --timeout-min "$min")
  [ "$high" -eq 0 ] || RUN_ARGS+=(--allow-high)
  ALLOWS=(${allow[@]+"${allow[@]}"})

  if [ "$dry" -eq 1 ]; then
    echo "dry run: nothing is executed"
    [ -z "$RERUN_LANE" ] || echo "rerun: would reset lane $RERUN_LANE to the run's base $(state_get base)$([ "$rwork" -eq 0 ] || echo ', discarding its work (needs --yes)')"
    for lane in "${LANES[@]}"; do
      printf 'lane %s (cwd %s):\n' "$lane" "$LDIR/$lane"
      lane_cmds "$lane"
      for c in ${LSETUPS[@]+"${LSETUPS[@]}"}; do
        # shellcheck disable=SC2086
        echo "  setup: $(qcmd $c)"
      done
      echo "  run:   bash factory-run.sh $(qcmd "${LARGS[@]}") --task-file <private copy of $SD/$lane.task.md>"
    done
    return 0
  fi
  command -v jq >/dev/null 2>&1 || die "jq not found (factory-run needs it too)"
  take_run_lock
  if [ -n "$RERUN_LANE" ]; then
    lg "$RERUN_LANE" reset -q --hard "$rbase" || die "cannot reset lane $RERUN_LANE"
    lg "$RERUN_LANE" clean -ffdxq || die "cannot clean lane $RERUN_LANE"
    lane_sync "$RERUN_LANE" || die "cannot read lane $RERUN_LANE after the reset"
    echo "rerun: reset lane $RERUN_LANE to $rbase"
  fi

  # each task's sha256 now; each lane gets a fresh copy, checked against it, just before it starts
  TASKSHA=()
  for i in "${!LANES[@]}"; do
    TASKSHA[$i]=$(sha256 < "$SD/${LANES[$i]}.task.md") && [ -n "${TASKSHA[$i]}" ] || die "cannot hash the task for ${LANES[$i]} (needs sha256sum or shasum)"
  done
  RES="$PRIV/res"
  priv_mkdir "$RES" && priv_mkdir "$PRIV/tasks" || die "cannot create $RES or $PRIV/tasks"
  # logs go to a fresh mode-700 dir outside the repo and the shared .git (kept after the run), so
  # no lane can plant a symlink where a log is written
  LOGS=$(mktemp -d "${TMPDIR:-/tmp}/factory-lanes-logs.XXXXXX") && chmod 700 "$LOGS" || die "cannot create a log directory"

  local next=0 running=0 j alive
  PIDS=(); STATE=(); INTR=0; SIG=""
  for i in "${!LANES[@]}"; do PIDS[$i]=""; STATE[$i]=waiting; done
  trap 'INTR=1; SIG=INT' INT
  trap 'INTR=1; SIG=TERM' TERM
  trap 'INTR=1; SIG=HUP' HUP
  while :; do
    [ "$INTR" -eq 0 ] || break
    for i in "${!LANES[@]}"; do
      [ "${STATE[$i]}" = running ] || continue
      if lane_finished "${LANES[$i]}" "${PIDS[$i]}"; then reap_lane "$i"; running=$((running - 1)); fi
    done
    while [ "$INTR" -eq 0 ] && [ "$running" -lt "$par" ] && [ "$next" -lt "$n" ]; do
      lane=${LANES[$next]}
      if ! stage_task "$next"; then STATE[$next]=refused; next=$((next + 1)); continue; fi
      printf 'start lane %s (%s)\n' "$lane" "$(date -u +%H:%M:%SZ)"
      set -m
      lane_job "$lane" "$LDIR/$lane" "$PRIV/tasks/$lane/task.md" &
      PIDS[$next]=$!
      set +m
      STATE[$next]=running; running=$((running + 1)); next=$((next + 1))
    done
    [ "$running" -gt 0 ] || [ "$next" -lt "$n" ] || break
    sleep 1
  done
  if [ "$INTR" -eq 1 ]; then
    echo "interrupted (SIG$SIG): stopping every running lane (grace ${grace}s)" >&2
    for i in "${!LANES[@]}"; do
      [ "${STATE[$i]}" = running ] && kill -s TERM -- "-${PIDS[$i]}" 2>/dev/null
    done
    # The job leader (a subshell) dies at once; factory-run in the same group traps TERM, kills its
    # tool's own process group and records `interrupted`. Give each group the grace, then KILL.
    j=0
    while [ "$j" -lt "$grace" ]; do
      alive=0
      for i in "${!LANES[@]}"; do
        [ "${STATE[$i]}" = running ] && group_alive "${PIDS[$i]}" && alive=1
      done
      [ "$alive" -eq 1 ] || break
      sleep 1; j=$((j + 1))
    done
    for i in "${!LANES[@]}"; do
      [ "${STATE[$i]}" = running ] || continue
      if group_alive "${PIDS[$i]}"; then kill -s KILL -- "-${PIDS[$i]}" 2>/dev/null; fi
    done
    for i in "${!LANES[@]}"; do
      [ "${STATE[$i]}" = running ] || continue
      if [ -s "$RES/${LANES[$i]}.rc" ]; then reap_lane "$i"; else wait "${PIDS[$i]}" 2>/dev/null; STATE[$i]=interrupted; fi
    done
  fi
  trap - INT TERM HUP
  lanes_summary
  copy_run_records
  local rc=$SUMMARY_RC
  if [ "$INTR" -eq 1 ]; then case $SIG in INT) rc=130 ;; HUP) rc=129 ;; *) rc=143 ;; esac; fi
  echo "logs: $LOGS"
  echo "run never merges. Next: review each lane, then bash scripts/factory-lanes.sh check, then merge (or publish)"
  return "$rc"
}

# Prints lane, outcome, exit, run record, usage; sets SUMMARY_RC=1 unless every lane completed.
SUMMARY_RC=0; RECIDS=()
lanes_summary() {
  local i lane phase rc line rec id outcome usage
  SUMMARY_RC=0; RECIDS=()
  printf '%-16s %-18s %-5s %-60s %s\n' lane outcome exit record usage
  for i in "${!LANES[@]}"; do
    lane=${LANES[$i]}; phase=""; rc=""; rec="-"; usage="-"; outcome=""
    if [ -s "$RES/$lane.rc" ]; then read -r phase rc < "$RES/$lane.rc"; fi
    case $rc in ''|*[!0-9]*) rc="" ;; esac
    # the runner's own final status line (the tool's output is never written to this log)
    line=$(grep '^factory-run: [a-z_]* (exit [0-9]*) ' "$LOGS/$lane.run.log" 2>/dev/null | tail -n 1)
    id=$(printf '%s' "$line" | sed -n 's|.* record=\.factory/runs/\([A-Za-z0-9._-]*\)\.json$|\1|p')
    RECIDS[$i]=""
    if [ -n "$id" ] && [ -f "$LDIR/$lane/.factory/runs/$id.json" ]; then
      rec=".factory/lanes/$lane/.factory/runs/$id.json"; RECIDS[$i]=$id
      outcome=$(jq -r '.outcome // "unknown"' "$TOP/$rec" 2>/dev/null)
      usage=$(jq -r '.usage | "cost_usd=\(.cost_usd // "n/a") tokens=\(.tokens // "n/a") turns=\(.turns // "n/a")"' "$TOP/$rec" 2>/dev/null) || usage="-"
    fi
    case ${STATE[$i]} in
      waiting) outcome=not_started; rc=- ;;
      refused) outcome=task_changed; rc=- ;;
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

# Each lane's run record lives in the lane's own .factory/runs, which `factory-run.sh --usage-total` in the main checkout never
# reads. After a run, a data-only copy of every lane's record (id, tool, times, outcome, usage; nothing else) is written into the
# main checkout's .factory/runs as lane-<run>-<lane>-<id>.json through a fresh temp file and a rename, never through a symlink.
copy_run_records() {
  local i lane id src dst rd run n=0 t ex
  run=$(state_get run); rd="$TOP/.factory/runs"
  [ ! -L "$TOP/.factory" ] && [ ! -L "$rd" ] || { echo "records: $rd is a symlink; lane records were not copied" >&2; return 0; }
  for i in "${!LANES[@]}"; do
    lane=${LANES[$i]}; id=${RECIDS[$i]-}
    [ -n "$id" ] || continue
    src="$LDIR/$lane/.factory/runs/$id.json"
    [ -f "$src" ] && [ ! -L "$src" ] && [ ! -L "$LDIR/$lane" ] && [ ! -L "$LDIR/$lane/.factory" ] && [ ! -L "$LDIR/$lane/.factory/runs" ] || continue
    mkdir -p "$rd" || { echo "records: cannot create $rd" >&2; return 0; }
    dst="$rd/lane-$run-$lane-$id.json"
    t=$(mktemp "$rd/.lane-copy.XXXXXX") || continue
    if jq -c --arg lane "$lane" --arg run "$run" 'select(type=="object" and has("id"))
         | {id: ("lane-" + $run + "-" + $lane + "-" + (.id|tostring)), lane: $lane, lanes_run: $run, tool, started, ended, outcome, usage, usage_passes}' "$src" > "$t" 2>/dev/null && [ -s "$t" ]; then
      mv -f "$t" "$dst" && n=$((n + 1)) || rm -f "$t"
    else rm -f "$t"; fi
  done
  [ "$n" -eq 0 ] && return 0
  # the copies are untracked files in the main checkout: keep them out of `git status` (check and merge need it clean)
  ex="$GC/info/exclude"; mkdir -p "$(dirname "$ex")"
  if [ -L "$ex" ] || [ -L "$GC/info" ]; then echo "records: $ex is a symlink; not touching it (add /.factory/runs/lane-*.json to your excludes yourself)" >&2
  elif ! grep -qxF '/.factory/runs/lane-*.json' "$ex" 2>/dev/null; then
    t=$(mktemp "$GC/info/.exclude.XXXXXX") && { [ ! -f "$ex" ] || cat "$ex" > "$t"; echo '/.factory/runs/lane-*.json' >> "$t"; mv -f "$t" "$ex"; } || echo "records: could not update $ex" >&2
  fi
  echo "records: copied $n lane run record(s) into $rd (counted by factory-run.sh --usage-total)"
}

cmd_rerun() {
  local lane=${1-} a args=()
  case $lane in ''|-*) die "usage: rerun LANE [--yes] --tool T [run options]" ;; esac
  shift
  for a in "$@"; do
    if [ "$a" = --yes ]; then RERUN_YES=1; else args+=("$a"); fi
  done
  RERUN_LANE=$lane
  cmd_run ${args[@]+"${args[@]}"}
}

cmd=${1-}; [ $# -gt 0 ] && shift
case $cmd in
  init) cmd_init "$@" ;;
  plan) cmd_plan "$@" ;;
  start) cmd_start "$@" ;;
  run) cmd_run "$@" ;;
  rerun) cmd_rerun "$@" ;;
  publish) cmd_publish "$@" ;;
  drop) cmd_drop "$@" ;;
  check) cmd_check "$@" ;;
  merge) cmd_merge "$@" ;;
  clean) cmd_clean "$@" ;;
  *) echo "usage: factory-lanes.sh init [FILE] | plan [--tasks DIR] FILE | start [--tasks DIR] [--name NAME] [--isolate=worktree|clone] FILE | run --tool claude|codex|gemini|cursor [--max-parallel N] [--setup 'CMD']... [--allow-cmd 'CMD']... [--max-turns N] [--max-budget-usd N] [--timeout-min N] [--allow-high] [--no-derive] [--dry-run] | rerun LANE [--yes] [run options] | check [LANE...] | merge [--no-checks] [--no-derive] [--accept-t3 LANE]... [--setup 'CMD']... [--into-default] [--finish] [MANIFEST] [LANE...]  (the gate installs deps with the same derived setup as run unless --setup or --no-derive) | publish [--dry-run] [--no-checks] [--no-derive] [--setup 'CMD']... [--base BRANCH] [LANE...] | drop LANE --yes [--force] | clean [--force]" >&2; exit 2 ;;
esac
