#Requires -Version 5.1
<#
.SYNOPSIS
    Rebuilds R:\Apps\MindAttic Apps: one shortcut per deployed MindAttic app, opening its last Release build in
    <AppsRoot>\<repo>, plus the Desktop link "MindAttic" that opens that folder (MAT-T705).

.DESCRIPTION
    Each shortcut reads the repo's run override (.agent\run.json, then run.ps1's $Override block with its later
    $Override.<Key> = / += lines, through deploy-lib's Get-AppRunOverride and Get-RunPs1Override) and opens:
      - ShortcutTarget, when set (relative to the deploy folder, or rooted), with no arguments;
      - for a web app (OpenUrl set), the menu-less start.bat that Write-AppReleaseLauncher writes into the deploy
        folder: the server with its ReleaseArgs, then the browser once the port answers;
      - otherwise the Release exe (ReleaseExe, else Exe, else Find-AppExe's pick) with its ReleaseArgs.
    The icon is the opened exe's own embedded icon, unless it's a stock one (the .NET apphost's, Electron's, Unity's
    player icon, or any icon two apps share, as the stock ones are); then the repo's assets\icon.ico, copied to
    -IconFolder. -Skip names deploy folders that get no shortcut: MindAttic.Orchestrator is the headless engine, and
    MindAttic.SideBar is its UI.
    Rerun after deploying something new:
        powershell -ExecutionPolicy Bypass -File "D:\Projects\MindAttic\MindAttic.Agency\shared\refresh-shortcuts.ps1"
    (R:\Apps\_Launcher\refresh-shortcuts.ps1 forwards here.)
#>
param(
    [string]$Workspace = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$AppsRoot,
    [string]$Folder,
    [string]$IconFolder,
    [string[]]$Skip = @('MindAttic.Orchestrator'),
    # Websites the owner visits from the same folder (MAT-T715): an Internet Shortcut (.url) per name.
    [hashtable]$Websites = [ordered]@{
        'ryandebraal.com'          = 'https://ryandebraal.com'
        'mindattic.com'            = 'https://mindattic.com'
        'mindattic.com Hyperspace' = 'https://mindattic.com/hyperspace'
        'mindattic.com Wiki GLMZ'  = 'https://mindattic.com/wiki/glmz'
    }
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'deploy-lib.ps1')
. (Join-Path $PSScriptRoot 'paths.ps1')
if (-not $AppsRoot) { $AppsRoot = Get-MindAtticApps }
if (-not $Folder) { $Folder = [IO.Path]::Combine($AppsRoot, 'MindAttic Apps') }
if (-not $IconFolder) { $IconFolder = [IO.Path]::Combine($AppsRoot, '_Launcher\icons') }
Add-Type -AssemblyName System.Drawing
New-Item -ItemType Directory -Force $Folder, $IconFolder | Out-Null
$shell = New-Object -ComObject WScript.Shell

function Get-ExeIconHash([string]$path) {
    try {
        $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($path)
        $ms = New-Object IO.MemoryStream
        $icon.ToBitmap().Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $sha = [Security.Cryptography.SHA256]::Create()
        return [BitConverter]::ToString($sha.ComputeHash($ms.ToArray()))
    } catch { return $null }
}

function Format-Arg([string]$a) { if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a } }

# Pass 1: what each deploy folder's shortcut opens.
$apps = @(); $missed = @()
foreach ($dir in Get-ChildItem $AppsRoot -Directory) {
    $name = $dir.Name
    if ($name -in '_Launcher', (Split-Path -Leaf $Folder)) { continue }
    if ($name -in $Skip) { $missed += "$name (skipped)"; continue }
    $repo = Join-Path $Workspace $name
    if (-not (Test-Path $repo)) { $missed += "$name (no repo)"; continue }
    $ov = Get-AppRunOverride -Repo $repo -Override (Get-RunPs1Override $repo)
    $plan = if ($ov.Plan) { [hashtable]$ov.Plan } else { try { Get-Plan $repo } catch { $null } }
    $exeName = if ($ov.ReleaseExe) { $ov.ReleaseExe } else { $ov.Exe }
    $exe = $null
    try { $exe = Find-AppExe -Folder $dir.FullName -RepoName $name -Plan $plan -Name $exeName } catch { }
    if (-not $exe -and $exeName) { try { $exe = Find-AppExe -Folder $dir.FullName -RepoName $name -Plan $plan } catch { } }
    if (-not $exe) {
        # Nested players (an Unreal package's Windows\ folder, Electron\) - one non-helper exe a level down.
        $sub = @(Get-ChildItem $dir.FullName -Recurse -Depth 2 -Filter *.exe -File -ErrorAction SilentlyContinue |
            Where-Object { $_.BaseName -notmatch '^(UnityCrashHandler(32|64)|CrashReportClient|createdump|UnrealCEFSubProcess|EpicWebHelper|UE4?PrereqSetup_x64|vc_redist\..*|.*\.Helper|.*Updater|Uninstall.*)$' } |
            Where-Object { $_.BaseName -eq $name -or $_.BaseName -like "$name*" })
        if ($sub.Count -ge 1) { $exe = ($sub | Sort-Object { $_.FullName.Length } | Select-Object -First 1).FullName }
    }

    $target = $null; $runArgs = ''; $iconExe = $exe
    if ($ov.ShortcutTarget) {
        $target = if ([IO.Path]::IsPathRooted($ov.ShortcutTarget)) { $ov.ShortcutTarget } else { Join-Path $dir.FullName $ov.ShortcutTarget }
        if (-not (Test-Path -LiteralPath $target)) { $missed += "$name (ShortcutTarget $target not found)"; continue }
        if ($target -like '*.exe') { $iconExe = $target }
    } elseif (-not $exe) {
        $missed += "$name (no exe found)"; continue
    } elseif ($ov.OpenUrl) {
        $target = Write-AppReleaseLauncher -Target $dir.FullName -RepoName $name -Plan $plan -Override $ov
        if (-not $target) { $missed += "$name (its Release exe '$exeName' not found)"; continue }
    } else {
        $target = $exe
        $runArgs = (@($ov.ReleaseArgs | Where-Object { $_ -ne $null -and $_ -ne '' }) | ForEach-Object { Format-Arg $_ }) -join ' '
    }
    $apps += [pscustomobject]@{ Name = $name; Repo = $repo; Dir = $dir.FullName; Target = $target; Args = $runArgs; IconExe = $iconExe; Url = $ov.OpenUrl }
}

# Pass 2: stock icons - the .NET apphost's, Electron's and Unity's players', and any two apps share.
$stock = @{}
$refs = @(Get-ChildItem "$env:ProgramFiles\dotnet\packs\Microsoft.NETCore.App.Host.win-x64\*\runtimes\win-x64\native\apphost.exe" -ErrorAction SilentlyContinue) +
    @(Get-ChildItem "$env:ProgramFiles\Unity\Hub\Editor\*\Editor\Data\PlaybackEngines\windowsstandalonesupport\Variations\*\WindowsPlayer.exe" -ErrorAction SilentlyContinue) +
    @(Get-ChildItem "$Workspace\*\src\*\node_modules\electron\dist\electron.exe", "$Workspace\*\node_modules\electron\dist\electron.exe" -ErrorAction SilentlyContinue)
foreach ($r in $refs) { $h = Get-ExeIconHash $r.FullName; if ($h) { $stock[$h] = $true } }
foreach ($a in $apps) { $a | Add-Member Hash $(if ($a.IconExe) { Get-ExeIconHash $a.IconExe }) }
$apps | Where-Object Hash | Group-Object Hash | Where-Object Count -gt 1 | ForEach-Object { $stock[$_.Name] = $true }

Get-ChildItem $Folder -Filter *.lnk | Remove-Item
$made = @()
foreach ($a in $apps) {
    $iconLocation = "$($a.IconExe),0"; $iconFrom = 'exe'
    if (-not $a.Hash -or $stock.ContainsKey($a.Hash)) {
        $ico = Join-Path $a.Repo 'assets\icon.ico'
        if (-not (Test-Path -LiteralPath $ico)) {
            # A repo whose icon has its own name (assets\ideas.ico, assets\logo.ico) until it's embedded in the exe.
            $ico = Get-ChildItem (Join-Path $a.Repo 'assets') -Filter *.ico -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -ne 'M.ico' } |
                Sort-Object { if ($_.BaseName -like "*$(($a.Name -split '\.')[-1])*") { 0 } elseif ($_.BaseName -eq 'logo') { 1 } else { 2 } }, { $_.Name.Length } |
                Select-Object -First 1 -ExpandProperty FullName
        }
        if ($ico -and (Test-Path -LiteralPath $ico)) {
            $copy = Join-Path $IconFolder "$($a.Name).ico"; Copy-Item -LiteralPath $ico $copy -Force
            $iconLocation = "$copy,0"; $iconFrom = "assets\$(Split-Path -Leaf $ico)"
        } else { $iconFrom = 'exe (stock; no assets\icon.ico)' }
    }
    $lnk = $shell.CreateShortcut((Join-Path $Folder "$($a.Name).lnk"))
    $lnk.TargetPath = $a.Target
    $lnk.Arguments = $a.Args
    $lnk.WorkingDirectory = Split-Path -Parent $a.Target
    $lnk.IconLocation = $iconLocation
    $lnk.Description = if ($a.Url) { "$($a.Name) (Release, $AppsRoot) - opens $($a.Url)" } else { "$($a.Name) (Release, $AppsRoot)" }
    $lnk.Save()
    $made += [pscustomobject]@{ App = $a.Name; Target = ("$($a.Target.Substring($AppsRoot.Length + 1)) $($a.Args)").Trim(); Icon = $iconFrom }
}

# Website shortcuts (MAT-T715): plain Internet Shortcuts, opened in the default browser.
foreach ($site in $Websites.GetEnumerator()) {
    Set-Content -LiteralPath (Join-Path $Folder "$($site.Key).url") -Encoding ASCII -Value "[InternetShortcut]`r`nURL=$($site.Value)`r`n"
    $made += [pscustomobject]@{ App = $site.Key; Target = $site.Value; Icon = 'browser' }
}

# "MindAttic Tour" (AUTO-T91): the TourGroup on a loop, every app's and site's tour in turn, in its own console.
$agp = Join-Path $AppsRoot 'Auto.GamePlay\agp.exe'
if (Test-Path -LiteralPath $agp) {
    $tour = $shell.CreateShortcut((Join-Path $Folder 'MindAttic Tour.lnk'))
    $tour.TargetPath = $agp
    $tour.Arguments = 'tourgroup play --loop'
    $tour.WorkingDirectory = Split-Path -Parent $agp
    $agpIcon = Join-Path $IconFolder 'Auto.GamePlay.ico'
    $tour.IconLocation = if (Test-Path -LiteralPath $agpIcon) { "$agpIcon,0" } else { "$agp,0" }
    $tour.Description = 'Plays every MindAttic tour in turn, looping (Ctrl+Alt+End stops, Ctrl+Alt+PageDown skips)'
    $tour.Save()
    $made += [pscustomobject]@{ App = 'MindAttic Tour'; Target = 'Auto.GamePlay\agp.exe tourgroup play --loop'; Icon = 'Auto.GamePlay' }
}

# The one Desktop link: opens the folder of shortcuts.
$mIcon = Join-Path $Workspace 'MindAttic.Launcher\MindAttic.Launcher\M.ico'
if (Test-Path $mIcon) { Copy-Item $mIcon (Join-Path $IconFolder '_MindAttic.ico') -Force }
$desk = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Desktop')) 'MindAttic.lnk'))
$desk.TargetPath = $Folder
$desk.IconLocation = "$(Join-Path $IconFolder '_MindAttic.ico'),0"
$desk.Description = 'Every MindAttic program, game and web app (Release builds)'
$desk.Save()

$made | Sort-Object App | Format-Table -AutoSize | Out-String -Width 260
"made $($made.Count) shortcut(s) in $Folder"
if ($missed) { "not linked: $($missed -join '; ')" }
