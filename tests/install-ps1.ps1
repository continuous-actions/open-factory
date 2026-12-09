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

function RunU($t) {
  $ErrorActionPreference = 'Continue'
  $exe = (Get-Process -Id $PID).Path
  & $exe -NoProfile -ExecutionPolicy Bypass -File $inst $t -Uninstall *>&1 | Out-Null
  $LASTEXITCODE
}

$w = NewDir
& $inst $w -Tool claude *>&1 | Out-Null
Check 'AGENTS.md installed' (Test-Path (Join-Path $w 'AGENTS.md'))
Check 'claude only: skills only under .claude' ((Test-Path (Join-Path $w '.claude\skills\understand-plan\SKILL.md')) -and -not (Test-Path (Join-Path $w '.agents')))
Check 'claude only: no rules-src' (-not (Test-Path (Join-Path $w 'rules-src')))
Check 'claude only: no .codex' (-not (Test-Path (Join-Path $w '.codex')))
Check 'CLAUDE.md installed' (Test-Path (Join-Path $w 'CLAUDE.md'))
Check 'settings.json installed' (Test-Path (Join-Path $w '.claude\settings.json'))
$script:bad = 0
foreach ($d in 'agents', 'skills', 'hooks', 'rules') {
  Get-ChildItem (Join-Path $kit ".claude\$d") -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($kit.Length + 1)
    if (-not (Test-Path (Join-Path $w $rel))) { Write-Host "missing $rel"; $script:bad = 1 }
  }
}
Check 'all agents/skills/hooks/rules copied' ($script:bad -eq 0)
Check 'rules copied' (Test-Path (Join-Path $w '.claude\rules\rust.md'))
Check 'settings.json valid JSON' ($null -ne (Get-Content (Join-Path $w '.claude\settings.json') -Raw | ConvertFrom-Json))
Check 'gitignore entry' ((Get-Content (Join-Path $w '.gitignore')) -contains '.claude/settings.local.json')
# hooks keep LF endings (CRLF would break bash)
$hook = [System.IO.File]::ReadAllBytes((Join-Path $w '.claude\hooks\secret-guard.sh'))
Check 'hook bytes identical to kit' ([System.Linq.Enumerable]::SequenceEqual($hook, [System.IO.File]::ReadAllBytes((Join-Path $kit '.claude\hooks\secret-guard.sh'))))

Check 'installed hooks have LF endings' (@(Get-ChildItem (Join-Path $w '.claude\hooks') -File | Where-Object { [System.IO.File]::ReadAllBytes($_.FullName) -contains 13 }).Count -eq 0)

# idempotent
& $inst $w -Tool claude *>&1 | Out-Null
Check 'reinstall creates no .factory-new' (@(Get-ChildItem $w -Recurse -Force -Filter '*.factory-new').Count -eq 0)
Check 'gitignore entry not duplicated' (@((Get-Content (Join-Path $w '.gitignore')) | Where-Object { $_ -eq '.claude/settings.local.json' }).Count -eq 1)

# never overwrites; instruction files get a pointer instead of a .factory-new
$w2 = NewDir
Set-Content (Join-Path $w2 'CLAUDE.md') 'mine' -NoNewline
New-Item -ItemType Directory (Join-Path $w2 '.claude\agents') -Force | Out-Null
Set-Content (Join-Path $w2 '.claude\agents\rust-specialist.md') 'custom' -NoNewline
& $inst $w2 -Tool claude *>&1 | Out-Null
Check 'existing CLAUDE.md kept' ((Get-Content (Join-Path $w2 'CLAUDE.md') -Raw).StartsWith('mine'))
Check 'CLAUDE.md imports contract' ((Get-Content (Join-Path $w2 'CLAUDE.md') -Raw).Contains('@.agents/open-factory.md'))
Check 'no CLAUDE.md.factory-new' (-not (Test-Path (Join-Path $w2 'CLAUDE.md.factory-new')))
Check 'existing agent kept' ((Get-Content (Join-Path $w2 '.claude\agents\rust-specialist.md') -Raw) -eq 'custom')
Check 'kit agent beside it' (Test-Path (Join-Path $w2 '.claude\agents\rust-specialist.md.factory-new'))
& $inst $w2 -Tool claude *>&1 | Out-Null
Check 'contract import not duplicated' (([regex]::Matches((Get-Content (Join-Path $w2 'CLAUDE.md') -Raw), '@\.agents/open-factory\.md')).Count -eq 1)

# existing settings.json: kit hooks merged in, backup kept, invalid JSON warns
$w12 = NewDir
New-Item -ItemType Directory (Join-Path $w12 '.claude') | Out-Null
Set-Content (Join-Path $w12 '.claude\settings.json') '{"permissions":{"deny":["Bash(rm -rf /)"]}}' -NoNewline
& $inst $w12 -Tool claude *>&1 | Out-Null
$merged = Get-Content (Join-Path $w12 '.claude\settings.json') -Raw | ConvertFrom-Json
Check 'settings merged keeps user deny rule' ($merged.permissions.deny -contains 'Bash(rm -rf /)')
Check 'settings merged adds kit hooks' ($null -ne $merged.hooks.PreToolUse)
Check 'settings backup written' (Test-Path (Join-Path $w12 '.claude\settings.json.factory-backup'))
$w13 = NewDir
New-Item -ItemType Directory (Join-Path $w13 '.claude') | Out-Null
Set-Content (Join-Path $w13 '.claude\settings.json') '{ not json' -NoNewline
& $inst $w13 -Tool claude *>&1 | Out-Null
Check 'invalid settings.json: kit copy beside it' (Test-Path (Join-Path $w13 '.claude\settings.json.factory-new'))

# symlinked CLAUDE.md -> AGENTS.md is left alone (skipped where symlinks are not permitted)
$w15 = NewDir
Set-Content (Join-Path $w15 'AGENTS.md') 'mine open-factory' -NoNewline
$linked = $false
try { New-Item -ItemType SymbolicLink -Path (Join-Path $w15 'CLAUDE.md') -Target 'AGENTS.md' -ErrorAction Stop | Out-Null; $linked = $true } catch { Write-Host 'skip symlink test (no symlink permission)' }
if ($linked) {
  & $inst $w15 -Tool claude *>&1 | Out-Null
  $agentsText = Get-Content (Join-Path $w15 'AGENTS.md') -Raw
  Check 'symlinked CLAUDE.md: no import line written through the link' (-not $agentsText.Contains('@.agents/open-factory.md'))
  Check 'AGENTS.md got exactly one pointer block' (([regex]::Matches($agentsText, 'open-factory:start')).Count -eq 1)
}

# a symlink that leads outside the target is never written through
$w16 = NewDir; $outside = NewDir
$linked2 = $false
try { New-Item -ItemType SymbolicLink -Path (Join-Path $w16 '.claude') -Target $outside -ErrorAction Stop | Out-Null; $linked2 = $true } catch { Write-Host 'skip outside-symlink test (no symlink permission)' }
if ($linked2) {
  & $inst $w16 -Tool claude *>&1 | Out-Null
  Check 'nothing written through outside symlink' (@(Get-ChildItem $outside -Recurse -Force).Count -eq 0)
  Check 'rest of the kit still installed' (Test-Path (Join-Path $w16 'AGENTS.md'))
}

# hook guards for non-claude tools
$w14 = NewDir
& $inst $w14 -Tool codex *>&1 | Out-Null
Check 'codex gets .agents skills and rules-src' ((Test-Path (Join-Path $w14 '.agents\skills')) -and (Test-Path (Join-Path $w14 'rules-src')))
Check 'codex hook wrapper installed' (Test-Path (Join-Path $w14 '.agents\hooks\factory-guard.sh'))
Check 'codex guard scripts installed' (Test-Path (Join-Path $w14 '.agents\hooks\secret-guard.sh'))
Check 'codex hooks.json installed' (Test-Path (Join-Path $w14 '.codex\hooks.json'))

# .gitignore without trailing newline
$w3 = NewDir
[System.IO.File]::WriteAllText((Join-Path $w3 '.gitignore'), '.env')
& $inst $w3 -Tool claude *>&1 | Out-Null
$lines = Get-Content (Join-Path $w3 '.gitignore')
Check 'gitignore newline not glued' ($lines[0] -eq '.env' -and $lines -contains '.claude/settings.local.json')

# CRLF .gitignore keeps CRLF
$w4 = NewDir
[System.IO.File]::WriteAllText((Join-Path $w4 '.gitignore'), "target`r`n")
& $inst $w4 -Tool claude *>&1 | Out-Null
Check 'CRLF gitignore stays CRLF' ([System.IO.File]::ReadAllText((Join-Path $w4 '.gitignore')) -eq "target`r`n.claude/settings.local.json`r`n")

# tool selection: non-claude tools need no jq, skip .claude and its gitignore entry
$w6 = NewDir
& $inst $w6 -Tool codex,cursor,gemini,copilot *>&1 | Out-Null
Check 'no .claude without claude tool' (-not (Test-Path (Join-Path $w6 '.claude')))
Check 'AGENTS.md always installed' (Test-Path (Join-Path $w6 'AGENTS.md'))
Check 'codex files' (Test-Path (Join-Path $w6 '.codex\agents'))
Check 'cursor rules' (Test-Path (Join-Path $w6 '.cursor\rules'))
Check 'gemini files' ((Test-Path (Join-Path $w6 'GEMINI.md')) -and (Test-Path (Join-Path $w6 '.gemini\agents')))
Check 'copilot files' (Test-Path (Join-Path $w6 '.github\agents'))
$w6g = @(Get-Content (Join-Path $w6 '.gitignore'))
Check 'gitignore secrets/local data without claude' (($w6g -contains '.env') -and ($w6g -contains '.factory/runs/') -and ($w6g -contains '.open-factory/audit/') -and ($w6g -contains '.factory/lanes/'))
Check 'no claude-only gitignore line without claude' (-not ($w6g -contains '.claude/settings.local.json'))
$w8 = NewDir
& $inst $w8 -Tool all *>&1 | Out-Null
Check '-Tool all installs everything' ((Test-Path (Join-Path $w8 '.claude\settings.json')) -and (Test-Path (Join-Path $w8 '.codex')) -and (Test-Path (Join-Path $w8 '.github\instructions')))
$w9 = NewDir
New-Item -ItemType Directory (Join-Path $w9 '.cursor') | Out-Null
& $inst $w9 *>&1 | Out-Null
Check 'auto detects existing .cursor' (Test-Path (Join-Path $w9 '.cursor\rules'))
Check 'unknown tool rejected' ((Run (NewDir) 'bogus') -eq 1)
Check 'mixed auto list rejected' ((Run (NewDir) 'codex,auto') -eq 1)
Check 'mixed all list rejected' ((Run (NewDir) 'claude,all') -eq 1)
$w10 = NewDir
& $inst $w10 -Tool all *>&1 | Out-Null
& $inst $w10 -Tool all *>&1 | Out-Null
Check 'all reinstall idempotent' (@(Get-ChildItem $w10 -Recurse -Force -Filter '*.factory-new').Count -eq 0)
$w11 = NewDir
New-Item -ItemType Directory (Join-Path $w11 '.github\instructions') -Force | Out-Null
& $inst $w11 *>&1 | Out-Null
Check 'auto detects copilot via .github/instructions' (Test-Path (Join-Path $w11 '.github\agents'))
Check 'auto does not install claude when only copilot detected' (-not (Test-Path (Join-Path $w11 'CLAUDE.md')))

$w7 = Join-Path (NewDir) 'br[ack]et'; New-Item -ItemType Directory $w7 | Out-Null
Check 'bracket path' ((Run $w7 'claude') -eq 0 -and (Test-Path -LiteralPath (Join-Path $w7 'CLAUDE.md')))
Check 'comma list' ((Run (NewDir) 'claude,codex') -eq 0)

# refuses the kit itself and missing dirs
Check 'refuses kit dir' ((Run $kit) -eq 1)
Check 'refuses missing dir' ((Run (Join-Path $w 'nope')) -eq 1)

# paths with spaces
$w5 = Join-Path (NewDir) 'my project'; New-Item -ItemType Directory $w5 | Out-Null
& $inst $w5 -Tool claude *>&1 | Out-Null
Check 'path with spaces' (Test-Path (Join-Path $w5 '.claude\settings.json'))


# ---- manifest, update, uninstall, workflow
function Get-FileTotal($dir) { @(Get-ChildItem -LiteralPath $dir -Recurse -Force -File | Where-Object { $_.Name -ne '.gitignore' }).Count }
$m1 = NewDir
& $inst $m1 -Tool claude,codex *>&1 | Out-Null
$mf = Join-Path $m1 '.open-factory\manifest.json'
Check 'manifest written' (Test-Path $mf)
Check 'manifest records version and a hash' ((Get-Content $mf -Raw) -match '"version": "[0-9]' -and (Get-Content $mf -Raw) -match '"AGENTS.md": "[0-9a-f]{64}"')
$before = [System.IO.File]::ReadAllBytes($mf)
& $inst $m1 -Tool claude,codex *>&1 | Out-Null
Check 'manifest idempotent' ([System.Linq.Enumerable]::SequenceEqual($before, [System.IO.File]::ReadAllBytes($mf)))
Check 'rerun no .factory-new' (@(Get-ChildItem $m1 -Recurse -Force -Filter '*.factory-new').Count -eq 0)

# update from a modified copy of the kit
$k2 = NewDir
Get-ChildItem -LiteralPath $kit -Force | Where-Object { $_.Name -ne '.git' } | Copy-Item -Destination $k2 -Recurse -Force
Add-Content -LiteralPath (Join-Path $k2 '.claude\agents\rust-specialist.md') "`n<!-- kit v2 -->" -NoNewline
Add-Content -LiteralPath (Join-Path $k2 '.claude\agents\test-engineer.md') "`n<!-- kit v2 -->" -NoNewline
Add-Content -LiteralPath (Join-Path $m1 '.claude\agents\test-engineer.md') "`n<!-- my edit -->" -NoNewline
& (Join-Path $k2 'install.ps1') $m1 -Tool claude,codex *>&1 | Out-Null
Check 'update overwrites untouched file' ((Get-Content (Join-Path $m1 '.claude\agents\rust-specialist.md') -Raw).Contains('kit v2'))
Check 'update keeps edited file' ((Get-Content (Join-Path $m1 '.claude\agents\test-engineer.md') -Raw).Contains('my edit') -and -not (Get-Content (Join-Path $m1 '.claude\agents\test-engineer.md') -Raw).Contains('kit v2'))
Check 'update leaves kit copy of edited file' (Test-Path (Join-Path $m1 '.claude\agents\test-engineer.md.factory-new'))
Check 'update: only one .factory-new' (@(Get-ChildItem $m1 -Recurse -Force -Filter '*.factory-new').Count -eq 1)

# uninstall
$ur = & $inst $m1 -Uninstall *>&1 | Out-String
Check 'uninstall keeps edited file' ((Test-Path (Join-Path $m1 '.claude\agents\test-engineer.md')) -and $ur.Contains('kept .claude/agents/test-engineer.md'))
Check 'uninstall removes unmodified files' (-not (Test-Path (Join-Path $m1 'AGENTS.md')) -and -not (Test-Path (Join-Path $m1 '.codex')))
Check 'uninstall removes manifest dir' (-not (Test-Path (Join-Path $m1 '.open-factory')))
Check 'uninstall leaves edit and its .factory-new only' ((Get-FileTotal $m1) -eq 2)
Check 'uninstall without a manifest fails' ((RunU $m1) -eq 1)

# uninstall restores your own files
$m2 = NewDir
New-Item -ItemType Directory (Join-Path $m2 '.claude') | Out-Null
[System.IO.File]::WriteAllText((Join-Path $m2 'AGENTS.md'), "# mine`n")
[System.IO.File]::WriteAllText((Join-Path $m2 'CLAUDE.md'), "x`n")
[System.IO.File]::WriteAllText((Join-Path $m2 '.gitignore'), "target`n")
[System.IO.File]::WriteAllText((Join-Path $m2 '.claude\settings.json'), "{`"permissions`":{`"deny`":[`"Bash(rm -rf /)`"]}}`n")
$orig = @{}
foreach ($n in 'AGENTS.md', 'CLAUDE.md', '.gitignore', '.claude\settings.json') { $orig[$n] = [System.IO.File]::ReadAllBytes((Join-Path $m2 $n)) }
& $inst $m2 -Tool claude *>&1 | Out-Null
Check 'installer linked your instruction files' ((Get-Content (Join-Path $m2 'AGENTS.md') -Raw).Contains('open-factory') -and (Get-Content (Join-Path $m2 'CLAUDE.md') -Raw).Contains('open-factory'))
& $inst $m2 -Uninstall *>&1 | Out-Null
foreach ($n in 'AGENTS.md', 'CLAUDE.md', '.gitignore', '.claude\settings.json') {
  Check "uninstall restores $n" ([System.Linq.Enumerable]::SequenceEqual($orig[$n], [System.IO.File]::ReadAllBytes((Join-Path $m2 $n))))
}
Check 'only original files remain' (@(Get-ChildItem $m2 -Recurse -Force -File).Count -eq 4)

# GNU-style flags and the opt-in workflow
$m3 = NewDir
& $inst $m3 --tool codex *>&1 | Out-Null
Check 'GNU-style --tool works' (Test-Path (Join-Path $m3 '.codex'))
Check 'workflow off by default' (-not (Test-Path (Join-Path $m3 '.github\workflows\factory.yml')))
$ErrorActionPreference = 'Continue'
$wout = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $inst $m3 --tool=codex --workflow *>&1 | Out-String
$ErrorActionPreference = 'Stop'
Check '--workflow installs workflow and publish script' ((Test-Path (Join-Path $m3 '.github\workflows\factory.yml')) -and (Test-Path (Join-Path $m3 'scripts\factory-publish.sh')))
Check '--workflow warns setup is needed' ($wout.Contains('NOT active until you'))
Check 'workflow files in manifest' ((Get-Content (Join-Path $m3 '.open-factory\manifest.json') -Raw).Contains('workflows/factory.yml'))
& $inst $m3 --uninstall *>&1 | Out-Null
Check '--uninstall removes workflow' (-not (Test-Path (Join-Path $m3 '.github\workflows\factory.yml')))

# ---- review hardening: hostile manifest, partial uninstall, settings refresh, CRLF, edited AGENTS.md
$h = NewDir; $hp = Join-Path $h 'proj'; New-Item -ItemType Directory (Join-Path $hp '.open-factory') | Out-Null
$victim = Join-Path $h 'victim.txt'; [System.IO.File]::WriteAllText($victim, "victim`n")
$vh = (Get-FileHash -LiteralPath $victim -Algorithm SHA256).Hash.ToLowerInvariant()
$evil = "{`n  `"kit`": `"open-factory`",`n  `"files`": {`n    `"../victim.txt`": `"$vh`"`n  },`n  `"links`": [`n    `"../victim.txt:pointer`"`n  ],`n  `"gitignore`": false`n}`n"
[System.IO.File]::WriteAllText((Join-Path $hp '.open-factory\manifest.json'), $evil)
$null = RunU $hp
Check 'uninstall ignores ../ manifest entries' (Test-Path -LiteralPath $victim)

$u = NewDir; & $inst $u --tool claude *>&1 | Out-Null
$k2 = NewDir; Copy-Item -Path (Join-Path $kit '*') -Destination $k2 -Recurse -Force
$sj = Join-Path $k2 '.claude\settings.json'
$j = Get-Content $sj -Raw | ConvertFrom-Json; $j.permissions.deny = @($j.permissions.deny) + 'Read(./zzz-secret)'
[System.IO.File]::WriteAllText($sj, ($j | ConvertTo-Json -Depth 20))
& (Join-Path $k2 'install.ps1') $u --tool claude *>&1 | Out-Null
Check 'update refreshes an untouched settings.json' ((Get-Content (Join-Path $u '.claude\settings.json') -Raw).Contains('zzz-secret'))
Check 'update takes no backup of the kit file' (-not (Test-Path (Join-Path $u '.claude\settings.json.factory-backup')))
$null = RunU $u
Check 'uninstall leaves no settings.json the user never had' (-not (Test-Path (Join-Path $u '.claude\settings.json')))

$v = NewDir; & $inst $v --tool claude *>&1 | Out-Null
[System.IO.File]::AppendAllText((Join-Path $v '.claude\settings.json'), ' ')
$vout = & $inst $v -Uninstall *>&1 | Out-String
Check 'modified settings.json kept with its guard scripts' ((Test-Path (Join-Path $v '.claude\settings.json')) -and (Test-Path (Join-Path $v '.claude\hooks\secret-guard.sh')) -and $vout.Contains('still run by a hook config'))

$c = NewDir
[System.IO.File]::WriteAllText((Join-Path $c 'AGENTS.md'), "# mine`r`n"); [System.IO.File]::WriteAllText((Join-Path $c 'CLAUDE.md'), "# mine`r`n"); [System.IO.File]::WriteAllText((Join-Path $c '.gitignore'), "target`r`n")
& $inst $c --tool claude *>&1 | Out-Null
& $inst $c -Uninstall *>&1 | Out-Null
Check 'uninstall removes links from CRLF files' (-not ([System.IO.File]::ReadAllText((Join-Path $c 'CLAUDE.md')).Contains('open-factory')) -and -not ([System.IO.File]::ReadAllText((Join-Path $c 'AGENTS.md')).Contains('open-factory')))
Check 'uninstall removes the .gitignore entry from a CRLF file' (-not ([System.IO.File]::ReadAllText((Join-Path $c '.gitignore')).Contains('settings.local')))

$x = NewDir; & $inst $x --tool claude *>&1 | Out-Null
[System.IO.File]::AppendAllText((Join-Path $x 'AGENTS.md'), "my rule`n")
& $inst $x --tool claude *>&1 | Out-Null
Check 'edited kit AGENTS.md gets no second contract' (-not (Test-Path (Join-Path $x '.agents\open-factory.md')))

# ---- brownfield settings.json: same-kit re-run, changed-kit update, edit then update then uninstall
function New-Brown([string]$name) {
  $d = NewDir; New-Item -ItemType Directory (Join-Path $d '.claude') | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $d '.claude\settings.json'), '{"permissions":{"deny":["Read(./secrets/**)"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo hi"}]}]}}' + "`n")
  & $inst $d --tool claude *>&1 | Out-Null
  $d
}
function Test-Keeps([string]$path) {
  $j = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
  $cmds = @($j.hooks.PreToolUse | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })
  (@($j.permissions.deny) -contains 'Read(./secrets/**)') -and ($cmds -contains 'echo hi') -and (@($cmds | Where-Object { $_ -like '*secret-guard*' }).Count -gt 0)
}
$y1 = New-Brown 'y1'; $y1s = Join-Path $y1 '.claude\settings.json'
$y1m1 = [System.IO.File]::ReadAllBytes($y1s)
& $inst $y1 --tool claude *>&1 | Out-Null
Check 'brownfield re-run with the same kit keeps rules and hook' ((Test-Keeps $y1s) -and [System.Linq.Enumerable]::SequenceEqual($y1m1, [System.IO.File]::ReadAllBytes($y1s)))

$y2 = New-Brown 'y2'; $y2s = Join-Path $y2 '.claude\settings.json'
& (Join-Path $k2 'install.ps1') $y2 --tool claude *>&1 | Out-Null
Check 'brownfield update with a changed kit adds the new rule and keeps yours' ((Test-Keeps $y2s) -and (Get-Content -LiteralPath $y2s -Raw).Contains('zzz-secret'))
& $inst $y2 -Uninstall *>&1 | Out-Null
Check 'uninstall after a brownfield update restores your original' ((Get-Content -LiteralPath $y2s -Raw).Contains('echo hi') -and -not (Get-Content -LiteralPath $y2s -Raw).Contains('secret-guard') -and -not (Test-Path -LiteralPath "$y2s.factory-backup"))

$y3 = New-Brown 'y3'; $y3s = Join-Path $y3 '.claude\settings.json'
$j3 = Get-Content -LiteralPath $y3s -Raw | ConvertFrom-Json
$j3 | Add-Member -NotePropertyName extraSetting -NotePropertyValue 'mine'
[System.IO.File]::WriteAllText($y3s, ($j3 | ConvertTo-Json -Depth 20))
& (Join-Path $k2 'install.ps1') $y3 --tool claude *>&1 | Out-Null
Check 'update after your edit keeps the edit and merges the kit' ((Test-Keeps $y3s) -and (Get-Content -LiteralPath $y3s -Raw).Contains('extraSetting') -and (Get-Content -LiteralPath $y3s -Raw).Contains('zzz-secret'))
$y3m2 = [System.IO.File]::ReadAllBytes($y3s)
$y3out = & $inst $y3 -Uninstall *>&1 | Out-String
Check 'uninstall after edit then update keeps your settings.json and the backup' ([System.Linq.Enumerable]::SequenceEqual($y3m2, [System.IO.File]::ReadAllBytes($y3s)) -and (Test-Path -LiteralPath "$y3s.factory-backup") -and $y3out.Contains('kept .claude/settings.json'))

# a committed manifest cannot make uninstall delete anything outside the kit's own paths, or inside .git
$g = NewDir; New-Item -ItemType Directory (Join-Path $g '.open-factory'), (Join-Path $g '.git'), (Join-Path $g 'src'), (Join-Path $g '.claude\.git') | Out-Null
$gf = @{ '.git/config' = 'x'; 'src/main.rs' = 'y'; '.claude/.git/x' = 'z' }
$gl = New-Object System.Collections.Generic.List[string]
foreach ($k in $gf.Keys) { [System.IO.File]::WriteAllText((Join-Path $g ($k -replace '/', '\')), $gf[$k]); $gl.Add("    `"$k`": `"" + (Get-FileHash -LiteralPath (Join-Path $g ($k -replace '/', '\')) -Algorithm SHA256).Hash.ToLowerInvariant() + '"') }
[System.IO.File]::WriteAllText((Join-Path $g '.open-factory\manifest.json'), "{`n  `"kit`": `"open-factory`",`n  `"files`": {`n" + ($gl -join ",`n") + "`n  },`n  `"links`": [],`n  `"gitignore`": false`n}`n")
$null = RunU $g
Check 'uninstall deletes only known kit paths, never .git' ((Test-Path -LiteralPath (Join-Path $g '.git\config')) -and (Test-Path -LiteralPath (Join-Path $g 'src\main.rs')) -and (Test-Path -LiteralPath (Join-Path $g '.claude\.git\x')))

# BOM and non-UTF-8 bytes in your instruction files survive an uninstall
$bm = NewDir
[System.IO.File]::WriteAllBytes((Join-Path $bm 'CLAUDE.md'), [byte[]](0xEF, 0xBB, 0xBF, 0x23, 0x20, 0xE9, 0x0A))
$bmOrig = [System.IO.File]::ReadAllBytes((Join-Path $bm 'CLAUDE.md'))
& $inst $bm --tool claude *>&1 | Out-Null
& $inst $bm -Uninstall *>&1 | Out-Null
Check 'uninstall keeps a BOM and non-UTF-8 bytes' ([System.Linq.Enumerable]::SequenceEqual($bmOrig, [System.IO.File]::ReadAllBytes((Join-Path $bm 'CLAUDE.md'))))

# uninstall removes an empty .gitignore the installer created
$ge = NewDir; & $inst $ge --tool claude *>&1 | Out-Null; & $inst $ge -Uninstall *>&1 | Out-Null
Check 'uninstall removes the .gitignore the installer created' (-not (Test-Path -LiteralPath (Join-Path $ge '.gitignore')))

# brownfield settings.json whose backup went missing: re-run and uninstall keep your merged settings
$y4 = New-Brown 'y4'; $y4s = Join-Path $y4 '.claude\settings.json'
Remove-Item -LiteralPath "$y4s.factory-backup" -Force
$y4out = & $inst $y4 --tool claude *>&1 | Out-String
Check 're-run without the backup keeps your merged settings and warns' ((Test-Keeps $y4s) -and $y4out.Contains('factory-backup is missing'))
$y4out = & $inst $y4 -Uninstall *>&1 | Out-String
Check 'uninstall without the backup keeps settings.json and the guard scripts it runs' ((Test-Keeps $y4s) -and (Test-Path -LiteralPath (Join-Path $y4 '.claude\hooks\secret-guard.sh')) -and $y4out.Contains('kept .claude/settings.json'))

# you edit the kit's own settings.json, re-run, uninstall: no backup of kit hooks, no dangling hooks
$y5 = NewDir; & $inst $y5 --tool claude *>&1 | Out-Null; $y5s = Join-Path $y5 '.claude\settings.json'
$j5 = Get-Content -LiteralPath $y5s -Raw | ConvertFrom-Json
$j5 | Add-Member -NotePropertyName extraSetting -NotePropertyValue 'mine'
[System.IO.File]::WriteAllText($y5s, ($j5 | ConvertTo-Json -Depth 20))
& $inst $y5 --tool claude *>&1 | Out-Null
Check 're-run after editing the kit settings.json takes no backup' (-not (Test-Path -LiteralPath "$y5s.factory-backup"))
& $inst $y5 -Uninstall *>&1 | Out-Null
$dangling = $false
foreach ($c in @((Get-Content -LiteralPath $y5s -Raw | ConvertFrom-Json).hooks.PSObject.Properties | ForEach-Object { $_.Value } | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })) {
  if ($c -match 'hooks/([A-Za-z0-9_-]+\.sh)' -and -not (Test-Path -LiteralPath (Join-Path $y5 ('.claude\hooks\' + $Matches[1])))) { $dangling = $true }
}
Check 'uninstall after that leaves no dangling hook and keeps your edit' ((-not $dangling) -and (Get-Content -LiteralPath $y5s -Raw).Contains('extraSetting'))

# a symlinked folder inside the target cannot lead a manifest entry into .git; Windows spellings of .git are refused
$sl = NewDir; New-Item -ItemType Directory (Join-Path $sl '.open-factory'), (Join-Path $sl '.git'), (Join-Path $sl '.claude'), (Join-Path $sl '.claude\GIT~1'), (Join-Path $sl '.claude\.git.') | Out-Null
[System.IO.File]::WriteAllText((Join-Path $sl '.git\HEAD'), "head`n"); [System.IO.File]::WriteAllText((Join-Path $sl '.claude\GIT~1\HEAD'), "x`n"); [System.IO.File]::WriteAllText((Join-Path $sl '.claude\.git.\HEAD'), "x`n")
$linked = $false
try { New-Item -ItemType SymbolicLink -Path (Join-Path $sl '.claude\x') -Target (Join-Path $sl '.git') -ErrorAction Stop | Out-Null; $linked = $true } catch { Write-Host 'skip  symlink creation needs privileges here' }
$hh = (Get-FileHash -LiteralPath (Join-Path $sl '.git\HEAD') -Algorithm SHA256).Hash.ToLowerInvariant()
$xh = (Get-FileHash -LiteralPath (Join-Path $sl '.claude\GIT~1\HEAD') -Algorithm SHA256).Hash.ToLowerInvariant()
[System.IO.File]::WriteAllText((Join-Path $sl '.open-factory\manifest.json'), "{`n  `"kit`": `"open-factory`",`n  `"files`": {`n    `".claude/.git./HEAD`": `"$xh`",`n    `".claude/GIT~1/HEAD`": `"$xh`",`n    `".claude/x/HEAD`": `"$hh`"`n  },`n  `"links`": [],`n  `"gitignore`": false`n}`n")
$null = RunU $sl
Check 'uninstall refuses Windows spellings of .git' ((Test-Path -LiteralPath (Join-Path $sl '.claude\GIT~1\HEAD')) -and (Test-Path -LiteralPath (Join-Path $sl '.claude\.git.\HEAD')))
if ($linked) { Check 'uninstall does not follow an in-target symlinked folder into .git' (Test-Path -LiteralPath (Join-Path $sl '.git\HEAD')) }

# a CRLF manifest is read the same way
$cr = NewDir; & $inst $cr --tool claude *>&1 | Out-Null
$crm = Join-Path $cr '.open-factory\manifest.json'
[System.IO.File]::WriteAllText($crm, ([System.IO.File]::ReadAllText($crm) -replace "`r?`n", "`r`n"))
& $inst $cr --tool claude *>&1 | Out-Null
Check 're-run with a CRLF manifest creates no .factory-new' (@(Get-ChildItem -LiteralPath $cr -Recurse -Force -Filter '*.factory-new').Count -eq 0)
[System.IO.File]::WriteAllText($crm, ([System.IO.File]::ReadAllText($crm) -replace "`r?`n", "`r`n"))
$null = RunU $cr
Check 'uninstall with a CRLF manifest removes the kit files' (-not (Test-Path -LiteralPath (Join-Path $cr 'AGENTS.md'))) 

# only a .gitignore the installer created is deleted when empty
$g1 = NewDir; [System.IO.File]::WriteAllBytes((Join-Path $g1 '.gitignore'), [byte[]]@())
& $inst $g1 --tool claude *>&1 | Out-Null
Check 'manifest says the .gitignore was appended to' ([System.IO.File]::ReadAllText((Join-Path $g1 '.open-factory\manifest.json')).Contains('"gitignore": "appended"'))
& $inst $g1 -Uninstall *>&1 | Out-Null
Check 'uninstall keeps an empty .gitignore that was yours' ((Test-Path -LiteralPath (Join-Path $g1 '.gitignore')) -and (Get-Item -LiteralPath (Join-Path $g1 '.gitignore')).Length -eq 0)
$g2 = NewDir; & $inst $g2 --tool claude *>&1 | Out-Null; & $inst $g2 --tool claude *>&1 | Out-Null
Check 'manifest keeps gitignore created across a re-run' ([System.IO.File]::ReadAllText((Join-Path $g2 '.open-factory\manifest.json')).Contains('"gitignore": "created"'))

# .eslintignore is tracked in the manifest and undone on uninstall; the stack lines are anchored; keep-while-on-disk
$e1 = NewDir; [System.IO.File]::WriteAllText((Join-Path $e1 'package.json'), '{"devDependencies":{"eslint":"^8"}}'); [System.IO.File]::WriteAllText((Join-Path $e1 'pyproject.toml'), "[project]`nname='x'`n")
New-Item -ItemType Directory (Join-Path $e1 'node_modules') | Out-Null; New-Item -ItemType Directory (Join-Path $e1 'build') | Out-Null
& $inst $e1 -Tool claude *>&1 | Out-Null
$e1m = [System.IO.File]::ReadAllText((Join-Path $e1 '.open-factory\manifest.json'))
Check 'eslintignore created and recorded' ((Test-Path -LiteralPath (Join-Path $e1 '.eslintignore')) -and $e1m.Contains('"eslintignore": "created"') -and $e1m.Contains('"eslintignored": ['))
Check 'gitignore has anchored /build/ and /dist/' (((Get-Content (Join-Path $e1 '.gitignore')) -contains '/build/') -and ((Get-Content (Join-Path $e1 '.gitignore')) -contains '/dist/'))
Check 'manifest is still valid JSON' ($null -ne ($e1m | ConvertFrom-Json))
& $inst $e1 -Uninstall *>&1 | Out-Null
Check 'uninstall removes the created .eslintignore' (-not (Test-Path -LiteralPath (Join-Path $e1 '.eslintignore')))
Check 'uninstall keeps node_modules/ and /build/ while on disk' (((Get-Content (Join-Path $e1 '.gitignore')) -contains 'node_modules/') -and ((Get-Content (Join-Path $e1 '.gitignore')) -contains '/build/') -and -not ((Get-Content (Join-Path $e1 '.gitignore')) -contains '/dist/'))
Check 'uninstall leaves a stub manifest recording the kept lines' ((Test-Path -LiteralPath (Join-Path $e1 '.open-factory\manifest.json')) -and [System.IO.File]::ReadAllText((Join-Path $e1 '.open-factory\manifest.json')).Contains('"node_modules/"'))
& $inst $e1 -Tool claude *>&1 | Out-Null
Check 'reinstall restores created state from the stub' ([System.IO.File]::ReadAllText((Join-Path $e1 '.open-factory\manifest.json')).Contains('"gitignore": "created"'))
# the user's own .gitignore is never truncated or rewritten
$u1 = NewDir; [System.IO.File]::WriteAllText((Join-Path $u1 'package.json'), '{}'); [System.IO.File]::WriteAllText((Join-Path $u1 '.gitignore'), "node_modules/`ndist/`n"); New-Item -ItemType Directory (Join-Path $u1 'node_modules') | Out-Null
& $inst $u1 -Tool claude *>&1 | Out-Null
Remove-Item -Recurse -Force (Join-Path $u1 'node_modules')
& $inst $u1 -Uninstall *>&1 | Out-Null
Check 'user node_modules/ + dist/ survive install, rm, uninstall' ((Test-Path -LiteralPath (Join-Path $u1 '.gitignore')) -and ((Get-Content (Join-Path $u1 '.gitignore')) -contains 'dist/') -and ((Get-Content (Join-Path $u1 '.gitignore')) -contains 'node_modules/') -and -not ((Get-Content (Join-Path $u1 '.gitignore')) -contains '.env'))
$u2 = NewDir; [System.IO.File]::WriteAllText((Join-Path $u2 'Cargo.toml'), "[package]`nname='x'`n"); [System.IO.File]::WriteAllText((Join-Path $u2 '.gitignore'), "target/`n")
& $inst $u2 -Tool claude *>&1 | Out-Null
Check 'user target/ stays as written' (((Get-Content (Join-Path $u2 '.gitignore')) -contains 'target/') -and -not ((Get-Content (Join-Path $u2 '.gitignore')) -contains '/target/'))
$e2 = NewDir; [System.IO.File]::WriteAllText((Join-Path $e2 'package.json'), '{"scripts":{"lint":"prettier ."}}')
& $inst $e2 -Tool claude *>&1 | Out-Null
Check 'non-eslint lint script: no .eslintignore' (-not (Test-Path -LiteralPath (Join-Path $e2 '.eslintignore')))

# other linters: .prettierignore is recorded and undone; secret-commit guard and .env warnings (UNVERIFIED here: pwsh absent when written)
$q1 = NewDir; [System.IO.File]::WriteAllText((Join-Path $q1 'package.json'), '{"devDependencies":{"eclint":"^2","prettier":"^3"}}'); [System.IO.File]::WriteAllText((Join-Path $q1 '.prettierignore'), "dist`n")
$q1out = (& $inst $q1 -Tool codex *>&1 | Out-String)
$q1m = [System.IO.File]::ReadAllText((Join-Path $q1 '.open-factory\manifest.json'))
Check 'linters: note lists the kit paths and eclint hint' ($q1out.Contains('eclint/editorconfig') -and $q1out.Contains('.eclintignore') -and $q1out.Contains('scripts/factory-*'))
Check 'prettierignore appended and recorded' (((Get-Content (Join-Path $q1 '.prettierignore')) -contains '.claude/') -and $q1m.Contains('"prettierignore": "appended"') -and $null -ne ($q1m | ConvertFrom-Json))
Check 'secret guard wording: agent tool calls, nothing blocks a human commit' ($q1out.Contains('the secret guard covers agent tool calls only') -and $q1out.Contains('Nothing blocks a human') -and $q1out.Contains('not a secret check') -and -not $q1out.Contains('Claude Code hook only'))
& $inst $q1 -Uninstall *>&1 | Out-Null
Check 'uninstall removes the added .prettierignore lines, keeps yours' (@(Get-Content (Join-Path $q1 '.prettierignore')).Count -eq 1)
$q2 = NewDir; & git -C $q2 init -q 2>$null; & $inst $q2 -Tool claude *>&1 | Out-Null
[System.IO.File]::WriteAllText((Join-Path $q2 '.env'), "A=1`n")
$q2out = (& $inst $q2 -Uninstall *>&1 | Out-String)
Check 'uninstall warns that .env is no longer ignored' ($q2out.Contains('.env is no longer ignored'))
$q3 = NewDir; [System.IO.File]::WriteAllText((Join-Path $q3 'pyproject.toml'), "[project]`nname='x'`n")
Check 'python venv hint' ((& $inst $q3 -Tool claude *>&1 | Out-String).Contains('python-venv=1'))

if ($script:fail) { exit 1 }
exit 0
