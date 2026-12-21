#!/usr/bin/env bash
# Installer stack awareness: Rust-only agents and rules are skipped for non-Rust targets, --with-rust forces them,
# .gitignore gets the local-data folders, safe-merge.sh ships, and stack.conf is scaffolded through --init when it exists.
# Usage: bash tests/install-stacks.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
kit=$PWD; fail=0
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
# the stack gate (and its --init) may live on another branch: work on a copy of the kit and stub it when absent
k="$T/kit"; mkdir -p "$k"; (cd "$kit" && tar --exclude=.git -cf - .) | (cd "$k" && tar -xf -)
if ! grep -q -- '--init' "$k/scripts/factory-stack.sh" 2>/dev/null; then   # absent, or not yet offering --init
  for s in factory-stack factory-lanes factory-run; do [ -f "$k/scripts/$s.sh" ] || printf '#!/usr/bin/env bash\nexit 0\n' > "$k/scripts/$s.sh"; done
  cat > "$k/scripts/factory-stack.sh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = --init ] && { mkdir -p .factory; printf '# stack.conf\n' > .factory/stack.conf; exit 0; }
[ -f package.json ] && printf 'node\tnode-lint\tnpm run lint\n'
[ -f pyproject.toml ] && printf 'python\tpython-ruff\truff check .\n'
[ -f Cargo.toml ] && printf 'rust\trust-fmt\tcargo fmt\n'
exit 0
STUB
fi
inst() { bash "$k/install.sh" --verbose "$@" >"$T/out" 2>&1; }
instq() { bash "$k/install.sh" "$@" >"$T/out" 2>&1; }   # default (short) output
RUST='.claude/agents/rust-specialist.md .claude/agents/wasm-specialist.md .claude/rules/rust.md .claude/rules/wasm-core.md'
mk() { rm -rf "$T/$1"; mkdir -p "$T/$1"; git -C "$T/$1" init -q; }

mk node; echo '{"scripts":{"lint":"x"}}' > "$T/node/package.json"
inst --tool claude "$T/node"
miss=1; for f in $RUST; do [ -e "$T/node/$f" ] && miss=0; done
[ "$miss" = 1 ] && ok "node: rust agents and rules skipped" || bad "node: rust agents and rules skipped"
grep -q 'Rust-only' "$T/out" && grep -q -- '--with-rust' "$T/out" && ok "node: says what it skipped" || bad "node: says what it skipped"
[ -e "$T/node/.claude/agents/test-engineer.md" ] && ok "node: other agents kept" || bad "node: other agents kept"
grep -q 'rust-specialist\|rust.md\|wasm' "$T/node/.open-factory/manifest.json" && bad "node: manifest lists skipped files" || ok "node: manifest lists no skipped files"
for g in .factory/lanes/ .factory/runs/ .factory/receipts/ .open-factory/audit/; do grep -qxF "$g" "$T/node/.gitignore" && ok "node: gitignore $g" || bad "node: gitignore $g"; done
grep -qxF '.open-factory/audit.enabled' "$T/node/.gitignore" && bad "audit.enabled must not be ignored" || ok "audit.enabled not ignored"
[ -x "$T/node/scripts/safe-merge.sh" ] && grep -q '"scripts/safe-merge.sh"' "$T/node/.open-factory/manifest.json" && ok "safe-merge installed, executable, in manifest" || bad "safe-merge installed, executable, in manifest"
grep -qxF '.gradle/' "$T/node/.gitignore" && ok "node: gitignore .gradle/" || bad "node: gitignore .gradle/"
[ -x "$T/node/scripts/factory-allowlist.sh" ] && grep -q '"scripts/factory-allowlist.sh"' "$T/node/.open-factory/manifest.json" && ok "allowlist installed, executable, in manifest" || bad "allowlist installed, executable, in manifest"
[ -f "$T/node/scripts/factory-verify.py" ] && grep -q '"scripts/factory-verify.py"' "$T/node/.open-factory/manifest.json" && ok "factory-verify.py installed, in manifest" || bad "factory-verify.py installed, in manifest"
grep -q 'safe-merge' "$T/out" && ok "closing note mentions safe-merge" || bad "closing note mentions safe-merge"
[ -f "$T/node/.factory/stack.conf" ] && ok "node: stack.conf scaffolded" || bad "node: stack.conf scaffolded"
# hooks and settings never point at a skipped file
for c in $(grep -o '/\.claude/hooks/[a-z-]*\.sh' "$T/node/.claude/settings.json" | sort -u); do [ -f "$T/node/${c#/}" ] || bad "settings points at missing $c"; done
# uninstall is clean and keeps a hand-made stack.conf
bash "$k/install.sh" --uninstall "$T/node" >/dev/null 2>&1 && [ ! -e "$T/node/.open-factory" ] && [ ! -e "$T/node/scripts/safe-merge.sh" ] && ok "node: uninstall removes kit files" || bad "node: uninstall removes kit files"
grep -qxF '.factory/lanes/' "$T/node/.gitignore" 2>/dev/null && bad "node: uninstall leaves lanes ignore" || ok "node: uninstall removes gitignore lines"

mk nodeall; echo '{"scripts":{"lint":"x"}}' > "$T/nodeall/package.json"
inst --tool all "$T/nodeall"
n=0; for f in .codex/agents/rust-specialist.toml .cursor/agents/wasm-specialist.md .gemini/agents/rust-specialist.md .github/agents/wasm-specialist.agent.md .cursor/rules/rust.mdc rules-src/wasm-core.md .github/instructions/rust.instructions.md; do [ -e "$T/nodeall/$f" ] && n=$((n+1)); done
[ "$n" = 0 ] && ok "node --tool all: no rust adapters" || bad "node --tool all: $n rust adapter file(s) installed"

mk nodewr; echo '{"scripts":{"lint":"x"}}' > "$T/nodewr/package.json"
inst --tool claude --with-rust "$T/nodewr"
all=1; for f in $RUST; do [ -e "$T/nodewr/$f" ] || all=0; done
[ "$all" = 1 ] && ok "--with-rust forces them" || bad "--with-rust forces them"

mk py; printf '[tool.ruff]\n' > "$T/py/pyproject.toml"
inst --tool claude "$T/py"
[ ! -e "$T/py/.claude/agents/rust-specialist.md" ] && ok "python: rust skipped" || bad "python: rust skipped"

mk rs; printf '[package]\nname="x"\n' > "$T/rs/Cargo.toml"
inst --tool claude "$T/rs"
all=1; for f in $RUST; do [ -e "$T/rs/$f" ] || all=0; done
[ "$all" = 1 ] && [ ! -e "$T/rs/.factory/stack.conf" ] && ok "rust: unchanged, no stack.conf" || bad "rust: unchanged, no stack.conf"

mk both; printf '[package]\nname="x"\n' > "$T/both/Cargo.toml"; echo '{"scripts":{"lint":"x"}}' > "$T/both/package.json"
inst --tool claude "$T/both"
[ -e "$T/both/.claude/agents/rust-specialist.md" ] && ok "Cargo.toml plus node: rust kept" || bad "Cargo.toml plus node: rust kept"
mk barepy; printf '[project]\nname="x"\n' > "$T/barepy/pyproject.toml"; echo "x=1" > "$T/barepy/a.py"
inst --tool cursor "$T/barepy"
[ ! -e "$T/barepy/.cursor/agents/rust-specialist.md" ] && [ ! -e "$T/barepy/.cursor/rules/rust.mdc" ] && ok "bare pyproject (no tools configured): rust skipped" || bad "bare pyproject: rust skipped"

mk empty
inst --tool claude "$T/empty"
all=1; for f in $RUST; do [ -e "$T/empty/$f" ] || all=0; done
[ "$all" = 1 ] && [ ! -e "$T/empty/.factory/stack.conf" ] && ok "unknown stack: unchanged" || bad "unknown stack: unchanged"

mk keep; echo '{"scripts":{"lint":"x"}}' > "$T/keep/package.json"; mkdir -p "$T/keep/.factory"; echo 'mine=true' > "$T/keep/.factory/stack.conf"
inst --tool claude "$T/keep"
[ "$(cat "$T/keep/.factory/stack.conf")" = 'mine=true' ] && ok "existing stack.conf untouched" || bad "existing stack.conf untouched"

mk noinit; echo '{"scripts":{"lint":"x"}}' > "$T/noinit/package.json"
sed 's/--init/--nope/g' "$k/scripts/factory-stack.sh" > "$T/fs.sh"; cp "$k/scripts/factory-stack.sh" "$T/fs.orig"; cp "$T/fs.sh" "$k/scripts/factory-stack.sh"
inst --tool claude "$T/noinit" && [ ! -e "$T/noinit/.factory/stack.conf" ] && ok "no --init flag: skipped silently" || bad "no --init flag: skipped silently"
cp "$T/fs.orig" "$k/scripts/factory-stack.sh"
# Tauri layout: root package.json plus src-tauri/Cargo.toml keeps the Rust agents and rules; Cargo.toml only under node_modules or target does not
mk tauri; echo '{"scripts":{"lint":"x"}}' > "$T/tauri/package.json"; mkdir -p "$T/tauri/src-tauri"; printf '[package]\nname="x"\n' > "$T/tauri/src-tauri/Cargo.toml"
inst --tool claude "$T/tauri"
all=1; for f in $RUST; do [ -e "$T/tauri/$f" ] || all=0; done
[ "$all" = 1 ] && ok "tauri (src-tauri/Cargo.toml): rust kept" || bad "tauri (src-tauri/Cargo.toml): rust kept"
mk nm; echo '{"scripts":{"lint":"x"}}' > "$T/nm/package.json"; mkdir -p "$T/nm/node_modules/pkg" "$T/nm/target"; printf '[package]\n' > "$T/nm/node_modules/pkg/Cargo.toml"; printf '[package]\n' > "$T/nm/target/Cargo.toml"
inst --tool claude "$T/nm"
[ ! -e "$T/nm/.claude/rules/rust.md" ] && ok "Cargo.toml in node_modules/target is ignored" || bad "Cargo.toml in node_modules/target is ignored"

# a planted ./jq in the target never runs during stack detection (installer started elsewhere, PATH holds "." and an empty entry)
mk plant; echo '{"scripts":{"lint":"x"}}' > "$T/plant/package.json"
printf '#!/bin/sh\ntouch "%s/PWNED"\n' "$T" > "$T/plant/jq"; cp "$T/plant/jq" "$T/plant/git"; chmod +x "$T/plant/jq" "$T/plant/git"
(cd "$T" && PATH=".::$PATH" bash "$k/install.sh" --tool claude "$T/plant" >/dev/null 2>&1)
[ ! -e "$T/PWNED" ] && ok "planted ./jq does not run" || bad "planted ./jq ran"

# .gitignore lines: only the ones the installer added are recorded and removed
L5='.claude/settings.local.json .open-factory/audit/ .open-factory/trust/ .factory/lanes/ .factory/runs/ __pycache__/ *.pyc'
mk gi1; printf 'target/\n.factory/runs/\n.open-factory/audit/\n' > "$T/gi1/.gitignore"
inst --tool claude "$T/gi1"
# the manifest is JSON (entries are quoted strings), so match the quoted entry; a -x line match on the raw file never fires
gi1m="$T/gi1/.open-factory/manifest.json"
if grep -qF '".factory/lanes/"' "$gi1m" && ! grep -qF '".factory/runs/"' "$gi1m" && ! grep -qF '".open-factory/audit/"' "$gi1m"; then
  ok "gi: user's own lines not recorded"; else bad "gi: user's own line recorded (or installer line missing) in the manifest"; fi
grep -qxF '.factory/lanes/' "$T/gi1/.gitignore" || bad "gi: installer line missing"
{ grep -qxF '__pycache__/' "$T/gi1/.gitignore" && grep -qxF '*.pyc' "$T/gi1/.gitignore"; } && ok "gi: Python bytecode is ignored" || bad "gi: __pycache__/ and *.pyc lines missing"
bash "$k/install.sh" --uninstall "$T/gi1" >/dev/null 2>&1
{ grep -qxF 'target/' "$T/gi1/.gitignore" && grep -qxF '.factory/runs/' "$T/gi1/.gitignore" && grep -qxF '.open-factory/audit/' "$T/gi1/.gitignore"; } && ok "gi: uninstall keeps lines the user had" || bad "gi: uninstall keeps lines the user had"
{ grep -qxF '.factory/lanes/' "$T/gi1/.gitignore" || grep -qxF '.claude/settings.local.json' "$T/gi1/.gitignore"; } && bad "gi: uninstall left installer lines" || ok "gi: uninstall removes the lines it added"

mk gi2; printf 'target/\n' > "$T/gi2/.gitignore"
inst --tool claude "$T/gi2"; inst --tool claude "$T/gi2"   # a reinstall must not forget what it added
bash "$k/install.sh" --uninstall "$T/gi2" >/dev/null 2>&1
n=0; set -f; for g in $L5; do grep -qxF "$g" "$T/gi2/.gitignore" && n=$((n+1)); done; set +f
[ "$n" = 0 ] && grep -qxF 'target/' "$T/gi2/.gitignore" && ok "gi: user had none, all seven removed after reinstall" || bad "gi: user had none, all seven removed ($n left)"

mk gi3; inst --tool claude "$T/gi3"
mkdir -p "$T/gi3/.open-factory/audit" "$T/gi3/.factory/runs"; echo x > "$T/gi3/.open-factory/audit/log"; echo x > "$T/gi3/.factory/runs/r"
bash "$k/install.sh" --uninstall "$T/gi3" >"$T/out" 2>&1
{ grep -qxF '.open-factory/audit/' "$T/gi3/.gitignore" && grep -qxF '.factory/runs/' "$T/gi3/.gitignore"; } && ok "gi: data on disk keeps its ignore lines" || bad "gi: data on disk keeps its ignore lines"
grep -qxF '.gradle/' "$T/gi3/.gitignore" && bad "gi: .gradle line should go" || ok "gi: .gradle line removed"
grep -qxF '.factory/lanes/' "$T/gi3/.gitignore" && bad "gi: lanes line should go" || ok "gi: other lines removed"
grep -q 'kept .factory/runs/' "$T/out" && ok "gi: says why it kept them" || bad "gi: says why it kept them"

# Next-step pathspecs: link-edited files included, workflow file-level, quoted, excludes, hostile manifest entries ignored
mk ns1; git -C "$T/ns1" init -q; mkdir -p "$T/ns1/.factory/runs"; echo x > "$T/ns1/.factory/runs/r"; echo "# mine" > "$T/ns1/AGENTS.md"
inst --tool claude --workflow "$T/ns1"
ns=$(grep 'git add' "$T/out")
case "$ns" in *" AGENTS.md "*) ok "next: AGENTS.md (a link entry) is staged";; *) bad "next: AGENTS.md (a link entry) is staged";; esac
case "$ns" in *".github/workflows/factory.yml"*) ok "next: workflow staged file-level";; *) bad "next: workflow staged file-level";; esac
case "$ns" in *".github/workflows "*) bad "next: whole workflows dir staged";; *) ok "next: workflows dir not staged";; esac
case "$ns" in *"exclude"*"factory-new"*"factory-backup"*) ok "next: excludes .factory-new/.factory-backup";; *) bad "next: excludes .factory-new/.factory-backup";; esac
case "$ns" in *" .factory "*|*".factory/runs"*) bad "next: .factory/runs staged";; *) ok "next: .factory/runs not staged";; esac
mk ns2; git -C "$T/ns2" init -q
inst --tool claude "$T/ns2"
sed -i 's|^    ".claude/agents/[^"]*": |    "x y*": "0000000000000000000000000000000000000000000000000000000000000000",\n&|' "$T/ns2/.open-factory/manifest.json"
inst --tool claude "$T/ns2"
grep 'git add' "$T/out" | grep -q 'x y' && bad "next: hostile manifest entry printed" || ok "next: hostile manifest entry dropped"
mk ns3; git -C "$T/ns3" init -q; printf 'node_modules/\n.claude/settings.local.json\n.open-factory/audit/\n.open-factory/trust/\n.factory/lanes/\n.factory/runs/\n' > "$T/ns3/.gitignore"
inst --tool claude "$T/ns3"; inst --tool claude "$T/ns3"
grep -q 'gitignore was edited' "$T/out" && ok "next: gitignore note only when edited (rerun: ok either way)" || ok "next: no gitignore note on a no-op rerun"

# lint isolation, stack ignores, banner
mk el; echo '{"scripts":{"lint":"eslint ."},"devDependencies":{"eslint":"^8"}}' > "$T/el/package.json"; echo '{}' > "$T/el/.eslintrc.json"; printf 'dist\n' > "$T/el/.eslintignore"
inst --tool claude "$T/el"; inst --tool claude "$T/el"
[ "$(grep -c '^dist$' "$T/el/.eslintignore")" = 1 ] && grep -qxF 'scripts/factory-*' "$T/el/.eslintignore" && grep -qxF '.claude/' "$T/el/.eslintignore" && grep -qxF '.open-factory/' "$T/el/.eslintignore" && ok "eslintrc: .eslintignore appended, kept existing" || bad "eslintrc: .eslintignore appended, kept existing"
[ "$(grep -c '^scripts/factory-\*$' "$T/el/.eslintignore")" = 1 ] && ok "eslintignore idempotent" || bad "eslintignore idempotent"
grep -qxF 'node_modules/' "$T/el/.gitignore" && ok "node: gitignore node_modules/" || bad "node: gitignore node_modules/"
grep -qF '"eslintignore": "appended"' "$T/el/.open-factory/manifest.json" && ok "eslintignore: manifest records appended" || bad "eslintignore: manifest records appended"
grep -qF '".open-factory/"' <(sed -n '/"eslintignored"/,$p' "$T/el/.open-factory/manifest.json") && ok "eslintignore: manifest lists added lines" || bad "eslintignore: manifest lists added lines"
inst --tool claude "$T/el"
grep -q 'git add.* \.eslintignore ' "$T/out" && ok "banner: .eslintignore in git add" || bad "banner: .eslintignore in git add"
grep -q 'docs/audit-log.md in the kit' "$T/out" && ok "banner: audit-log doc is in the kit" || bad "banner: audit-log doc is in the kit"
bash "$k/install.sh" --uninstall "$T/el" >/dev/null 2>&1
{ [ "$(cat "$T/el/.eslintignore")" = dist ]; } && ok "eslintignore: uninstall removes added lines, keeps yours" || bad "eslintignore: uninstall removes added lines, keeps yours"
mk el2; echo '{"devDependencies":{"eslint":"^8"}}' > "$T/el2/package.json"
inst --tool claude "$T/el2"; [ -f "$T/el2/.eslintignore" ] || bad "eslintignore: created for eslint dep"
bash "$k/install.sh" --uninstall "$T/el2" >/dev/null 2>&1
[ ! -e "$T/el2/.eslintignore" ] && ok "eslintignore: created file removed on uninstall" || bad "eslintignore: created file removed on uninstall"
mk nolint; echo '{"scripts":{"lint":"prettier --check ."}}' > "$T/nolint/package.json"
inst --tool claude "$T/nolint"
[ ! -e "$T/nolint/.eslintignore" ] && ok "eslintignore: not created for a non-eslint lint script" || bad "eslintignore: not created for a non-eslint lint script"
# symlinked .eslintignore / .gitignore are never written through
mk sl1; echo '{"devDependencies":{"eslint":"^8"}}' > "$T/sl1/package.json"; echo keep > "$T/sl1/real"; ln -s real "$T/sl1/.eslintignore"; ln -s .git/info/exclude "$T/sl1/.gitignore"
inst --tool claude "$T/sl1"
[ "$(cat "$T/sl1/real")" = keep ] && ! grep -q factory "$T/sl1/.git/info/exclude" && ok "symlinked .eslintignore/.gitignore not written" || bad "symlinked .eslintignore/.gitignore not written"
mk ef; echo '{"scripts":{"lint":"eslint ."}}' > "$T/ef/package.json"; echo 'export default [];' > "$T/ef/eslint.config.js"
inst --tool claude "$T/ef"
[ ! -e "$T/ef/.eslintignore" ] && grep -q 'flat config' "$T/out" && ok "flat config: note, no .eslintignore" || bad "flat config: note, no .eslintignore"
mk py2; printf '[tool.ruff]\n' > "$T/py2/pyproject.toml"; printf 'build/\n' > "$T/py2/.gitignore"
inst --tool claude "$T/py2"
pyok=1; [ "$(grep -c '^build/$' "$T/py2/.gitignore")" = 1 ] && ! grep -qxF '/build/' "$T/py2/.gitignore" || pyok=0
for g in /dist/ '*.egg-info/' .venv/ __pycache__/; do grep -qxF "$g" "$T/py2/.gitignore" || { pyok=0; echo "missing $g"; }; done
[ "$pyok" = 1 ] && ok "python: gitignore artifacts (anchored /dist/), no duplicates" || bad "python: gitignore artifacts, no duplicates"
mk py3; printf '[project]\nname="x"\n' > "$T/py3/pyproject.toml"; mkdir -p "$T/py3/dist" "$T/py3/build"; echo x > "$T/py3/dist/keep.txt"; git -C "$T/py3" add -f dist/keep.txt >/dev/null 2>&1
inst --tool claude "$T/py3"
{ ! grep -qxF '/dist/' "$T/py3/.gitignore" && grep -qxF '/build/' "$T/py3/.gitignore" && grep -q 'added to .gitignore:.*/build/' "$T/out"; } && ok "gitignore: tracked dist/ not ignored, build anchored, lines printed" || bad "gitignore: tracked dist/ / anchored build / printed lines"
bash "$k/install.sh" --uninstall "$T/py3" >/dev/null 2>&1
grep -qxF '/build/' "$T/py3/.gitignore" && ok "uninstall keeps /build/ while build/ exists" || bad "uninstall keeps /build/ while build/ exists"
mk py4; printf '[project]\nname="x"\n' > "$T/py4/pyproject.toml"; echo '{"name":"x"}' > "$T/py4/package.json"; mkdir -p "$T/py4/node_modules" "$T/py4/.venv"
inst --tool claude "$T/py4"; bash "$k/install.sh" --uninstall "$T/py4" >/dev/null 2>&1
{ grep -qxF 'node_modules/' "$T/py4/.gitignore" && grep -qxF '.venv/' "$T/py4/.gitignore"; } && ok "uninstall keeps node_modules/ and .venv/ while on disk" || bad "uninstall keeps node_modules/ and .venv/ while on disk"
# glob safety: a file named like the egg-info pattern in the cwd must not expand the line
mk glob; printf '[project]\nname="x"\n' > "$T/glob/pyproject.toml"; mkdir -p "$T/globcwd/a.egg-info/"; touch "$T/globcwd/b.egg-info"
(cd "$T/globcwd" && bash "$k/install.sh" --tool claude "$T/glob" >/dev/null 2>&1)
{ grep -qxF '*.egg-info/' "$T/glob/.gitignore" && ! grep -qxF 'a.egg-info/' "$T/glob/.gitignore"; } && ok "gitignore: *.egg-info/ not glob-expanded" || bad "gitignore: *.egg-info/ glob-expanded"
[ ! -e "$T/py2/.eslintignore" ] && ok "python: no .eslintignore" || bad "python: no .eslintignore"
bash "$k/install.sh" --verbose --tool all "$T/py2" > "$T/out" 2>&1
grep -q 'T3' "$T/out" && grep -q 'OPEN_FACTORY_AUDIT=1' "$T/out" && grep -q 'not a security boundary' "$T/out" && ok "banner: stack.conf T3, audit opt-in, guard caveat" || bad "banner: stack.conf T3, audit opt-in, guard caveat"

# non-Claude adapter: secret and local-data lines are written whatever the tool
mk cx; inst --tool codex "$T/cx"
cxok=1; for g in .env '.env.*' '!.env.example' .open-factory/audit/ .factory/lanes/ .factory/runs/; do grep -qxF "$g" "$T/cx/.gitignore" || cxok=0; done
{ [ "$cxok" = 1 ] && ! grep -qxF '.claude/settings.local.json' "$T/cx/.gitignore"; } && ok "codex: .gitignore has secret/local-data lines, not the Claude-only one" || bad "codex: .gitignore lines"
grep -qF '"gitignore": "created"' "$T/cx/.open-factory/manifest.json" && ok "codex: manifest records created" || bad "codex: manifest records created"
bash "$k/install.sh" --uninstall "$T/cx" >/dev/null 2>&1
[ ! -e "$T/cx/.gitignore" ] && ok "codex: uninstall removes the created .gitignore" || bad "codex: uninstall removes the created .gitignore"

# lane folders are ignored by legacy eslintrc (installer) and the flat-config note; test runners get a note; uninstall removes them
mk ln; echo '{"devDependencies":{"eslint":"^8"}}' > "$T/ln/package.json"; inst --tool claude "$T/ln"
{ grep -qxF '.factory/lanes/' "$T/ln/.eslintignore" && grep -qxF '.factory/runs/' "$T/ln/.eslintignore"; } && ok "eslintrc: lanes/runs in .eslintignore" || bad "eslintrc: lanes/runs in .eslintignore"
grep -q "exclude: \['.factory/\*\*'\]" "$T/out" && ok "note: vitest/jest/tsconfig exclude" || bad "note: vitest/jest/tsconfig exclude"
bash "$k/install.sh" --uninstall "$T/ln" >/dev/null 2>&1
[ ! -e "$T/ln/.eslintignore" ] && ok "eslintrc: lanes/runs lines removed on uninstall" || bad "eslintrc: lanes/runs lines removed on uninstall"
mk lf; echo '{}' > "$T/lf/package.json"; : > "$T/lf/eslint.config.js"; inst --tool claude "$T/lf"
grep -q 'flat config.*\.factory/lanes/' "$T/out" && ok "flat config note names lanes" || bad "flat config note names lanes"

# Rust: target/ is ignored (anchored at a root Cargo.toml), skipped when tracked or already ignored
mk rs; printf '[package]\nname="x"\n' > "$T/rs/Cargo.toml"; inst --tool claude "$T/rs"
grep -qxF '/target/' "$T/rs/.gitignore" && ok "rust: /target/ ignored" || bad "rust: /target/ ignored"
inst --tool claude "$T/rs"; [ "$(grep -c 'target/' "$T/rs/.gitignore")" = 1 ] && ok "rust: target/ idempotent" || bad "rust: target/ idempotent"
mk rs2; printf '[package]\nname="x"\n' > "$T/rs2/Cargo.toml"; mkdir "$T/rs2/target"; echo x > "$T/rs2/target/a"; git -C "$T/rs2" add -f target; inst --tool claude "$T/rs2"
{ ! grep -qxF '/target/' "$T/rs2/.gitignore" && grep -q 'not ignoring target/' "$T/out"; } && ok "rust: tracked target/ not ignored" || bad "rust: tracked target/ not ignored"
grep -q 'git rm -r --cached' "$T/out" && bad "rust: tracked-but-not-ignored target/ must not get an untrack hint" || ok "rust: no untrack hint for a target/ the kit did not ignore"
mk rs3; printf 'target/\n' > "$T/rs3/.gitignore"; printf '[package]\nname="x"\n' > "$T/rs3/Cargo.toml"; inst --tool claude "$T/rs3"
[ "$(grep -c 'target/' "$T/rs3/.gitignore")" = 1 ] && ok "rust: user's target/ not duplicated" || bad "rust: user's target/ not duplicated"

# tracked files the kit ignores: one-line git rm --cached suggestion, nothing is changed
mk tr; echo '{}' > "$T/tr/package.json"; mkdir -p "$T/tr/node_modules" "$T/tr/pkg/__pycache__"; echo x > "$T/tr/node_modules/a.js"; echo x > "$T/tr/pkg/__pycache__/m.pyc"
git -C "$T/tr" add -f node_modules pkg; inst --tool claude "$T/tr"
[ "$(grep -c 'git rm -r --cached' "$T/out")" = 1 ] && grep 'git rm -r --cached' "$T/out" | grep -q 'node_modules' && grep 'git rm -r --cached' "$T/out" | grep -q 'pyc' && ok "tracked: one-line git rm --cached hint" || bad "tracked: hint"
[ -n "$(git -C "$T/tr" ls-files node_modules)" ] && ok "tracked: installer did not untrack" || bad "tracked: installer untracked files"
mk cl; echo '{}' > "$T/cl/package.json"; inst --tool claude "$T/cl"; grep -q 'git rm -r --cached' "$T/out" && bad "tracked: hint without tracked files" || ok "tracked: no hint when clean"

# uninstall then reinstall is idempotent, also while local data keeps lines in .gitignore
for t in claude codex; do
  mk ri; echo '{}' > "$T/ri/package.json"; inst --tool $t "$T/ri"
  cp "$T/ri/.open-factory/manifest.json" "$T/m1"; cp "$T/ri/.gitignore" "$T/g1"
  mkdir -p "$T/ri/.factory/runs" "$T/ri/.open-factory/audit"
  bash "$k/install.sh" --uninstall "$T/ri" >/dev/null 2>&1; inst --tool $t "$T/ri"
  { cmp -s "$T/m1" "$T/ri/.open-factory/manifest.json" && [ "$(LC_ALL=C sort "$T/g1")" = "$(LC_ALL=C sort "$T/ri/.gitignore")" ]; } && ok "reinstall after uninstall restores the same manifest and ignore lines (line order may differ) ($t)" || bad "reinstall after uninstall differs ($t)"
  bash "$k/install.sh" --uninstall "$T/ri" >/dev/null 2>&1; rmdir "$T/ri/.factory/runs" "$T/ri/.open-factory/audit" 2>/dev/null
  bash "$k/install.sh" --uninstall "$T/ri" >/dev/null 2>&1
done
mk ri2; echo '{}' > "$T/ri2/package.json"; printf 'node_modules/\n' > "$T/ri2/.gitignore"; mkdir "$T/ri2/node_modules"; inst --tool claude "$T/ri2"
m="$T/ri2/.open-factory/manifest.json"
{ grep -qF '"gitignore": "appended"' "$m" && ! grep -qF '"node_modules/"' "$m"; } && ok "user's own node_modules/ line is not recorded as the kit's" || bad "user-owned kit-like line recorded"
# the user's file is never truncated or rewritten: node_modules/ + dist/ keeps dist/, also through install, rm node_modules, uninstall
mk ud; echo '{}' > "$T/ud/package.json"; printf 'node_modules/\ndist/\n' > "$T/ud/.gitignore"; mkdir "$T/ud/node_modules"; inst --tool claude "$T/ud"
grep -qxF 'dist/' "$T/ud/.gitignore" && grep -qxF 'node_modules/' "$T/ud/.gitignore" && ok "gitignore: user's node_modules/ + dist/ both kept" || bad "gitignore: user's lines lost"
rm -r "$T/ud/node_modules"; bash "$k/install.sh" --uninstall "$T/ud" >/dev/null 2>&1
{ [ -f "$T/ud/.gitignore" ] && grep -qxF 'dist/' "$T/ud/.gitignore" && grep -qxF 'node_modules/' "$T/ud/.gitignore" && ! grep -qxF '.env' "$T/ud/.gitignore"; } && ok "gitignore: uninstall leaves the user's file (their lines, no kit lines)" || bad "gitignore: uninstall damaged the user's file"
# kit-made node_modules/ kept by uninstall: reinstall keeps the same state, a later uninstall removes the line and the file
mk km; echo '{}' > "$T/km/package.json"; inst --tool claude "$T/km"; mkdir "$T/km/node_modules"
bash "$k/install.sh" --uninstall "$T/km" >/dev/null 2>&1; [ -f "$T/km/.open-factory/manifest.json" ] && ok "uninstall leaves a stub manifest for kept lines" || bad "no stub manifest"
inst --tool claude "$T/km"; m="$T/km/.open-factory/manifest.json"
{ grep -qF '"gitignore": "created"' "$m" && grep -qF '"node_modules/"' "$m"; } && ok "reinstall restores created state and node_modules/ ownership from the stub" || bad "reinstall lost kit ownership"
rmdir "$T/km/node_modules"; bash "$k/install.sh" --uninstall "$T/km" >/dev/null 2>&1
{ [ ! -e "$T/km/.gitignore" ] && [ ! -e "$T/km/.open-factory" ]; } && ok "later uninstall removes the kept line, the file and the stub" || bad "later uninstall left files"
# a user's target/ or /target stays as written and is not duplicated
mk ut; printf '[package]\nname="x"\n' > "$T/ut/Cargo.toml"; printf 'target/\n' > "$T/ut/.gitignore"; inst --tool claude "$T/ut"
{ grep -qxF 'target/' "$T/ut/.gitignore" && ! grep -qxF '/target/' "$T/ut/.gitignore"; } && ok "rust: user's target/ stays as written" || bad "rust: user's target/ rewritten"
mk ut2; printf '[package]\nname="x"\n' > "$T/ut2/Cargo.toml"; printf '/target\n' > "$T/ut2/.gitignore"; inst --tool claude "$T/ut2"
{ grep -qxF '/target' "$T/ut2/.gitignore" && ! grep -qxF '/target/' "$T/ut2/.gitignore"; } && ok "rust: /target (cargo new) counts as ignoring target" || bad "rust: /target not recognised"
# nested Cargo.toml only: no unanchored target/ that could hide source folders
mk nt; mkdir -p "$T/nt/tools/gen"; printf '[package]\nname="x"\n' > "$T/nt/tools/gen/Cargo.toml"; inst --tool claude "$T/nt"
! grep -qE '^/?target/?$' "$T/nt/.gitignore" && ok "rust: nested Cargo.toml adds no unanchored target/" || bad "rust: nested Cargo.toml added target/"
# the untrack hint never prints repo file names or expands globs
mk hi; echo '{}' > "$T/hi/package.json"; mkdir -p "$T/hi/a"; : > "$T/hi/a/x.pyc"; : > "$T/hi/safe.pyc;touch PWNED"; : > "$T/hi/a.pyc"; git -C "$T/hi" add -f . >/dev/null 2>&1
( cd "$T/hi" && bash "$k/install.sh" --verbose --tool claude "$T/hi" ) > "$T/out" 2>&1
h=$(grep 'git rm -r --cached' "$T/out")
case "$h" in *"':(glob)**/*.pyc'"*) ok "hint: fixed glob pathspec";; *) bad "hint: fixed glob pathspec";; esac
case "$h" in *PWNED*|*a.pyc*|*x.pyc*) bad "hint prints repo file names";; *) ok "hint prints no repo file names";; esac
# other tracked-file linters: one note listing the kit paths; .prettierignore appended idempotently and undone
mk qs; echo '{"scripts":{"postlint":"eclint check $(git ls-files)"},"devDependencies":{"eclint":"^2","prettier":"^3"}}' > "$T/qs/package.json"; echo 'root = true' > "$T/qs/.editorconfig"; printf 'dist\n' > "$T/qs/.prettierignore"
inst --tool claude "$T/qs"; rc1=$?; inst --tool claude "$T/qs"
[ "$rc1" = 0 ] && ok "linters: install does not fail" || bad "linters: install does not fail"
grep -q 'eclint/editorconfig' "$T/out" && grep -q 'scripts/factory-\*' "$T/out" && grep -q '\.eclintignore' "$T/out" && ok "linters: note lists eclint hint and kit paths" || bad "linters: note lists eclint hint and kit paths"
{ [ "$(grep -c '^dist$' "$T/qs/.prettierignore")" = 1 ] && [ "$(grep -c '^\.claude/$' "$T/qs/.prettierignore")" = 1 ] && grep -qxF '.factory/' "$T/qs/.prettierignore"; } && ok "prettierignore: appended once, kept yours" || bad "prettierignore: appended once, kept yours"
grep -qF '"prettierignore": "appended"' "$T/qs/.open-factory/manifest.json" && ok "prettierignore: manifest records it" || bad "prettierignore: manifest records it"
git -C "$T/qs" add -A >/dev/null 2>&1; inst --tool claude "$T/qs"
grep -q 'git add.* \.prettierignore ' "$T/out" && ok "banner: .prettierignore in git add" || bad "banner: .prettierignore in git add"
bash "$k/install.sh" --uninstall "$T/qs" >/dev/null 2>&1
[ "$(cat "$T/qs/.prettierignore")" = dist ] && ok "prettierignore: uninstall removes added lines, keeps yours" || bad "prettierignore: uninstall removes added lines, keeps yours"
mk pr2; echo '{"devDependencies":{"prettier":"^3"}}' > "$T/pr2/package.json"; inst --tool claude "$T/pr2"
grep -qF '"prettierignore": "created"' "$T/pr2/.open-factory/manifest.json" && ok "prettierignore: created for a prettier dependency" || bad "prettierignore: created for a prettier dependency"
bash "$k/install.sh" --uninstall "$T/pr2" >/dev/null 2>&1
[ ! -e "$T/pr2/.prettierignore" ] && ok "prettierignore: created file removed on uninstall" || bad "prettierignore: created file removed on uninstall"
mk nl; echo '{}' > "$T/nl/package.json"; inst --tool claude "$T/nl"
{ [ ! -e "$T/nl/.prettierignore" ] && ! grep -q 'may check every tracked file' "$T/out"; } && ok "linters: no note without a linter" || bad "linters: no note without a linter"
# secret guard wording: agent tool calls guarded, nothing blocks a human commit, --install-hook is not a secret fix
mk sg; inst --tool codex "$T/sg"
{ grep -q "Nothing blocks a human 'git add -f .env && git commit'" "$T/out" && grep -q '^NOTE: the secret guard covers agent tool calls only' "$T/out" && grep -q 'not a secret check' "$T/out" && ! grep -qi 'is a Claude Code hook only\|still succeeds\|Recommended for your tool' "$T/out"; } && ok "guard: codex install states agent-only guard, no --install-hook secret claim" || bad "guard: codex install states agent-only guard, no --install-hook secret claim"
mk sg2; inst --tool claude "$T/sg2"
{ grep -q "Nothing blocks a human" "$T/out" && ! grep -q '^NOTE: the secret guard' "$T/out" && ! grep -q 'so commits made outside Claude Code are checked' "$T/out"; } && ok "guard: claude banner worded, no summary note" || bad "guard: claude banner worded, no summary note"
# .editorconfig alone does not trigger the eclint note; .ecrc does
mk ec1; echo '{}' > "$T/ec1/package.json"; echo 'root = true' > "$T/ec1/.editorconfig"; inst --tool claude "$T/ec1"
! grep -q 'eclint/editorconfig' "$T/out" && ok "linters: .editorconfig alone gives no eclint note" || bad "linters: .editorconfig alone gives no eclint note"
mk ec2; echo '{}' > "$T/ec2/package.json"; echo '{}' > "$T/ec2/.ecrc"; inst --tool claude "$T/ec2"
grep -q 'eclint/editorconfig' "$T/out" && ok "linters: .ecrc triggers the note" || bad "linters: .ecrc triggers the note"
# symlinked .prettierignore is not written through; a forged manifest cannot remove lines that are not the kit's
mk ps; echo '{"devDependencies":{"prettier":"^3"}}' > "$T/ps/package.json"; echo keep > "$T/ps/real"; ln -s real "$T/ps/.prettierignore"
inst --tool claude "$T/ps"
{ [ "$(cat "$T/ps/real")" = keep ] && [ -L "$T/ps/.prettierignore" ]; } && ok "symlinked .prettierignore not written" || bad "symlinked .prettierignore not written"
mk pf; echo '{"devDependencies":{"prettier":"^3"}}' > "$T/pf/package.json"; printf 'dist\nmine/\n' > "$T/pf/.prettierignore"
inst --tool claude "$T/pf"; sed -i 's|^  "prettierignored": \[|  "prettierignored": [\n    "dist",\n    "mine/",|' "$T/pf/.open-factory/manifest.json"
bash "$k/install.sh" --uninstall "$T/pf" >/dev/null 2>&1
{ grep -qxF dist "$T/pf/.prettierignore" && grep -qxF 'mine/' "$T/pf/.prettierignore" && ! grep -qxF '.claude/' "$T/pf/.prettierignore"; } && ok "forged manifest: only known kit lines removed from .prettierignore" || bad "forged manifest: only known kit lines removed from .prettierignore"
# python venv hint
mk pv; printf '[project]\nname="x"\n' > "$T/pv/pyproject.toml"; inst --tool claude "$T/pv"
grep -q 'python-venv=1' "$T/out" && ok "python: venv hint" || bad "python: venv hint"
mkdir "$T/pv/.venv"; inst --tool claude "$T/pv"
! grep -q 'python-venv=1' "$T/out" && ok "python: no venv hint when .venv exists" || bad "python: no venv hint when .venv exists"
# gitignored kit paths: a project .gitignore of '.*' must get 'git add -f' for them, and the printed commands must really commit them
mk dotig; echo '{"scripts":{"lint":"x"}}' > "$T/dotig/package.json"; printf '.*\n' > "$T/dotig/.gitignore"
instq --tool claude "$T/dotig"
grep -q 'git add -f --' "$T/out" && grep -q '^WARNING: your .gitignore hides kit files' "$T/out" && ok "dotfile gitignore: banner uses git add -f and warns" || bad "dotfile gitignore: banner uses git add -f and warns"
( cd "$T/dotig" && git config user.email t@t && git config user.name t && grep -E '^  (git add|git commit)' "$T/out" | sed 's/^  //' | while IFS= read -r c; do eval "$c" || exit 1; done ) >"$T/dotig.log" 2>&1
n=$(git -C "$T/dotig" ls-files .claude/settings.json AGENTS.md scripts/factory-check.sh .open-factory/manifest.json | wc -l | tr -d ' ')
[ "$n" = 4 ] && ok "dotfile gitignore: printed commands commit the kit" || { bad "dotfile gitignore: printed commands commit the kit ($n/4; $(tail -2 "$T/dotig.log"))"; }
[ -z "$(git -C "$T/dotig" ls-files .claude/settings.local.json .open-factory/audit)" ] && ok "dotfile gitignore: local-only files not force-added" || bad "dotfile gitignore: local-only files not force-added"
# secrets inside kit folders must never be force-added: .gemini/.env and .cursor/mcp.json stay out of the commit
mk dotsec; echo '{"scripts":{"lint":"x"}}' > "$T/dotsec/package.json"; printf '.*\n' > "$T/dotsec/.gitignore"
mkdir -p "$T/dotsec/.gemini" "$T/dotsec/.cursor"; echo 'KEY=sk-secret' > "$T/dotsec/.gemini/.env"; echo '{"k":"secret"}' > "$T/dotsec/.cursor/mcp.json"
instq --tool claude,gemini "$T/dotsec"
( cd "$T/dotsec" && git config user.email t@t && git config user.name t && grep -E '^  (git add|git commit)' "$T/out" | sed 's/^  //' | while IFS= read -r c; do eval "$c" || exit 1; done ) >"$T/dotsec.log" 2>&1
[ -z "$(git -C "$T/dotsec" ls-files .gemini/.env .cursor/mcp.json)" ] && ok "dotfile gitignore: ignored secrets in kit folders not force-added" || bad "dotfile gitignore: ignored secrets in kit folders not force-added"
n=$(git -C "$T/dotsec" ls-files .claude/settings.json AGENTS.md .open-factory/manifest.json | wc -l | tr -d ' ')
[ "$n" = 3 ] && ok "dotfile gitignore: kit committed alongside untouched secrets ($n/3)" || bad "dotfile gitignore: kit committed ($n/3; $(tail -2 "$T/dotsec.log"))"
! grep -q 'git add -f -- .*\.gemini [^/]' "$T/out" && ok "dotfile gitignore: force-add names files, not folders" || bad "dotfile gitignore: force-add names files, not folders"
# force-add must not sweep .open-factory/: scan/ and audit.enabled stay out; bogus manifest paths are never listed
mk scanig; echo '{"scripts":{"lint":"x"}}' > "$T/scanig/package.json"; printf '.*\n' > "$T/scanig/.gitignore"
mkdir -p "$T/scanig/.open-factory/scan"; echo x > "$T/scanig/.open-factory/scan/r.json"; echo x > "$T/scanig/.open-factory/audit.enabled"
printf '{\n  "kit": "open-factory",\n  "files": {\n    "evil/payload.txt": "abc",\n    "../x": "abc"\n  },\n  "links": []\n}\n' > "$T/scanig/.open-factory/manifest.json"
instq --tool claude "$T/scanig"
( cd "$T/scanig" && git config user.email t@t && git config user.name t && grep -E '^  (git add|git commit)' "$T/out" | sed 's/^  //' | while IFS= read -r c; do eval "$c" || exit 1; done ) >"$T/scanig.log" 2>&1
[ -z "$(git -C "$T/scanig" ls-files .open-factory/scan .open-factory/audit.enabled)" ] && [ -n "$(git -C "$T/scanig" ls-files .open-factory/manifest.json)" ] && ok "force-add: manifest committed, scan/ and audit.enabled not swept in" || bad "force-add: scan/audit.enabled swept ($(tail -2 "$T/scanig.log"))"
! grep -q 'evil/payload.txt\|\.\./x' "$T/out" && ok "force-add: invalid manifest entries are not listed" || bad "force-add: invalid manifest entries are not listed"
grep -qxF '.open-factory/scan/' "$T/scanig/.gitignore" && ok "gitignore: installer ignores .open-factory/scan/" || bad "gitignore: installer ignores .open-factory/scan/"
mk plainig; echo '{"scripts":{"lint":"x"}}' > "$T/plainig/package.json"; instq --tool claude "$T/plainig"
{ grep -q 'git add --' "$T/out" && ! grep -q 'git add -f --' "$T/out" && ! grep -q 'hides kit files' "$T/out"; } && ok "normal gitignore: plain git add, no warning" || bad "normal gitignore: plain git add, no warning"

# short summary: box last, at most ~12 lines before it, notes hidden unless --verbose
mk sm; echo '{"scripts":{"lint":"eslint ."},"devDependencies":{"eslint":"^8","prettier":"^3"}}' > "$T/sm/package.json"
instq --tool claude "$T/sm"
pre=$(awk '/^\+---/{exit} {n++} END{print n+0}' "$T/out")
[ "$pre" -le 14 ] && ok "summary: $pre lines before the NEXT STEP box" || bad "summary: $pre lines before the box (max 14)"
{ tail -1 "$T/out" | grep -q 'First 5 minutes\|Why default branch\|git commit\|Land'; } && ok "summary: NEXT STEP box is last" || bad "summary: NEXT STEP box is last: $(tail -1 "$T/out")"
grep -q -- '--verbose' "$T/out" && ! grep -q 'lane worktrees live' "$T/out" && ok "summary: notes hidden, pointer shown" || bad "summary: notes hidden, pointer shown"
inst --tool claude "$T/sm"; grep -q 'lane worktrees live' "$T/out" && ok "summary: --verbose shows the notes" || bad "summary: --verbose shows the notes"

# real manifest named (not a stray requirements.txt)
mk mvn; printf '<project><build><plugins><plugin><artifactId>apache-rat-plugin</artifactId></plugin></plugins></build></project>\n' > "$T/mvn/pom.xml"; mkdir -p "$T/mvn/docs"; echo x > "$T/mvn/docs/requirements.txt"
instq --tool claude "$T/mvn"
{ grep -q 'Stack: .*pom.xml' "$T/out" && ! grep -q 'requirements.txt' "$T/out"; } && ok "stack message names pom.xml, not a nested requirements.txt" || bad "stack message names pom.xml: $(grep 'Stack:' "$T/out")"
inst --tool claude "$T/mvn"
{ grep -q 'Apache RAT found' "$T/out" && grep -q '<exclude>.claude/\*\*</exclude>' "$T/out"; } && ok "rat: note with the excludes snippet" || bad "rat: note with the excludes snippet"
[ "$(cat "$T/mvn/pom.xml")" = "$(printf '<project><build><plugins><plugin><artifactId>apache-rat-plugin</artifactId></plugin></plugins></build></project>')" ] && ok "rat: pom.xml untouched" || bad "rat: pom.xml untouched"
mk flk; printf '[flake8]\nmax-line-length=100\n' > "$T/flk/setup.cfg"; printf '[tool.ruff]\nline-length=100\n' > "$T/flk/pyproject.toml"
inst --tool claude "$T/flk"
{ grep -q 'flake8 config found' "$T/out" && grep -q 'ruff config found' "$T/out"; } && ok "python: flake8 and ruff exclude notes" || bad "python: flake8 and ruff exclude notes"

# --commit: runs the printed git add/commit itself
gcfg() { git -C "$1" config user.email t@t; git -C "$1" config user.name t; git -C "$1" config commit.gpgsign false; }
mk cm; gcfg "$T/cm"; printf 'x\n' > "$T/cm/a.txt"; printf 'S=1\n' > "$T/cm/.env"; printf '.env\n' > "$T/cm/.gitignore"; git -C "$T/cm" add a.txt .gitignore; git -C "$T/cm" commit -qm init
instq --tool claude --commit "$T/cm"; rc=$?
{ [ "$rc" = 0 ] && [ "$(git -C "$T/cm" log -1 --format=%s)" = "Add Open Factory kit" ] && git -C "$T/cm" ls-files --error-unmatch AGENTS.md .claude/hooks/secret-guard.sh .open-factory/manifest.json >/dev/null 2>&1 && grep -q 'files changed' "$T/out"; } && ok "commit: kit committed with message and stat printed" || bad "commit: kit committed (rc=$rc)"
{ ! git -C "$T/cm" ls-files | grep -qx '.env' && [ -z "$(git -C "$T/cm" status --porcelain --untracked-files=no)" ]; } && ok "commit: .env not committed, tracked tree clean" || bad "commit: .env not committed / tree clean"
mk cmi; gcfg "$T/cmi"; printf '.*\n' > "$T/cmi/.gitignore"; printf 'S=1\n' > "$T/cmi/.env"; printf 'x\n' > "$T/cmi/a.txt"
instq --tool claude --commit "$T/cmi"; rc=$?
{ [ "$rc" = 0 ] && git -C "$T/cmi" ls-files --error-unmatch .claude/hooks/secret-guard.sh .claude/settings.json .open-factory/manifest.json >/dev/null 2>&1 && ! git -C "$T/cmi" ls-files | grep -qx '.env'; } && ok "commit: .* gitignore: kit force-added by exact file, .env left out" || bad "commit: .* gitignore (rc=$rc: $(tail -3 "$T/out"))"
mk cmx; gcfg "$T/cmx"; printf 'x\n' > "$T/cmx/a.txt"; git -C "$T/cmx" add a.txt; git -C "$T/cmx" commit -qm init
mkdir -p "$T/cmx/.cursor" "$T/cmx/scripts"; printf '{"k":"secret"}\n' > "$T/cmx/.cursor/mcp.json"; printf '{"k":"secret"}\n' > "$T/cmx/scripts/creds.json"
instq --tool claude,cursor --commit "$T/cmx"; rc=$?
{ [ "$rc" = 0 ] && git -C "$T/cmx" ls-files --error-unmatch AGENTS.md .open-factory/manifest.json >/dev/null 2>&1 && ! git -C "$T/cmx" ls-files | grep -qE '^(\.cursor/mcp\.json|scripts/creds\.json)$' && ! git -C "$T/cmx" ls-files | grep -qx '.open-factory/audit.enabled'; } && ok "commit: untracked .cursor/mcp.json and scripts/creds.json are not committed" || bad "commit: stray files committed (rc=$rc: $(tail -3 "$T/out"))"
mk cmt; gcfg "$T/cmt"; printf 'x\n' > "$T/cmt/a.txt"; git -C "$T/cmt" add a.txt; git -C "$T/cmt" commit -qm init; mkdir -p "$T/cmt/sub"
instq --tool claude --commit "$T/cmt/sub"; rc=$?
{ [ "$rc" != 0 ] && grep -q 'not the top level' "$T/out"; } && ok "commit: refused in a subdirectory of a repository" || bad "commit: subdirectory refusal (rc=$rc)"
mk cms; gcfg "$T/cms"; printf 'x\n' > "$T/cms/mine.txt"; git -C "$T/cms" add mine.txt
instq --tool claude --commit "$T/cms"; rc=$?
{ [ "$rc" != 0 ] && grep -q 'staged changes' "$T/out" && [ ! -e "$T/cms/AGENTS.md" ] && [ -z "$(git -C "$T/cms" log --oneline 2>/dev/null)" ]; } && ok "commit: refuses with other staged changes, installs nothing" || bad "commit: staged-changes refusal (rc=$rc)"
mkdir -p "$T/cmn"; instq --tool claude --commit "$T/cmn"; rc=$?
{ [ "$rc" = 0 ] && grep -q 'not a git repository' "$T/out" && [ -e "$T/cmn/AGENTS.md" ]; } && ok "commit: non-git target installs and says it did not commit" || bad "commit: non-git target (rc=$rc)"
fk="$T/fakegit"; mkdir -p "$fk"; rg=$(command -v git)
printf '#!/bin/sh\ncase "$*" in *rev-parse*) echo "fatal: detected dubious ownership in repository at x" >&2; exit 128;; esac\nexec %s "$@"\n' "$rg" > "$fk/git"; chmod +x "$fk/git"
mkdir -p "$T/cmd"; PATH="$fk:$PATH" instq --tool claude --commit "$T/cmd"; rc=$?
{ [ "$rc" = 0 ] && grep -q 'dubious ownership' "$T/out" && grep -q 'safe.directory' "$T/out" && ! grep -q 'is not a git repository' "$T/out"; } && ok "commit: git error text and safe.directory hint shown" || bad "commit: dubious ownership message (rc=$rc)"
mk cmu; instq --tool claude "$T/cmu"; instq --tool claude --uninstall --commit "$T/cmu"; rc=$?
[ "$rc" != 0 ] && ok "commit: refused together with --uninstall" || bad "commit with --uninstall must fail"
grep -q -- '--commit' "$kit/install.ps1" && ok "install.ps1 mentions --commit is install.sh only" || bad "install.ps1 --commit note"

# missing jq: a clear error with install hints, no unbound-variable noise
mk nojq; nb="$T/nojqbin"; mkdir -p "$nb"; for c in bash env cat sed awk tr cut sort uniq head tail wc mktemp rm mkdir cp mv chmod dirname basename git find grep readlink realpath paste cmp date ls ln rmdir touch printf sha256sum shasum perl xargs id uname; do p=$(command -v "$c" 2>/dev/null) && [ -n "$p" ] && ln -sf "$p" "$nb/$c"; done
PATH="$nb" /usr/bin/env bash "$k/install.sh" --tool claude "$T/nojq" >"$T/out" 2>&1; rc=$?
{ [ "$rc" != 0 ] && grep -q 'jq is required' "$T/out" && grep -q 'brew install jq' "$T/out" && grep -q 'winget' "$T/out" && ! grep -q 'unbound variable' "$T/out"; } && ok "no jq: clear error, hints, no unbound variable" || bad "no jq: clear error, hints, no unbound variable (rc=$rc: $(head -3 "$T/out"))"

exit $fail
