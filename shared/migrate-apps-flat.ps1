#Requires -Version 5.1
<#
.SYNOPSIS
    Moves deployed apps from the old <Temp folder>\MindAttic\Apps\<repo>\{Debug,Release} layout to the flat
    <Temp folder>\Apps\<repo> one (MAT-T550). A dry run unless -Apply.

.DESCRIPTION
    For each app folder under the old root (R:\MindAttic\Apps on this rig):
      - Release\* moves to <new root>\<repo>\ and is recorded in <repo>\.deploy-manifest.txt, so the next /release
        deletes or replaces only those files;
      - every other entry beside Debug\ and Release\ (state such as DataProtection-Keys, Installer, Run) moves to
        <new root>\<repo>\ untouched and stays out of the manifest;
      - Debug\ is deleted (Debug runs from the repo now), then the emptied old <repo> folder;
    and the old root is removed once it's empty. An app with a process running from its old folder is skipped and
    named. A name already in the new folder is never overwritten: that app is skipped and the clash named.
    Without -Apply it only prints what it would do. -Repo limits it to one app.

.EXAMPLE
    powershell -File migrate-apps-flat.ps1                 the dry run
    powershell -File migrate-apps-flat.ps1 -Repo Unstuck -Apply
#>
param(
    [string]$Repo,
    [switch]$Apply,
    [string]$OldRoot,
    [string]$NewRoot
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'paths.ps1')
if (-not $OldRoot) { $OldRoot = Join-Path (Get-MindAtticTemp) 'MindAttic\Apps' }
if (-not $NewRoot) { $NewRoot = Get-MindAtticApps }
$verb = if ($Apply) { '' } else { 'would ' }
Write-Host "$(if ($Apply) { 'Migrating' } else { 'Dry run (add -Apply to do it)' }): $OldRoot\<repo>\Release -> $NewRoot\<repo>" -ForegroundColor Cyan
if (-not (Test-Path -LiteralPath $OldRoot)) { Write-Host "  $OldRoot doesn't exist; nothing to migrate."; return }

$apps = @(Get-ChildItem -LiteralPath $OldRoot -Directory -Force | Where-Object { -not $Repo -or $_.Name -eq $Repo })
if ($Repo -and -not $apps) { throw "No app '$Repo' under $OldRoot." }
$procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { try { $_.Path } catch { $null } })
$results = @()
foreach ($app in $apps) {
    $old = $app.FullName
    $new = Join-Path $NewRoot $app.Name
    $running = @($procs | Where-Object { $_.Path -and $_.Path.StartsWith("$old\", [StringComparison]::OrdinalIgnoreCase) })
    $runText = ($running | ForEach-Object { "$($_.ProcessName) ($($_.Id)) $($_.Path)" }) -join '; '
    if ($running -and $Apply) {
        $results += [pscustomobject]@{ App = $app.Name; Result = 'skipped: running'; Detail = $runText }
        continue
    }
    $release = Join-Path $old 'Release'
    $moves = @()
    if (Test-Path -LiteralPath $release) { $moves += @(Get-ChildItem -LiteralPath $release -Force | ForEach-Object { @{ Item = $_; Build = $true } }) }
    $moves += @(Get-ChildItem -LiteralPath $old -Force | Where-Object { $_.Name -notin 'Debug', 'Release' } | ForEach-Object { @{ Item = $_; Build = $false } })
    $clash = @($moves | Where-Object { Test-Path -LiteralPath (Join-Path $new $_.Item.Name) } | ForEach-Object { $_.Item.Name })
    if ($clash) {
        $results += [pscustomobject]@{ App = $app.Name; Result = 'skipped: clash'; Detail = "already in ${new}: $($clash -join ', ')" }
        continue
    }
    $manifest = @()
    foreach ($m in $moves | Where-Object { $_.Build }) {
        $m.Files = @()
        if ($m.Item.PSIsContainer) {
            $base = $m.Item.FullName.Substring($release.Length + 1)
            $m.Files = @(Get-ChildItem -LiteralPath $m.Item.FullName -Recurse -File -Force | ForEach-Object { Join-Path $base $_.FullName.Substring($m.Item.FullName.Length + 1) })
        } elseif ($m.Item.Name -ne '.publish.json') { $m.Files = @($m.Item.Name) }
        $manifest += $m.Files
    }
    $state = @($moves | Where-Object { -not $_.Build } | ForEach-Object { $_.Item.Name })
    $hasDebug = Test-Path -LiteralPath (Join-Path $old 'Debug')
    Write-Host ''
    Write-Host "  $($app.Name)" -ForegroundColor Cyan
    Write-Host "    ${verb}move Release ($($manifest.Count) build files) -> $new"
    if ($state) { Write-Host "    ${verb}keep state: $($state -join ', ') -> $new" }
    if ($hasDebug) { Write-Host "    ${verb}delete $old\Debug" }
    Write-Host "    ${verb}remove $old"
    if ($running) { Write-Host "    -Apply would skip it while these run from it: $runText" -ForegroundColor Yellow }
    if ($Apply) {
        New-Item -ItemType Directory -Force $new | Out-Null
        $crossDrive = [IO.Path]::GetPathRoot($old) -ne [IO.Path]::GetPathRoot($new)
        $moved = @()
        try {
            foreach ($m in $moves) {
                $dest = Join-Path $new $m.Item.Name
                if ($crossDrive -and $m.Item.PSIsContainer) {
                    Copy-Item -LiteralPath $m.Item.FullName -Destination $dest -Recurse -Force
                    $moved += $m
                    Remove-Item -LiteralPath $m.Item.FullName -Recurse -Force
                } else {
                    Move-Item -LiteralPath $m.Item.FullName -Destination $dest
                    $moved += $m
                }
            }
        } finally {
            # The union with what's already recorded: an earlier run or /release may have written the manifest.
            $manifestPath = Join-Path $new '.deploy-manifest.txt'
            $listed = @(if (Test-Path -LiteralPath $manifestPath) { Get-Content -LiteralPath $manifestPath -Encoding UTF8 })
            $listed += @($moved | Where-Object { $_.Build } | ForEach-Object { $_.Files })
            Set-Content -LiteralPath $manifestPath -Value @($listed | Where-Object { $_ } | Sort-Object -Unique) -Encoding UTF8
        }
        if ($hasDebug) { Remove-Item -LiteralPath (Join-Path $old 'Debug') -Recurse -Force }
        if ((Test-Path -LiteralPath $release) -and -not (Get-ChildItem -LiteralPath $release -Force)) { Remove-Item -LiteralPath $release -Force }
        if (-not (Get-ChildItem -LiteralPath $old -Force)) { Remove-Item -LiteralPath $old -Force }
    }
    $results += [pscustomobject]@{ App = $app.Name; Result = "$($verb)migrate$(if ($running) { ' (blocked: running)' })"; Detail = "$($manifest.Count) build files$(if ($state) { "; state kept: $($state -join ', ')" })$(if ($hasDebug) { '; Debug deleted' })" }
}
if ($Apply -and -not $Repo -and -not (Get-ChildItem -LiteralPath $OldRoot -Force)) {
    Remove-Item -LiteralPath $OldRoot -Force
    $parent = Split-Path -Parent $OldRoot
    if (-not (Get-ChildItem -LiteralPath $parent -Force)) { Write-Host "  $parent is now empty (left in place)." }
}
Write-Host ''
$results | Format-Table -AutoSize -Wrap | Out-String -Width 300 | Write-Host
