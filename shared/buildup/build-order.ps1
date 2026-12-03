#Requires -Version 5.1
<#
.SYNOPSIS
    The build order (MAT-T484): forwards to `tickets order` (M.TIX-T553), which ranks every repo simplest first and writes
    <WorkspaceRoot>\docs\buildup\BUILD_ORDER.md and build-order.json (-OutDir writes them elsewhere).
    Method: mindattic-agent-standard/docs/build-up.md.
#>
[CmdletBinding()]
param(
    [string]$WorkspaceRoot = '',
    [string]$OutDir
)
if (-not $WorkspaceRoot) { . (Join-Path $PSScriptRoot '..\paths.ps1'); $WorkspaceRoot = Get-MindAtticWorkspace }
$cliArgs = @('order', '--root', $WorkspaceRoot)
if ($OutDir) { $cliArgs += @('--out', $OutDir) }
tickets @cliArgs
exit $LASTEXITCODE