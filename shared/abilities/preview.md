---
name: preview
description: Show the owner what you made - screenshots of a URL (desktop and phone, headless), a window or screen, or existing images, video and audio - collected into one preview set folder and opened on their screen. Use it unasked at the end of any task whose result can be seen or heard.
argument-hint: "[--title T] [<url> ...] [window title | file ...]"
claude-only: false
claude-allowed-tools: PowerShell, Bash
---
Global MindAttic command (MAT-T191, v0). The owner: "anything you can capture you can show me immediately...
pictures and video of things you are working on headlessly."

## When to use it

**Without being asked**, at the end of a task, whenever your work has a result someone can see or hear: a UI
or layout change, a page or component, a render or 3D model, a generated image, audio or video, a chart. Shoot
the real thing (the deployed or locally running page, the app window, the output file) and show it. Once per
task, at the end, not after every edit. Skip it only when there is nothing visual or audible to show. A user
typing `/preview ...` gets the same thing on demand.

## Run it

One script does it all, and needs only Edge, PowerShell 5.1 and (for windows and screens) `capture.exe`:

```
powershell -NoProfile -ExecutionPolicy Bypass -File <workspace root>\MindAttic.Agency\preview.ps1 `
  -Title "Exam caption follows the voice" -Ticket GAD-T725 -Repo Gadfly `
  -Url https://localhost:5001/practice
```

| Option | Gives |
|---|---|
| `-Url <url>[,<url>]` | Headless Edge screenshots of each URL at every `-Viewport` (default `1440x900,390x844`: desktop, and a real phone viewport at 3x with touch). Works with no desktop and no window. |
| `-Viewport WxH[,WxH]` | Other sizes; any width under 768 is shot as a phone. |
| `-FakeMedia` | Fake camera and microphone, auto-granted, for pages that ask for them (Gadfly's exam room). |
| `-WaitMs N` | How long a page settles before the shot (default 5000). |
| `-Window "title"`, `-Process name`, `-Monitor N`, `-Self` | `capture shot` of a window, a process's window, a monitor, or this CLI's own host. Needs an unlocked desktop. |
| `-File <path>[,<path>]` | Copies existing images, video or audio into the set (renders, generated audio, a recording). |
| `-Set <dir>` | Adds to an existing set instead of starting one (keeps its title, ticket and items). |
| `-NoShow` | Build the set without opening anything. |

`-Title` is required for a new set. `-Repo` defaults to the repo folder you are in; pass `-Ticket` (the ticket you
are working) so the owner can tell sets apart. Each part that fails (no such window, page unreachable) is
reported and skipped; the rest still lands.

## What it makes

`<Temp folder>\MindAttic\Media\Preview\{Repo}\{yyyy-MM-ddTHH.mm.ss}_{Ticket}_{slug}\` (the Temp folder: `%MINDATTIC_TEMP%`, e.g. `R:\`) (or `%USERPROFILE%\Pictures\MindAttic\Preview\...`
when R: is missing), holding `NNN_{tag}.{ext}` files (NNN = 1 + the highest number already there) and
`preview.json`:

```json
{ "schema": "mindattic.preview/1", "id": "2026-11-24T01.34.30_MAT-T191_preview-ability-demo",
  "title": "...", "repo": "...", "ticket": "...", "created": "...", "updated": "...", "status": "done",
  "items": [ { "file": "001_desktop.png", "kind": "image", "caption": "desktop 1440x900", "at": "...",
               "source": { "type": "web", "url": "...", "viewport": "1440x900", "mobile": false } } ] }
```

Then it shows the set: `<Temp folder>\Apps\MindAttic.Media.Viewer\MindAttic.Media.Viewer.exe <set>` when that is deployed;
otherwise the first image opens in its default app (Microsoft Photos, where the arrow keys walk the rest of the
folder); a set with no image opens its first file (video or audio player).

## Report

Always give the owner, in your final message:
1. The set path and what is in it (one line per item, or a count when there are many).
2. How it was shown (or that it could not be, e.g. no desktop).
3. The copy-paste block the script prints under "Reopen it (PowerShell):", verbatim.

## Notes

- Web shots drive Edge over the DevTools protocol (one headless Edge per URL, a shared profile in
  `%LOCALAPPDATA%\MindAttic\Preview\EdgeProfile`, one agent at a time via a named mutex), because
  `msedge --screenshot` cannot go below a ~500 px window and so cannot show a real phone. A heavy, animated
  page takes about 20 s per viewport.
- `capture.exe` is looked up as in `/capture`: `capture` on PATH, then
  `%LOCALAPPDATA%\MindAttic\Capture\bin\capture.exe`; if neither exists, run
  `powershell -File <workspace root>\MindAttic.Media.Capture\run.ps1 -Redeploy` (the workspace root: `%MINDATTIC_WORKSPACE%`, e.g. `D:\Projects\MindAttic`) once. `-Self` fails in a subagent or a
  windowless host; name the window instead.
- Sets are never deleted by this command.

If `MindAttic.Agency` isn't checked out in the workspace, use the same path under `mindattic-agent-standard`.
