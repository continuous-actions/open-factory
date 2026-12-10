# Security: four layers, assume any one fails

An agent with real access can overreach, be hijacked by text it reads, or be misused. Open Factory stacks four layers so that no single failure is enough. Each layer says what it stops, how it fails and what backs it up.

| Layer | What it does | Default | Backed up by |
| --- | --- | --- | --- |
| 1. Contain the blast radius | Sandbox, egress allowlist, least-privilege identities | Guards on; sandbox and identities are yours to set | Layer 4 flags what escapes |
| 2. Review at agent speed | `scripts/risk-tier.sh` tiers a change T0 to T3; narrow read-only reviewers; humans only at T3 | On (in `audit-deliver` and `land-pr`) | `pr-guard-paths.sh`, branch protection |
| 3. Earn trust | New reviewers start in shadow mode, are red-teamed, and their approvals are sampled | Opt-in, advanced | Layer 2 human gate |
| 4. See what agents do | Tamper-evident JSONL audit log, `audit-report.sh` flags insider-risk behaviour | Wired, off until enabled | Off-host copy, GitHub audit log |

## 1. Contain the blast radius
- **Sandbox and egress:** [`docs/unattended.md`](unattended.md) and `docs/examples/unattended-settings.json` (OS sandbox, strict domain allowlist, `denyWrite` on `.claude`, `.agents`, `.open-factory`, `scripts` and the instruction files, so a sandboxed command cannot rewrite the guards that run outside it). Needs Claude Code from user or managed settings; other tools have their own sandboxes. UNVERIFIED that every key is honoured on every platform: confirm with a test write. The Stop hook (`cargo fmt`/`test`) and other hooks run **outside** the sandbox, so the fragment sets `OPEN_FACTORY_STOP_CHECKS=none` for unattended runs and runs the checks in CI or a container instead. The Stop-time stack check (`stack-check.sh`) also runs outside the sandbox and executes the commands your `package.json` scripts, `pyproject.toml` tool config, `go.mod` and Gradle/Maven files define, so the same setting (or dropping `stack` from it) applies when those files are not trusted.
- **Local OS sandbox:** [`docs/sandbox.md`](sandbox.md): `scripts/factory-sandbox.sh -- CMD` runs any command (`claude`, `bash scripts/factory-run.sh ...`) in bubblewrap or Docker with a read-only root, only the project writable, no home, no `~/.ssh`/`~/.aws`/gcloud, no docker socket and optionally no network. Honest limits and egress allowlisting are in that doc. UNVERIFIED on a live engine (tests assert the dry-run command).
- **Issue-to-PR workflow:** the Claude job sandboxes every agent command (bubblewrap, no network unless `OPEN_FACTORY_EGRESS`, no credentials in the environment, guard files read-only), opt-out `OPEN_FACTORY_SANDBOX=off`; see [`docs/issue-to-pr.md`](issue-to-pr.md). UNVERIFIED on a live runner.
- **Single-purpose identities:** give each role its own credentials, never one shared token. Tool scopes come from `agents-src/*.md` (`access`):

| Role | Access | Credential it should hold |
| --- | --- | --- |
| `architecture-researcher`, `dependency-scout`, `adversarial-reviewer` | read-only | none (no `gh`, no network) |
| `pr-reviewer` | read-only + `gh pr view/diff/checks` (guarded) | a read-only GitHub token |
| `security-auditor`, `wasm-specialist` | read + shell | none; run in the sandbox |
| `rust-specialist`, `test-engineer` | full, owned files only | none; the orchestrator pushes |
| orchestrator | full | a fine-grained token for one repo: contents and pull requests, no admin, no merge |
| merger (`land-pr`, `safe-merge.sh`) | merge only | a separate identity from the author, as in `docs/unattended.md` |

Enforcement differs by tool: tool lists are enforced on Claude Code, and from docs only (UNVERIFIED) on Gemini, Copilot and Cursor; Codex read-only is a prompt rule. The credential column is what makes it real: an agent with no token cannot misuse one.

## 2. Review at agent speed
[`docs/risk-tiers.md`](risk-tiers.md): the tier is computed from paths, never from the PR description, and `land-pr` runs the base branch's copy of the script (`audit-deliver` runs the working-tree copy, which a hostile edit could change, so the merge gate is the one that counts). T0 needs checks only, T1 one narrow reviewer, T2 two with different concerns, T3 a human. An unreadable change, an empty `--files-from` list, or a `--head` with no commits beyond the base is T3; an empty git diff is T0 only in working-tree mode or when the head has commits beyond the base. A fresh kit install stays T3. Owners who want a human on customer email, payments, migrations, infra or supply chain add raise-only presets such as `preset customer-text T3` to `.open-factory/risk-tiers.conf`; build-tool wrappers (`gradlew`, `mvnw`, `gradle-wrapper.jar`), `.mvn/`, verification metadata and package-manager config that can point installs at arbitrary code (`.yarnrc*`, `.npmrc`) are T3 by default. A config line that is neither `T2|T3 <glob>` nor a known preset fails closed (T3).

## 3. Earn trust
[`docs/reviewer-trust.md`](reviewer-trust.md): a reviewer is advisory (`shadow`) until it has enough human-confirmed outcomes, a red-team score from `evals/redteam/` and no false approvals at T2/T3. Any false approval demotes it. Outcome capture is manual in v1.

## 4. See what agents do
[`docs/audit-log.md`](audit-log.md): enable with `OPEN_FACTORY_AUDIT=1`, ship the JSONL to your SIEM, review `scripts/audit-report.sh --flags-only` in the morning checklist. Treat a high flag (secret read, guard edit, push to main, unlisted host, log tampering) as an insider-risk event: stop the run, rotate what it could reach.

## Honest limits
- The audit log and trust ledger live in the working tree by default, where an agent with write access can delete them. Point `OPEN_FACTORY_AUDIT_DIR` and `OPEN_FACTORY_TRUST_DIR` outside the tree, or ship them off-host.
- The path-based tier cannot see that a one-line T1 edit is dangerous; reviewers read the diff.
- No hook has fired inside a live Codex, Cursor, Gemini or Copilot session (UNVERIFIED), and no model has been run against the red-team suite in this repo's CI.

## Limits of the secret guard

The secret guard (`secret-guard.sh`) is a regex guardrail that stops an agent from casually reading or writing `.env` files and similar paths. It is **not a sandbox and not a security boundary**. Shell indirection defeats it, for example `cat $(printf ".e%s" nv)` builds the path at run time, and encodings, interpreters and symlinks can do the same. For real containment use an OS sandbox, an egress allowlist and credentials the agent never holds (layer 1 above). Treat the guard as a seat belt for honest mistakes.

Bash `git commit` (including `-a`, `-am`, `--amend`, a pathspec) is denied while the staged paths (`git diff --cached --name-only -z --diff-filter=d --no-renames`, so deleting a secret is fine), with `-a` or a pathspec the modified tracked paths, or, when the same command also stages (`git add`, `rm`, `mv`, `stash`, `checkout`, `restore`, `switch`), the untracked-not-ignored and modified paths (with `git add -f` also the ignored ones), list a secret-shaped path: `.env` and `.env.*` (not `.env.example`, `.sample`, `.template`), private keys (`*.pem`, `*.key`, ...), `id_rsa*` and the credential files the path matcher knows (a project `.npmrc` or `.aws/config` is ordinary config and passes). `git add -f` of such a path, and naming one in a `git add` that shares a command with `git commit`, is denied as well. The command is split with quote state tracked (a quoted span holding spaces or operators is one opaque word, so `cd "/repo" && git add -A && git commit -m "Add feature"` is judged correctly; `bash -c '...'` strings are re-judged with quotes stripped). Every repository the command could mean is checked: the union of the payload cwd, the hook cwd and each directory a `cd DIR` or `git -C DIR` resolves to (subshells, `popd`, `cd -`, bare `cd` and `$(cd ..)` are not modelled, so extra scans only add false positives; a DIR that cannot be resolved falls back to the cwd). Staging the hook cannot see literally counts as broad: `xargs git add`, a word with `$`, `{}`, `~` or a glob, a directory, no pathspec, `--pathspec-from-file`, `git update-index --add`, `git apply --index`, and any `git -c alias.x=...` whose subcommand is not a git builtin. Paths are judged by absolute path (so `.pgpass`, `.aws/credentials`, `.kube/config` and a home `.npmrc` match). If no temporary file can be created the commit is denied (fail closed). Names printed in the block message are sanitized. Only path names are read, never contents. A git error (not a repository) allows the command. Limits: git aliases defined in config files (only `git -c alias.x=commit` is recognised), staging done by a script or an earlier step that the hook cannot see, `git stash pop` restoring a secret that is not in the tree yet, and secrets inside ordinary files; the content scan on Write/Edit and secret scanning in CI remain the backstop.

## Strict shell mode

Default behaviour of the secret guard is unchanged. Opt in with `OPEN_FACTORY_STRICT_SHELL=1` in the environment Claude Code runs in, or by creating the file `.open-factory/strict-shell` in the project (either turns it on; `OPEN_FACTORY_STRICT_SHELL=0` does not override the file). The mode targets Bash commands that build or hide their target at run time, such as `cat $(printf ".e%s" nv)`. It is still a text scan, not a boundary; use the [sandbox](sandbox.md) for containment.

**Rule.** A Bash command is denied (rule name `strict-shell`) when it contains BOTH

1. a reading or exfiltration verb as a word anywhere: `cat less more head tail cp mv tar zip base64 xxd od strings grep sed awk curl wget scp nc`, and
2. a dynamic construct: command substitution `$(...)` or backticks, `eval`, `sh|bash|zsh|dash|ksh -c` (also `-lc`, `-e -c`, `--norc -c`), `xargs`, `find -exec`, `$'..\x..'`, `source /dev/stdin`, process substitution `<(...)` or `>(...)`, any `${...}` other than a bare `${NAME}` (so `${!x}`, `${x:-a}`, `${x//a/b}` are denied), or `$(( ... ))` arithmetic that is not plain digits and operators.

A decoded payload piped into a shell (`base64 -d | sh`, `base64 --decode | bash`, `xxd -r | sh`) is denied whenever it appears. Commands without a verb (`bash -c "npm test"`, `eval "$(ssh-agent -s)"`) pass, as do ordinary commands (`npm test`, `cargo test`, `git status`).

**Allowed harmless forms** are removed before the check, so they never trigger it, and only these FIXED command lines count: `$(pwd)`, `$(date)`, `$(date -u)` and date with one fixed format (`+%F +%s +%T +%Y%m%d +%Y-%m-%d +%H%M%S +%Y%m%d%H%M%S`), `$(whoami)`, `$(hostname)`, `$(nproc)`, `$(uname)` with `-s -m -r -n -o`, `$(git rev-parse HEAD)`, `--short HEAD`, `--show-toplevel`, `--abbrev-ref HEAD`, `$(git branch --show-current)`, the same in backticks, `$(( 1 + 2 ))`, and `${NAME}`. Anything else is a normal, denied substitution: no `git log`, `git describe`, `id`, or free-form `date` arguments (`date -d`, `date +%a`). So `cat $(git rev-parse --show-toplevel)/README.md` passes and `cat $(ls)` does not.

**Heredoc messages.** In a command that contains `git ... commit` or `gh pr` / `gh issue`, a quoted-delimiter heredoc message, `"$(cat <<'EOF' ... EOF )"` (single or double quoted tag), is plain text and is removed before the check, whatever the body says, but only in the exact shape: the line that opens it ends right after the delimiter (`$(cat <<'EOF'` and nothing else), the terminator line is only the tag, and the next line starts with `)`. Anything else on the opening line (`<<'EOF' && curl ...`) or before the `)` after the terminator is judged as code. An unquoted delimiter (`<<EOF`) expands its body, so it is judged normally. Text after the `)` on the closing line is still judged: `... EOF` newline `)" && cat $(...)` is denied.

**Path prefixes and shells.** A reading verb, `xargs`, `find` and the shells match behind a path too (`/bin/cat`, `/usr/bin/xargs`, `/bin/sh -c`, `./bin/grep`). A shell with any options before `-c` counts (`bash --norc -c`, `bash -o pipefail -c`, `bash -lc`).

**Also denied when a verb is present:** ANSI-C quoting with escapes or used inside a word (`.e$'\x6e'v`, `.e$'nv'`; a closing quote of a pattern such as `grep 'a$'` is not touched), `find ... -exec|-execdir|-ok|-okdir` (it runs a command the guard does not see), and `source` / `.` of `/dev/stdin`, `/dev/fd/N` or `/proc/self/fd/N` (a script piped in).

**Known false positives (by design, fail closed).** Quotes are not parsed, so a verb word and a `$(...)` anywhere in the text count: `grep -r foo $(git ls-files)`, `git ls-files | xargs grep x`, `tar czf out-$(my-version).tgz src`, and `echo "see cat $(foo)"` are denied. Split the command (compute the value in one command, use the literal path in the next) or name the file literally. **Not covered:** plain `$'...'` quoting standing alone as a word, variables set earlier (`f=.e; cat ${f}nv` passes as `${f}` is a bare name, and `$f` alone is not judged), scripts and heredocs executed as code, brace expansion, aliases, and anything not in the verb list (`python -c`, `ruby -e`; the default guard has a separate check for these).

**Kit safety files and `.open-factory`.** The file tools (Edit, Write, MultiEdit, NotebookEdit) are denied on anything under `.open-factory/` (the `strict-shell` switch, `audit/*`, `audit.enabled`) as well as hooks and tool configs, unless `OPEN_FACTORY_KIT_MAINTENANCE=1`. Bash commands that `rm`, `mv`, `truncate`, `tee`, `dd`, `sed -i` or redirect into a path naming `.open-factory` are denied too; creating the switch with `touch` and reading are allowed. Text scan only: a variable or script can still do it, so run the agent in the [sandbox](sandbox.md), which mounts `.open-factory` read-only.
