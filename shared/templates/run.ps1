#Requires -Version 5.1
<#
.SYNOPSIS
    This repo's run menu: [1] Run  [2] Redeploy  [3] Exit  (the MindAttic standard, MAT-T279, MAT-T564, MAT-T702).

.DESCRIPTION
    Copied from MindAttic.Agency\shared\templates\run.ps1 (Write-RunPs1 in deploy-lib.ps1). run.bat beside it
    (Write-RunBat) opens the same menu on a double-click. Everything else lives in deploy-lib.ps1's Invoke-AppRun:
      [1] Run       the deployed copy, started the way a double-click would start it
      [2] Redeploy  build Release and deploy it to <Release folder>\<repo> (what /release does)
      [3] Exit
    21 is Redeploy, then Run. An app that can play itself sets Tour below and gets [1] Play, [2] Redeploy,
    [3] Tour, [4] Exit instead (23 is Redeploy, then Tour; -RunTour; MAT-T712).
    -RunDebug (not on the menu) runs the repo's own Debug build: .NET from bin in this
    console (extra arguments pass through), Unity/Unreal in the editor. Debug is never deployed.

    Finding deploy-lib.ps1, first match wins:
      1. $env:MINDATTIC_DEPLOY_LIB, the full path of a deploy-lib.ps1 (a dev copy, or a workspace elsewhere)
      2. walking up from this folder, at each ancestor <dir>:
           <dir>\MindAttic.Agency\shared\deploy-lib.ps1           (the canonical copy, current with main)
           <dir>\mindattic-agent-standard\shared\deploy-lib.ps1   (the workspace-root mirror; lags until
                                                                    sync-workspace-copy.ps1 runs)
      3. the same two under the workspace root: $env:MINDATTIC_WORKSPACE, else Workspace in
         %LOCALAPPDATA%\MindAttic\Setup\setup.json, else D:\Projects\MindAttic (repos in another workspace root,
         e.g. D:\Projects\GunGreenEyes)

    The repo's own differences go in the override block below (or in .agent\run.json; this block's keys win).

.EXAMPLE
    .\run.ps1                    the menu
    .\run.ps1 -Redeploy -RunDebug --level 3     (a pass-through spelled like a common parameter, e.g. --verbose,
                                                 is taken by PowerShell itself; put it in DebugArgs instead)
    .\run.ps1 -RunRelease                       Run: the installed copy, no build
    .\run.ps1 -Redeploy -RunRelease             Deploy & Run
    .\run.ps1 -RunTour                          Tour: the installed copy playing itself (needs Tour below)
    .\run.ps1 -Redeploy -DryRun  print what would be built and launched, do nothing
#>
param(
    [switch]$Redeploy,
    [switch]$RunDebug,
    [switch]$RunRelease,
    [switch]$RunTour,
    [switch]$DryRun,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$AppArgs = @()
)
$ErrorActionPreference = 'Stop'

# The override block: every key is optional; delete what you don't need. See deploy-lib.ps1's header for each key.
$Override = @{
    # Exe         = 'MyApp.exe'                 # exe name (Debug bin and the deploy folder), when it can't be detected
    # DebugExe    = 'MyApp.Dev.exe'             # per-config exe name, over Exe
    # ReleaseExe  = 'MyApp.exe'
    # DebugArgs   = @('--dev')                  # always passed to Run Debug, before the pass-through arguments
    # ReleaseArgs = @()                         # keep empty for a true standalone run
    # Tour        = @('--tour')                 # starts the build playing itself; adds [3] Tour to the menu
    # PreBuild    = { param($Config, $Out) }    # or a cmd.exe line with {config} and {out}
    # PostBuild   = 'copy /y extra.json "{out}"'
    # Keep        = @('appsettings.json')       # deploy-folder paths a redeploy never deletes or overwrites
    # Plan        = @{ Kind = 'dotnet'; Projects = @("$PSScriptRoot\src\MyApp\MyApp.csproj") }
}

function Find-DeployLib {
    if ($env:MINDATTIC_DEPLOY_LIB -and (Test-Path -LiteralPath $env:MINDATTIC_DEPLOY_LIB)) { return $env:MINDATTIC_DEPLOY_LIB }
    $roots = @()
    $d = $PSScriptRoot
    while ($d) { $roots += $d; $d = Split-Path -Parent $d }
    $setup = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'MindAttic\Setup\setup.json' }
    $ws = $env:MINDATTIC_WORKSPACE
    if (-not $ws -and $setup -and (Test-Path -LiteralPath $setup)) { try { $ws = (Get-Content -LiteralPath $setup -Raw | ConvertFrom-Json).Workspace } catch { } }
    $roots += if ($ws) { $ws } else { 'D:\Projects\MindAttic' }
    foreach ($r in $roots) {
        foreach ($rel in 'MindAttic.Agency\shared\deploy-lib.ps1', 'mindattic-agent-standard\shared\deploy-lib.ps1') {
            $p = Join-Path $r $rel
            if (Test-Path -LiteralPath $p) { return $p }
        }
    }
    throw 'deploy-lib.ps1 not found: clone MindAttic.Agency beside this repo, or set MINDATTIC_DEPLOY_LIB to its path.'
}

. (Find-DeployLib)
Invoke-AppRun -Repo $PSScriptRoot -Redeploy:$Redeploy -RunDebug:$RunDebug -RunRelease:$RunRelease -RunTour:$RunTour -DryRun:$DryRun `
    -AppArgs $AppArgs -Override $Override
