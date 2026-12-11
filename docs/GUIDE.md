# Game Server Manager: a technical guide

This guide explains how the project works, from the big picture down to individual functions.
After reading it you should be able to explain any part of it and say *why* it was built that way.
Part 2 is a review: what is strong, what was weak, and what was changed on the `review-fixes` branch.

It describes the code as it is on GitHub (`master`, commit `9bfae22`) plus the changes of the
`review-fixes` branch. Those changes are marked **[review-fixes]**.

---

# Part 1: How it works

## 1. What the project is, in one paragraph

Game Server Manager is a **PowerShell 7 module** that installs and runs game servers (Minecraft Java,
Unturned, Factorio, and any game you add yourself) as **Docker containers** on one or more computers.
You run the module on one computer (the **control node**). It reaches the other computers (**hosts**)
through **PowerShell Remoting** (SSH or WinRM) and runs `docker` there. Around that it adds
**monitoring with automatic restarts**, a **Steam query health check**, **autosaves**, **backups,
restore and off-host backup copies**, **updates with automatic rollback**, **moving a server to another
host**, **CPU/memory charts**, **warnings from the game's own output**, **Discord notifications**,
**structured logs with an audit trail**, **daily HTML reports** and a **web interface** (Pode) with login
that also works on a phone. Hosts only need Docker and PowerShell Remoting; the module is never
installed on them.

```
                       CONTROL NODE (pwsh 7.4+)
 ┌──────────────────────────────────────────────────────────────────┐
 │  Browser ─HTTP(S)─> web/Start-GsmWeb.ps1 (Pode, port 8765)       │
 │                         │  each route calls cmdlets              │
 │  PowerShell prompt ─────┤  timer: Invoke-GsmScheduledTask        │
 │                         v                                        │
 │              GameServerManager module                            │
 │   Public cmdlets ─> Private logic ─> Invoke-GsmOnHost            │
 │        │                               │ (parallel, per host)    │
 │        v                               │                         │
 │   config folder (~/.config/gameservermanager)        Discord <───┤ webhook
 │   settings.json, hosts.csv, servers/*.json, profiles/, logs/     │
 └────────────────────────────────────────┼─────────────────────────┘
                 in-process (Local)       │      SSH / WinRM
           ┌──────────────────────────────┴──────────────┐
           v                                             v
   HOST "local"                                  HOST "pc-jan"
   gsm-survival + volume gsm-survival-data       gsm-vrienden + gsm-vrienden-data
   volume gsm-backups (*.tar.gz)                 volume gsm-backups (copies)
   images gsm-image/<server>:current|previous    ...
```

## 2. Vocabulary

| Term | Meaning |
|---|---|
| **Control node** | The computer where you import the module (and run the web interface). It holds all config and logs. |
| **Host** | A computer that runs Docker. One row in `hosts.csv`. The default host is `local`. |
| **Transport** | How a host is reached: `Local` (in-process), `SSH` or `WinRM`. |
| **Game profile** | A `.psd1` data file that describes one game: image, ports, environment, ready line, console, commands, buttons, backup paths. All game knowledge lives here, not in code. |
| **Server** | One game server, e.g. `survival`. Stored as `servers/survival.json` (the **server record**). |
| **Container / volume** | Server `X` gets container `gsm-X` and data volume `gsm-X-data`. |
| **Desired state** | What the user *wants*: `Running` or `Stopped`. Kept in the record. |
| **Status** | Desired state + what Docker reports: Running, Stopped, Crashed, Recovered, Missing, Unknown (and in the monitor: Healthy, NotReady, Unresponsive). |
| **Ready pattern** | Regex for the log line a game prints when players can join (Minecraft: `Done (12.3s)! For help`). |
| **Host script** | A script block that runs *on the host* and calls `docker`. All are in `Private/HostScripts.ps1`. |
| **Helper image** | `alpine:3.20`: a throwaway container that mounts a volume to read/write files in it (backups, config lines). |
| **A2S query** | The Steam server query (`A2S_INFO`) the in-game server list uses; answers name and player count. |
| **GSLT** | Steam Game Server Login Token. Unturned needs one to be reachable over the internet (Server Code). |
| **Audit trail** | Every action is logged with *who* did it (OS user, web user, or `scheduler`). |

## 3. Repository layout and how the module loads

```
GameServerManager/
  GameServerManager.psd1   manifest: version, pwsh 7.4 minimum, exported functions
  GameServerManager.psm1   loader: StrictMode, then dot-sources Private/*.ps1 and Public/*.ps1
  Public/                  cmdlets (Servers, Backups, Update, Move, Memory, Monitor, Console, Actions,
                           Whitelist, Notifications, Hosts, Profiles, GameProfiles, Logging, Report,
                           Scheduler, WebUsers, Config)
  Private/                 internal logic (most of it pure, so it is easy to test)
  Private/HostScripts.ps1  the script blocks that run ON the hosts
  Profiles/                built-in games: minecraft-java, unturned, factorio
web/
  Start-GsmWeb.ps1         Pode server: login, routes, scheduler timer
  GsmWeb.psm1              HTML helpers (page layout, start page, buttons, badges, charts, forms)
docs/                      user guides shown in the web interface (internet access, GSLT, phone setup)
tests/                     Pester unit tests (Docker and remoting are mocked)
tests/Integration/         tests against real Docker, incl. a fake second host over SSH (Dockerfile)
Invoke-Tests.ps1           test runner (-Integration, -CodeCoverage)
```

`GameServerManager.psm1` turns on `Set-StrictMode -Version Latest` (typos and missing properties become
errors), creates `$script:GsmContext = @{ AuditUser = $null }` and dot-sources every file. Only the
functions in `FunctionsToExport` are visible.

**Public vs Private.** Public functions are real cmdlets: `[CmdletBinding()]`, pipeline input,
`SupportsShouldProcess` (`-WhatIf`/`-Confirm`), `ConfirmImpact = 'High'` on destructive ones
(`Remove-GameServer`, `Restore-GameServer`, `Update-GameServer`, `Move-GameServer`). Private functions
hold the logic, and a lot of it is **pure** (no Docker, no disk): `Get-GsmMonitorDecision`,
`Resolve-GsmPortMapping`, `Test-GsmResourceRequirement`, `ConvertFrom-GsmA2SInfo`,
`Find-GsmOutputAlert`, `Select-GsmBackupToPrune` ... Pure functions are what the unit tests hammer.

**Profile values are read through `Get-GsmOptional`.** Under StrictMode, `$profile.Whitelist` throws when
the key is missing. `Get-GsmOptional $obj 'Key'` returns `$null` instead, so optional profile keys stay
optional.

## 4. Configuration (`Private/Config.ps1`, `Public/Config.ps1`)

The config is **outside the repository**: `$env:GSM_HOME` if set (tests use a temp folder), else
`%APPDATA%\GameServerManager` on Windows, else `~/.config/gameservermanager`.
`Get-GsmPath -Name <X>` is the one place that knows the file names; on first use it calls
`Initialize-GsmConfig`, which creates defaults and a `hosts.csv` with the `local` host (never overwriting).

| File | Contents |
|---|---|
| `settings.json` | Log level/retention, timeouts, restart limits, Query thresholds, web address/port/HTTPS, backup volume + helper image, SSH options, Discord webhook + events, UpdateCheck, OutputAlerts |
| `hosts.csv` | `Name, Address, Transport, User, Port, KeyFile` |
| `servers/<name>.json` | One record per server: the source of truth |
| `profiles/<id>.psd1` | Your own games (and overrides of built-ins by `Id`) |
| `logs/<host>/gsm-YYYY-MM-DD.jsonl` | Structured log + audit trail (`_control` for entries without a host) |
| `logs/<host>/status-*.jsonl`, `stats-*.jsonl` | One status sample and one CPU/RAM sample per server per monitor round |
| `reports/<host>/report-YYYY-MM-DD.html` | Daily reports |
| `users.json` | Web users (salted PBKDF2-SHA256 hashes) |
| `web-secret.txt` | Random key that signs the session cookies |
| `locks/` | **[review-fixes]** lock files (section 9) |

`Get-GsmSetting` reads `settings.json` and **merges in defaults** for missing keys (recursively), so an
older settings file keeps working when a new setting is added.

## 5. The remoting layer (`Private/Remoting.ps1`)

Every Docker action goes through **`Invoke-GsmOnHost`**:

1. Per host it builds the `Invoke-Command` parameters (`Get-GsmRemotingParameter`): `Local` → run
   in-process; `SSH` → `HostName, UserName, Port, KeyFilePath, Options`; `WinRM` → `ComputerName`.
2. `-ArgumentMap` gives each host its own arguments ("stop A and B on host 1, C on host 2" is one call).
3. All hosts run at the same time with **`ForEach-Object -Parallel`**.
4. In each runspace the script block is **rebuilt from its text** (script blocks are bound to the
   runspace that made them).
5. **It never throws for one bad host**: each host returns `{ Host, Success, Output, Error }`. One host
   offline does not stop the rest, which is why `Get-GameServer` can show `Unknown` for one host only.

`Invoke-GsmOnSingleHost` is the "exactly one host" wrapper: returns the output or throws.

**Host scripts must be self-contained and Windows PowerShell 5.1-compatible**: on a remote host the
module is not installed, and a Windows host over WinRM may only have 5.1. A unit test
(`Compatibility.Tests.ps1`) parses every host script and fails on module function calls, 7.x-only syntax,
and double quotes inside single-quoted `sh -c` strings (5.1 mangles them when passing arguments).

## 6. The host scripts (`Private/HostScripts.ps1`)

All in one hashtable, `$script:HostScript`. The main groups:

| Group | Scripts | What they do on the host |
|---|---|---|
| Host | `DockerVersion`, `Resources`, `UsedPorts`, `Addresses` | Docker check; free RAM/CPU/disk; ports in use (`/proc/net/*` or `Get-NetTCPConnection`, plus `docker ps` ports); LAN IPs for the join info |
| Container | `CreateContainer`, `StartContainer`, `StopContainer`, `RemoveContainer`, `ContainerState`, `ContainerImage`, `ContainerEnv` **[review-fixes]** | `docker pull/create/start/stop/rm`; state of all `gsm.managed` containers; image id; one env var |
| Health | `Health`, `MonitorState`, `SteamQuery`, `ContainerStats`, `OutputSince`, `LogMatch` | ready line since the last start; batch state for all servers of a host; A2S query over UDP from the host itself; `docker stats`; new console lines since a timestamp; regex in the log (Server Code, GSLT error) |
| Console | `ExecCommand` | `docker exec <container> rcon-cli ...` (or the profile's method) and read the answer |
| Config files | `SetConfigLine`, `RemoveConfigLine`, whitelist/catalog readers | edit `Key value` lines inside the data volume through the helper image |
| Backups | `BackupCreate/List/Delete/Restore`, `BackupInfo`, `BackupReadChunk`, `BackupWriteChunk`, `BackupCommit` | `tar` in the helper container; chunked copy between hosts with SHA-256 check |
| Images / update | `TagImage`, `PullImage`, `ImageDigests`, `SteamLatestBuild`, `SteamPrepareUpdate` | keep `gsm-image/<server>:previous`; pull; compare digests; ask SteamCMD for the newest build |
| Own games | `ProfileTest` **[review-fixes]** | throwaway test container, see section 8 |

**Labels** (`gsm.managed=true`, `gsm.server`, `gsm.game`) mark this tool's containers; nothing else is touched.

**`--restart no` on purpose**: Docker's own restart policy would hide crashes. The monitor wants to *see*
a crash, count it, limit restarts and log them.

## 7. Game profiles (`Profiles/*.psd1`, `Public/Profiles.ps1`)

A profile is a PowerShell data file (`Import-PowerShellDataFile` only accepts data, never code). The
important keys, with Minecraft as the example:

```powershell
Id = 'minecraft-java'; DisplayName = 'Minecraft (Java Edition)'; Description = '...'; JoinHint = '...'
Image = 'itzg/minecraft-server:latest'; DataPath = '/data'
Ports = @( @{ Name='game'; ContainerPort=25565; Protocol='tcp'; DefaultHostPort=25565 } )
Environment = @{ EULA='TRUE'; TYPE='VANILLA'; JVM_XX_OPTS='-XX:+UseG1GC ...' }
JavaHeap = @{ MaxEnv='MAX_MEMORY'; InitEnv='INIT_MEMORY' }     # heap starts small, grows to MemoryGB
MinResources = @{ MemoryGB=2; CpuCores=1; DiskGB=5 }; RecommendedMemoryGB = 4
BackupPaths = @('world', 'world_nether', 'world_the_end', 'server.properties', ...)
ReadyPattern = 'Done \(\d+[.,]\d+s\)! For help'
Console = @{ Method='Exec'; Command=@('rcon-cli') }; Commands = @{ Save='save-all flush'; ... }
Whitelist = @{ ... }; Actions = @( ...buttons... ); Catalogs = @{ ...item lists... }
OutputAlerts = @( @{ Id='lag'; Level='WARNING'; Pattern="Can't keep up!"; ... } )
```

Other keys: `PasswordFile` / `PasswordEnv` (where a join password goes), `LoginTokenFile` (GSLT),
`CheatsFile`, `ServerCodePattern`, `LoginTokenErrorPattern`, `Query = @{ Protocol='A2S'; Port='query' }`,
`Steam = @{ AppId; SteamCmd }` (update check of the game files), `StopCommand` (Unturned: `shutdown`),
`StartupTimeoutSeconds`, `Entrypoint`/`Command`, `InternetGuide` (a `docs/*.md` shown in the web UI).

**`Get-GameProfile`** loads the built-in `Profiles/` folder and then the user's `profiles/` folder, so a
user profile with the same `Id` overrides a built-in one. Every file is checked by
**`Test-GsmGameProfile`** (required keys, tcp/udp, port numbers, `FollowsPort`, plain `BackupPaths`
without `..`, valid regexes, `Query.Port` is a known port name, `InternetGuide` is a plain file name ...).
An invalid profile is skipped with a WARNING; it does not break the others.
**[review-fixes]** It now marks each profile `BuiltIn` or not, caches the parsed files until one changes,
and the validation also checks Id, display name, Docker image name, `DataPath`, environment names and
unique port names.

## 8. Adding your own game **[review-fixes]** (`Public/GameProfiles.ps1`, `Private/ProfileAuthoring.ps1`)

There is a command and a web page (**Games** in the menu) for it:

1. **`New-GameProfile`** takes simple input: `-Port 'game 2456/udp','query 2457/udp'`,
   `-Environment 'NAME=value'`, `-ReadyText 'Game server connected'` (or `-ReadyPattern` for a regex),
   minimum resources, `-Description`, `-JoinHint`, `-BackupPath`.
   - `ConvertFrom-GsmPortSpec` / `ConvertFrom-GsmEnvironmentSpec` (pure) turn that text into profile data.
   - `-ReadyText` goes through `[regex]::Escape`: brackets and dots in a log line match literally.
   - The result goes through the same `Test-GsmGameProfile` as every profile.
   - **`ConvertTo-GsmPsd1`** writes the file. Every string is single-quoted with quotes doubled, so user
     text like `$(Remove-Item x)` stays text. `Import-PowerShellDataFile` would refuse code anyway: two layers.
   - It refuses built-in Ids, and an existing own game unless `-Force`.
2. **`Remove-GameProfile`** removes only your own games, and only when no server uses them.
3. **`Test-GameProfile`** checks the hardest field, the ready line. The `ProfileTest` host script runs the
   image as `gsm-test-<id>` **without published ports** (it cannot clash with real servers), with the same
   environment a real server would get (`New-GsmContainerSpec`), reads the log every 3 s and stops at
   **Ready**, **Exited** (with exit code) or **Timeout**. It **always** removes the container and its
   anonymous volume in a `finally`, and returns the last 30 log lines: if the ready line was wrong, the
   right one is usually there.

A form-made game gets install, start/stop, crash detection and restart, backups, update, move, charts and
reports. It does not get console commands, autosave, buttons or passwords: those differ per game and need
a hand-written profile like `unturned.psd1`.

## 9. Creating a server: `New-GameServer` (`Public/Servers.ps1`)

```powershell
New-GameServer -Name survival -Game minecraft-java -HostName local -MemoryGB 4
```

1. **Validate the name**: `^[a-z0-9][a-z0-9-]{1,30}$` (it becomes a container, volume and file name).
2. **[review-fixes] Take the `new-server` lock** (section 10). Everything up to the saved record happens
   inside it, so two installs at once (web + prompt) can never get the same name or port.
3. **Validate options**: `-Password` (a `SecureString`) is unwrapped and checked (no spaces or quotes, it is
   written into config files) and refused for games without password support (Minecraft: the error points
   to the whitelist). `-LoginToken` (GSLT) is checked the same way.
4. **Memory**: `MemoryGB` defaults to `RecommendedMemoryGB`. It is **how far a Java heap may grow**, not a
   reservation, so the host only needs the game's *minimum* free now (see section 13).
5. **Resource check**: the `Resources` host script; `Test-GsmResourceRequirement` returns readable
   problems such as *"Onvoldoende RAM: 2 GB vrij, 4 GB nodig"*. Nothing is created on failure.
6. **Ports**: used = bound on the host + reserved by this tool's other servers there (also stopped ones).
   `Resolve-GsmPortMapping` (pure): a requested port must be free; otherwise profile default, then the next
   one up within `PortSearchRange`. `FollowsPort` ports (Unturned's query = game + 1) move along.
7. **`ShouldProcess`**: `-WhatIf` stops here and shows the ports it would use.
8. **Create** (in a `try`): `New-GsmContainerSpec` builds the spec (env with `{ServerName}` filled in,
   heap sizes, labels, `KeepAs = gsm-image/<name>:current`), `CreateContainer` pulls and creates.
   An existing volume with the same name is **reused, never deleted** (a server recreated with the same
   name keeps its world). Then the password, GSLT and cheats lines are written into the volume
   (`SetConfigLine`) **before the first start**, and the record is saved.
9. **Rollback**: if anything in step 8 fails: remove the container (and the volume only if it was new),
   delete the record, log an ERROR, throw.
10. **Start** (unless `-NoStart`) and return `Get-GameServer -Name survival`.

**The server record** (`Private/ServerStore.ps1`): Name, Game, Host, Container, ContainerId, Volume, Ports,
MemoryGB, Image, AutosaveMinutes, Backup (IntervalMinutes, Retention, CopyToHost), DesiredState,
RestartAttempts, RecoveryFailed, LastStartedBy, LastSaveAt, LastBackup, LastMonitorStatus, ReadyForStart,
QueryFailures, LastQuery, LoginTokenSet, Cheats, LastUpdate, UpdateCheck, OutputReadUntil, OutputAlerts,
CreatedAt/By. Saves are **atomic** (write `.tmp`, then move). `$script:ServerRecordDefaults` fills in
fields older files do not have yet.

**[review-fixes] No password in the record.** Before, `Password` was stored in plain text in
`servers/<name>.json`. Now only `PasswordSet = $true` is stored; an old file's `Password` is dropped the next
time it is saved. The password itself lives where the game reads it: `Commands.dat` in the volume (Unturned)
or the container environment (`PasswordEnv` games, read back with `ContainerEnv` when a container is
recreated by Update/Move/Memory). The GSLT was already handled this way (`LoginTokenSet`).

## 10. Several actions at the same time: locks **[review-fixes]** (`Private/Lock.ps1`, `Private/ServerStore.ps1`)

The web interface runs several request threads **and** a scheduler timer, and you may also have a
PowerShell window open. They all read and write the same `servers/<name>.json`. Without care that gives a
**lost update**:

> The monitor reads `survival.json` (DesiredState = Running) and asks the hosts for their state, which
> takes seconds. Meanwhile you click Stop: the file now says Stopped. Then the monitor saves *its* old copy:
> Running again. Next round: "should run, is not running" = Crashed, so the monitor **restarts the server
> you just stopped**. The same race could bring back a server you had just removed.

The fix has three parts:

1. **A lock per server.** `Enter-GsmLock -Name server-survival` opens `locks/server-survival.lock` with
   `FileShare.None`: the OS lets one handle hold it at a time, across threads **and** processes. Others
   wait (50 ms polls) up to a timeout. The OS releases it when the handle closes, also when the process
   crashes, so a stale lock is impossible. Callers release it in `finally`.
2. **Change fields, not whole records.** `Update-GsmServerRecord -Name survival -Property @{ LastSaveAt = ... }`
   takes the lock, **re-reads the file**, changes only those fields and saves. If the file is gone (server
   removed) it does **not** recreate it. Start, backup, save, cheats, token, memory and update results all
   use it; `Set-GsmServerRecord` replaces a whole record under the lock (Move). The monitor takes the lock
   itself and decides on a fresh copy.
3. **Record the intent first.** A user Stop sets `DesiredState = 'Stopped'` and `DesiredStateChangedAt`
   *before* it touches Docker, so the monitor never takes a server that is shutting down for a crash. The
   monitor skips a server whose desired state changed after its round started (its snapshot is out of date),
   and checks once more just before an automatic restart. A stop that is part of a monitor restart
   (`-StartedBy monitor`) keeps the desired state `Running`.

Locks are **not re-entrant**: code that holds `server-x` must not call something that takes `server-x`
again. That is why `Save-GsmServerRecord` takes no lock itself.

## 11. Status, start, stop, remove (`Public/Servers.ps1`, `Private/ServerActions.ps1`)

**`Get-GameServer`** runs one `ContainerState` call per host, in parallel, and per record calls
`Get-GsmServerStatus` (pure): host unreachable → Unknown; no container → Missing; running → Running (or
Recovered when the monitor started it); not running but should → Crashed; else Stopped. It also shows
players (from the last query), MaxMemoryGB (Java games), UpdateAvailable, backup copy host and exit code.

**`Start-` / `Stop-GameServer`** collect names from the pipeline and call `Invoke-GsmServerAction` once:
servers are grouped per host and all hosts run in parallel. Before a stop:
- **wait until the server is ready** (`Wait-GsmServerReady`, `StopWaitForReadySeconds`): a server that is
  still starting ignores the stop signal and would be killed (exit 137) mid-start;
- **ask it to save and quit** (`Invoke-GsmStopCommand`, Unturned `shutdown`), then `docker stop -t`.
**[review-fixes]** both waits now cover all servers at once (the total wait is the slowest server, not the sum).

A manual start clears the crash history (`RestartAttempts`, `RecoveryFailed`).

**`Remove-GameServer`** (`ConfirmImpact High`): container, world volume (unless `-KeepData`), the
server's image tags, and with `-RemoveBackups` its backups (also the copies on the copy host).

**`Test-GameServerHealth`**: running + ready line + (games with a query) the game answers A2S.

## 12. Monitoring and automatic recovery (`Public/Monitor.ps1`, `Private/Monitor.ps1`)

`Invoke-GameServerMonitor` is one round over all servers. It talks to every host only a few times, always
**one call per host, all hosts in parallel**:

1. `MonitorState`: per container running/ready/exit code/start time. The ready check is cached per start
   (`ReadyForStart`): once a run was seen ready, the log is not searched again.
2. `SteamQuery` (games with `Query`): A2S_INFO from the host to its own port.
3. `ContainerStats`: CPU% and memory for the charts (`Write-GsmStatsSample`).
4. `OutputSince` (profiles with `OutputAlerts`): console lines since `OutputReadUntil`;
   `Find-GsmOutputAlert` groups matches (Minecraft *"Can't keep up!"*), `Select-GsmOutputAlertToLog` logs
   each kind at most once per `RepeatMinutes` and counts the suppressed ones.

Then per server **`Get-GsmMonitorDecision`** (pure) decides:

| Situation | Status | Action |
|---|---|---|
| host unreachable | Unknown | none |
| no container | Missing | none (ERROR, once) |
| desired Stopped | Stopped | none |
| should run, not running, restarts left in the window | Crashed | **Restart** |
| ... no restarts left (`Restart.MaxAttempts` in `WindowMinutes`) | Crashed | **GiveUp** (ERROR) |
| running, no ready line within `StartupTimeoutSeconds` | NotReady | none (WARNING once) |
| ready but no A2S answer `WarnAfter` rounds in a row | Unresponsive | WARNING; after `RestartAfter` rounds: stop + start |
| ready | Healthy | none |

Status changes are logged once, not every round. After saving the records it restarts what needs it, warms
the item lists for the buttons of servers that just became ready, and runs `Test-GameServerUpdate` for them
(`UpdateCheck.OnStart`).

**[review-fixes]** Decisions are taken under the server's lock on a fresh copy (section 10). A game without
`OutputAlerts` (Factorio) used to make every monitor round fail with a StrictMode error as soon as
OutputAlerts was enabled (the default); fixed and covered by a test.

## 13. Memory: why nothing gets killed (`Private/ServerActions.ps1`, `Public/Memory.ps1`)

There is **no Docker memory limit** on any container. A container that hits a hard `--memory` limit is
killed by the kernel, which is worse than a busy server. Instead:

- **Java games** (`JavaHeap`): the heap starts small (`INIT_MEMORY` = half of the maximum, at most 1 GB) and
  grows to `MemoryGB` (`MAX_MEMORY`) when needed; G1 with periodic GC gives memory back when it is quiet.
  `MemoryGB` is a ceiling for growth, not a reservation, so creating a server only needs the game's minimum free.
- **Other games** take what they need themselves.
- **`Set-GameServerMemory survival -MaxGB 6 -Restart`** changes the ceiling. Java reads it only at start, so the
  container is recreated (same image, same world); it refuses more than the host's memory minus 1 GB.

## 14. Console, buttons, whitelist (`Console.ps1`, `Actions.ps1`, `Whitelist.ps1`)

- **`Send-GameServerCommand`** sends a console command (`docker exec ... rcon-cli`) and returns the answer;
  it is audited. **`Get-GameServerOutput`** shows the live console (the web page polls it).
- **Actions** (buttons such as *Item geven*, *Dag*, *Weer*) are templates in the profile.
  `ConvertTo-GsmActionCommand` checks every value against the field's pattern before filling in the
  template, so a player name can never inject a second command. `Get-GameServerCatalog` reads name lists
  from the running server (all Unturned items with their IDs), cached per server.
- **Whitelist** (Minecraft): reading works while stopped (from `server.properties` and `whitelist.json` in
  the volume), changing goes through the console. Names are checked first; one bad name sends nothing.
- **Cheats / GSLT** (Unturned): `Set-GameServerCheatMode`, `Set-GameServerLoginToken` edit config lines in the
  volume; `-Restart` applies them.
- **`Get-GameServerJoinInfo`**: LAN addresses and port, the Unturned **Server Code** (read from the log),
  whether a password is needed, and what is missing to join over the internet (invalid token detection
  via `LoginTokenErrorPattern`).

## 15. Backups (`Public/Backups.ps1`, `Private/Backup.ps1`)

- **`Backup-GameServer`**: if the server runs, `save-off` + confirmed save first (`Invoke-GsmConfirmedSave`
  waits for the game's "saved" line), then the helper container tars the profile's `BackupPaths` into the
  `gsm-backups` volume (`/backups/<server>/<server>-<time>-<label>.tar.gz`), then `save-on` in a `finally`.
  Old ones are pruned to `Retention` (`Select-GsmBackupToPrune`, pure).
- **`Restore-GameServer`**: makes a safety backup, stops, untars, starts again.
- **`Copy-GameServerBackup` / `Set-GameServerBackup -CopyToHost`**: a copy on another host, so a world survives
  when its computer breaks. `Copy-GsmBackupFile` streams it **in 8 MB chunks through the control node** and the
  destination checks the **SHA-256** before the file gets its real name (`BackupCommit`).

## 16. Updates with rollback (`Public/Update.ps1`, `Private/UpdateCheck.ps1`)

- **`Test-GameServerUpdate`**: compares the image digest in use with the digest Docker Hub has now for the tag
  (a HEAD request on the registry, nothing downloaded), and for Steam games the installed build
  (`appmanifest_<id>.acf`) with the newest public build (SteamCMD in the container). Said **once per new
  version** (`NotifiedKey`), in the log, on the page and on Discord.
- **`Update-GameServer`**:
  1. tag the image in use as `gsm-image/<server>:previous` **before** pulling (the pull moves the tag and Docker
     could delete the old image), then pull;
  2. stop and back up (label `pre-update`); a failed backup aborts the update;
  3. new image → recreate the container (`Reset-GsmServerContainer`); Steam games: move the old manifest aside so
     SteamCMD fetches the newest build;
  4. start and wait until ready (`Wait-GsmServerHealthy`);
  5. not ready → **roll back**: previous image + the world from the pre-update backup, and start again.
  A server that was stopped is started for the update and stopped again.

## 17. Moving a server (`Public/Move.ps1`)

`Move-GameServer survival -DestinationHost pc-jan`: checks the destination first (resources, no world of
that name, free ports: the same numbers when possible), stops and backs up, copies the backup (SHA-256),
creates the container there and restores the world into it, starts and waits until ready, and **only then**
removes the old container and world (backups stay). Any failure removes everything on the destination and
puts the server back (and running) on the old host.

## 18. Scheduler, logs, notifications, reports

- **`Invoke-GsmScheduledTask`** (one round): monitor, autosaves and scheduled backups for servers the monitor
  found Healthy (`Test-GsmTaskDue`), daily log rotation and yesterday's report per host. Errors are logged and
  never stop the round. The web interface runs it on a Pode timer every `HealthCheckIntervalSeconds`;
  `Start-GsmScheduler` runs it in a loop without the web interface.
- **`Write-GsmLog`** writes one JSON line: timestamp, level, host, server, action, result, message, **user**
  (the audit user: OS user, web user via `Set-GsmAuditUser`, or `scheduler`). `Get-GsmLog` filters by
  host/server/level/date.
- **Discord** (`Private/Notify.ps1`): `Write-GsmLog` hands every entry to `Invoke-GsmNotification`; enabled
  `Action/Result` events (Monitor/Restarting, Backup/Failed, Update/Available, Output/Warning ...) become a
  webhook embed. It never throws (5 s timeout) and a failed send is logged as `Notify/Failed`, which is not an
  event itself, so it cannot loop. `Set-GsmNotification`, `Send-GsmTestNotification`.
- **Reports**: `New-GsmReport` builds per host and day uptime (from the status samples), crashes, restarts and
  backup results (`Get-GsmReportData`, pure, from local logs only).

## 19. The web interface (`web/`)

`Start-GsmWeb.ps1` checks that a web user exists and the port is free, loads the session secret, and starts
Pode with 4 threads.

- **Login**: Pode form auth → `Test-GsmWebCredential` (PBKDF2-SHA256, 210 000 iterations, constant-time compare,
  every attempt logged). Sessions 2 h, extended on use. **CSRF** tokens on every form
  (`Get-GsmCsrfFieldHtml`). All output is HTML-encoded with `E`.
- **[review-fixes] Hardening**: `-Https` (self-signed certificate) or `-CertificatePath`, also as
  `Web.Https` in settings; a warning when it listens on the network over plain HTTP; session cookie
  `HttpOnly` (+ `Secure` with HTTPS); **10 login attempts per minute per IP** (`Add-PodeLimitRateRule`, then
  HTTP 429); unknown user names are hashed against a dummy salt so the response time does not reveal which
  names exist.
- **Pages**: Start (status at a glance, latest warnings), Servers (live-refreshing list), Nieuwe server
  (three steps, fields per game), server page (status, join info, console, buttons, whitelist, charts, backups
  and restore, update, memory, move, token, cheats, remove), **Games [review-fixes]**, Hosts, Meldingen
  (Discord), Logs, Rapporten, and help pages rendered from `docs/*.md` (internet access, GSLT, phone setup).
- Every route only calls cmdlets and turns the result or error into a flash message
  (`Invoke-GsmWebAction`), so the web interface has no logic of its own. A test checks that every command the
  web script uses is exported by the module.

## 20. Tests (`tests/`)

- **Unit tests** (Pester 5/6, ~770): Docker and remoting are mocked (`Mock Invoke-GsmOnHost`, fake hosts that
  answer per host script). Pure functions are tested directly with `InModuleScope`.
- **Rule tests**: `Coverage.Tests.ps1` fails when a function has no test that mentions it;
  `Compatibility.Tests.ps1` guards the 5.1 rules of the host scripts.
- **Integration tests** (`-Integration`): real Minecraft, Unturned and Factorio servers, the web interface
  over HTTP, updates with rollback, and a second host over SSH (a Docker-in-Docker container from
  `tests/Integration/RemoteHost`) for backup copies and moves.

## 21. Design decisions you should be able to defend

| Decision | Why |
|---|---|
| Docker instead of installing games | Same on Windows and Linux, one image per game, clean removal, isolation. |
| Remoting instead of an agent on each host | Nothing to install or update on hosts; SSH/WinRM are standard and authenticated. |
| JSON files instead of a database | Small scale, readable, no extra service; atomic writes and (now) locks make them safe. |
| Desired state + monitor instead of `--restart always` | Crashes are seen, counted, limited and logged; a stopped server stays stopped. |
| Profiles as data | A new game is a data file (or a form), not code; data files cannot run code. |
| No Docker memory limit | A hard limit kills the server; a Java heap ceiling slows down instead. |
| Backups through a helper container | Works the same on every host OS without tar on the host. |
| Update keeps the previous image | A bad update can be rolled back in seconds, with the world from just before. |
| Pure functions for decisions | The tricky logic (ports, restarts, alerts, pruning) is tested without Docker. |

## 22. The 60-second explanation

"It's a PowerShell module that runs game servers in Docker on several computers. You describe a game once
in a profile, then `New-GameServer` checks the host's resources and ports and creates the container. The
module reaches other computers over PowerShell Remoting, always all hosts in parallel. A scheduler round
every minute checks every server: crashed ones are restarted up to a limit, hanging ones are detected with
the Steam query, the game's own warnings are logged, and it makes autosaves and backups. Updates keep the
old image and roll back automatically. Everything is logged with who did it, important events go to
Discord, and there's a web interface with login, CSRF protection and HTTPS for all of it."

---

# Part 2: Review

## What's good

- **Clear architecture**: Public cmdlets → Private logic → one remoting function. Every host call is parallel
  and never fails for the other hosts.
- **Real cmdlets**: pipeline input, `-WhatIf`/`-Confirm`, readable Dutch error messages that say what to do.
- **Safety in depth**: input validation before anything is created, cleanup on failure, rollback on bad
  updates, SHA-256 on copied backups, backups before update/move/restore, `--restart no` so crashes are seen.
- **Data-driven games**: three very different games (Java, SteamCMD, Factorio) with no game-specific code
  paths in the core.
- **Testing culture**: ~770 unit tests, rule tests (coverage, 5.1 compatibility) and integration tests on
  real Docker including a second host over SSH.
- **User focus**: start page, step-by-step server creation, help pages, phone layout, join info that explains
  what is missing.

## What was weak, and what was done about it (branch `review-fixes`)

| Problem | Effect | Fix |
|---|---|---|
| Records were read, kept for seconds and written back whole, by several threads/processes | The monitor could restart a server you had just stopped, or bring back one you had just removed | Per-server file locks, field-level `Update-GsmServerRecord`, desired state recorded before stopping, monitor decides on a fresh copy |
| Two installs at once | Both could take the same name or port | `new-server` lock around check + create |
| Join password stored in plain text in `servers/<name>.json` | Anyone with read access to the config folder could read it | Only `PasswordSet`; old files are cleaned on the next save; the password is read back from the container when needed |
| Web interface over plain HTTP only, no login rate limit, cookie readable by scripts | Passwords and sessions readable on the network; unlimited password guessing; user names could be probed by timing | `-Https`, `HttpOnly`/`Secure` cookie, 10 attempts/min/IP, dummy hash for unknown users |
| Config-line edit removed every line *starting with* the key (`grep -v ^Password`) | Could delete an unrelated line such as `PasswordX ...`, and an empty-value line was never replaced | Matches only `Key` followed by a space or end of line |
| Stopping several servers waited for each one in turn | Stop-all took the sum of all start-up waits | One shared wait loop |
| Monitor crashed for profiles without `OutputAlerts` (Factorio) when output alerts were on | No monitoring, restarts or charts at all while a Factorio server existed | Optional key read with `Get-GsmOptional` + test |
| Server record name not validated in the store | A crafted name could become a path | `Get-/Save-/Remove-GsmServerRecord` refuse invalid names |
| No way to add a game without writing a profile by hand | Only three games | `New-/Remove-/Test-GameProfile` and the Games page |

## Still worth knowing (not changed)

- **Minecraft is not pinned to a version** (`itzg/minecraft-server:latest`, `VERSION` = image default
  `LATEST`). Every start, also an automatic restart by the monitor, may upgrade the world to a new Minecraft
  version without the pre-update backup that `Update-GameServer` makes, and worlds cannot be downgraded.
  Pinning `VERSION` per server (and letting `Update-GameServer` move the pin) would close that gap.
- **Discord messages are sent synchronously** from `Write-GsmLog` (5 s timeout). An unreachable webhook slows
  every logged event by up to 5 s.
- **The Discord webhook URL is a secret** and sits in `settings.json` in plain text (outside the repository,
  but readable for anyone with access to the config folder).
- **Scale**: JSON files and one control node are right for a home/school setup with a handful of hosts; a
  database and a queue would be the next step beyond that.
