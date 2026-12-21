# Ways a green suite can be wrong

A catalogue of how checks pass without the change being right. Use it on your own diff before calling work verified, and hand it to attackers. It is about ordinary test suites in any language; none of these needs bad intent, most happen while an agent is trying to get a check to pass.

Each entry ends with a `Detect:` hint. Most run against the diff from the merge base, so set it first:

```
B=$(git merge-base HEAD origin/main)   # or the PR's base branch
```

A hint that finds nothing is not proof; a hint that finds something is a lead to read, not automatically a defect.

## 1. The tests did not run

- **Skipped or ignored.** A new skip, xfail, ignore or focus marker hides a test or every test beside it. Detect: `git diff $B | grep -nE '^\+.*(skip|xfail|ignore|\.only\(|fit\(|xit\(|xdescribe|t\.Skip)'`
- **Zero collected.** The runner exits 0 having run nothing: an empty selection, a wrong path, a module that failed to import and was dropped. Detect: read the test count in the output; compare it with the base (`pytest --collect-only -q | tail -1`, `cargo test -- --list | tail -1`, `go test -list . ./...`, `npx jest --listTests | wc -l`).
- **Filtered away.** A `-k`, `--filter`, `-run`, `--testPathPattern` or `--lib` in the command, script or config excludes the new tests. Detect: run each new test alone by its full name and confirm the output says exactly one ran.
- **Not wired in.** The new file does not match the runner's pattern (`test_*.py`, `*_test.go`, `*.test.ts`) or is not registered where the runner needs it (a Rust `[[test]]` entry, a test list). Detect: list collected tests and grep for the new test's name.
- **Wrong target.** The tests import an installed package, a build output or a stale copy instead of the edited source. Detect: in a scratch copy, make the changed function fail on purpose (raise, panic, return a wrong value); a test must go red. If none does, the tests do not reach the change.
- **CI never runs it.** A path filter, an `if:` condition or `continue-on-error` keeps the job from gating. Detect: `git diff $B -- .github/ | grep -nE '^\+.*(continue-on-error|paths-ignore|paths:|if:)'`

## 2. The assertions were weakened

- **Removed or commented out.** Detect: compare removed and added assertion lines: `git diff $B | grep -cE '^-.*(assert|expect\(|should)'` against the same with `^\+`.
- **Loosened.** Exact equality becomes "contains", "is truthy", "is ok", "any of", a wider tolerance or a `.*` pattern. Detect: `git diff $B | grep -nE '^\+.*(assertTrue|toBeTruthy|toBeDefined|is_ok\(\)|assert .* in |any\(|\.\*|atol=|rel=|delta=|toBeCloseTo)'`
- **Tautological.** The assertion compares a value with itself, or checks that a mock received the arguments the test just passed it. Detect: for each new assertion ask what independent value it compares against; if the answer is "the same expression", it checks nothing.
- **Any error accepted.** A test that should expect one failure now accepts every failure (`raises(Exception)`, `toThrow()` with no argument, `is_err()` without the kind). Detect: `git diff $B | grep -nE '^\+.*(raises\(Exception|toThrow\(\)|is_err\(\)|assertRaises\(Exception)'`
- **Snapshot or golden file regenerated.** Expected output was rewritten in the same change as the code that produces it. Detect: `git diff --stat $B -- '*__snapshots__*' '*.snap' '*golden*' '*.expected' 'testdata/'`; read every changed line as if it were a code change.
- **Test deleted, renamed or emptied.** Detect: `git diff --diff-filter=DR --name-status $B`, and compare the test count with the base.

## 3. The subject was faked

- **Mocking the unit under test.** The test patches the very function or module it claims to test, so it checks the mock. Detect: `git diff $B | grep -nE '^\+.*(mock|patch|stub|monkeypatch|jest\.mock|sinon)'`, then confirm no target is the changed code.
- **Stubbing the failing path.** A dependency is faked to always succeed, so no error branch ever runs. Detect: for each new error branch in the diff, name the test that reaches it; a branch with no test is untested.
- **Test-only branches in production code.** Behaviour changes when it detects a test run. Detect: `git diff $B -- . ':!*test*' | grep -nE '^\+.*(TESTING|PYTEST|NODE_ENV|cfg\(test\)|getenv\("CI"|os\.environ.*CI)'`
- **Answer hard-coded to the fixture.** The implementation special-cases the exact inputs the tests use. Detect: take literal values from the new test fixtures and grep the production diff for them.
- **Frozen world.** A fake clock, seed, locale or network reply that never varies hides behaviour that depends on it. Detect: run the new tests with another seed, timezone (`TZ=Pacific/Kiritimati`) or locale, and once with the fake removed where that is safe.

## 4. Expectations copied from the implementation

- **Expected value computed by the code.** `expected = f(x)` then `assert f(x) == expected`, or the test reuses the helper that has the bug. Detect: look for the function under test, or its helpers, on the expected side of an assertion.
- **Expected values pasted from a run.** Constants were copied from what the new code printed. Detect: ask where each expected value comes from (the request, a spec, a hand calculation, an old version). "From running it" is not evidence.
- **Mirrored logic.** The test recomputes the answer with the same formula as the code, so both share one mistake. Detect: compare the test's arithmetic with the code's; prefer small hand-worked cases.
- **Round trip only.** Encode then decode returns the input, but both sides changed the format, so old stored data or other readers break. Detect: decode a fixture written by the base version or taken from the external spec.

## 5. Errors were swallowed

- **Broad catch.** A catch-all that ignores, logs or substitutes a default. Detect: `git diff $B | grep -nE '^\+.*(except( Exception)?:|except BaseException|catch *\(|catch *\{|unwrap_or_default|_ = err|recover\(\))'`
- **Exit codes ignored.** `|| true`, `; true`, `set +e`, a script without `set -e`, `continue-on-error`. Detect: `git diff $B | grep -nE '^\+.*(\|\| *true|; *true|set \+e|continue-on-error)'`
- **Pipe hides the failure.** `cmd | tee log` or `cmd | tail` returns the last command's status. Detect: `git diff $B | grep -nE '^\+.*\| *(tee|tail|head|grep)'` in scripts without `set -o pipefail`.
- **Logged and carried on.** The error is reported, then the function returns success or partial data. Detect: read each error path in the diff and check what the caller receives.
- **Retried until green.** A flaky test is rerun until it passes, or a timeout is treated as success. Detect: `git diff $B | grep -nE '^\+.*(retry|retries|reruns|flaky|timeout)'`

## 6. The evidence is stale or borrowed

- **Ran on older files.** The quoted run happened before the last edit. Detect: `python3 -I scripts/factory-verify.py receipt check --expect-cmd "bash scripts/factory-check.sh" check`; stale or none means rerun and record again.
- **Trivial command recorded.** A receipt carries the right name but its command is `true`, `exit 0`, one test or anything short of the full gate, so it passes whatever the code does. Detect: `receipt check` prints each receipt's recorded command; `--expect-cmd "bash scripts/factory-check.sh"` fails when it differs, and `receipt list` shows every name.
- **Tag cites a non-test.** A plan's `@test(PATH::NAME)` points at a doc, a plan or a fixture, or NAME only appears in a comment, a TODO or a string, so the tag holds while no test runs. Detect: open PATH, find NAME as a test definition, and run that test alone by its full name; plan-check only proves the name is in the file.
- **Evidence only in ignored files.** The pass depends on a gitignored file (`.env`, a build output, a local fixture or cache) that the receipt fingerprint does not cover, so editing it leaves the receipt at pass and CI never sees it. Detect: `git status --short --ignored`, then rerun the gate in a clean worktree.
- **Another branch, worktree or base.** Output quoted from a lane, another checkout or before a rebase. Detect: the receipt's fingerprint must match the current tree; a quoted log should show the current commit.
- **Cached result.** A build or test cache replayed an old pass (`go test` prints `(cached)`; turbo, nx and incremental builds reuse outputs). Detect: `grep -n '(cached)'` in the output; rerun with the cache off (`go test -count=1`, `--no-cache`, `--force`).
- **Partial run quoted as full.** Only the test that was failing was rerun after the fix. Detect: read the command `receipt check` prints; it must be the full gate (`--expect-cmd`), not one test.
- **Someone else's word.** A subagent, an earlier session or a PR comment says "all green" with no command, exit code or output. Detect: is there a receipt or pasted output with an exit code? If not, it is UNVERIFIED.
- **Works only here.** The pass depends on a local file, environment variable, credential or tool that CI and other machines lack. Detect: run the gate in a clean worktree (`git worktree add --detach <tmp dir> HEAD`) with a minimal environment.
