#Requires -Version 5.1
<#
.SYNOPSIS
    Resolves a repo name for /switch (MAT-T696): prints the one matching repo folder's full path.

.DESCRIPTION
    /switch <repo> retargets a CLI to another repo by moving its working folder there; the
    Orchestrator's gates, the dashboard tab label and the ticket scope all follow a CLI's latest
    working folder, so the cd itself is the switch. This script only decides which folder.

    <Name> may be a full path, a folder name ("Retro.StarGyre"), the part after the last dot
    ("StarGyre"), or any unique piece of a name ("gyre"), case ignored. Candidates are the git
    repos directly under the workspace root. Matching goes exact name, then exact last part,
    then prefix, then substring; the first tier with exactly one hit wins.

    Exit 0: one path printed. Exit 1: nothing matched. Exit 2: ambiguous; the candidates are printed.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string]$Name,
    [string]$WorkspaceRoot
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($WorkspaceRoot)) { $WorkspaceRoot = Split-Path -Parent $PSScriptRoot }
$Name = $Name.Trim().Trim('"', "'").TrimEnd('\', '/')

# A real path (absolute, or relative to the workspace root) needs no matching.
foreach ($p in @($Name, (Join-Path $WorkspaceRoot $Name))) {
    if ([IO.Path]::IsPathRooted($p) -and (Test-Path -LiteralPath $p -PathType Container)) {
        $full = (Resolve-Path -LiteralPath $p).Path
        if (Test-Path -LiteralPath (Join-Path $full '.git')) { Write-Output $full; exit 0 }
        # A plain workspace folder ("docs") may still name a repo ("MindAttic.Docs"): go on to matching.
        if ([IO.Path]::IsPathRooted($Name)) { Write-Output "$full is not a git repo (no .git)."; exit 1 }
    }
}

$repos = @(Get-ChildItem -LiteralPath $WorkspaceRoot -Directory |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') })

$n = $Name.ToLowerInvariant()
$tiers = @(
    { param($d) $d.Name.ToLowerInvariant() -eq $n },
    { param($d) ($d.Name.Split('.')[-1]).ToLowerInvariant() -eq $n },
    { param($d) $d.Name.ToLowerInvariant().StartsWith($n) },
    { param($d) $d.Name.ToLowerInvariant().Contains($n) }
)
foreach ($t in $tiers) {
    $hits = @($repos | Where-Object { & $t $_ })
    if ($hits.Count -eq 1) { Write-Output $hits[0].FullName; exit 0 }
    if ($hits.Count -gt 1) {
        Write-Output "'$Name' matches more than one repo:"
        $hits | ForEach-Object { Write-Output "  $($_.Name)" }
        exit 2
    }
}
Write-Output "No repo under $WorkspaceRoot matches '$Name'."
exit 1
