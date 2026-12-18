---
name: tour
description: Play the MindAttic TourGroup - every app's and site's tour in turn, through the deployed Auto.GamePlay - "/tour all" plays the whole group, "/tour <name>[,<name>]" only those entries, "/tour loop" the whole group over and over, "/tour list" lists the entries.
argument-hint: "all | list | loop | <name>[,<name>]  e.g. /tour all, /tour MindPuck.Unreal,ryandebraal.com"
claude-only: false
claude-allowed-tools: PowerShell, Bash
---
# Tour - play the MindAttic TourGroup

Global MindAttic command (AUTO-T90). The TourGroup (`Auto.GamePlay\tours\mindattic.tourgroup.json`)
lists every deployable app and site with its tour: games run their run.ps1 `Tour` arguments, web
entries open in MindAttic.Browser and play a page script, desktop apps show for a while and close.
`agp tourgroup play` starts each entry, plays it, stops it and moves on to the next.

## 1. Find agp

`<Release folder>\Auto.GamePlay\agp.exe`, where the Release folder is the one `/release` deploys to
(`R:\Apps` on this machine). Not there: say Auto.GamePlay isn't deployed and that `/release` from
the `Auto.GamePlay` repo deploys it, then stop. Don't build an ad hoc copy.

## 2. Map the argument

Trim `$ARGUMENTS`; matching is case-insensitive.

| `$ARGUMENTS` | Run |
|---|---|
| `all` | `agp tourgroup play` |
| `loop` | `agp tourgroup play --loop` |
| `list`, or nothing | `agp tourgroup list` |
| `<name>[,<name>...]` | `agp tourgroup play --only <names>` |

Names are entry names as `agp tourgroup list` prints them (usually the repo name; web entries carry
the site name). A name that isn't in the list: run `agp tourgroup list`, show it, and stop.

## 3. Run it

- `list` runs in the foreground (it returns at once); show its output.
- Every `play` runs a long time (minutes per entry). Start it detached in its own console window so
  the CLI carries on and the owner can watch the log:

  ```powershell
  Start-Process -FilePath "R:\Apps\Auto.GamePlay\agp.exe" -ArgumentList 'tourgroup','play'   # plus '--loop' or '--only','<names>'
  ```

  Don't wait for it and don't poll it.

Reply in two lines: what is playing (the whole group, looping, or the named entries), and how to
control it: **Ctrl+Alt+End** stops the tour (the current app is closed), **Ctrl+Alt+PageDown**
skips to the next entry.
