# UI review: look at the result

Tests can pass while a button renders off-screen. For frontend or visual changes the `ui-review` skill adds a step: capture the page, then have a different agent look at it.

```
node scripts/factory-ui-capture.mjs http://localhost:5173 --out .factory/ui-review \
  --viewport 1280x800 --viewport 390x844 --selector '#checkout-button'
node scripts/factory-ui-capture.mjs --serve dist /index.html      # a built folder, served on a loopback port
```

Writes `shot-<WxH>.png` per viewport and `report.json`:

- console errors, uncaught page errors, failed requests;
- requests the capture blocked (any host other than localhost, `127.0.0.1`, `[::1]` or one you name with `--allow-host`), and any HTTP status of 400 or more on the page;
- for each `--selector`: whether it exists, is visible, and sits inside the viewport.

Exit 0 means captured and clean, 1 captured but something above is wrong (including any blocked request), 2 usage (including an invalid selector), 3 no `playwright` package or browser (the script installs nothing), 4 capture failed (page unreachable, timeout). Set `OPEN_FACTORY_BROWSER` to a Chromium binary, and `OPEN_FACTORY_BROWSER_NO_SANDBOX=1` only inside a container. `--full-page` captures the whole scroll height.

The reviewer is a read-only agent in a fresh context given the goal, acceptance criteria, image paths and `report.json`. It reports what it saw per image and marks what it could not see UNVERIFIED. A human still gives final sign-off on how it looks. Without a browser the report says the UI change is UNVERIFIED; it never claims it looks right.

Limits: screenshots depend on the model's vision and on test data that exercises the states you care about (empty, error, long text). Animations and hover states are not captured. Tests: `bash tests/ui-capture/run.sh` (capture tests skip when no browser is available).

Safety: `file:` URLs are refused, because a page could embed any local file (a `.env`, for example) in the screenshot. `--serve DIR` serves only that folder, never dotfiles. The output folder gets its own `.gitignore` so evidence is not committed, and `report.json` keeps URLs without query strings. The host restriction is a convenience guard, not an egress boundary: redirects, WebSockets and DNS prefetch may not be intercepted, and service workers are blocked. The sandbox allowlist in [unattended runs](unattended.md) is what actually stops outbound traffic.
