# TODO

## Release
- [ ] Main CI is red (test, installer, tool-smoke, pwsh parity, task-board jobs fail on main as of 2026-12-08, independent of this file). Get it green before tagging v0.1.0.
- [ ] Tag and publish v0.1.0 (on hold until the product owner says go). The changelog and the tag-triggered release workflow are already on main; the tag must match the version in `.claude-plugin/plugin.json` and `marketplace.json`. Release tags could not be pushed from the cloud sessions (blocked), so tag from a machine with push access: `git tag -a v0.1.0 <main-sha> && git push origin v0.1.0`.
- [ ] After tagging, confirm the release workflow publishes; it has never run.
- [ ] Add `.github/scripts/release-notes.sh` to the shellcheck list in `ci.yml`, and a CI step that checks `CHANGELOG.md` has a section for the plugin version.
- [ ] Decide which open PRs (#21, #40, #45, #46, #47) land before 0.1.0, and fold them into the changelog.
