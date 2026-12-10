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

# 6. a hostile manifest cannot point uninstall outside the target
d="$tmp/h/proj"; mkdir -p "$d/.open-factory"; echo victim > "$tmp/h/victim.txt"; vh=$(sha256sum "$tmp/h/victim.txt" | cut -d' ' -f1)
printf '{\n  "kit": "open-factory",\n  "files": {\n    "../victim.txt": "%s"\n  },\n  "links": [\n    "../victim.txt:pointer"\n  ],\n  "gitignore": false\n}\n' "$vh" > "$d/.open-factory/manifest.json"
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall ignores ../ manifest entries" '[ -f "$tmp/h/victim.txt" ] && [ "$(cat "$tmp/h/victim.txt")" = victim ]'
# a symlinked folder is not followed out of the target
d="$tmp/s/proj"; mkdir -p "$d" "$tmp/s/out"; inst --tool claude "$d" >/dev/null 2>&1
mv "$d/.claude/hooks" "$tmp/s/out/hooks"; ln -s "$tmp/s/out/hooks" "$d/.claude/hooks"
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall does not delete through a symlinked folder" '[ -f "$tmp/s/out/hooks/secret-guard.sh" ]'
# planted symlinks at the manifest path (and a stray .tmp) are not written through; the installer's temp file has a random name
d="$tmp/t/proj"; mkdir -p "$d/.open-factory"; echo keep > "$tmp/t/target"; echo keep > "$tmp/t/target2"
ln -s "$tmp/t/target" "$d/.open-factory/manifest.json.tmp"; ln -s "$tmp/t/target2" "$d/.open-factory/manifest.json"
inst --tool codex "$d" >/dev/null 2>&1
chk "install does not write through a manifest.json symlink" '[ "$(cat "$tmp/t/target2")" = keep ] && [ "$(cat "$tmp/t/target")" = keep ]'
chk "the manifest symlink was not replaced by the installer" '[ -L "$d/.open-factory/manifest.json" ]'
# a committed manifest cannot make uninstall delete files outside the kit's own paths, or anything inside .git
d="$tmp/g/proj"; mkdir -p "$d/.open-factory" "$d/.git" "$d/src" "$d/.GIT"; echo x > "$d/.git/config"; echo y > "$d/src/main.rs"; echo z > "$d/.claude-note"; echo w > "$d/.GIT/hooks"
{ printf '{\n  "kit": "open-factory",\n  "files": {\n'
  printf '    ".git/config": "%s",\n' "$(sha256sum "$d/.git/config" | cut -d' ' -f1)"
  printf '    ".GIT/hooks": "%s",\n' "$(sha256sum "$d/.GIT/hooks" | cut -d' ' -f1)"
  printf '    ".claude/.git/x": "%s",\n' "$(printf x | sha256sum | cut -d' ' -f1)"
  printf '    ".claude-note": "%s",\n' "$(sha256sum "$d/.claude-note" | cut -d' ' -f1)"
  printf '    "src/main.rs": "%s"\n' "$(sha256sum "$d/src/main.rs" | cut -d' ' -f1)"
  printf '  },\n  "links": [],\n  "gitignore": false\n}\n'; } > "$d/.open-factory/manifest.json"
mkdir -p "$d/.claude/.git"; echo x > "$d/.claude/.git/x"
out=$(inst --uninstall "$d" 2>&1)
chk "uninstall deletes only known kit paths, never .git" '[ -f "$d/.git/config" ] && [ -f "$d/.GIT/hooks" ] && [ -f "$d/.claude/.git/x" ] && [ -f "$d/src/main.rs" ] && [ -f "$d/.claude-note" ] && echo "$out" | grep -q "ignored manifest entry"'

# 7. a kit settings.json that changes between versions does not leave kit hooks behind after uninstall
d="$tmp/u"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1
k2="$tmp/kit2"; mkdir -p "$k2"; (cd "$kit" && tar --exclude=.git -cf - .) | (cd "$k2" && tar xf -)
jq '.permissions.deny += ["Read(./zzz-secret)"]' "$k2/.claude/settings.json" > "$k2/s.json" && mv "$k2/s.json" "$k2/.claude/settings.json"
out=$(K="$k2" inst --tool claude "$d" 2>&1)
chk "update refreshes an untouched settings.json" 'grep -q zzz-secret "$d/.claude/settings.json"'
chk "update takes no backup of the kit's own file" '[ ! -e "$d/.claude/settings.json.factory-backup" ]'
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall leaves no settings.json the user never had" '[ ! -e "$d/.claude/settings.json" ]'

# 8. a modified hook config keeps the guard scripts it runs
d="$tmp/v"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1
jq '.permissions.allow += ["Bash(ls)"]' "$d/.claude/settings.json" > "$tmp/v.json" && cp "$tmp/v.json" "$d/.claude/settings.json"
out=$(inst --uninstall "$d" 2>&1)
chk "modified settings.json is kept" '[ -f "$d/.claude/settings.json" ]'
chk "guard scripts it runs are kept too" '[ -f "$d/.claude/hooks/secret-guard.sh" ] && echo "$out" | grep -q "still run by a hook config"'

# 9. CRLF instruction files and .gitignore are cleaned up
d="$tmp/w"; mkdir -p "$d"; printf '# mine\r\n' > "$d/AGENTS.md"; printf '# mine\r\n' > "$d/CLAUDE.md"; printf 'target\r\n' > "$d/.gitignore"
inst --tool claude "$d" >/dev/null 2>&1
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall removes the import line from CRLF files" '! grep -q "open-factory" "$d/CLAUDE.md" && ! grep -q "open-factory" "$d/AGENTS.md"'
chk "uninstall removes the .gitignore entry from a CRLF file" '! grep -q settings.local "$d/.gitignore"'

# 10. editing a kit-installed AGENTS.md does not add a second contract on re-run
d="$tmp/x"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1
echo "my rule" >> "$d/AGENTS.md"; inst --tool claude "$d" >/dev/null 2>&1
chk "edited kit AGENTS.md is not linked to a second contract" '[ ! -e "$d/.agents/open-factory.md" ]'

# 11. brownfield settings.json: re-run with the same kit, update with a changed kit, edit then update then uninstall
mk() { # name: a project with its own settings.json, installed once
  d="$tmp/$1"; mkdir -p "$d/.claude"
  printf '{"permissions":{"deny":["Read(./secrets/**)"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo hi"}]}]}}\n' > "$d/.claude/settings.json"
  cp "$d/.claude/settings.json" "$tmp/$1.orig"; inst --tool claude "$d" >/dev/null 2>&1
}
# shellcheck disable=SC2329  # called from chk() through eval
keeps() { jq -e '(.permissions.deny | index("Read(./secrets/**)")) and ([.hooks.PreToolUse[].hooks[].command] | any(. == "echo hi")) and ([.hooks.PreToolUse[].hooks[].command] | any(test("secret-guard")))' "$1" >/dev/null; }
mk y1
cp "$d/.claude/settings.json" "$tmp/y1.m1"
inst --tool claude "$d" >/dev/null 2>&1
chk "brownfield re-run with the same kit keeps your rules and hook" 'keeps "$d/.claude/settings.json" && cmp -s "$tmp/y1.m1" "$d/.claude/settings.json"'
chk "brownfield re-run keeps the backup of your original" 'cmp -s "$tmp/y1.orig" "$d/.claude/settings.json.factory-backup"'
mk y2
out=$(K="$k2" inst --tool claude "$d" 2>&1)
chk "brownfield update with a changed kit adds the new rule and keeps yours" 'keeps "$d/.claude/settings.json" && grep -q zzz-secret "$d/.claude/settings.json"'
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall after a brownfield update restores your original" 'cmp -s "$tmp/y2.orig" "$d/.claude/settings.json" && [ ! -e "$d/.claude/settings.json.factory-backup" ]'
mk y3
jq '.permissions.allow += ["Bash(ls)"]' "$d/.claude/settings.json" > "$tmp/y3.s1" && cp "$tmp/y3.s1" "$d/.claude/settings.json"
K="$k2" inst --tool claude "$d" >/dev/null 2>&1
chk "update after your edit keeps the edit and merges the kit" 'keeps "$d/.claude/settings.json" && jq -e ".permissions.allow | index(\"Bash(ls)\")" "$d/.claude/settings.json" >/dev/null && grep -q zzz-secret "$d/.claude/settings.json"'
cp "$d/.claude/settings.json" "$tmp/y3.m2"
out=$(inst --uninstall "$d" 2>&1)
chk "uninstall after edit then update keeps your edited settings.json and the backup" 'cmp -s "$tmp/y3.m2" "$d/.claude/settings.json" && cmp -s "$tmp/y3.orig" "$d/.claude/settings.json.factory-backup" && echo "$out" | grep -q "kept .claude/settings.json"'

# 12. uninstall removes an empty .gitignore the installer created
d="$tmp/z"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1; inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall removes the .gitignore the installer created" '[ ! -e "$d/.gitignore" ]'
# a directory where a manifest file entry sits does not abort uninstall
d="$tmp/zz"; mkdir -p "$d"; inst --tool codex "$d" >/dev/null 2>&1; rm -f "$d/AGENTS.md"; mkdir "$d/AGENTS.md"
inst --uninstall "$d" >/dev/null 2>&1; rc=$?
chk "a directory in place of a kit file does not abort uninstall" '[ "$rc" = 0 ] && [ ! -e "$d/.open-factory" ]'

# 13. brownfield settings.json whose backup went missing: re-run and uninstall must not lose your merged settings
mk y4
rm -f "$d/.claude/settings.json.factory-backup"
cp "$d/.claude/settings.json" "$tmp/y4.m"
out=$(inst --tool claude "$d" 2>&1)
chk "re-run without the backup keeps your merged settings and warns" 'keeps "$d/.claude/settings.json" && echo "$out" | grep -q "factory-backup is missing"'
out=$(inst --uninstall "$d" 2>&1)
chk "uninstall without the backup keeps settings.json and the guard scripts it runs" 'keeps "$d/.claude/settings.json" && [ -f "$d/.claude/hooks/secret-guard.sh" ] && echo "$out" | grep -q "kept .claude/settings.json"'

# 14. you edit the kit's own settings.json, re-run, uninstall: no backup of kit hooks, no dangling hooks
d="$tmp/y5"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1
jq '.permissions.allow += ["Bash(ls)"]' "$d/.claude/settings.json" > "$tmp/y5.s" && cp "$tmp/y5.s" "$d/.claude/settings.json"
inst --tool claude "$d" >/dev/null 2>&1
chk "re-run after editing the kit's own settings.json takes no backup" '[ ! -e "$d/.claude/settings.json.factory-backup" ]'
inst --uninstall "$d" >/dev/null 2>&1
# every hook command settings.json still names must exist
# shellcheck disable=SC2329
no_dangling() { [ ! -f "$d/.claude/settings.json" ] || jq -r '.hooks[]?[]?.hooks[]?.command' "$d/.claude/settings.json" | sed 's/^[^"]*"\?\$CLAUDE_PROJECT_DIR"\?\///; s/"$//' | while read -r c; do [ -e "$d/${c%% *}" ] || exit 1; done; }
chk "uninstall after that leaves no dangling hook" 'no_dangling'
chk "uninstall keeps your edited settings.json" 'jq -e ".permissions.allow | index(\"Bash(ls)\")" "$d/.claude/settings.json" >/dev/null'

# 15. a symlinked folder inside the target cannot lead a manifest entry into .git
d="$tmp/l/proj"; mkdir -p "$d/.open-factory" "$d/.git" "$d/.claude"; echo head > "$d/.git/HEAD"; ln -s ../.git "$d/.claude/x"
printf '{\n  "kit": "open-factory",\n  "files": {\n    ".claude/x/HEAD": "%s"\n  },\n  "links": [],\n  "gitignore": false\n}\n' "$(sha256sum "$d/.git/HEAD" | cut -d' ' -f1)" > "$d/.open-factory/manifest.json"
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall does not follow an in-target symlinked folder into .git" '[ "$(cat "$d/.git/HEAD")" = head ]'
d="$tmp/l2/proj"; mkdir -p "$d/.open-factory" "$d/.git~1" "$d/.claude"; echo y > "$d/.claude/ok"
printf '{\n  "kit": "open-factory",\n  "files": {\n    ".claude/GIT~1/HEAD": "%s",\n    ".claude/.git./HEAD": "%s"\n  },\n  "links": [],\n  "gitignore": false\n}\n' "$(echo x | sha256sum | cut -d' ' -f1)" "$(echo x | sha256sum | cut -d' ' -f1)" > "$d/.open-factory/manifest.json"
mkdir -p "$d/.claude/GIT~1" "$d/.claude/.git."; echo x > "$d/.claude/GIT~1/HEAD"; echo x > "$d/.claude/.git./HEAD"
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall refuses Windows spellings of .git" '[ -f "$d/.claude/GIT~1/HEAD" ] && [ -f "$d/.claude/.git./HEAD" ]'

# 16. a CRLF manifest (Windows checkout) is read the same way
d="$tmp/crlf"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1
sed 's/$/\r/' "$d/.open-factory/manifest.json" > "$tmp/m.crlf" && cp "$tmp/m.crlf" "$d/.open-factory/manifest.json"
out=$(inst --tool claude "$d" 2>&1)
chk "re-run with a CRLF manifest changes nothing" '[ -z "$(find "$d" -name "*.factory-new")" ] && ! echo "$out" | grep -q "^kept existing"'
sed 's/$/\r/' "$d/.open-factory/manifest.json" | tr -d '\r' | sed 's/$/\r/' > "$tmp/m.crlf" && cp "$tmp/m.crlf" "$d/.open-factory/manifest.json"
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall with a CRLF manifest removes the kit files" '[ ! -e "$d/AGENTS.md" ] && [ ! -e "$d/.claude/settings.json" ] && [ ! -e "$d/.open-factory" ]'

# 17. only a .gitignore the installer created is deleted when empty
d="$tmp/gi1"; mkdir -p "$d"; : > "$d/.gitignore"; inst --tool claude "$d" >/dev/null 2>&1
chk "manifest says the .gitignore was appended to" 'grep -q "\"gitignore\": \"appended\"" "$d/.open-factory/manifest.json"'
inst --uninstall "$d" >/dev/null 2>&1
chk "uninstall keeps an empty .gitignore that was yours" '[ -e "$d/.gitignore" ] && [ ! -s "$d/.gitignore" ]'
d="$tmp/gi2"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1; inst --tool claude "$d" >/dev/null 2>&1
chk "manifest keeps gitignore created across a re-run" 'grep -q "\"gitignore\": \"created\"" "$d/.open-factory/manifest.json"'

# 18. uninstall then reinstall gives the same files and manifest, even while local data keeps ignore lines (created state and runs/ stay tracked)
d="$tmp/ri"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1
cp "$d/.open-factory/manifest.json" "$tmp/ri.m"; cp "$d/.gitignore" "$tmp/ri.g"
mkdir -p "$d/.factory/runs" "$d/.open-factory/audit"; inst --uninstall "$d" >/dev/null 2>&1
inst --tool claude "$d" >/dev/null 2>&1
chk "reinstall after uninstall: same manifest" 'cmp -s "$tmp/ri.m" "$d/.open-factory/manifest.json"'
chk "reinstall after uninstall: same .gitignore lines (order may differ)" '[ "$(LC_ALL=C sort "$tmp/ri.g")" = "$(LC_ALL=C sort "$d/.gitignore")" ]'
rmdir "$d/.factory/runs" "$d/.open-factory/audit"; inst --uninstall "$d" >/dev/null 2>&1
chk "second uninstall removes the created .gitignore" '[ ! -e "$d/.gitignore" ]'

# 9. uninstall warns when it leaves a present .env unignored
d="$tmp/envw"; mkdir -p "$d"; git -C "$d" init -q; inst --tool claude "$d" >/dev/null 2>&1
echo SECRET=1 > "$d/.env"
out=$(inst --uninstall "$d" 2>&1)
chk "uninstall warns that .env is no longer ignored" 'echo "$out" | grep -q "^WARNING: .env is no longer ignored; add it to .gitignore before git add -A"'
d="$tmp/envw2"; mkdir -p "$d"; git -C "$d" init -q; inst --tool claude "$d" >/dev/null 2>&1
out=$(inst --uninstall "$d" 2>&1)
chk "uninstall: no .env warning without a .env" '! echo "$out" | grep -q "no longer ignored"'
d="$tmp/envw3"; mkdir -p "$d"; git -C "$d" init -q; printf '.env\n' > "$d/.gitignore"; inst --tool claude "$d" >/dev/null 2>&1
echo SECRET=1 > "$d/.env"; out=$(inst --uninstall "$d" 2>&1)
chk "uninstall: no .env warning when the user's own .env line stays" '! echo "$out" | grep -q "no longer ignored"'
d="$tmp/envw4"; mkdir -p "$d"; git -C "$d" init -q; inst --tool claude "$d" >/dev/null 2>&1
echo S=1 > "$d/.env.local"; echo S=1 > "$d/.env.example"; out=$(inst --uninstall "$d" 2>&1)
chk "uninstall warns for .env.local" 'echo "$out" | grep -q "^WARNING: .env.local is no longer ignored"'
chk "uninstall: no warning for .env.example" '! echo "$out" | grep -q ".env.example is no longer"'

# uninstall refuses while a merge, rebase or cherry-pick is in progress, unless --force
for m in MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD sequencer BISECT_LOG; do
  d="$tmp/busy-$m"; mkdir -p "$d"; git -C "$d" init -q; inst --tool claude "$d" >/dev/null 2>&1
  case $m in rebase-*|sequencer) mkdir -p "$d/.git/$m";; *) echo 0123456789abcdef0123456789abcdef01234567 > "$d/.git/$m";; esac
  out=$(inst --uninstall "$d" 2>&1); rc=$?
  chk "uninstall refuses during $m (rc $rc)" '[ "$rc" != 0 ] && echo "$out" | grep -q "is in progress" && echo "$out" | grep -q -- "--force" && [ -f "$d/.open-factory/manifest.json" ] && [ -f "$d/AGENTS.md" ]'
done
out=$(inst --uninstall --force "$d" 2>&1); rc=$?
chk "uninstall --force proceeds during a cherry-pick/merge/rebase" '[ "$rc" = 0 ] && [ ! -f "$d/AGENTS.md" ]'
# a real conflicted merge
d="$tmp/busy-real"; mkdir -p "$d"; git -C "$d" init -q -b main; git -C "$d" config user.email t@t; git -C "$d" config user.name t
echo base > "$d/f"; git -C "$d" add f; git -C "$d" commit -qm base; git -C "$d" switch -q -c other; echo one > "$d/f"; git -C "$d" commit -qam one; git -C "$d" switch -q main; echo two > "$d/f"; git -C "$d" commit -qam two
inst --tool claude "$d" >/dev/null 2>&1; git -C "$d" merge other >/dev/null 2>&1
out=$(inst --uninstall "$d" 2>&1); rc=$?
chk "uninstall refuses during a real conflicted merge" '[ "$rc" != 0 ] && echo "$out" | grep -q "in progress" && [ -f "$d/.open-factory/manifest.json" ]'
git -C "$d" merge --abort >/dev/null 2>&1
out=$(inst --uninstall "$d" 2>&1); rc=$?
chk "uninstall works again once the merge is aborted" '[ "$rc" = 0 ] && [ ! -f "$d/.open-factory/manifest.json" ]'
# a plain directory (not a git repo) is not blocked
d="$tmp/nogit"; mkdir -p "$d"; inst --tool claude "$d" >/dev/null 2>&1; out=$(inst --uninstall "$d" 2>&1)
chk "uninstall in a non-git directory is not blocked" '[ ! -f "$d/AGENTS.md" ]'
# 20. install --commit, uninstall, install again: git is clean at the end, and uninstall restores the original .gitignore bytes
for variant in plain nonl crlf; do
  d="$tmp/re-$variant"; mkdir -p "$d"; git -C "$d" init -q -b main; git -C "$d" config user.email t@t; git -C "$d" config user.name t
  echo x > "$d/a.txt"
  case $variant in nonl) printf 'target' > "$d/.gitignore";; crlf) printf 'a\r\nb' > "$d/.gitignore";; *) printf 'target\n' > "$d/.gitignore";; esac
  git -C "$d" add -A; git -C "$d" commit -qm base; cp "$d/.gitignore" "$tmp/gi-$variant"
  inst --tool claude "$d" >/dev/null 2>&1; inst --uninstall "$d" >/dev/null 2>&1
  chk "reinstall ($variant): uninstall restores .gitignore byte-for-byte" 'cmp -s "$tmp/gi-$variant" "$d/.gitignore"'
  inst --tool claude --commit "$d" >/dev/null 2>&1; inst --uninstall "$d" >/dev/null 2>&1; inst --tool claude "$d" >/dev/null 2>&1
  chk "reinstall ($variant): git status is clean after install --commit, uninstall, install" '[ -z "$(git -C "$d" status --porcelain)" ]'
done
exit $fail
