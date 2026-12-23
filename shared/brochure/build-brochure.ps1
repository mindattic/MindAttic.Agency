<#
.SYNOPSIS
    Builds a repo's GitHub Pages brochure from its .github/brochure.json (HOUSE-LAW-14, MAT-T356).

.DESCRIPTION
    A repo's GitHub Page is its brochure: a one-page advertisement for the project, not a rendering
    of its README. The full documentation lives on the MindAttic wiki (WikiUrlPattern below) and the
    README is a short pointer to it.

    The page's words come from one small data file in the repo, .github/brochure.json (schema:
    shared/brochure/brochure.schema.json, worked example: brochure.example.json). Everything else,
    the Skylight theme, layout, fonts and logo, lives once here in MindAttic.Agency, so a change to
    the theme reaches every repo on its next build (the callers also rebuild weekly).

    The build:
      1. reads and validates .github/brochure.json (required fields, known kind, field shapes);
      2. refuses to build if the file looks like it holds a credential (API keys, tokens, private
         keys, passwords, connection strings): brochures are public and only ever use placeholders;
      3. copies the screenshots it names (repo-relative image paths only, never remote URLs) into
         the site, skipping any that are missing;
      4. writes index.html, 404.html, robots.txt, .nojekyll and the theme into -Out.

    No framework, no tracking, no third-party requests: fonts are self-hosted and the only script is
    a few lines for the copy button.

.EXAMPLE
    powershell -File shared\brochure\build-brochure.ps1 -Root D:\Projects\MindAttic\MindAttic.Psst -Open
.EXAMPLE
    pwsh ./build-brochure.ps1 -Root $env:GITHUB_WORKSPACE -Repo MindAttic.Psst -Out $env:RUNNER_TEMP/site
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Root,
    [string]$Repo,
    [string]$Owner = 'mindattic',
    [string]$Out,
    [switch]$Open
)

# ---- Settings -------------------------------------------------------------------------------------
# Where a repo's full documentation lives. {0} is the wiki page name (brochure.json "wikiPage", else the
# repo name). One line to change when the wiki's page naming settles (MAT-T353).
$WikiUrlPattern = 'https://mindattic.com/wiki/docs/index.php?title={0}'
$WikiHome = 'https://mindattic.com/wiki/docs/'
$MaxImageBytes = 8MB
# ---------------------------------------------------------------------------------------------------

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = (Resolve-Path -LiteralPath $Root).Path

if (-not $Repo) {
    $originUrl = $null
    try { $originUrl = (git -C $Root remote get-url origin 2>$null) } catch { $originUrl = $null }
    if ($originUrl) { $Repo = ($originUrl.Trim() -replace '\.git$', '').TrimEnd('/').Split('/')[-1] }
    if (-not $Repo) { $Repo = Split-Path -Leaf $Root }
}
if (-not $Out) { $Out = Join-Path ([IO.Path]::GetTempPath()) "brochure-$Repo" }

$dataPath = Join-Path $Root '.github/brochure.json'
if (-not (Test-Path -LiteralPath $dataPath)) { throw "No .github/brochure.json in $Root (see shared/brochure/brochure.example.json)." }
$raw = [IO.File]::ReadAllText($dataPath, [Text.Encoding]::UTF8)

# ---- 1. No credentials, ever ----------------------------------------------------------------------
$secretPatterns = [ordered]@{
    # Not after a letter or digit: disk-usage-dashboard-main.png and task-based-agent-orchestration aren't keys (MAT-T592).
    'OpenAI/Anthropic-style key' = '(?<![A-Za-z0-9])sk-(ant-)?[A-Za-z0-9_\-]{20,}'
    'GitHub token'               = '(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}'
    'AWS access key'             = 'AKIA[0-9A-Z]{16}'
    'Google API key'             = 'AIza[0-9A-Za-z_\-]{35}'
    'Slack token'                = 'xox[baprs]-[A-Za-z0-9\-]{10,}'
    'Stripe key'                 = '(sk|rk|pk)_(live|test)_[A-Za-z0-9]{16,}'
    'Private key block'          = '-----BEGIN [A-Z ]*PRIVATE KEY-----'
    'JWT'                        = 'eyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}'
    'Connection string password' = '(?i)(password|pwd)\s*=\s*[^;"\s<]{4,}'
    'Assigned secret'            = '(?i)(api[_-]?key|secret|token|password|passwd)["'']?\s*[:=]\s*["'']?(?!<|\{|\$|your|example|placeholder|xxx|\*\*\*)[A-Za-z0-9_\-+/=]{12,}'
}
# The raw JSON, and again with \" unescaped: a value quoted inside a JSON string (API_KEY=\"...\") starts with a backslash,
# which the patterns' optional quote doesn't match (MAT-T595).
$scan = $raw + "`n" + ($raw -replace '\\"', '"')
foreach ($k in $secretPatterns.Keys) {
    $m = [regex]::Match($scan, $secretPatterns[$k])
    if ($m.Success) {
        throw "brochure.json looks like it contains a credential ($k near '$($m.Value.Substring(0, [Math]::Min(12, $m.Value.Length)))...'). Brochures are public: use a placeholder like <YOUR_API_KEY>."
    }
}

# ---- 2. Read and validate -------------------------------------------------------------------------
$b = $raw | ConvertFrom-Json
$errors = New-Object System.Collections.Generic.List[string]
function Get-Prop($obj, [string]$name) {
    if ($null -eq $obj) { return $null }
    $p = $obj.PSObject.Properties[$name]
    if ($p) { return $p.Value } else { return $null }
}
function Get-List($obj, [string]$name) { $v = Get-Prop $obj $name; if ($null -eq $v) { return ,@() } return ,@($v) }

$kinds = [ordered]@{
    app = 'Application'; library = 'Library'; cli = 'Command-line tool'; tool = 'Tool'; service = 'Service'
    web = 'Web app'; game = 'Game'; mod = 'Game mod'; hardware = 'Hardware'; research = 'Research'; framework = 'Framework'
}
$name = Get-Prop $b 'name'; if (-not $name) { $name = $Repo }
$kind = [string](Get-Prop $b 'kind')
if (-not $kinds.Contains($kind)) { $errors.Add("kind must be one of: $($kinds.Keys -join ', ') (got '$kind')") }
$tagline = Get-Prop $b 'tagline'; if (-not $tagline) { $errors.Add('tagline is required') }
$summary = Get-Prop $b 'summary'; if (-not $summary) { $errors.Add('summary is required') }
$features = Get-List $b 'features'
if ($features.Count -lt 3) { $errors.Add('features needs at least 3 entries') }
foreach ($list in 'features', 'audience', 'steps') {
    $i = 0
    foreach ($f in (Get-List $b $list)) {
        $i++
        if (-not (Get-Prop $f 'title') -or -not (Get-Prop $f 'text')) { $errors.Add("$list[$i] needs a title and a text") }
    }
}
foreach ($l in (Get-List $b 'links')) {
    if (-not (Get-Prop $l 'label') -or ([string](Get-Prop $l 'url')) -notmatch '^https://') { $errors.Add('links[] need a label and an https:// url') }
}
if ($errors.Count) { throw "brochure.json is not valid:`n  - " + ($errors -join "`n  - ") }

# ---- 3. Helpers -----------------------------------------------------------------------------------
function Enc([string]$s) { return [System.Net.WebUtility]::HtmlEncode($s) }
# Inline marks in copy: **bold**, `code`, [text](https://...). Everything else is plain text.
function Fmt([string]$s) {
    $t = Enc $s
    $t = [regex]::Replace($t, '`([^`]+)`', '<code>$1</code>')
    $t = [regex]::Replace($t, '\*\*([^*]+)\*\*', '<strong>$1</strong>')
    $t = [regex]::Replace($t, '\[([^\]]+)\]\((https://[^)\s]+|#[A-Za-z0-9\-]+)\)', '<a href="$2">$1</a>')
    return $t
}
$siteUrl = "https://$($Owner.ToLower()).github.io/$Repo/"
$githubUrl = "https://github.com/$Owner/$Repo"
$wikiPage = Get-Prop $b 'wikiPage'; if (-not $wikiPage) { $wikiPage = $Repo }
$wikiUrl = $WikiUrlPattern -f [uri]::EscapeDataString($wikiPage)

$icoBook = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 19.5V5a2 2 0 0 1 2-2h13v16H6.5A2.5 2.5 0 0 0 4 21.5"/><path d="M8 7h7M8 11h7"/></svg>'
$icoGit = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12 .5a11.5 11.5 0 0 0-3.64 22.41c.58.1.79-.25.79-.56v-2c-3.2.7-3.88-1.37-3.88-1.37-.53-1.33-1.28-1.69-1.28-1.69-1.05-.71.08-.7.08-.7 1.16.08 1.77 1.19 1.77 1.19 1.03 1.77 2.7 1.26 3.36.96.1-.75.4-1.26.73-1.55-2.55-.29-5.24-1.28-5.24-5.68 0-1.26.45-2.28 1.19-3.09-.12-.29-.52-1.46.11-3.05 0 0 .97-.31 3.17 1.18a11 11 0 0 1 5.77 0c2.2-1.49 3.17-1.18 3.17-1.18.63 1.59.23 2.76.11 3.05.74.81 1.19 1.83 1.19 3.09 0 4.41-2.69 5.38-5.26 5.67.41.36.78 1.06.78 2.14v3.17c0 .31.21.67.8.56A11.5 11.5 0 0 0 12 .5Z"/></svg>'
$icoArrow = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7 17 17 7M8 7h9v9"/></svg>'

# ---- 4. Stage the output folder -------------------------------------------------------------------
if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Recurse -Force }
New-Item -ItemType Directory -Path (Join-Path $Out 'theme/fonts') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $Out 'shots') -Force | Out-Null
Copy-Item -Path (Join-Path $here 'theme/*') -Destination (Join-Path $Out 'theme') -Recurse -Force

# Screenshots: repo files only, copied in under shots/.
$imgExt = '.png', '.jpg', '.jpeg', '.gif', '.webp', '.svg', '.avif'
$shots = New-Object System.Collections.Generic.List[object]
$n = 0
foreach ($s in (Get-List $b 'screenshots')) {
    $src = [string](Get-Prop $s 'src')
    if (-not $src) { continue }
    if ($src -match '^[a-z]+://') { Write-Warning "screenshot '$src' skipped: only files in the repo are published"; continue }
    $full = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, $src))
    # This platform's separator: a hard-coded backslash made every screenshot 'outside the repo' on the Linux Pages runner (MAT-T610).
    $rootPrefix = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) { Write-Warning "screenshot '$src' skipped: outside the repo"; continue }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { Write-Warning "screenshot '$src' skipped: not found"; continue }
    $ext = [IO.Path]::GetExtension($full).ToLower()
    if ($imgExt -notcontains $ext) { Write-Warning "screenshot '$src' skipped: not an image"; continue }
    if ((Get-Item -LiteralPath $full).Length -gt $MaxImageBytes) { Write-Warning "screenshot '$src' skipped: over $($MaxImageBytes / 1MB) MB"; continue }
    $n++
    $base = ([IO.Path]::GetFileNameWithoutExtension($full).ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
    $file = '{0:00}-{1}{2}' -f $n, $base, $ext
    Copy-Item -LiteralPath $full -Destination (Join-Path $Out "shots/$file")
    $caption = [string](Get-Prop $s 'caption')
    $alt = [string](Get-Prop $s 'alt'); if (-not $alt) { $alt = if ($caption) { $caption } else { "$name screenshot" } }
    $shots.Add([pscustomobject]@{ File = "shots/$file"; Caption = $caption; Alt = $alt })
}

# ---- 5. Render ------------------------------------------------------------------------------------
$h = New-Object System.Text.StringBuilder
function W([string]$s) { [void]$h.AppendLine($s) }

$title = "$name $([char]0xB7) $tagline"
$desc = $summary
$ogImage = if ($shots.Count) { $siteUrl + $shots[0].File } else { $siteUrl + 'theme/logo.svg' }
$kindLabel = $kinds[$kind]
$status = Get-Prop $b 'status'
$stage = Get-Prop $status 'stage'
$stack = Get-List $b 'stack'

W '<!doctype html>'
W '<html lang="en">'
W '<head>'
W '<meta charset="utf-8">'
W '<meta name="viewport" content="width=device-width, initial-scale=1">'
W "<title>$(Enc $title)</title>"
W "<meta name=""description"" content=""$(Enc $desc)"">"
W "<link rel=""canonical"" href=""$siteUrl"">"
W "<meta property=""og:type"" content=""website"">"
W "<meta property=""og:title"" content=""$(Enc $title)"">"
W "<meta property=""og:description"" content=""$(Enc $desc)"">"
W "<meta property=""og:url"" content=""$siteUrl"">"
W "<meta property=""og:image"" content=""$(Enc $ogImage)"">"
W '<meta name="twitter:card" content="summary_large_image">'
W '<meta name="theme-color" content="#0a0b0f">'
W '<link rel="icon" href="theme/favicon.svg" type="image/svg+xml">'
W '<link rel="preload" href="theme/fonts/outfit-latin.woff2" as="font" type="font/woff2" crossorigin>'
W '<link rel="stylesheet" href="theme/skylight.css">'
W '</head>'
W "<body data-kind=""$kind"">"
W '<a class="skip" href="#main">Skip to content</a>'

# Top bar
W '<header class="bar"><div class="wrap">'
W "<a class=""brand"" href=""https://github.com/$Owner"" aria-label=""MindAttic on GitHub""><img src=""theme/logo.svg"" alt="""" width=""26"" height=""26"">MindAttic<span class=""sep"">/</span><span class=""repo"">$(Enc $name)</span></a>"
W '<nav aria-label="Page">'
W '<a class="sec" href="#features">Features</a>'
if ($shots.Count -gt 1) { W '<a class="sec" href="#gallery">Gallery</a>' }
W "<a class=""sec"" href=""$githubUrl"">GitHub</a>"
W "<a class=""cta"" href=""$(Enc $wikiUrl)"">Docs</a>"
W '</nav></div></header>'

W '<main id="main">'

# Hero
W '<section class="hero" style="border-top:0"><div class="wrap">'
W "<span class=""kind"">$(Enc $kindLabel)</span>"
W "<h1>$(Enc $name)<span class=""dot"">.</span></h1>"
W "<p class=""tagline"">$(Fmt $tagline)</p>"
W "<p class=""summary"">$(Fmt $summary)</p>"
W '<div class="ctas">'
W "<a class=""btn primary"" href=""$(Enc $wikiUrl)"">$icoBook Read the full docs</a>"
W "<a class=""btn ghost"" href=""$githubUrl"">$icoGit View on GitHub</a>"
W '</div>'
if ($stage -or $stack.Count) {
    W '<div class="meta">'
    if ($stage) { W "<span class=""chip status"">$(Enc $stage)</span>" }
    foreach ($t in $stack) { W "<span class=""chip"">$(Enc $t)</span>" }
    W '</div>'
}
if ($shots.Count) {
    $lead = $shots[0]
    W '<figure class="stage"><div class="frame"><div class="chrome"><i></i><i></i><i></i></div>'
    W "<img src=""$($lead.File)"" alt=""$(Enc $lead.Alt)"" loading=""eager"">"
    W '</div>'
    if ($lead.Caption) { W "<figcaption>$(Fmt $lead.Caption)</figcaption>" }
    W '</figure>'
}
W '</div></section>'

# What it is + who it's for
$pitch = Get-List $b 'pitch'
$audience = Get-List $b 'audience'
if ($pitch.Count -or $audience.Count) {
    W '<section id="about"><div class="wrap">'
    W '<div class="head"><p class="eyebrow">What it is</p>'
    $pt = [string](Get-Prop $b 'pitchTitle'); if (-not $pt) { $pt = "Meet $name" }
    W "<h2>$(Fmt $pt)</h2></div>"
    W '<div class="pitch"><div class="prose">'
    foreach ($p in $pitch) { W "<p>$(Fmt $p)</p>" }
    W '</div>'
    if ($audience.Count) {
        W '<div><p class="eyebrow">Who it''s for</p><ul class="audience">'
        foreach ($a in $audience) { W "<li><strong>$(Fmt $a.title)</strong>$(Fmt $a.text)</li>" }
        W '</ul></div>'
    }
    W '</div></div></section>'
}

# Features
W '<section id="features"><div class="wrap">'
W '<div class="head"><p class="eyebrow">Features</p>'
$ft = [string](Get-Prop $b 'featuresTitle'); if (-not $ft) { $ft = 'What you get' }
W "<h2>$(Fmt $ft)</h2></div>"
W '<div class="grid">'
$i = 0
foreach ($f in $features) {
    $i++
    W ('<article class="card"><span class="n">{0:00}</span><h3>{1}</h3><p>{2}</p></article>' -f $i, (Fmt $f.title), (Fmt $f.text))
}
W '</div></div></section>'

# How it works
$steps = Get-List $b 'steps'
if ($steps.Count) {
    W '<section id="how"><div class="wrap">'
    W '<div class="head"><p class="eyebrow">How it works</p>'
    $st = [string](Get-Prop $b 'stepsTitle'); if (-not $st) { $st = 'From zero to working' }
    W "<h2>$(Fmt $st)</h2></div>"
    W '<ol class="steps">'
    foreach ($s in $steps) { W "<li><h3>$(Fmt $s.title)</h3><p>$(Fmt $s.text)</p></li>" }
    W '</ol></div></section>'
}

# Quick start
$qs = Get-Prop $b 'quickstart'
if ($qs -and (Get-Prop $qs 'code')) {
    $code = [string](Get-Prop $qs 'code')
    $lang = [string](Get-Prop $qs 'lang'); if (-not $lang) { $lang = 'shell' }
    $shell = @('shell', 'bash', 'sh', 'powershell', 'pwsh', 'cmd', 'console') -contains $lang.ToLower()
    $lines = foreach ($ln in ($code -split "`r?`n")) {
        if ($ln -match '^\s*(#|//|rem\s|::)') { "<span class=""c"">$(Enc $ln)</span>" }
        elseif ($shell -and $ln.Trim()) { "<span class=""p"">&gt; </span>$(Enc $ln)" }
        else { Enc $ln }
    }
    W '<section id="start"><div class="wrap"><div class="split">'
    W '<div><p class="eyebrow">Quick start</p>'
    $qt = [string](Get-Prop $qs 'title'); if (-not $qt) { $qt = 'Up and running in a minute' }
    W "<h2>$(Fmt $qt)</h2>"
    $qx = [string](Get-Prop $qs 'text'); if ($qx) { W "<p class=""lede"">$(Fmt $qx)</p>" }
    W "<p class=""lede"">The full setup guide lives in the <a href=""$(Enc $wikiUrl)"">documentation</a>.</p>"
    W '</div>'
    W "<div class=""term""><div class=""top""><i></i><i></i><i></i><span>$(Enc $lang)</span><button class=""copy"" type=""button"" data-code=""$(Enc $code)"">Copy</button></div>"
    W "<pre><code>$($lines -join "`n")</code></pre></div>"
    W '</div></div></section>'
}

# Gallery (every screenshot after the lead one)
if ($shots.Count -gt 1) {
    $rest = @($shots | Select-Object -Skip 1)
    W '<section id="gallery"><div class="wrap">'
    W '<div class="head"><p class="eyebrow">Gallery</p>'
    $gt = [string](Get-Prop $b 'galleryTitle'); if (-not $gt) { $gt = 'See it in action' }
    W "<h2>$(Fmt $gt)</h2></div>"
    $cls = if ($rest.Count -eq 1) { 'gallery one' } else { 'gallery' }
    W "<div class=""$cls"">"
    foreach ($s in $rest) {
        W "<figure class=""shot""><a href=""$($s.File)""><img src=""$($s.File)"" alt=""$(Enc $s.Alt)"" loading=""lazy""></a>"
        if ($s.Caption) { W "<figcaption>$(Fmt $s.Caption)</figcaption>" }
        W '</figure>'
    }
    W '</div></div></section>'
}

# Ecosystem
$eco = Get-Prop $b 'ecosystem'
if ($eco) {
    W '<section id="ecosystem"><div class="wrap"><div class="eco">'
    W '<div><p class="eyebrow">Part of MindAttic</p>'
    $et = [string](Get-Prop $eco 'title'); if (-not $et) { $et = 'One piece of a bigger workshop' }
    W "<h2>$(Fmt $et)</h2>"
    foreach ($p in (Get-List $eco 'text')) { W "<p class=""lede"">$(Fmt $p)</p>" }
    W '</div>'
    W "<div class=""orbit""><div class=""self""><img src=""theme/logo.svg"" alt="""">$(Enc $name)</div>"
    foreach ($r in (Get-List $eco 'related')) {
        $rn = [string](Get-Prop $r 'name'); if (-not $rn) { continue }
        $ru = [string](Get-Prop $r 'url'); if (-not $ru) { $ru = "https://$($Owner.ToLower()).github.io/$rn/" }
        $rt = [string](Get-Prop $r 'text')
        $small = if ($rt) { "<small>$(Enc $rt)</small>" } else { '' }
        W "<a href=""$(Enc $ru)""><b>$(Enc $rn)</b>$small</a>"
    }
    W '</div></div></div></section>'
}

# Status
if ($status) {
    W '<section id="status"><div class="wrap">'
    W '<div class="head"><p class="eyebrow">Status</p><h2>Where it stands</h2></div>'
    W '<div class="status-card">'
    $sb = if ($stage) { $stage } else { 'In progress' }
    W "<span class=""stage-badge"">$(Enc $sb)</span><div>"
    $stx = [string](Get-Prop $status 'headline'); if ($stx) { W "<h3>$(Fmt $stx)</h3>" }
    foreach ($p in (Get-List $status 'text')) { W "<p>$(Fmt $p)</p>" }
    $ms = [string](Get-Prop $status 'milestone'); if ($ms) { W "<p class=""ms"">Current milestone: $(Fmt $ms)</p>" }
    W '</div></div></div></section>'
}

# Finale
W '<section class="finale"><div class="wrap">'
W '<p class="eyebrow">Next step</p>'
$fin = [string](Get-Prop $b 'callToAction'); if (-not $fin) { $fin = "Dig into $name" }
W "<h2>$(Fmt $fin)</h2>"
W "<p class=""lede"">Guides, reference and design notes are in the searchable MindAttic documentation. The source, issues and history are on GitHub.</p>"
W '<div class="ctas">'
W "<a class=""btn primary"" href=""$(Enc $wikiUrl)"">$icoBook Read the full docs</a>"
W "<a class=""btn ghost"" href=""$githubUrl"">$icoGit View on GitHub</a>"
W '</div>'
$links = Get-List $b 'links'
if ($links.Count) {
    W '<div class="extra">'
    foreach ($l in $links) { W "<a href=""$(Enc $l.url)"">$(Enc $l.label) &#8599;</a>" }
    W '</div>'
}
W '</div></section>'
W '</main>'

# Footer
$license = [string](Get-Prop $b 'license')
W '<footer><div class="wrap">'
W "<div>&copy; MindAttic &middot; <a href=""https://github.com/$Owner"">github.com/$Owner</a></div>"
W '<div class="fine">'
if ($license) { W "<span>$(Enc $license)</span>" }
W "<a href=""$WikiHome"">All documentation</a>"
W "<a href=""$githubUrl"">Source</a>"
W '<span>No cookies. No tracking.</span>'
W '</div></div></footer>'

W '<script>document.querySelectorAll(".copy").forEach(function(b){b.addEventListener("click",function(){navigator.clipboard.writeText(b.dataset.code).then(function(){b.textContent="Copied";setTimeout(function(){b.textContent="Copy"},1600)})})});</script>'
W '</body>'
W '</html>'

$utf8 = New-Object Text.UTF8Encoding $false
[IO.File]::WriteAllText((Join-Path $Out 'index.html'), $h.ToString(), $utf8)
$notFound = "<!doctype html><html lang=""en""><head><meta charset=""utf-8""><meta name=""viewport"" content=""width=device-width, initial-scale=1""><title>$(Enc $name) &middot; not found</title><meta http-equiv=""refresh"" content=""0; url=$siteUrl""><link rel=""stylesheet"" href=""/$Repo/theme/skylight.css""></head><body data-kind=""$kind""><main class=""wrap"" style=""padding:120px 16px;text-align:center""><h1>Not here.</h1><p><a href=""$siteUrl"">Back to $(Enc $name)</a> or <a href=""$(Enc $wikiUrl)"">read the docs</a>.</p></main></body></html>"
[IO.File]::WriteAllText((Join-Path $Out '404.html'), $notFound, $utf8)
[IO.File]::WriteAllText((Join-Path $Out 'robots.txt'), "User-agent: *`nAllow: /`n", $utf8)
[IO.File]::WriteAllText((Join-Path $Out '.nojekyll'), '', $utf8)

Write-Host "[brochure] $Repo -> $Out ($($features.Count) features, $($shots.Count) screenshots)"
if ($Open) { Start-Process (Join-Path $Out 'index.html') }
