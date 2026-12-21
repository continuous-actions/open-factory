#!/usr/bin/env bash
# Install the Open Factory kit into a target project.
# Usage: ./install.sh [--tool claude,codex,cursor,gemini,copilot|all|auto] [--workflow] [--with-rust] [--uninstall [--force]] [--commit] [target-dir]
# Never overwrites your edits: a file that differs from the kit is kept and the kit's version is written beside it as *.factory-new.
# A manifest (.open-factory/manifest.json) records what was installed, so re-running updates files you have not touched
# and --uninstall removes only unmodified kit files. --commit runs the printed git add/commit itself (refuses if you have other staged changes). --workflow also installs the opt-in issue-to-PR workflow (needs secrets).
set -euo pipefail
src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tools=auto; dst=.; verbose=0; uninstall=0; workflow=0; with_rust=0; do_commit=0; force=0
while [ $# -gt 0 ]; do
  case "$1" in
    --tool) tools="${2:?--tool needs a value}"; shift 2;;
    --tool=*) tools="${1#--tool=}"; shift;;
    --uninstall) uninstall=1; shift;;
    --workflow) workflow=1; shift;;
    -v|--verbose) verbose=1; shift;;
    --with-rust) with_rust=1; shift;;
    --commit) do_commit=1; shift;;
    --force) force=1; shift;;
    -h|--help) sed -n 2,7p "$0"; exit 0;;
    -*) echo "unknown option: $1" >&2; exit 1;;
    *) dst="$1"; shift;;
  esac
done
dst="$(cd "$dst" && pwd)"
[ "$src" = "$dst" ] && { echo "Target is the kit itself; pass a project directory." >&2; exit 1; }
if [ "$do_commit" = 1 ]; then
  [ "$uninstall" = 0 ] || { echo "--commit cannot be combined with --uninstall." >&2; exit 1; }
  # the user's own GIT_DIR/GIT_WORK_TREE/GIT_INDEX_FILE must not redirect the commit to another repository
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  if git -C "$dst" rev-parse --git-dir >/dev/null 2>&1; then
    # the commit is only safe when the target IS the repository root (otherwise paths are relative to another tree)
    _top=$(git -C "$dst" rev-parse --show-toplevel 2>/dev/null) || _top=""
    if [ -z "$_top" ] || [ "$(cd "$_top" 2>/dev/null && pwd -P)" != "$(cd "$dst" && pwd -P)" ]; then
      echo "--commit refused: $dst is not the top level of its git repository (${_top:-unknown}). Run it on the repository root, or commit by hand." >&2; exit 1
    fi
    # refuse before installing anything: the commit must contain only the kit
    if [ -n "$(git -C "$dst" diff --cached --name-only 2>/dev/null)" ]; then
      echo "--commit refused: you already have staged changes in $dst. Commit or unstage them (git restore --staged .), then re-run." >&2; exit 1
    fi
    # ignore files the user already has local changes in (or untracked) are never staged by --commit: that would commit their own edits
    pre_dirty=""
    for _f in .gitignore .eslintignore .prettierignore; do
      if [ -e "$dst/$_f" ] && [ -n "$(git -C "$dst" status --porcelain -- "$_f" 2>/dev/null)" ]; then pre_dirty="$pre_dirty $_f"; fi
    done
  else
    _gerr=$(git -C "$dst" rev-parse --git-dir 2>&1 >/dev/null | head -3) || _gerr=${_gerr:-}
    case "$_gerr" in
      *"not a git repository"*) echo "--commit: $dst is not a git repository; installing without committing." >&2;;
      *) echo "--commit: git could not read the repository in $dst; installing without committing. git said: ${_gerr:-no output}" >&2
         case "$_gerr" in *dubious*|*safe.directory*) printf '  If this is a dubious-ownership error and you trust the directory, run: git config --global --add safe.directory %q\n' "$dst" >&2;; esac;;
    esac
    do_commit=0
  fi
fi

manifest=.open-factory/manifest.json
old_manifest="$dst/$manifest"
sha256() { # hash with CR bytes removed, so a checkout with other line endings still matches
  if command -v sha256sum >/dev/null 2>&1; then tr -d '\r' < "$1" | sha256sum | cut -d' ' -f1; else tr -d '\r' < "$1" | shasum -a 256 | cut -d' ' -f1; fi; }
old_hash() { [ -f "$old_manifest" ] || return 0; { tr -d '\r' < "$old_manifest" | grep -F "    \"$1\": \"" || true; } | head -1 | sed 's/.*": "\([0-9a-f]*\)".*/\1/'; }
# the manifest may have CRLF line endings (a Windows checkout, or install.ps1 on another platform): strip CR before parsing
manifest_files() { [ -f "$old_manifest" ] && tr -d '\r' < "$old_manifest" | sed -n 's/^    "\([^"]*\)": "\([0-9a-f]*\)",\{0,1\}$/\1 \2/p'; return 0; }
old_settings_mode="$( { [ -f "$old_manifest" ] && tr -d '\r' < "$old_manifest" | sed -n 's/^  "settings": "\([a-z]*\)",$/\1/p' | head -1; } || true)"
old_gitignore="$( { [ -f "$old_manifest" ] && tr -d '\r' < "$old_manifest" | sed -n 's/^  "gitignore": \(.*\)$/\1/p' | head -1 | tr -d '",'; } || true)"   # created | appended | true (older installers) | false
old_gi_nonl="$( { [ -f "$old_manifest" ] && tr -d '\r' < "$old_manifest" | sed -n 's/^  "gitignore_nonl": \(true\),\{0,1\}$/\1/p' | head -1; } || true)"   # true: your .gitignore had no final newline before the kit appended to it
# ignore lines the installer added, one per line; older manifests that say "created" (it made the whole file) own all five
manifest_ignored() {
  [ -f "$old_manifest" ] || return 0
  tr -d '\r' < "$old_manifest" | awk 'BEGIN{n=split(".claude/settings.local.json|.open-factory/audit/|.open-factory/trust/|.open-factory/scan/|.factory/lanes/|.factory/runs/|.factory/receipts/|__pycache__/|*.pyc|.gradle/|.env|.env.*|!.env.example|node_modules/|*.egg-info/|.venv/|/build/|/dist/|build/|dist/|/target/|target/",a,"|"); for(i=1;i<=n;i++) k[a[i]]=1}
    /^  "ignored": \[/{f=1; if ($0 ~ /\]/) f=0; next} f&&/^  \]/{f=0} f{l=$0; sub(/^    "/,"",l); sub(/",?$/,"",l); if (l in k) print l}'
  if [ "$old_gitignore" = created ] && ! grep -q '"ignored"' "$old_manifest"; then printf '%s\n' .claude/settings.local.json .open-factory/audit/ .open-factory/trust/ .factory/lanes/ .factory/runs/; fi
}
kept_dir() { # ignore line -> folder whose presence keeps the line on uninstall (empty: the line never needs keeping)
  case "$1" in .open-factory/audit/) echo .open-factory/audit;; .factory/runs/) echo .factory/runs;; .factory/receipts/) echo .factory/receipts;; .gradle/) echo .gradle;; node_modules/) echo node_modules;; .venv/) echo .venv;;
    build/|/build/) echo build;; dist/|/dist/) echo dist;; target/|/target/) echo target;; esac; }
old_eslintignore="$( { [ -f "$old_manifest" ] && tr -d '\r' < "$old_manifest" | sed -n 's/^  "eslintignore": \(.*\)$/\1/p' | head -1 | tr -d '",'; } || true)"   # created | appended | false
manifest_eslintignored() { # .eslintignore lines the installer added, one per line
  [ -f "$old_manifest" ] || return 0
  tr -d '\r' < "$old_manifest" | awk 'BEGIN{n=split("scripts/factory-*|.claude/|.agents/|.open-factory/|.factory/lanes/|.factory/runs/",a,"|"); for(i=1;i<=n;i++) k[a[i]]=1}
    /^  "eslintignored": \[/{f=1; if ($0 ~ /\]/) f=0; next} f&&/^  \]/{f=0} f{l=$0; sub(/^    "/,"",l); sub(/",?$/,"",l); if (l in k) print l}'
}
old_prettierignore="$( { [ -f "$old_manifest" ] && tr -d '\r' < "$old_manifest" | sed -n 's/^  "prettierignore": \(.*\)$/\1/p' | head -1 | tr -d '",'; } || true)"   # created | appended | false
manifest_prettierignored() { # .prettierignore lines the installer added, one per line
  [ -f "$old_manifest" ] || return 0
  tr -d '\r' < "$old_manifest" | awk 'BEGIN{n=split("scripts/factory-*|.claude/|.agents/|.open-factory/|.factory/",a,"|"); for(i=1;i<=n;i++) k[a[i]]=1}
    /^  "prettierignored": \[/{f=1; if ($0 ~ /\]/) f=0; next} f&&/^  \]/{f=0} f{l=$0; sub(/^    "/,"",l); sub(/",?$/,"",l); if (l in k) print l}'
}
manifest_links() { [ -f "$old_manifest" ] && tr -d '\r' < "$old_manifest" | sed -n 's/^    "\([^"]*:[a-z]*\)",\{0,1\}$/\1/p'; return 0; }

# Never write through a symlink that leads outside the target: a cloned repo could plant one (for example
# .claude/settings.json.factory-backup -> ~/.bashrc). A symlink that stays inside the target is fine.
resolve() { # canonical path with symlinks followed; readlink -f is missing on macOS before 12.3
  readlink -f "$1" 2>/dev/null && return 0
  realpath "$1" 2>/dev/null && return 0
  perl -MCwd -e 'print Cwd::abs_path(shift)' "$1" 2>/dev/null && return 0
  if [ -d "$1" ] && [ ! -L "$1" ]; then (cd "$1" && pwd -P); return; fi
  return 1
}
real="$(resolve "$dst")" || real="$(cd "$dst" && pwd -P)"   # same resolver as safe_write, so both agree (Git Bash: readlink -f and pwd -P differ)
safe_write() { # target-relative path; true when its nearest existing ancestor (or itself) resolves inside the target
  local p="$dst/$1" r
  while [ ! -e "$p" ] && [ ! -L "$p" ]; do p="$(dirname "$p")"; done
  r="$(resolve "$p")" || return 1
  case "$r/" in "$real"/*) return 0;; *) return 1;; esac
}
plain_write() { # safe_write, and the file itself is not a symlink and nothing on its path resolves under a .git folder
  local f="$dst/$1" r
  safe_write "$1" || return 1
  [ -L "$f" ] && return 1
  r="$(resolve "$(dirname "$f")")" || return 1
  case "/$(printf '%s' "$r" | tr '[:upper:]' '[:lower:]')/" in */.git/*|*/.git.*/*|*/.git\ */*|*/git~[0-9]*/*) return 1;; esac
  return 0
}
# Manifest entries are untrusted (a cloned repo can ship its own .open-factory/manifest.json): only plain relative paths inside the target.
# Only paths the kit itself installs are ever removed, and never anything inside a .git folder (any case).
valid_rel() {
  case "$1" in ""|/*|*..*|*\\*|*//*) return 1;; esac
  case "/$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')/" in */.git/*|*/.git.*/*|*/.git\ */*|*/git~[0-9]*/*) return 1;; esac   # also Windows spellings of .git (trailing dot or space, 8.3 short name)
  case "$1" in
    AGENTS.md|CLAUDE.md|GEMINI.md|.agents/*|.claude/*|.codex/*|.cursor/*|.gemini/*|rules-src/*) ;;
    .github/instructions/*|.github/agents/*|.github/hooks/*|.github/workflows/factory.yml) ;;
    scripts/factory-check.sh|scripts/pr-guard-paths.sh|scripts/factory-publish.sh|scripts/factory-memory.py|scripts/factory-insights.py|scripts/factory-skills.py|scripts/factory-trace-eval.py|scripts/factory-verify.py|scripts/factory-ui-capture.mjs|scripts/risk-tier.sh|scripts/audit-report.sh|scripts/audit-seal.sh|scripts/audit-export.sh|scripts/factory-scan.sh|scripts/reviewer-trust.sh|scripts/factory-stack.sh|scripts/factory-allowlist.sh|scripts/factory-docs.sh|scripts/factory-lanes.sh|scripts/factory-run.sh|scripts/factory-demo.sh|scripts/factory-sandbox.sh|scripts/factory-outcomes.sh|scripts/safe-merge.sh) ;;
    *) return 1;;
  esac
  return 0
}
parent_ok() { # the entry's parent folder must resolve to exactly $real/<folder>: a symlinked folder inside the target (.claude/x -> ../.git) must not redirect it
  local d r; d="$(dirname "$1")"
  [ -d "$dst/$d" ] || return 1
  r="$(resolve "$dst/$d")" || return 1
  if [ "$d" = . ]; then [ "$r" = "$real" ]; else [ "$r" = "$real/$d" ]; fi
}
settings_bk=.claude/settings.json.factory-backup
merged_without_backup() { # we merged the kit into your settings.json, but the backup of your original is gone: there is nothing to restore
  [ "$old_settings_mode" = merged ] || return 1
  ! { [ -f "$dst/$settings_bk" ] && [ ! -L "$dst/$settings_bk" ] && safe_write "$settings_bk"; }
}
if [ "$uninstall" = 1 ]; then
  # removing files and settings in the middle of a merge, rebase or cherry-pick would tangle with the conflict state
  if [ "$force" != 1 ]; then
    _gd=$(git -C "$dst" rev-parse --git-dir 2>/dev/null) || _gd=""
    if [ -n "$_gd" ]; then
      case "$_gd" in /*) ;; *) _gd="$dst/$_gd";; esac
      for _m in MERGE_HEAD rebase-merge rebase-apply CHERRY_PICK_HEAD REVERT_HEAD sequencer BISECT_LOG; do
        if [ -e "$_gd/$_m" ]; then
          echo "refusing to uninstall: a merge, rebase, cherry-pick, revert or bisect is in progress in $dst ($_m found in the git folder). Finish or abort it first, or re-run with --force." >&2; exit 1
        fi
      done
    fi
  fi
  [ -f "$old_manifest" ] || { echo "nothing to uninstall: $manifest not found in $dst (installed by an older installer? remove the kit files by hand)" >&2; exit 1; }
  safe_write "$manifest" && [ ! -L "$old_manifest" ] || { echo "refusing to uninstall: $manifest is, or sits inside, a symlink that leaves the target" >&2; exit 1; }
  removed=0; kept_any=0; keep_claude_hooks=0; keep_agent_hooks=0; gi_keep=""
  # a modified hook config that we keep still runs the guard scripts, so those stay too
  while read -r p h; do
    if ! { valid_rel "$p" && safe_write "$p" && [ -f "$dst/$p" ] && [ ! -L "$dst/$p" ] && parent_ok "$p"; }; then continue; fi
    if [ "$(sha256 "$dst/$p")" = "$h" ]; then { [ "$p" = .claude/settings.json ] && merged_without_backup; } || continue; fi
    case "$p" in .claude/settings.json) keep_claude_hooks=1;; .codex/hooks.json|.cursor/hooks.json|.gemini/settings.json|.github/hooks/open-factory.json) keep_agent_hooks=1;; esac
  done < <(manifest_files)
  while read -r p h; do
    if ! valid_rel "$p" || ! safe_write "$p"; then echo "ignored manifest entry '$p' (not a safe path inside the target)" >&2; continue; fi
    f="$dst/$p"
    [ -e "$f" ] || [ -L "$f" ] || continue
    if ! parent_ok "$p"; then echo "ignored manifest entry '$p' (its folder is a symlink)" >&2; continue; fi
    if [ -L "$f" ] || [ ! -f "$f" ] || [ "$(sha256 "$f")" != "$h" ]; then echo "kept $p (modified since install)"; kept_any=1; continue; fi
    if [ "$p" = .claude/settings.json ] && merged_without_backup; then
      echo "kept $p (kit hooks were merged into your settings and the backup of your original is missing, so there is nothing to restore)"; kept_any=1; continue
    fi
    if { [ "$keep_claude_hooks" = 1 ] && case "$p" in .claude/hooks/*) true;; *) false;; esac; } || { [ "$keep_agent_hooks" = 1 ] && case "$p" in .agents/hooks/*) true;; *) false;; esac; }; then
      echo "kept $p (still run by a hook config you modified)"; kept_any=1; continue
    fi
    rm -f "$f"; removed=$((removed+1)); echo "removed $p"
    if [ "$p" = .claude/settings.json ] && [ -f "$f.factory-backup" ] && [ ! -L "$f.factory-backup" ] && safe_write .claude/settings.json.factory-backup; then mv "$f.factory-backup" "$f"; echo "restored .claude/settings.json from .claude/settings.json.factory-backup"; fi
    d="$(dirname "$p")"; while [ "$d" != . ] && rmdir "$dst/$d" 2>/dev/null; do d="$(dirname "$d")"; done
  done < <(manifest_files)
  while read -r l; do
    lf="${l%%:*}"; style="${l##*:}"; f="$dst/$lf"
    case "$lf" in AGENTS.md|CLAUDE.md|GEMINI.md) ;; *) echo "ignored manifest link '$l'" >&2; continue;; esac
    case "$style" in import|pointer) ;; *) echo "ignored manifest link '$l'" >&2; continue;; esac
    if [ ! -f "$f" ] || [ -L "$f" ] || ! safe_write "$lf"; then continue; fi
    tmp="$(mktemp)"
    if [ "$style" = import ]; then awk '{l=$0; sub(/\r$/,"",l)} l!="@.agents/open-factory.md"' "$f" > "$tmp"
    else awk '{r[NR]=$0; l[NR]=$0; sub(/\r$/,"",l[NR])} END{s=0;e=0;for(i=1;i<=NR;i++){if(!s&&l[i]=="<!-- open-factory:start -->")s=i;if(s&&!e&&l[i]=="<!-- open-factory:end -->")e=i}
      if(!s||!e){for(i=1;i<=NR;i++)print r[i];exit}
      if(s>1&&l[s-1]=="")s--
      for(i=1;i<=NR;i++)if(i<s||i>e)print r[i]}' "$f" > "$tmp"; fi
    cp "$tmp" "$f"; rm -f "$tmp"; echo "unlinked $lf from the kit contract"
  done < <(manifest_links)
  if [ -n "$(manifest_ignored)" ] && plain_write .gitignore && [ -f "$dst/.gitignore" ]; then
    gi_drop="$(mktemp)"; manifest_ignored | LC_ALL=C sort -u > "$gi_drop"
    # local data written by the audit log and the runner stays ignored while it is on disk
    for pair in ".open-factory/audit/:.open-factory/audit" ".factory/runs/:.factory/runs" ".factory/receipts/:.factory/receipts" ".gradle/:.gradle" "node_modules/:node_modules" ".venv/:.venv" "build/:build" "/build/:build" "dist/:dist" "/dist/:dist" "target/:target" "/target/:target"; do
      if [ -d "$dst/${pair#*:}" ] && grep -qxF "${pair%%:*}" "$gi_drop"; then
        grep -vxF "${pair%%:*}" "$gi_drop" > "$gi_drop.n" || true; mv "$gi_drop.n" "$gi_drop"
        echo "kept ${pair%%:*} in .gitignore: ${pair#*:} still holds local data"
      fi
    done
    gi_keep="$(manifest_ignored | LC_ALL=C sort -u | grep -vxFf "$gi_drop" || true)"   # kit lines that stay because local data exists
    tmp="$(mktemp)"; awk -v dropf="$gi_drop" 'BEGIN{while((getline x < dropf)>0) d[x]=1} {l=$0; sub(/\r$/,"",l)} !(l in d)' "$dst/.gitignore" > "$tmp"
    # the installer ended an unterminated last line to append after it: put the file back exactly as it was
    if [ "$old_gi_nonl" = true ] && [ -s "$tmp" ] && ! cmp -s "$tmp" "$dst/.gitignore"; then
      n=$(wc -c < "$tmp" | tr -d ' '); cut=1; [ "$(tail -c2 "$tmp" | od -An -c | tr -d ' ')" != '\r\n' ] || cut=2   # portable: no truncate (absent on macOS)
      if head -c $((n - cut)) "$tmp" > "$tmp.t"; then mv "$tmp.t" "$tmp"; else rm -f "$tmp.t"; echo "install.sh: warning: could not restore the missing final newline of .gitignore; keeping the newline" >&2; fi
    fi
    cp "$tmp" "$dst/.gitignore"; rm -f "$tmp" "$gi_drop"
    [ -s "$dst/.gitignore" ] || [ "$old_gitignore" != created ] || { rm -f "$dst/.gitignore"; echo "removed empty .gitignore"; }
  fi
  gi_stub_state="$old_gitignore"; [ "$gi_stub_state" = true ] && gi_stub_state=appended
  if [ -n "$(manifest_eslintignored)" ] && plain_write .eslintignore && [ -f "$dst/.eslintignore" ]; then
    el_drop="$(mktemp)"; manifest_eslintignored | LC_ALL=C sort -u > "$el_drop"
    tmp="$(mktemp)"; awk -v dropf="$el_drop" 'BEGIN{while((getline x < dropf)>0) d[x]=1} {l=$0; sub(/\r$/,"",l)} !(l in d)' "$dst/.eslintignore" > "$tmp"; cp "$tmp" "$dst/.eslintignore"; rm -f "$tmp" "$el_drop"
    [ -s "$dst/.eslintignore" ] || [ "$old_eslintignore" != created ] || { rm -f "$dst/.eslintignore"; echo "removed empty .eslintignore"; }
  fi
  if [ -n "$(manifest_prettierignored)" ] && plain_write .prettierignore && [ -f "$dst/.prettierignore" ]; then
    pr_drop="$(mktemp)"; manifest_prettierignored | LC_ALL=C sort -u > "$pr_drop"
    tmp="$(mktemp)"; awk -v dropf="$pr_drop" 'BEGIN{while((getline x < dropf)>0) d[x]=1} {l=$0; sub(/\r$/,"",l)} !(l in d)' "$dst/.prettierignore" > "$tmp"; cp "$tmp" "$dst/.prettierignore"; rm -f "$tmp" "$pr_drop"
    [ -s "$dst/.prettierignore" ] || [ "$old_prettierignore" != created ] || { rm -f "$dst/.prettierignore"; echo "removed empty .prettierignore"; }
  fi
  { [ -n "$(manifest_prettierignored)" ] && [ -f "$dst/.prettierignore" ] && ! plain_write .prettierignore; } && echo "kept .prettierignore (it is a symlink or sits under .git, so its kit lines were not removed)"
  { [ -n "$(manifest_ignored)" ] && [ -f "$dst/.gitignore" ] && ! plain_write .gitignore; } && echo "kept .gitignore (it is a symlink or sits under .git, so its kit lines were not removed)"
  { [ -n "$(manifest_eslintignored)" ] && [ -f "$dst/.eslintignore" ] && ! plain_write .eslintignore; } && echo "kept .eslintignore (it is a symlink or sits under .git, so its kit lines were not removed)"
  rm -f "$old_manifest"
  # the kit's .gitignore lines covered .env; with them gone a plain `git add -A` would stage it
  if git -C "$dst" rev-parse --git-dir >/dev/null 2>&1; then
    for envf in "$dst"/.env "$dst"/.env.*; do
      [ -f "$envf" ] && [ ! -L "$envf" ] || continue
      envn="${envf##*/}"
      case "$envn" in .env.example|.env.sample|.env.template) continue;; esac
      if ! git --no-pager -c core.fsmonitor=false -C "$dst" check-ignore -q -- "$envn" >/dev/null 2>&1 \
        && ! git --no-pager -c core.fsmonitor=false -C "$dst" ls-files --error-unmatch -- "$envn" >/dev/null 2>&1; then
        echo "WARNING: $envn is no longer ignored; add it to .gitignore before git add -A" >&2
      fi
    done
  fi
  if [ -n "$gi_keep" ] && [ -f "$dst/.gitignore" ] && { [ "$gi_stub_state" = created ] || [ "$gi_stub_state" = appended ]; }; then
    # lines kept because local data exists are still the kit's: leave a stub manifest that records them (and whether the kit
    # made .gitignore), so a reinstall restores the same state from evidence and a later uninstall removes them
    mtmp="$(mktemp "$dst/.open-factory/manifest.XXXXXX")" && {
      printf '{\n  "kit": "open-factory",\n  "version": "stub",\n  "tools": "",\n  "settings": "none",\n  "files": {\n  },\n  "links": [],\n  "gitignore": "%s",\n  "ignored": [\n' "$gi_stub_state"
      printf '%s\n' "$gi_keep" | awk 'NR>1{printf ",\n"} {printf "    \"%s\"", $0} END{printf "\n  "}'
      printf '],\n  "eslintignore": false,\n  "eslintignored": [],\n  "prettierignore": false,\n  "prettierignored": []\n}\n'
    } > "$mtmp" && chmod 644 "$mtmp" && mv "$mtmp" "$old_manifest" && echo "kept a stub $manifest recording the .gitignore lines above (a reinstall restores them; --uninstall again removes them once the folders are gone)"
  fi
  rmdir "$dst/.open-factory" 2>/dev/null || true
  echo "Uninstalled: removed $removed unmodified kit file(s)."
  [ "$kept_any" = 1 ] && echo "Files you changed were kept; delete them by hand if you no longer want them."
  exit 0
fi

if [ "$tools" = auto ]; then
  tools=""
  for t in claude codex cursor gemini; do
    if command -v "$t" >/dev/null 2>&1 || [ -d "$dst/.$t" ]; then tools="$tools,$t"; fi
  done
  [ -d "$dst/.github" ] && [ -d "$dst/.github/instructions" ] && tools="$tools,copilot"
  tools="${tools#,}"; [ -n "$tools" ] || tools=claude
  echo "auto-detected tools: $tools"
elif [ "$tools" = all ]; then tools=claude,codex,cursor,gemini,copilot; fi
IFS=, read -r -a tool_list <<< "$tools"
for t in "${tool_list[@]}"; do
  case "$t" in claude|codex|cursor|gemini|copilot) ;; *) echo "unknown tool: $t (use claude,codex,cursor,gemini,copilot,all,auto)" >&2; exit 1;; esac
done
has_glob() { local f; for f in "$@"; do [ -e "$f" ] || [ -L "$f" ] && return 0; done; return 1; }   # quoted-dir glob test: a $dst with glob characters is never expanded
refuse() { warn "$1 is a symlink, or sits inside a symlink that points outside the target or under a .git folder, so the installer did not write it"; echo "skipped $1 (symlink, or under .git)"; }
has() { local t; for t in "${tool_list[@]}"; do [ "$t" = "$1" ] && return 0; done; return 1; }

gi_added="$(mktemp)"; el_added="$(mktemp)"; el_state=""; sorted_eignored="$(mktemp)"; pr_added="$(mktemp)"; pr_state=""; sorted_pignored="$(mktemp)"; sorted_ignored="$(mktemp)"; notes_f="$(mktemp)"; new_entries="$(mktemp)"; new_links="$(mktemp)"; sorted_entries="$(mktemp)"; sorted_links="$(mktemp)"
gi_state=""   # created: the installer made .gitignore; appended: it added a line to yours
inst_log="$(mktemp)"; unch=0
trap 'rm -f "$inst_log" "$gi_added" "$el_added" "$sorted_eignored" "$pr_added" "$sorted_pignored" "$sorted_ignored" "$notes_f" "$new_entries" "$new_links" "$sorted_entries" "$sorted_links"' EXIT
category() { # target-relative path -> summary category
  case "$1" in
    */hooks/*) echo hooks;; */skills/*) echo skills;; */agents/*) echo agents;; */rules/*|rules-src/*|*/instructions/*) echo rules;;
    scripts/*) echo scripts;; .github/workflows/*) echo workflow;; *) echo other;;
  esac; }
record() { printf '%s %s\n' "$1" "$2" >> "$new_entries"; }
# Rust-only agents and rules: skipped when the target has no Cargo.toml but another stack is detected (see skip_rust below).
# Hook configs and settings never name these files, so skipping them leaves nothing dangling.
rust_only() { # target-relative path
  case "$1" in
    .claude/agents/rust-specialist.md|.claude/agents/wasm-specialist.md|.codex/agents/rust-specialist.toml|.codex/agents/wasm-specialist.toml) return 0;;
    .cursor/agents/rust-specialist.md|.cursor/agents/wasm-specialist.md|.gemini/agents/rust-specialist.md|.gemini/agents/wasm-specialist.md) return 0;;
    .github/agents/rust-specialist.agent.md|.github/agents/wasm-specialist.agent.md) return 0;;
    .claude/rules/rust.md|.claude/rules/wasm-core.md|rules-src/rust.md|rules-src/wasm-core.md|.cursor/rules/rust.mdc|.cursor/rules/wasm-core.mdc) return 0;;
    .github/instructions/rust.instructions.md|.github/instructions/wasm-core.instructions.md) return 0;;
  esac
  return 1
}
skip_rust=0; skipped_rust=0; other_stacks=""
# Stack detection runs the kit's script with a clean environment and absolute paths only, so a ./jq or ./git planted in the
# target (PATH may hold "." or empty entries) can never run.
stack_bash=""; for b in /bin/bash /usr/bin/bash; do [ -x "$b" ] && { stack_bash="$b"; break; }; done
[ -n "$stack_bash" ] || case "${BASH:-}" in /*) stack_bash="$BASH";; esac
stack_run() { # args for factory-stack.sh; runs in the target
  [ -n "$stack_bash" ] && [ -x /usr/bin/env ] || return 1
  (cd "$dst" && /usr/bin/env -i PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin HOME="${HOME:-/}" LC_ALL=C "$stack_bash" "$src/scripts/factory-stack.sh" --no-root "$@")
}
# any Cargo.toml in directories 0-3 levels deep (a Tauri app keeps src-tauri/Cargo.toml under a package.json root)
has_cargo() { [ -n "$(find "$dst" -maxdepth 4 \( -name node_modules -o -name target -o -name .git \) -prune -o -name Cargo.toml -print 2>/dev/null | head -1)" ]; }
if [ "$with_rust" = 0 ] && [ -f "$src/scripts/factory-stack.sh" ] && ! has_cargo; then
  # same detection as `factory-stack.sh --list` (read-only: it only looks at root files); custom rows come from stack.conf, not detection
  other_stacks="$(stack_run --list --no-rust 2>/dev/null | awk -F'\t' '$1!="" && $1!="custom" && $1!="rust" && $1!="docs"{print $1}' | LC_ALL=C sort -u | tr '\n' ' ')" || other_stacks=""
  [ -n "${other_stacks// /}" ] && skip_rust=1
  # name the real manifest: root files first, in a fixed order, then the first one found up to 3 levels down (shown by relative path)
  pm=""
  for m in pyproject.toml setup.py setup.cfg package.json go.mod pom.xml build.gradle build.gradle.kts; do [ -f "$dst/$m" ] && { pm="$m"; break; }; done
  if [ -z "$pm" ]; then for f in "$dst"/requirements*.txt; do [ -f "$f" ] && { pm="${f##*/}"; break; }; done; fi
  if [ -z "$pm" ]; then
    pm=$(find "$dst" -maxdepth 3 \( -name node_modules -o -name target -o -name .git -o -name .venv \) -prune -o \( -name pyproject.toml -o -name 'requirements*.txt' -o -name setup.py -o -name setup.cfg -o -name package.json -o -name go.mod -o -name pom.xml -o -name 'build.gradle*' \) -print 2>/dev/null | LC_ALL=C sort | head -1)
    pm="${pm#"$dst"/}"
  fi
  if [ -z "${other_stacks// /}" ]; then   # a manifest with no configured tools (a bare pyproject.toml, a package.json without scripts) is still not a Rust repo
    [ -n "$pm" ] && { other_stacks="$pm"; skip_rust=1; }
  elif [ -n "$pm" ] && [ "$(printf '%s' "${other_stacks% }" | wc -w | tr -d ' ')" = 1 ]; then other_stacks="${other_stacks% } ($pm)"; fi
fi
copy() { # kit-relative source path, target-relative path
  local rel="$1" out="$dst/$2" want old have
  if [ "$skip_rust" = 1 ] && rust_only "$2"; then skipped_rust=$((skipped_rust+1)); return; fi
  if ! safe_write "$2" || ! safe_write "$2.factory-new"; then refuse "$2"; return; fi
  want="$(sha256 "$src/$rel")"; old="$(old_hash "$2")"
  if [ -e "$out" ] || [ -L "$out" ]; then
    have=""; [ -f "$out" ] && have="$(sha256 "$out")"
    if [ -n "$have" ] && [ "$have" = "$want" ]; then
      unch=$((unch+1)); if [ "$verbose" = 1 ]; then echo "unchanged $2"; fi; if [ -n "$old" ]; then record "$2" "$want"; fi
    elif [ -n "$have" ] && [ -n "$old" ] && [ "$have" = "$old" ]; then # we installed it and you have not touched it: update
      cp "$src/$rel" "$out"; record "$2" "$want"; echo "updated $2"
    else
      case "$2" in AGENTS.md|CLAUDE.md|GEMINI.md) # instruction files: never leave a .factory-new, link_contract wires them up instead
        echo "kept existing $2"; return;; esac
      cp "$src/$rel" "$out.factory-new"; conflicts+=("$2"); echo "kept existing $2 (kit version: $2.factory-new, merge by hand)"
    fi
  else
    mkdir -p "$(dirname "$out")"; cp "$src/$rel" "$out"; record "$2" "$want"; category "$2" >> "$inst_log"; if [ "$verbose" = 1 ]; then echo "installed $2"; fi
  fi
}
copy_tree() { # kit-relative dir, target-relative prefix ("" for same)
  local dir="$1" prefix="$2" f
  while read -r f; do copy "$dir/$f" "$prefix$f"; done < <(cd "$src/$dir" && find . -type f | sed 's#^\./##')
}

warnings=(); conflicts=()
warn() { warnings+=("$1"); }
note() { printf '%s\n' "$1" >> "$notes_f"; }   # long advice: printed with --verbose, one pointer line otherwise
has_line() { [ -f "$1" ] && awk -v l="$2" '{sub(/\r$/,"")} $0==l{f=1} END{exit !f}' "$1"; }   # exact line, CR-insensitive
append_line() { # file, line: append the line unless the file already has it, never gluing onto the last line; keeps CRLF files CRLF
  local f="$1" line="$2" eol='\n'
  has_line "$f" "$line" && return 0
  [ -f "$f" ] && grep -q "$(printf '\r')" "$f" && eol='\r\n'
  [ -s "$f" ] && [ -n "$(tail -c1 "$f")" ] && printf "%b" "$eol" >> "$f"
  printf "%s%b" "$line" "$eol" >> "$f"
}
# Existing contract files are never overwritten. The kit's contract always lives at .agents/open-factory.md,
# and an existing instruction file gets a pointer to it so the factory still loads.
link_contract() { # target-relative file, style: import|pointer
  local f="$dst/$1"
  [ -e "$f" ] || return 0
  safe_write "$1" || { refuse "$1"; return 0; }
  if [ -L "$f" ]; then # a symlink (e.g. CLAUDE.md -> AGENTS.md): the target is linked by its own call
    local t; t=$(readlink -f "$f" 2>/dev/null) || return 0
    [ -f "$t" ] && grep -qF "open-factory" "$t" && return 0
  fi
  cmp -s "$src/AGENTS.md" "$f" && return 0
  [ "$(cat "$f")" = "@AGENTS.md" ] && return 0
  [ -n "$(old_hash "$1")" ] && return 0   # the kit installed this file and you edited it: it already carries the contract
  copy AGENTS.md .agents/open-factory.md   # the kit contract, only written when an existing file needs a link to it
  if [ "$2" = import ]; then
    has_line "$f" "@.agents/open-factory.md" && return 0
    append_line "$f" "@.agents/open-factory.md"; echo "$1:import" >> "$new_links"
  else
    grep -qF "open-factory:start" "$f" && return 0
    printf '\n<!-- open-factory:start -->\nOpen Factory contract: read .agents/open-factory.md and follow it for all engineering work in this repo.\n<!-- open-factory:end -->\n' >> "$f"
    echo "$1:pointer" >> "$new_links"
  fi
  echo "linked $1 to .agents/open-factory.md"
}
settings_mode=""   # how this run produced the recorded .claude/settings.json: copied (the kit file) or merged (a jq merge of your original)
merge_json() { # base-file kit-file: the kit's .claude/settings.json merged into a base (union of deny rules, append missing hooks)
  jq -s '
      .[0] as $e | .[1] as $k |
      # old kit rules that also denied .env.example; the kit now names the real secret files instead
      ["Read(./.env.*)","Read(**/.env.*)","Edit(./.env.*)","Edit(**/.env.*)","Write(./.env.*)","Write(**/.env.*)"] as $stale |
      $e * {
        permissions: (($e.permissions // {}) * {deny: (((($e.permissions.deny // []) - $stale) + ($k.permissions.deny // [])) | unique)}),
        hooks: (reduce ($k.hooks | keys[]) as $ev (($e.hooks // {});
          # an existing kit entry (same command) gains any matcher tools the kit added since (e.g. Bash)
          ((.[$ev] // []) | map(. as $x |
              ((($k.hooks[$ev] // []) | map(select(.hooks[0].command == $x.hooks[0].command and .matcher != null)) | first) // null) as $kk
              | if $kk != null and $x.matcher != null
                then ($x.matcher | split("|")) as $a | ($kk.matcher | split("|")) as $b | .matcher = (($a + ($b - $a)) | join("|"))
                     # and any hook fields the kit added since (e.g. onFailure), without overriding values you already set
                     | .hooks |= map(if .command == $kk.hooks[0].command then (($kk.hooks[0] | del(.type, .command)) + .) else . end)
                else . end)) as $w
          # append a kit entry unless an entry with the same matcher already runs the same command (a decoy entry with
          # another matcher that merely lists the command does not count)
          | .[$ev] = ($w + [ $k.hooks[$ev][]
            | select(. as $kx | ($w | map(select(.matcher == $kx.matcher) | .hooks[]?.command) | index($kx.hooks[0].command)) == null) ])))
      }' "$1" "$2"
}
merge_settings() { # merge the kit's .claude/settings.json into an existing one
  local ex="$dst/.claude/settings.json" kit="$src/.claude/settings.json" bk="$dst/.claude/settings.json.factory-backup" tmp
  if [ ! -e "$ex" ]; then copy .claude/settings.json .claude/settings.json; [ -n "$(grep -F '.claude/settings.json ' "$new_entries" || true)" ] && settings_mode=copied; return; fi
  if ! safe_write .claude/settings.json || ! safe_write .claude/settings.json.factory-backup || ! safe_write .claude/settings.json.factory-new; then refuse .claude/settings.json; return; fi
  for f in "$ex" "$dst/.claude/settings.local.json"; do
    [ -f "$f" ] && [ "$(jq -r '.disableAllHooks // false' "$f" 2>/dev/null)" = true ] && warn "${f#"$dst"/} sets disableAllHooks: all hooks, including the kit's guards, are OFF until you remove it"
  done
  local old have mode; old="$(old_hash .claude/settings.json)"; have="$(sha256 "$ex")"
  if [ -n "$old" ] && [ "$have" = "$old" ] && [ ! -L "$ex" ]; then # the kit's own file, untouched since install
    mode="$old_settings_mode"; if [ -z "$mode" ]; then if [ -f "$bk" ]; then mode=merged; else mode=copied; fi; fi
    if [ "$mode" = merged ] && [ -f "$bk" ] && [ ! -L "$bk" ]; then
      # we merged it into your original: rebuild from that original so a changed kit takes effect and your rules stay
      tmp="$(mktemp)"
      if merge_json "$bk" "$kit" > "$tmp" 2>/dev/null; then
        if cmp -s "$tmp" "$ex"; then echo "unchanged .claude/settings.json"; else cp "$tmp" "$ex"; echo "updated .claude/settings.json (kit hooks and deny rules re-merged into your original)"; fi
        record .claude/settings.json "$(sha256 "$ex")"; settings_mode=merged
      else
        record .claude/settings.json "$have"; settings_mode=merged; warn ".claude/settings.json.factory-backup is not valid JSON, so .claude/settings.json was not refreshed from the kit."
      fi
      rm -f "$tmp"; return
    fi
    if [ "$mode" = merged ]; then
      # we merged it into your original but the backup is gone: never replace it with the bare kit file. Re-merge in
      # place, keep the old hash (so uninstall keeps the file) and say so.
      tmp="$(mktemp)"
      if merge_json "$ex" "$kit" > "$tmp" 2>/dev/null; then
        if cmp -s "$tmp" "$ex"; then echo "unchanged .claude/settings.json"; else cp "$tmp" "$ex"; echo "updated .claude/settings.json (kit hooks and deny rules re-merged in place)"; fi
      fi
      rm -f "$tmp"
      record .claude/settings.json "$old"; settings_mode=merged
      warn ".claude/settings.json.factory-backup is missing, so the kit's settings were re-merged into your current .claude/settings.json and uninstall will keep that file (nothing to restore)."
      return
    fi
    if cmp -s "$kit" "$ex"; then echo "unchanged .claude/settings.json"; else cp "$kit" "$ex"; echo "updated .claude/settings.json"; fi
    record .claude/settings.json "$(sha256 "$ex")"; settings_mode=copied; return
  fi
  if cmp -s "$kit" "$ex"; then echo "unchanged .claude/settings.json"; return; fi
  tmp="$(mktemp)"
  if merge_json "$ex" "$kit" > "$tmp" 2>/dev/null; then
    if cmp -s "$tmp" "$ex"; then echo "unchanged .claude/settings.json (kit guards already present)"
    else
      # Record the hash only when this run produced the file from an untouched source: the original we just backed up.
      # A file you edited since install is merged but keeps its old hash, so uninstall keeps both it and the backup.
      local fresh=0
      # keep the backup of your original: never replace it with a file that already carries kit hooks
      # and never take one of a file the kit installed itself (a recorded hash): that backup would hold the kit's own hooks
      if [ ! -e "$bk" ] && [ -z "$old" ]; then cp "$ex" "$bk"; fresh=1; fi
      cp "$tmp" "$ex"
      if [ "$fresh" = 1 ]; then record .claude/settings.json "$(sha256 "$ex")"; settings_mode=merged; fi
      echo "merged kit hooks and deny rules into .claude/settings.json (backup: .claude/settings.json.factory-backup)"; fi
  else
    cp "$kit" "$ex.factory-new"
    warn ".claude/settings.json is not valid JSON, so the kit's hooks and .env deny rules are NOT active. Merge .claude/settings.json.factory-new by hand."
  fi
  rm -f "$tmp"
}

if has claude && ! command -v jq >/dev/null; then
  echo "error: jq is required (the Claude Code hooks and the settings merge use it) and was not found on PATH." >&2
  echo "  install it, then re-run:  macOS: brew install jq   Debian/Ubuntu: sudo apt install jq   Windows: winget install jqlang.jq  or  choco install jq" >&2
  echo "  (Git Bash: open a new terminal after installing so PATH is refreshed)" >&2
  exit 1
fi

# One source per thing: Claude Code reads .claude/skills and .claude/rules, so a Claude-only install does not also
# get .agents/skills or rules-src. Other tools read .agents/skills; Codex and Gemini read rules-src.
nonclaude=0; for t in "${tool_list[@]}"; do [ "$t" != claude ] && nonclaude=1; done
copy AGENTS.md AGENTS.md
link_contract AGENTS.md pointer
[ "$nonclaude" = 1 ] && copy_tree .agents ".agents/"
if has codex || has gemini; then copy_tree rules-src "rules-src/"; fi
copy scripts/factory-check.sh scripts/factory-check.sh   # tool-neutral gate for CI and pre-commit
safe_exec() { local f="$dst/$1"; [ -f "$f" ] && [ ! -L "$f" ] && safe_write "$1" && chmod +x "$f"; return 0; }   # chmod only files that really live in the target
safe_exec scripts/factory-check.sh
copy scripts/pr-guard-paths.sh scripts/pr-guard-paths.sh   # land-pr / address-review protected-path gate
safe_exec scripts/pr-guard-paths.sh
copy scripts/factory-memory.py scripts/factory-memory.py   # lessons store CLI (the learn skill and understand-plan call it)
for s in factory-insights factory-skills factory-trace-eval factory-verify; do copy "scripts/$s.py" "scripts/$s.py"; done   # optional maintenance tools: mine run records, lint skills, behavioral trace checks, plan checks and receipts
copy scripts/factory-ui-capture.mjs scripts/factory-ui-capture.mjs   # headless-browser screenshots for the ui-review skill
for s in risk-tier audit-report audit-seal audit-export factory-scan reviewer-trust factory-stack factory-allowlist factory-docs factory-lanes factory-run factory-demo factory-sandbox factory-outcomes safe-merge; do   # risk tiers (land-pr, audit-deliver); opt-in audit report and reviewer trust ledger
  copy "scripts/$s.sh" "scripts/$s.sh"; safe_exec "scripts/$s.sh"
done

if [ "$skip_rust" = 1 ]; then
  # scaffold .factory/stack.conf once, only if the stack script offers --init and you have none
  if [ ! -e "$dst/.factory/stack.conf" ] && [ ! -L "$dst/.factory/stack.conf" ] && safe_write .factory/stack.conf && grep -q -- '--init' "$src/scripts/factory-stack.sh"; then
    if stack_run --init >/dev/null 2>&1; then echo "scaffolded .factory/stack.conf (edit it to set your checks)"; fi
  fi
fi

if has claude; then
  copy CLAUDE.md CLAUDE.md
  link_contract CLAUDE.md import
  merge_settings
  for d in agents skills hooks rules; do copy_tree ".claude/$d" ".claude/$d/"; done
  for h in "$dst"/.claude/hooks/*.sh; do safe_exec ".claude/hooks/${h##*/}"; done
fi
if ! plain_write .gitignore; then refuse .gitignore
else
  gi_existed=0; [ -e "$dst/.gitignore" ] && gi_existed=1
  # an earlier install (or the stub an uninstall left) already recorded whether the kit made this file: that evidence wins
  case "$old_gitignore" in created) gi_state=created;; appended|true) gi_state=appended;; esac
  gi_nonl=""; [ "$old_gi_nonl" != true ] || gi_nonl=true
  if [ -s "$dst/.gitignore" ] && [ -f "$dst/.gitignore" ] && [ -n "$(tail -c1 "$dst/.gitignore")" ] && [ "$gi_state" != created ]; then gi_nonl=true; fi
  touch "$dst/.gitignore" || warn ".gitignore could not be written"
  claude_ign=(); has claude && claude_ign=(.claude/settings.local.json)
  # build artifacts of the detected stack, appended only when missing (a Python or Node project should not commit them);
  # a quoted array, so a pattern like *.egg-info/ is never expanded against the current directory
  stack_ign=()
  if [ -f "$dst/package.json" ]; then stack_ign+=(node_modules/); fi
  if [ -f "$dst/pyproject.toml" ] || [ -f "$dst/setup.py" ] || [ -f "$dst/setup.cfg" ] || has_glob "$dst"/requirements*.txt; then
    stack_ign+=('*.egg-info/' .venv/)
    for d in build dist; do   # anchored to the root; skipped when the folder holds tracked files (it is not build output then) or the user already ignores it
      if [ -n "$(git -c core.fsmonitor=false -C "$dst" ls-files -- "$d" 2>/dev/null | head -1)" ]; then note "not ignoring /$d/ in .gitignore: git tracks files under $d/"
      elif has_line "$dst/.gitignore" "$d/" || has_line "$dst/.gitignore" "/$d/"; then :
      else stack_ign+=("/$d/"); fi
    done
  fi
  if has_cargo; then   # Rust build output: only for a Cargo.toml at the root (an unanchored target/ could hide source folders named target)
    if [ ! -f "$dst/Cargo.toml" ]; then note "Cargo.toml is not at the repo root, so target/ was not added to .gitignore; add /<crate dir>/target/ for your crates"
    elif [ -n "$(git -c core.fsmonitor=false -C "$dst" ls-files -- target 2>/dev/null | head -1)" ]; then note "not ignoring target/ in .gitignore: git tracks files under target/"
    elif has_line "$dst/.gitignore" "target/" || has_line "$dst/.gitignore" "/target/" || has_line "$dst/.gitignore" "/target" || has_line "$dst/.gitignore" "target"; then :
    else stack_ign+=(/target/); fi
  fi
  # audit log, trust ledger, run records, receipts and Python bytecode (the kit's .py scripts, Python stack checks) are local data, never committed
  for g in ${claude_ign[@]+"${claude_ign[@]}"} .open-factory/audit/ .open-factory/trust/ .open-factory/scan/ .factory/lanes/ .factory/runs/ .factory/receipts/ __pycache__/ '*.pyc' .gradle/ .env '.env.*' '!.env.example' ${stack_ign[@]+"${stack_ign[@]}"}; do
    case "$g" in *$'\n'*|*$'\r'*) continue;; esac
    if ! has_line "$dst/.gitignore" "$g"; then
      if append_line "$dst/.gitignore" "$g"; then
        echo "$g" >> "$gi_added"   # only lines the installer itself adds are recorded, and removed on uninstall
        [ -n "$gi_state" ] || { if [ "$gi_existed" = 1 ]; then gi_state=appended; else gi_state=created; fi; }
      else warn ".gitignore: could not add $g"; fi
    fi
  done
  if [ -s "$gi_added" ]; then note "added to .gitignore: $(paste -sd' ' "$gi_added")"; fi
  # the kit's ignore lines do nothing for files git already tracks: suggest untracking them (no action taken)
  if git -C "$dst" rev-parse --git-dir >/dev/null 2>&1; then
    tracked_ign=()   # fixed pathspecs only: names of files in the repo are never printed (the line is meant to be pasted)
    for pat in node_modules .venv .gradle .factory/lanes .factory/runs .open-factory/audit; do
      case "$pat" in node_modules) [ -f "$dst/package.json" ] || continue;; .venv) has_line "$dst/.gitignore" ".venv/" || continue;; esac
      [ -n "$(git -c core.fsmonitor=false -C "$dst" ls-files -- ":(glob)**/$pat/**" 2>/dev/null | head -1)" ] && tracked_ign+=("':(glob)**/$pat'")
    done
    if [ -f "$dst/Cargo.toml" ] && { has_line "$dst/.gitignore" "/target/" || has_line "$dst/.gitignore" "target/" || has_line "$dst/.gitignore" "/target" || has_line "$dst/.gitignore" "target"; } \
      && [ -n "$(git -c core.fsmonitor=false -C "$dst" ls-files -- target 2>/dev/null | head -1)" ]; then tracked_ign+=("'target'"); fi
    [ -n "$(git -c core.fsmonitor=false -C "$dst" ls-files -- ':(glob)**/*.pyc' ':(glob)**/__pycache__/**' 2>/dev/null | head -1)" ] && tracked_ign+=("':(glob)**/__pycache__'" "':(glob)**/*.pyc'")
    if [ ${#tracked_ign[@]} -gt 0 ]; then
      note "git already tracks files the kit ignores (.gitignore does not apply to tracked files); to untrack them: git rm -r --cached --ignore-unmatch -- ${tracked_ign[*]}"
    fi
  fi
fi
# Lint isolation: the kit's scripts/*.mjs and tool folders are not the project's code and may not satisfy a strict eslint
# config (old ecmaVersion), which would turn a green `npm run lint` red. Legacy eslintrc gets .eslintignore lines
# (appended idempotently, never clobbered); flat config and other linters get a note.
lint_note=""
has_flat=0; has_glob "$dst"/eslint.config.* && has_flat=1
has_legacy=0; has_glob "$dst"/.eslintrc* && has_legacy=1
[ -e "$dst/.eslintignore" ] && has_legacy=1
if [ -f "$dst/package.json" ] && { grep -q '"eslint' "$dst/package.json" 2>/dev/null || grep -Eq '"lint"[[:space:]]*:[[:space:]]*"[^"]*eslint' "$dst/package.json" 2>/dev/null; }; then has_legacy=1; fi
if [ "$has_flat" = 1 ]; then
  lint_note="eslint flat config detected: add ignores for scripts/factory-*, .claude/, .agents/, .open-factory/, .factory/lanes/, .factory/runs/ (ignores: [...] in eslint.config.*) so 'npm run lint' does not lint the kit."
elif [ "$has_legacy" = 1 ]; then
  if plain_write .eslintignore; then
    el_existed=0; [ -e "$dst/.eslintignore" ] && el_existed=1
    for g in 'scripts/factory-*' .claude/ .agents/ .open-factory/ .factory/lanes/ .factory/runs/; do
      has_line "$dst/.eslintignore" "$g" && continue
      if append_line "$dst/.eslintignore" "$g"; then
        echo "$g" >> "$el_added"; [ -n "$el_state" ] || { if [ "$el_existed" = 1 ]; then el_state=appended; else el_state=created; fi; }
      else warn ".eslintignore: could not add $g"; fi
    done
    [ -s "$el_added" ] && lint_note="added to .eslintignore so 'npm run lint' skips the kit: $(paste -sd' ' "$el_added") (a flat eslint config needs ignores: [...] instead)."
  else refuse .eslintignore; fi
fi
[ -n "$lint_note" ] && note "$lint_note"
# Other tracked-file linters (eclint, prettier, lint-staged, pre-commit) also walk the kit's files (hooks, skills, scripts):
# list the kit paths to exclude, with a per-tool hint. .prettierignore is appended idempotently (and undone by --uninstall)
# when it exists or prettier is a dependency; nothing here fails the install.
pkg_has() { [ -f "$dst/package.json" ] && grep -q "$1" "$dst/package.json" 2>/dev/null; }
lint_tools=""
{ [ -e "$dst/.ecrc" ] || pkg_has '"eclint"' || pkg_has 'editorconfig-checker'; } && lint_tools="$lint_tools eclint/editorconfig"
has_prettier=0; { has_glob "$dst"/.prettierrc* "$dst"/prettier.config.* || [ -e "$dst/.prettierignore" ] || pkg_has '"prettier'; } && has_prettier=1
[ "$has_prettier" = 1 ] && lint_tools="$lint_tools prettier"
{ has_glob "$dst"/.lintstagedrc* "$dst"/lint-staged.config.* || pkg_has '"lint-staged"'; } && lint_tools="$lint_tools lint-staged"
[ -e "$dst/.pre-commit-config.yaml" ] && lint_tools="$lint_tools pre-commit"
if [ "$has_prettier" = 1 ]; then
  if plain_write .prettierignore; then
    pr_existed=0; [ -e "$dst/.prettierignore" ] && pr_existed=1
    case "$old_prettierignore" in created|appended) pr_state="$old_prettierignore";; esac
    for g in 'scripts/factory-*' .claude/ .agents/ .open-factory/ .factory/; do
      has_line "$dst/.prettierignore" "$g" && continue
      if append_line "$dst/.prettierignore" "$g"; then
        echo "$g" >> "$pr_added"; [ -n "$pr_state" ] || { if [ "$pr_existed" = 1 ]; then pr_state=appended; else pr_state=created; fi; }
      else warn ".prettierignore: could not add $g"; fi
    done
    [ -s "$pr_added" ] && note "added the kit's files under these paths to .prettierignore: $(paste -sd' ' "$pr_added")"
  else refuse .prettierignore; fi
fi
kit_excl='.claude/ .agents/ .open-factory/ .factory/ scripts/factory-*'
if [ -n "$lint_tools" ]; then
  note "found$(echo $lint_tools | sed 's/ /, /g; s/^/ /'): these may check every tracked file, and the kit's files (hooks, skills, scripts) are not your code, so exclude: $kit_excl"
  note "  hints: eclint: add '!.claude/**' style patterns to your eclint glob (or an .eclintignore if your wrapper reads one); editorconfig-checker: add the paths to \"Exclude\" in .ecrc; prettier: .prettierignore (done above); lint-staged: narrow the globs in its config; pre-commit: add them to 'exclude:' in .pre-commit-config.yaml. The install does not fail either way."
fi
# License-header checks (Apache RAT) fail on the kit's markdown, json and shell files: show the exact exclude block. pom.xml is never edited.
if [ -f "$dst/pom.xml" ] && grep -Eq 'apache-rat-plugin|org\.apache\.rat' "$dst/pom.xml" 2>/dev/null; then
  note "Apache RAT found in pom.xml: its license check will flag the kit's files (AGENTS.md, CLAUDE.md, .claude/, scripts/factory-*, ...). The installer does not edit your pom.xml; add inside the apache-rat-plugin <configuration>:"
  note "      <excludes><exclude>.claude/**</exclude><exclude>.agents/**</exclude><exclude>.open-factory/**</exclude><exclude>.factory/**</exclude><exclude>scripts/factory-*</exclude><exclude>scripts/pr-guard-paths.sh</exclude><exclude>scripts/risk-tier.sh</exclude><exclude>scripts/audit-*.sh</exclude><exclude>scripts/safe-merge.sh</exclude><exclude>AGENTS.md</exclude><exclude>CLAUDE.md</exclude><exclude>GEMINI.md</exclude></excludes>"
  note "      (merge with your existing <excludes>; do not use -Drat.skip=true, it turns the check off for your own files too). The factory gate runs 'mvn -q verify' from .factory/stack.conf; once the excludes are committed it needs no override."
fi
if [ -f "$dst/.flake8" ] || { [ -f "$dst/setup.cfg" ] && grep -q '^\[flake8\]' "$dst/setup.cfg" 2>/dev/null; } || { [ -f "$dst/tox.ini" ] && grep -q '^\[flake8\]' "$dst/tox.ini" 2>/dev/null; }; then
  note "flake8 config found: add to its [flake8] section:  extend-exclude = .claude,.agents,.open-factory,.factory,scripts/factory-memory.py,scripts/factory-insights.py,scripts/factory-skills.py,scripts/factory-trace-eval.py,scripts/factory-verify.py"
fi
if [ -f "$dst/ruff.toml" ] || [ -f "$dst/.ruff.toml" ] || { [ -f "$dst/pyproject.toml" ] && grep -q '^\[tool\.ruff' "$dst/pyproject.toml" 2>/dev/null; }; then
  note "ruff config found: add to [tool.ruff] (pyproject.toml) or the top of ruff.toml:  extend-exclude = [\".claude\", \".agents\", \".open-factory\", \".factory\", \"scripts/factory-memory.py\", \"scripts/factory-insights.py\", \"scripts/factory-skills.py\", \"scripts/factory-trace-eval.py\", \"scripts/factory-verify.py\"]"
fi
if [ -f "$dst/package.json" ]; then note "lane worktrees live in .factory/lanes/ while lanes exist: add '.factory/**' to the exclude of vitest/jest (exclude: ['.factory/**']) and to tsconfig \"exclude\", or they run and compile the lane copies."; fi
if [ -f "$dst/pyproject.toml" ] && [ ! -d "$dst/.venv" ] && [ ! -d "$dst/venv" ] && ! grep -qs '^python-venv=' "$dst/.factory/stack.conf" && [ "${OPEN_FACTORY_VENV:-}" != 1 ]; then note "Python checks run the tools on PATH; to run them from a project virtualenv instead, set python-venv=1 in .factory/stack.conf or OPEN_FACTORY_VENV=1 (docs/stacks.md in the kit)."; fi
if [ -f "$dst/.golangci.yml" ]; then note "golangci-lint config found: exclude scripts/factory-*, .claude/, .agents/, .open-factory/ and .factory/lanes/ (run.skip-dirs / issues.exclude-dirs) so the kit does not fail your lint."; fi
has codex   && copy_tree dist/codex/.codex ".codex/"
has cursor  && copy_tree dist/cursor/.cursor ".cursor/"
has gemini  && { copy dist/gemini/GEMINI.md GEMINI.md; link_contract GEMINI.md import; copy_tree dist/gemini/.gemini ".gemini/"; }
has copilot && copy_tree dist/copilot/.github ".github/"

# Hook guards for the other tools: the shared wrapper (.agents/hooks/factory-guard.sh, installed above with
# .agents) runs the same guard scripts as Claude Code, so copy them beside it, plus each tool's hook config.
hook_tools=""
for t in codex cursor gemini copilot; do
  if has "$t"; then hook_tools="$hook_tools $t"; copy_tree "adapters/hooks/$t" ""; fi
done
if [ -n "$hook_tools" ]; then
  for h in secret-guard rust-panic-check fmt-check stack-check audit-log; do copy ".claude/hooks/$h.sh" ".agents/hooks/$h.sh"; done
  for h in "$dst"/.agents/hooks/*.sh; do safe_exec ".agents/hooks/${h##*/}"; done
  command -v jq >/dev/null || warn "jq is required by the hook guards; install it (without it the secret guard blocks file access, and on Copilot every tool call)."
fi
if [ -n "$hook_tools" ]; then
  for t in $hook_tools; do
    case "$t" in codex) c=.codex/hooks.json;; cursor) c=.cursor/hooks.json;; gemini) c=.gemini/settings.json;; copilot) c=.github/hooks/open-factory.json;; esac
    [ -e "$dst/$c.factory-new" ] && warn "$t hook guards are NOT active: your $c already exists; merge $c.factory-new into it."
  done
fi
if [ "$workflow" = 1 ]; then
  has claude || warn "--workflow runs Claude Code in CI, but you did not install the claude tool: add --tool claude (CLAUDE.md, skills and hook guards) for it to work as designed."
  copy .github/workflows/factory.yml .github/workflows/factory.yml
  copy scripts/factory-publish.sh scripts/factory-publish.sh
  safe_exec scripts/factory-publish.sh
  warn "issue-to-PR workflow installed but NOT active until you: add the ANTHROPIC_API_KEY secret, create a 'factory' label, enable Settings > Actions > General > 'Allow GitHub Actions to create and approve pull requests', and commit scripts/factory-stack.sh and scripts/factory-allowlist.sh (and .factory/stack.conf if you use one) to the default branch: the agent's allowed verification commands are generated from that copy's detected stack, so you do not edit --allowedTools. See docs/issue-to-pr.md in the kit."
fi

# Manifest: what this installer wrote (kit version, tools, content hashes), merged with what earlier runs recorded.
kit_version="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$src/.claude-plugin/plugin.json" 2>/dev/null | head -1)"
old_tools="$( { [ -f "$old_manifest" ] && tr -d '\r' < "$old_manifest" | sed -n 's/^  "tools": "\(.*\)",$/\1/p'; } || true)"
all_tools=""; for t in claude codex cursor gemini copilot; do
  if has "$t" || case ",$old_tools," in *",$t,"*) true;; *) false;; esac; then all_tools="$all_tools,$t"; fi
done; all_tools="${all_tools#,}"
{ cat "$new_entries"; manifest_files; } | LC_ALL=C sort -k1,1 -s | awk '!seen[$1]++' > "$sorted_entries"
{ cat "$new_links"; manifest_links; } | LC_ALL=C sort -u > "$sorted_links"
# recorded ignore lines: what this run added plus what earlier runs recorded (a pre-per-line manifest that says "created" owns all five)
{ cat "$gi_added"; manifest_ignored; } | LC_ALL=C sort -u > "$sorted_ignored"
{ cat "$el_added"; manifest_eslintignored; } | LC_ALL=C sort -u > "$sorted_eignored"
{ cat "$pr_added"; manifest_prettierignored; } | LC_ALL=C sort -u > "$sorted_pignored"
if [ -z "$pr_state" ]; then case "$old_prettierignore" in created|appended) pr_state="$old_prettierignore";; esac; fi
if [ -z "$el_state" ]; then case "$old_eslintignore" in created|appended) el_state="$old_eslintignore";; esac; fi
if [ -z "$gi_state" ]; then case "$old_gitignore" in created) gi_state=created;; appended|true) gi_state=appended;; esac; fi
if safe_write "$manifest"; then
  mkdir -p "$dst/.open-factory"
  mtmp="$(mktemp "$dst/.open-factory/manifest.XXXXXX")"
  {
    printf '{\n  "kit": "open-factory",\n  "version": "%s",\n  "tools": "%s",\n  "settings": "%s",\n  "files": {\n' "$kit_version" "$all_tools" "${settings_mode:-${old_settings_mode:-none}}"
    awk 'NR>1{printf ",\n"} {printf "    \"%s\": \"%s\"", $1, $2} END{if(NR)printf "\n"}' "$sorted_entries"
    printf '  },\n  "links": ['
    if [ -s "$sorted_links" ]; then printf '\n'; awk 'NR>1{printf ",\n"} {printf "    \"%s\"", $0} END{printf "\n  "}' "$sorted_links"; fi
    printf '],\n'
    [ "${gi_nonl:-}" != true ] || printf '  "gitignore_nonl": true,\n'
    printf '  "gitignore": %s,\n  "ignored": [' "$([ -n "$gi_state" ] && echo "\"$gi_state\"" || echo false)"
    if [ -s "$sorted_ignored" ]; then printf '\n'; awk 'NR>1{printf ",\n"} {printf "    \"%s\"", $0} END{printf "\n  "}' "$sorted_ignored"; fi
    printf '],\n  "eslintignore": %s,\n  "eslintignored": [' "$([ -n "$el_state" ] && echo "\"$el_state\"" || echo false)"
    if [ -s "$sorted_eignored" ]; then printf '\n'; awk 'NR>1{printf ",\n"} {printf "    \"%s\"", $0} END{printf "\n  "}' "$sorted_eignored"; fi
    printf '],\n  "prettierignore": %s,\n  "prettierignored": [' "$([ -n "$pr_state" ] && echo "\"$pr_state\"" || echo false)"
    if [ -s "$sorted_pignored" ]; then printf '\n'; awk 'NR>1{printf ",\n"} {printf "    \"%s\"", $0} END{printf "\n  "}' "$sorted_pignored"; fi
    printf ']\n}\n'
  } > "$mtmp" && chmod 644 "$mtmp" && mv "$mtmp" "$dst/$manifest"
fi

for f in "${conflicts[@]:-}"; do
  case "$f" in
    .agents/open-factory.md) warn "your $f differs from the kit's contract, so the kit's contract is not what is loaded; review $f.factory-new";;
    .agents/hooks/*) warn "your $f differs from the kit's, so the kit's hook wrapper or guard is not what runs; review $f.factory-new";;
    .claude/hooks/*) warn "your $f differs from the kit's, so the kit's guard is not what runs; review $f.factory-new";;
    AGENTS.md|CLAUDE.md|GEMINI.md) ;; # handled by link_contract
  esac
done
if [ ${#warnings[@]} -gt 0 ]; then
  echo "" >&2; echo "WARNING: the install is incomplete:" >&2
  for w in "${warnings[@]}"; do echo "  - $w" >&2; done
fi
# ---- summary: short facts first, notes behind --verbose, the NEXT STEP box last ----
[ "$skipped_rust" -gt 0 ] && echo "Stack: ${other_stacks% }, no Cargo.toml within 3 levels: skipped $skipped_rust Rust-only agent/rule file(s) (rust-specialist, wasm-specialist, rust and wasm-core rules); --with-rust installs them."
n_inst=$(wc -l < "$inst_log" | tr -d ' ')
if [ "$n_inst" -gt 0 ] || [ "$unch" -gt 0 ]; then
  cats="$(LC_ALL=C sort "$inst_log" | uniq -c | awk '{printf "%s%s %s", (NR>1?", ":""), $2, $1}')"
  echo "installed $n_inst files${cats:+: $cats}${unch:+; $unch unchanged}$([ "$verbose" = 1 ] || echo ' (--verbose lists every file)')" | sed 's/; 0 unchanged//'
fi
echo "Done ($tools). Hook guards for:$(has claude && echo -n " claude")${hook_tools:- (no other tools)}. Also installed scripts/safe-merge.sh (guarded PR merge)."
if has claude; then echo "Secret guard: agent tool calls only; nothing blocks a human 'git add -f .env && git commit'."
else echo "NOTE: the secret guard covers agent tool calls only (with $tools via .agents/hooks, runtime UNVERIFIED; see adapters/README.md). Nothing blocks a human 'git add -f .env && git commit'."; fi
if git -C "$dst" rev-parse --git-dir >/dev/null 2>&1; then
  gi_edited=0; if [ -s "$gi_added" ] || [ -n "$(manifest_ignored)" ]; then gi_edited=1; fi
  el_edited=0; if [ -s "$el_added" ] || [ -n "$(manifest_eslintignored)" ]; then el_edited=1; fi
  pr_edited=0; if [ -s "$pr_added" ] || [ -n "$(manifest_prettierignored)" ]; then pr_edited=1; fi
  note "Audit log is opt-in (OPEN_FACTORY_AUDIT=1, see docs/audit-log.md in the kit). The secret guard is a regex guardrail, not a security boundary or sandbox."
  note "Secret guard: agent tool calls are guarded (Claude Code natively; other tools via .agents/hooks, runtime UNVERIFIED, see adapters/README.md). Nothing blocks a human 'git add -f .env && git commit'; --install-hook runs panic/fmt/stack checks only, not a secret check."
  if [ "$pr_edited" = 1 ]; then note ".prettierignore was edited (the kit's files under .claude/, .agents/, .open-factory/, .factory/ and scripts/factory-* were added; other kit folders for your tools are not covered)."; fi
  if [ "$el_edited" = 1 ]; then note ".eslintignore was edited (kit paths added so 'npm run lint' skips them)."; fi
  if [ "$gi_edited" = 1 ]; then note ".gitignore was edited; also stage your own lockfiles (package-lock.json etc.) if the install created or changed them."; fi
fi
nnotes=$(wc -l < "$notes_f" | tr -d ' ')
if [ "$nnotes" -gt 0 ]; then
  if [ "$verbose" = 1 ]; then echo ""; echo "Notes:"; sed 's/^/  /' "$notes_f"
  else echo "$nnotes line(s) of notes (.gitignore edits, linter and test-runner excludes, guard details) are hidden: re-run with --verbose to read them (safe to repeat)."; fi
fi
if git -C "$dst" rev-parse --git-dir >/dev/null 2>&1; then
  # pathspecs derived from the manifest (files and link entries; each validated, since an old manifest is untrusted): top-level kit folders,
  # the workflow file by itself, top-level files; scripts/ is named as a folder, so the commit may also pick up scripts of your own
  # (check `git status` first). .factory/ is limited to stack.conf; *.factory-new and *.factory-backup are excluded.
  set -f
  { manifest_files | cut -d' ' -f1; manifest_links | sed 's/:[a-z]*$//'; } > "$inst_log.paths" 2>/dev/null || true
  while IFS= read -r p; do
    [ -n "$p" ] && valid_rel "$p" || continue
    case "$p" in .github/workflows/*) top="$p";; .github/*/*) top="$(printf '%s' "$p" | cut -d/ -f1-2)";; */*) top="${p%%/*}";; *) top="$p";; esac
    printf '%s\n' "$top"
  done < "$inst_log.paths" > "$inst_log.top"
  { cat "$inst_log.top"; echo .open-factory; [ "$gi_edited" = 1 ] && echo .gitignore; [ "$el_edited" = 1 ] && echo .eslintignore; [ "$pr_edited" = 1 ] && echo .prettierignore; [ -e "$dst/.factory/stack.conf" ] && echo .factory/stack.conf; true; } | grep . | LC_ALL=C sort -u > "$inst_log.top2" || true
  # Which kit paths does your .gitignore hide (for example a '.*' rule)? A plain `git add` refuses them. Only EXACT kit files that are
  # ignored get `git add -f`, never whole folders: a folder could also hold an ignored secret (.gemini/.env, .cursor/mcp.json).
  { cat "$inst_log.top2"
    grep -E '^[^ ]+$' "$inst_log.paths" | while IFS= read -r vp; do valid_rel "$vp" && printf '%s\n' "$vp"; done
    echo .open-factory/manifest.json; echo .open-factory/risk-tiers.conf
  } | LC_ALL=C sort -u | while IFS= read -r p; do
    if [ -e "$dst/$p" ] || [ -L "$dst/$p" ]; then printf '%s\n' "$p"; fi
  done > "$inst_log.chk"
  git --no-pager -c core.fsmonitor=false -C "$dst" check-ignore --no-index --stdin < "$inst_log.chk" > "$inst_log.ign" 2>/dev/null || true
  force_list=""; plain_list=""
  while IFS= read -r p; do   # exact files (not directories) that are ignored
    [ -d "$dst/$p" ] && [ ! -L "$dst/$p" ] && continue
    if grep -qxF -- "$p" "$inst_log.ign" 2>/dev/null; then force_list="$force_list $(printf '%q' "$p")"; fi
  done < "$inst_log.chk"
  while IFS= read -r p; do   # top-level entries that are not ignored themselves
    if [ -e "$dst/$p" ] || [ -L "$dst/$p" ]; then
      if ! grep -qxF -- "$p" "$inst_log.ign" 2>/dev/null; then plain_list="$plain_list $(printf '%q' "$p")"; fi
    fi
  done < "$inst_log.top2"
  rm -f "$inst_log.paths" "$inst_log.top" "$inst_log.top2" "$inst_log.chk" "$inst_log.ign"
  set +f
  excl="$(printf '%q' ':(exclude)*.factory-new') $(printf '%q' ':(exclude)*.factory-backup') $(printf '%q' ':(exclude,glob)**/.env') $(printf '%q' ':(exclude,glob)**/.env.*') $(printf '%q' ':(exclude).claude/settings.local.json') $(printf '%q' ':(exclude).open-factory/audit') $(printf '%q' ':(exclude).open-factory/trust') $(printf '%q' ':(exclude).open-factory/scan') $(printf '%q' ':(exclude).open-factory/audit.enabled')"
  # the plain `git add` names no hidden path, so it only needs the generic excludes: an exclude pathspec that points INTO an ignored folder
  # (.claude/settings.local.json under a `.*` rule) makes git refuse the whole command ("paths are ignored")
  excl_plain="$(printf '%q' ':(exclude)*.factory-new') $(printf '%q' ':(exclude)*.factory-backup') $(printf '%q' ':(exclude,glob)**/.env') $(printf '%q' ':(exclude,glob)**/.env.*')"
  if [ -n "$force_list" ]; then echo "WARNING: your .gitignore hides kit files, so a plain 'git add' skips or refuses them; the commands below use 'git add -f' for those exact files only (never whole folders)."; fi
  echo ""
  echo "+----------------------------------------------------------------------+"
  echo "| NEXT STEP: commit the kit on your DEFAULT branch (then push)         |"
  echo "+----------------------------------------------------------------------+"
  if [ -z "$force_list" ]; then
    echo "  cd $(printf '%q' "$dst") && git add --$plain_list $excl && git commit -m 'Add Open Factory'"
  else
    echo "  cd $(printf '%q' "$dst")"
    echo "  git add -f --$force_list $excl"
    if [ -n "$plain_list" ]; then echo "  git add --$plain_list $excl_plain"; fi
    echo "  git commit -m 'Add Open Factory'"
    echo "  git show --stat --format=%s HEAD   # check AGENTS.md and the kit folders are in the commit"
  fi
  if [ "$do_commit" = 1 ]; then
    echo ""; echo "--commit: staging the kit's exact files (never whole folders)."
    # exact paths only: manifest files and links, the manifest itself, and ignore files the installer edited (and the user had not touched)
    exact_f=$(mktemp "${TMPDIR:-/tmp}/factory-commit.XXXXXX") || { echo "--commit: mktemp failed; the kit is installed, nothing was staged." >&2; exit 1; }
    set -f
    { manifest_files | cut -d' ' -f1; manifest_links | sed 's/:[a-z]*$//'
      echo .open-factory/manifest.json; echo .open-factory/risk-tiers.conf; echo .factory/stack.conf
      for _f in .gitignore:$gi_edited .eslintignore:$el_edited .prettierignore:$pr_edited; do
        if [ "${_f#*:}" = 1 ]; then case " $pre_dirty " in *" ${_f%%:*} "*) echo "--commit: ${_f%%:*} had your own uncommitted changes, so it is not staged; stage it yourself." >&2;; *) echo "${_f%%:*}";; esac; fi
      done
    } 2>/dev/null | while IFS= read -r p; do
      [ -n "$p" ] && { valid_rel "$p" || case "$p" in .open-factory/manifest.json|.open-factory/risk-tiers.conf|.factory/stack.conf|.gitignore|.eslintignore|.prettierignore) true;; *) false;; esac; } || continue
      case "$p" in *.factory-new|*.factory-backup|.open-factory/audit.enabled|.open-factory/audit/*|.open-factory/trust/*|.open-factory/scan/*|.claude/settings.local.json|.env|.env.*|*/.env|*/.env.*) continue;; esac
      if [ -e "$dst/$p" ] || [ -L "$dst/$p" ]; then [ -d "$dst/$p" ] && [ ! -L "$dst/$p" ] || printf '%s\n' "$p"; fi
    done | LC_ALL=C sort -u > "$exact_f"
    set +f
    gitq() { git --no-pager --literal-pathspecs -c core.quotepath=off -c core.fsmonitor=false -C "$dst" "$@"; }
    git --no-pager -c core.fsmonitor=false -C "$dst" check-ignore --no-index --stdin < "$exact_f" > "$exact_f.ign" 2>/dev/null || true
    commit_rc=0; stage_msg=""
    while IFS= read -r p; do
      if grep -qxF -- "$p" "$exact_f.ign" 2>/dev/null; then gitq add -f -- "$p" || { commit_rc=1; break; }
      else gitq add -- "$p" || { commit_rc=1; break; }; fi
    done < "$exact_f"
    if [ "$commit_rc" = 0 ]; then
      # nothing may be staged beyond the expected list
      gitq diff --cached --name-only --no-renames | LC_ALL=C sort -u > "$exact_f.cached"
      extra=$(LC_ALL=C comm -13 "$exact_f" "$exact_f.cached")
      if [ -n "$extra" ]; then
        gitq reset -q >/dev/null 2>&1
        echo "--commit ABORTED: unexpected paths were staged, so the index was reset and nothing was committed:" >&2; printf '%s\n' "$extra" | sed 's/^/  /' >&2
        rm -f "$exact_f" "$exact_f.ign" "$exact_f.cached"; exit 1
      fi
      if [ ! -s "$exact_f.cached" ]; then echo "--commit: the kit is already committed; nothing new to commit."; commit_rc=2
      else gitq commit -q -m 'Add Open Factory kit' || commit_rc=1; fi
    fi
    rm -f "$exact_f" "$exact_f.ign" "$exact_f.cached"
    if [ "$commit_rc" = 0 ]; then echo "Committed:"; gitq show --stat --format='%h %s' HEAD | sed 's/^/  /'
    elif [ "$commit_rc" = 1 ]; then
      gitq reset -q >/dev/null 2>&1
      echo "--commit FAILED (is user.name/user.email set, or did a commit hook or the secret guard refuse?). The kit is installed; the kit files were staged and have now been unstaged again (git reset). Run the commands above by hand." >&2; exit 1; fi
  fi
  echo "  Why default branch: lanes, the headless runner and CI read scripts/factory-allowlist.sh from there."
  if [ -e "$dst/.factory/stack.conf" ]; then echo "  Land .factory/stack.conf on the default branch too, BEFORE starting lanes: it is a guard path, so later edits to it make a branch T3 (human review). First 5 minutes: docs/first-run.md in the kit."; fi
else
  echo "Next: start your tool in $dst and describe an outcome."
fi
