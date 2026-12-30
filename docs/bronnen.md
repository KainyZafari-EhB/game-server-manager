# Bronnen

De bronnen staan in APA-stijl (7de editie); *z.d.* betekent dat ik geen publicatiedatum heb. Achter → staat waarvoor
elke bron diende.

## Uit het projectvoorstel

- Ansible. (z.d.). *Managing Windows hosts with Ansible*. <https://docs.ansible.com/ansible/devel/os_guide/intro_windows.html>
  → Waarom geen Ansible
- Badgerati. (z.d.). *Pode documentation*. <https://pode.readthedocs.io/>
  → Webinterface
- Devolutions. (z.d.). *PowerShell Universal – Licensing*. <https://docs.devolutions.net/powershell-universal/licensing>
  → Waarom geen PowerShell Universal
- Docker. (z.d.). *Docker documentation*. <https://docs.docker.com/>
  → Containers
- Ecosyste.ms. (z.d.). *PowerShell/Polaris*. <https://awesome.ecosyste.ms/projects/github.com%2FPowerShell%2FPolaris>
  → Waarom geen Polaris
- Host Havoc. (z.d.). *How to use RCON on your Unturned server*. <https://hosthavoc.com/wiki/game-servers/unturned/use-rcon>
  → RCON voor Unturned; niet weerhouden
- Microsoft. (z.d.). *about_Remote*. <https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_remote>
  → PowerShell Remoting
- Microsoft. (z.d.). *Invoke-Command*. <https://learn.microsoft.com/powershell/module/microsoft.powershell.core/invoke-command>
  → Commando's op andere hosts
- PaperMC. (z.d.). *Server properties*. <https://docs.papermc.io/paper/reference/server-properties>
  → RCON-instellingen van Minecraft
- Pester. (z.d.). *Pester – PowerShell testing framework*. <https://pester.dev/>
  → Unit tests
- Valve Developer Community. (z.d.). *Server queries*. <https://developer.valvesoftware.com/wiki/Server_queries>
  → Steam-query (A2S); ook gebruikt in `Private/Query.ps1` en `Private/HostScripts.ps1`

## Gebruikt bij het bouwen

Naar deze bronnen verwijst de code of een commit al.

- factoriotools. (z.d.). *factorio-docker* [Computersoftware]. GitHub. <https://github.com/factoriotools/factorio-docker>
  → Factorio-image: `Profiles/factorio.psd1`
- ich777. (z.d.). *docker-steamcmd-server, branch unturned* [Computersoftware]. GitHub. <https://github.com/ich777/docker-steamcmd-server/tree/unturned>
  → Unturned-image: `Profiles/unturned.psd1`
- itzg. (z.d.). *Minecraft Server on Docker*. <https://docker-minecraft-server.readthedocs.io/>
  → Instellingen en console van de Minecraft-image: `Profiles/minecraft-java.psd1`
- Smartly Dressed Games. (z.d.). *Game server login tokens*. Unturned 3.x documentation. <https://docs.smartlydressedgames.com/en/stable/servers/game-server-login-tokens.html>
  → Steam login token: `docs/unturned-gslt.md`
- Smartly Dressed Games. (z.d.). *Port forwarding*. Unturned 3.x documentation. <https://docs.smartlydressedgames.com/en/stable/servers/port-forwarding.html>
  → Twee opeenvolgende poorten: commit `879d867`

Ik gebruikte geen cursusmateriaal, forums, video's of code van medestudenten.

## Opgezocht voor deze documentatie

Na het bouwen opgezocht met Claude Code, om de ontwerpkeuzes en de Windows-gids te onderbouwen.

- Ansible. (z.d.). *Windows frequently asked questions*. Geraadpleegd op 30 december 2026, van <https://docs.ansible.com/projects/ansible/9/os_guide/windows_faq.html>
  → Windows als beheercomputer
- Ansible Community Forum. (z.d.). *Issue with running Docker Compose on Windows via Ansible from Ubuntu* [Forumdiscussie]. Geraadpleegd op 30 december 2026, van <https://forum.ansible.com/t/issue-with-running-docker-compose-on-windows-via-ansible-from-ubuntu/40123>
  → `docker pull` faalt via WinRM
- Docker. (z.d.). *docker container run*. Geraadpleegd op 30 december 2026, van <https://docs.docker.com/reference/cli/docker/container/run/>
  → Herstartbeleid
- Docker. (z.d.). *Install Docker Desktop on Windows*. Geraadpleegd op 30 december 2026, van <https://docs.docker.com/desktop/setup/install/windows-install/>
  → Vereisten; niet op Windows Server
- Docker. (z.d.). *Protect the Docker daemon socket*. Geraadpleegd op 30 december 2026, van <https://docs.docker.com/engine/security/protect-access/>
  → Docker op afstand
- Docker. (z.d.). *Resource constraints*. Geraadpleegd op 30 december 2026, van <https://docs.docker.com/engine/containers/resource_constraints/>
  → Gevolg van een harde geheugenlimiet
- Docker. (z.d.). *Run Docker Desktop for Windows in a VM or VDI environment*. Geraadpleegd op 30 december 2026, van <https://docs.docker.com/desktop/setup/vm-vdi/>
  → Geneste virtualisatie
- LinuxGSM. (z.d.). *Getting started*. Geraadpleegd op 30 december 2026, van <https://docs.linuxgsm.com/getting-started>
  → Vergelijking
- Microsoft. (z.d.). *about_Remote_Troubleshooting*. Geraadpleegd op 30 december 2026, van <https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_remote_troubleshooting>
  → TrustedHosts, aanmelden zonder domein
- Microsoft. (z.d.). *Enable-PSRemoting*. Geraadpleegd op 30 december 2026, van <https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/enable-psremoting>
  → WinRM aanzetten
- Microsoft. (z.d.). *Run Hyper-V in a virtual machine with nested virtualization*. Geraadpleegd op 30 december 2026, van <https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/enable-nested-virtualization>
  → Geneste virtualisatie in Hyper-V
- Microsoft. (z.d.). *Using WS-Management (WSMan) remoting in PowerShell*. Geraadpleegd op 30 december 2026, van <https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/wsman-remoting-in-powershell>
  → WinRM alleen vanaf Windows
- OWASP. (z.d.). *Password storage cheat sheet*. Geraadpleegd op 30 december 2026, van <https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html>
  → Aantal PBKDF2-iteraties
- Pterodactyl. (z.d.). *Installing Wings*. Geraadpleegd op 30 december 2026, van <https://docs.pterodactyl.io/v1/wings/installing>
  → Vergelijking

## Software

- Alpine Linux. (z.d.). *alpine* [Docker-image]. Docker Hub. <https://hub.docker.com/_/alpine>
  → Hulpcontainer voor back-ups
- Badgerati. (z.d.). *Pode* [Computersoftware]. GitHub. <https://github.com/Badgerati/Pode>
  → Webserver
- Docker. (z.d.). *Docker* [Computersoftware]. <https://www.docker.com/>
  → Draait de gameservers
- Pester. (z.d.). *Pester* [Computersoftware]. GitHub. <https://github.com/pester/Pester>
  → Tests
- PowerShell. (z.d.). *PowerShell* [Computersoftware]. GitHub. <https://github.com/PowerShell/PowerShell>
  → Taal en Remoting
- PowerShell. (z.d.). *PSScriptAnalyzer* [Computersoftware]. GitHub. <https://github.com/PowerShell/PSScriptAnalyzer>
  → Codecontrole, ook voor 5.1

## Gebruik van AI

- Anthropic. (2026). *Claude Code* [AI-programmeerassistent]. <https://claude.com/claude-code>

**Claude Code** schreef een groot deel van de code en de tests. Ook de eerste versie van deze analyse,
ontwerpkeuzes, bronnenlijst en Windows-gids is ermee opgesteld, op basis van de code en de git-geschiedenis.

Bij het projectvoorstel gebruikte ik Claude om ideeën af te toetsen, alternatieven te verkennen en de tekst te verbeteren.

Ik bepaalde wat er gebouwd werd en in welke volgorde, testte met echte servers en een echte speler, en stuurde bij waar
ik iets anders wilde. Twee voorbeelden:

- **Geheugen.** Ik wilde een harde limiet per server. Daarna besefte ik dat ik liever heb dat een game wat meer geheugen
  gebruikt dan dat ze uitvalt, dus liet ik de limiet weer verwijderen
  ([keuze 1](ontwerpkeuzes.md#1-geheugen-van-vaste-heap-naar-harde-limiet-naar-groeimaximum)).
- **Knoppen voor cheats.** Ik besliste dat er knoppen moesten komen, omdat niet elke gebruiker overweg kan met commando's
  in een terminal ([keuze 4](ontwerpkeuzes.md#4-knoppen-in-plaats-van-commandos-typen)).
