<#
.SYNOPSIS
Installs SQL Server 2025 CU11 (with its December 2026 security update) on the local instance (MAT-T676).

.DESCRIPTION
Downloads KB5133577 (build 17.0.5075.4) to R:, checks its hash and Microsoft signature, stops the
scheduled tasks, services and processes that hold connections, patches the instance, restarts SQL
Server and what was stopped, and prints ProductUpdateLevel and every database's state.

Run it in an elevated PowerShell. -WhatIf prints the steps and changes nothing (no elevation needed).

.EXAMPLE
.\Install-SqlCu.ps1 -WhatIf
.EXAMPLE
.\Install-SqlCu.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Instance = 'MSSQLSERVER',
    [string]$DownloadDir = 'R:\Installers\SqlServer2025'
)

$ErrorActionPreference = 'Stop'
# Autoloading it under -WhatIf would print a "Set Alias" line for each of its aliases.
& { $WhatIfPreference = $false; Import-Module CimCmdlets }

$url = 'https://download.microsoft.com/download/8fb7a2f6-0a15-49a6-a8f4-a14f10d519b7/SQLServer2025-KB5133577-x64.exe'
$sha256 = 'FE3A12B00C302EEAE4A6785137B16DA0ABBBC5730775FF238AE97B4EE1361DF6'
$build = [version]'17.0.5075.4'
$installer = Join-Path $DownloadDir (Split-Path $url -Leaf)

$server = 'localhost'
$agentService = 'SQLSERVERAGENT'
if ($Instance -ne 'MSSQLSERVER') {
    $server = "localhost\$Instance"
    $agentService = "SQLAgent`$$Instance"
    $sqlService = "MSSQL`$$Instance"
} else {
    $sqlService = 'MSSQLSERVER'
}

# Scheduled tasks and processes of ours that connect to SQL Server. TermHost and the CLIs it hosts are
# left running: they only lose their connections while the instance is down.
$taskPatterns = 'Sql.*', 'Tickets.*', 'Orchestrator.*', 'Prose.*', 'MindAttic.NightlyBuild',
    'MindAttic.*.Wiki.Sync', 'MindAttic Orchestrator Autostart'
$processNames = 'MindAttic.Orchestrator.Daemon', 'MindAttic.Orchestrator.Wpf', 'MindAttic.Orchestrator.Gateway',
    'MindAttic.Orchestrator.ChatHost', 'MindAttic.Orchestrator.UiHost', 'Prose.Mcp'
$protectedNames = 'MindAttic.Orchestrator.TermHost', 'claude', 'WindowsTerminal', 'conhost', 'powershell', 'pwsh'
# A stopped process comes back through its task; the rest are respawned by whatever uses them.
$restartTasks = @{
    'MindAttic.Orchestrator.Daemon' = 'Orchestrator.Daemon'
    'MindAttic.Orchestrator.Wpf'    = 'MindAttic Orchestrator Autostart'
}

function Invoke-Sql([string]$Query) {
    $out = & sqlcmd -S $server -E -C -b -l 15 -h -1 -W -s '|' -Q "SET NOCOUNT ON; $Query"
    if ($LASTEXITCODE -ne 0) { throw "sqlcmd failed ($LASTEXITCODE): $($out -join ' ')" }
    $out | Where-Object { $_ }
}

function Show-SqlState([string]$Title) {
    Write-Host "`n== $Title =="
    Write-Host ('ProductUpdateLevel: ' + (Invoke-Sql "SELECT ISNULL(CONVERT(nvarchar(30), SERVERPROPERTY('ProductUpdateLevel')), 'RTM')"))
    Write-Host ('ProductVersion:     ' + (Invoke-Sql "SELECT CONVERT(nvarchar(30), SERVERPROPERTY('ProductVersion'))"))
    Invoke-Sql "SELECT name, state_desc FROM sys.databases ORDER BY name" | ForEach-Object {
        $name, $state = $_ -split '\|'
        Write-Host ('  {0,-60} {1}' -f $name, $state)
    }
}

# Processes on this machine with an open session, so a holder missing from $processNames is stopped too.
function Get-SessionProcess {
    $ids = Invoke-Sql "SELECT DISTINCT host_process_id FROM sys.dm_exec_sessions WHERE is_user_process = 1 AND session_id <> @@SPID AND host_name = CONVERT(nvarchar(128), SERVERPROPERTY('MachineName')) AND host_process_id IS NOT NULL"
    $mine = @()
    $id = $PID
    while ($id -and $mine -notcontains $id) {
        $mine += $id
        $id = (Get-CimInstance Win32_Process -Filter "ProcessId = $id").ParentProcessId
    }
    foreach ($holder in $ids) {
        $p = Get-Process -Id ([int]$holder) -ErrorAction SilentlyContinue
        if ($p -and $mine -notcontains $p.Id -and $protectedNames -notcontains $p.ProcessName) { $p }
    }
}

if (-not $WhatIfPreference) {
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this in an elevated PowerShell (Run as administrator), or use -WhatIf for a dry run.'
    }
}

Show-SqlState 'Before'
$current = [version](Invoke-Sql "SELECT CONVERT(nvarchar(30), SERVERPROPERTY('ProductVersion'))")
if ($current -ge $build) {
    Write-Host "`nAlready at $current; nothing to install."
    return
}

Write-Host "`n== Step 1: download to $installer =="
if ((Test-Path $installer) -and (Get-FileHash $installer -Algorithm SHA256).Hash -eq $sha256) {
    Write-Host 'Already downloaded; the hash matches.'
} elseif ($PSCmdlet.ShouldProcess($installer, "Download $url (427 MB)")) {
    New-Item -ItemType Directory -Force $DownloadDir | Out-Null
    & curl.exe -fL --retry 3 -o "$installer.partial" $url
    if ($LASTEXITCODE -ne 0) { throw "Download failed (curl exit $LASTEXITCODE)." }
    Move-Item -Force "$installer.partial" $installer
}
if (-not $WhatIfPreference) {
    $hash = (Get-FileHash $installer -Algorithm SHA256).Hash
    if ($hash -ne $sha256) { throw "SHA256 mismatch for ${installer}: $hash. Delete it and run again." }
    $signature = Get-AuthenticodeSignature $installer
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw "$installer is not validly signed by Microsoft ($($signature.Status))."
    }
}

Write-Host "`n== Step 2: stop what holds connections =="
$tasks = @(Get-ScheduledTask | Where-Object {
    $name = $_.TaskName
    $_.State -ne 'Disabled' -and @($taskPatterns | Where-Object { $name -like $_ }).Count -gt 0
})
$runningTasks = @($tasks | Where-Object { $_.State -eq 'Running' })
$stoppedNames = @()
$agentWasRunning = (Get-Service $agentService -ErrorAction SilentlyContinue).Status -eq 'Running'
$exitCode = $null

try {
    foreach ($task in $tasks) {
        if ($PSCmdlet.ShouldProcess($task.TaskName, "Disable scheduled task ($($task.State))")) {
            $task | Disable-ScheduledTask | Out-Null
            $task | Stop-ScheduledTask
        }
    }
    if ($agentWasRunning -and $PSCmdlet.ShouldProcess($agentService, 'Stop service')) {
        Stop-Service $agentService
    }
    $holders = @(Get-Process -Name $processNames -ErrorAction SilentlyContinue) + @(Get-SessionProcess) |
        Sort-Object Id -Unique
    foreach ($process in $holders) {
        if ($PSCmdlet.ShouldProcess("$($process.ProcessName) (pid $($process.Id))", 'Stop process')) {
            $stoppedNames += $process.ProcessName
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        }
    }

    Write-Host "`n== Step 3: install =="
    $setupArgs = '/qs', '/IAcceptSQLServerLicenseTerms', '/Action=Patch', "/InstanceName=$Instance"
    if ($PSCmdlet.ShouldProcess($Instance, "$installer $($setupArgs -join ' ')")) {
        $exitCode = (Start-Process $installer -ArgumentList $setupArgs -Wait -PassThru).ExitCode
        if ($exitCode -notin 0, 3010) {
            throw "Setup exited with $exitCode. See %ProgramFiles%\Microsoft SQL Server\170\Setup Bootstrap\Log\Summary.txt."
        }
    }
} finally {
    Write-Host "`n== Step 4: restart =="
    if ($PSCmdlet.ShouldProcess($sqlService, 'Restart service')) {
        # A failure here must not leave the tasks below disabled.
        try { Restart-Service $sqlService -Force } catch { Write-Warning "$sqlService did not restart: $_" }
    }
    if ($agentWasRunning -and $PSCmdlet.ShouldProcess($agentService, 'Start service')) {
        try { Start-Service $agentService } catch { Write-Warning "$agentService did not start: $_" }
    }
    foreach ($task in $tasks) {
        if ($PSCmdlet.ShouldProcess($task.TaskName, 'Enable scheduled task')) {
            $task | Enable-ScheduledTask | Out-Null
        }
    }
    $toStart = @($runningTasks.TaskName) + @($stoppedNames | ForEach-Object { $restartTasks[$_] }) |
        Where-Object { $_ } | Sort-Object -Unique
    if ($WhatIfPreference) {
        # Nothing was stopped, so name what a real run would start again.
        $toStart = @($runningTasks.TaskName) +
            @(Get-Process -Name $processNames -ErrorAction SilentlyContinue | ForEach-Object { $restartTasks[$_.ProcessName] }) |
            Where-Object { $_ } | Sort-Object -Unique
    }
    foreach ($name in $toStart) {
        if ($PSCmdlet.ShouldProcess($name, 'Start scheduled task')) {
            Start-ScheduledTask -TaskName $name
        }
    }
}

Write-Host "`n== Step 5: report =="
if ($PSCmdlet.ShouldProcess($server, "Wait for the databases, then print SERVERPROPERTY('ProductUpdateLevel') and every database's state")) {
    # The patch's upgrade scripts run on first start and refuse logins until they finish.
    $deadline = (Get-Date).AddMinutes(10)
    do {
        try {
            $pending = [int](Invoke-Sql "SELECT COUNT(*) FROM sys.databases WHERE state_desc = 'RECOVERING'")
        } catch {
            $pending = -1
        }
        if ($pending -ne 0) { Start-Sleep -Seconds 5 }
    } while ($pending -ne 0 -and (Get-Date) -lt $deadline)
    Show-SqlState 'After'
    if ($exitCode -eq 3010) { Write-Warning 'Setup asks for a reboot (exit 3010). Reboot, then check the states again.' }
}
