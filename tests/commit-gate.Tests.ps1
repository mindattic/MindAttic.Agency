# Pester tests for shared/hooks/commit-gate.py's checkout-rewrite guard (M.ORCH-T2875). Run: Invoke-Pester .\tests
# (only when the user asks for tests - test-gate.py refuses it otherwise).
#
# The hook runs as a real child process, exactly as every CLI and the commit-msg hook run it, against a throwaway repo in
# $TestDrive. Its state goes to a per-test folder (MINDATTIC_COMMIT_GATE_DIR), never the live session-context folder.

BeforeAll {
    $script:Hook = Join-Path $PSScriptRoot '..\shared\hooks\commit-gate.py'

    function Invoke-Gate([hashtable]$Payload) {
        $out = ($Payload | ConvertTo-Json -Compress -Depth 5) | python $script:Hook
        $text = ($out -join "`n").Trim()
        if (-not $text) { return $null }
        return $text | ConvertFrom-Json
    }

    function Test-Denied([string]$Command, [string]$Session = 'me') {
        $r = Invoke-Gate @{ hook_event_name = 'PreToolUse'; session_id = $Session; tool_name = 'Bash'; cwd = $script:Repo
                            tool_input = @{ command = $Command } }
        return ($null -ne $r -and $r.hookSpecificOutput.permissionDecision -eq 'deny')
    }

    function Add-OtherAgent([string]$File = 'other.txt') {
        Set-Content (Join-Path $script:Repo $File) 'theirs'
        $p = @{ session_id = 'other'; tool_name = 'Write'; cwd = $script:Repo; tool_input = @{ file_path = (Join-Path $script:Repo $File) } }
        Invoke-Gate ($p + @{ hook_event_name = 'PreToolUse' }) | Out-Null
        Invoke-Gate ($p + @{ hook_event_name = 'PostToolUse' }) | Out-Null
    }
}

BeforeEach {
    $env:MINDATTIC_COMMIT_GATE_DIR = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    $env:MINDATTIC_TICKETS_DB = Join-Path $TestDrive 'none.db'
    $script:Repo = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $script:Repo | Out-Null
    git -C $script:Repo init -q -b main
    git -C $script:Repo config user.email t@t
    git -C $script:Repo config user.name t
    Set-Content (Join-Path $script:Repo 'f.txt') 'v1'
    git -C $script:Repo add f.txt; git -C $script:Repo commit -qm 'one'
    $script:First = (git -C $script:Repo rev-parse HEAD).Trim()
    Set-Content (Join-Path $script:Repo 'f.txt') 'v2'
    git -C $script:Repo commit -qam 'two'
}

AfterAll {
    Remove-Item Env:\MINDATTIC_COMMIT_GATE_DIR, Env:\MINDATTIC_TICKETS_DB -ErrorAction SilentlyContinue
}

Describe 'commit-gate.py refuses checkout rewrites beside a live agent (M.ORCH-T2875)' {
    It 'refuses <cmd> while another agent is live' -ForEach @(
        @{ cmd = 'git stash' }
        @{ cmd = 'git stash pop' }
        @{ cmd = 'git reset --hard HEAD' }
        @{ cmd = 'git checkout-index -a -f' }
        @{ cmd = 'git read-tree HEAD' }
        @{ cmd = 'git update-ref HEAD HEAD~1' }
        @{ cmd = 'git update-ref refs/heads/main HEAD~1' }
        @{ cmd = 'git symbolic-ref HEAD refs/heads/elsewhere' }
    ) {
        Add-OtherAgent
        Test-Denied $cmd | Should -BeTrue
    }

    It 'allows <cmd> while another agent is live' -ForEach @(
        @{ cmd = 'git stash list' }
        @{ cmd = 'git reset HEAD~1' }
        @{ cmd = 'git symbolic-ref --short HEAD' }
        @{ cmd = 'GIT_INDEX_FILE=/tmp/i git read-tree HEAD' }
        @{ cmd = 'git commit -m "fix; git stash broke (M.X-T1)" -- f.txt' }
        @{ cmd = 'MINDATTIC_REWRITE_OK=1 git stash' }
    ) {
        Add-OtherAgent
        Test-Denied $cmd | Should -BeFalse
    }

    It 'allows a rewrite with no other live agent' {
        Test-Denied 'git reset --hard HEAD' | Should -BeFalse
    }
}

Describe 'commit-gate.py commit-msg: HEAD moved without the index (M.ORCH-T2875)' {
    It 'refuses a commit whose index holds an older commit''s version beside a live agent' {
        Add-OtherAgent
        git -C $script:Repo read-tree $script:First   # index back at "one" while HEAD stays at "two"
        $msg = Join-Path $TestDrive 'msg.txt'
        Set-Content $msg 'something (M.X-T1)'
        Push-Location $script:Repo
        try { python $script:Hook git-commit-msg $msg 2>$null | Out-Null; $LASTEXITCODE | Should -Be 3 }
        finally { Pop-Location }
    }

    It 'only warns when no other agent is live' {
        git -C $script:Repo read-tree $script:First
        $msg = Join-Path $TestDrive 'msg.txt'
        Set-Content $msg 'something (M.X-T1)'
        Push-Location $script:Repo
        try { python $script:Hook git-commit-msg $msg 2>$null | Out-Null; $LASTEXITCODE | Should -Be 0 }
        finally { Pop-Location }
    }
}
