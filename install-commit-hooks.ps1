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
    $shared = Join-Path $WorkspaceRoot "mindattic-agent-standard\shared\hooks\$($hook.Name)"
    $sharedSh = $shared -replace '\\','/'
    $marker = $hook.Marker
    $shim = "#!/bin/sh`n$marker`nexec sh `"$sharedSh`" `"`$@`"`n"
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
