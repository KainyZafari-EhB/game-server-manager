# Analyse

Wat het probleem is, voor wie, wat er al bestaat en waarom ik toch zelf iets bouwde.
De keuzes *binnen* het project staan in [ontwerpkeuzes.md](ontwerpkeuzes.md), de bronnen in [bronnen.md](bronnen.md).

> Regels met ✏️ moet ik zelf nog aanvullen of bevestigen voor het indienen.

## Probleem

Een gameserver voor vrienden opzetten vraagt per game andere kennis: andere software, poorten, configuratiebestanden
en consolecommando's. Draait hij eenmaal, dan moet iemand merken dat hij gecrasht is, back-ups maken en updates
uitvoeren. Staan de servers op meer dan één computer, dan doe je dat allemaal per computer apart.

✏️ *Eigen aanleiding: waarom koos ik dit onderwerp?*

## Doelgroep

Iemand die een paar servers voor vrienden draait, op één of enkele eigen computers (Windows of Linux), zonder kennis
van Docker of netwerken. Dat bepaalde veel: foutmeldingen in het Nederlands die zeggen wat je moet doen, knoppen in
plaats van commando's, en stap-voor-stap uitleg om via internet te spelen.

## Vereisten

| Vereiste | Gevolg voor het ontwerp |
|---|---|
| Meerdere hosts, Windows en Linux | PowerShell Remoting via WinRM of SSH; scripts die op een host draaien werken ook in Windows PowerShell 5.1 |
| Zo weinig mogelijk installeren op een host | Alleen Docker en Remoting, geen agent en geen module |
| Eén host die uitvalt, mag de rest niet stoppen | Elke host geeft een eigen resultaat terug; een onbereikbare host krijgt status *Unknown* |
| Meerdere games | Een game is een databestand (profiel), geen code |
| Een crash moet zichtbaar zijn en vanzelf hersteld worden | Eigen monitor met een maximum aantal herstarts |
| Een wereld mag nooit verloren gaan | Back-up voor elke update, restore en verplaatsing; controlegetal op elke kopie |
| Bruikbaar zonder PowerShell-kennis | Webinterface die alleen de cmdlets aanroept |

Niet in scope: honderden servers of hosts, betalende klanten met eigen rechten, en automatisch de router instellen.

## Wat bestaat er al?

| Oplossing | Wat het goed doet | Waarom het hier niet past |
|---|---|---|
| [LinuxGSM](https://docs.linuxgsm.com/getting-started) | Installeert en beheert zeer veel gameservers met shellscripts | Bedoeld voor Linux; geen Windows-hosts |
| [Pterodactyl](https://docs.pterodactyl.io/v1/wings/installing) | Webpaneel met gameservers in Docker, over meerdere machines | Elke machine heeft de agent *Wings* nodig, en die draait niet op Windows |
| [Ansible](https://docs.ansible.com/projects/ansible/latest/os_guide/intro_windows.html) | Beheert veel machines zonder agent, ook Windows via WinRM | De beheercomputer zelf kan geen Windows zijn (alleen via WSL of een container); het voert taken uit, maar bewaakt geen servers |
| Docker Compose | Beschrijft containers eenvoudig in een bestand | Geen keuze van host, controle van resources, klaar-regel, back-ups of gebruikersinterface |

Pterodactyl lijkt er het meest op, en is voor een hostingbedrijf de betere keuze: het is rijper en kent rechten per
gebruiker. Mijn project verschilt op twee punten: Windows-hosts horen erbij, en op een host komt geen extra software.

✏️ *Welke van deze oplossingen kende of probeerde ik zelf voor ik begon?*

## Opbouw

```mermaid
flowchart LR
    B[Browser] -->|HTTP of HTTPS| W[Webinterface - Pode]
    P[PowerShell-venster] --> M
    W --> M[Module GameServerManager]
    M --> C[(Configuratie en logs - JSON en CSV)]
    M -->|zelfde proces| L[Host local - Docker]
    M -->|SSH| S[Linux-host - Docker]
    M -->|WinRM| X[Windows-host - Docker]
```

Alles loopt via één functie, `Invoke-GsmOnHost`. Die voert een script op alle hosts tegelijk uit en vangt fouten per
host op. De technische uitleg per onderdeel staat in [GUIDE.md](GUIDE.md).

## Risico's en wat ik ermee deed

| Risico | Maatregel |
|---|---|
| Een host is onbereikbaar | Resultaat per host; getest door de gesimuleerde host te pauzeren |
| Een update maakt de wereld of server kapot | Back-up vooraf en automatisch terug naar de vorige image; getest met een kapotte versie |
| Twee acties tegelijk op dezelfde server | Vergrendeling per server (`tests/Concurrency.Tests.ps1`) |
| Een speler typt iets dat als commando uitgevoerd wordt | Elke waarde wordt gecontroleerd voor ze in een commando komt |
| Windows gedraagt zich anders dan Linux | Hostscripts gecontroleerd met de 5.1-profielen van PSScriptAnalyzer. Dat vervangt geen echte test: zie [windows-host-testen.md](windows-host-testen.md) |

## Bekende beperkingen

- WinRM werkt alleen vanaf een Windows-beheercomputer, en de module kan geen aparte gebruiker en wachtwoord voor
  WinRM meegeven ([uitleg](windows-host-testen.md#wat-je-vooraf-moet-weten)).
- Minecraft staat niet vast op een versie: ook een automatische herstart kan de game bijwerken, zonder de back-up die
  `Update-GameServer` maakt.
- Wachtwoorden van webgebruikers krijgen 210 000 PBKDF2-SHA256-iteraties; OWASP raadt nu 600 000 aan.
- De beheercomputer is een zwak punt: valt hij uit, dan draaien de servers verder, maar zonder bewaking.
