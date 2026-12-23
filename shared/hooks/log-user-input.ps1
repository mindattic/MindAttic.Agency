# Logs every user prompt, across every project, to a shared cross-project DB
# (ClaudeActivity.UserInputLog) with a Project column derived from cwd. Never blocks or fails the
# actual prompt submission: every path ends in exit 0, and the database work has a hard time limit.
#
# WHERE IT WRITES (MAT-T148, MAT-T570) is a setting, %APPDATA%\MindAttic\ClaudeActivity\prompt-log.json:
#     { "Target": "Server" | "Spool", "TimeoutSeconds": 3, "DatabaseEntry": "ClaudeActivity", "DrainMax": 200 }
# No file, or no Target, means "Server".
#   Server  the ClaudeActivity database on mindattic-01, through the MindAttic Vault Databases entry named by
#           DatabaseEntry in %APPDATA%\MindAttic\Databases\providers.json (host, port, database, user,
#           trustServerCertificate, and a passwordFile sealed with DPAPI for this Windows user), resolved the way
#           MindAttic.Vault's DatabaseRegistry.Resolve does. The password is unsealed in memory only, for this
#           connection: it is never written, echoed or logged, and last-error.txt never holds it.
#   Spool   no database at all: the row is only queued, to be inserted by the first run that targets the server.
# The (localdb)\MSSQLLocalDB default and the Azure SQL target are gone (MAT-T570, part of the LocalDB to
# mindattic-01 move); any other Target value is treated as "Server".
# TIME LIMIT: unseal + connect + insert (+ draining) share TimeoutSeconds. Whatever cannot be written in
# time, or fails for any reason (the server is down, the entry or its passwordFile is missing), is appended to
# %LOCALAPPDATA%\MindAttic\ClaudeActivity\spool.jsonl with its own timestamp, and the next run that reaches the
# database inserts it (at least once: a run killed while draining can insert a queued row twice). So nothing is
# lost while mindattic-01 is unreachable. A queued row the database itself refuses is set aside in rejected.jsonl
# beside the spool, so it doesn't hold up the rows behind it.
param([string]$SettingsPath, [string]$StateDir, [string]$DatabasesPath)
try {
    # The hook JSON is UTF-8; [Console]::In would decode it with the OEM codepage on PowerShell 5.1.
    $raw = (New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding $false))).ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
    $payload = $raw | ConvertFrom-Json
    $prompt = $payload.prompt
    $sessionId = $payload.session_id
    $cwd = $payload.cwd
    if ([string]::IsNullOrWhiteSpace($prompt)) { exit 0 }

    $project = ""
    if (-not [string]::IsNullOrWhiteSpace($cwd)) {
        $project = Split-Path -Path $cwd -Leaf
    }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $row = @{ at = [datetime]::UtcNow.ToString('o'); proj = [string]$project; cwd = [string]$cwd; sid = [string]$sessionId; content = [string]$prompt }

    # ---- settings ----
    $cfg = @{ Target = 'Server'; TimeoutSeconds = 3; DrainMax = 200; DatabaseEntry = 'ClaudeActivity' }
    if (-not $SettingsPath) { $SettingsPath = Join-Path $env:APPDATA 'MindAttic\ClaudeActivity\prompt-log.json' }
    if (-not $StateDir) { $StateDir = Join-Path $env:LOCALAPPDATA 'MindAttic\ClaudeActivity' }
    if (-not $DatabasesPath) { $DatabasesPath = Join-Path $env:APPDATA 'MindAttic\Databases\providers.json' }
    try {
        if (Test-Path -LiteralPath $SettingsPath) {
            $file = Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json
            foreach ($k in @($cfg.Keys)) { $p = $file.PSObject.Properties[$k]; if ($p -and $null -ne $p.Value -and "$($p.Value)" -ne '') { $cfg[$k] = $p.Value } }
        }
    }
    catch { }
    $limit = [double]$cfg.TimeoutSeconds; if ($limit -le 0) { $limit = 3 }
    function Remaining { [int][Math]::Max(1, [Math]::Ceiling($limit - $clock.Elapsed.TotalSeconds)) }
    function Expired { $clock.Elapsed.TotalSeconds -ge $limit }
    $spool = Join-Path $StateDir 'spool.jsonl'

    # The state folder holds prompts (the queue): this user only.
    function Initialize-StateDir {
        if (Test-Path -LiteralPath $StateDir) { return }
        New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
        try {
            $acl = New-Object Security.AccessControl.DirectorySecurity
            $acl.SetAccessRuleProtection($true, $false)
            $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule([Security.Principal.WindowsIdentity]::GetCurrent().User, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
            [IO.Directory]::SetAccessControl($StateDir, $acl)
        }
        catch { }
    }
    # Returns whether the lines are in the file; callers must swallow that, since this hook's output reaches the CLI.
    function Add-Spool([string[]]$lines, [string]$file = $spool) {
        if (-not $lines -or $lines.Count -eq 0) { return $true }
        Initialize-StateDir
        $text = ($lines -join "`n") + "`n"
        for ($i = 0; $i -lt 20; $i++) {          # another CLI's hook may hold the file for a moment
            try { [IO.File]::AppendAllText($file, $text, (New-Object Text.UTF8Encoding $false)); return $true } catch { Start-Sleep -Milliseconds 25 }
        }
        return $false
    }
    function Write-LastError([string]$message) {
        try { Initialize-StateDir; [IO.File]::WriteAllText((Join-Path $StateDir 'last-error.txt'), ("{0} {1}`r`n" -f [datetime]::UtcNow.ToString('s'), $message)) } catch { }
    }
    # The Vault Databases entry as a SqlClient connection string (MindAttic.Vault DatabaseRegistry.Resolve):
    # Encrypt=True, TrustServerCertificate as the entry says, the passwordFile's DPAPI seal opened in memory.
    # Errors name the entry and file but never carry the password.
    function Resolve-VaultDatabase([string]$name) {
        if (-not (Test-Path -LiteralPath $DatabasesPath)) { throw "no Vault Databases file at $DatabasesPath" }
        $all = Get-Content -LiteralPath $DatabasesPath -Raw | ConvertFrom-Json
        $entry = $null
        foreach ($p in $all.PSObject.Properties) { if ($p.Name -ieq $name) { $entry = $p.Value; break } }
        if (-not $entry -or -not $entry.host -or -not $entry.database) { throw "the Vault Databases entry '$name' is missing or has no host and database" }
        $sb = New-Object Data.SqlClient.SqlConnectionStringBuilder
        $sb['Data Source'] = if ($entry.port) { "$(([string]$entry.host).Trim()),$($entry.port)" } else { ([string]$entry.host).Trim() }
        $sb['Initial Catalog'] = ([string]$entry.database).Trim()
        if ($entry.user) {
            $sb['User ID'] = ([string]$entry.user).Trim()
            $password = [string]$entry.password
            if (-not $password -and $entry.passwordFile) {
                $sealedPath = [Environment]::ExpandEnvironmentVariables(([string]$entry.passwordFile).Trim())
                if (-not [IO.Path]::IsPathRooted($sealedPath)) { $sealedPath = Join-Path (Split-Path -Parent $DatabasesPath) $sealedPath }
                if (-not (Test-Path -LiteralPath $sealedPath)) { throw "the passwordFile of '$name' doesn't exist" }
                $sealed = Get-Content -LiteralPath $sealedPath -Raw | ConvertFrom-Json
                if (-not $sealed.Login -or -not $sealed.Protected) { throw "the passwordFile of '$name' has no Login and Protected" }
                if ([string]$sealed.Login -ine $sb['User ID']) { throw "the passwordFile of '$name' is for another login" }
                $hex = [string]$sealed.Protected
                $bytes = New-Object byte[] ($hex.Length / 2)
                for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16) }
                Add-Type -AssemblyName System.Security
                try { $password = [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect($bytes, $null, 'CurrentUser')) }
                catch { throw "the passwordFile of '$name' doesn't unseal for this Windows user" }
            }
            $sb['Password'] = $password
        }
        else { $sb['Integrated Security'] = $true }
        $sb['Encrypt'] = $true
        $sb['TrustServerCertificate'] = ($entry.trustServerCertificate -eq $true)
        $sb['Connect Timeout'] = Remaining
        $sb['Pooling'] = $false
        $sb['ConnectRetryCount'] = 0
        $sb['Application Name'] = 'log-user-input'
        $sb.ConnectionString
    }
    $line = $row | ConvertTo-Json -Compress

    if ($cfg.Target -eq 'Spool') { [void](Add-Spool @($line)); exit 0 }

    try {
        Add-Type -AssemblyName System.Data
        $conn = New-Object System.Data.SqlClient.SqlConnection (Resolve-VaultDatabase ([string]$cfg.DatabaseEntry))
        if (Expired) { throw 'out of time after reading the Vault entry' }
        $conn.Open()
        try {
            $insert = {
                param($r)
                $cmd = $conn.CreateCommand()
                $cmd.CommandTimeout = Remaining
                $cmd.CommandText = "INSERT INTO UserInputLog (ReceivedAtUtc, Project, Cwd, SessionId, Content) VALUES (@at, @proj, @cwd, @sid, @content)"
                $at = $cmd.Parameters.Add('@at', [Data.SqlDbType]::DateTime2)
                $at.Value = [datetime]::Parse([string]$r.at, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
                $cmd.Parameters.AddWithValue("@proj", [string]$r.proj) | Out-Null
                $cmd.Parameters.AddWithValue("@cwd", [string]$r.cwd) | Out-Null
                $cmd.Parameters.AddWithValue("@sid", [string]$r.sid) | Out-Null
                $cmd.Parameters.AddWithValue("@content", [string]$r.content) | Out-Null
                $cmd.ExecuteNonQuery() | Out-Null
            }
            if (Expired) { throw 'out of time after connecting' }
            & $insert $row
            $line = $null                                    # written: nothing to queue for this prompt

            # ---- drain what earlier runs queued, while there is time left ----
            $claims = @()
            if ((Test-Path -LiteralPath $spool) -and -not (Expired)) {
                $claim = Join-Path $StateDir ("spool-{0}-{1}.draining" -f $PID, [datetime]::UtcNow.Ticks)
                try {
                    Move-Item -LiteralPath $spool -Destination $claim -ErrorAction Stop; $claims += $claim   # the rename is the claim: one hook wins
                    # The rename keeps the spool's old write time; stamp it now so another run doesn't take a fresh claim for a dead one.
                    try { [IO.File]::SetLastWriteTimeUtc($claim, [datetime]::UtcNow) } catch { }
                } catch { }
            }
            # a claim left behind by a run that died while draining
            $claims += @(Get-ChildItem -LiteralPath $StateDir -Filter 'spool-*.draining' -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTimeUtc -lt [datetime]::UtcNow.AddMinutes(-5) -and $claims -notcontains $_.FullName } | ForEach-Object { $_.FullName })
            $done = 0
            foreach ($claim in $claims) {
                $queued = @([IO.File]::ReadAllLines($claim) | Where-Object { $_.Trim() })
                $left = @()
                for ($i = 0; $i -lt $queued.Count; $i++) {
                    if ((Expired) -or $done -ge [int]$cfg.DrainMax) { $left = @($queued[$i..($queued.Count - 1)]); break }
                    $q = $null
                    try { $q = $queued[$i] | ConvertFrom-Json } catch { }
                    if (-not $q -or -not $q.content) { continue }                     # a torn line can never be inserted: drop it
                    try { & $insert $q; $done++ }
                    catch {
                        # Refused on a working connection with time left: this row is the problem, not the server.
                        if ("$($conn.State)" -eq 'Open' -and -not (Expired) -and (Add-Spool @($queued[$i]) (Join-Path $StateDir 'rejected.jsonl'))) {
                            Write-LastError "a queued prompt was set aside in rejected.jsonl: $($_.Exception.Message)"; continue
                        }
                        $left = @($queued[$i..($queued.Count - 1)]); break
                    }
                }
                if (Add-Spool $left) { Remove-Item -LiteralPath $claim -Force -ErrorAction SilentlyContinue }
                else {
                    # The spool stayed locked: keep the rows still to do in the claim, which a later run drains as left behind.
                    try { [IO.File]::WriteAllLines($claim, $left, (New-Object Text.UTF8Encoding $false)) } catch { }
                }
            }
        }
        finally { $conn.Close() }
    }
    catch {
        Write-LastError $_.Exception.Message
        if ($line) { [void](Add-Spool @($line)) }
    }
}
catch {
    # Non-fatal - never block the user's prompt on a logging failure.
}
exit 0
