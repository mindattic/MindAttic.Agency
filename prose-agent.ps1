[CmdletBinding()]
param(
  [Parameter(Position=0)]
  [ValidateSet('bootstrap','save','load','do','progress','show','queue','quicksaves','alias')]
  [string]$Command = 'bootstrap',
  # load <code>: load that exact handoff from the shared registry instead of this repo's latest save.
  # alias: the real handoff code being aliased (MAT-T110) - see -Alias below.
  [Parameter(Position=1)]
  [string]$Code,
  [string]$RepoRoot,
  # alias -Type handoff -Code <real-code> -Alias <nickname>  (MAT-T110): the kind of thing being
  # aliased. Only 'handoff' exists today.
  [string]$Type,
  # alias ...: the human nickname to attach to -Code (e.g. SHADOW), or blank/omitted to clear it.
  [string]$Alias,
  # Where shareable handoffs live. Every login on this machine (each Claude account is its own config
  # dir, but the same Windows user) reads and writes the same registry, so a code saved in one login's
  # CLI loads in any other. Override with -RegistryRoot or $env:MINDATTIC_HANDOFF_REGISTRY.
  [string]$RegistryRoot,
  [string]$Item,
  [switch]$List,
  [switch]$Drain,
  [string]$Task,
  [string]$Decisions,
  [string]$State,
  [string]$Next,
  # save (MAT-T219): the ticket IDs this save covers (ID,ID,... or one comma-separated string). Left
  # out, they're read from the ticket IDs named in -Task/-State/-Next. At least one must exist in the
  # ticket database unless -NoTickets marks a deliberately ticketless save (e.g. pure research).
  [string[]]$Tickets,
  [switch]$NoTickets,
  [string]$Subject,
  [string]$Aspect,
  [string]$Universe,
  [switch]$Json,
  [switch]$Keep
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = (Get-Location).Path }
# Per-repo agent state lives in .agent (it was .prose, which read as the separate Prose product).
$stateDir = Join-Path $RepoRoot '.agent'
$sessionPath = Join-Path $stateDir 'agent-session.json'
# One-time migration: carry a handoff/queue (and their .NNN archives) saved under the old .prose
# folder across, so a save made before the rename still loads. Never overwrites a newer .agent file;
# anything else in .prose (e.g. Prose's own hooks) is left where it is.
$legacyStateDir = Join-Path $RepoRoot '.prose'
if (Test-Path -LiteralPath $legacyStateDir) {
  $legacy = @(Get-ChildItem -LiteralPath $legacyStateDir -File -Force -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^agent-(session|queue)\.json(\.\d{3})?$' })
  if ($legacy.Count -gt 0) {
    New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
    foreach ($f in $legacy) {
      $dest = Join-Path $stateDir $f.Name
      if (-not (Test-Path -LiteralPath $dest)) { Move-Item -LiteralPath $f.FullName -Destination $dest }
    }
    if (-not (Get-ChildItem -LiteralPath $legacyStateDir -Force)) { Remove-Item -LiteralPath $legacyStateDir }
  }
}
$cliDll = Join-Path $RepoRoot 'v3\Prose.Cli\bin\Debug\net10.0\Prose.Cli.dll'
# The bookmark queue: things to do later, captured mid-task without stopping. Drained into the
# next save (and archived, never deleted) so a queued item survives /clear.
$queuePath = Join-Path $stateDir 'agent-queue.json'

function Move-ToArchive([string]$path) {
  # Archive, never delete: shift existing .NNN archives up by one, then file this as .001.
  $n = 1
  while (Test-Path -LiteralPath ('{0}.{1:D3}' -f $path, $n)) { $n++ }
  for ($i = $n - 1; $i -ge 1; $i--) {
    Move-Item -LiteralPath ('{0}.{1:D3}' -f $path, $i) -Destination ('{0}.{1:D3}' -f $path, ($i + 1)) -Force
  }
  Move-Item -LiteralPath $path -Destination ('{0}.001' -f $path) -Force
}

# ---- Shareable handoff codes (MAT-T40) ----------------------------------------------------------
# Each save also gets a short memorable code (adjective-animal, e.g. 'lively-oxen') and is recorded
# in the registry as <registry>\<code>.json. A code file sitting in the registry root is unconsumed;
# loading it moves it to <registry>\consumed\ (archived, never deleted), which frees the code for reuse.
if ([string]::IsNullOrWhiteSpace($RegistryRoot)) { $RegistryRoot = $env:MINDATTIC_HANDOFF_REGISTRY }
if ([string]::IsNullOrWhiteSpace($RegistryRoot)) { $RegistryRoot = Join-Path $env:LOCALAPPDATA 'MindAttic\handoffs' }
$consumedDir = Join-Path $RegistryRoot 'consumed'
$codePattern = '^[a-z]+-[a-z]+$'

function Get-WordList([string]$name) {
  $path = Join-Path $PSScriptRoot "shared\handoff-words\$name.txt"
  @(Get-Content -LiteralPath $path -Encoding UTF8 | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -match '^[a-z]+$' } | Select-Object -Unique)
}

function Get-RepoInfo([string]$root) {
  # Which repo and (if any) which worktree the save was made in, so a loader in another folder or
  # another login knows exactly where the work lives.
  $info = [ordered]@{ name = (Split-Path -Leaf $root); path = $root; worktree = $false; mainRepo = $root; branch = $null }
  try {
    $gitDir = (& git -C $root rev-parse --path-format=absolute --git-dir 2>$null)
    $common = (& git -C $root rev-parse --path-format=absolute --git-common-dir 2>$null)
    $branch = (& git -C $root rev-parse --abbrev-ref HEAD 2>$null)
    if ($LASTEXITCODE -eq 0 -and $gitDir -and $common) {
      $info.branch = [string]$branch
      $gitDirFull = [IO.Path]::GetFullPath($gitDir).TrimEnd('\','/')
      $commonFull = [IO.Path]::GetFullPath($common).TrimEnd('\','/')
      if ($gitDirFull -ne $commonFull) {
        $info.worktree = $true
        $info.mainRepo = Split-Path -Parent $commonFull
        $info.name = Split-Path -Leaf $info.mainRepo
      }
    }
  } catch { }
  return $info
}

function New-HandoffCode([hashtable]$entryBase) {
  # Picks a random adjective-animal code and claims it atomically (CreateNew), regenerating on any
  # collision with an unconsumed code, so two CLIs saving at once can never share a code.
  # @() at the call site too: a function's one-element array comes back as a bare string.
  $adjectives = @(Get-WordList 'adjectives'); $animals = @(Get-WordList 'animals')
  if ($adjectives.Count -eq 0 -or $animals.Count -eq 0) { throw 'Handoff word lists are missing or empty.' }
  New-Item -ItemType Directory -Path $RegistryRoot -Force | Out-Null
  $rng = New-Object System.Random
  $capacity = $adjectives.Count * $animals.Count
  for ($attempt = 0; $attempt -lt [Math]::Max(200, 4 * $capacity); $attempt++) {
    $candidate = '{0}-{1}' -f $adjectives[$rng.Next($adjectives.Count)], $animals[$rng.Next($animals.Count)]
    $path = Join-Path $RegistryRoot "$candidate.json"
    if (Test-Path -LiteralPath $path) { continue }
    $entry = [ordered]@{ code = $candidate }; foreach ($k in $entryBase.Keys) { $entry[$k] = $entryBase[$k] }
    $bytes = (New-Object System.Text.UTF8Encoding $false).GetBytes(($entry | ConvertTo-Json -Depth 8))
    try { $fs = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None) }
    catch { if (Test-Path -LiteralPath $path) { continue } else { throw } }
    try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
    return $candidate
  }
  throw "No free handoff code left in $RegistryRoot ($capacity possible); load or archive some handoffs first."
}

function Complete-HandoffCode([string]$codeToConsume) {
  # Consume: file it under consumed\ (never deleted) with consumedAt stamped, freeing the code. The move comes first and is
  # atomic, so of two CLIs consuming one code only one wins (MAT-T605). Returns the consumed copy's path, or $null when
  # there was nothing to consume (already consumed, by this call's rival or earlier).
  $path = Join-Path $RegistryRoot "$codeToConsume.json"
  if (-not (Test-Path -LiteralPath $path)) { return $null }
  New-Item -ItemType Directory -Path $consumedDir -Force | Out-Null
  $dest = Join-Path $consumedDir ('{0}.{1}.json' -f $codeToConsume, [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'))
  try { [IO.File]::Move($path, $dest) }
  catch [IO.FileNotFoundException] { return $null }
  catch [IO.IOException] { if (-not (Test-Path -LiteralPath $path)) { return $null } else { throw } }
  $e = Get-Content -LiteralPath $dest -Raw -Encoding UTF8 | ConvertFrom-Json
  $e | Add-Member -NotePropertyName consumedAt -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
  [IO.File]::WriteAllText($dest, ($e | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding $false))
  return $dest
}

function Resolve-HandoffAlias([string]$text) {
  # Case-insensitive lookup of a human nickname (MAT-T110, set by `alias`) against every unconsumed
  # handoff's 'alias' field. Returns the real adjective-animal code, or $null if nothing matches.
  if ([string]::IsNullOrWhiteSpace($text)) { return $null }
  $needle = $text.Trim().ToLowerInvariant()
  Get-ChildItem -LiteralPath $RegistryRoot -Filter '*.json' -File -ErrorAction SilentlyContinue |
    Where-Object { $_.BaseName -match $codePattern } |
    ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } |
    Where-Object { $_.alias -and ([string]$_.alias).Trim().ToLowerInvariant() -eq $needle } |
    Select-Object -First 1 -ExpandProperty code
}

# ---- Tickets a handoff covers (MAT-T219) ----------------------------------------------------------
$ticketIdPattern = '\b[A-Z][A-Z0-9]*(?:\.[A-Z0-9]+)*-T\d+\b'
$script:ticketStatusCache = $null

function ConvertTo-TicketIdList([string[]]$values) {
  # Accepts ID,ID,... as an array or as one comma/space-separated string.
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($v in @($values)) {
    foreach ($part in ([string]$v -split '[,;\s]+')) {
      $id = $part.Trim().ToUpperInvariant()
      if ($id -and -not $out.Contains($id)) { $out.Add($id) }
    }
  }
  return $out.ToArray()
}

function Get-TicketIdsFromText([string[]]$texts) {
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($t in @($texts)) {
    if ([string]::IsNullOrEmpty($t)) { continue }
    foreach ($m in [regex]::Matches($t, $ticketIdPattern)) { if (-not $out.Contains($m.Value)) { $out.Add($m.Value) } }
  }
  return $out.ToArray()
}

function Get-TicketStatus([string]$id) {
  # The ticket's status word (open, closed, wont-do), or $null when no such ticket exists. One
  # `tickets ticket list --json` fills the cache for every ID; an ID it doesn't know (a reassigned
  # former ID, say) falls back to `tickets ticket show <ID> --json`. Cached for the whole call.
  # Native stderr under Stop throws in PowerShell 5.1, so this function reads it under Continue.
  $ErrorActionPreference = 'Continue'
  if ($null -eq $script:ticketStatusCache) {
    if (-not (Get-Command tickets -ErrorAction SilentlyContinue)) { throw 'The tickets CLI is not on PATH, so ticket IDs cannot be checked. Use -NoTickets for a deliberately ticketless save.' }
    $script:ticketStatusCache = @{}
    $listJson = (& tickets ticket list --json 2>$null) -join "`n"
    if ($LASTEXITCODE -eq 0 -and $listJson) {
      foreach ($t in ($listJson | ConvertFrom-Json)) { if ($t.id) { $script:ticketStatusCache[([string]$t.id).ToUpperInvariant()] = [string]$t.status } }
    }
  }
  $key = $id.ToUpperInvariant()
  if ($script:ticketStatusCache.ContainsKey($key)) { return $script:ticketStatusCache[$key] }
  $status = $null
  $showJson = (& tickets ticket show $id --json 2>$null) -join "`n"
  if ($LASTEXITCODE -eq 0 -and $showJson) { try { $status = [string]($showJson | ConvertFrom-Json).status } catch { } }
  $script:ticketStatusCache[$key] = $status
  return $status
}

function Format-Handoff($s) {
  if ($s.code) { if ($s.alias) { "Code: $($s.code)  [alias: $($s.alias)]" } else { "Code: $($s.code)" } }
  if ($s.repo) {
    $where = "Repo: $($s.repo.name) ($($s.repo.path))"
    if ($s.repo.worktree) { $where += " [worktree of $($s.repo.mainRepo), branch $($s.repo.branch)]" }
    elseif ($s.repo.branch) { $where += " [branch $($s.repo.branch)]" }
    $where
  }
  if ($s.savedBy) { "Saved by: $($s.savedBy)" }
  if ($s.PSObject.Properties.Name -contains 'tickets') { $ids = @($s.tickets | Where-Object { $_ }); "Tickets: $(if ($ids.Count) { $ids -join ', ' } else { '(none - ticketless save)' })" }
  "Task: $($s.task)`nDecisions: $($s.decisions)`nState: $($s.state)`nNext: $($s.next)`nUniverse: $($s.universe)`nUpdated: $($s.updatedAt)"
  foreach ($q in @($s.queued)) { if ($q) { "Queued [$($q.id)] $($q.item)" } }
}

function Get-Queue {
  if (-not (Test-Path -LiteralPath $queuePath)) { return @() }
  $raw = Get-Content -LiteralPath $queuePath -Raw -Encoding UTF8
  if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
  # PS 5.1 returns a JSON array as ONE object; enumerate it so callers get the elements.
  $out = @(); foreach ($e in ($raw | ConvertFrom-Json)) { $out += $e }; return $out
}

function Enter-RepoLock {
  # One writer at a time per repo's .agent folder, across processes and logins: the queue and the save that drains it are
  # read-modify-write (MAT-T808). The caller releases it in a finally; a holder that died leaves it abandoned, which is ours.
  $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($stateDir).TrimEnd('\').ToLowerInvariant()
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($full))) -replace '-', '' } finally { $sha.Dispose() }
  $mutex = New-Object System.Threading.Mutex $false, "Global\MindAttic.prose-agent.$hash"
  try { $got = $mutex.WaitOne([TimeSpan]::FromMinutes(1)) } catch [System.Threading.AbandonedMutexException] { $got = $true }
  if (-not $got) { $mutex.Dispose(); throw "Another process has held the handoff lock on $stateDir for a minute; try again." }
  return $mutex
}

function Exit-RepoLock($mutex) { $mutex.ReleaseMutex(); $mutex.Dispose() }

function Invoke-ProseCli([string[]]$cliArgs) {
  # Let the native call's own stdout stream through untouched (every caller relays it with
  # `| Write-Output`, MAT-T76); $LASTEXITCODE is left set by it for the caller to read directly,
  # since it's PowerShell's global automatic variable, not function-scoped. Do not return it here:
  # a function's return value joins its output stream, appending a spurious exit-code line after
  # the CLI's real output (MAT-T41, MAT-T76).
  $project = Join-Path $RepoRoot 'v3\Prose.Cli\Prose.Cli.csproj'
  if (Test-Path -LiteralPath $cliDll) { & dotnet $cliDll @cliArgs }
  elseif (Test-Path -LiteralPath $project) { & dotnet run --project $project -- @cliArgs }
  else { throw "No Prose CLI found under $RepoRoot" }
}

switch ($Command) {
  'bootstrap' {
    $cliArgs = @('agent','bootstrap'); if ($Json) { $cliArgs += '--json' }
    if ($Universe) { $cliArgs = @('--universe',$Universe) + $cliArgs }
    Invoke-ProseCli $cliArgs | Write-Output; exit $LASTEXITCODE
  }
  'save' {
    if ([string]::IsNullOrWhiteSpace($Task) -or [string]::IsNullOrWhiteSpace($Next)) { throw 'save requires -Task and -Next' }
    # A quicksave saves a set of tickets and their progress (MAT-T219): checked before anything moves.
    $requested = @(ConvertTo-TicketIdList $Tickets)
    if ($NoTickets) {
      if ($requested.Count -gt 0) { throw 'save takes -Tickets or -NoTickets, not both.' }
      $savedTickets = @()
    } else {
      if ($requested.Count -eq 0) { $requested = @(Get-TicketIdsFromText @($Task, $State, $Next)) }
      $savedTickets = @($requested | Where-Object { $null -ne (Get-TicketStatus $_) })
      $unknown = @($requested | Where-Object { $savedTickets -notcontains $_ })
      if ($unknown.Count -gt 0) { Write-Warning "Not in the ticket database, left out of the save: $($unknown -join ', ')" }
      if ($savedTickets.Count -eq 0) {
        $why = if ($requested.Count -eq 0) { 'no -Tickets were given and -Task/-State/-Next name no ticket ID' } else { "none of $($requested -join ', ') exists in the ticket database" }
        [Console]::Error.WriteLine("save refused: $why. Pass -Tickets ID,ID,... naming the tickets this session worked on, or -NoTickets for a deliberately ticketless save.")
        exit 2
      }
    }
    New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
    $lock = Enter-RepoLock
    try {
      $queued = @(Get-Queue)
      $savedBy = if ($env:CLAUDE_CONFIG_DIR) { Split-Path -Leaf $env:CLAUDE_CONFIG_DIR } else { $env:USERNAME }
      $updatedAt = [DateTime]::UtcNow.ToString('o')
      $repoInfo = Get-RepoInfo $RepoRoot
      # Claim the shareable code first (it's written into the registry atomically), then record the
      # same handoff, code included, as this repo's local save.
      $registered = [ordered]@{ protocolVersion='1.3'; updatedAt=$updatedAt; savedBy=$savedBy; repo=$repoInfo; tickets=$savedTickets; task=$Task; decisions=([string]$Decisions); state=([string]$State); next=$Next; queued=$queued; universe=$Universe }
      $newCode = New-HandoffCode $registered
      $payload = [ordered]@{ protocolVersion='1.3'; code=$newCode; updatedAt=$updatedAt; savedBy=$savedBy; repo=$repoInfo; tickets=$savedTickets; task=$Task; decisions=([string]$Decisions); state=([string]$State); next=$Next; queued=$queued; universe=$Universe }
      # The new save is claimed and written in full before the prior one moves (MAT-T602): if either fails, the prior save is
      # still the live one and the claimed code is given back, instead of no live handoff or a registry entry with none.
      $pending = "$sessionPath.$PID.new"
      try { $payload | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $pending -Encoding UTF8 }
      catch {
        Remove-Item -LiteralPath $pending -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $RegistryRoot "$newCode.json") -ErrorAction SilentlyContinue
        throw
      }
      # Never overwrite: archive the unconsumed prior save first (shift .NNN up, file it as .001).
      if (Test-Path -LiteralPath $sessionPath) { Move-ToArchive $sessionPath }
      Move-Item -LiteralPath $pending -Destination $sessionPath -Force
      if ($queued.Count -gt 0) { Move-ToArchive $queuePath }
    } finally { Exit-RepoLock $lock }
    $ticketNote = if ($savedTickets.Count -gt 0) { $savedTickets -join ', ' } else { 'none (-NoTickets)' }
    if ($Json) { $payload | ConvertTo-Json -Depth 8 } else { "Portable MindAttic handoff saved: $sessionPath`nHandoff code: $newCode  (quickload $newCode from any login's CLI)`nTickets: $ticketNote" }; exit 0
  }
  'load' {
    if (-not [string]::IsNullOrWhiteSpace($Code)) {
      # load <code>: that exact handoff from the shared registry, wherever and by whichever login it was saved.
      $raw0 = $Code.Trim()
      $lower0 = $raw0.ToLowerInvariant()
      # A word-word argument is a code when a live handoff has it; otherwise it may be a nickname of that shape (MAT-T599),
      # and only then is it taken as a code that was already consumed.
      $aliasOf = if ($lower0 -match $codePattern -and (Test-Path -LiteralPath (Join-Path $RegistryRoot "$lower0.json"))) { $null } else { Resolve-HandoffAlias $raw0 }
      if ($aliasOf) {
        $Code = $aliasOf
      } elseif ($lower0 -match $codePattern) {
        $Code = $lower0
      } else {
        # Not an adjective-animal code - try it as a nickname set by `alias` (MAT-T110).
        $resolved = Resolve-HandoffAlias $raw0
        if (-not $resolved) { throw "'$raw0' is not a handoff code (expected adjective-animal, e.g. lively-oxen), and no unconsumed handoff is aliased '$raw0'." }
        $Code = $resolved
      }
      $entryPath = Join-Path $RegistryRoot "$Code.json"
      $consumedNote = $null
      if (-not (Test-Path -LiteralPath $entryPath)) {
        # Already loaded once: recall its most recent consumed copy read-only rather than failing.
        $old = Get-ChildItem -LiteralPath $consumedDir -Filter "$Code.*.json" -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
        if (-not $old) {
          if ($Json) { ConvertTo-Json -InputObject ([ordered]@{ status='unknown'; code=$Code }) } else { "No handoff with code '$Code' exists in $RegistryRoot." }
          exit 1
        }
        $entryPath = $old.FullName
        $consumedNote = "Note: '$Code' was already loaded (consumed) before; this is that same handoff, recalled read-only."
      }
      $consumedNow = $false
      if (-not $Keep -and -not $consumedNote) {
        # Consume before showing it (MAT-T605): read-copy-delete after printing let two CLIs loading one code both get it.
        $claimed = Complete-HandoffCode $Code
        if ($claimed) { $entryPath = $claimed; $consumedNow = $true }
        else {
          $old = Get-ChildItem -LiteralPath $consumedDir -Filter "$Code.*.json" -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
          if (-not $old) { throw "Handoff '$Code' disappeared while loading it." }
          $entryPath = $old.FullName
          $consumedNote = "Note: '$Code' was just loaded (consumed) by another CLI; this is that same handoff, recalled read-only."
        }
      }
      $raw = Get-Content -LiteralPath $entryPath -Raw -Encoding UTF8
      $s = $raw | ConvertFrom-Json
      if ($Json) { $raw } else { if ($consumedNote) { $consumedNote }; Format-Handoff $s }
      if ($consumedNow) {
        # If this repo's own live save is the same handoff, it's consumed too (archived, as a local load does).
        if (Test-Path -LiteralPath $sessionPath) {
          $local = Get-Content -LiteralPath $sessionPath -Raw -Encoding UTF8 | ConvertFrom-Json
          if ($local.code -eq $Code -and [string]$local.updatedAt -eq [string]$s.updatedAt) { Move-ToArchive $sessionPath }
        }
      }
      exit 0
    }
    if (-not (Test-Path -LiteralPath $sessionPath)) { if ($Json) { '{"status":"empty"}' } else { 'No portable MindAttic handoff exists.' }; exit 0 }
    $raw = Get-Content -LiteralPath $sessionPath -Raw -Encoding UTF8
    $s=$raw|ConvertFrom-Json
    if ($Json) { $raw } else { Format-Handoff $s }
    if (-not $Keep) {
      # Loading the local save also consumes its shareable code, freeing it for reuse.
      # Only when the registry entry is this same save (updatedAt): its code may since have been reused by a newer handoff
      # from another repo, which a stale local save mustn't consume (MAT-T600).
      if ($s.code -and ([string]$s.code) -match $codePattern) {
        $entry = Join-Path $RegistryRoot "$([string]$s.code).json"
        $same = $false
        if (Test-Path -LiteralPath $entry) {
          try { $same = [string](Get-Content -LiteralPath $entry -Raw -Encoding UTF8 | ConvertFrom-Json).updatedAt -eq [string]$s.updatedAt } catch { $same = $false }
        }
        if ($same) { Complete-HandoffCode ([string]$s.code) | Out-Null }
      }
      # Archive, never delete: shift existing .NNN archives up by one, then file this as .001.
      $n = 1
      while (Test-Path -LiteralPath ('{0}.{1:D3}' -f $sessionPath, $n)) { $n++ }
      for ($i = $n - 1; $i -ge 1; $i--) {
        Move-Item -LiteralPath ('{0}.{1:D3}' -f $sessionPath, $i) -Destination ('{0}.{1:D3}' -f $sessionPath, ($i + 1)) -Force
      }
      Move-Item -LiteralPath $sessionPath -Destination ('{0}.001' -f $sessionPath) -Force
    }
    exit 0
  }
  'do' { & $PSCommandPath load -Code $Code -RepoRoot $RepoRoot -RegistryRoot $RegistryRoot -Keep:$Keep -Json:$Json; exit $LASTEXITCODE }
  'quicksaves' {
    # Every unconsumed shareable handoff in the registry, newest first.
    $rows = @(Get-ChildItem -LiteralPath $RegistryRoot -Filter '*.json' -File -ErrorAction SilentlyContinue |
      Where-Object { $_.BaseName -match $codePattern } |
      ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } |
      Sort-Object updatedAt -Descending)
    # Each save's tickets with their live status (MAT-T219): live is true while any is open, false once
    # every one is closed or wont-do. A save from before the tickets field gets them read from its text.
    # Without the tickets CLI the listing still shows, every status as missing: Get-TicketStatus's throw is for a save (MAT-T601).
    $canCheck = [bool](Get-Command tickets -ErrorAction SilentlyContinue)
    foreach ($r in $rows) {
      $ids = @(if ($r.PSObject.Properties.Name -contains 'tickets') { ConvertTo-TicketIdList @($r.tickets) } else { Get-TicketIdsFromText @([string]$r.task, [string]$r.state, [string]$r.next) })
      $statuses = [ordered]@{}
      foreach ($id in $ids) { $st = if ($canCheck) { Get-TicketStatus $id } else { $null }; $statuses[$id] = if ($st) { $st } else { 'missing' } }
      $known = @($statuses.Values | Where-Object { $_ -ne 'missing' })
      $live = if ($known -contains 'open') { $true } elseif ($known.Count -gt 0) { $false } else { $null }
      $r | Add-Member -NotePropertyName tickets -NotePropertyValue $ids -Force
      $r | Add-Member -NotePropertyName ticketStatus -NotePropertyValue $statuses -Force
      $r | Add-Member -NotePropertyName live -NotePropertyValue $live -Force
    }
    if ($Json) { ConvertTo-Json -InputObject $rows -Depth 8 }
    elseif ($rows.Count -eq 0) { "No unconsumed handoffs in $RegistryRoot." }
    else {
      foreach ($r in $rows) {
        $label = if ($r.alias) { "$($r.code) [$($r.alias)]" } else { $r.code }
        $done = if ($r.live -eq $false) { 'DONE ' } else { '' }
        $ticketList = (@($r.tickets) | ForEach-Object { "$_ ($($r.ticketStatus[$_]))" }) -join ', '
        '{0,-30} {1,-28} {2}  {3}{4}' -f $label, $r.repo.name, $r.updatedAt, $done, $r.task
        if ($ticketList) { "    Tickets: $ticketList" }
      }
    }
    exit 0
  }
  'alias' {
    # alias -Type handoff -Code <real-code> -Alias <nickname>  (MAT-T110): attach, replace or clear
    # (blank -Alias) a human nickname on an existing unconsumed handoff, usable any time - not just
    # at /quicksave time. Aliases stay unique among unconsumed handoffs, same as codes, so
    # /quickload <nickname> is never ambiguous.
    if ([string]::IsNullOrWhiteSpace($Type)) { throw "alias requires -Type (only 'handoff' exists today)" }
    if ($Type.Trim().ToLowerInvariant() -ne 'handoff') { throw "alias type '$Type' isn't supported yet - only 'handoff' exists." }
    if ([string]::IsNullOrWhiteSpace($Code)) { throw 'alias requires -Code, the real handoff code to alias (e.g. silky-frogs)' }
    $realCode = $Code.Trim().ToLowerInvariant()
    if ($realCode -notmatch $codePattern) { throw "'$Code' is not a handoff code (expected adjective-animal, e.g. lively-oxen)." }
    $entryPath = Join-Path $RegistryRoot "$realCode.json"
    if (-not (Test-Path -LiteralPath $entryPath)) { throw "No unconsumed handoff with code '$realCode' exists in $RegistryRoot." }
    $newAlias = if ($null -eq $Alias) { '' } else { $Alias.Trim() }
    if (-not [string]::IsNullOrWhiteSpace($newAlias)) {
      # A nickname that is another live handoff's code would never resolve: load takes a live code first (MAT-T599).
      if ($newAlias.ToLowerInvariant() -ne $realCode -and (Test-Path -LiteralPath (Join-Path $RegistryRoot "$($newAlias.ToLowerInvariant()).json"))) {
        throw "'$newAlias' is the code of another unconsumed handoff; pick a different nickname."
      }
      $clash = Get-ChildItem -LiteralPath $RegistryRoot -Filter '*.json' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -match $codePattern -and $_.BaseName -ne $realCode } |
        ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } |
        Where-Object { $_.alias -and ([string]$_.alias).Trim().ToLowerInvariant() -eq $newAlias.ToLowerInvariant() } |
        Select-Object -First 1
      if ($clash) { throw "'$newAlias' already aliases handoff '$($clash.code)'; pick a different nickname, or alias that one to something else first." }
    }
    $e = Get-Content -LiteralPath $entryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]::IsNullOrWhiteSpace($newAlias)) {
      if ($e.PSObject.Properties.Name -contains 'alias') { $e.PSObject.Properties.Remove('alias') }
    } else {
      $e | Add-Member -NotePropertyName alias -NotePropertyValue $newAlias -Force
    }
    ($e | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $entryPath -Encoding UTF8
    if ($Json) { $e | ConvertTo-Json -Depth 8 }
    elseif ([string]::IsNullOrWhiteSpace($newAlias)) { "Cleared the alias on $realCode." }
    else { "Aliased $realCode as '$newAlias'. /quickload $newAlias now resolves to it." }
    exit 0
  }
  'queue' {
    # queue -Item "<text>"  add a bookmark · queue -List  show pending · queue -Drain  archive (after a save consumed them)
    $lock = Enter-RepoLock
    try {
      $q = @(Get-Queue)
      if (-not [string]::IsNullOrWhiteSpace($Item)) {
        New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
        $next = 1; if ($q.Count -gt 0) { $next = ([int](($q | Measure-Object -Property id -Maximum).Maximum)) + 1 }
        $entry = [ordered]@{ id=$next; addedAt=[DateTime]::UtcNow.ToString('o'); item=$Item }
        $q += [pscustomobject]$entry
        ConvertTo-Json -InputObject @($q) -Depth 6 | Set-Content -LiteralPath "$queuePath.$PID.new" -Encoding UTF8
        Move-Item -LiteralPath "$queuePath.$PID.new" -Destination $queuePath -Force
        if ($Json) { ConvertTo-Json -InputObject $entry } else { "Queued [$next] $Item  ($($q.Count) pending)" }
        exit 0
      }
      if ($Drain) {
        if ($q.Count -eq 0) { if ($Json) { '{"status":"empty"}' } else { 'Queue already empty.' }; exit 0 }
        Move-ToArchive $queuePath
        if ($Json) { ConvertTo-Json -InputObject @{ drained=$q.Count } } else { "Drained $($q.Count) queued item(s) into the archive." }
        exit 0
      }
      if ($Json) { ConvertTo-Json -InputObject @($q) -Depth 6 } elseif ($q.Count -eq 0) { 'Queue is empty.' } else { foreach ($e in $q) { "[$($e.id)] $($e.item)" } }
      exit 0
    } finally { Exit-RepoLock $lock }
  }
  'progress' {
    # Outside Prose, progress means subagent progress (the global /progress); Prose keeps its strand dashboard.
    if ((-not $cliDll -or -not (Test-Path -LiteralPath $cliDll)) -and -not $Universe) {
      $agentArgs=@{}; if ($Json) { $agentArgs.Json=$true }
      & (Join-Path $PSScriptRoot 'agent-progress.ps1') @agentArgs; exit $LASTEXITCODE
    }
    $cliArgs=@('--progress'); if ($Json) {$cliArgs+='--json'}; if($Universe){$cliArgs=@('--universe',$Universe)+$cliArgs}; Invoke-ProseCli $cliArgs | Write-Output; exit $LASTEXITCODE
  }
  'show' {
    if ([string]::IsNullOrWhiteSpace($Subject)) { throw 'show requires -Subject' }; $cliArgs=@('--show','--subject',$Subject); if($Aspect){$cliArgs+=@('--aspect',$Aspect)}; if($Json){$cliArgs+='--json'}; if($Universe){$cliArgs=@('--universe',$Universe)+$cliArgs}; Invoke-ProseCli $cliArgs | Write-Output; exit $LASTEXITCODE
  }
}
