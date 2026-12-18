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
    if (Test-Path $name) { return (Resolve-Path $name).Path }
    $p = Join-Path $Root $name
    if (Test-Path $p) { return $p }
    throw "No repo '$name' under $Root"
}

function Invoke-UnityApk([string]$repoName, [string]$project, [string]$stage) {
    # Publish-Unity builds the Release APK; this adds the play.json / play.bat device menu.
    $r = @(Publish-Unity -Project $project -RepoName $repoName -Config Release -Out $stage -Target Android -AppsRoot $AppsRoot) | Select-Object -Last 1
    $apk = $r.Path
    $info = Get-Content "$apk.json" -Raw | ConvertFrom-Json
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

function Invoke-RepoRelease([string]$repo) {
    $name = Split-Path -Leaf $repo
    # run.ps1's own override block too, as run.ps1 itself applies it: a Plan or Keep set only there counts (MAT-T593).
    $ov = Get-AppRunOverride -Repo $repo -Override (Get-RunPs1Override -Repo $repo)
    $plan = if ($ov.Plan) { [hashtable]$ov.Plan } else { Get-Plan $repo }
    if (-not $plan) { return [pscustomobject]@{ Repo = $name; Result = 'skipped'; Detail = 'nothing deployable (library, mod or docs repo)' } }
    $target = Get-DeployTarget -RepoName $name -AppsRoot $AppsRoot
    # The tray icon that shows this deploy's progress (MAT-T709); it only watches, so this returns at once.
    if (-not $DryRun) { Start-DeploymentIcon -RepoName $name -Target $target -Repo $repo -AppsRoot $AppsRoot }
    try {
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
            $runArgs = @('-Redeploy')
            if ($DryRun) { $runArgs += '-DryRun' }
            $oldRelease = $env:MINDATTIC_RELEASE
            if ($appsRootGiven) { $env:MINDATTIC_RELEASE = $AppsRoot }
            try {
                $global:LASTEXITCODE = 0
                & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'run.ps1') @runArgs | Out-Host
                if ($LASTEXITCODE) { throw "run.ps1 -Redeploy failed ($LASTEXITCODE)" }
            } finally { if ($appsRootGiven) { $env:MINDATTIC_RELEASE = $oldRelease } }
        } else {
            Publish-AppConfig -Repo $repo -Plan $plan -RepoName $name -AppsRoot $AppsRoot -Override $ov -DryRun:$DryRun | Out-Null
        }
    }
    catch {
        return [pscustomobject]@{ Repo = $name; Result = 'FAILED'; Detail = $_.Exception.Message }
    }
    $result = if ($DryRun) { "would release ($($plan.Kind))" } else { 'released' }
    return [pscustomobject]@{ Repo = $name; Result = $result; Detail = $target }
}

$results = @()
if ($All) {
    $list = (Get-Content (Join-Path $Root 'docs\workspace-repos.json') -Raw | ConvertFrom-Json).Repos |
        Where-Object { $_.Kind -notin $skipKinds -and $_.Name -notin $archived } | ForEach-Object { $_.Name }
    foreach ($n in $list) {
        $p = Join-Path $Root $n
        if (Test-Path (Join-Path $p '.git')) { $results += Invoke-RepoRelease $p }
    }
} else {
    $results += Invoke-RepoRelease (Get-RepoRoot $Repo)
}
$results | Format-Table -AutoSize | Out-String -Width 300 | Write-Host
if ($results | Where-Object { $_.Result -eq 'FAILED' }) { exit 1 }
