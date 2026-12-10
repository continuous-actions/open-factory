# OS sandbox: `scripts/factory-sandbox.sh`

The secret guard and the other hooks are regex guardrails for honest mistakes. They are not a security boundary (see [`security.md`](security.md)). When the agent must be contained, run it inside an OS-level sandbox. `scripts/factory-sandbox.sh` wraps any command in bubblewrap or Docker with a fixed, conservative set of mounts.

```
scripts/factory-sandbox.sh [--engine auto|docker|bwrap] [--net none|default] [--env NAME]...
                           [--guards ro|rw] [--image IMAGE] [--project DIR] [--dry-run] -- CMD [ARG...]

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
| Guard files (`--guards ro`, default; `--guards rw` disables) | bound read-only inside the project when present: `.claude .agents scripts AGENTS.md CLAUDE.md .github .codex .cursor .gemini .vscode .devcontainer .cargo .githooks .husky .mcp.json GEMINI.md .cursorrules .gitattributes .gitmodules rules-src`, plus `.git/hooks .git/config .git/info` (and the same three inside the real git dir when `.git` is a file and that git dir is inside the project; a git dir outside the project is already read-only) | same |

The guard list follows the paths `scripts/pr-guard-paths.sh` treats as protected (hook, agent, CI and tool-config directories, instruction files, `.factory`, `.open-factory`). A guard that is a symlink, or resolves outside the project, is refused (exit 2): binding a link would protect its target and leave the real path writable. A guard that does not exist yet cannot be bound, so the agent can create it; create `.open-factory` and the others before the run. `.factory` and `.open-factory` are deliberately not bound as a whole: the runner needs `.factory/runs` (created on the host first when `.factory` exists without it) and `.factory/lanes` writable, so they are not bound. Because `.open-factory/audit` and `.factory/memory` are read-only, audit logging and `learn` memory writes made from inside the sandbox fail by design. If you need the audit log, run the runner and the hooks on the host and only the agent tool inside the sandbox (`factory-run.sh` on the host with `--tool` wrapped, or `-- claude`), or use `--guards rw` and accept that the agent can edit the log. A missing protective child cannot be bound, so create it before the run. **husky and npm `prepare`:** `.husky` is read-only, so `npm install` or `npm ci` in the sandbox fails when a `prepare` script (husky install) writes under `.husky/_` or `.git/hooks`; run installs outside the sandbox or with `--guards rw`.

**Git-dir hardening.** The script refuses to start (exit 2) when `.git/commondir` or `.git/config.worktree` exists in a non-worktree git dir. It runs the engine as a child, not with `exec`, and afterwards compares `.git/commondir`, `.git/config.worktree`, the hooks directory listing and checksums, and the `.git` file content with the values from before; any difference prints `ERROR` and exits 4. The environment check uses `env -0` after unsetting: a variable bash cannot unset (a name such as `db.password`) makes the script re-exec itself under `env -u NAME`, names only on the command line. This whole script is experimental and UNVERIFIED against a live bwrap or Docker engine here (fake-engine and dry-run tests only). `/var/run/secrets` is masked only when `/var/run` is a real directory (when it is a symlink to `/run`, the `/run` tmpfs already covers it). `--image` must not start with `-`. The project must not be under `/run`, `/var/run`, `/proc`, `/sys` or `/dev`, nor inside `$XDG_RUNTIME_DIR`.

The script refuses to use `/`, your home directory, or any directory that contains your home or `~/.ssh ~/.aws ~/.config/gcloud ~/.kube ~/.docker ~/.gnupg` as the project. It never mounts the home directory, those directories or a container socket, and never passes `--privileged` or host networking. Tests assert this on the dry-run output (`tests/sandbox/run.sh`).

## What it does not protect

- **Anything inside the project directory.** The agent can read and rewrite every file there, including an `.env` you left in it. Keep secrets out of the project tree, or exclude them (a read-only bind of an empty file over `.env`, or a separate worktree).
- **Cloud metadata and host services with `--net default`.** bwrap `--net default` is the host network, not a private one: processes inside reach loopback services on the host and, on a cloud VM, the instance metadata endpoint (169.254.169.254, `metadata.google.internal`), which hands out instance credentials. Docker bridge mode usually reaches it too. The script has no flag to block it (a reliable block needs firewall rules or an egress proxy, below). On a cloud host, enforce IMDSv2 with hop limit 1 or disable the metadata service for the machine, or use `--net none`.
- **Network egress with `--net default`.** The model API needs the network, so a run that calls `claude` cannot use `--net none`. With the network on, a prompt-injected agent can send anything it can read to any host. `--net none` fits only offline work (tests, builds, `factory-run.sh --dry-run`, a local model).
- **Credentials you pass in.** `--env ANTHROPIC_API_KEY` hands that key to everything in the sandbox (the value stays off command lines, but the process and its children can read it). Use a key scoped to the run, with a spend cap, and pass nothing else.
- **Other mounts.** bwrap exposes the rest of the host read-only (`/etc`, `/usr`, `/mnt`, `/media`, `/opt`). Do not keep secrets there. Docker only sees its image plus the project.
- **Kernel and engine escapes.** bubblewrap relies on user namespaces; Docker shares the host kernel. Neither is a VM. For hostile code use a VM or a throwaway machine.
- **Hooks and Stop checks.** They run inside the Claude Code process. They are contained only if you start Claude itself in the sandbox (`-- claude`); sandboxing just a build command leaves them on the host.
- **Docker on the host.** If the Docker daemon is rootful, anyone who can run `docker` can already become root on the host; this script limits what the container sees, not who may call Docker.
- **Windows/macOS.** bwrap is Linux only. Docker Desktop mounts the project through a VM and works, but is UNVERIFIED here. `factory-sandbox.sh` needs bash.

UNVERIFIED on a live engine: the test suite asserts the generated command only, because no docker or bwrap is available in CI. Run once by hand: `scripts/factory-sandbox.sh -- sh -c 'ls ~ ; ls ~/.ssh'` should show an empty home and no `.ssh`.

## Egress allowlisting (out of scope, how to add it)

The script gives you either all network or none. To allow only the model API:

1. Run a forward proxy that allows a short host list (for example squid or tinyproxy with `api.anthropic.com`, your package registry and `github.com`), on the host or in its own container.
2. Docker: create an `--internal` network that has no route out, attach the proxy to both that network and a normal one, and run the sandbox with `--network <internal>` (edit the generated command, or set the engine flag in a wrapper) plus `-e HTTPS_PROXY=http://proxy:3128`. bwrap: keep `--net none` and bind a Unix socket to the proxy into the sandbox, then point `HTTPS_PROXY` at a local forwarder; or run the sandbox in a network namespace whose only route is the proxy.
3. Make the proxy log denied requests and review them; deny by default, not by blocklist.
4. Test it: `curl https://example.com` from inside must fail, the model API call must work.

Claude Code's own sandbox settings (`docs/unattended.md`) can enforce a domain allowlist without a proxy of your own; prefer that when you run Claude Code directly.

## Relation to the strict shell mode

The guard's strict shell mode (`OPEN_FACTORY_STRICT_SHELL=1`, [`security.md`](security.md#strict-shell-mode)) narrows the cheap bypasses such as `cat $(printf ".e%s" nv)`. It is still a regex over text. The sandbox is the control that holds when the text trick is one nobody thought of: a file that is not mounted cannot be read.
