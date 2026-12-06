#!/usr/bin/env bash
# Tests the land-pr skill's pr-guard-check.sh against a stub `gh`. No network.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
S="$ROOT/.agents/skills/land-pr/scripts/pr-guard-check.sh"
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
case "$args" in
  *"/compare/"*"...abc123"*) jq -nc --argjson f "$FAKE_FILES" --argjson b "${FAKE_BEHIND:-0}" '{behind_by:$b,files:$f}';;
  *"/pulls/"*) printf '{"head":{"sha":"abc123"},"base":{"ref":"%s"}}' "${FAKE_BASE:-main}";;
  *"repos/o/r") printf '{"default_branch":"main"}';;
esac
STUB
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH"
files() { jq -nc --args '$ARGS.positional | map({filename:.})' "$@"; }
fail=0
run() { # name want [env...] ; extra args via XARGS
  name=$1; want=$2; shift 2
  # shellcheck disable=SC2086
  env "$@" bash "$S" --repo o/r 7 ${XARGS:-} >/dev/null 2>&1; got=$?
  if [ "$got" = "$want" ]; then echo "ok    pr-guard: $name"; else echo "FAIL  pr-guard: $name (exit $got, want $want)"; fail=1; fi
}
run "plain source change is clean" 0 FAKE_FILES="$(files src/lib.rs docs/a.md)"
for p in .claude/hooks/pr-reviewer-gh-guard.sh .claude/agents/pr-reviewer.md .claude/settings.json .claude/settings.local.json .Claude/Hooks/x.sh \
  AGENTS.md CLAUDE.md CLAUDE.local.md src/CLAUDE.md docs/AGENTS.md AGENTS.override.md .cursorrules .vscode/settings.json rules-src/rust.md \
  .github/workflows/ci.yml .claude-plugin/plugin.json hooks/hooks.json scripts/safe-merge.sh \
  .cargo/config.toml rust-toolchain.toml rust-toolchain .githooks/post-checkout .husky/pre-commit .pre-commit-config.yaml .gitmodules .gitattributes \
  .claude .agents hooks dist .github CODEOWNERS docs/CODEOWNERS \
  .agents/skills/land-pr/scripts/pr-guard-check.sh; do
  run "protected: $p" 8 FAKE_FILES="$(files "$p")"
done
run "other script is allowed" 0 FAKE_FILES="$(files scripts/build.sh)"
run "docs mentioning the names are allowed" 0 FAKE_FILES="$(files docs/claude-notes.md notes/hooks.md)"
run "path traversal is refused" 8 FAKE_FILES="$(files ../x)"
run "absolute path is refused" 8 FAKE_FILES="$(files /etc/x)"
run "non-ASCII lookalike is refused" 8 FAKE_FILES="$(files 'AGENTſ.md')"
run "short-name path is refused" 8 FAKE_FILES="$(files 'CLAUDE~1/hooks/x.sh')"
run "trailing dot is refused" 8 FAKE_FILES="$(files '.claude./hooks/x.sh')"
run "rename away from a protected path is caught" 8 FAKE_FILES='[{"filename":"notes/old.sh","previous_filename":".claude/hooks/secret-guard.sh"}]'
P300=$(jq -nc '[range(0;300)|{filename:("src/f\(.).rs")}]')
P299=$(jq -nc '[range(0;299)|{filename:("src/f\(.).rs")}]')
run "300 files may be cut off: refused" 8 FAKE_FILES="$P300"
run "299 clean files pass" 0 FAKE_FILES="$P299"
run "PR to a non-default base is refused" 8 FAKE_FILES="$(files src/a.rs)" FAKE_BASE=old-branch
for p in sub/.claude/skills/x/SKILL.md crates/a/.agents/skills/x.md crates/a/rust-toolchain.toml crates/a/.cargo/config.toml tools/.githooks/x; do run "nested protected: $p" 8 FAKE_FILES="$(files "$p")"; done
run "head behind base is refused" 4 FAKE_FILES="$(files src/a.rs)" FAKE_BEHIND=3
XARGS="--sha abc123" run "expected sha matches" 0 FAKE_FILES="$(files src/a.rs)"
XARGS="--sha deadbeef" run "moved head is refused" 4 FAKE_FILES="$(files src/a.rs)"
run "API failure is an error" 1 FAKE_FILES='{"message":"x"}'
timeout 10 bash "$S" 7 --repo >/dev/null 2>&1; [ $? = 1 ] && echo "ok    pr-guard: dangling option does not hang" || { echo "FAIL  pr-guard: dangling option"; fail=1; }
exit $fail
