---
name: switch
description: Retarget this CLI to another repo - /switch <repo> moves its working folder (and so its .git, dashboard tab and ticket scope) there; /switch alone shows where it is now.
argument-hint: "<repo>"
claude-only: false
---
/switch $ARGUMENTS was typed by the user: it is their explicit instruction to move this CLI to another repo. MindAttic.Orchestrator's gates, the dashboard's tab label and the ticket scope all follow this CLI's latest working folder, so changing the working folder is the whole switch - nothing else needs registering.

If the arguments are empty: report this CLI's current repo (the git top level of its working folder, or "the workspace root, no single repo") and its branch in one line, and stop.

Otherwise:

1. Resolve the name: run `powershell -NoProfile -File "<workspace root>\MindAttic.Agency\switch-repo.ps1" "$ARGUMENTS"`. It takes a path, a folder name, the part after the last dot ("Pilgrimage" for Retro.Pilgrimage) or a unique piece of a name, and prints one full path (exit 0), the candidates when the name is ambiguous (exit 2), or that nothing matched (exit 1). On exit 2 ask which one the user meant, offering the candidates; on exit 1 say so and stop (a repo not yet in the workspace joins through `clone-repo.ps1`, never a bare `git clone`).
2. Change the working folder to that path with a plain `cd "<path>"` in your shell tool, as its own command, so it carries over to later commands. Don't `cd` back afterwards. This is a deliberate move, so the usual "keep the General session at the workspace root" rule doesn't apply to it.
3. Confirm it took: run `git rev-parse --show-toplevel` and `git status -sb` (no `cd` in that command) and check the top level is the target.
4. Read the target repo's own `AGENTS.md` (and `CLAUDE.md`, if there is one) before doing any work there: its project rules now apply in place of the previous repo's.
5. Reply with one short line: the repo switched to, its branch, and whether the tree is clean. Then carry on with anything else the user asked in the same message.

Work in progress in the previous repo stays as it is: /switch never commits, stashes or discards anything. If the previous repo has uncommitted changes this session made, mention them in that one line so they aren't forgotten.

If `MindAttic.Agency` isn't checked out in the workspace, use the same path under `mindattic-agent-standard`.
