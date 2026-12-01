#Requires -Version 5.1
<#
.SYNOPSIS
    Finds the connective tissue a repo's plan is missing: every open feature or epic with two or more parts and no
    `membrane` child (MAT-T484). With -Apply, files a skeleton membrane story for each.

.DESCRIPTION
    A membrane is the one story under a container that makes its parts work as one: it wires the siblings together
    (shared state, events, data handed from one to the next, a single flow through them) and proves the container's
    own acceptance end to end. It `requires` every sibling, so it is always the last leaf of its container; the
    container closes when it does. A feature membrane joins stories; an epic membrane joins features and requires
    their membranes. That is how a pyramid is built: leaves, then the feature's tissue, then the epic's.

    -Apply files each missing membrane as `level:story`, label `membrane`, part-of the container, requiring every
    open sibling, named "<container name> works as one". The agent who works it rewrites the summary to say which
    parts meet and how.

.EXAMPLE
    powershell -File shared\buildup\membranes.ps1 -Repo KnowYourMech
    powershell -File shared\buildup\membranes.ps1 -Repo KnowYourMech -Apply
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repo,
    [string]$WorkspaceRoot = 'D:\Projects\MindAttic',
    [switch]$Apply
)
$ErrorActionPreference = 'Stop'
$all = tickets ticket list --root $WorkspaceRoot --repo $Repo --json | ConvertFrom-Json
$open = @($all | Where-Object { $_.status -eq 'open' })
$kids = @{}
foreach ($t in $all) {
    if ($t.parent -and $t.status -ne 'wont-do') {
        if (-not $kids.ContainsKey($t.parent)) { $kids[$t.parent] = @() }
        $kids[$t.parent] += $t
    }
}
$missing = @()
foreach ($c in ($open | Where-Object { $_.level -in 'feature', 'epic' })) {
    $parts = @($kids[$c.id])
    if ($parts.Count -lt 2) { continue }
    if (@($parts | Where-Object { @($_.labels) -contains 'membrane' }).Count) { continue }
    $missing += [pscustomobject]@{ id = $c.id; level = $c.level; name = $(if ($c.name) { $c.name } else { $c.summary }); parts = $parts }
}
if (-not $missing.Count) { Write-Host "$Repo`: every open feature and epic with two or more parts has its membrane."; return }
# PowerShell 5.1 turns a native command's stderr warning into a terminating error under 'Stop'; the tickets
# CLI warns on stderr (a summary that reads alike), which aborted -Apply half way through a membrane's links.
$ErrorActionPreference = 'Continue'
foreach ($m in $missing) {
    $openParts = @($m.parts | Where-Object status -eq 'open')
    Write-Host ("{0} {1} '{2}': {3} parts ({4} open), no membrane" -f $m.level, $m.id, $m.name, $m.parts.Count, $openParts.Count)
    if (-not $Apply) { continue }
    $joins = if ($m.level -eq 'epic') { 'features' } else { 'stories' }
    $summary = "$($m.name) works as one: wire its $joins together and prove the $($m.level)'s acceptance end to end"
    $id = (tickets ticket new --root $WorkspaceRoot --repo $Repo --type feature --name "$($m.name) works as one" --summary $summary --parent $m.id 2>$null | Select-Object -Last 1).Trim()
    if ($id -notmatch '-T\d+$') { Write-Warning "could not file the membrane for $($m.id)"; continue }
    tickets ticket level $id story | Out-Null
    tickets ticket label add $id membrane | Out-Null
    foreach ($p in $openParts) { tickets ticket link $id requires $p.id | Out-Null }
    Write-Host "  filed $id (requires $($openParts.Count) open parts)"
}
