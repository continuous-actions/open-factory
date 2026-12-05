# Write a prompt that works

## Say what, where and how you will know it is done
| Instead of | Try |
|---|---|
| "Fix the login bug" | "Users are logged out after 5 minutes although sessions should last 24 hours. Look at token refresh in `crates/platform`, write a failing test that shows it, then fix it." |
| "Add a settings page" | "Follow the pattern in the profile page. Add a settings page with a dark-mode toggle. No new libraries. Done when the existing tests pass and a new test covers the toggle." |

Name the files, describe the symptom, and say what finished looks like. Those are the things the agent cannot work out from the code on its own.

## If the first result is weak, retry with a sharper prompt
Do not argue with the result across ten messages. Long correction threads pile up confusion.

1. Note what was wrong in one sentence (for example "it changed the public API").
2. Start a fresh run with the original request plus a sharper instruction ("do not change any public function signatures").
3. Do the retry on a new branch or worktree (for example `claude -w retry` on Claude Code), or throw the first attempt away, so the two results are separate. Keep the better one.

Small, fresh retries are usually better than one long conversation.

## Ask for a plan first on anything non-trivial
Ask for pseudocode or a short plan and the list of error cases before any code. Approve or adjust it, then let the agent run. Checking a plan takes a minute; unpicking a wrong build takes much longer.

## Give it things instead of describing them
Paste the stack trace, the log lines, a screenshot of the broken screen, or the link to the spec. Remove passwords, tokens and customer data first: pasted text skips the secret guards. A link only works if your tool can fetch it and the page is public; for private docs, paste the text.
