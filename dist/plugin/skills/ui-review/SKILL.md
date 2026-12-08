---
name: ui-review
description: "Use when a change touches frontend or visual output (HTML, CSS, components, templates, charts, emails). Captures screenshots in a headless browser and has a different agent look at them."
---
Passing tests can still ship a button that renders off-screen. For a visual change, look at the result, with a reviewer that did not write it.

1. Start the app or open the built file locally. Only localhost URLs are allowed by default (no `file:`; for a built folder use `--serve DIR`); never point this at a production site.
2. Capture evidence: `node scripts/factory-ui-capture.mjs URL --out .factory/ui-review --selector '<key element>'` (add `--viewport WxH` for each size that matters; default is desktop and mobile). It needs the `playwright` package and a Chromium; the script installs nothing. Exit 3 means no browser: mark the UI change UNVERIFIED in the report and say so, do not claim it looks right.
3. Read `report.json` before the images: console errors, page errors, failed or blocked requests, and any selector that is missing, hidden or outside the viewport are defects to fix, not noise. Exit 1 means at least one of them, or a blocked request.
4. Start a read-only reviewer (`open-factory:adversarial-reviewer`, or the tool's equivalent) in a fresh context. Give it the goal, the acceptance criteria, the screenshot file paths and `report.json`, and ask concrete questions: is the element where the spec says, is the text readable and not clipped, does the mobile layout hold, do states (empty, error, long text) look right. It must report what it saw per image, and mark anything it could not see as UNVERIFIED. The author does not grade their own screenshots.
5. Fix real findings, capture again, and the output folder ignores itself, so screenshots stay out of commits. Put the viewports checked and the reviewer's verdict in the run record and PR description. A human still gives final sign-off on appearance.
