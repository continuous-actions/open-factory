<!-- Layout follows othneildrew/Best-README-Template (MIT): https://github.com/othneildrew/Best-README-Template -->
<a id="readme-top"></a>

[![Status][status-shield]][repo-url]
[![Rust and WASM][rust-shield]][repo-url]
[![Agents][agents-shield]][repo-url]
[![License][license-shield]][repo-url]

<br />
<div align="center">
  <h3 align="center">Open Factory</h3>

  <p align="center">
    A plug-and-play, tool-neutral software factory: drop it into a repo and let AI coding agents (Claude Code, Codex, Cursor, Gemini CLI, Copilot) plan, build, verify, review and report with minimal babysitting.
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
    <li><a href="#usage">Usage</a></li>
    <li><a href="#roadmap">Roadmap</a></li>
    <li><a href="#contributing">Contributing</a></li>
    <li><a href="#license">License</a></li>
    <li><a href="#contact">Contact</a></li>
    <li><a href="#acknowledgments">Acknowledgments</a></li>
  </ol>
</details>

<!-- ABOUT THE PROJECT -->
## About The Project

You give direction. Open Factory's agents investigate the repo, delegate to specialists, implement, run the checks, get an independent review and hand back a report that says what was verified and what was not. It asks you only about ambiguous product behavior, scope growth, destructive or external actions, and consequential architecture choices.

Why another kit? Most agent frameworks ask you to adopt a runtime, a methodology or a service. Open Factory is a small set of plain files you can read in ten minutes. See the [comparison](docs/comparison.md) with BMAD-METHOD, Spec Kit, claude-code-action, Ruflo and OpenHands.

### What is a software factory?

A software factory is a development setup that turns a request into verified, reviewed software through a repeatable pipeline, with people setting direction and approving the result instead of doing each step by hand. The name borrows from manufacturing: standard stations, quality gates at the end of each, and a record of what happened.

- **Origins.** The idea dates to the late 1960s, when R. W. Bemer (General Electric) and M. D. McIlroy (AT&T) proposed factory-style software production. Hitachi is credited with first labelling a software organization a factory, in 1969, and System Development Corporation tried it in the US in the mid-1970s. Michael Cusumano's [historical overview](https://dspace.mit.edu/handle/1721.1/48050) is the standard reference. Later work, such as Greenfield and Short's book *Software Factories* (2004), recast it around patterns, models and tooling.
- **Then versus now.** The classic factories relied on human teams, reusable components and heavy process. Today's version replaces the stations with AI agents: one plans, specialists implement, others test and review.
- **What a factory needs.** A contract the agents read (when to ask, what done means), specialist roles with limited tools, verification commands, independent review that does not trust the author, mechanical guards for rules that cannot have exceptions, and caps on time and spend.

### How Open Factory fits

#### The factory in one picture

```mermaid
flowchart LR
    A["💡 You have an idea"] --> B["📝 Agent writes a plan<br/>and what 'done' means"]
    B --> C["🛠️ Helpers build the parts<br/>at the same time"]
    C --> D["✅ Automatic checks<br/>format, lint, tests"]
    D --> E["🕵️ A different agent<br/>tries to break it"]
    E -->|problems found| C
    E -->|all clear| F["📬 Pull request<br/>with a plain report"]
    F --> G["🧑 You review and merge"]
```

Think of it as a small bakery. You order a cake, the baker plans it, helpers bake the layers, a taster who did not bake it tries a slice, and only then does it go in the box for you.

#### Who does what

```mermaid
flowchart TB
    YOU["🧑 You<br/>decide what to build<br/>and approve the result"]
    LEAD["🧭 Lead agent<br/>plans, splits the work,<br/>checks everyone's output"]
    YOU --> LEAD
    LEAD --> SCOUT["🔎 Scouts<br/>look things up, read-only"]
    LEAD --> BUILD["🔨 Builders<br/>write code and tests"]
    LEAD --> REV["🕵️ Reviewers<br/>read-only, did not write it"]
    REV --> SEC["🔒 Security and WASM checks"]
```

#### Safety nets

```mermaid
flowchart LR
    W["Agent works"] --> G1["🚧 Guards block secrets<br/>and flag risky code<br/>(Claude Code)"]
    G1 --> G2["🧪 CI must pass<br/>(your repo setting)"]
    G2 --> G3["🕵️ Independent review"]
    G3 --> G4["🔐 Protected main branch<br/>(your repo setting)"]
    CAP["⏱️ Time and spend caps<br/>(you set them per run)"] -.-> W
```

Open Factory packages these parts as files in your repo. CI, branch protection and run caps are settings you add yourself:

| Factory part | In Open Factory |
|---|---|
| Contract | `AGENTS.md`: a short statement of autonomy, workflow and commands (Claude Code and Gemini CLI import it) |
| Stations | Skills in `.agents/skills/`: `understand-plan`, `implement-verify`, `audit-deliver`, `land-pr` |
| Specialists | Eight subagents; Claude Code gets per-agent models, effort and read-only tool limits, other tools less |
| Quality gates | Independent read-only reviewers and a CI-gated, manual `land-pr` merge |
| Guard rails | Hooks and deny rules for secrets, production panics and formatting (enforced on Claude Code only today) |
| Limits | Per-agent turn limits in the kit; you add run caps (`--max-turns`, `--max-budget-usd`) and branch protection (see [unattended runs](docs/unattended.md)) |

It follows Anthropic's [Claude Code best practices](https://code.claude.com/docs/en/best-practices): judgment goes in prose, only zero-exception rules become hooks.

**Tool support.** `AGENTS.md` is the canonical contract, and each tool gets thin generated adapters. What you get differs by tool:

| Tool | Instructions | Skills | Agents | Path rules | Hook guards |
|---|---|---|---|---|---|
| Claude Code | yes | yes | yes | yes | enforced (hooks and deny rules) |
| Codex | yes | yes | yes | none from the kit | advisory |
| Cursor | yes | yes | yes | yes | advisory |
| Gemini CLI | yes | yes | yes | no | advisory |
| Copilot | yes | yes | yes | yes | advisory |

"Advisory" means the rule is written in the instructions and agents are told to follow it, but nothing blocks a break. Read-only reviewer roles carry tool or sandbox limits in every adapter that supports them (Claude Code, Codex, Gemini, Copilot, Cursor); hooks stay Claude Code only. CI loads the kit in the real Codex, Gemini and Claude Code CLIs; Cursor and Copilot are checked against their docs only, and Gemini CLI may be superseded by Antigravity CLI. See [adapters/README.md](adapters/README.md).

<p align="right">(<a href="#readme-top">back to top</a>)</p>

### Built With

* Markdown, Bash, Python 3 (the adapter generator) and [jq](https://jqlang.org/) (Claude Code hooks)
* Targets [![Rust][rust-badge]][rust-url] and WASM workspaces
* [AGENTS.md](https://agents.md) and [Agent Skills](https://agentskills.io) formats, with generated adapters for Claude Code, Codex, Cursor, Gemini CLI and Copilot
* GitHub Actions for CI

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- GETTING STARTED -->
## Getting Started

### Prerequisites

* An AI coding tool: Claude Code, Codex, Cursor, Gemini CLI or Copilot
* `jq` if you install the Claude Code adapter (its hooks need it)
* `git`, plus `cargo` for Rust verification, and the `wasm32-unknown-unknown` target if you build for WASM (`rustup target add wasm32-unknown-unknown`)
* `gh` (optional), for opening pull requests and `land-pr`

### Installation

Choose one method, not both: with both, the hooks fire twice.

1. Installer
   ```sh
   git clone https://github.com/continuous-actions/open-factory
   ./open-factory/install.sh --tool auto /path/to/your/rust-project
   ```
   `--tool` takes `claude,codex,cursor,gemini,copilot`, `all` or `auto`. `auto` detects `claude`, `codex`, `cursor` and `gemini` on your PATH or as existing folders, and Copilot by an existing `.github/instructions/`, and falls back to `claude`. `AGENTS.md`, `.agents/skills/` and `rules-src/` always install. Existing files are never overwritten. Conflicts land beside them as `*.factory-new`, and, for the Claude Code adapter, `.gitignore` gets one line appended.
2. Or, as a Claude Code plugin
   ```
   /plugin marketplace add continuous-actions/open-factory
   /plugin install open-factory@open-factory
   ```
3. Start your tool in the project (for example `claude`) and ask for something.

The plugin is Claude Code only and provides the agents, skills and hooks. For the contract (`AGENTS.md`/`CLAUDE.md`), path rules and the `.env` deny rules, use the installer or copy those files. With either method the hooks need `jq`.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- USAGE -->
## Usage

Describe an outcome, not steps:

> Add retry with backoff to the HTTP client in `crates/platform`. It must not affect `crates/core`.

The factory plans, implements, runs `cargo fmt`, `clippy`, tests and the wasm check, asks independent reviewers to attack the change, and reports. Checks it did not run are marked UNVERIFIED.

For overnight or CI runs, cap the run and protect `main`:

```sh
claude -p "<task>" --max-turns 50 --max-budget-usd 10
```

See the [quickstart](docs/quickstart.md), [how it works](docs/how-it-works.md), [unattended runs](docs/unattended.md) and [customizing](docs/customizing.md).

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- ROADMAP -->
## Roadmap

- [x] Kit: contract, skills, eight agents, hooks, rules
- [x] Installer and Claude Code plugin
- [x] CI, hook tests and an example Rust/WASM workspace
- [x] User docs and comparison
- [x] Tool-neutral layout: `AGENTS.md` canonical, adapters for Claude Code, Codex, Cursor, Gemini CLI and Copilot
- [ ] Hook guards for tools other than Claude Code (verify each tool's hook schema first)
- [ ] Choose and add a license

See the [open issues](https://github.com/continuous-actions/open-factory/issues) for proposed features and known problems.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- CONTRIBUTING -->
## Contributing

Contributions are welcome. Fork the repo, create a branch, edit the sources (`AGENTS.md`, `.agents/skills`, `agents-src`, `rules-src`), run `python3 -I adapters/generate.py` (CI fails on stale generated files), run `bash tests/run.sh` and `bash tests/hooks/run.sh` (CI also runs shellcheck and `python3 -I .github/scripts/validate-kit.py`) and open a pull request. Keep the kit small: a new hook needs a rule that truly has no exceptions, and anything with side effects should be a manual skill.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- LICENSE -->
## License

No license has been chosen yet, so all rights are reserved until one is added. (The example workspace's `Cargo.toml` metadata is a placeholder.)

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
[status-shield]: https://img.shields.io/badge/status-alpha-orange
[rust-shield]: https://img.shields.io/badge/Rust%20%2B%20WASM-ready-informational
[agents-shield]: https://img.shields.io/badge/agents-8-blue
[license-shield]: https://img.shields.io/badge/license-not%20chosen-lightgrey
[rust-badge]: https://img.shields.io/badge/Rust-000000?logo=rust&logoColor=white
[rust-url]: https://www.rust-lang.org/
