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
#
# ON A SPOKE (MAT-T685) no SQL is touched, whatever the Vault entry says: a machine whose Orchestrator settings have
# MeshStoreAccess=hub, and which isn't the MeshHubMachine itself, posts its rows to its own Gateway's loopback route
# (/mesh/hub/activity, MindAttic.Orchestrator docs/contracts/HUB_STORE.md "Activity"), which passes them to the hub. The port
# and the certificate to expect come from the running Gateway's gateway.json. All of a run's posts share HubTimeoutSeconds
# (never over 1); a prompt that doesn't get through is spooled as above and later runs drain it, HubBatchRows at a time.
# Each row carries a rowId made once and kept in the spool, so a resent row is stored once. Target "Spool" still only queues.
param([string]$SettingsPath, [string]$StateDir, [string]$DatabasesPath, [string]$OrchestratorPath, [string]$GatewayPath, [string]$MeshPath)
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
    $row = @{ rowId = [guid]::NewGuid().ToString(); at = [datetime]::UtcNow.ToString('o'); proj = [string]$project; cwd = [string]$cwd; sid = [string]$sessionId; content = [string]$prompt }

    # ---- settings ----
    $cfg = @{ Target = 'Server'; TimeoutSeconds = 3; DrainMax = 200; DatabaseEntry = 'ClaudeActivity'; HubTimeoutSeconds = 1; HubBatchRows = 25 }
    if (-not $SettingsPath) { $SettingsPath = Join-Path $env:APPDATA 'MindAttic\ClaudeActivity\prompt-log.json' }
    if (-not $StateDir) { $StateDir = Join-Path $env:LOCALAPPDATA 'MindAttic\ClaudeActivity' }
    if (-not $DatabasesPath) { $DatabasesPath = Join-Path $env:APPDATA 'MindAttic\Databases\providers.json' }
    if (-not $OrchestratorPath) { $OrchestratorPath = Join-Path $env:LOCALAPPDATA 'MindAttic\Orchestrator\settings.json' }
    if (-not $GatewayPath) { $GatewayPath = Join-Path $env:LOCALAPPDATA 'MindAttic\MindAttic.Orchestrator\gateway\gateway.json' }
    if (-not $MeshPath) { $MeshPath = Join-Path $env:APPDATA 'MindAttic\Mesh\database.json' }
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
    # The queue files this run may drain: the spool, renamed so only this run has it, and any left by a run that died draining.
    function Get-SpoolClaims {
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
        $claims
    }
    # Ends a claim: the lines still to do go back to the spool.
    function Complete-Claim([string]$claim, [string[]]$left) {
        if (Add-Spool $left) { Remove-Item -LiteralPath $claim -Force -ErrorAction SilentlyContinue }
        else {
            # The spool stayed locked: keep the rows still to do in the claim, which a later run drains as left behind.
            try { [IO.File]::WriteAllLines($claim, $left, (New-Object Text.UTF8Encoding $false)) } catch { }
        }
    }
    function Read-Json([string]$path) {
        try { if (Test-Path -LiteralPath $path) { return [IO.File]::ReadAllText($path) | ConvertFrom-Json } } catch { }
        $null
    }
    # Whether this machine reaches shared data only through the hub (the Orchestrator's MeshHubOptions.IsSpoke): its settings
    # say so, or, where they don't name it, the arguments its Gateway runs with.
    function Test-Spoke($gateway) {
        $settings = Read-Json $OrchestratorPath
        $access = "$($settings.meshStoreAccess)".Trim(); $hub = "$($settings.meshHubMachine)".Trim()
        $config = "$($gateway.config)"
        if (-not $access -and $config -match '--mesh-store-access\s+"?([^\s"]+)') { $access = $Matches[1] }
        if (-not $hub -and $config -match '--mesh-hub-machine\s+"?([^\s"]+)') { $hub = $Matches[1] }
        if ($access -ne 'hub') { return $false }
        $machine = "$((Read-Json $MeshPath).Machine)".Trim()
        if (-not $machine) { $machine = $env:COMPUTERNAME }
        $hub -ne $machine
    }
    # Posts rows to this machine's Gateway: @{ Status; Error }, or a throw when it can't be reached or $hubLimit has passed. By
    # hand over SslStream, so that every wait is bounded and the certificate is checked before a prompt leaves this process.
    function Send-HubRows($gateway, [object[]]$rows) {
        $wait = { param($task) $ms = [int](($hubLimit - $clock.Elapsed.TotalSeconds) * 1000)
            if ($ms -le 0 -or -not $task.Wait($ms)) { throw 'the Gateway did not answer in time' } }
        $body = [Text.Encoding]::UTF8.GetBytes((@{ rows = @($rows | ForEach-Object {
            $at = if ($_.at -is [datetime]) { $_.at.ToUniversalTime().ToString('o') } else { [string]$_.at }
            @{ rowId = [string]$_.rowId; receivedAtUtc = $at; project = [string]$_.proj; cwd = [string]$_.cwd; sessionId = [string]$_.sid; content = [string]$_.content }
        }) } | ConvertTo-Json -Depth 4 -Compress))
        $head = [Text.Encoding]::ASCII.GetBytes("POST /mesh/hub/activity HTTP/1.0`r`nHost: localhost:$($gateway.port)`r`nContent-Type: application/json`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
        $tcp = New-Object Net.Sockets.TcpClient
        try {
            & $wait $tcp.ConnectAsync([Net.IPAddress]::Loopback, [int]$gateway.port)
            # Takes any certificate here, as it is self-signed; the pin below decides. A script block can't be this callback:
            # it is called on a thread with no runspace.
            $x = [Linq.Expressions.Expression]
            $any = $x::Lambda([Net.Security.RemoteCertificateValidationCallback], $x::Constant($true), [Linq.Expressions.ParameterExpression[]]@(
                $x::Parameter([object]), $x::Parameter([Security.Cryptography.X509Certificates.X509Certificate]),
                $x::Parameter([Security.Cryptography.X509Certificates.X509Chain]), $x::Parameter([Net.Security.SslPolicyErrors]))).Compile()
            $ssl = New-Object Net.Security.SslStream($tcp.GetStream(), $false, $any)
            & $wait $ssl.AuthenticateAsClientAsync('localhost', $null, [Security.Authentication.SslProtocols]::Tls12, $false)
            $sha = [Security.Cryptography.SHA256]::Create()
            $seen = [BitConverter]::ToString($sha.ComputeHash($ssl.RemoteCertificate.GetRawCertData())).Replace('-', '')
            if ($seen -ne "$($gateway.certSha256)") { throw "the certificate on the Gateway's port isn't the Gateway's" }
            $request = [byte[]]($head + $body)
            & $wait $ssl.WriteAsync($request, 0, $request.Length)
            $answer = New-Object IO.MemoryStream; $buffer = New-Object byte[] 8192
            while ($true) {
                $read = $ssl.ReadAsync($buffer, 0, $buffer.Length)
                & $wait $read
                if ($read.Result -le 0) { break }
                $answer.Write($buffer, 0, $read.Result)
            }
            $text = [Text.Encoding]::UTF8.GetString($answer.ToArray())
            if ($text -notmatch '^HTTP/1\.\d (\d{3})') { throw 'the Gateway gave no HTTP answer' }
            $status = [int]$Matches[1]; $why = ''
            if ($status -ne 200) { try { $why = [string](($text -split "`r`n`r`n", 2)[1] | ConvertFrom-Json).error } catch { } }
            @{ Status = $status; Error = $why }
        }
        finally { $tcp.Close() }
    }
    # Which of the rows the hub will never store, from its answer: the one it names, or a lone one over the size cap; -1 for none.
    function Get-BadRow($answer, [int]$count) {
        if ($answer.Status -eq 403 -and $answer.Error -match '^row (\d+):' -and [int]$Matches[1] -lt $count) { return [int]$Matches[1] }
        if ($answer.Status -eq 413 -and $count -eq 1) { return 0 }
        -1
    }
    $line = $row | ConvertTo-Json -Compress

    if ($cfg.Target -eq 'Spool') { [void](Add-Spool @($line)); exit 0 }

    $gateway = Read-Json $GatewayPath
    if (Test-Spoke $gateway) {
        $rejected = Join-Path $StateDir 'rejected.jsonl'
        $seconds = [double]1
        try { $seconds = [double]$cfg.HubTimeoutSeconds } catch { }
        if ($seconds -le 0 -or $seconds -gt 1) { $seconds = 1 }
        $hubLimit = $clock.Elapsed.TotalSeconds + $seconds
        try {
            if (-not $gateway -or -not $gateway.port -or -not $gateway.certSha256) { throw 'the Gateway is not running' }
            $answer = Send-HubRows $gateway @($row)
            if ($answer.Status -ne 200) {
                if ((Get-BadRow $answer 1) -eq 0 -and (Add-Spool @($line) $rejected)) { $line = $null }
                throw "the hub refused a prompt: $($answer.Status) $($answer.Error)"
            }
            $line = $null                                    # stored: nothing to queue for this prompt

            $done = 0; $size = [Math]::Max(1, [int]$cfg.HubBatchRows); $stop = $false
            foreach ($claim in @(Get-SpoolClaims)) {
                $left = [string[]]@([IO.File]::ReadAllLines($claim) | Where-Object { $_.Trim() })
                try {
                    # Rows from before rowId get theirs in the file before they are sent, so that a resend is the same row.
                    $new = $false; $rows = @()
                    $left = [string[]]@(foreach ($text in $left) {
                        $q = $null
                        try { $q = $text | ConvertFrom-Json } catch { }
                        if (-not $q -or -not $q.content) { $new = $true; continue }   # a torn line can never be stored: drop it
                        if (-not $q.rowId) {
                            $q | Add-Member -NotePropertyName rowId -NotePropertyValue ([guid]::NewGuid().ToString()) -Force
                            $new = $true; $text = $q | ConvertTo-Json -Compress
                        }
                        $rows += $q; $text
                    })
                    if ($new) { [IO.File]::WriteAllLines($claim, $left, (New-Object Text.UTF8Encoding $false)) }
                    while (-not $stop -and $left.Count -gt 0 -and $done -lt [int]$cfg.DrainMax) {
                        $n = [Math]::Min($size, $left.Count)
                        $answer = Send-HubRows $gateway @($rows[0..($n - 1)])
                        if ($answer.Status -eq 200) {
                            $done += $n
                            $left = [string[]]@($left | Select-Object -Skip $n); $rows = @($rows | Select-Object -Skip $n)
                            continue
                        }
                        $bad = Get-BadRow $answer $n
                        if ($bad -ge 0) {
                            if (-not (Add-Spool @($left[$bad]) $rejected)) { $stop = $true; break }
                            Write-LastError "a queued prompt was set aside in rejected.jsonl: $($answer.Error)"
                            $keep = @(0..($left.Count - 1) | Where-Object { $_ -ne $bad })
                            $left = [string[]]@($keep | ForEach-Object { $left[$_] }); $rows = @($keep | ForEach-Object { $rows[$_] })
                        }
                        elseif ($answer.Status -eq 413) { $size = [Math]::Max(1, [int][Math]::Floor($n / 2)) }
                        else { throw "the hub refused queued prompts: $($answer.Status) $($answer.Error)" }
                    }
                }
                catch { $stop = $true; Write-LastError $_.Exception.Message }
                finally { Complete-Claim $claim $left }
            }
        }
        catch {
            Write-LastError $_.Exception.Message
            if ($line) { [void](Add-Spool @($line)) }
        }
        exit 0
    }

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
            $done = 0
            foreach ($claim in @(Get-SpoolClaims)) {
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
                Complete-Claim $claim $left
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
