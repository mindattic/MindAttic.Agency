#Requires -Version 5.1
<#
.SYNOPSIS
    Writes the build order: every repo ranked from simplest to most complex, the order in which repos are built up
    from their lowest leaves (MAT-T484).

.DESCRIPTION
    Complexity = thousands of lines of tracked source code (the code the comb must account for) + open leaf tickets
    (the work still to build). The owner's four most complex products (Prose, Gadfly, GridGame/Convergence, SpaceGod
    and their satellite repos) are pinned to the end, where they gain most from the method being refined on the
    simpler repos first. Dissertations are writing, not code, and are listed apart.

    A repo is built in its place in this order, but a leaf it `requires` in another repo is pulled forward and built
    first (see mindattic-agent-standard/docs/build-up.md).

    Output: <WorkspaceRoot>\docs\buildup\BUILD_ORDER.md and build-order.json.
#>
[CmdletBinding()]
param(
    [string]$WorkspaceRoot = 'D:\Projects\MindAttic',
    [string]$OutDir
)
$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path $WorkspaceRoot 'docs\buildup' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$SourcePattern = '\.(cs|xaml|axaml|razor|cshtml|ps1|psm1|py|js|mjs|ts|tsx|jsx|vue|svelte|css|scss|html|htm|cpp|cc|c|h|hpp|kt|kts|java|swift|go|rs|lua|gd|shader|hlsl|uss|uxml|sql|props|targets|reds)$|(^|/)(pre-commit|commit-msg|pre-push|post-commit|post-merge)$'
$VendorPattern = '(^|/)(ThirdParty|Plugins|vendor|node_modules|Packages|Library|External|Assets/(Plugins|ThirdParty|Store|AssetStore|TextMesh Pro))/|\.min\.(js|css)$|(^|/)(wwwroot/lib|dist|build|bin|obj)/'
# A game's install layout is the product, not vendor, though it sits under bin/ and plugins/ (build-up R16), and so is
# a MindAttic-named Unreal plugin under Plugins/ (R20).
$ProductPattern = '(^|/)bin/x64/plugins/cyber_engine_tweaks/mods/|(^|/)Plugins/MindAttic[^/]*/'
# Owner, 2026-11-30: these come last. Order among them is by measured complexity.
$Pinned = @('^Prose($|\.)', '^Gadfly($|\.)', '^GridGame\.', '^SpaceGod\.')

$all = tickets ticket list --root $WorkspaceRoot --json | ConvertFrom-Json
$open = @($all | Where-Object { $_.status -eq 'open' })
$hasOpenChild = @{}; foreach ($t in $open) { if ($t.parent) { $hasOpenChild[$t.parent] = $true } }
$repos = @{}
foreach ($t in $open) {
    if (-not $repos.ContainsKey($t.repo)) { $repos[$t.repo] = @{ leaves = 0; containers = 0; membranes = 0 } }
    if ($hasOpenChild.ContainsKey($t.id)) { $repos[$t.repo].containers++ } else { $repos[$t.repo].leaves++ }
    if (@($t.labels) -contains 'membrane') { $repos[$t.repo].membranes++ }
}
# Repos with code but no open ticket still get combed.
Get-ChildItem $WorkspaceRoot -Directory | Where-Object { Test-Path (Join-Path $_.FullName '.git') } | ForEach-Object {
    if (-not $repos.ContainsKey($_.Name)) { $repos[$_.Name] = @{ leaves = 0; containers = 0; membranes = 0 } }
}

$archived = @{}
try { foreach ($g in (gh repo list mindattic --limit 400 --json name,isArchived | ConvertFrom-Json)) { if ($g.isArchived) { $archived[$g.name] = $true } } } catch { }
$ticketRepos = @{}; foreach ($t in $all) { $ticketRepos[$t.repo] = $true }

$rows = foreach ($name in $repos.Keys) {
    $dir = Join-Path $WorkspaceRoot $name
    $loc = 0; $files = 0
    if (Test-Path (Join-Path $dir '.git')) {
        foreach ($f in (git -C $dir ls-files 2>$null)) {
            if ($f -notmatch $SourcePattern -or ($f -match $VendorPattern -and $f -notmatch $ProductPattern)) { continue }
            $p = Join-Path $dir $f
            if (Test-Path -LiteralPath $p -PathType Leaf) { $files++; $loc += [IO.File]::ReadAllLines($p).Count }
        }
    } else { continue }
    $kind = if ($name -like 'Dissertation*') { 'writing' } elseif (($Pinned | Where-Object { $name -match $_ })) { 'pinned' } else { 'build' }
    if ($files -eq 0 -and $repos[$name].leaves -eq 0) { $kind = 'empty' }
    elseif ($archived.ContainsKey($name)) { $kind = 'archived' }
    elseif (-not $ticketRepos.ContainsKey($name)) { $kind = 'no-tickets' }
    elseif ($kind -ne 'writing' -and ($repos[$name].leaves + $repos[$name].containers) -eq 0) { $kind = 'no-open-work' }
    [pscustomobject]@{
        repo = $name; kind = $kind; files = $files; kloc = [math]::Round($loc / 1000, 1)
        leaves = $repos[$name].leaves; containers = $repos[$name].containers; membranes = $repos[$name].membranes
        score = [math]::Round($loc / 1000 + $repos[$name].leaves, 1)
    }
}
$kindRank = @{ build = 0; pinned = 1; writing = 2; 'no-open-work' = 3; archived = 4; 'no-tickets' = 5; empty = 6 }
$ordered = @($rows | Sort-Object @{ e = { $kindRank[$_.kind] } }, score, repo)
$i = 0; foreach ($r in $ordered) { if ($r.kind -in 'build', 'pinned') { $i++; $r | Add-Member place $i } else { $r | Add-Member place '' } }

$ordered | ConvertTo-Json -Depth 3 | Set-Content (Join-Path $OutDir 'build-order.json') -Encoding UTF8
$md = New-Object System.Text.StringBuilder
[void]$md.AppendLine('# Build order: simplest repo first (MAT-T484)')
[void]$md.AppendLine()
[void]$md.AppendLine("Generated $(Get-Date -Format 'yyyy-MM-dd HH:mm') by ``MindAttic.Agency/shared/buildup/build-order.ps1``. Method:")
[void]$md.AppendLine('`mindattic-agent-standard/docs/build-up.md`. Complexity = KLOC of tracked source + open leaf tickets. The owner''s')
[void]$md.AppendLine('four most complex products (Prose, Gadfly, GridGame/Convergence, SpaceGod) are pinned last. A leaf a repo `requires`')
[void]$md.AppendLine('in another repo is pulled forward and built first, wherever that repo sits in this list. Unnumbered rows are not')
[void]$md.AppendLine('built in this order: writing (dissertations), no open work (finished, or an archive candidate awaiting the owner),')
[void]$md.AppendLine('archived on GitHub, no tickets (code with no plan at all: an owner decision), or empty.')
[void]$md.AppendLine()
[void]$md.AppendLine('| # | Repo | Kind | Source files | KLOC | Open leaves | Open containers | Membranes | Score |')
[void]$md.AppendLine('|---|---|---|---|---|---|---|---|---|')
foreach ($r in $ordered) {
    [void]$md.AppendLine("| $($r.place) | $($r.repo) | $($r.kind) | $($r.files) | $($r.kloc) | $($r.leaves) | $($r.containers) | $($r.membranes) | $($r.score) |")
}
[IO.File]::WriteAllText((Join-Path $OutDir 'BUILD_ORDER.md'), $md.ToString().Replace("`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
Write-Host "Build order: $(@($ordered | Where-Object place).Count) repos -> $OutDir\BUILD_ORDER.md"
