#Requires -Version 5.1
<#
.SYNOPSIS
    Deploys the shared pace/context/rate-limit gate hooks to each CLI's expected location (MAT-T94).

.DESCRIPTION
    pace-gate.py and rl-check.py (plus the Claude-only log-user-input.ps1) used to
    live ONLY as loose, untracked files directly under the Claude home (e.g. C:\Users\ryand\.claude\)
    -- a single disk loss would have destroyed them, with no git history anywhere. They are now
    tracked at shared/hooks/ in this repo (synced out to the workspace-root mindattic-agent-standard/
    mirror by sync-workspace-copy.ps1, same as shared/statusline.ps1 and
    shared/hooks/quickload-on-do.ps1 already are).

    This script repoints each CLI's own config at the mirror copy by absolute path, matching the
    convention share-scripts.ps1 already established for the statusline and the quickload hook:
      - Claude Code:  ~/.claude/settings.json          hooks.<Event>[].hooks[].command
      - Codex:        ~/.codex/hooks.json               hooks.<Event>[].hooks[].command
      - Kimi:         ~/.kimi-code/config.toml          [[hooks]] command = '...'

    It only ever rewrites a command string that still names one of the old loose-file paths; a
    command already pointing at the shared copy, or at something else entirely (a different script,
    a provider argument appended after the path, a timeout), is left alone except for that one
    substring swap -- "python \"...\\pace-gate.py\"" becomes "python \"<shared>\\pace-gate.py\"" and
    nothing else about the command changes. Every file this script edits is backed up first (same
    backup convention as share-scripts.ps1: $env:LOCALAPPDATA\MindAttic\install-hooks-backup\<stamp>).

    It also wires the test gate (MAT-T121, shared/hooks/test-gate.py: the no-test GOLDEN RULE) into every CLI
    where it isn't wired yet -- added, never duplicated, never touching any other hook:
      - Claude Code:  UserPromptSubmit, SubagentStart, PreToolUse (Bash|PowerShell|Monitor) in ~/.claude/settings.json
                      and in each ~/.claude-accounts/<login>/settings.json (MindAttic.Orchestrator derives those from
                      ~/.claude's, so it carries over there anyway; writing them too makes it live at once)
      - Codex:        UserPromptSubmit, SubagentStart, PreToolUse in ~/.codex/hooks.json ("codex" argv)
      - Kimi:         [[hooks]] UserPromptSubmit, SubagentStart, PreToolUse in ~/.kimi-code/config.toml ("kimi" argv)
      - agy:          PreToolUse and PreInvocation under "mindattic-standard" in ~/.gemini/config/hooks.json (unquoted
                      path, per agy's quoting gotcha; "agy <event>" argv since agy's payload names no event)

    It also wires the commit gate (M.ORCH-T1530, shared/hooks/commit-gate.py: agents sharing a checkout can't commit
    or close each other's unfinished work) the same way: Claude PreToolUse (Bash|PowerShell|Edit|Write|MultiEdit|
    NotebookEdit|Agent|Task), PostToolUse (Bash|PowerShell|Edit|Write|MultiEdit|NotebookEdit), SubagentStart, SubagentStop, SessionEnd; Codex and Kimi
    the same events with their argv; agy PreToolUse. Its git half runs from shared/hooks/commit-msg (install-commit-hooks.ps1).

    The old loose files are NOT deleted here. A single disk is now backed by git either way; removing
    the loose copies is a separate, deliberate step once the new wiring has been proven live (MAT-T94).

.PARAMETER LogUserInputTimeout
    Seconds Claude Code waits for log-user-input.ps1 on UserPromptSubmit (MAT-T723); set on every Claude login.

.PARAMETER QuickloadTimeout
    Seconds Claude Code waits for quickload-on-do.ps1 on UserPromptSubmit (MAT-T724); set on every Claude login.

.PARAMETER WhatIf
    Report what would change; change nothing.
#>
[CmdletBinding()]
param(
    [string]$WorkspaceRoot,
    [string]$GlobalClaudeRoot = "$env:USERPROFILE\.claude",
    [string]$GlobalCodexRoot = "$env:USERPROFILE\.codex",
    [string]$GlobalKimiRoot = "$env:USERPROFILE\.kimi-code",
    [string]$GlobalAgyRoot = "$env:USERPROFILE\.gemini\config",
    [string]$ClaudeAccountsRoot = "$env:USERPROFILE\.claude-accounts",
    [int]$LogUserInputTimeout = 300,
    [int]$QuickloadTimeout = 300,
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($WorkspaceRoot)) { $WorkspaceRoot = Split-Path -Parent $PSScriptRoot }
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

# The live wiring points at MindAttic.Agency's own shared/hooks. Only a workspace without that checkout uses the old
# copy at the workspace root (mindattic-agent-standard), which is on its way out (MAT-T815).
$agencyShared = Join-Path $WorkspaceRoot 'MindAttic.Agency\shared'
$copyShared = Join-Path $WorkspaceRoot 'mindattic-agent-standard\shared'
$mirrorHooks = Join-Path $(if (Test-Path -LiteralPath (Join-Path $agencyShared 'hooks')) { $agencyShared } else { $copyShared }) 'hooks'
$hookFiles = @('rl-check.py', 'log-user-input.ps1')
foreach ($f in $hookFiles) {
    $p = Join-Path $mirrorHooks $f
    if (-not (Test-Path -LiteralPath $p)) {
        throw "missing shared hook: $p -- run sync-workspace-copy.ps1 (no -Check) from this repo first"
    }
}

function Read-Json([string]$path) { Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json }

function Backup-File([string]$path, [string]$owner) {
    $backup = Join-Path $env:LOCALAPPDATA "MindAttic\install-hooks-backup\$stamp\$owner"
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    $dest = Join-Path $backup (Split-Path -Leaf $path)
    # Keep the first copy taken this run: a later save of the same file must not overwrite the true original.
    if (-not (Test-Path -LiteralPath $dest)) { Copy-Item -LiteralPath $path -Destination $dest -ErrorAction SilentlyContinue }
}

function Save-Json([string]$path, $value, [string]$owner) {
    Backup-File $path $owner
    $json = $value | ConvertTo-Json -Depth 30
    [System.IO.File]::WriteAllText($path, $json + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding $false))
}

# -- Everything wired to the old workspace copy moves to MindAttic.Agency (MAT-T815) ----------------------------
# As text, so every other key and the formatting stay as they are: statusline, prompt log, quickload, pull, both gates.
if ($mirrorHooks.StartsWith($agencyShared, [StringComparison]::OrdinalIgnoreCase)) {
    $wired = @(@{ Path = (Join-Path $GlobalClaudeRoot 'settings.json'); Owner = 'claude' },
        @{ Path = (Join-Path $GlobalCodexRoot 'hooks.json'); Owner = 'codex' },
        @{ Path = (Join-Path $GlobalKimiRoot 'config.toml'); Owner = 'kimi' },
        @{ Path = (Join-Path $GlobalAgyRoot 'hooks.json'); Owner = 'agy' })
    foreach ($d in Get-ChildItem -LiteralPath $ClaudeAccountsRoot -Directory -ErrorAction SilentlyContinue) {
        $wired += @{ Path = (Join-Path $d.FullName 'settings.json'); Owner = "claude-$($d.Name)" }
    }
    $from = $copyShared.Replace('\', '/') + '/'
    $to = $agencyShared.Replace('\', '/') + '/'
    foreach ($w in $wired) {
        if (-not (Test-Path -LiteralPath $w.Path)) { continue }
        $raw = "$(Get-Content -LiteralPath $w.Path -Raw -Encoding UTF8)"
        $updated = [regex]::Replace($raw, [regex]::Escape($from), $to.Replace('$', '$$'), 'IgnoreCase')
        $updated = [regex]::Replace($updated, [regex]::Escape($from.Replace('/', '\\')), $to.Replace('/', '\\').Replace('$', '$$'), 'IgnoreCase')
        if ($updated -ceq $raw) { continue }
        Write-Output "$($w.Owner): moved from the workspace copy to MindAttic.Agency in $($w.Path)"
        if ($WhatIf) { continue }
        Backup-File $w.Path $w.Owner
        [System.IO.File]::WriteAllText($w.Path, $updated, (New-Object System.Text.UTF8Encoding $false))
    }
}

# The old loose-file absolute paths this replaces, and their new shared replacement -- both
# normalized to forward slashes, since every CLI here already writes its hook commands that way.
# pace-gate.py and context-gate.py are NOT repointed: MindAttic.Orchestrator owns them now and regenerates its own,
# newer copies in the Claude home on every deploy, so pointing a CLI at shared/hooks would run a stale gate (MAT-T163).
# context-gate.py is no longer shipped in shared/hooks at all (MAT-T558); ~/.claude/context-gate.py is the only copy.
$oldToNew = @{}
foreach ($f in @('rl-check.py', 'log-user-input.ps1')) {
    $old = if ($f -eq 'log-user-input.ps1') { Join-Path $GlobalClaudeRoot "hooks\$f" } else { Join-Path $GlobalClaudeRoot $f }
    $oldToNew[$old.Replace('\', '/')] = (Join-Path $mirrorHooks $f).Replace('\', '/')
}

function Repoint-Command([string]$command) {
    $out = $command
    foreach ($old in $oldToNew.Keys) { $out = $out.Replace($old, $oldToNew[$old]) }
    return $out
}

# Walk a Claude/Codex-shaped hooks object: { <Event>: [ { matcher, hooks: [ { command, ... } ] } ] }
# and repoint every command string in place. Returns how many commands it changed.
function Repoint-HooksObject($hooksObj) {
    $changedCount = 0
    if ($null -eq $hooksObj) { return 0 }
    foreach ($eventName in @($hooksObj.PSObject.Properties.Name)) {
        foreach ($group in @($hooksObj.$eventName)) {
            foreach ($h in @($group.hooks)) {
                if (-not $h.PSObject.Properties.Name.Contains('command')) { continue }
                $new = Repoint-Command $h.command
                if ($new -ne $h.command) { $h.command = $new; $changedCount++ }
            }
        }
    }
    return $changedCount
}

# -- Claude Code: ~/.claude/settings.json -----------------------------------------------------
$claudeSettingsPath = Join-Path $GlobalClaudeRoot 'settings.json'
if (Test-Path -LiteralPath $claudeSettingsPath) {
    $claudeSettings = Read-Json $claudeSettingsPath
    $n = Repoint-HooksObject $claudeSettings.hooks
    if ($n -gt 0) {
        Write-Output "Claude: repointed $n hook command(s) in $claudeSettingsPath"
        if (-not $WhatIf) { Save-Json $claudeSettingsPath $claudeSettings 'claude' }
    } else {
        Write-Output "Claude: already points at the shared hooks (or none found to repoint)"
    }
} else {
    Write-Output "Claude: no settings.json at $claudeSettingsPath -- skipped"
}

# -- Codex: ~/.codex/hooks.json ----------------------------------------------------------------
$codexHooksPath = Join-Path $GlobalCodexRoot 'hooks.json'
if (Test-Path -LiteralPath $codexHooksPath) {
    $codexHooks = Read-Json $codexHooksPath
    $n = Repoint-HooksObject $codexHooks.hooks
    if ($n -gt 0) {
        Write-Output "Codex: repointed $n hook command(s) in $codexHooksPath"
        if (-not $WhatIf) { Save-Json $codexHooksPath $codexHooks 'codex' }
    } else {
        Write-Output "Codex: already points at the shared hooks (or none found to repoint)"
    }
} else {
    Write-Output "Codex: no hooks.json at $codexHooksPath -- skipped"
}

# -- Kimi: ~/.kimi-code/config.toml --------------------------------------------------------------
# TOML, not JSON: config.toml's [[hooks]] command is a plain quoted string, so a straight substring
# swap on the raw text is enough and keeps every other key (event, timeout, other [[hooks]] blocks)
# byte-for-byte untouched.
$kimiConfigPath = Join-Path $GlobalKimiRoot 'config.toml'
if (Test-Path -LiteralPath $kimiConfigPath) {
    $raw = "$(Get-Content -LiteralPath $kimiConfigPath -Raw -Encoding UTF8)"  # "" (not $null) for an empty file
    $updated = $raw
    foreach ($old in $oldToNew.Keys) { $updated = $updated.Replace($old, $oldToNew[$old]) }
    if ($updated -ne $raw) {
        Write-Output "Kimi: repointed hook command path(s) in $kimiConfigPath"
        if (-not $WhatIf) {
            Backup-File $kimiConfigPath 'kimi'
            [System.IO.File]::WriteAllText($kimiConfigPath, $updated, (New-Object System.Text.UTF8Encoding $false))
        }
    } else {
        Write-Output "Kimi: already points at the shared hooks (or none found to repoint)"
    }
} else {
    Write-Output "Kimi: no config.toml at $kimiConfigPath -- skipped"
}

# -- Retired shared pace gate (MAT-T583) -----------------------------------------------------------
# shared/hooks/pace-gate.py was a stale copy of the Orchestrator's gate (no DB budget). Kimi had piled up 12 PreToolUse
# entries for it (the old repoint above turned each Orchestrator-appended ~/.claude entry into another shared one, and the
# Orchestrator then appended a fresh one), and agy ran it as its only pace gate. Point every such entry at the one current
# gate, ~/.claude/pace-gate.py, then drop identical duplicate [[hooks]] tables from Kimi's config.
$sharedPace = (Join-Path $mirrorHooks 'pace-gate.py').Replace('\', '/')
$claudePace = (Join-Path $GlobalClaudeRoot 'pace-gate.py').Replace('\', '/')
function Remove-DuplicateTomlHooks([string]$text) {
    $seen = @{}
    $rx = [regex]'(?m)(\r?\n)*^\[\[hooks\]\][ \t]*\r?\n(?:^(?!\[)[^\r\n]*(?:\r?\n|$))*'
    return $rx.Replace($text, [System.Text.RegularExpressions.MatchEvaluator]{
        param($m)
        $key = ($m.Value.Trim() -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join "`n"
        if ($seen.ContainsKey($key)) { return '' }
        $seen[$key] = $true
        return $m.Value
    })
}
foreach ($cfg in @(@{ Path = $kimiConfigPath; Owner = 'kimi'; Toml = $true }, @{ Path = (Join-Path $GlobalAgyRoot 'hooks.json'); Owner = 'agy'; Toml = $false })) {
    if (-not (Test-Path -LiteralPath $cfg.Path)) { continue }
    $raw = "$(Get-Content -LiteralPath $cfg.Path -Raw -Encoding UTF8)"
    $updated = $raw.Replace($sharedPace, $claudePace)
    if ($cfg.Toml) { $updated = Remove-DuplicateTomlHooks $updated }
    if ($updated -ne $raw) {
        Write-Output "$($cfg.Owner): pointed the retired shared pace gate at $claudePace and dropped duplicate hook entries in $($cfg.Path)"
        if (-not $WhatIf) {
            Backup-File $cfg.Path $cfg.Owner
            [System.IO.File]::WriteAllText($cfg.Path, $updated, (New-Object System.Text.UTF8Encoding $false))
        }
    } else {
        Write-Output "$($cfg.Owner): no retired pace gate entries or duplicates in $($cfg.Path)"
    }
}

# -- Test gate (MAT-T121): add it where it isn't wired yet ------------------------------------------------------
$testGate = Join-Path $mirrorHooks 'test-gate.py'
foreach ($f in @('test-gate.py', 'test-gate-patterns.json')) {
    if (-not (Test-Path -LiteralPath (Join-Path $mirrorHooks $f))) {
        throw "missing shared hook: $(Join-Path $mirrorHooks $f) -- run sync-workspace-copy.ps1 (no -Check) from this repo first"
    }
}
$testGatePath = $testGate.Replace('\', '/')

function Test-HasTestGate($groups) {
    foreach ($g in @($groups)) {
        if ($null -eq $g) { continue }
        if ($g.PSObject.Properties.Name -contains 'command' -and "$($g.command)" -like '*test-gate.py*') { return $true }
        foreach ($h in @($g.hooks)) { if ($null -ne $h -and "$($h.command)" -like '*test-gate.py*') { return $true } }
    }
    return $false
}

# Repoints every <script> command (test-gate.py, commit-gate.py) whose path isn't the current mirror's (MAT-T655): a
# workspace that moved (C:\MindAttic\Projects to C:\Projects\MindAttic) left the old path, which the already-wired checks
# still counted, so every prompt or tool call was blocked by a hook that can't open its file. Returns how many it repointed.
# -Unquoted is for agy, whose commands must not be quoted and whose non-tool events are flat handler arrays.
function Update-GatePaths($root, [string]$script, [string]$path, [switch]$Unquoted) {
    if ($null -eq $root -or $null -eq $root.hooks) { return 0 }
    $fixed = 0
    $pattern = '"[^"]*' + [regex]::Escape($script) + '"|\S*' + [regex]::Escape($script)
    $new = if ($Unquoted) { $path } else { "`"$path`"" }
    foreach ($prop in @($root.hooks.PSObject.Properties)) {
        foreach ($g in @($prop.Value)) {
            if ($null -eq $g) { continue }
            foreach ($h in @($g.hooks) + $g) {
                if ($null -eq $h -or "$($h.command)" -notlike "*$script*") { continue }
                $now = [regex]::Replace("$($h.command)", $pattern, { param($m) $new })
                if ($now -ne "$($h.command)") { $h.command = $now; $fixed++ }
            }
        }
    }
    return $fixed
}

# The same for Kimi's config.toml, as text: the path keeps the quotes that are around it.
function Update-GatePathText([string]$raw, [string]$script, [string]$path) {
    $pattern = '[A-Za-z]:(?:(?!\s[A-Za-z]:)[^"''\r\n])*?[\\/]' + [regex]::Escape($script)
    return [regex]::Replace($raw, $pattern, { param($m) $path })
}

function Update-TestGatePaths($root) { return Update-GatePaths $root 'test-gate.py' $testGatePath }

# Adds { matcher, hooks: [ {command, timeout} ] } to each event of a Claude/Codex-shaped hooks object that has no
# test-gate.py command yet. Returns how many it added.
function Add-TestGateHooks($root, [string]$suffix, [hashtable]$matchers) {
    if ($null -eq $root.hooks) { $root | Add-Member -NotePropertyName hooks -NotePropertyValue ([pscustomobject]@{}) }
    $added = 0
    foreach ($eventName in $matchers.Keys) {
        $hasEvent = $root.hooks.PSObject.Properties.Name -contains $eventName
        $existing = if ($hasEvent) { $root.hooks.$eventName } else { $null }
        if (Test-HasTestGate $existing) { continue }
        $group = [pscustomobject]@{
            matcher = $matchers[$eventName]
            hooks   = @([pscustomobject]@{ type = 'command'; command = "python `"$testGatePath`"$suffix"; timeout = 300 })
        }
        # Branch on the property, not the value: an empty "<Event>": [] unrolls to $null here.
        if (-not $hasEvent) {
            $root.hooks | Add-Member -NotePropertyName $eventName -NotePropertyValue @($group)
        } else {
            $root.hooks.$eventName = @($root.hooks.$eventName) + $group
        }
        $added++
    }
    return $added
}

$claudeMatchers = @{ UserPromptSubmit = ''; SubagentStart = ''; PreToolUse = 'Bash|PowerShell|Monitor' }
$claudeFiles = @(@{ path = $claudeSettingsPath; owner = 'claude' })
if (Test-Path -LiteralPath $ClaudeAccountsRoot) {
    foreach ($d in Get-ChildItem -LiteralPath $ClaudeAccountsRoot -Directory) {
        $p = Join-Path $d.FullName 'settings.json'
        if (Test-Path -LiteralPath $p) { $claudeFiles += @{ path = $p; owner = "claude-account-$($d.Name)" } }
    }
}
foreach ($cf in $claudeFiles) {
    if (-not (Test-Path -LiteralPath $cf.path)) { continue }
    $settings = Read-Json $cf.path
    $repointed = Update-TestGatePaths $settings
    if ($repointed -gt 0) { Write-Output "Claude: repointed $repointed test-gate command(s) to $testGatePath in $($cf.path)" }
    $n = Add-TestGateHooks $settings '' $claudeMatchers
    if ($n -gt 0 -or $repointed -gt 0) {
        if ($n -gt 0) { Write-Output "Claude: wired the test gate on $n event(s) in $($cf.path)" }
        if (-not $WhatIf) { Save-Json $cf.path $settings $cf.owner }
    } else {
        Write-Output "Claude: test gate already wired in $($cf.path)"
    }
}

# Every Claude login gets the same repoint the global settings.json got above (a per-login settings.json can still
# name the old loose log-user-input.ps1), and rl-check.py runs once per session: it is a startup banner, so on
# UserPromptSubmit it injected its text into the model's context on every prompt.
foreach ($cf in $claudeFiles) {
    if (-not (Test-Path -LiteralPath $cf.path)) { continue }
    $settings = Read-Json $cf.path
    if ($null -eq $settings.hooks) { continue }
    $n = Repoint-HooksObject $settings.hooks
    $moved = 0
    if ($settings.hooks.PSObject.Properties.Name -contains 'UserPromptSubmit') {
        # Move only the rl-check.py handler itself: it can share a group with other UserPromptSubmit hooks
        # (log-user-input.ps1, quickload-on-do.ps1) that must stay where they are.
        $keep = @(); $rl = @()
        foreach ($g in @($settings.hooks.UserPromptSubmit)) {
            if ($null -eq $g) { continue }
            $mine = @($g.hooks | Where-Object { $null -ne $_ -and "$($_.command)" -like '*rl-check.py*' })
            if (-not $mine.Count) { $keep += $g; continue }
            $rl += [pscustomobject]@{ matcher = ''; hooks = $mine }
            $rest = @($g.hooks | Where-Object { $null -ne $_ -and "$($_.command)" -notlike '*rl-check.py*' })
            if ($rest.Count) { $g.hooks = $rest; $keep += $g }
        }
        if ($rl.Count) {
            $settings.hooks.UserPromptSubmit = $keep
            if ($settings.hooks.PSObject.Properties.Name -contains 'SessionStart') {
                $hasRl = @(@($settings.hooks.SessionStart) | Where-Object { $null -ne $_ } | ForEach-Object { @($_.hooks) } | Where-Object { "$($_.command)" -like '*rl-check.py*' }).Count
                if (-not $hasRl) { $settings.hooks.SessionStart = @($settings.hooks.SessionStart) + $rl }
            } else {
                $settings.hooks | Add-Member -NotePropertyName SessionStart -NotePropertyValue @($rl)
            }
            $moved = $rl.Count
        }
    }
    if ($n -gt 0 -or $moved -gt 0) {
        Write-Output "Claude: repointed $n hook command(s), moved rl-check.py to SessionStart ($moved) in $($cf.path)"
        if (-not $WhatIf) { Save-Json $cf.path $settings $cf.owner }
    }
}

# Hooks that start powershell.exe on every prompt get a timeout well past Claude Code's default: on a busy machine
# the start alone can pass 30 s, and a timed-out hook's output is thrown away.
$hookTimeouts = @{ 'log-user-input.ps1' = $LogUserInputTimeout; 'quickload-on-do.ps1' = $QuickloadTimeout }
foreach ($cf in $claudeFiles) {
    if (-not (Test-Path -LiteralPath $cf.path)) { continue }
    $settings = Read-Json $cf.path
    if ($null -eq $settings.hooks) { continue }
    $n = 0
    foreach ($prop in @($settings.hooks.PSObject.Properties)) {
        foreach ($g in @($prop.Value)) {
            foreach ($h in @($g.hooks)) {
                if ($null -eq $h) { continue }
                foreach ($script in $hookTimeouts.Keys) {
                    if ("$($h.command)" -notlike "*$script*" -or "$($h.timeout)" -eq "$($hookTimeouts[$script])") { continue }
                    $h | Add-Member -NotePropertyName timeout -NotePropertyValue $hookTimeouts[$script] -Force
                    $n++
                }
            }
        }
    }
    if ($n -gt 0) {
        Write-Output "Claude: set the timeout on $n hook(s) in $($cf.path)"
        if (-not $WhatIf) { Save-Json $cf.path $settings $cf.owner }
    }
}

if (Test-Path -LiteralPath $codexHooksPath) {
    $codexHooks = Read-Json $codexHooksPath
    $repointed = Update-TestGatePaths $codexHooks
    if ($repointed -gt 0) { Write-Output "Codex: repointed $repointed test-gate command(s) to $testGatePath in $codexHooksPath" }
    $n = Add-TestGateHooks $codexHooks ' codex' @{ UserPromptSubmit = ''; SubagentStart = ''; PreToolUse = '' }
    if ($n -gt 0 -or $repointed -gt 0) {
        if ($n -gt 0) { Write-Output "Codex: wired the test gate on $n event(s) in $codexHooksPath" }
        if (-not $WhatIf) { Save-Json $codexHooksPath $codexHooks 'codex' }
    } else {
        Write-Output "Codex: test gate already wired"
    }
}

if (Test-Path -LiteralPath $kimiConfigPath) {
    $raw = "$(Get-Content -LiteralPath $kimiConfigPath -Raw -Encoding UTF8)"  # "" (not $null) for an empty file
    if ($raw -match 'test-gate\.py') {
        $updated = Update-GatePathText $raw 'test-gate.py' $testGatePath
        if ($updated -cne $raw) {
            Write-Output "Kimi: repointed the test gate to $testGatePath in $kimiConfigPath"
            if (-not $WhatIf) {
                Backup-File $kimiConfigPath 'kimi'
                [System.IO.File]::WriteAllText($kimiConfigPath, $updated, (New-Object System.Text.UTF8Encoding $false))
            }
        } else {
            Write-Output "Kimi: test gate already wired"
        }
    } else {
        $blocks = foreach ($e in @('UserPromptSubmit', 'SubagentStart', 'PreToolUse')) {
            "[[hooks]]`nevent = `"$e`"`ncommand = 'python `"$testGatePath`" kimi'`ntimeout = 300`n"
        }
        $updated = $raw.TrimEnd() + "`n`n" + ($blocks -join "`n")
        Write-Output "Kimi: wired the test gate in $kimiConfigPath"
        if (-not $WhatIf) {
            Backup-File $kimiConfigPath 'kimi'
            [System.IO.File]::WriteAllText($kimiConfigPath, $updated, (New-Object System.Text.UTF8Encoding $false))
        }
    }
}

$agyHooksPath = Join-Path $GlobalAgyRoot 'hooks.json'
if (Test-Path -LiteralPath $agyHooksPath) {
    $agy = Read-Json $agyHooksPath
    if ($null -eq $agy.'mindattic-standard') { $agy | Add-Member -NotePropertyName 'mindattic-standard' -NotePropertyValue ([pscustomobject]@{}) }
    $std = $agy.'mindattic-standard'
    $n = 0
    $repointed = Update-GatePaths ([pscustomobject]@{ hooks = $std }) 'test-gate.py' $testGatePath -Unquoted
    if ($repointed -gt 0) { Write-Output "agy: repointed $repointed test-gate command(s) to $testGatePath in $agyHooksPath" }
    # agy: tool events take the matcher wrapper, other events are flat handler arrays; commands stay unquoted.
    $hasPre = $std.PSObject.Properties.Name -contains 'PreToolUse'
    $pre = if ($hasPre) { $std.PreToolUse } else { $null }
    if (-not (Test-HasTestGate $pre)) {
        $g = [pscustomobject]@{ matcher = ''; hooks = @([pscustomobject]@{ type = 'command'; command = "python $testGatePath agy PreToolUse"; timeout = 300 }) }
        if (-not $hasPre) { $std | Add-Member -NotePropertyName PreToolUse -NotePropertyValue @($g) } else { $std.PreToolUse = @($std.PreToolUse) + $g }
        $n++
    }
    $hasInv = $std.PSObject.Properties.Name -contains 'PreInvocation'
    $inv = if ($hasInv) { $std.PreInvocation } else { $null }
    if (-not (Test-HasTestGate $inv)) {
        $h = [pscustomobject]@{ type = 'command'; command = "python $testGatePath agy PreInvocation"; timeout = 300 }
        if (-not $hasInv) { $std | Add-Member -NotePropertyName PreInvocation -NotePropertyValue @($h) } else { $std.PreInvocation = @($std.PreInvocation) + $h }
        $n++
    }
    if ($n -gt 0 -or $repointed -gt 0) {
        if ($n -gt 0) { Write-Output "agy: wired the test gate on $n event(s) in $agyHooksPath" }
        if (-not $WhatIf) { Save-Json $agyHooksPath $agy 'agy' }
    } else {
        Write-Output "agy: test gate already wired"
    }
} else {
    Write-Output "agy: no hooks.json at $agyHooksPath -- skipped"
}

# -- Commit gate (M.ORCH-T1530): per-agent path tracking, the ticket-close guard, and the "who is committing" marker
# the commit-msg hook's half of shared/hooks/commit-gate.py reads. Added where it isn't wired yet, never duplicated.
foreach ($f in @('commit-gate.py', 'commit-gate-shared.json')) {
    if (-not (Test-Path -LiteralPath (Join-Path $mirrorHooks $f))) {
        throw "missing shared hook: $(Join-Path $mirrorHooks $f) -- copy it from this repo's shared/hooks first"
    }
}
$commitGatePath = (Join-Path $mirrorHooks 'commit-gate.py').Replace('\', '/')

function Test-HasCommitGate($groups) {
    foreach ($g in @($groups)) {
        if ($null -eq $g) { continue }
        if ($g.PSObject.Properties.Name -contains 'command' -and "$($g.command)" -like '*commit-gate.py*') { return $true }
        foreach ($h in @($g.hooks)) { if ($null -ne $h -and "$($h.command)" -like '*commit-gate.py*') { return $true } }
    }
    return $false
}

function Add-CommitGateHooks($root, [string]$suffix, [hashtable]$matchers) {
    if ($null -eq $root.hooks) { $root | Add-Member -NotePropertyName hooks -NotePropertyValue ([pscustomobject]@{}) }
    $added = 0
    foreach ($eventName in $matchers.Keys) {
        $hasEvent = $root.hooks.PSObject.Properties.Name -contains $eventName
        $existing = if ($hasEvent) { $root.hooks.$eventName } else { $null }
        if (Test-HasCommitGate $existing) { continue }
        $group = [pscustomobject]@{
            matcher = $matchers[$eventName]
            hooks   = @([pscustomobject]@{ type = 'command'; command = "python `"$commitGatePath`"$suffix"; timeout = 300 })
        }
        # Branch on the property, not the value: an empty "<Event>": [] unrolls to $null here.
        if (-not $hasEvent) {
            $root.hooks | Add-Member -NotePropertyName $eventName -NotePropertyValue @($group)
        } else {
            $root.hooks.$eventName = @($root.hooks.$eventName) + $group
        }
        $added++
    }
    return $added
}

$commitGateTools = 'Bash|PowerShell|Edit|Write|MultiEdit|NotebookEdit|Agent|Task'
# PostToolUse covers the edit tools too: the gate records an edit's path only once the edit has run (MAT-T163).
$commitGatePostTools = 'Bash|PowerShell|Edit|Write|MultiEdit|NotebookEdit'
$claudeCommitMatchers = @{ PreToolUse = $commitGateTools; PostToolUse = $commitGatePostTools; SubagentStart = ''; SubagentStop = ''; SessionEnd = '' }
foreach ($cf in $claudeFiles) {
    if (-not (Test-Path -LiteralPath $cf.path)) { continue }
    $settings = Read-Json $cf.path
    $repointed = Update-GatePaths $settings 'commit-gate.py' $commitGatePath
    if ($repointed -gt 0) { Write-Output "Claude: repointed $repointed commit-gate command(s) to $commitGatePath in $($cf.path)" }
    $n = $repointed + (Add-CommitGateHooks $settings '' $claudeCommitMatchers)
    # An existing install wired PostToolUse for the shell tools only: widen that group's matcher in place.
    if ($settings.hooks.PSObject.Properties.Name -contains 'PostToolUse') {
        foreach ($g in @($settings.hooks.PostToolUse)) {
            if ($null -ne $g -and "$($g.matcher)" -eq 'Bash|PowerShell' -and @($g.hooks | Where-Object { $null -ne $_ -and "$($_.command)" -like '*commit-gate.py*' }).Count) {
                $g.matcher = $commitGatePostTools; $n++
            }
        }
    }
    if ($n -gt 0) {
        Write-Output "Claude: wired the commit gate on $n event(s) in $($cf.path)"
        if (-not $WhatIf) { Save-Json $cf.path $settings $cf.owner }
    } else {
        Write-Output "Claude: commit gate already wired in $($cf.path)"
    }
}

if (Test-Path -LiteralPath $codexHooksPath) {
    $codexHooks = Read-Json $codexHooksPath
    $repointed = Update-GatePaths $codexHooks 'commit-gate.py' $commitGatePath
    if ($repointed -gt 0) { Write-Output "Codex: repointed $repointed commit-gate command(s) to $commitGatePath in $codexHooksPath" }
    $n = Add-CommitGateHooks $codexHooks ' codex' @{ PreToolUse = ''; PostToolUse = ''; SubagentStart = ''; SubagentStop = '' }
    if ($n -gt 0 -or $repointed -gt 0) {
        if ($n -gt 0) { Write-Output "Codex: wired the commit gate on $n event(s) in $codexHooksPath" }
        if (-not $WhatIf) { Save-Json $codexHooksPath $codexHooks 'codex' }
    } else {
        Write-Output "Codex: commit gate already wired"
    }
}

if (Test-Path -LiteralPath $kimiConfigPath) {
    $raw = "$(Get-Content -LiteralPath $kimiConfigPath -Raw -Encoding UTF8)"  # "" (not $null) for an empty file
    if ($raw -match 'commit-gate\.py') {
        $updated = Update-GatePathText $raw 'commit-gate.py' $commitGatePath
        if ($updated -cne $raw) {
            Write-Output "Kimi: repointed the commit gate to $commitGatePath in $kimiConfigPath"
            if (-not $WhatIf) {
                Backup-File $kimiConfigPath 'kimi'
                [System.IO.File]::WriteAllText($kimiConfigPath, $updated, (New-Object System.Text.UTF8Encoding $false))
            }
        } else {
            Write-Output "Kimi: commit gate already wired"
        }
    } else {
        $blocks = foreach ($e in @('PreToolUse', 'PostToolUse', 'SubagentStart', 'SubagentStop')) {
            "[[hooks]]`nevent = `"$e`"`ncommand = 'python `"$commitGatePath`" kimi'`ntimeout = 300`n"
        }
        $updated = $raw.TrimEnd() + "`n`n" + ($blocks -join "`n")
        Write-Output "Kimi: wired the commit gate in $kimiConfigPath"
        if (-not $WhatIf) {
            Backup-File $kimiConfigPath 'kimi'
            [System.IO.File]::WriteAllText($kimiConfigPath, $updated, (New-Object System.Text.UTF8Encoding $false))
        }
    }
}

if (Test-Path -LiteralPath $agyHooksPath) {
    $agy = Read-Json $agyHooksPath
    if ($null -eq $agy.'mindattic-standard') { $agy | Add-Member -NotePropertyName 'mindattic-standard' -NotePropertyValue ([pscustomobject]@{}) }
    $std = $agy.'mindattic-standard'
    $repointed = Update-GatePaths ([pscustomobject]@{ hooks = $std }) 'commit-gate.py' $commitGatePath -Unquoted
    if ($repointed -gt 0) { Write-Output "agy: repointed $repointed commit-gate command(s) to $commitGatePath in $agyHooksPath" }
    $hasPre = $std.PSObject.Properties.Name -contains 'PreToolUse'
    $pre = if ($hasPre) { $std.PreToolUse } else { $null }
    if (-not (Test-HasCommitGate $pre)) {
        $g = [pscustomobject]@{ matcher = ''; hooks = @([pscustomobject]@{ type = 'command'; command = "python $commitGatePath agy PreToolUse"; timeout = 300 }) }
        if (-not $hasPre) { $std | Add-Member -NotePropertyName PreToolUse -NotePropertyValue @($g) } else { $std.PreToolUse = @($std.PreToolUse) + $g }
        Write-Output "agy: wired the commit gate in $agyHooksPath"
        if (-not $WhatIf) { Save-Json $agyHooksPath $agy 'agy' }
    } elseif ($repointed -gt 0) {
        if (-not $WhatIf) { Save-Json $agyHooksPath $agy 'agy' }
    } else {
        Write-Output "agy: commit gate already wired"
    }
}

if ($WhatIf) { Write-Output 'WhatIf: nothing was changed.' }
