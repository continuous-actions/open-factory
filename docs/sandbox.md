# OS sandbox: `scripts/factory-sandbox.sh`

The secret guard and the other hooks are regex guardrails for honest mistakes. They are not a security boundary (see [`security.md`](security.md)). When the agent must be contained, run it inside an OS-level sandbox. `scripts/factory-sandbox.sh` wraps any command in bubblewrap or Docker with a fixed, conservative set of mounts.

```
scripts/factory-sandbox.sh [--engine auto|docker|bwrap] [--net none|default] [--env NAME]...
                           [--guards ro|rw] [--image IMAGE] [--project DIR] [--bin DIR]... [--ro DIR]... [--no-mask-secrets] [--mask GLOB]... [--minimal-root] [--git-readonly]
                           [--dry-run] -- CMD [ARG...]

scripts/factory-sandbox.sh --net default --env ANTHROPIC_API_KEY -- claude
scripts/factory-sandbox.sh --net none -- bash scripts/factory-run.sh --task-file task.md --tool claude --dry-run
scripts/factory-sandbox.sh --engine docker --dry-run -- npm test      # print the engine command, run nothing
```

`--dry-run` prints the exact engine command (shell-quoted) and exits without running it. With `--engine auto` (default) it picks bwrap, then Docker, and **exits 2 with a clear message if neither is installed**; it never silently runs the command unsandboxed.

## What it does

| | bwrap | Docker |
|---|---|---|
| Root filesystem | read-only bind of `/` | `--read-only` image rootfs |
| Project directory | read-write, same path | read-write at `/work` |
| Home directory | `/home`, `/root` replaced by empty tmpfs; empty `$HOME` | not mounted; `$HOME` is an empty tmpfs (`/home/sandbox`) |
| `~/.ssh`, `~/.aws`, `~/.config/gcloud`, other dotfiles | not visible (home is hidden) | not mounted |
| Runtime state: `/run`, `/run/user/UID` (session bus, ssh-agent, gpg-agent), system D-Bus socket, docker/podman sockets, `/run/secrets`, `/var/run/secrets`, `$XDG_RUNTIME_DIR` | `/run` replaced by an empty tmpfs; `/run/user`, `/run/secrets`, `/var/run/secrets` and `$XDG_RUNTIME_DIR` hidden explicitly; the system bus socket masked with `/dev/null` | not mounted (only the project and its guards are bind-mounted; no host socket, `--volumes-from` or `--device`) |
| Network | none (`--unshare-all`); `--net default` is **host networking** (`--share-net`: the host's interfaces, loopback services and any cloud metadata endpoint such as 169.254.169.254) | `--network none`; `--net default` uses the bridge (the metadata endpoint is usually still routable) |
| Privileges | new session, dies with parent, all namespaces unshared | `--cap-drop ALL`, `no-new-privileges`, non-root user (never uid 0), `--pids-limit 512` |
| Environment | the script clears its own environment, then keeps only `PATH HOME TERM LANG` plus each `--env NAME`; values are inherited, never written on the bwrap command line (not visible in `ps` or `/proc/*/cmdline`; `--dry-run` prints names only) | `-e NAME` copies the value without printing it |
| Secret files in the project (default on; `--no-mask-secrets` disables, `--mask GLOB` adds) | `--ro-bind MASKFILE PATH` over each file found (MASKFILE: an empty, `chmod 444` regular file from `mktemp`, removed on exit) | `-v MASKFILE:/work/PATH:ro` over each file found |
| Guard files (`--guards ro`, default; `--guards rw` disables) | bound read-only inside the project when present: `.claude .agents scripts AGENTS.md CLAUDE.md .github .codex .cursor .gemini .vscode .devcontainer .cargo .githooks .husky .mcp.json GEMINI.md .cursorrules .gitattributes .gitmodules rules-src`, plus `.git/hooks .git/config .git/info` (and the same three inside the real git dir when `.git` is a file and that git dir is inside the project; a git dir outside the project is already read-only) | same |

The guard list follows the paths `scripts/pr-guard-paths.sh` treats as protected (hook, agent, CI and tool-config directories, instruction files, `.factory`, `.open-factory`). A guard that is a symlink, or resolves outside the project, is refused (exit 2): binding a link would protect its target and leave the real path writable. A guard that does not exist yet cannot be bound, so the agent can create it; create `.open-factory` and the others before the run. `.factory` and `.open-factory` are deliberately not bound as a whole: the runner needs `.factory/runs` (created on the host first when `.factory` exists without it) and `.factory/lanes` writable, so they are not bound. Because `.open-factory/audit` and `.factory/memory` are read-only, audit logging and `learn` memory writes made from inside the sandbox fail by design. If you need the audit log, run the runner and the hooks on the host and only the agent tool inside the sandbox (`factory-run.sh` on the host with `--tool` wrapped, or `-- claude`), or use `--guards rw` and accept that the agent can edit the log. A missing protective child cannot be bound, so create it before the run. **husky and npm `prepare`:** `.husky` is read-only, so `npm install` or `npm ci` in the sandbox fails when a `prepare` script (husky install) writes under `.husky/_` or `.git/hooks`; run installs outside the sandbox or with `--guards rw`.

**Git-dir hardening.** The script refuses to start (exit 2) when `.git/commondir` or `.git/config.worktree` exists in a non-worktree git dir. It runs the engine as a child, not with `exec`, and afterwards compares `.git/commondir`, `.git/config.worktree`, the hooks directory listing and checksums, and the `.git` file content with the values from before; any difference prints `ERROR` and exits 4. The environment check uses `env -0` after unsetting: a variable bash cannot unset (a name such as `db.password`) makes the script re-exec itself under `env -u NAME`, names only on the command line. This whole script is experimental and UNVERIFIED against a live bwrap or Docker engine here (fake-engine and dry-run tests only). `/var/run/secrets` is masked only when `/var/run` is a real directory (when it is a symlink to `/run`, the `/run` tmpfs already covers it). `--image` must not start with `-`. The project must not be under `/run`, `/var/run`, `/proc`, `/sys` or `/dev`, nor inside `$XDG_RUNTIME_DIR`.

The script refuses to use `/`, your home directory, or any directory that contains your home or `~/.ssh ~/.aws ~/.config/gcloud ~/.kube ~/.docker ~/.gnupg` as the project. It never mounts the home directory, those directories or a container socket, and never passes `--privileged` or host networking. Tests assert this on the dry-run output (`tests/sandbox/run.sh`).

## Recommended: `--minimal-root` (bwrap)

By default bwrap binds the whole host root read-only (`--ro-bind / /`), so everything on the host that is not under a hidden home or `/run` stays **readable** to the agent: `/mnt`, `/media`, `/srv`, `/var`, most of `/etc`, other users' world-readable files. `--minimal-root` replaces that bind with only what a command needs to run: `/usr`, `/bin`, `/sbin`, `/lib`, `/lib64` (bound, or recreated as symlinks when the host uses merged `/usr`), these `/etc` entries when present (`resolv.conf ssl ca-certificates passwd group hosts nsswitch.conf alternatives ld.so.cache ld.so.conf ld.so.conf.d localtime`). `/opt` is **not** exposed (its listing shows which tools the host has installed); a toolchain under `/opt` is added with `--bin /opt/tool/bin`, which binds only that directory. `--bin DIR` binds only that one directory (read-only, prepended to the PATH of the sandboxed command only, not of the launcher): a tool that needs a sibling such as `../lib` must get that directory too with `--ro DIR` (read-only bind at the same path, no PATH change), e.g. `--bin /opt/tool/bin --ro /opt/tool/lib`. Toolchains installed elsewhere (`/usr/local` is inside `/usr`; `~/.cargo`, `~/.nvm` are in the hidden home) need `--bin DIR`. The default is unchanged to avoid breaking existing setups, but prefer `--minimal-root` for anything you do not fully trust. bwrap only: with Docker the container already sees only its image and the project, and the option is refused. `--dry-run` asserts the exact argument list (`tests/sandbox/run.sh`). A live `--minimal-root -- sh -c ...` smoke test passed with bubblewrap 0.9.0 in the test container; other engines and hosts are UNVERIFIED.

## Secret masking: the real boundary for secret files

The secret guard hook is a regex over the command text. It stops honest mistakes, and it cannot stop `f=.e; g=nv; cat $f$g`, `set -- .e nv; cat "$1$2"`, or `python -c` / `node -e` building the name from pieces (see [`security.md`](security.md)). A file that is not readable cannot be read however the name is built, so the sandbox hides the secret files themselves.

By default, before starting the engine the script scans the project tree (depth 8 or less, `node_modules`, `.git`, `site-packages`, `.tox` and `.nox` skipped, regular files only; a secret inside a `.venv` is still masked; the CA bundles `cacert.pem`, `cert.pem` and `ca-bundle*.pem` are never masked by default; secret-looking files deeper than 8 levels (searched down to 16) are not masked by default, and a `WARNING` names how many, so move them up or add `--mask PATH_GLOB`, which searches down to depth 24) and binds an empty read-only regular file over every match (not `/dev/null`, so a read returns empty content rather than an error), so inside the sandbox they exist but are empty and read-only:

- `.env` and `.env.*` (not names ending `.example`, `.sample`, `.template`)
- `*.pem`, `*.env`, the exact SSH key names `id_rsa`, `id_dsa`, `id_ecdsa`, `id_ed25519`, `.pypirc`, `.netrc`, the exact names `credentials`, `credentials.json` and `credentials.db` (not `credentials*`, so a source file such as `credentials.py` stays readable), and any file under a `.aws` directory
- also: `.envrc`, `secrets.env|json|yaml|yml|toml`, `*.key`, `*.p12`, `*.pfx`, `*.keystore`, `.git-credentials` and `.docker/config.json`
- **Git-tracked files are never masked** (a committed `.env.test` or `config/dev.env` is source): they are listed in the unmasked WARNING instead, and an explicit `--mask` still forces masking.
- `.npmrc` is **not** masked by default (it often holds only registry settings and masking breaks installs); add `--mask .npmrc` when it holds a token

`--mask GLOB` adds more (repeatable): a name glob such as `'*.p12'` matches that file name anywhere in the tree, a glob with a slash such as `'config/*.key'` is relative to the project root (absolute paths and `..` are refused). An explicit `--mask` is searched down to depth 24 (so it reaches files the default scan does not), forces masking even of git-tracked files, and **exits 2 when it matches no regular file** (a typo is not silently ignored). `--no-mask-secrets` turns the default list off (explicit `--mask` globs still apply). `--dry-run` prints a `# masked secret files (N, bound to /dev/null): ...` line so you can check what is hidden.

**Unmasked candidates.** After the scan the script prints `WARNING: N secret-looking file(s) are NOT masked ...` to stderr, listing files whose name contains `secret`, `token`, `password`, `credential` or `apikey` and which end in a config extension (`.env .json .yaml .yml .toml .ini .cfg .conf .properties .txt .xml`) but were not masked. Ordinary source files (`token.py`, `secrets.go`) are never listed or masked. Check the list and add `--mask NAME_OR_PATH` for each real secret.

**Lanes `--setup`.** `factory-lanes.sh merge/publish --setup 'CMD'` runs on the host over the lane's checkout, so a lane that rewrote `pyproject.toml`, `setup.py`, `setup.cfg` or `requirements*.txt` can run code through `pip install -e .` or `-r`. The gate prints a `WARNING` naming the lane and file and refuses (exit 1) unless you pass `--allow-manifest-setup` after reviewing them. The sandbox does not cover this step.

Limits: the scan runs once at start, so a secret created later in the run is not masked, and a secret the agent writes elsewhere is not either. Symlinks are not masked (a link named `.env` is skipped; do not keep links to secrets in the project). The default scan stops at depth 8; add a `--mask` for deeper layouts (it searches to depth 24). `.pem` caveat: every `*.pem` is masked except the CA bundles `cacert.pem`, `cert.pem` and `ca-bundle*.pem`, so other public certificates a build needs are blanked (use `--no-mask-secrets` plus explicit `--mask` globs if that breaks a build). With Docker, paths containing spaces, colons or commas cannot be mounted and the script refuses to start rather than skip them. Masking protects the files, not their contents once copied: a secret already in an environment variable or passed with `--env` is still readable. Like the rest of this script it is UNVERIFIED on a live engine here (dry-run assertions only).

## Running `factory-run.sh --sandbox`

`factory-run.sh --sandbox` (or `OPEN_FACTORY_SANDBOX=1|on|true`; `0|off|false` or empty is off; any other value is refused) wraps only the agent tool in this script. Notes:

- **Plan then approve:** the run record stores `sandbox: true|false`. `--approve ID` of a plan made with `--sandbox` runs the write pass sandboxed too, even if you forget the flag (it refuses when no engine is installed). The approve hint prints `--sandbox`.
- **Credentials:** the home directory is hidden, so a stored `claude` login is not available. Set `ANTHROPIC_API_KEY` (passed by name) or `CLAUDE_CODE_OAUTH_TOKEN` in your shell; the runner warns before starting when `--tool claude` has neither. `--tool codex` passes `OPENAI_API_KEY` and `--tool gemini` passes `GEMINI_API_KEY`, by name only.
- **The tool must be on the sandbox PATH.** A native `claude` install in `~/.local/bin` lives under the hidden home. Put it in a system directory, or use `--sandbox-bin DIR` (runner) / `--bin DIR` (this script): the directory is bound read-only at the same path and prepended to `PATH` (bwrap uses the host's tools; with Docker the image must be able to run what the directory holds).
- **Lane worktrees:** a git worktree whose git dir lives outside the project is not reachable inside the sandbox (only the project is writable and `.git` points outside it), so `fan-out` lanes created outside the project do not work sandboxed.
- **`.env` as a directory** is not masked (only regular files are); keep secrets as files or add `--mask`.

## Write protection and host-run risks

Besides the factory's own files, `--guards ro` binds `.envrc`, `.vscode`, `.devcontainer`, `.githooks`, `.husky`, `.cargo`, `.git/hooks`, `.git/config` and `.git/info` read-only when they exist (a masked `.envrc` is already an empty read-only file). **Not** protected, because projects legitimately edit them: `.direnv` (direnv's `layout python`/`layout node` write their environments there; a change made there only matters when you `cd` in with direnv allowed), `.gitignore`, `Makefile`, `package.json` scripts, `pyproject.toml`, `build.rs` and any source. A change the agent makes to those runs later **on the host** when you build, test or `cd` into the project. That is a host-run risk, which is why [risk tiers](risk-tiers.md) grade `Makefile`/build files T2 and `.envrc`, `.tool-versions`, `mise.toml` at the root T2 ("auto-run on cd"), and guard paths T3. Tiers are path-based: read the diff of new source files yourself.

## A sandboxed run cannot deliver: finalize on the host

Inside the sandbox there is no home, so no SSH key, git credential helper or `gh` login, and with `--net none` no network at all. A sandboxed run therefore **cannot push or open a pull request**. It leaves commits on its branch in the project, and delivery is a host step you run after reading the result:

```sh
git switch factory/<run id>          # the branch the run printed (see .factory/runs/<id>.json, field "branch")
git log --oneline -5 && bash scripts/risk-tier.sh --explain   # read what the agent did first
git push -u origin HEAD
gh pr create --draft --fill          # on the host, with your own gh login
```

Do this from the host shell, not from inside the sandbox. (The runner prints the branch name; there is no `--finalize` command on purpose, so the push stays an explicit human action.)

## Default Docker image

With `--engine docker` the image defaults to the first match in the project directory: `package.json` gives `node:22-slim`, `pyproject.toml` or `requirements*.txt` gives `python:3.12-slim`, `go.mod` gives `golang:1.23`, `pom.xml` gives `maven:3-eclipse-temurin-21`, anything else `ubuntu:24.04`. `--image IMAGE` or `OPEN_FACTORY_SANDBOX_IMAGE` overrides the choice. The image must contain the tools your command needs (the slim images have no `git`, `curl` or `claude`), so build your own image for an agent run. bwrap uses the host's tools and ignores the image.

## What it does not protect

- **Anything else inside the project directory.** The agent can read and rewrite every file there that the secret mask does not cover (see above), and can read secrets under names the list does not know (`secrets/prod.yaml`, `config/local.json`): add `--mask` for them, or keep secrets out of the project tree or in a separate worktree.
- **Cloud metadata and host services with `--net default`.** bwrap `--net default` is the host network, not a private one: processes inside reach loopback services on the host and, on a cloud VM, the instance metadata endpoint (169.254.169.254, `metadata.google.internal`), which hands out instance credentials. Docker bridge mode usually reaches it too. The script has no flag to block it (a reliable block needs firewall rules or an egress proxy, below). On a cloud host, enforce IMDSv2 with hop limit 1 or disable the metadata service for the machine, or use `--net none`.
- **Network egress with `--net default`.** The model API needs the network, so a run that calls `claude` cannot use `--net none`. With the network on, a prompt-injected agent can send anything it can read to any host. `--net none` fits only offline work (tests, builds, `factory-run.sh --dry-run`, a local model).
- **Credentials you pass in.** `--env ANTHROPIC_API_KEY` hands that key to everything in the sandbox (the value stays off command lines, but the process and its children can read it). Use a key scoped to the run, with a spend cap, and pass nothing else.
- **Other mounts.** By default bwrap exposes the rest of the host read-only (`/etc`, `/usr`, `/mnt`, `/media`, `/opt`); `--minimal-root` narrows that to system directories (and hides `/opt`). Do not keep secrets there. Docker only sees its image plus the project.
- **Kernel and engine escapes.** bubblewrap relies on user namespaces; Docker shares the host kernel. Neither is a VM. For hostile code use a VM or a throwaway machine.
- **Hooks and Stop checks.** They run inside the Claude Code process. They are contained only if you start Claude itself in the sandbox (`-- claude`); sandboxing just a build command leaves them on the host.
- **Docker on the host.** If the Docker daemon is rootful, anyone who can run `docker` can already become root on the host; this script limits what the container sees, not who may call Docker.
- **Windows/macOS.** bwrap is Linux only. Docker Desktop mounts the project through a VM and works, but is UNVERIFIED here. `factory-sandbox.sh` needs bash.

**Live verification.** Verified live on Linux with bubblewrap (this suite runs a real `bwrap` when it works on the machine): the home directory and secret masks (a masked `.env` reads empty), read-only guard paths and `.git/hooks`/`.git/config`/scripts (writes fail with "Read-only file system"), no network with `--net none`, `--minimal-root` (no `/mnt`, no `/opt`), and `--git-readonly`. Docker and macOS (Docker Desktop) are **unverified**: the tests assert the generated Docker command only. Run once by hand on a new machine: `scripts/factory-sandbox.sh -- sh -c 'ls ~ ; ls ~/.ssh'` should show an empty home and no `.ssh`.

## Running as root, and `.git` trust

**Root on a project owned by someone else.** bwrap run as root maps only root into the sandbox, so a project owned by another uid would look owned by `nobody`: read-only, and git refuses it ("dubious ownership"). When the script runs as uid 0 and the project's owner is not root, it starts bwrap through `setpriv --reuid OWNER --regid GROUP --clear-groups`, so the sandbox runs as the project owner (never as root; the dry-run shows the `setpriv` prefix). If `setpriv` (util-linux) is missing it exits 2 with an explanation. A project owned by root, or a non-root caller, is unchanged. Docker already runs as a non-root user.

**Local branch state from a sandboxed run is not trustworthy.** `.git/hooks`, `.git/config` and `.git/info` are read-only, but `.git/refs`, `.git/objects`, `.git/HEAD` and the index stay writable (agents must be able to commit). A sandboxed agent can therefore forge or move branches, tags and commits. Do not trust a branch name, tag or `git log` from a sandboxed run for review or merge decisions: record the base commit before the run and review the diff against that commit (`git diff BASE..HEAD` on the host, ignoring what the branch claims to be).

**`--git-readonly`.** Mounts the whole `.git` directory (and a worktree's git dir inside the project) read-only, so refs, objects, HEAD and the index cannot change (`git add`, `commit`, `checkout` and `branch` fail inside). Use it for read-only investigation, review and analysis runs where the agent edits no history; read-only git commands (`status` aside from index refresh, `log`, `diff`, `show`) work. It is not for runs that must commit. With `--guards rw` it still applies.

## Egress allowlisting (out of scope for the script; untested recipe)

The script gives you either all network or none; with `--net default` the agent can send anything it can read to any host, so a prompt-injected agent can exfiltrate whatever is readable in the sandbox (the project, `--env` values, the model API key). `--net none` blocks that but also blocks the model API. The only reliable middle is a network with no route out except through a proxy that allows a short host list.

**Untested recipe (Docker + tinyproxy).** Nothing here has been run against a live Docker daemon in this repo; treat it as a starting point and verify step 4.

```bash
# 1. an internal network (no route out) and an allowlist
docker network create --internal factory-int
docker network create factory-out
printf '%s\n' '^api\.anthropic\.com$' '^registry\.npmjs\.org$' '^github\.com$' > allowed-hosts.txt   # tinyproxy Filter is a regex list

# 2. a proxy attached to both networks (tinyproxy; any image with tinyproxy installed)
cat > tinyproxy.conf <<'CONF'
Port 3128
Listen 0.0.0.0
Allow 0.0.0.0/0
Filter "/etc/tinyproxy/allowed-hosts.txt"
FilterDefaultDeny Yes
FilterExtended No
ConnectPort 443
LogLevel Notice
CONF
docker run -d --name factory-proxy --network factory-out \
  -v "$PWD/tinyproxy.conf:/etc/tinyproxy/tinyproxy.conf:ro" -v "$PWD/allowed-hosts.txt:/etc/tinyproxy/allowed-hosts.txt:ro" \
  your-tinyproxy-image
docker network connect factory-int factory-proxy

# 3. run the sandbox on the internal network, pointing the tools at the proxy
scripts/factory-sandbox.sh --engine docker --net default --env ANTHROPIC_API_KEY --dry-run -- claude > cmd.txt
#    edit the printed command: replace "--network bridge" with "--network factory-int" and add
#    -e HTTPS_PROXY=http://factory-proxy:3128 -e HTTP_PROXY=http://factory-proxy:3128 -e NO_PROXY=localhost
#    (the script has no flag for this on purpose: a wrong network name must not fall back to the bridge)

# 4. verify, from inside the same network
docker run --rm --network factory-int -e HTTPS_PROXY=http://factory-proxy:3128 curlimages/curl -sS -o /dev/null -w '%{http_code}\n' https://api.anthropic.com   # any HTTP status: reachable
docker run --rm --network factory-int -e HTTPS_PROXY=http://factory-proxy:3128 curlimages/curl -sS https://example.com                                          # must fail (filtered)
docker run --rm --network factory-int curlimages/curl -sS --max-time 5 https://example.com                                                                    # must fail (no route, proxy not used)
```

Squid works the same way: an `acl allowed dstdomain .anthropic.com registry.npmjs.org`, `http_access allow CONNECT allowed` and `http_access deny all`, listening on 3128. Notes: the allowlist is by host name, so any allowed host that accepts uploads (`github.com`, a package registry) is still an exfiltration path; keep the list short. A process that ignores `HTTPS_PROXY` simply has no route (the network is internal), which is the point. Log denied requests and review them. bwrap: keep `--net none` and give the sandbox a Unix socket to the proxy (a forwarder such as `socat` on a bind-mounted socket), or run it in a network namespace whose only route is the proxy; this is also untested. Metadata endpoints are unreachable on an internal network.

Claude Code's own sandbox settings (`docs/unattended.md`) can enforce a domain allowlist without a proxy of your own; prefer that when you run Claude Code directly.

## Relation to the strict shell mode

The guard's strict shell mode (`OPEN_FACTORY_STRICT_SHELL=1`, [`security.md`](security.md#strict-shell-mode)) narrows the cheap bypasses such as `cat $(printf ".e%s" nv)`. It is still a regex over text. The sandbox is the control that holds when the text trick is one nobody thought of: a file that is not mounted cannot be read.

## Ownership preflight (round 7)

The sandbox runs as one uid: the invoking user, the project owner when launched as root on a foreign-owned project (via `setpriv`), or 1000 for Docker as root. If the project directory, `.git`, `.git/objects` or `.git/refs` is not writable for that uid (typically the project belongs to you but `.git` was created by root or another user), every write and `git add`/`commit` inside fails with a bare "Permission denied". The script now prints a `WARNING` before starting, naming each path and its owner uid, with the fix (`sudo chown -R UID PROJECT`). It is a warning, not a refusal (the run still starts); group permissions are not modelled, so a group-writable directory owned by someone else may be warned about needlessly.
