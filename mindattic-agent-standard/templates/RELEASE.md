---
layer: release
status: living
---
# <Repo> — Release charter

> The one finish line this repo is working toward. Every open ticket in this repo sits under one of the epics
> below, and every epic is part of the milestone. Work that does not fit is out of scope until this milestone is
> reached (owner, 2026-11-27, MAT-T319).

## 1. What this is
One sentence: what the app/library/game/mod does and who it is for.

## 2. The milestone: <Repo> <version or name> {#milestone}
- **Milestone:** MS-<n>, "<a few words: the finished thing>"
- **Published means:** where it ships and how someone gets it (store / NuGet / Nexus / Thunderstore / site URL /
  internal tool on R:\MindAttic\Apps / not shipped — a finished internal library).
- **The natural stopping point:** two or three sentences on what is complete and coherent when this is reached,
  and why it is a sensible place to stop.

## 3. Done when (acceptance checks)
Each line is also a `tickets milestone check` (build | exists | harness | signoff).
1. build — <solution or project> builds clean on main.
2. exists — <the published artifact, page or package>.
3. signoff — the owner uses/plays it end to end: <the one core flow>.

## 4. Epics, in priority order
| Priority | Epic (ticket) | What it delivers | Features |
|---|---|---|---|
| N00 | <ID> <name> | <one line> | <ID> <name> (N90), <ID> <name> (N80) ... |

## 5. Out of scope (not before this milestone)
Ideas and systems deliberately left out. A new request that lands here is filed `proposed`, never approved
automatically.
- <idea> — why it waits.

## 6. Current verified state
What already works today, with evidence (commit, build, screenshot), so tickets are not filed for it again.

## 7. Decision record
- 2026-11-27 — charter drafted from README/BIBLE/docs/tickets; Legion vote: <result, quorum, dissent>.
- Triage: <open before> open → done <n>, duplicate <n>, wont-do <n>, kept <n>.
