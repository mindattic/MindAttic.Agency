#Requires -Version 5.1
<#
.SYNOPSIS
    Writes the workspace waterfall: every open leaf ticket in every repo, layered into build waves by the
    cross-repo `requires` graph, plus the tree it rolls up into (MAT-T462).

.DESCRIPTION
    Wave 0 is every open leaf (a ticket with no open part-of children) none of whose prerequisites is still open.
    Wave n is every leaf whose open prerequisites all sit in earlier waves. A prerequisite that is a container counts
    as all of its open leaves. Everything in one wave can be worked in parallel. Prerequisite cycles are reported,
    not followed.

    Output (default <WorkspaceRoot>\docs\waterfall\): WATERFALL.md, and a self-contained page (index.html, style.css,
    app.js, data.js) that opens straight from disk.

.EXAMPLE
    powershell -File shared\waterfall\build-waterfall.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkspaceRoot = '',
    [string]$OutDir
)
if (-not $WorkspaceRoot) { . (Join-Path $PSScriptRoot '..\paths.ps1'); $WorkspaceRoot = Get-MindAtticWorkspace }
$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path $WorkspaceRoot 'docs\waterfall' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$all   = tickets ticket list --root $WorkspaceRoot --json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or -not $all) { throw "tickets ticket list failed (exit $LASTEXITCODE): not overwriting the waterfall with an empty plan (MAT-T558)" }
$queue = tickets ticket queue --root $WorkspaceRoot --json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw "tickets ticket queue failed (exit $LASTEXITCODE) (MAT-T558)" }
$q = @{}; foreach ($r in $queue) { $q[$r.id] = $r }
$byId = @{}; foreach ($t in $all) { $byId[$t.id] = $t }
$open = @($all | Where-Object { $_.status -eq 'open' })
$openIds = @{}; foreach ($t in $open) { $openIds[$t.id] = $true }

$children = @{}
foreach ($t in $open) {
    if ($t.parent -and $openIds.ContainsKey($t.parent)) {
        if (-not $children.ContainsKey($t.parent)) { $children[$t.parent] = New-Object System.Collections.Generic.List[string] }
        $children[$t.parent].Add($t.id)
    }
}
function Get-Leaves([string]$id) {
    if (-not $children.ContainsKey($id)) { return ,@($id) }
    $out = @(); foreach ($c in $children[$id]) { $out += Get-Leaves $c }; return ,$out
}
$leaves = @($open | Where-Object { -not $children.ContainsKey($_.id) })

# A leaf inherits its ancestors' open prerequisites too (a feature that requires another feature holds all its leaves).
function Get-Ancestors([string]$id) {
    $chain = @(); $cur = $byId[$id]
    while ($cur -and $cur.parent -and $openIds.ContainsKey($cur.parent)) { $chain += $cur.parent; $cur = $byId[$cur.parent] }
    return ,$chain
}
$prereq = @{}
foreach ($l in $leaves) {
    $set = New-Object System.Collections.Generic.HashSet[string]
    foreach ($src in @($l.id) + (Get-Ancestors $l.id)) {
        if ($q.ContainsKey($src)) {
            foreach ($r in @($q[$src].requires)) {
                $rid = if ($r -is [string]) { $r } else { $r.id }
                if (-not $rid -or -not $openIds.ContainsKey($rid)) { continue }
                # A prerequisite inside the requiring ticket's own subtree (or one of the leaf's own containers)
                # orders siblings; it is not a dependency of every leaf under the requiring ticket.
                if ($rid -eq $src -or ((Get-Ancestors $rid) -contains $src) -or ((Get-Ancestors $l.id) -contains $rid)) {
                    if ($src -ne $l.id) { continue }
                }
                foreach ($x in (Get-Leaves $rid)) { if ($x -ne $l.id) { [void]$set.Add($x) } }
            }
        }
    }
    $prereq[$l.id] = $set
}

$wave = @{}; $state = @{}; $cycles = New-Object System.Collections.Generic.List[string]
function Get-Wave([string]$id) {
    if ($wave.ContainsKey($id)) { return $wave[$id] }
    if ($state[$id] -eq 'visiting') { $cycles.Add($id); return 0 }
    $state[$id] = 'visiting'; $w = 0
    foreach ($p in $prereq[$id]) { if ($prereq.ContainsKey($p)) { $w = [Math]::Max($w, (Get-Wave $p) + 1) } }
    $state[$id] = 'done'; $wave[$id] = $w; return $w
}
foreach ($l in $leaves) { [void](Get-Wave $l.id) }

function Get-Level($t) { if ($t.level) { $t.level } elseif ($t.labels -contains 'epic') { 'epic' } else { '?' } }
function Get-Name($t) { if ($t.name) { $t.name } else { $s = $t.summary -replace '\s+', ' '; $s.Substring(0, [Math]::Min(70, $s.Length)) } }
function Get-Epic([string]$id) { $a = Get-Ancestors $id; if ($a.Count) { $a[-1] } else { $id } }

$rows = foreach ($l in $leaves) {
    $qq = $q[$l.id]
    [pscustomobject]@{
        id = $l.id; repo = $l.repo; level = (Get-Level $l); name = (Get-Name $l); wave = $wave[$l.id]
        priority = if ($qq) { [int]$qq.priority } else { 0 }
        approval = if ($qq) { $qq.approval } else { '' }
        epic = (Get-Epic $l.id); parent = $l.parent
        requires = @($prereq[$l.id])
    }
}
$rows = @($rows | Sort-Object wave, @{ e = 'priority'; Descending = $true }, repo, id)
$maxWave = ($rows | Measure-Object wave -Maximum).Maximum
$now = (Get-Date).ToString('yyyy-MM-dd HH:mm')

# ---- WATERFALL.md -------------------------------------------------------------------------------------------------
$md = New-Object System.Text.StringBuilder
[void]$md.AppendLine('# The waterfall: every open story and task, from the single source')
[void]$md.AppendLine('')
[void]$md.AppendLine("> Generated $now by ``MindAttic.Agency/shared/waterfall/build-waterfall.ps1`` from the ticket database (MAT-T462).")
[void]$md.AppendLine('> Do not edit: change the tickets and rerun. The source is `docs/ECOSYSTEM.md`; the method is')
[void]$md.AppendLine('> `mindattic-agent-standard/docs/single-source.md`. Wave 0 can start now; each later wave starts when the waves')
[void]$md.AppendLine('> before it finish. Inside a wave everything runs in parallel; higher priority first.')
[void]$md.AppendLine('')
$repos = @($rows | Select-Object -ExpandProperty repo -Unique | Sort-Object)
[void]$md.AppendLine("**$($rows.Count) open leaves** (stories and tasks) in **$($repos.Count) repos**, **$($maxWave + 1) waves**; open tickets in all: $($open.Count).")
if ($cycles.Count) { [void]$md.AppendLine(''); [void]$md.AppendLine("**Prerequisite cycles to fix:** $((($cycles | Select-Object -Unique) -join ', '))") }
$unapproved = @($rows | Where-Object { $_.approval -and $_.approval -ne 'approved' })
if ($unapproved.Count) { [void]$md.AppendLine(''); [void]$md.AppendLine("**Waiting for the owner's approval:** $(($unapproved.id) -join ', ')") }
[void]$md.AppendLine('')
[void]$md.AppendLine('| Wave | Leaves | Repos |')
[void]$md.AppendLine('|---|---|---|')
foreach ($g in ($rows | Group-Object wave | Sort-Object { [int]$_.Name })) {
    [void]$md.AppendLine("| $($g.Name) | $($g.Count) | $((($g.Group.repo | Select-Object -Unique).Count)) |")
}
[void]$md.AppendLine('')
[void]$md.AppendLine('## Part 1: the waves (build order)')
foreach ($g in ($rows | Group-Object wave | Sort-Object { [int]$_.Name })) {
    [void]$md.AppendLine('')
    [void]$md.AppendLine("### Wave $($g.Name)")
    [void]$md.AppendLine('')
    [void]$md.AppendLine('| Repo | Ticket | Level | Name | Priority | Waits for |')
    [void]$md.AppendLine('|---|---|---|---|---|---|')
    foreach ($r in $g.Group) {
        $wf = if ($r.requires.Count) { ($r.requires | Select-Object -First 4) -join ', ' } else { '' }
        if ($r.requires.Count -gt 4) { $wf += " +$($r.requires.Count - 4)" }
        [void]$md.AppendLine("| $($r.repo) | $($r.id) | $($r.level) | $($r.name -replace '\|','/') | $($r.priority) | $wf |")
    }
}
[void]$md.AppendLine('')
[void]$md.AppendLine('## Part 2: the trees (each repo''s tree, top down, with each leaf''s wave)')
$tops = @($open | Where-Object { -not ($_.parent -and $openIds.ContainsKey($_.parent)) })
function Write-Node([string]$id, [int]$depth) {
    $t = $byId[$id]; $pad = '  ' * $depth
    $w = if ($wave.ContainsKey($id)) { " - wave $($wave[$id])" } else { '' }
    [void]$md.AppendLine("$pad- **$(Get-Level $t)** $id $(Get-Name $t)$w")
    if ($children.ContainsKey($id)) {
        foreach ($c in ($children[$id] | Sort-Object { -[int]($q[$_].priority) }, { $_ })) { Write-Node $c ($depth + 1) }
    }
}
foreach ($repo in ($tops | Select-Object -ExpandProperty repo -Unique | Sort-Object)) {
    [void]$md.AppendLine(''); [void]$md.AppendLine("### $repo"); [void]$md.AppendLine('')
    foreach ($t in ($tops | Where-Object { $_.repo -eq $repo } | Sort-Object { -[int]($q[$_.id].priority) }, id)) { Write-Node $t.id 0 }
}
[IO.File]::WriteAllText((Join-Path $OutDir 'WATERFALL.md'), $md.ToString(), (New-Object Text.UTF8Encoding($false)))

# ---- self-contained page --------------------------------------------------------------------------------------------
$data = [pscustomobject]@{ generated = $now; openTickets = $open.Count; waves = $maxWave + 1; rows = $rows }
$json = $data | ConvertTo-Json -Depth 5 -Compress
[IO.File]::WriteAllText((Join-Path $OutDir 'data.js'), "window.WATERFALL = $json;", (New-Object Text.UTF8Encoding($false)))
$here = Split-Path $MyInvocation.MyCommand.Path -Parent
foreach ($f in 'index.html', 'style.css', 'app.js') { Copy-Item (Join-Path $here "page\$f") (Join-Path $OutDir $f) -Force }
"waterfall: $($rows.Count) leaves, $($maxWave + 1) waves, $($repos.Count) repos, cycles: $($cycles.Count) -> $OutDir"
