# Loop engineering: the four layers in Open Factory

> A decent model with a great harness consistently beats a great model with a bad harness.

This page maps the "loop engineering" framing from Google Cloud's developer relations team (Logan Hennessy and Smitha Kolan) onto Open Factory. The idea: a coding agent is a model with tools inside a `while` loop, and a raw loop is brittle. You make it trustworthy by engineering four layers around it, each fixing one failure mode. The harness treats the model as a black box, so everything below works with any tool that reads `AGENTS.md`.

| Layer | Failure it fixes | Open Factory has | Gap closed here |
|---|---|---|---|
| 1. Learn | Statelessness, context rot | `AGENTS.md` map, lessons store, on-demand skills | none |
| 2. Guard | Author bias, false-green builds | Hooks, stack gate, sandbox, tests-first | trace check that tests ran after the last edit |
| 3. Review | Subtle debt, visual bugs | Independent reviewers, risk tiers | `ui-review` skill and screenshot capture |
| 4. Score | Silent regressions in the harness | Hook evals, model evals, promote/reject gate | `factory-trace-eval.py` behavioral checks |

## Layer 1: Learn (manage the context window)

| Article point | Where it lives |
|---|---|
| Concise context map | `AGENTS.md` is canonical and short; `CLAUDE.md` and `GEMINI.md` only import it (`adapters/`). Path-scoped rules load only for matching files (`rules-src/`). |
| Persistent memory | `.factory/memory/` lessons with source and evidence, briefed per path, activated only by a human-reviewed change ([memory](memory.md)); run records in `.factory/runs/` ([run evidence](run-evidence.md)); the `understand-plan` skill writes the plan and acceptance criteria down before work starts. |
| Modular skills loaded on demand | `.agents/skills/` (`understand-plan`, `implement-verify`, `audit-deliver`, `learn`, `ui-review`, ...). Only the one-line descriptions sit in context; a skill body loads when it applies. Skill lifecycle and linting: [skills lifecycle](skills-lifecycle.md). |

## Layer 2: Guard (deterministic checks)

| Article point | Where it lives |
|---|---|
| Sandboxed execution | Sandbox and egress allowlist in [unattended](unattended.md); layered security in [security](security.md). |
| Linters, type-checkers, SAST, structural tests | `scripts/factory-check.sh` and the stack-aware `scripts/factory-stack.sh` ([stacks](stacks.md)) run fmt, lint, type-check and tests for Rust, Node, Python, Go and Java and never report a false green. End-of-turn hooks feed lint and type errors back into the loop. `secret-guard` and the panic scan are hooks because they have no exceptions. |
| Test suites and TDD | `implement-verify` writes failing tests first, loops until green and never weakens a test. A failing check goes back to the agent, not to a human. The gate run is recorded as a receipt tied to the working tree, so a green run on older files reads as stale, not pass ([verification](verification.md)). |
| "Update the skill and lock in a regression test" | `learn` decides whether a failure becomes a test or eval case first, a lesson second ([memory](memory.md)). |

## Layer 3: Review (semantic and multimodal)

| Article point | Where it lives |
|---|---|
| Independent reviewer in a fresh context | `audit-deliver` starts read-only reviewers that never wrote the code, one concern each, routed by risk tier (T0 to T3, humans only for T3): [risk tiers](risk-tiers.md). New reviewers are tracked and red-teamed: [reviewer trust](reviewer-trust.md). |
| Adversarial verification | The `attack-verify` skill: for T2/T3 or sensitive work, two independent attackers try to break the change, each break backed by command, exit code and output, with a catalogue of ways a green suite can be wrong ([verification](verification.md)). |
| Review findings feed back into the loop | The orchestrator validates each finding, fixes or rejects it with a reason, re-verifies, and records the result in the run record. |
| Multimodal UI inspection | The `ui-review` skill. `scripts/factory-ui-capture.mjs` opens the page in headless Chromium at several viewports, saves screenshots, and records console errors, failed requests and whether key elements are visible and on-screen. A reviewer agent then looks at the images. It only visits localhost unless you allow a host, and refuses `file:` URLs. See [UI review](ui-review.md). |

## Layer 4: Score (evaluate the harness itself)

| Article point | Where it lives |
|---|---|
| Macro end-to-end benchmarks | `evals/run_models.py` runs the same tasks with and without the kit and grades them with independent checks. `evals/compare.py` is a promote/reject/inconclusive gate against stored baselines ([eval baselines](eval-baselines.md)). Public suites such as Terminal-Bench are not wired in; the model layer has not been run yet, so there are no uplift numbers. |
| Fast behavioral evals on the session trace | `scripts/factory-trace-eval.py`: pytest-style checks over the sequence of tool calls. Did it run the tests after its last edit, read a file before editing it, stay out of `.env`, avoid a force push, ask before editing, get a review? See [trace evals](trace-evals.md). Hook evals (`evals/run_hooks.sh`) and red-team fixtures check the guards themselves. |

Without layer 4, changing `AGENTS.md`, a skill or a hook is guesswork. The loop for a harness change is: edit, run the hook evals and trace checks on recorded sessions, run the compare gate, and only then merge.

## Honest limits

- Trace checks tell you what the agent did, not whether the code is right. They are a regression net for the harness, not a substitute for tests or review.
- The UI capture needs `playwright` and Chromium, which the kit does not install. Without them the skill marks the UI change UNVERIFIED rather than guessing. The screenshot review is only as good as the reviewing model; a human still signs off on appearance.
- Not run yet: the model evals, a live trace from every supported tool (the audit-log payloads for Codex, Cursor, Gemini and Copilot come from docs, so UNVERIFIED), and public macro benchmarks.
