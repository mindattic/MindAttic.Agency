---
name: unstuck
description: Recover a Windows desktop that stopped responding to clicks - release stuck input, kill hung/runaway processes, restart a hung Explorer.
argument-hint: "[check | hooks | overlays | explorer]"
claude-only: false
claude-allowed-tools: PowerShell, Bash
---
Read `<workspace root>\Unstuck\commands\unstuck.md` (the workspace root: `%MINDATTIC_WORKSPACE%`, e.g. `D:\Projects\MindAttic`) and follow its instructions exactly,
substituting `$ARGUMENTS` for its argument placeholder. The canonical body lives in the Unstuck
repo, versioned alongside the recovery script and the UnstuckTaskbar tray app that also invokes it;
this ability is only the provider-neutral pointer to it, so it is never duplicated here.
