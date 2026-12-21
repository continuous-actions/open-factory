# Open Factory docs

| Page | Read it when |
|---|---|
| [Quickstart](quickstart.md) | You want the kit running in a Rust project in five minutes |
| [How it works](how-it-works.md) | You want to know what each agent, skill, hook and deny rule does |
| [Running unattended](unattended.md) | You are about to leave it running overnight or in CI |
| [Customizing](customizing.md) | You want to change policy, add agents or skills, or relax a hook |
| [Runbooks](runbooks/README.md) | You want a short step-by-step for prompting, troubleshooting, reviewing a PR or running overnight |
| [Run evidence](run-evidence.md) | You want to audit a run, or know what the agent records and what review costs |
| [Project memory](memory.md) | You want the agent to keep lessons across sessions, or to review, expire or roll one back |
| [Eval baselines](eval-baselines.md) | You want to know if a change made the factory better: baselines, the promote/reject gate, dev vs held-out |
| [Run insights](insights.md) | You want recurring problems mined from past runs and turned into candidate lessons |
| [Skills lifecycle](skills-lifecycle.md) | You want to lint the skills, keep key skill rules from being deleted, or turn repeated lessons into a skill proposal |
| [Verification](verification.md) | You want "done" tied to current evidence: plan files with tagged scenarios, receipts, pass/fail/unchecked, adversarial attack rounds and the cheat catalogue |
| [Issue to pull request](issue-to-pr.md) | You want a labelled GitHub issue to become a draft PR. Needs an Anthropic API key, the Claude GitHub App and the Actions pull-request setting; the PR does not start CI by itself |
| [Stack profiles](stacks.md) | Your project is Node, Python, Go or Java, or you want to know what `factory-check.sh` actually ran. [Writing a new profile](stack-profiles.md) |
| [Parallel lanes](parallel-lanes.md) | You want several agents on separate files at once, in git worktrees, with the file-ownership rule machine-checked |
| [Headless runner](factory-run.md) | You want a capped, auditable unattended run with Claude Code, Codex or Gemini CLI, with optional plan approval |
| [Loop engineering](loop-engineering.md) | You want to see how Open Factory covers the four layers of a trustworthy agent loop (learn, guard, review, score) and what is still missing |
| [Harness pruning](harness-pruning.md) | You are changing models and want to prune rituals, boosters and mandatory roles from the harness |
| [Trace evals](trace-evals.md) | You want fast checks on what the agent did: tests run after the last edit, files read before edits, no secrets, no force push |
| [UI review](ui-review.md) | You changed frontend code and want screenshots in a headless browser inspected by a reviewer |
| [Gap analysis](competitive-gaps.md) | You want to know how the kit compares with hosted agent builders and what is still missing |
| [Roadmap](roadmap.md) | You want to know where the kit is going, including non-code uses |
| [Comparison](comparison.md) | You are choosing between Open Factory and other tools |

Open Factory follows Anthropic's [Claude Code best practices](https://code.claude.com/docs/en/best-practices): a short `AGENTS.md` for judgment, hooks and deny rules only for rules with no exceptions, and read-only reviewers.
