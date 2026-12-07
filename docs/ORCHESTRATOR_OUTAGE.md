# Working from Claude Code while the Orchestrator is down

The Orchestrator (daemon, dashboard, `orchestrator` CLI) can be stopped, crashed, half-deployed or mid-refactor while
work goes on in plain Claude Code sessions. This page says what keeps working, what stops, and how to clear the
state a dying daemon can leave behind. Source: the MAT-T576 audit, 2026-12-07.

## What keeps working

| Piece | With the Orchestrator down |
|---|---|
| `tickets` CLI, Tickets.db | Works: it is its own tool (`~/.dotnet/tools/tickets`) and database. File, split, level, note and close tickets as usual. |
| Ticket-tree gates | Work: `commit-msg` (ticket must exist, and not be an open epic/feature/story) and `commit-gate.py` (no subagent spawn on a container ticket) read Tickets.db directly (MAT-T580, MAT-T581). |
| Shared-checkout commit gate | Works: it reads only Tickets.db; it calls the Orchestrator only in a mesh, and fails open if that call errors. |
| Test gate, pre-turn pull, quicksave/quickload | Work: no Orchestrator dependency. |
| `/commit`, `/release`, `/test` | Work. |
| Pace and context gates (`~/.claude/pace-gate.py`, `context-gate.py`) | Fail open when the daemon is simply gone: they never exit 2. Expect a "daemon down" system line on each prompt. |

## What stops

- `/allocate`: dispatch is `orchestrator next --claim`. Work the queue by hand instead (`tickets ticket queue`, take the
  top leaf `level:task`, `tickets ticket working <ID>`).
- `orchestrator claim`: no claim is recorded (`tickets ticket working` skips it silently). Nothing else needs it.
- `orchestrator approve`: approval of `proposed` tickets waits for the daemon. Work the owner asks for directly is
  approved by the ask (`--approved` when filing).
- Pacing and memory/disk holds stop updating; the last values linger (see below).

## The ticket tree still applies

Vision from above, build from below: every request becomes a ticket before code; it is seated under a feature (and
story) under an epic; only leaf `level:task` tickets are worked, one task per subagent, one commit per task. The
gates above enforce the commit and spawn parts without the Orchestrator. To break a container down:

```
tickets ticket new --parent <feature-or-story ID> --level task --approved --type fix --summary "..."
tickets ticket split <ID> --task "..." --task "..." [--sequential]
```

## Clearing state a dead daemon left behind

The gates read `MindAttic.Orchestrator\data\orchestrator.local.db` (the source checkout, not `R:\Apps`) and files under
`~/.claude/session-context`. Until M.ORCH-T3559 lands, three things can outlive the daemon:

1. **A stop latch.** Every tool call is held 300 s and then refused, and typed prompts come back unsent. This happens
   when the daemon wrote `stop: true` and then died. Clear it only when you know the usage window really has room.
   Delete `~/.claude/session-context/stop-latch.json` **and** the `stop-latch` row:
   ```
   python -c "import sqlite3;d=sqlite3.connect(r'D:\Projects\MindAttic\MindAttic.Orchestrator\data\orchestrator.local.db');d.execute(\"delete from state where name='stop-latch'\");d.commit()"
   ```
2. **A pace hold.** The last `pace_delay_seconds` applies until the 5-hour window resets (by design, M.ORCH-T205).
   It ends on its own at `window_reset`.
3. **A broken gate implementation.** If a half-built Orchestrator writes Python that fails to import, every tool call
   shows a hook error but still runs (exit 1 is non-blocking). Restarting the last good build (`R:\Apps\MindAttic.Orchestrator\Previous`)
   rewrites the gates.

Only the owner clears latches or turns gates off: an agent never weakens its own pacing or safety hooks.
