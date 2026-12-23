---
name: tests
description: Alias of /test - run the current repo's entire test suite, name every failure, and file a fix ticket for each.
argument-hint: "[optional repo name, when not standing in one]"
claude-only: false
claude-allowed-tools: PowerShell, Bash, Read, Grep, Glob
---
# /tests - alias of /test

Read the `test` ability (in Claude Code: `~/.claude/commands/test.md`, source
`MindAttic.Agency/shared/commands/test.md` under the MindAttic workspace root) and follow
it exactly, with `$ARGUMENTS` as its arguments. Don't keep a second copy of its steps here.

If `MindAttic.Agency` isn't checked out in the workspace, use the same path under `mindattic-agent-standard`.
