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

New-GameServer -Name survival -Game minecraft-java -HostName local -MemoryGB 4   # nieuwste versie, vastgezet
Get-GameServer                    # status: Running / Stopped / Crashed / Recovered / Missing / Unknown
Test-GameServerHealth survival    # draait de container en verscheen de "klaar"-regel?
Stop-GameServer survival
Get-GameServer | Start-GameServer # alle hosts tegelijk
Remove-GameServer survival -KeepData
Remove-GameServer oud -Force      # ook als de host weg is (alleen de server wordt vergeten)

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

Update-GameServer survival                    # back-up, nieuwe versie, en terugzetten als hij niet start
Update-GameServer survival -Version 1.21.5
Repair-GameServer survival                    # container opnieuw aanmaken, wereld blijft (bv. bij status Missing)

Invoke-GameServerMonitor                      # één ronde: healthcheck + automatische herstart
Start-GsmScheduler                            # lus: monitor, autosaves, geplande back-ups, logrotatie (Ctrl+C stopt)
```

Unturned (één UDP-poort, 27015) met wachtwoord en Steam login token:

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

Minecraft heeft geen serverwachtwoord; wie mag verbinden, regel je met de **whitelist**:

```powershell
New-GameServer -Name survival -Game minecraft-java -HostName local -Whitelist Steve, Alex   # whitelist meteen aan
Get-GameServerWhitelist survival                    # aan/uit, spelers, en wat nog wacht op de server
Add-GameServerWhitelistPlayer survival -Player Bob  # Minecraft kent de naam niet? Dan een duidelijke fout
Remove-GameServerWhitelistPlayer survival -Player Steve
Enable-GameServerWhitelist survival                 # of Disable-GameServerWhitelist
```

De wijzigingen gaan als consolecommando's naar de server (`whitelist add/remove/on/off`), zodat Minecraft ze
zelf bewaart (`whitelist.json`, `white-list` in `server.properties`) en ze een herstart overleven. Draait de server
niet, dan wachten ze in het serverbestand (`PendingCommands`) en verstuurt de scheduler ze zodra hij klaar is.
De omgevingsvariabelen `WHITELIST`/`ENABLE_WHITELIST` van de image worden bewust niet gebruikt: die zetten de
whitelist bij elke start weer aan en voegen hun namen opnieuw toe, waardoor een verwijderde speler terugkomt.

Minecraft heeft geen Server Code: spelers verbinden met `IP:poort`. Over het internet kan dat met
port forwarding van de TCP-poort, of via een VPN zoals Tailscale.

Webinterface en rapporten:

```powershell
Set-GsmWebUser -UserName kainy -Password (Read-Host -AsSecureString 'Wachtwoord')   # eenmalig
./web/Start-GsmWeb.ps1                     # http://localhost:8080 (alleen deze computer), draait ook de scheduler
./web/Start-GsmWeb.ps1 -Address 0.0.0.0 -Https   # https://<ip>:8080 vanaf andere apparaten (zelfondertekend certificaat)

New-GsmReport                              # HTML-rapport per host van vandaag (de scheduler maakt elke dag dat van gisteren)
Get-GsmReport
```

De webinterface toont alleen wat de cmdlets teruggeven: servers met status (fouten in rood), installeren,
starten/stoppen, console, back-ups en restore, whitelist, bijwerken en herstellen, verwijderen, hosts met vrije resources, logs met filter
en de rapporten. Elke actie komt in de audit trail met de aangemelde gebruiker. Wachtwoorden worden
als PBKDF2-hash in `users.json` bewaard; formulieren zijn beschermd met een CSRF-token. Na 5 mislukte
aanmeldingen wordt die gebruikersnaam 15 minuten geblokkeerd (`Web.LoginMaxAttempts`, `Web.LoginLockoutMinutes`).
Zonder `-Https` gaan wachtwoorden leesbaar over het netwerk: gebruik `-Https` zodra andere apparaten verbinden
(of `Web.Https` en eventueel `Web.CertificateFile` met een eigen .pfx/.pem in `settings.json`).

Per server instelbaar bij `New-GameServer`: `-AutosaveMinutes` (standaard 15), `-BackupIntervalMinutes` (360),
`-BackupRetention` (7 back-ups), `-MemoryGB` en voor Minecraft `-GameVersion`. In `settings.json`:
`Restart.MaxAttempts` (3) binnen `Restart.WindowMinutes` (30).

**Versies.** Een herstart mag een wereld nooit ongemerkt naar een nieuwe gameversie brengen (dat kan niet terug).
Minecraft krijgt bij het aanmaken de nieuwste versie (of `-GameVersion`), en die blijft vast. Unturned slaat de
Steam-update bij het starten over zodra de game geïnstalleerd is. Bijwerken gebeurt alleen met `Update-GameServer`:
eerst een back-up, dan de nieuwe versie, en als de server daarna niet klaar raakt, komen de oude versie en de
wereld terug (bij Unturned alleen de wereld: Steam biedt enkel de nieuwste versie).

**Geheugen.** Elke container krijgt een geheugenlimiet (`MemoryGB` + `MemoryOverheadGB` uit het profiel), zodat één
server de host niet kan laten vastlopen. Bij het (manueel) starten wordt gecontroleerd of de host nog genoeg vrij RAM heeft.

### Bijwerken vanaf een oudere versie van deze tool

Servers die eerder gemaakt zijn, hebben nog een container zonder vaste versie (Minecraft), zonder update-stop
(Unturned) en zonder geheugenlimiet. `Repair-GameServer <naam>` maakt de container opnieuw aan en houdt de wereld;
bij Minecraft leest hij de versie die de server nu draait uit de log (of geef `-GameVersion`). Een wachtwoord dat
vroeger leesbaar in `servers/<naam>.json` stond, wordt daar automatisch uit verwijderd.

## Configuratie (buiten de repository)

| OS | Map |
|---|---|
| Windows | `%APPDATA%\GameServerManager` |
| Linux/macOS | `~/.config/gameservermanager` |
| Overschrijven | omgevingsvariabele `GSM_HOME` |

Inhoud: `settings.json`, `hosts.csv` (Name, Address, Transport, User, Port, KeyFile), `servers/<naam>.json`,
`logs/<host>/gsm-<datum>.jsonl` (logbestanden per host, met rotatie), `logs/<host>/status-<datum>.jsonl`
(statusmetingen voor de uptime), `reports/<host>/report-<datum>.html`, `users.json` (webgebruikers),
`web-secret.txt` (sessiesleutel), `login-attempts.json` (recente mislukte aanmeldingen) en `profiles/` (eigen game-profielen).
Op Linux/macOS is de map alleen leesbaar voor de eigenaar (700, bestanden 600): ze bevat wachtwoord-hashes en de sessiesleutel.

## Structuur

```
GameServerManager/
  Public/      cmdlets voor de gebruiker en de webinterface
  Private/     interne functies: config, logging, remoting, validatie, serveropslag
  Private/HostScripts.ps1   script blocks die OP de host draaien (Docker-aanroepen)
  Private/ContainerSpec.ps1 de container van een server (aanmaken, herstellen, bijwerken)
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
  zou moeten draaien = *Crashed*; de monitor herstart hem dan, tot het maximum aantal pogingen. Een stop schrijft
  eerst de gewenste toestand en stopt dan pas, en `stop`/`shutdown` in de console telt ook als stop: zo ziet de
  monitor een stop nooit als crash.
- **Serverbestanden worden onder een slot aangepast** (`Update-GsmServerRecord`, een named mutex per server): de
  webinterface, de scheduler en een PowerShell-venster werken tegelijk, en elk leest de laatste versie, past alleen
  zijn eigen velden aan en schrijft ze terug. Zo kan de monitor een stop van de gebruiker niet ongedaan maken.
- **Eén containerdefinitie** (`New-GsmContainerSpec`) voor aanmaken, herstellen en bijwerken.
- **Image al aanwezig = goed genoeg:** mislukt `docker pull` (geen internet, of de limiet van Docker Hub), dan
  gebruikt het aanmaken de image die al op de host staat, met een waarschuwing.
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
./tests/Integration/Invoke-LifecycleCheck.ps1   # snelle controle met echte Docker en een testgame (alpine):
                                                # stop/monitor, crash, update + rollback, herstel, restore, blokkering, whitelist
```

## Status

Alle onderdelen uit het projectvoorstel zijn gebouwd en getest:
189 unit tests en 13 integratietests met echte Docker (lokaal, en een tweede host via SSH).

Met echte servers getest:
- Minecraft: installeren, klaar-regel, console, autosave, back-up en restore, crash met automatische
  herstart, nette stop (exitcode 0), verwijderen
- Unturned: installeren, klaar-regel, wachtwoord (gecontroleerd met een A2S-query), console, opslaan,
  back-up en restore van de wereld, crash met herstart, nette stop via `shutdown` (exitcode 0),
  internetmodus met Server Code, login token instellen/verwijderen, herkennen van een ongeldige token
- Tweede host via SSH: parallelle controle, installeren, console, crash en herstart, onbereikbare host
  (status Unknown), verwijderen. De tweede host is een gesimuleerde host (container), geen tweede pc.
- Webinterface: login, alle pagina's en acties, CSRF-bescherming, foutmeldingen, audit-gebruiker
- Dagrapport: uptime, crashes, herstarts en back-ups uit echte monitorrondes
- Met een testgame in een echte container: een stop terwijl de monitor in een ander proces draait (geen herstart),
  `shutdown` via de console, crash en herstel, vaste versie en geheugenlimiet, update met back-up en rollback,
  herstellen van een ontbrekende container (wereld behouden, versie uit de log), RAM-controle bij het starten,
  rollback van een mislukte restore, verwijderen met `-Force`, blokkering na mislukte aanmeldingen, de
  whitelist (in de wachtrij tot de server klaar is, onbekende speler, lijst leesbaar terwijl de server gestopt is,
  behouden na een herstart), en de webinterface over HTTPS (Secure/HttpOnly-cookie, live-onderdelen,
  herstellen via de knop, whitelist beheren)

Niet getest: een Windows-host via WinRM, en een echte Unturned-speler die verbindt (met een geldige
token en de Server Code); dat vraagt een Unturned-client en een eigen token.
