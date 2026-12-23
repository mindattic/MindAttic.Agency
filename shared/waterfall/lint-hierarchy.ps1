#Requires -Version 5.1
<#
.SYNOPSIS
    Lints every open epic and feature against the single-source abstraction rubric (MAT-T462) and reports the pass rate.

.DESCRIPTION
    Checks, per open epic or feature (name and summary):
      code     names a file, path, class-like identifier or endpoint (".cs", ".ps1", "\", "/v1/", "Foo.Bar()" ...)
      bucket   is a bucket ("loose ends", "misc", "cleanup", "hygiene", "known bug fixes", "docs match reality")
               unless it is a milestone's polish-and-release feature
      verb     an epic or feature named for an activity ("fix", "refactor", "rename", "migrate", "move", "update")
      single   an epic with exactly one feature (open or closed): a re-check prompt, counted separately
    Writes <OutDir>\LINT.md and LINT.json and prints the pass rate. Use -Label to tag a run (e.g. "baseline").
#>
[CmdletBinding()]
param(
    [string]$WorkspaceRoot = '',
    [string]$OutDir,
    [string]$Label = ''
)
if (-not $WorkspaceRoot) { . (Join-Path $PSScriptRoot '..\paths.ps1'); $WorkspaceRoot = Get-MindAtticWorkspace }
$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path $WorkspaceRoot 'docs\waterfall' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$all = tickets ticket list --root $WorkspaceRoot --json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or -not $all) { throw "tickets ticket list failed (exit $LASTEXITCODE): not writing an empty lint (MAT-T558)" }
$kids = @{}
foreach ($t in $all) { if ($t.parent) { if (-not $kids.ContainsKey($t.parent)) { $kids[$t.parent] = @() }; $kids[$t.parent] += $t } }
$targets = @($all | Where-Object { $_.status -eq 'open' -and ($_.level -eq 'epic' -or $_.level -eq 'feature' -or ($_.labels -contains 'epic')) })

# Matched case-sensitively (-cmatch), so "Foo.Bar" means a class-like name, not "mindattic.com" or "itch.io".
$codeRx   = '((?i:\.(cs|ps1|psm1|py|ts|js|json|md|xaml|csproj|sln|yml|yaml|uasset|cpp|h)\b))|([A-Za-z]:\\)|(\\[A-Za-z0-9_.]+\\)|(/v[0-9]+/)|([A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*\.[A-Z][A-Za-z0-9]+)|(\w+\(\))'
$bucketRx = '(?i)\b(loose ends|misc|miscellaneous|cleanup|clean-up|hygiene|known bug fixes|docs match reality|odds and ends|leftovers|tech debt)\b'
$verbRx   = '(?i)^(fix|refactor|rename|migrate|move|update|cleanup|clean up|remove|delete|tidy)\b'
$polishRx = '(?i)polish'

$rows = foreach ($t in $targets) {
    $lvl = if ($t.level) { $t.level } else { 'epic' }
    $name = if ($t.name) { $t.name } else { '' }
    $text = "$name $($t.summary)"
    $flags = @()
    if ($name -cmatch $codeRx -or ($lvl -eq 'epic' -and $t.summary -cmatch $codeRx)) { $flags += 'code' }
    if ($text -match $bucketRx -and -not ($lvl -eq 'feature' -and $name -match $polishRx)) { $flags += 'bucket' }
    if ($name -match $verbRx) { $flags += 'verb' }
    $single = $false
    if ($lvl -eq 'epic') { $f = @($kids[$t.id] | Where-Object { $_.level -eq 'feature' -and $_.status -ne 'wont-do' }); $single = ($f.Count -eq 1) }
    [pscustomobject]@{ id = $t.id; repo = $t.repo; level = $lvl; name = $name; flags = ($flags -join ','); single = $single; pass = ($flags.Count -eq 0) }
}
$rows = @($rows)
$pass = @($rows | Where-Object pass).Count
$rate = if ($rows.Count) { [Math]::Round(100.0 * $pass / $rows.Count, 1) } else { 100 }
$stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm')
$summary = [pscustomobject]@{ label = $Label; generated = $stamp; checked = $rows.Count; passed = $pass; rate = $rate
    code = @($rows | Where-Object { $_.flags -match 'code' }).Count; bucket = @($rows | Where-Object { $_.flags -match 'bucket' }).Count
    verb = @($rows | Where-Object { $_.flags -match 'verb' }).Count; singleFeatureEpics = @($rows | Where-Object single).Count; rows = $rows }
$suffix = if ($Label) { "-$Label" } else { '' }
[IO.File]::WriteAllText((Join-Path $OutDir "LINT$suffix.json"), ($summary | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
$md = New-Object System.Text.StringBuilder
[void]$md.AppendLine("# Hierarchy lint$(if ($Label) { " ($Label)" })")
[void]$md.AppendLine('')
[void]$md.AppendLine("> Generated $stamp by ``MindAttic.Agency/shared/waterfall/lint-hierarchy.ps1`` against the rubric in")
[void]$md.AppendLine('> `mindattic-agent-standard/docs/single-source.md`.')
[void]$md.AppendLine('')
[void]$md.AppendLine("**$pass of $($rows.Count) open epics and features pass ($rate%).** Flags: code $($summary.code), bucket $($summary.bucket), verb $($summary.verb); single-feature epics to re-check: $($summary.singleFeatureEpics).")
[void]$md.AppendLine('')
[void]$md.AppendLine('| Repo | Ticket | Level | Name | Flags |')
[void]$md.AppendLine('|---|---|---|---|---|')
foreach ($r in ($rows | Where-Object { -not $_.pass } | Sort-Object repo, id)) { [void]$md.AppendLine("| $($r.repo) | $($r.id) | $($r.level) | $($r.name -replace '\|','/') | $($r.flags) |") }
[IO.File]::WriteAllText((Join-Path $OutDir "LINT$suffix.md"), $md.ToString(), (New-Object Text.UTF8Encoding($false)))
"lint$(if ($Label) { " ($Label)" }): $pass/$($rows.Count) pass ($rate%), code $($summary.code), bucket $($summary.bucket), verb $($summary.verb), single-feature epics $($summary.singleFeatureEpics)"
