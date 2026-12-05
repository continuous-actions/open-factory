# Tests for install.ps1. Usage: pwsh tests/install-ps1.ps1  (also runs on Windows PowerShell 5.1)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$inst = Join-Path $kit 'install.ps1'
$script:fail = 0
function Check([string]$name, [bool]$ok) { if ($ok) { Write-Host "ok   $name" } else { Write-Host "FAIL $name"; $script:fail = 1 } }
function NewDir { $d = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $d | Out-Null; $d }
function Run($t, $tool = 'all') {
  $ErrorActionPreference = 'Continue'
  $exe = (Get-Process -Id $PID).Path
  & $exe -NoProfile -ExecutionPolicy Bypass -File $inst $t -Tool $tool *>&1 | Out-Null
  $LASTEXITCODE
}

$w = NewDir
& $inst $w *>&1 | Out-Null
Check 'CLAUDE.md installed' (Test-Path (Join-Path $w 'CLAUDE.md'))
Check 'settings.json installed' (Test-Path (Join-Path $w '.claude\settings.json'))
$bad = 0
foreach ($d in 'agents', 'skills', 'hooks', 'rules') {
  Get-ChildItem (Join-Path $kit ".claude\$d") -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($kit.Length + 1)
    if (-not (Test-Path (Join-Path $w $rel))) { Write-Host "missing $rel"; $bad = 1 }
  }
}
Check 'all agents/skills/hooks/rules copied' ($bad -eq 0)
Check 'rules copied' (Test-Path (Join-Path $w '.claude\rules\rust.md'))
Check 'settings.json valid JSON' ($null -ne (Get-Content (Join-Path $w '.claude\settings.json') -Raw | ConvertFrom-Json))
Check 'gitignore entry' ((Get-Content (Join-Path $w '.gitignore')) -contains '.claude/settings.local.json')
# hooks keep LF endings (CRLF would break bash)
$hook = [System.IO.File]::ReadAllBytes((Join-Path $w '.claude\hooks\secret-guard.sh'))
Check 'hook bytes identical to kit' ([System.Linq.Enumerable]::SequenceEqual($hook, [System.IO.File]::ReadAllBytes((Join-Path $kit '.claude\hooks\secret-guard.sh'))))

Check 'installed hooks have LF endings' (@(Get-ChildItem (Join-Path $w '.claude\hooks') -File | Where-Object { [System.IO.File]::ReadAllBytes($_.FullName) -contains 13 }).Count -eq 0)

# idempotent
& $inst $w *>&1 | Out-Null
Check 'reinstall creates no .factory-new' (@(Get-ChildItem $w -Recurse -Force -Filter '*.factory-new').Count -eq 0)
Check 'gitignore entry not duplicated' (@((Get-Content (Join-Path $w '.gitignore')) | Where-Object { $_ -eq '.claude/settings.local.json' }).Count -eq 1)

# never overwrites
$w2 = NewDir
Set-Content (Join-Path $w2 'CLAUDE.md') 'mine' -NoNewline
& $inst $w2 *>&1 | Out-Null
Check 'existing file kept' ((Get-Content (Join-Path $w2 'CLAUDE.md') -Raw) -eq 'mine')
Check 'kit version beside it' (Test-Path (Join-Path $w2 'CLAUDE.md.factory-new'))

# .gitignore without trailing newline
$w3 = NewDir
[System.IO.File]::WriteAllText((Join-Path $w3 '.gitignore'), '.env')
& $inst $w3 *>&1 | Out-Null
$lines = Get-Content (Join-Path $w3 '.gitignore')
Check 'gitignore newline not glued' ($lines[0] -eq '.env' -and $lines -contains '.claude/settings.local.json')

# CRLF .gitignore keeps CRLF
$w4 = NewDir
[System.IO.File]::WriteAllText((Join-Path $w4 '.gitignore'), "target`r`n")
& $inst $w4 *>&1 | Out-Null
Check 'CRLF gitignore stays CRLF' ([System.IO.File]::ReadAllText((Join-Path $w4 '.gitignore')) -eq "target`r`n.claude/settings.local.json`r`n")

# tool selection
$w6 = NewDir
& $inst $w6 -Tool agents *>&1 | Out-Null
Check '-Tool agents skips .claude' (-not (Test-Path (Join-Path $w6 '.claude')))
Check 'unknown tool rejected' ((Run (NewDir) 'bogus') -eq 1)

$w7 = Join-Path (NewDir) 'br[ack]et'; New-Item -ItemType Directory $w7 | Out-Null
Check 'bracket path' ((Run $w7 'claude') -eq 0 -and (Test-Path -LiteralPath (Join-Path $w7 'CLAUDE.md')))
Check 'comma list' ((Run (NewDir) 'claude,agents') -eq 0)

# refuses the kit itself and missing dirs
Check 'refuses kit dir' ((Run $kit) -eq 1)
Check 'refuses missing dir' ((Run (Join-Path $w 'nope')) -eq 1)

# paths with spaces
$w5 = Join-Path (NewDir) 'my project'; New-Item -ItemType Directory $w5 | Out-Null
& $inst $w5 *>&1 | Out-Null
Check 'path with spaces' (Test-Path (Join-Path $w5 '.claude\settings.json'))

if ($script:fail) { exit 1 }
exit 0
