---
name: bughunt
description: Hunt for real bugs and fix every one found, in this repo or in every workspace repo matching a pattern. "/bughunt" hunts the current repo; "/bughunt Mods.BattletechUCU.*" (the first unnamed argument is -repo=) hunts every matching repo; "-exclude=*.BattleMechs,*.Weapons" (or -not=) leaves matches out. Each repo is searched exhaustively once, then everything found is fixed.
argument-hint: "[-repo=]PATTERN[,PATTERN] [-exclude=PATTERN[,PATTERN]]"
claude-only: false
claude-allowed-tools: Read, Grep, Glob, Edit, Write, Bash, PowerShell, Agent
---
Two phases, always in this order: **search**, then **fix**. Every repo in scope is searched
exhaustively once, then every bug found is fixed - no matter how long fixing takes.

## 1. Parse the arguments: which repos

`$ARGUMENTS` names repos, never a time. Arguments are `name=value` pairs (a leading `-` or `--` is
optional, the same as `/allocate -repo=`); an unnamed argument is a `-repo=` pattern.

- `-repo=PATTERN[,PATTERN...]` - repos to hunt. Unnamed arguments add to this list, so
  `/bughunt Mods.BattletechUCU.*` is `/bughunt -repo=Mods.BattletechUCU.*`.
- `-exclude=PATTERN[,PATTERN...]` (alias `-not=`) - repos to leave out even though a `-repo=`
  pattern matched them. Repeatable: `-not=*.BattleMechs -not=*.Weapons` is
  `-exclude=*.BattleMechs,*.Weapons`.
- A pattern is a repo folder name directly under the workspace root (`MINDATTIC_WORKSPACE`, else
  `D:\Projects\MindAttic`), matched whole and case-insensitively, with `*` (any run of
  characters) and `?` (one character). `all` means every repo. A folder counts as a repo when it
  holds its own `.git`.
- No arguments: the current repo only.
- If a pattern matches nothing, say so and go on with the rest; if nothing at all is left after the
  excludes, stop and list the patterns and what they matched.
- A plain number (the old minutes budget) is no longer an argument: say so and ask what to hunt.

Before searching, print the resolved list (one repo per line) so the user sees the scope. Hunting
repos other than the current one is cross-repo work: if this CLI isn't allowed to edit them
(`/crossrepo` off), list them and ask the user to run `/crossrepo` first rather than editing them.

Example: `/bughunt Mods.BattletechUCU.* -exclude=*.BattleMechs,*.Weapons` hunts every
`Mods.BattletechUCU.` repo except BattleMechs and Weapons.

## 2. Scope inside each repo

Each repo's whole tracked source. Use `git ls-files` (or equivalent) to stay inside tracked source
and skip build output, dependencies, `node_modules`, `bin/`, `obj/`, `dist/`, vendored code,
lockfiles, and generated code. This is a sweep of the whole codebase, not a review of the current
diff. Read each repo's own CLAUDE.md/AGENTS.md first: its rules decide where a fix belongs (code a
repo only imports from another in scope is hunted, and fixed, in the repo that owns it, once).

## 3. Search phase - find bugs, do not fix yet

Keep a running list in your own scratch notes (not a project file) of **confirmed or
highly-plausible bugs only** - each with file:line, a one-line description, and the concrete
input/state that makes it wrong. Exclude style preferences, hypothetical hardening, and anything
that's a matter of taste rather than a real defect.

What counts as a bug: crashes, incorrect logic, null/reference errors, off-by-one errors, race
conditions and other concurrency bugs, resource/connection leaks, swallowed or mishandled
exceptions, broken error handling, security vulnerabilities (injection, auth bypass, secrets
committed in code, etc.), data loss/corruption risks, API misuse, and dead code paths that
silently produce wrong results.

Technique, in rough order:

1. Build the project (detect it from the repo: `dotnet build`, `npm run build`, `cargo build`,
   `go build ./...`, etc.). Compiler and analyzer warnings are free, high-confidence signal - start
   there. Don't run the test suite: tests run only when the user asks (GOLDEN RULE, MAT-T121).
2. Read through the source systematically, one module/service/package per pass. For independent
   areas, if your environment can run separate parallel helper agents or sub-processes (for
   example Claude Code's Agent tool, forking read-only Explore/general-purpose searches), use that
   to cover more ground in less wall-clock time - each fork reports findings with
   file:line back to you and fixes nothing itself. Otherwise, work through the areas sequentially.
3. Grep for bug-prone patterns relevant to the language/stack in play: unchecked nulls, `==`
   where identity/value equality is wrong, unawaited async calls, unclosed `IDisposable`/file
   handles/connections, catch blocks that swallow exceptions, string-built SQL, hardcoded
   secrets.
4. If the repo documents invariants (house rules, architecture docs, a CLAUDE.md/AGENTS.md
   "Laws" section), check code against them - a violation of a documented invariant is a bug.

Keep going until every repo in scope has been covered once at reasonable depth, then stop
searching. With several repos and parallel helpers available, give each helper whole repos (one
or a few each) so no two read the same code.

## 4. Fix phase

Go through every recorded bug and fix it:

- Minimal, targeted fix for the actual defect - no unrelated refactors, no drive-by style
  changes, no new abstractions beyond what the fix requires.
- After each fix (or in a batch at the end, whichever is safer for the change), re-run the
  build/test suite to confirm the fix works and nothing else regressed.
- If something recorded as a "bug" turns out, on closer inspection, not to be a real defect,
  drop it and say why rather than making a no-op change.
- If something is a real bug but unsafe to auto-fix (the correct behavior is a product decision,
  or the fix is destructive/high-risk), do NOT fix it - list it separately as "needs human input"
  with the reasoning.

## 5. Report

End with a short summary: the repos hunted (and any a pattern matched but an exclude left out),
how many bugs were found in each, a table of bug -> fix -> verification status, and a separate list of anything flagged but
intentionally left unfixed. Do not commit or push automatically - leave fixes in the working tree
for the user to review.
