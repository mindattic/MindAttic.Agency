---
name: quicksave
description: Save the current discussion as a handoff so it survives /clear; restore with a bare 'do', /quickload, or /quickload <code> from any login's CLI.
argument-hint: "[optional note to emphasize what matters most]"
claude-only: false
claude-allowed-tools: PowerShell, Bash, Read
---
# Quicksave

Global MindAttic command - works in any repo under the workspace root, with no per-project setup.
It's a thin alias for the shared runner's `save`: the runner owns the handoff file and its
archiving (never overwritten, never deleted - an unconsumed prior save is shifted to
`.agent\agent-session.json.001`, older ones shifting up). This alias only fills in what to save.

Every save also gets a short shareable code (adjective-animal, e.g. `lively-oxen`) and is recorded
in the machine-wide handoff registry (`%LOCALAPPDATA%\MindAttic\handoffs`, shared by every login),
with the repo/worktree it was made in. `/quickload <code>` loads that exact handoff from any
login's CLI, in any folder.

## 1. Find the shared runner

Walk up from the current directory until you find a folder containing
`MindAttic.Agency\prose-agent.ps1` as an immediate child (that folder is the MindAttic
workspace root; the current repo is one of its direct subfolders). In an orchestrator worktree
(outside the workspace), use `<workspace root>\MindAttic.Agency\prose-agent.ps1` (the workspace root: `%MINDATTIC_WORKSPACE%`, e.g. `D:\Projects\MindAttic`).
If you can't find it, tell the user this repo isn't under a MindAttic workspace and stop - don't
guess a path.

## 2. Compose the handoff

Write four fields about the *current* discussion - what a fresh session needs to resume without
re-asking anything. Be concrete: file paths, names, ids, exact commands. If `$ARGUMENTS` is
non-empty, it's a nickname (e.g. `SHADOW`) - lead **Task** with it too, for readability, but the
nickname itself is set as a real alias in step 4, not just embedded in the text.

- **Task** - the one thing we are mid-work on, as a resumable instruction.
- **Decisions** - what is settled and must not be re-litigated.
- **State** - what's done, what's in flight, the last action and its result.
- **Next** - the next concrete steps, numbered, the very next action first.
- **Tickets** - the IDs of every ticket this session worked on (e.g. `MAT-T219,M.ORCH-T1611`). A
  quicksave saves a set of tickets and their progress (MAT-T219): `/quicksaves` marks it DONE once
  every one of them is closed, so list them all.

## 3. Save it

Run it from the current repo root with PowerShell (single-quote the strings, doubling any `'`
inside them):

```powershell
& <workspace-root>\MindAttic.Agency\prose-agent.ps1 save -RepoRoot (Get-Location) `
  -Tickets '<ID>,<ID>' -Task '<task>' -Decisions '<decisions>' -State '<state>' -Next '<next>'
```

It prints the handoff code it picked and the tickets it recorded (a `tickets` array in the handoff
and its registry entry). Left out, `-Tickets` is filled from the ticket IDs named in Task, State and
Next. IDs that aren't in the ticket database are dropped with a warning, and the save is refused
(exit code 2) when no real ticket is left. Only when the session truly worked on no ticket (pure
research, say), pass `-NoTickets` instead of `-Tickets` and say why in **Task**; it records
`tickets: []`.

## 4. Alias it, if `$ARGUMENTS` was non-empty (MAT-T110)

```powershell
& <workspace-root>\MindAttic.Agency\prose-agent.ps1 alias -Type handoff -Code '<the printed code>' -Alias '<the nickname from $ARGUMENTS>' -RepoRoot (Get-Location)
```

If it reports the nickname is already taken by a different code, tell the user that plainly
(naming the other code) rather than silently skipping the alias - the save itself already
succeeded either way. Skip this step entirely when `$ARGUMENTS` was empty.

## 5. Confirm

Tell the user in one line that it's saved and give the code (and nickname, if one was set): run
`/clear`, then type `do` (or `/quickload`) here, or `/quickload <code or nickname>` from any
login's CLI. Do nothing else.

If `MindAttic.Agency` isn't checked out in the workspace, use the same path under `mindattic-agent-standard`.
