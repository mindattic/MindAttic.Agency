#Requires -Version 5.1
<#
.SYNOPSIS
    The connective tissue (MAT-T484): forwards to `tickets membranes <repo>` (M.TIX-T551), which lists every open feature
    or epic with two or more parts and no `membrane` child; -Apply files a skeleton membrane story for each.
    Method: mindattic-agent-standard/docs/build-up.md.
.EXAMPLE
    powershell -File shared\buildup\membranes.ps1 -Repo KnowYourMech
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repo,
    [string]$WorkspaceRoot = 'D:\Projects\MindAttic',
    [switch]$Apply
)
$cliArgs = @('membranes', $Repo, '--root', $WorkspaceRoot)
if ($Apply) { $cliArgs += '--apply' }
tickets @cliArgs
exit $LASTEXITCODE