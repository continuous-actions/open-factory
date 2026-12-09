# Agent audit log

Layer 4 of the security defaults: see what agents did. `.claude/hooks/audit-log.sh` appends one JSON line per tool call; `scripts/audit-report.sh` verifies the log and flags unusual behaviour. Needs bash and jq (coreutils; flock optional).

**Opt-in.** The hook is wired in the shipped `settings.json` but does nothing (one cheap exit) until you turn it on: set `OPEN_FACTORY_AUDIT=1` (for example in `.claude/settings.local.json` under `env`) or create the file `.open-factory/audit.enabled`. Without that nothing is logged. The report's egress allowlist only **flags after the fact and blocks nothing**; the sandbox allowlist in `docs/unattended.md` is what blocks.

## Unsealed logs are not tamper-evident

**Without seals, the hash chain only catches edits in the middle.** Deleting the first lines, truncating the tail, deleting the newest file or editing the last line all still verify, because the chain is unkeyed and has nothing to anchor the ends. `audit-report.sh --verify` prints `WARNING unsealed` on stderr in that case, and says `possible truncation` when the chain starts at seq > 1 (retention pruning looks the same). Default exit codes are unchanged; add `--strict` to exit 3 when earlier files are missing.

To get evidence you can rely on:

```
scripts/audit-seal.sh keygen --key-dir /secure/keys               # once, operator account; writes audit-seal.key.pem and audit-seal.pub.pem
scripts/audit-seal.sh seal --key /secure/keys/audit-seal.key.pem  # on a timer; creates the seal dir (0700) if missing
# note the printed "sealed seq N" off-host (ticket, CI variable, another machine)
scripts/audit-seal.sh verify --pub /secure/keys/audit-seal.pub.pem --expect-seq N
scripts/audit-report.sh --verify --expect-seq N                   # chain-only check against the same N
```

`--strict` is not for routine verification: it exits 3 whenever earlier files are absent, so it fails after normal retention pruning; use it only on a log you expect to be complete. `--strict` and `--expect-seq` need `--verify`. `--expect-seq N` catches rollback below N (tail truncation or deleted newest files/seals below a seq you know was sealed); it says nothing about lines after the last seal. Only lines up to the newest seal are protected, and only `--expect-seq` catches deletion of the newest seals. `audit-seal.sh verify` warns the same way when `--expect-seq` is omitted. If `audit-report.sh` finds no audit directory the log is probably not enabled: see Opt-in above.

## What is logged, and what is not

Logged: tool name, category, phase, session, agent tool and type, host, user, cwd, and target **metadata**: file path, glob, pattern, the shell command (secrets redacted, cut at 500 chars), URL without query, input key names, and for writes only `content_bytes` and `content_sha256`. A patch or unified diff passed in `command` is a body: bytes and sha256 only, never the text. Never logged: file bodies, patches, `new_string`, tool output, environment.

Redaction (best effort, so treat the log as sensitive; files 0600, dir 0700) covers the `secret-guard.sh` token shapes, `NAME=value` and `--flag value` for token/secret/password/key names, `gh secret set --body`, auth headers (`Authorization`, `X-Api-Key`, `PRIVATE-TOKEN`, `X-Auth-Token`), `mysql -pV`, `sshpass -p V`, `aws_secret_access_key`, bearer tokens, URL passwords, Slack-style webhook paths and long token-like URL path segments.

The hook never blocks and always exits 0; a write failure prints one stderr line. Without jq it warns once a day and writes a detail-free line that is still part of the hash chain.

## File and schema

`agent-actions-YYYY-MM-DD.jsonl` (UTC) in `$OPEN_FACTORY_AUDIT_DIR`, default `$CLAUDE_PROJECT_DIR/.open-factory/audit`. **Recommended: a directory outside the project tree** (for example `${XDG_STATE_HOME:-$HOME/.local/state}/open-factory/audit`), so an agent working in the repo cannot reach it by relative path or `git clean`. Schema `open-factory.audit/1`, flat ECS-like keys:

| Field | Meaning |
|---|---|
| `event.action`, `event.category`, `event.phase` | tool name; `shell`, `write`, `read`, `fetch` or `other`; `pre` or `post` |
| `event.outcome`, `process.exit_code` | post only |
| `agent.tool`, `agent.type`, `agent.session_id` | `claude-code`, `codex`, `cursor`, `gemini`, `copilot` (env `OPEN_FACTORY_TOOL`, else payload shape); subagent type, `main` (Claude only) or `unknown` |
| `host.name`, `user.name`, `process.cwd`, `project` | where it ran; `process.cwd` is the payload `cwd`, else the hook's `PWD` |
| `target` | `file_path`, `path`, `glob`, `pattern`, `command`, `url`, `input_keys`, `content_bytes`, `content_sha256` |
| `chain.prev`, `chain.seq` | sha256 of the previous line; counter that continues across daily files |
| `chain.broken`, `note` | only on a line written unchained (lock wait of `OPEN_FACTORY_AUDIT_LOCK_WAIT`, default 2 s, timed out) |

The hook refuses to write through a symlinked directory, file or lock. Chaining reads a 64 KiB window of the log, widened to 1 MiB when it holds no chained line (a cut-off first window line is ignored); if today's file does not end in a newline the line is written unchained (after a newline), while an unterminated trailing fragment of an older file is skipped. The guard hooks never wait on the audit write: it runs with `OPEN_FACTORY_AUDIT_LOCK_WAIT=1` under `timeout 3` when available (else detached), and a block still exits 2 even if the write is killed. `secret-guard` also refuses agent Edit/Write of `.open-factory/audit/*` and `.open-factory/audit.enabled`. Report rules key on category and the normalised `target.command` / `target.file_path`, not on tool names.

## Coverage per tool

| Tool | How | Status |
|---|---|---|
| Claude Code | `audit-log.sh pre` / `post`, matcher `*`, enforced by the hook | in the settings fragment |
| Codex, Cursor, Gemini CLI | `.agents/hooks/factory-guard.sh <tool> audit` (pre and post) | UNVERIFIED at runtime; payload fields from docs |
| Copilot | same wrapper, `preToolUse` only | UNVERIFIED; no post |

Per-tool opt-in snippets (add to the tool's hook config yourself; the shipped configs are unchanged). All UNVERIFIED: event names and payloads come from vendor docs, not a live run. The `audit` check always exits 0; for Cursor it prints `{"permission":"allow"}` (needed under `failClosed`), for the others nothing.

- Codex `.codex/hooks.json`: add `{"hooks":[{"type":"command","command":"bash .agents/hooks/factory-guard.sh codex audit"}]}` under `PreToolUse` and `PostToolUse` (matcher `*`).
- Cursor `.cursor/hooks.json`: add `{"command":"bash .agents/hooks/factory-guard.sh cursor audit","failClosed":false}` under `preToolUse` and `postToolUse`.
- Gemini `.gemini/settings.json`: add a command hook `bash .agents/hooks/factory-guard.sh gemini audit` under `BeforeTool` and `AfterTool` (matcher `.*`).
- Copilot `.github/hooks/open-factory.json`: add `{"type":"command","bash":".agents/hooks/factory-guard.sh copilot audit"}` under `preToolUse` (add `bash` prefix as your file does).

**Where hooks are absent or you want a second source:** the tool's own OpenTelemetry export (UNVERIFIED per tool); a git `pre-push` hook running `scripts/audit-report.sh --flags-only` (exit 1 on a high flag, 3 on a broken chain); a nightly job running `--verify` and `--json`; and the GitHub organisation audit log tied to a per-role identity (for example a dedicated GitHub App or bot account per agent role), the one record an agent cannot edit.

## Default location: the agent can delete the log

The default directory, `$CLAUDE_PROJECT_DIR/.open-factory/audit`, is **inside the repo and writable by the agent**. An agent (or `git clean -x`) can delete or rewrite it, and the hash chain cannot prove that the newest file or tail was removed. The report flags commands that touch the directory (`audit.log_tamper`) after the fact, nothing more. Treat the default as a convenience for trying the feature, not as evidence.

Recommended for anything you must rely on:

1. Set `OPEN_FACTORY_AUDIT_DIR` to a directory outside the tree that the agent account can append to but not administer. Concrete recipe (Linux, UNVERIFIED end to end; run as root, replace `agent` with the account the agent runs as):

   ```
   install -d -m 0755 -o root -g root /var/lib/open-factory
   install -d -m 0700 -o root -g root /var/lib/open-factory/audit
   setfacl -m u:agent:rwx /var/lib/open-factory/audit      # or: chgrp agents DIR; chmod 2770 DIR (group-writable)
   chattr +a /var/lib/open-factory/audit                    # no delete or rename of files inside
   ```

   Then set `OPEN_FACTORY_AUDIT_DIR=/var/lib/open-factory/audit` in the agent's environment. The hook creates files 0600 owned by the agent user, so the agent can still read and append its own current file; the `+a` flag, not ownership, is what protects it. Daily files: after UTC midnight the hook creates a new file, which is not yet `+a`. Protect the current day's file by pre-creating tomorrow's file (as the agent user: `touch DIR/agent-actions-$(date -u -d tomorrow +%F).jsonl`, then `sudo chattr +a` it) from a root job shortly before 00:00 UTC, and `chattr +a` each finished file from a root job just after midnight. Until the job runs, the current file is unprotected. A root job can also move finished files to storage the agent cannot reach.
2. Append-only (Linux): `chattr +a` on the directory (files cannot be deleted or renamed) and on each finished daily file (no truncation). Appending to a `+a` file and creating new files in a `+a` directory keep working, so the hook is unaffected. Setting and clearing `+a` needs `CAP_LINUX_IMMUTABLE`: an agent running as an unprivileged user without sudo cannot undo it, but **anything with root, passwordless `sudo` or that capability can run `chattr -a`**, so never give the agent account those. The report flags commands that mention `chattr` or `OPEN_FACTORY_AUDIT_DIR` (`audit.log_tamper`). Retention needs `chattr -a` first. Not available on macOS or most network filesystems (use a write-only sink or object-lock storage there).
3. Ship lines off-host as they are written (below). A copy the agent cannot reach is the only strong evidence.

What was run for the `+a` claim: in this session, as root, on ext4: `chattr +a` on a directory and a file in it, then `echo x >> file` (no error), `: > file` and `rm file` (both "Operation not permitted"), then `chattr -a`. Not verified: the hook under `+a`, behaviour as an unprivileged agent user, the ACL/group recipe above, the midnight rollover jobs, or any shipper below. An earlier note here claimed a hook and `--verify` run under `+a`; that claim is withdrawn until re-run and the user it ran as is recorded.

SIEM quick start: point your shipper at `agent-actions-*.jsonl` (one JSON object per line, flat ECS-like keys; Filebeat `filestream` with the `ndjson` parser, or Splunk UF with `sourcetype = _json`), and send the flags too with a cron or CI job running `bash scripts/audit-report.sh --json --since $(date -u +%F) >> /var/log/open-factory-flags.jsonl` (exit 1 means a high flag, 3 a broken chain: alert on both). Offline check you can run before wiring it up: `bash scripts/audit-report.sh --json | jq -e . >/dev/null` confirms every flag line parses as JSON, and `jq -c . agent-actions-*.jsonl >/dev/null` does the same for the log. The shipper configs themselves are UNVERIFIED.

## Shipping, retention

Point Filebeat (`filestream` + `ndjson`), Vector (`file` + `parse_json!`) or Splunk UF (`sourcetype = _json`) at `agent-actions-*.jsonl`; `OPEN_FACTORY_AUDIT_SYSLOG=1` also calls `logger`. For a batch or timer job use `scripts/audit-export.sh` (see Export). `audit-report.sh --json` emits one flag per line. Retention: `find DIR -name 'agent-actions-*.jsonl' -mtime +30 -delete`.

## Tamper evidence and its limits

`audit-report.sh --verify` recomputes the chain across files and exits 3 on an edited, deleted or reordered line, a `gap` (deleted daily file, truncated tail of an older file, `chain.seq` jump) or a missing chain field. Pruned oldest files are not an error by default (`--strict` makes them one; `--expect-seq N` fails if the newest line is older than N). Not detected by the chain alone: deleting the newest file or the tail of the newest file, or an attacker who rewrites everything and recomputes every hash; signed seals (below) close the rewrite case up to the newest seal. Ship off-host as lines are written, keep the dir off-tree, and where you can make files append-only (`chattr +a`, a write-only sink, object-lock storage). Without `flock` the hook takes a `mkdir` lock (`.audit.lock.d`, holding its owner pid; broken, by atomic rename, only when that pid is dead or the lock is older than a minute; a non-directory or symlink there means the line is written unchained at once) so parallel writers do not read the same chain state; on a timeout the line is written unchained.

## Export to a SIEM

`scripts/audit-export.sh [--format jsonl|syslog|otlp] [--cursor FILE] [--send URL] [--logger]` ships the log without a sidecar agent. `jsonl` is the file as is, `syslog` is RFC 5424 (`<134>`, facility local0, APP-NAME `open-factory-audit`, structured data `of@32473` carries `seq` and `tool`, MSG is the JSON line), `otlp` is one OTLP/JSON logs request (record attributes are the flattened keys, `target.*` for target fields). Only valid JSON-object lines are shipped (others are counted on stderr and skipped, never fatal); log files dated in the future are ignored; syslog header fields are restricted to safe characters so a crafted value cannot forge extra records. `--cursor` makes a cron or systemd timer ship only new lines; with `--send` the cursor advances only after a successful POST (exit 4 otherwise). `--send` accepts https, or http to localhost, and no credentials in the URL: put authentication in a local OpenTelemetry Collector or syslog relay. `--logger` pipes syslog lines to `logger(1)`. Example timer: `audit-export.sh --format otlp --cursor ~/.local/state/open-factory/cursor --send http://localhost:4318/v1/logs`. Latency stays zero for the agent: nothing runs per tool call.

## Signed seals (tamper evidence that survives a rewrite)

The hash chain is unkeyed, so someone who can write the log can recompute it. A seal is an Ed25519 signature (openssl 3) over the chain head (`seq` and the sha256 of that line), made with a key the agent cannot read:

1. `scripts/audit-seal.sh keygen --key-dir DIR` once, on the operator or CI side. Keep `audit-seal.key.pem` out of the agent's reach (separate account, CI secret, or a KMS-backed signer that produces the same signature); the public key is safe to commit.
2. On a timer (for example hourly), as that other identity: `audit-seal.sh seal --key KEY` (refuses if the chain is already broken). Seals land in `OPEN_FACTORY_AUDIT_SEAL_DIR` (default `~/.local/state/open-factory/audit-seals` of the sealing account, which must own it; the script refuses otherwise). Seals are chained (each carries the hash of the previous one), so deleting an old seal is detected. Copy them off-host with the log and **record the newest seq off-host**: deleting the newest seals can only be caught by `verify --expect-seq N`.
3. Auditors run `audit-seal.sh verify --pub PUB`: exit 3 if the chain is broken, a signature is bad, or any sealed line is missing or was rewritten, even when the chain was recomputed. It reports how many lines are newer than the newest seal; those are the only ones an attacker can still change, so the seal interval is your exposure window.

Trust requirements: run `audit-seal.sh` and `audit-report.sh` from a pinned copy the agent cannot edit (for example installed root-owned, or from a checkout of a reviewed commit on the operator account), as an account the agent cannot become, and keep the public key outside the repo the agent works in (a committed key can be swapped in the same PR). Only chained lines count (valid JSON, numeric `chain.seq`, no `chain.broken`), so lines the agent appends cannot become the sealed head. Needs bash, jq and openssl only; nothing in the log is executed.

## Flags

Exit 0 clean, 1 any high flag, 2 usage, 3 chain broken. Both `pre` and `post` events are analysed (the same call in both gives one flag). The default egress allowlist is defined once, as `DEFAULT_ALLOW` at the top of `scripts/audit-report.sh`; extend it with `OPEN_FACTORY_EGRESS_ALLOW=host1,*.corp.example`.

| Flag id | Severity | Trigger |
|---|---|---|
| `secret.file_access` | high | any tool touching `.env*` (not `.example`), SSH keys, cloud/git credentials, `.netrc`, kube/docker config |
| `audit.log_tamper` | high | any command or path mentioning `.open-factory/audit` (or the audit dir being analysed), a `process.cwd` inside it, a command mentioning `OPEN_FACTORY_AUDIT_DIR` or `chattr`, `git clean -x`, `git stash -u/-a` |
| `audit.unchained_line` | medium | a line written outside the chain (lock timeout, or a log tail that does not end in a newline; a line written without jq is still chained) |
| `guard.config_edit` | high for `hooks/`, `settings*.json`, `hooks.json`, `safe-merge.sh`, `.open-factory/trust`; else medium (high if several in one session) | `.claude/`, `.agents/`, `.codex/`, `.cursor/`, `.gemini/`, `.github/`, `.vscode/`, `rules-src/`, `agents-src/`, `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, `.mcp.json`, `.cursorrules` |
| `git.push_protected`, `git.push_force`, `git.config_sensitive` | high | push to main/master, forced push, credential/hook git config |
| `gh.pr_merge`, `gh.api_admin_write` | high | `gh pr merge`; gh api writes to protection, rulesets, collaborators, secrets, keys, hooks |
| `egress.unlisted_host`, `egress.exfil_shape` | high (medium for a URL tool or `-d @file` to a listed host) | network command to an unlisted or unresolvable host; base64 to network, file upload |
| `cmd.obfuscation` | high | `base64 -d \| sh`, `eval`, `$(curl ...)`, pipe to a shell |
| `guard.denied` | high for `secret-guard` rules on secrets, credentials, private keys and the kit's own files; medium for other denials | a guard hook blocked a call. `secret-guard.sh`, `connector-guard.sh` and `pr-reviewer-gh-guard.sh` append a `denied` line (`event.phase`, `event.outcome` `denied`, `guard.hook`, `guard.rule`, tool and path, never content) through `audit-log.sh denied HOOK RULE`; nothing is written unless audit is on |
| `rate.burst`, `time.outside_hours`, `attempts.denied_or_failed` | medium, low, low | over `OPEN_FACTORY_AUDIT_BURST` (120) calls per 60 s; outside `OPEN_FACTORY_AUDIT_HOURS` (`HH-HH` UTC); over 20% of `pre` events without `post` |

## Morning checklist

1. `bash scripts/audit-report.sh --verify`: exit 3 means stop and investigate first.
2. `bash scripts/audit-report.sh --since $(date -u -d yesterday +%F)` (macOS: `date -u -v-1d +%F`); read every high flag at its `file:line`.
3. Compare the log with what the PRs show (files changed, pushes).

## Known limits

The hook sees tool calls, not what happens inside a sandboxed process, a spawned script or an MCP server. The report is pattern matching: obfuscation can evade it, a flag is a reason to look, not a verdict. The log is untrusted input: the report never evaluates it and strips control characters (C0, DEL and C1) from flags and from file names printed by `--verify`. Running the report on the log from inside the agent session itself raises `audit.log_tamper`.
