# MindAttic Agent Standard

## GOLDEN RULE: verification is build-only; tests run last, once, when the user asks

The owner, 2026-11-07: "you can't sit around idle for half an hour to run entire test suites... its such a
waste of resources to let something retest every little change 100s or 1000s of times in a 5hr period, this
needs to be a GOLDEN RULE that everything follows."

- **Verification is build-only.** Check a change by building it, then commit and move on. Never run a test
  suite, a filtered slice of one, a bot soak or a balance run to verify your own work.
- **Tests run last, once, and only when the user asks** in their own prompt: `/test` (or `/tests`, `/run
  tests`), or "run the tests". `/commit` never runs them.
- **Orchestrators and coordinators never instruct subagents to run suites or soaks.** A subagent started by
  a user's `/test` turn inherits that permission; no other subagent has it.
- **The one exception is the Orchestrator daemon's feature test gate** (M.ORCH-T2398): like its main-line
  suites (MainlineTests), it runs a repo's suite on `origin/main` with no LLM once an owner-assigned
  `gate:tests` branch has no open task left. Agents still never run tests.
- **Keep every CLI busy toward 98% of its 5-hour window** with real work instead of waiting on test runs.
  An **Ultra** login has **no 5-hour window**: its week is its only pace and its only cutoff (owner 2026-12-08).

Enforced by `shared/hooks/test-gate.py` (MAT-T121; see "Tests run only when the user says so" below).

Start with the repository's local `AGENTS.md`, then read this shared layer and its project
protocol. Common commands are implemented once, at the global level, so every repo has them on Day
1 with no per-project setup:

- `/do`, `/quicksave`, `/quickload` — real global commands at `~/.claude/commands/` (for Claude
  Code) that invoke the shared runner, `mindattic-agent-standard/prose-agent.ps1` (`save`/`load`).
- `/quicksaves` — a real global command (source `shared/abilities/quicksaves.md`, MAT-T109, renamed
  from `/handoffs` in MAT-T113 to match `/quicksave`/`/quickload`): a brochure of every pending
  (unconsumed) handoff from `prose-agent.ps1 quicksaves -Json` — code, alias if any, repo, and a
  <=255-character plain-English description of what it's about (the registry's own `description`
  field when present, else summarized live).
- `/alias <type> <real-name> <alias>` — a real global command (source `shared/abilities/alias.md`,
  MAT-T110): attaches, replaces or clears (blank `<alias>`) a human nickname on a pending handoff
  at any time, not just at `/quicksave` time. Only `type` `handoff` exists today. Stored as a real
  `alias` field on that handoff's own registry file — `load`/`/quickload` and `/quicksaves` resolve
  or display it the same way they do the handoff's real code; nicknames stay unique among pending
  handoffs the same way codes do. `/quicksave <name>` sets this automatically after saving.
- `/commit` — global, Claude Code's own `~/.claude/commands/commit.md`.
- `/run` — global, a Claude Code built-in skill; no MindAttic-specific file needed.
- `/release` — the one local deploy (source `shared/abilities/release.md`, MAT-T550): builds the repo's Release
  version and deploys it to `<Temp folder>\Apps\<repo>` through `shared/release-app.ps1` (the repo's own `run.ps1
  -Redeploy` when it has the shared run menu, whose `run.bat` opens [1] Run / [2] Redeploy / [3] Exit, `12`
  being Release then Run, MAT-T564). `/release all` does every app.
- `/publish` — puts things online only: a website through MindAttic.Deploy, or a mod to NexusMods/Thunderstore. It
  no longer builds local app copies. `/deploy` is retired and only points at `/release` and `/publish`.
- `/progress` — a real global command at `~/.claude/commands/progress.md` that runs
  `mindattic-agent-standard/agent-progress.ps1`: every running subagent (any session or project),
  its ticket, what it is doing now, and an estimated percent done from its milestones (explore →
  edit → test → commit → push → ticket closed). `prose-agent.ps1 progress` runs the same report
  outside Prose; inside Prose, Prose's own project `/progress` (the strand dashboard) still wins.
- `/test` — a real global command at `~/.claude/commands/test.md` (source
  `shared/commands/test.md`): runs the current repo's entire test suite on `origin/main` in a clean
  worktree, names every failure and files a fix ticket for each. It is the explicit way to ask for
  tests (see "Tests run only when the user says so"). `/tests` is an alias (`shared/commands/tests.md`, a
  forwarder to `test.md`). **`/run tests` (or `/run test`) is an alias too:**
  when the built-in `/run` skill is invoked with `tests` or `test` as its whole argument, don't launch
  the app; follow `/test` (read `shared/commands/test.md`) instead.
- `/research <who> <what>` — a real global command (source `shared/commands/research.md`): files a
  research ticket in the current repo, starts a CLI on that member's login (`orchestrator org start
  <repo> <who> --prompt`) that answers the open questions in `<what>` (pasted text works), writes
  `docs/research/<Topic>.md`, commits it, closes the ticket, notes the related tickets and messages the
  sending session back by its ListAgents name (MAT-T89).
- `/<member> research <what>` or `/<member> <message>` — one global command per alias of every active
  org member, generated by `shared/member-commands.ps1` (run from `share-scripts.ps1`) from
  `shared/commands/member/*.template`. A member answers to their name, their initials (for names of two
  or more words) and the part of their email before the @. `research` does what `/research` does; anything
  else is a message to that member's running CLI, or opens one on their login with it. An alias
  several members share asks "Did you mean X or Y?" before doing anything. Names, initials and emails
  should stay unique (M.ORCH-T1445).
- `/switch <repo>` — a real global command (source `shared/abilities/switch.md`, MAT-T696): retargets
  this CLI to another workspace repo by moving its working folder there, which is all the Orchestrator's
  gates, the dashboard tab label and the ticket scope go by. `switch-repo.ps1` resolves the name (a
  path, the folder name, the part after the last dot, or a unique piece of it); nothing in the old repo
  is committed, stashed or discarded. `/switch` alone shows the current repo.
- `/show`, `/bootstrap`, `/queue` — implemented directly by the shared runner
  (`prose-agent.ps1`); invoke it by path rather than duplicating its logic.

Every command above is written once, as source, and rendered out to each CLI's own native
extension point — see "Cross-CLI capability framework" below for where each one actually lands and
what's confirmed to work versus still unverified per CLI.

## Cross-CLI capability framework (MAT-T93/94/95/96)

Claude Code is not the only CLI this workspace runs (see `MindAttic.Launcher`'s provider list:
Claude, OpenAI Codex, Kimi Code, Google Antigravity/`agy`). Abilities are written once and rendered
to every CLI's own convention, rather than hand-maintained per provider:

- **Source of truth**: `shared/abilities/*.md` — plain Markdown, minimal frontmatter (`name`,
  `description`, `argument-hint`, `claude-only: true|false`). A `claude-only` ability depends on a
  Claude Code SDK/runtime mechanism with no equivalent elsewhere (`SendMessage`/`Agent`/
  `ScheduleWakeup`/`Artifact`) and is honestly marked unavailable on other CLIs rather than silently
  broken — but "no equivalent" is checked per-mechanism, not assumed wholesale: MAT-T98 found Codex's
  `multi_agent_v2` `spawn_agent` family is a real (if off-by-default/experimental) equivalent for the
  Agent-tool half of `/allocate` (recorded in its `codex-equivalent`/`codex-equivalent-note`
  frontmatter, rendered as a distinct caveated note rather than silently enabled), while `/research`
  and the `member-contact` template's cross-login `SendMessage` use is architecturally a different,
  still-unbridged gap even though Codex has its own `spawn_agent`/`codex agents` concepts (see
  docs/hook-contract-matrix.md's "`claude-only` abilities" section for exactly why). MAT-T103 dug
  further into `/research`/`member-contact` and `Artifact` specifically — full, precise verdicts in
  **docs/claude-only-abilities.md**. Short version: `/research`'s cross-login half is Claude-only for
  a more fundamental reason than `SendMessage` alone — `orchestrator org start` always starts a
  Claude session (`MindAttic.Orchestrator`'s per-member login system, `AccountDirs`, only models
  Claude accounts; its own `--account` path explicitly refuses any other provider), so there is no
  cross-CLI "the work gets done on another login" path to begin with yet (confirmed from source, not
  assumed) — but the final "the asker finds out" step already has a complete, generic, async
  substitute that needs no new code: polling the research ticket's own `tickets ticket show <ID>
  --json` for its closed-with-note state. `Artifact`'s "produce something shareable" need, by
  contrast, already has a real cross-CLI equivalent below (the GitHub Pages docs-site pipeline) for
  its static-page subset — PARTIAL-EQUIVALENT, not a match for Artifact's live runtime capabilities.
  `ScheduleWakeup` remains genuinely Claude-only with no plausible Codex/Kimi/agy equivalent as of
  this writing (see `shared/abilities/schedule-wakeup.md` for the latest). `shared/commands/*.md` is
  a **render target**, not a source — don't hand-edit it.
- **Renderer**: `render-abilities.ps1` installs every non-claude-only ability into each CLI's real,
  empirically-confirmed extension point:
  - **Claude**: regenerates `shared/commands/*.md`, synced to `~/.claude/commands/`.
  - **Codex**: has no native "/name args" slash-command parser (confirmed by testing, not assumed —
    see docs/hook-contract-matrix.md's "Plugin system and skill-directory correction"). Abilities
    render two ways: into `$CODEX_HOME/skills/<name>/SKILL.md` (CONFIRMED-WORKING, MAT-T98 — a plain
    skill folder dropped there directly, no plugin needed, is auto-discovered and invoked, correcting
    an earlier assumption that this path only held an internal `.system` cache) and into
    `shared/codex-command-catalog.md`, referenced from AGENTS.md, as a human-readable secondary copy
    Codex reads natively.
  - **Kimi**: `~/.kimi-code/skills/<name>/SKILL.md` (confirmed auto-discovery path, same
    directory-per-skill shape Claude's Skill tool uses).
  - **agy**: `~/.gemini/config/skills/<name>/SKILL.md` — agy's real global customization root
    (confirmed empirically; it is *not* `~/.agy` or `~/.antigravity`, and it is a different
    directory from Gemini CLI's own `~/.gemini/settings.json`).
- **Hooks** (pacing/context-gate/rate-limit banner): canonical scripts live at `shared/hooks/`
  (`rl-check.py`, `log-user-input.ps1`, and MAT-T121's
  `test-gate.py` + `test-gate-patterns.json`, and MAT-T572's `pre-turn-pull.py`, a UserPromptSubmit hook that
  fast-forwards a clean checkout behind its repo-pushed stale marker `.git/mindattic/origin-head` and only notes
  a dirty or diverged one) — previously loose,
  untracked files with no backup. `install-hooks.ps1` repoints Claude's `settings.json`, Codex's
  `hooks.json`, Kimi's `config.toml`, and agy's `hooks.json` at this repo's `shared/hooks`, as do every repo's commit
  hooks (`install-commit-hooks.ps1`): an edit here is live for every CLI at once, so save a hook only when it works. The
  old workspace copy, `mindattic-agent-standard/`, is used only where this repo isn't checked out (MAT-T815). The context
  gate is not shipped here: MindAttic.Orchestrator generates and installs it (`orchestrator` setup,
  `AgentGate.cs`) at `~/.claude/context-gate.py` (+ `context_gate_impl.py`), and every CLI's hook
  points at that live copy (MAT-T558).
- **What's actually confirmed to work, per CLI, per hook/mechanism** — including real gotchas (e.g.
  agy's hook commands must NOT be double-quoted on Windows) and what's still unverified (Kimi's
  `PreToolUse` deny enforcement couldn't be exercised — its default login has no funded account;
  agy's deny enforcement, and Codex's `SubagentStart`/`SubagentStop`/`Notification` events, are
  likewise unverified) — is tracked in **`docs/hook-contract-matrix.md`**. Read it before assuming
  a hook "works" on a non-Claude CLI; the Orchestrator's `~/.claude/context-gate.py` deliberately no-ops for any provider other
  than Claude today (it exits immediately rather than claiming parity it doesn't have).
- Claude Code's own behavior is unchanged by any of this — verified directly (a live tool call
  still succeeds after every repoint) rather than assumed.

## Cloning a new repo

Never run a bare `git clone` into the workspace. Use
`mindattic-agent-standard/clone-repo.ps1 -Repo <owner/name or name>`, which does all four steps
every new repo needs, in order, with nothing left to remember:

- **A)** creates the destination folder, **B)** clones the repo into it,
- **C)** tags the repo `wip` on GitHub — the only lever
  `MindAttic.Launcher`'s `TopicRepoSync`/`GitHubTopicRepos` filter the project roster by; an
  untagged repo exists on disk but never shows up in the Launcher,
- **D)** restarts any open `MindAttic.Launcher` **program** instance (a bare, no-argument
  process — the interactive menu) so it re-fetches the tagged-repo set and offers the new repo
  through Discover Projects. A `host ...`/`commit ...`/`backup ...`/`restore ...`/`bootstrap
  ...`/`version` instance is a live per-tab CLI invocation, not "the program", and is left
  running untouched.

This applies whether the clone is for a brand-new repo or an existing one the workspace hasn't
picked up yet (e.g. a repo missing its `wip` topic): `clone-repo.ps1` tags and restarts even when
skipped past the clone step for a repo already on disk — see the script's own doc comment.

## Every program has the same launcher: run.ps1 + run.bat (MAT-T72)

Every MindAttic program (a desktop, console or web app, or a Unity/Unreal game) is built, installed and started
the same way, from the same two files at its repo root:

- **`run.ps1`** is a copy of `shared/templates/run.ps1`: a param block, the repo's override block, and a call to
  `Invoke-AppRun` in `shared/deploy-lib.ps1`. All the logic lives in deploy-lib.ps1, never in the repo.
- **`run.bat`** comes from `Write-RunBat`. A double-click opens the menu, arguments pass through, and the window
  pauses on a failure.
- **One deployed copy per app, Release only (MAT-T550)**: `<Release folder>\<repo>\`, flat (no `Debug\` or
  `Release\` inside; the Release folder is chosen at setup, default `<Temp folder>\Apps`, e.g. `R:\Apps`, and resolved
  by `shared/paths.ps1`). A redeploy
  replaces the build files and keeps the state the app keeps there (`DataProtection-Keys`, `Run`, `Installer`, the
  override's `Keep` list; see `Install-DeployFolder`). `shared/migrate-apps-flat.ps1` moves the old
  `<Temp folder>\MindAttic\Apps\<repo>\Release` layout over (dry run unless `-Apply`).
- **The menu (MAT-T564)**: `1` Release (build Release and deploy it, what `/release` does), `2` Run (start the
  deployed copy without building), `3` Quit. **Release then Run** is `12` (or `-Redeploy -RunRelease`). `-RunDebug`
  isn't on the menu but still runs the repo's own Debug build (.NET from `bin`; Unity/Unreal in the editor;
  Electron as `npm run dev` in the app folder).
  `-DryRun` prints what would be built and launched.
- **Differences go in the override block**, or in `.agent\run.json` (the block's keys win): exe names, Debug and
  Release arguments, pre/post-build steps, paths to `Keep` across redeploys, or a whole `Plan` when detection guesses wrong.
  An unusual build goes in `.agent\publish.json` (`kind: script`). Don't fork the template.
- **Electron apps (MAT-T732)** say `kind: electron` in `.agent\publish.json` (`app`, `uiHost`, `beside`; see
  `mindattic-agent-standard/docs/ELECTRON-STANDARD.md` section 4). Redeploy runs `Publish-Electron`: `npm ci` when
  `package.json`, the lockfile or `kit\` is newer than `node_modules`, the UiHost and `beside` projects, then
  `npx mindattic-electron release`, merged into the one deploy folder. The override block needs only
  `Exe = '<App>.Electron.exe'`.
- **Adopt it** with `. MindAttic.Agency\shared\deploy-lib.ps1; Write-RunPs1 -Repo <repo>; Write-RunBat -Repo <repo>`
  (`-Force` replaces a hand-rolled `run.ps1`). Fill in the override block, check it with `.\run.ps1 -Redeploy
  -DryRun`, then repoint every caller of the old install path (`C:\Apps\<App>`, a scheduler job, a shortcut, another
  app's exe path) at `<Temp folder>\Apps\<repo>`. One commit per repo, with that repo's ticket.
- **Who needs one**: every repo `Get-Plan` finds something to build in. Libraries whose only exes are demos,
  verifiers or test-vector generators don't, and neither do mods or websites (they go online through `/publish`).

The rollout is tracked under MAT-T72 (Deploy & Run / Run) and MAT-T256 (deploys on R:), one task per repo or
group of like repos.

## Workspace root and Temp folder are chosen at setup (MAT-T540)

Setup (M.ORCH-T2620) picks two full folder paths per machine: the workspace root (e.g. `D:\Projects\MindAttic\`,
`C:\Projects\MindAttic\` on a laptop) and the Temp folder (e.g. `R:\`). Scripts never hardcode them; they ask the
resolver, `shared/paths.ps1` (`Get-MindAtticWorkspace`, `Get-MindAtticTemp`, `Get-MindAtticRelease`, alias
`Get-MindAtticApps`) or, for the hooks, `shared/hooks/mindattic_paths.py` (`workspace_root()`, `temp_root()`,
`apps_root()` = `release_root()`). A third setting, the Release folder, is where deployed apps live (MAT-T550), one
flat Release build per app in `<Release folder>\<repo>`. First match wins: the user environment variable
`MINDATTIC_WORKSPACE` / `MINDATTIC_TEMP` / `MINDATTIC_RELEASE`, then `Workspace` / `TempFolder` / `ReleaseFolder` in
`%LOCALAPPDATA%\MindAttic\Setup\setup.json`, then (workspace only) the folder above this script that holds
`MindAttic.Agency\shared` (or the old copy, `mindattic-agent-standard\shared`), then the defaults `D:\Projects\MindAttic`, `R:\` and `<Temp folder>\Apps`
(`R:\Apps`; it was `<Temp folder>\MindAttic\Apps`). In prose, say "the workspace root" or "the Temp folder" and give a rig path only as an
example.

## Branches

**GOLDEN RULE (see `MINDATTIC_AGENT.md`): always layer code on top.** Work only in the repo's own
checkout, on `main`, on top of the latest `origin/main`. Never create a separate branch or worktree
(no `git checkout -b`, no `git worktree add`, no subagent isolation worktrees), unless the user
explicitly asks for one in that request.

Every repo's main line is `main` (Automata, MindAttic.Authentication, IdeaCms (then MindAttic.Ideas), Prose and this workspace root
repo were renamed from `master` on 2026-10-16; four archived repos, MindAttic.Bob among them, are read-only and stay as they are). Rebase onto and push to `origin/main`; never push
`master` anywhere: it would only recreate a stray branch, and the pace gate refuses it.

## Every repo has a release charter (MAT-T319)

Each active repo keeps `docs/RELEASE.md` (template `templates/RELEASE.md`) and one active milestone. New tickets are
filed under that charter's epics and features; anything outside them, or on its Out of scope list, is filed
`proposed` for the owner. Automation-filed fixes use `tickets ticket new --source auto` and wait for approval. See the
golden rule in `MINDATTIC_AGENT.md`.

## Every repo has a complete product spec (MAT-T360)

Each active repo keeps `docs/SPEC.md` (template `templates/SPEC.md`): the whole finished product in waterfall form,
every epic, feature and story with acceptance lines, marked built or with the milestone that delivers it, plus a
**Never in the product** list. The ticket tree mirrors it one to one: built stories are closed with evidence; every
unbuilt story sits in a release sequence of milestones (active, then planned, the last being the finished product),
approved, prioritised in build order, each milestone ending with a polish-and-release feature. A genuinely new idea goes
into the spec in the same commit as its `proposed` ticket; an idea on the Never list is closed wont-do. When a ticket is
superseded, already done by another ticket or no longer wanted, close it: wont-do is the safe default. See the golden
rule in `MINDATTIC_AGENT.md`.

## Single source (MAT-T462)

`docs/ECOSYSTEM.md` at the workspace root is the source: the vision and which repo owns each platform concern
(credentials: Vault; LLM calls: Legion; the plan: Tickets; and so on). Every repo's SPEC traces to it. Plans follow the
abstraction rubric in `docs/single-source.md` (epics = outcomes, features = capabilities, stories = behaviours, tasks =
code; no level names the one below; no bucket epics; a product needing a platform concern `requires` the owner repo's
story). Work is built bottom-up in waves from the cross-repo `requires` graph; `shared/waterfall/build-waterfall.ps1`
writes the waterfall to `docs/waterfall/`.

## Build up (MAT-T484)

Repos are built one at a time, simplest first, in the order of `docs/buildup/BUILD_ORDER.md` (Prose, Gadfly, Convergence
and SpaceGod last; `tickets order` writes it); a leaf another repo `requires` is pulled forward. Each repo goes through
these steps (`docs/build-up.md`): **reason** (`tickets reason <ID>` and `tickets gaps <ID>` on each open container:
architecture first, then the stories between stories, proposals reviewed); **comb** (`tickets ledger <repo>` ->
`docs/CODE_LEDGER.md`; every source file accounted for by a story in the tree; code nothing accounts for is debt, filed
as a `debt` story to abstract and rebuild, or a removal task); **membranes** (`tickets membranes <repo> --apply`; every
container with two or more parts gets one `membrane` story that requires its siblings and joins them, so features join
stories and epics join features; a roll-up that finds one missing files it itself, M.TIX-T797); **build** (bottom-up in
waves, MAT-T486: a leaf with no open `requires` is built as soon as it's combed; dispatch ranks by build wave after an
explicit priority and the milestone tier, ahead of graph weight and newest-first, with prerequisites always pulled
ahead, M.ORCH-T2695; membranes last); **record** (one row in
`docs/buildup/RESULTS.md`, including any refinement to the method). `tickets plan check <repo>` says what the plan
still lacks (acceptance, a why, parts, membranes, ledger) and exits 1 until nothing is; `tickets ticket why <ID> "..."`
records a story's why. The scripts in `shared/buildup/` forward to these commands.

- **Build (MAT-T486): leaves in separate CLIs, assembly in closely related CLIs.** Build every prerequisite-free leaf
  in its own CLI; once a container's parts are all closed, assemble its membrane in a CLI closely related to those
  parts, not a fresh CLI with no context. A CLI works only the tickets the coordinator scoped to it with `tickets
  scope <agent> <IDs>`, never the general queue by priority. A leaf closes with `tickets ticket close <ID> --ref
  <hash> --handoff "..."`; an assembly CLI runs `tickets assemble <membrane>` to gather its parts' handoffs instead of
  rediscovering them.
- The plan for all future development, filtered down from the dissertation: [`docs/MASTER_PLAN.md`](../docs/MASTER_PLAN.md) at the workspace root (linked from `docs/ECOSYSTEM.md`).

## Ticket intake: what may join the queue without the user

- Bugs (something that's broken or wrong): file them straight away as `open` tickets with
  `--type fix`; fixes are worked without asking.
- Anything else (a feature, a change of behaviour, a chore, tests, docs), whether the user suggested it or
  you thought of it: write the ticket, print its full text for the user, and wait for the user's yes. A
  non-fix ticket is never worked until the user approves it (`orchestrator approve <ID>`); the orchestrator,
  `/allocate` and keep-going skip it until then, and so must you.

## Every request is a ticket, filed first

**GOLDEN RULE (see `MINDATTIC_AGENT.md`): every action that writes code is aligned to a ticket.** Each request
becomes a new ticket, or is appended to the existing ticket it belongs to with `tickets ticket note <ID> "..."`,
before any code is written for it. No edit, commit or deploy without a ticket.

- Step one for every task the user gives, in any CLI, is its ticket: `tickets ticket new` (in the repo the
  work lives in; another repo's part gets its own ticket there) before reading, editing or running anything
  for it. A burst of requests gets one ticket each, filed as each arrives, not backfilled at the end: a
  crashed session then loses at most the code, never the record of what was asked. Work the user asked for
  directly counts as approved (see Commits).
- **Starting a ticket by hand: claim it first (M.ORCH-T1696).** When you start a ticket yourself rather than being
  handed it by `/allocate`, run `orchestrator claim <ID>` *before* `tickets ticket working <ID>`. The claim records the
  assignment (this CLI, session and login), so the daemon's `SyncWorking` doesn't clear the working mark within seconds
  and `/allocate` doesn't hand a ticket you are already working to another subagent. `tickets ticket working` alone is
  not enough.
- Every message the agent prints starts with the ticket it's about, ID and title, e.g.
  `**[M.ORCH-T844 — Rename the dashboard exe]**`, so the user always knows which task it comes from.

## Work in minnows: every ticket is a tree of small tasks (M.ORCH-T1901)

The owner, 2026-11-21: "stop biting off whale sized tasks and instead eat minnows until you have a whale's weight of
work completed." Design: `MindAttic.Orchestrator\docs\WORK_UNITS.md`.

- **The tree.** Tickets nest by `part-of` links: epic > feature > story > task, each carrying one `level:<x>` label
  (`tickets ticket level <ID> epic|feature|story|task`). Only leaf tasks are worked. A ticket with open children is a
  container, never handed to a subagent, and it closes when its last child does.
- **The unit budget.** A task fits the Orchestrator's `UnitTokenBudget` (80k uncached tokens by default): one
  subagent, one commit, one ticket.
- **Filing.** New work bigger than one task is filed as a story (or feature) with its tasks under it:
  `tickets ticket new ... --parent <ID> --level task`, or
  `tickets ticket split <ID> --task "..." --task "..." [--sequential]`.
- **Working.** A leaf that isn't `level:task` yet gets a plan pass first: size it, then either mark it
  (`tickets ticket level <ID> task`) and do it, or split it and stop. A coordinator hands each subagent one task,
  never a whole story or feature.
- **Enforced (MAT-T580, MAT-T581).** `shared/hooks/commit-msg` refuses a commit naming an open `level:epic`,
  `level:feature` or `level:story` ticket; `shared/hooks/commit-gate.py` refuses an Agent/Task spawn when every open
  ticket its brief names is a container (an epic/feature/story level, or open children). Read-only roles (Explore,
  planner, reviewer, researcher, architect, analyst) may take a container. Both fail open when Tickets.db can't be read
  and work with the Orchestrator down. Overrides: `MINDATTIC_ALLOW_CONTAINER_COMMIT=1`, `MINDATTIC_ALLOW_CONTAINER_SPAWN=1`.
- **Overrun.** Past the budget, land what is complete, split the rest into child tasks, and stop. Never hold hundreds
  of thousands of tokens of unlanded work.

## Tests run only when the user says so

Never run a test suite (or a filtered slice of one) on your own while working: a run can take 15 minutes and
blocks everything behind it. Check work by building it. Tests run only when the user explicitly asks for them
(`/test`, or `/run tests`, runs a repo's whole suite); `/commit` does not run them (a test run per commit would mean
endless testing).

**Enforced (MAT-T121).** `shared/hooks/test-gate.py` runs on every CLI (Claude, Codex, Kimi, agy; wired by
`install-hooks.ps1`):

- `PreToolUse` refuses any shell command that runs a test runner or soak (`dotnet test`, `pytest`, `npm/yarn/pnpm
  test`, `vitest`, `jest`, `cargo test`, `ctest`, `go test`, `Invoke-Pester`, `tools/test.ps1`, Unity `-runTests`,
  soak/balance runners, ...). The list is data: `shared/hooks/test-gate-patterns.json`; a repo adds its own runners
  in `<repo>/.agent/test-gate-patterns.json` (same shape, added to the shared list).
- `UserPromptSubmit` records, per session, whether the user's latest typed prompt asks for tests (`/test`, `/tests`,
  `/run tests`, or a non-negated "run (the) tests"); the next prompt replaces it, so permission lasts one user turn.
- Subagents inherit it: their tool calls carry the parent's session, and `SubagentStart` snapshots the parent
  turn's permission for that agent, so a `/test` subagent keeps it while the user types on, and others never get it.
- It fails open: any error in the hook allows the call.

## Never ask the user to say "continue": wait out the pace yourself

Applies to every CLI, every login and every provider. Never end a turn with "say continue when
you're ready", "let me know when to resume" or anything like it because usage is high: the user
should never have to come back just to type a word. When the login is over its 5-hour pace, wait
and resume on your own:

- **Read the pace from `rl-status.json`** in the login's own Claude home (`$CLAUDE_CONFIG_DIR`,
  else `~/.claude`). Its `subagent_note` field (written by MindAttic.Orchestrator's pacer) says
  `Cooling off` or `ahead of` the 5-hour pace while the login is over it.
- **Wait on a background timer, not on the user.** Start a background poll (e.g. a background shell
  loop, Monitor with an until-condition, or a one-shot wakeup) that re-reads `subagent_note` every
  minute or two and finishes once it no longer says `Cooling off` or `ahead of`; then pick the
  work back up where it stopped, without being asked. At or past the hard 5-hour stop, schedule the
  resume for the window's reset (plus about two minutes) instead.
- **Keep each login at or under 98% of its 5-hour window.** That is the hard cutoff; the wait above
  exists so a login never runs past it.
- **An Ultra login has no 5-hour window and no 5-hour limit** (owner 2026-12-08). Never wait, slow down,
  stop or schedule a resume for a 5-hour window on one, and never tell the user it's near one: only its
  week paces and stops it (its weekly cutoff, 96% by default). The hooks and the pacer already treat it
  this way; a "5-hour" note on an Ultra login is a bug to report, not a limit to obey.
- **Ramp subagents up gradually: 3-4 at once, then more as the note allows.** The pacer's forecast
  is rate-based, so a burst of new subagents spikes the rate and overshoots the line before the
  forecast catches it. Start a few, let `subagent_note` settle, then add more.

## The memory guard: low RAM holds new subagents (MAT-T107)

MindAttic.Orchestrator's memory guard (M.ORCH-T1494..T1498) holds new work like the 5-hour and weekly stops,
so the machine never pages itself to a full disk. It applies to every CLI and login on the machine.

- **Under 4 GB free RAM, no new subagent starts.** The pace gate checks free RAM live: a new subagent waits, then is
  refused, even on an exempt turn or with `/pacing off`. A burst starts only as many subagents as free RAM holds
  above the line. Levels are Ok / Tight / Critical / Emergency (4 / 2 / 1 GB free); the note and level are in
  `rl-status.json`.
- **Finish the running work rather than spawn more.** When the note says memory is short, don't start another
  subagent, CLI, build or suite to get around the hold: let what is running finish and land, then start the next
  piece once RAM recovers. Don't retry a refused start in a loop.
- **Critical and Emergency are harsher.** While RAM is critical the daemon sheds the newest ticket subagent (its
  ticket goes back to the front of the queue); in an emergency every tool call is refused until memory recovers.
  Wait it out on a timer, as in the pace section above, and never ask the user to say "continue".
- **Don't override it.** `--ignore-memory` is the owner's switch, not an agent's.

## Printing a status while nothing's been heard from you (MAT-T108)

When a CLI has background work still running (a subagent, a long shell/PowerShell command, a
Workflow) and the user hasn't sent a new message since it started waiting, don't just go quiet until
it's done: a return visit after a while should land on a sense of what's been happening, not a blank
wait.

- **Claude Code only, for now.** This needs the *same* session to produce new, visible output on its
  own timer with no keystroke from the user — Claude's own `ScheduleWakeup` tool genuinely does
  that (it's what `/loop` dynamic mode already relies on). The portable `schedule-wakeup` ability
  (`shared/abilities/schedule-wakeup.md`) does **not** serve this despite being the provider-agnostic
  mechanism: it re-invokes a brand-new, non-interactive process that logs to its own file, never the
  live tab anyone is actually watching (its `claude -p`/`codex exec`/`kimi -p`/`agy -p` invocation
  lines never pass a resume/session flag). `ScheduleWakeup` already has no Codex/Kimi/agy equivalent
  elsewhere in this doc (the cross-CLI framework section above) — this rule inherits that same gap
  honestly rather than faking it with the portable mechanism. Leave it Claude-only until a real
  same-session wakeup exists for the others.
- **Interval**: read `intervalMinutes` from `shared/config/idle-status.json`; default to 5 if the
  file is missing or unreadable. It's a global setting — the owner (or a CLI asked to change it on
  their behalf) just edits that number and commits; nothing else reads a copy of it.
- **While background work is outstanding and the user's gone quiet**, call `ScheduleWakeup` for the
  interval. Each time it fires, check both conditions again:
  - Background work is still running, **and** the user still hasn't sent anything new since the last
    time you printed → print one short block:
    ```
    Working on:
    - <TICKET-ID>: <a few-word friendly name for it>
    - <TICKET-ID>: <...>
    ```
    one bullet per ticket you're actively progressing right now (your own work, and anything you're
    waiting on from a subagent) — then schedule another wakeup for the same interval. Repeat for as
    long as both conditions hold.
  - Either one breaks (the work finished, or the user already sent something) → print nothing extra
    and stop rescheduling; a real reply already covers it.
- This is a status line, never a reason to sit idle on purpose — don't manufacture background work
  just to have something to report.

## Clean up after yourself: disk and machine

The system drive filled to 1.2 MB free on 2026-11-05. Agents had left 27.6 GB of scratch build copies in
`%TEMP%\claude`, and parallel game players and builds had grown the pagefile to 43 GB (MAT-T90). So:

- **Delete what you made when the task ends.** That covers scratchpad copies of a repo or build tree
  (`Intermediate/`, `obj/`, `bin/`, `Library/`, `*.pch`, `git archive` snapshots), soak/record output you
  no longer need, and converted media. Keep only what the report links to.
- **One heavy process per machine.** Run one game player, one Unity/Unreal build, or one long soak at a
  time. Check for a running one before you launch, and quit what you started (e.g. the harness `quit`)
  before you report.
- **Respect the threshold.** `orchestrator settings --disk-cleanup-gb <GB>` (M.ORCH-T1449) is the global
  floor. Below it, the orchestrator deletes stale agent-owned temp itself. Before writing anything big,
  check free space and clean your own scratch first if you're near the floor. Never delete user files or
  another live session's outputs; report them instead.
- **Age also prunes it: `orchestrator settings --temp-retention-hours <H>`** (default 48, `0` off,
  M.ORCH-T1466) deletes a `%TEMP%\claude` session folder once it's older than `<H>` hours, whatever the
  free space. A running session keeps its folder; only aged, quiet scratchpad entries go. Don't rely on
  this instead of cleaning up yourself — delete what you made when the task ends regardless.

## Commit hooks never block a commit that holds no code (MAT-T462)

A repo's own pre-commit hook that verifies code (a solution build, a live key check, a lint) skips a commit whose
staged files are all under `docs/`, Markdown or `.githooks/`: such a commit can't break what the hook guards, and
blocking it strands specs and charters behind an unrelated failure (ThinkTank TT-T165, Vault M.VALT-T218, Legion
M.LEGN-T143). The pattern, in `sh`:
`code_changes=$(git diff --cached --name-only --diff-filter=ACMRD | grep -v -E '^docs/|^\.githooks/|\.md$' || true)`,
then `[ -z "$code_changes" ] && exit 0` before the check.

## Commits: one ticket, one task, nothing else

This applies to every commit, whoever makes it (`/commit`, `/allocate`, the orchestrator, a subagent, a
manual `git commit`):

- Every commit names its ticket. The subject line ends with the ticket ID in parentheses,
  e.g. `... (M.ORCH-T56)`. A commit that has no ticket yet gets one *before* it's made: `tickets ticket
  new` prints the new ID. Work the user asked for directly counts as approved, so its ticket can be
  logged `--status closed` when the commit finishes it. Every repo's `commit-msg` hook
  (`shared/hooks/commit-msg`, installed by `install-commit-hooks.ps1`) refuses a commit whose subject
  doesn't end with an ID that exists in the ticket database; merges, reverts and fixup!/squash!
  commits pass. Never bypass it with `--no-verify`.
- **Commit by path: `git commit -m "<subject>" -- <path> <path> ...`.** Checkouts are shared (the GOLDEN RULE:
  no separate worktrees), so the index may already hold another agent's staged files; a bare `git commit` takes
  them too. Naming the paths after `--` commits exactly those files, whatever else is staged (`git add` only new
  files first). Never `git add -A`/`git add .`, `git stash`, `git reset` or `git checkout --` in a shared checkout.
- A commit holds the work of one task (one ticket, a leaf of its story) and nothing else. Two
  tickets or tasks mean two commits. Stage by explicit path, and split a file that holds hunks
  for different tickets (stage only that ticket's hunks). Leave anything that belongs to another
  ticket, or to no ticket of yours, unstaged.
- The ticket database and its generated `docs/USER_STORIES.md` are the only shared files that may
  ride along, and only for the ticket being committed.
- Close only the ticket your session claimed. Never close, commit, stage, unstage, revert or reformat another
  agent's work.

**Enforced: the commit gate (M.ORCH-T1530).** `shared/hooks/commit-gate.py` runs in two places:

- **As a CLI hook** (wired by `install-hooks.ps1`): it records which agent (session plus subagent id) modified which
  path and for which ticket. Edit, Write, MultiEdit and NotebookEdit record their file. A shell call records the dirty
  files whose mtime falls inside its run, unless another agent's shell call ran in that same repo at the time. It learns an agent's ticket from `tickets ticket working|close <ID>` and from
  `git commit ... (<ID>)`, which it trusts, then from the Agent prompt that spawned it, then from
  `tickets ticket show|note <ID>`. It warns, but doesn't refuse, before an edit to a file another live ticket is
  mid-work in. It **refuses `tickets ticket close <ID>`** from a session that doesn't hold the claim (`ticket_work`).
  It also refuses a close while another live subagent works that ticket and this one works a different one. A ticket
  nobody claimed (manual work) closes freely. Text in quotes (a note, a commit message) is never read as a command. The
  guard on stash, hard reset and moving HEAD looks at the repo the git call works in, not at the CLI's own folder. An edit
  to a file that is clean again forgets the undone changes recorded on it (MAT-T804).
- **In git's `commit-msg` hook** (`shared/hooks/commit-msg`, after the ticket-ID check): it sees exactly the paths
  being committed. It **refuses a commit that carries uncommitted changes another agent made for a different, live
  ticket**, meaning one still open and either claimed or worked by an agent seen in the last 3 hours. It **refuses a
  bare `git commit` or `git commit -a`** that would take another live session's modified files, whatever their ticket.
  It warns on a bare commit while other agents are live in the checkout. It warns loudly on a committed file that still
  has unstaged hunks another agent touched. The refusal names the files, the other ticket, its session and its subagent.
- **Overrides.** Put `MINDATTIC_SHARED_OK=<path>[,<path>]` (or `=all`) in front of the commit for a genuinely shared
  file both tickets need. `shared/hooks/commit-gate-shared.json`, plus a repo's own `.agent/commit-gate-shared.json`,
  lists files that always pass: `docs/USER_STORIES.md`, the ticket and orchestrator databases, and generated
  `.agent/commands`. Put `MINDATTIC_FORCE_CLOSE=1` in front of `tickets ticket close`, but only when the user told you
  to close that ticket. `MINDATTIC_COMMIT_GATE=off` turns the gate off. Use the overrides only for those cases, never
  to get past a refusal you don't understand.
- **It fails open.** Any error allows the call or the commit. With no other live agent in the checkout it refuses
  nothing, so a solo user is never blocked. A commit whose check couldn't run says so (MAT-T804). Its state lives in `~/.claude/session-context/commit-gate/`.
- **Mesh fencing (M.ORCH-T2632).** In a mesh it stamps `Mesh-Claim: <ID> gen <n>` into the trailers of a commit for a
  mesh-claimed ticket, and refuses a commit, push or close whose claim generation moved on since this session first saw
  it (the lease lapsed and was granted again) or that another machine now holds. For a mesh-claimed ticket a mesh check
  that times out or can't reach the shared database fails closed; `MINDATTIC_MESH_OVERRIDE=1` in front of the command
  lets the owner through. Details: MindAttic.Orchestrator `docs/MESH_ARCHITECTURE.md`.

Never copy a command's body into a provider-specific or per-project folder. A client-specific
alias (e.g. a non-Claude provider's own command file) must invoke the shared global command or the
runner — never reimplement it.

## Artifacts: every one also lives in the repo (HOUSE-LAW-12)

A Claude artifact lives on claude.ai and has been observed going missing, so the repo copy is the
durable one. This applies to every artifact published or updated while working on a MindAttic
project, not just ones the user asks to save:

1. **Get the full content.** After publishing or updating, read it back
   (`Artifact action: read`, `page: true`) so you have the exact bytes the host now serves —
   never retype or paraphrase it. A multi-file artifact's other published files
   (`action: read`, `path`/`paths`) get inlined into the one HTML file (styles and scripts
   inline, images as data URIs) — a Google Fonts `<link>` is the one exception and stays a link.
2. **Name it from its `<title>`.** Sanitize for the filesystem (strip `< > : " / \ | ? *` and
   control characters, collapse whitespace) and add `.html`. Never name it after the artifact's
   id or URL slug.
3. **Place it.** `<repo>/artifacts/<Title>.html` in the one MindAttic project repo the artifact
   is for. An artifact that isn't about any single project (a general reference page, a tool
   demo) goes in the workspace-root `artifacts/` folder instead. If the repo's `artifacts/`
   folder is already used for something else (e.g. TownWalker's `tools/labcheck.py`
   screenshots), the HTML file sits alongside it — same folder, no collision, since the filename
   comes from the title.
4. **Commit it with the ticket for the work that produced it.** New work and its artifact are one
   story, one commit. A backfill of an artifact from earlier work gets its own `chore` ticket
   (`tickets ticket new --repo <name> --type chore --summary "..."`) in that artifact's repo —
   root-level artifacts (and other workspace-root-only chores) use `--repo MindAttic.Agency`,
   the established home for org-wide tickets, per MAT-T4/MAT-T5.

See `MindAttic.HouseRules.md` HOUSE-LAW-12 for the one-paragraph version every project's
`docs/BIBLE.md` can cite by reference.

## GitHub Pages = brochure; docs = the wiki; README = a pointer (HOUSE-LAW-14)

Three surfaces, three jobs (MAT-T356):

- **GitHub Pages is the brochure.** `https://mindattic.github.io/<Repo>/` is a one-page
  advertisement for the project (hero, who it's for, features, screenshots, how it fits MindAttic,
  status, calls to action), not a rendering of the README. Public repos only: private repos get no
  Pages site.
- **The full documentation is the MindAttic wiki**, `https://mindattic.com/wiki/docs/`, one page tree
  per repo (MAT-T353). It is the one searchable source of truth.
- **README.md is a short pointer** to the repo's wiki page (MAT-T355), made from one template:
  `powershell -File MindAttic.Agency/shared/readme-pointer/convert-readme.ps1 -Repo <name>` moves the
  full README into `docs/overview.md` (links rebased) and writes the pointer. MindAttic.Docs's
  `tools/build-hub.ps1` sees the pointer's `<!-- mindattic:readme-pointer` marker and uses
  `docs/overview.md` as the repo's wiki front page. Edit `docs/`, never the pointer.

The brochure is built by MindAttic.Agency's shared generator, never by a per-repo renderer:

1. **Write the words** in `.github/brochure.json`: real marketing copy from the repo's actual docs and
   code; accurate, specific, no invented features. Fields and meanings:
   `shared/brochure/brochure.schema.json`; a finished example: MindAttic.Psst's. Screenshots are
   repo-relative paths to git-tracked, non-LFS images (remote URLs are refused). **Never a
   credential**: the build refuses a file that looks like it holds a key, token, password or
   connection string; use placeholders like `<YOUR_API_KEY>`.
2. **Preview**: `powershell -File MindAttic.Agency/shared/brochure/build-brochure.ps1 -Root <repo> -Open`
   (plain PowerShell, no other tooling). Nothing is written into the repo.
3. **Adopt**: `powershell -File MindAttic.Agency/shared/brochure/adopt-brochure.ps1 -Repo <name>`.
   It builds once (so a bad brochure fails locally), writes the thin `.github/workflows/docs.yml`
   caller of the reusable `.github/workflows/brochure-pages.yml`, turns Pages on
   (`build_type=workflow`) and points the repo homepage at the brochure. The caller rebuilds on pushes
   that touch `.github/`, `docs/`, `assets/`, `artifacts/`, `screenshots/` or `media/`, weekly (so a
   theme change here reaches every repo without touching it), and on demand
   (`gh workflow run docs -R mindattic/<Repo>`).
4. **Commit** the two files with the repo's own ticket, push, and check that the `docs` run is green
   and the page serves the brochure.

The theme ("Skylight": `shared/brochure/theme/`) and layout live only here: self-hosted fonts, no
framework, no cookies, no tracking, no third-party requests, mobile-first. The "Read the full docs"
link is built from one setting, `$WikiUrlPattern` at the top of `build-brochure.ps1` (default
`https://mindattic.com/wiki/docs/index.php?title=<RepoName>`, or the brochure's `wikiPage`): change
that one line when the wiki's page naming changes. The older DocFX pipeline
(`shared/docs-site/`, `docs-pages.yml`) stays only for sites that are documentation by design, such
as MindAttic.Docs; a product repo's Page is never its README again.

**GitHub Pages is the cross-CLI equivalent for "I need to produce something shareable" (MAT-T103).**
It is plain PowerShell + `git` + the `gh` CLI + GitHub Actions — nothing Claude-specific — so any CLI
can run it. It replaces Claude's `Artifact` tool for the subset that's actually about publishing a
page: a static, version-controlled page anyone can view at `https://mindattic.github.io/<Repo>/`,
rebuilt on every push to `main`. It does **not** replace Artifact's live/interactive runtime
capabilities (a page reading live data, `ArtifactData`'s shared mutable state, the page asking Claude
a question, per-viewer memory, camera/mic/location access, and the rest of the
`artifact-capabilities` roster), in-chat preview/iteration, or claude.ai's own commenting/sharing
surface — see **docs/claude-only-abilities.md** for the full, precise breakdown of what's covered
and what isn't.

## Docs are exhaustive and change with the code (HOUSE-LAW-16)

The owner, 2026-11-29: "this is all to be constantly maintained by every repo under the MindAttic github
account so that nothing goes undocumented; and all documentation is exhaustive so that no detail goes
missing." Every repo's `docs/` is the single place its documentation is written; it flows on its own
to MindAttic.Docs and then to `https://mindattic.com/wiki/docs/` (HOUSE-LAW-14), where people and
LLMs read and search it (MAT-T354).

- **What "exhaustive" covers**, one file per topic under `docs/` (names are a guide, not a rule):
  `overview.md` (what it is, who it's for, the former README), architecture, configuration (every
  setting and environment variable, its default and meaning, with placeholders), requirements and
  dependencies, local setup, deployment (Azure, Hetzner, or "not deployed there", with links to the
  shared runbooks such as `docs/ops/hetzner-deploy-pipeline.md` here), operations, troubleshooting.
- **Docs ship with the change.** A commit that changes behavior, configuration, setup or architecture
  updates `docs/` in the same commit, under the same ticket. Reviewing a change includes checking its
  docs.
- **A gap is a bug.** Finding something undocumented or out of date: file `--type fix` and fix it; fixes
  are worked without asking (see Ticket intake).
- **Write only in `docs/`.** Never edit the wiki (it is regenerated) or the README pointer.
- **Never a credential.** No API key, password, token or connection string, ever; placeholders like
  `<YOUR_API_KEY>`. The MindAttic.Docs and wiki pipelines also scan for secrets, but that's the last
  line, not the first.
