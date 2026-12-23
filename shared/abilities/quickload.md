---
name: quickload
description: Restore a /quicksave handoff and resume exactly where it left off - this repo's latest, an archive number, a shareable code from any login, or "all" to resume every open CLI's repo through the dashboard's Quick Load All.
argument-hint: "[handoff code, e.g. lively-oxen | archive number, e.g. 1 | all | omit or 0 for the live handoff]"
claude-only: false
claude-allowed-tools: Read, PowerShell, Bash
---
# Quickload - restore the handoff

Global MindAttic command - the counterpart to `/quicksave`, works in any repo under the workspace
root with no per-project setup. The live handoff is conceptually save `0`; archives are `.1`, `.2`,
... (most recent archive is `.1`, shifting up as older saves accumulate). `/quickload` with no
argument and `/quickload 0` are **the same command**. A word-word argument (e.g. `lively-oxen`) is
a shareable handoff code; any other word (e.g. `SHADOW`) is tried as a nickname set by `/alias`
(MAT-T110) - the runner resolves either one the same way, so just pass through whatever the user
typed.

## 0. Find the shared runner

Walk up from the current directory until you find a folder containing
`MindAttic.Agency\prose-agent.ps1` as an immediate child (that's the MindAttic workspace
root). In an orchestrator worktree (outside the workspace), use
`<workspace root>\MindAttic.Agency\prose-agent.ps1` (the workspace root: `%MINDATTIC_WORKSPACE%`, e.g. `D:\Projects\MindAttic`). If you can't find it, tell the
user this repo isn't under a MindAttic workspace and stop.

## Every open CLI - `/quickload all` (M.ORCH-T2070)

`all` (any case) is not a code or a nickname: it resumes the latest quicksave in **every** open
CLI's repo, the same as the MindAttic.Orchestrator dashboard's Quick Load All (Quicksave button's
menu). Run:

```powershell
orchestrator quickload-all
```

It hands the request to the running dashboard, which restores the newest save state (or the newer
session-restore autosave): any closed tab is reopened, every CLI gets `/quickload` on its repo's
handoff (or a "carry on" when it has none), then its `/crossrepo` and `/allocate` as they were. It
waits for the dashboard to finish and prints one line per CLI it resumed.

- Relay its output to the user: how many CLIs were resumed, each resumed CLI's line, and its note.
- This CLI is usually one of the open CLIs too, so a `/quickload` for its own repo arrives here
  as the next prompt: when it does, run it like any other `/quickload` and carry on from it.
- If it says no dashboard is running: tell the user there are no hosted CLIs to load into, and
  offer to run a plain `/quickload` here instead. Don't type into other terminals yourself.
- If it timed out waiting: say the dashboard is still working through it (its toast reports the
  outcome), and stop.

## A handoff code or nickname - `/quickload <code>` (e.g. `/quickload lively-oxen` or `/quickload SHADOW`)

Loads that exact handoff from the machine-wide registry, whichever login and folder saved it - a
literal code and a nickname set by `/alias` both work here, tried in that order:

```powershell
& <workspace-root>\MindAttic.Agency\prose-agent.ps1 load <code-or-nickname> -RepoRoot (Get-Location)
```

- If it reports neither a code nor a nickname matched: tell the user, and stop. (`/quicksaves` lists
  every pending one with its code and nickname, if they want to pick one.)
- Otherwise it prints Code / Repo (with worktree and branch) / Saved by / Task / Decisions /
  State / Next / Universe / Updated and any queued bookmarks, and consumes the code (archived to
  the registry's `consumed\` folder, never deleted; the code is free for reuse). A code that was
  already consumed is recalled read-only, with a note saying so.
  1. Briefly confirm what you're resuming (one line), including the code.
  2. If the **Repo** path is not the current folder, the work lives there: say so, and work in
     that repo/worktree (subject to the usual one-repo-per-window rules).
  3. Pick up the **Task**, honor every **Decision**, and continue from **Next** without
     re-asking anything already settled.

## No argument, or `0` - `/quickload` / `/quickload 0`

Run, from the current repo root:

```powershell
& <workspace-root>\MindAttic.Agency\prose-agent.ps1 load -RepoRoot (Get-Location)
```

- If it reports no handoff exists: tell the user there's nothing to restore, and stop.
- Otherwise it prints the same fields, and - as a side effect - archives the live handoff to
  `.agent\agent-session.json.001` (older archives shift up) and consumes its shareable code.
  That's expected: it is consumed for resume purposes only, never lost.
  1. Briefly confirm to the user what you're resuming (one line).
  2. Pick up the **Task**, honor every **Decision**, and continue from **Next** without
     re-asking anything already settled.

## A positive number - `/quickload <N>` (e.g. `/quickload 1`, `/quickload 3`)

The runner has no subcommand for this - recall one specific archive directly and read-only,
**without consuming or rotating anything**:

1. Read `.agent\agent-session.json.NNN` in the current repo root, zero-padded to 3 digits
   (`.001`, `.002`, ...).
2. If that exact archive doesn't exist: tell the user, list the archive numbers that *do* exist
   (`.agent\agent-session.json.*` in the repo root), and stop. Don't guess which one they meant.
3. If it exists: treat its `task` / `decisions` / `state` / `next` fields as your authoritative
   working memory for this session, same as the no-argument case - but leave every file on disk
   exactly as it is. This is a read-only recall ("what was I doing two saves ago"), not a
   consume-and-resume.
   - Briefly confirm which archive you loaded (e.g. "Resuming from agent-session.json.003: ...").
   - Pick up its **Task**, honor its **Decisions**, and continue from its **Next** without
     re-asking anything already settled. If the live handoff or a more recent archive describes a
     *different* task, say so - the user asked for this specific one on purpose, but a stale plan
     is worth flagging.

If `MindAttic.Agency` isn't checked out in the workspace, use the same path under `mindattic-agent-standard`.
