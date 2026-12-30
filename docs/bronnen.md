# Bronnen

> Regels met ✏️ moet ik zelf nog aanvullen voor het indienen: cursusmateriaal, video's, forums en datums die niet in de
> repository te zien zijn.

## Gebruikt bij het bouwen

Naar deze bronnen verwijst de code of een commit al.

| Bron | Waarvoor | Waar in het project |
|---|---|---|
| itzg. *Minecraft Server on Docker* (documentatie). <https://docker-minecraft-server.readthedocs.io/> | Instellingen en console van de Minecraft-image | `Profiles/minecraft-java.psd1` |
| ich777. *docker-steamcmd-server*, branch `unturned`. <https://github.com/ich777/docker-steamcmd-server/tree/unturned> | Unturned-image | `Profiles/unturned.psd1` |
| factoriotools. *factorio-docker*. <https://github.com/factoriotools/factorio-docker> | Factorio-image | `Profiles/factorio.psd1` |
| Smartly Dressed Games. *Port Forwarding*, Unturned 3.x documentation. <https://docs.smartlydressedgames.com/en/stable/servers/port-forwarding.html> | Twee opeenvolgende poorten | `Profiles/unturned.psd1`, commit `879d867` |
| Smartly Dressed Games. *Game Server Login Tokens*, Unturned 3.x documentation. <https://docs.smartlydressedgames.com/en/stable/servers/game-server-login-tokens.html> | Steam login token | `docs/unturned-gslt.md` |
| Valve Developer Community. *Server queries*. <https://developer.valvesoftware.com/wiki/Server_queries> | Formaat van A2S_INFO, met de challenge | `Private/Query.ps1`, `SteamQuery` in `Private/HostScripts.ps1` |

✏️ *Cursusmateriaal System Automation & Scripting: welke lessen of slides?*

✏️ *Andere bronnen die ik zelf gebruikte (Stack Overflow, YouTube, medestudenten ...):*

## Opgezocht voor deze documentatie

Deze pagina's zijn op 30 december 2026 met Claude Code opgezocht om de ontwerpkeuzes en de Windows-gids te onderbouwen,
dus na het bouwen.

| Bron | Waarvoor |
|---|---|
| Microsoft. *Using WS-Management (WSMan) Remoting in PowerShell*. <https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/wsman-remoting-in-powershell> | WinRM alleen vanaf Windows |
| Microsoft. *about_Remote_Troubleshooting*. <https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_remote_troubleshooting> | TrustedHosts, aanmelden zonder domein |
| Microsoft. *Enable-PSRemoting*. <https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/enable-psremoting> | WinRM aanzetten |
| Docker. *Install Docker Desktop on Windows*. <https://docs.docker.com/desktop/setup/install/windows-install/> | Vereisten; niet op Windows Server |
| Docker. *Run Docker Desktop for Windows in a VM or VDI environment*. <https://docs.docker.com/desktop/setup/vm-vdi/> | Geneste virtualisatie |
| Docker. *Resource constraints*. <https://docs.docker.com/engine/containers/resource_constraints/> | Gevolg van een harde geheugenlimiet |
| Docker. *docker container run*. <https://docs.docker.com/reference/cli/docker/container/run/> | Herstartbeleid |
| Docker. *Protect the Docker daemon socket*. <https://docs.docker.com/engine/security/protect-access/> | Docker op afstand |
| OWASP. *Password Storage Cheat Sheet*. <https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html> | Aantal PBKDF2-iteraties |
| Pterodactyl. *Installing Wings*. <https://docs.pterodactyl.io/v1/wings/installing> | Vergelijking |
| LinuxGSM. *Getting Started*. <https://docs.linuxgsm.com/getting-started> | Vergelijking |
| Ansible. *Managing Windows hosts with Ansible* en *Windows Frequently Asked Questions*. <https://docs.ansible.com/projects/ansible/latest/os_guide/intro_windows.html>, <https://docs.ansible.com/projects/ansible/9/os_guide/windows_faq.html> | Vergelijking |
| Ansible-forum. *Issue with Running Docker Compose on Windows via Ansible from Ubuntu*. <https://forum.ansible.com/t/issue-with-running-docker-compose-on-windows-via-ansible-from-ubuntu/40123> | `docker pull` faalt via WinRM |

## Software

| Software | Rol |
|---|---|
| [PowerShell 7](https://github.com/PowerShell/PowerShell) | Taal en Remoting |
| [Docker](https://www.docker.com/) | Draait de gameservers |
| [Pode](https://github.com/Badgerati/Pode) | Webserver |
| [Pester](https://github.com/pester/Pester) | Tests |
| [PSScriptAnalyzer](https://github.com/PowerShell/PSScriptAnalyzer) | Codecontrole, ook voor 5.1 |
| [Alpine Linux](https://hub.docker.com/_/alpine) | Hulpcontainer voor back-ups |

## Gebruik van AI

**Claude Code** (Anthropic) schreef een groot deel van de code en de tests. Ook de eerste versie van deze analyse,
ontwerpkeuzes, bronnenlijst en Windows-gids is ermee opgesteld, op basis van de code en de git-geschiedenis.

Ik bepaalde wat er gebouwd werd en in welke volgorde, testte met echte servers en een echte speler, en stuurde bij waar
het niet goed was. Voorbeelden van bijsturen staan in [deel 1 van de ontwerpkeuzes](ontwerpkeuzes.md).

✏️ *Eén of twee concrete voorbeelden in mijn eigen woorden: wat stelde de AI voor, wat veranderde ik en waarom?*
