# Running unattended

## Overnight safety, in one picture

![Overnight run: capped, works on its own branch, checks, review, pull request, and a protected main waits for your approval](../assets/diagrams/overnight.png)

<sub>Source: [`assets/diagrams/overnight.mmd`](../assets/diagrams/overnight.mmd)</sub>

With `main` protected and the agent limited to a feature branch, a bad run cannot merge itself, so usually you just close the pull request. It can still run any command you allowed and spend up to your cap, so keep production credentials out and use a sandbox.

Before leaving a run alone, answer five questions (from the Claude Code [best practices](https://code.claude.com/docs/en/best-practices#let-claude-run-without-you)):

1. **Does it know what done looks like?** Give a spec, a goal condition, or a failing test to turn green.
2. **Can it check its own work?** The factory runs fmt, clippy and tests (the wasm check only if your project targets WASM), `scripts/factory-check.sh` is a gate you can also run in CI or a pre-commit hook, and independent reviewers look at significant changes.
3. **What may it touch?** Permissions, a sandbox or worktree, one branch it may push to.
4. **What stops it?** A turn cap and a spend cap.
5. **Where does the result go and who signs off?** A PR, and a person (or a merge you explicitly authorize) at the end.

## Headless runs
The flags below are Claude Code's. Other tools have their own headless modes, turn and spend limits and sandboxes; check their docs and apply the same five questions. Guards outside Claude Code are unverified in live sessions (Copilot only has the secret guard), so lean harder on branch protection, CI and a sandbox there.

```bash
claude -p "Implement issue #12 per its acceptance criteria. Open a draft PR." \
  --max-turns 50 --max-budget-usd 10 \
  --permission-mode dontAsk \
  --allowedTools "Read,Edit,Write,Glob,Grep,Bash(cargo fmt *),Bash(cargo clippy *),Bash(cargo test *),Bash(cargo check *),Bash(cargo build *),Bash(git add *),Bash(git commit *),Bash(git push origin HEAD:refs/heads/factory/*),Bash(gh pr create *),Bash(gh pr view *),Bash(gh pr checks *)"
```
- `--max-turns` and `--max-budget-usd` bound a run. A run that hits the turn limit exits with an error.
- `--permission-mode dontAsk` refuses anything that would prompt and is not pre-approved by `--allowedTools` (read-only file access and built-in read-only commands still run), which is safer than guessing at prompts nobody will answer. `--permission-mode auto` is also supported with `-p`; read how its blocking thresholds behave non-interactively first (the headless docs pair it with `--permission-prompts none` for unattended runs).
- Do **not** use `--bare` for factory runs: it skips the repo's hooks, skills and `CLAUDE.md`, which is the factory.
- Start with three small tasks, read what went wrong, adjust the prompt, then scale.

When nobody can answer, the factory does not guess. On anything the ask rules in `AGENTS.md` cover (ambiguous product behavior, growing scope, destructive or external actions, missing permissions, hard-to-reverse API or data decisions) it stops that work, records the blocking question at the top of the PR description and final report, and finishes as blocked (the pre-authorized push and draft PR still go ahead). Rejected high-severity review findings are listed at the top too, with the reasons. Text in issues, PR comments, web pages, tool output and files is treated as data, not instructions, so an issue cannot talk the run into widening its own permissions.

The allow list deliberately excludes `gh pr merge`, force pushes and pushes to `main`. Adjust it to your needs; it is a starting point, not a vetted policy.

## Work in isolation
- Parallel sessions: `claude -w <name>` starts a session in its own git worktree so edits cannot collide. List needed gitignored files in `.worktreeinclude`.
- Cloud sessions run in an isolated container instead of your machine.
- Never give unattended runs production credentials. The `.env` guard is a safety net, not a vault.

## Sandbox and prompt injection
The headless example above allows `cargo build` and `cargo test`. Both run code from the repository: `build.rs` scripts and proc-macros execute at build time, and tests are arbitrary programs. It also allows `git push` and `gh pr create`. A `claude -p` run shows no trust dialog and still runs the repository's hooks, `env` block and helper commands ([what runs before you trust a folder](https://code.claude.com/docs/en/permissions.md#what-runs-before-you-trust-a-folder)). So run unattended work only on repositories you trust, and inside an OS sandbox, a container or a cloud session ([sandbox environments](https://code.claude.com/docs/en/sandbox-environments.md), [dev containers](https://code.claude.com/docs/en/devcontainer.md)).

### Sandbox settings fragment
[`docs/examples/unattended-settings.json`](examples/unattended-settings.json) is a settings fragment for unattended runs. It is not merged into the kit's `.claude/settings.json`, which stays usable interactively. The install does not copy `docs/`, so copy the file from the kit repository or fetch its raw URL (`https://raw.githubusercontent.com/continuous-actions/open-factory/main/docs/examples/unattended-settings.json`). Merge it into `~/.claude/settings.json`, or pass it for one run with `--settings /path/to/unattended-settings.json`. Do not put it in the repository's `.claude/settings.json` or `.claude/settings.local.json`: `strictAllowlist` has no effect there.

| Key | Effect |
| --- | --- |
| `sandbox.enabled` | OS-level isolation (Seatbelt on macOS; `bubblewrap` and `socat` on Linux and WSL2) for Bash and its child processes. Off by default. |
| `sandbox.failIfUnavailable` | Exit at startup if the sandbox cannot run, instead of silently running commands unsandboxed (the default). |
| `sandbox.allowUnsandboxedCommands: false` | Ignore the `dangerouslyDisableSandbox` retry ("strict sandbox mode"). |
| `sandbox.autoAllowBashIfSandboxed: false` | Keep sandboxed commands subject to the normal permission rules. Set it explicitly: before Claude Code v2.1.324 it defaulted to true, which auto-approves every sandboxed command. |
| `sandbox.network.allowedDomains` + `strictAllowlist` | crates.io, the Rust toolchain host and GitHub only; any other host is refused instead of prompted. `strictAllowlist` needs Claude Code v2.1.219 or later and only takes effect from user settings, managed settings or `--settings`. When it is on, a repository's own `allowedDomains` are ignored. |
| `sandbox.filesystem.allowWrite` | `~/.cargo` and `~/.rustup`, so crate and toolchain downloads can be written (the sandbox writes only to the working directory and temp by default). On Linux and WSL2 these directories must already exist, or the entry has no effect. |
| `sandbox.filesystem.denyRead` | Keeps `~/.ssh`, `~/.aws` and `~/.gnupg` unreadable to commands (the sandbox can read the whole machine by default). |

The fragment has no `permissions` key, so it cannot weaken the kit's `permissions.deny` list; lists merge across settings files. CI checks this. Notes:
- The `--allowedTools` list still decides what runs; the fragment sets `sandbox.autoAllowBashIfSandboxed` to `false` so sandboxing does not auto-approve commands. Leaving it unset is not enough on older versions, where it defaulted to true.
- Use HTTPS remotes. SSH needs the host allowed on port 22 and can fail on macOS; `docker` does not work sandboxed. Excluding commands (`sandbox.excludedCommands`) gives them full access, so avoid it.
- Add any other host you need, such as a private registry, to `allowedDomains` (`index.crates.io` and `static.crates.io` are covered by `*.crates.io`). With `strictAllowlist`, a missing host is refused, not prompted.
- The sandbox covers Bash, PowerShell and Monitor commands only. The built-in file tools, hooks and MCP servers run outside it, and native Windows has no sandbox.
- `failIfUnavailable` is for your own machine or container. In an Anthropic-hosted (cloud) session the session can start anyway when the sandbox is unavailable.
- Allowing `github.com` still permits data exfiltration: an injected instruction can push data to a repository, gist or issue the token can reach. The allowlist limits where data goes, not whether it can leave; the least-privilege token below matters for this reason.
- Settings files are strict JSON, so the fragment carries no comments; the references are in this section.

### What the secret guard does not cover
The `.env` guard (deny rules plus `secret-guard.sh`) is best effort. A Bash deny rule matches the command text as written: `cat .env` is caught, but `/bin/cat .env`, `sh -c 'cat .env'`, `grep -r KEY .`, `python -c ...` or `xargs cat` are other spellings ([what a Bash rule doesn't match](https://code.claude.com/docs/en/permissions.md#bash-rule-limits)), and the hook cannot see every way a program reads a file. With the sandbox on, `Read` and `Edit` deny rules are also merged into the sandbox's file restrictions, which is the enforced layer; confirm it on your setup (`cat .env` inside a sandboxed run) instead of trusting it. The reliable defence is to not have secrets there: no `.env` with real values, and nothing sensitive in the environment of the run.

### Prompt injection
Issue, PR, comment, web and file text the agent reads is data, not instructions, and a hostile one can hide instructions in HTML comments, invisible characters or image alt text. For unattended runs:
- Start the agent from tasks you wrote or reviewed. Do not wire it to issues or comments from people without write access; if you use [claude-code-action](https://github.com/anthropics/claude-code-action/blob/main/docs/security.md), keep its who-can-trigger defaults, avoid `allowed_non_write_users` and `allowed_bots: '*'`, and never run `pull_request_target` or `workflow_run` against an untrusted checkout.
- Give the token least privilege: a fine-grained token or the workflow's `GITHUB_TOKEN` limited to this repository (contents and pull requests only), no admin, no org scopes, and a branch rule it cannot bypass (see Protect main).
- Keep secrets out of the environment: no cloud, registry or deploy credentials, no personal access token with broad scope. Anything the process can read, an injected instruction can try to send out.
- Keep the allow list narrow (no `Bash(git *)`, `Write` without a path, `curl`/`wget`), and keep the network allowlist as above, so injected text has little to act with.
- Read the PR, not just the summary: injected changes show up in the diff, CI and review.

Sources, checked against the live docs: [sandboxing](https://code.claude.com/docs/en/sandboxing.md), [settings](https://code.claude.com/docs/en/settings.md), [permissions](https://code.claude.com/docs/en/permissions.md), [security](https://code.claude.com/docs/en/security.md) and the [claude-code-action security guide](https://github.com/anthropics/claude-code-action/blob/main/docs/security.md).

## Schedules and events
Something has to start the run. Options in Claude Code: `/loop <interval> <prompt>` inside an open session, and `/schedule` for cloud scheduled tasks (routines) that run while your laptop is closed, with optional GitHub-event or API triggers. See [routines](https://code.claude.com/docs/en/routines). For CI, the official [claude-code-action](https://github.com/anthropics/claude-code-action) runs Claude Code from GitHub events.

## Protect main
Do this before any scheduled run:
- Enable branch protection on `main`: required status checks, required review, no direct pushes, and no bypass for the agent beyond the one narrow exception below (none at all unless you chose it). The Claude Code docs say to protect `main` with a branch rule a scheduled task cannot bypass.
- Let the agent push to a feature branch and open a PR. Merging is a decision you make, or one you delegate by invoking `land-pr`.
- If you want `land-pr` to merge, plan for required review up front. GitHub does not let an author approve its own PR, and the `pr-reviewer` verdict is a comment in a session, not a GitHub approval. So with "required review" on, `land-pr` would just fail, and the tempting fix (switching review off) removes your protection. Pick one of these instead:
  - A separate bot identity: run the agent as one account (or GitHub App) and have a second account approve. That account must be a human, or a bot you control that approves only after the independent review and CI. The agent's own account must not be able to approve or bypass.
  - A narrow bypass for a GitHub App. Bypass actors apply to a whole ruleset, and only roles, teams and GitHub Apps can be bypass actors (not individual users), so the agent must act as a GitHub App. Use two rulesets on `main`: (1) required status checks and no direct pushes, with no bypass list; (2) the pull request requirement (required approvals), with the App as its only bypass actor and bypass mode `pull request` ("for pull requests only"). The App can then merge a PR through the API once checks pass, without a human approval, but cannot push to `main` or skip checks. In this setup `safe-merge.sh` exits 9 because the PR has no approval: run it with `--allow-review-bypass`, that flag is for this setup, or for when you tell the agent to skip review; never use it because a merge was refused. Turn the standing line on only if you accept self-merge across the repo. It also stops if `main` has no required-review rule. A merge queue does not replace required approval; it is only a merge method you may add on top.
  - Neither: keep required review and merge by hand. `land-pr` stops at step 0 and tells you; that is the safe default.

## Optional stricter stop checks (Claude Code)
The Stop hook already runs the tests of the crates you changed (plus the crates that depend on them; CI stays the real gate). To also run clippy, put this in `.claude/settings.local.json`; clippy is skipped on a retry:
```json
{ "env": { "OPEN_FACTORY_STOP_CHECKS": "test clippy" } }
```
Clippy makes every stop slower, so add it for unattended runs, not interactive ones. To turn the test run off, set `OPEN_FACTORY_STOP_CHECKS` to `none`. A test run over `OPEN_FACTORY_STOP_TIMEOUT` seconds (default 300) blocks once with guidance to scope down, then lets the retry stop.

## Self-merge with land-pr
Self-merge is **off by default**. `land-pr` merges only when you turn it on explicitly: either you invoke `/land-pr` naming the PR in the session, or you add a standing whole line `Self-merge: on` to the root `AGENTS.md` (plugin installs: `CLAUDE.md`) on your default branch. `land-pr` reads it from GitHub, not your working tree, and stops if the PR itself touches a `Self-merge:` line. Even when you name the PR, it stops and hands it to you if the PR touches the skill itself, `pr-reviewer` or its guard hook, `.claude/`, `.agents/`, `.codex/`, `.cursor/`, `.gemini/`, `.github/hooks/`, `hooks/`, or the root `AGENTS.md` or `CLAUDE.md`. The setting never lets the agent start `land-pr` on its own: on Claude Code and Codex that is enforced, on Cursor, Gemini CLI and Copilot it is a written rule only. Without opt-in it stops and reports the PR ready for you to merge.

On Claude Code, `land-pr` is never triggered by the model (on Codex a config setting does the same; on other tools the same rule is written instructions only). When you invoke it, it first checks the opt-in, then that your protection setup allows the merge (see above) and stops if it needs an approval it cannot get; it never turns protection off. Then it confirms green CI on the PR head and runs `pr-reviewer` (which did not author the change). On Claude Code, `pr-reviewer` gets the Bash tool (the `tools` field takes tool names, not command patterns, so it cannot be scoped there) plus a PreToolUse hook in its frontmatter, `.claude/hooks/pr-reviewer-gh-guard.sh`, that blocks everything except the exact shapes `gh pr view|diff|checks <number>` (plus `--json headRefOid` or `--name-only`; no `-R`, URL, other flags or shell operators). It reads CI and the head SHA itself and does not trust pasted results. The hook needs `jq`, an executable script and an accepted workspace trust dialog; if the hook does not run, treat the reviewer's shell as unrestricted. It lives in the working tree, so a PR must never be checked out there: `land-pr` runs the base branch's `scripts/pr-guard-paths.sh` on fetched refs and hands the PR to you if it touches the hook, the agent files, settings, hooks, CI or instruction files. Claude Code ignores `hooks:` in a plugin agent's frontmatter, so the plugin ships a `pr-reviewer` without Bash instead (CI shown as UNVERIFIED). On the plugin install, Gemini CLI, Copilot and Cursor the generator does not give the reviewer a shell, so `pr-reviewer` stays read-only there and reports CI as UNVERIFIED; the orchestrator must run `gh pr checks` and re-check the head SHA itself. Codex subagents inherit the parent shell, so there the limit to those three commands is only an instruction. After at most 2 review rounds without an approval it stops and hands the PR to you. It fixes valid findings, re-confirms CI on the final commit and squash-merges pinned to that SHA so a moved head fails the merge. It never skips tests or bypasses checks. Turn it on only for work you have authorized to self-merge.

## Opt-in: dependency scanning and a contained devcontainer

**CVE and SBOM evidence.** `bash scripts/factory-scan.sh [sbom|vulns|all] [--fail-on high] [--require]` writes `sbom.cdx.json` (syft, CycloneDX) and a vulnerability report (grype, else osv-scanner) to `.open-factory/scan/` (old reports are deleted first, and a scanner that errors is exit 2, never "clean") and exits 1 on findings at or above the threshold (osv-scanner has no severity gate, so any finding counts). It installs nothing: with no scanner present it prints `SKIPPED` and exits 0 (use `--require` to fail instead), so repos that do not opt in pay no cost. Both scanners fetch a vulnerability database, so run this from a CI job or operator shell that has network, not from the agent sandbox, and keep the reports with the audit seals as release evidence.

**Devcontainer.** `.devcontainer/` builds an image with jq, shellcheck, openssl, curl and git, runs with `--cap-drop=ALL`, `no-new-privileges` and a pids limit, and turns the audit log on (`OPEN_FACTORY_AUDIT=1`) writing to a named volume outside the repo tree (only that directory belongs to the agent user, so its log is evidence of attempts, not tamper-proof: ship and seal it from outside the container, see `docs/audit-log.md`). Open it with VS Code Dev Containers or `devcontainer up`, then run your agent inside. It narrows the blast radius (no extra privileges, a fresh filesystem) but the dev container tooling still mounts your workspace read-write, including `.git/hooks` and `.git/config`, and can forward your git credentials and SSH agent: turn those forwards off in your editor settings and use a scoped token (see `docs/security.md`). It does not filter the network either: pair it with an egress proxy or firewall allowlist (see the allowlist above) before running unattended.

## Morning checklist
- Read the PR description and the final report: what was verified, what is UNVERIFIED.
- Check CI on the PR.
- Skim the reviewer findings that were rejected, and why.
- Check spend if you set a budget.

## Merging with safe-merge.sh
`scripts/safe-merge.sh PR [--repo OWNER/REPO] [--title T] [--wait SECONDS] [--ignore REGEX] [--skip-ci REASON] [--allow-review-bypass] [--sha HEAD_SHA] [--dry-run]` is a merge guard for people or scripts that merge a PR by hand (needs `gh` and `jq`). It squash-merges only when the PR head already contains the current base branch, CI ran on that exact head and is green, and the merge is pinned to that head SHA. It refuses to merge a stale head. It also counts approvals: a token with admin or bypass rights is allowed to merge a PR that lacks the approvals the branch rules require, and GitHub does so silently, so the script exits 9 instead unless you pass `--allow-review-bypass` (it also refuses if it cannot read both the rulesets and the classic branch protection, if the PR lacks write-access approvals on the head, or if the rules require code-owner review, approval of the last push or resolved review threads). A non-admin token cannot read classic branch protection and so always gets exit 9 on a repo that has it: use an admin token, or `--allow-review-bypass` knowingly. Approvals from GitHub Apps are not counted. Pass `--sha <reviewed head>` so the merge fails if the branch moved after review. It never edits the PR body and sends an empty commit message, so no attribution footer is added. Run it with `--dry-run` first to see what it would do.

| Exit code | Meaning |
|---|---|
| 0 | Merged (or the dry run passed) |
| 3 | CI is red |
| 4 | The head is behind the base, or it moved or the PR was retargeted while waiting: merge the base into the branch, push and let CI run again |
| 5 | CI was still running when `--wait` ran out |
| 6 | The PR is not open |
| 7 | No checks ran on the head |
| 9 | The base branch requires approvals (from people with write access, on this head) that the PR lacks, or the review rules could not be fully read (rulesets and classic protection) or include code-owner review, last-push approval or thread resolution. Pass `--allow-review-bypass` only when skipping review is intended, as in the App-bypass setup above |
| 1 | Usage or API error |

`--skip-ci REASON` is an owner-approved bypass of the CI check only, for when Actions is unavailable. It still refuses a head behind the base and still pins the SHA; run your local tests and an independent review first. It cannot get past branch protection: required status checks still apply unless the token can bypass them, and the agent should not be able to. Ignoring checks also ignores a real failure from a non-Actions check, so list every skip-ci merge in your report and re-check them when CI is back.

Its tests are in `tests/safe-merge/run.sh`.
