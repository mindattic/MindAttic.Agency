---
name: split
description: Move the work this CLI is carrying for other repos into new CLIs - /split [<repo>[,<repo>]|auto] [--account <who>|--ask] gathers the off-repo tickets, the owner's words about them, queued prompts, decisions and running subagents, groups them by repo, and starts one CLI per repo with a brief, its queued prompts and its subagents' reports.
argument-hint: "[<repo>[,<repo>]|auto] [--account <who>|--ask]"
claude-only: false
claude-allowed-tools: PowerShell, Bash, Read, Write, AskUserQuestion
---
# /split - hand off-repo work to new CLIs

Global MindAttic command (M.ORCH-T5311, M.ORCH-T5334). A CLI belongs to one repo. When this session
has picked up work for other repos (tickets filed or worked there, requests about them, queued prompts
naming them, subagents running in them), /split moves each of those repos to a CLI of its own, through
`orchestrator split` (MindAttic.Orchestrator, M.ORCH-T5331). The user typed this, so it is their
explicit ask to start those CLIs; nothing else is needed to approve them.

## 1. Read the arguments

`$ARGUMENTS` is `[<repo>[,<repo>]|auto] [--account <who>|--ask]`:
- Repos named: split only those (workspace repo folder names, case-insensitive; an unknown one, say so
  and stop). `auto` or nothing: every repo other than this CLI's own that step 2 finds work for.
- `--account <who>`: every new CLI goes on that login. `<who>` is a login's email, the part before the
  @, name, alias or initials; resolve it against `orchestrator accounts --json` (case-insensitive). No
  match, say so with the logins and stop; more than one, ask which one (AskUserQuestion, one option per
  login). `--ask`, or no `--account`: ask per repo in step 3.
- This CLI's own repo is the one the current directory is in. It is never split off.

## 2. Gather

From this session, everything that belongs to a repo other than this CLI's own:
- **Tickets**: every ticket ID this session filed, worked, noted or was asked about in another repo.
  Check each with `tickets ticket show <ID> --json`; keep the open ones, with their `requires` and
  `prerequisites`.
- **The owner's words**: each thing the user asked about that work, quoted verbatim with its date,
  not paraphrased.
- **Queued prompts**: `orchestrator clis queue list $env:MINDATTIC_TERM_ID --json` (this CLI's own
  queue). Note which items are about each repo, and whether each names the repo (step 5 needs it).
- **Decisions and rules**: what was settled about the work (a design choice, a file layout, what not
  to touch, a login or pace constraint), and any rule the user stated for it.
- **In flight**: subagents and background tasks still running on that work (their agent id or task
  id, what each is doing, which ticket), and any uncommitted edits this session made in that repo's
  checkout (`git status --short` there; name the paths, never move or stash them).

Group all of it by repo. A repo with nothing in it is left out. Nothing at all: say "Nothing here
belongs to another repo." and stop.

## 3. Choose the login per repo

Unless `--account` was given, show the user each repo's bundle in a few lines (its tickets, how many
queued prompts, what is running) and ask which login to open it on: AskUserQuestion, one question per
repo, the options the signed-in logins from `orchestrator accounts --json` with this CLI's own login
first and marked as the default. Use each answer's full email.

## 4. Write the brief

For each repo write `<scratch>\split-<repo>.md`, where `<scratch>` is this session's scratchpad
directory (else a new folder under `%TEMP%`). It is the new CLI's first prompt, so write it to that
CLI, plainly:

```
You are taking over <repo> work split off from the <this repo> CLI (session <MINDATTIC_TERM_ID>,
login <this login's email>) on <date> with /split. Work only in <repo>.

Tickets, in build order (each one's open prerequisites before it):
- <ID> <summary> - <state: open, half done (what is done), blocked on X>
...

What the owner said (verbatim):
- <date>: "<quote>"
...

Decisions and rules:
- <each decision or rule, with why when it was given>

In flight:
- Subagent <agent id> (<what it is doing, ticket>): still running in the old CLI; its hand-back
  report will be typed here when it finishes. Don't redo its work before then.
- Uncommitted edits in <repo>: <paths> (made by the old session; check them before editing).

Queued prompts for <repo> move to this CLI's queue and run after this brief.

Start with <first ticket in build order>.
```

Build order: a ticket's open prerequisites before it, then the order `orchestrator queue` gives.
Leave out any section with nothing in it. Never put secrets or tokens in the brief.

## 5. Split

For each repo, from PowerShell in this CLI:

```powershell
orchestrator split <repo> --account <email> --brief "<scratch>\split-<repo>.md" --ticket <ID> --ticket <ID> ... --forward-from <agent id> ...
```

- One `--ticket` per open ticket in the group; `orchestrator split` checks them all before starting
  anything and refuses a missing one (exit 1), so fix the ID and run it again.
- One `--forward-from` per subagent still running on that repo's work (`--forward-from all` only when
  every running subagent belongs to this one repo). Its hand-back report goes to the new CLI when it
  arrives; the subagent itself keeps running here.
- It prints `Session: <id>`: keep that id. It moves the queued prompts that name `<repo>` to the new
  CLI by itself, notes each ticket with the new session, and marks this CLI so the prompt-submit gate
  sends a later prompt about `<repo>` there instead of working it here.
- A queued prompt that belongs to the repo but doesn't name it stays behind: move it by id,
  `orchestrator clis queue move $env:MINDATTIC_TERM_ID --to <session> --id <item>` (repeat `--id`).
- A yellow line (queue not moved, note or mark failed) leaves the CLI running: say it in step 6 and
  run the command it names, if any. Exit 1: say why and go on to the next repo.

## 6. Report and stop that work here

One short block per repo: the new session id, its login, its tickets, how many queued prompts moved,
which subagents' reports will be forwarded, and anything that failed. Then stop working on the
split-off repos in this CLI: no more edits, commits or ticket work there. A subagent already running
here finishes on its own; don't stop it.
