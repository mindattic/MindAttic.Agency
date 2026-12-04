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
    [string]$RuleName = 'MindAttic-SQL-Tailnet',
    # The rule admits traffic on Tailscale's own adapter only. An address range alone isn't enough: ISPs that use carrier-grade
    # NAT hand out 100.64.0.0/10 addresses on the ordinary network too (this rig's Ethernet is 100.72.x), so the range alone would
    # let the ISP's other customers reach SQL Server (MAT-T563).
    [string]$InterfaceAlias = 'Tailscale'
)
$ErrorActionPreference = 'Stop'

$root = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'
# The default instance's own key, as Windows records it (sorting key names as text would put MSSQL9 after MSSQL16).
$instId = (Get-ItemProperty -LiteralPath (Join-Path $root 'Instance Names\SQL') -Name 'MSSQLSERVER' -ErrorAction SilentlyContinue).MSSQLSERVER
if (-not $instId) { throw "No default SQL Server instance (MSSQLSERVER) under $root." }
$server = Join-Path (Join-Path $root $instId) 'MSSQLServer'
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
            -Protocol TCP -LocalPort $Port -RemoteAddress $TailnetRange -InterfaceAlias $InterfaceAlias -Action Allow -Profile Any | Out-Null
        Write-Output "firewall: added $RuleName (TCP $Port from $TailnetRange on $InterfaceAlias only)"
    }
} else {
    # An existing rule is corrected to this run's port and range, never just reported as ok.
    $rule = Get-NetFirewallRule -Name $RuleName
    $nowPort = ($rule | Get-NetFirewallPortFilter).LocalPort
    $nowAddr = @(($rule | Get-NetFirewallAddressFilter).RemoteAddress)
    # Windows reports a range with a dotted mask (100.64.0.0/255.192.0.0), so compare both spellings.
    $net, $bits = $TailnetRange -split '/'
    $maskForm = $TailnetRange
    if ($bits -match '^\d+$') {
        $all = [uint64]4294967295; $m = [uint32](($all -shl (32 - [int]$bits)) -band $all)
        $maskForm = "$net/" + (([BitConverter]::GetBytes($m))[3..0] -join '.')
    }
    $nowIf = @(($rule | Get-NetFirewallInterfaceFilter).InterfaceAlias)
    if ("$nowPort" -ne "$Port" -or $nowAddr.Count -ne 1 -or ($nowAddr[0] -ne $TailnetRange -and $nowAddr[0] -ne $maskForm) -or
        $nowIf.Count -ne 1 -or $nowIf[0] -ne $InterfaceAlias) {
        if ($PSCmdlet.ShouldProcess($RuleName, "set to TCP $Port from $TailnetRange on $InterfaceAlias (was $nowPort from $($nowAddr -join ',') on $($nowIf -join ','))")) {
            Set-NetFirewallRule -Name $RuleName -LocalPort $Port -RemoteAddress $TailnetRange -InterfaceAlias $InterfaceAlias
            Write-Output "firewall: corrected $RuleName to TCP $Port from $TailnetRange on $InterfaceAlias"
        }
    } else { Write-Output "ok  firewall rule $RuleName" }
}

# Restart when a setting changed, or when nothing listens yet (an earlier run set the values but its restart failed).
$listening = [bool](Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
if (($changed -or -not $listening) -and $PSCmdlet.ShouldProcess('MSSQLSERVER', 'restart so the settings take effect')) {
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
