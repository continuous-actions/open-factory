<#
.SYNOPSIS
  Install the Open Factory kit into a target Rust project (Windows; PowerShell 5.1+ or 7+).
.DESCRIPTION
  Mirrors install.sh. Never overwrites: existing files are kept and the kit's version is written
  beside them as *.factory-new. Safe to re-run. Differences from install.sh: tool names are matched case-insensitively and trimmed, and CRLF line endings in .gitignore and instruction files are preserved and recognised.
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
function Test-SameContent([string]$a, [string]$b) {
  $ba = [System.IO.File]::ReadAllBytes($a); $bb = [System.IO.File]::ReadAllBytes($b)
  if ($ba.Length -ne $bb.Length) { return $false }
  for ($i = 0; $i -lt $ba.Length; $i++) { if ($ba[$i] -ne $bb[$i]) { return $false } }
  return $true
}

$conflicts = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object System.Text.UTF8Encoding($false)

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
function Block-Write([string]$rel) {
  $shown = $rel -replace '\\', '/'
  $warnings.Add("$shown is, or sits inside, a symlink that points outside the target, so the installer did not write it")
  Write-Host "skipped $shown (symlink leads outside the target)"
}

function Copy-Kit([string]$rel, [string]$outRel) {
  $from = Join-Path $src $rel
  $out = Join-Path $dst $outRel
  $shown = $outRel -replace '\\', '/'
  if (-not (Test-SafeWrite $outRel) -or -not (Test-SafeWrite "$outRel.factory-new")) { Block-Write $outRel; return }
  # instruction files: never leave a .factory-new, Install-Contract wires them up instead
  if (@('AGENTS.md', 'CLAUDE.md', 'GEMINI.md') -contains $shown -and (Test-PathAny $out)) { Write-Host "kept existing $shown"; return }
  $parent = Split-Path -Parent $out
  if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
  if (Test-PathAny $out) {
    if ((Test-Path -LiteralPath $out -PathType Leaf) -and (Test-SameContent $from $out)) { Write-Host "unchanged $shown" }
    else {
      Copy-Item -LiteralPath $from -Destination "$out.factory-new" -Force
      $conflicts.Add($shown)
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
  foreach ($l in ($text -split "`n")) { if ($l.TrimEnd("`r") -ceq $line) { return } }
  $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
  $add = ''
  if ($bytes.Length -gt 0 -and $bytes[$bytes.Length - 1] -ne 10) { $add = $eol }
  Add-RawText $path ($add + $line + $eol)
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
  $text = [System.IO.File]::ReadAllText($f)
  if ($text.TrimEnd("`r", "`n") -ceq '@AGENTS.md') { return }
  Copy-Kit 'AGENTS.md' '.agents\open-factory.md'   # the kit contract, only written when an existing file needs a link to it
  if ($style -eq 'import') {
    foreach ($l in ($text -split "`n")) { if ($l -ceq '@.agents/open-factory.md') { return } }
    Add-Line $f '@.agents/open-factory.md'
  } else {
    if ($text.Contains('open-factory:start')) { return }
    Add-RawText $f "`n<!-- open-factory:start -->`nOpen Factory contract: read .agents/open-factory.md and follow it for all engineering work in this repo.`n<!-- open-factory:end -->`n"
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
  if (-not (Test-PathAny $ex)) { Copy-Kit '.claude\settings.json' '.claude\settings.json'; return }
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
  if (Test-SameContent $kit $ex) { Write-Host 'unchanged .claude/settings.json'; return }
  $prog = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N') + '.jq')
  [System.IO.File]::WriteAllText($prog, $MergeFilter.Replace("`r", ''), $utf8)
  try { $merged = Invoke-JqRaw @('-s', '-f', $prog, $ex, $kit) } finally { Remove-Item -LiteralPath $prog -Force -ErrorAction SilentlyContinue }
  if ($null -ne $merged) {
    $old = [System.IO.File]::ReadAllBytes($ex)
    if ([System.Linq.Enumerable]::SequenceEqual([byte[]]$old, [byte[]]$merged)) { Write-Host 'unchanged .claude/settings.json (kit guards already present)' }
    else {
      Copy-Item -LiteralPath $ex -Destination "$ex.factory-backup" -Force
      [System.IO.File]::WriteAllBytes($ex, [byte[]]$merged)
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
if ($useClaude) {
  Copy-Kit 'CLAUDE.md' 'CLAUDE.md'
  Install-Contract 'CLAUDE.md' 'import'
  Merge-ClaudeConfig
  foreach ($d in 'agents', 'skills', 'hooks', 'rules') { Copy-Tree ".claude\$d" ".claude\$d" }
  if (Test-SafeWrite '.gitignore') { Add-Line (Join-Path $dst '.gitignore') '.claude/settings.local.json' } else { Block-Write '.gitignore' }
}
if ($sel -contains 'codex')   { Copy-Tree 'dist\codex\.codex' '.codex' }
if ($sel -contains 'cursor')  { Copy-Tree 'dist\cursor\.cursor' '.cursor' }
if ($sel -contains 'gemini')  { Copy-Kit 'dist\gemini\GEMINI.md' 'GEMINI.md'; Install-Contract 'GEMINI.md' 'import'; Copy-Tree 'dist\gemini\.gemini' '.gemini' }
if ($sel -contains 'copilot') { Copy-Tree 'dist\copilot\.github' '.github' }

# Hook guards for the other tools: the shared wrapper (.agents/hooks/factory-guard.sh, installed above with
# .agents) runs the same guard scripts as Claude Code, so copy them beside it, plus each tool's hook config.
$hookTools = @(@('codex', 'cursor', 'gemini', 'copilot') | Where-Object { $sel -contains $_ })
foreach ($t in $hookTools) { Copy-Tree "adapters\hooks\$t" '' }
if ($hookTools.Count -gt 0) {
  foreach ($h in 'secret-guard', 'rust-panic-check', 'fmt-check') { Copy-Kit ".claude\hooks\$h.sh" ".agents\hooks\$h.sh" }
  if (-not (Get-Command jq -ErrorAction SilentlyContinue)) { $warnings.Add('jq is required by the hook guards; install it (without it the secret guard blocks file access, and on Copilot every tool call).') }
  $cfg = @{ codex = '.codex/hooks.json'; cursor = '.cursor/hooks.json'; gemini = '.gemini/settings.json'; copilot = '.github/hooks/open-factory.json' }
  foreach ($t in $hookTools) {
    if (Test-PathAny (Join-Path $dst ($cfg[$t] + '.factory-new'))) { $warnings.Add("$t hook guards are NOT active: your $($cfg[$t]) already exists; merge $($cfg[$t]).factory-new into it.") }
  }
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
Write-Host "Done ($($sel -join ',')). Hook guards installed for: $(if ($guarded) { $guarded } else { '(none)' }) (see adapters/README.md for what each enforces)."
Write-Host 'Note: hooks are bash scripts; on Windows they need Git Bash on PATH.'
$inGit = $false
if (Get-Command git -ErrorAction SilentlyContinue) {
  $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  & git -C $dst rev-parse --git-dir *>$null
  $inGit = ($LASTEXITCODE -eq 0)
  $ErrorActionPreference = $prevEap
}
if ($inGit) {
  $kitPaths = @('AGENTS.md', 'CLAUDE.md', 'GEMINI.md', '.agents', '.claude', '.codex', '.cursor', '.gemini', '.github/instructions', '.github/agents', 'rules-src', 'scripts/factory-check.sh', 'scripts/pr-guard-paths.sh', '.gitignore') | Where-Object { Test-Path -LiteralPath (Join-Path $dst $_) }
  Write-Host "Next: commit the kit on its own (cd $dst && git add $($kitPaths -join ' ') && git commit -m 'Add Open Factory'), then start your tool and describe an outcome."
} else {
  Write-Host "Next: start your tool in $dst and describe an outcome."
}
