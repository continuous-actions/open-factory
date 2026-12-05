<#
.SYNOPSIS
  Install the Open Factory kit into a target Rust project (Windows PowerShell 5.1+ or PowerShell 7+).
.DESCRIPTION
  Mirrors install.sh. Never overwrites: existing files are kept and the kit's version is written
  beside them as *.factory-new. Safe to re-run.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install.ps1 C:\path\to\project
#>
[CmdletBinding()]
param(
  [string]$Target = '.',
  # Which tool adapters to install: all (default) or a comma-separated list of: agents, claude, cursor, copilot, gemini.
  # Paths missing from the kit are skipped, so this keeps working as adapters are added or moved.
  [string[]]$Tool = @('all')
)
$ErrorActionPreference = 'Stop'

$src = $PSScriptRoot
if (-not (Test-Path -LiteralPath $Target -PathType Container)) { [Console]::Error.WriteLine("error: target directory not found: $Target"); exit 1 }
$dst = (Resolve-Path -LiteralPath $Target).ProviderPath
$cmp = if ([System.IO.Path]::DirectorySeparatorChar -eq '\') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
function Resolve-Real([string]$p) { $i = Get-Item -LiteralPath $p -Force; if ($i.PSObject.Properties['Target'] -and $i.Target) { $t = @($i.Target)[0]; if (Test-Path -LiteralPath $t) { return (Resolve-Path -LiteralPath $t).ProviderPath } }; $p }
if ((Resolve-Real $src).TrimEnd('\','/').Equals((Resolve-Real $dst).TrimEnd('\','/'), $cmp)) { [Console]::Error.WriteLine('Target is the kit itself; pass a project directory.'); exit 1 }
# tool -> kit paths (files or directories, relative to the kit root)
$Adapters = [ordered]@{
  agents  = @('AGENTS.md')
  claude  = @('CLAUDE.md', '.claude\settings.json', '.claude\agents', '.claude\skills', '.claude\hooks', '.claude\rules')
  cursor  = @('.cursor\rules')
  copilot = @('.github\copilot-instructions.md', '.github\instructions')
  gemini  = @('GEMINI.md')
}
$sel = @($Tool | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
if ($sel -contains 'all') { $sel = @($Adapters.Keys) }
if ($sel.Count -eq 0) { [Console]::Error.WriteLine('error: -Tool is empty'); exit 1 }
foreach ($t in $sel) { if (-not $Adapters.Contains($t)) { [Console]::Error.WriteLine("error: unknown tool '$t' (choose from: all, $($Adapters.Keys -join ', '))"); exit 1 } }
$useClaude = ($sel -contains 'claude') -and ((Test-Path -LiteralPath (Join-Path $src '.claude')) -or (Test-Path -LiteralPath (Join-Path $src 'CLAUDE.md')))
if ($useClaude) {
  if (-not (Get-Command jq -ErrorAction SilentlyContinue)) { [Console]::Error.WriteLine('error: jq is required by the Claude Code hooks; install it (winget install jqlang.jq) and re-run.'); exit 1 }
  if (-not (Get-Command bash -ErrorAction SilentlyContinue)) { Write-Warning 'bash not found on PATH. The hooks run via bash; install Git for Windows (Git Bash) or WSL.' }
}

function Test-SameBytes([string]$a, [string]$b) {
  $fa = Get-Item -LiteralPath $a; $fb = Get-Item -LiteralPath $b
  if ($fa.Length -ne $fb.Length) { return $false }
  $ba = [System.IO.File]::ReadAllBytes($a); $bb = [System.IO.File]::ReadAllBytes($b)
  for ($i = 0; $i -lt $ba.Length; $i++) { if ($ba[$i] -ne $bb[$i]) { return $false } }
  return $true
}

function Copy-Kit([string]$rel) {
  $from = Join-Path $src $rel
  $out = Join-Path $dst $rel
  $parent = Split-Path -Parent $out
  if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
  $shown = $rel -replace '\\', '/'
  # -Force so hidden/symlink entries are seen too
  if ($null -ne (Get-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue)) {
    if ((Test-Path -LiteralPath $out -PathType Leaf) -and (Test-SameBytes $from $out)) { Write-Host "unchanged $shown" }
    else {
      Copy-Item -LiteralPath $from -Destination "$out.factory-new" -Force
      Write-Host "kept existing $shown (kit version: $shown.factory-new, merge by hand)"
    }
  } else {
    Copy-Item -LiteralPath $from -Destination $out
    Write-Host "installed $shown"
  }
}

$srcRoot = $src.TrimEnd('\','/')
foreach ($t in $sel) {
  $found = $false
  foreach ($spec in $Adapters[$t]) {
    $p = Join-Path $src $spec
    if (Test-Path -LiteralPath $p) { $found = $true }
    if (Test-Path -LiteralPath $p -PathType Leaf) { Copy-Kit $spec }
    elseif (Test-Path -LiteralPath $p -PathType Container) {
      Get-ChildItem -LiteralPath $p -Recurse -File -Force | Sort-Object FullName | ForEach-Object { Copy-Kit ($_.FullName.Substring($srcRoot.Length + 1)) }
    }
  }
  if (-not $found) { Write-Warning "tool '$t': this kit version ships no files for it; nothing installed." }
}

# .gitignore: append .claude/settings.local.json once, never gluing onto a last line without newline.
if ($useClaude) {
$gi = Join-Path $dst '.gitignore'
$entry = '.claude/settings.local.json'
if (-not (Test-Path -LiteralPath $gi)) { [System.IO.File]::WriteAllBytes($gi, [byte[]]@()) }
$bytes = [System.IO.File]::ReadAllBytes($gi)
$text = [System.Text.Encoding]::UTF8.GetString($bytes)
$has = $false
foreach ($line in ($text -split "`n")) { if ($line.TrimEnd("`r") -ceq $entry) { $has = $true; break } }
if (-not $has) {
  $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
  $add = ''
  if ($bytes.Length -gt 0 -and $bytes[$bytes.Length - 1] -ne 10) { $add = $eol }
  $add += $entry + $eol
  $nb = [System.Text.Encoding]::UTF8.GetBytes($add)
  $fs = [System.IO.File]::Open($gi, [System.IO.FileMode]::Append)
  try { $fs.Write($nb, 0, $nb.Length) } finally { $fs.Dispose() }
}
}

Write-Host "Done. Open $dst in your coding agent and describe what you want built."
if ($useClaude) { Write-Host 'Note: Claude Code hooks are bash scripts; on Windows they need Git Bash (or WSL) on PATH.' }
