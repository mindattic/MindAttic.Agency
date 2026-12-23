[CmdletBinding()]
param(
  [string]$WorkspaceRoot,
  [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($WorkspaceRoot)) { $WorkspaceRoot = Split-Path -Parent $PSScriptRoot }
$WorkspaceRoot = [IO.Path]::GetFullPath($WorkspaceRoot).TrimEnd('\')

# commit-msg refuses a commit with no ticket ID; pre-commit/post-commit (MAT-T135) serialize commits per
# repo so two agents sharing one checkout never share .git/COMMIT_EDITMSG.
$hookNames = @(
  @{ Name = 'commit-msg';  Marker = '# mindattic-commit-msg' }
  @{ Name = 'pre-commit';  Marker = '# mindattic-commit-lock' }
  @{ Name = 'post-commit'; Marker = '# mindattic-commit-lock' }
)

$repos = @(Get-Item -LiteralPath $WorkspaceRoot) + @(Get-ChildItem -LiteralPath $WorkspaceRoot -Directory -Force) |
  Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') -PathType Container }

foreach ($repo in $repos) {
  $hooksPath = git -C $repo.FullName config --local --get core.hooksPath
  $hooksDir = if ($hooksPath) {
    if ([IO.Path]::IsPathRooted($hooksPath)) { $hooksPath } else { Join-Path $repo.FullName $hooksPath }
  } else { Join-Path $repo.FullName '.git\hooks' }

  foreach ($hook in $hookNames) {
    # The shim finds the workspace when it runs, from the repo's own .git (a linked worktree's common dir is the main
    # checkout's): the repo is a child of the workspace, or the workspace root repo itself. No absolute path, so a
    # tracked .githooks copy works on every machine whatever folder setup chose (MAT-T547). MindAttic.Agency's hook runs;
    # the old workspace copy's only where Agency isn't checked out (MAT-T815).
    $marker = $hook.Marker
    $shim = "#!/bin/sh`n$marker`n" +
      "d=`"`$(cd `"`$(git rev-parse --git-common-dir)/..`" && pwd)`"`n" +
      "p=`"`$(dirname `"`$d`")`"`n" +
      "for s in `"`$d/MindAttic.Agency`" `"`$p/MindAttic.Agency`" `"`$d/mindattic-agent-standard`" `"`$p/mindattic-agent-standard`"; do`n" +
      "  [ -f `"`$s/shared/hooks/$($hook.Name)`" ] && exec sh `"`$s/shared/hooks/$($hook.Name)`" `"`$@`"`n" +
      "done`n" +
      "echo `"$($hook.Name): the shared hook isn't there; clone MindAttic.Agency into the workspace`" >&2`n" +
      "exit 1`n"
    $target = Join-Path $hooksDir $hook.Name

    if ((Test-Path -LiteralPath $target) -and -not ((Get-Content -LiteralPath $target -Raw) -match [regex]::Escape($marker))) {
      Write-Output "skipped $($repo.Name): it has its own $($hook.Name) hook ($target)"
      continue
    }
    if ((Test-Path -LiteralPath $target) -and (Get-Content -LiteralPath $target -Raw) -eq $shim) { continue }
    if ($WhatIf) { Write-Output "would install $target"; continue }
    New-Item -ItemType Directory -Path $hooksDir -Force | Out-Null
    [IO.File]::WriteAllText($target, $shim, [Text.UTF8Encoding]::new($false))
    $tracked = if ($hooksPath) { ' (tracked in the repo: commit it under its own ticket)' } else { '' }
    Write-Output "installed $target$tracked"
  }
}
exit 0
