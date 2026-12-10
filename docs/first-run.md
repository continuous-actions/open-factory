# First 5 minutes (any stack)

1. Install: `./open-factory/install.sh --tool claude /path/to/project` (add `--verbose` to read every note).
2. Commit the kit on your **default branch** with the command in the NEXT STEP box, then push. (`install.sh --commit` runs that command for you in a git repo; it refuses when you already have staged changes. PowerShell: `install.ps1` has no `--commit`, run the printed commands.) Want to see the guards, gate and audit work first? `bash scripts/factory-demo.sh` in the kit runs a scripted, model-free demo: [demo](demo.md). Lanes, the runner and CI read the guard scripts from there.
3. `bash scripts/factory-stack.sh --list` shows the checks the gate will run for your stack (tab separated: stack, name, command). No row for your tests means none are configured yet.
4. `bash scripts/factory-check.sh` runs those checks now. Fix or note anything red before you ask the agent for work, so a failure is not blamed on its change.
5. `bash scripts/risk-tier.sh --explain` grades your working-tree change (details: [risk tiers](risk-tiers.md)); a fresh kit install itself reads as T3. T3 means a guard path changed (`.claude/`, `.agents/`, `scripts/factory-*`, `.factory/stack.conf`, workflows, ...) and a human must review it before it merges.
6. To add your first test command, put one `name=command` line in `.factory/stack.conf` (for example `node-test=npm test` or `python-pytest=pytest -q`; the file's comments and [stacks](stacks.md) list the names). Names from the table replace that check, new names add a custom one.
7. Because `.factory/stack.conf` is a guard path, edit it yourself, commit it straight to the default branch and push, before starting lanes or a feature branch. Editing it inside a feature branch turns that branch T3 and every later lane would inherit the review.
8. Re-run `bash scripts/factory-stack.sh --list` and `bash scripts/factory-check.sh` to confirm the new check runs and passes.
9. Start your tool in the project and ask for one small change ("add a test for X"). Read the report: it lists what was verified and what was not.
10. Remove the kit any time with `./open-factory/install.sh --uninstall /path/to/project` (only unmodified kit files go). It refuses while a merge, rebase or cherry-pick is in progress (finish or abort it first, or pass `--force`).
11. To check an installed project without changing it, run `bash scripts/factory-demo.sh --project .` from its root: it lists the stack, runs the gate, grades the current diff and probes the installed secret guard with stub JSON. It makes no edits and no commits.
