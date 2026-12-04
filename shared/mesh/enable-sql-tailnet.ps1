#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Lets the other machines in the mesh reach this PC's own SQL Server over the tailnet, so databases can stay
    local to this machine instead of moving to the shared server (MAT-T560).

.DESCRIPTION
    For the default instance (MSSQLSERVER) it:
      1. turns TCP/IP on, on the fixed port 1433 (no dynamic port, so SQL Browser stays off);
      2. adds one inbound firewall rule for TCP 1433 that only admits tailnet addresses (100.64.0.0/10);
      3. switches authentication to mixed mode (Windows and SQL logins), because peers aren't in a domain;
      4. restarts SQL Server, which briefly drops every app connected to it.
    The 'sa' login isn't touched, so it stays disabled. Peers sign in with their own per-machine SQL logins,
    which are created separately and never printed.
    Running it again changes nothing that is already set. -WhatIf only reports.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [int]$Port = 1433,
    [string]$TailnetRange = '100.64.0.0/10',
    [string]$RuleName = 'MindAttic-SQL-Tailnet'
)
$ErrorActionPreference = 'Stop'

$root = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'
$inst = Get-ChildItem $root | Where-Object PSChildName -match '^MSSQL\d+\.MSSQLSERVER$' | Sort-Object PSChildName | Select-Object -Last 1
if (-not $inst) { throw "No default SQL Server instance (MSSQLSERVER) under $root." }
$server = Join-Path $inst.PSPath 'MSSQLServer'
$tcp = Join-Path $server 'SuperSocketNetLib\Tcp'
$ipAll = Join-Path $tcp 'IPAll'

$changed = $false
function Set-Value($path, $name, $value) {
    $now = (Get-ItemProperty -LiteralPath $path -Name $name -ErrorAction SilentlyContinue).$name
    if ("$now" -ne "$value") {
        if ($PSCmdlet.ShouldProcess("$path\$name", "set to '$value' (was '$now')")) {
            Set-ItemProperty -LiteralPath $path -Name $name -Value $value
            Write-Output "set $name = '$value' (was '$now')"
            $script:changed = $true
        }
    } else { Write-Output "ok  $name = '$value'" }
}

Set-Value $tcp 'Enabled' 1
Set-Value $ipAll 'TcpPort' "$Port"
Set-Value $ipAll 'TcpDynamicPorts' ''
Set-Value $server 'LoginMode' 2

if (-not (Get-NetFirewallRule -Name $RuleName -ErrorAction SilentlyContinue)) {
    if ($PSCmdlet.ShouldProcess($RuleName, "allow inbound TCP $Port from $TailnetRange")) {
        New-NetFirewallRule -Name $RuleName -DisplayName "MindAttic SQL Server (tailnet only)" -Direction Inbound `
            -Protocol TCP -LocalPort $Port -RemoteAddress $TailnetRange -Action Allow -Profile Any | Out-Null
        Write-Output "firewall: added $RuleName (TCP $Port from $TailnetRange only)"
    }
} else { Write-Output "ok  firewall rule $RuleName" }

if ($changed -and $PSCmdlet.ShouldProcess('MSSQLSERVER', 'restart so the settings take effect')) {
    Write-Output 'restarting SQL Server (connected apps reconnect on their next query)...'
    Restart-Service -Name MSSQLSERVER -Force
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline -and -not (Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 500 }
}
# Services that stopped with the engine (SQL Agent) come back if they're set to start automatically.
Get-Service -Name 'SQLSERVERAGENT' -ErrorAction SilentlyContinue | Where-Object { $_.StartType -eq 'Automatic' -and $_.Status -ne 'Running' } | Start-Service

$listen = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue
if ($listen) { Write-Output "DONE: SQL Server listens on TCP $Port; only tailnet addresses get through the firewall." }
else { Write-Output "NOT LISTENING on TCP $Port yet: check SQL Server Configuration Manager and the SQL Server error log." }
