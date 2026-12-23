<#
.SYNOPSIS
    Puts the mindattic.com showcase line right under the first H1 of every workspace repo's README.md
    (MAT-T730, Auto.YouTubeStudio docs/SHOWCASE-CONTRACT.md).

.DESCRIPTION
    For every repo in docs/workspace-repos.json that exists locally and has a README.md, inserts (or replaces)
    the block between <!-- mindattic:showcase --> and <!-- /mindattic:showcase -->. The block links
    https://mindattic.com/projects/{slug}/ (tour video + screenshot gallery): a thumbnail of the first gallery
    shot when {ShowcaseRoot}\{Repo}\gallery\*-shot-00.jpg exists (served by MindAttic.Web's build-projects.ps1
    as projects/{slug}/shots/<file name lowercased>), else a text link. Works on readme-pointer READMEs and
    hand-written ones alike; re-running only rewrites READMEs whose block changed (e.g. a gallery appeared).
    Line endings and a UTF-8 byte-order mark are kept as found. No README is ever created.

    With -Commit, per repo: pulls (fast-forward only), commits README.md alone by path, pushes. A repo whose
    README.md already has uncommitted changes, whose pull fails, or whose commit hook / push refuses is
    skipped and listed at the end. Never bypasses hooks.

.EXAMPLE
    powershell -File shared\readme-pointer\apply-showcase.ps1 -DryRun
.EXAMPLE
    powershell -File shared\readme-pointer\apply-showcase.ps1 -Repos 'MindAttic.*,QuickRead' -Commit
#>
[CmdletBinding()]
param(
    [string]$Workspace,
    [string]$ShowcaseRoot,
    # Repo names or wildcards; a single comma-joined string (from powershell.exe -File) is split.
    [string[]]$Repos,
    [switch]$DryRun,
    [switch]$Commit,
    [string]$Ticket = 'MAT-T730',
    # Extra commit-message paragraphs (e.g. Co-Authored-By trailers), each joined into one -m.
    [string[]]$Trailer
)

$ErrorActionPreference = 'Stop'
if (-not $Workspace) { $Workspace = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent }
. (Join-Path $PSScriptRoot '..\paths.ps1')
if (-not $ShowcaseRoot) { $ShowcaseRoot = [IO.Path]::Combine((Get-MindAtticTemp), 'MindAttic\Capture') }
$Open = '<!-- mindattic:showcase -->'
$Close = '<!-- /mindattic:showcase -->'
$Subject = "README links the project's tour video and screenshots on mindattic.com ($Ticket)"
if ($Repos) { $Repos = @($Repos | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }

$list = Get-Content -Raw -LiteralPath (Join-Path $Workspace 'docs\workspace-repos.json') | ConvertFrom-Json
$names = @($list.Repos | ForEach-Object { $_.Name } | Where-Object { $n = $_; -not $Repos -or @($Repos | Where-Object { $n -like $_ }).Count })

function Get-ShowcaseLine([string]$repo) {
    $slug = $repo.ToLowerInvariant() -replace '[._ ]', '-'
    $url = "https://mindattic.com/projects/$slug/"
    $shot = Get-ChildItem -LiteralPath ([IO.Path]::Combine($ShowcaseRoot, "$repo\gallery")) -Filter '*-shot-00.jpg' -File -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 1
    if ($shot) { "[![$repo tour]($($url)shots/$($shot.Name.ToLowerInvariant()))]($url)" }
    else { "**[&#9654; Watch the tour and see screenshots on mindattic.com]($url)**" }
}

function Set-Showcase([string]$text, [string]$line) {
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $block = $Open + $nl + $line + $nl + $Close
    $existing = [regex]::Match($text, '(?s)' + [regex]::Escape($Open) + '.*?' + [regex]::Escape($Close))
    if ($existing.Success) { return $text.Substring(0, $existing.Index) + $block + $text.Substring($existing.Index + $existing.Length) }
    $fence = $null; $h1 = $null
    # Each line with its own ending, so the H1's position is right in a file that mixes CRLF and LF.
    foreach ($m in [regex]::Matches($text, '([^\n]*?)(?:\r?\n|\z)')) {
        $l = $m.Groups[1].Value
        if ($l -match '^\s{0,3}(`{3,}|~{3,})') {
            $tick = $Matches[1]
            if (-not $fence) { $fence = $tick } elseif ($tick[0] -eq $fence[0] -and $tick.Length -ge $fence.Length) { $fence = $null }
        } elseif (-not $fence -and $l -match '^\s{0,3}#\s') { $h1 = $m; break }
    }
    if (-not $h1) { return $block + $nl + $nl + $text }
    $rest = $text.Substring($h1.Index + $h1.Length).TrimStart("`r", "`n")
    $text.Substring(0, $h1.Index + $h1.Groups[1].Length) + $nl + $nl + $block + $nl + $nl + $rest
}

function Invoke-Git([string]$root) {
    $ErrorActionPreference = 'Continue'
    $out = & git -C $root @args 2>&1 | Out-String
    $script:gitExit = $LASTEXITCODE
    $out.Trim()
}

$changed = @(); $current = @(); $skipped = @(); $missing = @()
foreach ($repo in $names) {
    $root = Join-Path $Workspace $repo
    $readmePath = Join-Path $root 'README.md'
    if (-not (Test-Path -LiteralPath $root)) { $missing += $repo; continue }
    if (-not (Test-Path -LiteralPath $readmePath)) { $skipped += "$repo : no README.md"; continue }

    if ($Commit) {
        if (Invoke-Git $root status --porcelain '--' README.md) { $skipped += "$repo : README.md has uncommitted changes"; continue }
        $pull = Invoke-Git $root pull --ff-only --quiet
        if ($gitExit) { $skipped += "$repo : git pull --ff-only failed: $pull"; continue }
    }

    $bytes = [IO.File]::ReadAllBytes($readmePath)
    $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $text = [IO.File]::ReadAllText($readmePath)
    $new = Set-Showcase $text (Get-ShowcaseLine $repo)
    if ($new -ceq $text) { $current += $repo; continue }

    if ($DryRun) {
        Write-Host "[showcase] $repo : would write $(Get-ShowcaseLine $repo)"
        $changed += $repo; continue
    }
    [IO.File]::WriteAllText($readmePath, $new, (New-Object Text.UTF8Encoding $bom))

    if ($Commit) {
        $msgArgs = @('-m', $Subject)
        if ($Trailer) { $msgArgs += @('-m', ($Trailer -join "`n")) }
        $out = Invoke-Git $root commit --quiet @msgArgs '--' README.md
        if ($gitExit) {
            [IO.File]::WriteAllBytes($readmePath, $bytes)
            $skipped += "$repo : commit refused (hook?): $out"; continue
        }
        $out = Invoke-Git $root push --quiet origin HEAD
        if ($gitExit) { $skipped += "$repo : committed but push failed: $out"; continue }
    }
    Write-Host "[showcase] $repo : README.md updated$(if ($Commit) { ', committed and pushed' })"
    $changed += $repo
}

Write-Host ''
Write-Host ("[showcase] {0}: {1}  already current: {2}  skipped: {3}  not cloned: {4}" -f `
    $(if ($DryRun) { 'would change' } elseif ($Commit) { 'committed' } else { 'changed' }), $changed.Count, $current.Count, $skipped.Count, $missing.Count)
foreach ($s in $skipped) { Write-Host "  skipped $s" }
