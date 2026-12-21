<!-- Layout follows othneildrew/Best-README-Template (MIT): https://github.com/othneildrew/Best-README-Template -->
<a id="readme-top"></a>

<br />
<div align="center">
  <img src="assets/banner.png" alt="Open Factory: a drop-in kit that turns your AI into a task-autonomous engineering team lead." width="100%">

[![Status][status-shield]][repo-url]
[![Stacks][stacks-shield]][repo-url]
[![Agents][agents-shield]][repo-url]
[![License][license-shield]][license-url]

  <p align="center">
    A drop-in kit that turns your AI into a task-autonomous engineering team lead.
    <br />
    <sub><b>In plain words:</b> you describe a change; AI agents plan it, build it, check it, have a separate AI review it and report back, usually as a pull request. Works with Rust, TypeScript, Python, Go and Java projects. <b>Code repositories only today</b>: knowledge bases, support and office work are on the <a href="docs/roadmap.md">roadmap</a>, with a partial start for Markdown workspaces. A developer installs it once. Alpha, MIT licensed (see <a href="#license">License</a>).</sub>
    <br />
    <a href="docs/README.md"><strong>Explore the docs »</strong></a>
    <br />
    <br />
    <a href="docs/quickstart.md">Quickstart</a>
    &middot;
    <a href="https://github.com/continuous-actions/open-factory/issues/new">Report Bug</a>
    &middot;
    <a href="https://github.com/continuous-actions/open-factory/issues/new">Request Feature</a>
  </p>
</div>

## Quickstart in 5 commands

From a clone of this repo, against your own project (git repo, `jq` installed; replace `/path/to/project`):

```sh
git clone https://github.com/continuous-actions/open-factory && ./open-factory/install.sh --commit --tool claude /path/to/project   # 1. install and commit the kit
cd /path/to/project && bash scripts/factory-stack.sh --list     # 2. the verify commands the kit detected for your stack
bash scripts/factory-check.sh                                   # 3. run the gate once (a red gate is your project's real state)
bash scripts/factory-demo.sh --project .                        # 4. read-only replay of the guards, gate and risk tier on your repo
bash scripts/factory-lanes.sh init || echo 'flat repo: write the manifest by hand, see docs/parallel-lanes.md'   # 5. propose lanes (exits non-zero for a flat repo); then: plan "../$(basename "$PWD").lanes"
```

Commands 1 to 4 need no model and no sign-in. **Python projects:** before step 2, create and activate a virtualenv (`python3 -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt`); step 4 also picks up `.venv`, `venv` or `VIRTUAL_ENV` by itself and prints a WARN line if your own gate is red. A red gate in step 3 can simply be a Python project whose `pytest` is not the virtualenv's (the gate prints a HINT): activate the venv first, or set `python-venv=1` in `.factory/stack.conf` (that file is a guard path, so editing it is a T3 change: commit it to your default branch yourself). `--commit` refuses if you already have staged changes; `--tool claude` installs only Claude Code's files (use `codex`, `cursor`, `gemini` or `copilot` for your tool). Start an agent run with `bash scripts/factory-run.sh "your task" --tool claude`, ideally with `--sandbox` (opt-in, see below; a sandboxed run cannot push or open a PR, so after reading its result run `git push -u origin HEAD` and `gh pr create --draft --fill` on the host, see [docs/sandbox.md](docs/sandbox.md#a-sandboxed-run-cannot-deliver-finalize-on-the-host)). Next: [docs/first-run.md](docs/first-run.md).

**What protects you, honestly.** The hooks (secret guard, panic check, connector guard) are a **tripwire for honest mistakes**, not a security boundary: they match patterns in tool calls and shell indirection gets past them, and nothing stops a human `git add -f .env`. The boundary is the OS sandbox ([`scripts/factory-sandbox.sh`](docs/sandbox.md), experimental; verified live with bwrap on Linux: secret masks, read-only `.git` hooks and scripts, no network. Docker and macOS remain unverified) plus the review gates (the independent reviewer, CI and your own merge). Run agents with no standing credentials and read [docs/security.md](docs/security.md) before unattended use.

<details>
  <summary>Table of Contents</summary>
  <ol>
    <li>
      <a href="#about-the-project">About The Project</a>
      <ul>
        <li><a href="#what-is-a-software-factory">What is a software factory?</a></li>
        <li><a href="#how-open-factory-fits">How Open Factory fits</a></li>
        <li><a href="#built-with">Built With</a></li>
      </ul>
    </li>
    <li>
      <a href="#getting-started">Getting Started</a>
      <ul>
        <li><a href="#prerequisites">Prerequisites</a></li>
        <li><a href="#installation">Installation</a></li>
      </ul>
    </li>
    <li>
      <a href="#usage">Usage</a>
      <ul>
        <li><a href="#quickstart-for-non-developers">Quickstart for non-developers</a></li>
      </ul>
    </li>
    <li><a href="#roadmap">Roadmap</a></li>
    <li><a href="#contributing">Contributing</a></li>
    <li><a href="#license">License</a></li>
    <li><a href="#contact">Contact</a></li>
    <li><a href="#acknowledgments">Acknowledgments</a></li>
  </ol>
</details>

<!-- ABOUT THE PROJECT -->
## About The Project

> **See it run before you trust it:** [docs/demo.md](docs/demo.md) is a recorded run of `scripts/factory-demo.sh`. It drives the installed hooks, gate, risk tier and audit log with a **scripted stub, not a model**, so it proves the plumbing (a real hook blocks `cat .env`, the gate goes red then green, the audit chain verifies) and says nothing about how well an agent codes. No end-to-end run with a live model is recorded in this repo yet. Two more modes: `scripts/factory-demo.sh --project .` replays the guards, gate and risk tier read-only on your own installed repo, and `--live` runs the real headless runner with your signed-in `claude` (see [docs/demo.md](docs/demo.md)).

> **Run the agent in a sandbox:** `scripts/factory-sandbox.sh [--net none|default] [--minimal-root] -- CMD...` (`--minimal-root` is recommended with bwrap: it hides the rest of the host filesystem) runs any command (`claude`, `scripts/factory-run.sh`) in a bubblewrap or Docker sandbox: read-only root, only the project writable, no home, SSH/cloud credentials or docker socket mounted. See [docs/sandbox.md](docs/sandbox.md). Run the headless runner with its agent tool sandboxed via the opt-in `scripts/factory-run.sh "TASK" --tool claude --sandbox` (or `OPEN_FACTORY_SANDBOX=1`; off by default, needs bwrap or Docker, refuses without one; sign-in must come from `ANTHROPIC_API_KEY` because the sandbox has no home; the runner and audit log stay on the host and `.factory/runs` stays writable; see [docs/factory-run.md](docs/factory-run.md#sandbox-opt-in)). Opt-in `OPEN_FACTORY_STRICT_SHELL=1` (or `.open-factory/strict-shell`) makes the secret guard also deny run-time-built shell targets (see [docs/security.md](docs/security.md)).

You give direction. Open Factory's agents investigate the repo, delegate to specialists, implement, run the checks, get an independent review and hand back a report that says what was verified and what was not. It asks you only about ambiguous product behavior, scope growth, destructive or external actions, and consequential architecture choices.

Why another kit? Most agent frameworks ask you to adopt a runtime, a methodology or a service. Open Factory is a small set of plain files you can read in an afternoon. See the [comparison](docs/comparison.md) with BMAD-METHOD, Spec Kit, claude-code-action, Ruflo, Agent Canvas (formerly OpenHands), Claude Code Review and Cline Kanban.

### What is a software factory?

A software factory is a development setup that turns a request into verified, reviewed software through a repeatable pipeline, with people setting direction and approving the result instead of doing each step by hand. The name borrows from manufacturing: standard stations, quality gates at the end of each, and a record of what happened.

<details>
<summary>Where the idea comes from</summary>

- **Origins.** The idea dates to the late 1960s, when R. W. Bemer (General Electric) and M. D. McIlroy (AT&T) proposed factory-style software production. Hitachi is credited with first labelling a software organization a factory, in 1969, and System Development Corporation tried it in the US in the mid-1970s. Michael Cusumano's [historical overview](https://dspace.mit.edu/handle/1721.1/48050) is the standard reference. Later work, such as Greenfield and Short's book *Software Factories* (2004), recast it around patterns, models and tooling.

</details>

- **Then versus now.** The classic factories relied on human teams, reusable components and heavy process. Today's version replaces the stations with AI agents: one plans, specialists implement, others test and review.
- **What a factory needs.** A contract the agents read (when to ask, what done means), specialist roles with limited tools, verification commands, independent review that does not trust the author, mechanical guards (tripwires, backed by a sandbox and review) for rules that cannot have exceptions, and caps on turns and spend.

### How Open Factory fits

#### The factory in one picture

Think of it as a small bakery. You order a cake, the baker plans it, helpers bake the layers, a taster who did not bake it tries a slice, and only then does it go in the box for you.

```mermaid
flowchart TB
    A["💡 You have an idea"]:::you --> B["📝 Lead agent writes a plan<br/>and what 'done' means"]:::lead
    B --> C["🛠️ Builders write the code<br/>(in parallel when it helps)"]:::build
    C --> D["✅ Automatic checks<br/>format, lint, tests"]:::check
    D -->|fail| C
    D --> E["🕵️ A different agent<br/>tries to break it"]:::review
    E -->|problems found| C
    E -->|all clear| F["📬 Pull request<br/>with a plain report"]:::done
    F --> G["🧑 You review and merge"]:::you
    classDef you fill:#FFE08A,stroke:#B7791F,color:#3B2A00,stroke-width:2px;
    classDef lead fill:#C4B5FD,stroke:#6D28D9,color:#1E1048,stroke-width:2px;
    classDef build fill:#86EFAC,stroke:#15803D,color:#052E16,stroke-width:2px;
    classDef check fill:#7DD3FC,stroke:#0369A1,color:#082F49,stroke-width:2px;
    classDef review fill:#FDA4AF,stroke:#BE123C,color:#4C0519,stroke-width:2px;
    classDef done fill:#5EEAD4,stroke:#0F766E,color:#042F2E,stroke-width:2px;
    classDef tool fill:#E5E7EB,stroke:#4B5563,color:#111827,stroke-width:2px;
```

#### Meet the crew

Archie maps the code, Scout looks things up, Rusty writes Rust, Beaker writes tests, Wassa checks WASM, Warden checks security, Nitpick tries to break the change and Stamp gives the final yes or no. Their artwork is in [`assets/agents/`](assets/agents/).

#### One source, many tools

```mermaid
flowchart LR
    SRC["📄 AGENTS.md, skills,<br/>agents, rules<br/>(you edit these)"]:::you --> GEN["⚙️ Generator<br/>script"]:::tool
    GEN --> CC["Claude Code<br/>guards enforced"]:::tool
    GEN --> CX["Codex<br/>guard hooks, unverified live"]:::tool
    GEN --> CU["Cursor<br/>guard hooks, unverified live"]:::tool
    GEN --> GE["Gemini CLI<br/>guard hooks, unverified live"]:::tool
    GEN --> CP["Copilot<br/>secret guard only, unverified"]:::tool
    classDef you fill:#FFE08A,stroke:#B7791F,color:#3B2A00,stroke-width:2px;
    classDef lead fill:#C4B5FD,stroke:#6D28D9,color:#1E1048,stroke-width:2px;
    classDef build fill:#86EFAC,stroke:#15803D,color:#052E16,stroke-width:2px;
    classDef check fill:#7DD3FC,stroke:#0369A1,color:#082F49,stroke-width:2px;
    classDef review fill:#FDA4AF,stroke:#BE123C,color:#4C0519,stroke-width:2px;
    classDef done fill:#5EEAD4,stroke:#0F766E,color:#042F2E,stroke-width:2px;
    classDef tool fill:#E5E7EB,stroke:#4B5563,color:#111827,stroke-width:2px;
```

#### Safety nets

```mermaid
flowchart TB
    CAP["⏱️ Run is capped by turns and spend<br/>(you set this per run)"]:::you
    CAP --- W["🤖 Agent works"]:::lead
    W --> G1["🚧 Tripwire hooks catch secrets and<br/>flag crash-prone code<br/>(best effort)<br/>(enforced on Claude Code;<br/>other tools unverified live)"]:::check
    G1 --> G2["🧪 CI must pass<br/>(your repo setting)"]:::check
    G2 --> G3["🕵️ Independent review"]:::review
    G3 --> G4["🔐 Protected main branch<br/>(your repo setting)"]:::done
    classDef you fill:#FFE08A,stroke:#B7791F,color:#3B2A00,stroke-width:2px;
    classDef lead fill:#C4B5FD,stroke:#6D28D9,color:#1E1048,stroke-width:2px;
    classDef build fill:#86EFAC,stroke:#15803D,color:#052E16,stroke-width:2px;
    classDef check fill:#7DD3FC,stroke:#0369A1,color:#082F49,stroke-width:2px;
    classDef review fill:#FDA4AF,stroke:#BE123C,color:#4C0519,stroke-width:2px;
    classDef done fill:#5EEAD4,stroke:#0F766E,color:#042F2E,stroke-width:2px;
    classDef tool fill:#E5E7EB,stroke:#4B5563,color:#111827,stroke-width:2px;
```

Open Factory packages these parts as files in your repo. CI, branch protection and run caps are settings you add yourself:

| Factory part | In Open Factory |
|---|---|
| Contract | `AGENTS.md`: a short statement of autonomy, workflow and commands (Claude Code and Gemini CLI import it) |
| Stations | Skills in `.agents/skills/`: `understand-plan`, `write-plan`, `implement-verify`, `attack-verify`, `audit-deliver`, `debug-incident`, `fan-out`, `ui-review`, `learn`, `address-review` (manual), `land-pr` (manual) |
| Specialists | Eight subagents; Claude Code gets per-agent models, effort and tool limits; Gemini CLI and Copilot get tool lists, Cursor `readonly`; Codex gets effort only |
| Quality gates | Independent read-only reviewers and a CI-gated, manual `land-pr` merge |
| Guard rails | Best-effort hooks and deny rules (a tripwire, not a security boundary) for secrets, production panics and formatting (Claude Code; hook configs for Codex, Cursor, Gemini CLI and Copilot, unverified in live sessions) |
| Limits | Per-agent turn limits in the kit; you add run caps (`--max-turns`, `--max-budget-usd`) and branch protection (see [unattended runs](docs/unattended.md)) |

It follows Anthropic's [Claude Code best practices](https://code.claude.com/docs/en/best-practices): judgment goes in prose, only zero-exception rules become hooks.

**Tool support.** `AGENTS.md` is the canonical contract, and each tool gets thin generated adapters. What you get differs by tool:

| Tool | Instructions | Skills | Agents | Path rules | Hook guards |
|---|---|---|---|---|---|
| Claude Code | yes | yes | yes | yes | enforced (hooks and deny rules) |
| Codex | yes | yes | yes | no (`rules-src/` is there to read) | hooks, unverified live |
| Cursor | yes | yes | yes | yes | hooks, unverified live |
| Gemini CLI | yes | yes | yes | no | hooks, unverified live |
| Copilot | yes | yes | yes | yes | secret guard only, unverified live |

<details>
<summary>Caveats for each tool</summary>

Hooks on the other tools run the same guard scripts through a small wrapper, but they have only been checked against each tool's docs, binaries and a smoke test, never inside a live session, so treat them as a safety net and not a guarantee. A rule with no hook is written in the instructions only: agents are told to follow it but nothing blocks a break. Read-only reviewer roles are limited by tool lists on Claude Code, and (per the docs, unverified at runtime) on Gemini CLI, Copilot and Cursor (`readonly`); on Codex they rely on the prompt. Tool details come from each tool's docs as of Dec 2026; Cursor subagents and some skill locations are unverified at runtime, and Gemini CLI may be superseded by Antigravity CLI. See [adapters/README.md](adapters/README.md). On Codex, trust the hooks once with `/hooks`. "Unverified live" means not yet tested inside a real session.

</details>

<sub>The diagrams above are inline Mermaid; edit them in this file. The PNG diagrams in `docs/` are generated from [`assets/diagrams/`](assets/diagrams/) with `assets/diagrams/render.sh`.</sub>

<p align="right">(<a href="#readme-top">back to top</a>)</p>

### Built With

* Markdown, Bash, Python 3 (the adapter generator) and [jq](https://jqlang.org/) (the hook guards)
* Targets [![Rust][rust-badge]][rust-url] (including WASM), TypeScript/JavaScript, Python, Go and Java repos (per-stack checks from `scripts/factory-stack.sh`)
* [AGENTS.md](https://agents.md) and [Agent Skills](https://agentskills.io) formats, with generated adapters for Claude Code, Codex, Cursor, Gemini CLI and Copilot
* GitHub Actions for CI

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- GETTING STARTED -->
## Getting Started

### Prerequisites

* An AI coding tool: Claude Code, Codex, Cursor, Gemini CLI or Copilot
* `git`, and `bash` (on Windows, Git Bash from Git for Windows)
* `jq`: the installer (for Claude Code), the hook guards on every tool and `scripts/factory-check.sh` need it. Without it the installer stops with a clear error. Install: `brew install jq` (macOS), `sudo apt install jq` (Debian/Ubuntu), `winget install jqlang.jq` or `choco install jq` (Windows; open a new terminal afterwards)
* Your stack's toolchain on PATH, because the gate runs your own checks:
  * Rust: `cargo`, and the `wasm32-unknown-unknown` target if you build for WASM (`rustup target add wasm32-unknown-unknown`)
  * Java: a JDK (not only a JRE) and `mvn` or Gradle. The `java` on your PATH may be too old for your build: set `JAVA_HOME` to the right JDK (`export JAVA_HOME=/path/to/jdk-21`, check with `mvn -v`)
  * Node, Python, Go: see [stacks](docs/stacks.md)
* `gh` (optional), for opening pull requests and `land-pr`

**Windows (Git Bash) notes**
* `warning: LF will be replaced by CRLF` messages from git are normal. Silence them with `git config core.autocrlf false`, or per command with `git -c core.safecrlf=false ...`.
* Use `install.ps1` from PowerShell, or `install.sh` from Git Bash; both produce the same files. `mkdir -m` modes are not honored on Windows file systems.

### Installation

Pick **one** of the two options (using both makes the hooks fire twice), then commit the result.

**Option A: installer (any tool)**

1. Clone and run it against your project:
   ```sh
   git clone https://github.com/continuous-actions/open-factory
   ./open-factory/install.sh --commit --tool claude /path/to/your/project
   ```
   `--commit` installs and commits the kit in one step (see below); `--tool claude` installs only Claude Code's files (use `codex`, `cursor`, `gemini` or `copilot` for your tool, or a comma list). **Name your tool.** Without `--tool` the default is `auto`, which installs for every tool it finds on your PATH or as an existing folder (`.claude/`, `.codex/`, `.cursor/`, `.gemini/`, `.github/instructions/`) and falls back to `claude` when it finds none, so a developer with several CLIs installed gets several tools' files.
   **Footprint, measured on empty or small projects:** about 50 files per tool (Claude 48 to 52 depending on stack, Codex 50, Cursor 50, Gemini 51, Copilot 50; Rust-only agents and rules add more on Rust projects), about 110 with `--tool all`, plus a few lines appended to `.gitignore`. Each tool's files are mostly skills, agents, hooks and the shared `scripts/`; `--uninstall` removes the unmodified ones (it refuses while a merge, rebase or cherry-pick is in progress, unless `--force`).
2. Read the short summary it prints. `--verbose` lists every file and shows the notes it hides by default (`.gitignore` lines added, linter and test-runner excludes, guard details).
3. Run the commands in the boxed NEXT STEP at the end: commit the kit on your **default branch**, then push. If your `.gitignore` ignores dotfiles (`.*`), the box uses `git add -f` for the exact kit files that rule hides (never whole folders, so an ignored `.gemini/.env` or `.cursor/mcp.json` is not swept in) and says so. `install.sh` does this; `install.ps1` ports the exact-file force-add but is untested on PowerShell here.
   Optional: add `--commit` to `install.sh` and it runs those commands for you (git repos only; it refuses if you already have staged changes, uses the same exact-file `git add -f` for ignored kit files, never force-adds secrets, commits as `Add Open Factory kit` and prints the commit stat). `install.ps1` does not have `--commit`.
4. Follow [docs/first-run.md](docs/first-run.md) (first 5 minutes: check the gate, add your first test command).

What to know:
- `--tool` takes `claude,codex,cursor,gemini,copilot`, `all` or `auto` (the default when you pass nothing). `auto` detects tools on your PATH or as existing folders (Copilot by an existing `.github/instructions/`) and falls back to `claude`; name the tool if you want to be sure.
- Always installed: `AGENTS.md` (the contract) and `scripts/factory-check.sh` (a gate for CI or pre-commit). Claude Code also gets `.claude/skills` and `.claude/rules`; the other tools get `.agents/skills`, and Codex and Gemini also get `rules-src/`. Guard scripts and each tool's hook config install for the chosen tools.
- It never overwrites your files. Conflicts are saved beside them as `*.factory-new`; an existing `.claude/settings.json` is merged (backup kept); an existing `AGENTS.md`, `CLAUDE.md` or `GEMINI.md` gets a pointer to `.agents/open-factory.md`. It prints a WARNING if a guard could not be activated.
- Non-Rust projects skip the Rust-only agents and rules (the summary names the manifest it found); `--with-rust` installs them.
- Every install appends secret and local-data lines to `.gitignore` (`.env`, `.env.*`, `.open-factory/audit/`, `.factory/lanes/`, `.factory/runs/` and your stack's build folders) and never rewrites a `.gitignore` you have. Only the lines it added are recorded and removed by `--uninstall`. Details: [docs/quickstart.md](docs/quickstart.md).
- Whole-repo linters: `.eslintignore` and `.prettierignore` get the kit paths when they apply (undone by `--uninstall`). For Apache RAT (`pom.xml`), eclint, flake8, ruff, lint-staged and pre-commit it prints the exact exclude to add (`--verbose`); your `pom.xml` is never edited.
- Agent tool calls pass through a best-effort secret tripwire (Claude Code natively; other tools via `.agents/hooks`, runtime unverified, see `adapters/README.md`). It catches honest mistakes, not a determined agent, and nothing blocks a human `git add -f .env && git commit`. `--uninstall` warns if it leaves an unignored `.env`.

**Option B: Claude Code plugin**
```
/plugin marketplace add continuous-actions/open-factory
/plugin install open-factory@open-factory
```

**Then** review and commit the new files (`git status`), start your tool in the project (for example `claude`) and ask for something. [docs/first-run.md](docs/first-run.md) walks the first 5 minutes.

The plugin is Claude Code only and provides the agents, skills and hooks (not `scripts/factory-check.sh`; its `pr-reviewer` has no shell, because Claude Code ignores hooks in a plugin agent). A plugin cannot ship `CLAUDE.md`, so it carries the contract as the `open-factory:contract` skill, which Claude loads for engineering tasks; plugin skills and agents are namespaced (`open-factory:pr-reviewer`). For path rules and the `.env` deny rules, use the installer or copy those files. With either method the hooks need `jq`.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- USAGE -->
## Usage

> **Security note:** the secret guard is a regex guardrail, not a sandbox. Shell indirection such as `cat $(printf ".e%s" nv)` bypasses it; use an OS sandbox and no standing credentials for real containment ([docs/security.md](docs/security.md)). Risk tiers are computed against the PR target branch (falling back to main/master; for a lane, the branch the run started from), so land the kit and `.factory/stack.conf` there first ([docs/risk-tiers.md](docs/risk-tiers.md)).

Describe an outcome, not steps:

> Add retry with backoff to the HTTP client in `crates/platform`. It must not affect `crates/core`.

(The crate names are an example from the layout the kit suggests; use your own.)

The factory plans, implements, runs `cargo fmt`, `clippy` and the tests (plus the wasm check when your project targets WASM), asks independent reviewers to attack the change, and reports. Checks it did not run are marked UNVERIFIED.

**Already have a codebase with old `unwrap()` calls?** The hooks only flag lines the agent changes, so old code never blocks it. For the CI and pre-commit gate, use `bash scripts/factory-check.sh --changed` instead of the default `--all`: it scans only the lines you changed since `main`. Fmt and clippy still cover the whole project (add `--quick` to skip clippy until the old code is clean). In CI, check out with `fetch-depth: 0`.

For overnight or CI runs, cap the run and protect `main`:

```sh
claude -p "<task>" --max-turns 50 --max-budget-usd 10
```

### Quickstart for non-developers

You do not need to write code. You need someone to install the kit once (a developer teammate can do it in a few minutes, using the steps above). After that:

1. **Describe what you want in plain words.** Say what should change, where you will see it, and how you will know it works. Example: "On the checkout page, show the delivery date under the total. Done when the existing tests pass and a new test covers it. Open a pull request and put your report in its description: what you checked, what is UNVERIFIED, and what the reviewer found."
2. **Let it work.** The agent plans, builds and runs the checks. For significant changes it has a second agent try to break the result. It stops to ask if something is unclear, risky or out of scope, and your tool may also ask permission for some actions.
3. **Read the report.** If you asked for a pull request (step 1), the report is in its description: what changed, what was checked, and anything marked UNVERIFIED (not checked). The [PR review runbook](docs/runbooks/review-a-pr.md) has a six-point checklist.
4. **Approve or ask for changes.** Once a developer turns on branch protection for your main branch (required checks, required review, no direct pushes; see [unattended runs](docs/unattended.md)), nothing reaches it without your approval unless you start the agent's `land-pr` merge yourself.

**Words you will see:** *pull request (PR)*: a proposed change for people to review before it is merged. *UNVERIFIED*: a check the agent did not or could not run. *Hooks*: small scripts that stop the agent from doing risky things, such as writing secrets. *Branch protection*: a GitHub setting that blocks changes to `main` until checks and a review pass. *Independent review*: a separate AI agent that did not write the change, not a person. *CI*: automatic checks that run on every pull request.

**If the first result is weak, retry instead of arguing.** Note what was wrong in one sentence and start again with a sharper prompt. A short fresh retry usually beats a long back-and-forth. See [Write a prompt that works](docs/runbooks/prompting.md).

See the [quickstart](docs/quickstart.md), [how it works](docs/how-it-works.md), [unattended runs](docs/unattended.md), [issue to pull request](docs/issue-to-pr.md) (label an issue and get a draft PR; needs an Anthropic API key, the Claude GitHub App and the Actions "create pull requests" setting, and the PR does not start CI on its own), [customizing](docs/customizing.md), [loop engineering](docs/loop-engineering.md) (how the kit covers the learn, guard, review and score layers of an agent loop) and the [runbooks](docs/runbooks/README.md).

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- ROADMAP -->
## Roadmap

- [x] Kit: contract, skills, eight agents, hooks, rules
- [x] Installer and Claude Code plugin
- [x] CI, hook tests and an example Rust/WASM workspace
- [x] User docs and comparison
- [x] Tool-neutral layout: `AGENTS.md` canonical, adapters for Claude Code, Codex, Cursor, Gemini CLI and Copilot
- [x] Hook guards for Codex, Cursor, Gemini CLI and Copilot (configs and tests in; live-session verification still to do)
- [x] Stack-aware gate (Node, Python, Go, Java), parallel lanes in git worktrees, and a capped headless runner for Claude Code, Codex and Gemini CLI (see [gap analysis](docs/competitive-gaps.md); not yet run live)
- [ ] Verify the other tools' hooks inside live sessions
- [x] Choose and add a license
- [ ] Beyond code repos: workspaces for knowledge bases, support, office tasks and customer portals (planned; see the [roadmap](docs/roadmap.md)). Started: `scripts/factory-docs.sh` checks a Markdown workspace and a Claude Code guard blocks connector tools whose names send, publish or delete

See the [open issues](https://github.com/continuous-actions/open-factory/issues) for proposed features and known problems.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- CONTRIBUTING -->
## Contributing

Contributions are welcome. Fork the repo, create a branch, edit the sources (`AGENTS.md`, `.agents/skills`, `agents-src`, `rules-src`), run `python3 -I adapters/generate.py` (CI fails on stale generated files), run `bash tests/run.sh` and `bash tests/hooks/run.sh` (CI also runs shellcheck, `python3 -I adapters/generate.py --check`, `validate-adapters.py` and `validate-kit.py`) and open a pull request. Keep the kit small: a new hook needs a rule that truly has no exceptions, and anything with side effects should be a manual skill.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- LICENSE -->
## License

Open Factory is released under the [MIT License](LICENSE).

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- CONTACT -->
## Contact

Continuous Actions: [github.com/continuous-actions](https://github.com/continuous-actions)

Project link: [github.com/continuous-actions/open-factory](https://github.com/continuous-actions/open-factory)

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- ACKNOWLEDGMENTS -->
## Acknowledgments

* [Best-README-Template](https://github.com/othneildrew/Best-README-Template) for this layout
* [Claude Code best practices](https://code.claude.com/docs/en/best-practices)
* M. A. Cusumano, *Factory Concepts and Practices in Software Development*, for the history

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- MARKDOWN LINKS & IMAGES -->
[repo-url]: https://github.com/continuous-actions/open-factory
[status-shield]: https://img.shields.io/badge/status-alpha-F59E0B?style=flat
[stacks-shield]: https://img.shields.io/badge/works%20with-Rust%20%7C%20TypeScript%20%7C%20Python%20%7C%20Go%20%7C%20Java-informational?style=flat
[agents-shield]: https://img.shields.io/badge/agents-8-8B5CF6?style=flat
[license-url]: https://github.com/continuous-actions/open-factory/blob/main/LICENSE
[license-shield]: https://img.shields.io/badge/license-MIT-3DA639?style=flat
[rust-badge]: https://img.shields.io/badge/Rust-000000?logo=rust&logoColor=white
[rust-url]: https://www.rust-lang.org/
