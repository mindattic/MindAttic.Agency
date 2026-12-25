# Hetzner to local: what still connects to mindattic-01

The databases moved from mindattic-01 to `localhost` on SNOWCRASH.
The target: only `Gadfly*` and KnowYourMech connect to the server, and nothing syncs databases between the two.
This is the sweep of 2026-12-24 (MAT-T681), extended the same day (MAT-T852).

**The target is not met yet.** Every app database entry outside Gadfly is local, but the jobs in "Still to remove" reach the
server. Clear them before the moved databases are set offline there (MAT-T673).

## Still to remove

| What | Where | State on 2026-12-24 | Fix |
|---|---|---|---|
| Mesh backup pull | Scheduler jobs `Orchestrator.Mesh.LogPull` (every 15 min) and `Orchestrator.Mesh.Backup` (nightly); `MindAttic.Orchestrator\tools\mesh-backup-pull.ps1` | Enabled. Both LogPull runs that had finished in the runs listing read (21:15, 21:47) failed. Nine `ssh root@mindattic-01 config 15 14` processes were open, the oldest from 2026-12-23 23:37 | Stop the pull and end its leftover ssh processes |
| Mesh restore test | Scheduler job `Orchestrator.Mesh.RestoreTest` (nightly); `tools\mesh-restore-test.ps1` | Enabled; by its script it pulls logs and compares row counts with the server | Test the local backups instead |
| Server log backups | On mindattic-01: `mesh-backup-log.timer`, `/usr/local/sbin/mesh-backup-log` | Enabled; backs up the logs of the server's `MindAttic.Tickets` and `MindAttic.Mesh` every 15 minutes, keeps 14 days; the newest was minutes old | Disable the timer once the pull is stopped |
| Peer database registry | `dbo.mesh_databases` in the local `MindAttic.Mesh` | All 20 rows are kind `remote` with host `mindattic-01`, moved databases included; by the code (`MeshDbShare`) peers can be handed those credentials (not tried) | Repoint or delete the rows other than `Gadfly*` |
| Stale server name | `%APPDATA%\MindAttic\Mesh\database.json`: `Server` is `mindattic-01`, while `SqlServer` is `localhost` and `ServerAddress` is `127.0.0.1` | The backup scripts choose the source by `Server`, so they still treat the server as the host | Name this machine in `Server` |

`Orchestrator.Mesh.BackupLog` and `Orchestrator.Mesh.BackupFull` do not contact the server, but the same `Server` value
should make them exit without backing up (read from the scripts, not tried). Fixing it should start the local log backups.

## Off, but present

| What | State |
|---|---|
| Scheduler job `Database.SyncToRemote` (`mindattic-scheduler dbsync`) | Disabled in Task Scheduler and in `jobs.json`; Task Scheduler shows no run. M.SCHD-T127 and M.SCHD-T315 are open to enable it, which contradicts "nothing syncs": the owner decides |
| `%APPDATA%\MindAttic\MindAttic.Helm.premature-2026-12-13\database.json` | Points at the server; the folder name marks it as set aside |

## Allowed: Gadfly and KnowYourMech

- Vault `Databases` entries `Gadfly`, `GadflyTourGrade` and `GadflyTourGradeB`.
  `GadflyDev` and `GadflyTour` are on localhost.
- KnowYourMech: `deploy/data.sh`, `deploy/deploy.sh`, `deploy/server-setup.sh`, and its site at
  its sslip.io address.
- Scheduler job `Sql.BackupServerNightly`: `-Include "Gadfly*,KnowYourMech"` (MAT-T850).
- Vault `Databases` entry `mindattic-01-admin` (`master` on the server, login `mindattic_provisioner`, not sysadmin):
  **kept** (MAT-T850). KnowYourMech has no Vault entry of its own, and `mindattic-scheduler db list` / `db sql` and
  `orchestrator db admin` reach the server through this one. Remove it when the server goes.

## Other uses of the server that are not databases

- OneThousandMiles.Game: `tools/deploy-server.ps1` and `tools/deploy-short-link.ps1` deploy to the server over SSH, and
  `tools/hosting/hosting.json` names its game server there. MAT-T673 must leave it running or move it.
- MindAttic.Orchestrator: `scripts/deploy-rendezvous.ps1` and `tools/publish-rendezvous.ps1` name the server. The service runs there
  with no node registered (below).

## On mindattic-01 itself

- No user crontabs and no `at` jobs; `/etc/cron.*` holds only Ubuntu's own jobs.
- Own timers: `mesh-backup-log` (above) and `mesh-clock-check`, which checks the server's clock and connects nowhere.
- Own services, all running: `gadfly-server`, `gadfly-worker`, `knowyourmech`, `onethousandmiles`, `scrapfighter`
  (Scrap Fighter's room server) and `mindattic-rendezvous` (port 7446; its presence file was empty, so no node was
  registered). MAT-T673 must leave the game servers running or move them, and decide on the rendezvous.
- Every established SQL Server connection was from the server itself.
- `/root/.ssh/authorized_keys` holds two forced-command keys from this machine, `mesh-backup-snowcrash` and
  `mindattic-db-backup@snowcrash`; remove them with the jobs that use them.

## Clean

- **LocalDB** (`MSSQLLocalDB`): no linked server, endpoint, credential, replication or CDC.
- **Orchestrator C#**: the only server name or address in a value is `RemoteSqlAdmin.DefaultServer` and `DefaultHost`,
  defaults of the manual `orchestrator db` commands. The other matches are comments, help text and tests.

- **Vault `Databases`** (`%APPDATA%\MindAttic\Databases\providers.json`): every entry not named above is on `localhost`.
- **Tickets and Orchestrator** `database.json`, and the Mesh `SqlServer` connection string: `localhost`.
- **Environment**: `ConnectionStrings__Prose` (user) is `localhost`; no user or machine variable names the server.
- **Local SQL Server**: no linked server, replication, mirroring, availability group, log shipping, CDC, stored
  credential or endpoint. The only Agent job is SQL Server's own `syspolicy_purge_history`, and the Agent is stopped.
- **Live connections**: no process had port 1433 open to another machine.
- **Repo code**: in Formicarium, IdeaCms, IdiotProof, OpenCredentials, Prose, ThinkTank, Tutor and MindAttic.Scheduler's
  `SchedulerDb.cs`, the non-comment matches are help text, error messages or tests. They say "server mindattic-01" where
  the entry is now local, which is misleading but not a connection. TaxRateCollector's matches are comments.

## How it was checked, and what was not

Tracked files of every repo folder directly under `D:\Projects\MindAttic` were searched for the server's name, both
IPv4 addresses and its SSH key names. `%APPDATA%\MindAttic`, `%LOCALAPPDATA%\MindAttic` and `R:\Apps` were searched by
config file type, and Task Scheduler, environment variables and the local SQL Server were read directly.

MAT-T852 read mindattic-01 over SSH, queried LocalDB and the local `MindAttic.Mesh`, and searched
MindAttic.Orchestrator's C#.

Not checked: OMNI (offline, ping timed out), files git does not track (the scan did not finish), encrypted Vault values,
and SQL Server Agent jobs or linked servers on mindattic-01.

## App checks after the move (MAT-T848)

Run on SNOWCRASH on 2026-12-25. All passed.

| App | How it was checked | Result |
|---|---|---|
| KnowYourMech (Hetzner) | `GET https://knowyourmech.2-31-204-8.sslip.io/` | 200, the quiz page |
| Gadfly (Hetzner) | `GET https://2-31-204-8.sslip.io/` | 200, the sign-in page |
| Their services | `systemctl is-active` over SSH: `gadfly-server`, `gadfly-worker`, `knowyourmech` | All active |
| IdiotProof Hub | The deployed Hub, started on port 5911 with the Monitor off; `audit list`, `diary list` and `strategy list` through the deployed CLI | Health names `localhost / IdiotProof`; all three returned rows |
| Prose Hub | The running Hub on port 5900: `/api/health`, `/api/universes`, `/repo`, `/texts` (the Vault `Prose` entry is `localhost`) | 200, with universes, record counts and game texts |
| ClaudeActivity | The prompt-log hook's own Vault entry and login (`app_claudeactivity`) | Server `SnowCrash`; the newest `UserInputLog` row was about a minute old |
