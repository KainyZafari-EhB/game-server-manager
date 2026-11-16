# Game Server Manager

PowerShell-module die gameservers (Minecraft Java, Unturned) in Docker-containers beheert over meerdere hosts.
Vak: System Automation & Scripting.

## Vereisten

- PowerShell 7.2+ op de control node (de machine waarop je de module draait)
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

## Configuratie (buiten de repository)

| OS | Map |
|---|---|
| Windows | `%APPDATA%\GameServerManager` |
| Linux/macOS | `~/.config/gameservermanager` |
| Overschrijven | omgevingsvariabele `GSM_HOME` |

Inhoud: `settings.json`, `hosts.csv` (Name, Address, Transport, User), `servers/<naam>.json`,
`logs/gsm-<datum>.jsonl`, `profiles/` (eigen game-profielen).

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
  zou moeten draaien = *Crashed*. De monitor gebruikt dit straks om te herstarten.
- **Nieuwe game = nieuw profiel** in `profiles/`, zonder codewijziging.

## Tests

```powershell
./Invoke-Tests.ps1            # of: ./Invoke-Tests.ps1 -CodeCoverage
```

## Status

Klaar (eerste iteratie): config, logging/audit, hosts (CSV, WinRM/SSH, parallel), resource- en poortcontrole,
profielen, installeren/starten/stoppen/verwijderen, status, healthcheck, 58 Pester-tests.

Nog te doen (MVP):
- [ ] Back-ups (handmatig/gepland, retentie, restore) en autosaves
- [ ] Monitor: periodieke healthcheck + automatische herstart met max. pogingen (status *Recovered*)
- [ ] Webinterface met login (Pode)
- [ ] Dagelijks HTML-rapport per host
- [ ] Unturned: wachtwoord via `Commands.dat`, "klaar"-regel verifiëren met echte serveroutput
- [ ] Testen met echte Docker en een tweede host
