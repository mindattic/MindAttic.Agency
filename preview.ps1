#Requires -Version 5.1
<#
.SYNOPSIS
    Puts what an agent is working on into a preview set and shows it to the owner (MAT-T191, /preview v0).

.DESCRIPTION
    A preview set is one folder of numbered media plus preview.json (schema mindattic.preview/1):
      <Temp folder>\MindAttic\Media\Preview\{Repo}\{yyyy-MM-ddTHH.mm.ss}_{Ticket}_{slug}\NNN_{tag}.{ext}
    (%USERPROFILE%\Pictures\MindAttic\Preview when the Temp folder is missing). NNN is 1 + the highest prefix already there.

      -Url        headless Edge screenshots at each -Viewport (default 1440x900 desktop and 390x844 phone; a
                  width under 768 is emulated as a phone at 3x). Driven over the DevTools protocol, because
                  msedge --screenshot clamps the window to ~500 px and so cannot shoot a real phone width.
                  -FakeMedia adds Chromium's fake camera/microphone and auto-grants them.
      -Window     capture shot --window "title"   -Process name   -Monitor N   -Self (this CLI's host window)
      -File       copies existing images, video or audio in as NNN_{name}.{ext}
      -Set        adds to an existing set instead of making a new one

    Then it shows the set: MindAttic.Media.Viewer when deployed, else the first image in its default app
    (Microsoft Photos; arrow keys walk the folder), else the first file. -NoShow skips that.
    It always prints the set path and a PowerShell block that reopens it.
#>
param(
    [string]$Title,
    [string]$Ticket,
    [string]$Repo,
    [string]$Set,
    [string[]]$Url,
    [string[]]$Viewport = @('1440x900', '390x844'),
    [switch]$FakeMedia,
    [int]$WaitMs = 5000,
    [string[]]$Window,
    [string[]]$Process,
    [string[]]$Monitor,
    [switch]$Self,
    [string[]]$File,
    [switch]$NoShow
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'shared\paths.ps1')
$Viewer = [IO.Path]::Combine((Get-MindAtticApps), 'MindAttic.Media.Viewer\MindAttic.Media.Viewer.exe')

# A caller outside PowerShell's own parser (cmd.exe, another process invoking powershell.exe -File)
# can't split "-Url a,b" into an array, so every list param also accepts one comma-joined string.
# A value that is one thing with a comma in it stays whole (MAT-T604): -Split names where a comma may divide two
# values, and -Whole says when a value is already one (an existing file, an open window's title).
function Expand-PreviewArgs([string[]]$Values, [string]$Split = ',', [scriptblock]$Whole = { $false }) {
    @($Values | Where-Object { $_ } | ForEach-Object { if (& $Whole $_) { $_ } else { $_ -split $Split } } |
        ForEach-Object { $_.Trim() } | Where-Object { $_ })
}
$openTitles = $null
$Url = Expand-PreviewArgs $Url ',(?=\s*[A-Za-z][A-Za-z0-9+.-]*://)'
$Viewport = Expand-PreviewArgs $Viewport
$Window = Expand-PreviewArgs $Window ',' {
    param($v)
    if ($v -notmatch ',') { return $false }
    if ($null -eq $script:openTitles) { $script:openTitles = @(Get-Process | Where-Object { $_.MainWindowTitle } | ForEach-Object MainWindowTitle) }
    @($script:openTitles | Where-Object { $_.IndexOf($v, [StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count -gt 0
}
$Process = Expand-PreviewArgs $Process
$Monitor = @(Expand-PreviewArgs $Monitor | ForEach-Object { [int]$_ })
$File = Expand-PreviewArgs $File ',' { param($v) $v -match ',' -and (Test-Path -LiteralPath $v) }

function ConvertTo-PreviewSlug([string]$Text, [int]$Max = 40) {
    $slug = ($Text.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if ($slug.Length -gt $Max) { $slug = $slug.Substring(0, $Max).Trim('-') }
    $slug
}

$Items = New-Object System.Collections.ArrayList
$Created = (Get-Date).ToString('o')
if ($Set) {
    if (-not (Test-Path -LiteralPath $Set)) { throw "No such set: $Set" }
    $manifestPath = Join-Path $Set 'preview.json'
    if (Test-Path -LiteralPath $manifestPath) {
        $old = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($i in @($old.items)) { [void]$Items.Add($i) }
        if (-not $Title) { $Title = $old.title }
        if (-not $Ticket) { $Ticket = $old.ticket }
        if (-not $Repo) { $Repo = $old.repo }
        if ($old.created) { $Created = $old.created }
    }
} else {
    if (-not $Title) { throw '-Title is required for a new set' }
    if (-not $Repo) {
        $here = (Get-Location).Path
        $ws = [regex]::Escape((Get-MindAtticWorkspace).TrimEnd('\') + '\')
        $Repo = if ($here -match "^$ws([^\\]+)") { $Matches[1] } else { Split-Path $here -Leaf }
    }
    $tmp = Get-MindAtticTemp
    $root = if (Test-Path -LiteralPath $tmp) { Join-Path $tmp 'MindAttic\Media\Preview' } else { Join-Path $env:USERPROFILE 'Pictures\MindAttic\Preview' }
    $name = (@((Get-Date -Format 'yyyy-MM-ddTHH.mm.ss'), $Ticket, (ConvertTo-PreviewSlug $Title)) | Where-Object { $_ }) -join '_'
    $Set = Join-Path $root "$Repo\$name"
    New-Item -ItemType Directory -Force -Path $Set | Out-Null
}
$Set = (Resolve-Path -LiteralPath $Set).Path

function Get-PreviewNext {
    $max = Get-ChildItem -LiteralPath $Set -File | ForEach-Object { if ($_.Name -match '^(\d{3})_') { [int]$Matches[1] } } |
        Measure-Object -Maximum
    '{0:D3}' -f ([int]$max.Maximum + 1)
}
function Get-PreviewKind([string]$Name) {
    switch -Regex ([IO.Path]::GetExtension($Name).ToLowerInvariant()) {
        '^\.(png|jpe?g|gif|bmp|webp|avif|heic|tiff?|svg|ico)$' { 'image'; break }
        '^\.(mp4|mkv|webm|avi|mov|wmv|m4v|ts|ogv)$'            { 'video'; break }
        '^\.(wav|mp3|flac|ogg|opus|aac|m4a|wma|aiff?|mid)$'     { 'audio'; break }
        default                                                 { 'other' }
    }
}
function Add-PreviewItem([string]$Name, [string]$Caption, [hashtable]$Source) {
    [void]$Items.Add([ordered]@{ file = $Name; kind = (Get-PreviewKind $Name); caption = $Caption
        at = (Get-Date).ToString('o'); source = $Source })
    Write-Output "  added $Name"
}
function Find-PreviewEdge {
    $appPath = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe' -ErrorAction SilentlyContinue).'(default)'
    @($appPath, "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
      "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe", "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe") |
        Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
}

# One headless Edge per URL, every viewport shot in it over the DevTools protocol. One shared profile (a fresh
# one per run stalls on first-run setup), serialised across agents by a named mutex.
function Add-PreviewWeb([string]$PageUrl, [string]$UrlTag) {
    $edge = Find-PreviewEdge
    if (-not $edge) { throw 'msedge.exe not found' }
    $edgeProfile = Join-Path $env:LOCALAPPDATA 'MindAttic\Preview\EdgeProfile'
    New-Item -ItemType Directory -Force -Path $edgeProfile | Out-Null
    $portFile = Join-Path $edgeProfile 'DevToolsActivePort'
    $edgeArgs = @('--headless=new', '--hide-scrollbars', '--no-first-run', '--remote-debugging-port=0',
        "--user-data-dir=`"$edgeProfile`"")
    if ($FakeMedia) { $edgeArgs += '--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream' }
    $lock = New-Object Threading.Mutex($false, 'Global\MindAttic.Preview.Edge')
    $acquired = $false
    try { $acquired = $lock.WaitOne(300000) } catch [Threading.AbandonedMutexException] { $acquired = $true }
    if (-not $acquired) { throw 'Timed out waiting for the shared Edge profile lock (Global\MindAttic.Preview.Edge)' }
    $ws = New-Object Net.WebSockets.ClientWebSocket
    $cdpTimeoutMs = 30000
    function New-PreviewCdpToken { (New-Object Threading.CancellationTokenSource -ArgumentList $cdpTimeoutMs).Token }
    $script:cdpId = 0
    function Invoke-PreviewCdp([string]$Method, [hashtable]$Params = @{}, [switch]$NoReply) {
        $script:cdpId++
        $json = @{ id = $script:cdpId; method = $Method; params = $Params } | ConvertTo-Json -Compress -Depth 5
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $ws.SendAsync((New-Object ArraySegment[byte] -ArgumentList (, $bytes)), 'Text', $true, (New-PreviewCdpToken)).Wait()
        if ($NoReply) { return }
        $buffer = New-Object byte[] 65536
        while ($true) {
            $ms = New-Object IO.MemoryStream
            do {
                $r = $ws.ReceiveAsync((New-Object ArraySegment[byte] -ArgumentList (, $buffer)), (New-PreviewCdpToken)).Result
                $ms.Write($buffer, 0, $r.Count)
            } until ($r.EndOfMessage)
            $text = [Text.Encoding]::UTF8.GetString($ms.ToArray())
            if ($text -match "^\{`"id`":$script:cdpId[,}]") { return $text }
        }
    }
    $p = $null
    $shots = @()
    try {
        Remove-Item -LiteralPath $portFile -ErrorAction SilentlyContinue
        # Something (scanner, indexer) can hold the profile lock for a moment after the last Edge exits.
        for ($attempt = 1; $attempt -le 10 -and -not (Test-Path -LiteralPath $portFile); $attempt++) {
            $p = Start-Process -FilePath $edge -ArgumentList ($edgeArgs + 'about:blank') -PassThru -WindowStyle Hidden `
                -RedirectStandardError "$edgeProfile.log"
            $started = $p.StartTime
            $deadline = (Get-Date).AddSeconds(60)
            while (-not (Test-Path -LiteralPath $portFile) -and -not $p.HasExited -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 200
            }
            if (-not (Test-Path -LiteralPath $portFile)) {
                if (-not $p.HasExited) { & { $ErrorActionPreference = 'Continue'; & taskkill.exe /PID $p.Id /T /F *> $null } }
                Start-Sleep -Seconds 2
            }
        }
        $port = Get-Content -LiteralPath $portFile -TotalCount 1
        $targets = Invoke-RestMethod "http://127.0.0.1:$port/json/list"
        $page = $targets | Where-Object { $_.type -eq 'page' } | Select-Object -First 1
        $ws.ConnectAsync([Uri]$page.webSocketDebuggerUrl, (New-PreviewCdpToken)).Wait()
        [void](Invoke-PreviewCdp 'Emulation.setFocusEmulationEnabled' @{ enabled = $true })
        foreach ($vp in $Viewport) {
            if ($vp -notmatch '^(\d+)x(\d+)$') { throw "Viewport must be WIDTHxHEIGHT: $vp" }
            $w = [int]$Matches[1]; $h = [int]$Matches[2]
            $mobile = $w -lt 768
            [void](Invoke-PreviewCdp 'Emulation.setDeviceMetricsOverride' @{ width = $w; height = $h
                deviceScaleFactor = $(if ($mobile) { 3 } else { 1 }); mobile = $mobile })
            [void](Invoke-PreviewCdp 'Emulation.setTouchEmulationEnabled' @{ enabled = $mobile; maxTouchPoints = 5 })
            $nav = Invoke-PreviewCdp 'Page.navigate' @{ url = $PageUrl }
            if ($nav -match '"errorText":"([^"]+)"') { throw "Page.navigate failed for ${PageUrl}: $($Matches[1])" }
            # A URL it can't parse (no scheme, say) comes back as a protocol error with no errorText.
            if ($nav -match '^\{"id":\d+,"error"') { throw "Page.navigate failed for ${PageUrl}: $nav" }
            Start-Sleep -Milliseconds $WaitMs
            $shot = Invoke-PreviewCdp 'Page.captureScreenshot' @{ format = 'png'; optimizeForSpeed = $true
                captureBeyondViewport = $false; fromSurface = $true }
            if ($shot -notmatch '"data":"([^"]+)"') { throw "Page.captureScreenshot failed: $($shot.Substring(0, [Math]::Min(300, $shot.Length)))" }
            $kind = if ($mobile) { 'phone' } else { 'desktop' }
            $tag = (@($UrlTag, $kind) | Where-Object { $_ }) -join '-'
            $name = "$(Get-PreviewNext)_$tag.png"
            [IO.File]::WriteAllBytes((Join-Path $Set $name), [Convert]::FromBase64String($Matches[1]))
            $shots += , @($name, "$kind ${w}x$h", @{ type = 'web'; url = $PageUrl; viewport = "${w}x$h"; mobile = $mobile })
        }
    } finally {
        if ($ws.State -eq 'Open') { try { Invoke-PreviewCdp 'Browser.close' -NoReply } catch { } }
        $ws.Dispose()
        if ($p) {
            if (-not $p.WaitForExit(3000)) { & { $ErrorActionPreference = 'Continue'; & taskkill.exe /PID $p.Id /T /F *> $null } }
            $deadline = (Get-Date).AddSeconds(20)
            while ((Get-Date) -lt $deadline -and
                   (Get-Process msedge -ErrorAction SilentlyContinue | Where-Object { $_.StartTime -ge $started })) {
                Start-Sleep -Milliseconds 500
            }
        }
        if ($acquired) { $lock.ReleaseMutex() }
        $lock.Dispose()
        foreach ($s in $shots) { Add-PreviewItem $s[0] $s[1] $s[2] }
    }
}

function Find-PreviewCapture {
    $onPath = (Get-Command capture -ErrorAction SilentlyContinue).Source
    @($onPath, (Join-Path (Get-MindAtticRelease) 'MindAttic.Media.Capture\Run\capture.exe'), (Join-Path (Get-MindAtticRelease) 'MindAttic.Media.Capture\capture.exe'), "$env:LOCALAPPDATA\MindAttic\Capture\bin\capture.exe") |
        Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
}
function Add-PreviewShot([string[]]$Target, [string]$Tag) {
    $capture = Find-PreviewCapture
    if (-not $capture) { throw "capture.exe not found: run $(Join-Path (Get-MindAtticWorkspace) 'MindAttic.Media.Capture\run.ps1') -Redeploy once" }
    $raw = Join-Path $Set '.raw'
    $log = & { $ErrorActionPreference = 'Continue'; & $capture shot @Target --format png --out $raw 2>&1 } |
        ForEach-Object { "$_" } | Out-String
    $png = Get-ChildItem -LiteralPath $raw -Recurse -Filter *.png -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime | Select-Object -Last 1
    if (-not $png) {
        Remove-Item -LiteralPath $raw -Recurse -Force -ErrorAction SilentlyContinue
        throw "capture shot $($Target -join ' ') saved nothing: $($log.Trim())"
    }
    $name = "$(Get-PreviewNext)_$Tag.png"
    Move-Item -LiteralPath $png.FullName -Destination (Join-Path $Set $name)
    Remove-Item -LiteralPath $raw -Recurse -Force
    $type = if ($Target[0] -eq '--monitor') { 'screen' } else { 'window' }
    Add-PreviewItem $name ($Target -join ' ') @{ type = $type; target = ($Target -join ' ') }
}
function Add-PreviewFile([string]$Path) {
    $src = Get-Item -LiteralPath $Path
    $name = "$(Get-PreviewNext)_$(ConvertTo-PreviewSlug $src.BaseName)$($src.Extension.ToLowerInvariant())"
    Copy-Item -LiteralPath $src.FullName -Destination (Join-Path $Set $name)
    Add-PreviewItem $name $src.Name @{ type = 'file'; path = $src.FullName }
}

$failures = @()
function Invoke-PreviewStep([string]$What, [scriptblock]$Step) {
    try { & $Step } catch { $script:failures += "${What}: $($_.Exception.Message)"; Write-Warning "${What}: $($_.Exception.Message)" }
}

Write-Output "Preview set: $Set"
foreach ($u in $Url) {
    $urlTag = if (@($Url).Count -gt 1) { ConvertTo-PreviewSlug (([Uri]$u).Host + ([Uri]$u).AbsolutePath) 30 } else { '' }
    Invoke-PreviewStep $u { Add-PreviewWeb $u $urlTag }
}
foreach ($t in $Window) { Invoke-PreviewStep "window '$t'" { Add-PreviewShot @('--window', $t) (ConvertTo-PreviewSlug $t 30) } }
foreach ($t in $Process) { Invoke-PreviewStep "process $t" { Add-PreviewShot @('--process', $t) (ConvertTo-PreviewSlug $t 30) } }
foreach ($m in $Monitor) { Invoke-PreviewStep "monitor $m" { Add-PreviewShot @('--monitor', "$m") "screen$m" } }
if ($Self) { Invoke-PreviewStep 'self' { Add-PreviewShot @('--self') 'self' } }
foreach ($f in $File) { Invoke-PreviewStep $f { Add-PreviewFile $f } }

$manifest = [ordered]@{ schema = 'mindattic.preview/1'; id = (Split-Path $Set -Leaf); title = $Title; repo = $Repo
    ticket = $Ticket; created = $Created; updated = (Get-Date).ToString('o'); status = 'done'; items = @($Items) }
[IO.File]::WriteAllText((Join-Path $Set 'preview.json'), ($manifest | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))

$first = @($Items | Where-Object { $_.kind -eq 'image' }) + @($Items) | Select-Object -First 1
$shown = 'not shown (-NoShow)'
if (-not $NoShow) {
    try {
        if (Test-Path -LiteralPath $Viewer) { Start-Process -FilePath $Viewer -ArgumentList "`"$Set`""; $shown = 'shown in MindAttic.Media.Viewer' }
        elseif ($first) { Start-Process -FilePath (Join-Path $Set $first.file); $shown = "opened $($first.file) in its default app" }
        else { $shown = 'nothing to show' }
    } catch { $shown = "could not show it ($($_.Exception.Message)); no desktop?" }
}

Write-Output ''
Write-Output "Set:   $Set"
Write-Output "Items: $(@($Items).Count) ($(@($Items | ForEach-Object { $_.file }) -join ', '))"
Write-Output "Shown: $shown"
if ($failures) { Write-Output "Failed: $($failures -join '; ')" }
Write-Output ''
Write-Output 'Reopen it (PowerShell):'
Write-Output "`$set = '$Set'"
$fallback = if ($first) { "Start-Process (Join-Path `$set '$($first.file)')" } else { "explorer.exe `$set" }
Write-Output "if (Test-Path '$Viewer') { Start-Process '$Viewer' `"```"`$set```"`" } else { $fallback }"
if ($failures -and -not @($Items).Count) { exit 1 }
