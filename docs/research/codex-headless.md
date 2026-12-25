# Codex CLI headless: running it in the fleet beside Claude (MAT-T868)

Researched 2026-12-25 on this machine (`codex-cli 0.153.4`, signed in with a ChatGPT plan, plan type `team`) from the
CLI's own help text, its generated app-server schema, its local files, the Orchestrator and Agency sources, and
OpenAI's public docs. No Codex session was started and no tokens were spent. Anything not checked first-hand is marked
**Unverified**.

## 1. Recommendation

1. **Build the review step that is already ticketed, as a job outside CliHost.** `codex exec review --commit <sha>` with
   `--json`, `--output-schema` and `-o` is a complete, read-only, one-shot reviewer. It needs no terminal, no idle
   detection and no new hosting. The Orchestrator tickets for it exist and are approved: M.ORCH-T5635 (engine) and
   M.ORCH-T5636 (`orchestrator review` and review-on-close). Nothing in this research changes their shape; section 5
   adds the details they need (the schema, the prompt, the flags, the pacing check).
2. **Do not host Codex in CliHost yet.** Codex already runs as a ChatHost chat (one `codex exec --json` turn per message,
   resumed by thread id), takes dispatched tickets, and is paced on its own 5-hour and weekly meter. That covers
   "start, pace, feed a ticket, collect the result". A CliHost terminal would only add a second way to do the same.
3. **Read Codex's limits from `codex app-server` (`account/rateLimits/read`) instead of only from session logs.** The log
   reader only learns the numbers after a Codex turn has run; the app-server call answers at any time and costs no tokens.
4. **Add the scoreboard as a small table fed by review results**, then let `ProviderChoice` read it. Start by recording;
   route on it only after about 30 scored tasks per task type and vendor.
5. **Keep Codex on its ChatGPT sign-in on this one trusted machine, and serialise its jobs.** OpenAI's docs allow that for
   private, trusted machines and say one `auth.json` must not be shared by concurrent jobs or machines. An API key is
   OpenAI's recommended route for automation but bills per token, which the owner's rule forbids without a say-so.

## 2. Findings: how Codex runs unattended

Checked on the installed CLI unless a source is named.

| Topic | Finding |
|---|---|
| Headless run | `codex exec [PROMPT]` (alias `e`). Prompt as an argument, or from stdin (`-`); piped stdin with a prompt is added as a `<stdin>` block. Progress goes to stderr, the final message to stdout. |
| Working folder | `-C <dir>`, `--add-dir <dir>` for extra writable folders, `--skip-git-repo-check` outside a git repo. |
| JSON output | `--json` prints JSONL events: `thread.started` (with `thread_id`), `turn.started`, `turn.completed` (with `usage`: `input_tokens`, `cached_input_tokens`, `output_tokens`, `reasoning_output_tokens`), `turn.failed`, `item.*`, `error`. Items: agent message, reasoning, command execution, file change, MCP tool call, web search, plan update (OpenAI docs). |
| Final answer to a file | `-o <file>` writes the last message. `--output-schema <file>` makes that message fit a JSON Schema, so a review can return findings as data. |
| Exit codes | **Unverified.** The docs page lists none; ChatHost's engine already treats a non-zero exit as failure. |
| Review mode | `codex exec review` (and `codex review`): `--commit <SHA>`, `--base <BRANCH>`, `--uncommitted`, `--title`, a custom prompt, plus `--json`, `--output-schema`, `-o`, `-m`, `--ephemeral`. It has no `-C` or `-s` flag: run it with the repo as the current folder. |
| Sandbox modes | `-s read-only` (the `exec` default per the docs), `workspace-write`, `danger-full-access`. `--approve-for-me` sends approval requests to an automatic reviewer under workspace-write. `--dangerously-bypass-approvals-and-sandbox` turns both off; the Orchestrator starts Codex panes and ticket chats with it. `--full-auto` is gone (docs). |
| Approvals when headless | `exec` asks nothing. An action that would need a new approval fails and the error goes back to the model (docs). |
| Sandbox on Windows | Three implementations: `mxc` (no admin setup, needs Windows 11 24H2 build 26100.9278 or newer), `elevated` (admin setup once, separate low-rights users and firewall rules), `unelevated` (weaker network isolation). This machine has `[windows] sandbox = "elevated"`. Agency's own test (MAT-T100) found default-policy commands "blocked by policy" in `exec` on Windows, so a writing Codex job needs either the bypass flag or a tested workspace-write setup. Read-only review is not affected. A community report says workspace-write can leave folders owned by a sandbox user; **unverified** here. |
| AGENTS.md | Read natively: from the project root down to the working folder, `AGENTS.override.md` then `AGENTS.md`, up to `project_doc_max_bytes` (32 KiB by default) in total (docs). Agency's `AGENTS.md` is 633 lines, so check it fits, or the tail is dropped without notice. Project config and project MCP servers load only for trusted projects; this workspace is trusted in `config.toml`. |
| MCP | `codex mcp add/list/get/remove/login`; servers also in `config.toml` (`[mcp_servers.*]`). `codex mcp-server` runs Codex itself as an MCP server over stdio. A required MCP server that fails to start makes `exec` exit with an error (docs). |
| Hooks | `hooks.json` in `$CODEX_HOME`, in a trusted project's `.codex/`, or system-wide. Events in the docs: `SessionStart`, `SessionEnd`, `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `PreModelRequest`, `PostModelRequest`, `PreCompact`, `PostCompact`, `SubagentStart`, `SubagentStop`, `Stop`, `Interrupt`. `PreToolUse` can deny (`permissionDecision: "deny"`, or exit code 2). A `Stop` hook's `decision: "block"` makes Codex continue with a new prompt. Agency confirmed on 2026-11-06 that these fire in `codex exec` and that a deny really blocks (`docs/hook-contract-matrix.md`). |
| Hook trust | A hook runs only after its exact definition is trusted once in the TUI (`/hooks`); a changed hook is skipped until trusted again. `--dangerously-bypass-hook-trust` skips the check for one run. A headless job whose pacing depends on the hook should pass it, or the hold can be silently absent. |
| Notify | `notify = [program, args]` in `config.toml` runs a program when a turn ends. Here it is already taken by Codex's own computer-use helper (`turn-ended`). There is no `Notification` hook event (Agency, MAT-T100). Use the `Stop` hook or the process exit instead. |
| Session resume | `codex exec resume <SESSION_ID>` or `--last`, and `codex exec fork <id>`. Sessions are JSONL files under `~/.codex/sessions/yyyy/MM/dd/`. `--ephemeral` saves none. `codex queue` queues a message for an existing session (**unverified** how it behaves headless). |
| Subagents | Real ones exist (`spawn_agent`, `wait_agent` and so on). The docs say they are on by default and used when asked; custom agents are TOML files in `~/.codex/agents/` or `.codex/agents/`; they inherit the parent's sandbox and approvals and use more tokens. On this install `multi_agent` is stable and on, `multi_agent_v2` stable and off; Agency's test needed `multi_agent_v2=true` for `spawn_agent` in `exec`. Whether the default now spawns in `exec` is **unverified**. |
| App server | `codex app-server` speaks JSON-RPC over stdio: `thread/start`, `thread/resume`, `turn/start`, `turn/steer`, `turn/interrupt`, `review/start` (targets: uncommitted, a branch, a commit `sha`, or custom instructions), `account/rateLimits/read`, `account/usage/read`. Marked experimental. `codex app-server generate-json-schema --out <dir>` writes the schema for the installed version. |

## 3. Findings: limits and reading usage

| Topic | Finding |
|---|---|
| Sign-in here | `auth_mode` is `chatgpt`; plan type `team`; `codex login status` prints "Logged in using ChatGPT". |
| Windows | Two windows: a 5-hour one and a weekly one. The latest local session log shows `primary` with `window_minutes: 300` and `secondary` with `window_minutes: 10080`, each with `used_percent` and `resets_at`, plus a `credits` block (`has_credits: true`, a balance). |
| Plan numbers (OpenAI pricing page, read 2026-12-25) | Free $0 and Go $8: small model only. Plus $20: ranges per 5 hours by model, for example 15 to 160 local messages on GPT-6.1 Sol (this machine's configured model), 17 to 180 on GPT-6.2 Sol, 18 to 150 on GPT-6.3 Astra, 350 to 3,000 on GPT-6 Luna. Business ($20 a user yearly, $25 monthly): same 5-hour estimates as Plus. Pro ($100, $200 or $500): "no five-hour limit currently". "Weekly limits may also apply"; no weekly numbers are published. Local reviews count toward the general limits; reviews through GitHub have their own category. Credits extend use after a limit. |
| API key | Standard API prices, billed apart from the plan. `codex exec` and `codex review` read `CODEX_API_KEY` (not `OPENAI_API_KEY`). The Orchestrator sets only `OPENAI_API_KEY`, so Codex here keeps billing the plan, as `docs/electron/chathost.md` already notes. |
| Plan sign-in for automation | OpenAI's CI guide: "The right way to authenticate automation is with an API key." ChatGPT-managed auth is allowed as an advanced route on trusted private machines, never for public repos; one `auth.json` per runner or serialised job stream, not shared across concurrent jobs or machines; Codex refreshes the token about every 8 days and writes it back. The Orchestrator's roadmap noted on 2026-11-16 that OpenAI allows plan sign-in "for approved partner tools only"; this page does not repeat that. Which terms apply to a fleet of plan logins is **unverified** and worth one more read before adding a second Codex login. |
| Read usage, way 1 (built) | The Orchestrator's `ProviderLogReader` reads `token_count` events from Codex's session logs and publishes the two percentages to the `provider-limits` state row. It is only as fresh as the last Codex turn. |
| Read usage, way 2 (not built) | `codex app-server`, then `initialize`, then `account/rateLimits/read`. The installed schema's reply (`GetAccountRateLimitsResponse`) holds `rateLimits.primary` and `.secondary` (`usedPercent`, `resetsAt`, `windowDurationMins`), `planType`, `credits` (`balance`, `hasCredits`, `unlimited`), `rateLimitReachedType`, `spendControlReached`, and `rateLimitsByLimitId`. The server also pushes `account/rateLimits/updated`. The method exists in this install's schema; the call itself was not made. |
| Read usage, way 3 | `account/usage/read` returns tokens per day and per thread, by model, with estimated credits and USD (schema checked, call not made). `/status` in the TUI and chatgpt.com/codex/settings/usage show the same for a person. |
| Known rough edges | Community reports (not official) of the CLI refusing with quota left, and of the 5-hour window being lifted and restored for a time. Treat a missing 5-hour window as "weekly only", as the Orchestrator already does for an Ultra Claude login. |

## 4. Findings: what exists here and what is missing

Already built (Orchestrator epic M.ORCH-T5595, `docs/SERVICES.md` section 1c, `docs/electron/chathost.md`):

| Need | State |
|---|---|
| Start a Codex CLI | Built. A Codex pane (`ProviderCommands`, `CliLaunchSpec.Provider`) or a Codex chat (ChatHost `engines/codex.ts`). |
| Pace it | Built. `pace-gate.py codex` on Codex's `PreToolUse` holds, then refuses, at `ProviderCapPercent` (90) of either window. `test-gate.py` and `commit-gate.py` are wired too. |
| Feed it a ticket | Built. `orchestrator dispatch <ID> --provider Codex` opens a Codex chat with the brief; the claim is Codex's. `ProviderSpillover` (off by default) sends work to Codex when every Claude login is stopped. |
| Know it is idle | Partly. Its `Stop` hook writes an activity record, and a chat's turn ends when its `codex exec` process exits. The Foreman only looks for Claude processes (`ForemanReads`, reason `NotClaude`), and the context gate never pushes a Codex CLI onto tickets. |
| Collect its result | Partly. The chat's transcript and `turn.completed` usage are kept. Nothing reads a structured result. |
| Ask the other vendor | Built. `orchestrator ask codex|claude` (commit 5aedb1e44) and the `ask_codex` chat tool. |
| Review the other vendor | **Missing.** M.ORCH-T5635 and M.ORCH-T5636 are approved and open. The existing `orchestrator review` verb is a different thing (a Sonnet ticket's Opus review); the new verb needs a name that doesn't collide. |
| Scoreboard | **Missing.** M.ORCH-T5609 is proposed, not approved. The roadmap's "record per model" (Phase 10) is the same idea, unbuilt. |
| Limits read on demand | **Missing** (way 2 above). |
| More than one Codex login | **Missing.** Everything reads one `~/.codex`. A second login needs its own `CODEX_HOME`, as Claude's logins have their own config folders. |
| Agency | Abilities render into `$CODEX_HOME/skills`; `shared/codex-command-catalog.md`; hooks installed by `install-hooks.ps1`; the `reviewer` role exists in `shared/roles/` but is written for a Claude subagent. `/allocate` is Claude-only. |
| `codex-standard/` | Not about the Codex CLI. It is the older documentation standard ("Codex" as in the BIBLE docs) and the README-to-HTML engine. Nothing to reuse. |

## 5. The review loop

**Trigger.** A ticket closes with a commit (`tickets ticket close <ID> --ref <sha>`). The daemon sees the close, as
M.ORCH-T5636's `CrossReviewOnClose` setting describes. A git `post-commit` hook is the wrong place: it runs inside the
author's own commit lock and would hold the commit open for minutes.

**Who reviews.** The vendor that did not write the commit. The author is the claim's provider (the dispatcher already
records Codex claims; everything else is Claude).

**The Codex run (Claude wrote the commit).** From the repo folder:

```
codex exec review --commit <sha> --title "<ticket id and name>" --json --ephemeral
  --output-schema review.schema.json -o <out>.json "<prompt>"
```

- The prompt carries the ticket's name, text and acceptance line, and asks only: does the diff do what the ticket says,
  and does it contain a bug. It says not to run tests (the test gate would refuse them anyway).
- The schema: `verdict` (`pass` or `fail`), `summary`, and `findings[]` with `file`, `line`, `severity`
  (`bug`, `rule`, `nit`), `summary`, `confidence` (0 to 1).
- Before starting, check the `provider-limits` row: skip, and queue the review, while Codex is at its cap. One review at
  a time per `auth.json`.
- A 10-minute limit, then the process tree is ended, as `ask` does. The Claude login's credentials are removed from the
  environment.

**The Claude run (Codex wrote the commit).** `claude -p` in plan mode with the same prompt and the same schema in the
prompt, on a login that has room, as `orchestrator ask claude` already runs.

**What is filed.**
- Pass: one note on the ticket, "Reviewed by Codex at <sha>: pass", and a label `reviewed:codex`.
- Fail: one note with the summary, and each `bug` or `rule` finding at confidence 0.7 or more is a fix ticket
  (`--source auto`, part of the same feature, `requires` nothing), which waits for approval like any automated fix.
  Nits go in the note only. A reviewer never edits code.
- A fix ticket is worked by the original author's vendor, and its commit is reviewed once more. A review of a review fix
  files no third round: a second fail goes to the owner inbox.

**Scoring.** One row per reviewed commit: repo, ticket, task type, author vendor and model, reviewer vendor and model,
tokens, minutes, verdict, findings filed, and later for each finding whether its fix ticket was closed with a commit
(a true finding) or closed wont-do (a false alarm).

- **Task type** comes from what the ticket already has: its type (`fix`, `feature`, `docs`, `chore`, `debt`), plus the
  repo's stack (C#, TypeScript, Python, Unity, Unreal, PowerShell), read from the files the commit touched.
- **Author score** per vendor and task type: share of commits that passed first time, weighted by false alarms
  (a wont-do finding does not count against the author).
- **Reviewer score** per vendor and task type: true findings per review, and false-alarm rate.
- **Routing.** `ProviderChoice` asks the scoreboard once a task type has 30 or more scored commits for both vendors:
  the better author gets the ticket if it has room, else the other. Below 30 it keeps today's rule (Claude first, Codex
  on spillover). Every tenth ticket of a type goes to the lower-scored vendor so the numbers stay current.
- The numbers 0.7, 30 and "every tenth" are Vault settings.

## 6. Smallest first step and full target

**First step (about two tasks, both already filed):** M.ORCH-T5635 and M.ORCH-T5636 with `CrossReviewOnClose` on for one
repo. Value on day one: every Claude commit in that repo gets a second reader from another vendor, for a few percent of
Codex's 5-hour window per review, with no change to how Claude works.

**Full target:**
1. Review on every close, both directions, with the result on the ticket.
2. The scoreboard table and a pane or `orchestrator scoreboard` to read it.
3. Codex limits read on demand through the app server, per Codex login.
4. More than one Codex login (a `CODEX_HOME` per member), with jobs serialised per login.
5. Routing by score in `ProviderChoice`.
6. The Foreman treats an idle Codex chat as a hand it can give a ticket to.
7. Only if still wanted after that: Codex in a CliHost terminal, driven through `codex app-server` (`turn/start`,
   `turn/steer`, `turn/interrupt`) instead of keystrokes.

## 7. Which model family is better at what (a hypothesis to measure)

Public evidence is thin, mostly secondary, and mixes model and harness. Use it only to pick what to measure first.

| Claim | Evidence | Strength |
|---|---|---|
| Codex is stronger at terminal and shell work and short, clearly scoped tasks | Terminal-Bench 2.x boards put Codex CLI entries first in most snapshots (for example GPT-6 Astra on Codex CLI 87.4% against Claude Fable 5 on Claude Code 83.8% on TB 2.1, as reported by Snorkel's board through a search summary) | Medium. The gap is a few points and changes with each release. |
| Claude is stronger at long multi-file changes and refactors | SWE-bench Pro figures in secondary sources favour Claude (for example 69.2% against 58.6% in a mid-2026 summary) | Medium to weak. Not read from Scale's own page. |
| The two are level on ordinary bug fixes | SWE-bench Verified near-tie in several sources | Medium. |
| Codex is a good reviewer of logic errors and edge cases | Blog comparisons (DataCamp and others), no cited benchmark | Weak. |
| A reviewer from a different vendor finds more than one from the same vendor | The Orchestrator's own roadmap assumes it; no public study was found in this pass | **Unverified.** This is the main thing the scoreboard will show. |
| Codex uses fewer tokens per task | One uncited figure (1.5M against 6.2M tokens on one task) | Weak. |

First measurements to take: first-time pass rate by vendor for `fix` tickets in C# and TypeScript, PowerShell and build
script tasks (the Terminal-Bench claim), and multi-file `feature` tickets (the SWE-bench Pro claim).

## 8. Proposed tickets

Already filed, build as they are:

- MindAttic.Orchestrator: M.ORCH-T5635, the cross review engine. Add from this doc: `codex exec review --commit` with `--output-schema`, the findings schema, the limit check before the run.
- MindAttic.Orchestrator: M.ORCH-T5636, the review verb and `CrossReviewOnClose`. Add: a verb name that doesn't collide with the existing `orchestrator review`; nits stay in the note; no third review round.

New, one story each:

- MindAttic.Orchestrator: a review of a commit is recorded as one scoreboard row (author, reviewer, task type, verdict, findings, tokens, minutes).
- MindAttic.Orchestrator: a finding's outcome (fixed or wont-do) is written back to its scoreboard row when its fix ticket closes.
- MindAttic.Orchestrator: `orchestrator scoreboard` prints first-time pass rate and true-finding rate per vendor and task type.
- MindAttic.Orchestrator: Codex's limits are read on demand from `codex app-server` `account/rateLimits/read` and published to the `provider-limits` row.
- MindAttic.Orchestrator: a queued review waits while the reviewer is at its cap and runs when its window resets.
- MindAttic.Orchestrator: automatic dispatch picks the vendor by scoreboard for a task type with enough scored commits, else by today's rule.
- MindAttic.Orchestrator: a second Codex login runs under its own `CODEX_HOME`, with its own meter and one job at a time.
- MindAttic.Orchestrator: the Foreman gives an idle Codex chat the next ticket its login may take.
- MindAttic.Orchestrator: headless Codex jobs pass `--dangerously-bypass-hook-trust` (or check trust first) so the pace gate cannot be skipped silently.
- MindAttic.Agency: the `reviewer` role has a vendor-neutral prompt and the findings JSON Schema, used by both review directions.
- MindAttic.Agency: `AGENTS.md` fits Codex's 32 KiB instruction limit, or `install-hooks.ps1` raises `project_doc_max_bytes`.
- MindAttic.Agency: `docs/hook-contract-matrix.md` records whether hooks fire in `codex exec review`, `exec` exit codes, and whether `spawn_agent` works in `exec` with default features.
- MindAttic.Agency: one read of OpenAI's current terms on plan sign-in for unattended use, recorded with its date, before a second Codex login is added.
- MindAttic.Tickets: a ticket shows its review verdicts (who reviewed, which commit, pass or fail) and its review-filed fixes.

## 9. Sources

First-hand, on this machine (2026-12-25):

- `codex --help`, `codex exec --help`, `codex exec review --help`, `codex review --help`, `codex mcp --help`, `codex login --help`, `codex login status`, `codex features list`
- `codex app-server generate-json-schema` (methods and `GetAccountRateLimitsResponse`, `GetAccountTokenUsageResponse`, `ReviewStartParams`)
- `~/.codex/config.toml`, `~/.codex/hooks.json`, the newest `~/.codex/sessions/**/rollout-*.jsonl` (`rate_limits` only), `auth.json` (field names only)
- MindAttic.Orchestrator: `docs/SERVICES.md` 1c, `docs/SPEC.md` E28, `docs/electron/chathost.md`, `docs/AGENTIC_ROADMAP.md`, `docs/contracts/CLI_LAUNCH.md`, `ProviderLogReader.cs`, `ProviderChoice.cs`, `AgentGate.cs`, `ForemanReads.cs`, `AskCommand.cs`
- MindAttic.Agency: `AGENTS.md`, `docs/hook-contract-matrix.md` (Codex section, MAT-T94, MAT-T98, MAT-T100)

Web (read 2026-12-25; `developers.openai.com/codex/*` now redirects to `learn.chatgpt.com/docs/*`):

- Non-interactive mode: https://learn.chatgpt.com/docs/non-interactive-mode
- Pricing and limits: https://learn.chatgpt.com/docs/pricing
- CI/CD auth: https://learn.chatgpt.com/docs/auth/ci-cd-auth
- Hooks: https://learn.chatgpt.com/docs/hooks
- Windows sandbox: https://learn.chatgpt.com/docs/windows/windows-sandbox
- Subagents: https://learn.chatgpt.com/docs/agent-configuration/subagents
- AGENTS.md (search summary only): https://learn.chatgpt.com/docs/agent-configuration/agents-md
- App server (search summary only): https://developers.openai.com/codex/app-server
- Rate-limit read API origin (search summary only): https://github.com/openai/codex/pull/5302
- Reading quotas from a script (search summary only): https://ianlpaterson.com/blog/tracking-claude-codex-gemini-quotas-from-one-script/
- Windows sandbox design (search summary only): https://openai.com/index/building-codex-windows-sandbox/
- Community limit reports (search summary only): https://community.openai.com/t/codex-rate-limits-discussion-thread/1378553
- Terminal-Bench 2.1 board (search summary only): https://snorkel.ai/leaderboard/terminal-bench-2-1/ and https://www.tbench.ai/leaderboard/terminal-bench/2.1
- SWE-bench Pro (search summary only): https://safe.ai/blog/evaluating-ai-progress-on-swe-bench-pro
- Codex against Claude Code, secondary: https://www.datacamp.com/blog/codex-vs-claude-code
- Codex against Claude Code, secondary (page refused the fetch; search summary only): https://www.morphllm.com/comparisons/codex-vs-claude-code
