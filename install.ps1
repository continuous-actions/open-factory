<#
.SYNOPSIS
  Install the Open Factory kit into a target project (Windows; PowerShell 5.1+ or 7+).
.DESCRIPTION
  Mirrors install.sh. Never overwrites your edits: a file that differs from the kit is kept and the kit's version is
  written beside it as *.factory-new. A manifest (.open-factory/manifest.json) records what was installed, so re-running
  updates files you have not touched and -Uninstall removes only unmodified kit files. -Workflow also installs the
  opt-in issue-to-PR workflow (needs secrets). GNU-style flags (--tool, --workflow, --uninstall) are accepted too. Differences from install.sh: tool names are matched case-insensitively and trimmed, and CRLF line endings in .gitignore and instruction files are preserved and recognised.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install.ps1 C:\path\to\project
#>
[CmdletBinding()]
param(
  [Parameter(Position = 0)][string]$Target = '.',
  # claude,codex,cursor,gemini,copilot | all | auto (default; falls back to claude). Mirrors install.sh --tool.
  [string[]]$Tool = @('auto'),
  # Opt in to the issue-to-PR workflow (.github/workflows/factory.yml + scripts/factory-publish.sh). Off by default.
  [switch]$Workflow,
  # Install the Rust-only agents and rules even when the project has no Cargo.toml but another stack is detected.
  [switch]$WithRust,
  # Remove what the manifest says was installed (files you changed are kept).
  [switch]$Uninstall,
  # Lets install.sh-style flags work: --tool x, --tool=x, --workflow, --uninstall, --help
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest
)
$ErrorActionPreference = 'Stop'
# -Verbose is PowerShell's built-in common parameter (CmdletBinding); it and the GNU-style -v/--verbose all list every installed file (mirrors install.sh --verbose)
$showFiles = ($PSBoundParameters.ContainsKey('Verbose') -and [bool]$PSBoundParameters['Verbose'])

$gnu = @()
$commitNote = $false
if ($Target -like '-*') { $gnu += $Target; $Target = '.' }
$gnu += @($Rest | Where-Object { $_ })
for ($gi = 0; $gi -lt $gnu.Count; $gi++) {
  $a = $gnu[$gi]
  if ($a -ceq '--tool') {
    if ($gi + 1 -ge $gnu.Count) { [Console]::Error.WriteLine('error: --tool needs a value'); exit 1 }
    $gi++; $Tool = @($gnu[$gi])
  } elseif ($a.StartsWith('--tool=')) { $Tool = @($a.Substring(7)) }
  elseif ($a -ceq '--uninstall') { $Uninstall = [switch]$true }
  elseif ($a -ceq '--workflow') { $Workflow = [switch]$true }
  elseif ($a -ceq '--with-rust') { $WithRust = [switch]$true }
  elseif ($a -ceq '--commit') { $commitNote = $true }
  elseif ($a -ceq '-v' -or $a -ceq '--verbose') { $showFiles = $true }
  elseif ($a -ceq '-h' -or $a -ceq '--help') { Get-Help $PSCommandPath -Full; exit 0 }
  elseif ($a.StartsWith('-')) { [Console]::Error.WriteLine("unknown option: $a"); exit 1 }
  else { $Target = $a }
}

if ($commitNote) { [Console]::Error.WriteLine('note: --commit is install.sh only (not ported); run the git add/commit commands printed at the end yourself.') }
$src = $PSScriptRoot
if (-not (Test-Path -LiteralPath $Target -PathType Container)) { [Console]::Error.WriteLine("error: target directory not found: $Target"); exit 1 }
$dst = (Resolve-Path -LiteralPath $Target).ProviderPath
$cmp = if ([System.IO.Path]::DirectorySeparatorChar -eq '\') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
function Resolve-Real([string]$p) {
  $i = Get-Item -LiteralPath $p -Force
  if ($i.PSObject.Properties['Target'] -and $i.Target) {
    $t = @($i.Target)[0]
    if (-not [System.IO.Path]::IsPathRooted($t)) { $t = Join-Path (Split-Path -Parent $p) $t }
    if (Test-Path -LiteralPath $t) { return (Resolve-Path -LiteralPath $t).ProviderPath }
  }
  $p
}
if ((Resolve-Real $src).TrimEnd('\','/').Equals((Resolve-Real $dst).TrimEnd('\','/'), $cmp)) { [Console]::Error.WriteLine('Target is the kit itself; pass a project directory.'); exit 1 }
# --- Manifest (.open-factory/manifest.json): kit version, tools and content hashes of what the installer wrote.
$manifestRel = '.open-factory/manifest.json'
$oldManifest = Join-Path $dst '.open-factory\manifest.json'
$ordinal = [System.StringComparer]::Ordinal
$oldFiles = [System.Collections.Hashtable]::new($ordinal)
$oldLinks = New-Object System.Collections.Generic.List[string]
$oldTools = ''
$oldGitignore = ''   # created | appended | true (older installers) | false
$oldSettingsMode = ''
$oldIgnored = New-Object System.Collections.Generic.List[string]   # .gitignore lines the installer added
$inIgnored = $false; $hasIgnored = $false
$oldEslintignore = ''   # created | appended | false
$oldEslintIgnored = New-Object System.Collections.Generic.List[string]   # .eslintignore lines the installer added
$inEIgnored = $false
$oldPrettierignore = ''   # created | appended | false
$oldPrettierIgnored = New-Object System.Collections.Generic.List[string]   # .prettierignore lines the installer added
$inPIgnored = $false
$oldManifestText = ''
if (Test-Path -LiteralPath $oldManifest -PathType Leaf) {
  try { $oldManifestText = [System.IO.File]::ReadAllText($oldManifest) } catch { $oldManifestText = '' }   # unreadable manifest: treated as absent, like install.sh
}
if ($oldManifestText) {
  foreach ($ml in $oldManifestText.Split("`n")) {
    $ml = $ml.TrimEnd("`r")
    if ($ml -cmatch '^    "([^"]+)": "([0-9a-f]+)",?$') { $oldFiles[$Matches[1]] = $Matches[2] }
    elseif ($ml -cmatch '^    "([^"]+:[a-z]+)",?$') { $oldLinks.Add($Matches[1]) }
    elseif ($ml -cmatch '^  "tools": "(.*)",$') { $oldTools = $Matches[1] }
    elseif ($ml -cmatch '^  "settings": "([a-z]*)",$') { $oldSettingsMode = $Matches[1] }
    elseif ($ml -cmatch '^  "gitignore": "?([a-z]+)"?,?$') { $oldGitignore = $Matches[1] }
    elseif ($ml -cmatch '^  "ignored": \[') { $inIgnored = $true; $hasIgnored = $true; if ($ml -cmatch '\]') { $inIgnored = $false } }
    elseif ($inIgnored -and $ml -cmatch '^  \]') { $inIgnored = $false }
    elseif ($inIgnored -and $ml -cmatch '^    "(.*?)",?$') { $oldIgnored.Add($Matches[1]) }
    elseif ($ml -cmatch '^  "eslintignore": "?([a-z]+)"?,?$') { $oldEslintignore = $Matches[1] }
    elseif ($ml -cmatch '^  "eslintignored": \[') { $inEIgnored = $true; if ($ml -cmatch '\]') { $inEIgnored = $false } }
    elseif ($inEIgnored -and $ml -cmatch '^  \]') { $inEIgnored = $false }
    elseif ($inEIgnored -and $ml -cmatch '^    "(.*?)",?$') { $oldEslintIgnored.Add($Matches[1]) }
    elseif ($ml -cmatch '^  "prettierignore": "?([a-z]+)"?,?$') { $oldPrettierignore = $Matches[1] }
    elseif ($ml -cmatch '^  "prettierignored": \[') { $inPIgnored = $true; if ($ml -cmatch '\]') { $inPIgnored = $false } }
    elseif ($inPIgnored -and $ml -cmatch '^  \]') { $inPIgnored = $false }
    elseif ($inPIgnored -and $ml -cmatch '^    "(.*?)",?$') { $oldPrettierIgnored.Add($Matches[1]) }
  }
}
# the manifest is untrusted: only lines the installer can itself add are ever removed
$knownIgnored = @('.claude/settings.local.json', '.open-factory/audit/', '.open-factory/trust/', '.open-factory/scan/', '.factory/lanes/', '.factory/runs/', '.factory/receipts/', '__pycache__/', '*.pyc', '.gradle/', '.env', '.env.*', '!.env.example', 'node_modules/', '*.egg-info/', '.venv/', '/build/', '/dist/', 'build/', 'dist/', '/target/', 'target/')
$knownEslintIgnored = @('scripts/factory-*', '.claude/', '.agents/', '.open-factory/', '.factory/lanes/', '.factory/runs/')
$knownPrettierIgnored = @('scripts/factory-*', '.claude/', '.agents/', '.open-factory/', '.factory/')
$oldPrettierIgnored = New-Object System.Collections.Generic.List[string](, [string[]]@($oldPrettierIgnored | Where-Object { $knownPrettierIgnored -ccontains $_ }))
$oldIgnored = New-Object System.Collections.Generic.List[string](, [string[]]@($oldIgnored | Where-Object { $knownIgnored -ccontains $_ }))
$oldEslintIgnored = New-Object System.Collections.Generic.List[string](, [string[]]@($oldEslintIgnored | Where-Object { $knownEslintIgnored -ccontains $_ }))
# a manifest from before per-line records that says 'created' made the whole file, so it owns all five lines
if (-not $hasIgnored -and $oldGitignore -ceq 'created') { foreach ($g in '.claude/settings.local.json', '.open-factory/audit/', '.open-factory/trust/', '.factory/lanes/', '.factory/runs/') { $oldIgnored.Add($g) } }
function Get-Sha256([string]$path) { # hash with CR bytes removed, so a checkout with other line endings still matches
  $b = [System.IO.File]::ReadAllBytes($path)
  $l = New-Object 'System.Collections.Generic.List[byte]' $b.Length
  foreach ($x in $b) { if ($x -ne 13) { $l.Add($x) } }
  $h = [System.Security.Cryptography.SHA256]::Create()
  try { return (($h.ComputeHash($l.ToArray()) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $h.Dispose() }
}
# Latin-1 maps every byte to one char and back, so BOMs and non-UTF-8 text survive a read-modify-write untouched.
$latin1 = [System.Text.Encoding]::GetEncoding(28591)
function Write-LinesLf([string]$path, [string[]]$lines) {
  $text = if ($lines.Count -gt 0) { ($lines -join "`n") + "`n" } else { '' }
  $nb = $latin1.GetBytes($text)
  if (Test-Path -LiteralPath $path -PathType Leaf) {
    $ob = [System.IO.File]::ReadAllBytes($path)
    if ([System.Linq.Enumerable]::SequenceEqual([byte[]]$ob, [byte[]]$nb)) { return }
  }
  [System.IO.File]::WriteAllBytes($path, $nb)
}
function Get-LinesLf([string]$path) {
  $t = $latin1.GetString([System.IO.File]::ReadAllBytes($path))
  $ls = @($t.Split("`n"))
  if ($ls[$ls.Count - 1] -ceq '') { $ls = if ($ls.Count -gt 1) { @($ls[0..($ls.Count - 2)]) } else { @() } }
  return , $ls
}

function Get-KeptDir([string]$g) { # ignore line -> folder whose presence keeps the line on uninstall ('' when it never needs keeping)
  if ($g -ceq '.open-factory/audit/') { return '.open-factory/audit' } elseif ($g -ceq '.factory/runs/') { return '.factory/runs' } elseif ($g -ceq '.factory/receipts/') { return '.factory/receipts' } elseif ($g -ceq '.gradle/') { return '.gradle' } elseif ($g -ceq 'node_modules/') { return 'node_modules' } elseif ($g -ceq '.venv/') { return '.venv' }
  elseif ($g -ceq 'build/' -or $g -ceq '/build/') { return 'build' } elseif ($g -ceq 'dist/' -or $g -ceq '/dist/') { return 'dist' } elseif ($g -ceq 'target/' -or $g -ceq '/target/') { return 'target' }
  return ''
}
function Test-PathAny([string]$p) { $null -ne (Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue) }

# Never write through a symlink that leads outside the target (mirrors install.sh safe_write): a cloned repo could
# plant one. A link that stays inside the target is fine.
function Resolve-Full([string]$path, [int]$depth = 0) {
  $full = [System.IO.Path]::GetFullPath($path)
  if ($depth -gt 32) { return $full }
  $root = [System.IO.Path]::GetPathRoot($full)
  $cur = $root
  foreach ($seg in $full.Substring($root.Length).Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries)) {
    $cur = Join-Path $cur $seg
    $it = Get-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
    if ($it -and ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -and $it.PSObject.Properties['Target'] -and $it.Target) {
      $t = @($it.Target)[0]
      if (-not [System.IO.Path]::IsPathRooted($t)) { $t = Join-Path (Split-Path -Parent $cur) $t }
      $cur = Resolve-Full $t ($depth + 1)
    }
  }
  return $cur
}
$real = (Resolve-Full $dst).TrimEnd('\', '/')
function Test-SafeWrite([string]$rel) {
  $p = Join-Path $dst $rel
  while (-not (Test-PathAny $p)) { $p = Split-Path -Parent $p }
  $r = (Resolve-Full $p).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
  return $r.StartsWith($real + [System.IO.Path]::DirectorySeparatorChar, $cmp)
}
# Manifest entries are untrusted (a cloned repo can ship its own manifest): only plain relative paths inside the target.
# Only paths the kit itself installs are ever removed, and never anything inside a .git folder (any case).
function Test-ValidRel([string]$p) {
  if (-not ($p -and -not $p.StartsWith('/') -and -not $p.Contains('..') -and -not $p.Contains('\') -and -not $p.Contains('//'))) { return $false }
  foreach ($seg in $p.Split('/')) {   # also Windows spellings of .git (trailing dot or space, 8.3 short name)
    if ($seg -ieq '.git' -or $seg.StartsWith('.git.', [StringComparison]::OrdinalIgnoreCase) -or $seg.StartsWith('.git ', [StringComparison]::OrdinalIgnoreCase) -or $seg -imatch '^git~[0-9]') { return $false }
  }
  if (@('AGENTS.md', 'CLAUDE.md', 'GEMINI.md', '.github/workflows/factory.yml', 'scripts/factory-check.sh', 'scripts/pr-guard-paths.sh', 'scripts/factory-memory.py', 'scripts/factory-insights.py', 'scripts/factory-skills.py', 'scripts/factory-trace-eval.py', 'scripts/factory-verify.py', 'scripts/factory-ui-capture.mjs', 'scripts/factory-publish.sh', 'scripts/risk-tier.sh', 'scripts/audit-report.sh', 'scripts/audit-seal.sh', 'scripts/audit-export.sh', 'scripts/factory-scan.sh', 'scripts/reviewer-trust.sh', 'scripts/factory-stack.sh', 'scripts/factory-allowlist.sh', 'scripts/factory-docs.sh', 'scripts/factory-lanes.sh', 'scripts/factory-run.sh', 'scripts/factory-demo.sh', 'scripts/factory-sandbox.sh', 'scripts/factory-outcomes.sh', 'scripts/safe-merge.sh') -ccontains $p) { return $true }
  foreach ($pre in '.agents/', '.claude/', '.codex/', '.cursor/', '.gemini/', 'rules-src/', '.github/instructions/', '.github/agents/', '.github/hooks/') { if ($p.StartsWith($pre, [StringComparison]::Ordinal)) { return $true } }
  return $false
}
# The entry's parent folder must resolve to exactly $real/<folder>: a symlinked folder inside the target (.claude/x -> ../.git) must not redirect it.
function Test-ParentOk([string]$p) {
  $d = Split-Path -Parent ($p -replace '/', '\')
  $full = if ($d) { Join-Path $dst $d } else { $dst }
  if (-not (Test-Path -LiteralPath $full -PathType Container)) { return $false }
  $want = if ($d) { $real + [System.IO.Path]::DirectorySeparatorChar + $d } else { $real }
  return (Resolve-Full $full).TrimEnd('\', '/').Equals($want, $cmp)
}
# We merged the kit into your settings.json, but the backup of your original is gone: there is nothing to restore.
function Test-MergedWithoutBackup {
  if ($oldSettingsMode -cne 'merged') { return $false }
  $b = Join-Path $dst '.claude\settings.json.factory-backup'
  $ok = (Test-Path -LiteralPath $b -PathType Leaf) -and -not ((Get-Item -LiteralPath $b -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) -and (Test-SafeWrite '.claude\settings.json.factory-backup')
  return (-not $ok)
}
function Test-OwnPath([string]$p) { return ((Test-ValidRel $p) -and (Test-SafeWrite ($p -replace '/', '\'))) }

function Test-PlainWrite([string]$rel) { # Test-SafeWrite, and the file itself is not a symlink/reparse point and nothing on its path resolves under a .git folder
  if (-not (Test-SafeWrite $rel)) { return $false }
  $p = Join-Path $dst $rel
  if (Test-PathAny $p) { if ((Get-Item -LiteralPath $p -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false } }
  $par = Split-Path -Parent $p
  while (-not (Test-PathAny $par)) { $par = Split-Path -Parent $par }
  foreach ($seg in ((Resolve-Full $par) -split '[\\/]')) {
    $sl = $seg.ToLowerInvariant()
    if ($sl -eq '.git' -or $sl.StartsWith('.git.') -or $sl.StartsWith('.git ') -or $sl -match '^git~\d') { return $false }
  }
  return $true
}
if ($Uninstall) {
  # UNTESTED (no PowerShell in CI): refuse mid merge/rebase/cherry-pick/revert/bisect. Only a plain .git folder is checked; a gitfile worktree is not.
  $gd = Join-Path $dst '.git'
  if ((Test-Path -LiteralPath $gd -PathType Container)) {
    foreach ($m in 'MERGE_HEAD', 'rebase-merge', 'rebase-apply', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'sequencer', 'BISECT_LOG') {
      if (Test-Path -LiteralPath (Join-Path $gd $m)) { [Console]::Error.WriteLine("refusing to uninstall: a merge, rebase, cherry-pick, revert or bisect is in progress in $dst ($m found in the git folder). Finish or abort it first."); exit 1 }
    }
  }
  if (-not (Test-Path -LiteralPath $oldManifest -PathType Leaf)) { [Console]::Error.WriteLine("nothing to uninstall: $manifestRel not found in $dst (installed by an older installer? remove the kit files by hand)"); exit 1 }
  if (-not (Test-SafeWrite $manifestRel) -or ((Get-Item -LiteralPath $oldManifest -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { [Console]::Error.WriteLine("refusing to uninstall: $manifestRel is, or sits inside, a symlink that leaves the target"); exit 1 }
  $removed = 0; $keptAny = $false; $keepClaudeHooks = $false; $keepAgentHooks = $false
  $sorted = @($oldFiles.Keys | Sort-Object { $_ } -CaseSensitive)
  # a modified hook config that we keep still runs the guard scripts, so those stay too
  foreach ($p in $sorted) {
    if (-not (Test-OwnPath $p)) { continue }
    $f = Join-Path $dst ($p -replace '/', '\')
    $it = Get-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    if ($null -eq $it -or $it.PSIsContainer -or ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or -not (Test-ParentOk $p)) { continue }
    if ((Get-Sha256 $f) -ceq $oldFiles[$p] -and -not ($p -ceq '.claude/settings.json' -and (Test-MergedWithoutBackup))) { continue }
    if ($p -ceq '.claude/settings.json') { $keepClaudeHooks = $true }
    elseif (@('.codex/hooks.json', '.cursor/hooks.json', '.gemini/settings.json', '.github/hooks/open-factory.json') -ccontains $p) { $keepAgentHooks = $true }
  }
  foreach ($p in $sorted) {
    if (-not (Test-OwnPath $p)) { [Console]::Error.WriteLine("ignored manifest entry '$p' (not a safe path inside the target)"); continue }
    $f = Join-Path $dst ($p -replace '/', '\')
    $it = Get-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    if ($null -eq $it) { continue }
    if (-not (Test-ParentOk $p)) { [Console]::Error.WriteLine("ignored manifest entry '$p' (its folder is a symlink)"); continue }
    if (($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or $it.PSIsContainer -or ((Get-Sha256 $f) -cne $oldFiles[$p])) { Write-Host "kept $p (modified since install)"; $keptAny = $true; continue }
    if ($p -ceq '.claude/settings.json' -and (Test-MergedWithoutBackup)) { Write-Host "kept $p (kit hooks were merged into your settings and the backup of your original is missing, so there is nothing to restore)"; $keptAny = $true; continue }
    if (($keepClaudeHooks -and $p.StartsWith('.claude/hooks/')) -or ($keepAgentHooks -and $p.StartsWith('.agents/hooks/'))) { Write-Host "kept $p (still run by a hook config you modified)"; $keptAny = $true; continue }
    Remove-Item -LiteralPath $f -Force; $removed++; Write-Host "removed $p"
    if ($p -ceq '.claude/settings.json' -and (Test-Path -LiteralPath "$f.factory-backup" -PathType Leaf) -and (Test-SafeWrite '.claude\settings.json.factory-backup') -and -not ((Get-Item -LiteralPath "$f.factory-backup" -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
      Move-Item -LiteralPath "$f.factory-backup" -Destination $f
      Write-Host 'restored .claude/settings.json from .claude/settings.json.factory-backup'
    }
    $d = Split-Path -Parent $f
    while ($d.Length -gt $dst.Length -and (Test-Path -LiteralPath $d -PathType Container) -and -not (Get-ChildItem -LiteralPath $d -Force | Select-Object -First 1)) {
      Remove-Item -LiteralPath $d -Force; $d = Split-Path -Parent $d
    }
  }
  foreach ($l in $oldLinks) {
    $idx = $l.LastIndexOf(':'); $lf = $l.Substring(0, $idx); $style = $l.Substring($idx + 1)
    if (@('AGENTS.md', 'CLAUDE.md', 'GEMINI.md') -cnotcontains $lf -or @('import', 'pointer') -cnotcontains $style) { [Console]::Error.WriteLine("ignored manifest link '$l'"); continue }
    $f = Join-Path $dst $lf
    $it = Get-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    if ($null -eq $it -or $it.PSIsContainer -or ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or -not (Test-SafeWrite $lf)) { continue }
    $ls = Get-LinesLf $f
    if ($style -ceq 'import') { $out = @($ls | Where-Object { $_.TrimEnd("`r") -cne '@.agents/open-factory.md' }) }
    else {
      $s = -1; $e = -1
      for ($i = 0; $i -lt $ls.Count; $i++) {
        if ($s -lt 0 -and $ls[$i].TrimEnd("`r") -ceq '<!-- open-factory:start -->') { $s = $i }
        if ($s -ge 0 -and $e -lt 0 -and $ls[$i].TrimEnd("`r") -ceq '<!-- open-factory:end -->') { $e = $i }
      }
      if ($s -lt 0 -or $e -lt 0) { $out = $ls }
      else {
        if ($s -gt 0 -and $ls[$s - 1].TrimEnd("`r") -ceq '') { $s-- }
        $out = @(for ($i = 0; $i -lt $ls.Count; $i++) { if ($i -lt $s -or $i -gt $e) { $ls[$i] } })
      }
    }
    Write-LinesLf $f $out
    Write-Host "unlinked $lf from the kit contract"
  }
  $gif = Join-Path $dst '.gitignore'
  $giKeep = New-Object System.Collections.Generic.List[string]   # kit lines that stay because local data exists
  if ($oldIgnored.Count -gt 0 -and (Test-Path -LiteralPath $gif -PathType Leaf) -and (Test-PlainWrite '.gitignore')) {
    $drop = New-Object System.Collections.Generic.List[string]
    foreach ($g in $oldIgnored) {
      # local data written by the audit log and the runner stays ignored while it is on disk
      $dir = Get-KeptDir $g
      if ($dir -and (Test-Path -LiteralPath (Join-Path $dst $dir) -PathType Container)) { Write-Host "kept $g in .gitignore: $dir still holds local data"; $giKeep.Add($g); continue }
      $drop.Add($g)
    }
    Write-LinesLf $gif @((Get-LinesLf $gif) | Where-Object { $drop -cnotcontains $_.TrimEnd("`r") })
    if ($oldGitignore -ceq 'created' -and (Get-Item -LiteralPath $gif -Force).Length -eq 0) { Remove-Item -LiteralPath $gif -Force; Write-Host 'removed empty .gitignore' }
  }
  if ($oldIgnored.Count -gt 0 -and (Test-Path -LiteralPath $gif -PathType Leaf) -and -not (Test-PlainWrite '.gitignore')) { Write-Host 'kept .gitignore (it is a symlink or sits under .git, so its kit lines were not removed)' }
  $eif = Join-Path $dst '.eslintignore'
  if ($oldEslintIgnored.Count -gt 0 -and (Test-Path -LiteralPath $eif -PathType Leaf) -and (Test-PlainWrite '.eslintignore')) {
    Write-LinesLf $eif @((Get-LinesLf $eif) | Where-Object { $oldEslintIgnored -cnotcontains $_.TrimEnd("`r") })
    if ($oldEslintignore -ceq 'created' -and (Get-Item -LiteralPath $eif -Force).Length -eq 0) { Remove-Item -LiteralPath $eif -Force; Write-Host 'removed empty .eslintignore' }
  }
  if ($oldEslintIgnored.Count -gt 0 -and (Test-Path -LiteralPath $eif -PathType Leaf) -and -not (Test-PlainWrite '.eslintignore')) { Write-Host 'kept .eslintignore (it is a symlink or sits under .git, so its kit lines were not removed)' }
  $pif = Join-Path $dst '.prettierignore'
  if ($oldPrettierIgnored.Count -gt 0 -and (Test-Path -LiteralPath $pif -PathType Leaf) -and (Test-PlainWrite '.prettierignore')) {
    Write-LinesLf $pif @((Get-LinesLf $pif) | Where-Object { $oldPrettierIgnored -cnotcontains $_.TrimEnd("`r") })
    if ($oldPrettierignore -ceq 'created' -and (Get-Item -LiteralPath $pif -Force).Length -eq 0) { Remove-Item -LiteralPath $pif -Force; Write-Host 'removed empty .prettierignore' }
  }
  if ($oldPrettierIgnored.Count -gt 0 -and (Test-Path -LiteralPath $pif -PathType Leaf) -and -not (Test-PlainWrite '.prettierignore')) { Write-Host 'kept .prettierignore (it is a symlink or sits under .git, so its kit lines were not removed)' }
  Remove-Item -LiteralPath $oldManifest -Force
  # the kit's .gitignore lines covered .env; with them gone a plain `git add -A` would stage it
  if (Get-Command git -ErrorAction SilentlyContinue) {
    $pe0 = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & git -C $dst rev-parse --git-dir *>$null
    if ($LASTEXITCODE -eq 0) {
      foreach ($envFile in @(Get-ChildItem -LiteralPath $dst -Force -File -ErrorAction SilentlyContinue | Where-Object { ($_.Name -ceq '.env' -or $_.Name -clike '.env.*') -and $_.Name -cnotin @('.env.example', '.env.sample', '.env.template') -and -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) })) {
        $envN = $envFile.Name
        & git --no-pager -c core.fsmonitor=false -C $dst check-ignore -q -- $envN *>$null; $ign = ($LASTEXITCODE -eq 0)
        & git --no-pager -c core.fsmonitor=false -C $dst ls-files --error-unmatch -- $envN *>$null; $trk = ($LASTEXITCODE -eq 0)
        if (-not $ign -and -not $trk) { [Console]::Error.WriteLine("WARNING: $envN is no longer ignored; add it to .gitignore before git add -A") }
      }
    }
    $ErrorActionPreference = $pe0
  }
  $md = Split-Path -Parent $oldManifest
  $stubState = $oldGitignore; if ($stubState -ceq 'true') { $stubState = 'appended' }
  if ($giKeep.Count -gt 0 -and (Test-Path -LiteralPath $gif -PathType Leaf) -and ($stubState -ceq 'created' -or $stubState -ceq 'appended')) {
    # lines kept because local data exists are still the kit's: leave a stub manifest that records them (and whether the kit
    # made .gitignore), so a reinstall restores the same state from evidence and a later uninstall removes them
    $kl = [string[]]@($giKeep | Select-Object -Unique); [System.Array]::Sort($kl, $ordinal)
    $sm = New-Object System.Collections.Generic.List[string]
    $sm.Add('{'); $sm.Add('  "kit": "open-factory",'); $sm.Add('  "version": "stub",'); $sm.Add('  "tools": "",'); $sm.Add('  "settings": "none",'); $sm.Add('  "files": {'); $sm.Add('  },'); $sm.Add('  "links": [],')
    $sm.Add("  `"gitignore`": `"$stubState`","); $sm.Add('  "ignored": [')
    for ($i = 0; $i -lt $kl.Count; $i++) { $sm.Add("    `"$($kl[$i])`"" + $(if ($i -lt $kl.Count - 1) { ',' } else { '' })) }
    $sm.Add('  ],'); $sm.Add('  "eslintignore": false,'); $sm.Add('  "eslintignored": [],'); $sm.Add('  "prettierignore": false,'); $sm.Add('  "prettierignored": []'); $sm.Add('}')
    Write-LinesLf $oldManifest $sm.ToArray()
    Write-Host "kept a stub $manifestRel recording the .gitignore lines above (a reinstall restores them; --uninstall again removes them once the folders are gone)"
  }
  if (-not (Get-ChildItem -LiteralPath $md -Force | Select-Object -First 1)) { Remove-Item -LiteralPath $md -Force }
  Write-Host "Uninstalled: removed $removed unmodified kit file(s)."
  if ($keptAny) { Write-Host 'Files you changed were kept; delete them by hand if you no longer want them.' }
  exit 0
}
$newEntries = [System.Collections.Hashtable]::new($ordinal)
$newLinks = New-Object System.Collections.Generic.List[string]
$script:giAdded = New-Object System.Collections.Generic.List[string]
$script:elAdded = New-Object System.Collections.Generic.List[string]
$script:elState = ''
$script:prAdded = New-Object System.Collections.Generic.List[string]
$script:prState = ''
$script:giState = ''   # created: the installer made .gitignore; appended: it added a line to yours
$script:settingsMode = ''

function Test-SameContent([string]$a, [string]$b) {
  $ba = [System.IO.File]::ReadAllBytes($a); $bb = [System.IO.File]::ReadAllBytes($b)
  if ($ba.Length -ne $bb.Length) { return $false }
  for ($i = 0; $i -lt $ba.Length; $i++) { if ($ba[$i] -ne $bb[$i]) { return $false } }
  return $true
}

$conflicts = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Block-Write([string]$rel) {
  $shown = $rel -replace '\\', '/'
  $warnings.Add("$shown is a symlink, or sits inside a symlink that points outside the target or under a .git folder, so the installer did not write it")
  Write-Host "skipped $shown (symlink, or under .git)"
}

# Rust-only agents and rules: skipped when the target has no Cargo.toml but another stack is detected. Hook configs and settings never name them.
$rustOnly = @('.claude/agents/rust-specialist.md', '.claude/agents/wasm-specialist.md', '.codex/agents/rust-specialist.toml', '.codex/agents/wasm-specialist.toml',
  '.cursor/agents/rust-specialist.md', '.cursor/agents/wasm-specialist.md', '.gemini/agents/rust-specialist.md', '.gemini/agents/wasm-specialist.md',
  '.github/agents/rust-specialist.agent.md', '.github/agents/wasm-specialist.agent.md', '.claude/rules/rust.md', '.claude/rules/wasm-core.md',
  'rules-src/rust.md', 'rules-src/wasm-core.md', '.cursor/rules/rust.mdc', '.cursor/rules/wasm-core.mdc',
  '.github/instructions/rust.instructions.md', '.github/instructions/wasm-core.instructions.md')
$skipRust = $false; $skippedRust = 0; $otherStacks = ''
# any Cargo.toml in directories 0-3 levels deep (a Tauri app keeps src-tauri/Cargo.toml under a package.json root); node_modules, target and .git are not searched
function Test-AnyCargo([string]$dir, [int]$depth = 0) {
  if (Test-Path -LiteralPath (Join-Path $dir 'Cargo.toml') -PathType Leaf) { return $true }
  if ($depth -ge 3) { return $false }
  foreach ($d in @(Get-ChildItem -LiteralPath $dir -Directory -Force -ErrorAction SilentlyContinue)) {
    if (@('node_modules', 'target', '.git') -ccontains $d.Name -or ($d.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { continue }
    if (Test-AnyCargo $d.FullName ($depth + 1)) { return $true }
  }
  return $false
}
$stackScript = Join-Path $src 'scripts\factory-stack.sh'
if (-not $WithRust -and -not (Test-AnyCargo $dst) -and (Test-Path -LiteralPath $stackScript -PathType Leaf) -and (Get-Command bash -ErrorAction SilentlyContinue)) {
  # same detection as `factory-stack.sh --list` (read-only: it only looks at root files); custom rows come from stack.conf, not detection
  $prevLoc = Get-Location
  try {
    Set-Location -LiteralPath $dst
    $rows = @(& bash ($stackScript -replace '\\', '/') --list --no-rust 2>$null)
    $names = @($rows | ForEach-Object { ($_ -split "`t")[0] } | Where-Object { $_ -and $_ -cne 'custom' -and $_ -cne 'rust' -and $_ -cne 'docs' } | Sort-Object -Unique -CaseSensitive)
    if ($names.Count -gt 0) { $skipRust = $true; $otherStacks = $names -join ' ' }
  } catch { } finally { Set-Location -LiteralPath $prevLoc }
  # a manifest with no configured tools (a bare pyproject.toml, a package.json without scripts) is still not a Rust repo (same as install.sh)
  if (-not $skipRust) {
    $manifestNames = @('pyproject.toml', 'setup.py', 'setup.cfg', 'package.json', 'go.mod', 'pom.xml')
    function Find-AnyManifest([string]$dir, [int]$depth = 0, [string]$rel = '') {
      foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue | Sort-Object Name)) {
        if ($manifestNames -ccontains $f.Name -or $f.Name -clike 'requirements*.txt' -or $f.Name -clike 'build.gradle*') { return "$rel$($f.Name)" }
      }
      if ($depth -ge 2) { return $null }
      foreach ($d in @(Get-ChildItem -LiteralPath $dir -Directory -Force -ErrorAction SilentlyContinue | Sort-Object Name)) {
        if (@('node_modules', 'target', '.git', '.venv') -ccontains $d.Name -or ($d.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { continue }
        $hit = Find-AnyManifest $d.FullName ($depth + 1) "$rel$($d.Name)/"
        if ($hit) { return $hit }
      }
      return $null
    }
    # name the real manifest: root files in a fixed order first, then the first nested one (shown by relative path)
    $mf = $null
    foreach ($m in 'pyproject.toml', 'setup.py', 'setup.cfg', 'package.json', 'go.mod', 'pom.xml', 'build.gradle', 'build.gradle.kts') { if (Test-Path -LiteralPath (Join-Path $dst $m) -PathType Leaf) { $mf = $m; break } }
    if (-not $mf) { $rq = @(Get-ChildItem -LiteralPath $dst -File -Force -Filter 'requirements*.txt' -ErrorAction SilentlyContinue | Sort-Object Name); if ($rq.Count -gt 0) { $mf = $rq[0].Name } }
    if (-not $mf) { $mf = Find-AnyManifest $dst }
    if ($mf) { $skipRust = $true; $otherStacks = $mf }
  }
}
$instLog = [System.Collections.Generic.List[string]]::new(); $script:unchanged = 0
function Get-Category([string]$p) {
  if ($p -like '*/hooks/*') { 'hooks' } elseif ($p -like '*/skills/*') { 'skills' } elseif ($p -like '*/agents/*') { 'agents' }
  elseif ($p -like '*/rules/*' -or $p -like 'rules-src/*' -or $p -like '*/instructions/*') { 'rules' }
  elseif ($p -like 'scripts/*') { 'scripts' } elseif ($p -like '.github/workflows/*') { 'workflow' } else { 'other' }
}
function Copy-Kit([string]$rel, [string]$outRel) {
  $from = Join-Path $src $rel
  $out = Join-Path $dst $outRel
  $shown = $outRel -replace '\\', '/'
  if ($skipRust -and ($rustOnly -ccontains $shown)) { $script:skippedRust++; return }
  if (-not (Test-SafeWrite $outRel) -or -not (Test-SafeWrite "$outRel.factory-new")) { Block-Write $outRel; return }
  $want = Get-Sha256 $from
  $old = $oldFiles[$shown]
  if (Test-PathAny $out) {
    $have = $null
    if (Test-Path -LiteralPath $out -PathType Leaf) { $have = Get-Sha256 $out }
    if ($have -and $have -ceq $want) {
      $script:unchanged++; if ($showFiles) { Write-Host "unchanged $shown" }
      if ($old) { $newEntries[$shown] = $want }
    } elseif ($have -and $old -and $have -ceq $old) {   # we installed it and you have not touched it: update
      Copy-Item -LiteralPath $from -Destination $out -Force
      $newEntries[$shown] = $want; Write-Host "updated $shown"
    } else {
      # instruction files: never leave a .factory-new, Install-Contract wires them up instead
      if (@('AGENTS.md', 'CLAUDE.md', 'GEMINI.md') -contains $shown) { Write-Host "kept existing $shown"; return }
      Copy-Item -LiteralPath $from -Destination "$out.factory-new" -Force
      $conflicts.Add($shown)
      Write-Host "kept existing $shown (kit version: $shown.factory-new, merge by hand)"
    }
  } else {
    $parent = Split-Path -Parent $out
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    Copy-Item -LiteralPath $from -Destination $out
    $newEntries[$shown] = $want
    $instLog.Add((Get-Category $shown)); if ($showFiles) { Write-Host "installed $shown" }
  }
}

function Copy-Tree([string]$dir, [string]$prefix) {
  $root = Join-Path $src $dir
  if (-not (Test-Path -LiteralPath $root -PathType Container)) { Write-Warning "kit has no $dir; skipped"; return }
  $rootLen = $root.TrimEnd('\','/').Length + 1
  Get-ChildItem -LiteralPath $root -Recurse -File -Force | Sort-Object FullName | ForEach-Object {
    $r = $_.FullName.Substring($rootLen)
    Copy-Kit (Join-Path $dir $r) $(if ($prefix) { Join-Path $prefix $r } else { $r })
  }
}

function Add-RawText([string]$path, [string]$text) {
  $nb = $utf8.GetBytes($text)
  $fs = [System.IO.File]::Open($path, [System.IO.FileMode]::Append)
  try { $fs.Write($nb, 0, $nb.Length) } finally { $fs.Dispose() }
}

# Append a line unless the file already has it, never gluing onto a last line without a newline.
function Add-Line([string]$path, [string]$line) {
  if (-not (Test-Path -LiteralPath $path)) { [System.IO.File]::WriteAllBytes($path, [byte[]]@()) }
  $bytes = [System.IO.File]::ReadAllBytes($path)
  $text = $utf8.GetString($bytes)
  foreach ($l in ($text -split "`n")) { if ($l.TrimEnd("`r") -ceq $line) { return $false } }
  $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
  $add = ''
  if ($bytes.Length -gt 0 -and $bytes[$bytes.Length - 1] -ne 10) { $add = $eol }
  Add-RawText $path ($add + $line + $eol)
  return $true
}

# Existing contract files are never overwritten. The kit's contract lives at .agents/open-factory.md,
# and an existing instruction file gets a pointer to it so the factory still loads.
function Install-Contract([string]$rel, [string]$style) {
  $f = Join-Path $dst $rel
  if (-not (Test-PathAny $f)) { return }
  if (-not (Test-SafeWrite $rel)) { Block-Write $rel; return }
  # .NET file APIs follow links, so a CLAUDE.md -> AGENTS.md link reads (and is left alone) like its target
  if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { return }
  $item = Get-Item -LiteralPath $f -Force
  if ($item.PSObject.Properties['LinkType'] -and $item.LinkType -and ([System.IO.File]::ReadAllText($f).Contains('open-factory'))) { return }
  if (Test-SameContent (Join-Path $src 'AGENTS.md') $f) { return }
  if ($oldFiles[($rel -replace '\\', '/')]) { return }   # the kit installed this file and you edited it: it already carries the contract
  $text = [System.IO.File]::ReadAllText($f)
  if ($text.TrimEnd("`r", "`n") -ceq '@AGENTS.md') { return }
  Copy-Kit 'AGENTS.md' '.agents\open-factory.md'   # the kit contract, only written when an existing file needs a link to it
  if ($style -eq 'import') {
    foreach ($l in ($text -split "`n")) { if ($l.TrimEnd("`r") -ceq '@.agents/open-factory.md') { return } }
    $null = Add-Line $f '@.agents/open-factory.md'
    $newLinks.Add("$($rel -replace '\\', '/'):import")
  } else {
    if ($text.Contains('open-factory:start')) { return }
    Add-RawText $f "`n<!-- open-factory:start -->`nOpen Factory contract: read .agents/open-factory.md and follow it for all engineering work in this repo.`n<!-- open-factory:end -->`n"
    $newLinks.Add("$($rel -replace '\\', '/'):pointer")
  }
  Write-Host "linked $($rel -replace '\\', '/') to .agents/open-factory.md"
}

# Run jq and return its raw stdout bytes (null on failure).
function Invoke-JqRaw([string[]]$jqArgs) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = (Get-Command jq -CommandType Application -TotalCount 1).Source
  $psi.Arguments = ($jqArgs | ForEach-Object { '"' + $_ + '"' }) -join ' '
  $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
  $p = [System.Diagnostics.Process]::Start($psi)
  $ms = New-Object System.IO.MemoryStream
  $p.StandardOutput.BaseStream.CopyTo($ms)
  $null = $p.StandardError.ReadToEnd()
  $p.WaitForExit()
  if ($p.ExitCode -ne 0) { return $null }
  return ,$ms.ToArray()
}

$MergeFilter = @'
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
}
'@

# Merge the kit's .claude/settings.json into an existing one (union of deny rules, append missing hooks).
function Merge-ClaudeConfig {
  $ex = Join-Path $dst '.claude\settings.json'
  $kit = Join-Path $src '.claude\settings.json'
  if (-not (Test-PathAny $ex)) { Copy-Kit '.claude\settings.json' '.claude\settings.json'; if ($newEntries.ContainsKey('.claude/settings.json')) { $script:settingsMode = 'copied' }; return }
  if (-not (Test-SafeWrite '.claude\settings.json') -or -not (Test-SafeWrite '.claude\settings.json.factory-backup') -or -not (Test-SafeWrite '.claude\settings.json.factory-new')) { Block-Write '.claude\settings.json'; return }
  foreach ($cf in @($ex, (Join-Path $dst '.claude\settings.local.json'))) {
    if (Test-Path -LiteralPath $cf -PathType Leaf) {
      $flag = Invoke-JqRaw @('-r', '.disableAllHooks // false', $cf)
      if ($null -ne $flag -and $utf8.GetString([byte[]]$flag).Trim() -ceq 'true') {
        $relf = $cf.Substring($dst.TrimEnd('\', '/').Length + 1) -replace '\\', '/'
        $warnings.Add("$relf sets disableAllHooks: all hooks, including the kit's guards, are OFF until you remove it")
      }
    }
  }
  $oldSettings = $oldFiles['.claude/settings.json']
  $bk = "$ex.factory-backup"
  $haveSettings = if (Test-Path -LiteralPath $ex -PathType Leaf) { Get-Sha256 $ex } else { $null }
  $ours = [bool]($oldSettings -and $haveSettings -and $haveSettings -ceq $oldSettings)
  if ($ours -and -not ((Get-Item -LiteralPath $ex -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { # the kit's own file, untouched since install
    $mode = $oldSettingsMode
    if (-not $mode) { $mode = if (Test-Path -LiteralPath $bk -PathType Leaf) { 'merged' } else { 'copied' } }
    $bkOk = (Test-Path -LiteralPath $bk -PathType Leaf) -and -not ((Get-Item -LiteralPath $bk -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)
    if ($mode -ceq 'merged' -and $bkOk) {
      # we merged it into your original: rebuild from that original so a changed kit takes effect and your rules stay
      $prog = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N') + '.jq')
      [System.IO.File]::WriteAllText($prog, $MergeFilter.Replace("`r", ''), $utf8)
      try { $rebuilt = Invoke-JqRaw @('-s', '-f', $prog, $bk, $kit) } finally { Remove-Item -LiteralPath $prog -Force -ErrorAction SilentlyContinue }
      if ($null -ne $rebuilt) {
        if ([System.Linq.Enumerable]::SequenceEqual([byte[]][System.IO.File]::ReadAllBytes($ex), [byte[]]$rebuilt)) { Write-Host 'unchanged .claude/settings.json' }
        else { [System.IO.File]::WriteAllBytes($ex, [byte[]]$rebuilt); Write-Host 'updated .claude/settings.json (kit hooks and deny rules re-merged into your original)' }
        $newEntries['.claude/settings.json'] = Get-Sha256 $ex
      } else {
        $newEntries['.claude/settings.json'] = $haveSettings
        $warnings.Add('.claude/settings.json.factory-backup is not valid JSON, so .claude/settings.json was not refreshed from the kit.')
      }
      $script:settingsMode = 'merged'; return
    }
    if ($mode -ceq 'merged') {
      # we merged it into your original but the backup is gone: never replace it with the bare kit file. Re-merge in
      # place, keep the old hash (so uninstall keeps the file) and say so.
      $prog = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N') + '.jq')
      [System.IO.File]::WriteAllText($prog, $MergeFilter.Replace("`r", ''), $utf8)
      try { $rebuilt = Invoke-JqRaw @('-s', '-f', $prog, $ex, $kit) } finally { Remove-Item -LiteralPath $prog -Force -ErrorAction SilentlyContinue }
      if ($null -ne $rebuilt) {
        if ([System.Linq.Enumerable]::SequenceEqual([byte[]][System.IO.File]::ReadAllBytes($ex), [byte[]]$rebuilt)) { Write-Host 'unchanged .claude/settings.json' }
        else { [System.IO.File]::WriteAllBytes($ex, [byte[]]$rebuilt); Write-Host 'updated .claude/settings.json (kit hooks and deny rules re-merged in place)' }
      }
      $newEntries['.claude/settings.json'] = $oldSettings; $script:settingsMode = 'merged'
      $warnings.Add(".claude/settings.json.factory-backup is missing, so the kit's settings were re-merged into your current .claude/settings.json and uninstall will keep that file (nothing to restore).")
      return
    }
    if (Test-SameContent $kit $ex) { Write-Host 'unchanged .claude/settings.json' } else { Copy-Item -LiteralPath $kit -Destination $ex -Force; Write-Host 'updated .claude/settings.json' }
    $newEntries['.claude/settings.json'] = Get-Sha256 $ex; $script:settingsMode = 'copied'; return
  }
  if (Test-SameContent $kit $ex) { Write-Host 'unchanged .claude/settings.json'; return }
  $prog = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N') + '.jq')
  [System.IO.File]::WriteAllText($prog, $MergeFilter.Replace("`r", ''), $utf8)
  try { $merged = Invoke-JqRaw @('-s', '-f', $prog, $ex, $kit) } finally { Remove-Item -LiteralPath $prog -Force -ErrorAction SilentlyContinue }
  if ($null -ne $merged) {
    $old = [System.IO.File]::ReadAllBytes($ex)
    if ([System.Linq.Enumerable]::SequenceEqual([byte[]]$old, [byte[]]$merged)) { Write-Host 'unchanged .claude/settings.json (kit guards already present)' }
    else {
      # Record the hash only when this run produced the file from an untouched source: the original we just backed up.
      # A file you edited since install is merged but keeps its old hash, so uninstall keeps both it and the backup.
      $fresh = $false
      # keep the backup of your original: never replace it with a file that already carries kit hooks
      # and never take one of a file the kit installed itself (a recorded hash): that backup would hold the kit's own hooks
      if (-not (Test-Path -LiteralPath $bk) -and -not $oldSettings) { Copy-Item -LiteralPath $ex -Destination $bk -Force; $fresh = $true }
      [System.IO.File]::WriteAllBytes($ex, [byte[]]$merged)
      if ($fresh) { $newEntries['.claude/settings.json'] = Get-Sha256 $ex; $script:settingsMode = 'merged' }
      Write-Host 'merged kit hooks and deny rules into .claude/settings.json (backup: .claude/settings.json.factory-backup)'
    }
  } else {
    Copy-Item -LiteralPath $kit -Destination "$ex.factory-new" -Force
    $warnings.Add(".claude/settings.json is not valid JSON, so the kit's hooks and .env deny rules are NOT active. Merge .claude/settings.json.factory-new by hand.")
  }
}

$AllTools = @('claude', 'codex', 'cursor', 'gemini', 'copilot')
$sel = @($Tool | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
if ($sel.Count -eq 0) { [Console]::Error.WriteLine('error: -Tool is empty'); exit 1 }
if ($sel.Count -eq 1 -and $sel[0] -eq 'auto') {
  $sel = @($AllTools[0..3] | Where-Object { (Get-Command $_ -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath (Join-Path $dst ".$_") -PathType Container) })
  if (Test-Path -LiteralPath (Join-Path $dst '.github\instructions') -PathType Container) { $sel += 'copilot' }
  if ($sel.Count -eq 0) { $sel = @('claude') }
  Write-Host "auto-detected tools: $($sel -join ',')"
} elseif ($sel.Count -eq 1 -and $sel[0] -eq 'all') { $sel = $AllTools }
foreach ($t in $sel) { if ($AllTools -notcontains $t) { [Console]::Error.WriteLine("error: unknown tool: $t (use claude,codex,cursor,gemini,copilot,all,auto)"); exit 1 } }
$useClaude = $sel -contains 'claude'
if ($useClaude) {
  if (-not (Get-Command jq -ErrorAction SilentlyContinue)) { [Console]::Error.WriteLine('error: jq is required by the Claude Code hooks; install it (winget install jqlang.jq) and re-run.'); exit 1 }
  }
if ($sel.Count -gt 0 -and -not (Get-Command bash -ErrorAction SilentlyContinue)) { Write-Warning 'bash not found on PATH. The hooks run via bash; install Git for Windows (Git Bash).' }

# Portable core, always installed
Copy-Kit 'AGENTS.md' 'AGENTS.md'
Install-Contract 'AGENTS.md' 'pointer'
# One source per thing (mirrors install.sh): Claude Code reads .claude/skills and .claude/rules.
if ($sel | Where-Object { $_ -ne 'claude' }) { Copy-Tree '.agents' '.agents' }
if (($sel -contains 'codex') -or ($sel -contains 'gemini')) { Copy-Tree 'rules-src' 'rules-src' }
Copy-Kit 'scripts\factory-check.sh' 'scripts\factory-check.sh'
Copy-Kit 'scripts\pr-guard-paths.sh' 'scripts\pr-guard-paths.sh'
Copy-Kit 'scripts\factory-memory.py' 'scripts\factory-memory.py'
foreach ($s in 'factory-insights', 'factory-skills', 'factory-trace-eval', 'factory-verify') { Copy-Kit "scripts\$s.py" "scripts\$s.py" }
Copy-Kit 'scripts\factory-ui-capture.mjs' 'scripts\factory-ui-capture.mjs'
foreach ($s in 'risk-tier', 'audit-report', 'audit-seal', 'audit-export', 'factory-scan', 'reviewer-trust', 'factory-stack', 'factory-allowlist', 'factory-docs', 'factory-lanes', 'factory-run', 'factory-demo', 'factory-sandbox', 'factory-outcomes', 'safe-merge') { Copy-Kit "scripts\$s.sh" "scripts\$s.sh" }
if ($skipRust) {
  Write-Host "detected non-Rust stack ($otherStacks) and no Cargo.toml: skipping the Rust-only agents (rust-specialist, wasm-specialist) and rules (rust, wasm-core); pass --with-rust to install them"
  # scaffold .factory/stack.conf once, only if the stack script offers --init and you have none
  $sc = Join-Path $dst '.factory\stack.conf'
  if (-not (Test-PathAny $sc) -and (Test-SafeWrite '.factory\stack.conf') -and (Select-String -LiteralPath $stackScript -SimpleMatch -Pattern '--init' -Quiet)) {
    $prevLoc = Get-Location
    try { Set-Location -LiteralPath $dst; & bash ($stackScript -replace '\\', '/') --init *>$null; if ($LASTEXITCODE -eq 0) { Write-Host 'scaffolded .factory/stack.conf (edit it to set your checks)' } } catch { } finally { Set-Location -LiteralPath $prevLoc }
  }
}
if ($useClaude) {
  Copy-Kit 'CLAUDE.md' 'CLAUDE.md'
  Install-Contract 'CLAUDE.md' 'import'
  Merge-ClaudeConfig
  foreach ($d in 'agents', 'skills', 'hooks', 'rules') { Copy-Tree ".claude\$d" ".claude\$d" }
}
if (Test-PlainWrite '.gitignore') {
  $giExisted = Test-Path -LiteralPath (Join-Path $dst '.gitignore')
  # an earlier install (or the stub an uninstall left) already recorded whether the kit made this file: that evidence wins
  if ($oldGitignore -ceq 'created') { $script:giState = 'created' } elseif ($oldGitignore -ceq 'appended' -or $oldGitignore -ceq 'true') { $script:giState = 'appended' }
  # only the lines the installer itself adds are recorded (and removed on uninstall)
  $stackIgn = @()
  if (Test-Path -LiteralPath (Join-Path $dst 'package.json')) { $stackIgn += 'node_modules/' }
  if ((Test-Path -LiteralPath (Join-Path $dst 'pyproject.toml')) -or (Test-Path -LiteralPath (Join-Path $dst 'setup.py')) -or (Test-Path -LiteralPath (Join-Path $dst 'setup.cfg')) -or (Get-ChildItem -LiteralPath $dst -Filter 'requirements*.txt' -File -ErrorAction SilentlyContinue)) {
    $stackIgn += '*.egg-info/', '.venv/'
    foreach ($d in 'build', 'dist') {   # anchored to the root; skipped when git tracks files under it (not build output then) or the user already ignores it
      $tracked = ''
      if (Get-Command git -ErrorAction SilentlyContinue) { $pe = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; $tracked = (& git -c core.fsmonitor=false -C $dst ls-files -- $d 2>$null | Select-Object -First 1); $ErrorActionPreference = $pe }
      $gif0 = Join-Path $dst '.gitignore'
      $have = $false
      if (Test-Path -LiteralPath $gif0 -PathType Leaf) { foreach ($gl in ($utf8.GetString([System.IO.File]::ReadAllBytes($gif0)) -split "`n")) { $t = $gl.TrimEnd("`r"); if ($t -ceq "$d/" -or $t -ceq "/$d/") { $have = $true } } }
      if ($tracked) { Write-Host "not ignoring /$d/ in .gitignore: git tracks files under $d/" }
      elseif (-not $have) { $stackIgn += "/$d/" }
    }
  }
  if (Test-AnyCargo $dst) {   # Rust build output: only for a Cargo.toml at the root (an unanchored target/ could hide source folders named target)
    $tracked = ''
    if (Get-Command git -ErrorAction SilentlyContinue) { $pe = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; $tracked = (& git -c core.fsmonitor=false -C $dst ls-files -- target 2>$null | Select-Object -First 1); $ErrorActionPreference = $pe }
    $have = $false; $gif0 = Join-Path $dst '.gitignore'
    if (Test-Path -LiteralPath $gif0 -PathType Leaf) { foreach ($gl in ($utf8.GetString([System.IO.File]::ReadAllBytes($gif0)) -split "`n")) { $t = $gl.TrimEnd("`r"); if (@('target/', '/target/', '/target', 'target') -ccontains $t) { $have = $true } } }
    if (-not (Test-Path -LiteralPath (Join-Path $dst 'Cargo.toml') -PathType Leaf)) { Write-Host 'note: Cargo.toml is not at the repo root, so target/ was not added to .gitignore; add /<crate dir>/target/ for your crates' }
    elseif ($tracked) { Write-Host 'not ignoring target/ in .gitignore: git tracks files under target/' }
    elseif (-not $have) { $stackIgn += '/target/' }
  }
  $claudeIgn = @(); if ($useClaude) { $claudeIgn = @('.claude/settings.local.json') }
  foreach ($g in ($claudeIgn + @('.open-factory/audit/', '.open-factory/trust/', '.open-factory/scan/', '.factory/lanes/', '.factory/runs/', '.factory/receipts/', '__pycache__/', '*.pyc', '.gradle/', '.env', '.env.*', '!.env.example') + $stackIgn)) {
    if ($g.Contains("`n") -or $g.Contains("`r")) { continue }
    try { $addedLine = Add-Line (Join-Path $dst '.gitignore') $g } catch { $warnings.Add(".gitignore: could not add $g"); continue }
    if ($addedLine) {
      $script:giAdded.Add($g)
      if (-not $script:giState) { $script:giState = $(if ($giExisted) { 'appended' } else { 'created' }) }
    }
  }
  if ($script:giAdded.Count -gt 0) { Write-Host "added to .gitignore: $($script:giAdded -join ' ')" }
  # the kit's ignore lines do nothing for files git already tracks: suggest untracking them (no action taken)
  if (Get-Command git -ErrorAction SilentlyContinue) {
    $pe = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & git -C $dst rev-parse --git-dir *>$null
    if ($LASTEXITCODE -eq 0) {
      $trackedIgn = @()
      $giLines = @(); $gifT = Join-Path $dst '.gitignore'
      if (Test-Path -LiteralPath $gifT -PathType Leaf) { $giLines = @($utf8.GetString([System.IO.File]::ReadAllBytes($gifT)) -split "`n" | ForEach-Object { $_.TrimEnd("`r") }) }
      foreach ($pat in 'node_modules', '.venv', '.gradle', '.factory/lanes', '.factory/runs', '.open-factory/audit') {
        if ($pat -ceq '.venv' -and -not ($giLines -ccontains '.venv/')) { continue }
        if ($pat -ceq 'node_modules' -and -not (Test-Path -LiteralPath (Join-Path $dst 'package.json'))) { continue }
        if (& git -c core.fsmonitor=false -C $dst ls-files -- ":(glob)**/$pat/**" 2>$null | Select-Object -First 1) { $trackedIgn += "':(glob)**/$pat'" }
      }
      if ((Test-Path -LiteralPath (Join-Path $dst 'Cargo.toml') -PathType Leaf) -and (@('/target/', 'target/', '/target', 'target') | Where-Object { $giLines -ccontains $_ }) -and (& git -c core.fsmonitor=false -C $dst ls-files -- target 2>$null | Select-Object -First 1)) { $trackedIgn += "'target'" }
      if (& git -c core.fsmonitor=false -C $dst ls-files -- ':(glob)**/*.pyc' ':(glob)**/__pycache__/**' 2>$null | Select-Object -First 1) { $trackedIgn += "':(glob)**/__pycache__'", "':(glob)**/*.pyc'" }
      if ($trackedIgn.Count -gt 0) { Write-Host "note: git already tracks files the kit ignores (.gitignore does not apply to tracked files); to untrack them: git rm -r --cached --ignore-unmatch -- $($trackedIgn -join ' ')" }
    }
    $ErrorActionPreference = $pe
  }
} else { Block-Write '.gitignore' }
# Lint isolation (see install.sh): legacy eslintrc gets .eslintignore lines appended idempotently; flat config gets a note.
$pkgPath = Join-Path $dst 'package.json'
$hasFlat = [bool](Get-ChildItem -LiteralPath $dst -Filter 'eslint.config.*' -File -Force -ErrorAction SilentlyContinue)
$hasLegacy = [bool](Get-ChildItem -LiteralPath $dst -Filter '.eslintrc*' -File -Force -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath (Join-Path $dst '.eslintignore'))
$pkgText = ''
if (Test-Path -LiteralPath $pkgPath -PathType Leaf) { try { $pkgText = [System.IO.File]::ReadAllText($pkgPath) } catch { $pkgText = '' } }
if ($pkgText.Contains('"eslint') -or $pkgText -match '"lint"\s*:\s*"[^"]*eslint') { $hasLegacy = $true }
if ($hasFlat) {
  Write-Host 'note: eslint flat config detected: add ignores for scripts/factory-*, .claude/, .agents/, .open-factory/, .factory/lanes/, .factory/runs/ (ignores: [...] in eslint.config.*) so npm run lint does not lint the kit.'
} elseif ($hasLegacy) {
  if (Test-PlainWrite '.eslintignore') {
    $elExisted = Test-Path -LiteralPath (Join-Path $dst '.eslintignore')
    foreach ($g in 'scripts/factory-*', '.claude/', '.agents/', '.open-factory/', '.factory/lanes/', '.factory/runs/') {
      try { $addedLine = Add-Line (Join-Path $dst '.eslintignore') $g } catch { $warnings.Add(".eslintignore: could not add $g"); continue }
      if ($addedLine) { $script:elAdded.Add($g); if (-not $script:elState) { $script:elState = $(if ($elExisted) { 'appended' } else { 'created' }) } }
    }
    if ($script:elAdded.Count -gt 0) { Write-Host "note: added to .eslintignore so 'npm run lint' skips the kit: $($script:elAdded -join ' ') (a flat eslint config needs ignores: [...] instead)." }
  } else { Block-Write '.eslintignore' }
}
# Other tracked-file linters (see install.sh): list the kit paths to exclude; .prettierignore is appended idempotently when it exists or prettier is a dependency.
function Test-PkgHas([string]$needle) { $pkgText.Contains($needle) }
$lintTools = New-Object System.Collections.Generic.List[string]
$hasEditorcfg = (Test-Path -LiteralPath (Join-Path $dst '.ecrc')) -or (Test-PkgHas '"eclint"') -or (Test-PkgHas 'editorconfig-checker')
if ($hasEditorcfg) { $lintTools.Add('eclint/editorconfig') }
$hasPrettier = [bool](Get-ChildItem -LiteralPath $dst -Filter '.prettierrc*' -File -Force -ErrorAction SilentlyContinue) -or [bool](Get-ChildItem -LiteralPath $dst -Filter 'prettier.config.*' -File -Force -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath (Join-Path $dst '.prettierignore')) -or (Test-PkgHas '"prettier')
if ($hasPrettier) { $lintTools.Add('prettier') }
if ([bool](Get-ChildItem -LiteralPath $dst -Filter '.lintstagedrc*' -File -Force -ErrorAction SilentlyContinue) -or [bool](Get-ChildItem -LiteralPath $dst -Filter 'lint-staged.config.*' -File -Force -ErrorAction SilentlyContinue) -or (Test-PkgHas '"lint-staged"')) { $lintTools.Add('lint-staged') }
if (Test-Path -LiteralPath (Join-Path $dst '.pre-commit-config.yaml')) { $lintTools.Add('pre-commit') }
if ($hasPrettier) {
  if (Test-PlainWrite '.prettierignore') {
    $prExisted = Test-Path -LiteralPath (Join-Path $dst '.prettierignore')
    if ($oldPrettierignore -ceq 'created' -or $oldPrettierignore -ceq 'appended') { $script:prState = $oldPrettierignore }
    foreach ($g in 'scripts/factory-*', '.claude/', '.agents/', '.open-factory/', '.factory/') {
      try { $addedLine = Add-Line (Join-Path $dst '.prettierignore') $g } catch { $warnings.Add(".prettierignore: could not add $g"); continue }
      if ($addedLine) { $script:prAdded.Add($g); if (-not $script:prState) { $script:prState = $(if ($prExisted) { 'appended' } else { 'created' }) } }
    }
    if ($script:prAdded.Count -gt 0) { Write-Host "note: added the kit's files under these paths to .prettierignore: $($script:prAdded -join ' ')" }
  } else { Block-Write '.prettierignore' }
}
if ($lintTools.Count -gt 0) {
  Write-Host "note: found $($lintTools -join ', '): these may check every tracked file, and the kit's files (hooks, skills, scripts) are not your code, so exclude: .claude/ .agents/ .open-factory/ scripts/factory-* .factory/"
  Write-Host "      hints: eclint: add the paths to your eclint glob (for example a '!.claude/**' pattern in the script) or an .eclintignore if your wrapper reads one; prettier: .prettierignore (done above); lint-staged: narrow the globs in its config; pre-commit: add them to 'exclude:' in .pre-commit-config.yaml. The install does not fail either way."
}
if ((Test-Path -LiteralPath (Join-Path $dst 'pyproject.toml')) -and -not (Test-Path -LiteralPath (Join-Path $dst '.venv')) -and -not (Test-Path -LiteralPath (Join-Path $dst 'venv')) -and $env:OPEN_FACTORY_VENV -ne '1' -and -not ((Test-Path -LiteralPath (Join-Path $dst '.factory\stack.conf') -PathType Leaf) -and (Select-String -LiteralPath (Join-Path $dst '.factory\stack.conf') -Pattern '^python-venv=' -Quiet))) { Write-Host "note: Python checks run the tools on PATH; to run them from a project virtualenv instead, set python-venv=1 in .factory/stack.conf or OPEN_FACTORY_VENV=1 (docs/stacks.md in the kit)." }
if ((Test-Path -LiteralPath (Join-Path $dst 'pyproject.toml')) -or (Test-Path -LiteralPath (Join-Path $dst '.flake8')) -or (Test-Path -LiteralPath (Join-Path $dst '.golangci.yml'))) { Write-Host 'note: if ruff, flake8 or golangci-lint run over the whole repo, exclude scripts/factory-*, .claude/, .agents/, .open-factory/ and .factory/lanes/ so the kit does not fail your lint.' }
if (Test-Path -LiteralPath (Join-Path $dst 'package.json')) { Write-Host "note: lane worktrees live in .factory/lanes/ while lanes exist: add '.factory/**' to the exclude of vitest/jest (exclude: ['.factory/**']) and to tsconfig `"exclude`", or they run and compile the lane copies." }
if ($sel -contains 'codex')   { Copy-Tree 'dist\codex\.codex' '.codex' }
if ($sel -contains 'cursor')  { Copy-Tree 'dist\cursor\.cursor' '.cursor' }
if ($sel -contains 'gemini')  { Copy-Kit 'dist\gemini\GEMINI.md' 'GEMINI.md'; Install-Contract 'GEMINI.md' 'import'; Copy-Tree 'dist\gemini\.gemini' '.gemini' }
if ($sel -contains 'copilot') { Copy-Tree 'dist\copilot\.github' '.github' }

# Hook guards for the other tools: the shared wrapper (.agents/hooks/factory-guard.sh, installed above with
# .agents) runs the same guard scripts as Claude Code, so copy them beside it, plus each tool's hook config.
$hookTools = @(@('codex', 'cursor', 'gemini', 'copilot') | Where-Object { $sel -contains $_ })
foreach ($t in $hookTools) { Copy-Tree "adapters\hooks\$t" '' }
if ($hookTools.Count -gt 0) {
  foreach ($h in 'secret-guard', 'rust-panic-check', 'fmt-check', 'stack-check', 'audit-log') { Copy-Kit ".claude\hooks\$h.sh" ".agents\hooks\$h.sh" }
  if (-not (Get-Command jq -ErrorAction SilentlyContinue)) { $warnings.Add('jq is required by the hook guards; install it (without it the secret guard blocks file access, and on Copilot every tool call).') }
  $cfg = @{ codex = '.codex/hooks.json'; cursor = '.cursor/hooks.json'; gemini = '.gemini/settings.json'; copilot = '.github/hooks/open-factory.json' }
  foreach ($t in $hookTools) {
    if (Test-PathAny (Join-Path $dst ($cfg[$t] + '.factory-new'))) { $warnings.Add("$t hook guards are NOT active: your $($cfg[$t]) already exists; merge $($cfg[$t]).factory-new into it.") }
  }
}
if ($Workflow) {
  if (-not $useClaude) { $warnings.Add('--workflow runs Claude Code in CI, but you did not install the claude tool: add --tool claude (CLAUDE.md, skills and hook guards) for it to work as designed.') }
  Copy-Kit '.github\workflows\factory.yml' '.github\workflows\factory.yml'
  Copy-Kit 'scripts\factory-publish.sh' 'scripts\factory-publish.sh'
  $warnings.Add("issue-to-PR workflow installed but NOT active until you: add the ANTHROPIC_API_KEY secret, create a 'factory' label, enable Settings > Actions > General > 'Allow GitHub Actions to create and approve pull requests', and commit scripts/factory-stack.sh and scripts/factory-allowlist.sh (and .factory/stack.conf if you use one) to the default branch: the agent's allowed verification commands are generated from that copy's detected stack, so you do not edit --allowedTools. See docs/issue-to-pr.md in the kit.")
}

# Manifest: what this installer wrote (kit version, tools, content hashes), merged with what earlier runs recorded.
$kitVersion = ''
$pj = Join-Path $src '.claude-plugin\plugin.json'
if (Test-Path -LiteralPath $pj) { $vm = [regex]::Match([System.IO.File]::ReadAllText($pj), '"version": *"([^"]*)"'); if ($vm.Success) { $kitVersion = $vm.Groups[1].Value } }
$oldToolList = @($oldTools.Split(',') | Where-Object { $_ })
$allTools = ($AllTools | Where-Object { ($sel -contains $_) -or ($oldToolList -contains $_) }) -join ','
$merged = [System.Collections.Hashtable]::new($ordinal)
foreach ($k in $oldFiles.Keys) { $merged[$k] = $oldFiles[$k] }
foreach ($k in $newEntries.Keys) { $merged[$k] = $newEntries[$k] }
$mkeys = [string[]]@($merged.Keys); [System.Array]::Sort($mkeys, $ordinal)
$linkSet = [System.Collections.Hashtable]::new($ordinal)
foreach ($l in @($newLinks) + @($oldLinks)) { $linkSet[$l] = $true }
$lkeys = [string[]]@($linkSet.Keys); [System.Array]::Sort($lkeys, $ordinal)
if (Test-SafeWrite $manifestRel) {
  $mdir = Join-Path $dst '.open-factory'
  if (-not (Test-Path -LiteralPath $mdir)) { New-Item -ItemType Directory -Path $mdir -Force | Out-Null }
  $m = New-Object System.Collections.Generic.List[string]
  $m.Add('{'); $m.Add('  "kit": "open-factory",'); $m.Add("  `"version`": `"$kitVersion`","); $m.Add("  `"tools`": `"$allTools`",")
  $sm = if ($script:settingsMode) { $script:settingsMode } elseif ($oldSettingsMode) { $oldSettingsMode } else { 'none' }
  $m.Add("  `"settings`": `"$sm`","); $m.Add('  "files": {')
  for ($i = 0; $i -lt $mkeys.Count; $i++) { $m.Add("    `"$($mkeys[$i])`": `"$($merged[$mkeys[$i]])`"" + $(if ($i -lt $mkeys.Count - 1) { ',' } else { '' })) }
  $m.Add('  },')
  if ($lkeys.Count -eq 0) { $m.Add('  "links": [],') }
  else {
    $m.Add('  "links": [')
    for ($i = 0; $i -lt $lkeys.Count; $i++) { $m.Add("    `"$($lkeys[$i])`"" + $(if ($i -lt $lkeys.Count - 1) { ',' } else { '' })) }
    $m.Add('  ],')
  }
  $gs = $script:giState
  if (-not $gs) { if ($oldGitignore -ceq 'created') { $gs = 'created' } elseif ($oldGitignore -ceq 'appended' -or $oldGitignore -ceq 'true') { $gs = 'appended' } }
  $m.Add("  `"gitignore`": $(if ($gs) { '"' + $gs + '"' } else { 'false' }),")
  # ordinal sort, matching LC_ALL=C sort -u in install.sh (Sort-Object is culture-aware even with -CaseSensitive)
  $ig = [string[]]@(@(@($script:giAdded) + @($oldIgnored)) | Where-Object { $_ } | Select-Object -Unique)   # case-sensitive
  [System.Array]::Sort($ig, $ordinal)
  if ($ig.Count -eq 0) { $m.Add('  "ignored": []') }
  else {
    $m.Add('  "ignored": [')
    for ($i = 0; $i -lt $ig.Count; $i++) { $m.Add("    `"$($ig[$i])`"" + $(if ($i -lt $ig.Count - 1) { ',' } else { '' })) }
    $m.Add('  ]')
  }
  $es = $script:elState
  if (-not $es -and ($oldEslintignore -ceq 'created' -or $oldEslintignore -ceq 'appended')) { $es = $oldEslintignore }
  $m[$m.Count - 1] = $m[$m.Count - 1] + ','   # the ignored array is no longer the last key
  $m.Add("  `"eslintignore`": $(if ($es) { '"' + $es + '"' } else { 'false' }),")
  $eg = [string[]]@(@(@($script:elAdded) + @($oldEslintIgnored)) | Where-Object { $_ } | Select-Object -Unique)
  [System.Array]::Sort($eg, $ordinal)
  if ($eg.Count -eq 0) { $m.Add('  "eslintignored": [],') }
  else {
    $m.Add('  "eslintignored": [')
    for ($i = 0; $i -lt $eg.Count; $i++) { $m.Add("    `"$($eg[$i])`"" + $(if ($i -lt $eg.Count - 1) { ',' } else { '' })) }
    $m.Add('  ],')
  }
  $ps = $script:prState
  if (-not $ps -and ($oldPrettierignore -ceq 'created' -or $oldPrettierignore -ceq 'appended')) { $ps = $oldPrettierignore }
  $m.Add("  `"prettierignore`": $(if ($ps) { '"' + $ps + '"' } else { 'false' }),")
  $pg = [string[]]@(@(@($script:prAdded) + @($oldPrettierIgnored)) | Where-Object { $_ } | Select-Object -Unique)
  [System.Array]::Sort($pg, $ordinal)
  if ($pg.Count -eq 0) { $m.Add('  "prettierignored": []') }
  else {
    $m.Add('  "prettierignored": [')
    for ($i = 0; $i -lt $pg.Count; $i++) { $m.Add("    `"$($pg[$i])`"" + $(if ($i -lt $pg.Count - 1) { ',' } else { '' })) }
    $m.Add('  ]')
  }
  $m.Add('}')
  Write-LinesLf (Join-Path $dst '.open-factory\manifest.json') $m.ToArray()
}

foreach ($f in $conflicts) {
  if ($f -ceq '.agents/open-factory.md') { $warnings.Add("your $f differs from the kit's contract, so the kit's contract is not what is loaded; review $f.factory-new") }
  elseif ($f.StartsWith('.agents/hooks/')) { $warnings.Add("your $f differs from the kit's, so the kit's hook wrapper or guard is not what runs; review $f.factory-new") }
  elseif ($f.StartsWith('.claude/hooks/')) { $warnings.Add("your $f differs from the kit's, so the kit's guard is not what runs; review $f.factory-new") }
}
if ($warnings.Count -gt 0) {
  [Console]::Error.WriteLine(''); [Console]::Error.WriteLine('WARNING: the install is incomplete:')
  foreach ($w in $warnings) { [Console]::Error.WriteLine("  - $w") }
}
$guarded = (@(if ($useClaude) { 'claude' }) + $hookTools) -join ' '
if ($skippedRust -gt 0) { Write-Host "Skipped $skippedRust Rust-only file(s) (no Cargo.toml; stack: $otherStacks)." }
if ($instLog.Count -gt 0 -or $script:unchanged -gt 0) {
  $cats = ($instLog | Group-Object | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '
  $line = "installed $($instLog.Count) files"
  if ($cats) { $line += ": $cats" }
  if ($script:unchanged -gt 0) { $line += "; $($script:unchanged) unchanged" }
  if (-not $showFiles) { $line += ' (--verbose lists every file)' }
  Write-Host $line
}
Write-Host 'Also installed scripts/safe-merge.sh: a guarded PR merge (head contains base, CI green on that exact head, merge pinned to the SHA).'
Write-Host "Done ($($sel -join ',')). Hook guards installed for: $(if ($guarded) { $guarded } else { '(none)' }) (see adapters/README.md for what each enforces)."
Write-Host 'Note: hooks are bash scripts; on Windows they need Git Bash on PATH.'
if ($sel -cnotcontains 'claude') { Write-Host "NOTE: the secret guard covers agent tool calls only (with $($sel -join ',') via .agents/hooks, runtime UNVERIFIED; see adapters/README.md). Nothing blocks a human 'git add -f .env && git commit'." }
$inGit = $false
if (Get-Command git -ErrorAction SilentlyContinue) {
  $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  & git -C $dst rev-parse --git-dir *>$null
  $inGit = ($LASTEXITCODE -eq 0)
  $ErrorActionPreference = $prevEap
}
if ($inGit) {
  # pathspecs derived from the manifest (files and link entries, each validated: an old manifest is untrusted): top-level kit folders,
  # the workflow file by itself, top-level files. .factory/ is limited to stack.conf; *.factory-new and *.factory-backup are excluded.
  $mfPath = Join-Path $dst $manifestRel
  $top = @('.open-factory')
  $giEdited = ($oldIgnored.Count -gt 0) -or ($script:giAdded.Count -gt 0)
  if ($giEdited) { $top += '.gitignore' }
  $elEdited = ($oldEslintIgnored.Count -gt 0) -or ($script:elAdded.Count -gt 0)
  if ($elEdited) { $top += '.eslintignore' }
  $prEdited = ($oldPrettierIgnored.Count -gt 0) -or ($script:prAdded.Count -gt 0)
  if ($prEdited) { $top += '.prettierignore' }
  if (Test-Path -LiteralPath (Join-Path $dst '.factory\stack.conf') -PathType Leaf) { $top += '.factory/stack.conf' }
  if (Test-Path -LiteralPath $mfPath -PathType Leaf) {
    foreach ($ln in (Get-Content -LiteralPath $mfPath)) {
      $e = $null
      if ($ln -match '^    "([^"]+)": "[0-9a-f]+",?\s*$') { $e = $Matches[1] }
      elseif ($ln -match '^    "([^":]+):[a-z]+",?\s*$') { $e = $Matches[1] }
      if (-not $e -or -not (Test-ValidRel $e)) { continue }
      $parts = $e.Split('/')
      if ($parts[0] -ceq '.github' -and $parts[1] -ceq 'workflows') { $top += $e } elseif ($parts[0] -ceq '.github' -and $parts.Count -gt 2) { $top += "$($parts[0])/$($parts[1])" } elseif ($parts[0] -ceq '.github') { $top += $e } else { $top += $parts[0] }
    }
  }
  $q = { param($x) "'" + ($x -replace "'", "''") + "'" }
  $kitPaths = @($top | Sort-Object -Unique -CaseSensitive | Where-Object { Test-Path -LiteralPath (Join-Path $dst $_) } | ForEach-Object { & $q $_ })
  $exclP = @((& $q ':(exclude)*.factory-new'), (& $q ':(exclude)*.factory-backup'), (& $q ':(exclude,glob)**/.env'), (& $q ':(exclude,glob)**/.env.*'), (& $q ':(exclude).claude/settings.local.json'), (& $q ':(exclude).open-factory/audit'), (& $q ':(exclude).open-factory/trust'), (& $q ':(exclude).open-factory/scan'), (& $q ':(exclude).open-factory/audit.enabled'))
  # Exact kit FILES that .gitignore hides get 'git add -f' (never whole folders, which could also hold an ignored secret such as .gemini/.env).
  $forceFiles = @()
  $chkList = @()
  if (Test-Path -LiteralPath $mfPath -PathType Leaf) {
    foreach ($ln in (Get-Content -LiteralPath $mfPath)) {
      $e2 = $null
      if ($ln -match '^    "([^"]+)": "[0-9a-f]+",?\s*$') { $e2 = $Matches[1] }
      if ($e2 -and (Test-ValidRel $e2) -and (Test-Path -LiteralPath (Join-Path $dst $e2) -PathType Leaf)) { $chkList += $e2 }
    }
  }
  # top-level file entries (not folders) plus the manifest, .gitignore and stack.conf are checked too, as in install.sh
  foreach ($t in @($top | Sort-Object -Unique -CaseSensitive) + @('.open-factory/manifest.json', '.open-factory/risk-tiers.conf', '.gitignore', '.factory/stack.conf')) {
    if ($t -and (Test-Path -LiteralPath (Join-Path $dst $t) -PathType Leaf) -and ($chkList -cnotcontains $t)) { $chkList += $t }
  }
  if ($chkList.Count -gt 0) {
    $ignOut = @($chkList | & git --no-pager -c core.fsmonitor=false -C $dst check-ignore --no-index --stdin 2>$null)
    $ignSet = @()
    foreach ($ig in $ignOut) { if ($ig -and ($chkList -ccontains "$ig")) { $forceFiles += (& $q "$ig"); $ignSet += "$ig" } }
    # drop ignored entries from the plain add list (a plain git add refuses them)
    $kitPaths = @($top | Sort-Object -Unique -CaseSensitive | Where-Object { ($ignSet -cnotcontains $_) -and (Test-Path -LiteralPath (Join-Path $dst $_)) } | ForEach-Object { & $q $_ })
  }
  Write-Host ''
  Write-Host '+----------------------------------------------------------------------+'
  Write-Host '| NEXT STEP: commit the kit on your DEFAULT branch (then push)         |'
  Write-Host '+----------------------------------------------------------------------+'
  if ($forceFiles.Count -gt 0) {
    Write-Host 'WARNING: your .gitignore hides kit files, so a plain git add skips or refuses them; the commands below use git add -f for those exact files only (never whole folders).'
    Write-Host "  cd $(& $q $dst)"
    Write-Host "  git add -f -- $($forceFiles -join ' ') $($exclP -join ' ')"
    Write-Host "  git add -- $($kitPaths -join ' ') $($exclP -join ' ')"
    Write-Host "  git commit -m 'Add Open Factory'"
  } else {
    Write-Host "  cd $(& $q $dst) && git add -- $($kitPaths -join ' ') $($exclP -join ' ') && git commit -m 'Add Open Factory'"
  }
  Write-Host '  Why default branch: lanes, the headless runner and CI read scripts/factory-allowlist.sh from there.'
  if (Test-Path -LiteralPath (Join-Path $dst '.factory\stack.conf') -PathType Leaf) { Write-Host '  Land .factory/stack.conf on the default branch too, BEFORE starting lanes: it is a guard path, so later edits to it make a branch T3 (human review).' }
  Write-Host '  Audit log is opt-in (OPEN_FACTORY_AUDIT=1, see docs/audit-log.md in the kit). The secret guard is a regex guardrail, not a security boundary or sandbox.'
  Write-Host "  Secret guard: agent tool calls are guarded (Claude Code natively; other tools via .agents/hooks, runtime UNVERIFIED, see adapters/README.md). Nothing blocks a human 'git add -f .env && git commit'; --install-hook runs panic/fmt/stack checks only, not a secret check."
  if ($prEdited) { Write-Host '  .prettierignore was edited (the kit''s files under .claude/, .agents/, .open-factory/, .factory/ and scripts/factory-* were added; other kit folders for your tools are not covered).' }
  if ($elEdited) { Write-Host "  .eslintignore was edited (kit paths added so 'npm run lint' skips them)." }
  if ($giEdited) { Write-Host '  .gitignore was edited; also stage your own lockfiles (package-lock.json etc.) if the install created or changed them.' }
} else {
  Write-Host "Next: start your tool in $dst and describe an outcome."
}
