---
layer: standard
status: living
ticket: MAT-T732
---
# The Electron standard: how a MindAttic WPF app becomes an Electron app

> Owner, 2026-12-19: "All WPF apps should be rewritten to Electron, no more XAML, more HTML/JS/CSS" (MAT-T732).
> This amends MAT-T587 (`MindAttic.Components/docs/electron/ARCHITECTURE.md`): the WPF UI is no longer kept for
> good. It runs beside the Electron app only until that app's parity check passes, and then it is deleted.
>
> **Owner decision, 2026-12-19:** renderers are React + TypeScript on the existing kit (`@mindattic/electron-react`,
> plain `.css` files over token custom properties). Shape-B apps (WPF around local HTML) may keep their own HTML/JS
> during the shell swap, styled with the kit's CSS class contract (`ma-btn ma-btn--default ma-btn--md`).
>
> Kit id props: menu items take `elementId` (their `id` is the command id); ListView takes a `getItemId(item)`
> callback; Tabs/TabStrip/TreeView/Select options take `id`.

## 1. Rules

1. Every MindAttic desktop app with a XAML UI becomes an Electron app on the MindAttic Electron kit
   (`MindAttic.Components/electron/`, design `docs/electron/ARCHITECTURE.md`, wire protocol `docs/electron/PROTOCOL.md`).
   No new XAML is written, and no WPF feature work is done in a repo whose Electron epic is open.
2. **The logic stays in .NET.** The app's Core library is hosted headless in `<App>.UiHost`. Nothing that works in C#
   is rewritten in TypeScript (single source).
3. **The UI comes only from the kit.** Controls from `@mindattic/electron-react`, the frame from
   `@mindattic/electron-shell`, colours from `@mindattic/electron-tokens`. One `Button`, configured by `variant`,
   `size`, `icon`, `toggle`, `busy`, `selected` and the WPF `preset` names. An app never registers its own button
   variants or presets, never ships its own control CSS, never hand-writes a hex colour. A missing control or look is
   added to the kit first (a Components ticket the app's task `requires`).
4. **Parity first, then delete.** The WPF project keeps building and deploying beside the Electron app until the owner
   signs off the parity check. Then, in one task, the WPF project, its tests, its `MindAttic.Components.Wpf` reference
   and its `App.xaml` are deleted.
5. **Callers keep working.** Every exe name, switch, pipe, mutex, protocol (`x://`) and app-bus source another program
   uses is listed before the port starts and is kept or repointed in the same epic (section 6).
6. **Secrets never reach the renderer or a log.** Vault stays the only key store and is read by the UiHost.

## 2. Layout of a converted repo

```text
<repo>/
  src/<App>.Core/                 UI-neutral net10.0 library (existing, or extracted from the WPF view models)
  src/<App>.UiHost/               Microsoft.NET.Sdk.Web, net10.0; MindAttic.Components.Electron.Host (NuGet);
                                  Program.cs: AddElectronHost + AddContract + MapElectronHost; Contract/ is generated
  src/<App>.Electron/             written by @mindattic/create-electron-app --dotnet --ui-host
    package.json                  scripts: dev, build, release (mindattic-electron), typecheck, lint, format, test, test:e2e
    mindattic-electron.config.js  appName, appId, productName, executableName
    contract.ts                   defineContract: every method and state path, the only shared shape
    kit/*.tgz                     the kit, packed by Components' publish-kit.ps1 (never by hand)
    src/main/index.ts             createApp({ name, title, protocol, window, backend: { appName, devPath }, launch, media })
    src/preload/index.ts          import "@mindattic/electron-bridge/preload"
    src/renderer/                 index.html, main.tsx (mountApp(defineApp(...))), pages/<View>Page.tsx
    test/*.test.ts                node:test unit tests
    e2e/*.spec.ts                 Playwright through @mindattic/electron-testing/playwright
  src/<App>.Wpf/ (or old name)    kept until parity sign-off, then deleted
  tests/<App>.UiHost.Tests/       NUnit + MindAttic.Components.Electron.Host.Testing
  .agent/publish.json             { "kind": "electron", ... } (section 4)
  run.ps1, run.bat                the shared template; no hand-rolled build script
```

- The exe is `<App>.Electron.exe`; its backend is `resources\backend\<App>.UiHost.exe`.
- `createApp`'s `name` is lower-case letters, digits and dashes (e.g. `tickets`): the renderer origin `app://tickets/`
  and the deep-link scheme.
- Discovery file `%LOCALAPPDATA%\MindAttic\<App>\uihost.json`; logs go to MindAttic.Log under `<App>`.

## 3. Process model

```text
<App>.Electron.exe (main) --spawn, token in env, supervise, restart with backoff, host.shutdown on quit--> <App>.UiHost.exe
   | preload: window.mindattic (contextIsolated, sandboxed, no Node)                                      | Core services
   | renderer pages <--IPC--> Main relay <--ws://127.0.0.1:<port>/bridge, JSON-RPC 2.0-->                  | state, events
```

- **State paths, not view models.** The UiHost publishes `<app>.<noun>` paths (`state.snapshot` / `state.patch`); calls
  are `<app>.<noun>.<verb>`; events `event.<name>`. Presentation a WPF view model computed moves to the renderer;
  domain logic moves into Core.
- **One host per app and user** (`ElectronHostOptions.SingleInstance = true`). The UiHost exits with the UI unless the
  app is a background service by design (RAM: each app bundles Chromium; never leave a UiHost resident by default).
- **Headless switches** (`--write-settings-manifest`, `--register-protocol`, `--write-device-keys`, ...) belong to
  `<App>.UiHost.exe` and exit before Kestrel starts. Switches that open or steer a window (`--ticket ID`, a file to
  open, ...) go to `<App>.Electron.exe` through `createApp`'s `launch` mapping, on first and second launch.
- **Local files** are served read-only by Main on `app://<name>/media/<root>/<path>` from roots named in
  `createApp({ media })`; never `file://`, never a UiHost HTTP route.

## 4. Build, release and deploy

- Refresh the kit with `powershell -File MindAttic.Components\electron\tools\publish-kit.ps1 -App <repo>\src\<App>.Electron`
  (packs a clean export of `origin/main`, bumps the app's `kit/` specs).
- `.agent/publish.json`:

```json
{ "kind": "electron",
  "app": "src/<App>.Electron",
  "uiHost": "src/<App>.UiHost/<App>.UiHost.csproj",
  "beside": ["src/<App>.Wpf/<App>.Wpf.csproj"] }
```

  `beside` lists WPF projects still shipped during the parity window; removed when WPF is deleted.
- `/release` and `run.ps1 -Redeploy` go through deploy-lib's `Publish-Electron`:
  1. `npm ci` when `package.json`, the lockfile or `kit\` is newer than `node_modules`.
  2. `dotnet publish` the UiHost (Release, win-x64, self-contained), and each `beside` project into the same stage.
  3. `npx mindattic-electron release <app> --ui-host <uihost publish> --beside <stage> --out <stage>.electron`
     (a file name the WPF build also has fails the release).
  4. Merge into the stage, then `Install-DeployFolder` to `R:\Apps\<repo>\`.
- The run.ps1 override block holds `Exe = '<App>.Electron.exe'` and nothing else. `-RunDebug` runs `npm run dev`.
- Versions are whole numbers from the repo's `vN`.

## 5. Window, single instance, tour

- `createApp({ window: { width, height, minWidth, minHeight } })` takes the WPF MainWindow's numbers; keep the native
  frame so TourGroup client-area sizing and Capture's crop work as with WPF; `title` is the WPF window's title.
  In `--tour` the saved window state is ignored.
- Single instance is the kit's lock; a second launch focuses the first window and hands it its argv.
- `<App>.Electron.exe --tour [args]` sets `launchInfo().tour` for the renderer and `MINDATTIC_TOUR=1` for the UiHost,
  shows safe demo state, and never sends, deploys, deletes or buys anything.
- **DOM ids are the old AutomationIds.** Every element a TourGroup stop, test or doc names by `x:Name` /
  `AutomationProperties.AutomationId` keeps that exact string as its DOM `id`, on the element that takes the click or
  text; every element a stop names by text keeps that text as its accessible name.
- **TourGroup entry:** `kind: "electron"`, `exe: <App>.Electron.exe`, `stops` unchanged. The runner starts the exe with
  `--tour --remote-debugging-port=<electronDebugPort>` (default 9340; 9333 is MindAttic.Browser's and 9334
  Auto.YouTubeStudio's), attaches the CDP surface the `web` kind uses, and plays stops:
  `Name` clicks `#Name` (else the element with that accessible name), `Field=text` types into `#Field`,
  `Combo>Item` opens `#Combo` and picks `Item`, `~Ns` waits. `softwareRender` does not apply.

## 6. Callers: list them before the port starts

The epic's first task greps the workspace for the WPF exe name, switches, pipes, mutexes, protocol and app-bus source
names, and records them in the repo's `docs/ELECTRON-PORT.md`. Each is **kept** (UiHost keeps the pipe/bus, the kit
keeps the protocol), **repointed** (a task in the caller's repo), or **shimmed** (only when old binaries name the exe:
a forwarder `<OldName>.exe` from `MindAttic.Components.Electron.Shim` relays argv to `<App>.Electron.exe`).

Known: Orchestrator launches `MindAttic.Tickets.Desktop.exe --ticket/--roadmap` (`OrchestratorOptions.cs`,
`SideBar.Electron/src/shared/hostInstruction.ts`); `VaultDesktopContract.ExeName` is compiled into every
`MindAttic.Vault` NuGet consumer (shim + package bump); Vault `--register-protocol`/`--write-device-keys` and Tickets
`--write-settings-manifest` move to the UiHost; TourGroup's `web` kind and Auto.MidjourneyNav depend on
MindAttic.Browser's CDP (port the Browser last among shape-B apps).

## 7. Tests (run only when the owner asks; agents verify by building)

- .NET: NUnit, `tests/<App>.UiHost.Tests`, `ElectronTestHost.StartAsync`; every contract method and state path.
- Renderer and main: `node --test` with FakeHost from `@mindattic/electron-testing` (no vitest or jest).
- End to end: Playwright `_electron` via `@mindattic/electron-testing/playwright` `launchApp` (isolated userData,
  LOCALAPPDATA, roaming); one spec per WPF view, which is the parity check in code.
- Agent build checks: `npm run typecheck`, `npm run build`, `dotnet build`, `.\run.ps1 -Redeploy -DryRun`.

## 8. The epic every app files

Epic "Electron app" under the repo charter, features in order:
1. **Callers and contract** - the caller inventory (section 6); `contract.ts` and the generated C#.
2. **Headless core** - one task per WPF view model holding domain logic: move it to Core, WPF-free, with NUnit tests.
3. **UiHost** - host, methods, state paths, headless switches, single-instance pipes the callers keep.
4. **Screens** - one story per WPF view or main-window tab; one task per screen of about 300 XAML lines or less, plus
   one per modal or dialog.
5. **Desktop integration** - argv and deep links, tray and shortcuts, media roots, `--tour`.
6. **Release** - `.agent/publish.json` and the run.ps1 override, TourGroup entry, shortcut, callers repointed.
7. **Parity and retire** - e2e specs plus an owner sign-off note; then delete WPF, remove `beside`, close.

Every task names the kit tickets it `requires`; kit growth happens on demand, never speculatively.

## 9. Prerequisites (Wave 0) and order

- **Components kit:** K1 launch args + tour mode (`createApp({ launch })`, `desktop.launchInfo()`, tour skips window
  state, keep `--remote-debugging-port`); K2 stable per-item `id` on Tabs/TabStrip/ListView/TreeView/Menu/Select;
  K3 media roots; K4 `electron/tools/publish-kit.ps1` from `git archive origin/main`; K5 Electron.Shim; K6 docs
  (ARCHITECTURE "old UI stays", vitest vs `node --test`, xUnit vs NUnit). On demand: K7 VideoPlayer + TrimBar,
  K8 Viewport3D (three.js), K9 EmbeddedBrowser (WebContentsView), K10 canvas ImageEditor.
- **Agency / mindattic-agent-standard:** A1 deploy-lib `kind: electron` + `Publish-Electron` + `npm run dev` RunDebug
  (lift RusNet's npm-ci staleness logic); A2 gate `node --test` in `test-gate-patterns.json`; A3 this document.
- **Auto.GamePlay:** G1 `kind: "electron"` + `electronDebugPort` (9340); G2 `tourgroup sync` classifies `*.Electron.exe`.

| # | Repo | Shape | Views (XAML lines) | Size | Notes |
|---|---|---|---|---|---|
| 0 | Components K1-K6, Agency A1-A3, Auto.GamePlay G1-G2 | - | - | M | prerequisites |
| 1 | Unstuck | A, tray | 1 (27) | S | tray + global shortcut |
| 2 | Android.Emulator.Suite | A | 1 (183) | S | shape-A pilot |
| 3 | PlayPublish | A | 1 (26) | S | |
| 4 | ProcessLogger | B | 1 (WebView2) | S | shape-B pilot |
| 5 | MindAttic.Log | B | 1 (WebView2) | S | |
| 6 | KdpPublish | B | 1 (WebView2) | S | glyph stops get ids |
| 7 | MindAttic.Scheduler | A | 4 (277) | M | |
| 8 | MediaButler | C (BlazorWebView) | 1 + 4 razor | M | |
| 9 | JobHunt | B | 1 (WebView2) | S | tour `record:false` stays |
| 10 | MindAttic.Media.Viewer | A | 5 (363) | M | needs K7 |
| 11 | Mods.MechWarrior5.SaveEditor | A | 18 (2570) | L | two shells |
| 12 | MindAttic.Vault | A | 6 (532+) | M | security, shim |
| 13 | Automata | B | 1 (~25 JS files) | M | needs K9 |
| 14 | MindAttic.MeshViewer | A, 3D | 1 (103) | M | needs K8 |
| 15 | MindAttic.Tickets | A | 5 (MainWindow 1554, ~9 tabs) | L | Orchestrator callers |
| 16 | MindAttic.Browser | B | 4 (141) | M/L | needs K9; CDP callers |
| 17 | SpaceGod.Studio | A, 3D | 1 (303) | M | needs K8 |
| 18 | Convergence.Studio | A | 7 (964) | L | K3, K10 |
| 19 | Prose (Launcher, Writer) | A + D | 1 (48) + 1 (32) | S each | |
| done | RusNet, Orchestrator SideBar | Electron | - | - | RusNet moves to A1 plan kind |

Shapes: A native XAML; B WPF frame around WebView2 serving local HTML/JS; C BlazorWebView; D WebView2 on a local
server. Excluded: MindAttic.Orchestrator.Legacy (archived), stray checkouts `.orch-main-check` and
`_orch_T3322_check` (cleanup), MindAttic.Media.Capture (no XAML).
