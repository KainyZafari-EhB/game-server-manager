# Game Server Manager

PowerShell-module die gameservers (Minecraft Java, Unturned) in Docker-containers beheert over meerdere hosts.
Vak: System Automation & Scripting.

## Vereisten

- PowerShell 7.4+ op de control node (de machine waarop je de module draait)
- Docker op elke host
- Remote hosts: PowerShell Remoting via WinRM (Windows) of SSH
- Modules: `Pode` (webinterface), en voor ontwikkeling `Pester` (5+) en `PSScriptAnalyzer`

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

Unturned (twee opeenvolgende UDP-poorten: 27015 voor de serverlijst, 27016 voor het spelverkeer) met wachtwoord en Steam login token:

```powershell
New-GameServer -Name vrienden -Game unturned -HostName local `
    -Password (Read-Host -AsSecureString 'Wachtwoord') -LoginToken (Read-Host -AsSecureString 'GSLT')
Get-GameServerJoinInfo vrienden               # adres, Server Code, en wat nog ontbreekt om te verbinden
Set-GameServerLoginToken vrienden -LoginToken (Read-Host -AsSecureString 'GSLT') -Restart   # later instellen
Send-GameServerCommand vrienden 'say Hallo'   # Unturned leest alleen commando's van een terminal; de module
                                              # geeft de server er een via /tmp/console.in in de container
```

De server draait als internetserver. Vrienden verbinden met de **Server Code** (Play → Connect),
zonder port forwarding, maar alleen als de server een **Steam login token (GSLT)** heeft; zonder token
kunnen alleen spelers in hetzelfde netwerk verbinden. Iedere gebruiker maakt zijn eigen token:
zie [docs/unturned-gslt.md](docs/unturned-gslt.md).

**Acties (knoppen).** Voor Unturned heeft de serverpagina knoppen voor wat je vaak doet: item,
voertuig of ervaring geven, teleporteren, dag/nacht, weer, airdrop, bericht aan iedereen, wie is
online, kick, ban en beheerder maken. Items en voertuigen kies je op naam uit een lijst die uit de
gamebestanden van de server gelezen wordt (bv. `Military Knife (121)`). De knoppen staan als data in
het profiel (`Actions`), met de syntax uit de `help` van de server zelf. Geven kan alleen met
**cheats** aan; die leest de server bij het starten, dus aanzetten betekent herstarten.

```powershell
Set-GameServerCheatMode vrienden $true -Restart
Get-GameServerAction vrienden | Format-Table Id, Label, Available
Invoke-GameServerAction vrienden give -Values @{ player = 'Kainy'; item = 'Military Knife'; amount = 2 }
Get-GameServerCatalog vrienden item | Where-Object Name -like '*knife*'
```

Minecraft heeft geen Server Code: spelers verbinden met `IP:poort`. Over het internet kan dat met
port forwarding van de TCP-poort, of via een VPN zoals Tailscale.

Webinterface en rapporten:

```powershell
Set-GsmWebUser -UserName kainy -Password (Read-Host -AsSecureString 'Wachtwoord')   # eenmalig
./web/Start-GsmWeb.ps1                     # http://localhost:8765, draait ook de scheduler
./web/Start-GsmWeb.ps1 -Address 0.0.0.0    # bereikbaar vanaf andere apparaten in het netwerk

New-GsmReport                              # HTML-rapport per host van vandaag (de scheduler maakt elke dag dat van gisteren)
Get-GsmReport
```

De webinterface toont alleen wat de cmdlets teruggeven: servers met status (fouten in rood), installeren,
starten/stoppen, console, back-ups en restore, verwijderen, hosts met vrije resources, logs met filter
en de rapporten. Elke actie komt in de audit trail met de aangemelde gebruiker. Wachtwoorden worden
als PBKDF2-hash in `users.json` bewaard; formulieren zijn beschermd met een CSRF-token.

Per server instelbaar bij `New-GameServer`: `-AutosaveMinutes` (standaard 15), `-BackupIntervalMinutes` (360)
en `-BackupRetention` (7 back-ups). In `settings.json`: `Restart.MaxAttempts` (3) binnen `Restart.WindowMinutes` (30).

## Configuratie (buiten de repository)

| OS | Map |
|---|---|
| Windows | `%APPDATA%\GameServerManager` |
| Linux/macOS | `~/.config/gameservermanager` |
| Overschrijven | omgevingsvariabele `GSM_HOME` |

Inhoud: `settings.json`, `hosts.csv` (Name, Address, Transport, User, Port, KeyFile), `servers/<naam>.json`,
`logs/<host>/gsm-<datum>.jsonl` (logbestanden per host, met rotatie), `logs/<host>/status-<datum>.jsonl`
(statusmetingen voor de uptime), `reports/<host>/report-<datum>.html`, `users.json` (webgebruikers),
`web-secret.txt` (sessiesleutel) en `profiles/` (eigen game-profielen).

## Structuur

```
GameServerManager/
  Public/      cmdlets voor de gebruiker en de webinterface
  Private/     interne functies: config, logging, remoting, validatie, serveropslag
  Private/HostScripts.ps1   script blocks die OP de host draaien (Docker-aanroepen)
  Profiles/    game-profielen als data (.psd1)
web/           webinterface (Pode): Start-GsmWeb.ps1 (routes) en GsmWeb.psm1 (HTML-hulpfuncties)
tests/         Pester-tests (Docker en Remoting zijn gemockt)
tests/Integration/   tests met echte Docker, plus RemoteHost/ (Dockerfile van de gesimuleerde tweede host)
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
- **De webinterface bevat geen eigen logica**: elke route roept een cmdlet aan en toont het resultaat,
  zodat alles wat in de browser kan ook in PowerShell kan.

## Tests

```powershell
./Invoke-Tests.ps1                 # unit tests (geen Docker nodig)
./Invoke-Tests.ps1 -Integration    # ook de tests met echte Docker: Minecraft lokaal, en een tweede
                                   # host via SSH (een container met eigen Docker, sshd en pwsh)
./Invoke-Tests.ps1 -CodeCoverage
```

## Status

Alle onderdelen uit het projectvoorstel zijn gebouwd en getest:
127 unit tests en 12 integratietests met echte Docker (6 lokaal, 6 op een tweede host via SSH).

Met echte servers getest:
- Minecraft: installeren, klaar-regel, console, autosave, back-up en restore, crash met automatische
  herstart, nette stop (exitcode 0), verwijderen
- Unturned: installeren, klaar-regel, wachtwoord (gecontroleerd met een A2S-query), console, opslaan,
  back-up en restore van de wereld, crash met herstart, nette stop via `shutdown` (exitcode 0),
  internetmodus met Server Code, login token instellen/verwijderen, herkennen van een ongeldige token,
  acties via de knoppen, cheats aan/uit, itemlijst (1.168 items, 63 voertuigen). Geven aan een echte
  speler is niet getest (er was niemand online); de server kwam wel voorbij de cheats-controle
  ("Failed to find anyone called ..."). De eenheid van de ban-duur (seconden) is niet bevestigd.
- Tweede host via SSH: parallelle controle, installeren, console, crash en herstart, onbereikbare host
  (status Unknown), verwijderen. De tweede host is een gesimuleerde host (container), geen tweede pc.
- Webinterface: login, alle pagina's en acties, CSRF-bescherming, foutmeldingen, audit-gebruiker
- Dagrapport: uptime, crashes, herstarts en back-ups uit echte monitorrondes

Getest met een echte speler: verbinden met een Unturned-server via het IP-adres op hetzelfde netwerk
(Unturned-client, 24/11/2026).

Niet getest: een Windows-host via WinRM, en verbinden via internet met een geldige token en de
Server Code (dat vraagt een eigen token).
