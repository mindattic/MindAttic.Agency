#Requires -Version 5.1
<#
.SYNOPSIS
    /release: builds a repo's Release version and deploys it to <Temp folder>\Apps\<repo> (R:\Apps\<repo> on this rig).

.DESCRIPTION
    The one local deploy (MAT-T550). Each app has one deployed copy, its Release build, flat in <AppsRoot>\<repo>;
    Debug is never deployed (run.ps1 -RunDebug runs it from the repo or the editor). /publish is only for putting
    things online (websites, mods).
      /release            -> release-app.ps1                 (this repo)
      /release all        -> release-app.ps1 -All            (every deployable repo in docs/workspace-repos.json)
      /release dry run    -> release-app.ps1 -DryRun

    A repo whose run.ps1 uses the shared run menu (it declares -Redeploy) is deployed by its own
    `run.ps1 -Redeploy`, so the overrides in its run.ps1 apply. Anything else goes through deploy-lib.ps1's
    Publish-AppConfig with Get-Plan's build and .agent\run.json's overrides: the build lands in <target>.staging,
    then Install-DeployFolder swaps it in, keeping the state the app keeps in its folder (see deploy-lib.ps1).
    <target>\.publish.json records the repo, commit and time.

    -Android (Unity repos only) builds the Android APK instead of the Windows player, with play.json, play.ps1 and
    play.bat beside it (Android.Emulator.Suite's device menu).
    Mod repos (nexus.json / thunderstore.toml) are skipped; they go online with /publish. -All also skips repos whose
    workspace-repos.json Kind is library, site or hardware, and archived repos.

.EXAMPLE
    powershell -File release-app.ps1 -Repo Unstuck
    powershell -File release-app.ps1 -All -DryRun
#>
param(
    [string]$Repo,
    [switch]$All,
    [switch]$DryRun,
    [switch]$Android,
    [string]$Root = '',
    [string]$AppsRoot
)
if (-not $Root) { . (Join-Path $PSScriptRoot 'paths.ps1'); $Root = Get-MindAtticWorkspace }
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'deploy-lib.ps1')
$appsRootGiven = [bool]$AppsRoot
if (-not $AppsRoot) { $AppsRoot = $DeployLibAppsRoot }

# -All never releases these: workspace-repos.json kinds with nothing to run, and archived repos (the other SpaceGod
# race repos were deleted, MAT-T548).
$skipKinds = 'library', 'site', 'hardware'
$archived = 'Unreal.SpaceGod'

function Get-RepoRoot([string]$name) {
    if (-not $name) { $top = & { $ErrorActionPreference = 'Continue'; git rev-parse --show-toplevel 2>$null }; if (-not $top) { throw 'Not in a git repo; pass -Repo.' }; return (Resolve-Path $top).Path }
    # A bare name is a workspace repo, even where the current folder has a project folder of the same name.
    $looksLikePath = [IO.Path]::IsPathRooted($name) -or $name -match '[\\/]'
    $p = Join-Path $Root $name
    if (-not $looksLikePath -and (Test-Path $p)) { return $p }
    if (Test-Path $name) { return (Resolve-Path $name).Path }
    throw "No repo '$name' under $Root"
}

function Invoke-UnityApk([string]$repoName, [string]$project, [string]$stage) {
    # Publish-Unity builds the Release APK; this adds the play.json / play.bat device menu.
    $r = @(Publish-Unity -Project $project -RepoName $repoName -Config Release -Out $stage -Target Android -AppsRoot $AppsRoot) | Select-Object -Last 1
    $apk = $r.Path
    $info = Get-Content "$apk.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    Remove-Item "$apk.json"
    $id = ($repoName.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-') + '-release'
    $play = [ordered]@{
        id = $id; name = "$($info.name) (Release)"; package = $info.package; apk = (Split-Path -Leaf $apk)
        buildCommand = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Repo $repoName -Android"
        minSdk = $info.minSdk; orientation = $info.orientation; version = $info.version
    }
    $play | ConvertTo-Json | Set-Content (Join-Path $stage 'play.json') -Encoding UTF8
    # Android.Emulator.Suite's run.ps1 Redeploy writes its play\ folder into its deploy folder (AES-T12, MAT-T310).
    $suitePlay = Join-Path (Get-DeployTarget -RepoName 'Android.Emulator.Suite' -AppsRoot $AppsRoot) 'play'
    if (-not (Test-Path (Join-Path $suitePlay 'play.ps1'))) { $suitePlay = Join-Path $Root 'Android.Emulator.Suite\tools' }
    if (-not (Test-Path (Join-Path $suitePlay 'play.ps1'))) { Write-Host "Android.Emulator.Suite's play.ps1 wasn't found; the APK is there without a launcher." -ForegroundColor Yellow }
    else { Copy-Item (Join-Path $suitePlay 'play.ps1'), (Join-Path $suitePlay 'play.bat') $stage -Force }
}

function Test-RunMenu([string]$repo) {
    $p = Join-Path $repo 'run.ps1'
    if (-not (Test-Path -LiteralPath $p)) { return $false }
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$null, [ref]$null)
    return [bool]($ast.ParamBlock -and ($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Redeploy' }))
}

function Get-ReleaseErrorLines([string]$Log, [string]$Thrown) {
    # The lines that say why a build failed (MAT-T716): compiler and tool errors (error CS1705, NU1101, MSB3027...),
    # fatal: lines, "... failed (n)" lines, and the message of each PowerShell throw (the lines before its "At file:n
    # char:n"). With none of those, the log's last lines.
    $lines = if ($Log -and (Test-Path -LiteralPath $Log)) {
        @(Get-Content -LiteralPath $Log | Where-Object { $_ -notmatch '^\*{10,}$|^(Transcript started|Windows PowerShell transcript|Start time|End time|Username|RunAs User|Configuration Name|Machine|Host Application|Process ID|PSVersion|PSEdition|PSCompatibleVersions|BuildVersion|CLRVersion|WSManStackVersion|PSRemotingProtocolVersion|SerializationVersion)\b' })
    } else { @() }
    $found = New-Object System.Collections.Generic.List[string]
    $add = { param($s) $s = $s.TrimEnd(); if ($s.Length -gt 600) { $s = $s.Substring(0, 600) + ' ...' }; if ($s.Trim() -and -not $found.Contains($s)) { $found.Add($s) } }
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l -match '^\s*\+ ' -or $l -match '^\s+\+?\s*(CategoryInfo|FullyQualifiedErrorId)\s*:') { continue }
        if ($l -match '^At .+:\d+ char:\d+\s*$') {
            $msg = @(); $j = $i - 1
            while ($j -ge 0 -and $msg.Count -lt 3 -and $lines[$j] -match '^\S' -and $lines[$j] -notmatch '^(==|At )' -and
                -not ($msg -and $lines[$j] -match '\b(error|fatal)\b')) { $msg = @($lines[$j]) + $msg; $j-- }
            if ($msg) {
                # A wrapped throw message replaces the first line of it already kept.
                $m = ($msg -join ' ') -replace '\s+', ' '
                $first = $found | Where-Object { $m.StartsWith(($_ -replace '\s+', ' ')) } | Select-Object -First 1
                if ($first) { $found[$found.IndexOf($first)] = $m }
                elseif (-not ($found | Where-Object { $m.Contains(($_ -replace '\s+', ' ')) })) { & $add $m }
            }
            continue
        }
        if ($l -match '\bwarning\s+[A-Z]+\d+' -and $l -notmatch '\berror\s+[A-Z]*\d+|\bFAILED\b') { continue }
        if ($l -match '\b(error|fatal)\s*[A-Z]{0,8}\d*\s*:' -or $l -match '^\s*fatal:' -or $l -match '\bFAILED\b' -or
            $l -match '\bfailed\b.*(\(-?\d+\)|:)' -or $l -match '^\s*(Unhandled exception|[\w.]+Exception:)') { & $add $l }
    }
    if ($Thrown) { & $add $Thrown }
    if (-not ($found | Where-Object { $_ -notmatch 'failed \(-?\d+\)\s*$' })) {
        # Nothing names a cause beyond an exit code: the log's last lines say what it was doing.
        & $add '(no error text in the log; its last lines:)'
        $tail = @($lines | Where-Object { $_.Trim() -and $_ -notmatch '^\s*\+ |^\s+(CategoryInfo|FullyQualifiedErrorId)|^At .+ char:\d+' } | Select-Object -Last 12)
        foreach ($t in $tail) { $found.Add('| ' + $t.TrimEnd()) }
    }
    if ($found.Count -gt 40) { return @($found | Select-Object -First 40) + "... ($($found.Count - 40) more in the log)" }
    return @($found)
}

function Format-ReleaseReport($run) {
    # One plain-text report of the whole run, written to be pasted into an LLM to work out what went wrong (MAT-T716).
    $apps = @($run.Apps)
    $count = { param($r) @($apps | Where-Object { $_.Result -like $r }).Count }
    $span = { param($s) if ($null -eq $s) { '' } elseif ($s -ge 60) { '{0}m {1}s' -f [int][math]::Floor($s / 60), [int]($s % 60) } else { '{0}s' -f [int]$s } }
    $end = if ($run.Finished) { "finished $($run.Finished)" } else { "still running (now on $($run.Current))" }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("MindAttic /release run on $($env:COMPUTERNAME): started $($run.Started), $end.")
    [void]$sb.AppendLine("Command: release-app.ps1 $($run.Command)")
    [void]$sb.AppendLine("Each app is built in Release and installed to its deploy folder; a repo whose run.ps1 has -Redeploy is deployed by 'run.ps1 -Redeploy', the rest by deploy-lib.ps1's Publish-AppConfig (D:\Projects\MindAttic\MindAttic.Agency\shared).")
    [void]$sb.AppendLine("Totals: $(& $count 'released*') released, $(& $count 'would*') would release, $(& $count 'FAILED') FAILED, $(& $count 'skipped') skipped, $(& $count 'pending') not reached, of $($apps.Count).")
    [void]$sb.AppendLine("Per-app build logs: $($run.Dir)")
    $failed = @($apps | Where-Object { $_.Result -eq 'FAILED' })
    if ($failed) {
        [void]$sb.AppendLine(); [void]$sb.AppendLine("FAILED ($($failed.Count)) - the error lines from each app's build log:")
        foreach ($a in $failed) {
            [void]$sb.AppendLine(); [void]$sb.AppendLine("=== $($a.Repo): FAILED after $(& $span $a.Seconds) ($($a.How))")
            [void]$sb.AppendLine("Repo: $($a.Path)"); [void]$sb.AppendLine("Log: $($a.Log)")
            foreach ($e in @($a.Errors)) { [void]$sb.AppendLine("  $e") }
        }
    }
    foreach ($group in @(@('released*', 'RELEASED'), @('would*', 'WOULD RELEASE (dry run)'), @('running', 'RUNNING'), @('skipped', 'SKIPPED'), @('pending', 'NOT REACHED'))) {
        $set = @($apps | Where-Object { $_.Result -like $group[0] })
        if (-not $set) { continue }
        [void]$sb.AppendLine(); [void]$sb.AppendLine("$($group[1]) ($($set.Count)):")
        foreach ($a in $set) { [void]$sb.AppendLine(("  {0}  {1}  {2}" -f $a.Repo, (& $span $a.Seconds), $a.Detail).TrimEnd()) }
    }
    return $sb.ToString()
}

function Save-ReleaseRun($run) {
    # run.json for the run's tray icon and report.txt beside the logs, rewritten after every app (MAT-T716).
    try {
        $json = Join-Path $run.Dir 'run.json'
        [pscustomobject]$run | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$json.tmp" -Encoding UTF8
        Move-Item -LiteralPath "$json.tmp" -Destination $json -Force
        Format-ReleaseReport $run | Set-Content -LiteralPath (Join-Path $run.Dir 'report.txt') -Encoding UTF8
    } catch { Write-Host "  (couldn't save the run report: $($_.Exception.Message))" -ForegroundColor DarkGray }
}

function Start-ReleaseRunIcon([string]$dir) {
    # The run's one tray icon (MAT-T716): every app's result and failure, and Copy report. It only reads run.json.
    if ($env:MINDATTIC_NO_DEPLOY_ICON) { return }
    try {
        $exe = Join-Path (Get-DeployTarget -RepoName 'MindAttic.DeploymentIcon' -AppsRoot $AppsRoot) 'MindAttic.DeploymentIcon.exe'
        if (Test-Path -LiteralPath $exe) { Start-Process -FilePath $exe -ArgumentList @('--run', "`"$dir`"", '--pid', $PID) | Out-Null }
    } catch { Write-Host "  (no release icon: $($_.Exception.Message))" -ForegroundColor DarkGray }
}

function Invoke-RepoRelease([string]$repo) {
    # Everything the release writes to the host goes to <run>\<repo>.log, so a failure carries its real errors.
    $name = Split-Path -Leaf $repo
    $log = Join-Path $script:run.Dir "$name.log"
    $transcript = $false
    try { Start-Transcript -LiteralPath $log -Force | Out-Null; $transcript = $true } catch { }
    try { $r = Invoke-RepoReleaseLogged $repo $name $log }
    finally { if ($transcript) { try { Stop-Transcript | Out-Null } catch { } } }
    if ($r.Result -eq 'FAILED') { $r | Add-Member Errors @(Get-ReleaseErrorLines $log $r.Detail) }
    return $r
}

function Invoke-RepoReleaseLogged([string]$repo, [string]$name, [string]$log) {
    $how = 'reading its build plan'
    try {
        # run.ps1's own override block too, as run.ps1 itself applies it: a Plan or Keep set only there counts (MAT-T593).
        $ov = Get-AppRunOverride -Repo $repo -Override (Get-RunPs1Override -Repo $repo)
        $plan = if ($ov.Plan) { [hashtable]$ov.Plan } else { Get-Plan $repo }
        if (-not $plan) { return [pscustomobject]@{ Repo = $name; Result = 'skipped'; Detail = 'nothing deployable (library, mod or docs repo)' } }
        $target = Get-DeployTarget -RepoName $name -AppsRoot $AppsRoot
        $how = $plan.Kind
        if ($Android) {
            if ($plan.Kind -ne 'unity') { return [pscustomobject]@{ Repo = $name; Result = 'skipped'; Detail = "-Android is for Unity repos, not $($plan.Kind)" } }
            if ($DryRun) { return [pscustomobject]@{ Repo = $name; Result = 'would release (unity, Android)'; Detail = $target } }
            $stage = "$target.staging"
            if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
            New-Item -ItemType Directory -Force $stage | Out-Null
            Write-Host "== $name -> $target (unity, Android)" -ForegroundColor Cyan
            try { Invoke-UnityApk $name $plan.Project $stage } catch { Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue; throw }
            Install-DeployFolder -Stage $stage -Target $target -Keep @($ov.Keep) | Out-Null
            Write-PublishSidecar -Repo $repo -Target $target -Mode release -Config Release -Kind $plan.Kind
        } elseif (Test-RunMenu $repo) {
            $how = "$($plan.Kind), run.ps1 -Redeploy"
            $runArgs = @('-Redeploy')
            if ($DryRun) { $runArgs += '-DryRun' }
            $oldRelease = $env:MINDATTIC_RELEASE
            if ($appsRootGiven) { $env:MINDATTIC_RELEASE = $AppsRoot }
            try {
                $global:LASTEXITCODE = 0
                # Its errors too (stderr), through the host so the transcript keeps them.
                & {
                    $ErrorActionPreference = 'Continue'
                    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'run.ps1') @runArgs 2>&1 | ForEach-Object {
                        if ($_ -is [System.Management.Automation.ErrorRecord]) { Write-Host $_.Exception.Message -ForegroundColor Red } else { Write-Host $_ }
                    }
                }
                if ($LASTEXITCODE) { throw "run.ps1 -Redeploy failed ($LASTEXITCODE)" }
            } finally { if ($appsRootGiven) { $env:MINDATTIC_RELEASE = $oldRelease } }
        } else {
            $how = "$($plan.Kind), Publish-AppConfig"
            Publish-AppConfig -Repo $repo -Plan $plan -RepoName $name -AppsRoot $AppsRoot -Override $ov -DryRun:$DryRun | Out-Null
        }
    }
    catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
        return [pscustomobject]@{ Repo = $name; Result = 'FAILED'; Detail = $_.Exception.Message; How = $how }
    }
    $result = if ($DryRun) { "would release ($($plan.Kind))" } else { 'released' }
    return [pscustomobject]@{ Repo = $name; Result = $result; Detail = $target; How = $how }
}

$paths = if ($All) {
    (Get-Content (Join-Path $Root 'docs\workspace-repos.json') -Raw | ConvertFrom-Json).Repos |
        Where-Object { $_.Kind -notin $skipKinds -and $_.Name -notin $archived } | ForEach-Object { Join-Path $Root $_.Name } |
        Where-Object { Test-Path (Join-Path $_ '.git') }
} else { @(Get-RepoRoot $Repo) }

# One run folder per /release: each app's log, run.json and report.txt (MAT-T716). The run has one tray icon, so the
# run.ps1 -Redeploy children start none of their own.
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$runDir = Join-Path $env:LOCALAPPDATA "MindAttic\Release\runs\$stamp-$PID"
New-Item -ItemType Directory -Force $runDir | Out-Null
$command = (@(if ($All) { '-All' } elseif ($Repo) { "-Repo $Repo" }) + @(if ($DryRun) { '-DryRun' }) + @(if ($Android) { '-Android' })) -join ' '
$script:run = [ordered]@{
    Dir = $runDir; Pid = $PID; Command = $command; DryRun = [bool]$DryRun; Started = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Finished = $null; Current = $null
    Apps = @($paths | ForEach-Object { [ordered]@{ Repo = (Split-Path -Leaf $_); Path = $_; Result = 'pending'; Detail = ''; How = ''; Seconds = $null; Log = ''; Errors = @() } })
}
Save-ReleaseRun $script:run
$oldNoIcon = $env:MINDATTIC_NO_DEPLOY_ICON
# Not for the icon's own release: it would lock its deploy folder.
if (-not $DryRun -and -not ($script:run.Apps | Where-Object { $_.Repo -eq 'MindAttic.DeploymentIcon' })) { Start-ReleaseRunIcon $runDir }
$env:MINDATTIC_NO_DEPLOY_ICON = '1'

$results = @()
try {
    foreach ($app in $script:run.Apps) {
        $script:run.Current = $app.Repo
        $app.Result = 'running'; $app.Log = Join-Path $runDir "$($app.Repo).log"
        Save-ReleaseRun $script:run
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-RepoRelease $app.Path
        $app.Seconds = [math]::Round($clock.Elapsed.TotalSeconds)
        $app.Result = $r.Result; $app.Detail = "$($r.Detail)"; $app.How = "$($r.How)"; $app.Errors = @($r.Errors | Where-Object { $_ })
        $results += [pscustomobject]@{ Repo = $r.Repo; Result = $r.Result; Detail = $r.Detail }
        Save-ReleaseRun $script:run
    }
} finally {
    $env:MINDATTIC_NO_DEPLOY_ICON = $oldNoIcon
    $script:run.Current = $null
    $script:run.Finished = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Save-ReleaseRun $script:run
}
$results | Format-Table -AutoSize | Out-String -Width 300 | Write-Host
Write-Host "Report: $(Join-Path $runDir 'report.txt')"
if ($results | Where-Object { $_.Result -eq 'FAILED' }) { exit 1 }
