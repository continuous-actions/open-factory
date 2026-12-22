#!/usr/bin/env bash
# Run a command inside an OS-level sandbox (bubblewrap or Docker): read-only system, the project directory the only writable
# place, no home directory, no ~/.ssh ~/.aws ~/.config/gcloud, no docker socket, optionally no network.
# Usage: scripts/factory-sandbox.sh [--engine auto|docker|bwrap] [--net none|default] [--env NAME]... [--guards ro|rw]
#          [--image IMAGE] [--project DIR] [--bin DIR]... [--ro DIR]... [--no-mask-secrets] [--mask GLOB]... [--minimal-root] [--git-readonly] [--dry-run] -- CMD [ARG...]
#   e.g. scripts/factory-sandbox.sh --net none -- bash scripts/factory-run.sh "fix the bug" --tool claude
# --dry-run prints the exact engine command (shell-quoted) and runs nothing; it does not need the engine installed
# when --engine is given. --env NAME passes that one host variable through (the environment is otherwise empty apart from
# PATH, HOME, TERM, LANG); values never appear on a command line (bwrap inherits them from this script's environment, docker uses
# -e NAME). --guards ro (default) mounts the factory's own files (.claude .agents scripts AGENTS.md CLAUDE.md .github .codex .cursor
# .gemini .mcp.json GEMINI.md rules-src, the protective children of .factory and .open-factory, .git/hooks .git/config .git/info) read-only inside the project,
# so a sandboxed agent cannot rewrite the guards that run outside it. A guard path that is a symlink is refused. --image sets the Docker image (default $OPEN_FACTORY_SANDBOX_IMAGE
# or a default picked from the project: node:22-slim for package.json, python:3.12-slim for pyproject.toml/requirements*.txt,
# golang:1.23 for go.mod, maven:3-eclipse-temurin-21 for pom.xml, else ubuntu:24.04; it must contain the tools CMD needs).
# Secret masking (default on): secret-looking files inside the project (.env and .env.* but not .env.example/.sample/.template,
# *.pem, *.env, the exact SSH key names id_rsa id_dsa id_ecdsa id_ed25519, .pypirc, .netrc, the exact names credentials credentials.json credentials.db, files under .aws; .npmrc is not masked by default (use --mask .npmrc); depth <= 8 (a WARNING counts deeper ones), node_modules, .git, site-packages, .tox and .nox skipped; cacert.pem, cert.pem and ca-bundle*.pem are never masked by default) are hidden by
# binding an empty read-only file over them, so the agent reads an empty file. --no-mask-secrets turns that off; --mask GLOB adds a pattern
# (a name glob such as '*.p12', or a path glob such as 'config/*.key'; searched to depth 24; exit 2 when a --mask matches nothing). --dry-run lists the masked paths. See docs/sandbox.md for what this does and does not protect.
# --minimal-root (bwrap only; recommended): bind only /usr /bin /sbin /lib /lib64 and a short list of /etc files (not /opt) instead of the whole
# host root, so the rest of the host filesystem (/mnt /media /srv /var, other /etc files) is not readable. Default stays --ro-bind / /.
# Also masked: .envrc, secrets.{env,json,yaml,yml,toml}, *.key *.p12 *.pfx *.keystore, (git-tracked files are never masked, only warned about; --mask still forces), .git-credentials,
# .docker/config.json. A WARNING lists secret-looking config files that stay unmasked (add --mask). .envrc is a guard; .direnv stays writable (direnv layout writes there).
# --git-readonly: mount the whole .git directory read-only (for read-only investigation: git add/commit/checkout/branch then fail inside).
# Without it .git/refs and .git/objects stay writable: a sandboxed agent can forge branches, so never trust local branch state from a run.
# --bin DIR binds only that directory (read-only) and prepends it to the PATH of the sandboxed command (not of this launcher); --ro DIR binds
# one more directory read-only without touching PATH (a tool in /opt/x/bin that needs /opt/x/lib gets --bin /opt/x/bin --ro /opt/x/lib).
# As root on a project owned by another user, bwrap starts under setpriv as that owner so the project is writable and git works.
# Bash 3.2 compatible. Exit 2 on a usage error or when no engine is available; otherwise the command's own exit code.
set -u
orig_args=("$@")
die() { echo "factory-sandbox: $*" >&2; exit 2; }
have() { command -v "$1" >/dev/null 2>&1; }
usage() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; }

engine=auto; net=none; guards=ro; dry=0; image=${OPEN_FACTORY_SANDBOX_IMAGE:-}; proj=""
gitro=0; minroot=0; envs=(); mask=1; masks=(); bins=(); ros=(); maskf=""
while [ $# -gt 0 ]; do
  case "$1" in
    --engine) [ $# -ge 2 ] || die "--engine needs a value"; engine=$2; shift 2;;
    --net) [ $# -ge 2 ] || die "--net needs a value"; net=$2; shift 2;;
    --guards) [ $# -ge 2 ] || die "--guards needs a value"; guards=$2; shift 2;;
    --image) [ $# -ge 2 ] || die "--image needs a value"; image=$2; shift 2;;
    --project) [ $# -ge 2 ] || die "--project needs a value"; proj=$2; shift 2;;
    --env) [ $# -ge 2 ] || die "--env needs a variable name"; envs+=("$2"); shift 2;;
    --bin) [ $# -ge 2 ] || die "--bin needs a directory"; [ -d "$2" ] || die "--bin: not a directory: $2"; case "$2" in /*[[:space:]]*|/*:*|/*,*) die "--bin path must not contain spaces, colons or commas";; /*) ;; *) die "--bin needs an absolute path";; esac; bins+=("$2"); shift 2;;
    --ro) [ $# -ge 2 ] || die "--ro needs a directory"; [ -d "$2" ] || die "--ro: not a directory: $2"; case "$2" in /*[[:space:]]*|/*:*|/*,*) die "--ro path must not contain spaces, colons or commas";; /*) ;; *) die "--ro needs an absolute path";; esac; ros+=("$2"); shift 2;;
    --no-mask-secrets) mask=0; shift;;
    --mask) [ $# -ge 2 ] || die "--mask needs a glob"; case "$2" in ''|*$'\n'*|/*|*..*) die "--mask takes a relative name or path glob inside the project, not '$2'";; esac; masks+=("$2"); shift 2;;
    --minimal-root) minroot=1; shift;;
    --git-readonly) gitro=1; shift;;
    --dry-run) dry=1; shift;;
    -h|--help) usage; exit 0;;
    --) shift; break;;
    *) die "unknown option: $1 (use -- before the command)";;
  esac
done
[ $# -gt 0 ] || die "no command given (usage: factory-sandbox.sh [options] -- CMD...)"
case "$engine" in auto|docker|bwrap) ;; *) die "--engine must be auto, docker or bwrap";; esac
case "$net" in none|default) ;; *) die "--net must be none or default";; esac
[ "$minroot" = 0 ] || [ "$engine" != docker ] || die "--minimal-root is for bwrap only (Docker already sees only its image and the project)"
case "$guards" in ro|rw) ;; *) die "--guards must be ro or rw";; esac
case "${image:-x}" in -*) die "--image must not start with '-' (it would be read as a docker option): $image";; esac
for e in ${envs[@]+"${envs[@]}"}; do
  case "$e" in HOME|PATH|TERM|LANG) die "--env $e: the sandbox sets $e itself";; esac
  case "$e" in ''|[0-9]*|*[!A-Za-z0-9_]*) die "--env takes a variable name, not '$e'";; esac
done

if [ -z "$proj" ]; then proj=$(git rev-parse --show-toplevel 2>/dev/null || pwd); fi
proj=$(CDPATH= cd -P -- "$proj" 2>/dev/null && pwd -P) || die "project directory not found"
home=$(CDPATH= cd -P -- "${HOME:-/nonexistent}" 2>/dev/null && pwd -P || printf '%s' "${HOME:-/nonexistent}")
case "$proj" in
  /) die "refusing to mount / as the project";;
  /run|/run/*|/var/run|/var/run/*|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*) die "refusing: the project ($proj) is under a system runtime directory (/run /proc /sys /dev), which the sandbox hides or must not expose";;
  "$home") die "refusing to mount your home directory ($home) as the project; run from a project directory";;
esac
case "$home/" in "$proj"/*) die "refusing: the project ($proj) contains your home directory ($home)";; esac
case "$proj" in *[[:space:]]*|*:*|*,*) die "project path must not contain spaces, colons or commas: $proj";; esac
for s in "$home/.ssh" "$home/.aws" "$home/.config/gcloud" "$home/.kube" "$home/.docker" "$home/.gnupg"; do
  case "$s/" in "$proj"/*) die "refusing: the project ($proj) contains $s";; esac
done

if [ "$engine" = auto ]; then
  if have bwrap; then engine=bwrap; elif have docker; then engine=docker
  else die "no sandbox engine found: install bubblewrap (bwrap) or Docker, or run without the sandbox (not recommended for untrusted work). See docs/sandbox.md"; fi
elif [ "$dry" = 0 ] && ! have "$engine"; then
  die "engine '$engine' is not installed. Install it or use --engine auto. See docs/sandbox.md"
fi

[ "$minroot" = 0 ] || [ "$engine" = bwrap ] || die "--minimal-root is for bwrap only (Docker already sees only its image and the project)"

# default image (docker only; an explicit --image or OPEN_FACTORY_SANDBOX_IMAGE wins)
if [ -z "$image" ]; then
  if [ -e "$proj/package.json" ]; then image=node:22-slim
  elif [ -e "$proj/pyproject.toml" ] || ls "$proj"/requirements*.txt >/dev/null 2>&1; then image=python:3.12-slim
  elif [ -e "$proj/go.mod" ]; then image=golang:1.23
  elif [ -e "$proj/pom.xml" ]; then image=maven:3-eclipse-temurin-21
  else image=ubuntu:24.04; fi
fi

# secret masking: files found in the project tree that get /dev/null bound over them (see the header)
mpaths=(); tracked_skip=(); tracked=""
explicit_mask() { # explicit_mask <rel>: true when a user --mask glob names this file
  local m; for m in ${masks[@]+"${masks[@]}"}; do
    case "$m" in */*) case "$1" in ${m#./}) return 0;; esac;; *) case "${1##*/}" in $m) return 0;; esac;; esac
  done; return 1
}
if [ "$mask" = 1 ] && have git && [ -e "$proj/.git" ]; then
  tracked=$'\n'$(git -c safe.directory="$proj" -C "$proj" ls-files 2>/dev/null)$'\n'
fi
# CA bundles are public certificate material a build needs: *.pem matches them, so exempt them (like the secret-guard hook's key_guard)
ca_bundle() { case "${1##*/}" in cacert.pem|cert.pem|ca-bundle*.pem) return 0;; esac; return 1; }
FPRUNE=(\( -name node_modules -o -name .git -o -name site-packages -o -name .tox -o -name .nox \) -prune -o)
if [ "$mask" = 1 ] || [ ${#masks[@]} -gt 0 ]; then
  fargs=(); uargs=()
  if [ "$mask" = 1 ]; then
    fargs+=(-name .env -o -name '.env.*' -o -name '*.pem' -o -name id_rsa -o -name id_dsa -o -name id_ecdsa -o -name id_ed25519 -o -name '*.env' -o -name .pypirc -o -name .netrc -o -name credentials -o -name credentials.json -o -name credentials.db -o -path '*/.aws/*'
         -o -name .envrc -o -name 'secrets.env' -o -name 'secrets.json' -o -name 'secrets.yaml' -o -name 'secrets.yml' -o -name 'secrets.toml'
         -o -name '*.key' -o -name '*.p12' -o -name '*.pfx' -o -name '*.keystore' -o -name .git-credentials -o -path '*/.docker/config.json')
  fi
  for m in ${masks[@]+"${masks[@]}"}; do
    [ ${#uargs[@]} -gt 0 ] && uargs+=(-o)
    case "$m" in */*) uargs+=(-path "$proj/${m#./}");; *) uargs+=(-name "$m");; esac
  done
  add_mask() { # add_mask <abs file> <explicit 0|1>
    local mf=$1 ex=$2 mrel
    mrel=${mf#"$proj"/}
    case " ${mpaths[*]-} " in *" $mrel "*) return 0;; esac
    if [ "$ex" = 0 ]; then
      case "$mrel" in *.example|*.sample|*.template) return 0;; esac
      ca_bundle "$mrel" && return 0
      # git-tracked files are source, not local secrets: never hidden by a default pattern (an explicit --mask still wins); warned instead
      if [ -n "${tracked:-}" ] && ! explicit_mask "$mrel" && case "$tracked" in *$'\n'"$mrel"$'\n'*) true;; *) false;; esac; then tracked_skip+=("$mrel"); return 0; fi
    fi
    if [ "$engine" = docker ]; then
      case "$mrel" in *[[:space:]]*|*:*|*,*) die "cannot mask $mrel: docker mount paths must not contain spaces, colons or commas (rename it or use --engine bwrap)";; esac
    fi
    case "$mrel" in *$'\n'*) die "cannot mask a path with a newline in it";; esac
    mpaths+=("$mrel")
  }
  if [ ${#fargs[@]} -gt 0 ]; then
    while IFS= read -r -d '' mf; do add_mask "$mf" 0
    done < <(PATH=/usr/bin:/bin find "$proj" -maxdepth 8 "${FPRUNE[@]}" -type f \( "${fargs[@]}" \) -print0 2>/dev/null | PATH=/usr/bin:/bin LC_ALL=C sort -z)
  fi
  # user --mask globs are searched deeper (depth 24) and each one must match something, so a typo or a wrong path is not silently ignored
  for m in ${masks[@]+"${masks[@]}"}; do
    case "$m" in */*) one=(-path "$proj/${m#./}");; *) one=(-name "$m");; esac
    nm=0
    while IFS= read -r -d '' mf; do add_mask "$mf" 1; nm=$((nm+1))
    done < <(PATH=/usr/bin:/bin find "$proj" -maxdepth 24 \( -name node_modules -o -name .git \) -prune -o -type f \( "${one[@]}" \) -print0 2>/dev/null | PATH=/usr/bin:/bin LC_ALL=C sort -z)
    [ "$nm" -gt 0 ] || die "--mask '$m' matches no regular file in the project (depth <= 24, .git and node_modules skipped): fix the glob or drop it"
  done
fi

# WARNING: secret files deeper than the mask depth (8) are not masked: count them (bounded search down to depth 16) and say so
if [ "$mask" = 1 ] && [ ${#fargs[@]} -gt 0 ]; then
  deepn=0
  while IFS= read -r -d '' df; do
    case "${df##*/}" in *.example|*.sample|*.template) continue;; esac
    ca_bundle "$df" && continue
    drel=${df#"$proj"/}; case " ${mpaths[*]-} " in *" $drel "*) continue;; esac; dslash=${drel//[!\/]/}
    [ "${#dslash}" -ge 8 ] || continue   # 8 slashes = depth 9 or deeper (-mindepth would stop find pruning node_modules/.venv at the top)
    deepn=$((deepn+1))
  done < <(PATH=/usr/bin:/bin find "$proj" -maxdepth 16 "${FPRUNE[@]}" -type f \( "${fargs[@]}" \) -print0 2>/dev/null)
  if [ "$deepn" -gt 0 ]; then
    printf 'factory-sandbox: WARNING: %s secret-looking file(s) deeper than 8 directory levels are NOT masked and stay readable in the sandbox (the mask scan stops at depth 8). Move them up, or add --mask PATH_GLOB for each (--mask searches down to depth 24).\n' "$deepn" >&2
  fi
fi

# WARNING: secret-looking config files that are NOT masked (name says secret/token/password/credential/apikey + a config extension)
if [ "$mask" = 1 ]; then
  cands=("${tracked_skip[@]+"${tracked_skip[@]}"}")
  while IFS= read -r -d '' cf; do
    crel=${cf#"$proj"/}
    case "$crel" in *.example|*.sample|*.template) continue;; esac
    case " ${mpaths[*]-} " in *" $crel "*) continue;; esac
    case " ${cands[*]-} " in *" $crel "*) continue;; esac
    cands+=("$crel")
  done < <(find "$proj" -maxdepth 8 "${FPRUNE[@]}" -type f \( -iname '*secret*' -o -iname '*token*' -o -iname '*password*' -o -iname '*credential*' -o -iname '*apikey*' -o -iname '*api_key*' -o -iname '*api-key*' \) \( -iname '*.env' -o -iname '*.json' -o -iname '*.yaml' -o -iname '*.yml' -o -iname '*.toml' -o -iname '*.ini' -o -iname '*.cfg' -o -iname '*.conf' -o -iname '*.properties' -o -iname '*.txt' -o -iname '*.xml' \) -print0 2>/dev/null | LC_ALL=C sort -z)
  if [ ${#cands[@]} -gt 0 ]; then
    printf 'factory-sandbox: WARNING: %s secret-looking file(s) are NOT masked and stay readable in the sandbox:' "${#cands[@]}" >&2
    for g in "${cands[@]}"; do printf ' %q' "$g" >&2; done
    printf '\nfactory-sandbox: add --mask NAME_OR_PATH for any that hold real secrets (repeatable).\n' >&2
  fi
fi

# preflight: mixed ownership. The sandbox runs as one uid (the invoking user; as root on a foreign-owned project, the project owner;
# Docker: the invoking user, or 1000 for root). A project dir or a .git that uid cannot write makes every write (and git add/commit)
# fail inside with a bare "Permission denied", so say so up front and give the fix.
runuid=$(id -u 2>/dev/null || echo 1000)
if [ "$engine" = bwrap ] && [ "$runuid" = 0 ]; then
  pu=$(stat -c '%u' "$proj" 2>/dev/null || stat -f '%u' "$proj" 2>/dev/null || echo 0); case "$pu" in ''|*[!0-9]*) pu=0;; esac
  runuid=$pu
elif [ "$engine" = docker ] && [ "$runuid" = 0 ]; then runuid=1000; fi
can_write() { # can_write <dir> <uid>: would uid be able to create files in dir (owner or other write bit; group is not modelled)
  local d=$1 u=$2 ou mode
  [ "$u" = 0 ] && return 0
  if [ "$u" = "$(id -u 2>/dev/null)" ]; then [ -w "$d" ]; return; fi
  ou=$(stat -c '%u' "$d" 2>/dev/null || stat -f '%u' "$d" 2>/dev/null) || return 0
  mode=$(stat -c '%a' "$d" 2>/dev/null || stat -f '%Lp' "$d" 2>/dev/null) || return 0
  if [ "$ou" = "$u" ]; then case "$mode" in [2367]??|?[2367]??) return 0;; esac; return 1; fi
  case "$mode" in *[2367]) return 0;; esac
  return 1
}
badw=()
gitd="$proj/.git"
if [ -f "$proj/.git" ]; then # a worktree or submodule: .git is a file "gitdir: PATH"
  gl=$(sed -n 's/^gitdir: *//p' "$proj/.git" 2>/dev/null | head -n1)
  case "$gl" in '') gitd="";; /*) gitd=$gl;; *) gitd="$proj/$gl";; esac
fi
for pd in "$proj" ${gitd:+"$gitd" "$gitd/objects" "$gitd/refs"}; do
  [ -d "$pd" ] && [ ! -L "$pd" ] || continue
  can_write "$pd" "$runuid" || badw+=("$pd")
done
# nested entries (loose objects, ref files) owned by someone else are the usual leftover of a sudo git run: sample up to 5
if [ "$runuid" != 0 ] && [ -n "$gitd" ] && [ -d "$gitd" ] && [ ! -L "$gitd" ]; then
  for pd in $(find "$gitd/objects" "$gitd/refs" -maxdepth 3 ! -user "$runuid" 2>/dev/null | head -n 5); do
    case " ${badw[*]-} " in *" $pd "*) continue;; esac
    badw+=("$pd")
  done
fi
if [ ${#badw[@]} -gt 0 ]; then
  printf 'factory-sandbox: WARNING: the sandbox runs as uid %s, which cannot write to:' "$runuid" >&2
  for pd in "${badw[@]}"; do printf ' %q (owner uid %s)' "$pd" "$(stat -c '%u' "$pd" 2>/dev/null || stat -f '%u' "$pd" 2>/dev/null || echo '?')" >&2; done
  printf '\nfactory-sandbox: writes there (and git add/commit/checkout) will fail inside the sandbox with "Permission denied". Fix the ownership first, e.g.: sudo chown -R %s %q\n' "$runuid" "$proj" >&2
fi

# guard paths (read-only inside the project unless --guards rw). A guard that is a symlink, or that resolves outside the project,
# is refused: binding it would protect the link target (or nothing) and leave the real path writable.
gpaths=()
gadd() { # gadd <path relative to the project>
  local rel=$1 d r par
  [ -L "$proj/$rel" ] && die "refusing: guard path $rel is a symlink (replace it with a real file or directory, or use --guards rw)"
  [ -e "$proj/$rel" ] || return 0
  case " ${mpaths[*]-} " in *" $rel "*) return 0;; esac   # already bound to the empty mask file (a duplicate mount point is an error in Docker)
  case "$rel" in *[[:space:]]*|*:*|*,*) die "guard path must not contain spaces, colons or commas: $rel";; esac
  case "$rel" in */*) par=/${rel%/*};; *) par="";; esac
  d=$(CDPATH= cd -P -- "$proj$par" 2>/dev/null && pwd -P) || die "cannot resolve guard path $rel"
  r="$d/${rel##*/}"
  [ "$r" = "$proj/$rel" ] || die "refusing: guard path $rel resolves outside the project ($r)"
  gpaths+=("$rel")
}
placeholders=(); gdirs=""
if [ "$guards" = ro ]; then
  for g in .claude .agents scripts AGENTS.md CLAUDE.md .github .codex .cursor .gemini .vscode .devcontainer .envrc \
           .cargo .githooks .husky .mcp.json GEMINI.md .cursorrules .gitattributes .gitmodules rules-src; do gadd "$g"; done
  # .factory and .open-factory are NOT bound as a whole: the runner needs .factory/runs and .factory/lanes writable. Only the
  # protective children that exist are read-only (a missing one cannot be bound; create it before the run).
  for g in .factory/memory .factory/stack.conf .factory/STOP .open-factory/audit .open-factory/audit.enabled .open-factory/risk-tiers.conf \
           .open-factory/trust .open-factory/manifest.json .open-factory/strict-shell; do gadd "$g"; done
  [ -L "$proj/.factory" ] && die "refusing: guard path .factory is a symlink"
  [ -L "$proj/.open-factory" ] && die "refusing: guard path .open-factory is a symlink"
  if [ -d "$proj/.factory" ] && [ ! -d "$proj/.factory/runs" ] && [ "$dry" = 0 ]; then
    mkdir -p "$proj/.factory/runs" || die "cannot create .factory/runs"
    # created by root on a project owned by someone else, the directory would be unwritable for the sandbox user: give it to the owner
    if [ "$(id -u 2>/dev/null)" = 0 ]; then chown "$(stat -c '%u:%g' "$proj/.factory" 2>/dev/null || stat -f '%u:%g' "$proj/.factory" 2>/dev/null || echo 0:0)" "$proj/.factory/runs" 2>/dev/null || true; fi
  fi
  # git: hooks, config and info of the repository. .git is a directory, or a file (worktree) pointing at a git dir that may
  # live inside the project; a git dir outside the project is already read-only (the rest of the host is mounted read-only).
  [ -d "$proj/.git" ] && gdirs=".git"
  [ -f "$proj/.git" ] && gadd .git
  if [ -e "$proj/.git" ] && have git; then
    for gd in "$(git -c safe.directory="$proj" -C "$proj" rev-parse --absolute-git-dir 2>/dev/null)" "$(git -c safe.directory="$proj" -C "$proj" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"; do
      case "$gd" in "$proj"/*) rel=${gd#"$proj"/}; case " $gdirs " in *" $rel "*) ;; *) gdirs="$gdirs $rel";; esac;; esac
    done
  fi
  [ -L "$proj/.git" ] && die "refusing: guard path .git is a symlink"
  for gd in $gdirs; do
    case "$gd" in */worktrees/*) ;; *)
      for x in commondir config.worktree; do [ -e "$proj/$gd/$x" ] && die "refusing: $gd/$x exists in a non-worktree git dir (it redirects git to another repository's hooks and config); remove it"; done;;
    esac
    for g in hooks config info; do gadd "$gd/$g"; done
    # a missing hooks dir is protected too (otherwise the agent creates one that runs on the next host-side git command)
    [ -e "$proj/$gd/hooks" ] || [ -L "$proj/$gd/hooks" ] || [ "$gitro" = 1 ] || placeholders+=("$gd/hooks")
  done
fi
if [ "$gitro" = 1 ] && [ "$guards" != ro ]; then
  # --git-readonly with --guards rw: the git dir must still be found when .git is a file pointing at a git dir inside the project
  [ -d "$proj/.git" ] && gdirs=".git"
  [ -f "$proj/.git" ] && gadd .git
  if [ -e "$proj/.git" ] && have git; then
    for gd in "$(git -c safe.directory="$proj" -C "$proj" rev-parse --absolute-git-dir 2>/dev/null)" "$(git -c safe.directory="$proj" -C "$proj" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"; do
      case "$gd" in "$proj"/*) rel=${gd#"$proj"/}; case " $gdirs " in *" $rel "*) ;; *) gdirs="$gdirs $rel";; esac;; esac
    done
  fi
fi
[ "$gitro" = 0 ] || [ -n "$gdirs" ] || [ ! -d "$proj/.git" ] || gdirs=".git"
# mask file: an empty regular file (chmod 444), so reads give empty content (not EACCES like /dev/null as a char device can on some engines)
maskfile=/dev/null
if [ ${#mpaths[@]} -gt 0 ]; then
  if [ "$dry" = 1 ]; then maskfile="${TMPDIR:-/tmp}/factory-sandbox-mask.DRYRUN"
  else maskfile=$(mktemp "${TMPDIR:-/tmp}/factory-sandbox-mask.XXXXXX") || die "cannot create a temporary file"; chmod 444 "$maskfile"; trap 'rm -f "$maskfile"; rm -rf "${emptyd:-}"' EXIT; fi
  case "$maskfile" in *[[:space:]]*|*:*|*,*) die "temporary file path must not contain spaces, colons or commas: $maskfile";; esac
fi
emptyd=""
if [ ${#placeholders[@]} -gt 0 ]; then
  if [ "$dry" = 1 ]; then emptyd="${TMPDIR:-/tmp}/factory-sandbox-empty.DRYRUN"
  else emptyd=$(mktemp -d "${TMPDIR:-/tmp}/factory-sandbox-empty.XXXXXX") || die "cannot create a temporary directory"; chmod 755 "$emptyd"; trap 'rm -f "$maskfile"; rm -rf "$emptyd"' EXIT; fi
  case "$emptyd" in *[[:space:]]*|*:*|*,*) die "temporary directory path must not contain spaces, colons or commas: $emptyd";; esac
fi
cmd=(); childpath=""
if [ "$engine" = bwrap ]; then
  # the environment is cleared by this script, not by --clearenv + --setenv: --env values must never be on a command line
  # (visible in /proc/*/cmdline and ps). bwrap inherits PATH HOME TERM LANG and the named --env variables.
  cmd=(bwrap --unshare-all --die-with-parent --new-session)
  [ "$net" = default ] && cmd+=(--share-net)
  # running as root on a project owned by another user: a root-mapped user namespace shows that owner as nobody inside, so the project is
  # read-only and git refuses it ("dubious ownership"; --uid/--gid cannot map a second host uid). Drop to the project owner (never to
  # root) before bwrap starts, so the sandbox runs as the owner and sees the project as its own.
  if [ "$(id -u 2>/dev/null)" = 0 ]; then
    powner=$(stat -c '%u:%g' "$proj" 2>/dev/null || stat -f '%u:%g' "$proj" 2>/dev/null || echo 0:0)
    case "$powner" in 0:*|'') ;;
      [0-9]*:[0-9]*)
        have setpriv || die "running as root on a project owned by uid ${powner%%:*}: the sandbox would see it read-only (git 'dubious ownership'). Install setpriv (util-linux), run as the project owner, or chown the project to root"
        cmd=(setpriv --reuid "${powner%%:*}" --regid "${powner##*:}" --clear-groups "${cmd[@]}");;
    esac
  fi
  if [ "$minroot" = 1 ]; then
    for d in /usr /bin /sbin /lib /lib64 /lib32 /libx32; do
      if [ -L "$d" ]; then cmd+=(--symlink "$(readlink "$d")" "$d"); elif [ -d "$d" ]; then cmd+=(--ro-bind "$d" "$d"); fi
    done
    for d in resolv.conf ssl pki crypto-policies os-release ca-certificates passwd group hosts nsswitch.conf alternatives ld.so.cache ld.so.conf ld.so.conf.d localtime; do
      [ -e "/etc/$d" ] && cmd+=(--ro-bind "/etc/$d" "/etc/$d")
    done
    # /opt is not exposed (its listing shows the host's installed tools); a --bin DIR under /opt is bound on its own below
  else
    cmd+=(--ro-bind / /)
  fi
  cmd+=(--dev /dev --proc /proc --tmpfs /tmp --tmpfs /var/tmp)
  # hide every home directory, then recreate an empty $HOME; the project is bound back on top afterwards
  for d in /home /root /Users; do [ -d "$d" ] && cmd+=(--tmpfs "$d"); done
  case "$home" in /home/*|/root|/root/*|/Users/*) ;; *) cmd+=(--tmpfs "$home");; esac
  cmd+=(--dir "$home")
  # runtime state: /run holds the docker/podman sockets, the system D-Bus socket, per-user sockets (/run/user/UID: session bus,
  # ssh-agent, gpg-agent, pipewire, keyring) and mounted secrets. Replace it with an empty tmpfs and mask the well-known entries
  # explicitly, also under /var/run (usually a symlink to /run) and $XDG_RUNTIME_DIR wherever it is.
  cmd+=(--tmpfs /run --tmpfs /run/user --tmpfs /run/secrets --ro-bind /dev/null /run/dbus/system_bus_socket)
  if [ -d /var/run ] && [ ! -L /var/run ]; then cmd+=(--tmpfs /var/run/secrets); fi
  case "${XDG_RUNTIME_DIR:-}" in
    /*[[:space:]]*|/*:*|/*,*) ;;
    /*) if [ -d "$XDG_RUNTIME_DIR" ]; then
          case "$proj/" in "$XDG_RUNTIME_DIR"/*) die "refusing: the project ($proj) is inside XDG_RUNTIME_DIR ($XDG_RUNTIME_DIR)";; esac
          cmd+=(--tmpfs "$XDG_RUNTIME_DIR")
        fi;;
  esac
  cmd+=(--bind "$proj" "$proj")
  [ "$gitro" = 0 ] || for g in $gdirs; do cmd+=(--ro-bind "$proj/$g" "$proj/$g"); done
  for g in ${gpaths[@]+"${gpaths[@]}"}; do cmd+=(--ro-bind "$proj/$g" "$proj/$g"); done
  for g in ${placeholders[@]+"${placeholders[@]}"}; do cmd+=(--ro-bind "$emptyd" "$proj/$g"); done
  for g in ${mpaths[@]+"${mpaths[@]}"}; do cmd+=(--ro-bind "$maskfile" "$proj/$g"); done
  for b in ${bins[@]+"${bins[@]}"}; do cmd+=(--ro-bind "$b" "$b"); done
  for b in ${ros[@]+"${ros[@]}"}; do cmd+=(--ro-bind "$b" "$b"); done
  # the extended PATH is for the sandboxed command only (bwrap --setenv PATH below); the launcher (and the lookup of bwrap/setpriv) keeps its own PATH
  [ ${#bins[@]} -eq 0 ] || childpath="$(IFS=:; echo "${bins[*]}"):${PATH:-/usr/local/bin:/usr/bin:/bin}"
  [ -z "$childpath" ] || cmd+=(--setenv PATH "$childpath")
  cmd+=(--chdir "$proj" --setenv HOME "$home")
  cmd+=(-- "$@")
  passed=()
  for e in ${envs[@]+"${envs[@]}"}; do [ -n "${!e+x}" ] && passed+=("$e"); done
else
  uid=$(id -u 2>/dev/null || echo 1000); gid=$(id -g 2>/dev/null || echo 1000)
  [ "$uid" != 0 ] || { uid=1000; gid=1000; }   # never run as root inside, even when the host user is root
  cmd=(docker run --rm -i --read-only --cap-drop ALL --security-opt no-new-privileges --pids-limit 512
       --user "$uid:$gid" --network "$([ "$net" = none ] && echo none || echo bridge)"
       --tmpfs /tmp:rw,nosuid,size=512m --tmpfs /home/sandbox:rw,nosuid,uid="$uid",gid="$gid",size=512m
       -e HOME=/home/sandbox -e TERM="${TERM:-dumb}" -e LANG="${LANG:-C.UTF-8}"
       -v "$proj:/work:rw" -w /work)
  [ "$gitro" = 0 ] || for g in $gdirs; do cmd+=(-v "$proj/$g:/work/$g:ro"); done
  for g in ${gpaths[@]+"${gpaths[@]}"}; do cmd+=(-v "$proj/$g:/work/$g:ro"); done
  for g in ${placeholders[@]+"${placeholders[@]}"}; do cmd+=(-v "$emptyd:/work/$g:ro"); done
  for g in ${mpaths[@]+"${mpaths[@]}"}; do cmd+=(-v "$maskfile:/work/$g:ro"); done
  for b in ${bins[@]+"${bins[@]}"}; do cmd+=(-v "$b:$b:ro"); done
  for b in ${ros[@]+"${ros[@]}"}; do cmd+=(-v "$b:$b:ro"); done
  [ ${#bins[@]} -eq 0 ] || cmd+=(-e "PATH=$(IFS=:; echo "${bins[*]}"):/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
  for e in ${envs[@]+"${envs[@]}"}; do [ -n "${!e+x}" ] && cmd+=(-e "$e"); done   # -e NAME copies the host value without printing it
  [ -t 0 ] && [ -t 1 ] && cmd+=(-t)
  cmd+=("$image" "$@")
fi

if [ "$dry" = 1 ]; then
  printf '%q ' "${cmd[@]}"; printf '\n'
  if [ ${#mpaths[@]} -gt 0 ]; then printf '# masked secret files (%s, bound to an empty read-only file):' "${#mpaths[@]}"; for g in "${mpaths[@]}"; do printf ' %q' "$g"; done; printf '\n'
  elif [ "$mask" = 1 ]; then printf '# masked secret files: none found\n'; else printf '# secret masking off (--no-mask-secrets)\n'; fi
  if [ "$engine" = bwrap ]; then
    if [ "$minroot" = 1 ]; then printf '# root: minimal (only /usr /bin /sbin /lib*, and the listed /etc files are visible; /opt is hidden)\n'
    else printf '# root: the whole host filesystem, read-only (add --minimal-root to expose only system directories)\n'; fi
    printf '# environment (values not shown): PATH HOME TERM LANG%s\n' "$(for e in ${passed[@]+"${passed[@]}"}; do printf ' %s' "$e"; done)"
  fi
  exit 0
fi
if [ "$engine" = bwrap ]; then
  # keep only PATH HOME TERM LANG and the --env names in this process; bwrap and the sandbox inherit exactly that
  keep=" PATH HOME TERM LANG ${passed[*]+${passed[*]}} "
  reexec=${_FACTORY_SANDBOX_REEXEC:-}
  for v in $(compgen -A function); do case "$v" in die|have|usage|gadd|snap|hooks_sig) ;; *) unset -f "$v" 2>/dev/null;; esac; done   # exported functions travel in the environment too
  for v in $(compgen -e); do case "$keep" in *" $v "*) ;; *) unset "$v" 2>/dev/null;; esac; done
  export HOME="$home" PATH="${PATH:-/usr/local/bin:/usr/bin:/bin}" TERM="${TERM:-dumb}" LANG="${LANG:-C.UTF-8}"
  # airtight check: bash cannot unset a variable whose name is not a valid identifier (db.password) and passes it on. Verify with
  # env -0; if anything else is left, re-exec under env -u NAME for each leftover (names only on the command line, values never).
  if env -0 >/dev/null 2>&1; then
    leftover=()
    while IFS= read -r -d '' kv; do
      n=${kv%%=*}
      case "$keep" in *" $n "*) ;; *) case "$n" in _|SHLVL|PWD|OLDPWD) ;; *) leftover+=("$n");; esac;; esac   # bash manages these four itself
    done < <(env -0)
    if [ ${#leftover[@]} -gt 0 ]; then
      [ "$reexec" = 1 ] && die "cannot clean the environment (still holds: ${leftover[*]})"
      uargs=(); for n in "${leftover[@]}"; do uargs+=(-u "$n"); done
      rm -f "$maskfile" 2>/dev/null; [ -z "$emptyd" ] || rm -rf "$emptyd"; trap - EXIT
      exec env "${uargs[@]}" _FACTORY_SANDBOX_REEXEC=1 bash "$0" "${orig_args[@]}"
    fi
  fi
fi
# git-dir integrity: the engine runs as a child (not exec) so the files that redirect git can be checked after it exits.
hooks_sig() { [ -d "$1" ] && (cd "$1" 2>/dev/null && { PATH=/usr/bin:/bin find . -mindepth 1 2>/dev/null | PATH=/usr/bin:/bin LC_ALL=C sort; PATH=/usr/bin:/bin find . -mindepth 1 -type f -exec cksum {} + 2>/dev/null | PATH=/usr/bin:/bin LC_ALL=C sort; }); return 0; }
snap() {
  local gd
  for gd in $gdirs; do
    printf '%s %s %s [%s]\n' "$gd" "$([ -e "$proj/$gd/commondir" ] && echo 1 || echo 0)" "$([ -e "$proj/$gd/config.worktree" ] && echo 1 || echo 0)" "$(hooks_sig "$proj/$gd/hooks" | PATH=/usr/bin:/bin cksum)"
  done
  [ -f "$proj/.git" ] && PATH=/usr/bin:/bin cksum < "$proj/.git"
  return 0
}
before=""; [ "$guards" = ro ] && before=$(snap)
"${cmd[@]}"; rc=$?
if [ "$guards" = ro ]; then
  after=$(snap)
  if [ "$before" != "$after" ]; then
    echo "factory-sandbox: ERROR: the git directory changed during the run (.git/commondir, .git/config.worktree, the hooks directory or the .git file). Treat this run as hostile: inspect .git before running any git command on the host." >&2
    exit 4
  fi
fi
exit "$rc"
