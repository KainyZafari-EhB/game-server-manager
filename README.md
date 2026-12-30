# Game Server Manager

PowerShell-module die gameservers (Minecraft Java, Unturned, Factorio, en elke game die je zelf toevoegt) in
Docker-containers beheert over meerdere hosts, met een webinterface. Een technische uitleg van het hele project
staat in [docs/GUIDE.md](docs/GUIDE.md). Vak: System Automation & Scripting. Het projectvoorstel beschrijft wat er gebouwd moest worden;
hieronder staat waar elk onderdeel zit en hoe je het test.

**Documentatie:** [analyse](docs/analyse.md) · [ontwerpkeuzes en alternatieven](docs/ontwerpkeuzes.md) ·
[bronnen en gebruik van AI](docs/bronnen.md) · [technische uitleg](docs/GUIDE.md) ·
[Windows-host testen via WinRM](docs/windows-host-testen.md)

## Voor de beoordelaar: zo probeer je het uit (± 10 minuten)

1. **Installeer** PowerShell 7.4 of nieuwer, en Docker (Docker Desktop op Windows/macOS).
   - Windows: `winget install Microsoft.PowerShell`, daarna `pwsh` openen.
   - Linux: via de pakketbeheerder, of `mise use -g powershell@7.7.0`.
2. **Modules** (eenmalig, in `pwsh`):
   ```powershell
   Install-Module Pode, Pester, PSScriptAnalyzer -Scope CurrentUser
   ```
3. **Tests draaien** in de map van de repository:
   ```powershell
   ./Invoke-Tests.ps1                # unit tests, ± 1 minuut, Docker niet nodig
   ./Invoke-Tests.ps1 -Integration   # ook met echte Docker (downloadt Minecraft, Unturned en Factorio, ± 15 minuten)
   ```
4. **Webinterface starten**:
   ```powershell
   Import-Module ./GameServerManager
   Set-GsmWebUser -UserName docent -Password (Read-Host -AsSecureString 'Wachtwoord')   # min. 8 tekens
   ./web/Start-GsmWeb.ps1
   ```
   Open **http://localhost:8765**, meld je aan, en kies **Nieuwe server**. De pagina leidt je in drie stappen
   door het aanmaken (Minecraft is het snelst: na ± 1 minuut klaar). Op de pagina van de server staan
   daarna de knoppen, de verbindingsgegevens, de whitelist, back-ups en de console.
5. **Opruimen**: op de pagina van de server, onder *Server verwijderen*. De configuratie staat in
   `~/.config/gameservermanager` (Windows: `%APPDATA%\GameServerManager`); die map mag weg.

Poort 8765 is gekozen omdat Steam op veel pc's 8080 gebruikt. Is de poort bezet, dan zegt het script dat,
met de oplossing: `./web/Start-GsmWeb.ps1 -Port 8766`.

## Projectvoorstel → code

| Uit het voorstel | Waar |
|---|---|
| Hosts uit een CSV, Remoting, parallel | `Public/Hosts.ps1`, `Private/Remoting.ps1` (`Invoke-GsmOnHost`: `ForEach-Object -Parallel`, WinRM of SSH) |
| Host kiezen, RAM/CPU/schijf controleren ("Onvoldoende RAM: 2 GB vrij, 4 GB nodig") | `New-GameServer -HostName`, `Test-GsmResourceRequirement` in `Private/Validation.ps1` |
| Installeren, starten, stoppen, verwijderen; meerdere servers per host | `Public/Servers.ps1`, `Private/ServerActions.ps1` |
| Poorten instelbaar, TCP/UDP vrij? | `Resolve-GsmPortMapping` (`Private/Validation.ps1`), `-Port` |
| Optioneel wachtwoord per server | Unturned: `-Password`. Minecraft heeft geen wachtwoord: whitelist (`Public/Whitelist.ps1`) |
| Autosave per server, handmatige/geplande back-ups, retentie, restore | `Public/Backups.ps1`, `Private/Backup.ps1`, `Public/Scheduler.ps1` |
| Healthcheck (container + klaar-regel), status, automatisch herstarten met maximum | `Public/Monitor.ps1`, `Get-GsmMonitorDecision` in `Private/Monitor.ps1` |
| Config bij eerste gebruik, buiten de repository | `Private/Config.ps1` (zie *Configuratie* hieronder) |
| Webinterface met login | `web/` (Pode, PBKDF2-wachtwoorden, CSRF, audit-gebruiker) |
| Logging: niveaus, JSON-regels, per host met rotatie, audit trail | `Private/Logging.ps1`, `Public/Logging.ps1` |
| Dagelijks HTML-rapport per host | `Public/Report.ps1`, `Private/Report.ps1` |
| Game-profielen als data | `Profiles/minecraft-java.psd1`, `Profiles/unturned.psd1`, `Profiles/factorio.psd1`, gecontroleerd door `Test-GsmGameProfile` |
| Unit tests met Pester | `tests/` (elke functie heeft een eigen test: `tests/Coverage.Tests.ps1` bewaakt dat) |

Extra's uit het voorstel:

| Extra | Status |
|---|---|
| Debugconsole in de webinterface (`kick`, `give`, ...) | Gedaan: live output van de server (`Get-GameServerOutput`, in de browser elke 2 seconden bijgewerkt), console én knoppen per game (`Actions` in het profiel), item- en voertuiglijst uit de gamebestanden |
| Centrale logs met filter | Gedaan: pagina *Logs* (alle hosts, filter op niveau, host, server en aantal dagen) |
| Integratietests | Gedaan: Minecraft, Unturned, de webinterface over HTTP, en een tweede host via SSH |
| Healthcheck via Steam-query (A2S) | Gedaan: `Test-GameServerQuery`; de monitor vraagt elke ronde de spelers op. Antwoordt een geladen server niet meer, dan wordt hij *Reageert niet* en daarna herstart (getest door de container te pauzeren) |
| Discord-meldingen | Gedaan: `Set-GsmNotification` of de pagina *Meldingen*. Een bericht bij een crash, herstart, server die niet reageert of weer online is, mislukte back-up en (later) updates; per soort aan of uit |
| CPU/RAM-grafieken | Gedaan: de monitor meet elke ronde elke draaiende server (`docker stats`, één aanroep per host); `Get-GameServerUsage`, en op de pagina van de server twee grafieken (1 uur tot 7 dagen) met hover, toetsenbord en een tabel |
| Updates met rollback | Gedaan: `Update-GameServer` en de knop *Bijwerken en herstarten* (sectie *Versie*). Werkt echt bij en herstart, ook als de server draait: back-up vooraf, nieuwste image, bij Steam-games (Unturned) eerst het manifest van de oude build opzij (Steam weigert dat anders, *Access Denied*), starten en wachten op de klaar-regel, en controleren dat de nieuwste build er staat. Werkt een nieuwe image niet, dan komen de vorige image en de wereld van voor de update terug (getest met een kapotte versie die de wereld wist en crasht) |
| Melding bij een nieuwe versie | Gedaan: `Test-GameServerUpdate`. Na elke (her)start controleert de monitor of er een nieuwere Docker-image is (Docker Hub) en, bij Steam-games, een nieuwere build of een mislukte spelupdate. Eén melding per nieuwe versie: log, webpagina (startpagina en sectie *Versie*, met *Nu controleren*) en Discord. Uit te zetten met `UpdateCheck.OnStart` in `settings.json` |
| Waarschuwingen van de gameserver | Gedaan. De monitor leest elke ronde de nieuwe regels die een server print en zoekt naar de patronen uit `OutputAlerts` in het profiel (Minecraft: *Can't keep up!* = overbelast, `/WARN]`, `/ERROR]`; Unturned: exceptions en geheugentekort, niet de honderden onschuldige shader-meldingen). Een treffer wordt een WARNING of ERROR in de logs (actie `Output`) en kan naar Discord (`Output/Warning`, `Output/Error`). Elke soort hooguit één keer per kwartier per server, met hoe vaak hij intussen voorkwam. Instelling `OutputAlerts` in `settings.json` |
| Geheugen dat meebeweegt | Gedaan: `Set-GameServerMemory`. Minecraft (`JavaHeap` in het profiel) start met een kleine heap (hooguit 1 GB), groeit als het nodig is tot het ingestelde maximum (`MemoryGB`, standaard `RecommendedMemoryGB` = 4 GB) en geeft ongebruikt geheugen terug (G1, periodieke GC). Java heeft altijd zo'n maximum nodig; zonder neemt Java een kwart van het RAM. Bewust **geen** harde Docker-limiet: een container die zijn limiet raakt wordt meteen gestopt, en dat is erger dan een drukke server. Unturned en Factorio nemen zelf wat ze nodig hebben; daar valt niets in te stellen. Wijzigen in de webinterface (*Gebruik*): de container wordt opnieuw gemaakt met hetzelfde image (wereld blijft), een draaiende server herstart even |
| Back-ups naar een andere host | Gedaan: `Set-GameServerBackup -CopyToHost`, `Copy-GameServerBackup`, `Restore-GameServer -FromHost` en in de web-UI *Kopie op een andere computer*. Het bestand gaat in stukken via de beheercomputer (de hosts hoeven elkaar niet te bereiken) en wordt bij aankomst met SHA-256 gecontroleerd; een beschadigde kopie wordt weggegooid. Getest met de gesimuleerde tweede host over SSH |
| Servers verplaatsen | Gedaan: `Move-GameServer -DestinationHost` en in de web-UI *Naar een andere computer verplaatsen*. Eerst controles op de nieuwe host (RAM/CPU/schijf, poorten: dezelfde nummers als ze vrij zijn, geen bestaande wereld), dan stoppen, back-up, kopie, container en wereld op de nieuwe host, starten en wachten tot hij klaar is; pas daarna wordt de oude host opgeruimd. Lukt het niet, dan blijft de server op de oude host. Getest heen en terug met de tweede host over SSH |
| Extra games | Gedaan: Factorio (`Profiles/factorio.psd1`), alleen als data, zonder codewijziging: UDP-poort, klaar-regel, console via `rcon` in de container, knoppen (wie is online, bericht, opslaan, kick/ban, beheerder) en back-ups van kaart, instellingen en mods. Getest op echte Docker: installeren, klaar, console, knoppen, back-up/herstel, netjes opslaan bij stoppen. Geen joinwachtwoord (Factorio bewaart dat in JSON) |

## Vereisten

- PowerShell 7.4+ op de control node (de machine waarop je de module draait)
- Docker op elke host; de hosts hebben de module zelf niet nodig (Windows PowerShell 5.1 volstaat daar)
- Remote hosts: PowerShell Remoting via SSH, of via WinRM als de control node én de host Windows draaien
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
Get-GameServerOutput survival -Tail 20        # wat de server op zijn console schrijft
Get-GameServerOutput survival -Follow         # blijft nieuwe regels tonen (Ctrl+C stopt)
Save-GameServer survival

Test-GameServerUpdate survival                # is er een nieuwere versie? (gebeurt ook vanzelf na elke start)
Update-GameServer survival                    # bijwerken en herstarten; start een nieuwe image niet, dan terug naar de vorige versie
Backup-GameServer survival                    # wereld + config
Move-GameServer survival -DestinationHost pc-jan   # met wereld en al naar een andere computer
Set-GameServerBackup survival -CopyToHost pc-jan   # elke back-up ook op een andere computer
Restore-GameServer survival -Backup <naam> -FromHost pc-jan   # terughalen als de eigen host ze kwijt is naar volume 'gsm-backups' op de host
Get-GameServerBackup survival                 # nieuwste eerst
Restore-GameServer survival -Backup survival-20261116-120000-manual.tar.gz   # maakt eerst een 'pre-restore'-back-up

Invoke-GameServerMonitor                      # één ronde: healthcheck + automatische herstart
Test-GameServerQuery vrienden                 # Steam-query (A2S): naam, map, spelers, wachtwoord
Get-GameServerUsage survival -Hours 6         # CPU- en geheugengebruik, een meting per monitorronde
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

Minecraft heeft dezelfde soort knoppen (item geven, spelmodus, genezen, levels, teleporteren,
dag/nacht, weer, moeilijkheid, opslaan, kick/ban/op), zonder cheats-schakelaar: commando's van de
serverconsole mogen altijd. De itemlijst komt uit de server zelf: de ingebouwde datagenerator van
Minecraft geeft de exacte lijst die `/give` aanvaardt (1685 items in 26.4), `en_us.json` in de
serverjar de Engelse namen. Dat duurt een paar seconden; de monitor doet het zodra de server klaar is,
en de lijst blijft bewaard tot de volgende start (een update kan nieuwe items brengen).

In de webinterface is elk veld met een lijst een **zoeklijst**: typ een paar letters (naam of ID) en
tik op een item; namen die beginnen met wat je typte staan bovenaan. Ze werkt met muis, toetsenbord
(pijltjes, Enter, Esc) en touch, ook waar de `<datalist>` van de browser niets toont (veel gsm's).

```powershell
Set-GameServerCheatMode vrienden $true -Restart
Get-GameServerAction vrienden | Format-Table Id, Label, Available
Invoke-GameServerAction vrienden give -Values @{ player = 'Kainy'; item = 'Military Knife'; amount = 2 }
Get-GameServerCatalog vrienden item | Where-Object Name -like '*knife*'
```

Minecraft heeft geen serverwachtwoord. Wie erop mag, bepaalt de **whitelist**: aanzetten en de
Minecraft-namen van je vrienden toevoegen (de server zoekt elke naam op bij Mojang en weigert namen die
niet bestaan). Lijst en aan/uit lees je ook als de server uit staat; aanpassen gaat via de console, dus
de server moet draaien. In de webinterface: *Wie mag erop?* op de pagina van de server.

```powershell
Set-GameServerWhitelist survival $true
Add-GameServerWhitelist survival -Player Kainy, Jan_2
Get-GameServerWhitelist survival              # Enabled, Players
Remove-GameServerWhitelist survival -Player Jan_2
```

Minecraft heeft geen Server Code: spelers verbinden met `IP:poort`. Voor vrienden buiten je netwerk
staat er een stap-voor-stap uitleg voor beginners in [docs/minecraft-internet.md](docs/minecraft-internet.md)
(playit.gg, port forwarding of Tailscale) en voor Unturned in [docs/unturned-internet.md](docs/unturned-internet.md)
(Server Code met een Steam-token, of port forwarding). Het profiel verwijst ernaar met `InternetGuide`.
De webinterface toont die uitleg via *Verbinden → Via internet* op `/servers/<naam>/online`, met de poort,
het protocol en het adres van **die** server al ingevuld (in de gids staan daarvoor `{poort}`, `{ip}`, ...).

Webinterface en rapporten. De startpagina toont hoeveel servers draaien, welke aandacht nodig hebben, elke server als kaartje met start/stop, en de laatste waarschuwingen. Hoe je de webinterface op je gsm gebruikt, staat in [docs/gsm-verbinden.md](docs/gsm-verbinden.md) en in de webinterface onder *Op je gsm gebruiken*.

```powershell
Set-GsmWebUser -UserName kainy -Password (Read-Host -AsSecureString 'Wachtwoord')   # eenmalig
./web/Start-GsmWeb.ps1                     # http://localhost:8765, draait ook de scheduler
./web/Start-GsmWeb.ps1 -Address 0.0.0.0 -Https   # bereikbaar vanaf andere apparaten (gsm: zie docs/gsm-verbinden.md)

Set-GsmNotification -DiscordWebhookUrl 'https://discord.com/api/webhooks/...'   # meldingen naar een Discord-kanaal
Send-GsmTestNotification                   # komt het bericht aan?

New-GsmReport                              # HTML-rapport per host van vandaag (de scheduler maakt elke dag dat van gisteren)
Get-GsmReport
```

De webinterface toont alleen wat de cmdlets teruggeven: servers met status (fouten in rood), installeren,
starten/stoppen, console, back-ups en restore, verwijderen, hosts met vrije resources, logs met filter
en de rapporten. Elke actie komt in de audit trail met de aangemelde gebruiker. Wachtwoorden worden
als PBKDF2-hash in `users.json` bewaard; formulieren zijn beschermd met een CSRF-token.

Beveiliging van de webinterface:
- **HTTPS**: `-Https` maakt een eigen (self-signed) certificaat; de browser waarschuwt daar één keer voor.
  Met een echt certificaat: `-CertificatePath cert.pfx` (of `.pem`/`.crt` met `-CertificateKeyPath`). Altijd aan:
  `Web.Https = true` in `settings.json`. Luistert de webinterface op het netwerk via gewone HTTP, dan waarschuwt
  het script: wachtwoorden gaan dan leesbaar over het netwerk.
- Het sessiecookie is `HttpOnly` (en `Secure` met HTTPS).
- Maximaal 10 aanmeldpogingen per minuut per IP-adres, daarna HTTP 429.
- Een onbekende gebruikersnaam kost even veel tijd als een bekende, zodat je niet kunt afleiden welke namen bestaan.

Serverwachtwoorden (Unturned) worden **niet** in `servers/<naam>.json` bewaard: alleen dat er een is
(`PasswordSet`). Het wachtwoord zelf staat in de configuratie van de game. Een ouder serverbestand met een
wachtwoord erin wordt bij de volgende wijziging opgeschoond.

Eigen games toevoegen (menu **Games** in de webinterface, of in PowerShell):

```powershell
New-GameProfile -Id valheim -DisplayName 'Valheim' -Image lloesche/valheim-server -DataPath /config `
    -Port 'game 2456/udp', 'query 2457/udp' -ReadyText 'Game server connected' `
    -MinMemoryGB 4 -MinCpuCores 2 -MinDiskGB 4 -Environment 'SERVER_NAME=Vrienden', 'WORLD_NAME=Wereld'
Test-GameProfile -Id valheim -HostName local   # start het image even in een tijdelijke container: verschijnt de klaar-regel?
New-GameServer -Name viking -Game valheim -HostName local
Remove-GameProfile -Id valheim                 # kan pas als geen server de game nog gebruikt
```

Het profiel komt in `profiles/` in de configuratiemap en wordt gecontroleerd zoals elk profiel. `Test-GameProfile`
publiceert geen poorten en verwijdert de testcontainer altijd; bij een verkeerde klaar-regel staat de juiste meestal
in de laatste logregels die het teruggeeft. Een eigen game krijgt installeren, starten/stoppen, crash-herstel,
back-ups, updates, verplaatsen, grafieken en rapporten; console-commando's, knoppen en wachtwoorden vragen een
handgeschreven profiel (zie `Profiles/unturned.psd1`).

Per server instelbaar bij `New-GameServer`: `-AutosaveMinutes` (standaard 15), `-BackupIntervalMinutes` (360)
en `-BackupRetention` (7 back-ups). In `settings.json`: `Restart.MaxAttempts` (3) binnen `Restart.WindowMinutes` (30). Voor games met een
Steam-query (Unturned): `Query.WarnAfter` (2 rondes zonder antwoord = *Reageert niet*) en `Query.RestartAfter`
(5 rondes = herstarten, telt mee voor het maximum; 0 = nooit).

## Configuratie (buiten de repository)

| OS | Map |
|---|---|
| Windows | `%APPDATA%\GameServerManager` |
| Linux/macOS | `~/.config/gameservermanager` |
| Overschrijven | omgevingsvariabele `GSM_HOME` |

Inhoud: `settings.json`, `hosts.csv` (Name, Address, Transport, User, Port, KeyFile), `servers/<naam>.json`,
`logs/<host>/gsm-<datum>.jsonl` (logbestanden per host, met rotatie), `logs/<host>/status-<datum>.jsonl`
(statusmetingen voor de uptime), `logs/<host>/stats-<datum>.jsonl` (CPU/RAM per server), `reports/<host>/report-<datum>.html`, `users.json` (webgebruikers),
`web-secret.txt` (sessiesleutel), `profiles/` (eigen game-profielen) en `locks/` (vergrendelingen).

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
./Invoke-Tests.ps1 -Integration    # ook de tests met echte Docker
./Invoke-Tests.ps1 -CodeCoverage
```

| Soort | Wat |
|---|---|
| Unit tests (`tests/*.Tests.ps1`) | ± 770 tests. Docker en Remoting zijn gemockt; de beslislogica (poorten, resources, monitor, retentie, planning) wordt rechtstreeks getest |
| Bewaking (`Coverage.Tests.ps1`) | Faalt als een functie geen eigen test heeft, of een cmdlet geen help met voorbeeld |
| Windows PowerShell 5.1 (`Compatibility.Tests.ps1`) | De scripts die op de hosts draaien, gecontroleerd met de officiële 5.1-profielen van PSScriptAnalyzer (Windows 10 en Server 2019); een controletest bewijst dat de check PowerShell 7-code echt vindt |
| Integratie (`tests/Integration/`) | 50 tests met echte Docker: Minecraft, Unturned (met A2S-query), de webinterface over HTTP (aanmelden, CSRF, alle pagina's, een server van formulier tot verwijderen), en een tweede host via SSH (een container met eigen Docker, sshd en pwsh) |

PSScriptAnalyzer geeft geen waarschuwingen of fouten op de module en de webinterface (alleen enkele meldingen van
het niveau *Information*).

Meerdere acties tegelijk (webinterface, scheduler en een PowerShell-venster) zijn veilig: elk serverbestand heeft
een vergrendeling (`locks/` in de configuratiemap), velden worden apart bijgewerkt in plaats van het hele bestand
te overschrijven, en een stop wordt eerst genoteerd, zodat de monitor een server die je net stopte of verwijderde
nooit opnieuw start (`tests/Concurrency.Tests.ps1`).

## Status

Met echte servers getest (met de hand en in de integratietests):
- Minecraft: installeren, klaar-regel, console, autosave, back-up en restore, crash met automatische
  herstart, nette stop (exitcode 0), whitelist (ook na een herstart), verwijderen
- Unturned: installeren, beide UDP-poorten, klaar-regel, wachtwoord (gecontroleerd met een A2S-query),
  console, opslaan voor de back-up, back-up en restore, crash met herstart, nette stop via `shutdown`
  (exitcode 0), Server Code, login token instellen/verwijderen, herkennen van een ongeldige token,
  acties via de knoppen, cheats aan/uit, item- en voertuiglijst
- Tweede host via SSH: parallelle controle, installeren, console, crash en herstart, onbereikbare host
  (status Unknown), verwijderen. Die tweede host is een gesimuleerde host (container), geen tweede pc.
- Webinterface: aanmelden, alle pagina's en acties, CSRF-bescherming, foutmeldingen, audit-gebruiker
- Dagrapport: uptime, crashes, herstarts en back-ups uit echte monitorrondes

Getest met een echte speler: verbinden met een Unturned-server via het IP-adres op hetzelfde netwerk
(Unturned-client, 24/11/2026).

**Niet getest:**
- Een Windows-host via WinRM, en de module op Windows. De hostscripts zijn wel op 5.1-compatibiliteit gecontroleerd.
  Het stappenplan en de test staan klaar: [docs/windows-host-testen.md](docs/windows-host-testen.md).
- Verbinden via internet met een geldige Steam login token en de Server Code (dat vraagt een eigen token).
- Een item geven aan een echte speler (er was niemand online; de server kwam wel voorbij de cheats-controle).
- De eenheid van de ban-duur bij Unturned (aangenomen: seconden).
