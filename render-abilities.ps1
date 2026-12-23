#Requires -Version 5.1
<#
.SYNOPSIS
    Renders the portable ability catalog (shared/abilities/*.md) into every CLI's own native
    command/skill convention (MAT-T95, a child of MAT-T93).

.DESCRIPTION
    shared/abilities/*.md is now the one source of truth for MindAttic's portable slash
    commands ("abilities"): plain Markdown with minimal YAML-ish frontmatter (name, description,
    argument-hint, claude-only true|false, optional aliases, and Claude-only passthrough fields
    for things that must round-trip exactly - claude-allowed-tools, claude-disable-model-invocation,
    claude-no-frontmatter). shared/commands/*.md is now a RENDER TARGET for Claude, not a source:
    don't hand-edit it any more - edit shared/abilities/*.md and re-run this script.

    What gets rendered where, and why:

    - Claude (always - it is every ability's one real, working home, claude-only or not):
      writes shared/commands/<name>.md (and one copy per alias) in Claude's own frontmatter
      shape, then copies any that changed into $GlobalClaudeRoot\commands - MD5-compared and
      backed up first, the same approach share-scripts.ps1 already uses for the handful of files
      it manages. The `member-contact` ability is templated, not a literal file: it is rendered
      by the existing shared\member-commands.ps1 generator (unchanged), which this script just
      makes sure still runs.

    - Codex: no custom `/name args` slash-command PARSER is confirmed for Codex CLI - checked
      empirically (`codex --help`, `codex mcp --help` list no such option; Codex's own
      extensibility is a plugin marketplace (`codex plugin ...`), and a plugin's manifest
      (`.codex-plugin/plugin.json`) only ever wraps the same three primitives: `skills` (model-
      interpreted by description match, not harness-dispatched), `hooks` (lifecycle events, not
      user commands) and `mcpServers` (real tool calls, but still invoked at the model's
      judgment, never a literal user-typed `/name` the harness parses deterministically the way
      Claude Code's own command files are). MAT-T98 built nothing as a plugin because of this:
      a plugin would only be packaging overhead (marketplace.json, versioning, interface
      metadata) around a mechanism already reachable directly (see next point) - the ticket's own
      "don't force a heavyweight MCP-server plugin for marginal gain" guidance applies.
      **CORRECTION (MAT-T98, supersedes MAT-T95's assumption above):** `$CODEX_HOME\skills` is
      NOT limited to the internal `.system` cache - a plain `skills\<name>\SKILL.md` dropped
      there directly (no plugin, no marketplace registration) IS auto-discovered and invoked,
      confirmed empirically with an isolated scratch CODEX_HOME: a probe skill's description
      ("use this whenever the user says 'run the probe'") was matched by a live `codex exec`
      prompt, and Codex read the file itself (via its own exec/shell tool) and followed it. This
      is the SAME shape and SAME tier of mechanism Kimi/agy already use below (model-interpreted
      from a description, not a deterministic slash parser), but it is strictly better than
      dumping the whole catalog into AGENTS.md as constant-cost inline text: it is selectively
      surfaced per-skill and costs nothing in context until matched. So abilities are now
      rendered BOTH ways: into `$CODEX_HOME\skills\<name>\SKILL.md` (mirroring the Kimi/agy
      branches exactly - this is the real, working mechanism) AND into the single
      `shared\codex-command-catalog.md` file referenced from AGENTS.md (kept as a human-readable
      index of what exists and what's unavailable, and as the fallback for a Codex install old
      enough that host skill discovery isn't present). Neither one is a true native "/name"
      command parser; that still does not exist on Codex today. Claude-only abilities carrying a
      `codex-equivalent`/`codex-equivalent-note` field (see shared/abilities/allocate.md,
      research.md, member-contact.md) get that caveat rendered into the catalog instead of a flat
      "unavailable" - a confirmed-possible, honestly-caveated path, never silently wired in as
      production-ready. This script does NOT edit AGENTS.md's one-line pointer to the catalog
      (left for a later pass, same as MAT-T95 left it).

    - Kimi: confirmed via Kimi's own docs (https://moonshotai.github.io/kimi-code/, Customization
      > Skills) that it auto-discovers user-level skills at $KIMI_CODE_HOME\skills (defaults to
      ~/.kimi-code/skills) and ~/.agents/skills, directory-per-skill with a SKILL.md whose
      frontmatter requires name + description - the same shape Claude's own Skill tool uses.
      Portable abilities are rendered to ~/.kimi-code/skills/<name>/SKILL.md; claude-only
      abilities are skipped (they would not function there). CONFIRMED-WORKING FROM SOURCE
      (MAT-T98, 2026-11-06 - reading the bundled JS inside Kimi Code's own executable,
      ~/.kimi-code/bin/kimi.exe, the same binary-analysis technique MAT-T100 used on codex.exe):
      Kimi genuinely substitutes `$ARGUMENTS` (plus `$ARGUMENTS[N]`, `$1`, and named `$NAME`
      placeholders declared via an `arguments:` frontmatter field) with a real argument string
      before the model ever sees the skill body - this is NOT the same architecture as agy below.
      The call path is `renderSkillPrompt(skill, rawArgs)` ->
      `expandSkillParameters(skill.content, rawArgs, {...})`, which does a literal
      `body.replaceAll("$ARGUMENTS", args)` (and appends a trailing `ARGUMENTS: <args>` line if the
      body has no placeholder at all); Kimi's own in-binary docstring says this placeholder syntax
      "is modelled after common conventions" - i.e. deliberately Claude-slash-command-compatible.
      `rawArgs` comes from whatever text follows an explicit `/name args` invocation, or from an
      explicit `args` string the model supplies when it chooses to invoke a skill on its own (the
      model-facing tool schema explicitly instructs it to pass the relevant text and "omit it only
      when there is nothing to pass"). So the rendered body keeps `$ARGUMENTS` literal, exactly like
      the Claude branch above - no rewrite needed or applied here.

    - agy: confirmed by MAT-T96 by actually running `agy -p "..."` once in a throwaway scratch
      directory and inspecting what appeared on disk. agy (Google Antigravity CLI) is NOT at
      `~/.agy`/`~/.antigravity` (neither exists) - its real machine-wide customization root is
      **`~/.gemini/config/`** (agy's own built-in docs call this "Global Configuration
      (Machine-Local)"; it's the same root that already holds `mcp_config.json`). Skills there
      follow the identical shape Kimi uses: `skills/<name>/SKILL.md` with `name` + `description`
      frontmatter - confirmed live (a throwaway probe skill with a secret-phrase instruction was
      picked up and triggered by a matching `agy -p` prompt). So portable (non claude-only, non
      template) abilities are rendered to `~/.gemini/config/skills/<name>/SKILL.md`, exactly like
      the Kimi branch below. CONFIRMED (MAT-T98) by directly testing a disposable probe skill
      against `agy -p`: `$ARGUMENTS` in the rendered body is NOT substituted by any harness before
      the model sees it - a probe skill asked to quote its own instruction text verbatim reported
      the literal five characters `$ARGUMENTS` still present, unreplaced, in its own context. A
      separate probe did correctly pick up the user's typed argument text, but only because the
      model read it directly out of the user's own conversational message (agy's skills are
      model-activated from their description, not invoked as an explicit `/name args` the way
      Claude commands are - there is no slash-command parser to substitute anything). So
      `$ARGUMENTS` is rewritten to plain-English guidance in the rendered body instead of being
      left as dead, never-substituted text.

    ROLES (M.ORCH-T1930, roadmap Phase 1 of M.ORCH-T1740): shared/roles/<role>.md is the one
    source of truth for MindAttic's subagent roles (planner, reviewer, ...), in ECC-style
    frontmatter - the same flat, one-value-per-line shape abilities use (the # notes below are
    for this help only; the parser does not strip comments):

        ---
        name: reviewer                  # required; lowercase-hyphenated, must equal the file name
        description: Reviews a diff ... # required; what the role is for and when to pick it
        tools: [Read, Grep, Glob]       # optional; omitted = every tool the CLI has. A read-only
                                        #   role (every reviewer) is read-only by this list alone
        model: sonnet                   # optional; inherit|sonnet|opus|haiku|fable (default inherit)
        effort: medium                  # optional; low|medium|high|xhigh|max (default: the CLI's)
        ---
        <body: the role's system prompt, plain Markdown>

    shared/roles/README.md documents this and is not a role. A file that breaks the format is
    skipped with a warning naming what's wrong, so one bad role never blocks the rest of a render.

    - Claude: each role renders to $GlobalClaudeRoot\agents\<role>.md (Claude Code's own subagent
      definition shape: name, description, comma-separated tools, model, effort, then the body as
      the system prompt), MD5-compared and backed up before an overwrite, same as commands.
      Every login already shares that folder: the Orchestrator links each login's agents\ to it
      (AccountDirs.SharedDirectories), exactly as it does commands\.
    - Codex, Kimi, agy: no subagent-definition folder is confirmed for any of them yet, so roles
      are not rendered there (said once per run) - add a branch here once one is confirmed live,
      the way MAT-T98 confirmed each CLI's skills folder.

.PARAMETER WorkspaceRoot
    The MindAttic workspace root. Defaults to this script's own parent's parent, same convention
    install.ps1/share-scripts.ps1 use.

.PARAMETER GlobalClaudeRoot
    Claude Code's global config folder. Defaults to ~/.claude.

.PARAMETER KimiHome
    Kimi Code's config folder ($KIMI_CODE_HOME). Defaults to ~/.kimi-code. Rendering into it
    no-ops (with a message) if this folder doesn't exist.

.PARAMETER AgyHome
    agy's (Google Antigravity CLI) global customization root. Defaults to ~/.gemini/config
    (confirmed by MAT-T96 - NOT ~/.agy, which doesn't exist). Rendering into it no-ops (with a
    message) if this folder doesn't exist.

.PARAMETER CodexHome
    Codex CLI's config/data home ($CODEX_HOME). Defaults to ~/.codex. Portable (non claude-only)
    abilities are rendered to $CodexHome\skills\<name>\SKILL.md - CONFIRMED-WORKING (MAT-T98): a
    plain skill folder dropped directly there (no plugin, no marketplace) is auto-discovered and
    invoked by Codex, correcting MAT-T95's assumption that this path only holds an internal
    `.system` cache. Rendering into it no-ops (with a message) if this folder doesn't exist.

.PARAMETER WhatIf
    Report what would change; change nothing.
#>
[CmdletBinding()]
param(
    [string]$WorkspaceRoot,
    [string]$GlobalClaudeRoot = "$env:USERPROFILE\.claude",
    [string]$KimiHome = "$env:USERPROFILE\.kimi-code",
    [string]$AgyHome = "$env:USERPROFILE\.gemini\config",
    [string]$CodexHome = "$env:USERPROFILE\.codex",
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($WorkspaceRoot)) { $WorkspaceRoot = Split-Path -Parent $PSScriptRoot }
$abilitiesDir = Join-Path $PSScriptRoot 'shared\abilities'
$commandsDir = Join-Path $PSScriptRoot 'shared\commands'
$rolesDir = Join-Path $PSScriptRoot 'shared\roles'
$utf8 = New-Object System.Text.UTF8Encoding $false
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Get-Md5([string]$path) { (Get-FileHash -LiteralPath $path -Algorithm MD5).Hash.ToLowerInvariant() }

# ── agy has no harness that substitutes $ARGUMENTS (Kimi is different - see its own branch below) ──
# CONFIRMED (MAT-T98, direct test against agy): a rendered skill's literal `$ARGUMENTS` token is
# NOT substituted before the model sees it - a probe skill asked to quote its own instruction text
# verbatim reported the five characters "$ARGUMENTS" still present, unreplaced, in its own context.
# A separate probe did correctly answer using the user's typed argument text - but only because the
# model read it directly out of the user's own conversational message, not because the placeholder
# was filled in. Leaving a literal, never-substituted `$ARGUMENTS` token in a rendered skill body is
# useless noise for agy, so it's rewritten to plain-English guidance instead. NOTE (MAT-T98,
# 2026-11-06): Kimi was previously assumed to share this same no-substitution architecture "by
# analogy" - that assumption was wrong. Reading Kimi Code's own bundled JS source
# (~/.kimi-code/bin/kimi.exe) found a real `expandSkillParameters`/`renderSkillPrompt` substitution
# path that does replace `$ARGUMENTS` with real argument text, so Kimi's own branch below does NOT
# use this rewrite - only agy does.
$agyArgNote = 'Note: this skill is activated by the model matching its description to the ' +
    'conversation, not by a slash-command harness - nothing here is pre-filled for you. Wherever ' +
    "this skill's text below refers to 'the rest of the user's own message', read it yourself " +
    'directly from what the user actually typed in this conversation.'
function ConvertTo-AgyModelActivatedText([string]$text) {
    return $text.Replace('$ARGUMENTS', "the rest of the user's own message")
}

# ── Parse a shared/abilities/<name>.md file into a structured object ────────────────────────────
# Not full YAML - just enough for this flat, one-value-per-line frontmatter shape.
function Read-FrontmatterFile {
    param([System.IO.FileInfo]$File, [string]$Kind)
    $text = [IO.File]::ReadAllText($File.FullName)
    if ($text -notmatch '(?s)^---\r?\n(.*?)\r?\n---\r?\n(.*)$') {
        throw "$Kind file has no frontmatter: $($File.FullName)"
    }
    $fmText = $Matches[1]
    $body = $Matches[2] -replace '^(\r?\n)+', ''
    $fm = [ordered]@{}
    foreach ($line in ($fmText -split '\r?\n')) {
        if ($line -notmatch '^([A-Za-z0-9_-]+):\s*(.*)$') { continue }
        $key = $Matches[1]; $val = $Matches[2].Trim()
        if ($val -match '^\[(.*)\]$') {
            $fm[$key] = @($Matches[1] -split ',\s*' | ForEach-Object { $_.Trim().Trim("'").Trim('"') } | Where-Object { $_ })
        } elseif ($val -match '^"(.*)"$') {
            # Undo the YAML double-quote escapes, so rendering escapes once, not twice (MAT-T558).
            $fm[$key] = $Matches[1] -replace '\\(["\\])', '$1'
        } else {
            $fm[$key] = $val
        }
    }
    return @{ Frontmatter = $fm; Body = $body }
}

function Read-Ability {
    param([System.IO.FileInfo]$File)
    $parsed = Read-FrontmatterFile -File $File -Kind 'ability'
    $fm = $parsed.Frontmatter
    $body = $parsed.Body
    [pscustomobject]@{
        File                         = $File
        Name                         = [string]$fm['name']
        Description                  = [string]$fm['description']
        ArgumentHint                 = if ($fm.Contains('argument-hint')) { [string]$fm['argument-hint'] } else { $null }
        ClaudeOnly                   = ("$($fm['claude-only'])" -eq 'true')
        ClaudeOnlyReason             = if ($fm.Contains('claude-only-reason')) { [string]$fm['claude-only-reason'] } else { 'depends on a Claude-only mechanism' }
        Aliases                      = if ($fm.Contains('aliases')) { @($fm['aliases']) } else { @() }
        ClaudeAllowedTools           = if ($fm.Contains('claude-allowed-tools')) { [string]$fm['claude-allowed-tools'] } else { $null }
        ClaudeDisableModelInvocation = ("$($fm['claude-disable-model-invocation'])" -eq 'true')
        ClaudeNoFrontmatter          = ("$($fm['claude-no-frontmatter'])" -eq 'true')
        Template                     = ("$($fm['template'])" -eq 'true')
        CodexEquivalent              = if ($fm.Contains('codex-equivalent')) { [string]$fm['codex-equivalent'] } else { $null }
        CodexEquivalentNote          = if ($fm.Contains('codex-equivalent-note')) { [string]$fm['codex-equivalent-note'] } else { $null }
        Body                         = $body
    }
}

$abilities = @(Get-ChildItem -LiteralPath $abilitiesDir -Filter '*.md' -File | ForEach-Object { Read-Ability -File $_ } | Sort-Object Name)
Write-Output "render-abilities: read $($abilities.Count) abilities from $abilitiesDir"

# =================================================================================================
# Claude: regenerate shared/commands/<name>.md (and one per alias), then sync into ~/.claude/commands
# =================================================================================================
# A YAML double-quoted value: backslashes first, then quotes (MAT-T558).
function ConvertTo-YamlQuoted([string]$value) { return ($value -replace '\\', '\\') -replace '"', '\"' }

function Format-ClaudeFrontmatterValue([string]$value) {
    if ($value -match '[:#]' -or $value.StartsWith('"') -or $value.StartsWith('[')) {
        return '"' + (ConvertTo-YamlQuoted $value) + '"'
    }
    return $value
}

function Format-ClaudeCommand($Ability) {
    if ($Ability.ClaudeNoFrontmatter) { return $Ability.Body.TrimEnd() + "`n" }
    $fm = [System.Collections.Generic.List[string]]::new()
    $fm.Add('---')
    $fm.Add("description: $(Format-ClaudeFrontmatterValue $Ability.Description)")
    if ($null -ne $Ability.ArgumentHint) { $fm.Add('argument-hint: "' + (ConvertTo-YamlQuoted $Ability.ArgumentHint) + '"') }
    if ($Ability.ClaudeAllowedTools) { $fm.Add("allowed-tools: $($Ability.ClaudeAllowedTools)") }
    if ($Ability.ClaudeDisableModelInvocation) { $fm.Add('disable-model-invocation: true') }
    $fm.Add('---')
    return ($fm -join "`n") + "`n`n" + $Ability.Body.TrimEnd() + "`n"
}

if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $commandsDir | Out-Null }
$renderedNames = [System.Collections.Generic.List[string]]::new()
foreach ($a in ($abilities | Where-Object { -not $_.Template })) {
    $content = Format-ClaudeCommand $a
    foreach ($n in (@($a.Name) + @($a.Aliases))) {
        $dest = Join-Path $commandsDir "$n.md"
        $renderedNames.Add($n)
        if ((Test-Path -LiteralPath $dest) -and ([IO.File]::ReadAllText($dest) -ceq $content)) { continue }
        Write-Output "claude: shared/commands/$n.md <- shared/abilities/$($a.Name).md"
        if (-not $WhatIf) { [IO.File]::WriteAllText($dest, $content, $utf8) }
    }
}
foreach ($f in Get-ChildItem -LiteralPath $commandsDir -Filter '*.md' -File -ErrorAction SilentlyContinue) {
    if ($renderedNames -contains $f.BaseName) { continue }
    Write-Output "claude: shared/commands/$($f.Name) is no longer produced by any ability - left alone (remove by hand if stale)"
}

# Deploy shared/commands/*.md into $GlobalClaudeRoot\commands: MD5-compare, back up a changed file
# before overwriting it, same approach share-scripts.ps1 already uses for the scripts it manages.
$globalCommands = Join-Path $GlobalClaudeRoot 'commands'
if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $globalCommands | Out-Null }
foreach ($cmd in Get-ChildItem -LiteralPath $commandsDir -Filter '*.md' -File -ErrorAction SilentlyContinue) {
    $dest = Join-Path $globalCommands $cmd.Name
    if ((Test-Path -LiteralPath $dest) -and (Get-Md5 $dest) -eq (Get-Md5 $cmd.FullName)) { continue }
    Write-Output "claude: ~/.claude/commands/$($cmd.Name) <- $($cmd.FullName)"
    if ($WhatIf) { continue }
    if (Test-Path -LiteralPath $dest) {
        $backup = Join-Path $env:LOCALAPPDATA "MindAttic\render-abilities-backup\$stamp\claude\commands"
        New-Item -ItemType Directory -Force -Path $backup | Out-Null
        Copy-Item -LiteralPath $dest -Destination (Join-Path $backup $cmd.Name)
    }
    Copy-Item -LiteralPath $cmd.FullName -Destination $dest -Force
}

# member-contact is templated, not a literal file - keep using the existing generator as-is.
if (@($abilities | Where-Object { $_.Template }).Count -gt 0) {
    $memberScript = Join-Path $PSScriptRoot 'shared\member-commands.ps1'
    if (Test-Path -LiteralPath $memberScript) {
        Write-Output 'claude: member-contact -> shared/member-commands.ps1 (existing generator, unchanged)'
        if ($WhatIf) { & $memberScript -GlobalClaudeRoot $GlobalClaudeRoot -WhatIf } else { & $memberScript -GlobalClaudeRoot $GlobalClaudeRoot }
    } else {
        Write-Output 'claude: member-contact skipped - shared/member-commands.ps1 not found'
    }
}

# =================================================================================================
# Roles (M.ORCH-T1930): shared/roles/<role>.md -> $GlobalClaudeRoot\agents\<role>.md. Format in the
# header. Codex/Kimi/agy have no confirmed subagent-definition folder yet, so Claude is the only
# target for now.
# =================================================================================================
$roleModels = @('inherit', 'sonnet', 'opus', 'haiku', 'fable')
$roleEfforts = @('low', 'medium', 'high', 'xhigh', 'max')

function Read-Role {
    param([System.IO.FileInfo]$File)
    $parsed = Read-FrontmatterFile -File $File -Kind 'role'
    $fm = $parsed.Frontmatter
    $problems = [System.Collections.Generic.List[string]]::new()
    $name = [string]$fm['name']
    if ($name -cnotmatch '^[a-z][a-z0-9-]*$') { $problems.Add("name '$name' must be lowercase-hyphenated") }
    elseif ($name -ne $File.BaseName) { $problems.Add("name '$name' must equal the file name '$($File.BaseName)'") }
    $description = [string]$fm['description']
    if ([string]::IsNullOrWhiteSpace($description)) { $problems.Add('description is required') }
    $tools = $null
    if ($fm.Contains('tools')) {
        # Either [A, B] or a bare "A, B" - both mean the same list.
        $tools = @(@($fm['tools']) | ForEach-Object { "$_" -split ',\s*' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($tools.Count -eq 0) { $problems.Add('tools is present but empty (omit it to allow every tool)') }
    }
    $model = if ($fm.Contains('model')) { ([string]$fm['model']).ToLowerInvariant() } else { $null }
    if ($model -and $roleModels -notcontains $model) { $problems.Add("model '$model' is not one of $($roleModels -join '|')") }
    $effort = if ($fm.Contains('effort')) { ([string]$fm['effort']).ToLowerInvariant() } else { $null }
    if ($effort -and $roleEfforts -notcontains $effort) { $problems.Add("effort '$effort' is not one of $($roleEfforts -join '|')") }
    $body = $parsed.Body.Trim()
    if ([string]::IsNullOrWhiteSpace($body)) { $problems.Add('body (the role''s system prompt) is empty') }
    [pscustomobject]@{
        File        = $File
        Name        = $name
        Description = $description
        Tools       = $tools
        Model       = $model
        Effort      = $effort
        Body        = $body
        Problems    = @($problems)
    }
}

function Format-ClaudeAgent($Role) {
    $fm = [System.Collections.Generic.List[string]]::new()
    $fm.Add('---')
    $fm.Add("name: $($Role.Name)")
    $fm.Add("description: $(Format-ClaudeFrontmatterValue $Role.Description)")
    if ($null -ne $Role.Tools) { $fm.Add("tools: $($Role.Tools -join ', ')") }
    if ($Role.Model) { $fm.Add("model: $($Role.Model)") }
    if ($Role.Effort) { $fm.Add("effort: $($Role.Effort)") }
    $fm.Add('---')
    return ($fm -join "`n") + "`n`n" + $Role.Body + "`n"
}

$roleFiles = @(if (Test-Path -LiteralPath $rolesDir) {
    Get-ChildItem -LiteralPath $rolesDir -Filter '*.md' -File | Where-Object { $_.Name -ne 'README.md' }
})
$roles = [System.Collections.Generic.List[object]]::new()
foreach ($f in $roleFiles) {
    try { $r = Read-Role -File $f } catch { Write-Warning "roles: $($f.Name) skipped - $($_.Exception.Message)"; continue }
    if ($r.Problems.Count -gt 0) { Write-Warning "roles: $($f.Name) skipped - $($r.Problems -join '; ')"; continue }
    $roles.Add($r)
}
Write-Output "render-abilities: read $($roles.Count) roles from $rolesDir"

if ($roles.Count -gt 0) {
    $globalAgents = Join-Path $GlobalClaudeRoot 'agents'
    if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $globalAgents | Out-Null }
    foreach ($r in ($roles | Sort-Object Name)) {
        $content = Format-ClaudeAgent $r
        $dest = Join-Path $globalAgents "$($r.Name).md"
        if ((Test-Path -LiteralPath $dest) -and ([IO.File]::ReadAllText($dest) -ceq $content)) { continue }
        Write-Output "claude: ~/.claude/agents/$($r.Name).md <- shared/roles/$($r.File.Name)"
        if ($WhatIf) { continue }
        if (Test-Path -LiteralPath $dest) {
            $backup = Join-Path $env:LOCALAPPDATA "MindAttic\render-abilities-backup\$stamp\claude\agents"
            New-Item -ItemType Directory -Force -Path $backup | Out-Null
            Copy-Item -LiteralPath $dest -Destination (Join-Path $backup "$($r.Name).md")
        }
        [IO.File]::WriteAllText($dest, $content, $utf8)
    }
    Write-Output 'roles: Codex/Kimi/agy - no confirmed subagent-definition folder yet, so roles render for Claude only'
}

# =================================================================================================
# Codex: no confirmed "/name args" slash-command PARSER exists (see header). Two things are
# rendered: (1) a human-readable catalog file (below), and (2) real skill folders under
# $CodexHome\skills (further down) - CONFIRMED-WORKING (MAT-T98) to be auto-discovered and
# invoked, correcting MAT-T95's "only an internal .system cache" assumption.
# =================================================================================================
$codexCatalogPath = Join-Path $PSScriptRoot 'shared\codex-command-catalog.md'
$codexLines = [System.Collections.Generic.List[string]]::new()
$codexLines.Add('# MindAttic command catalog for Codex (generated by render-abilities.ps1 - MAT-T95/MAT-T98)')
$codexLines.Add('')
$codexLines.Add('Codex CLI has no confirmed native "/name args" slash-command PARSER as of this writing:')
$codexLines.Add('`codex --help` and `codex mcp --help` list no such option, and a Codex plugin manifest')
$codexLines.Add('(`.codex-plugin/plugin.json`) only ever wraps `skills` (model-interpreted), `hooks`')
$codexLines.Add('(lifecycle events) or `mcpServers` (model-invoked tool calls) - none of the three is a')
$codexLines.Add('deterministic, harness-parsed command dispatch the way Claude Code''s own command files are')
$codexLines.Add('(MAT-T98 checked `codex plugin --help`, a real bundled plugin manifest, and the plugin-creator')
$codexLines.Add('skill''s own `plugin-json-spec.md` to confirm this - see docs/hook-contract-matrix.md).')
$codexLines.Add('')
$codexLines.Add('**This catalog is the secondary, human-readable copy.** The primary, working mechanism')
$codexLines.Add('(CONFIRMED-WORKING, MAT-T98) is `$CODEX_HOME\skills\<name>\SKILL.md` - a plain skill folder')
$codexLines.Add('dropped there directly, no plugin or marketplace needed, correcting MAT-T95''s assumption that')
$codexLines.Add('this path only holds an internal `.system` cache. A probe skill (no `.system` prefix) was')
$codexLines.Add('auto-discovered and invoked by a live `codex exec` run against an isolated scratch CODEX_HOME.')
$codexLines.Add('It is still model-interpreted from the skill''s `description` (same tier as the Kimi/agy branches')
$codexLines.Add('below), not a true slash parser, but it costs nothing in context until matched - unlike this')
$codexLines.Add('catalog file, which Codex reads in full via AGENTS.md every session. Codex does read AGENTS.md')
$codexLines.Add('natively and does support hooks (`$CODEX_HOME\hooks.json`, wired separately under MAT-T94).')
$codexLines.Add('When the user types one of the names below as `/name args` or `name args` and the matching')
$codexLines.Add('skill folder did not already pick it up, read its entry here and follow it in plain English.')
$codexLines.Add('AGENTS.md should point here once (not done by this script - MAT-T95 leaves that one-line edit')
$codexLines.Add('for a later pass).')
$codexLines.Add('')
foreach ($a in ($abilities | Where-Object { -not $_.Template })) {
    $names = @($a.Name) + @($a.Aliases)
    $codexLines.Add('## ' + (($names | ForEach-Object { "/$_" }) -join ', '))
    $codexLines.Add('')
    $codexLines.Add($a.Description)
    $codexLines.Add('')
    if ($a.ClaudeOnly) {
        $codexLines.Add("**Unavailable on Codex today** - $($a.ClaudeOnlyReason)")
        if ($a.CodexEquivalentNote) {
            $codexLines.Add('')
            $label = if ($a.CodexEquivalent) { "**Confirmed-possible Codex equivalent ($($a.CodexEquivalent)), not wired in automatically:**" } else { '**Confirmed finding, still not a bridge:**' }
            $codexLines.Add("$label $($a.CodexEquivalentNote)")
        }
    } else {
        $codexLines.Add($a.Body.Trim())
    }
    $codexLines.Add('')
}
if (@($abilities | Where-Object { $_.Template }).Count -gt 0) {
    foreach ($t in ($abilities | Where-Object { $_.Template })) {
        $codexLines.Add('## /<member> (e.g. /amy, /ryan, /waffle ...)')
        $codexLines.Add('')
        $codexLines.Add($t.Description)
        $codexLines.Add('')
        $codexLines.Add("**Unavailable on Codex today** - $($t.ClaudeOnlyReason)")
        if ($t.CodexEquivalentNote) {
            $codexLines.Add('')
            $label = if ($t.CodexEquivalent) { "**Confirmed-possible Codex equivalent ($($t.CodexEquivalent)), not wired in automatically:**" } else { '**Confirmed finding, still not a bridge:**' }
            $codexLines.Add("$label $($t.CodexEquivalentNote)")
        }
        $codexLines.Add('')
    }
}
$codexContent = ($codexLines -join "`n").TrimEnd() + "`n"
if (-not (Test-Path -LiteralPath $codexCatalogPath) -or ([IO.File]::ReadAllText($codexCatalogPath) -cne $codexContent)) {
    Write-Output "codex: shared/codex-command-catalog.md regenerated ($($abilities.Count) abilities)"
    if (-not $WhatIf) { [IO.File]::WriteAllText($codexCatalogPath, $codexContent, $utf8) }
}
Write-Output 'codex: NOTE - AGENTS.md is not edited by this script (left for a later pass). Add one pointer'
Write-Output '       line to it by hand, e.g. "Codex: see mindattic-agent-standard/shared/codex-command-catalog.md".'

# =================================================================================================
# Codex: real skill-folder rendering (MAT-T98). CONFIRMED-WORKING: a plain, non-`.system`
# `skills\<name>\SKILL.md` dropped directly under $CodexHome IS auto-discovered and invoked -
# tested against an isolated scratch CODEX_HOME with `codex exec`, matching a probe skill's
# description and having Codex read + follow the file on its own; re-confirmed end-to-end against
# the real, live $CODEX_HOME after this branch first rendered the real catalog into it (`codex exec
# "/qq what is 2+2"` picked the real qq skill, read it via its own exec/shell tool, and answered "4"
# directly - exactly the ability's intended behavior). Mirrors the Kimi branch below (same shape);
# claude-only abilities are skipped, same as Kimi/agy (they would not function here).
# CONFIRMED (MAT-T98, same live test): Codex does NOT substitute a literal $ARGUMENTS token before
# the model sees it - the shell-read SKILL.md content printed in that test still showed the raw,
# unreplaced "$ARGUMENTS" placeholder; the model resolved "what is 2+2" from the conversation itself,
# the same way agy's model-activated skills do (NOT the way Kimi's harness-level substitution does).
# Left literal rather than rewritten to agy's plain-English phrasing, since unlike agy this has not
# been stress-tested against an ability whose body leans harder on the placeholder; revisit if a
# future ability's Codex rendering reads oddly with it literal.
# =================================================================================================
if (Test-Path -LiteralPath $CodexHome) {
    $codexSkillsDir = Join-Path $CodexHome 'skills'
    if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $codexSkillsDir | Out-Null }
    $renderedCodex = [System.Collections.Generic.List[string]]::new()
    foreach ($a in ($abilities | Where-Object { -not $_.Template -and -not $_.ClaudeOnly })) {
        $dir = Join-Path $codexSkillsDir $a.Name
        if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $descBits = [System.Collections.Generic.List[string]]::new()
        $descBits.Add($a.Description)
        if ($a.ArgumentHint) { $descBits.Add("Argument hint: $($a.ArgumentHint).") }
        if ($a.Aliases.Count -gt 0) { $descBits.Add('Also invoked as: ' + (($a.Aliases | ForEach-Object { "/$_" }) -join ', ') + '.') }
        $bodyText = $a.Body.Trim()
        $skill = '---' + "`n" + "name: $($a.Name)" + "`n" + 'description: "' + (ConvertTo-YamlQuoted ($descBits -join ' ')) + '"' + "`n" + '---' + "`n`n" + $bodyText + "`n"
        $dest = Join-Path $dir 'SKILL.md'
        $renderedCodex.Add($a.Name)
        if ((Test-Path -LiteralPath $dest) -and ([IO.File]::ReadAllText($dest) -ceq $skill)) { continue }
        Write-Output "codex: ~/.codex/skills/$($a.Name)/SKILL.md <- shared/abilities/$($a.Name).md"
        if (-not $WhatIf) { [IO.File]::WriteAllText($dest, $skill, $utf8) }
    }
    foreach ($d in Get-ChildItem -LiteralPath $codexSkillsDir -Directory -ErrorAction SilentlyContinue) {
        if ($d.Name -eq '.system') { continue }
        if ($renderedCodex -contains $d.Name) { continue }
        if (Test-Path -LiteralPath (Join-Path $d.FullName 'SKILL.md')) {
            Write-Output "codex: ~/.codex/skills/$($d.Name)/SKILL.md is no longer produced by any portable ability - left alone (remove by hand if stale)"
        }
    }
    Write-Output 'codex: NOTE - CONFIRMED (MAT-T98): Codex does NOT substitute $ARGUMENTS before the model'
    Write-Output '       sees it (model-activated skill, same as agy, unlike Kimi''s real substitution). The'
    Write-Output '       literal placeholder is kept as-is for now - a live /qq test resolved it correctly'
    Write-Output '       from context regardless; revisit if a harder ability reads oddly with it literal.'
} else {
    Write-Output "codex: $CodexHome not found - skipping (pass -CodexHome, or install Codex CLI, to render here)"
}

# =================================================================================================
# Kimi: confirmed via https://moonshotai.github.io/kimi-code/en/customization/skills - user-level
# auto-discovery at $KIMI_CODE_HOME\skills (default ~/.kimi-code/skills), directory-per-skill with
# SKILL.md (name + description required) - the same shape Claude's own Skill tool uses.
# $ARGUMENTS is kept LITERAL here (unlike the agy branch below) - CONFIRMED-WORKING FROM SOURCE
# (MAT-T98, 2026-11-06): Kimi's own bundled JS (~/.kimi-code/bin/kimi.exe) genuinely substitutes
# `$ARGUMENTS`/`$1`/`$NAME` with real argument text via `expandSkillParameters`/`renderSkillPrompt`
# before the model sees the body - see the script header for the full source citation.
# =================================================================================================
if (Test-Path -LiteralPath $KimiHome) {
    $kimiSkillsDir = Join-Path $KimiHome 'skills'
    if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $kimiSkillsDir | Out-Null }
    $renderedKimi = [System.Collections.Generic.List[string]]::new()
    foreach ($a in ($abilities | Where-Object { -not $_.Template -and -not $_.ClaudeOnly })) {
        $dir = Join-Path $kimiSkillsDir $a.Name
        if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $descBits = [System.Collections.Generic.List[string]]::new()
        $descBits.Add($a.Description)
        if ($a.ArgumentHint) { $descBits.Add("Argument hint: $($a.ArgumentHint).") }
        if ($a.Aliases.Count -gt 0) { $descBits.Add('Also invoked as: ' + (($a.Aliases | ForEach-Object { "/$_" }) -join ', ') + '.') }
        $bodyText = $a.Body.Trim()
        $skill = '---' + "`n" + "name: $($a.Name)" + "`n" + 'description: "' + (ConvertTo-YamlQuoted ($descBits -join ' ')) + '"' + "`n" + '---' + "`n`n" + $bodyText + "`n"
        $dest = Join-Path $dir 'SKILL.md'
        $renderedKimi.Add($a.Name)
        if ((Test-Path -LiteralPath $dest) -and ([IO.File]::ReadAllText($dest) -ceq $skill)) { continue }
        Write-Output "kimi: ~/.kimi-code/skills/$($a.Name)/SKILL.md <- shared/abilities/$($a.Name).md"
        if (-not $WhatIf) { [IO.File]::WriteAllText($dest, $skill, $utf8) }
    }
    foreach ($d in Get-ChildItem -LiteralPath $kimiSkillsDir -Directory -ErrorAction SilentlyContinue) {
        if ($renderedKimi -contains $d.Name) { continue }
        if (Test-Path -LiteralPath (Join-Path $d.FullName 'SKILL.md')) {
            Write-Output "kimi: ~/.kimi-code/skills/$($d.Name)/SKILL.md is no longer produced by any portable ability - left alone (remove by hand if stale)"
        }
    }
    Write-Output 'kimi: NOTE - CONFIRMED-WORKING FROM SOURCE (MAT-T98): Kimi genuinely substitutes $ARGUMENTS'
    Write-Output '      with real argument text (see ~/.kimi-code/bin/kimi.exe source analysis in docs/'
    Write-Output '      hook-contract-matrix.md), so the literal placeholder is kept as-is - no rewrite.'
} else {
    Write-Output "kimi: $KimiHome not found - skipping (pass -KimiHome, or install Kimi Code, to render here)"
}

# =================================================================================================
# agy (Google Antigravity CLI): confirmed by MAT-T96 - global customization root is
# ~/.gemini/config (NOT ~/.agy), skills live at skills/<name>/SKILL.md there, identical shape to
# Kimi's. Mirrors the Kimi branch above.
# =================================================================================================
if (Test-Path -LiteralPath $AgyHome) {
    $agySkillsDir = Join-Path $AgyHome 'skills'
    if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $agySkillsDir | Out-Null }
    $renderedAgy = [System.Collections.Generic.List[string]]::new()
    foreach ($a in ($abilities | Where-Object { -not $_.Template -and -not $_.ClaudeOnly })) {
        $dir = Join-Path $agySkillsDir $a.Name
        if (-not $WhatIf) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $descBits = [System.Collections.Generic.List[string]]::new()
        $descBits.Add((ConvertTo-AgyModelActivatedText $a.Description))
        if ($a.ArgumentHint) { $descBits.Add("Argument hint: $($a.ArgumentHint).") }
        if ($a.Aliases.Count -gt 0) { $descBits.Add('Also invoked as: ' + (($a.Aliases | ForEach-Object { "/$_" }) -join ', ') + '.') }
        $bodyText = ConvertTo-AgyModelActivatedText ($a.Body.Trim())
        if ($a.Body.Contains('$ARGUMENTS')) { $bodyText = $agyArgNote + "`n`n" + $bodyText }
        $skill = '---' + "`n" + "name: $($a.Name)" + "`n" + 'description: "' + (ConvertTo-YamlQuoted ($descBits -join ' ')) + '"' + "`n" + '---' + "`n`n" + $bodyText + "`n"
        $dest = Join-Path $dir 'SKILL.md'
        $renderedAgy.Add($a.Name)
        if ((Test-Path -LiteralPath $dest) -and ([IO.File]::ReadAllText($dest) -ceq $skill)) { continue }
        Write-Output "agy: ~/.gemini/config/skills/$($a.Name)/SKILL.md <- shared/abilities/$($a.Name).md"
        if (-not $WhatIf) { [IO.File]::WriteAllText($dest, $skill, $utf8) }
    }
    foreach ($d in Get-ChildItem -LiteralPath $agySkillsDir -Directory -ErrorAction SilentlyContinue) {
        if ($renderedAgy -contains $d.Name) { continue }
        if (Test-Path -LiteralPath (Join-Path $d.FullName 'SKILL.md')) {
            Write-Output "agy: ~/.gemini/config/skills/$($d.Name)/SKILL.md is no longer produced by any portable ability - left alone (remove by hand if stale)"
        }
    }
    Write-Output 'agy: NOTE - CONFIRMED (MAT-T98): agy does not substitute $ARGUMENTS before the model sees'
    Write-Output '     it (model-activated skill, not a harness-parsed slash command). Rendered bodies rewrite'
    Write-Output '     the placeholder to plain-English guidance instead of leaving dead, never-substituted text.'
} else {
    Write-Output "agy: $AgyHome not found - skipping (pass -AgyHome, or run agy once, to render here)"
}

if ($WhatIf) { Write-Output 'WhatIf: nothing was changed.' }
