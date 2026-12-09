# Roadmap: beyond code repos

Status: **planned, mostly not built.** Today Open Factory is a kit for code repositories (Rust, TypeScript, Python, Go, Java). Two pieces exist: `scripts/factory-docs.sh` (Markdown lint when `markdownlint` is installed, plus a relative link and anchor check) and `.claude/hooks/connector-guard.sh` (blocks connector tools whose names send, publish, delete, cancel or share, unless a human starts the session with `OPEN_FACTORY_ALLOW_RELEASE=1` (turns all release blocking off) or lists single tools in `OPEN_FACTORY_ALLOW_TOOLS`; Claude Code only and name-based; it also blocks `move`, `restore`, `execute` and `run_action` style names, but a catch-all tool with an innocuous name still passes; it is a safety net and not a permission model). This page describes where it is going, what would stay the same and what has to be solved first. Nothing here is a commitment to a date.

## Idea

The factory loop is not specific to code: take a request, investigate, delegate to specialists, produce a result, check it, get an independent review, and hand back a report of what was and was not verified. A repo is one kind of place where that loop runs. The goal is to let the same kit be set up for the four targets below, with people setting direction and approving anything consequential.

## Targets

| Target | A "workspace" would be | Typical request | Delivered as |
|---|---|---|---|
| Code repo (today) | A git repository | "Fix this bug" | Pull request, or a branch commit when there is no GitHub remote |
| Knowledge base | A wiki or docs space | "Merge the three onboarding pages and fix stale links" | A proposed edit set with a link report |
| Support | A ticket queue and its help articles | "Triage today's tickets and draft replies" | Draft replies and proposed tags; a human applies tags and sends |
| Office tasks | A drive folder, mailbox and calendar scope | "Prepare the monthly report from these sheets" | A draft document or spreadsheet; any send or file action waits for approval |
| Customer portal | The portal's content and copy only (not login, billing or permission settings) | "Add a billing FAQ" | A staged change with a preview; billing text flagged for compliance review |

## What would stay the same

- **The shape of the contract.** One canonical `AGENTS.md` with thin adapters per tool. Its content is engineering-specific today, so each workspace type would get its own contract sections on a shared core (when to ask, what done means).
- **The generic roles.** An orchestrator that owns the result, read-only explorers, an independent reviewer that did not author the work. The Rust, WASM and test specialists are code-specific; other types would define their own.
- **The stages.** Understand and plan, implement and verify, audit and deliver.
- **The report.** Every run ends with what was checked, what was not, and what needs a human. Judgment, such as tone, is reported as reviewer opinion, never as a passed check.
- **Caps on time and spend.** These matter more once triage runs on a schedule.

## What would change

- **Workspace manifest.** A small file says what the agent may read, what it may change and where drafts go. A repo needs none, so existing installs keep working. The format is a new public interface and needs the owner's approval before it is built.
- **Connectors instead of a shell.** Reads and writes go through connectors the host tool provides (for example MCP servers) and are declared per scope. Connectors belong to the host tool; the kit stays plain files, with no runtime of its own, unless that trade-off is revisited.
- **Three permission levels.** *Read*; *draft* (write to a staging area that is not visible outside the workspace); *release* (send, publish, or change anything customer-visible). Draft and release are off by default.
- **Release is human-initiated.** Release happens through a manual, user-invoked skill, following the `land-pr` pattern. There are no standing rules that release automatically.
- **The manifest is permission config.** It is owned by a human and guarded like tool settings: the agent never edits it. Scopes are enforced with tool permissions and deny rules on connector write tools, not with prose.
- **New guards.** Today's guards cover `.env` paths, secret-looking writes and Rust code, and the connector guard above is the first that sees connector calls. Zero-exception rules for non-code work (no release, no write outside scope) need new guards, verified in live sessions. Pilots would run on Claude Code only until the other tools' hooks are verified live.
- **Checks instead of a test suite.** Mechanical checks per type: link and reference checks, numeric reconciliation against source sheets, redaction scans. Duplicate and staleness findings are reviewer judgment.
- **Records without git.** Each run keeps a log of IDs and URLs (with tokens and query strings removed) for sources read, changes proposed and checks run, not their content, so customer data does not end up in logs.

## Risks to resolve before building

- **Untrusted input.** Tickets and email are written by outsiders. The existing guidance is not to wire the factory to input from people without write access (`docs/unattended.md`). Runs that read such text would hold no connector that can release, send or reach outside the workspace, and reviewers would check drafts for injected content. `AGENTS.md` says such text is data, but nothing enforces that today. Mailboxes also hold reset links and 2FA codes.
- **Credentials.** Unattended runs must not hold production credentials today. These targets need least-privilege, read-only or sandbox credentials. Pilots run against a test tenant or an export, never production.
- **Undo.** Code has git revert and, once you enable it, a protected main branch. For each connector we would need proof that drafts are not externally visible (many wikis publish on save, shared drafts are seen by colleagues, a calendar hold can send invites) and that changes are versioned and revertable.
- **Personal and customer data.** Redaction, retention and where logs may live are undecided.
- **Review quality.** How to review spreadsheets and designs independently is open. Large batches of "held for send" drafts invite rubber-stamping. Data-protection and AI-disclosure duties for customer messages are not yet assessed.

## Proposed order and gates

1. **Workspace manifest and scope convention**, with a repo as the first (implicit) manifest.
2. **Knowledge base pilot, stored in git** (docs-as-code). It reuses pull requests, history and branch protection and has no connector write risk.
3. **Support drafts, human send.** Gate: credential model and personal-data handling decided. Text only, so it does not wait on the spreadsheet-review question.
4. **Office tasks.** Gate: an approach to reviewing non-text artifacts.
5. **Customer portal**, last, because it is customer-visible.

A step is done only when it has: a checked-in example manifest, fixtures or a sandbox tenant, a test showing that draft and release are blocked by default, a run record, a list of tools verified live, and a human maintainer's sign-off. An agent review alone is not enough for anything customer-facing.
