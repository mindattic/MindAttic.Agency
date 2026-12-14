---
name: pacing
description: "/pacing off runs this CLI without pace holds until it closes or /pacing on (the default for every new CLI); a bare /pacing says which this CLI is on. The week's pace is held and lifted with it; the stops at the login's cutoffs still apply."
argument-hint: "[on|off]"
claude-disable-model-invocation: true
claude-only: false
---
/pacing $ARGUMENTS was typed in this CLI, and MindAttic.Orchestrator's context gate has recorded it
for this CLI process only. With off: no pace holds (subagents included) until the CLI closes or
/pacing on is typed, the week's pace included: neither its tool-call hold and slower subagents above
the week's line to its cutoff, nor its wind-down just under the cutoff. Its usage still counts toward
its login's pace, so other CLIs absorb it, and the stops at the login's cutoffs still apply. With on:
this CLI is held to the pace again. Reply with one short line confirming which, then carry on with whatever was asked.
