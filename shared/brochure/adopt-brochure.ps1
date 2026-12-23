<#
.SYNOPSIS
    Switches one public MindAttic repo's GitHub Page to its brochure (HOUSE-LAW-14, MAT-T356).

.DESCRIPTION
    1. Writes the thin caller .github/workflows/docs.yml, which runs MindAttic.Agency's reusable
       brochure-pages.yml on pushes to main that touch the brochure or its images, weekly (so theme
       changes in Agency reach every repo), and on demand.
    2. Builds the brochure locally once (shared/brochure/build-brochure.ps1) so a bad
       .github/brochure.json fails here, not in CI. It refuses to adopt without one.
    3. Unless -SkipGitHub: turns Pages on with build_type=workflow and points the repo's homepage at
       the brochure. Private repos are refused: they get no Pages site.

    It does not commit: the change belongs to the repo's own ticket.

.EXAMPLE
    powershell -File shared\brochure\adopt-brochure.ps1 -Repo MindAttic.Psst
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Repo,
    [string]$Workspace,
    [string]$Owner = 'mindattic',
    [switch]$SkipGitHub
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here '..\paths.ps1')
if (-not $Workspace) { $Workspace = Get-MindAtticWorkspace }
$root = if ($Repo -notmatch '[\\/]' -and (Test-Path -LiteralPath (Join-Path $Workspace $Repo))) { Join-Path $Workspace $Repo }
        elseif (Test-Path -LiteralPath $Repo) { (Resolve-Path -LiteralPath $Repo).Path } else { Join-Path $Workspace $Repo }
if (-not (Test-Path -LiteralPath (Join-Path $root '.git'))) { throw "Not a repo: $root" }
$name = $null
try { $u = (git -C $root remote get-url origin 2>$null); if ($u) { $name = ($u.Trim() -replace '\.git$', '').TrimEnd('/').Split('/')[-1] } } catch { }
if (-not $name) { $name = Split-Path -Leaf $root }
$siteUrl = "https://$($Owner.ToLower()).github.io/$name/"

if (-not (Test-Path -LiteralPath (Join-Path $root '.github\brochure.json'))) {
    throw "$name has no .github/brochure.json; write it first (schema: shared/brochure/brochure.schema.json)."
}
& (Join-Path $here 'build-brochure.ps1') -Root $root -Repo $name -Owner $Owner -Out (Join-Path ([IO.Path]::GetTempPath()) "brochure-$name")

$caller = @'
# Publishes this repo's brochure (.github/brochure.json) to GitHub Pages. Full documentation lives on
# the MindAttic wiki. The generator and theme live once, in MindAttic.Agency; see HOUSE-LAW-14.
name: docs

on:
  push:
    branches: [main]
    paths: ['.github/**', 'docs/**', 'assets/**', 'artifacts/**', 'screenshots/**', 'media/**']
  schedule:
    - cron: '17 6 * * 1'
  workflow_dispatch:

permissions:
  contents: read
  pages: write
  id-token: write

jobs:
  docs:
    uses: mindattic/MindAttic.Agency/.github/workflows/brochure-pages.yml@main
'@
$callerPath = Join-Path $root '.github\workflows\docs.yml'
New-Item -ItemType Directory -Path (Split-Path -Parent $callerPath) -Force | Out-Null
[IO.File]::WriteAllText($callerPath, ($caller -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding $false))
Write-Host "[adopt] wrote .github/workflows/docs.yml"

if ($SkipGitHub) { return }
$vis = (gh repo view "$Owner/$name" --json visibility --jq .visibility)
if ($vis -ne 'PUBLIC') { throw "$name is ${vis}: private repos get no GitHub Pages site." }
# Windows PowerShell turns a native command's stderr into a terminating error under Stop; a 404 here
# just means Pages is off, so probe with Continue.
$ErrorActionPreference = 'Continue'
$null = gh api "repos/$Owner/$name/pages" 2>$null
$hasPages = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = 'Stop'
if (-not $hasPages) {
    gh api -X POST "repos/$Owner/$name/pages" -f build_type=workflow | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "[adopt] enabling GitHub Pages for $name failed (exit $LASTEXITCODE)" }
    Write-Host "[adopt] enabled GitHub Pages (workflow)"
} else {
    gh api -X PUT "repos/$Owner/$name/pages" -f build_type=workflow | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "[adopt] setting GitHub Pages to workflow builds for $name failed (exit $LASTEXITCODE)" }
}
gh repo edit "$Owner/$name" --homepage $siteUrl | Out-Null
if ($LASTEXITCODE -ne 0) { throw "[adopt] setting $name's homepage failed (exit $LASTEXITCODE)" }
Write-Host "[adopt] $name -> $siteUrl"
