<#
.SYNOPSIS
  Install the Open Factory kit into a target Rust project (Windows; PowerShell 5.1+ or 7+).
.DESCRIPTION
  Mirrors install.sh. Never overwrites: existing files are kept and the kit's version is written
  beside them as *.factory-new. Safe to re-run. Tool names are matched case-insensitively and trimmed (slightly looser than install.sh).
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install.ps1 C:\path\to\project
#>
[CmdletBinding()]
param(
  [string]$Target = '.',
  # claude,codex,cursor,gemini,copilot | all | auto (default; falls back to claude). Mirrors install.sh --tool.
  [string[]]$Tool = @('auto')
)
$ErrorActionPreference = 'Stop'

$src = $PSScriptRoot
if (-not (Test-Path -LiteralPath $Target -PathType Container)) { [Console]::Error.WriteLine("error: target directory not found: $Target"); exit 1 }
$dst = (Resolve-Path -LiteralPath $Target).ProviderPath
$cmp = if ([System.IO.Path]::DirectorySeparatorChar -eq '\') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
function Resolve-Real([string]$p) { $i = Get-Item -LiteralPath $p -Force; if ($i.PSObject.Properties['Target'] -and $i.Target) { $t = @($i.Target)[0]; if (Test-Path -LiteralPath $t) { return (Resolve-Path -LiteralPath $t).ProviderPath } }; $p }
if ((Resolve-Real $src).TrimEnd('\','/').Equals((Resolve-Real $dst).TrimEnd('\','/'), $cmp)) { [Console]::Error.WriteLine('Target is the kit itself; pass a project directory.'); exit 1 }
function Test-SameBytes([string]$a, [string]$b) {
  $ba = [System.IO.File]::ReadAllBytes($a); $bb = [System.IO.File]::ReadAllBytes($b)
  if ($ba.Length -ne $bb.Length) { return $false }
  for ($i = 0; $i -lt $ba.Length; $i++) { if ($ba[$i] -ne $bb[$i]) { return $false } }
  return $true
}

function Copy-Kit([string]$rel, [string]$outRel) {
  $from = Join-Path $src $rel
  $out = Join-Path $dst $outRel
  $parent = Split-Path -Parent $out
  if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
  $shown = $outRel -replace '\\', '/'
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

function Copy-Tree([string]$dir, [string]$prefix) {
  $root = Join-Path $src $dir
  if (-not (Test-Path -LiteralPath $root -PathType Container)) { Write-Warning "kit has no $dir; skipped"; return }
  $rootLen = $root.TrimEnd('\','/').Length + 1
  Get-ChildItem -LiteralPath $root -Recurse -File -Force | Sort-Object FullName | ForEach-Object {
    $r = $_.FullName.Substring($rootLen)
    Copy-Kit (Join-Path $dir $r) (Join-Path $prefix $r)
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
  if (-not (Get-Command bash -ErrorAction SilentlyContinue)) { Write-Warning 'bash not found on PATH. The hooks run via bash; install Git for Windows (Git Bash).' }
}

# Portable core, always installed
Copy-Kit 'AGENTS.md' 'AGENTS.md'
# One source per thing (mirrors install.sh): Claude Code reads .claude/skills and .claude/rules.
if ($sel | Where-Object { $_ -ne 'claude' }) { Copy-Tree '.agents' '.agents' }
if (($sel -contains 'codex') -or ($sel -contains 'gemini')) { Copy-Tree 'rules-src' 'rules-src' }
if ($useClaude) {
  Copy-Kit 'CLAUDE.md' 'CLAUDE.md'
  Copy-Kit '.claude\settings.json' '.claude\settings.json'
  foreach ($d in 'agents', 'skills', 'hooks', 'rules') { Copy-Tree ".claude\$d" ".claude\$d" }
}
if ($sel -contains 'codex')   { Copy-Tree 'dist\codex\.codex' '.codex' }
if ($sel -contains 'cursor')  { Copy-Tree 'dist\cursor\.cursor' '.cursor' }
if ($sel -contains 'gemini')  { Copy-Kit 'dist\gemini\GEMINI.md' 'GEMINI.md'; Copy-Tree 'dist\gemini\.gemini' '.gemini' }
if ($sel -contains 'copilot') { Copy-Tree 'dist\copilot\.github' '.github' }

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

Write-Host "Done ($($sel -join ',')). Hook guards are enforced for Claude Code only; other tools get instructions, skills and agents."
if ($useClaude) { Write-Host 'Note: Claude Code hooks are bash scripts; on Windows they need Git Bash on PATH.' }
