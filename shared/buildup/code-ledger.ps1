#Requires -Version 5.1
<#
.SYNOPSIS
    The comb: accounts for every tracked source file in a repo against a ticket in its tree, and writes
    <repo>\docs\CODE_LEDGER.md (MAT-T484). Code no ticket accounts for is tech debt.

.DESCRIPTION
    A file is placed by, in order:
      1. an `assigned` row an agent wrote in docs/CODE_LEDGER.md (a path, or a folder ending in `/` covering every
         file under it unless a longer row overrides it); assigned rows are kept verbatim on every regeneration;
      2. its history: every commit that touched it, matched to tickets by the ticket ID in the commit subject or by
         the commit hash in a ticket's `ref`.
    The ticket found must be *seated*: it has a level and sits in the repo's tree (an epic, or a ticket with a parent).
    The status of each file is then:
      accounted    a seated ticket (closed or open) owns it
      unseated     only tickets outside the tree touched it (pre-tree history): seat the ticket or assign a story
      unaccounted  no ticket at all: assign it to a story, file a `debt` story to abstract and rebuild it, or remove it

    Output: docs/CODE_LEDGER.md (status table plus the assigned rows) and, with -Json, the rows on stdout.
    -Check exits 1 when anything is not accounted (for a hook or a coordinator).

.EXAMPLE
    powershell -File shared\buildup\code-ledger.ps1 -Repo KnowYourMech
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repo,
    [string]$WorkspaceRoot = 'D:\Projects\MindAttic',
    [switch]$Json,
    [switch]$Check
)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $WorkspaceRoot $Repo
if (-not (Test-Path (Join-Path $dir '.git'))) { throw "$Repo is not a git repo under $WorkspaceRoot" }
$SourcePattern = '\.(cs|xaml|axaml|razor|cshtml|ps1|psm1|py|js|mjs|ts|tsx|jsx|vue|svelte|css|scss|html|htm|cpp|cc|c|h|hpp|kt|kts|java|swift|go|rs|lua|gd|shader|hlsl|uss|uxml|sql|props|targets|reds)$|(^|/)(pre-commit|commit-msg|pre-push|post-commit|post-merge)$'
$VendorPattern = '(^|/)(ThirdParty|Plugins|vendor|node_modules|Packages|Library|External|Assets/(Plugins|ThirdParty|Store|AssetStore|TextMesh Pro))/|\.min\.(js|css)$|(^|/)(wwwroot/lib|dist|build|bin|obj)/'
# A game's install layout is the product, not vendor, though it sits under bin/ and plugins/ (build-up R16), and so is
# a MindAttic-named Unreal plugin under Plugins/ (R20).
$ProductPattern = '(^|/)bin/x64/plugins/cyber_engine_tweaks/mods/|(^|/)Plugins/MindAttic[^/]*/'

# Tickets of this repo, which are seated, and which commit each ticket's ref names.
$tickets = tickets ticket list --root $WorkspaceRoot --repo $Repo --json | ConvertFrom-Json
$byId = @{}; foreach ($t in $tickets) { $byId[$t.id] = $t }
function Test-Seated($t) { return [bool]($t -and $t.level -and ($t.level -eq 'epic' -or $t.parent)) }
$refCommit = @{}
foreach ($t in $tickets) {
    foreach ($m in [regex]::Matches([string]$t.ref, '\b[0-9a-f]{7,40}\b')) { $refCommit[$m.Value] = $t.id }
}

# One pass over history: file -> tickets.
$fileTickets = @{}
$cur = @()
foreach ($line in (git -C $dir log --name-only --format='@@%H%x09%s' 2>$null)) {
    if ($line.StartsWith('@@')) {
        $parts = $line.Substring(2).Split("`t", 2)
        $hash = $parts[0]; $subject = if ($parts.Count -gt 1) { $parts[1] } else { '' }
        $cur = @([regex]::Matches($subject, '\b[A-Z][A-Z0-9]*(\.[A-Z0-9]+)*-T\d+\b') | ForEach-Object { $_.Value })
        # A ticket's ref names a commit only when the subject names no ticket; mark it so a subject match wins.
        if (-not $cur.Count) { foreach ($k in $refCommit.Keys) { if ($hash.StartsWith($k)) { $cur += 'ref:' + $refCommit[$k] } } }
        continue
    }
    if (-not $line) { continue }
    if (-not $fileTickets.ContainsKey($line)) { $fileTickets[$line] = New-Object System.Collections.Generic.HashSet[string] }
    foreach ($id in $cur) { [void]$fileTickets[$line].Add($id) }
}

# Assigned rows kept from the existing ledger: | path | ticket | assigned | note |
$ledger = Join-Path $dir 'docs\CODE_LEDGER.md'
$assigned = @()
if (Test-Path $ledger) {
    foreach ($l in [IO.File]::ReadAllLines($ledger)) {
        if ($l -match '^\|\s*`?([^|`]+?)`?\s*\|\s*([A-Z][A-Z0-9.]*-T\d+)\s*\|\s*assigned\s*\|\s*(.*?)\s*\|\s*$') {
            $assigned += [pscustomobject]@{ path = $Matches[1].Trim(); ticket = $Matches[2]; note = $Matches[3] }
        }
    }
}
function Get-Assignment([string]$path) {
    $best = $null
    foreach ($a in $assigned) {
        $hit = ($a.path -eq $path) -or ($a.path.EndsWith('/') -and $path.StartsWith($a.path))
        if ($hit -and (-not $best -or $a.path.Length -gt $best.path.Length)) { $best = $a }
    }
    return $best
}

$rows = foreach ($f in (git -C $dir ls-files 2>$null)) {
    if ($f -notmatch $SourcePattern -or ($f -match $VendorPattern -and $f -notmatch $ProductPattern)) { continue }
    $a = Get-Assignment $f
    if ($a) {
        $st = if (Test-Seated $byId[$a.ticket]) { 'accounted' } else { 'unseated' }
        [pscustomobject]@{ path = $f; status = $st; ticket = $a.ticket; how = 'assigned'; candidates = '' }
        continue
    }
    $raw = if ($fileTickets.ContainsKey($f)) { @($fileTickets[$f]) } else { @() }
    $ids = @($raw | ForEach-Object { $_ -replace '^ref:', '' } | Select-Object -Unique)
    # Subject matches first; a ref-only match (often a large first commit) counts only when nothing else does.
    $seated = @($raw | Where-Object { $_ -notlike 'ref:*' -and (Test-Seated $byId[$_]) })
    if (-not $seated.Count) { $seated = @($raw | Where-Object { $_ -like 'ref:*' } | ForEach-Object { $_.Substring(4) } | Where-Object { Test-Seated $byId[$_] } | Select-Object -Unique) }
    if ($seated.Count) {
        # Prefer the deepest (story/task) ticket.
        $pick = ($seated | Sort-Object { switch ($byId[$_].level) { 'task' { 0 } 'story' { 1 } 'feature' { 2 } default { 3 } } } | Select-Object -First 1)
        [pscustomobject]@{ path = $f; status = 'accounted'; ticket = $pick; how = 'history'; candidates = ($seated -join ' ') }
    } elseif ($ids.Count) {
        [pscustomobject]@{ path = $f; status = 'unseated'; ticket = ''; how = 'history'; candidates = ($ids -join ' ') }
    } else {
        [pscustomobject]@{ path = $f; status = 'unaccounted'; ticket = ''; how = ''; candidates = '' }
    }
}
$rows = @($rows)
$n = $rows.Count
$acc = @($rows | Where-Object status -eq 'accounted').Count
$pct = if ($n) { [math]::Round(100.0 * $acc / $n, 1) } else { 100 }

if ($Json) { $rows | ConvertTo-Json -Depth 3; }
$md = New-Object System.Text.StringBuilder
[void]$md.AppendLine("# Code ledger: $Repo")
[void]$md.AppendLine()
[void]$md.AppendLine('Every tracked source file and the ticket in this repo''s tree that accounts for it (MAT-T484; method:')
[void]$md.AppendLine('`mindattic-agent-standard/docs/build-up.md`). Regenerate with')
[void]$md.AppendLine("``powershell -File MindAttic.Agency/shared/buildup/code-ledger.ps1 -Repo $Repo``. Rows marked ``assigned``")
[void]$md.AppendLine('are written by agents and kept on regeneration; a folder row (ending in `/`) covers every file under it.')
[void]$md.AppendLine()
[void]$md.AppendLine("**Accounted: $acc of $n files ($pct%).** Unseated: $(@($rows | ? status -eq 'unseated').Count). Unaccounted: $(@($rows | ? status -eq 'unaccounted').Count).")
[void]$md.AppendLine()
[void]$md.AppendLine('## Assigned')
[void]$md.AppendLine()
[void]$md.AppendLine('| Path | Ticket | How | Note |')
[void]$md.AppendLine('|---|---|---|---|')
foreach ($a in ($assigned | Sort-Object path)) { [void]$md.AppendLine("| ``$($a.path)`` | $($a.ticket) | assigned | $($a.note) |") }
[void]$md.AppendLine()
[void]$md.AppendLine('## Every file')
[void]$md.AppendLine()
[void]$md.AppendLine('| Path | Status | Ticket | From | Other tickets in its history |')
[void]$md.AppendLine('|---|---|---|---|---|')
foreach ($r in ($rows | Sort-Object @{ e = { switch ($_.status) { 'unaccounted' { 0 } 'unseated' { 1 } default { 2 } } } }, path)) {
    [void]$md.AppendLine("| ``$($r.path)`` | $($r.status) | $($r.ticket) | $($r.how) | $($r.candidates) |")
}
New-Item -ItemType Directory -Force -Path (Split-Path $ledger) | Out-Null
[IO.File]::WriteAllText($ledger, $md.ToString().Replace("`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
if (-not $Json) { Write-Host "$Repo code ledger: $acc of $n source files accounted ($pct%) -> docs\CODE_LEDGER.md" }
if ($Check -and $acc -lt $n) { exit 1 }
