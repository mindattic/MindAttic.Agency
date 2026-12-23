<#
.SYNOPSIS
    Turns a repo's README.md into the standard short pointer to its MindAttic wiki page, moving the full
    README into docs/overview.md first so nothing is lost from the wiki (MAT-T355, HOUSE-LAW-14).

.DESCRIPTION
    1. Copies README.md to docs/overview.md, rewriting every relative link and image path (Markdown links,
       reference definitions, HTML src/href) so it still resolves from docs/: "docs/x.md" becomes "x.md",
       "README.md" becomes "overview.md", anything else gets "../". Absolute URLs, anchors, root-relative
       ("/x") links, fenced code blocks and inline code are left alone.
    2. Writes README.md from README.template.md: name, one-line description, the wiki link, the brochure
       link. The template's first line is the marker <!-- mindattic:readme-pointer ... -->, which
       MindAttic.Docs's tools/build-hub.ps1 looks for: when present, the repo's wiki front page comes from
       docs/overview.md instead of README.md.

    Idempotent: a README that already carries the marker is only refreshed from the template (overview.md is
    never overwritten). Refuses when docs/overview.md already exists and the README is not yet a pointer.

    The wiki URL pattern matches shared/brochure/build-brochure.ps1's $WikiUrlPattern (brochure.json
    "wikiPage" overrides the page name there and here).

    With -Commit, pulls first, commits README.md + docs/overview.md by path with "<subject> (<Ticket>)" and
    pushes. Never bypasses hooks.

.EXAMPLE
    powershell -File shared\readme-pointer\convert-readme.ps1 -Repo MindAttic.Psst -DryRun
.EXAMPLE
    powershell -File shared\readme-pointer\convert-readme.ps1 -Repo MindAttic.Psst -Commit -Ticket M.PSST-T12
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Repo,
    [string]$Workspace,
    [string]$Owner = 'mindattic',
    [string]$Description,
    [string]$OverviewPath = 'docs/overview.md',
    # Tour/gallery root (Auto.YouTubeStudio docs/SHOWCASE-CONTRACT.md): a {Repo}\gallery\*-shot-00.jpg there makes the README's showcase line a thumbnail.
    [string]$ShowcaseRoot,
    [switch]$DryRun,
    [switch]$Commit,
    [string]$Ticket,
    # Extra commit-message paragraphs (e.g. Co-Authored-By trailers), each passed as its own -m.
    [string[]]$Trailer
)

$ErrorActionPreference = 'Stop'
if (-not $Workspace) { $Workspace = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent }
. (Join-Path $PSScriptRoot '..\paths.ps1')
if (-not $ShowcaseRoot) { $ShowcaseRoot = [IO.Path]::Combine((Get-MindAtticTemp), 'MindAttic\Capture') }
$Marker = '<!-- mindattic:readme-pointer'
$WikiUrlPattern = 'https://mindattic.com/wiki/docs/index.php?title={0}'
$BrochureUrlPattern = 'https://{0}.github.io/{1}/'

$root = Join-Path $Workspace $Repo
$readmePath = Join-Path $root 'README.md'
$overviewFull = Join-Path $root ($OverviewPath -replace '/', '\')
if (-not (Test-Path -LiteralPath $readmePath)) { throw "$Repo has no README.md" }
if ($Commit -and -not $Ticket) { throw "-Commit needs -Ticket" }

if ($Commit) {
    # Fast-forward only: a shared checkout is never stashed, reset or rebased under someone else's work.
    $ErrorActionPreference = 'Continue'
    git -C $root pull --ff-only --quiet 2>&1 | Out-Host
    $pullExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($pullExit) { throw "git pull --ff-only failed in $Repo" }
    $dirty = git -C $root status --porcelain -- README.md $OverviewPath
    if ($dirty) { throw "$Repo has uncommitted changes to README.md or $OverviewPath; leaving it alone" }
}

$utf8 = New-Object Text.UTF8Encoding $false
$readme = [IO.File]::ReadAllText($readmePath)
$isPointer = $readme.TrimStart().StartsWith($Marker)

# ---- one-line description: -Description, else GitHub's, else brochure.json summary/tagline ----
$brochure = $null
$brochurePath = Join-Path $root '.github\brochure.json'
if (Test-Path -LiteralPath $brochurePath) { $brochure = Get-Content -Raw -Encoding UTF8 -LiteralPath $brochurePath | ConvertFrom-Json }
if (-not $Description) {
    $ErrorActionPreference = 'Continue'
    $Description = (& gh repo view "$Owner/$Repo" --json description --jq .description 2>$null)
    $ErrorActionPreference = 'Stop'
    if ($Description) { $Description = ($Description -join ' ').Trim() }
}
if (-not $Description -and $brochure) {
    foreach ($f in 'summary', 'tagline') { if (-not $Description -and $brochure.PSObject.Properties[$f]) { $Description = [string]$brochure.$f } }
}
if (-not $Description) { throw "$Repo has no description (GitHub or brochure.json); pass -Description" }

$wikiPage = if ($brochure -and $brochure.PSObject.Properties['wikiPage'] -and $brochure.wikiPage) { [string]$brochure.wikiPage } else { $Repo }
$wikiUrl = $WikiUrlPattern -f [uri]::EscapeDataString($wikiPage)
$brochureUrl = $BrochureUrlPattern -f $Owner, $Repo
$slug = $Repo.ToLowerInvariant() -replace '[._ ]', '-'
$projectUrl = "https://mindattic.com/projects/$slug/"
$firstShot = Get-ChildItem -LiteralPath ([IO.Path]::Combine($ShowcaseRoot, "$Repo\gallery")) -Filter '*-shot-00.jpg' -File -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -First 1
$showcase = if ($firstShot) { "[![$Repo tour]($($projectUrl)shots/$($firstShot.Name.ToLowerInvariant()))]($projectUrl)" } else { "**[&#9654; Watch the tour and see screenshots on mindattic.com]($projectUrl)**" }

# ---- 1. README -> docs/overview.md, links rebased onto docs/ ----
$overviewDir = (Split-Path ($OverviewPath -replace '\\', '/') -Parent) -replace '\\', '/'
$overviewName = Split-Path $OverviewPath -Leaf

function Convert-Target([string]$t) {
    if ($t -match '^(?i)([a-z][a-z0-9+.-]*:|#|//|~|/|\{\{)') { return $t }
    $suffix = ''
    $m = [regex]::Match($t, '[#?].*$')
    if ($m.Success) { $suffix = $m.Value; $t = $t.Substring(0, $m.Index) }
    if (-not $t) { return $suffix }
    while ($t.StartsWith('./')) { $t = $t.Substring(2) }
    if ($t -ceq 'README.md') { return $overviewName + $suffix }
    if ($t -ceq $overviewDir -or $t -ceq "$overviewDir/") { return './' + $suffix }
    if ($t.StartsWith("$overviewDir/", [StringComparison]::Ordinal)) { return $t.Substring($overviewDir.Length + 1) + $suffix }
    $up = ((@($overviewDir -split '/') | ForEach-Object { '..' }) -join '/')
    "$up/$t$suffix"
}

$mdLink = [regex]'(!?\[((?:[^\[\]]|\[[^\]]*\])*)\]\(\s*<?)([^)\s>]+)(>?(?:\s+(?:"[^"]*"|''[^'']*''))?\s*\))'
$refDef = [regex]'^(\s{0,3}\[(?!\^)[^\]]+\]:\s*<?)(\S+?)(>?(\s.*)?)$'
$htmlAttr = [regex]'(\b(?:src|href)\s*=\s*")([^"]+)(")'

# The link text is converted too: a linked image, [![shot](assets/shot.png)](https://...), has its own target there.
function Convert-MdLink($m) {
    $text = $mdLink.Replace($m.Groups[2].Value, { param($n) Convert-MdLink $n })
    $open = $m.Groups[1].Value; $at = $m.Groups[2].Index - $m.Index
    $open.Substring(0, $at) + $text + $open.Substring($at + $m.Groups[2].Length) + (Convert-Target $m.Groups[3].Value) + $m.Groups[4].Value
}

function Convert-Line([string]$line) {
    # Inline code spans are left as written: each is held out as a placeholder, so a link whose text holds code,
    # [`docs/X.md`](docs/X.md), is still matched whole.
    $spans = New-Object Collections.Generic.List[string]
    $line = [regex]::Replace($line, '`+[^`]*`+', { param($m) $spans.Add($m.Value); "$([char]0)$($spans.Count - 1)$([char]0)" })
    $line = $mdLink.Replace($line, { param($m) Convert-MdLink $m })
    $line = $htmlAttr.Replace($line, { param($m) $m.Groups[1].Value + (Convert-Target $m.Groups[2].Value) + $m.Groups[3].Value })
    $line = [regex]::Replace($line, '\x00(\d+)\x00', { param($m) $spans[[int]$m.Groups[1].Value] })
    $refDef.Replace($line, { param($m) $m.Groups[1].Value + (Convert-Target $m.Groups[2].Value) + $m.Groups[3].Value })
}

$wroteOverview = $false
if (-not $isPointer) {
    if (Test-Path -LiteralPath $overviewFull) { throw "$Repo already has $OverviewPath; refusing to overwrite it" }
    $lines = $readme -split "`r?`n"
    $fence = $null
    $out = foreach ($line in $lines) {
        if ($line -match '^\s{0,3}(`{3,}|~{3,})') {
            $tick = $Matches[1]
            if (-not $fence) { $fence = $tick } elseif ($tick[0] -eq $fence[0] -and $tick.Length -ge $fence.Length) { $fence = $null }
            $line; continue
        }
        if ($fence) { $line; continue }
        Convert-Line $line
    }
    $overview = ($out -join "`n").TrimEnd() + "`n"
    if ($DryRun) {
        Write-Host "[readme-pointer] $Repo : would write $OverviewPath ($($overview.Length) chars)"
    } else {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $overviewFull) | Out-Null
        [IO.File]::WriteAllText($overviewFull, $overview, $utf8)
        $wroteOverview = $true
    }
}

# ---- 2. README.md from the template ----
$template = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'README.template.md'))
$fill = [ordered]@{
    '{{Name}}'          = $Repo
    '{{Description}}'   = $Description
    '{{WikiUrl}}'       = $wikiUrl
    '{{WikiLabel}}'     = "MindAttic wiki: $wikiPage"
    '{{BrochureUrl}}'   = $brochureUrl
    '{{BrochureLabel}}' = ($brochureUrl -replace '^https://', '').TrimEnd('/')
    '{{Showcase}}'      = $showcase
}
$pointer = $template
foreach ($k in $fill.Keys) { $pointer = $pointer.Replace($k, [string]$fill[$k]) }
$pointer = ($pointer -replace "`r`n", "`n").TrimEnd() + "`n"
if ($DryRun) {
    Write-Host "[readme-pointer] $Repo : would write README.md:`n$pointer"
    return
}
if ($pointer -ceq ($readme -replace "`r`n", "`n")) { Write-Host "[readme-pointer] $Repo : README.md already current"; if (-not $wroteOverview) { return } }
[IO.File]::WriteAllText($readmePath, $pointer, $utf8)
Write-Host "[readme-pointer] $Repo : README.md is a pointer; full content in $OverviewPath"

if ($Commit) {
    $paths = @('README.md')
    if ($wroteOverview) { git -C $root add -- $OverviewPath; $paths += $OverviewPath }
    $ErrorActionPreference = 'Continue'
    $msgArgs = @('-m', "README.md is a pointer to the MindAttic docs wiki; full content moved to $OverviewPath ($Ticket)")
    if ($Trailer) { $msgArgs += @('-m', ($Trailer -join "`n")) }
    git -C $root commit --quiet @msgArgs -- @paths 2>&1 | Out-Host
    $commitExit = $LASTEXITCODE
    if (-not $commitExit) { git -C $root push --quiet origin HEAD:main 2>&1 | Out-Host }
    $pushExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($commitExit) { throw "git commit failed in $Repo (hook refused?)" }
    if ($pushExit) { throw "git push failed in $Repo" }
    Write-Host "[readme-pointer] $Repo : committed and pushed"
}
