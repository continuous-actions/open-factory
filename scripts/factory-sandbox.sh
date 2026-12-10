#!/usr/bin/env bash
# Run a command inside an OS-level sandbox (bubblewrap or Docker): read-only system, the project directory the only writable
# place, no home directory, no ~/.ssh ~/.aws ~/.config/gcloud, no docker socket, optionally no network.
# Usage: scripts/factory-sandbox.sh [--engine auto|docker|bwrap] [--net none|default] [--env NAME]... [--guards ro|rw]
#          [--image IMAGE] [--project DIR] [--dry-run] -- CMD [ARG...]
#   e.g. scripts/factory-sandbox.sh --net none -- bash scripts/factory-run.sh "fix the bug" --tool claude
# --dry-run prints the exact engine command (shell-quoted, one per line) and runs nothing; it does not need the engine installed
# when --engine is given. --env NAME passes that one host variable through (the environment is otherwise empty apart from
# PATH, HOME, TERM, LANG). --guards ro (default) mounts .claude .agents scripts AGENTS.md CLAUDE.md read-only inside the project, so
# a sandboxed agent cannot rewrite the guards that run outside it. --image sets the Docker image (default $OPEN_FACTORY_SANDBOX_IMAGE
# or ubuntu:24.04: it must contain the tools CMD needs). See docs/sandbox.md for what this does and does not protect.
# Bash 3.2 compatible. Exit 2 on a usage error or when no engine is available; otherwise the command's own exit code.
set -u
die() { echo "factory-sandbox: $*" >&2; exit 2; }
have() { command -v "$1" >/dev/null 2>&1; }
usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; }

engine=auto; net=none; guards=ro; dry=0; image=${OPEN_FACTORY_SANDBOX_IMAGE:-ubuntu:24.04}; proj=""
envs=()
while [ $# -gt 0 ]; do
  case "$1" in
    --engine) [ $# -ge 2 ] || die "--engine needs a value"; engine=$2; shift 2;;
    --net) [ $# -ge 2 ] || die "--net needs a value"; net=$2; shift 2;;
    --guards) [ $# -ge 2 ] || die "--guards needs a value"; guards=$2; shift 2;;
    --image) [ $# -ge 2 ] || die "--image needs a value"; image=$2; shift 2;;
    --project) [ $# -ge 2 ] || die "--project needs a value"; proj=$2; shift 2;;
    --env) [ $# -ge 2 ] || die "--env needs a variable name"; envs+=("$2"); shift 2;;
    --dry-run) dry=1; shift;;
    -h|--help) usage; exit 0;;
    --) shift; break;;
    *) die "unknown option: $1 (use -- before the command)";;
  esac
done
[ $# -gt 0 ] || die "no command given (usage: factory-sandbox.sh [options] -- CMD...)"
case "$engine" in auto|docker|bwrap) ;; *) die "--engine must be auto, docker or bwrap";; esac
case "$net" in none|default) ;; *) die "--net must be none or default";; esac
case "$guards" in ro|rw) ;; *) die "--guards must be ro or rw";; esac
for e in ${envs[@]+"${envs[@]}"}; do
  case "$e" in HOME|PATH|TERM|LANG) die "--env $e: the sandbox sets $e itself";; esac
  case "$e" in ''|[0-9]*|*[!A-Za-z0-9_]*) die "--env takes a variable name, not '$e'";; esac
done

if [ -z "$proj" ]; then proj=$(git rev-parse --show-toplevel 2>/dev/null || pwd); fi
proj=$(CDPATH= cd -P -- "$proj" 2>/dev/null && pwd -P) || die "project directory not found"
home=$(CDPATH= cd -P -- "${HOME:-/nonexistent}" 2>/dev/null && pwd -P || printf '%s' "${HOME:-/nonexistent}")
case "$proj" in
  /) die "refusing to mount / as the project";;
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

gpaths=""
if [ "$guards" = ro ]; then
  for g in .claude .agents scripts AGENTS.md CLAUDE.md; do [ -e "$proj/$g" ] && gpaths="$gpaths $g"; done
fi
cmd=()
if [ "$engine" = bwrap ]; then
  cmd=(bwrap --unshare-all --die-with-parent --new-session)
  [ "$net" = default ] && cmd+=(--share-net)
  cmd+=(--ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --tmpfs /var/tmp)
  # hide every home directory, then recreate an empty $HOME; the project is bound back on top afterwards
  for d in /home /root /Users; do [ -d "$d" ] && cmd+=(--tmpfs "$d"); done
  case "$home" in /home/*|/root|/root/*|/Users/*) ;; *) cmd+=(--tmpfs "$home");; esac
  cmd+=(--dir "$home")
  # the docker socket (also reachable as /var/run/docker.sock) must not be usable from inside
  for s in /run/docker.sock /var/run/docker.sock /run/podman/podman.sock; do [ -e "$s" ] && cmd+=(--ro-bind /dev/null "$s"); done
  cmd+=(--bind "$proj" "$proj")
  for g in $gpaths; do cmd+=(--ro-bind "$proj/$g" "$proj/$g"); done
  cmd+=(--chdir "$proj" --clearenv --setenv HOME "$home" --setenv PATH "${PATH:-/usr/local/bin:/usr/bin:/bin}" --setenv TERM "${TERM:-dumb}" --setenv LANG "${LANG:-C.UTF-8}")
  for e in ${envs[@]+"${envs[@]}"}; do
    if [ -n "${!e+x}" ]; then cmd+=(--setenv "$e" "${!e}"); fi
  done
  cmd+=(-- "$@")
else
  uid=$(id -u 2>/dev/null || echo 1000); gid=$(id -g 2>/dev/null || echo 1000)
  [ "$uid" != 0 ] || { uid=1000; gid=1000; }   # never run as root inside, even when the host user is root
  cmd=(docker run --rm -i --read-only --cap-drop ALL --security-opt no-new-privileges --pids-limit 512
       --user "$uid:$gid" --network "$([ "$net" = none ] && echo none || echo bridge)"
       --tmpfs /tmp:rw,nosuid,size=512m --tmpfs /home/sandbox:rw,nosuid,uid="$uid",gid="$gid",size=512m
       -e HOME=/home/sandbox -e TERM="${TERM:-dumb}" -e LANG="${LANG:-C.UTF-8}"
       -v "$proj:/work:rw" -w /work)
  for g in $gpaths; do cmd+=(-v "$proj/$g:/work/$g:ro"); done
  for e in ${envs[@]+"${envs[@]}"}; do [ -n "${!e+x}" ] && cmd+=(-e "$e"); done   # -e NAME copies the host value without printing it
  [ -t 0 ] && [ -t 1 ] && cmd+=(-t)
  cmd+=("$image" "$@")
fi

if [ "$dry" = 1 ]; then
  printf '%q ' "${cmd[@]}"; printf '\n'
  exit 0
fi
exec "${cmd[@]}"
