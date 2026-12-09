# De webinterface op je gsm gebruiken

Je kunt je gameservers ook vanaf je gsm starten, stoppen en opvolgen. De webinterface is gemaakt
voor kleine schermen. Je gsm moet wel op **dezelfde wifi** zitten als de computer waarop de
webinterface draait.

## 1. De webinterface bereikbaar maken

Standaard luistert de webinterface alleen op de computer zelf (`localhost`). Start hem zo, zodat
andere toestellen in je netwerk erbij kunnen:

```powershell
./web/Start-GsmWeb.ps1 -Address 0.0.0.0
```

Wil je dat altijd? Zet dan in `settings.json` (in je configmap) bij `Web` het adres op `0.0.0.0`.

## 2. De firewall de poort laten doorlaten

De webinterface gebruikt poort **8765** (TCP). Laat die alleen toe vanuit je eigen netwerk.

**Windows** (PowerShell als administrator):

```powershell
New-NetFirewallRule -DisplayName 'Game Server Manager web' -Direction Inbound -Protocol TCP -LocalPort 8765 -RemoteAddress LocalSubnet -Action Allow
```

**Linux met ufw** (in een gewone terminal, want het vraagt je wachtwoord):

```bash
sudo ufw allow from 192.168.0.0/24 to any port 8765 proto tcp
```

Gebruikt je netwerk andere adressen, bv. `192.168.1.x`, pas het dan aan (`192.168.1.0/24`).

## 3. Het adres van je computer opzoeken

Bovenaan deze pagina in de webinterface staat het adres al klaar. Anders zoek je het zo op:

| Systeem | Commando | Zoek naar |
| --- | --- | --- |
| Windows | `ipconfig` | *IPv4-adres*, bv. `192.168.0.185` |
| Linux | `ip -4 addr` | het adres na `inet` bij je netwerkkaart, niet `127.0.0.1` of `172.17.x` (Docker) |

## 4. Openen op je gsm

1. Zet de wifi van je gsm aan, op hetzelfde netwerk als je computer.
2. Open de browser en typ `http://<adres>:8765`, bv. `http://192.168.0.185:8765`.
   Typ `http://` erbij: sommige browsers proberen anders `https`, en dat werkt hier niet.
3. Meld je aan met je gebruikersnaam en wachtwoord van de webinterface.

**Tip:** zet de pagina op je beginscherm, dan opent ze als een app.
In Chrome (Android): menu met de drie puntjes, dan **Toevoegen aan startscherm**.
In Safari (iPhone): de deelknop, dan **Zet op beginscherm**.

## Lukt het niet?

| Wat je ziet | Wat je doet |
| --- | --- |
| De pagina laadt lang en geeft dan een time-out | De firewall houdt de poort tegen (stap 2), of je gsm zit op een ander netwerk |
| "Verbinding geweigerd" | De webinterface draait niet, of luistert alleen op `localhost` (stap 1) |
| Het werkte gisteren, vandaag niet | Je router gaf je computer een ander adres: zoek het opnieuw op (stap 3) |
| Het werkt op de ene wifi niet | Een **gastnetwerk** laat toestellen meestal niet met elkaar praten: gebruik je gewone wifi |
| Het werkt niet via mobiele data | Klopt: de webinterface is alleen bedoeld voor je eigen netwerk |

## Veiligheid

- Open poort 8765 **niet** in je router naar het internet. De verbinding is gewone HTTP, zonder versleuteling.
- Iedereen op je wifi kan de loginpagina zien. Gebruik daarom een lang wachtwoord, bv. een zin van vier of vijf woorden.
- Test je niet meer met je gsm? Haal de firewallregel weg (Linux: `sudo ufw delete allow from 192.168.0.0/24 to any port 8765 proto tcp`; Windows: `Remove-NetFirewallRule -DisplayName 'Game Server Manager web'`).
