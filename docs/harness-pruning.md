# Pruning the harness as models improve

Source: Lance Martin, "Unhobbling agent harnesses" (claude.dev). Structure that helped an older model can hold a newer one back, so a harness needs periodic pruning, measured with evals (score and cost) before and after.

## Where Open Factory already agrees

| Article guidance | In Open Factory |
|---|---|
| Few fixed rules; give goal, reason, completion criteria | `AGENTS.md` is a short map. Skills state the goal and the check that proves it. |
| Hooks only for zero-exception rules | Hooks cover secrets, connector side effects, the audit log and end-of-turn gates (format, tests, lint). Protected paths and merges are enforced by scripts (`pr-guard-paths.sh`, `safe-merge.sh`). Everything else is a skill or prose. The Stop-time gates are the heaviest ritual left; review them on each model change. |
| Prefer general tools (shell, git) to narrow ones | The factory adds scripts for boundaries (gate, tiers, safe-merge), not for tasks the agent can do with a shell. |
| Do not mandate delegation | Reviewers are required where independence matters (risk tiers). `implement-verify` makes implementation delegation optional; `AGENTS.md` still directs delegating broad exploration and review, which is the next candidate to soften. |
| Right-size review | `audit-deliver` scales reviewers to diff size and risk tier, and fans out nothing for docs. |
| Show real limits | `factory-run.sh` now puts its caps in the prompt (turns and spend only for tools that enforce them, i.e. Claude). |
| Unattended runs report problems | `factory-run.sh` asks for a "Harness problems" section in the agent's final report. The runner keeps the final report (first 20 KB, well-known token shapes redacted, untrusted text) as `.factory/runs/<id>.report.md` and copies the list items under that heading into `harness_problems` in the run record; `factory-insights.py suggest` proposes a lesson when the same problem recurs. |

## Prune checklist (run when the model changes)

1. `python3 -I scripts/factory-skills.py lint` warns on boosters (IMPORTANT, CRITICAL, MUST, ALWAYS, NEVER, "be extra careful", "double-check your ...") in skill bodies. Replace each with the goal and the reason, or delete it. Keep a rule only if it enforces a boundary (secrets, merges, scope), and say when it applies and why.
2. Remove verification rituals the model now does itself (re-reading its own output, repeated re-checks). Keep checks that run commands against completion criteria.
3. Remove mandatory sub-agent roles that mirror an org chart. Keep read-only independent review, which exists for independence and not for capability.
4. If output looks shallow, raise effort before adding instructions.
5. Compare before and after with the eval harness (`docs/eval-baselines.md`, `tests/eval-compare`) on score and cost. Keep the change only if score holds and cost does not rise.

## Limits

The lint matches only uppercase emphasis words (plus "be extra careful" and "double-check your/all/every" in any case), so ordinary "never merge" boundary rules stay quiet. It is a prompt to review, not a verdict: a warning in a skill is a question to answer, not an order to delete.
