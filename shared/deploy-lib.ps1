#Requires -Version 5.1
<#
.SYNOPSIS
    Shared deploy library: the per-kind pieces of /release, one copy for release-app.ps1 and every app repo's run.ps1.

.DESCRIPTION
    Dot-source it; it defines functions and one default, and runs nothing:
        . (Join-Path <agent-standard>\shared 'deploy-lib.ps1')

    Apps deploy one Release build each, flat, to <AppsRoot>\<repo>\ (MAT-T550): the standalone copy a player
    double-clicks, with no Debug\ or Release\ subfolder. Debug is never deployed; it already lives in the repo's own
    bin folder (.NET) or runs in the engine's editor (Unity, Unreal), and Run Debug runs it from there. AppsRoot
    is the Release folder chosen at setup ($DeployLibAppsRoot = Get-MindAtticRelease: MINDATTIC_RELEASE, else
    ReleaseFolder in setup.json, else <Temp folder>\Apps; R:\Apps on this rig, see paths.ps1). /release
    (release-app.ps1) and run.ps1's Redeploy are the two ways in; migrate-apps-flat.ps1 moves the old
    <Temp folder>\MindAttic\Apps\<repo>\Release layout over.

    A redeploy swaps the build output and keeps everything else in the folder (Install-DeployFolder): the state an
    app writes beside itself (DataProtection-Keys, the Launcher's Run\ copies, logs, settings) survives. Each deploy
    records the files it wrote in <AppsRoot>\<repo>\.deploy-manifest.txt; the next deploy deletes only those (when
    the new build no longer has them) and overwrites the rest. A folder with no manifest yet is merged, never
    emptied. Paths in the override's Keep list (default $DeployLibKeep) are never deleted or overwritten.

    Functions (moved from publish-app.ps1, now release-app.ps1, MAT-T275):
      Get-Plan <repo>            How a repo is built, first match wins:
                                   1. <repo>\.agent\publish.json  { "kind": "script"|"dotnet"|"unity"|"unreal"|"electron"|"none", ... }
                                      electron: { "app": "src/<App>.Electron", "uiHost": "src/<App>.UiHost/<App>.UiHost.csproj",
                                      "beside": ["src/<App>.Wpf/<App>.Wpf.csproj"] } (uiHost and beside optional; MAT-T735)
                                   2. an Unreal project (a .uproject at the root or one level down, e.g. SpaceGod.Unreal\Cpp)
                                      -> kind 'unreal' (MAT-T277)
                                   3. a Unity project (ProjectSettings\ProjectVersion.txt at the root or one level down)
                                   4. .NET Exe/WinExe/Web projects (not tests, benches or samples)
                                   5. run.ps1 / deploy.ps1 (root or tools\) that takes -Out / -OutDir
                                 Mod repos (nexus.json / thunderstore.toml) and anything else return $null.
      Get-UnityProject, Get-DotnetApps, Get-OutScript   Get-Plan's detectors.
      Get-DeployTarget           <AppsRoot>\<repo>. -Config is still accepted from older run.ps1 files: Release is
                                 the same folder, Debug warns that Debug is no longer deployed and returns it too.
      Install-DeployFolder       Swaps a staged build into the deploy folder, keeping state (see above).
      Publish-Script             Runs a plan of kind 'outscript' (the repo's own script with -Out <folder>) or
                                 'script' (.agent\publish.json's command with {out}/{config}/{mode} filled in).
      Write-PublishSidecar       Writes <target>\.publish.json (repo, mode, configuration, kind, commit, dirty, time).

      Publish-DotNet             Config-aware dotnet publish of a 'dotnet' plan's projects into one folder (MAT-T276):
                                   Debug   -> dotnet publish -c Debug --self-contained false (framework-dependent, fast)
                                   Release -> dotnet publish -c Release --self-contained true -r win-x64
                                              -p:PublishSingleFile=true (standalone; no .NET runtime needed)
                                 Release also bundles native libraries into the exe (IncludeNativeLibrariesForSelfExtract,
                                 so WPF/WinForms/WebView2 natives don't sit beside it) and embeds the PDB, so a plain
                                 Exe/WinExe lands as one standalone .exe. Shapes that can't take that get the nearest fit
                                 (Get-DotnetPublishShape decides, Publish-DotNet says which on the console):
                                   web        Microsoft.NET.Sdk.Web/Razor app: self-contained, NOT single-file
                                              (wwwroot, appsettings and the like must sit beside it anyway).
                                   blazorwasm Blazor WebAssembly: a static site; plain publish in both configs, no RID.
                                   library    no Exe/WinExe OutputType: plain framework-dependent publish in both configs.
                                   netfx      .NET Framework (net4x / old-style csproj): plain publish, no RID.
                                 A csproj that says <PublishSingleFile>false</PublishSingleFile> or
                                 <SelfContained>false</SelfContained> keeps that opt-out in Release. Several projects
                                 (a multi-exe repo) publish into the same folder, each its own single-file exe.
      Get-DotnetPublishShape     Reads a csproj and returns its shape (app/web/blazorwasm/library/netfx) and opt-outs.

      Publish-Electron           An 'electron' plan (MAT-T735, docs/ELECTRON-STANDARD.md section 4): npm ci in the app when
                                 package.json, the lockfile or kit\ is newer than node_modules (Update-ElectronDeps);
                                 dotnet publish of the UiHost (Release, win-x64, self-contained) to <stage>.uihost and of each
                                 beside project (Publish-DotNet) into the stage; npx mindattic-electron release <app>
                                 --ui-host <stage>.uihost --beside <stage> --out <stage>.electron, which fails on a file
                                 name the beside build also has; then <stage>.electron is merged into the stage.

      Publish-Unity              Batch-builds a Unity project (MAT-T270): -Target Windows (default) makes a 64-bit player,
                                 Release = Release build (Debug = Development build, still there for -Out callers);
                                 -Target Android makes an .apk (MindAtticPublish.BuildApk, what release-app.ps1 -Android uses
                                 for its play.bat device menu).
      Publish-Unreal             Packages an Unreal repo through its own package hook (Get-UnrealPackageHook, MAT-T271):
                                 Release = Shipping (Debug = DebugGame, else Development, for -Out callers).

    release-app.ps1 (/release) dot-sources this file and only adds the repo loop and play menu (MAT-T277, MAT-T550).

    The run menu every app's run.ps1 / run.bat offers (MAT-T278, MAT-T550):
      Invoke-AppRun              No switch: a numbered menu
                                   [1] Run       <AppsRoot>\<repo>\<exe>, the deployed copy; no dev flags
                                   [2] Redeploy  build Release and deploy it to <AppsRoot>\<repo> (what /release does)
                                   [3] Exit (Q or X work too)
                                 An app whose override has Tour (MAT-T712) gets [1] Play, [2] Redeploy, [3] Tour (the
                                 deployed copy playing itself, to show it off), [4] Exit; without Tour the menu above.
                                 Menu pick 21 is Redeploy, then Run (MAT-T564, MAT-T702); 23 is Redeploy, then Tour.
                                 -Redeploy / -RunRelease / -RunTour do the same
                                 without a prompt (Redeploy first when combined); -RunDebug, not on the menu, runs the
                                 repo's own Debug build (Invoke-AppRunDebug). Deploy & Run is -Redeploy -RunRelease;
                                 Run alone launches the installed copy without building. -DryRun prints what each step
                                 would build or launch, and does neither.
      Publish-AppConfig          The Release build of one repo: Get-Plan, build into <AppsRoot>\<repo>.staging, then
                                 Install-DeployFolder, the sidecar and PostBuild. Unity builds the Windows player here.
      Invoke-AppRunDebug         Run Debug, per plan kind (above); other kinds say Run Debug isn't available.
      Find-AppExe                The exe to launch from a deploy folder: the override's exe, else <repo>.exe, else the
                                 .NET project's exe, else the only top-level .exe that isn't a crash handler/helper.
      Get-RunPs1Override         <repo>\run.ps1's inline $Override hashtable, read without running the script (MAT-T593),
                                 with the script's later top-level $Override.<Key> = / += lines applied (MAT-T705).
      Write-ReleaseLauncher      A web app's menu-less start.bat in its deploy folder: server, wait for the port, browser.
      Get-AppRunOverride         The per-repo override block: <repo>\.agent\run.json, then the run.ps1's own -Override
                                 hashtable on top (its keys win). Keys, all optional:
                                   Exe          exe file name, for Run Debug and Run Release (e.g. 'SpaceGod.exe')
                                   DebugExe, ReleaseExe   per-config exe name, over Exe (DebugExe is looked for in the
                                                .NET projects' Debug bin folders)
                                   DebugArgs    arguments always passed to Run Debug, before the pass-through ones
                                   ReleaseArgs  arguments for Run Release (keep empty for a true standalone run)
                                   Tour         arguments that start the deployed build in its self-playing showcase
                                                (e.g. @('--tour')); setting it adds [3] Tour to the menu, which runs
                                                Release with ReleaseArgs, then these, then the pass-through ones (MAT-T712)
                                   PreBuild, PostBuild    run before/after the Release build: a scriptblock (called with
                                                -Config Release -Out <folder>) or a command line for cmd.exe in
                                                the repo, with {config} and {out} filled in
                                   Keep         paths, relative to the deploy folder, a redeploy never deletes or
                                                overwrites (added to $DeployLibKeep)
                                   Configs      no longer used: Redeploy builds Release only (a list naming Debug
                                                gets a one-line note)
                                   Plan         a Get-Plan-shaped hashtable to use instead of detection
                                   InstallFolder  the folder the menu names, for an app whose deploy folder is only a
                                                stage it installs from (MindAttic.Orchestrator; MAT-T564)
                                   OpenUrl      a web app's page (e.g. 'https://localhost:7096'): Redeploy writes the
                                                menu-less launcher start.bat (+ start.ps1) into the deploy folder, and
                                                Run starts it - the server with ReleaseArgs, then the browser once the
                                                URL's port answers (Write-ReleaseLauncher; MAT-T705)
                                   ShortcutTarget  what the R:\Apps\MindAttic Apps shortcut opens instead of the exe,
                                                relative to the deploy folder or rooted (refresh-shortcuts.ps1)

    The standard run.ps1 / run.bat pair (MAT-T279):
      Write-RunPs1               Copies shared\templates\run.ps1 into a repo (kept if one exists, -Force replaces):
                                 param -Redeploy/-RunDebug/-RunRelease/-RunTour/-DryRun plus pass-through app arguments, an
                                 override block ($Override, the keys above), then Invoke-AppRun.
      Write-RunBat               Writes the standard run.bat: a double-click runs run.ps1 with no switches, so it
                                 opens the menu above; arguments pass through; pauses on failure.
        . .\MindAttic.Agency\shared\deploy-lib.ps1
        Write-RunPs1 -Repo D:\Projects\MindAttic\RusNet; Write-RunBat -Repo D:\Projects\MindAttic\RusNet

    How a repo's run.ps1 finds this file (the template's Find-DeployLib), first match wins:
      1. $env:MINDATTIC_DEPLOY_LIB (the full path of a deploy-lib.ps1)
      2. walking up from the run.ps1's folder, at each ancestor: MindAttic.Agency\shared\deploy-lib.ps1 (canonical,
         current with main), then mindattic-agent-standard\shared\deploy-lib.ps1 (the workspace-root mirror, which
         lags until sync-workspace-copy.ps1 runs)
      3. the same two under the workspace root (MINDATTIC_WORKSPACE, else setup.json, else D:\Projects\MindAttic),
         for repos in another workspace root
    Agency comes first because the mirror can be behind main; the mirror is the fallback for a workspace that has
    no Agency checkout. No hard-coded path in the repo, so it works from any depth (tools\run.ps1 too).
#>

. (Join-Path $PSScriptRoot 'paths.ps1')
$DeployLibAppsRoot = Get-MindAtticRelease
# State an app keeps inside its deploy folder that a redeploy never deletes or overwrites (Install-DeployFolder).
$DeployLibKeep = @('DataProtection-Keys', 'Installer', 'Run')

function Get-UnityProject([string]$repo) {
    foreach ($d in @($repo) + @(Get-ChildItem $repo -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })) {
        if (Test-Path (Join-Path $d 'ProjectSettings\ProjectVersion.txt')) { return $d }
    }
    return $null
}

function Get-DotnetApps([string]$repo) {
    Get-ChildItem $repo -Recurse -Filter *.csproj -Depth 4 -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\(bin|obj|node_modules|Library|Packages|\.git)\\' -and $_.BaseName -notmatch '(Tests?|Bench(marks?)?|Samples?|Harness)$' } |
        Where-Object {
            $x = Get-Content $_.FullName -Raw
            # A Web/Razor SDK project that says it's a Library is a class library, as Get-DotnetPublishShape reads it (MAT-T594).
            $x -match '<OutputType>\s*(WinExe|Exe)\s*</OutputType>' -or
                ($x -match 'Sdk="Microsoft\.NET\.Sdk\.(Web|BlazorWebAssembly|Razor)"' -and $x -notmatch '<OutputType>\s*Library\s*</OutputType>')
        } | ForEach-Object { $_.FullName }
}

function Get-OutScript([string]$repo) {
    foreach ($rel in 'run.ps1', 'deploy.ps1', 'tools\run.ps1', 'tools\deploy.ps1') {
        $p = Join-Path $repo $rel
        if (-not (Test-Path $p)) { continue }
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$null, [ref]$null)
        if ($ast.ParamBlock -and ($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -in 'Out', 'OutDir' })) {
            return @{ Path = $p; Param = ($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -in 'Out', 'OutDir' } | Select-Object -First 1).Name.VariablePath.UserPath }
        }
    }
    return $null
}

function Get-Plan([string]$repo) {
    $cfgFile = Join-Path $repo '.agent\publish.json'
    if (Test-Path $cfgFile) {
        $c = Get-Content $cfgFile -Raw | ConvertFrom-Json
        switch ($c.kind) {
            'none' { return $null }
            'script' { return @{ Kind = 'script'; Command = $c.command } }
            'dotnet' { return @{ Kind = 'dotnet'; Projects = @($c.projects | ForEach-Object { Join-Path $repo $_ }) } }
            'unity' { return @{ Kind = 'unity'; Project = $(if ($c.project) { Join-Path $repo $c.project } else { Get-UnityProject $repo }) } }
            'unreal' { return @{ Kind = 'unreal' } }
            'electron' {
                return @{ Kind = 'electron'; App = Join-Path $repo $c.app
                    UiHost = $(if ($c.uiHost) { Join-Path $repo $c.uiHost })
                    Beside = @($c.beside | Where-Object { $_ } | ForEach-Object { Join-Path $repo $_ }) }
            }
        }
    }
    if ((Test-Path (Join-Path $repo 'nexus.json')) -or (Test-Path (Join-Path $repo 'thunderstore.toml'))) { return $null }
    foreach ($d in @($repo) + @(Get-ChildItem -LiteralPath $repo -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\.' } | ForEach-Object { $_.FullName })) {
        if (Get-ChildItem -LiteralPath $d -Filter *.uproject -File -ErrorAction SilentlyContinue | Select-Object -First 1) { return @{ Kind = 'unreal' } }
    }
    $u = Get-UnityProject $repo
    if ($u) { return @{ Kind = 'unity'; Project = $u } }
    $apps = @(Get-DotnetApps $repo)
    if ($apps.Count) { return @{ Kind = 'dotnet'; Projects = $apps } }
    $s = Get-OutScript $repo
    if ($s) { return @{ Kind = 'outscript'; Script = $s.Path; Param = $s.Param } }
    return $null
}

function Get-DeployTarget {
    param(
        [Parameter(Mandatory)][string]$RepoName,
        [ValidateSet('Debug', 'Release')][string]$Config = 'Release',
        [string]$AppsRoot = $DeployLibAppsRoot
    )
    if (-not $AppsRoot) { $AppsRoot = Get-MindAtticApps }
    if ($Config -eq 'Debug') { Write-Warning "Get-DeployTarget: Debug is no longer deployed (MAT-T550); $RepoName's deploy folder holds its Release build." }
    return (Join-Path $AppsRoot $RepoName)
}

function Start-DeploymentIcon {
    <#
    Shows a deployment's progress as a tray icon (MAT-T709): starts MindAttic.DeploymentIcon.exe from its deploy folder
    for -RepoName, watching -Watch (the deploying process, this one by default), and returns at once. The icon only
    observes (file writes, child processes, past runs), so the deploy never waits on it; a repo already shown keeps its
    one icon. Does nothing when the icon isn't deployed, for its own redeploy (it would lock its folder) or with
    MINDATTIC_NO_DEPLOY_ICON set.
    #>
    param([Parameter(Mandatory)][string]$RepoName, [Parameter(Mandatory)][string]$Target, [string]$Repo, [int]$Watch = $PID,
        [string]$AppsRoot = $DeployLibAppsRoot)
    if ($env:MINDATTIC_NO_DEPLOY_ICON -or $RepoName -eq 'MindAttic.DeploymentIcon') { return }
    try {
        $exe = Join-Path (Get-DeployTarget -RepoName 'MindAttic.DeploymentIcon' -AppsRoot $AppsRoot) 'MindAttic.DeploymentIcon.exe'
        if (-not (Test-Path -LiteralPath $exe)) { return }
        $a = @('--repo', "`"$RepoName`"", '--target', "`"$Target`"", '--pid', $Watch)
        if ($Repo) { $a += @('--repo-path', "`"$Repo`"") }
        Start-Process -FilePath $exe -ArgumentList $a | Out-Null
    } catch { Write-Host "  (no deployment icon: $($_.Exception.Message))" -ForegroundColor DarkGray }
}

function Install-DeployFolder {
    <#
    Swaps a staged build into a deploy folder, keeping the state an app writes there (MAT-T550). Files the previous
    deploy wrote (its .deploy-manifest.txt) that the new build lacks are deleted; the staged files overwrite the rest;
    anything else in the folder stays. With no manifest yet the folder is merged, nothing deleted. Paths under -Keep
    are never deleted or overwritten (a build's copy of one lands only where the folder has none yet). Only processes running an exe the swap deletes or overwrites are stopped (an app
    running from a kept folder, like the Launcher's Run\ copies, keeps running). Writes the new manifest and removes
    the stage. Returns the target. An empty stage throws before anything is touched. Each file the swap replaces or
    deletes is first moved into <target>.old-<pid>, and a swap that fails puts them all back and throws (MAT-T800).
    #>
    param(
        [Parameter(Mandatory)][string]$Stage,
        [Parameter(Mandatory)][string]$Target,
        [string[]]$Keep = @()
    )
    $Keep = @(@($DeployLibKeep) + @($Keep) | Where-Object { $_ } | ForEach-Object { $_.Trim('\', '/').Replace('/', '\') })
    $manifestName = '.deploy-manifest.txt'
    $isKept = { param($rel) foreach ($k in $Keep) { if ($rel -eq $k -or $rel.StartsWith("$k\", [StringComparison]::OrdinalIgnoreCase)) { return $true } }; $false }
    $stageFull = (Resolve-Path -LiteralPath $Stage).Path.TrimEnd('\')
    $new = @(Get-ChildItem -LiteralPath $stageFull -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($stageFull.Length + 1) } |
        Where-Object { $_ -ne $manifestName -and -not (& $isKept $_) })
    if (-not $new.Count) { throw "Install-DeployFolder: the build put no files in $stageFull; $Target was left as it is." }
    $Target = $Target.TrimEnd('\')
    $manifest = Join-Path $Target $manifestName
    $old = if (Test-Path -LiteralPath $manifest) { @(Get-Content -LiteralPath $manifest | Where-Object { $_ }) } else { @() }
    if ((Test-Path -LiteralPath $Target) -and -not (Test-Path -LiteralPath $manifest)) {
        Write-Host "  $Target has no $manifestName yet: merging the build in, nothing deleted." -ForegroundColor DarkGray
    }
    $newSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $new) { [void]$newSet.Add($r) }
    $gone = @($old | Where-Object { -not $newSet.Contains($_) -and -not (& $isKept $_) })

    $touched = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in @($new) + @($gone)) { [void]$touched.Add((Join-Path $Target $r)) }
    Get-Process -ErrorAction SilentlyContinue |
        Where-Object { try { $_.Path -and $touched.Contains($_.Path) } catch { $false } } |
        Stop-Process -Force -ErrorAction SilentlyContinue

    $seed = @(Get-ChildItem -LiteralPath $stageFull -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($stageFull.Length + 1) } |
        Where-Object { (& $isKept $_) -and -not (Test-Path -LiteralPath (Join-Path $Target $_)) })
    # Move, not copy: a rename is instant, and works even on a DLL some other process has loaded.
    $aside = "$Target.old-$PID"
    if (Test-Path -LiteralPath $aside) { throw "Install-DeployFolder: $aside is left from a failed swap and may hold the only copy of some files. Check it and move it away, then deploy again." }
    $moved = New-Object 'System.Collections.Generic.List[string]'
    $added = New-Object 'System.Collections.Generic.List[string]'
    try {
        foreach ($r in @($gone) + @($new) + @($manifestName)) {
            $p = Join-Path $Target $r
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
            $to = Join-Path $aside $r
            New-Item -ItemType Directory -Force (Split-Path -Parent $to) -ErrorAction Stop | Out-Null
            Move-Item -LiteralPath $p -Destination $to -Force -ErrorAction Stop
            $moved.Add($r)
        }
        foreach ($r in @($new) + @($seed)) {
            $dest = Join-Path $Target $r
            New-Item -ItemType Directory -Force (Split-Path -Parent $dest) -ErrorAction Stop | Out-Null
            $added.Add($r)
            Copy-Item -LiteralPath (Join-Path $stageFull $r) -Destination $dest -Force -ErrorAction Stop
        }
        $added.Add($manifestName)
        Set-Content -LiteralPath $manifest -Value $new -Encoding UTF8 -ErrorAction Stop
    } catch {
        $why = $_.Exception.Message
        foreach ($r in $added) { Remove-Item -LiteralPath (Join-Path $Target $r) -Force -ErrorAction SilentlyContinue }
        $lost = @(foreach ($r in $moved) {
            try { Move-Item -LiteralPath (Join-Path $aside $r) -Destination (Join-Path $Target $r) -Force -ErrorAction Stop } catch { $r }
        })
        if ($lost.Count) { throw "Install-DeployFolder: the swap into $Target failed ($why), and $($lost.Count) old file(s) could not be put back; they are in $aside." }
        Remove-Item -LiteralPath $aside -Recurse -Force -ErrorAction SilentlyContinue
        throw "Install-DeployFolder: the swap into $Target failed and the old files were put back: $why"
    }
    foreach ($r in $gone) {
        $d = Split-Path -Parent (Join-Path $Target $r)
        while ($d.Length -gt $Target.Length -and (Test-Path -LiteralPath $d) -and -not (Get-ChildItem -LiteralPath $d -Force)) {
            Remove-Item -LiteralPath $d -Force; $d = Split-Path -Parent $d
        }
    }
    # A DLL still loaded somewhere can't be deleted yet: a .swap-done file marks what's left as safe for a later deploy to
    # delete. An aside folder without one is from a swap that was killed midway, so it is reported and never deleted.
    if (Test-Path -LiteralPath $aside) { Set-Content -LiteralPath (Join-Path $aside '.swap-done') -Value 'ok' -ErrorAction SilentlyContinue }
    foreach ($d in Get-ChildItem -LiteralPath (Split-Path -Parent $Target) -Directory -Force -ErrorAction SilentlyContinue) {
        if (-not $d.Name.StartsWith("$(Split-Path -Leaf $Target).old-", [StringComparison]::OrdinalIgnoreCase)) { continue }
        $mark = Join-Path $d.FullName '.swap-done'
        if (-not (Test-Path -LiteralPath $mark)) { Write-Warning "$($d.FullName) holds files from a deploy that was cut off; delete it once $Target works."; continue }
        Get-ChildItem -LiteralPath $d.FullName -Force | Where-Object { $_.Name -ne '.swap-done' } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        if (-not (Get-ChildItem -LiteralPath $d.FullName -Force | Where-Object { $_.Name -ne '.swap-done' })) { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Remove-Item -LiteralPath $stageFull -Recurse -Force -ErrorAction SilentlyContinue
    return $Target
}

function Publish-Script {
    <# Runs an 'outscript' or 'script' plan from Get-Plan into $Out. Throws on a non-zero exit. #>
    param(
        [Parameter(Mandatory)][hashtable]$Plan,
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Out,
        [Parameter(Mandatory)][ValidateSet('Debug', 'Release')][string]$Config,
        [Parameter(Mandatory)][ValidateSet('dev', 'release')][string]$Mode
    )
    switch ($Plan.Kind) {
        'outscript' {
            $splat = @{ $Plan.Param = $Out }
            $global:LASTEXITCODE = 0
            & $Plan.Script @splat
            if ($LASTEXITCODE) { throw "$(Split-Path -Leaf $Plan.Script) failed ($LASTEXITCODE)" }
        }
        'script' {
            $cmd = $Plan.Command.Replace('{out}', $Out).Replace('{config}', $Config).Replace('{mode}', $Mode)
            Push-Location $Repo
            try { cmd.exe /c $cmd; if ($LASTEXITCODE) { throw "publish command failed ($LASTEXITCODE): $cmd" } } finally { Pop-Location }
        }
        default { throw "Publish-Script runs 'outscript' or 'script' plans, not '$($Plan.Kind)'." }
    }
}

function Get-DotnetPublishShape([string]$Project) {
    <# What kind of .NET project this is, for Publish-DotNet: Shape (app|web|blazorwasm|library|netfx) plus any opt-outs. #>
    $x = Get-Content $Project -Raw
    $shape = 'library'
    if ($x -notmatch '<Project\s[^>]*Sdk=' -or $x -match '<TargetFrameworks?>\s*(net[2-4]\d{1,2}(?![\d.])|v\d)') { $shape = 'netfx' }
    elseif ($x -match 'Sdk="Microsoft\.NET\.Sdk\.BlazorWebAssembly"') { $shape = 'blazorwasm' }
    elseif ($x -match 'Sdk="Microsoft\.NET\.Sdk\.(Web|Razor)"' -and $x -notmatch '<OutputType>\s*Library\s*</OutputType>') { $shape = 'web' }
    elseif ($x -match '<OutputType>\s*(WinExe|Exe)\s*</OutputType>') { $shape = 'app' }
    return @{
        Shape        = $shape
        NoSingleFile = [bool]($x -match '<PublishSingleFile>\s*false\s*</PublishSingleFile>')
        NoSelfContained = [bool]($x -match '<SelfContained>\s*false\s*</SelfContained>')
    }
}

function Publish-DotNet {
    <# dotnet-publishes each project into $Out: Debug framework-dependent, Release self-contained single-file (see the header). Throws on failure. #>
    param(
        [Parameter(Mandatory)][string[]]$Projects,
        [Parameter(Mandatory)][string]$Out,
        [Parameter(Mandatory)][ValidateSet('Debug', 'Release')][string]$Config,
        [string]$Runtime = 'win-x64'
    )
    foreach ($proj in $Projects) {
        $leaf = Split-Path -Leaf $proj
        $s = Get-DotnetPublishShape $proj
        $a = @('publish', $proj, '-c', $Config, '-o', $Out, '-nologo', '-v', 'q')
        $how = 'framework-dependent'
        if ($s.Shape -in 'app', 'web') {
            if ($Config -eq 'Debug' -or $s.NoSelfContained) {
                $a += @('--self-contained', 'false', '-p:PublishSingleFile=false')
            } else {
                $a += @('--self-contained', 'true', '-r', $Runtime)
                $how = "self-contained $Runtime"
                if ($s.Shape -eq 'app' -and -not $s.NoSingleFile) {
                    $a += @('-p:PublishSingleFile=true', '-p:IncludeNativeLibrariesForSelfExtract=true', '-p:DebugType=embedded')
                    $how += ', single-file'
                } else {
                    $a += '-p:PublishSingleFile=false'
                    $how += $(if ($s.Shape -eq 'web') { ', not single-file (web app)' } else { ', not single-file (csproj opts out)' })
                }
            }
        } else {
            $how = "plain publish ($($s.Shape))"
        }
        Write-Host "  dotnet publish $leaf -c $Config : $how" -ForegroundColor DarkGray
        & dotnet @a
        if ($LASTEXITCODE -ne 0) { throw "dotnet publish $leaf ($Config) failed ($LASTEXITCODE)" }
    }
}

function Update-ElectronDeps {
    <# npm ci in an Electron app folder when package.json, package-lock.json or kit\ is newer than node_modules (or it has
       none). -DryRun only says whether it would. Throws on failure. #>
    param([Parameter(Mandatory)][string]$App, [switch]$DryRun)
    $deps = @(Get-Item -LiteralPath (Join-Path $App 'package.json'), (Join-Path $App 'package-lock.json') -ErrorAction SilentlyContinue) +
        @(Get-ChildItem -LiteralPath (Join-Path $App 'kit') -File -ErrorAction SilentlyContinue)
    $newest = ($deps | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).LastWriteTimeUtc
    $installed = Join-Path $App 'node_modules\.package-lock.json'
    if ((Test-Path -LiteralPath $installed) -and (Get-Item -LiteralPath $installed).LastWriteTimeUtc -ge $newest) { return }
    if ($DryRun) { Write-Host "  would run npm ci in $App (node_modules missing or older than package.json, the lockfile or kit\)" -ForegroundColor Yellow; return }
    Write-Host "  npm ci ($App)" -ForegroundColor Cyan
    Push-Location -LiteralPath $App
    try {
        & { $ErrorActionPreference = 'Continue'; npm ci | Out-Host }
        if ($LASTEXITCODE) { throw "npm ci in $App failed ($LASTEXITCODE)" }
    } finally { Pop-Location }
}

function Publish-Electron {
    <# Builds an 'electron' plan into $Out (see the header): npm ci when stale, the UiHost and beside projects, the kit's
       release, merged into $Out. Throws on failure, a beside file name collision included. #>
    param(
        [Parameter(Mandatory)][hashtable]$Plan,
        [Parameter(Mandatory)][string]$Out,
        [string]$Runtime = 'win-x64'
    )
    if (-not (Test-Path -LiteralPath (Join-Path $Plan.App 'package.json'))) { throw "Publish-Electron: $($Plan.App) has no package.json." }
    Update-ElectronDeps -App $Plan.App
    $uiHostOut = "$Out.uihost"
    $electronOut = "$Out.electron"
    foreach ($d in $uiHostOut, $electronOut) { if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force } }
    try {
        $release = @('mindattic-electron', 'release', $Plan.App, '--out', $electronOut)
        if ($Plan.UiHost) {
            Write-Host "  dotnet publish $(Split-Path -Leaf $Plan.UiHost) -c Release : self-contained $Runtime (UiHost)" -ForegroundColor DarkGray
            & dotnet publish $Plan.UiHost -c Release -r $Runtime --self-contained true -o $uiHostOut -nologo -v q | Out-Host
            if ($LASTEXITCODE) { throw "dotnet publish $(Split-Path -Leaf $Plan.UiHost) (Release) failed ($LASTEXITCODE)" }
            $release += @('--ui-host', $uiHostOut)
        }
        if (@($Plan.Beside).Count) {
            Publish-DotNet -Projects $Plan.Beside -Out $Out -Config Release -Runtime $Runtime | Out-Host
            $release += @('--beside', $Out)
        }
        Write-Host "  npx $($release -join ' ')" -ForegroundColor DarkGray
        Push-Location -LiteralPath $Plan.App
        try {
            & { $ErrorActionPreference = 'Continue'; npx @release | Out-Host }
            if ($LASTEXITCODE) { throw "mindattic-electron release failed ($LASTEXITCODE)" }
        } finally { Pop-Location }
        robocopy $electronOut $Out /E /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy $electronOut -> $Out failed ($LASTEXITCODE)" }
        $global:LASTEXITCODE = 0
    } finally {
        foreach ($d in $uiHostOut, $electronOut) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Write-PublishSidecar {
    <# Writes <Target>\.publish.json recording what was published, from where, and when. #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][ValidateSet('dev', 'release')][string]$Mode,
        [Parameter(Mandatory)][ValidateSet('Debug', 'Release')][string]$Config,
        [Parameter(Mandatory)][string]$Kind
    )
    $name = Split-Path -Leaf $Repo
    [ordered]@{ repo = $name; mode = $Mode; configuration = $Config; kind = $Kind
        commit = (& { $ErrorActionPreference = 'Continue'; git -C $Repo rev-parse HEAD 2>$null }); dirty = [bool](& { $ErrorActionPreference = 'Continue'; git -C $Repo status --porcelain 2>$null })
        publishedAt = (Get-Date).ToString('s') } | ConvertTo-Json | Set-Content (Join-Path $Target '.publish.json') -Encoding UTF8
}

function Publish-Unity {
    <#
    Batch-builds a Unity project (MAT-T270). -Target Windows (default) makes a 64-bit Windows player:
        Debug   -> Development build (BuildOptions.Development: profiler, debug console, script debugging)
        Release -> Release build (BuildOptions.None)
    into $Out\<RepoName>.exe. -Target Android runs the existing MindAtticPublish.BuildApk instead ($Out\<RepoName>.apk
    plus <apk>.json with the app's identity; release-app.ps1 turns that into play.json).
    -Config defaults to Release; with no -Out it lands in the Get-DeployTarget folder (<AppsRoot>\<RepoName>), and
    Debug needs an -Out (Debug isn't deployed, MAT-T550). The caller owns staging/replacement of that folder.
    Same machinery as release-app.ps1's Invoke-UnityApk: refuses while the project is open in the editor, waits for another
    batch Unity (up to -UnityWaitMinutes; an open editor's AssetImportWorker processes don't count), copies shared\unity\MindAtticPublish.cs into Assets\Editor for the build only, and puts every byte of
    ProjectSettings\ and Packages\ back afterwards (switching build target rewrites them). Returns one object per
    config (Config, Out, Path, Log). Throws on failure.
    #>
    param(
        [Parameter(Mandatory)][string]$Project,
        [string]$RepoName,
        [ValidateSet('Debug', 'Release')][string[]]$Config = @('Release'),
        [string]$Out,
        [ValidateSet('Windows', 'Android')][string]$Target = 'Windows',
        [string]$AppsRoot = $DeployLibAppsRoot,
        [string]$EditorScript,
        [int]$UnityWaitMinutes = 60
    )
    $Project = (Resolve-Path $Project).Path
    if (-not $RepoName) {
        $top = & { $ErrorActionPreference = 'Continue'; git -C $Project rev-parse --show-toplevel 2>$null }
        $RepoName = if ($top) { Split-Path -Leaf $top } else { Split-Path -Leaf $Project }
    }
    if (@($Config).Count -gt 1) { throw 'Publish-Unity: one -Config at a time (Debug isn''t deployed; give it an -Out).' }
    if (-not $Out -and $Config -contains 'Debug') { throw 'Publish-Unity: Debug isn''t deployed (MAT-T550); give -Out, or open the project in the Unity Editor.' }
    if (-not $EditorScript) { $EditorScript = Join-Path $PSScriptRoot 'unity\MindAtticPublish.cs' }
    if (-not (Test-Path $EditorScript)) { throw "Publish-Unity: editor script not found ($EditorScript)." }

    $ver = (Select-String -Path (Join-Path $Project 'ProjectSettings\ProjectVersion.txt') -Pattern 'm_EditorVersion: (.+)').Matches[0].Groups[1].Value.Trim()
    $unity = "C:\Program Files\Unity\Hub\Editor\$ver\Editor\Unity.exe"
    if (-not (Test-Path $unity)) { throw "Unity $ver isn't installed ($unity)." }
    $leaf = Split-Path -Leaf $Project
    if (Get-Process -Name Unity -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -like "*$leaf*" }) {
        throw "$leaf is open in the Unity Editor. Close it (File > Quit) and publish again."
    }

    $exeBase = ($RepoName -replace '[^A-Za-z0-9._-]', '')
    $method = if ($Target -eq 'Android') { 'MindAtticPublish.BuildApk' } else { 'MindAtticPublish.BuildWindows' }
    $buildTarget = if ($Target -eq 'Android') { 'Android' } else { 'Win64' }
    $results = @()
    foreach ($cfg in @($Config)) {
        $dest = if ($Out) { $Out } else { Get-DeployTarget -RepoName $RepoName -Config $cfg -AppsRoot $AppsRoot }
        New-Item -ItemType Directory -Force $dest | Out-Null
        $file = Join-Path $dest ($exeBase + $(if ($Target -eq 'Android') { '.apk' } else { '.exe' }))
        # A staging folder is deleted when the build fails, so there the log is written beside it and moved in on success.
        $log = if ($dest -like '*.staging') { ($dest -replace '\.staging$', '') + '.unity-build.log' } else { Join-Path $dest 'unity-build.log' }

        $otherBatch = {
            $workers = @(Get-CimInstance Win32_Process -Filter "Name='Unity.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -like '*AssetImportWorker*' } | ForEach-Object { $_.ProcessId })
            Get-Process -Name Unity -ErrorAction SilentlyContinue | Where-Object { -not $_.MainWindowTitle -and $_.Id -notin $workers }
        }
        if (& $otherBatch) {
            Write-Host "Another Unity batch process is running; one heavy build at a time, so waiting for it (up to $UnityWaitMinutes min)..." -ForegroundColor Yellow
            $deadline = (Get-Date).AddMinutes($UnityWaitMinutes)
            while (& $otherBatch) {
                if ((Get-Date) -ge $deadline) {
                    $ids = (@(& $otherBatch) | ForEach-Object { $_.Id }) -join ', '
                    throw "Publish-Unity: another Unity batch process (PID $ids) still running after $UnityWaitMinutes min; let it finish or end it, then publish again."
                }
                Start-Sleep 15
            }
        }
        $editorDir = Join-Path $Project 'Assets\Editor\MindAtticPublish'
        $made = -not (Test-Path $editorDir)
        $parentMade = -not (Test-Path (Join-Path $Project 'Assets\Editor'))
        New-Item -ItemType Directory -Force $editorDir | Out-Null
        Copy-Item $EditorScript $editorDir -Force
        $snap = @{}
        foreach ($f in @(Get-ChildItem (Join-Path $Project 'ProjectSettings'), (Join-Path $Project 'Packages') -File -ErrorAction SilentlyContinue)) {
            $snap[$f.FullName] = [IO.File]::ReadAllBytes($f.FullName)
        }
        $utmpMade = -not (Test-Path (Join-Path $Project '.utmp'))
        try {
            $uargs = @('-batchmode', '-nographics', '-quit', '-projectPath', $Project, '-buildTarget', $buildTarget,
                '-executeMethod', $method, '-mindatticOut', $file, '-logFile', $log)
            if ($cfg -eq 'Debug') { $uargs += '-mindatticDev' }
            $kind = if ($cfg -eq 'Debug') { 'Development' } else { 'Release' }
            Write-Host "Unity ${ver}: building $(Split-Path -Leaf $file) ($Target, $kind) -> $dest ... log: $log" -ForegroundColor Cyan
            & $unity @uargs | Out-Default
            $exit = $LASTEXITCODE
            if ($exit -ne 0 -or -not (Test-Path $file)) {
                Get-Content $log -Tail 40 -ErrorAction SilentlyContinue | Write-Host
                throw "Unity $Target $cfg build failed (exit $exit); full log: $log"
            }
        }
        finally {
            if ($made) { Remove-Item -Recurse -Force $editorDir, "$editorDir.meta" -ErrorAction SilentlyContinue }
            else { Remove-Item -Force (Join-Path $editorDir 'MindAtticPublish.cs'), (Join-Path $editorDir 'MindAtticPublish.cs.meta') -ErrorAction SilentlyContinue }
            if ($parentMade) { Remove-Item -Recurse -Force (Join-Path $Project 'Assets\Editor'), (Join-Path $Project 'Assets\Editor.meta') -ErrorAction SilentlyContinue }
            foreach ($f in @(Get-ChildItem (Join-Path $Project 'ProjectSettings'), (Join-Path $Project 'Packages') -File -ErrorAction SilentlyContinue)) {
                if (-not $snap.ContainsKey($f.FullName)) { Remove-Item -Force $f.FullName }
            }
            foreach ($k in $snap.Keys) { [IO.File]::WriteAllBytes($k, $snap[$k]) }
            if ($utmpMade) { Remove-Item -Recurse -Force (Join-Path $Project '.utmp') -ErrorAction SilentlyContinue }
        }
        Get-ChildItem $dest -Directory -Filter '*_DoNotShip' | Remove-Item -Recurse -Force
        if ($dest -like '*.staging' -and (Test-Path -LiteralPath $log)) {
            $kept = Join-Path $dest 'unity-build.log'
            Move-Item -LiteralPath $log -Destination $kept -Force
            $log = $kept
        }
        $results += [pscustomobject]@{ Config = $cfg; Out = $dest; Path = $file; Log = $log }
    }
    return $results
}

function Get-UnrealPackageHook([string]$repo) {
    <# The Unreal repo's own package script, for Publish-Unreal (MAT-T271): the first of tools\package.ps1, package.ps1,
       tools\run.ps1, run.ps1 whose param block takes -Configuration. Returns @{ Path; Configs (its ValidateSet, or
       $null when open); OutParam (-Out/-OutDir/-ArchiveDirectory when it takes one, else $null); Params (all names) }. #>
    foreach ($rel in 'tools\package.ps1', 'package.ps1', 'tools\run.ps1', 'run.ps1') {
        $p = Join-Path $repo $rel
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$null, [ref]$null)
        if (-not $ast.ParamBlock) { continue }
        $params = @($ast.ParamBlock.Parameters)
        $cfg = $params | Where-Object { $_.Name.VariablePath.UserPath -eq 'Configuration' } | Select-Object -First 1
        if (-not $cfg) { continue }
        $set = $cfg.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateSet' } | Select-Object -First 1
        $configs = if ($set) { @($set.PositionalArguments | ForEach-Object { $_.SafeGetValue() }) } else { $null }
        $names = @($params | ForEach-Object { $_.Name.VariablePath.UserPath })
        $outParam = $names | Where-Object { $_ -in 'Out', 'OutDir', 'ArchiveDirectory' } | Select-Object -First 1
        return @{ Path = $p; Configs = $configs; OutParam = $outParam; Params = $names }
    }
    return $null
}

function Publish-Unreal {
    <#
    Packages an Unreal repo through its own package hook (Get-UnrealPackageHook) and deploys the package into $Out
    (MAT-T271). Debug packages DebugGame, Release packages Shipping. A hook whose -Configuration ValidateSet has no
    DebugGame (SpaceGod.Unreal's tools\package.ps1 takes Development|Shipping today) packages Development for Debug,
    with a warning. A hook that takes -Out/-OutDir/-ArchiveDirectory writes straight into $Out; otherwise the hook
    archives into the repo (SpaceGod.Unreal: Builds\Cpp\Windows) and that folder is copied into $Out: -ArchiveDir
    names it, else it is the newest Builds\**\Windows folder holding an .exe written by this run. Running copies
    of the game from $Out are stopped first, and $Out is replaced, not merged. Throws on any failure.
    #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Out,
        [Parameter(Mandatory)][ValidateSet('Debug', 'Release')][string]$Config,
        [string]$ArchiveDir,
        [int]$MaxParallelActions = 4
    )
    $hook = Get-UnrealPackageHook $Repo
    if (-not $hook) {
        throw "Publish-Unreal: $Repo has no package hook (tools\package.ps1, package.ps1 or run.ps1 taking -Configuration)."
    }
    $ueConfig = if ($Config -eq 'Debug') { 'DebugGame' } else { 'Shipping' }
    if ($hook.Configs -and $ueConfig -notin $hook.Configs) {
        if ($Config -eq 'Debug' -and 'Development' -in $hook.Configs) {
            Write-Warning "$(Split-Path -Leaf $hook.Path) takes no -Configuration DebugGame ($($hook.Configs -join '|')): packaging Development for Debug."
            $ueConfig = 'Development'
        } else {
            throw "Publish-Unreal: $($hook.Path) takes -Configuration $($hook.Configs -join '|'), not $ueConfig."
        }
    }

    Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($Out, 'OrdinalIgnoreCase') } |
        Stop-Process -Force -ErrorAction SilentlyContinue

    $splat = @{ Configuration = $ueConfig }
    if ('MaxParallelActions' -in $hook.Params) { $splat.MaxParallelActions = $MaxParallelActions }
    if ($hook.OutParam) {
        if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Recurse -Force }
        $splat[$hook.OutParam] = $Out
    }
    $started = Get-Date
    Write-Host "  Packaging $ueConfig ($(Split-Path -Leaf $hook.Path))..." -ForegroundColor Cyan
    $global:LASTEXITCODE = 0
    & $hook.Path @splat
    if ($LASTEXITCODE) { throw "$(Split-Path -Leaf $hook.Path) -Configuration $ueConfig failed ($LASTEXITCODE)" }

    if (-not $hook.OutParam) {
        if (-not $ArchiveDir) {
            $builds = Join-Path $Repo 'Builds'
            $ArchiveDir = Get-ChildItem -LiteralPath $builds -Directory -Recurse -Depth 3 -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -in 'Windows', 'Win64', 'WindowsNoEditor' -and $_.LastWriteTime -ge $started.AddSeconds(-5) -and
                    (Get-ChildItem -LiteralPath $_.FullName -Filter *.exe -File -ErrorAction SilentlyContinue) } |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
            if (-not $ArchiveDir) { throw "Publish-Unreal: no package written under $builds by this run; pass -ArchiveDir." }
        }
        if (-not (Test-Path -LiteralPath $ArchiveDir)) { throw "Publish-Unreal: no package at $ArchiveDir." }
        if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Recurse -Force }
        New-Item -ItemType Directory -Force $Out | Out-Null
        Copy-Item -Path (Join-Path $ArchiveDir '*') -Destination $Out -Recurse -Force
    }
    if (-not (Get-ChildItem -LiteralPath $Out -Filter *.exe -File -ErrorAction SilentlyContinue)) {
        throw "Publish-Unreal: the package in $Out has no .exe."
    }
    Write-Host "  Published Unreal $ueConfig -> $Out" -ForegroundColor Green
}

function Get-AppRunOverride {
    <# The per-repo run override (MAT-T278): <Repo>\.agent\run.json, then $Override's keys on top. Always a hashtable. #>
    param([Parameter(Mandatory)][string]$Repo, [hashtable]$Override)
    $o = @{}
    $f = Join-Path $Repo '.agent\run.json'
    if (Test-Path -LiteralPath $f) {
        $j = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        foreach ($prop in $j.PSObject.Properties) {
            $v = $prop.Value
            if ($prop.Name -eq 'plan' -and $v) {
                $h = @{}; foreach ($q in $v.PSObject.Properties) { $h[($q.Name.Substring(0, 1).ToUpper() + $q.Name.Substring(1))] = $q.Value }
                if ($h.Project -and -not [IO.Path]::IsPathRooted($h.Project)) { $h.Project = Join-Path $Repo $h.Project }
                if ($h.Projects) { $h.Projects = @($h.Projects | ForEach-Object { if ([IO.Path]::IsPathRooted($_)) { $_ } else { Join-Path $Repo $_ } }) }
                $v = $h
            }
            $o[$prop.Name] = $v
        }
    }
    if ($Override) { foreach ($k in $Override.Keys) { $o[$k] = $Override[$k] } }
    return $o
}

function Get-RunPs1Override {
    <# The inline $Override block of <Repo>\run.ps1 (the run-menu template's), read without running the script: only that
       hashtable is evaluated, with $PSScriptRoot as the repo. Null when there's no run.ps1 or no such block (MAT-T593). #>
    param([Parameter(Mandatory)][string]$Repo)
    $p = Join-Path $Repo 'run.ps1'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$null, [ref]$null)
    $assign = $ast.EndBlock.Statements | Where-Object {
        $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $_.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Left.VariablePath.UserPath -eq 'Override'
    } | Select-Object -First 1
    if (-not $assign) { return $null }
    # Later top-level lines that change a key ($Override.ReleaseArgs += ...) apply too, in order.
    $edits = @($ast.EndBlock.Statements | Where-Object {
        $_.Extent.StartOffset -gt $assign.Extent.StartOffset -and
        $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $_.Left -is [System.Management.Automation.Language.MemberExpressionAst] -and
        $_.Left.Expression -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $_.Left.Expression.VariablePath.UserPath -eq 'Override'
    } | ForEach-Object { $_.Extent.Text })
    try {
        $body = "param(`$PSScriptRoot) `$Override = $($assign.Right.Extent.Text)`n$($edits -join "`n")`n`$Override"
        $value = & ([scriptblock]::Create($body)) $Repo
        if ($value -is [hashtable]) { return $value }
    } catch { Write-Warning "run.ps1's override block in $Repo couldn't be read: $($_.Exception.Message)" }
    return $null
}

function Invoke-AppRunStep {
    <# Runs an override PreBuild/PostBuild step: a scriptblock (-Config, -Out) or a cmd.exe line with {config}/{out}. #>
    param($Step, [string]$Repo, [string]$Config, [string]$Out, [string]$Label)
    if (-not $Step) { return }
    Write-Host "  $Label ($Config)" -ForegroundColor DarkGray
    if ($Step -is [scriptblock]) { & $Step -Config $Config -Out $Out | Out-Host; return }
    $cmd = ([string]$Step).Replace('{config}', $Config).Replace('{out}', $Out)
    Push-Location -LiteralPath $Repo
    try {
        $global:LASTEXITCODE = 0
        cmd.exe /c $cmd | Out-Host
        if ($LASTEXITCODE) { throw "$Label failed ($LASTEXITCODE): $cmd" }
    } finally { Pop-Location }
}

function Publish-AppConfig {
    <#
    Builds the Release build of one repo into its deploy folder (MAT-T278, MAT-T550): PreBuild, the plan's build into
    <target>.staging, then Install-DeployFolder swaps it into <target> (keeping state, the override's Keep list), the
    sidecar is written and PostBuild runs against <target>. Unity builds the Windows player (<repo>.exe). Returns the
    target folder; throws on failure (the old <target> is left alone when the build fails). -Config Debug is still
    accepted from older callers and builds Release, with a warning: Debug isn't deployed.
    #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][hashtable]$Plan,
        [ValidateSet('Debug', 'Release')][string]$Config = 'Release',
        [string]$RepoName,
        [string]$AppsRoot = $DeployLibAppsRoot,
        [hashtable]$Override = @{},
        [switch]$DryRun
    )
    if (-not $RepoName) { $RepoName = Split-Path -Leaf $Repo }
    if ($Config -eq 'Debug') { Write-Warning "Publish-AppConfig: Debug is no longer deployed (MAT-T550); building $RepoName Release." }
    $Config = 'Release'
    $mode = 'release'
    $target = Get-DeployTarget -RepoName $RepoName -AppsRoot $AppsRoot
    if ($DryRun) {
        Write-Host "  would build $RepoName $Config ($($Plan.Kind)) -> $target" -ForegroundColor Yellow
        if ($Plan.Kind -eq 'electron') {
            Update-ElectronDeps -App $Plan.App -DryRun
            if ($Plan.UiHost) { Write-Host "  would publish the UiHost $($Plan.UiHost) (Release, win-x64, self-contained)" -ForegroundColor Yellow }
            foreach ($b in @($Plan.Beside)) { Write-Host "  would publish beside it $b (Release)" -ForegroundColor Yellow }
            Write-Host "  would run npx mindattic-electron release $($Plan.App) and merge it into the deploy folder" -ForegroundColor Yellow
        }
        return $target
    }
    $stage = "$target.staging"
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    New-Item -ItemType Directory -Force $stage | Out-Null
    Write-Host "== $RepoName $Config -> $target ($($Plan.Kind))" -ForegroundColor Cyan
    try {
        Invoke-AppRunStep -Step $Override.PreBuild -Repo $Repo -Config $Config -Out $stage -Label 'PreBuild'
        switch ($Plan.Kind) {
            'unity' { Publish-Unity -Project $Plan.Project -RepoName $RepoName -Config $Config -Out $stage -Target Windows -AppsRoot $AppsRoot | Out-Null }
            'unreal' { Publish-Unreal -Repo $Repo -Out $stage -Config $Config | Out-Host }
            'dotnet' { Publish-DotNet -Projects $Plan.Projects -Out $stage -Config $Config | Out-Host }
            'electron' { Publish-Electron -Plan $Plan -Out $stage | Out-Host }
            default { Publish-Script -Plan $Plan -Repo $Repo -Out $stage -Config $Config -Mode $mode | Out-Host }
        }
    }
    catch {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    Install-DeployFolder -Stage $stage -Target $target -Keep @($Override.Keep) | Out-Null
    Write-PublishSidecar -Repo $Repo -Target $target -Mode $mode -Config $Config -Kind $Plan.Kind
    Invoke-AppRunStep -Step $Override.PostBuild -Repo $Repo -Config $Config -Out $target -Label 'PostBuild'
    return $target
}

function Find-AppExe {
    <#
    The exe to launch from a deploy folder (MAT-T278), first match wins: -Name (the override's exe); <RepoName>.exe
    (Unity names its player so, also with the repo name's odd characters stripped); each .NET project's exe (its
    AssemblyName, else the csproj name); the only top-level .exe left once crash handlers and helpers are set aside
    (an Unreal package's root bootstrapper exe). Returns the full path, or $null when the folder has no match.
    Throws when several exes are left and none is named, so the repo sets Exe in its override.
    #>
    param(
        [Parameter(Mandatory)][string]$Folder,
        [string]$RepoName,
        [hashtable]$Plan,
        [string]$Name
    )
    if (-not (Test-Path -LiteralPath $Folder)) { return $null }
    $names = @()
    if ($Name) { $names += $(if ($Name -like '*.exe') { $Name } else { "$Name.exe" }) }
    if ($RepoName) { $names += "$RepoName.exe"; $names += (($RepoName -replace '[^A-Za-z0-9._-]', '') + '.exe') }
    if ($Plan -and $Plan.Kind -eq 'dotnet') {
        foreach ($proj in @($Plan.Projects)) {
            $x = Get-Content -LiteralPath $proj -Raw -ErrorAction SilentlyContinue
            if ($x -match '<AssemblyName>\s*([^<]+?)\s*</AssemblyName>' -and $Matches[1] -notmatch '\$\(') { $names += "$($Matches[1]).exe" }
            $names += ([IO.Path]::GetFileNameWithoutExtension($proj) + '.exe')
        }
    }
    foreach ($n in $names) {
        $p = Join-Path $Folder $n
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    if ($Name) { return $null }
    $helpers = '^(UnityCrashHandler(32|64)|CrashReportClient|createdump|UnrealCEFSubProcess|EpicWebHelper|UE4PrereqSetup_x64|UEPrereqSetup_x64|vc_redist\..*)$'
    $left = @(Get-ChildItem -LiteralPath $Folder -Filter *.exe -File -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -notmatch $helpers })
    if ($left.Count -eq 1) { return $left[0].FullName }
    if ($left.Count -gt 1) {
        throw "Find-AppExe: $Folder has several exes ($(($left | ForEach-Object Name) -join ', ')); set Exe in the run override."
    }
    return $null
}

function Invoke-AppRunDebug {
    <#
    Run Debug (MAT-T550): runs the repo's own Debug build, never a deployed copy.
        dotnet  dotnet build -c Debug of the plan's projects, then the exe in its bin folder (DebugExe/Exe, else the
                project's own exe), in this console with DebugArgs and the pass-through -AppArgs; $LASTEXITCODE is
                the app's exit code
        unity   the project in the Unity Editor (the editor version in ProjectSettings\ProjectVersion.txt)
        unreal  the .uproject in the Unreal Editor (its file association)
        electron  npm run dev in the plan's app folder (npm ci first when stale, Update-ElectronDeps), with DebugArgs and
                -AppArgs after --, in this console (MAT-T736)
    Any other kind says Run Debug isn't available. -DryRun prints what it would do.
    #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$RepoName,
        [hashtable]$Plan,
        [hashtable]$Override = @{},
        [string[]]$AppArgs = @(),
        [switch]$DryRun
    )
    if (-not $RepoName) { $RepoName = Split-Path -Leaf $Repo }
    $kind = if ($Plan) { $Plan.Kind } else { 'none' }
    switch ($kind) {
        'dotnet' {
            $exeName = if ($Override.DebugExe) { $Override.DebugExe } else { $Override.Exe }
            $runArgs = @(@($Override.DebugArgs) + @($AppArgs) | Where-Object { $_ -ne $null -and $_ -ne '' })
            if ($DryRun) {
                Write-Host "  would build Debug: dotnet build -c Debug $(($Plan.Projects | ForEach-Object { Split-Path -Leaf $_ }) -join ', ')" -ForegroundColor Yellow
                Write-Host "  would run Debug from the project's bin folder: $(if ($exeName) { $exeName } else { "$RepoName.exe" }) $($runArgs -join ' ')" -ForegroundColor Yellow
                return
            }
            $exe = $null
            foreach ($proj in @($Plan.Projects)) {
                Write-Host "== Build Debug : $(Split-Path -Leaf $proj)" -ForegroundColor Cyan
                & dotnet build $proj -c Debug -nologo -v q | Out-Host
                if ($LASTEXITCODE) { throw "dotnet build $(Split-Path -Leaf $proj) -c Debug failed ($LASTEXITCODE)" }
                $tp = (& dotnet msbuild $proj -nologo -getProperty:TargetPath -p:Configuration=Debug 2>$null | Select-Object -Last 1)
                if (-not $exe -and $tp) {
                    $exe = Find-AppExe -Folder (Split-Path -Parent $tp.Trim()) -RepoName $RepoName -Plan @{ Kind = 'dotnet'; Projects = @($proj) } -Name $exeName
                }
            }
            if (-not $exe) { throw "Invoke-AppRunDebug: no Debug exe of $RepoName found in its projects' bin folders; set DebugExe in the run override." }
            Write-Host "== Run Debug : $exe $($runArgs -join ' ')" -ForegroundColor Cyan
            Push-Location -LiteralPath (Split-Path -Parent $exe)
            try { & $exe @runArgs } finally { Pop-Location }
        }
        'unity' {
            $ver = (Select-String -Path (Join-Path $Plan.Project 'ProjectSettings\ProjectVersion.txt') -Pattern 'm_EditorVersion: (.+)').Matches[0].Groups[1].Value.Trim()
            $unity = "C:\Program Files\Unity\Hub\Editor\$ver\Editor\Unity.exe"
            if ($DryRun) { Write-Host "  would open $($Plan.Project) in the Unity $ver Editor" -ForegroundColor Yellow; return }
            if (-not (Test-Path -LiteralPath $unity)) { throw "Unity $ver isn't installed ($unity)." }
            $leaf = Split-Path -Leaf $Plan.Project
            if (Get-Process -Name Unity -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -like "*$leaf*" }) {
                Write-Host "  $leaf is already open in the Unity Editor; press Play there." -ForegroundColor Yellow; return
            }
            Write-Host "== Run Debug : Unity $ver Editor on $($Plan.Project)" -ForegroundColor Cyan
            Start-Process -FilePath $unity -ArgumentList @('-projectPath', "`"$($Plan.Project)`"")
        }
        'unreal' {
            $uproject = foreach ($d in @($Repo) + @(Get-ChildItem -LiteralPath $Repo -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\.' } | ForEach-Object { $_.FullName })) {
                Get-ChildItem -LiteralPath $d -Filter *.uproject -File -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
            }
            $uproject = @($uproject)[0]
            if (-not $uproject) { throw "Invoke-AppRunDebug: no .uproject in $Repo." }
            if ($DryRun) { Write-Host "  would open $uproject in the Unreal Editor" -ForegroundColor Yellow; return }
            Write-Host "== Run Debug : Unreal Editor on $uproject" -ForegroundColor Cyan
            Start-Process -FilePath $uproject
        }
        'electron' {
            $runArgs = @(@($Override.DebugArgs) + @($AppArgs) | Where-Object { $_ -ne $null -and $_ -ne '' })
            $npm = @('run', 'dev') + $(if ($runArgs.Count) { @('--') + $runArgs } else { @() })
            Update-ElectronDeps -App $Plan.App -DryRun:$DryRun
            if ($DryRun) { Write-Host "  would run Debug in $($Plan.App): npm $($npm -join ' ')" -ForegroundColor Yellow; return }
            Write-Host "== Run Debug : npm $($npm -join ' ') in $($Plan.App)" -ForegroundColor Cyan
            Push-Location -LiteralPath $Plan.App
            try { & { $ErrorActionPreference = 'Continue'; npm @npm } } finally { Pop-Location }
        }
        default { Write-Host "  Run Debug isn't available for $RepoName ($kind): Debug runs from the repo, and only .NET, Unity, Unreal and Electron repos have a way to. Use [1] Run." -ForegroundColor Yellow }
    }
}

function Invoke-AppRun {
    <#
    The run menu of every app's run.ps1 / run.bat (MAT-T278, MAT-T550; see the header for the override keys and a
    sample run.ps1). With no -Redeploy/-RunDebug/-RunRelease/-RunTour it asks:
        [1] Run       <AppsRoot>\<repo>\<exe>: started on its own, as a double-click would, with no dev flags
        [2] Redeploy  Build Release and deploy it to <AppsRoot>\<repo> (what /release does)
        [3] Exit
    An app whose override has Tour (MAT-T712) asks [1] Play, [2] Redeploy, [3] Tour, [4] Exit instead; Tour (-RunTour)
    is Run with ReleaseArgs, then the Tour arguments, then -AppArgs.
    Switches can be combined, and so can menu picks (21 = Redeploy, then Run; 23 = Redeploy, then Tour; MAT-T564,
    MAT-T702); Redeploy always goes first.
    -RunDebug (not on the menu) runs the repo's own Debug build: .NET from bin with -AppArgs, Unity/Unreal in the editor, Electron as npm run dev. -DryRun prints the builds and launches without doing them.
    Throws on a failed build or a missing deploy; after a .NET Run Debug, $LASTEXITCODE is the app's exit code.
    #>
    param(
        [string]$Repo,
        [string]$RepoName,
        [switch]$Redeploy,
        [switch]$RunDebug,
        [switch]$RunRelease,
        [switch]$RunTour,
        [string[]]$AppArgs = @(),
        [hashtable]$Override,
        [string]$AppsRoot = $DeployLibAppsRoot,
        [switch]$DryRun
    )
    if (-not $Repo) {
        $Repo = & { $ErrorActionPreference = 'Continue'; git rev-parse --show-toplevel 2>$null }
        if (-not $Repo) { throw 'Invoke-AppRun: not in a git repo; pass -Repo.' }
    }
    $Repo = (Resolve-Path -LiteralPath $Repo).Path
    if (-not $RepoName) { $RepoName = Split-Path -Leaf $Repo }
    if (-not $AppsRoot) { $AppsRoot = Get-MindAtticApps }
    $ov = Get-AppRunOverride -Repo $Repo -Override $Override
    $plan = if ($ov.Plan) { [hashtable]$ov.Plan } else { Get-Plan $Repo }
    if ($ov.Configs -and @($ov.Configs | Where-Object { $_ -ne 'Release' })) {
        Write-Host "  Note: the override's Configs ($(@($ov.Configs) -join ', ')) is ignored; Redeploy builds Release only (MAT-T550)." -ForegroundColor DarkGray
    }
    $target = Get-DeployTarget -RepoName $RepoName -AppsRoot $AppsRoot
    $AppArgs = @($AppArgs | Where-Object { $_ -ne $null -and $_ -ne '' })

    $tourArgs = @(@($ov.Tour) | Where-Object { $_ -ne $null -and $_ -ne '' })
    $hasTour = $tourArgs.Count -gt 0
    if ($RunTour -and -not $hasTour) { throw "Invoke-AppRun: $RepoName has no Tour (set Tour in the run override to the arguments that start its showcase)." }

    if (-not ($Redeploy -or $RunDebug -or $RunRelease -or $RunTour)) {
        # The menu (MAT-T564, MAT-T702): 1 Run = the installed Release copy, 2 Redeploy = what /release does, 3 Exit.
        # An app with a Tour (MAT-T712) gets 1 Play, 2 Redeploy, 3 Tour (it plays itself), 4 Exit.
        # Debug runs aren't offered here; -RunDebug still works for scripts and anyone who wants it.
        $kind = if ($plan) { $plan.Kind } else { 'nothing to build' }
        # An app that stages its build and installs it elsewhere names its real install folder (override InstallFolder).
        $shown = if ($ov.InstallFolder) { $ov.InstallFolder } else { $target }
        Write-Host ''
        Write-Host "  $RepoName  ($kind)" -ForegroundColor Cyan
        if ($hasTour) {
            Write-Host "  [1] Play      Start the deployed copy in $shown"
            Write-Host "  [2] Redeploy  Build Release and deploy it to $shown (what /release does)"
            Write-Host '  [3] Tour      Start the deployed copy playing itself, to show it off'
            Write-Host '  [4] Exit'
            Write-Host '  21 = Redeploy, then Play; 23 = Redeploy, then Tour.' -ForegroundColor DarkGray
        } else {
            Write-Host "  [1] Run       Start the deployed copy in $shown"
            Write-Host "  [2] Redeploy  Build Release and deploy it to $shown (what /release does)"
            Write-Host '  [3] Exit'
            Write-Host '  21 = Redeploy, then Run.' -ForegroundColor DarkGray
        }
        $exitPick = if ($hasTour) { '4' } else { '3' }
        while ($true) {
            $choice = (Read-Host '  Choose') -replace '[\s,\[\]]', ''
            if ($choice -match "^($exitPick|[qQxX])?$") { return }
            if ($choice -match '^[12]+$' -or ($hasTour -and $choice -match '^[23]+$')) {
                if ($choice.Contains('1')) { $RunRelease = [switch]$true }
                if ($choice.Contains('2')) { $Redeploy = [switch]$true }
                if ($choice.Contains('3')) { $RunTour = [switch]$true }
                break
            }
            if ($hasTour) { Write-Host '  Pick 1, 2, 3, 21, 23 or 4.' -ForegroundColor Yellow }
            else { Write-Host '  Pick 1, 2, 21 or 3.' -ForegroundColor Yellow }
        }
    }

    if ($Redeploy) {
        if (-not $plan) { throw "Invoke-AppRun: $RepoName has nothing to build (no Get-Plan match; set Plan in the run override)." }
        if (-not $DryRun) { Start-DeploymentIcon -RepoName $RepoName -Target $target -Repo $Repo -AppsRoot $AppsRoot }
        Publish-AppConfig -Repo $Repo -Plan $plan -Config Release -RepoName $RepoName -AppsRoot $AppsRoot -Override $ov -DryRun:$DryRun | Out-Null
        if ($ov.OpenUrl -and -not $DryRun) { $null = Write-AppReleaseLauncher -Target $target -RepoName $RepoName -Plan $plan -Override $ov }
    }

    if ($RunDebug) {
        Invoke-AppRunDebug -Repo $Repo -RepoName $RepoName -Plan $plan -Override $ov -AppArgs $AppArgs -DryRun:$DryRun
    }

    if ($RunRelease -or $RunTour) {
        # Tour (MAT-T712) is Run with the override's Tour arguments and the pass-through ones after ReleaseArgs.
        $label = if ($RunTour) { 'Tour' } else { 'Release' }
        $exeName = if ($ov.ReleaseExe) { $ov.ReleaseExe } else { $ov.Exe }
        $exe = Find-AppExe -Folder $target -RepoName $RepoName -Plan $plan -Name $exeName
        $runArgs = @(@($ov.ReleaseArgs) | Where-Object { $_ -ne $null -and $_ -ne '' })
        if ($RunTour) { $runArgs += $tourArgs + $AppArgs }
        if (-not $exe) {
            if ($DryRun) { $exe = Join-Path $target $(if ($exeName) { $exeName } else { "$RepoName.exe" }) }
            else { throw "Invoke-AppRun: no Release build of $RepoName in $target; choose [2] Redeploy first." }
        }
        if ($DryRun) {
            Write-Host "  would run $label : `"$exe`" $($runArgs -join ' ')" -ForegroundColor Yellow
            return
        }
        if ($ov.OpenUrl -and -not $RunTour) {
            $launcher = Write-AppReleaseLauncher -Target $target -RepoName $RepoName -Plan $plan -Override $ov
            Write-Host "== Run Release : $launcher ($($ov.OpenUrl))" -ForegroundColor Cyan
            Start-Process -FilePath $launcher -WorkingDirectory $target
            return
        }
        Write-Host "== Run $label : $exe $($runArgs -join ' ')" -ForegroundColor Cyan
        $sp = @{ FilePath = $exe; WorkingDirectory = $target }
        # Start-Process joins the arguments with spaces and quotes none of them.
        if ($runArgs.Count) { $sp.ArgumentList = @($runArgs | ForEach-Object { if ("$_" -match '\s' -and "$_" -notmatch '"') { '"' + ("$_" -replace '(\\+)$', '$1$1') + '"' } else { $_ } }) }
        Start-Process @sp
    }
}

function Write-ReleaseLauncher {
    <#
    Writes a web app's menu-less Release launcher (MAT-T705) into its deploy folder: start.bat, which runs start.ps1
    beside it. start.ps1 starts -Exe (relative to the folder) with -AppArgs from the folder, waits until -Url's port
    answers, opens the browser there and leaves the server running in that window (closing it stops the server). A
    server already answering just gets the browser. When the server exits non-zero before answering, or never answers
    within -WaitSeconds, it says so and the window stays open on the server's own output. The app reads its settings as
    a double-click would (connection strings from the Vault's Databases bucket, ConnectionStrings:<App>); nothing is
    filled in. Both files are ASCII with CRLF, rewritten only when they changed. Returns start.bat's path.
    #>
    param(
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string]$Url,
        [string[]]$AppArgs = @(),
        [string]$Title,
        [int]$WaitSeconds = 90
    )
    if (-not $Title) { $Title = Split-Path -Leaf $Folder }
    $q = { param($v) "'" + ($v -replace "'", "''") + "'" }
    $argList = (@($AppArgs | Where-Object { $_ -ne $null -and $_ -ne '' }) | ForEach-Object { & $q $_ }) -join ', '
    $ps1 = @"
# $Title's Release launcher (MAT-T705), written by deploy-lib.ps1's Write-ReleaseLauncher - edits here are overwritten.
# Starts the server, waits for its port, opens the browser, and keeps the server running in this window.
`$exe = Join-Path `$PSScriptRoot $(& $q $Exe)
`$appArgs = @($argList)
`$url = [uri]$(& $q $Url)
`$waitSeconds = $WaitSeconds
function Test-Port {
    `$c = New-Object Net.Sockets.TcpClient
    try { `$c.ConnectAsync(`$url.Host, `$url.Port).Wait(500) -and `$c.Connected } catch { `$false } finally { `$c.Dispose() }
}
if (-not (Test-Path -LiteralPath `$exe)) {
    Write-Host "No Release build at `$exe - build one with the repo's run.bat, [2] Redeploy." -ForegroundColor Red
    exit 1
}
if (Test-Port) {
    Write-Host "$Title is already running on `$(`$url.Authority); opening `$url" -ForegroundColor Cyan
    Start-Process `$url.AbsoluteUri
    exit 0
}
`$shown = @(`$appArgs | ForEach-Object { if (`$_ -match '\s') { '"' + `$_ + '"' } else { `$_ } })
Write-Host "Starting `$exe `$(`$shown -join ' ')" -ForegroundColor Cyan
`$sp = @{ FilePath = `$exe; WorkingDirectory = (Split-Path -Parent `$exe); NoNewWindow = `$true; PassThru = `$true }
if (`$shown.Count) { `$sp.ArgumentList = `$shown }
`$p = Start-Process @sp
`$null = `$p.Handle
`$deadline = (Get-Date).AddSeconds(`$waitSeconds)
while (-not (Test-Port)) {
    if (`$p.HasExited -and `$p.ExitCode -ne 0) {
        Write-Host ''
        Write-Host "$Title stopped (exit `$(`$p.ExitCode)) before it answered on `$(`$url.Authority). Its output is above;" -ForegroundColor Red
        Write-Host 'a missing database connection string (the Vault Databases bucket, ConnectionStrings:<App>) is a common cause.' -ForegroundColor Red
        exit 1
    }
    if ((Get-Date) -gt `$deadline) {
        Write-Host ''
        Write-Host "$Title didn't answer on `$(`$url.Authority) within `$waitSeconds s. Its output is above." -ForegroundColor Red
        exit 1
    }
    Start-Sleep -Milliseconds 500
}
Start-Process `$url.AbsoluteUri
Write-Host "$Title is up: `$url (opened in the browser). Close this window to stop it." -ForegroundColor Green
if (-not `$p.HasExited) { `$p.WaitForExit() }
if (`$p.ExitCode) { Write-Host "$Title exited (`$(`$p.ExitCode))." -ForegroundColor Red; exit 1 }
exit 0
"@
    $bat = @"
@echo off
rem $Title's Release launcher (MAT-T705), written by deploy-lib.ps1's Write-ReleaseLauncher - edits here are overwritten.
title $Title
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start.ps1"
if errorlevel 1 (
    echo.
    pause
    exit /b 1
)
exit /b 0
"@
    $batPath = Join-Path $Folder 'start.bat'
    foreach ($f in @(@{ Path = (Join-Path $Folder 'start.ps1'); Text = $ps1 }, @{ Path = $batPath; Text = $bat })) {
        $content = ($f.Text -replace "`r?`n", "`r`n") + "`r`n"
        if (-not (Test-Path -LiteralPath $f.Path) -or (Get-Content -Raw -LiteralPath $f.Path) -ne $content) {
            New-Item -ItemType Directory -Force $Folder | Out-Null
            Set-Content -LiteralPath $f.Path -Value $content -Encoding ASCII -NoNewline
            Write-Host "Wrote $($f.Path)" -ForegroundColor DarkGray
        }
    }
    return $batPath
}

function Write-AppReleaseLauncher {
    <# Write-ReleaseLauncher for a repo's override (its OpenUrl, Release exe and ReleaseArgs) in its deploy folder. Null
       when the folder has no Release exe yet. #>
    param([Parameter(Mandatory)][string]$Target, [string]$RepoName, [hashtable]$Plan, [Parameter(Mandatory)][hashtable]$Override)
    $exeName = if ($Override.ReleaseExe) { $Override.ReleaseExe } else { $Override.Exe }
    $exe = Find-AppExe -Folder $Target -RepoName $RepoName -Plan $Plan -Name $exeName
    if (-not $exe) { return $null }
    $rel = $exe.Substring($Target.TrimEnd('\').Length + 1)
    Write-ReleaseLauncher -Folder $Target -Exe $rel -Url $Override.OpenUrl -AppArgs @($Override.ReleaseArgs) -Title $RepoName
}

function Write-RunBat {
    <#
    Writes the standard run.bat (MAT-T279): a double-click runs the repo's run.ps1 with no switches, so it opens
    Invoke-AppRun's menu ([1] Run, [2] Redeploy, [3] Exit); arguments given to run.bat pass through
    (run.bat -RunDebug --verbose). It replaces each repo's hand-rolled Write-Launcher "1) Deploy & Run 2) Run" bat.
    -Path defaults to <Repo>\run.bat; -RunScript defaults to <Repo>\run.ps1. A bat beside its run.ps1 points at
    it by %~dp0, so the pair can move together; anywhere else it carries the run.ps1's full path. The window pauses
    when run.ps1 fails, so a double-click shows the error. Written ASCII with CRLF (cmd can miss a label in an LF
    batch file), and only when it changed, since a bat may be rewriting itself while cmd reads it. Returns the path.
    #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$Path,
        [string]$RunScript,
        [string]$Title
    )
    $Repo = (Resolve-Path -LiteralPath $Repo).Path
    if (-not $Path) { $Path = Join-Path $Repo 'run.bat' }
    if (-not $RunScript) { $RunScript = Join-Path $Repo 'run.ps1' }
    if (-not $Title) { $Title = Split-Path -Leaf $Repo }
    $batDir = Split-Path -Parent ([IO.Path]::GetFullPath($Path))
    $ps1Full = [IO.Path]::GetFullPath($RunScript)
    $ps1Ref = if ((Split-Path -Parent $ps1Full) -eq $batDir) { '%~dp0' + (Split-Path -Leaf $ps1Full) } else { $ps1Full }
    $content = @"
@echo off
rem The MindAttic standard run.bat (MAT-T279), written by deploy-lib.ps1's Write-RunBat - edits here are overwritten.
rem Double-click: the run.ps1 menu ([1] Run, [2] Redeploy, [3] Exit). Arguments pass through to run.ps1.
title $Title
set "RUN_PS1=$ps1Ref"
if not exist "%RUN_PS1%" (
    echo run.ps1 not found at "%RUN_PS1%".
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%RUN_PS1%" %*
if errorlevel 1 (
    echo.
    echo run.ps1 failed ^(exit %errorlevel%^).
    pause
    exit /b 1
)
exit /b 0
"@ -replace "`r?`n", "`r`n"
    $content += "`r`n"
    if (-not (Test-Path -LiteralPath $Path) -or (Get-Content -Raw -LiteralPath $Path) -ne $content) {
        New-Item -ItemType Directory -Force $batDir | Out-Null
        Set-Content -LiteralPath $Path -Value $content -Encoding ASCII -NoNewline
        Write-Host "Wrote $Path" -ForegroundColor DarkGray
    }
    return $Path
}

function Write-RunPs1 {
    <#
    Copies the standard's template run.ps1 (shared\templates\run.ps1, MAT-T279) to -Path (default <Repo>\run.ps1):
    the menu through Invoke-AppRun, the deploy-lib.ps1 lookup, and an override block to fill in. An existing file is
    left alone unless -Force (a repo's run.ps1 is its own once written). Returns the path.
    #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$Path,
        [switch]$Force
    )
    if (-not $Path) { $Path = Join-Path $Repo 'run.ps1' }
    $template = Join-Path $PSScriptRoot 'templates\run.ps1'
    if (-not (Test-Path -LiteralPath $template)) { throw "Write-RunPs1: template not found ($template)." }
    if ((Test-Path -LiteralPath $Path) -and -not $Force) {
        Write-Host "Kept $Path (exists; -Force replaces it with the template)" -ForegroundColor DarkGray
        return $Path
    }
    New-Item -ItemType Directory -Force (Split-Path -Parent ([IO.Path]::GetFullPath($Path))) | Out-Null
    Copy-Item -LiteralPath $template -Destination $Path -Force
    Write-Host "Wrote $Path" -ForegroundColor DarkGray
    return $Path
}
