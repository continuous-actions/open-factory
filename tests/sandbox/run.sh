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
chk "bwrap: read-only root, no net, tmpfs home" 0 "bwrap --unshare-all" "--die-with-parent" "--new-session" "--ro-bind / /" "--tmpfs /tmp" "!--share-net" "!--clearenv" "!--setenv PATH"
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
out=$(cd "$tmp/p" && SB_TEST_TOKEN=abc-secret-value HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run --env SB_TEST_TOKEN -- true 2>&1); rc=$?
chk "bwrap: --env names the variable but never puts its value on the command line" 0 "environment (values not shown): PATH HOME TERM LANG SB_TEST_TOKEN" "!abc-secret-value" "!--setenv SB_TEST_TOKEN"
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
# runtime-state hiding (H1)
run --engine bwrap --dry-run -- true
chk "bwrap: /run and /run/user hidden, secrets and system bus masked" 0 "--tmpfs /run " "--tmpfs /run/user" "--tmpfs /run/secrets" "--ro-bind /dev/null /run/dbus/system_bus_socket"
mkdir -p "$tmp/xdg"
out=$(cd "$tmp/p" && XDG_RUNTIME_DIR="$tmp/xdg" HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "bwrap: XDG_RUNTIME_DIR hidden" 0 "--tmpfs $tmp/xdg"
out=$(cd "$tmp/p" && XDG_RUNTIME_DIR="$tmp" HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "bwrap: project inside XDG_RUNTIME_DIR refused" 2 "XDG_RUNTIME_DIR"
run --engine docker --dry-run -- true
chk "docker: only the project is mounted (no /run, /var/run, sockets)" 0 "!/run" "!/var/run" "!.sock" "!--volumes-from" "!--device"
[ "$(printf '%s' "$out" | grep -o -- ' -v ' | wc -l)" -ge 1 ] && ok "docker: -v only for the project and guards" || bad "docker -v" "$out"
# guard paths (H2, M1)
for g in .git/hooks .git/config .git/info .open-factory/audit .open-factory/trust .open-factory/risk-tiers.conf .open-factory/manifest.json .factory/memory .factory/stack.conf .github .codex .cursor .gemini .mcp.json GEMINI.md rules-src; do
  if [ "${g#.git/}" != "$g" ]; then mkdir -p "$tmp/p/.git"; fi
  case "$g" in *.json|*.md|*.conf|.git/config) mkdir -p "$tmp/p/$(dirname "$g")"; : > "$tmp/p/$g";; *) mkdir -p "$tmp/p/$g";; esac
done
run --engine bwrap --dry-run -- true
allg=1; for g in .git/hooks .git/config .git/info .open-factory/audit .open-factory/trust .open-factory/risk-tiers.conf .open-factory/manifest.json .factory/memory .factory/stack.conf .github .codex .cursor .gemini .mcp.json GEMINI.md rules-src; do has "--ro-bind $tmp/p/$g $tmp/p/$g" || { allg=0; echo "  missing $g"; }; done
[ $allg = 1 ] && ok "bwrap: extended guard paths read-only" || bad "bwrap extended guards" "$out"
run --engine docker --dry-run -- true
allg=1; for g in .git/hooks .git/config .git/info .open-factory/audit .open-factory/trust .open-factory/risk-tiers.conf .open-factory/manifest.json .factory/memory .factory/stack.conf .github .codex .cursor .gemini .mcp.json GEMINI.md rules-src; do has "-v $tmp/p/$g:/work/$g:ro" || { allg=0; echo "  missing $g"; }; done
[ $allg = 1 ] && ok "docker: extended guard paths read-only" || bad "docker extended guards" "$out"
# H2: .factory and .open-factory are not bound as a whole; runs stays writable
run --engine bwrap --dry-run -- true
has "--ro-bind $tmp/p/.factory $tmp/p/.factory" && bad "H2 .factory bound whole" "$out" || ok "H2: .factory not read-only as a whole"
has "--ro-bind $tmp/p/.open-factory $tmp/p/.open-factory" && bad "H2 .open-factory bound whole" "$out" || ok "H2: .open-factory not read-only as a whole"
has "$tmp/p/.factory/runs" && bad "H2 runs ro" "$out" || ok "H2: .factory/runs stays writable (not bound)"
run --engine docker --dry-run -- true
has "/work/.factory/runs" || has ":/work/.factory:ro" && bad "H2 docker" "$out" || ok "H2: docker keeps .factory/runs writable"
mkdir -p "$tmp/p/.factory/runs"
run --engine bwrap --dry-run -- true
has "$tmp/p/.factory/runs" && bad "H2 existing runs ro" "$out" || ok "H2: an existing .factory/runs is never bound read-only"
rmdir "$tmp/p/.factory/runs"
# H3: /var/run symlink -> no --tmpfs /var/run/secrets
if [ -L /var/run ]; then run --engine bwrap --dry-run -- true; has "--tmpfs /var/run/secrets" && bad "H3 symlinked /var/run" "$out" || ok "H3: no --tmpfs /var/run/secrets when /var/run is a symlink"; fi
# H1: git dir hardening
mkdir -p "$tmp/g/.git"
out=$(cd "$tmp/g" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "H1: absent .git/hooks gets an empty read-only placeholder" 0 "--ro-bind " "$tmp/g/.git/hooks"
printf '%s' "$out" | grep -Eq -- "--ro-bind [^ ]*factory-sandbox-empty[^ ]* $tmp/g/\.git/hooks" && ok "H1: placeholder is an empty temp dir" || bad "H1 placeholder" "$out"
out=$(cd "$tmp/g" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine docker --dry-run -- true 2>&1); rc=$?
chk "H1: docker placeholder for .git/hooks" 0 ":/work/.git/hooks:ro"
: > "$tmp/g/.git/commondir"
out=$(cd "$tmp/g" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "H1: .git/commondir in a plain git dir refused" 2 "commondir"
rm "$tmp/g/.git/commondir"; : > "$tmp/g/.git/config.worktree"
out=$(cd "$tmp/g" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "H1: .git/config.worktree refused" 2 "config.worktree"
rm "$tmp/g/.git/config.worktree"
mkdir -p "$tmp/gf/real" "$tmp/gf/proj"; echo "gitdir: $tmp/gf/real" > "$tmp/gf/proj/.git"
out=$(cd "$tmp/gf/proj" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "H1: a .git file is bound read-only" 0 "--ro-bind $tmp/gf/proj/.git $tmp/gf/proj/.git"
# H1/M1: real runs against a fake engine (the child is not exec'd, the git dir is verified afterwards, the environment is airtight)
mkdir -p "$tmp/fb"
printf '#!/bin/sh\nexit 7\n' > "$tmp/fb/bwrap"; chmod +x "$tmp/fb/bwrap"
out=$(cd "$tmp/g" && HOME="$fh" PATH="$tmp/fb:/usr/bin:/bin" bash "$S" --engine bwrap -- true 2>&1); rc=$?
[ "$rc" = 7 ] && ok "H1: the engine's exit code is passed through (child, not exec)" || bad "H1 rc passthrough" "rc=$rc $out"
printf '#!/bin/sh\ntouch "$PWD/.git/commondir"; exit 0\n' > "$tmp/fb/bwrap"
out=$(cd "$tmp/g" && HOME="$fh" PATH="$tmp/fb:/usr/bin:/bin" bash "$S" --engine bwrap -- true 2>&1); rc=$?
chk "H1: a commondir planted during the run is detected (exit 4)" 4 "ERROR" "commondir"
rm -f "$tmp/g/.git/commondir"
printf '#!/bin/sh\nmkdir -p "$PWD/.git/hooks"; echo x > "$PWD/.git/hooks/pre-commit"; exit 0\n' > "$tmp/fb/bwrap"
out=$(cd "$tmp/g" && HOME="$fh" PATH="$tmp/fb:/usr/bin:/bin" bash "$S" --engine bwrap -- true 2>&1); rc=$?
chk "H1: a hook planted during the run is detected (exit 4)" 4 "ERROR"
rm -rf "$tmp/g/.git/hooks"
mkdir -p "$tmp/gf2/real" "$tmp/gf2/proj"; echo "gitdir: $tmp/gf2/real" > "$tmp/gf2/proj/.git"
printf '#!/bin/sh\necho "gitdir: /elsewhere" > "$PWD/.git"; exit 0\n' > "$tmp/fb/bwrap"
out=$(cd "$tmp/gf2/proj" && HOME="$fh" PATH="$tmp/fb:/usr/bin:/bin" bash "$S" --engine bwrap -- true 2>&1); rc=$?
chk "H1: a rewritten .git file is detected (exit 4)" 4 "ERROR"
printf '#!/bin/sh\nenv > "%s"; exit 0\n' "$tmp/envout2" > "$tmp/fb/bwrap"
mkdir -p "$tmp/e"
out=$(cd "$tmp/e" && env 'db.password=hunter2' SB_SECRET=zzz KEEP_ME=1 HOME="$fh" PATH="$tmp/fb:/usr/bin:/bin" bash "$S" --engine bwrap --env KEEP_ME -- true 2>&1); rc=$?
if [ "$rc" = 0 ] && [ -f "$tmp/envout2" ] && ! grep -q 'hunter2\|db.password\|zzz' "$tmp/envout2" && grep -q '^KEEP_ME=1' "$tmp/envout2" && grep -q '^PATH=' "$tmp/envout2"; then ok "M1: an env var named db.password (not unsettable) does not reach the engine; --env value kept"; else bad "M1 db.password" "rc=$rc $out $(cat "$tmp/envout2" 2>/dev/null | cut -d= -f1 | tr '\n' ' ')"; fi
# a symlinked guard path is refused
mkdir -p "$tmp/q/real"; ln -s real "$tmp/q/.github"; ln -s real "$tmp/q/.claude"
out=$(cd "$tmp/q" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "symlinked guard path refused" 2 "symlink"
out=$(cd "$tmp/q" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --guards rw --dry-run -- true 2>&1); rc=$?
chk "symlinked guard path fine with --guards rw" 0 "--bind $tmp/q $tmp/q"
rm -f "$tmp/q/.github" "$tmp/q/.claude"; mkdir -p "$tmp/q/.git"; ln -s /tmp "$tmp/q/.git/hooks"
out=$(cd "$tmp/q" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine docker --dry-run -- true 2>&1); rc=$?
chk "symlinked .git/hooks refused" 2 "symlink"
# worktree: .git is a file pointing at a git dir inside the project
if command -v git >/dev/null 2>&1; then
  mkdir -p "$tmp/w"; git init -q --separate-git-dir "$tmp/w/gd" "$tmp/w" 2>/dev/null
  out=$(cd "$tmp/w" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "worktree-style .git file: real git dir hooks/config guarded" 0 "--ro-bind $tmp/w/gd/hooks $tmp/w/gd/hooks" "--ro-bind $tmp/w/gd/config $tmp/w/gd/config"
fi
# L1, L3
run --engine docker --image -v/:/h --dry-run -- true
chk "--image starting with - refused" 2 "must not start with"
for d in /proc /sys /dev; do
  out=$(cd "$tmp/empty" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine bwrap --project "$d" --dry-run -- true 2>&1); rc=$?
  chk "project under $d refused" 2 "refusing"
done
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
# secret masking
mp="$tmp/mp"; mkdir -p "$mp/src" "$mp/sub/deep/er/est" "$mp/node_modules/x" "$mp/.git" "$mp/.aws" "$mp/cfg"
for f in .env .env.local .env.example .env.sample .env.template sub/.env.production sub/key.pem sub/id_rsa sub/id_rsa.pub .npmrc .pypirc .netrc \
         credentials.json credentials.db src/credentials.py src/credentials_store.go .aws/config node_modules/x/.env .git/.env sub/deep/er/est/.env sub/deep/er/.env cfg/token.txt README.md; do : > "$mp/$f"; done
runm() { out=$(cd "$mp" && HOME="$fh" PATH="${SBPATH:-/usr/bin:/bin}" "$BASH_BIN" "$S" "$@" 2>&1); rc=$?; }
runm --engine bwrap --dry-run -- true
chk "mask bwrap: default masks secret files with /dev/null" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/.env " "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/.env.local" "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/sub/.env.production" "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/sub/key.pem" "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/sub/id_rsa " "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/.pypirc" "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/.netrc" "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/credentials.json" "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/.aws/config" "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/sub/deep/er/.env" "# masked secret files"
chk "mask bwrap: id_rsa.pub is a public key, not masked" 0 "!DRYRUN $mp/sub/id_rsa.pub"
chk "mask bwrap: examples, node_modules, .git, README untouched" 0 "!/tmp/factory-sandbox-mask.DRYRUN $mp/.env.example" "!/tmp/factory-sandbox-mask.DRYRUN $mp/.env.sample" "!/tmp/factory-sandbox-mask.DRYRUN $mp/.env.template" "!node_modules/x/.env" "!/tmp/factory-sandbox-mask.DRYRUN $mp/.git" "!README.md" "!DRYRUN $mp/cfg/token.txt"
runm --engine docker --dry-run -- true
chk "mask docker: -v /tmp/factory-sandbox-mask.DRYRUN:/work/PATH:ro" 0 "-v /tmp/factory-sandbox-mask.DRYRUN:/work/.env:ro" "-v /tmp/factory-sandbox-mask.DRYRUN:/work/sub/key.pem:ro" "-v /tmp/factory-sandbox-mask.DRYRUN:/work/.aws/config:ro" "!/work/.env.example" "!/work/node_modules"
runm --engine bwrap --dry-run -- true
chk "M6: source files named credentials* and .npmrc are not masked; exact credentials.json/.db are" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/credentials.db" "!/tmp/factory-sandbox-mask.DRYRUN $mp/src/credentials.py" "!/tmp/factory-sandbox-mask.DRYRUN $mp/src/credentials_store.go" "!/tmp/factory-sandbox-mask.DRYRUN $mp/.npmrc"
runm --engine bwrap --mask .npmrc --dry-run -- true
chk "M6: --mask .npmrc masks it on request" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/.npmrc"
runm --engine bwrap --dry-run -- true
chk "L1: no /dev/null bound over project secrets" 0 "!--ro-bind /dev/null $mp/"
# L1 real run with the fake engine: the mask is an empty, regular, 444 file that is gone afterwards
mkdir -p "$tmp/fe"; cat > "$tmp/fe/bwrap" <<FE
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do if [ "\$1" = --ro-bind ] && [ "\$3" = "$mp/.env" ]; then f=\$2; [ -f "\$f" ] && [ ! -L "\$f" ] && [ ! -s "\$f" ] && [ ! -w "\$f" -o "\$(id -u)" = 0 ] && echo "$tmp/maskpath=\$f" > "$tmp/maskseen" && echo "\$f" > "$tmp/maskseen"; fi; shift; done
FE
chmod +x "$tmp/fe/bwrap"; rm -f "$tmp/maskseen"
out=$(cd "$mp" && HOME="$fh" PATH="$tmp/fe:/usr/bin:/bin" "$BASH_BIN" "$S" --engine bwrap -- true 2>&1); rc=$?
mf=$(cat "$tmp/maskseen" 2>/dev/null)
if [ "$rc" = 0 ] && [ -n "$mf" ] && [ ! -e "$mf" ]; then ok "L1: mask is an empty regular read-only file, removed on exit"; else bad "L1 mask file" "rc=$rc mf=$mf $out"; fi
runm --engine bwrap --bin "$tmp/p" --dry-run -- true
chk "L6: --bin DIR is bound read-only and put on PATH" 0 "--ro-bind $tmp/p $tmp/p"
runm --engine bwrap --bin relative --dry-run -- true
chk "L6: --bin needs an existing absolute directory" 2 "--bin"
runm --engine bwrap --no-mask-secrets --dry-run -- true
chk "mask: --no-mask-secrets disables it" 0 "!--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/.env" "secret masking off"
runm --engine bwrap --mask 'token.*' --mask 'cfg/*.txt' --dry-run -- true
chk "mask: --mask adds a name glob and a path glob" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/cfg/token.txt" "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/.env "
runm --engine bwrap --no-mask-secrets --mask 'token.*' --dry-run -- true
chk "mask: --mask works with --no-mask-secrets and only masks that" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/cfg/token.txt" "!/tmp/factory-sandbox-mask.DRYRUN $mp/.env "
runm --engine bwrap --mask /etc/passwd --dry-run -- true
chk "mask: absolute --mask refused" 2 "relative"
runm --engine bwrap --mask '../x' --dry-run -- true
chk "mask: --mask with .. refused" 2 "relative"
run --engine bwrap --dry-run -- true
chk "mask: project without secrets says none" 0 "masked secret files: none found"
sp="$tmp/sp dir"; mkdir -p "$sp"; : > "$sp/.env"
out=$(cd "$sp" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine docker --dry-run -- true 2>&1); rc=$?
chk "mask docker: a project path with a space is refused (existing rule)" 2 "spaces"
mkdir -p "$mp/a b"; : > "$mp/a b/.env"
runm --engine docker --dry-run -- true
chk "mask docker: a secret under a path with a space is refused, not silently skipped" 2 "cannot mask"
rm -rf "$mp/a b"
# default image
for pair in "package.json:node:22-slim" "pyproject.toml:python:3.12-slim" "requirements.txt:python:3.12-slim" "go.mod:golang:1.23" "pom.xml:maven:3-eclipse-temurin-21" "none:ubuntu:24.04"; do
  fn=${pair%%:*}; im=${pair#*:}; ip="$tmp/img-$fn"; mkdir -p "$ip"; [ "$fn" = none ] || : > "$ip/$fn"
  out=$(cd "$ip" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine docker --dry-run -- true 2>&1); rc=$?
  chk "docker default image for $fn is $im" 0 "$im true"
done
out=$(cd "$tmp/img-package.json" && HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine docker --image my/img:3 --dry-run -- true 2>&1); rc=$?
chk "docker: --image overrides the project default" 0 "my/img:3 true" "!node:22-slim"
out=$(cd "$tmp/img-package.json" && OPEN_FACTORY_SANDBOX_IMAGE=env/img:4 HOME="$fh" PATH=/usr/bin:/bin bash "$S" --engine docker --dry-run -- true 2>&1); rc=$?
chk "docker: env image overrides the project default" 0 "env/img:4 true"
# R5: wider secret masks, unmasked-candidate warning, extra guards, --minimal-root
xm="$tmp/xm"; mkdir -p "$xm/.docker" "$xm/src" "$xm/.direnv" "$xm/.vscode"
for f in .envrc secrets.json secrets.yaml secrets.toml a.key b.p12 c.pfx d.keystore id_ed25519 id_ed25519.pub .git-credentials .docker/config.json \
         my_token.json db_password.yml src/token.py src/secrets.go notes.md; do : > "$xm/$f"; done
out=$(cd "$xm" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
M="--ro-bind /tmp/factory-sandbox-mask.DRYRUN $xm"
chk "R5: masks .envrc secrets.* keys keystores id_* .git-credentials .docker/config.json" 0 "$M/.envrc" "$M/secrets.json" "$M/secrets.yaml" "$M/secrets.toml" "$M/a.key" "$M/b.p12" "$M/c.pfx" "$M/d.keystore" "$M/id_ed25519 " "$M/.git-credentials" "$M/.docker/config.json" "!$M/id_ed25519.pub" "!$M/src/secrets.go" "!$M/src/token.py" "!$M/notes.md"
chk "R5: WARNING lists unmasked secret-looking config files, not source" 0 "WARNING" "my_token.json" "db_password.yml" "--mask" "!src/token.py" "!src/secrets.go"
out=$(cd "$xm" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run --mask my_token.json --mask db_password.yml -- true 2>&1); rc=$?
chk "R5: --mask silences the warning for those files" 0 "$M/my_token.json" "!WARNING"
out=$(cd "$xm" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run --no-mask-secrets -- true 2>&1); rc=$?
chk "R5: --no-mask-secrets gives no warning and .envrc becomes a read-only guard" 0 "!WARNING" "--ro-bind $xm/.envrc $xm/.envrc" "!--ro-bind $xm/.direnv $xm/.direnv" "--ro-bind $xm/.vscode $xm/.vscode"
out=$(cd "$xm" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "R5: default root is the whole host read-only, and says so" 0 "--ro-bind / /" "--minimal-root"
out=$(cd "$xm" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --minimal-root --dry-run -- true 2>&1); rc=$?
chk "R5: --minimal-root binds system dirs and listed /etc files, not /" 0 "--ro-bind /usr /usr" "--ro-bind /etc/resolv.conf /etc/resolv.conf" "--ro-bind /etc/passwd /etc/passwd" "--ro-bind /etc/ssl /etc/ssl" "# root: minimal" "!--ro-bind / /" "!--ro-bind /etc /etc" "!--ro-bind /mnt" "!--ro-bind /var "
out=$(cd "$xm" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine docker --minimal-root --dry-run -- true 2>&1); rc=$?
chk "R5: --minimal-root is refused for docker" 2 "bwrap only"
if command -v bwrap >/dev/null 2>&1 && bwrap --ro-bind / / true >/dev/null 2>&1; then
  out=$(cd "$xm" && HOME="$fh" "$BASH_BIN" "$S" --engine bwrap --minimal-root -- sh -c 'test ! -e /mnt && test -d /usr && test ! -s secrets.json' 2>&1); rc=$?
  if [ "$rc" = 0 ]; then ok "R5: live bwrap smoke test with --minimal-root"; else bad "R5: live bwrap smoke test with --minimal-root" "bwrap works here but rc=$rc: $out"; fi
else echo "skip  R5: bwrap missing or unusable here, --minimal-root live run UNVERIFIED"; fi
# round 5 review fixes
out=$(cd "$xm" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --minimal-root --dry-run -- true 2>&1); rc=$?
for e in pki crypto-policies os-release; do [ -e "/etc/$e" ] && { chk "M5: --minimal-root binds /etc/$e" 0 "--ro-bind /etc/$e /etc/$e"; }; done
# H2/L8 + tracked files
hx="$tmp/hx"; mkdir -p "$hx/src" "$hx/cfg"
for f in src/id_generator.py id_rsa id_rsa.pub id_ed25519 id_dsa id_ecdsa id_custom_thing app.env cfg/tracked.env tracked.pem; do : > "$hx/$f"; done
(cd "$hx" && git init -q . && git add cfg/tracked.env tracked.pem && git -c user.email=a@b -c user.name=t commit -qm x) >/dev/null 2>&1
out=$(cd "$hx" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
H="--ro-bind /tmp/factory-sandbox-mask.DRYRUN $hx"
chk "H2: id_* source is not masked; exact SSH key names and *.env are" 0 "$H/id_rsa " "$H/id_ed25519" "$H/id_dsa" "$H/id_ecdsa" "$H/app.env" "!$H/src/id_generator.py" "!$H/id_custom_thing" "!$H/id_rsa.pub"
chk "H2: git-tracked secret-named files are not masked, they are warned about" 0 "!$H/cfg/tracked.env" "!$H/tracked.pem" "WARNING" "cfg/tracked.env" "tracked.pem"
out=$(cd "$hx" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run --mask tracked.pem -- true 2>&1); rc=$?
chk "H2: an explicit --mask still masks a tracked file" 0 "$H/tracked.pem"
# L7: warning is shell-quoted
qx="$tmp/qx"; mkdir -p "$qx"; : > "$qx/my token.json"
out=$(cd "$qx" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "L7: warning quotes names with spaces" 0 "my\\ token.json"
# R6: /opt hidden under --minimal-root, --git-readonly, root-on-foreign-owner
out=$(cd "$xm" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --minimal-root --dry-run -- true 2>&1); rc=$?
chk "R6: --minimal-root does not expose /opt" 0 "!--ro-bind /opt"
gr="$tmp/gr"; mkdir -p "$gr/.claude"; (cd "$gr" && git init -q . ) >/dev/null 2>&1
out=$(cd "$gr" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --git-readonly --dry-run -- true 2>&1); rc=$?
chk "R6: --git-readonly binds the whole .git read-only (bwrap)" 0 "--ro-bind $gr/.git $gr/.git"
out=$(cd "$gr" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine docker --git-readonly --dry-run -- true 2>&1); rc=$?
chk "R6: --git-readonly binds .git read-only (docker)" 0 "$gr/.git:/work/.git:ro"
out=$(cd "$gr" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "R6: without --git-readonly .git itself stays writable" 0 "!--ro-bind $gr/.git $gr/.git "
# R6b: --bin sets PATH for the sandboxed command only; --ro binds without PATH
mkdir -p "$tmp/tb/bin" "$tmp/tb/lib"
out=$(cd "$tmp/p" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --bin "$tmp/tb/bin" --ro "$tmp/tb/lib" --dry-run -- true 2>&1); rc=$?
chk "R6b: --bin sets PATH via --setenv (child only) and --ro binds read-only" 0 "--ro-bind $tmp/tb/bin $tmp/tb/bin" "--ro-bind $tmp/tb/lib $tmp/tb/lib" "--setenv PATH $tmp/tb/bin:" "!--setenv PATH $tmp/tb/lib"
out=$(cd "$tmp/p" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine docker --ro "$tmp/tb/lib" --dry-run -- true 2>&1); rc=$?
chk "R6b: --ro on docker" 0 "$tmp/tb/lib:$tmp/tb/lib:ro"
# R6b L5: --git-readonly --guards rw with a .git file pointing at a git dir inside the project
mkdir -p "$tmp/gw"; (cd "$tmp/gw" && git init -q main && cd main && echo a > f && git add f && git -c user.email=a@b -c user.name=t commit -qm i && git worktree add -q "$tmp/gw/wt" -b wtb) >/dev/null 2>&1
mkdir -p "$tmp/gw2"; (cd "$tmp/gw2" && git init -q . && echo a > f && git add f && git -c user.email=a@b -c user.name=t commit -qm i && git worktree add -q "$tmp/gw2/wt" -b wtb) >/dev/null 2>&1
out=$(cd "$tmp/gw2/wt" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --git-readonly --guards rw --dry-run -- true 2>&1); rc=$?
chk "R6b: --git-readonly --guards rw binds the in-project git dir of a .git file read-only" 0 "--ro-bind $tmp/gw2/wt/.git $tmp/gw2/wt/.git"
out=$(cd "$tmp/gw2" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --git-readonly --guards rw --project "$tmp/gw2" --dry-run -- true 2>&1); rc=$?
chk "R6b: --git-readonly --guards rw binds .git of a normal repo" 0 "--ro-bind $tmp/gw2/.git $tmp/gw2/.git"
if [ "$(id -u)" = 0 ] && command -v setpriv >/dev/null 2>&1; then
  fo="$tmp/fo"; mkdir -p "$fo"; chmod 755 "$tmp"; (cd "$fo" && git init -q . && echo a > f && git add f && git -c user.email=a@b -c user.name=t commit -qm i) >/dev/null 2>&1; chown -R 1234:1234 "$fo"
  out=$(cd "$fo" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "R6: root on a foreign-owned project drops to the owner (setpriv)" 0 "setpriv --reuid 1234 --regid 1234"
  # R6b M6: host-side git as root on a foreign-owned repo must still list tracked files (dubious ownership), so a tracked .env is not masked
  # the repo is already foreign-owned here, so the fixture's own git needs safe.directory too (else the commit fails and .env stays untracked)
  echo K=1 > "$fo/.env"; (cd "$fo" && git -c safe.directory="$fo" add -f .env && git -c safe.directory="$fo" -c user.email=a@b -c user.name=t commit -qm e) >/dev/null 2>&1; chown -R 1234:1234 "$fo"
  [ "$(git -c safe.directory="$fo" -C "$fo" ls-files .env 2>/dev/null)" = .env ] && ok "fixture: .env is tracked in the foreign-owned repo" || bad "foreign-owned fixture" ".env was not committed, so the test below proves nothing"
  out=$(cd "$fo" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "R6b: root + foreign-owned repo: tracked .env is seen as tracked (safe.directory), not masked" 0 "!--ro-bind /tmp/factory-sandbox-mask.DRYRUN $fo/.env" "!masked secret files (1"
  # R6b L: owner 1000:0 (gid root) must still drop privileges
  fo2="$tmp/fo2"; mkdir -p "$fo2"; chown 1000:0 "$fo2"
  out=$(cd "$fo2" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "R6b: owner 1000:0 still drops to uid 1000" 0 "setpriv --reuid 1000 --regid 0"
  # R6b M7: .factory/runs created by root is owned by the project owner
  mkdir -p "$tmp/fr/.factory"; chown 1234:1234 "$tmp/fr" "$tmp/fr/.factory"
  out=$(cd "$tmp/fr" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  [ ! -d "$tmp/fr/.factory/runs" ] && ok "R6b: --dry-run does not create .factory/runs" || bad "dry-run created runs" "$out"
  out=$(cd "$tmp/fr" && HOME="$fh" PATH="$tmp/fb:/usr/bin:/bin" "$BASH_BIN" "$S" --engine bwrap -- true 2>&1); rc=$?
  [ "$(stat -c %u "$tmp/fr/.factory/runs" 2>/dev/null)" = 1234 ] && ok "R6b: .factory/runs is owned by the project owner" || bad ".factory/runs owner" "$(stat -c %u "$tmp/fr/.factory/runs" 2>&1) $out"
  if command -v bwrap >/dev/null 2>&1 && bwrap --unshare-all --ro-bind / / true >/dev/null 2>&1; then
    out=$(cd "$fo" && HOME="$fh" "$BASH_BIN" "$S" --engine bwrap --minimal-root -- sh -c 'touch w && git status --short && test ! -e /opt' 2>&1); rc=$?
    chk "R6: live bwrap: foreign-owned project is writable and git works as root" 0 "?? w" "!dubious"
    out=$(cd "$fo" && HOME="$fh" "$BASH_BIN" "$S" --engine bwrap --git-readonly -- sh -c 'touch .git/refs/heads/evil; echo r=$?; touch ok && echo w=$?' 2>&1); rc=$?
    chk "R6: live bwrap: --git-readonly blocks .git writes, project stays writable" 0 "Read-only" "w=0"
  fi
else echo "skip  R6: needs root and setpriv for the foreign-owner test"; fi
# R7: mask depth 8 with a bounded find, a WARNING for deeper secrets; preflight for mixed ownership
runm --engine bwrap --dry-run -- true
chk "R7: depth-5 secret (deep/a/b/c/d/e/.env style) is masked now" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $mp/sub/deep/er/est/.env" "!WARNING: 1 secret-looking file(s) deeper"
dp="$tmp/dp"; mkdir -p "$dp/deep/a/b/c/d/e/f/g" "$dp/x1/x2/x3/x4/x5/x6/x7/x8/x9" "$dp/.venv/lib/a/b/c" "$dp/node_modules/n/a/b/c/d/e/f/g/h/i"
: > "$dp/deep/a/b/c/d/e/.env"; : > "$dp/deep/a/b/c/d/e/f/g/.env"; : > "$dp/x1/x2/x3/x4/x5/x6/x7/x8/x9/.env"; : > "$dp/x1/x2/x3/x4/x5/x6/x7/x8/x9/.env.example"
: > "$dp/.venv/lib/a/b/c/.env"; : > "$dp/node_modules/n/a/b/c/d/e/f/g/h/i/.env"
out=$(cd "$dp" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "R7: depth 7 secret is masked" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $dp/deep/a/b/c/d/e/.env"
chk "R7: deeper secrets (depth 9 and 10) are not masked and the WARNING names the count 2 (.env.example, .venv and node_modules files are not counted)" 0 "WARNING: 2 secret-looking file(s) deeper than 8" "--mask" "!DRYRUN $dp/x1/x2/x3/x4/x5/x6/x7/x8/x9/.env"
chk "L6: a secret inside .venv (depth <= 8) is still masked" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $dp/.venv/lib/a/b/c/.env"
# M5: user --mask reaches depth 24, silences the deep warning, and an unmatched --mask is an error
out=$(cd "$dp" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run --mask 'x1/x2/x3/x4/x5/x6/x7/x8/x9/.env' -- true 2>&1); rc=$?
chk "M5: an explicit --mask on a depth-10 path masks it and the warning count drops" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $dp/x1/x2/x3/x4/x5/x6/x7/x8/x9/.env" "WARNING: 1 secret-looking file(s) deeper than 8" 
out=$(cd "$dp" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run --mask 'nonexistent.file' -- true 2>&1); rc=$?
chk "M5: an explicit --mask matching nothing exits 2" 2 "matches no regular file"
dq="$tmp/dq"; mkdir -p "$dq/a/b/c/d/e/f/g/h/i/j/k"; : > "$dq/a/b/c/d/e/f/g/h/i/j/k/prod.cfg"
out=$(cd "$dq" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run --mask 'prod.cfg' -- true 2>&1); rc=$?
chk "M5: a name --mask finds a file at depth 12" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $dq/a/b/c/d/e/f/g/h/i/j/k/prod.cfg"
# M6: CA bundles in a venv are not blanked
dc="$tmp/dc"; mkdir -p "$dc/venv/lib/python3.12/site-packages/certifi" "$dc/certs" "$dc/env/lib"
: > "$dc/venv/lib/python3.12/site-packages/certifi/cacert.pem"; : > "$dc/certs/cacert.pem"; : > "$dc/certs/cert.pem"; : > "$dc/certs/ca-bundle.crt.pem"; : > "$dc/certs/server.pem"; : > "$dc/env/lib/cacert.pem"
out=$(cd "$dc" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "M6: cacert.pem, cert.pem, ca-bundle*.pem and site-packages files are not masked; server.pem is" 0 "--ro-bind /tmp/factory-sandbox-mask.DRYRUN $dc/certs/server.pem" "!DRYRUN $dc/venv" "!DRYRUN $dc/certs/cacert.pem" "!DRYRUN $dc/certs/cert.pem" "!DRYRUN $dc/certs/ca-bundle.crt.pem" "!DRYRUN $dc/env/lib/cacert.pem"
mv "$dp/deep/a/b/c/d/e/f/g/.env" "$dp/x1/g.env"
out=$(cd "$dp" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "R7: depth 9 secret alone: still 1 warned" 0 "WARNING: 1 secret-looking file(s) deeper than 8"
rm -f "$dp/x1/x2/x3/x4/x5/x6/x7/x8/x9/.env"
out=$(cd "$dp" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
chk "R7: no deeper secret, no depth warning" 0 "!deeper than 8"
if [ "$(id -u)" = 0 ] && command -v setpriv >/dev/null 2>&1; then
  mo="$tmp/mo"; mkdir -p "$mo/.git/objects" "$mo/.git/refs"; chown 1234:1234 "$mo"; chmod 755 "$mo/.git"
  out=$(cd "$mo" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "R7: project owned by 1234, .git owned by root: preflight WARNING with the chown fix" 0 "WARNING: the sandbox runs as uid 1234, which cannot write to:" "$mo/.git (owner uid 0)" "sudo chown -R 1234 $mo"
  mon="$tmp/mon"; mkdir -p "$mon/.git/objects/ab" "$mon/.git/refs/heads"; chown -R 1234:1234 "$mon"; : > "$mon/.git/objects/ab/cdef"; chown 0:0 "$mon/.git/objects/ab/cdef"
  out=$(cd "$mon" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "L5: a root-owned loose object under .git/objects is reported" 0 "cannot write to:" ".git/objects/ab/cdef (owner uid 0)"
  mow="$tmp/mow"; mkdir -p "$mow/proj" "$mow/real/objects" "$mow/real/refs"; echo "gitdir: $mow/real" > "$mow/proj/.git"; chown -R 1234:1234 "$mow/proj"; chmod 755 "$mow/real"
  out=$(cd "$mow/proj" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "L5: a worktree .git file pointing at a root-owned git dir is checked" 0 "cannot write to:" "$mow/real (owner uid 0)"
  mo2="$tmp/mo2"; mkdir -p "$mo2/.git/objects" "$mo2/.git/refs"; chown -R 1234:1234 "$mo2"
  out=$(cd "$mo2" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "R7: consistent ownership: no preflight warning" 0 "!cannot write to"
  mo3="$tmp/mo3"; mkdir -p "$mo3/.git"; chown 1234:1234 "$mo3"; chmod 777 "$mo3/.git"
  out=$(cd "$mo3" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "R7: a world-writable .git is writable: no warning" 0 "!cannot write to"
  mo4="$tmp/mo4"; mkdir -p "$mo4/.git"; chown 1234:1234 "$mo4" "$mo4/.git"; chmod 555 "$mo4"
  out=$(cd "$mo4" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine bwrap --dry-run -- true 2>&1); rc=$?
  chk "R7: a read-only project dir warns" 0 "cannot write to:" "$mo4 (owner uid 1234)"
  out=$(cd "$mo" && HOME="$fh" PATH=/usr/bin:/bin "$BASH_BIN" "$S" --engine docker --dry-run -- true 2>&1); rc=$?
  chk "R7: docker (uid 1000) with a project owned by 1234 warns for the project too" 0 "runs as uid 1000" "$mo (owner uid 1234)"
else echo "skip  R7: ownership preflight test needs root and setpriv"; fi
echo "sandbox tests: $pass passed, $fail failed"; [ "$fail" = 0 ]
