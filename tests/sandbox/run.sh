#!/usr/bin/env bash
# Tests for scripts/factory-sandbox.sh. Only --dry-run is asserted (no docker or bwrap needed). Usage: bash tests/sandbox/run.sh
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$ROOT/scripts/factory-sandbox.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sbtest.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
BASH_BIN=$(command -v bash); pass=0; fail=0
ok()  { pass=$((pass+1)); echo "ok    $1"; }
bad() { fail=$((fail+1)); echo "FAIL  $1 ($2)"; }
# fakehome has secrets; project is a separate dir
fh="$tmp/home"; mkdir -p "$fh/.ssh" "$fh/.aws" "$fh/.config/gcloud" "$tmp/p/.claude" "$tmp/p/scripts" "$tmp/empty"
: > "$tmp/p/AGENTS.md"
# run <args...>: sets out, rc (cwd = project, HOME = fake home, PATH minimal so auto-detection is controlled)
run() { out=$(cd "$tmp/p" && HOME="$fh" PATH="${SBPATH:-/usr/bin:/bin}" "$BASH_BIN" "$S" "$@" 2>&1); rc=$?; }
has()  { printf '%s' "$out" | grep -Fq -- "$1"; }
chk()  { # chk <name> <want_rc> <must contain...> ; prefix ! = must not contain
  local name=$1 want=$2; shift 2
  [ "$rc" = "$want" ] || { bad "$name" "rc=$rc want $want: $out"; return; }
  local m; for m in "$@"; do
    case "$m" in '!'*) has "${m#!}" && { bad "$name" "unexpected '${m#!}' in: $out"; return; };; *) has "$m" || { bad "$name" "missing '$m' in: $out"; return; };; esac
  done; ok "$name"
}
run --engine bwrap --dry-run -- bash scripts/factory-run.sh x
chk "bwrap: read-only root, no net, tmpfs home" 0 "bwrap --unshare-all" "--die-with-parent" "--new-session" "--ro-bind / /" "--tmpfs /tmp" "--clearenv" "!--share-net"
has "--bind $tmp/p $tmp/p" && ok "bwrap: project bound read-write" || bad "bwrap project rw" "$out"
has "--ro-bind $tmp/p/.claude $tmp/p/.claude" && has "--ro-bind $tmp/p/scripts" && has "--ro-bind $tmp/p/AGENTS.md" && ok "bwrap: guard paths read-only" || bad "bwrap guards" "$out"
has "--chdir $tmp/p" && ok "bwrap: chdir into project" || bad "bwrap chdir" "$out"
has "--setenv HOME $fh" && ok "bwrap: HOME is set to an empty dir" || bad "bwrap HOME" "$out"
has "-- bash scripts/factory-run.sh x" && ok "bwrap: command passed after --" || bad "bwrap cmd" "$out"
! has "$fh/.ssh" && ! has ".aws" && ! has "gcloud" && ! has "docker.sock" && ok "bwrap: no secrets dirs mounted" || bad "bwrap secrets" "$out"
! has "--bind / " && ! has "--bind $fh" && ok "bwrap: no read-write root or home bind" || bad "bwrap rw root" "$out"
run --engine bwrap --net default --dry-run -- claude
chk "bwrap: --net default shares the network" 0 "--share-net"
run --engine bwrap --net none --dry-run -- claude
chk "bwrap: --net none has no --share-net" 0 "!--share-net"
run --engine bwrap --guards rw --dry-run -- true
chk "bwrap: --guards rw leaves guards writable" 0 "!--ro-bind $tmp/p/.claude"
run --engine bwrap --dry-run --env SB_TEST_TOKEN -- true
chk "bwrap: --env of an unset variable passes nothing" 0 "!SB_TEST_TOKEN"
out=$(cd "$tmp/p" && SB_TEST_TOKEN=abc HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run --env SB_TEST_TOKEN -- true 2>&1); rc=$?
chk "bwrap: --env passes only the named variable" 0 "--setenv SB_TEST_TOKEN abc"
run --engine docker --dry-run -- bash scripts/factory-run.sh x
chk "docker: read-only rootfs, caps dropped, no-new-privileges, no network" 0 "docker run --rm" "--read-only" "--cap-drop ALL" "--security-opt no-new-privileges" "--network none" "--pids-limit"
has "--user 1000:1000" || has "--user $(id -u):$(id -g)" && ok "docker: runs as a non-root user" || bad "docker user" "$out"
has "-v $tmp/p:/work:rw" && has "-w /work" && ok "docker: project mounted at /work read-write" || bad "docker project" "$out"
has "-v $tmp/p/.claude:/work/.claude:ro" && ok "docker: guard paths read-only" || bad "docker guards" "$out"
! has "$fh" && ! has ".ssh" && ! has ".aws" && ! has "docker.sock" && ! has "--privileged" && ! has "--network host" && ok "docker: no home, secrets, socket or privileged" || bad "docker secrets" "$out"
has "-e HOME=/home/sandbox" && ok "docker: HOME is a tmpfs, not a mount" || bad "docker HOME" "$out"
run --engine docker --net default --dry-run -- claude
chk "docker: --net default uses bridge" 0 "--network bridge" "!--network none"
run --engine docker --image my/img:1 --dry-run -- claude --help
chk "docker: --image and command order" 0 "my/img:1 claude --help"
out=$(cd "$tmp/p" && OPEN_FACTORY_SANDBOX_IMAGE=env/img:2 HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine docker --dry-run -- true 2>&1); rc=$?
chk "docker: image from OPEN_FACTORY_SANDBOX_IMAGE" 0 "env/img:2"
out=$(cd "$tmp/p" && SB_KEY=abc HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine docker --dry-run --env SB_KEY -- true 2>&1); rc=$?
chk "docker: --env NAME passes the name, never the value" 0 "-e SB_KEY" "!abc"
run --engine docker --dry-run -- sh -c 'echo "a b"'
chk "dry-run quotes arguments" 0 'echo\ \"a\ b\"'
# errors
run --dry-run
chk "no command is an error" 2 "no command"
run --dry-run -- 
chk "empty command after -- is an error" 2 "no command"
run --engine podman --dry-run -- true
chk "bad engine" 2 "--engine must be"
run --net host --dry-run -- true
chk "bad --net" 2 "--net must be"
run --guards x --dry-run -- true
chk "bad --guards" 2 "--guards must be"
run --bogus -- true
chk "unknown option" 2 "unknown option"
run --env HOME --dry-run -- true
chk "--env HOME refused" 2 "sets HOME itself"
run --env 'A;B' --dry-run -- true
chk "--env with metacharacters refused" 2 "variable name"
mkdir -p "$tmp/bin"; : > "$tmp/bin/.keep"
SBPATH="$tmp/bin:/nonexistent" run --dry-run -- true
chk "auto with no engine fails clearly" 2 "no sandbox engine found"
SBPATH="$tmp/bin:/nonexistent" run --engine bwrap -- true
chk "missing explicit engine fails clearly (not dry-run)" 2 "not installed"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/bwrap"; chmod +x "$tmp/bin/bwrap"
SBPATH="$tmp/bin:/nonexistent" run --dry-run -- true
chk "auto picks bwrap when present" 0 "bwrap --unshare-all"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/docker"; chmod +x "$tmp/bin/docker"; rm "$tmp/bin/bwrap"
SBPATH="$tmp/bin:/nonexistent" run --dry-run -- true
chk "auto falls back to docker" 0 "docker run"
# project guards
out=$(cd "$fh" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "refuses the home directory as the project" 2 "refusing"
out=$(cd "$tmp" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --project "$tmp" --dry-run -- true 2>&1); rc=$?
chk "refuses a project that contains the home directory" 2 "refusing"
out=$(cd "$tmp/empty" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --project / --dry-run -- true 2>&1); rc=$?
chk "refuses / as the project" 2 "refusing"
out=$(cd "$tmp/empty" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --project "$tmp/nope" --dry-run -- true 2>&1); rc=$?
chk "missing project directory" 2 "not found"
out=$(cd "$tmp/empty" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --project "$tmp/p" --dry-run -- true 2>&1); rc=$?
chk "--project selects the directory" 0 "--chdir $tmp/p"
# hygiene
bash -n "$S" && ok "syntax" || bad "syntax" "bash -n failed"
head -1 "$S" | grep -q '^#!/usr/bin/env bash' && ok "shebang" || bad "shebang" "expected env bash"
! grep -q $'\r' "$S" && ok "LF endings" || bad "LF endings" "CRLF"
! grep -Eq 'docker\.sock:|-v +/(:|home|root)|--privileged' "$S" && ok "script never mounts the socket, root, home or privileged" || bad "unsafe mount" "grep"
echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
