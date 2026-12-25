# Hetzner to local: what still connects to mindattic-01

The databases moved from mindattic-01 to `localhost` on SNOWCRASH.
The target: only `Gadfly*` and KnowYourMech connect to the server, and nothing syncs databases between the two.
This is the sweep of 2026-12-24 (MAT-T681).

**The target is not met yet.** Every app database entry outside Gadfly is local, but the jobs in "Still to remove" reach the
server. Clear them before the moved databases are set offline there (MAT-T673).

## Still to remove

| What | Where | State on 2026-12-24 | Fix |
|---|---|---|---|
| Mesh backup pull | Scheduler jobs `Orchestrator.Mesh.LogPull` (every 15 min) and `Orchestrator.Mesh.Backup` (nightly); `MindAttic.Orchestrator\tools\mesh-backup-pull.ps1` | Enabled. Both LogPull runs that had finished in the runs listing read (21:15, 21:47) failed. Nine `ssh root@mindattic-01 config 15 14` processes were open, the oldest from 2026-12-23 23:37 | Stop the pull and end its leftover ssh processes |
| Mesh restore test | Scheduler job `Orchestrator.Mesh.RestoreTest` (nightly); `tools\mesh-restore-test.ps1` | Enabled; by its script it pulls logs and compares row counts with the server | Test the local backups instead |
| Stale server name | `%APPDATA%\MindAttic\Mesh\database.json`: `Server` is `mindattic-01`, while `SqlServer` is `localhost` and `ServerAddress` is `127.0.0.1` | The backup scripts choose the source by `Server`, so they still treat the server as the host | Name this machine in `Server` |
| Nightly server backup | Scheduler job `Sql.BackupServerNightly`; `MindAttic.Scheduler\scripts\Backup-ServerSql.ps1` | Enabled; copies every online database, moved ones included. The last run had one failure: `Prose` | Limit it to `Gadfly*` and `KnowYourMech` |
| Admin login | Vault `Databases` entry `mindattic-01-admin` (`master` on the server) | Present; what uses it was not traced | Keep only if Gadfly or KnowYourMech administration needs it |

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

## Other uses of the server that are not databases

- OneThousandMiles.Game: `tools/deploy-server.ps1` and `tools/deploy-short-link.ps1` deploy to the server over SSH, and
  `tools/hosting/hosting.json` names its game server there. MAT-T673 must leave it running or move it.
- MindAttic.Orchestrator: `scripts/deploy-rendezvous.ps1` and `tools/publish-rendezvous.ps1` name the server. Whether the
  rendezvous service is in use was not checked.

## Clean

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

Not checked: OMNI (offline), jobs on mindattic-01 itself, the LocalDB instance, files git does not track, encrypted
Vault values, and the server names inside MindAttic.Orchestrator's C# code (matches listed, not read one by one).
