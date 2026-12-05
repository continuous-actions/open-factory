#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # the chk() expressions are intentionally single-quoted and eval-ed
# Manifest, update, uninstall and --workflow for install.sh. Usage: bash tests/lifecycle.sh
set -u
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
inst() { bash "${K:-$kit}/install.sh" "$@"; }

# 1. install writes a manifest, re-running changes nothing
d="$tmp/a"; mkdir -p "$d"
inst --tool claude,codex "$d" >/dev/null 2>&1
chk "manifest written" '[ -f "$d/.open-factory/manifest.json" ]'
chk "manifest lists kit version" 'grep -q "\"version\": \"[0-9]" "$d/.open-factory/manifest.json"'
chk "manifest records a file hash" 'grep -qE "\"AGENTS.md\": \"[0-9a-f]{64}\"" "$d/.open-factory/manifest.json"'
cp "$d/.open-factory/manifest.json" "$tmp/m1"
out=$(inst --tool claude,codex "$d" 2>&1)
chk "re-run is idempotent (manifest identical)" 'cmp -s "$tmp/m1" "$d/.open-factory/manifest.json"'
chk "re-run creates no .factory-new" '[ -z "$(find "$d" -name "*.factory-new")" ]'

# 2. update: a changed kit file overwrites an untouched copy; a locally edited one is kept with .factory-new
k="$tmp/kit"; mkdir -p "$k"; (cd "$kit" && tar --exclude=.git -cf - .) | (cd "$k" && tar xf -)
printf '\n<!-- kit v2 -->\n' >> "$k/.claude/agents/rust-specialist.md"
printf '\n<!-- kit v2 -->\n' >> "$k/.claude/agents/test-engineer.md"
printf '\n<!-- my edit -->\n' >> "$d/.claude/agents/test-engineer.md"
out=$(K="$k" inst --tool claude,codex "$d" 2>&1)
chk "update overwrites an untouched file" 'grep -q "kit v2" "$d/.claude/agents/rust-specialist.md" && echo "$out" | grep -q "^updated .claude/agents/rust-specialist.md"'
chk "update keeps a locally edited file" 'grep -q "my edit" "$d/.claude/agents/test-engineer.md" && ! grep -q "kit v2" "$d/.claude/agents/test-engineer.md"'
chk "update leaves the kit copy of an edited file beside it" '[ -f "$d/.claude/agents/test-engineer.md.factory-new" ]'
chk "update changes no other file to .factory-new" '[ "$(find "$d" -name "*.factory-new" | wc -l)" -eq 1 ]'

# 3. uninstall removes unmodified kit files, keeps edits, prunes empty dirs
out=$(inst --uninstall "$d" 2>&1); rc=$?
chk "uninstall exits 0" '[ "$rc" = 0 ]'
chk "uninstall keeps the edited file" '[ -f "$d/.claude/agents/test-engineer.md" ] && echo "$out" | grep -q "kept .claude/agents/test-engineer.md"'
chk "uninstall removes unmodified files" '[ ! -e "$d/.claude/agents/rust-specialist.md" ] && [ ! -e "$d/AGENTS.md" ] && [ ! -d "$d/.codex" ]'
chk "uninstall removes the manifest" '[ ! -e "$d/.open-factory" ]'
chk "uninstall leaves only the edit and its .factory-new" '[ "$(find "$d" -type f ! -name .gitignore | wc -l)" -eq 2 ]'
out=$(inst --uninstall "$d" 2>&1); rc=$?
chk "uninstall without a manifest fails" '[ "$rc" = 1 ]'

# 4. uninstall restores what the installer changed in your own files
d="$tmp/b"; mkdir -p "$d/.claude"
printf '# mine\n' > "$d/AGENTS.md"; printf 'x\n' > "$d/CLAUDE.md"; printf 'target\n' > "$d/.gitignore"
printf '{"permissions":{"deny":["Bash(rm -rf /)"]}}\n' > "$d/.claude/settings.json"
cp "$d/AGENTS.md" "$tmp/agents.orig"; cp "$d/CLAUDE.md" "$tmp/claude.orig"; cp "$d/.gitignore" "$tmp/gi.orig"; cp "$d/.claude/settings.json" "$tmp/settings.orig"
inst --tool claude "$d" >/dev/null 2>&1
chk "installer linked your instruction files" 'grep -q open-factory "$d/AGENTS.md" && grep -q open-factory "$d/CLAUDE.md"'
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall restores AGENTS.md" 'cmp -s "$tmp/agents.orig" "$d/AGENTS.md"'
chk "uninstall restores CLAUDE.md" 'cmp -s "$tmp/claude.orig" "$d/CLAUDE.md"'
chk "uninstall restores .gitignore" 'cmp -s "$tmp/gi.orig" "$d/.gitignore"'
chk "uninstall restores settings.json from the backup" 'cmp -s "$tmp/settings.orig" "$d/.claude/settings.json"'
chk "only your original files remain" '[ "$(find "$d" -type f | wc -l)" -eq 4 ]'

# 5. the issue-to-PR workflow is opt-in
d="$tmp/c"; mkdir -p "$d"
inst --tool codex "$d" >/dev/null 2>&1
chk "workflow is off by default" '[ ! -e "$d/.github/workflows/factory.yml" ]'
out=$(inst --tool codex --workflow "$d" 2>&1)
chk "--workflow installs the workflow and publish script" '[ -f "$d/.github/workflows/factory.yml" ] && [ -f "$d/scripts/factory-publish.sh" ]'
chk "--workflow warns that setup is needed" 'echo "$out" | grep -q "NOT active until you"'
chk "--workflow files are in the manifest" 'grep -q "workflows/factory.yml" "$d/.open-factory/manifest.json"'
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall removes the workflow" '[ ! -e "$d/.github/workflows/factory.yml" ]'
exit $fail
