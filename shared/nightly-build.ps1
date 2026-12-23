<#
.SYNOPSIS
  Builds every MindAttic repo (apps, libraries, mods and their test projects) and writes a morning report
  of what changed overnight and what builds, to the Desktop, opened in Notepad++ (MAT-T719).

.DESCRIPTION
  Run nightly by MindAttic.Scheduler (job MindAttic.NightlyBuild); run by hand any time.
  For every repo in docs\workspace-repos.json that is on disk:
    - What changed: commits since the HEAD the last run saw (state in %LOCALAPPDATA%\MindAttic\nightly-build),
      or the last 24 hours on a first run; uncommitted files; how far behind origin it is (after a fetch,
      which never touches the working tree).
    - Build: a .NET solution (.slnx/.sln, every test project included, plus any test project the solution
      leaves out), else package.json's build script, else Cargo.toml. Release configuration, so the
      deployed copies and Debug runs are untouched. Unity/Unreal projects need their editors and are listed,
      not built. Tests are built, never run (the workspace's test rule).
    - Deployed: for an app, whether <Release folder>\<repo> exists.
  The report is <Desktop>\MindAttic-Nightly-Build-<yyyy-MM-dd>.log. Exit code is the number of failed builds.

.EXAMPLE
  .\nightly-build.ps1                       # everything, then open the report
  .\nightly-build.ps1 -Repo MindAttic.Vault,Prose -NoOpen -NoFetch
#>
[CmdletBinding()]
param(
    [string[]]$Repo,          # only these repos (wildcards allowed)
    [switch]$NoOpen,          # don't open the report
    [switch]$NoFetch,         # don't git fetch
    [switch]$NoState,         # don't move the "last seen" HEADs forward (a dry look)
    [string]$OutFile,         # report path; default Desktop\MindAttic-Nightly-Build-<date>.log
    [int]$BuildTimeoutMinutes = 20,
    [int]$MaxCpu = 2,            # MSBuild nodes per build: this machine is short of RAM
    [double]$MinFreeGB = 2,      # wait for this much free RAM before each build ...
    [int]$RamWaitMinutes = 15    # ... at most this long, then skip the repo
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'paths.ps1')

$workspace = (Get-MindAtticWorkspace).TrimEnd('\')
$release   = (Get-MindAtticRelease).TrimEnd('\')
$registry  = Join-Path $workspace 'docs\workspace-repos.json'
$stateDir  = Join-Path $env:LOCALAPPDATA 'MindAttic\nightly-build'
$statePath = Join-Path $stateDir 'state.json'
$logDir    = Join-Path $stateDir 'logs'
New-Item -ItemType Directory -Force $logDir | Out-Null

$started = Get-Date
if (-not $OutFile) {
    $OutFile = Join-Path ([Environment]::GetFolderPath('Desktop')) ("MindAttic-Nightly-Build-{0:yyyy-MM-dd}.log" -f $started)
}

$state = @{ lastRun = $null; repos = @{} }
if (Test-Path $statePath) {
    try {
        $raw = Get-Content $statePath -Raw | ConvertFrom-Json
        $state.lastRun = $raw.lastRun
        foreach ($p in $raw.repos.PSObject.Properties) { $state.repos[$p.Name] = $p.Value }
    } catch { Write-Warning "state.json unreadable, starting fresh: $_" }
}

$repos = (Get-Content $registry -Raw | ConvertFrom-Json).Repos
$Repo = @($Repo | ForEach-Object { $_ -split ',' } | Where-Object { $_ })   # powershell.exe -File passes "A,B" as one string
if ($Repo) { $repos = $repos | Where-Object { $n = $_.Name; $Repo | Where-Object { $n -like $_ } } }

function Invoke-Logged([string]$Exe, [string[]]$ArgList, [string]$Dir, [string]$Log, [string]$StdinFile) {
    # Runs a build command with a time limit; returns its exit code (-1 on timeout).
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ($ArgList | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $psi.WorkingDirectory = $Dir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = [bool]$StdinFile
    try { $p = [System.Diagnostics.Process]::Start($psi) } catch {
        Add-Content $Log ("> $Exe " + $psi.Arguments + "`nerror: could not start ${Exe}: $($_.Exception.Message)")
        return -1
    }
    if ($StdinFile) { $bytes = [IO.File]::ReadAllBytes($StdinFile); $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length); $p.StandardInput.Close() }  # raw bytes: the writer would add a BOM
    $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($BuildTimeoutMinutes * 60000)) {
        # Windows PowerShell's Process.Kill ends only the root: cmd's npm or gradle children would run on.
        & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null
        try { if (-not $p.HasExited) { $p.Kill() } } catch { }
        Add-Content $Log "`n*** TIMED OUT after $BuildTimeoutMinutes minutes ***"
        return -1
    }
    $p.WaitForExit()
    Add-Content $Log ("> $Exe " + $psi.Arguments + "`n" + $out.Result + $err.Result)
    return $p.ExitCode
}

function Get-FreeGB { (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB }

function Get-ErrorLines([string]$Log) {
    if (-not (Test-Path $Log)) { return @() }
    $lines = Get-Content $Log
    $errs = $lines | Where-Object { $_ -match '(?i)\berror\b|ERR!|TIMED OUT|failed' -and $_ -notmatch '(?i)\b0 Error|warning' } |
        ForEach-Object { $_.Trim() } | Select-Object -Unique
    if (-not $errs) { $errs = $lines | Select-Object -Last 15 }
    # An MSBuild error line can run to thousands of characters; keep the start, which names the problem.
    return @($errs | Select-Object -First 25 | ForEach-Object { if ($_.Length -gt 400) { $_.Substring(0, 400) + ' ...' } else { $_ } })
}

function Get-DotnetTargets([string]$dir) {
    # The repo's solution(s) at the root, else one level down; plus test projects no solution names.
    $sln = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.sln', '.slnx' })
    if (-not $sln) {
        $sln = @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\.|^(node_modules|bin|obj|Library|Temp)$' } |
            ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.sln', '.slnx' } })
    }
    # Prefer .slnx over a same-named .sln.
    $sln = @($sln | Group-Object BaseName | ForEach-Object { ($_.Group | Sort-Object { $_.Extension -ne '.slnx' })[0] })
    $targets = @($sln | ForEach-Object FullName)
    $listed = ($sln | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }) -join "`n"
    if (-not $sln) {
        # No solution: build each top-level project (not ones nested under another project's folder).
        $proj = @(Get-ChildItem -LiteralPath $dir -Recurse -Depth 3 -Filter *.csproj -File -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\(bin|obj|node_modules|Library|Packages)\\' } |
            # Unity's generated projects (Sdk="Unity.Sdk") build only inside the editor.
            Where-Object { $_.Name -notlike '*.gen.csproj' -and (Get-Content -LiteralPath $_.FullName -Raw) -notmatch 'Sdk="Unity\.Sdk' })
        return @($proj | ForEach-Object FullName)
    }
    $tests = Get-ChildItem -LiteralPath $dir -Recurse -Depth 4 -Filter *.csproj -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\(bin|obj|node_modules|Library|Packages)\\' -and $_.BaseName -match '(?i)tests?$' -and $listed -notmatch [regex]::Escape($_.Name) }
    return @($targets + @($tests | ForEach-Object FullName))
}

$results = New-Object System.Collections.Generic.List[object]
$i = 0
foreach ($r in $repos) {
    $i++
    $name = $r.Name
    $dir = Join-Path $workspace $name
    Write-Host ("[{0}/{1}] {2}" -f $i, @($repos).Count, $name)
    $res = [ordered]@{ Name = $name; Kind = $r.Kind; Status = 'SKIP'; Note = ''; Errors = @(); Commits = @(); Dirty = 0; Behind = 0; Head = $null; Deployed = $null; Seconds = 0; Log = $null }
    if (-not (Test-Path -LiteralPath $dir)) { $res.Note = 'not on disk'; $results.Add([pscustomobject]$res); continue }

    # --- what changed ---
    if (Test-Path -LiteralPath (Join-Path $dir '.git')) {
        $res.Head = (git -C $dir rev-parse HEAD 2>$null)
        $prev = $state.repos[$name]
        # Typed: a one-item array out of `if` unrolls to a string, and @range would splat it letter by letter.
        [string[]]$range = if ($prev -and $prev.head -and $res.Head -and $prev.head -ne $res.Head -and (git -C $dir cat-file -t $prev.head 2>$null) -eq 'commit') { @("$($prev.head)..HEAD") }
                 elseif ($prev -and $prev.head -eq $res.Head) { $null }
                 else { @('--since=24.hours') }
        if ($range -and $res.Head) {
            $res.Commits = @(git -C $dir log @range --no-merges --format='%h %ad %an: %s' --date=format:'%m-%d %H:%M' 2>$null | Select-Object -First 40)
        }
        $res.Dirty = @(git -C $dir status --porcelain 2>$null).Count
        if (-not $NoFetch) {
            git -C $dir fetch --quiet 2>$null | Out-Null
            $b = git -C $dir rev-list --count 'HEAD..@{u}' 2>$null
            if ($b -match '^\d+$') { $res.Behind = [int]$b }
        }
    }

    # --- deployed copy ---
    if ($r.Kind -eq 'app') { $res.Deployed = Test-Path -LiteralPath (Join-Path $release $name) }

    # --- build (only with enough free RAM; the build servers are shut down after each repo) ---
    $waited = 0
    while ((Get-FreeGB) -lt $MinFreeGB -and $waited -lt $RamWaitMinutes) { Start-Sleep 60; $waited++ }
    if ((Get-FreeGB) -lt $MinFreeGB) {
        $res.Note = ('not built: under {0} GB RAM free for {1} minutes' -f $MinFreeGB, $RamWaitMinutes)
        $results.Add([pscustomobject]$res); continue
    }
    $log = Join-Path $logDir ("$name.log")
    Set-Content $log "Build of $name at $(Get-Date -Format s)"
    $res.Log = $log
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $codes = @()
    $steps = @()
    $dotnet = @(Get-DotnetTargets $dir)
    if ($r.Kind -in 'unity', 'unreal') {
        $res.Note = "$($r.Kind) project: needs the editor, not built"
    } else {
        if ($dotnet) {
            # A mod's build copies itself into the game (and Vortex's staging); send those copies to a sandbox.
            $modProps = @()
            if ($r.Kind -eq 'mod') {
                $sandbox = Join-Path $stateDir "mod-sandbox\$name"
                # GameDataDir stays: mods reference DLLs there. SkipEnableMod keeps a mod you disabled in the game disabled.
                $modProps = @("-p:ModInstallDir=$sandbox\install", "-p:VortexModsDir=$sandbox\vortex", "-p:SkipEnableMod=true")
            }
            foreach ($t in $dotnet) {
                $codes += Invoke-Logged 'dotnet' (@('build', $t, '-c', 'Release', '-nologo', '-v:minimal', '-clp:NoSummary', '-p:WarningLevel=0', '/nodeReuse:false', "-m:$MaxCpu") + $modProps) $dir $log
            }
            $steps += ($dotnet | ForEach-Object { Split-Path $_ -Leaf })
        }
        # npm: a package.json with a build script at the root, else one folder down (an Electron app's app\).
        $pkgs = @(Get-Item -LiteralPath (Join-Path $dir 'package.json') -ErrorAction SilentlyContinue)
        if (-not $pkgs) {
            $pkgs = @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\.|^(node_modules|bin|obj|build|dist|artifacts)$' } |
                ForEach-Object { Get-Item -LiteralPath (Join-Path $_.FullName 'package.json') -ErrorAction SilentlyContinue })
        }
        foreach ($pkg in $pkgs) {
            $json = try { Get-Content -LiteralPath $pkg.FullName -Raw | ConvertFrom-Json } catch { $null }
            if (-not ($json -and $json.scripts -and $json.scripts.build)) { continue }
            $pdir = $pkg.DirectoryName
            $ok = $true
            if (-not (Test-Path (Join-Path $pdir 'node_modules'))) {
                $c = Invoke-Logged 'cmd.exe' @('/c', $(if (Test-Path (Join-Path $pdir 'package-lock.json')) { 'npm ci' } else { 'npm install' })) $pdir $log
                $codes += $c; $ok = ($c -eq 0)
            }
            if ($ok) { $codes += Invoke-Logged 'cmd.exe' @('/c', 'npm run build') $pdir $log }
            $steps += 'npm run build' + $(if ($pdir -ne $dir) { " (" + (Split-Path $pdir -Leaf) + ")" } else { '' })
        }
        if (Test-Path -LiteralPath (Join-Path $dir 'Cargo.toml')) {
            $codes += Invoke-Logged 'cargo' @('build', '--release') $dir $log
            $steps += 'cargo build'
        }
        # Gradle (Android): a debug assemble, without leaving a daemon holding RAM.
        if (Test-Path -LiteralPath (Join-Path $dir 'gradlew.bat')) {
            $codes += Invoke-Logged 'cmd.exe' @('/c', ('"' + (Join-Path $dir 'gradlew.bat') + '" assembleDebug --no-daemon --console=plain -q')) $dir $log
            $steps += 'gradlew assembleDebug'
        }
        # Python: every .py must at least compile (a syntax check; nothing is run).
        $py = @(Get-ChildItem -LiteralPath $dir -Recurse -Depth 4 -Filter *.py -File -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\(\.git|\.venv|venv|node_modules|build|dist|site-packages|__pycache__|Library)\\' })
        if ($py -and -not $dotnet) {
            $list = Join-Path $logDir "$name.pyfiles.txt"
            [IO.File]::WriteAllLines($list, [string[]]($py | ForEach-Object FullName))
            $pyCheck = 'import py_compile,sys' + [char]10 + 'bad=0' + [char]10 + 'for f in open(sys.argv[1], encoding=''utf-8-sig''):' + [char]10 + '  f=f.strip()' + [char]10 + '  if not f: continue' + [char]10 + '  try: py_compile.compile(f, doraise=True)' + [char]10 + '  except Exception as e: bad+=1; print(''error:'', e)' + [char]10 + 'sys.exit(1 if bad else 0)'
            $pyFile = Join-Path $logDir 'py-check.py'; [IO.File]::WriteAllText($pyFile, $pyCheck)
            $codes += Invoke-Logged 'python' @('-X', 'utf8', $pyFile, $list) $dir $log
            $steps += "python compile ($($py.Count) files)"
        }
        $res.Note = if ($steps) { $steps -join ', ' } else { 'nothing to build' }
    }
    $res.Seconds = [int]$sw.Elapsed.TotalSeconds
    if ($dotnet) { dotnet build-server shutdown 2>$null | Out-Null }
    if ($codes.Count -gt 0) {
        $res.Status = if ($codes | Where-Object { $_ -ne 0 }) { 'FAIL' } else { 'PASS' }
        if ($res.Status -eq 'FAIL') { $res.Errors = Get-ErrorLines $log }
    }
    $results.Add([pscustomobject]$res)
    Write-Host ("    {0} {1}s {2}" -f $res.Status, $res.Seconds, $res.Note)
}

# Free the RAM the build servers hold.
dotnet build-server shutdown 2>$null | Out-Null

# --- report ---
$fail = @($results | Where-Object Status -eq 'FAIL')
$pass = @($results | Where-Object Status -eq 'PASS')
$skip = @($results | Where-Object Status -eq 'SKIP')
$changed = @($results | Where-Object { $_.Commits.Count -gt 0 })
$since = if ($state.lastRun) { "since the last run ($($state.lastRun))" } else { 'in the last 24 hours (first run)' }
$sb = New-Object System.Text.StringBuilder
function Line([string]$s = '') { [void]$sb.AppendLine($s) }
Line "MindAttic nightly build - $($started.ToString('dddd yyyy-MM-dd HH:mm')) on $env:COMPUTERNAME"
Line ("Took {0:hh\:mm\:ss}.  BUILDS: {1} passed, {2} FAILED, {3} not built.  CHANGED {4}: {5} repos, {6} commits." -f ((Get-Date) - $started), $pass.Count, $fail.Count, $skip.Count, $since, $changed.Count, ($changed | ForEach-Object { $_.Commits.Count } | Measure-Object -Sum).Sum)
Line ('=' * 100)
Line
Line "FAILED BUILDS ($($fail.Count))"
if (-not $fail) { Line '  none - everything that builds, built.' }
foreach ($f in $fail) {
    Line "  [$($f.Name)]  $($f.Note)   full log: $($f.Log)"
    foreach ($e in $f.Errors) { Line "      $e" }
    Line
}
Line
Line "WHAT CHANGED $($since.ToUpper())"
if (-not $changed) { Line '  no new commits.' }
foreach ($c in $changed) {
    Line "  [$($c.Name)]  $($c.Commits.Count) commit(s)  - build $($c.Status)"
    foreach ($m in $c.Commits) { Line "      $m" }
}
$behind = @($results | Where-Object { $_.Behind -gt 0 })
if ($behind) {
    Line
    Line 'BEHIND ORIGIN (pushed elsewhere, not pulled here; built as it is on disk)'
    foreach ($b in $behind) { Line ("  {0,-45} {1} commit(s) behind" -f $b.Name, $b.Behind) }
}
$dirty = @($results | Where-Object { $_.Dirty -gt 0 })
if ($dirty) {
    Line
    Line 'UNCOMMITTED WORK (built as it is on disk)'
    foreach ($d in $dirty) { Line ("  {0,-45} {1} file(s)" -f $d.Name, $d.Dirty) }
}
$undeployed = @($results | Where-Object { $_.Deployed -eq $false })
if ($undeployed) {
    Line
    Line "APPS WITH NO DEPLOYED COPY IN $release (run /release <repo>)"
    foreach ($u in $undeployed) { Line "  $($u.Name)" }
}
Line
Line 'EVERY REPO'
foreach ($x in $results | Sort-Object @{e={ @{FAIL=0;PASS=1;SKIP=2}[$_.Status] }}, Name) {
    Line ("  {0,-4}  {1,-45} {2,-8} {3,5}s  {4}" -f $x.Status, $x.Name, $x.Kind, $x.Seconds, $x.Note)
}
Set-Content -LiteralPath $OutFile -Value $sb.ToString() -Encoding utf8
Write-Host "Report: $OutFile"

# --- remember what was seen ---
if (-not $NoState) {
    foreach ($x in $results) { if ($x.Head) { $state.repos[$x.Name] = [pscustomobject]@{ head = $x.Head; status = $x.Status } } }
    $state.lastRun = $started.ToString('yyyy-MM-dd HH:mm')
    [pscustomobject]@{ lastRun = $state.lastRun; repos = [pscustomobject]$state.repos } | ConvertTo-Json -Depth 4 | Set-Content $statePath -Encoding utf8
}

if (-not $NoOpen) {
    $npp = @("$env:ProgramFiles\Notepad++\notepad++.exe", "${env:ProgramFiles(x86)}\Notepad++\notepad++.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($npp) { Start-Process $npp -ArgumentList "`"$OutFile`"" } else { Start-Process notepad.exe -ArgumentList "`"$OutFile`"" }
}
exit $fail.Count
