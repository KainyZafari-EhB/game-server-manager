# Game Server Manager

PowerShell-module die gameservers (Minecraft Java, Unturned) in Docker-containers beheert over meerdere hosts.
Vak: System Automation & Scripting.

## Vereisten

- PowerShell 7.4+ op de control node (de machine waarop je de module draait)
- Docker op elke host
- Remote hosts: PowerShell Remoting via WinRM (Windows) of SSH
- Ontwikkeling: modules `Pester` (5+) en later `Pode`

## Snel starten

```powershell
Import-Module ./GameServerManager

Get-GsmHost                       # maakt bij eerste gebruik de config aan, met host 'local'
Test-GsmHost                      # draait Docker op elke host?
Get-GsmHostResource               # vrij RAM / CPU / schijf per host (parallel)

New-GameServer -Name survival -Game minecraft-java -HostName local -MemoryGB 4
Get-GameServer                    # status: Running / Stopped / Crashed / Recovered / Missing / Unknown
Test-GameServerHealth survival    # draait de container en verscheen de "klaar"-regel?
Stop-GameServer survival
Get-GameServer | Start-GameServer # alle hosts tegelijk
Remove-GameServer survival -KeepData

Add-GsmHost -Name pc-jan -Address 192.168.1.20 -Transport SSH -User jan
Get-GsmLog -Level WARNING         # gestructureerde logs + audit trail
```

Console, back-ups en monitoring:

```powershell
Send-GameServerCommand survival 'say Herstart over 5 minuten'   # Minecraft via rcon-cli
Save-GameServer survival

Backup-GameServer survival                    # wereld + config naar volume 'gsm-backups' op de host
Get-GameServerBackup survival                 # nieuwste eerst
Restore-GameServer survival -Backup survival-20261116-120000-manual.tar.gz   # maakt eerst een 'pre-restore'-back-up

Invoke-GameServerMonitor                      # één ronde: healthcheck + automatische herstart
Start-GsmScheduler                            # lus: monitor, autosaves, geplande back-ups, logrotatie (Ctrl+C stopt)
```

Per server instelbaar bij `New-GameServer`: `-AutosaveMinutes` (standaard 15), `-BackupIntervalMinutes` (360)
en `-BackupRetention` (7 back-ups). In `settings.json`: `Restart.MaxAttempts` (3) binnen `Restart.WindowMinutes` (30).

## Configuratie (buiten de repository)

| OS | Map |
|---|---|
| Windows | `%APPDATA%\GameServerManager` |
| Linux/macOS | `~/.config/gameservermanager` |
| Overschrijven | omgevingsvariabele `GSM_HOME` |

Inhoud: `settings.json`, `hosts.csv` (Name, Address, Transport, User), `servers/<naam>.json`,
`logs/<host>/gsm-<datum>.jsonl` (logbestanden per host, met rotatie), `profiles/` (eigen game-profielen).

## Structuur

```
GameServerManager/
  Public/      cmdlets voor de gebruiker (en later de webinterface)
  Private/     interne functies: config, logging, remoting, validatie, serveropslag
  Private/HostScripts.ps1   script blocks die OP de host draaien (Docker-aanroepen)
  Profiles/    game-profielen als data (.psd1)
tests/         Pester-tests (Docker en Remoting zijn gemockt)
```

Ontwerpkeuzes:
- **Hosts hebben enkel Docker nodig.** De module wordt niet op de hosts geïnstalleerd; de script blocks in
  `HostScripts.ps1` zijn zelfstandig en Windows PowerShell 5.1-compatibel.
- **`Invoke-GsmOnHost`** voert per host uit via `ForEach-Object -Parallel`; een host die faalt houdt de andere niet tegen.
- **Gewenste toestand** (`DesiredState`) staat in het serverbestand. Een container die niet draait terwijl hij
  zou moeten draaien = *Crashed*; de monitor herstart hem dan, tot het maximum aantal pogingen.
- **Back-ups via een helpercontainer** (`alpine`, tar) in een Docker-volume: werkt hetzelfde op Windows- en Linux-hosts.
  Bij Minecraft worden saves gepauzeerd tijdens de back-up (`save-off` / `save-all flush` / `save-on`).
- **Pure beslislogica** (poorten, resources, monitorbeslissing, retentie, planning) staat los van Docker-aanroepen,
  zodat ze met unit tests te controleren is.
- **Nieuwe game = nieuw profiel** in `profiles/`, zonder codewijziging.

## Tests

```powershell
./Invoke-Tests.ps1            # of: ./Invoke-Tests.ps1 -CodeCoverage
```

## Status

Klaar: config, logging/audit, hosts (CSV, WinRM/SSH, parallel), resource- en poortcontrole, profielen,
installeren/starten/stoppen/verwijderen, status, healthcheck, console-commando's, autosaves, back-ups
(handmatig/gepland, retentie, restore), monitor met automatische herstart, scheduler. 94 Pester-tests.
Getest met echte Docker op één host (Minecraft).

Nog te doen (MVP):
- [ ] Webinterface met login (Pode), die ook de scheduler draait
- [ ] Dagelijks HTML-rapport per host
- [ ] Unturned: wachtwoord via `Commands.dat`, "klaar"-regel verifiëren met echte serveroutput, autosave/console
- [ ] Testen met een tweede host (SSH/WinRM)
