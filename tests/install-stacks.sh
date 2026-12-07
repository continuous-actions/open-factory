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
inst() { bash "$k/install.sh" "$@" >"$T/out" 2>&1; }
RUST='.claude/agents/rust-specialist.md .claude/agents/wasm-specialist.md .claude/rules/rust.md .claude/rules/wasm-core.md'
mk() { rm -rf "$T/$1"; mkdir -p "$T/$1"; git -C "$T/$1" init -q; }

mk node; echo '{"scripts":{"lint":"x"}}' > "$T/node/package.json"
inst --tool claude "$T/node"
miss=1; for f in $RUST; do [ -e "$T/node/$f" ] && miss=0; done
[ "$miss" = 1 ] && ok "node: rust agents and rules skipped" || bad "node: rust agents and rules skipped"
grep -q 'Rust-only' "$T/out" && grep -q -- '--with-rust' "$T/out" && ok "node: says what it skipped" || bad "node: says what it skipped"
[ -e "$T/node/.claude/agents/test-engineer.md" ] && ok "node: other agents kept" || bad "node: other agents kept"
grep -q 'rust-specialist\|rust.md\|wasm' "$T/node/.open-factory/manifest.json" && bad "node: manifest lists skipped files" || ok "node: manifest lists no skipped files"
for g in .factory/lanes/ .factory/runs/ .open-factory/audit/; do grep -qxF "$g" "$T/node/.gitignore" && ok "node: gitignore $g" || bad "node: gitignore $g"; done
grep -qxF '.open-factory/audit.enabled' "$T/node/.gitignore" && bad "audit.enabled must not be ignored" || ok "audit.enabled not ignored"
[ -x "$T/node/scripts/safe-merge.sh" ] && grep -q '"scripts/safe-merge.sh"' "$T/node/.open-factory/manifest.json" && ok "safe-merge installed, executable, in manifest" || bad "safe-merge installed, executable, in manifest"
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
exit $fail
