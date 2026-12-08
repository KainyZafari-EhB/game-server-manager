# Minecraft: vrienden laten meedoen via internet

Minecraft heeft geen Server Code zoals Unturned. Spelers verbinden altijd met een **adres en poort**
(*Multiplayer → Direct Connect*). Op hetzelfde netwerk is dat het adres op de pagina van de server.
Voor vrienden die ergens anders zitten, kies je **een** van de drie manieren hieronder.

| Manier | Wat jij doet | Wat je vrienden doen | Goed voor |
|---|---|---|---|
| **1. Tailscale** | Tailscale installeren, je pc delen | Tailscale installeren | Een vaste groep vrienden; het veiligst |
| **2. Port forwarding** | Eén regel in je router | Niets | Als je router dat toelaat (geen CGNAT) |
| **3. Tunnel (playit.gg)** | Een programma laten draaien | Niets | Als port forwarding niet lukt |

**Zet altijd de whitelist aan** (op de pagina van de server, *Wie mag erop?*) en voeg de
Minecraft-namen van je vrienden toe. Bij manier 2 en 3 kan anders iedereen die het adres vindt erop.

## 1. Tailscale (aanbevolen voor een vriendengroep)

Tailscale maakt een privénetwerk tussen jouw pc en die van je vrienden, over internet. Er staat
niets open naar de rest van het internet, en je hoeft niets in je router te veranderen.

1. Maak een gratis account op [tailscale.com](https://tailscale.com) en installeer Tailscale op
   de pc waarop de server draait.
2. Je pc krijgt een Tailscale-adres dat begint met `100.` (zie het Tailscale-icoon of `tailscale ip -4`).
3. Deel je pc met je vrienden: in de Tailscale-beheerpagina, bij *Machines*, kies je bij je pc
   **Share** en stuur je de uitnodiging. Zij installeren Tailscale ook en aanvaarden die.
4. Vrienden verbinden in Minecraft met `<jouw Tailscale-adres>:<poort>`, bijvoorbeeld `100.101.102.103:25565`.
   De poort staat op de pagina van de server onder *Verbinden*.

## 2. Port forwarding

Je router stuurt verkeer op de poort van de server door naar je pc. Vrienden verbinden dan met je
**publieke IP-adres**.

1. **Kijk eerst of het kan.** Open de beheerpagina van je router (meestal `192.168.0.1` of
   `192.168.1.1`) en zoek het WAN- of internet-IP. Vergelijk het met wat
   [whatismyip.com](https://www.whatismyip.com) toont.
   - Zelfde adres: port forwarding kan.
   - Ander adres, of het WAN-IP begint met `100.64` tot `100.127`: je provider gebruikt **CGNAT**
     en port forwarding werkt niet. Kies manier 1 of 3.
2. **Zoek het lokale IP van je pc**: Windows `ipconfig` (IPv4-adres), Linux `ip -4 addr`.
   Geef je pc in de router liefst een vast lokaal adres (DHCP-reservering), anders kan het veranderen.
3. **Maak de regel** in de router (heet vaak *Port forwarding*, *NAT* of *Virtual server*):
   protocol **TCP**, externe en interne poort **25565** (of de poort van jouw server),
   doel: het lokale IP van je pc.
4. Vrienden verbinden met `<publiek IP>:<poort>`. Een thuis-IP kan af en toe veranderen: werkt het
   plots niet meer, kijk dan opnieuw op whatismyip.com.

Een firewall op je pc kan de poort nog tegenhouden. Toont Windows een firewallmelding voor Docker,
kies dan **Toestaan** (ook voor openbare netwerken als je dat wilt). Op Linux zet Docker zijn poorten
zelf open, ook als `ufw` aan staat.

Testen kan het best vanaf een ander netwerk, bv. een gsm via 4G/5G met een
[poortcontrole](https://www.yougetsignal.com/tools/open-ports/). Veel routers laten verbinden met je
eigen publieke IP van binnen je eigen netwerk niet toe, dus vanop je eigen pc lijkt het dan stuk.

## 3. Tunnel via playit.gg

Een tunnel geeft je server een openbaar adres, zonder iets aan je router te veranderen. Dat werkt ook
met CGNAT. Het verkeer loopt wel via de servers van playit.gg (een externe dienst).

1. Maak een account op [playit.gg](https://playit.gg), download het programma (*agent*) en start het
   op de pc waarop de server draait. Koppel het aan je account zoals het programma aangeeft.
2. Maak een tunnel van het type **Minecraft Java**, met als lokaal adres `127.0.0.1` en de poort van
   je server (standaard `25565`).
3. Je krijgt een adres. Dat geef je aan je vrienden; zij vullen het in bij *Direct Connect*.
4. Het programma moet blijven draaien zolang er gespeeld wordt.

## Problemen

| Wat je vrienden zien | Wat je controleert |
|---|---|
| *Connection timed out* | De server draait niet, of de poort komt niet door (router, firewall, CGNAT) |
| *You are not white-listed on this server!* | De whitelist werkt: voeg hun Minecraft-naam toe |
| *Failed to verify username* | Ze spelen met een account dat niet bij Microsoft/Mojang is aangemeld. Dat laat de server bewust niet toe |
| *Outdated client* of *Outdated server* | De Minecraft-versie van de speler verschilt van die van de server |
