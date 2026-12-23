<#
.SYNOPSIS
    Resolves the machine's workspace root and Temp folder, chosen at setup (M.ORCH-T2620, MAT-T540).

.DESCRIPTION
    Dot-source this file, then call Get-MindAtticWorkspace / Get-MindAtticTemp / Get-MindAtticRelease (alias Get-MindAtticApps).
    First match wins:
      1. the user environment variable (MINDATTIC_WORKSPACE, MINDATTIC_TEMP, MINDATTIC_RELEASE)
      2. %LOCALAPPDATA%\MindAttic\Setup\setup.json ({ Workspace, TempFolder, ReleaseFolder })
      3. the workspace only: walking up from this file to the folder that holds MindAttic.Agency\shared, or
         the old copy, mindattic-agent-standard\shared
      4. today's default: D:\Projects\MindAttic, R:\, and <Temp folder>\Apps for the Release folder
    Paths come back without a trailing backslash, except a drive root (R:\).
#>

function ConvertTo-MindAtticPath([string]$Path) {
    $p = $Path.Trim().TrimEnd('\', '/')
    if ($p -match '^[A-Za-z]:$') { $p += '\' }
    return $p
}

function Get-MindAtticSetupValue([string]$Name) {
    if (-not $env:LOCALAPPDATA) { return $null }
    $file = Join-Path $env:LOCALAPPDATA 'MindAttic\Setup\setup.json'
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    try { $v = (Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json).$Name } catch { return $null }
    if ($v) { return [string]$v }
    return $null
}

function Get-MindAtticWorkspace {
    if ($env:MINDATTIC_WORKSPACE) { return ConvertTo-MindAtticPath $env:MINDATTIC_WORKSPACE }
    $v = Get-MindAtticSetupValue 'Workspace'
    if ($v) { return ConvertTo-MindAtticPath $v }
    $d = $PSScriptRoot
    while ($d) {
        if ((Test-Path -LiteralPath (Join-Path $d 'MindAttic.Agency\shared')) -or (Test-Path -LiteralPath (Join-Path $d 'mindattic-agent-standard\shared'))) { return ConvertTo-MindAtticPath $d }
        $d = Split-Path -Parent $d
    }
    return 'D:\Projects\MindAttic'
}

function Get-MindAtticTemp {
    if ($env:MINDATTIC_TEMP) { return ConvertTo-MindAtticPath $env:MINDATTIC_TEMP }
    $v = Get-MindAtticSetupValue 'TempFolder'
    if ($v) { return ConvertTo-MindAtticPath $v }
    return 'R:\'
}

# The Release folder, where deployed apps live (MAT-T550): one flat Release build per app, <Release folder>\<repo>.
# Defaults to <Temp folder>\Apps (R:\Apps today). Get-MindAtticApps is the older name, kept for every existing caller.
function Get-MindAtticRelease {
    if ($env:MINDATTIC_RELEASE) { return ConvertTo-MindAtticPath $env:MINDATTIC_RELEASE }
    $v = Get-MindAtticSetupValue 'ReleaseFolder'
    if ($v) { return ConvertTo-MindAtticPath $v }
    return [IO.Path]::Combine((Get-MindAtticTemp), 'Apps')
}
function Get-MindAtticApps { return Get-MindAtticRelease }
