---
name: viewer
description: Open an image (or other media file) in MindAttic.Media.Viewer - /viewer <filePath>.
argument-hint: "<filePath>  e.g. D:\Projects\MindAttic\Convergence.Game\artifacts\scenario-region\scenario-region.png"
claude-only: false
claude-allowed-tools: PowerShell, Bash
---
# Viewer - open a file in MindAttic.Media.Viewer

Global MindAttic command (MAT-T615). Opens `$ARGUMENTS` in the local deploy of
`MindAttic.Media.Viewer`, detached, so the CLI carries on.

## 1. The path

- `$ARGUMENTS` is the file to open. Trim surrounding quotes and whitespace; a relative path is
  resolved against the current working directory.
- No path given: say "Usage: /viewer <filePath>" and stop.
- The file doesn't exist: say so, naming the full path you looked for, and stop. Don't guess another file.

## 2. Find the Viewer

In order:
1. `<Release folder>\MindAttic.Media.Viewer\MindAttic.Media.Viewer.exe`, where the Release folder is
   the one `/release` deploys to (`R:\Apps` on this machine).
2. Not there: the Viewer hasn't been deployed here. Say so and that `/release` from the
   `MindAttic.Media.Viewer` repo deploys it, then stop. Don't build an ad hoc copy.

## 3. Open it

Start the exe detached with the full path as one quoted argument (paths may contain spaces). In
PowerShell:

```powershell
Start-Process -FilePath "<viewer exe>" -ArgumentList ('"' + "<full file path>" + '"')
```

Reply with one line: the file that was opened. Don't wait for the Viewer to close.
