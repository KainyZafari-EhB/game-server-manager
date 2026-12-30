# Een echte Windows-host testen via WinRM

**Stand: nog niet uitgevoerd.** De test staat klaar in `tests/Integration/WindowsHost.Integration.Tests.ps1`.
Vul na afloop de tabel onderaan in.

## Wat je vooraf moet weten

1. **De beheercomputer moet Windows zijn.** PowerShell op Linux en macOS heeft geen WinRM-client. Je krijgt dan
   *"no supported WSMan client library was found"*.
2. **De host moet Windows 10 of 11 zijn, geen Windows Server.** Docker Desktop
   [ondersteunt Windows Server niet](https://docs.docker.com/desktop/setup/install/windows-install/), en de
   gameservers zijn Linux-containers.
3. **De virtuele machine heeft geneste virtualisatie nodig**, want Docker Desktop gebruikt WSL 2. Reken op
   minstens 8 GB RAM en 4 cores. Docker geeft voor een VM alleen
   [ondersteuning aan zakelijke klanten](https://docs.docker.com/desktop/setup/vm-vdi/).
4. **De module geeft geen gebruiker en wachtwoord mee aan WinRM** (`Add-GsmHost -User` geldt alleen voor SSH). Ze meldt
   aan met de Windows-gebruiker van dat moment. Gebruik daarom op beide computers **dezelfde lokale gebruikersnaam en
   hetzelfde wachtwoord**, en de computernaam in plaats van het IP-adres. Volgens
   [Microsoft](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_remote_troubleshooting)
   is buiten een domein eigenlijk altijd `-Credential` nodig, dus stap 3 kan hier mislukken. Dat is dan een echt resultaat.

## Stap 1: de Windows-host

Hyper-V: zet geneste virtualisatie aan op je eigen pc, terwijl de VM uit staat.

```powershell
Set-VMProcessor -VMName 'GSM-WIN' -ExposeVirtualizationExtensions $true
```

Installeer in de VM Docker Desktop met WSL 2, start het en laat de gebruiker aangemeld. Daarna, in PowerShell als
administrator:

```powershell
Set-NetConnectionProfile -NetworkCategory Private   # alleen op je eigen netwerk
Enable-PSRemoting -Force
$env:COMPUTERNAME                                   # deze naam heb je straks nodig
```

## Stap 2: de beheercomputer

In PowerShell 7 als administrator. Vervang `GSM-WIN` door de naam uit stap 1:

```powershell
Start-Service WinRM
Set-Item WSMan:\localhost\Client\TrustedHosts -Value 'GSM-WIN' -Concatenate
```

## Stap 3: eerst zonder de module

```powershell
Invoke-Command -ComputerName GSM-WIN { $PSVersionTable.PSVersion; docker version --format '{{.Server.Version}}' }
```

Je hoort versie 5.1 en een Docker-versie te zien. Werkt dit niet, dan kan de module ook niet werken.

| Fout | Oorzaak |
|---|---|
| *Access is denied* | Gebruiker of wachtwoord verschilt, of is geen administrator op de host. Werkt het wel met `-Credential (Get-Credential)`, dan is de ontbrekende credential in de module het probleem |
| *cannot process the request ... TrustedHosts* | Stap 2, of je gebruikte een IP-adres |
| *cannot complete the operation* / time-out | Netwerk staat op *Public*, of de naam wordt niet gevonden (`Resolve-DnsName GSM-WIN`) |
| Docker niet bereikbaar | Docker Desktop draait niet, of er is niemand aangemeld in de VM |

**Images vooraf ophalen.** `docker pull` kan via WinRM mislukken met *"A specified logon session does not exist"*, omdat
Docker dan niet bij de Windows-wachtwoordopslag kan
([voorbeeld](https://forum.ansible.com/t/issue-with-running-docker-compose-on-windows-via-ansible-from-ubuntu/40123)).
Voer dit daarom één keer uit **in de VM zelf**. Bestaat een image al op de host, dan gaat de module verder als ophalen
mislukt.

```powershell
docker pull alpine:3.20
docker pull itzg/minecraft-server:latest
```

## Stap 4: de test

Op de beheercomputer, in de map van de repository:

```powershell
$env:GSM_TEST_WINRM_HOST = 'GSM-WIN'
Invoke-Pester ./tests/Integration/WindowsHost.Integration.Tests.ps1 -Output Detailed
```

De test controleert de verbinding, of het echt Windows PowerShell 5.1 is, vrije resources en gebruikte poorten. Daarna
doorloopt hij het leven van een kleine testserver (installeren, back-up, restore, crash, herstart, stoppen, verwijderen)
en start hij een echte Minecraft-server. Hij ruimt zijn eigen servers op. Het lege volume `gsm-backups` blijft staan.

## Stap 5: voor de demo

```powershell
Add-GsmHost -Name windows-vm -Address GSM-WIN -Transport WinRM
Test-GsmHost
Get-GsmHostResource
New-GameServer -Name demo -Game minecraft-java -HostName windows-vm
```

Neem een schermafbeelding van `Test-GsmHost` met de lokale host en de Windows-VM samen online.

## Achteraf opruimen

Op de beheercomputer, als administrator. Dit maakt de hele lijst leeg; stond er al iets in, zet dat dan terug.

```powershell
Clear-Item WSMan:\localhost\Client\TrustedHosts
```

## Resultaat

| | |
|---|---|
| Datum | ✏️ |
| Beheercomputer (Windows-versie, PowerShell) | ✏️ |
| Host (Windows-versie, Docker, soort VM) | ✏️ |
| Geslaagde tests (van 9) | ✏️ |
| Wat ging mis, en hoe opgelost | ✏️ |
