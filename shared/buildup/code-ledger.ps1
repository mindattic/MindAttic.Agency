#Requires -Version 5.1
<#
.SYNOPSIS
    The comb (MAT-T484): forwards to `tickets ledger <repo>` (M.TIX-T552), which writes <repo>\docs\CODE_LEDGER.md, every
    tracked source file and the seated ticket that accounts for it. -Json prints the rows; -Check exits 1 below 100%;
    -Out writes the ledger elsewhere for a dry run. Method: mindattic-agent-standard/docs/build-up.md.
.EXAMPLE
    powershell -File shared\buildup\code-ledger.ps1 -Repo KnowYourMech
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repo,
    [string]$WorkspaceRoot = '',
    [switch]$Json,
    [switch]$Check,
    [string]$Out
)
if (-not $WorkspaceRoot) { . (Join-Path $PSScriptRoot '..\paths.ps1'); $WorkspaceRoot = Get-MindAtticWorkspace }
$cliArgs = @('ledger', $Repo, '--root', $WorkspaceRoot)
if ($Json) { $cliArgs += '--json' }
if ($Check) { $cliArgs += '--check' }
if ($Out) { $cliArgs += @('--out', $Out) }
tickets @cliArgs
exit $LASTEXITCODE